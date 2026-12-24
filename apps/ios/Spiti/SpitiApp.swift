import NotesPeer
import OSLog
import SwiftUI
import UniformTypeIdentifiers

struct WorkspaceLoadFailure: Equatable {
    let title: String
    let message: String
    let showsChooseFolder: Bool
    let showsUseAppStorage: Bool

    init(error: Error, hasFolder: Bool, isMac: Bool) {
        let isFolderFailure = hasFolder || (error is NotesFolderError)
        self.title = isFolderFailure ? "Notes folder unavailable" : "Notes unavailable"
        self.message = Self.describe(error, isFolderFailure: isFolderFailure)
        self.showsChooseFolder = isMac && isFolderFailure
        self.showsUseAppStorage = hasFolder
    }

    static func describe(_ error: Error, isFolderFailure: Bool) -> String {
        if let folderError = error as? NotesFolderError,
           let description = folderError.errorDescription?.trimmingCharacters(in: .whitespacesAndNewlines),
           !description.isEmpty {
            return description
        }
        if let localized = error as? LocalizedError,
           let description = localized.errorDescription?.trimmingCharacters(in: .whitespacesAndNewlines),
           !description.isEmpty {
            return description
        }
        let fallback = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
        if !fallback.isEmpty {
            return fallback
        }
        return isFolderFailure
            ? "Reconnect the folder or choose another one."
            : String(describing: error)
    }
}

private enum AppLoadState {
    case loading
    case ready(WorkspaceSession)
    case failed(WorkspaceLoadFailure)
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

#if targetEnvironment(macCatalyst)
final class SpitiHeadlessSuppressionSceneDelegate: NSObject, UIWindowSceneDelegate {
    func scene(
        _ scene: UIScene,
        willConnectTo session: UISceneSession,
        options connectionOptions: UIScene.ConnectionOptions
    ) {
        // One-shot suppression: consume the flag immediately so subsequent Spotlight,
        // Finder, `open -a Spiti+.app`, or `spiti://` launches open windows normally.
        MainActor.assumeIsolated {
            SpitiMacAppDelegate.allowWindowCreation()
        }
        UIApplication.shared.requestSceneSessionDestruction(session, options: nil, errorHandler: nil)
    }
}

final class SpitiMacAppDelegate: UIResponder, UIApplicationDelegate {
    @MainActor static var suppressInitialHeadlessScene: Bool = ProcessInfo.isHeadlessCliLaunch
    @MainActor private static weak var boundPool: WorkspacePool?
    private var terminateObserver: NSObjectProtocol?

    @MainActor
    static func allowWindowCreation() {
        suppressInitialHeadlessScene = false
    }

    @MainActor
    static func bindPool(_ pool: WorkspacePool) {
        boundPool = pool
        guard !ProcessInfo.isBenchmarkIsolated,
              ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil
        else {
            return
        }
        MacRestartCoordinator.shared.isHeadlessBackgroundProvider = { [weak pool] in
            guard let pool else { return true }
            return !pool.hasOpenWindow
        }
        MacRestartCoordinator.shared.startIfNeeded()
        Task { @MainActor [weak pool] in
            // Open and register all joined groups BEFORE binding the control socket so
            // cold-start and post-restart CLI callers never observe an empty group list.
            await pool?.prewarmAllJoinedGroupsForControlHost()
            await Task.detached(priority: .utility) {
                MacControlHostBridge.shared.start()
            }.value
        }
        MacAppCommandServer.shared.start { [weak pool] command in
            guard let pool else {
                return .failure("Workspace host is not ready.")
            }
            // Foreground UI commands explicitly allow window creation.
            switch command {
            case .navigate(let nav) where nav.activate:
                SpitiMacAppDelegate.allowWindowCreation()
                MacMenuBarBridge.shared.activateApp()
            case .run(let run) where run.activate:
                SpitiMacAppDelegate.allowWindowCreation()
                MacMenuBarBridge.shared.activateApp()
            default:
                break
            }
            return await pool.handleCommand(command)
        }
        MacControlHostBridge.shared.setUiCommandBridge(MacAppCommandServer.shared.uiCommandBridge)
    }

    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        MainActor.assumeIsolated {
            MacKeyModifiers.installLiveMonitorIfNeeded()
        }
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil &&
           !ProcessInfo.isBenchmarkIsolated {
            MainActor.assumeIsolated {
                MacMenuBarBridge.shared.install(
                    initiallyVisible: !ProcessInfo.isHeadlessCliLaunch,
                    onOpen: {
                        SpitiMacAppDelegate.allowWindowCreation()
                        MacMenuBarBridge.shared.activateApp()
                        if Self.boundPool?.hasOpenWindow != true {
                            if !WorkspaceCommandRouter.shared.openNewWindowIfAvailable() {
                                UIApplication.shared.requestSceneSessionActivation(
                                    nil,
                                    userActivity: nil,
                                    options: nil,
                                    errorHandler: nil
                                )
                            }
                        }
                    },
                    onNewWindow: {
                        SpitiMacAppDelegate.allowWindowCreation()
                        MacMenuBarBridge.shared.activateApp()
                        if !WorkspaceCommandRouter.shared.openNewWindowIfAvailable() {
                            UIApplication.shared.requestSceneSessionActivation(
                                nil,
                                userActivity: nil,
                                options: nil,
                                errorHandler: nil
                            )
                        }
                    },
                    onQuit: {
                        MacControlHostBridge.shared.stop()
                        MacAppCommandServer.shared.stop()
                        MacMenuBarBridge.shared.tearDown()
                    }
                )
            }
            terminateObserver = NotificationCenter.default.addObserver(
                forName: UIApplication.willTerminateNotification,
                object: nil,
                queue: .main
            ) { _ in
                MacControlHostBridge.shared.stop()
                MacAppCommandServer.shared.stop()
                MainActor.assumeIsolated {
                    MacMenuBarBridge.shared.tearDown()
                }
            }
        }
        return true
    }

    func application(
        _ application: UIApplication,
        configurationForConnecting connectingSceneSession: UISceneSession,
        options: UIScene.ConnectionOptions
    ) -> UISceneConfiguration {
        let shouldSuppress = MainActor.assumeIsolated {
            Self.suppressInitialHeadlessScene && connectingSceneSession.role == .windowApplication
        }
        if shouldSuppress {
            let config = UISceneConfiguration(name: "HeadlessSuppression", sessionRole: connectingSceneSession.role)
            config.delegateClass = SpitiHeadlessSuppressionSceneDelegate.self
            return config
        }
        return UISceneConfiguration(name: nil, sessionRole: connectingSceneSession.role)
    }

    override func buildMenu(with builder: UIMenuBuilder) {
        super.buildMenu(with: builder)
        guard builder.system == .main else { return }
        let closeMenuItem: UIMenuElement = MainActor.assumeIsolated {
            let isLauncherOpen = WorkspaceCommandRouter.shared.menuCapabilities.isLauncherOpen
            if let binding = KeymapStore.shared.activeBinding(
                for: .command(id: CommandID.close),
                isLauncherOpen: isLauncherOpen
            ) {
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
            WorkspaceCommandRouter.shared.dispatchInteractive(.command(id: CommandID.close))
        }
    }
}
#endif

extension ProcessInfo {
    /// True when running with `SPITI_DEV_ISOLATION=1` to keep dev state/sockets separate from release.
    static let isDevIsolated: Bool = {
        processInfo.environment["SPITI_DEV_ISOLATION"] == "1"
    }()

    /// True when launched silently by the `spiti` CLI or relauncher in background menu-bar mode.
    static let isHeadlessCliLaunch: Bool = {
        if processInfo.environment["SPITI_HEADLESS_LAUNCH"] == "1" {
            return true
        }
        return processInfo.arguments.contains("--headless-launch")
    }()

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
    private let captureDrainer = CaptureSpoolDrainer()

    init() {
        let dir = Self.resolvedStorageDirectory()
        let prefs = SpitiAppPreferences.resolve()
        #if targetEnvironment(macCatalyst)
        if !SpitiAppPreferences.isRunningUnitTestHost && !ProcessInfo.isBenchmarkIsolated && !ProcessInfo.isDevIsolated {
            #if DEBUG
            let isReview = SpitiReviewFixtures.reviewStorageDirectory() != nil
            #else
            let isReview = false
            #endif
            if !isReview {
                _ = MacUnsandboxedMigration.migrateDefaultIfNeeded(preferences: prefs)
            }
        }
        #endif
        let pool = WorkspacePool(
            storageDirectory: dir,
            preferences: prefs,
            sharingEnabled: !SpitiAppPreferences.isRunningUnitTestHost
        )
        #if DEBUG && (targetEnvironment(simulator) || targetEnvironment(macCatalyst))
        SpitiReviewFixtures.configurePool(pool)
        #endif
        #if targetEnvironment(macCatalyst)
        pool.registerPoolAppCommands()
        SpitiMacAppDelegate.bindPool(pool)
        #endif
        if !SpitiAppPreferences.isRunningUnitTestHost && !ProcessInfo.isBenchmarkIsolated {
            MainThreadHitchWatchdog.shared.configure(preferences: prefs)
            #if !targetEnvironment(macCatalyst)
            CaptureBackgroundDrain.register(pool: pool, drainer: captureDrainer)
            #endif
        }
        _pool = StateObject(wrappedValue: pool)
    }

    private static func resolvedStorageDirectory() -> URL {
        if SpitiAppPreferences.isRunningUnitTestHost {
            return URL.temporaryDirectory
                .appendingPathComponent("SpitiUnitTestHost", isDirectory: true)
                .appendingPathComponent(String(ProcessInfo.processInfo.processIdentifier), isDirectory: true)
        }
        if let benchmarkDir = ProcessInfo.benchmarkStorageDirectory {
            return benchmarkDir
        }
        if ProcessInfo.isDevIsolated {
            return URL.applicationSupportDirectory
                .appendingPathComponent("Spiti-Dev", isDirectory: true)
        }
        #if DEBUG && (targetEnvironment(simulator) || targetEnvironment(macCatalyst))
        if let reviewDirectory = SpitiReviewFixtures.reviewStorageDirectory() {
            return reviewDirectory
        }
        #endif
        return URL.applicationSupportDirectory
            .appendingPathComponent("Spiti", isDirectory: true)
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
        MacSceneActivator.activateOrOpen(sceneID: "settings", openWindow: openWindow)
        #endif
    }

    private func closeSettingsWindow() {
        #if targetEnvironment(macCatalyst)
        dismissWindow(id: "settings")
        #endif
    }

    #if targetEnvironment(macCatalyst)
    private func presentMacOpenFolderPicker() {
        MacFolderPickerCoordinator.shared.pickFolder { url in
            Task { @MainActor in
                do {
                    let opened = try await pool.openLocalFolder(at: url)
                    openWindow(id: "workspace", value: opened.location)
                } catch {
                    // Errors from inaccessible folders are logged; user sees standard system feedback if needed.
                }
            }
        }
    }
    #endif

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
            let _ = {
                #if targetEnvironment(macCatalyst)
                SpitiAppCommandRegistration.register(
                    opener: AppWindowOpener(
                        openNewWindow: { openWindow(id: "workspace") },
                        openWorkspaceWindow: { location in openWindow(id: "workspace", value: location) },
                        openFolderPicker: { presentMacOpenFolderPicker() }
                    ),
                    canOpenSettings: { canOpenSettings },
                    openSettings: { openSettingsWindow() }
                )
                #else
                SpitiAppCommandRegistration.register(
                    opener: AppWindowOpener(openNewWindow: { openWindow(id: "workspace") }),
                    canOpenSettings: { false },
                    openSettings: {}
                )
                #endif
            }()
            SpitiCommands(canOpenSettings: canOpenSettings)
        }

        #if targetEnvironment(macCatalyst)
        WindowGroup("Settings", id: "settings") {
            settingsWindowContent
                .frame(minWidth: 660, minHeight: 460)
        }
        .defaultSize(width: 720, height: 520)

        WindowGroup("Pending Updates", id: "pending-updates") {
            NavigationStack {
                MacPendingUpdatesPaneView(
                    appearance: pool.focusedSession?.store.appAppearanceSettings ?? .default
                )
            }
            .frame(minWidth: 520, minHeight: 380)
        }
        .defaultSize(width: 640, height: 520)

        WindowGroup("Performance Dashboard", id: "performance-dashboard") {
            NavigationStack {
                PerformanceDiagnosticsView()
            }
            .frame(minWidth: 720, minHeight: 540)
        }
        .defaultSize(width: 980, height: 700)

        WindowGroup("Lightbox", id: "lightbox") {
            MacLightboxWindowHost()
        }
        .defaultSize(width: 1120, height: 780)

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
                },
                promoteLocalWorkspace: { name, displayName in
                    _ = try await pool.promoteLocalWorkspaceToSync(
                        location: targetLocation,
                        name: name,
                        displayName: displayName
                    )
                },
                openLocalFolder: {
                    #if targetEnvironment(macCatalyst)
                    presentMacOpenFolderPicker()
                    #endif
                }
            )
        } else {
            ContentUnavailableView("No Active Workspace", systemImage: "house")
        }
    }
}

private struct WorkspaceWindowHost: View {
    private static let logger = Logger(subsystem: "app.pfer.spiti", category: "SpitiApp")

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
    @State private var uriErrorAlert: String?
    @State private var activeLocation: WorkspaceLocation = .legacyRoot
    @State private var showingSettings = false
    @State private var showingAddDevice = false

    private var storageDirectory: URL { pool.storageDirectory }
    private var profileStore: UserProfileStore { pool.profileStore }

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
            if UIReviewScenario.current == .inviteWelcome {
                ReviewInviteWelcomeHost()
            } else if UIReviewScenario.current == .shareInvite {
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
                let sceneID = scene.session.persistentIdentifier
                windowSceneID = sceneID
                if phase == .active {
                    ActiveSceneTracker.shared.markActive(sceneID: sceneID)
                }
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
            #if !targetEnvironment(macCatalyst)
            if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil,
               !ProcessInfo.isBenchmarkIsolated {
                CaptureIndexPublisher.publish(from: pool)
                _ = await CaptureSpoolDrainer().drain(into: pool)
            }
            #endif
        }
        .onDisappear {
            if let windowSceneID {
                ActiveSceneTracker.shared.remove(sceneID: windowSceneID)
            }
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
        .onChange(of: pool.pendingIncomingURL) { _, delivery in
            guard let delivery, delivery.windowID == windowID else { return }
            pool.consumePendingIncomingURL(delivery.token)
            closeSettings()
            incomingURL = delivery.url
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
        .alert(
            "Couldn’t Open Link",
            isPresented: Binding(
                get: { uriErrorAlert != nil },
                set: { if !$0 { uriErrorAlert = nil } }
            )
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(uriErrorAlert ?? "")
        }
        #endif
        .onChange(of: phase) { _, newPhase in
            if newPhase == .active {
                #if targetEnvironment(macCatalyst)
                if let hostedScene {
                    configureMacWindow(hostedScene)
                }
                #else
                if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil,
                   !ProcessInfo.isBenchmarkIsolated {
                    CaptureIndexPublisher.publish(from: pool)
                    Task {
                        _ = await CaptureSpoolDrainer().drain(into: pool)
                        CaptureIndexPublisher.publish(from: pool)
                    }
                }
                #endif
                if let windowSceneID {
                    ActiveSceneTracker.shared.markActive(sceneID: windowSceneID)
                }
            } else if newPhase == .background {
                #if !targetEnvironment(macCatalyst)
                if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil,
                   !ProcessInfo.isBenchmarkIsolated {
                    CaptureIndexPublisher.publish(from: pool)
                    CaptureBackgroundDrain.scheduleIfPending()
                }
                #endif
            }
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
            guard let latest = pool.cachedSession(for: activeLocation) else { return }
            switch loadState {
            case .ready(let current) where latest !== current:
                applySession(latest)
            case .failed:
                Self.logger.notice(
                    "Auto-recovered failed workspace window for \(activeLocation.storageIdentifier, privacy: .public)"
                )
                applySession(latest)
            case .loading, .ready:
                break
            }
        }
    }

    #if targetEnvironment(macCatalyst)
    private func handleIncomingURL(_ url: URL) {
        Task {
            let result = await pool.openExternalURI(
                WorkspaceURIAddress(url.absoluteString), disposition: nil, activate: true
            )
            switch result {
            case .executed: break
            case .failed(let reason), .unavailable(let reason): uriErrorAlert = reason
            case .staleTarget: uriErrorAlert = "Could not open \(url.absoluteString)."
            }
        }
    }

    private func configureMacWindow(_ windowScene: UIWindowScene) {
        let sceneID = windowScene.session.userInfo?["com.apple.SwiftUI.sceneID"] as? String
        guard sceneID == nil || sceneID == "workspace" else {
            return
        }
        if case .ready(let session) = loadState {
            if let groupName = session.store.groupName, !groupName.isEmpty {
                windowScene.title = groupName
            } else if let folderName = session.store.folder?.url.lastPathComponent, !folderName.isEmpty {
                windowScene.title = folderName
            } else {
                windowScene.title = "Spiti+"
            }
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
        pool.registerWindow(
            windowID,
            location: session.location,
            isActive: phase == .active,
            windowSceneID: windowSceneID
        )
        #if targetEnvironment(macCatalyst)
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
        #if DEBUG
        if let reviewOpenPath = ProcessInfo.processInfo.environment["SPITI_UI_REVIEW_OPEN_PATH"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !reviewOpenPath.isEmpty {
            pendingDeepLink = SpitiNoteDeepLink(groupID: session.store.groupID, path: reviewOpenPath)
        }
        #endif
        #endif
    }

    private var sceneOwnedURIOpener: ((WorkspaceOwnedURI, OpenDisposition?, Bool) async -> CommandDispatchResult)? {
        #if targetEnvironment(macCatalyst)
        return pool.openOwnedURI
        #else
        return nil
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
                incomingURL: $incomingURL,
                pendingDeepLink: $pendingDeepLink,
                joinedGroups: pool.groupRegistry.sortedGroups,
                activeGroupLocation: activeLocation,
                windowSceneID: windowSceneID,
                onActiveLayoutChanged: { layoutID in
                    pool.setWindowActiveLayout(layoutID, for: windowID)
                },
                tryFocusOtherWindowOwningLayout: { layoutID in
                    guard let ownerID = pool.windowOwning(
                        layoutID: layoutID,
                        in: activeLocation,
                        excluding: windowID
                    ) else {
                        return false
                    }
                    return pool.focusWindow(ownerID)
                },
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
                openAddDevice: { showingAddDevice = true },
                closeSettings: closeSettings,
                openOwnedURI: sceneOwnedURIOpener
            )
            .environment(session.calendarMirror)
            .id(ObjectIdentifier(sync))
            .sheet(isPresented: $showingAddDevice) {
                NavigationStack {
                    AddDevicePairingView(
                        sync: sync,
                        joinedGroups: pool.groupRegistry.sortedGroups,
                        activeGroupLocation: activeLocation,
                        displayName: sync.store.displayName,
                        avatarData: sync.store.avatarData,
                        pairingCoordinator: pool.pairingCoordinator
                    )
                }
            }
            .sheet(isPresented: $showingSettings) {
                SettingsView(
                    store: sync.store,
                    sync: sync,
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
                    quickCaptureHost: .make(pool: pool),
                    pairingCoordinator: pool.pairingCoordinator,
                    acceptPairingLink: { link in
                        let result = try await pool.acceptPairing(link, from: sync, in: windowID)
                        if let target = result.target {
                            applySession(target)
                        }
                        return result.count
                    },
                    promoteLocalWorkspace: { name, displayName in
                        let promoted = try await pool.promoteLocalWorkspaceToSync(
                            location: activeLocation,
                            name: name,
                            displayName: displayName
                        )
                        applySession(promoted)
                    },
                    openLocalFolder: DevicePlatform.isMac ? {
                        #if targetEnvironment(macCatalyst)
                        MacFolderPickerCoordinator.shared.pickFolder { url in
                            Task { @MainActor in
                                if let opened = try? await pool.openLocalFolder(at: url) {
                                    openWindow(id: "workspace", value: opened.location)
                                }
                            }
                        }
                        #endif
                    } : nil
                )
            }
        case .failed(let failure):
            ContentUnavailableView {
                Label(failure.title, systemImage: "exclamationmark.triangle")
            } description: {
                Text(failure.message)
            } actions: {
                Button("Try again") {
                    Task { await openInitialWorkspace() }
                }
                .buttonStyle(.borderedProminent)
                .tint(Color.spitiAccent)
                if failure.showsChooseFolder {
                    ChooseNotesFolderButton { result in
                        recoverFolder(result)
                    }
                }
                if failure.showsUseAppStorage {
                    Button("Use app storage") { recoverFolder(.success(nil)) }
                }
            }
        }
    }

    private func openInitialWorkspace() async {
        do {
            pool.reloadRegistryFromDisk()
            var location = try requestedLocation ?? pool.selectedLocation()
            activeLocation = location
            let folder = try pool.resolveFolder(for: location)
            #if DEBUG && (targetEnvironment(simulator) || targetEnvironment(macCatalyst))
            if folder == nil, UIReviewScenario.current == .multiHouseholdShowcase, pool.groupRegistry.groups.isEmpty {
                location = try SpitiReviewFixtures.seedMultiHouseholdShowcase(pool: pool)
                activeLocation = location
            }
            #endif

            let session: WorkspaceSession
            if let warm = pool.cachedSession(for: location) {
                session = warm
            } else {
                #if DEBUG && (targetEnvironment(simulator) || targetEnvironment(macCatalyst))
                if let scenario = UIReviewScenario.current {
                    let store = try SpitiReviewFixtures.makeReviewStore(
                        scenario: scenario,
                        folder: folder,
                        location: location,
                        storageDirectory: storageDirectory,
                        profileStore: profileStore
                    )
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
        } catch is CancellationError {
            return
        } catch {
            if Task.isCancelled { return }
            let hasFolder = pool.bookmarkData(for: activeLocation) != nil
            let failure = WorkspaceLoadFailure(
                error: error,
                hasFolder: hasFolder,
                isMac: DevicePlatform.isMac
            )
            Self.logger.error(
                "Failed to open workspace \(activeLocation.storageIdentifier, privacy: .public) (hasFolder=\(hasFolder)): \(String(describing: error), privacy: .public)"
            )
            loadState = .failed(failure)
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
            let hasFolder = pool.bookmarkData(for: activeLocation) != nil
            let failure = WorkspaceLoadFailure(
                error: error,
                hasFolder: hasFolder,
                isMac: DevicePlatform.isMac
            )
            Self.logger.error(
                "Failed to recover folder for \(activeLocation.storageIdentifier, privacy: .public): \(String(describing: error), privacy: .public)"
            )
            loadState = .failed(failure)
        }
    }
}

#if targetEnvironment(macCatalyst)
private struct MacPhotoLightboxContainer: View {
    let session: PhotoLightboxSession
    let weakStore: WeakObjectBox<WorkspaceStore>
    @State private var assetRevision = 0

    var body: some View {
        let _ = assetRevision
        if let store = weakStore.value {
            PhotoLightboxView(
                session: session,
                imageLoader: { [weak store] assetPath in
                    store?.image(for: assetPath)
                }
            )
            .onReceive(store.$assetRevisionTick) { tick in
                if assetRevision != tick {
                    assetRevision = tick
                }
            }
        } else {
            PhotoLightboxView(
                session: session,
                imageLoader: { _ in nil }
            )
        }
    }
}

private struct MacLightboxWindowHost: View {
    @Environment(\.dismiss) private var dismiss
    private let presenter = MacLightboxPresenter.shared
    @State private var lastPresentedID: UUID?

    var body: some View {
        Group {
            switch presenter.activeContent {
            case .photos(let id, let session, let weakStore):
                MacPhotoLightboxContainer(session: session, weakStore: weakStore)
                    .id(id)
            case .mermaid(let id, let code, let allowsEditing, let onRequestEdit):
                LightboxContentView(
                    content: .mermaid(code: code, allowsEditing: allowsEditing, onRequestEdit: onRequestEdit),
                    onDismissWithAction: { action in
                        action()
                        dismiss()
                    }
                )
                .id(id)
            case nil:
                Color.clear
            }
        }
        .frame(minWidth: 480, minHeight: 360)
        .background(
            WindowSceneAccessor { scene in
                configureLightboxScene(scene)
            }
            .frame(width: 0, height: 0)
        )
        .onAppear {
            if let id = presenter.activeContent?.id {
                lastPresentedID = id
            }
        }
        .onChange(of: presenter.activeContent?.id) { _, newID in
            if let newID {
                lastPresentedID = newID
            }
        }
        .task {
            if presenter.activeContent == nil {
                dismiss()
            }
        }
        .onDisappear {
            presenter.clear(ifID: lastPresentedID)
        }
    }

    private func configureLightboxScene(_ windowScene: UIWindowScene) {
        windowScene.title = "Lightbox"
        windowScene.titlebar?.toolbar = nil
        windowScene.titlebar?.titleVisibility = .hidden
        windowScene.titlebar?.separatorStyle = .none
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
}

private struct DetachedWorkspaceWindowHost: View {
    private static let logger = Logger(subsystem: "app.pfer.spiti", category: "SpitiApp")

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
        } catch is CancellationError {
            return
        } catch {
            if Task.isCancelled { return }
            let hasFolder = pool.bookmarkData(for: target.location) != nil
            let failure = WorkspaceLoadFailure(
                error: error,
                hasFolder: hasFolder,
                isMac: DevicePlatform.isMac
            )
            Self.logger.error(
                "Failed to open detached workspace \(target.location.storageIdentifier, privacy: .public): \(String(describing: error), privacy: .public)"
            )
            loadState = .failed(failure)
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
                    joinedGroups: pool.groupRegistry.sortedGroups,
                    activeGroupLocation: session.location,
                    switchGroup: { _ in },
                    openSettings: openSettingsWindow,
                    openGroupInNewWindow: nil,
                    windowSceneID: windowSceneID,
                    pendingDeepLink: $pendingDeepLink,
                    onOpenOwnedURI: pool.openOwnedURI,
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
                .environment(session.calendarMirror)
                .id(ObjectIdentifier(session.coordinator))
            case .failed(let failure):
                ContentUnavailableView {
                    Label(failure.title, systemImage: "exclamationmark.triangle")
                } description: {
                    Text(failure.message)
                } actions: {
                    Button("Try again") {
                        Task { await openTargetWorkspace() }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Color.spitiAccent)
                }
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
            if let windowSceneID {
                ActiveSceneTracker.shared.remove(sceneID: windowSceneID)
            }
            pool.unregisterWindow(windowID)
        }
        .onOpenURL { url in
            guard let deepLink = SpitiNoteDeepLink(url: url) else { return }
            let targetLocation: WorkspaceLocation = {
                if let matched = pool.groupRegistry.entry(matching: deepLink)?.location {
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
                    ActiveSceneTracker.shared.markActive(sceneID: windowSceneID)
                }
            }
            pool.setWindowActive(windowID, isActive: newPhase == .active)
        }
        .onChange(of: pool.sessionRevision) { _, _ in
            if pool.redirectedLocations[target.location] != nil {
                closeDetachedScene()
                return
            }
            guard let latest = pool.cachedSession(for: target.location) else { return }
            switch loadState {
            case .ready(let current) where latest !== current:
                applySession(latest)
            case .failed:
                Self.logger.notice(
                    "Auto-recovered failed detached workspace window for \(target.location.storageIdentifier, privacy: .public)"
                )
                applySession(latest)
            case .loading, .ready:
                break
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
    @Binding var incomingURL: URL?
    @Binding var pendingDeepLink: SpitiNoteDeepLink?
    let joinedGroups: [JoinedGroupEntry]
    let activeGroupLocation: WorkspaceLocation
    var windowSceneID: String? = nil
    var onActiveLayoutChanged: ((WorkspaceLayoutID) -> Void)? = nil
    var tryFocusOtherWindowOwningLayout: ((WorkspaceLayoutID) -> Bool)? = nil
    let changeFolder: (URL?) throws -> Void
    let switchGroup: (JoinedGroupEntry) async throws -> Void
    var openGroupInNewWindow: ((JoinedGroupEntry) -> Void)? = nil
    let join: (NotesInvite) async throws -> Void
    let pair: (DevicePairingLink) async throws -> Int
    let create: (String, String) async throws -> Void
    let openSettings: () -> Void
    var openAddDevice: (() -> Void)? = nil
    let closeSettings: () -> Void
    let openOwnedURI: ((WorkspaceOwnedURI, OpenDisposition?, Bool) async -> CommandDispatchResult)?
    @State private var joining = false
    @State private var alertState: RootAlert?
    @State private var pendingExternalJoin: (invite: NotesInvite, groupName: String)?
    @State private var pendingExternalSwitch: JoinedGroupEntry?

    private var needsOnboarding: Bool {
        sync.needsOnboarding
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
                    joinedGroups: joinedGroups,
                    activeGroupLocation: activeGroupLocation,
                    switchGroup: switchGroup,
                    openSettings: openSettings,
                    closeSettingsForNavigation: closeSettings,
                    openAddDevice: openAddDevice,
                    openGroupInNewWindow: openGroupInNewWindow,
                    windowSceneID: windowSceneID,
                    onActiveLayoutChanged: onActiveLayoutChanged,
                    tryFocusOtherWindowOwningLayout: tryFocusOtherWindowOwningLayout,
                    pendingDeepLink: $pendingDeepLink,
                    onDeepLinkNoteMissing: {
                        alertState = RootAlert(
                            title: "Note Unavailable",
                            message: "That note is no longer in this workspace."
                        )
                    },
                    onOpenOwnedURI: openOwnedURI ?? { route, disposition, interactive in
                        guard interactive else {
                            return .unavailable(reason: "This link requires opening another workspace interactively.")
                        }
                        return await handleOwnedURI(route, disposition: disposition)
                    }
                )
            }
        }
        .onChange(of: incomingURL, initial: true) { _, url in
            guard let url else { return }
            incomingURL = nil
            if let route = WorkspaceOwnedURI(url: url) {
                Task { _ = await handleOwnedURI(route, disposition: nil) }
            } else {
                handleExternalInviteURL(url)
            }
        }
        .alert(alertState?.title ?? "Spiti+", isPresented: Binding(
            get: { alertState != nil }, set: { if !$0 { alertState = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(alertState?.message ?? "")
        }
        .alert(
            "Join “\(pendingExternalJoin?.groupName ?? "Workspace")”?",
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
            Text("You’ll switch to “\(pendingExternalJoin?.groupName ?? "this workspace")” while keeping your other workspaces in Settings.")
        }
        .alert(
            "You’re already in “\(pendingExternalSwitch?.name ?? "Workspace")”",
            isPresented: Binding(
                get: { pendingExternalSwitch != nil },
                set: { if !$0 { pendingExternalSwitch = nil } }
            )
        ) {
            Button("Switch to Workspace") {
                if let entry = pendingExternalSwitch {
                    pendingExternalSwitch = nil
                    Task {
                        do {
                            try await switchGroup(entry)
                        } catch {
                            alertState = RootAlert(title: "Couldn’t Switch Workspace", message: error.localizedDescription)
                        }
                    }
                }
            }
            Button("Cancel", role: .cancel) {
                pendingExternalSwitch = nil
            }
        } message: {
            Text("Switch to “\(pendingExternalSwitch?.name ?? "this workspace")” now?")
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

    private func handleOwnedURI(_ route: WorkspaceOwnedURI, disposition: OpenDisposition?) async -> CommandDispatchResult {
        switch route {
        case .note(let link):
            return await handleNoteDeepLink(link.withDisposition(disposition ?? link.disposition))
        case .invitation(let url):
            handleExternalInviteURL(url)
            return .unavailable(reason: "Complete the invitation in Spiti+.")
        case .folder:
            return .unavailable(reason: "Opening a local folder is available on Mac.")
        }
    }

    private func handleNoteDeepLink(_ deepLink: SpitiNoteDeepLink) async -> CommandDispatchResult {
        func unavailable(_ title: String, _ reason: String) -> CommandDispatchResult {
            alertState = RootAlert(title: title, message: reason)
            return .unavailable(reason: reason)
        }

        guard !needsOnboarding else {
            return unavailable("Note Unavailable", "Join or open a household workspace before opening a note link.")
        }
        closeSettings()
        let currentGroupID = sync.store.groupID
        if !deepLink.matches(
            groupID: currentGroupID,
            groupName: sync.store.groupName,
            matchesLocalWhenUnspecified: true
        ) {
            guard let entry = joinedGroups.first(where: {
                deepLink.matches(groupID: $0.groupID, groupName: $0.name, matchesLocalWhenUnspecified: false)
            }) else {
                return unavailable("Workspace Not Linked", "That household isn’t linked on this device.")
            }
            pendingDeepLink = deepLink
            do {
                try await switchGroup(entry)
            } catch {
                pendingDeepLink = nil
                alertState = RootAlert(title: "Couldn’t Open Note", message: error.localizedDescription)
                return .failed(reason: error.localizedDescription)
            }
        } else if deepLink.groupID == nil && deepLink.groupName == nil && currentGroupID != nil {
            return unavailable("Note Unavailable", "That link points to a local workspace that isn’t currently open.")
        } else {
            pendingDeepLink = deepLink
        }
        return .executed(nil)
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
        pendingExternalJoin = (invite, info?.groupName ?? "this workspace")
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
                        message: "This device is already linked to all of those workspaces."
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
                    message: "This invite may have been removed from the workspace. Try again when a member is online."
                )
            } catch let switchError as GroupSwitchError {
                alertState = RootAlert(title: "Spiti+ Invite", message: switchError.errorDescription ?? "Couldn’t join workspace.")
            } catch {
                alertState = RootAlert(
                    title: "Spiti+ Invite",
                    message: "Couldn’t reach anyone in this workspace. Try again when a member has Spiti+ open."
                )
            }
        }
    }
}

#if targetEnvironment(macCatalyst)
@MainActor
private final class MacFolderPickerCoordinator: NSObject, UIDocumentPickerDelegate {
    static let shared = MacFolderPickerCoordinator()
    private var completion: ((URL) -> Void)?

    func pickFolder(onSelect: @escaping (URL) -> Void) {
        guard let presenter = activeRootViewController() else { return }
        completion = onSelect
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.folder])
        picker.allowsMultipleSelection = false
        picker.delegate = self
        presenter.present(picker, animated: true)
    }

    private func activeRootViewController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
        let ordered = scenes.sorted { lhs, rhs in
            (lhs.activationState == .foregroundActive ? 0 : 1) < (rhs.activationState == .foregroundActive ? 0 : 1)
        }
        for scene in ordered {
            if let key = scene.windows.first(where: { $0.isKeyWindow })?.rootViewController {
                return topMost(from: key)
            }
            if let first = scene.windows.first?.rootViewController {
                return topMost(from: first)
            }
        }
        return nil
    }

    private func topMost(from root: UIViewController) -> UIViewController {
        var current = root
        while let presented = current.presentedViewController {
            current = presented
        }
        return current
    }

    nonisolated func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard let url = urls.first else { return }
        Task { @MainActor [weak self] in
            let handler = self?.completion
            self?.completion = nil
            handler?(url)
        }
    }

    nonisolated func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        Task { @MainActor [weak self] in
            self?.completion = nil
        }
    }
}
#endif
