import NotesPeer
import SwiftUI

private enum AppLoadState {
    case loading
    case ready(WorkspaceSession)
    case failed
}

private struct WindowSceneAccessor: UIViewRepresentable {
    let onScene: (UIWindowScene) -> Void

    final class ProbeView: UIView {
        var onScene: ((UIWindowScene) -> Void)?
        private weak var lastReportedScene: UIWindowScene?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            reportIfNeeded()
        }

        func reportIfNeeded() {
            guard let scene = window?.windowScene, scene !== lastReportedScene else { return }
            lastReportedScene = scene
            onScene?(scene)
        }
    }

    func makeUIView(context: Context) -> ProbeView {
        let view = ProbeView()
        view.isHidden = true
        view.isUserInteractionEnabled = false
        view.onScene = onScene
        return view
    }

    func updateUIView(_ uiView: ProbeView, context: Context) {
        uiView.onScene = onScene
        uiView.reportIfNeeded()
    }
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
    case inlinedViewsShowcase = "inlined-views-showcase"
    case typingPerfLarge = "typing-perf-large"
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

extension ProcessInfo {
    /// Strict isolated benchmark mode: requires `SPITI_BENCHMARK_ISOLATED=1` AND a storage
    /// directory inside `/tmp/` or `NSTemporaryDirectory()`. Disables all P2P sync, presence,
    /// hooks, Apple Calendar mirrors, restart coordinator, and command-server sockets so
    /// performance profiling against a read-only snapshot of a real group has zero side effects.
    static let benchmarkStorageDirectory: URL? = {
        let env = processInfo.environment
        guard env["SPITI_BENCHMARK_ISOLATED"] == "1",
              let rawDir = env["SPITI_BENCHMARK_STORAGE_DIR"],
              !rawDir.isEmpty else {
            return nil
        }
        let resolved = URL(fileURLWithPath: rawDir, isDirectory: true).standardizedFileURL
        let tempRoot = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true).standardizedFileURL.path
        let path = resolved.path
        guard path.hasPrefix("/tmp/") || path.hasPrefix("/private/tmp/") || path.hasPrefix(tempRoot) else {
            return nil
        }
        return resolved
    }()

    static let isBenchmarkIsolated: Bool = (benchmarkStorageDirectory != nil)

    static let benchmarkSuiteID: String = {
        processInfo.environment["SPITI_BENCHMARK_SUITE_ID"] ?? UUID().uuidString
    }()

    static let benchmarkOpenPath: String? = {
        guard isBenchmarkIsolated else { return nil }
        let raw = processInfo.environment["SPITI_BENCHMARK_OPEN_PATH"]?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (raw?.isEmpty == false) ? raw : nil
    }()

    static let benchmarkAutotypeSeconds: Double? = {
        guard isBenchmarkIsolated,
              let raw = processInfo.environment["SPITI_BENCHMARK_AUTOTYPE_SECONDS"],
              let seconds = Double(raw),
              seconds > 0 else {
            return nil
        }
        return seconds
    }()
}

#if targetEnvironment(macCatalyst)
@MainActor
private enum SpitiBenchmarkDriver {
    private static var hasStarted = false

    static func startIfNeeded(seconds: Double) {
        guard ProcessInfo.isBenchmarkIsolated, !hasStarted else { return }
        hasStarted = true
        Task { @MainActor in
            let deadline = Date().addingTimeInterval(15)
            var targetTextView: MarkdownInputTextView?
            while Date() < deadline {
                if let found = findEditorTextView() {
                    targetTextView = found
                    break
                }
                try? await Task.sleep(for: .milliseconds(100))
            }
            guard let tv = targetTextView else {
                fputs("SPITI_BENCHMARK_ERROR no_editor_text_view\n", stderr)
                fflush(stderr)
                exit(2)
            }
            if !tv.isFirstResponder {
                tv.becomeFirstResponder()
            }
            let endOffset = tv.textStorage.length
            tv.selectedRange = NSRange(location: endOffset, length: 0)
            try? await Task.sleep(for: .milliseconds(300))

            let pid = ProcessInfo.processInfo.processIdentifier
            print("SPITI_BENCHMARK_READY pid=\(pid)")
            fflush(stdout)

            let phrase = Array("The quick brown fox jumps over the lazy dog; does typing stay smooth? ")
            let runEnd = Date().addingTimeInterval(seconds)
            var keysTyped = 0
            while Date() < runEnd {
                let ch = String(phrase[keysTyped % phrase.count])
                let range = tv.selectedRange
                let allow = tv.delegate?.textView?(tv, shouldChangeTextIn: range, replacementText: ch) ?? true
                if allow {
                    tv.insertText(ch)
                }
                keysTyped += 1
                try? await Task.sleep(for: .milliseconds(80))
            }
            // Wait one debounce cycle so final save flushes cleanly before exit.
            try? await Task.sleep(for: .milliseconds(500))
            print("SPITI_BENCHMARK_DONE keys=\(keysTyped)")
            fflush(stdout)
            exit(0)
        }
    }

    private static func findEditorTextView() -> MarkdownInputTextView? {
        for scene in UIApplication.shared.connectedScenes {
            guard let windowScene = scene as? UIWindowScene else { continue }
            for window in windowScene.windows {
                if let tv = findFirstMarkdownInputTextView(in: window) {
                    return tv
                }
            }
        }
        return nil
    }

    private static func findFirstMarkdownInputTextView(in view: UIView) -> MarkdownInputTextView? {
        if let tv = view as? MarkdownInputTextView, tv.isEditable, !tv.isHidden, tv.alpha > 0.01 {
            return tv
        }
        for subview in view.subviews {
            if let found = findFirstMarkdownInputTextView(in: subview) {
                return found
            }
        }
        return nil
    }
}
#endif

@main
struct SpitiApp: App {
    #if targetEnvironment(macCatalyst)
    @UIApplicationDelegateAdaptor(SpitiMacAppDelegate.self) private var macAppDelegate
    #endif
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow
    @StateObject private var pool: WorkspacePool

    private static var isRunningUnitTestHost: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }

    init() {
        let dir = Self.resolvedStorageDirectory()
        let prefs = Self.resolvedPreferences()
        let pool = WorkspacePool(
            storageDirectory: dir,
            preferences: prefs,
            sharingEnabled: !Self.isRunningUnitTestHost
        )
        #if DEBUG && (targetEnvironment(simulator) || targetEnvironment(macCatalyst))
        if ProcessInfo.processInfo.environment["SPITI_UI_REVIEW_SCENARIO"] == "agent-showcase" {
            pool.customAgentBackendFactory = { gid in ShowcaseAgentBackend(groupID: gid) }
        }
        if ProcessInfo.processInfo.environment["SPITI_UI_REVIEW_COLLABORATOR"] == "1" {
            pool.onSessionCreated = { session in
                let coordinator = session.coordinator
                let body = NoteDocument(coordinator.store.text(for: WorkspacePath.rootStoragePath)).body
                let ns = body as NSString
                let target = ns.range(of: "Flight ticket")
                let range = target.location != NSNotFound
                    ? target.location..<NSMaxRange(target)
                    : 0..<min(6, ns.length)
                coordinator.setReviewLivePresence(
                    path: WorkspacePath.rootStoragePath,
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
        }
        #endif
        _pool = StateObject(wrappedValue: pool)
    }

    private static func resolvedPreferences() -> UserDefaults {
        if isRunningUnitTestHost,
           let defaults = UserDefaults(suiteName: "SpitiUnitTestHost.\(ProcessInfo.processInfo.processIdentifier)") {
            return defaults
        }
        if ProcessInfo.isBenchmarkIsolated,
           let defaults = UserDefaults(suiteName: "SpitiBenchmark.\(ProcessInfo.benchmarkSuiteID)") {
            return defaults
        }
        #if DEBUG && (targetEnvironment(simulator) || targetEnvironment(macCatalyst))
        if let id = ProcessInfo.processInfo.environment["SPITI_UI_REVIEW_ID"],
           let defaults = UserDefaults(suiteName: "SpitiUIReview.\(id)") {
            return defaults
        }
        #endif
        return .standard
    }

    private static func resolvedStorageDirectory() -> URL {
        if isRunningUnitTestHost {
            return URL.temporaryDirectory
                .appendingPathComponent("SpitiUnitTestHost", isDirectory: true)
                .appendingPathComponent(String(ProcessInfo.processInfo.processIdentifier), isDirectory: true)
        }
        if let benchmarkDir = ProcessInfo.benchmarkStorageDirectory {
            return benchmarkDir
        }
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

    private func needsOnboarding(_ sync: WorkspaceSyncCoordinator) -> Bool {
        sync.needsOnboarding
    }

    private var canOpenSettings: Bool {
        guard let session = pool.focusedSession else { return false }
        return !needsOnboarding(session.coordinator)
    }

    private func openSettingsWindow() {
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
        #endif
    }

    private func closeSettingsWindow() {
        #if targetEnvironment(macCatalyst)
        dismissWindow(id: "settings")
        #endif
    }

    var body: some Scene {
        WindowGroup(id: "workspace", for: WorkspaceLocation.self) { $requestedLocation in
            WorkspaceWindowHost(
                pool: pool,
                requestedLocation: requestedLocation,
                openSettingsWindow: openSettingsWindow,
                closeSettingsWindow: closeSettingsWindow
            )
        }
        .commands {
            SpitiCommands(
                openSettings: canOpenSettings ? { openSettingsWindow() } : nil,
                createNewNote: canOpenSettings ? {
                    #if targetEnvironment(macCatalyst)
                    if let actions = MacWorkspaceCommandRouter.shared.actions {
                        actions.newNote()
                    }
                    #else
                    NotificationCenter.default.post(name: .spitiCreateNewNote, object: nil)
                    #endif
                } : nil,
                openNewWindow: {
                    openWindow(id: "workspace")
                },
                joinedGroups: pool.groupRegistry.sortedGroups,
                openGroupInNewWindow: { entry in
                    openWindow(id: "workspace", value: entry.location)
                }
            )
        }

        #if targetEnvironment(macCatalyst)
        WindowGroup("Settings", id: "settings") {
            settingsWindowContent
                .frame(minWidth: 660, minHeight: 460)
        }
        .defaultSize(width: 720, height: 520)

        WindowGroup(id: "detached", for: DetachedWindowTarget.self) { $target in
            if let target {
                DetachedWorkspaceWindowHost(
                    pool: pool,
                    target: target,
                    openSettingsWindow: openSettingsWindow
                )
            }
        }
        .defaultSize(width: 820, height: 720)
        #endif
    }

    @ViewBuilder
    private var settingsWindowContent: some View {
        if let session = pool.focusedSession, !needsOnboarding(session.coordinator) {
            let targetLocation = session.location
            let targetWindowID = pool.focusedWindowID ?? UUID()
            SettingsView(
                store: session.store,
                sync: session.coordinator,
                agentStore: session.agentStore,
                joinedGroups: pool.groupRegistry.sortedGroups,
                activeGroupLocation: targetLocation,
                changeFolder: { url in
                    _ = try pool.changeFolderSync(url, for: targetLocation)
                },
                switchGroup: { entry in
                    try await pool.requestSwitchInFocusedWindow(to: entry)
                },
                createGroup: { name, displayName in
                    let created = try await pool.createGroup(name: name, displayName: displayName, in: targetWindowID)
                    try await pool.requestSwitchInFocusedWindow(
                        to: pool.groupRegistry.entry(forLocation: created.location)
                            ?? JoinedGroupEntry(
                                location: created.location,
                                groupID: created.store.groupID ?? UUID(),
                                name: created.store.groupName ?? name,
                                memberCount: created.store.roster?.choices.count ?? 1,
                                lastActiveAt: Date()
                            )
                    )
                },
                joinGroup: { invite in
                    let joined = try await pool.join(invite, from: session.coordinator, in: targetWindowID)
                    if let entry = pool.groupRegistry.entry(forLocation: joined.location) {
                        try await pool.requestSwitchInFocusedWindow(to: entry)
                    }
                },
                leaveGroup: { entry in
                    let result = try await pool.leaveGroup(
                        entry,
                        current: session.coordinator,
                        activeLocation: targetLocation
                    )
                    if entry.location == targetLocation && !result.hadFallback {
                        closeSettingsWindow()
                    }
                },
                pairingCoordinator: pool.pairingCoordinator,
                acceptPairingLink: { link in
                    let result = try await pool.acceptPairing(link, from: session.coordinator, in: targetWindowID)
                    if let target = result.target, let entry = pool.groupRegistry.entry(forLocation: target.location) {
                        try await pool.requestSwitchInFocusedWindow(to: entry)
                    }
                    return result.count
                }
            )
        } else {
            ContentUnavailableView("No Active Group", systemImage: "house")
        }
    }
}

private struct WorkspaceWindowHost: View {
    @ObservedObject var pool: WorkspacePool
    let requestedLocation: WorkspaceLocation?
    let openSettingsWindow: () -> Void
    let closeSettingsWindow: () -> Void

    @Environment(\.scenePhase) private var phase
    @Environment(\.openWindow) private var openWindow
    @State private var windowID = UUID()
    @State private var windowSceneID: String?
    @State private var hostedScene: UIWindowScene?
    @State private var loadState: AppLoadState = .loading
    @State private var incomingURL: URL?
    @State private var pendingDeepLink: SpitiNoteDeepLink?
    @State private var folderError: String?
    @State private var activeLocation: WorkspaceLocation = .legacyRoot
    @State private var showingSettings = false

    private var storageDirectory: URL { pool.storageDirectory }
    private var profileStore: UserProfileStore { pool.profileStore }

    #if DEBUG && (targetEnvironment(simulator) || targetEnvironment(macCatalyst))
    private var reviewScenario: UIReviewScenario? {
        ProcessInfo.processInfo.environment["SPITI_UI_REVIEW_SCENARIO"]
            .flatMap(UIReviewScenario.init(rawValue:))
    }
    #endif

    private func needsOnboarding(_ sync: WorkspaceSyncCoordinator) -> Bool {
        sync.needsOnboarding
    }

    private func openSettings() {
        #if targetEnvironment(macCatalyst)
        openSettingsWindow()
        #else
        showingSettings = true
        #endif
    }

    private func closeSettings() {
        #if targetEnvironment(macCatalyst)
        closeSettingsWindow()
        #else
        showingSettings = false
        #endif
    }

    private func openGroupInNewWindow(_ entry: JoinedGroupEntry) {
        openWindow(id: "workspace", value: entry.location)
    }

    private var supportsMultiWindow: Bool {
        #if targetEnvironment(macCatalyst)
        true
        #else
        UIDevice.current.userInterfaceIdiom == .pad
        #endif
    }

    var body: some View {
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
        .background(
            WindowSceneAccessor { scene in
                hostedScene = scene
                windowSceneID = scene.session.persistentIdentifier
                #if targetEnvironment(macCatalyst)
                configureMacWindow(scene)
                #endif
            }
            .frame(width: 0, height: 0)
        )
        #if targetEnvironment(macCatalyst)
        .frame(minWidth: 640, minHeight: 480)
        .onAppear {
            if !ProcessInfo.isBenchmarkIsolated {
                MacRestartCoordinator.shared.startIfNeeded()
            }
            if let hostedScene {
                configureMacWindow(hostedScene)
            }
        }
        #endif
        .task {
            if case .loading = loadState {
                await openInitialWorkspace()
            }
        }
        .onDisappear {
            pool.unregisterWindow(windowID)
        }
        .onOpenURL { handleIncomingURL($0) }
        .onChange(of: pool.pendingDeepLinkDelivery) { _, delivery in
            guard let delivery, delivery.windowID == windowID else { return }
            pool.consumePendingDeepLinkDelivery(delivery.token)
            closeSettings()
            if let targetGroupID = delivery.deepLink.groupID,
               let entry = pool.groupRegistry.sortedGroups.first(where: { $0.groupID == targetGroupID }),
               entry.location != activeLocation {
                pendingDeepLink = delivery.deepLink
                Task {
                    try? await switchGroup(to: entry)
                }
            } else {
                pendingDeepLink = delivery.deepLink
            }
            #if targetEnvironment(macCatalyst)
            if delivery.activate, let hostedScene {
                UIApplication.shared.requestSceneSessionActivation(
                    hostedScene.session,
                    userActivity: nil,
                    options: nil,
                    errorHandler: nil
                )
            }
            #endif
        }
        #if targetEnvironment(macCatalyst)
        .onChange(of: pool.pendingDetachedOpen) { _, pending in
            guard let pending, pending.windowID == windowID else { return }
            pool.consumePendingDetachedOpen(pending.token)
            openWindow(id: "detached", value: pending.target)
        }
        #endif
        .onChange(of: phase) { _, newPhase in
            #if targetEnvironment(macCatalyst)
            if newPhase == .active {
                if let hostedScene {
                    configureMacWindow(hostedScene)
                }
                if let windowSceneID {
                    MacWorkspaceCommandRouter.shared.markActive(sceneID: windowSceneID)
                }
            }
            #endif
            pool.setWindowActive(windowID, isActive: newPhase == .active)
        }
        .onChange(of: pool.pendingWindowSwitch) { _, pending in
            guard let pending, pending.windowID == windowID else { return }
            pool.consumePendingSwitch(pending.token)
            if let session = pool.cachedSession(for: pending.location) {
                applySession(session)
            } else {
                Task {
                    if let session = try? await pool.openSession(for: pending.location) {
                        applySession(session)
                    }
                }
            }
        }
        .onChange(of: pool.sessionRevision) { _, _ in
            if let redirected = pool.redirectedLocations[activeLocation],
               let replacement = pool.cachedSession(for: redirected) {
                applySession(replacement)
                return
            }
            if case .ready(let current) = loadState,
               let latest = pool.cachedSession(for: activeLocation),
               latest !== current {
                applySession(latest)
            }
        }
    }

    #if targetEnvironment(macCatalyst)
    private func handleIncomingURL(_ url: URL) {
        guard let deepLink = SpitiNoteDeepLink(url: url) else {
            incomingURL = url
            return
        }
        let targetLocation: WorkspaceLocation? = {
            if let groupID = deepLink.groupID {
                return pool.groupRegistry.sortedGroups.first(where: { $0.groupID == groupID })?.location
            }
            return activeLocation
        }()
        guard let targetLocation else {
            incomingURL = url
            return
        }
        if deepLink.disposition == .newWindow {
            openDeepLinkInNewWindow(deepLink, location: targetLocation)
            return
        }
        let targetWindowID = pool.preferredWindowID(for: targetLocation, fallback: windowID)
        if targetWindowID != windowID {
            pool.routeDeepLink(deepLink, toWindowID: targetWindowID)
            return
        }
        incomingURL = url
    }

    private func openDeepLinkInNewWindow(_ deepLink: SpitiNoteDeepLink, location: WorkspaceLocation) {
        Task {
            let session: WorkspaceSession?
            if let warm = pool.cachedSession(for: location) {
                session = warm
            } else {
                session = try? await pool.openSession(for: location, priority: .userInitiated)
            }
            guard let session,
                  let selection = session.store.resolveSelection(forDeepLinkPath: deepLink.path)
            else {
                return
            }
            let isDraft: Bool
            if case .newDraft = selection {
                isDraft = true
            } else {
                isDraft = false
            }
            let request = DetachedWindowTarget(
                location: location,
                sidebarSelection: selection,
                autoFocus: isDraft
            )
            openWindow(id: "detached", value: request)
        }
    }

    private func configureMacWindow(_ windowScene: UIWindowScene) {
        let sceneID = windowScene.session.userInfo?["com.apple.SwiftUI.sceneID"] as? String
        if sceneID == "settings" || sceneID == "detached" {
            return
        }
        if case .ready(let session) = loadState, let groupName = session.store.groupName, !groupName.isEmpty {
            windowScene.title = groupName
        } else {
            windowScene.title = "Spiti+"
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
    #else
    private func handleIncomingURL(_ url: URL) {
        incomingURL = url
    }
    #endif

    private func applySession(_ session: WorkspaceSession) {
        activeLocation = session.location
        loadState = .ready(session)
        pool.registerWindow(windowID, location: session.location, isActive: phase == .active)
        #if targetEnvironment(macCatalyst)
        MacAppCommandServer.shared.start { [pool] request in
            await pool.handleCommand(request)
        }
        if let hostedScene {
            configureMacWindow(hostedScene)
        }
        if ProcessInfo.isBenchmarkIsolated {
            if let openPath = ProcessInfo.benchmarkOpenPath {
                pendingDeepLink = SpitiNoteDeepLink(groupID: session.store.groupID, path: openPath)
            }
            if let seconds = ProcessInfo.benchmarkAutotypeSeconds {
                SpitiBenchmarkDriver.startIfNeeded(seconds: seconds)
            }
        }
        #endif
    }

    @ViewBuilder
    private var mainContent: some View {
        switch loadState {
        case .loading:
            ProgressView("Opening notes…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .ready(let session):
            let sync = session.coordinator
            SpitiRoot(
                sync: sync,
                agentStore: session.agentStore,
                storageDirectory: storageDirectory,
                incomingURL: $incomingURL,
                pendingDeepLink: $pendingDeepLink,
                joinedGroups: pool.groupRegistry.sortedGroups,
                activeGroupLocation: activeLocation,
                windowSceneID: windowSceneID,
                changeFolder: { url in
                    let updated = try pool.changeFolderSync(url, for: activeLocation)
                    applySession(updated)
                },
                switchGroup: switchGroup(to:),
                openGroupInNewWindow: supportsMultiWindow ? openGroupInNewWindow(_:) : nil,
                join: { invite in
                    let joined = try await pool.join(invite, from: sync, in: windowID)
                    applySession(joined)
                },
                pair: { link in
                    let result = try await pool.acceptPairing(link, from: sync, in: windowID)
                    if let target = result.target {
                        applySession(target)
                    }
                    return result.count
                },
                create: { name, displayName in
                    let created = try await pool.createGroup(name: name, displayName: displayName, in: windowID)
                    applySession(created)
                },
                openSettings: openSettings,
                closeSettings: closeSettings
            )
            .id(ObjectIdentifier(sync))
            .sheet(isPresented: $showingSettings) {
                SettingsView(
                    store: sync.store,
                    sync: sync,
                    agentStore: session.agentStore,
                    joinedGroups: pool.groupRegistry.sortedGroups,
                    activeGroupLocation: activeLocation,
                    changeFolder: { url in
                        let updated = try pool.changeFolderSync(url, for: activeLocation)
                        applySession(updated)
                    },
                    switchGroup: switchGroup(to:),
                    createGroup: { name, displayName in
                        let created = try await pool.createGroup(name: name, displayName: displayName, in: windowID)
                        applySession(created)
                    },
                    joinGroup: { invite in
                        let joined = try await pool.join(invite, from: sync, in: windowID)
                        applySession(joined)
                    },
                    leaveGroup: { entry in
                        let result = try await pool.leaveGroup(
                            entry,
                            current: sync,
                            activeLocation: activeLocation
                        )
                        if let replacement = result.replacement {
                            applySession(replacement)
                        }
                        if entry.location == activeLocation && !result.hadFallback {
                            closeSettings()
                        }
                    },
                    pairingCoordinator: pool.pairingCoordinator,
                    acceptPairingLink: { link in
                        let result = try await pool.acceptPairing(link, from: sync, in: windowID)
                        if let target = result.target {
                            applySession(target)
                        }
                        return result.count
                    }
                )
            }
        case .failed:
            let hasFolder = pool.bookmarkData(for: activeLocation) != nil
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
                Button("Try again") {
                    Task { await openInitialWorkspace() }
                }
                .buttonStyle(.borderedProminent)
                .tint(Color.spitiAccent)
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

    private func openInitialWorkspace() async {
        folderError = nil
        do {
            pool.reloadRegistryFromDisk()
            var location = try requestedLocation ?? pool.selectedLocation()
            activeLocation = location
            let folder = try pool.resolveFolder(for: location)
            #if DEBUG && (targetEnvironment(simulator) || targetEnvironment(macCatalyst))
            if folder == nil, reviewScenario == .multiHouseholdShowcase, pool.groupRegistry.groups.isEmpty {
                location = try seedMultiHouseholdReviewShowcase()
                activeLocation = location
            }
            #endif

            let session: WorkspaceSession
            if let warm = pool.cachedSession(for: location) {
                session = warm
            } else {
                #if DEBUG && (targetEnvironment(simulator) || targetEnvironment(macCatalyst))
                if reviewScenario != nil {
                    let store = try makeStore(folder: folder, location: location)
                    session = pool.makeSession(from: store, location: location)
                    pool.installSession(session)
                } else {
                    session = try await pool.openSession(for: location, priority: .userInitiated)
                }
                #else
                session = try await pool.openSession(for: location, priority: .userInitiated)
                #endif
            }

            applySession(session)
            pool.prewarmJoinedGroups(excluding: location)
        } catch {
            folderError = (error as? NotesFolderError)?.errorDescription
            loadState = .failed
        }
    }

    private func switchGroup(to entry: JoinedGroupEntry) async throws {
        let session = try await pool.switchGroup(to: entry, in: windowID)
        applySession(session)
    }

    private func recoverFolder(_ result: Result<URL?, Error>) {
        do {
            let updated = try pool.changeFolderSync(result.get(), for: activeLocation)
            applySession(updated)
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
                || scenario == .inlinedViewsShowcase
                || scenario == .agentShowcase
                || scenario == .typingPerfLarge,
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
                store.edit(WorkspacePath.rootStoragePath, text: """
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
                store.edit(WorkspacePath.rootStoragePath, text: """
                # Move to Platy Gialos

                ## Moving day

                Check the **keys**.

                [Pantelis](contacts/pantelis.md)
                """)
                store.edit("contacts/pantelis.md", text: "# Pantelis\n\nMoving day contact.\n")
            }
            if reviewScenario == .typingPerfLarge, store.paths.isEmpty {
                let richDoc = (0..<65).map { idx in
                    """
                    ## Section \(idx)

                    Household notes for **item \(idx)** with [Ref \(idx)](projects/ref-\(idx).md), [[daily/page-\(idx).md|Page \(idx)]], and #tag\(idx % 7) in normal prose.
                    """
                }.joined(separator: "\n\n")
                store.edit(WorkspacePath.rootStoragePath, text: "# Household Perf Workspace\n\n" + richDoc + "\n")
                let seedCount = Int(ProcessInfo.processInfo.environment["SPITI_PERF_SEED_NOTES"] ?? "200") ?? 200
                let folders = ["projects", "daily", "trips", "contacts"]
                for i in 0..<max(0, seedCount) {
                    let folder = folders[i % folders.count]
                    let path = "\(folder)/note-\(i).md"
                    let body = "# Note \(i)\n\nSynthetic note \(i) in #\(folder) for realistic folder-watcher and catalog load.\n\n- [ ] Task \(i)\n"
                    store.edit(path, text: body)
                }
            }
            if reviewScenario == .gfmShowcase, store.paths.isEmpty {
                store.edit(WorkspacePath.rootStoragePath, text: """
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
                store.edit(WorkspacePath.rootStoragePath, text: """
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
                store.edit(WorkspacePath.rootStoragePath, text: """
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

                store.edit(WorkspacePath.rootStoragePath, text: """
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
                store.setReviewModifiedAt(now.addingTimeInterval(-3600 * 6), for: WorkspacePath.rootStoragePath)
                store.setReviewModifiedAt(now.addingTimeInterval(-120), for: "contacts/maria-garcia.md")
            }
            if reviewScenario == .sidebarShowcase, store.paths.isEmpty {
                let calendar = Calendar.current
                let tomorrow = NoteDocument.formatISODate(calendar.date(byAdding: .day, value: 1, to: Date()) ?? Date())
                store.edit(WorkspacePath.rootStoragePath, text: """
                Household Home
                Welcome to Spiti+ on Mac. #home
                - [ ] Book summer ferry
                - [ ] Review kitchen quote
                """)
                store.edit("projects.md", text: """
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
                try? store.saveViewNote(WorkspaceView(
                    id: "views/long-title.md",
                    title: "All supplies and measurements for the upstairs renovation"
                ), at: "views/long-title.md")
                try? store.setPinned(true, path: "views/long-title.md")
                try? store.saveViewNote(WorkspaceView(id: "views/short-title.md", title: "Supplies"), at: "views/short-title.md")
                try? store.setPinned(true, path: "views/short-title.md")
            }
            if reviewScenario == .linkedNoteRendering, store.paths.isEmpty {
                store.edit(WorkspacePath.rootStoragePath, text: """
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
                    Self.seedAsset(iconData, at: "projects/spiti/icon.jpg", in: store)
                }
                store.edit(WorkspacePath.rootStoragePath, text: """
                # Projects

                Browse active projects, tools and infrastructure.

                ## All Projects

                - [[projects/spiti|Spiti+]]
                - [[projects/pod0|Pod0]]
                - [[projects/kalymnos|Kalymnos guidebook]]
                - [[projects/cut-tracker|Cut Tracker]]
                - [Apple HIG](https://developer.apple.com/design/human-interface-guidelines/)

                ## Mixed Notes

                - [[projects/spiti|Spiti+]] — stays a normal bullet when mixed
                - Plain bullet item without a link
                """)
                store.edit("projects/spiti.md", text: """
                ---
                short-description: Shared Markdown workspace for household notes and peer sync
                ---
                # Spiti+

                Shared household notes app.
                """)
                store.edit("projects/pod0.md", text: """
                ---
                icon: 🎙️
                short-description: Podcast player with transcripts and conversational playback
                description: Podcast player with transcripts and conversational playback
                ---
                # Pod0

                Podcast player.
                """)
                store.edit("projects/kalymnos.md", text: """
                ---
                icon: 🧗
                short-description: Offline climbing guide with topos, logbook and Watch timer
                ---
                # Kalymnos guidebook

                Climbing guide.
                """)
                store.edit("projects/cut-tracker.md", text: """
                ---
                short-description: iPhone and Apple Watch weight tracker
                ---
                # Cut Tracker

                Weight tracker.
                """)
            }
            if reviewScenario == .inlinedViewsShowcase, store.paths.isEmpty {
                store.seedDefaultViewNotesIfNeeded()
                store.edit(WorkspacePath.rootStoragePath, text: """
                # Weekly Hub

                Active household tasks stay live right inside our weekly note.

                ```spiti-view
                {
                  "extends": "views/todos",
                  "limit": 4
                }
                ```

                Quick folder summary for ongoing project checklists:

                ```spiti-view
                {
                  "title": "Project Lists",
                  "viewAs": "todos",
                  "todoLayout": "list",
                  "limit": 5,
                  "where": {
                    "all": [
                      ["type", "=", "todo"],
                      ["status", "!=", "done"],
                      ["path", "under", "projects"]
                    ]
                  }
                }
                ```
                """)
                store.edit("projects/kitchen.md", text: """
                ---
                icon: 🍳
                due: 2026-12-20
                ---
                # Kitchen Refresh

                - [ ] Compare porcelain tiles #renovation
                  - [ ] Request matte cream sample
                - [ ] Order brushed brass pulls #renovation
                """)
                store.edit("projects/errands.md", text: """
                ---
                icon: 🛍️
                ---
                # Weekend Errands

                - [ ] Pick up espresso beans #weekend
                - [ ] Drop off library books
                """)
                store.edit("travel/ferry.md", text: """
                ---
                icon: ⛴️
                ---
                # Island Ferry

                - [ ] Confirm car deck boarding time #travel
                """)
            }
            if reviewScenario == .noteImageDisplay, store.paths.isEmpty {
                for (name, size) in [("tall", CGSize(width: 320, height: 560)), ("wide", CGSize(width: 480, height: 120))] {
                    if let data = Self.makeEdgeMarkedPhotoJPEG(size: size) {
                        Self.seedAsset(data, at: "assets/\(name).jpg", in: store)
                    }
                }
                store.edit(WorkspacePath.rootStoragePath, text: """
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
                    Self.seedAsset(sampleJPEG, at: sampleAssetPath, in: store)
                }
                let calendar = Calendar.current
                let tomorrow = NoteDocument.formatISODate(calendar.date(byAdding: .day, value: 1, to: Date()) ?? Date())
                let inThreeDays = NoteDocument.formatISODate(calendar.date(byAdding: .day, value: 3, to: Date()) ?? Date())

                store.edit(WorkspacePath.rootStoragePath, text: """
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

                store.edit(WorkspacePath.rootStoragePath, text: """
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

                store.edit(WorkspacePath.rootStoragePath, text: """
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

                store.edit(WorkspacePath.rootStoragePath, text: """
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
                store.edit(WorkspacePath.rootStoragePath, text: v3)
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
                ], for: WorkspacePath.rootStoragePath)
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
            Self.seedAsset(photo, at: "assets/shared-photo.jpg", in: athensStore)
        }
        athensStore.edit(WorkspacePath.rootStoragePath, text: """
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
            Self.seedAsset(photo, at: "assets/shared-photo.jpg", in: cabinStore)
        }
        cabinStore.edit(WorkspacePath.rootStoragePath, text: """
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
        try pool.persistRegistry(registry)
        try pool.writeSelectedLocation(athensLocation)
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

    @MainActor
    private static func seedAsset(_ data: Data, at path: String, in store: WorkspaceStore) {
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("spiti-seed-\(UUID().uuidString).bin")
        do {
            try data.write(to: tempURL, options: .atomic)
            defer { try? FileManager.default.removeItem(at: tempURL) }
            _ = try store.importAsset(fromFileURL: tempURL, atAssetPath: path)
        } catch {}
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

#if targetEnvironment(macCatalyst)
private struct DetachedWorkspaceWindowHost: View {
    @ObservedObject var pool: WorkspacePool
    let target: DetachedWindowTarget
    let openSettingsWindow: () -> Void

    @Environment(\.scenePhase) private var phase
    @Environment(\.openWindow) private var openWindow
    @State private var windowID = UUID()
    @State private var windowSceneID: String?
    @State private var hostedScene: UIWindowScene?
    @State private var loadState: AppLoadState = .loading
    @State private var activeTitle: String?
    @State private var pendingDeepLink: SpitiNoteDeepLink?

    private func closeDetachedScene() {
        guard let hostedScene else { return }
        UIApplication.shared.requestSceneSessionDestruction(
            hostedScene.session,
            options: nil,
            errorHandler: nil
        )
    }

    private func configureMacWindow(_ windowScene: UIWindowScene) {
        let trimmedTitle = activeTitle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !trimmedTitle.isEmpty {
            windowScene.title = trimmedTitle
        } else if case .ready(let session) = loadState,
                  let groupName = session.store.groupName,
                  !groupName.isEmpty {
            windowScene.title = groupName
        } else {
            windowScene.title = "Spiti+"
        }
        windowScene.titlebar?.titleVisibility = .hidden
        windowScene.sizeRestrictions?.minimumSize = CGSize(width: 480, height: 360)
        windowScene.sizeRestrictions?.maximumSize = CGSize(
            width: CGFloat.greatestFiniteMagnitude,
            height: CGFloat.greatestFiniteMagnitude
        )
        windowScene.sizeRestrictions?.allowsFullScreen = true
        for window in windowScene.windows {
            MacKeyModifiers.installTrackerIfNeeded(on: window)
        }
    }

    private func applySession(_ session: WorkspaceSession) {
        loadState = .ready(session)
        pool.registerWindow(windowID, location: session.location, isActive: phase == .active, isDetached: true)
        if let hostedScene {
            configureMacWindow(hostedScene)
        }
    }

    private func openTargetWorkspace() async {
        do {
            if let warm = pool.cachedSession(for: target.location) {
                applySession(warm)
                return
            }
            let session = try await pool.openSession(for: target.location, priority: .userInitiated)
            applySession(session)
        } catch {
            loadState = .failed
        }
    }

    var body: some View {
        Group {
            switch loadState {
            case .loading:
                ProgressView("Opening…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .ready(let session):
                WorkspaceRootView(
                    store: session.store,
                    sync: session.coordinator,
                    agentStore: session.agentStore,
                    joinedGroups: pool.groupRegistry.sortedGroups,
                    activeGroupLocation: session.location,
                    switchGroup: { _ in },
                    openSettings: openSettingsWindow,
                    openGroupInNewWindow: nil,
                    windowSceneID: windowSceneID,
                    pendingDeepLink: $pendingDeepLink,
                    showsSidebar: false,
                    initialDetachedTarget: target,
                    onDetachedTitleChange: { nextTitle in
                        guard activeTitle != nextTitle else { return }
                        activeTitle = nextTitle
                        if let hostedScene {
                            configureMacWindow(hostedScene)
                        }
                    }
                )
                .id(ObjectIdentifier(session.coordinator))
            case .failed:
                ContentUnavailableView(
                    "Workspace Unavailable",
                    systemImage: "exclamationmark.triangle",
                    description: Text("Close this window or reopen the workspace from the main window.")
                )
            }
        }
        .background(
            WindowSceneAccessor { scene in
                hostedScene = scene
                windowSceneID = scene.session.persistentIdentifier
                configureMacWindow(scene)
            }
            .frame(width: 0, height: 0)
        )
        .frame(minWidth: 480, minHeight: 360)
        .onAppear {
            if let hostedScene {
                configureMacWindow(hostedScene)
            }
        }
        .task {
            if case .loading = loadState {
                await openTargetWorkspace()
            }
        }
        .onDisappear {
            pool.unregisterWindow(windowID)
        }
        .onOpenURL { url in
            guard let deepLink = SpitiNoteDeepLink(url: url) else { return }
            let targetLocation: WorkspaceLocation = {
                if let groupID = deepLink.groupID,
                   let matched = pool.groupRegistry.sortedGroups.first(where: { $0.groupID == groupID })?.location {
                    return matched
                }
                return target.location
            }()
            if deepLink.disposition == .newWindow {
                Task {
                    let session: WorkspaceSession?
                    if let warm = pool.cachedSession(for: targetLocation) {
                        session = warm
                    } else {
                        session = try? await pool.openSession(for: targetLocation, priority: .userInitiated)
                    }
                    guard let session,
                          let selection = session.store.resolveSelection(forDeepLinkPath: deepLink.path)
                    else {
                        return
                    }
                    let isDraft: Bool
                    if case .newDraft = selection { isDraft = true } else { isDraft = false }
                    openWindow(
                        id: "detached",
                        value: DetachedWindowTarget(
                            location: targetLocation,
                            sidebarSelection: selection,
                            autoFocus: isDraft
                        )
                    )
                }
                return
            }
            let primaryWindowID = pool.preferredWindowID(for: targetLocation, fallback: windowID)
            if primaryWindowID != windowID {
                pool.routeDeepLink(deepLink, toWindowID: primaryWindowID)
            } else {
                pendingDeepLink = deepLink
            }
        }
        .onChange(of: phase) { _, newPhase in
            if newPhase == .active {
                if let hostedScene {
                    configureMacWindow(hostedScene)
                }
                if let windowSceneID {
                    MacWorkspaceCommandRouter.shared.markActive(sceneID: windowSceneID)
                }
            }
            pool.setWindowActive(windowID, isActive: newPhase == .active)
        }
        .onChange(of: pool.sessionRevision) { _, _ in
            if pool.redirectedLocations[target.location] != nil {
                closeDetachedScene()
                return
            }
            if case .ready(let current) = loadState,
               let latest = pool.cachedSession(for: target.location),
               latest !== current {
                applySession(latest)
            }
        }
    }
}
#endif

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
    var windowSceneID: String? = nil
    let changeFolder: (URL?) throws -> Void
    let switchGroup: (JoinedGroupEntry) async throws -> Void
    var openGroupInNewWindow: ((JoinedGroupEntry) -> Void)? = nil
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
        sync.needsOnboarding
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
                    openGroupInNewWindow: openGroupInNewWindow,
                    windowSceneID: windowSceneID,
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
