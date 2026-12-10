import Combine
import Foundation
import NotesPeer

@MainActor
final class WorkspaceDownload: ObservableObject {
    struct Status: Equatable {
        let isReceiving: Bool
        let notes: PeerNoteDownload?
    }

    @Published private(set) var status: Status?

    func update(receiving: Bool, notes: PeerNoteDownload?) {
        set(Status(isReceiving: receiving, notes: notes))
    }

    func clear() {
        set(nil)
    }

    private func set(_ next: Status?) {
        if status != next { status = next }
    }
}

@MainActor
final class WorkspaceSyncCoordinator: ObservableObject {
    enum Status: Equatable {
        case localOnly, waiting, synced, approvalRequired
    }

    @Published private(set) var status: Status
    @Published private(set) var collaborators: [PeerPresence] = []
    @Published private(set) var liveMarkers: [LiveCollaboratorMarker] = []
    @Published private(set) var liveHighlights: [AuthoredRange] = []
    let store: WorkspaceStore
    let sharingEnabled: Bool
    let download = WorkspaceDownload()
    var didUpdateProfile: ((UserProfile) -> Void)?
    private var active = false
    private var running: Task<Void, Never>?
    private var pausing: Task<Void, Never>?
    private var presenceUpdates: Task<Void, Never>?
    private var wakeup: AsyncStream<Void>.Continuation?
    private var openPath: String?
    private var editing = false
    private var selectionRange: Range<Int>?
    private var highlightsState = LiveEditHighlights()
    private var lastPeerSelection: [String: (Range<Int>, ContinuousClock.Instant)] = [:]
    private let clock = ContinuousClock()
    private var reviewOverridePath: String?

    init(store: WorkspaceStore, sharingEnabled: Bool) {
        self.store = store
        self.sharingEnabled = sharingEnabled
        self.status = sharingEnabled ? .waiting : .localOnly
        store.didSave = { [weak self] in self?.wakeup?.yield(()) }
        store.didReloadFromRemote = { [weak self] previous, updated in
            self?.handleRemoteReload(previous: previous, updated: updated)
        }
    }

    var canIssueInvite: Bool {
        sharingEnabled && status != .approvalRequired && store.roster?.currentMember != nil
    }

    var canRenameGroup: Bool {
        sharingEnabled && isLinked && status != .approvalRequired && store.notes != nil
    }

    var isLinked: Bool {
        store.groupName != nil
    }

    func stopSharing() async {
        setActive(false)
        await pausing?.value
    }

    private var localFixture: Bool {
        #if DEBUG && (targetEnvironment(simulator) || targetEnvironment(macCatalyst))
        ProcessInfo.processInfo.environment["SPITI_PEER_REVIEW"] == "1"
        #else
        false
        #endif
    }

    func createGroup(name: String, displayName: String) throws {
        guard let notes = store.notes else { throw WorkspaceError.Save }
        try store.setDisplayName(displayName)
        try notes.createGroup(name: name, displayName: store.displayName, localFixture: localFixture)
        if let avatarData = store.avatarData {
            try notes.setAvatar(bytes: avatarData)
        }
        try store.reload()
    }

    func enroll(_ invite: NotesInvite) async throws {
        guard sharingEnabled, let notes = store.notes else { throw WorkspaceError.InvalidInvite }
        try await notes.enroll(token: invite.token, localFixture: localFixture)
        try store.reload()
        store.reconcileProfileWithGroupRoster()
        restart()
    }

    func issueInvite(name: String) throws -> URL {
        guard let notes = store.notes else { throw WorkspaceError.ApprovalRequired }
        let invite = try NotesInvite(token: notes.issueInvite(name: name))
        try store.reload()
        wakeup?.yield(())
        return invite.link
    }

    func updateDisplayName(_ name: String) throws {
        try updateProfile(displayName: name, avatarData: store.avatarData)
    }

    func updateProfile(displayName name: String, avatarData: Data?) throws {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.utf8.count <= NotesInvite.maxNameUTF8Bytes else {
            throw UserProfileError.invalidDisplayName
        }
        if let avatarData, avatarData.isEmpty || avatarData.count > UserProfile.maxAvatarBytes {
            throw UserProfileError.invalidAvatar
        }
        if isLinked, let notes = store.notes {
            try notes.setDisplayName(name: trimmed)
            try notes.setAvatar(bytes: avatarData)
        }
        try store.setProfile(displayName: trimmed, avatarData: avatarData)
        if isLinked {
            try store.reload()
            wakeup?.yield(())
        }
        refreshActivity()
        didUpdateProfile?(UserProfile(displayName: store.displayName, avatarData: store.avatarData))
    }

    func renameGroup(_ name: String) throws {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.utf8.count <= NotesInvite.maxNameUTF8Bytes else {
            throw CocoaError(.validationMissingMandatoryProperty)
        }
        guard canRenameGroup, let notes = store.notes else {
            throw WorkspaceError.ApprovalRequired
        }
        try notes.renameGroup(name: trimmed)
        try store.reload()
        wakeup?.yield(())
    }

    func setActive(_ active: Bool) {
        guard active != self.active else { return }
        self.active = active
        if !active {
            let previous = pausing
            let notes = store.notes
            pausing = Task {
                await previous?.value
                await notes?.pause()
            }
        }
        restart()
    }

    func showNote(_ path: String, editing: Bool, selection: Range<Int>? = nil) {
        if openPath != path {
            highlightsState.clear()
            lastPeerSelection.removeAll()
            if reviewOverridePath != path {
                liveMarkers = []
                liveHighlights = []
                collaborators = []
            }
        }
        openPath = path
        self.editing = editing
        self.selectionRange = selection
        if reviewOverridePath == path {
            applyReviewOverrideIfNeeded()
        }
        refreshActivity()
    }

    func updateLocalSelection(_ selection: Range<Int>?, for path: String) {
        guard openPath == path, selectionRange != selection else { return }
        selectionRange = selection
        store.notes?.updatePresenceSelection(
            start: selection.map { UInt32(clamping: $0.lowerBound) },
            end: selection.map { UInt32(clamping: $0.upperBound) }
        )
    }

    func recordLocalBodyEdit(from oldBody: String, to newBody: String, for path: String) {
        guard openPath == path, !highlightsState.ranges.isEmpty,
              let splice = TextSplice.diff(from: oldBody, to: newBody) else { return }
        highlightsState.apply(splice: splice, author: nil)
        if reviewOverridePath != path, liveHighlights != highlightsState.ranges {
            liveHighlights = highlightsState.ranges
        }
    }

    func hideNote(_ path: String) {
        guard openPath == path else { return }
        openPath = nil
        selectionRange = nil
        collaborators = []
        highlightsState.clear()
        lastPeerSelection.removeAll()
        liveMarkers = []
        liveHighlights = []
        refreshActivity()
    }

    private func refreshActivity() {
        let start = selectionRange.map { UInt32(clamping: $0.lowerBound) }
        let end = selectionRange.map { UInt32(clamping: $0.upperBound) }
        store.notes?.setOpenNote(
            path: active ? openPath : nil,
            name: store.displayName,
            editing: editing,
            selectionStart: start,
            selectionEnd: end
        )
    }

    private func handleRemoteReload(previous: [String: String], updated: [String: String]) {
        guard let openPath, reviewOverridePath != openPath else { return }
        let oldBody = NoteDocument(previous[openPath] ?? "").body
        let newBody = NoteDocument(updated[openPath] ?? "").body
        guard let splice = TextSplice.diff(from: oldBody, to: newBody) else { return }
        let activeAuthor = collaborators.first(where: \.editing)?.name ?? collaborators.first?.name
        highlightsState.apply(splice: splice, author: activeAuthor)
        liveHighlights = highlightsState.ranges
    }

    private func applyPresence(from notes: LocalNotes) {
        guard openPath != nil, reviewOverridePath == nil || reviewOverridePath != openPath else { return }
        let peers = notes.collaborators()
        guard collaborators != peers else { return }
        collaborators = peers
        updateLiveMarkers(from: peers)
    }

    private func updateLiveMarkers(from peers: [PeerPresence]) {
        let now = clock.now
        var nextMarkers: [LiveCollaboratorMarker] = []
        var activeEndpoints = Set<String>()
        for peer in peers {
            activeEndpoints.insert(peer.endpoint)
            guard let start = peer.selectionStart else { continue }
            let lower = Int(start)
            let upper = Int(peer.selectionEnd ?? start)
            let range = min(lower, upper)..<max(lower, upper)
            let showUntil: ContinuousClock.Instant
            if let prev = lastPeerSelection[peer.endpoint] {
                showUntil = (prev.0 != range || peer.editing) ? (now + .seconds(3)) : prev.1
            } else {
                showUntil = now + .seconds(3)
            }
            lastPeerSelection[peer.endpoint] = (range, showUntil)
            nextMarkers.append(LiveCollaboratorMarker(
                endpoint: peer.endpoint,
                name: peer.name,
                editing: peer.editing,
                range: range,
                showNameUntil: showUntil
            ))
        }
        lastPeerSelection = lastPeerSelection.filter { activeEndpoints.contains($0.key) }
        if liveMarkers != nextMarkers {
            liveMarkers = nextMarkers
        }
    }

    private var savedReviewMarkers: [LiveCollaboratorMarker] = []
    private var savedReviewHighlights: [AuthoredRange] = []

    private func applyReviewOverrideIfNeeded() {
        liveMarkers = savedReviewMarkers
        liveHighlights = savedReviewHighlights
        collaborators = savedReviewMarkers.map {
            PeerPresence(
                endpoint: $0.endpoint,
                name: $0.name,
                editing: $0.editing,
                selectionStart: UInt32($0.range.lowerBound),
                selectionEnd: UInt32($0.range.upperBound)
            )
        }
    }

    #if DEBUG && (targetEnvironment(simulator) || targetEnvironment(macCatalyst))
    func setReviewLivePresence(path: String, markers: [LiveCollaboratorMarker], highlights: [AuthoredRange]) {
        reviewOverridePath = path
        savedReviewMarkers = markers
        savedReviewHighlights = highlights
        if openPath == path {
            applyReviewOverrideIfNeeded()
        }
    }
    #endif

    private func restart() {
        running?.cancel()
        wakeup?.finish()
        presenceUpdates?.cancel()
        download.clear()
        refreshActivity()
        guard sharingEnabled, active, let notes = store.notes, store.roster?.currentMember != nil else {
            collaborators = []
            liveMarkers = []
            lastPeerSelection.removeAll()
            return
        }
        let previousPause = pausing
        presenceUpdates = Task { [weak self] in
            await previousPause?.value
            guard !Task.isCancelled else { return }
            self?.refreshActivity()
            var revision: UInt64 = 0
            while !Task.isCancelled {
                do {
                    try await notes.startPresence()
                    break
                } catch WorkspaceError.ApprovalRequired {
                    return
                } catch {
                    do { try await Task.sleep(for: .seconds(1)) } catch { return }
                }
            }
            while !Task.isCancelled {
                self?.applyPresence(from: notes)
                // UniFFI's suspended Rust future needs an explicit wake on cancellation.
                revision = await withTaskCancellationHandler {
                    await notes.waitForPresenceChange(after: revision)
                } onCancel: {
                    notes.interruptPresenceWait()
                }
            }
        }
        let (events, continuation) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        wakeup = continuation
        running = Task { [weak self] in
            await previousPause?.value
            guard !Task.isCancelled else { return }
            let timer = Task {
                while !Task.isCancelled {
                    let interval: Duration = (self?.editing == true || !(self?.collaborators.isEmpty ?? true))
                        ? .seconds(1)
                        : .seconds(2)
                    try await Task.sleep(for: interval)
                    continuation.yield(())
                }
            }
            defer { timer.cancel() }
            continuation.yield(())
            for await _ in events {
                guard let self, !Task.isCancelled else { break }
                self.refreshActivity()
                do {
                    try await self.synchronize(notes)
                    try Task.checkCancellation()
                    try self.store.reload()
                    #if DEBUG && targetEnvironment(simulator)
                    IdleRenderReview.record("sync-completed")
                    #endif
                    self.refreshActivity()
                    let remaining = try? notes.noteDownload()
                    if let remaining, remaining.received < remaining.total {
                        self.download.update(receiving: false, notes: remaining)
                        self.updateStatus(.waiting)
                    } else {
                        self.download.clear()
                        self.updateStatus(self.store.hasPendingChanges ? .waiting : .synced)
                    }
                } catch WorkspaceError.ApprovalRequired {
                    if Task.isCancelled { break }
                    self.download.clear()
                    self.updateStatus(.approvalRequired)
                    self.presenceUpdates?.cancel()
                    self.collaborators = []
                    self.liveMarkers = []
                    self.lastPeerSelection.removeAll()
                    break
                } catch {
                    if Task.isCancelled { break }
                    try? self.store.reload()
                    let remaining = try? notes.noteDownload()
                    if remaining.map({ $0.received < $0.total }) ?? self.store.paths.isEmpty {
                        self.download.update(receiving: false, notes: remaining)
                    } else {
                        self.download.clear()
                    }
                    self.updateStatus(.waiting)
                }
            }
        }
    }

    private func synchronize(_ notes: LocalNotes) async throws {
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask { try await notes.synchronize() }
            group.addTask { await self.observeDownload(notes) }
            defer { group.cancelAll() }
            _ = try await group.next()
        }
    }

    private func observeDownload(_ notes: LocalNotes) async {
        let started = clock.now
        var publishedCount = UInt64(store.paths.count)
        var sawMissingNotes = false
        while !Task.isCancelled {
            do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
            guard !Task.isCancelled else { return }
            let snapshot = try? notes.noteDownload()
            if let snapshot, snapshot.received != publishedCount {
                do {
                    try store.reload()
                    publishedCount = snapshot.received
                } catch {
                    continue
                }
            }
            sawMissingNotes = sawMissingNotes || (snapshot.map { $0.received < $0.total } ?? store.paths.isEmpty)
            if started.duration(to: clock.now) >= .seconds(1), sawMissingNotes || store.hasPendingChanges {
                download.update(receiving: true, notes: snapshot.flatMap { $0.total > 0 ? $0 : nil })
            }
        }
    }

    private func updateStatus(_ next: Status) {
        guard status != next else { return }
        status = next
    }
}
