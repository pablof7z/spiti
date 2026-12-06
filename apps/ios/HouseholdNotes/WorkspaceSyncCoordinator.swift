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
        self.sharingEnabled = sharingEnabled
        self.status = sharingEnabled ? .waiting : .localOnly
        store.didSave = { [weak self] in self?.wakeup?.yield(()) }
    }

    var canIssueInvite: Bool {
        sharingEnabled && status != .approvalRequired && store.roster?.currentMember != nil
    }

    var isLinked: Bool {
        store.groupName != nil
    }

    func stopSharing() async {
        active = false
        restart()
        collaborators = []
        await store.notes.pause()
    }

    private var staging: Bool {
        #if HOUSEHOLD_STAGING || (DEBUG && targetEnvironment(simulator))
        true
        #else
        false
        #endif
    }

    private var localFixture: Bool {
        #if DEBUG && targetEnvironment(simulator)
        ProcessInfo.processInfo.environment["HOUSEHOLD_NOTES_PEER_REVIEW"] == "1"
        #else
        false
        #endif
    }

    func createGroup(name: String, displayName: String) throws {
        try store.setDisplayName(displayName)
        try store.notes.createGroup(name: name, displayName: store.displayName, staging: staging, localFixture: localFixture)
        try store.reload()
    }

    func enroll(_ invite: NotesInvite) async throws {
        guard sharingEnabled else { throw WorkspaceError.InvalidInvite }
        try await store.notes.enroll(token: invite.token, staging: staging, localFixture: localFixture)
        try store.reload()
        if store.displayName.isEmpty, let name = store.roster?.currentMember?.name {
            try? store.setDisplayName(name)
        }
        restart()
    }

    func issueInvite(name: String) throws -> URL {
        let invite = try NotesInvite(token: store.notes.issueInvite(name: name))
        try store.reload()
        wakeup?.yield(())
        return invite.link
    }

    func setActive(_ active: Bool) {
        guard active != self.active else { return }
        self.active = active
        restart()
        if !active {
            collaborators = []
            Task { [weak self] in
                guard let self, !self.active else { return }
                await self.store.notes.pause()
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
        store.notes.setOpenNote(path: active ? openPath : nil, name: store.displayName, editing: editing)
    }

    private func restart() {
        running?.cancel()
        wakeup?.finish()
        refreshActivity()
        guard sharingEnabled, active, store.roster?.currentMember != nil else { return }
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
                    try await self.store.notes.synchronize()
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
                let peers = self.store.notes.collaborators()
                if self.collaborators != peers { self.collaborators = peers }
            }
        }
    }
}
