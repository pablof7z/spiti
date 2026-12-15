import NotesPeer
import SwiftUI

private enum AppLoadState {
    case loading
    case ready(WorkspaceSyncCoordinator)
    case failed
}

#if DEBUG && (targetEnvironment(simulator) || targetEnvironment(macCatalyst))
private enum UIReviewScenario: String {
    case inviteWelcome = "invite-welcome"
    case shareInvite = "share-invite"
    case saveFailure = "save-failure"
    case sampleWorkspace = "sample-workspace"
    case checklistQuickAdd = "checklist-quick-add"
    case sidebarShowcase = "sidebar-showcase"
    case sidebarTitleLayout = "sidebar-title-layout"
    case onboarding = "onboarding"
    case linkedSettings = "linked-settings"
    case todosShowcase = "todos-showcase"
    case todoHierarchy = "todo-hierarchy"
    case fileCardsShowcase = "file-cards-showcase"
    case unifiedHomeShowcase = "unified-home-showcase"
    case changesShowcase = "changes-showcase"
    case calendarShowcase = "calendar-showcase"
    case noteImageDisplay = "note-image-display"
    case linkedNoteRendering = "linked-note-rendering"
    case multiHouseholdShowcase = "multi-household-showcase"
    case agentShowcase = "agent-showcase"
    case gfmShowcase = "gfm-showcase"
    case wysiwygMarkdown = "wysiwyg-markdown"
    case linkListShowcase = "link-list-showcase"
}

private final class ShowcaseAgentBackend: AgentBackend {
    private let lock = NSLock()
    private let groupID: UUID
    private var sessions: [AgentSessionSummary]
    private var transcripts: [UUID: [AgentTranscriptItem]]

    init(groupID: UUID) {
        self.groupID = groupID
        let s1 = UUID(uuidString: "11111111-1111-1111-1111-111111111111")!
        let s2 = UUID(uuidString: "22222222-2222-2222-2222-222222222222")!
        let now = Date()
        self.sessions = [
            AgentSessionSummary(
                id: s1,
                groupID: groupID,
                title: "Kitchen tile research",
                status: .idle,
                lastMessagePreview: "Updated projects/kitchen.md with 3 porcelain tile options.",
                sourceChannels: ["app", "telegram"],
                createdAt: now.addingTimeInterval(-3600),
                updatedAt: now.addingTimeInterval(-300)
            ),
            AgentSessionSummary(
                id: s2,
                groupID: groupID,
                title: "Summer Crete itinerary",
                status: .idle,
                lastMessagePreview: "Drafted flight and ferry times in trips/crete.md.",
                sourceChannels: ["app"],
                createdAt: now.addingTimeInterval(-7200),
                updatedAt: now.addingTimeInterval(-1800)
            ),
        ]
        self.transcripts = [
            s1: [
                AgentTranscriptItem(
                    id: "u1",
                    turnID: "t1",
                    role: .user,
                    text: "Compare porcelain vs ceramic tiles under €40/m² and add the top picks to Kitchen.",
                    timestamp: now.addingTimeInterval(-400)
                ),
                AgentTranscriptItem(
                    id: "a1",
                    turnID: "t1",
                    role: .assistant,
                    text: "I researched 3 durable porcelain options under €40/m² and added a comparison table to your Kitchen note.",
                    activities: [
                        AgentActivityItem(id: "act1", kind: .webSearch, label: "Searched tile durability & EU pricing", notePath: nil, state: .done),
                        AgentActivityItem(id: "act2", kind: .editingNote, label: "Updated projects/kitchen.md", notePath: "projects/kitchen.md", state: .done),
                    ],
                    editedPaths: ["projects/kitchen.md"],
                    status: .completed,
                    timestamp: now.addingTimeInterval(-300)
                ),
            ],
            s2: [
                AgentTranscriptItem(
                    id: "u2",
                    turnID: "t2",
                    role: .user,
                    text: "Check July ferry schedules to Chania.",
                    timestamp: now.addingTimeInterval(-1900)
                ),
                AgentTranscriptItem(
                    id: "a2",
                    turnID: "t2",
                    role: .assistant,
                    text: "Overnight ferries depart Piraeus at 21:00 and arrive in Chania at 06:30.",
                    status: .completed,
                    timestamp: now.addingTimeInterval(-1800)
                ),
            ],
        ]
    }

    func fetchStatus(groupID: UUID) async throws -> AgentServerStatus {
        AgentServerStatus(groupID: groupID, available: true, paused: false, memberID: "alex", memberName: "Alex")
    }

    func listSessions(groupID: UUID) async throws -> [AgentSessionSummary] {
        lock.withLock { sessions }
    }

    func createSession(groupID: UUID, title: String?) async throws -> AgentSessionSummary {
        let summary = AgentSessionSummary(
            id: UUID(),
            groupID: groupID,
            title: title?.isEmpty == false ? title! : "New session",
            status: .idle,
            sourceChannels: ["app"]
        )
        lock.withLock {
            sessions.insert(summary, at: 0)
            transcripts[summary.id] = []
        }
        return summary
    }

    func fetchSessionDetail(groupID: UUID, sessionID: UUID) async throws -> AgentSessionDetail {
        lock.withLock {
            let session = sessions.first(where: { $0.id == sessionID }) ?? sessions[0]
            return AgentSessionDetail(session: session, transcript: transcripts[sessionID] ?? [], lastEventSeq: 2)
        }
    }

    func renameSession(groupID: UUID, sessionID: UUID, title: String) async throws -> AgentSessionSummary {
        lock.withLock {
            if let idx = sessions.firstIndex(where: { $0.id == sessionID }) {
                sessions[idx].title = title
                return sessions[idx]
            }
            return sessions[0]
        }
    }

    func deleteSession(groupID: UUID, sessionID: UUID) async throws {
        lock.withLock {
            sessions.removeAll { $0.id == sessionID }
            transcripts.removeValue(forKey: sessionID)
        }
    }

    func sendMessage(groupID: UUID, sessionID: UUID, clientMessageID: String, text: String) async throws -> AgentSendResult {
        AgentSendResult(turnID: "turn-\(clientMessageID)", status: .streaming, sessionID: sessionID, deduplicated: false)
    }

    func stopTurn(groupID: UUID, sessionID: UUID) async throws {}

    func streamEvents(groupID: UUID, sessionID: UUID, afterSeq: Int) -> AsyncThrowingStream<AgentStreamEvent, Error> {
        AsyncThrowingStream { continuation in
            continuation.yield(.textDelta(seq: afterSeq + 1, turnID: "live", delta: "Done — updated the household note."))
            continuation.yield(.noteLink(seq: afterSeq + 2, turnID: "live", path: "projects/kitchen.md", action: "edited"))
            continuation.yield(.turnCompleted(seq: afterSeq + 3, turnID: "live", title: nil, editedPaths: ["projects/kitchen.md"]))
            continuation.finish()
        }
    }
}

private final class SimulatedWorkspaceSaveFault {
    private var lastFailedContent: String?
    private var recovered = false

    func check(_ text: String) throws {
        guard !recovered, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        if text == lastFailedContent {
            recovered = true
        } else {
            lastFailedContent = text
            throw CocoaError(.fileWriteOutOfSpace)
        }
    }
}
#endif

#if targetEnvironment(macCatalyst)
final class SpitiMacAppDelegate: UIResponder, UIApplicationDelegate {
    override func buildMenu(with builder: UIMenuBuilder) {
        super.buildMenu(with: builder)
        guard builder.system == .main else { return }
        let closeMenuItem: UIMenuElement = MainActor.assumeIsolated {
            let hotkeys = HotkeysStore.shared
            if !hotkeys.isRecording, let binding = hotkeys.binding(for: .close) {
                return UIKeyCommand(
                    title: "Close",
                    action: #selector(handleCloseCommand),
                    input: binding.key.uiKeyCommandInput,
                    modifierFlags: binding.modifiers.uiKeyModifierFlags
                )
            } else {
                return UICommand(
                    title: "Close",
                    action: #selector(handleCloseCommand)
                )
            }
        }
        builder.replaceChildren(ofMenu: .close) { _ in [closeMenuItem] }
    }

    @objc private func handleCloseCommand() {
        MainActor.assumeIsolated {
            if let closePaneOrTab = MacWorkspaceCommandRouter.shared.actions?.closePaneOrTab {
                closePaneOrTab()
            } else {
                SpitiCommands.closeActiveMacWindow()
            }
        }
    }
}
#endif

@main
struct SpitiApp: App {
    #if targetEnvironment(macCatalyst)
    @UIApplicationDelegateAdaptor(SpitiMacAppDelegate.self) private var macAppDelegate
    #endif
    @Environment(\.scenePhase) private var phase
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow
    @State private var loadState: AppLoadState = .loading
    @State private var incomingURL: URL?
    @State private var pendingDeepLink: SpitiNoteDeepLink?
    @State private var folderError: String?
    @State private var groupRegistry = GroupRegistry()
    @State private var activeLocation: WorkspaceLocation = .legacyRoot
    @State private var showingSettings = false
    @State private var pairingCoordinator: DevicePairingCoordinator
    @StateObject private var agentStore = AgentStore()
    private let storageDirectory: URL
    private let legacyBookmarkKey = "notes-folder-bookmark"

    init() {
        let dir = Self.resolvedStorageDirectory()
        self.storageDirectory = dir
        _pairingCoordinator = State(initialValue: DevicePairingCoordinator(storageDirectory: dir))
    }

    private func bookmarkKey(for location: WorkspaceLocation) -> String {
        "notes-folder-bookmark.\(location.storageIdentifier)"
    }

    private func bookmarkData(for location: WorkspaceLocation) -> Data? {
        let scopedKey = bookmarkKey(for: location)
        if let scoped = preferences.data(forKey: scopedKey) {
            return scoped
        }
        if location == .legacyRoot, let legacy = preferences.data(forKey: legacyBookmarkKey) {
            preferences.set(legacy, forKey: scopedKey)
            preferences.removeObject(forKey: legacyBookmarkKey)
            return legacy
        }
        return nil
    }

    private func setBookmark(_ data: Data?, for location: WorkspaceLocation) {
        let scopedKey = bookmarkKey(for: location)
        if let data {
            preferences.set(data, forKey: scopedKey)
        } else {
            preferences.removeObject(forKey: scopedKey)
        }
        if location == .legacyRoot {
            preferences.removeObject(forKey: legacyBookmarkKey)
        }
    }

    private func resolveFolder(for location: WorkspaceLocation) throws -> NotesFolder? {
        guard let data = bookmarkData(for: location) else { return nil }
        do {
            var stale = false
            let url = try URL(
                resolvingBookmarkData: data,
                options: [.withoutUI],
                relativeTo: nil,
                bookmarkDataIsStale: &stale
            )
            let folder = try NotesFolder(url: url)
            try folder.validateAccessible()
            if stale, let updated = try? folder.bookmark() {
                setBookmark(updated, for: location)
            }
            return folder
        } catch {
            throw NotesFolderError.unavailable
        }
    }

    private var preferences: UserDefaults {
        #if DEBUG && (targetEnvironment(simulator) || targetEnvironment(macCatalyst))
        if let id = ProcessInfo.processInfo.environment["SPITI_UI_REVIEW_ID"],
           let defaults = UserDefaults(suiteName: "SpitiUIReview.\(id)") {
            return defaults
        }
        #endif
        return .standard
    }

    private let sharingEnabled = true

    #if DEBUG && (targetEnvironment(simulator) || targetEnvironment(macCatalyst))
    private var reviewScenario: UIReviewScenario? {
        ProcessInfo.processInfo.environment["SPITI_UI_REVIEW_SCENARIO"]
            .flatMap(UIReviewScenario.init(rawValue:))
    }
    #endif

    var body: some Scene {
        WindowGroup {
            Group {
                #if DEBUG && (targetEnvironment(simulator) || targetEnvironment(macCatalyst))
                if reviewScenario == .inviteWelcome {
                    ReviewInviteWelcomeHost()
                } else if reviewScenario == .shareInvite {
                    ReviewShareInviteHost()
                } else {
                    mainContent
                }
                #else
                mainContent
                #endif
            }
            #if targetEnvironment(macCatalyst)
            .frame(minWidth: 640, minHeight: 480)
            .onAppear {
                configureMacWindow()
            }
            #endif
            .task {
                if case .loading = loadState { openNotes() }
            }
            .onOpenURL { incomingURL = $0 }
            .onChange(of: phase) { _, phase in
                #if targetEnvironment(macCatalyst)
                if phase == .active {
                    configureMacWindow()
                }
                #endif
                if case .ready(let sync) = loadState {
                    if phase == .active { sync.store.scheduleReconcileFolder() }
                    sync.setActive(phase == .active)
                }
            }
        }
        .commands {
            SpitiCommands(
                openSettings: canOpenSettings ? { openSettings() } : nil,
                createNewNote: canOpenSettings ? {
                    NotificationCenter.default.post(name: .spitiCreateNewNote, object: nil)
                } : nil
            )
        }

        #if targetEnvironment(macCatalyst)
        WindowGroup("Settings", id: "settings") {
            settingsWindowContent
                .frame(minWidth: 660, minHeight: 460)
        }
        .defaultSize(width: 720, height: 520)
        #endif
    }

    private func needsOnboarding(_ sync: WorkspaceSyncCoordinator) -> Bool {
        sync.sharingEnabled && !sync.isLinked && sync.store.folder == nil
    }

    private var canOpenSettings: Bool {
        if case .ready(let sync) = loadState {
            return !needsOnboarding(sync)
        }
        return false
    }

    private func openSettings() {
        guard canOpenSettings else { return }
        #if targetEnvironment(macCatalyst)
        for scene in UIApplication.shared.connectedScenes {
            guard let windowScene = scene as? UIWindowScene else { continue }
            if windowScene.session.userInfo?["com.apple.SwiftUI.sceneID"] as? String == "settings" {
                UIApplication.shared.requestSceneSessionActivation(
                    windowScene.session,
                    userActivity: nil,
                    options: nil,
                    errorHandler: nil
                )
                return
            }
        }
        openWindow(id: "settings")
        #else
        showingSettings = true
        #endif
    }

    private func closeSettings() {
        #if targetEnvironment(macCatalyst)
        dismissWindow(id: "settings")
        #else
        showingSettings = false
        #endif
    }

    @ViewBuilder
    private var settingsWindowContent: some View {
        if case .ready(let sync) = loadState, !needsOnboarding(sync) {
            SettingsView(
                store: sync.store,
                sync: sync,
                agentStore: agentStore,
                joinedGroups: groupRegistry.sortedGroups,
                activeGroupLocation: activeLocation,
                changeFolder: changeFolder,
                switchGroup: switchGroup(to:),
                createGroup: { name, displayName in
                    try await createGroup(name: name, displayName: displayName)
                },
                joinGroup: { invite in try await join(invite, from: sync) },
                leaveGroup: { entry in try await leaveGroup(entry, current: sync) },
                pairingCoordinator: pairingCoordinator,
                acceptPairingLink: { link in try await acceptPairing(link, from: sync) }
            )
        } else {
            ContentUnavailableView("No Active Group", systemImage: "house")
        }
    }

    #if targetEnvironment(macCatalyst)
    private func configureMacWindow() {
        for scene in UIApplication.shared.connectedScenes {
            guard let windowScene = scene as? UIWindowScene else { continue }
            if windowScene.session.userInfo?["com.apple.SwiftUI.sceneID"] as? String == "settings" {
                continue
            }
            windowScene.titlebar?.titleVisibility = .hidden
            windowScene.sizeRestrictions?.minimumSize = CGSize(width: 640, height: 480)
            windowScene.sizeRestrictions?.maximumSize = CGSize(
                width: CGFloat.greatestFiniteMagnitude,
                height: CGFloat.greatestFiniteMagnitude
            )
            windowScene.sizeRestrictions?.allowsFullScreen = true
            for window in windowScene.windows {
                MacKeyModifiers.installTrackerIfNeeded(on: window)
            }
        }
    }
    #endif

    @ViewBuilder
    private var mainContent: some View {
        switch loadState {
        case .loading:
            ProgressView("Opening notes…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .ready(let sync):
            SpitiRoot(
                sync: sync,
                agentStore: agentStore,
                storageDirectory: storageDirectory,
                incomingURL: $incomingURL,
                pendingDeepLink: $pendingDeepLink,
                joinedGroups: groupRegistry.sortedGroups,
                activeGroupLocation: activeLocation,
                changeFolder: changeFolder,
                switchGroup: switchGroup(to:),
                join: { invite in try await join(invite, from: sync) },
                pair: { link in try await acceptPairing(link, from: sync) },
                create: { name, displayName in
                    try await createGroup(name: name, displayName: displayName)
                },
                openSettings: openSettings,
                closeSettings: closeSettings
            )
            .id(ObjectIdentifier(sync))
            .sheet(isPresented: $showingSettings) {
                SettingsView(
                    store: sync.store,
                    sync: sync,
                    agentStore: agentStore,
                    joinedGroups: groupRegistry.sortedGroups,
                    activeGroupLocation: activeLocation,
                    changeFolder: changeFolder,
                    switchGroup: switchGroup(to:),
                    createGroup: { name, displayName in
                        try await createGroup(name: name, displayName: displayName)
                    },
                    joinGroup: { invite in try await join(invite, from: sync) },
                    leaveGroup: { entry in try await leaveGroup(entry, current: sync) },
                    pairingCoordinator: pairingCoordinator,
                    acceptPairingLink: { link in try await acceptPairing(link, from: sync) }
                )
            }
        case .failed:
            let hasFolder = bookmarkData(for: activeLocation) != nil
            ContentUnavailableView {
                Label(hasFolder ? "Notes folder unavailable" : "Notes unavailable",
                      systemImage: "exclamationmark.triangle")
            } description: {
                if let folderError {
                    Text(folderError)
                } else if hasFolder {
                    Text("Reconnect the folder or choose another one.")
                }
            } actions: {
                Button("Try again", action: openNotes)
                    .buttonStyle(.borderedProminent)
                if DevicePlatform.isMac {
                    ChooseNotesFolderButton { result in
                        recoverFolder(result)
                    }
                }
                if hasFolder {
                    Button("Use app storage") { recoverFolder(.success(nil)) }
                }
            }
        }
    }

    private static func resolvedStorageDirectory() -> URL {
        var directory = URL.applicationSupportDirectory
            .appendingPathComponent("Spiti", isDirectory: true)
        #if DEBUG && (targetEnvironment(simulator) || targetEnvironment(macCatalyst))
        if let value = ProcessInfo.processInfo.environment["SPITI_UI_REVIEW_ID"],
           let reviewID = UUID(uuidString: value) {
            directory = URL.temporaryDirectory
                .appendingPathComponent("SpitiUIReview", isDirectory: true)
                .appendingPathComponent(reviewID.uuidString, isDirectory: true)
        }
        #endif

        return directory
    }

    private var selectionFile: URL {
        storageDirectory.appendingPathComponent("active-workspace")
    }

    private var registryStore: GroupRegistryStore {
        GroupRegistryStore(storageDirectory: storageDirectory)
    }

    private var profileStore: UserProfileStore {
        UserProfileStore(storageDirectory: storageDirectory)
    }

    private func propagateProfile(_ profile: UserProfile, excluding activeLocation: WorkspaceLocation) {
        let inactivePaths = groupRegistry.groups
            .filter { $0.location != activeLocation }
            .map {
                $0.location
                    .directory(in: storageDirectory)
                    .appendingPathComponent("workspace.sqlite")
                    .path
            }
        guard !inactivePaths.isEmpty else { return }
        let displayName = profile.displayName
        let avatarData = profile.avatarData
        Task.detached(priority: .utility) {
            for path in inactivePaths {
                guard FileManager.default.fileExists(atPath: path),
                      let notes = try? LocalNotes.open(path: path) else {
                    continue
                }
                if !displayName.isEmpty {
                    try? notes.setDisplayName(name: displayName)
                }
                try? notes.setAvatar(bytes: avatarData)
            }
        }
    }

    private func makeCoordinator(store: WorkspaceStore, location: WorkspaceLocation) -> WorkspaceSyncCoordinator {
        let coordinator = WorkspaceSyncCoordinator(store: store, sharingEnabled: sharingEnabled)
        coordinator.didUpdateProfile = { profile in
            propagateProfile(profile, excluding: location)
        }
        return coordinator
    }

    private func workspaceDirectory(_ id: UUID) -> URL {
        WorkspaceLocation.workspace(id).directory(in: storageDirectory)
    }

    private func selectedLocation() throws -> WorkspaceLocation {
        do {
            let selection = try String(contentsOf: selectionFile, encoding: .utf8)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard let id = UUID(uuidString: selection) else { throw CocoaError(.fileReadCorruptFile) }
            return .workspace(id)
        } catch CocoaError.fileReadNoSuchFile {
            return .legacyRoot
        }
    }

    private func writeSelectedLocation(_ location: WorkspaceLocation) throws {
        try FileManager.default.createDirectory(
            at: storageDirectory,
            withIntermediateDirectories: true,
            attributes: [.protectionKey: FileProtectionType.complete]
        )
        switch location {
        case .workspace(let id):
            try Data(id.uuidString.utf8).write(to: selectionFile, options: [.atomic, .completeFileProtection])
        case .legacyRoot:
            if FileManager.default.fileExists(atPath: selectionFile.path) {
                try FileManager.default.removeItem(at: selectionFile)
            }
        }
    }

    private func persistRegistry(_ next: GroupRegistry) throws {
        try registryStore.save(next)
        groupRegistry = next
    }

    private func syncRegistryMetadata(
        location: WorkspaceLocation,
        groupID: UUID,
        name: String,
        memberCount: Int,
        activatedAt: Date? = nil
    ) {
        var next = groupRegistry
        if next.upsert(
            location: location,
            groupID: groupID,
            name: name,
            memberCount: memberCount,
            activatedAt: activatedAt
        ) {
            try? persistRegistry(next)
        }
    }

    private func attachMetadataObserver(to store: WorkspaceStore, location: WorkspaceLocation) {
        store.didUpdateGroupMetadata = { groupID, name, memberCount in
            syncRegistryMetadata(
                location: location,
                groupID: groupID,
                name: name,
                memberCount: memberCount
            )
        }
    }

    private func openNotes() {
        folderError = nil
        do {
            groupRegistry = (try? registryStore.load()) ?? GroupRegistry()
            var location = try selectedLocation()
            activeLocation = location
            let folder = try resolveFolder(for: location)
            #if DEBUG && (targetEnvironment(simulator) || targetEnvironment(macCatalyst))
            if folder == nil, reviewScenario == .multiHouseholdShowcase, groupRegistry.groups.isEmpty {
                location = try seedMultiHouseholdReviewShowcase()
                activeLocation = location
            }
            #endif
            let store = try makeStore(folder: folder, location: location)
            store.reconcileProfileWithGroupRoster()
            attachMetadataObserver(to: store, location: location)
            if let groupID = store.groupID, let groupName = store.groupName {
                let existingDate = groupRegistry.entry(forLocation: location)?.lastActiveAt ?? Date()
                syncRegistryMetadata(
                    location: location,
                    groupID: groupID,
                    name: groupName,
                    memberCount: store.roster?.choices.count ?? 0,
                    activatedAt: existingDate
                )
            }
            activate(makeCoordinator(store: store, location: location))
        } catch {
            folderError = (error as? NotesFolderError)?.errorDescription
            loadState = .failed
        }
    }

    private func changeFolder(_ url: URL?) throws {
        if case .ready(let sync) = loadState, sync.store.hasUnsavedDrafts {
            throw NotesFolderError.unsavedDraft
        }
        let folder = try url.map { try NotesFolder(url: $0) }
        let bookmark = try folder?.bookmark()
        let location = try selectedLocation()
        activeLocation = location
        let store = try makeStore(folder: folder, location: location)
        store.reconcileProfileWithGroupRoster()
        attachMetadataObserver(to: store, location: location)
        setBookmark(bookmark, for: location)
        WorkspaceMedia.clearAllCache()
        activate(makeCoordinator(store: store, location: location))
    }

    private func recoverFolder(_ result: Result<URL?, Error>) {
        do {
            try changeFolder(result.get())
        } catch {
            folderError = (error as? NotesFolderError)?.errorDescription
                ?? NotesFolderError.unavailable.errorDescription
        }
    }

    private func makeStore(folder: NotesFolder?, location: WorkspaceLocation) throws -> WorkspaceStore {
        let directory = location.directory(in: storageDirectory)
        let namespace = folder == nil ? location.storageIdentifier : nil
        #if DEBUG && (targetEnvironment(simulator) || targetEnvironment(macCatalyst))
        if folder == nil {
            let store: WorkspaceStore
            if reviewScenario == .saveFailure {
                let fault = SimulatedWorkspaceSaveFault()
                store = try WorkspaceStore(
                    rootDirectory: directory,
                    cacheNamespace: namespace,
                    profileStore: profileStore,
                    beforeSave: fault.check
                )
            } else {
                store = try WorkspaceStore(
                    rootDirectory: directory,
                    cacheNamespace: namespace,
                    profileStore: profileStore
                )
            }
            if let scenario = reviewScenario,
               scenario == .sampleWorkspace
                || scenario == .checklistQuickAdd
                || scenario == .gfmShowcase
                || scenario == .wysiwygMarkdown
                || scenario == .sidebarShowcase
                || scenario == .sidebarTitleLayout
                || scenario == .saveFailure
                || scenario == .linkedSettings
                || scenario == .todosShowcase
                || scenario == .todoHierarchy
                || scenario == .fileCardsShowcase
                || scenario == .unifiedHomeShowcase
                || scenario == .changesShowcase
                || scenario == .calendarShowcase
                || scenario == .noteImageDisplay
                || scenario == .linkedNoteRendering
                || scenario == .linkListShowcase
                || scenario == .agentShowcase,
               store.groupName == nil {
                let notes = store.notes
                try? store.setDisplayName("Alex")
                try? notes.createGroup(name: "Household", displayName: "Alex", localFixture: true)
                if ProcessInfo.processInfo.environment["SPITI_UI_REVIEW_AVATAR"] == "1",
                   let avatar = Self.makeSampleAvatarJPEG() {
                    try? store.setAvatarData(avatar)
                    try? notes.setAvatar(bytes: avatar)
                }
                if scenario == .linkedSettings {
                    _ = try? notes.issueInvite(name: "Casey")
                }
                try? store.reload()
            }
            if ProcessInfo.processInfo.environment["SPITI_UI_REVIEW_ROSTER"] == "1" {
                store.setReviewRoster(Self.reviewRoster)
            }
            if reviewScenario == .agentShowcase, store.paths.isEmpty {
                store.edit("README.md", text: """
                # Household Home

                - [Kitchen](projects/kitchen.md)
                """)
                try? store.notes.saveNoteWithAgentSession(
                    path: "projects/kitchen.md",
                    markdown: "# Kitchen\n\n- [ ] Compare porcelain vs ceramic tiles\n- Matte porcelain 60x60 (€34/m²)\n",
                    sessionId: "11111111-1111-1111-1111-111111111111",
                    sessionTitle: "Kitchen tile research"
                )
                try? store.reload()
            }
            if reviewScenario == .wysiwygMarkdown, store.paths.isEmpty {
                store.edit("README.md", text: """
                # Move to Platy Gialos

                ## Moving day

                Check the **keys**.

                [Pantelis](contacts/pantelis.md)
                """)
                store.edit("contacts/pantelis.md", text: "# Pantelis\n\nMoving day contact.\n")
            }
            if reviewScenario == .gfmShowcase, store.paths.isEmpty {
                store.edit("README.md", text: """
                # Weekly Kitchen Plan

                Check **bold**, *italic*, ***bold italic***, `inline code`, ~~old~~, [[pantry.md|Pantry List]], and #kitchen.

                > Always check the freezer before ordering groceries.

                #### Grocery Budget

                | Item | Qty | Notes |
                | :--- | :---: | ---: |
                | [[pantry.md|Organic Milk]] | **2** | €4.50 |
                | Espresso Beans | 1 | €14.00 |

                ```swift
                let budget = 18.50
                print("Total: \\(budget)")
                ```

                ---

                - [ ] Restock oat milk
                - [x] Clean coffee grinder
                """)
                store.edit("pantry.md", text: "# Pantry List\n\nDry goods and dairy inventory.\n")
            }
            if reviewScenario == .checklistQuickAdd, store.paths.isEmpty {
                store.edit("README.md", text: """
                # Household Home
                [Packing list](packing.md)
                - [ ] Check the weather
                """)
                store.edit("packing.md", text: """
                # Packing list

                - [x] Pack shirts
                - [ ] Pack socks
                  - [ ] Find wool socks
                """)
            }
            if reviewScenario == .todoHierarchy, store.paths.isEmpty {
                store.edit("README.md", text: """
                # Projects
                - [ ] [Research](research.md)
                - [ ] Another task
                - [x] Already done
                """)
                store.edit("research.md", text: """
                # Research
                Compare **three** options first.
                - [ ] Thing 1.2
                """)
            }
            if reviewScenario == .todosShowcase, store.paths.isEmpty {
                let calendar = Calendar.current
                let now = Date()
                let tomorrow = NoteDocument.formatISODate(calendar.date(byAdding: .day, value: 1, to: now) ?? now)
                let yesterday = NoteDocument.formatISODate(calendar.date(byAdding: .day, value: -1, to: now) ?? now)

                store.edit("README.md", text: """
                ---
                icon: "🏡"
                ---
                # Household Home
                Weekly checklist #home
                - [ ] Book summer ferry
                - [x] Pay electricity bill
                ```
                - [ ] Ignore code block item
                ```
                """)
                store.edit("projects/kitchen.md", text: """
                ---
                due: \(yesterday)
                "status": "blocked"
                ---
                # Kitchen Remodel
                Renovation list #home
                - [ ] Confirm tile delivery
                - [ ] Pick up grout #errands
                """)
                store.edit("contacts/maria-garcia.md", text: """
                ---
                type: contact
                due: \(tomorrow)
                "phone": "+1-555-0142"
                "role": "Plumber"
                ---
                # Maria Garcia
                Sink follow-up #plumber
                - [ ] Send sink photo
                """)

                // Distinct recency timestamps: Maria (newest) > README (middle) > Kitchen (oldest)
                store.setReviewModifiedAt(now.addingTimeInterval(-3600 * 48), for: "projects/kitchen.md")
                store.setReviewModifiedAt(now.addingTimeInterval(-3600 * 6), for: "README.md")
                store.setReviewModifiedAt(now.addingTimeInterval(-120), for: "contacts/maria-garcia.md")
            }
            if reviewScenario == .sidebarShowcase, store.paths.isEmpty {
                let calendar = Calendar.current
                let tomorrow = NoteDocument.formatISODate(calendar.date(byAdding: .day, value: 1, to: Date()) ?? Date())
                store.edit("README.md", text: """
                Household Home
                Welcome to Spiti+ on Mac. #home
                - [ ] Book summer ferry
                - [ ] Review kitchen quote
                """)
                store.edit("projects/README.md", text: """
                # Projects
                Active household projects. #projects
                """)
                store.edit("projects/project-1.md", text: """
                ---
                due: \(tomorrow)
                ---
                # Project 1
                Kitchen renovation timeline and budget notes. #home
                - [ ] Confirm tile delivery
                - [ ] Call Maria
                """)
                store.edit("projects/project-1/confirm-tile-delivery.md", text: """
                # Confirm tile delivery
                Check delivery window with the supplier.
                """)
                store.edit("projects/project-1/tile-samples.md", text: """
                ---
                icon: 🎨
                ---
                # Tile samples
                Compare matte vs glossy finish.
                """)
                store.edit("something-else.md", text: """
                # Something else
                Parent note with nested companion sub-notes.
                """)
                store.edit("something-else/child-1.md", text: """
                # Child 1
                First-level child note.
                """)
                store.edit("something-else/child-1/child-1-1.md", text: """
                # Child 1.1
                Deep nested child note in the sidebar tree.
                """)
                store.edit("contacts/maria-garcia.md", text: """
                ---
                type: contact
                due: \(tomorrow)
                "phone": "+1-555-0142"
                "email": "maria@example.com"
                "role": "Plumber"
                ---
                # Maria Garcia

                Fixed the kitchen sink quickly. #plumber #home
                """)
            }
            if reviewScenario == .sidebarTitleLayout, store.paths.isEmpty {
                store.edit("a-long-note.md", text: "# A detailed list of supplies and measurements for the upstairs renovation")
                store.edit("b-short-note.md", text: "# Supplies")
                try? store.saveViewNote(SavedView(
                    id: "/views/long-title.md",
                    title: "All supplies and measurements for the upstairs renovation"
                ), at: "/views/long-title.md")
                try? store.setPinned(true, path: "/views/long-title.md")
                try? store.saveViewNote(SavedView(id: "/views/short-title.md", title: "Supplies"), at: "/views/short-title.md")
                try? store.setPinned(true, path: "/views/short-title.md")
            }
            if reviewScenario == .linkedNoteRendering, store.paths.isEmpty {
                store.edit("README.md", text: """
                # Renovation

                #hashtag1 #hashtag2 #hashtag1
                #status/plan #status/needs-decision

                - [[rooms/kitchen.md|Kitchen]]
                - [Guest room](rooms/guest.md)
                - [[rooms/missing.md|Missing note]]

                Back hall
                """)
                store.edit("rooms/kitchen.md", text: """
                ---
                short-description: Paint samples
                description: |-
                  Compare matte finishes.
                  Keep the oak trim.
                ---
                # Kitchen details
                """)
                store.edit("rooms/guest.md", text: """
                ---
                short-description: 'Measure the window'
                ---
                # Guest room details
                """)
            }
            if reviewScenario == .linkListShowcase, store.paths.isEmpty {
                if let iconData = Self.makeSampleAvatarJPEG() {
                    try? store.saveAsset(path: "projects/spiti/icon.jpg", data: iconData)
                }
                store.edit("README.md", text: """
                # Projects

                Browse active projects, tools and infrastructure.

                ## All Projects

                - [[projects/spiti/README|Spiti+]]
                - [[projects/pod0/README|Pod0]]
                - [[projects/kalymnos/README|Kalymnos guidebook]]
                - [[projects/cut-tracker/README|Cut Tracker]]
                - [Apple HIG](https://developer.apple.com/design/human-interface-guidelines/)

                ## Mixed Notes

                - [[projects/spiti/README|Spiti+]] — stays a normal bullet when mixed
                - Plain bullet item without a link
                """)
                store.edit("projects/spiti/README.md", text: """
                ---
                short-description: Shared Markdown workspace for household notes and peer sync
                ---
                # Spiti+

                Shared household notes app.
                """)
                store.edit("projects/pod0/README.md", text: """
                ---
                icon: 🎙️
                short-description: Podcast player with transcripts and conversational playback
                description: Podcast player with transcripts and conversational playback
                ---
                # Pod0

                Podcast player.
                """)
                store.edit("projects/kalymnos/README.md", text: """
                ---
                icon: 🧗
                short-description: Offline climbing guide with topos, logbook and Watch timer
                ---
                # Kalymnos guidebook

                Climbing guide.
                """)
                store.edit("projects/cut-tracker/README.md", text: """
                ---
                short-description: iPhone and Apple Watch weight tracker
                ---
                # Cut Tracker

                Weight tracker.
                """)
            }
            if reviewScenario == .noteImageDisplay, store.paths.isEmpty {
                for (name, size) in [("tall", CGSize(width: 320, height: 560)), ("wide", CGSize(width: 480, height: 120))] {
                    if let data = Self.makeEdgeMarkedPhotoJPEG(size: size) {
                        try? store.saveAsset(path: "assets/\(name).jpg", data: data)
                    }
                }
                store.edit("README.md", text: """
                # Photo review

                ![Tall photo](assets/tall.jpg)

                After the tall photo

                ![Wide photo](assets/wide.jpg)

                ![Missing photo](assets/missing.jpg)
                """)
            }
            if reviewScenario == .sampleWorkspace, store.paths.isEmpty {
                let sampleAssetPath = "assets/sample-kitchen.jpg"
                if let sampleJPEG = Self.makeSamplePhotoJPEG() {
                    try? store.saveAsset(path: sampleAssetPath, data: sampleJPEG)
                }
                let calendar = Calendar.current
                let tomorrow = NoteDocument.formatISODate(calendar.date(byAdding: .day, value: 1, to: Date()) ?? Date())
                let inThreeDays = NoteDocument.formatISODate(calendar.date(byAdding: .day, value: 3, to: Date()) ?? Date())

                store.edit("README.md", text: """
                Household Home
                Need to buy: #home
                - [ ] Shampoo
                - [ ] Flight ticket

                * item1
                * [Linked note](3.md)
                """)
                store.edit("3.md", text: """
                ---
                due: \(inThreeDays)
                ---
                Linked note
                Opens directly from README. #errands

                ![Kitchen renovation](assets/sample-kitchen.jpg)
                """)
                store.edit("contacts/maria-garcia.md", text: """
                ---
                type: contact
                due: \(tomorrow)
                "phone": "+1-555-0142"
                "email": "maria@example.com"
                "role": "Plumber"
                ---
                # Maria Garcia

                Fixed the kitchen sink quickly. #plumber #home
                """)
                store.edit("contacts/dr-patel.md", text: """
                ---
                type: contact
                "phone": "+1-555-0188"
                "role": "Pediatrician"
                ---
                # Dr. Patel

                Main clinic on Oak Ave. #doctor #family
                """)
            }
            if reviewScenario == .fileCardsShowcase, store.paths.isEmpty {
                let calendar = Calendar.current
                let now = Date()
                let inTenDays = NoteDocument.formatISODate(calendar.date(byAdding: .day, value: 10, to: now) ?? now)

                store.edit("README.md", text: """
                # Household
                - [Deliveries and errands](deliveries-and-errands.md) · current pickups and shopping

                Use Contacts for the people connected to these notes.
                """)
                store.edit("family.md", text: """
                # Family
                Alana
                - [Buy a white dress for the play.](family/buy-a-white-dress.md)
                #family
                """)
                store.edit("move-to-platy-gialos.md", text: """
                ---
                due: \(inTenDays)
                ---
                # Move to Platy Gialos
                Move date: **January 15, 2027**. #move
                [Pantelis](contacts/pantelis.md) offered to help with the van.
                """)
                store.edit("deliveries-and-errands.md", text: """
                # Deliveries and errands
                - [ ] Ask _Eleni_ about `package` at [Post Office](https://example.com)
                - See [contacts/pantelis.md] for gate code
                #errands
                """)
                store.edit("contacts/pantelis.md", text: """
                ---
                type: contact
                "role": "Mover"
                ---
                # Pantelis
                Has a cargo van available on weekends.
                """)

                store.setReviewModifiedAt(now.addingTimeInterval(-3600), for: "deliveries-and-errands.md")
                store.setReviewModifiedAt(now.addingTimeInterval(-1800), for: "move-to-platy-gialos.md")
                store.setReviewModifiedAt(now.addingTimeInterval(-20), for: "family.md")
            }
            if reviewScenario == .unifiedHomeShowcase, store.paths.isEmpty {
                let calendar = Calendar.current
                let now = Date()
                let tomorrow = NoteDocument.formatISODate(calendar.date(byAdding: .day, value: 1, to: now) ?? now)
                let inThreeDays = NoteDocument.formatISODate(calendar.date(byAdding: .day, value: 3, to: now) ?? now)

                store.edit("README.md", text: """
                # Household Home
                Quick hub #home
                * [Linked note](3.md)
                """)
                store.edit("3.md", text: """
                ---
                due: \(inThreeDays)
                ---
                # Linked note
                Opens directly from README. #errands
                """)
                store.edit("projects/project1.md", text: """
                ---
                "status": "blocked"
                ---
                # Project 1
                - [ ] Waiting on permit
                """)
                store.edit("contacts/maria-garcia.md", text: """
                ---
                type: contact
                due: \(tomorrow)
                "phone": "+1-555-0142"
                "email": "maria@example.com"
                "role": "Plumber"
                created by: Pablo
                aliases: [Maria]
                ---
                # Maria Garcia

                Fixed the kitchen sink quickly. #plumber #home
                """)
                store.edit("contacts/dr-patel.md", text: """
                ---
                type: contact
                "phone": "+1-555-0188"
                "role": "Pediatrician"
                ---
                # Dr. Patel

                Main clinic on Oak Ave. #doctor #family
                """)

                store.setReviewModifiedAt(now.addingTimeInterval(-3600), for: "3.md")
                store.setReviewModifiedAt(now.addingTimeInterval(-600), for: "projects/project1.md")
                store.setReviewModifiedAt(now.addingTimeInterval(-60), for: "contacts/maria-garcia.md")
            }
            if reviewScenario == .calendarShowcase, store.paths.isEmpty {
                let calendar = Calendar.current
                let now = Date()
                let todayISO = NoteDocument.formatISODate(now, calendar: calendar)
                let yesterdayISO = NoteDocument.formatISODate(calendar.date(byAdding: .day, value: -1, to: now) ?? now, calendar: calendar)
                let tomorrowISO = NoteDocument.formatISODate(calendar.date(byAdding: .day, value: 1, to: now) ?? now, calendar: calendar)
                let inThreeDaysISO = NoteDocument.formatISODate(calendar.date(byAdding: .day, value: 3, to: now) ?? now, calendar: calendar)

                store.edit("README.md", text: """
                # Household Home
                """)
                store.edit("events/family-dinner.md", text: """
                ---
                date: \(todayISO)
                icon: "🍝"
                ---
                # Family Dinner
                Cooking pasta together #family
                """)
                store.edit("meetings/plumber-visit.md", text: """
                ---
                date-range: \(todayISO) 10:00 to \(todayISO) 11:30
                ---
                # Plumber Visit
                Check kitchen faucet #home
                """)
                store.edit("bills/water-bill.md", text: """
                ---
                due: \(yesterdayISO)
                ---
                # Water Bill
                Pay utility invoice #bills
                """)
                store.edit("trips/island-weekend.md", text: """
                ---
                date-range: \(tomorrowISO) to \(inThreeDaysISO)
                icon: "⛴️"
                ---
                # Island Weekend
                Ferry and cabin stay #travel #family
                """)
                store.edit("contacts/maria-garcia.md", text: """
                ---
                type: contact
                due: \(todayISO)
                "role": "Plumber"
                ---
                # Maria Garcia
                Confirm faucet gasket #home
                """)
            }
            if reviewScenario == .changesShowcase, store.paths.isEmpty {
                let now = Date()
                let v1 = """
                ---
                icon: "🏡"
                ---
                # Household Home
                Weekly household checklist #home
                - [ ] Book summer ferry
                - [ ] Pay electricity bill
                - [ ] Call Maria about the kitchen sink
                """
                let v2 = """
                ---
                icon: "🏡"
                ---
                # Household Home
                Weekly household checklist #home
                - [x] Book summer ferry
                - [ ] Pay electricity bill
                - [ ] Call Maria about the kitchen sink
                - [ ] Pick up extra coffee beans
                """
                let v3 = """
                ---
                icon: "🏡"
                ---
                # Household Home
                Weekly household checklist #home
                - [x] Book summer ferry
                - [x] Pay electricity bill
                - [ ] Confirm Maria for Thursday at 10am
                - [ ] Pick up extra coffee beans
                """
                store.edit("README.md", text: v3)
                let alexID = UUID(uuidString: "11111111-1111-1111-1111-111111111111")!
                let caseyID = UUID(uuidString: "33333333-3333-3333-3333-333333333333")!
                store.setReviewChanges([
                    NoteChangeEntry(
                        id: "rev-3",
                        timestamp: now.addingTimeInterval(-60 * 18),
                        authorID: caseyID,
                        authorName: "Casey",
                        isLocalDevice: false,
                        isFolderSync: false,
                        isRestore: false,
                        isCurrent: true,
                        markdown: v3,
                        previousMarkdown: v2,
                        addedLines: 2,
                        removedLines: 2
                    ),
                    NoteChangeEntry(
                        id: "rev-2",
                        timestamp: now.addingTimeInterval(-60 * 60 * 3),
                        authorID: alexID,
                        authorName: "Alex",
                        isLocalDevice: true,
                        isFolderSync: false,
                        isRestore: false,
                        isCurrent: false,
                        markdown: v2,
                        previousMarkdown: v1,
                        addedLines: 2,
                        removedLines: 1
                    ),
                    NoteChangeEntry(
                        id: "rev-1",
                        timestamp: now.addingTimeInterval(-60 * 60 * 28),
                        authorID: nil,
                        authorName: "Folder sync",
                        isLocalDevice: false,
                        isFolderSync: true,
                        isRestore: false,
                        isCurrent: false,
                        markdown: v1,
                        previousMarkdown: nil,
                        addedLines: 8,
                        removedLines: 0
                    ),
                ], for: "README.md")
            }
            return store
        }
        #endif
        return try WorkspaceStore(
            rootDirectory: directory,
            folder: folder,
            cacheNamespace: namespace,
            profileStore: profileStore
        )
    }

    private func activeWorkspace(_ coordinator: WorkspaceSyncCoordinator, location: WorkspaceLocation) throws {
        try writeSelectedLocation(location)
        activeLocation = location
        WorkspaceMedia.clearAllCache()
        activate(coordinator)
    }

    private func activate(_ coordinator: WorkspaceSyncCoordinator) {
        if case .ready(let previous) = loadState { previous.setActive(false) }
        #if DEBUG && (targetEnvironment(simulator) || targetEnvironment(macCatalyst))
        if ProcessInfo.processInfo.environment["SPITI_UI_REVIEW_COLLABORATOR"] == "1" {
            let body = NoteDocument(coordinator.store.text(for: WorkspacePath.rootReadme)).body
            let ns = body as NSString
            let target = ns.range(of: "Flight ticket")
            let range = target.location != NSNotFound
                ? target.location..<NSMaxRange(target)
                : 0..<min(6, ns.length)
            coordinator.setReviewLivePresence(
                path: WorkspacePath.rootReadme,
                markers: [
                    LiveCollaboratorMarker(
                        endpoint: "review-marina",
                        name: "Marina",
                        editing: true,
                        range: range.upperBound..<range.upperBound,
                        showNameUntil: ContinuousClock().now + .seconds(30)
                    )
                ],
                highlights: [
                    AuthoredRange(author: "Marina", range: range)
                ]
            )
        }
        #endif
        coordinator.stampDeviceMetadata(pairingCoordinator.localIdentity)
        loadState = .ready(coordinator)
        coordinator.setActive(phase == .active)
    }

    private func acceptPairing(
        _ link: DevicePairingLink,
        from current: WorkspaceSyncCoordinator
    ) async throws -> Int {
        if current.store.hasUnsavedDrafts {
            throw GroupSwitchError.unsavedDraft
        }
        let localFixture: Bool = {
            #if DEBUG && (targetEnvironment(simulator) || targetEnvironment(macCatalyst))
            return ProcessInfo.processInfo.environment["SPITI_PEER_REVIEW"] == "1"
            #else
            return false
            #endif
        }()
        let coordinatorHelper = pairingCoordinator
        let existingIDs = groupRegistry.groups.map(\.groupID)
        let transfer = try await coordinatorHelper.pairWithHost(
            link: link,
            existingGroupIDs: existingIDs,
            localFixture: localFixture
        )
        guard !transfer.groups.isEmpty else {
            return 0
        }

        var stagedDirectories: [URL] = []
        struct StagedGroup {
            let location: WorkspaceLocation
            let store: WorkspaceStore
            let coordinator: WorkspaceSyncCoordinator
            let groupID: UUID
            let groupName: String
            let isActive: Bool
        }
        var staged: [StagedGroup] = []

        do {
            let identity = coordinatorHelper.localIdentity
            for bundle in transfer.groups {
                guard let groupID = UUID(uuidString: bundle.groupId) else {
                    throw WorkspaceError.InvalidInvite
                }
                let location = WorkspaceLocation.workspace(UUID())
                let directory = location.directory(in: storageDirectory)
                stagedDirectories.append(directory)
                let store = try WorkspaceStore(
                    rootDirectory: directory,
                    cacheNamespace: location.storageIdentifier,
                    profileStore: profileStore
                )
                try store.notes.enrollPaired(
                    secretKey: bundle.secretKey,
                    peopleSnapshot: bundle.peopleSnapshot,
                    deviceId: identity.deviceID.uuidString.lowercased(),
                    deviceName: identity.deviceName,
                    deviceClass: identity.deviceClass,
                    localFixture: localFixture
                )
                try store.reload()
                let coord = makeCoordinator(store: store, location: location)
                staged.append(StagedGroup(
                    location: location,
                    store: store,
                    coordinator: coord,
                    groupID: groupID,
                    groupName: store.groupName ?? bundle.groupName,
                    isActive: bundle.isActive
                ))
            }

            let trimmedName = transfer.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedName.isEmpty {
                try? profileStore.saveDisplayName(trimmedName)
            }
            if let avatar = transfer.avatar {
                try? profileStore.saveAvatarData(avatar)
            }

            var nextRegistry = groupRegistry
            for item in staged {
                nextRegistry.upsert(
                    location: item.location,
                    groupID: item.groupID,
                    name: item.groupName,
                    memberCount: item.store.roster?.choices.count ?? 1,
                    activatedAt: Date()
                )
            }
            try persistRegistry(nextRegistry)

            if let target = staged.first(where: \.isActive) ?? staged.first {
                await current.stopSharing()
                attachMetadataObserver(to: target.store, location: target.location)
                try activeWorkspace(target.coordinator, location: target.location)
            }
            return staged.count
        } catch {
            for dir in stagedDirectories {
                try? FileManager.default.removeItem(at: dir)
            }
            throw error
        }
    }

    private func switchGroup(to entry: JoinedGroupEntry) async throws {
        let current: WorkspaceSyncCoordinator?
        if case .ready(let sync) = loadState {
            if sync.store.hasUnsavedDrafts {
                throw GroupSwitchError.unsavedDraft
            }
            if entry.location == activeLocation {
                return
            }
            current = sync
        } else {
            current = nil
        }
        let directory = entry.location.directory(in: storageDirectory)
        guard FileManager.default.fileExists(atPath: directory.path) else {
            throw GroupSwitchError.workspaceUnavailable
        }
        await current?.stopSharing()
        do {
            let folder = try resolveFolder(for: entry.location)
            let store = try WorkspaceStore(
                rootDirectory: directory,
                folder: folder,
                cacheNamespace: entry.location.storageIdentifier,
                profileStore: profileStore
            )
            store.reconcileProfileWithGroupRoster()
            attachMetadataObserver(to: store, location: entry.location)
            let coordinator = makeCoordinator(store: store, location: entry.location)
            var next = groupRegistry
            next.upsert(
                location: entry.location,
                groupID: store.groupID ?? entry.groupID,
                name: store.groupName ?? entry.name,
                memberCount: store.roster?.choices.count ?? entry.memberCount,
                activatedAt: Date()
            )
            try persistRegistry(next)
            try activeWorkspace(coordinator, location: entry.location)
        } catch {
            current?.setActive(phase == .active)
            throw error
        }
    }

    private func createGroup(name: String, displayName: String) async throws {
        let current: WorkspaceSyncCoordinator?
        if case .ready(let sync) = loadState {
            if sync.store.hasUnsavedDrafts {
                throw GroupSwitchError.unsavedDraft
            }
            current = sync
        } else {
            current = nil
        }
        let id = UUID()
        let location = WorkspaceLocation.workspace(id)
        let directory = location.directory(in: storageDirectory)
        let store: WorkspaceStore
        let coordinator: WorkspaceSyncCoordinator
        do {
            store = try WorkspaceStore(
                rootDirectory: directory,
                cacheNamespace: location.storageIdentifier,
                profileStore: profileStore
            )
            coordinator = makeCoordinator(store: store, location: location)
            let resolvedDisplayName = displayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? profileStore.load().displayName
                : displayName
            try coordinator.createGroup(name: name, displayName: resolvedDisplayName)
            store.seedStarterHomeIfEmpty(groupName: name)
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
        await current?.stopSharing()
        do {
            attachMetadataObserver(to: store, location: location)
            if let groupID = store.groupID, let groupName = store.groupName {
                var next = groupRegistry
                next.upsert(
                    location: location,
                    groupID: groupID,
                    name: groupName,
                    memberCount: store.roster?.choices.count ?? 1,
                    activatedAt: Date()
                )
                try persistRegistry(next)
            }
            try activeWorkspace(coordinator, location: location)
        } catch {
            try? FileManager.default.removeItem(at: directory)
            current?.setActive(phase == .active)
            throw error
        }
    }

    private func join(_ invite: NotesInvite, from current: WorkspaceSyncCoordinator) async throws {
        if current.store.hasUnsavedDrafts {
            throw GroupSwitchError.unsavedDraft
        }
        if let info = inspectInvite(token: invite.token),
           let groupID = UUID(uuidString: info.groupId),
           let existing = groupRegistry.entry(forGroupID: groupID) {
            if existing.location == activeLocation {
                throw GroupSwitchError.alreadyInGroup(existing.name)
            }
            try await switchGroup(to: existing)
            return
        }
        let id = UUID()
        let location = WorkspaceLocation.workspace(id)
        let directory = location.directory(in: storageDirectory)
        let store: WorkspaceStore
        let coordinator: WorkspaceSyncCoordinator
        do {
            store = try WorkspaceStore(
                rootDirectory: directory,
                cacheNamespace: location.storageIdentifier,
                profileStore: profileStore
            )
            coordinator = makeCoordinator(store: store, location: location)
            try await coordinator.enroll(invite)
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
        await current.stopSharing()
        do {
            attachMetadataObserver(to: store, location: location)
            if let groupID = store.groupID, let groupName = store.groupName {
                var next = groupRegistry
                next.upsert(
                    location: location,
                    groupID: groupID,
                    name: groupName,
                    memberCount: store.roster?.choices.count ?? 1,
                    activatedAt: Date()
                )
                try persistRegistry(next)
            }
            try activeWorkspace(coordinator, location: location)
        } catch {
            try? FileManager.default.removeItem(at: directory)
            current.setActive(phase == .active)
            throw error
        }
    }

    private func cleanupRemovedGroup(groupID: UUID, location: WorkspaceLocation, store: WorkspaceStore) {
        store.prunePersonalSettings(forGroupID: groupID)
        if case .workspace = location {
            let dir = location.directory(in: storageDirectory)
            let mirror = AppleCalendarMirrorCoordinator(rootDirectory: dir)
            mirror.disableAll(removeCalendars: true)
            try? FileManager.default.removeItem(at: dir)
        }
    }

    private func leaveGroup(_ entry: JoinedGroupEntry, current: WorkspaceSyncCoordinator) async throws {
        if entry.location == activeLocation {
            let hadFallback = groupRegistry.fallbackEntry(excluding: activeLocation) != nil
            try await unlink(current)
            cleanupRemovedGroup(groupID: entry.groupID, location: entry.location, store: current.store)
            if !hadFallback {
                closeSettings()
            }
            return
        }
        var nextRegistry = groupRegistry
        nextRegistry.remove(location: entry.location)
        try persistRegistry(nextRegistry)
        setBookmark(nil, for: entry.location)
        cleanupRemovedGroup(groupID: entry.groupID, location: entry.location, store: current.store)
    }

    private func unlink(_ current: WorkspaceSyncCoordinator) async throws {
        let unlinkingLocation = activeLocation
        let unlinkingGroupID = current.store.groupID ?? groupRegistry.entry(forLocation: unlinkingLocation)?.groupID
        current.store.appleCalendarMirror.disableAll(removeCalendars: true)
        await current.stopSharing()
        do {
            var nextRegistry = groupRegistry
            nextRegistry.remove(location: unlinkingLocation)
            if let unlinkingGroupID {
                current.store.prunePersonalSettings(forGroupID: unlinkingGroupID)
            }

            if let fallback = nextRegistry.fallbackEntry(excluding: unlinkingLocation) {
                let fallbackDir = fallback.location.directory(in: storageDirectory)
                let fallbackFolder = try resolveFolder(for: fallback.location)
                let fallbackStore = try WorkspaceStore(
                    rootDirectory: fallbackDir,
                    folder: fallbackFolder,
                    cacheNamespace: fallback.location.storageIdentifier,
                    profileStore: profileStore
                )
                fallbackStore.reconcileProfileWithGroupRoster()
                attachMetadataObserver(to: fallbackStore, location: fallback.location)
                nextRegistry.upsert(
                    location: fallback.location,
                    groupID: fallbackStore.groupID ?? fallback.groupID,
                    name: fallbackStore.groupName ?? fallback.name,
                    memberCount: fallbackStore.roster?.choices.count ?? fallback.memberCount,
                    activatedAt: Date()
                )
                try persistRegistry(nextRegistry)
                try activeWorkspace(
                    makeCoordinator(store: fallbackStore, location: fallback.location),
                    location: fallback.location
                )
            } else {
                let backupID = UUID()
                let backupLocation = WorkspaceLocation.workspace(backupID)
                let backupStore = try WorkspaceStore(
                    rootDirectory: backupLocation.directory(in: storageDirectory),
                    cacheNamespace: backupLocation.storageIdentifier,
                    profileStore: profileStore
                )
                try current.store.copyNotesForOfflineUse(to: backupStore)
                try persistRegistry(nextRegistry)
                try activeWorkspace(
                    makeCoordinator(store: backupStore, location: backupLocation),
                    location: backupLocation
                )
            }
            if case .workspace = unlinkingLocation {
                try? FileManager.default.removeItem(at: unlinkingLocation.directory(in: storageDirectory))
            }
        } catch {
            current.setActive(phase == .active)
            throw error
        }
    }

    #if DEBUG && (targetEnvironment(simulator) || targetEnvironment(macCatalyst))
    private func seedMultiHouseholdReviewShowcase() throws -> WorkspaceLocation {
        let sampleAvatar = ProcessInfo.processInfo.environment["SPITI_UI_REVIEW_AVATAR"] == "1"
            ? Self.makeSampleAvatarJPEG()
            : nil
        let athensID = UUID()
        let athensLocation = WorkspaceLocation.workspace(athensID)
        let athensStore = try WorkspaceStore(
            rootDirectory: athensLocation.directory(in: storageDirectory),
            cacheNamespace: athensLocation.storageIdentifier,
            profileStore: profileStore
        )
        try athensStore.setProfile(displayName: "Alex", avatarData: sampleAvatar)
        try athensStore.notes.createGroup(name: "Athens Home", displayName: "Alex", localFixture: true)
        if let sampleAvatar {
            try? athensStore.notes.setAvatar(bytes: sampleAvatar)
        }
        _ = try? athensStore.notes.issueInvite(name: "Casey")
        try athensStore.reload()
        if let photo = Self.makeEdgeMarkedPhotoJPEG(size: CGSize(width: 320, height: 240)) {
            try? athensStore.saveAsset(path: "assets/shared-photo.jpg", data: photo)
        }
        athensStore.edit("README.md", text: """
        # Athens Home Hub
        Main family workspace. #athens
        - [ ] Water balcony plants

        ![Athens photo](assets/shared-photo.jpg)
        """)

        let cabinID = UUID()
        let cabinLocation = WorkspaceLocation.workspace(cabinID)
        let cabinStore = try WorkspaceStore(
            rootDirectory: cabinLocation.directory(in: storageDirectory),
            cacheNamespace: cabinLocation.storageIdentifier,
            profileStore: profileStore
        )
        try cabinStore.notes.createGroup(name: "Island Cabin", displayName: "Alex", localFixture: true)
        if let sampleAvatar {
            try? cabinStore.notes.setAvatar(bytes: sampleAvatar)
        }
        try cabinStore.reload()
        if let photo = Self.makeSamplePhotoJPEG() {
            try? cabinStore.saveAsset(path: "assets/shared-photo.jpg", data: photo)
        }
        cabinStore.edit("README.md", text: """
        # Island Cabin Hub
        Summer retreat notes. #cabin
        - [ ] Book ferry tickets

        ![Cabin photo](assets/shared-photo.jpg)
        """)

        var registry = GroupRegistry()
        if let gid = cabinStore.groupID, let gname = cabinStore.groupName {
            registry.upsert(
                location: cabinLocation,
                groupID: gid,
                name: gname,
                memberCount: cabinStore.roster?.choices.count ?? 1,
                activatedAt: Date().addingTimeInterval(-3600)
            )
        }
        if let gid = athensStore.groupID, let gname = athensStore.groupName {
            registry.upsert(
                location: athensLocation,
                groupID: gid,
                name: gname,
                memberCount: athensStore.roster?.choices.count ?? 2,
                activatedAt: Date()
            )
        }
        try persistRegistry(registry)
        try writeSelectedLocation(athensLocation)
        return athensLocation
    }
    #endif

    #if DEBUG && (targetEnvironment(simulator) || targetEnvironment(macCatalyst))
    private static func makeEdgeMarkedPhotoJPEG(size: CGSize) -> Data? {
        let image = UIGraphicsImageRenderer(size: size).image { context in
            UIColor(white: 0.94, alpha: 1).setFill()
            context.fill(CGRect(origin: .zero, size: size))
            let attributes: [NSAttributedString.Key: Any] = [
                .font: UIFont.boldSystemFont(ofSize: 24),
                .foregroundColor: UIColor.black,
            ]
            for (text, color, y) in [("Top edge", UIColor.systemYellow, CGFloat.zero),
                                     ("Bottom edge", UIColor.systemMint, size.height - 44)] {
                color.setFill()
                context.fill(CGRect(x: 0, y: y, width: size.width, height: 44))
                (text as NSString).draw(at: CGPoint(x: 12, y: y + 7), withAttributes: attributes)
            }
        }
        return WorkspaceMedia.prepareJPEGData(from: image)
    }

    private static func makeSamplePhotoJPEG() -> Data? {
        let size = CGSize(width: 640, height: 420)
        let renderer = UIGraphicsImageRenderer(size: size)
        let image = renderer.image { ctx in
            UIColor.systemTeal.withAlphaComponent(0.25).setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
            UIColor.systemTeal.setFill()
            UIBezierPath(roundedRect: CGRect(x: 48, y: 48, width: 544, height: 324), cornerRadius: 28).fill()
            let attrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 44, weight: .bold),
                .foregroundColor: UIColor.white,
            ]
            ("Kitchen Sample" as NSString).draw(at: CGPoint(x: 150, y: 180), withAttributes: attrs)
        }
        return WorkspaceMedia.prepareJPEGData(from: image)
    }

    private static func makeSampleAvatarJPEG() -> Data? {
        let size = CGSize(width: 256, height: 256)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let image = UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            UIColor.systemIndigo.setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
            UIColor.systemTeal.setFill()
            UIBezierPath(ovalIn: CGRect(x: 28, y: 28, width: 200, height: 200)).fill()
            UIColor.white.setFill()
            UIBezierPath(ovalIn: CGRect(x: 92, y: 66, width: 72, height: 72)).fill()
            UIBezierPath(ovalIn: CGRect(x: 56, y: 150, width: 144, height: 96)).fill()
        }
        return WorkspaceMedia.prepareAvatarJPEGData(from: image)
    }

    private static let reviewRoster: HouseholdRoster = {
        let kitchen = UUID(uuidString: "11111111-1111-1111-1111-111111111111")!
        let garden = UUID(uuidString: "22222222-2222-2222-2222-222222222222")!
        return HouseholdRoster(currentMemberID: kitchen, members: [
            HouseholdMember(id: kitchen, name: "Alex", detail: "Kitchen", active: true),
            HouseholdMember(id: garden, name: "Alex", detail: "Garden", active: true),
        ])
    }()
    #endif
}

private struct SpitiRoot: View {
    private struct RootAlert {
        let title: String
        let message: String
    }

    @ObservedObject var sync: WorkspaceSyncCoordinator
    @ObservedObject var agentStore: AgentStore
    let storageDirectory: URL
    @Binding var incomingURL: URL?
    @Binding var pendingDeepLink: SpitiNoteDeepLink?
    let joinedGroups: [JoinedGroupEntry]
    let activeGroupLocation: WorkspaceLocation
    let changeFolder: (URL?) throws -> Void
    let switchGroup: (JoinedGroupEntry) async throws -> Void
    let join: (NotesInvite) async throws -> Void
    let pair: (DevicePairingLink) async throws -> Int
    let create: (String, String) async throws -> Void
    let openSettings: () -> Void
    let closeSettings: () -> Void
    @State private var joining = false
    @State private var alertState: RootAlert?
    @State private var pendingExternalJoin: (invite: NotesInvite, groupName: String)?
    @State private var pendingExternalSwitch: JoinedGroupEntry?

    private var needsOnboarding: Bool {
        sync.sharingEnabled && !sync.isLinked && sync.store.folder == nil
    }

    private func configureAgentStore() {
        let groupID = (try? sync.store.notes.groupId()).flatMap(UUID.init(uuidString:))
        #if DEBUG && (targetEnvironment(simulator) || targetEnvironment(macCatalyst))
        if ProcessInfo.processInfo.environment["SPITI_UI_REVIEW_SCENARIO"] == "agent-showcase",
           let gid = groupID ?? UUID(uuidString: "550e8400-e293-41d4-a716-446655440000") {
            agentStore.configureWithCustomBackend(
                groupID: gid,
                backend: ShowcaseAgentBackend(groupID: gid),
                localSettingsStore: sync.store.localSettingsStore
            )
            return
        }
        #endif
        let cacheDir = activeGroupLocation.directory(in: storageDirectory)
        let isLocalFolderOnly = !sync.isLinked && sync.store.folder != nil
        agentStore.configure(
            groupID: groupID,
            peer: sync.store.notes,
            isLocalFolderOnly: isLocalFolderOnly,
            cacheDirectory: cacheDir,
            localSettingsStore: sync.store.localSettingsStore
        )
    }

    var body: some View {
        Group {
            if needsOnboarding {
                OnboardingView(
                    defaultDisplayName: sync.store.displayName,
                    joining: joining,
                    acceptInvite: accept,
                    onInvalidPaste: {
                        alertState = RootAlert(
                            title: "Spiti+ Invite",
                            message: "Clipboard doesn’t contain a Spiti+ invite link."
                        )
                    },
                    createGroup: create,
                    openLocalFolder: DevicePlatform.isMac ? openLocalFolder : nil
                )
            } else {
                WorkspaceRootView(
                    store: sync.store,
                    sync: sync,
                    agentStore: agentStore,
                    joinedGroups: joinedGroups,
                    activeGroupLocation: activeGroupLocation,
                    switchGroup: switchGroup,
                    openSettings: openSettings,
                    pendingDeepLink: $pendingDeepLink,
                    onDeepLinkNoteMissing: {
                        alertState = RootAlert(
                            title: "Note Unavailable",
                            message: "That note is no longer in this workspace."
                        )
                    }
                )
            }
        }
        .onAppear { configureAgentStore() }
        .onChange(of: activeGroupLocation) { _, _ in configureAgentStore() }
        .onChange(of: sync.isLinked) { _, _ in configureAgentStore() }
        .onChange(of: incomingURL, initial: true) { _, url in
            guard let url else { return }
            incomingURL = nil
            if let deepLink = SpitiNoteDeepLink(url: url) {
                handleNoteDeepLink(deepLink)
                return
            }
            handleExternalInviteURL(url)
        }
        .alert(alertState?.title ?? "Spiti+", isPresented: Binding(
            get: { alertState != nil }, set: { if !$0 { alertState = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(alertState?.message ?? "")
        }
        .alert(
            "Join “\(pendingExternalJoin?.groupName ?? "Group")”?",
            isPresented: Binding(
                get: { pendingExternalJoin != nil },
                set: { if !$0 { pendingExternalJoin = nil } }
            )
        ) {
            Button("Join") {
                if let pending = pendingExternalJoin {
                    pendingExternalJoin = nil
                    performJoin(pending.invite)
                }
            }
            Button("Cancel", role: .cancel) {
                pendingExternalJoin = nil
            }
        } message: {
            Text("You’ll switch to “\(pendingExternalJoin?.groupName ?? "this group")” while keeping your other groups in Settings.")
        }
        .alert(
            "You’re already in “\(pendingExternalSwitch?.name ?? "Group")”",
            isPresented: Binding(
                get: { pendingExternalSwitch != nil },
                set: { if !$0 { pendingExternalSwitch = nil } }
            )
        ) {
            Button("Switch to Group") {
                if let entry = pendingExternalSwitch {
                    pendingExternalSwitch = nil
                    Task {
                        do {
                            try await switchGroup(entry)
                        } catch {
                            alertState = RootAlert(title: "Couldn’t Switch Group", message: error.localizedDescription)
                        }
                    }
                }
            }
            Button("Cancel", role: .cancel) {
                pendingExternalSwitch = nil
            }
        } message: {
            Text("Switch to “\(pendingExternalSwitch?.name ?? "this group")” now?")
        }
    }

    private func openLocalFolder(_ result: Result<URL?, Error>) {
        do {
            try changeFolder(result.get())
        } catch {
            alertState = RootAlert(
                title: "Notes Folder",
                message: (error as? NotesFolderError)?.errorDescription
                    ?? NotesFolderError.unavailable.errorDescription
                    ?? "Notes folder unavailable."
            )
        }
    }

    private func handleNoteDeepLink(_ deepLink: SpitiNoteDeepLink) {
        guard !needsOnboarding else {
            alertState = RootAlert(
                title: "Note Unavailable",
                message: "Join or open a household workspace before opening a note link."
            )
            return
        }
        closeSettings()
        let currentGroupID = sync.store.groupID
        if let targetGroupID = deepLink.groupID {
            if targetGroupID != currentGroupID {
                guard let entry = joinedGroups.first(where: { $0.groupID == targetGroupID }) else {
                    alertState = RootAlert(
                        title: "Group Not Linked",
                        message: "That household isn’t linked on this device."
                    )
                    return
                }
                pendingDeepLink = deepLink
                Task {
                    do {
                        try await switchGroup(entry)
                    } catch {
                        pendingDeepLink = nil
                        alertState = RootAlert(title: "Couldn’t Open Note", message: error.localizedDescription)
                    }
                }
                return
            }
        } else if currentGroupID != nil {
            alertState = RootAlert(
                title: "Note Unavailable",
                message: "That link points to a local workspace that isn’t currently open."
            )
            return
        }
        pendingDeepLink = deepLink
    }

    private func handleExternalInviteURL(_ url: URL) {
        guard !joining else { return }
        if sync.sharingEnabled, let pairingLink = DevicePairingLink(url: url) {
            performPair(pairingLink)
            return
        }
        guard sync.sharingEnabled, let invite = NotesInvite(url: url) else {
            alertState = RootAlert(title: "Spiti+ Invite", message: "This code or link isn’t a Spiti+ invite.")
            return
        }
        if !sync.isLinked && joinedGroups.isEmpty {
            performJoin(invite)
            return
        }
        let info = inspectInvite(token: invite.token)
        if let info,
           let groupID = UUID(uuidString: info.groupId),
           let existing = joinedGroups.first(where: { $0.groupID == groupID }) {
            if existing.location == activeGroupLocation {
                alertState = RootAlert(title: "Spiti+ Invite", message: "You’re already in “\(existing.name)”.")
            } else {
                pendingExternalSwitch = existing
            }
            return
        }
        pendingExternalJoin = (invite, info?.groupName ?? "this group")
    }

    @discardableResult
    private func accept(_ url: URL) -> Bool {
        guard !joining else { return false }
        if sync.sharingEnabled, let pairingLink = DevicePairingLink(url: url) {
            performPair(pairingLink)
            return true
        }
        guard sync.sharingEnabled, let invite = NotesInvite(url: url) else {
            alertState = RootAlert(title: "Spiti+ Invite", message: "This code or link isn’t a Spiti+ invite.")
            return false
        }
        performJoin(invite)
        return true
    }

    private func performPair(_ link: DevicePairingLink) {
        guard !joining else { return }
        joining = true
        Task {
            defer { joining = false }
            do {
                let added = try await pair(link)
                if added == 0 {
                    alertState = RootAlert(
                        title: "Link Device",
                        message: "This device is already linked to all of those groups."
                    )
                }
            } catch let switchError as GroupSwitchError {
                alertState = RootAlert(title: "Link Device", message: switchError.errorDescription ?? "Couldn’t link device.")
            } catch {
                alertState = RootAlert(
                    title: "Link Device",
                    message: "Couldn’t link with that device. Keep Add a Device open on your other device and try again."
                )
            }
        }
    }

    private func performJoin(_ invite: NotesInvite) {
        guard !joining else { return }
        joining = true
        Task {
            defer { joining = false }
            do {
                try await join(invite)
            } catch WorkspaceError.InvalidInvite {
                alertState = RootAlert(title: "Spiti+ Invite", message: "This invite is for a different workspace.")
            } catch WorkspaceError.ApprovalRequired {
                alertState = RootAlert(
                    title: "Spiti+ Invite",
                    message: "This invite may have been removed from the group. Try again when a group member is online."
                )
            } catch let switchError as GroupSwitchError {
                alertState = RootAlert(title: "Spiti+ Invite", message: switchError.errorDescription ?? "Couldn’t join group.")
            } catch {
                alertState = RootAlert(
                    title: "Spiti+ Invite",
                    message: "Couldn’t reach anyone in this group. Try again when a member has Spiti+ open."
                )
            }
        }
    }
}

#if DEBUG && (targetEnvironment(simulator) || targetEnvironment(macCatalyst))
private struct ReviewInviteWelcomeHost: View {
    var body: some View {
        NavigationStack {
            InviteWelcomeView(accept: { NotesInvite(url: $0) != nil })
        }
    }
}

private struct ReviewShareInviteHost: View {
    var body: some View {
        NavigationStack {
            ShareInviteView(issue: { _ in try NotesInvite(token: "synthetic-peer-invite").link })
        }
    }
}
#endif
