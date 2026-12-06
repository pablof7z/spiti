import Combine
import Foundation
import NotesPeer

@MainActor
final class WorkspaceSyncCoordinator: ObservableObject {
    enum Status: Equatable {
        case localOnly, waiting, synced, approvalRequired
    }

    @Published private(set) var status: Status
    @Published private(set) var collaborators: [PeerPresence] = []
    let store: WorkspaceStore
    let sharingEnabled: Bool
    private var active = false
    private var running: Task<Void, Never>?
    private var wakeup: AsyncStream<Void>.Continuation?
    private var openPath: String?
    private var editing = false

    init(store: WorkspaceStore, sharingEnabled: Bool) {
        self.store = store
        self.sharingEnabled = sharingEnabled && store.notes != nil
        self.status = self.sharingEnabled ? .waiting : .localOnly
        store.didSave = { [weak self] in self?.wakeup?.yield(()) }
    }

    var canIssueInvite: Bool {
        sharingEnabled && status != .approvalRequired && store.roster?.currentMember != nil
    }

    func enroll(_ invite: NotesInvite) async throws {
        guard sharingEnabled, let notes = store.notes else { throw WorkspaceError.InvalidInvite }
        #if HOUSEHOLD_STAGING || (DEBUG && targetEnvironment(simulator))
        let staging = true
        #else
        let staging = false
        #endif
        #if DEBUG && targetEnvironment(simulator)
        let localFixture = true
        #else
        let localFixture = false
        #endif
        try await notes.enroll(token: invite.token, staging: staging, localFixture: localFixture)
        try store.reload()
        if store.displayName.isEmpty, let name = store.roster?.currentMember?.name {
            try? store.setDisplayName(name)
        }
        restart()
    }

    func issueInvite(name: String) throws -> URL {
        guard sharingEnabled, let notes = store.notes else { throw WorkspaceError.ApprovalRequired }
        return try NotesInvite(token: notes.issueInvite(name: name)).link
    }

    func setActive(_ active: Bool) {
        guard active != self.active else { return }
        self.active = active
        restart()
        if !active, let notes = store.notes {
            collaborators = []
            Task { [weak self] in
                guard self?.active != true else { return }
                await notes.pause()
            }
        }
    }

    func showNote(_ path: String, editing: Bool) {
        openPath = path
        self.editing = editing
        refreshActivity()
        wakeup?.yield(())
    }

    func hideNote(_ path: String) {
        guard openPath == path else { return }
        openPath = nil
        collaborators = []
        refreshActivity()
    }

    private func refreshActivity() {
        store.notes?.setOpenNote(path: active ? openPath : nil, name: store.displayName, editing: editing)
    }

    private func restart() {
        running?.cancel()
        wakeup?.finish()
        refreshActivity()
        guard sharingEnabled, active, let notes = store.notes, store.roster?.currentMember != nil else { return }
        let (events, continuation) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        wakeup = continuation
        running = Task { [weak self] in
            let timer = Task {
                while !Task.isCancelled {
                    try await Task.sleep(for: .seconds(2))
                    continuation.yield(())
                }
            }
            defer { timer.cancel() }
            continuation.yield(())
            for await _ in events {
                guard let self, !Task.isCancelled else { break }
                self.refreshActivity()
                do {
                    try await notes.synchronize()
                    try Task.checkCancellation()
                    try self.store.reload()
                    self.status = self.store.hasPendingChanges ? .waiting : .synced
                } catch WorkspaceError.ApprovalRequired {
                    self.status = .approvalRequired
                    self.collaborators = []
                    break
                } catch {
                    if Task.isCancelled { break }
                    try? self.store.reload()
                    self.status = .waiting
                }
                let peers = notes.collaborators()
                if self.collaborators != peers { self.collaborators = peers }
            }
        }
    }
}
