import Foundation
import Combine

struct LocalNote: Codable, Equatable, Identifiable {
    let id: UUID
    var revision: Int?
    var sharedBody = ""
    var draft = ""
    var base: EditBase?
    var generation = 0
    var pending = true
    var blocked = false
    var reviews: [Review] = []
}

private struct FrozenMutation: Codable, Equatable {
    let mutation: Mutation
    let generation: Int
}

private struct Checkpoint: Codable {
    var notes: [UUID: LocalNote] = [:]
    var displayName = ""
    var frozen: FrozenMutation?
}

@MainActor
final class NoteStore: ObservableObject {
    @Published private var checkpoint: Checkpoint
    @Published private var failedDrafts: [UUID: String] = [:]
    @Published private(set) var creationFailed = false
    private let write: (Data) throws -> Void
    var didSave: (() -> Void)?

    init(read: () throws -> Data?, write: @escaping (Data) throws -> Void) throws {
        if let data = try read() {
            checkpoint = try JSONDecoder().decode(Checkpoint.self, from: data)
        } else {
            checkpoint = Checkpoint()
        }
        self.write = write
    }

    convenience init(checkpointURL: URL) throws {
        try self.init(read: {
            do {
                return try Data(contentsOf: checkpointURL)
            } catch CocoaError.fileReadNoSuchFile {
                return nil
            }
        }, write: { data in
            var directory = checkpointURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            var properties = URLResourceValues()
            properties.isExcludedFromBackup = true
            try directory.setResourceValues(properties)
            try data.write(to: checkpointURL, options: [.atomic, .completeFileProtection])
        })
    }

    var notes: [LocalNote] { checkpoint.notes.values.sorted { $0.id.uuidString < $1.id.uuidString } }
    var displayName: String { checkpoint.displayName }
    func note(_ id: UUID) -> LocalNote? { checkpoint.notes[id] }
    func text(for id: UUID) -> String { failedDrafts[id] ?? checkpoint.notes[id]?.draft ?? "" }
    func isPending(_ id: UUID) -> Bool { checkpoint.notes[id]?.pending == true }
    func didFailSave(_ id: UUID) -> Bool { failedDrafts[id] != nil }

    func createNote() -> UUID? {
        let id = UUID()
        var next = checkpoint
        next.notes[id] = LocalNote(id: id)
        do {
            try save(next)
            creationFailed = false
            didSave?()
            return id
        } catch {
            creationFailed = true
            return nil
        }
    }

    func edit(_ id: UUID, text: String) {
        guard var note = note(id) else { return }
        if !note.pending { note.base = note.revision.map(EditBase.revision) }
        note.pending = true
        note.blocked = false
        note.generation += 1
        note.draft = text
        var next = checkpoint
        next.notes[id] = note
        do {
            try save(next)
            failedDrafts.removeValue(forKey: id)
            didSave?()
        } catch {
            failedDrafts[id] = text
        }
    }

    func retrySave(_ id: UUID) {
        if let text = failedDrafts[id] { edit(id, text: text) }
    }

    var hasSendableChanges: Bool {
        checkpoint.frozen != nil || notes.contains { $0.pending && !$0.blocked }
    }

    var hasBlockedChanges: Bool { notes.contains { $0.pending && $0.blocked } }

    func setDisplayName(_ name: String) throws {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw SyncFailure.invalidRequest }
        var next = checkpoint
        next.displayName = trimmed
        try save(next)
    }

    func queueResolution(_ review: Review, on id: UUID) throws -> Bool {
        guard checkpoint.frozen == nil, !didFailSave(id), let note = note(id), !note.pending,
              let revision = note.revision, note.reviews.contains(review) else { return false }
        let mutation = Mutation(resolving: review.reviewID, noteID: id, revision: revision)
        var next = checkpoint
        next.frozen = FrozenMutation(mutation: mutation, generation: note.generation)
        try save(next)
        didSave?()
        return true
    }

    func prepareMutation() throws -> Mutation? {
        if let frozen = checkpoint.frozen { return frozen.mutation }
        guard let note = notes.first(where: { $0.pending && !$0.blocked }) else { return nil }
        let mutation = Mutation(write: note.id, base: note.base, body: note.draft)
        var next = checkpoint
        next.frozen = FrozenMutation(mutation: mutation, generation: note.generation)
        try save(next)
        return mutation
    }

    func apply(_ exchange: Exchange, confirming sent: Mutation?) throws {
        guard failedDrafts.isEmpty else { throw CocoaError(.fileWriteOutOfSpace) }
        var next = checkpoint
        var acknowledged: FrozenMutation?
        if let sent {
            guard exchange.receipt?.mutationID == sent.mutationID,
                  exchange.receipt?.noteID == sent.noteID,
                  let receiptRevision = exchange.receipt?.revision,
                  exchange.notes.contains(where: {
                      $0.noteID == sent.noteID && $0.revision >= receiptRevision
                          && $0.revision >= (next.notes[sent.noteID]?.revision ?? 0)
                  }),
                  let frozen = next.frozen, frozen.mutation == sent else { throw SyncFailure.unavailable }
            acknowledged = frozen
            next.frozen = nil
        } else if exchange.receipt != nil {
            throw SyncFailure.unavailable
        }

        for shared in exchange.notes {
            var local = next.notes[shared.noteID] ?? LocalNote(id: shared.noteID, pending: false)
            if let revision = local.revision, revision > shared.revision { continue }
            if let acknowledged, acknowledged.mutation.noteID == shared.noteID,
               acknowledged.mutation.kind == .write {
                if local.generation == acknowledged.generation {
                    local.pending = false
                    local.base = nil
                } else {
                    local.base = .submission(acknowledged.mutation.mutationID)
                }
            }
            local.revision = shared.revision
            local.sharedBody = shared.body
            local.reviews = shared.reviews
            if !local.pending { local.draft = shared.body }
            next.notes[shared.noteID] = local
        }
        try save(next)
    }

    func discardRejectedMutation(_ sent: Mutation, requiresEdit: Bool) throws {
        guard checkpoint.frozen?.mutation == sent else { return }
        var next = checkpoint
        if requiresEdit, let frozen = next.frozen, next.notes[sent.noteID]?.generation == frozen.generation {
            next.notes[sent.noteID]?.blocked = true
        }
        next.frozen = nil
        try save(next)
    }

    private func save(_ next: Checkpoint) throws {
        try write(JSONEncoder().encode(next))
        checkpoint = next
    }
}
