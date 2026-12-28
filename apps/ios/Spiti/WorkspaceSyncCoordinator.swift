import Combine
import Foundation
import NotesPeer
import Observation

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
@Observable
final class WorkspaceSyncStatusModel {
    private(set) var status: WorkspaceSyncCoordinator.Status

    init(status: WorkspaceSyncCoordinator.Status) {
        self.status = status
    }

    func update(_ next: WorkspaceSyncCoordinator.Status) {
        if status != next {
            status = next
        }
    }
}

@MainActor
@Observable
final class WorkspacePresenceState {
    var openPath: String?
    var collaborators: [PeerPresence] = []
    var liveMarkers: [LiveCollaboratorMarker] = []
    var liveHighlights: [AuthoredRange] = []
}

@MainActor
final class WorkspaceSyncCoordinator {
    enum Status: Equatable {
        case localOnly, waiting, synced, approvalRequired
    }

    let syncStatus: WorkspaceSyncStatusModel
    let presence = WorkspacePresenceState()
    var status: Status { syncStatus.status }
    var collaborators: [PeerPresence] { presence.collaborators }
    var liveMarkers: [LiveCollaboratorMarker] { presence.liveMarkers }
    var liveHighlights: [AuthoredRange] { presence.liveHighlights }
    let store: WorkspaceStore
    let sharingEnabled: Bool
    let download = WorkspaceDownload()
    var didUpdateProfile: ((UserProfile) -> Void)?
    private var active = false
    private var running: Task<Void, Never>?
    private var pausing: Task<Void, Never>?
    private var presenceUpdates: Task<Void, Never>?
    private var groupPresenceUpdates: Task<Void, Never>?
    var openPath: String? { presence.openPath }
    private var editing = false
    private var selectionRange: Range<Int>?
    private var highlightsState = LiveEditHighlights()
    private var lastPeerSelection: [String: (Range<Int>, ContinuousClock.Instant)] = [:]
    private let clock = ContinuousClock()
    private var reviewOverridePath: String?

    init(store: WorkspaceStore, sharingEnabled: Bool) {
        self.store = store
        self.sharingEnabled = sharingEnabled
        self.syncStatus = WorkspaceSyncStatusModel(status: sharingEnabled ? .waiting : .localOnly)
        store.viewedNoteForChanges = { [weak self] in self?.openPath }
        store.didReloadFromRemote = { [weak self] previous, updated, changes in
            self?.handleRemoteReload(previous: previous, updated: updated, changes: changes)
        }
        store.didReconcileExternalEdit = { [weak self] in
            self?.store.notes.nudgeSync()
        }
    }

    deinit {
        running?.cancel()
        presenceUpdates?.cancel()
        groupPresenceUpdates?.cancel()
    }

    var canIssueInvite: Bool {
        sharingEnabled && status != .approvalRequired && store.roster?.currentMember != nil
    }

    var canRenameGroup: Bool {
        sharingEnabled && isLinked && status != .approvalRequired
    }

    var isLinked: Bool {
        store.groupName != nil
    }

    var needsOnboarding: Bool {
        !ProcessInfo.isBenchmarkIsolated && sharingEnabled && !isLinked && store.folder == nil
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

    func stampDeviceMetadata(_ identity: DeviceIdentity) {
        guard isLinked else { return }
        try? store.notes.setDeviceMetadata(
            deviceId: identity.deviceID.uuidString.lowercased(),
            deviceName: identity.deviceName,
            deviceClass: identity.deviceClass
        )
    }

    func createGroup(name: String, displayName: String) throws {
        let notes = store.notes
        try store.setDisplayName(displayName)
        try notes.createGroup(name: name, displayName: store.displayName, localFixture: localFixture)
        if let avatarData = store.avatarData {
            try notes.setAvatar(bytes: avatarData)
        }
        try store.reload()
    }

    func enroll(_ invite: NotesInvite) async throws {
        guard sharingEnabled else { throw WorkspaceError.InvalidInvite }
        let notes = store.notes
        try await notes.enroll(token: invite.token, localFixture: localFixture)
        try store.reload()
        store.reconcileProfileWithGroupRoster()
        restart()
    }

    func issueInvite(name: String) throws -> URL {
        let invite = try NotesInvite(token: store.notes.issueInvite(name: name))
        try store.reload()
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
        if isLinked {
            try store.notes.setDisplayName(name: trimmed)
            try store.notes.setAvatar(bytes: avatarData)
        }
        try store.setProfile(displayName: trimmed, avatarData: avatarData)
        if isLinked {
            try store.reload()
        }
        refreshActivity()
        didUpdateProfile?(UserProfile(displayName: store.displayName, avatarData: store.avatarData))
    }

    func renameGroup(_ name: String) throws {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.utf8.count <= NotesInvite.maxNameUTF8Bytes else {
            throw CocoaError(.validationMissingMandatoryProperty)
        }
        guard canRenameGroup else {
            throw WorkspaceError.ApprovalRequired
        }
        try store.notes.renameGroup(name: trimmed)
        try store.reload()
    }

    func setAutoHideProperties(_ keys: [String]) throws {
        guard canRenameGroup else {
            throw WorkspaceError.ApprovalRequired
        }
        try store.notes.setAutoHideProperties(keys: keys)
        try store.reload()
        store.notes.nudgeSync()
    }

    func removeMember(personID: String) throws {
        guard canRenameGroup else {
            throw WorkspaceError.ApprovalRequired
        }
        try store.notes.removeMember(personId: personID)
        try store.reload()
        store.notes.nudgeSync()
    }

    func setMemberHidden(personID: String, hidden: Bool) throws {
        guard canRenameGroup else {
            throw WorkspaceError.ApprovalRequired
        }
        try store.notes.setMemberHidden(personId: personID, hidden: hidden)
        try store.reload()
        store.notes.nudgeSync()
    }

    private func commitSharedPathSettingsUpdate(_ update: (directoryPath: String, node: SettingsNode?)) throws {
        if isLinked && !canRenameGroup {
            throw WorkspaceError.ApprovalRequired
        }
        try PathSettingsBridge.save(
            path: update.directoryPath,
            node: update.node,
            to: store.notes
        )
        try store.reload()
        if isLinked {
            store.notes.nudgeSync()
        }
    }

    func setSharedPathFont(_ font: FontSetting, for target: SettingsPathTarget) throws {
        let update = LayeredSettingsResolver.updatedSharedDirectoryNodeForFont(
            font,
            target: target,
            shared: store.sharedPathSettings
        )
        try commitSharedPathSettingsUpdate(update)
    }

    func setSharedPathHeadingFont(_ font: HeadingFontSetting, for target: SettingsPathTarget) throws {
        let update = LayeredSettingsResolver.updatedSharedDirectoryNodeForHeadingFont(
            font,
            target: target,
            shared: store.sharedPathSettings
        )
        try commitSharedPathSettingsUpdate(update)
    }

    func setSharedPathFontSize(_ size: FontSizeSetting, for target: SettingsPathTarget) throws {
        let update = LayeredSettingsResolver.updatedSharedDirectoryNodeForFontSize(
            size,
            target: target,
            shared: store.sharedPathSettings
        )
        try commitSharedPathSettingsUpdate(update)
    }

    func setSharedPathHidden(_ hidden: Bool, for target: SettingsPathTarget) throws {
        guard let update = LayeredSettingsResolver.updatedSharedDirectoryNodeForHidden(
            hidden,
            target: target,
            shared: store.sharedPathSettings
        ) else {
            return
        }
        try commitSharedPathSettingsUpdate(update)
    }

    func setSharedPathFolderSort(_ sort: SortSpec, for target: SettingsPathTarget) throws {
        if isLinked && !canRenameGroup {
            throw WorkspaceError.ApprovalRequired
        }
        let updates = LayeredSettingsResolver.updatedSharedDirectoryNodesForFolderSort(
            sort,
            target: target,
            shared: store.sharedPathSettings
        )
        for update in updates {
            try PathSettingsBridge.save(
                path: update.directoryPath,
                node: update.node,
                to: store.notes
            )
        }
        try store.reload()
        if isLinked {
            store.notes.nudgeSync()
        }
    }

    func setSharedPathFolderCollapseWindow(_ window: FolderCollapseWindow, for target: SettingsPathTarget) throws {
        if isLinked && !canRenameGroup {
            throw WorkspaceError.ApprovalRequired
        }
        let updates = LayeredSettingsResolver.updatedSharedDirectoryNodesForFolderCollapseWindow(
            window,
            target: target,
            shared: store.sharedPathSettings
        )
        for update in updates {
            try PathSettingsBridge.save(
                path: update.directoryPath,
                node: update.node,
                to: store.notes
            )
        }
        try store.reload()
        if isLinked {
            store.notes.nudgeSync()
        }
    }

    func setSharedPathPinnedCommands(_ pins: [PathPinnedCommand], for target: SettingsPathTarget) throws {
        if isLinked && !canRenameGroup {
            throw WorkspaceError.ApprovalRequired
        }
        let updates = LayeredSettingsResolver.updatedSharedDirectoryNodesForPinnedCommands(
            pins,
            target: target,
            shared: store.sharedPathSettings
        )
        for update in updates {
            try PathSettingsBridge.save(
                path: update.directoryPath,
                node: update.node,
                to: store.notes
            )
        }
        try store.reload()
        if isLinked {
            store.notes.nudgeSync()
        }
    }

    func setActive(_ active: Bool) {
        store.setAppActive(active)
        guard active != self.active else { return }
        self.active = active
        if !active {
            let previous = pausing
            let notes = store.notes
            pausing = Task {
                await previous?.value
                await notes.pause()
            }
        }
        restart()
    }

    func showNote(_ path: String, editing: Bool, selection: Range<Int>? = nil) {
        if openPath != path {
            highlightsState.clear()
            lastPeerSelection.removeAll()
            if reviewOverridePath != path {
                presence.liveMarkers = []
                presence.liveHighlights = []
                presence.collaborators = []
            }
        }
        presence.openPath = path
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
        store.notes.updatePresenceSelection(
            start: selection.map { UInt32(clamping: $0.lowerBound) },
            end: selection.map { UInt32(clamping: $0.upperBound) }
        )
    }

    func recordLocalBodyEdit(from oldBody: String, to newBody: String, for path: String) {
        guard openPath == path, !highlightsState.ranges.isEmpty,
              let splice = TextSplice.diff(from: oldBody, to: newBody) else { return }
        highlightsState.finishPlayback()
        highlightsState.apply(splice: splice, author: nil)
        if reviewOverridePath != path, presence.liveHighlights != highlightsState.ranges {
            presence.liveHighlights = highlightsState.ranges
        }
    }

    func hideNote(_ path: String) {
        guard openPath == path else { return }
        presence.openPath = nil
        selectionRange = nil
        presence.collaborators = []
        highlightsState.clear()
        lastPeerSelection.removeAll()
        presence.liveMarkers = []
        presence.liveHighlights = []
        refreshActivity()
    }

    private func refreshActivity() {
        let start = selectionRange.map { UInt32(clamping: $0.lowerBound) }
        let end = selectionRange.map { UInt32(clamping: $0.upperBound) }
        store.notes.setOpenNote(
            path: active ? openPath : nil,
            name: store.displayName,
            editing: editing,
            selectionStart: start,
            selectionEnd: end
        )
    }

    private func handleRemoteReload(previous: [String: String], updated: [String: String], changes: [PeerNoteChange]) {
        guard let openPath, reviewOverridePath != openPath else { return }
        let oldBody = NoteDocument(previous[openPath] ?? "").body
        let newBody = NoteDocument(updated[openPath] ?? "").body
        guard let splice = TextSplice.diff(from: oldBody, to: newBody) else { return }
        // A reload can contain several authors. Walk its recorded revisions so each
        // highlight follows the change that produced it, even after presence expires.
        var body = oldBody
        if let head = changes.firstIndex(where: { $0.markdown == updated[openPath] }) {
            var tail = head
            while tail + 1 < changes.count && changes[tail].previousMarkdown != previous[openPath] {
                tail += 1
            }
            // History may coalesce rapid successive edits from one session. In
            // that case the newest entry continues from the already displayed body.
            let start = changes[tail].previousMarkdown == previous[openPath] ? tail : head
            for change in changes[head...start].reversed() {
                let next = NoteDocument(change.markdown).body
                if let delta = TextSplice.diff(from: body, to: next) {
                    let actor = LiveEditActor(change: change)
                    if let actor, !change.editTargets.isEmpty {
                        if !highlightsState.apply(targets: change.editTargets, from: body, to: next, batch: change.id, actor: actor) {
                            // Coordinates belong to another base. A broad diff could assign
                            // unchanged prose to this actor, so only remap existing marks.
                            highlightsState.finishPlayback()
                            highlightsState.apply(splice: delta, author: nil)
                        }
                    } else {
                        highlightsState.apply(splice: delta, author: actor?.name ?? change.authorName, actor: actor)
                    }
                }
                body = next
            }
        } else {
            highlightsState.apply(splice: splice, author: nil)
        }
        presence.liveHighlights = highlightsState.ranges
    }

    private func applyGroupPresence(from notes: LocalNotes) async {
        let rawNotes = await Task.detached(priority: .utility) {
            (try? notes.groupPresence()) ?? []
        }.value
        guard !Task.isCancelled else { return }
        let propertyValues = Dictionary(uniqueKeysWithValues: rawNotes.map { ($0.path, $0.properties) })
        if let roster = store.roster {
            let filtered = roster.filteredGroupPresence(rawNotes)
            store.updateGroupPresence(
                infoByPath: filtered.infoByPath,
                activeByPath: filtered.activeByPath,
                propertiesByPath: propertyValues
            )
        } else {
            var infoByPath: [String: NotePresenceInfo] = [:]
            var activeByPath: [String: [PeerPresence]] = [:]
            for note in rawNotes {
                if !note.active.isEmpty {
                    activeByPath[note.path] = note.active
                }
                if !note.active.isEmpty || note.lastSeenMs > 0 {
                    infoByPath[note.path] = NotePresenceInfo(
                        activeCount: note.active.count,
                        lastSeenAt: Date(timeIntervalSince1970: Double(note.lastSeenMs) / 1000.0)
                    )
                }
            }
            store.updateGroupPresence(infoByPath: infoByPath, activeByPath: activeByPath, propertiesByPath: propertyValues)
        }
    }

    private func applyPresence(from notes: LocalNotes) async {
        guard openPath != nil, reviewOverridePath == nil || reviewOverridePath != openPath else { return }
        let rawPeers = await Task.detached(priority: .utility) {
            notes.collaborators()
        }.value
        guard !Task.isCancelled,
              openPath != nil, reviewOverridePath == nil || reviewOverridePath != openPath else { return }
        let peers = store.roster?.deduplicatedPresence(rawPeers) ?? rawPeers
        guard presence.collaborators != peers else { return }
        presence.collaborators = peers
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
                showNameUntil: showUntil,
                actorID: peer.externalActorID
            ))
            for target in peer.editTargets.dropFirst() where target.end >= target.start {
                nextMarkers.append(LiveCollaboratorMarker(
                    endpoint: peer.endpoint, name: peer.name, editing: peer.editing,
                    range: Int(target.start)..<Int(target.end), showNameUntil: showUntil,
                    actorID: peer.externalActorID, selectionOnly: true
                ))
            }
        }
        lastPeerSelection = lastPeerSelection.filter { activeEndpoints.contains($0.key) }
        if presence.liveMarkers != nextMarkers {
            presence.liveMarkers = nextMarkers
        }
    }

    private var savedReviewMarkers: [LiveCollaboratorMarker] = []
    private var savedReviewHighlights: [AuthoredRange] = []

    private func applyReviewOverrideIfNeeded() {
        presence.liveMarkers = savedReviewMarkers
        presence.liveHighlights = savedReviewHighlights
        presence.collaborators = savedReviewMarkers.map {
            PeerPresence(
                endpoint: $0.endpoint,
                presentity: .member,
                name: $0.name,
                editing: $0.editing,
                activity: $0.editing ? .editing : .viewing,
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
        presenceUpdates?.cancel()
        groupPresenceUpdates?.cancel()
        download.clear()
        refreshActivity()
        #if DEBUG && (targetEnvironment(simulator) || targetEnvironment(macCatalyst))
        if let fixture = SpitiReviewFixtures.downloadStatus {
            download.update(receiving: fixture.isReceiving, notes: fixture.notes)
            return
        }
        #endif
        guard active, !ProcessInfo.isBenchmarkIsolated else {
            presence.collaborators = []
            presence.liveMarkers = []
            lastPeerSelection.removeAll()
            store.updateGroupPresence(infoByPath: [:], activeByPath: [:])
            return
        }
        let notes = store.notes
        let previousPause = pausing
        presenceUpdates = Task { [weak self] in
            await previousPause?.value
            guard !Task.isCancelled else { return }
            self?.refreshActivity()
            var revision: UInt64 = 0
            while !Task.isCancelled {
                await self?.applyPresence(from: notes)
                // UniFFI's suspended Rust future needs an explicit wake on cancellation.
                revision = await withTaskCancellationHandler {
                    await notes.waitForPresenceChange(after: revision)
                } onCancel: {
                    notes.interruptPresenceWait()
                }
            }
        }
        guard sharingEnabled, store.roster?.currentMember != nil else { return }
        groupPresenceUpdates = Task { [weak self] in
            await previousPause?.value
            guard !Task.isCancelled else { return }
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
            var revision: UInt64 = 0
            while !Task.isCancelled {
                await self?.applyGroupPresence(from: notes)
                revision = await withTaskCancellationHandler {
                    await notes.waitForGroupPresenceChange(after: revision)
                } onCancel: {
                    notes.interruptPresenceWait()
                }
            }
        }
        running = Task { [weak self] in
            await previousPause?.value
            guard !Task.isCancelled else { return }
            var lastDataRevision = await Task.detached(priority: .utility) { notes.syncSnapshot().dataRevision }.value
            while !Task.isCancelled {
                do {
                    try await notes.startSync()
                    break
                } catch WorkspaceError.ApprovalRequired {
                    if Task.isCancelled { return }
                    self?.handleApprovalRequired()
                    return
                } catch {
                    if Task.isCancelled { return }
                    self?.updateStatus(.waiting)
                    do { try await Task.sleep(for: .seconds(1)) } catch { return }
                }
            }
            let initialSnapshot = await Task.detached(priority: .utility) { notes.syncSnapshot() }.value
            guard !Task.isCancelled else { return }
            var lastPluginDataRevision = initialSnapshot.pluginDataRevision
            let initialPluginDelta = await Task.detached(priority: .utility) {
                try? notes.drainPluginDataChanges()
            }.value
            guard !Task.isCancelled else { return }
            if let initialPluginDelta, Self.hasPluginSyncChanges(initialPluginDelta) {
                self?.store.applyPluginSyncDelta(
                    initialPluginDelta,
                    pluginDataRevision: initialSnapshot.pluginDataRevision
                )
            }
            #if DEBUG && targetEnvironment(simulator)
            let reviewPoll = self?.localFixture == true ? Task { await IdleRenderReview.pollSync(with: notes) } : nil
            defer { reviewPoll?.cancel() }
            #endif
            var revision: UInt64 = 0
            var lastCoverageRevision: UInt64 = 0
            while !Task.isCancelled {
                guard let self else { break }
                let snapshot = await Task.detached(priority: .utility) { notes.syncSnapshot() }.value
                guard !Task.isCancelled else { break }
                if snapshot.dataRevision != lastDataRevision {
                    lastDataRevision = snapshot.dataRevision
                    lastCoverageRevision = snapshot.coverageRevision
                    MainThreadHitchWatchdog.shared.recordBreadcrumb(
                        category: "sync",
                        detail: "Applied sync rev \(snapshot.dataRevision)"
                    )
                    await self.store.reconcileFolderAsync(forceReload: true, notifyExternalEdit: false)
                    self.refreshActivity()
                } else if snapshot.coverageRevision != lastCoverageRevision {
                    lastCoverageRevision = snapshot.coverageRevision
                    await self.store.refreshPendingPathsAsync()
                }
                if snapshot.pluginDataRevision != lastPluginDataRevision {
                    lastPluginDataRevision = snapshot.pluginDataRevision
                    let pluginDelta = await Task.detached(priority: .utility) {
                        try? notes.drainPluginDataChanges()
                    }.value
                    guard !Task.isCancelled else { break }
                    if let pluginDelta, Self.hasPluginSyncChanges(pluginDelta) {
                        self.store.applyPluginSyncDelta(
                            pluginDelta,
                            pluginDataRevision: snapshot.pluginDataRevision
                        )
                    }
                }
                if self.applySyncSnapshot(snapshot) {
                    break
                }
                revision = max(revision, snapshot.revision)
                revision = await withTaskCancellationHandler {
                    await notes.waitForSyncChange(after: revision)
                } onCancel: {
                    notes.interruptSyncWait()
                }
            }
        }
    }

    private static func hasPluginSyncChanges(_ delta: FfiPluginSyncDelta) -> Bool {
        delta.fullRefresh || !delta.changedNotes.isEmpty || !delta.updatedProperties.isEmpty
    }

    private func handleApprovalRequired() {
        download.clear()
        updateStatus(.approvalRequired)
        presenceUpdates?.cancel()
        presence.collaborators = []
        presence.liveMarkers = []
        lastPeerSelection.removeAll()
    }

    /// Returns true if the sync loop should terminate (e.g. approval required).
    private func applySyncSnapshot(_ snapshot: PeerSyncSnapshot) -> Bool {
        switch snapshot.phase {
        case .approvalRequired:
            handleApprovalRequired()
            return true
        case .synced:
            updateDownload(from: snapshot)
            updateStatus(store.hasPendingChanges ? .waiting : .synced)
            return false
        case .syncing, .waiting:
            updateDownload(from: snapshot)
            updateStatus(.waiting)
            return false
        }
    }

    private func updateDownload(from snapshot: PeerSyncSnapshot) {
        if snapshot.isDownloadingMissing {
            download.update(
                receiving: true,
                notes: snapshot.download.flatMap { $0.total > 0 ? $0 : nil }
            )
        } else if let remaining = snapshot.download, remaining.received < remaining.total {
            download.update(receiving: false, notes: remaining)
        } else if snapshot.download == nil, store.paths.isEmpty, snapshot.phase != .synced {
            download.update(receiving: false, notes: nil)
        } else {
            download.clear()
        }
    }

    private func updateStatus(_ next: Status) {
        syncStatus.update(next)
    }
}
