import Combine
import Foundation

@MainActor
final class SyncCoordinator: ObservableObject {
    enum Status: Equatable {
        case waiting, synced, approvalRequired, localOnly, requestTooLarge, invalidRequest, incompatibleState

        var label: String {
            switch self {
            case .waiting: return "Waiting to sync"
            case .synced: return "Up to date"
            case .approvalRequired: return "Device approval required"
            case .localOnly: return "Notes stay on this device"
            case .requestTooLarge: return "Note too large to sync. Shorten it to retry."
            case .invalidRequest: return "Change couldn't sync. Edit the note to retry."
            case .incompatibleState: return "Sync paused. Your draft is saved on this device."
            }
        }
    }

    @Published private(set) var status: Status = .waiting
    let store: NoteStore
    private let send: @MainActor (Mutation?, UUID?) async throws -> Exchange
    private let enabled: Bool
    private var active = false
    private var request: Task<Void, Never>?
    private var timer: Task<Void, Never>?
    private var failures = 0
    private var required: (noteID: UUID, revision: Int)?
    private var composingNoteID: UUID?
    private var liveWriter: (noteID: UUID, writeID: UUID)?

    init(store: NoteStore, enabled: Bool = true, send: @escaping @MainActor (Mutation?, UUID?) async throws -> Exchange) {
        self.store = store
        self.enabled = enabled
        self.send = send
        if !enabled { status = .localOnly }
        store.didSave = { [weak self] in self?.kick() }
    }

    func setActive(_ active: Bool) {
        self.active = active
        if active {
            kick()
        } else {
            timer?.cancel()
            request?.cancel()
        }
    }

    func credentialChanged() {
        required = nil
        liveWriter = nil
        request?.cancel()
        failures = 0
        status = enabled ? .waiting : .localOnly
        kick()
    }

    func requireRevision(_ revision: Int, noteID: UUID) {
        guard revision > (store.note(noteID)?.revision ?? 0) else { return }
        if let required, required.noteID == noteID, required.revision >= revision { return }
        required = (noteID, revision)
        if failures == 0 { kick() }
    }

    func setLiveWriter(_ writeID: UUID?, for noteID: UUID) {
        if let writeID {
            liveWriter = (noteID, writeID)
        } else if liveWriter?.noteID == noteID {
            liveWriter = nil
        }
    }

    func endLiveEditing(_ noteID: UUID) {
        setLiveWriter(nil, for: noteID)
        if required?.noteID == noteID { required = nil }
        setComposing(false, noteID: noteID)
    }

    func setComposing(_ composing: Bool, noteID: UUID) {
        if composing {
            composingNoteID = noteID
        } else if composingNoteID == noteID {
            composingNoteID = nil
        }
    }

    func kick() {
        guard enabled, active, status != .approvalRequired, status != .incompatibleState,
              request == nil else { return }
        timer?.cancel()
        request = Task { [weak self] in await self?.runExchange() }
    }

    private func runExchange() async {
        var sent: Mutation?
        var nextDelay = 5
        defer {
            request = nil
            if active, status != .approvalRequired, status != .incompatibleState {
                schedule(after: nextDelay)
            }
        }
        do {
            try Task.checkCancellation()
            sent = try store.prepareMutation()
            let writeID = sent?.noteID == liveWriter?.noteID ? liveWriter?.writeID : nil
            let response = try await send(sent, writeID)
            // The input method still owns the old visible buffer. Let it commit locally before apply advances its base.
            while composingNoteID != nil {
                try await Task.sleep(for: .milliseconds(40))
            }
            try Task.checkCancellation()
            try store.apply(response, confirming: sent)
            failures = 0
            if store.hasBlockedChanges {
                if status != .requestTooLarge { status = .invalidRequest }
            } else {
                status = store.hasSendableChanges ? .waiting : .synced
            }
            if let hint = required, (store.note(hint.noteID)?.revision ?? 0) >= hint.revision { required = nil }
            if store.hasSendableChanges || required != nil { nextDelay = 0 }
        } catch where Task.isCancelled || error is CancellationError {
            nextDelay = 0
        } catch SyncFailure.approvalRequired {
            status = .approvalRequired
        } catch SyncFailure.incompatibleState {
            status = .incompatibleState
        } catch SyncFailure.requestTooLarge {
            reject(sent, status: .requestTooLarge)
        } catch SyncFailure.invalidRequest {
            reject(sent, status: .invalidRequest)
        } catch SyncFailure.staleReview {
            do {
                if let sent { try store.discardRejectedMutation(sent, requiresEdit: false) }
                nextDelay = 0
            } catch {}
            status = .waiting
        } catch {
            if Task.isCancelled {
                nextDelay = 0
            } else {
                status = .waiting
                failures = min(failures + 1, 4)
                nextDelay = min(1 << failures, 10)
            }
        }
    }

    private func reject(_ sent: Mutation?, status: Status) {
        do {
            if let sent { try store.discardRejectedMutation(sent, requiresEdit: true) }
            self.status = status
        } catch {
            self.status = .waiting
        }
    }

    private func schedule(after seconds: Int) {
        timer?.cancel()
        timer = Task { [weak self] in
            do {
                try await Task.sleep(for: .seconds(seconds))
                self?.kick()
            } catch {}
        }
    }
}
