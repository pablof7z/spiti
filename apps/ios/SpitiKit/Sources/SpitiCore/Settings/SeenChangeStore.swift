import Foundation

public struct SeenNoteFingerprint: Equatable {
    public let noteID: String
    public let path: String
    public let remoteVersion: String
    public let contentHash: String

    public init(
        noteID: String,
        path: String,
        remoteVersion: String,
        contentHash: String
    ) {
        self.noteID = noteID
        self.path = path
        self.remoteVersion = remoteVersion
        self.contentHash = contentHash
    }
}

public struct SeenEntry: Codable, Equatable {
    public var remoteVersion: String
    public var contentHash: String

    public init(
        remoteVersion: String,
        contentHash: String
    ) {
        self.remoteVersion = remoteVersion
        self.contentHash = contentHash
    }
}

public struct SeenChangeSnapshot: Codable, Equatable {
    public static let currentVersion = 1

    public var version: Int = Self.currentVersion
    public var bootstrapped: Bool = false
    public var seenByNoteID: [String: SeenEntry] = [:]
    public var carriedUnseenNoteIDs: Set<String> = []

    public init(
        version: Int = Self.currentVersion,
        bootstrapped: Bool = false,
        seenByNoteID: [String: SeenEntry] = [:],
        carriedUnseenNoteIDs: Set<String> = []
    ) {
        self.version = version
        self.bootstrapped = bootstrapped
        self.seenByNoteID = seenByNoteID
        self.carriedUnseenNoteIDs = carriedUnseenNoteIDs
    }
}

/// Manages strictly local per-device, per-group seen watermarks persisted atomically
/// alongside `workspace.sqlite` in `<rootDirectory>/seen-versions.json`.
public final class SeenChangeStore {
    private let fileURL: URL
    private(set) var snapshot: SeenChangeSnapshot

    public init(rootDirectory: URL) {
        self.fileURL = rootDirectory.appendingPathComponent("seen-versions.json", isDirectory: false)
        self.snapshot = Self.load(from: fileURL)
    }

    /// Reconciles the current catalog of notes against local seen state.
    /// Returns the set of lowercased normalized paths that have unseen collaborator changes.
    @discardableResult
    public func reconcile(
        notes: [SeenNoteFingerprint],
        isInitialSyncComplete: Bool,
        isDownloadingMissing: Bool = false
    ) -> Set<String> {
        var updated = snapshot

        if !updated.bootstrapped {
            guard isInitialSyncComplete else {
                return []
            }
            updated.seenByNoteID = Dictionary(
                notes.filter { !$0.noteID.isEmpty }.map { note in
                    (
                        note.noteID,
                        SeenEntry(remoteVersion: note.remoteVersion, contentHash: note.contentHash)
                    )
                },
                uniquingKeysWith: { _, latest in latest }
            )
            updated.carriedUnseenNoteIDs = []
            updated.bootstrapped = true
            persistIfChanged(updated)
            return []
        }

        let activeIDs = Set(notes.map(\.noteID))

        // Detect unchanged remote moves: a previously seen non-empty note disappeared from
        // the catalog while a brand-new note_id appeared with the exact same content_hash.
        let emptyBlake3 = "af1349b9f5f9a1a6a0404dea36dcc9499bcb25c9adc112b7cc9a93cae41f3262"
        var disappearedSeenHashCounts: [String: Int] = [:]
        for (noteID, entry) in updated.seenByNoteID where !activeIDs.contains(noteID) {
            if !updated.carriedUnseenNoteIDs.contains(noteID),
               !entry.contentHash.isEmpty,
               entry.contentHash != emptyBlake3 {
                disappearedSeenHashCounts[entry.contentHash, default: 0] += 1
            }
        }

        for note in notes where updated.seenByNoteID[note.noteID] == nil {
            if let remaining = disappearedSeenHashCounts[note.contentHash], remaining > 0 {
                disappearedSeenHashCounts[note.contentHash] = remaining - 1
                updated.seenByNoteID[note.noteID] = SeenEntry(
                    remoteVersion: note.remoteVersion,
                    contentHash: note.contentHash
                )
            }
        }

        // Prune tombstoned/deleted note IDs after move transfer, unless notes are still
        // downloading (an incomplete catalog must not evict seen watermarks).
        if !isDownloadingMissing {
            updated.seenByNoteID = updated.seenByNoteID.filter { activeIDs.contains($0.key) }
            updated.carriedUnseenNoteIDs = updated.carriedUnseenNoteIDs.intersection(activeIDs)
        }

        persistIfChanged(updated)
        return unseenPaths(for: notes)
    }

    /// Pure classification of which notes are currently unseen.
    public func unseenPaths(for notes: [SeenNoteFingerprint]) -> Set<String> {
        guard snapshot.bootstrapped else { return [] }
        var result = Set<String>()
        for note in notes {
            if isUnseen(note) {
                result.insert(note.path.lowercased())
            }
        }
        return result
    }

    public func isUnseen(_ note: SeenNoteFingerprint) -> Bool {
        guard snapshot.bootstrapped else { return false }
        if snapshot.carriedUnseenNoteIDs.contains(note.noteID) {
            return true
        }
        if note.remoteVersion.isEmpty {
            return false
        }
        return snapshot.seenByNoteID[note.noteID]?.remoteVersion != note.remoteVersion
    }

    /// Marks one or more notes seen at their current remote version. Idempotent.
    @discardableResult
    public func markSeen(_ notes: [SeenNoteFingerprint]) -> Bool {
        guard snapshot.bootstrapped, !notes.isEmpty else { return false }
        var updated = snapshot
        for note in notes {
            updated.carriedUnseenNoteIDs.remove(note.noteID)
            updated.seenByNoteID[note.noteID] = SeenEntry(
                remoteVersion: note.remoteVersion,
                contentHash: note.contentHash
            )
        }
        return persistIfChanged(updated)
    }

    /// Transfers seen/unseen state across a local `WorkspaceStore.moveNode` where
    /// `Catalog` allocates a brand-new `note_id` for the destination path.
    public func recordLocalMove(
        oldNoteID: String?,
        wasUnseen: Bool,
        newNote: SeenNoteFingerprint
    ) {
        guard snapshot.bootstrapped else { return }
        var updated = snapshot
        if let oldNoteID {
            updated.seenByNoteID.removeValue(forKey: oldNoteID)
            updated.carriedUnseenNoteIDs.remove(oldNoteID)
        }
        if wasUnseen {
            updated.carriedUnseenNoteIDs.insert(newNote.noteID)
        } else {
            updated.carriedUnseenNoteIDs.remove(newNote.noteID)
            updated.seenByNoteID[newNote.noteID] = SeenEntry(
                remoteVersion: newNote.remoteVersion,
                contentHash: newNote.contentHash
            )
        }
        persistIfChanged(updated)
    }

    @discardableResult
    private func persistIfChanged(_ next: SeenChangeSnapshot) -> Bool {
        guard next != snapshot else { return false }
        snapshot = next
        Self.save(next, to: fileURL)
        return true
    }

    private static func load(from url: URL) -> SeenChangeSnapshot {
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode(SeenChangeSnapshot.self, from: data),
              decoded.version == SeenChangeSnapshot.currentVersion else {
            return SeenChangeSnapshot()
        }
        return decoded
    }

    private static func save(_ snapshot: SeenChangeSnapshot, to url: URL) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(snapshot) else { return }
        try? data.write(to: url, options: [.atomic, .completeFileProtection])
    }
}
