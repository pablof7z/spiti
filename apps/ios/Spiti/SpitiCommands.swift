import SwiftUI
import UIKit

/// Result of dispatching a `CommandTarget` through `WorkspaceCommandRouter`.
enum CommandDispatchResult: Equatable, Sendable {
    case executed
    case unavailable(reason: String)
    case staleTarget(label: String)
}

/// Equatable snapshot of active-scene menu capabilities so SwiftUI `SpitiCommands`
/// only rebuilds the menu bar when a capability or `isLauncherOpen` actually changes.
struct CommandMenuCapabilities: Equatable, Sendable {
    var hasActiveWorkspace: Bool = false
    var canGoBack: Bool = false
    var canGoForward: Bool = false
    var hasNewContact: Bool = false
    var hasNewView: Bool = false
    var hasNewTab: Bool = false
    var hasReopenClosedTab: Bool = false
    var hasNewBrowserTab: Bool = false
    var hasSplitVertically: Bool = false
    var hasSplitHorizontally: Bool = false
    var hasClosePaneOrTab: Bool = false
    var hasFocusPane: Bool = false
    var hasPreviousTab: Bool = false
    var hasNextTab: Bool = false
    var hasSelectTabAtIndex: Bool = false
    var hasToggleSidebar: Bool = false
    var hasToggleProperties: Bool = false
    var hasToggleHiddenPaths: Bool = false
    var isShowingHiddenPaths: Bool = false
    var isLauncherOpen: Bool = false
    var hasFocusLocationBar: Bool = false
    var canEditActiveNote: Bool = false
    var canFormatProse: Bool = false
    var canTakePhoto: Bool = false
    var isEditorToolbarVisible: Bool = false
}

/// Resolved live display metadata for a `CommandTarget`, used by Settings (even in Mac's separate
/// Settings window) to render live titles, icons, and stale-target indicators.
struct ResolvedCommandTargetInfo: Equatable, Sendable {
    let title: String
    let subtitle: String?
    let systemImage: String
    let isStale: Bool
}

/// Wire-compatible command descriptor returned by `list-commands` IPC introspection.
struct AppCommandDescriptor: Codable, Equatable, Sendable {
    let id: String
    let title: String
    let description: String
    let scope: String
    let executionMode: String
    let inputSchema: [String: String]
    let producesOutput: Bool
    let available: Bool
    let unavailableReason: String?
    let source: String

    private enum CodingKeys: String, CodingKey {
        case id
        case title
        case description
        case scope
        case executionMode = "execution_mode"
        case inputSchema = "input_schema"
        case producesOutput = "produces_output"
        case available
        case unavailableReason = "unavailable_reason"
        case source
    }
}

@MainActor
protocol CommandTargetCatalog: AnyObject {
    func resolveInfo(for target: CommandTarget) -> ResolvedCommandTargetInfo
    func activePluginCommandDescriptors() -> [AppCommandDescriptor]
}

extension CommandTargetCatalog {
    func activePluginCommandDescriptors() -> [AppCommandDescriptor] { [] }
}

@MainActor
protocol WorkspaceCommandDispatcher: AnyObject {
    func dispatch(_ target: CommandTarget, input: String?) -> CommandDispatchResult
}

/// App-level fallback handler for commands that must remain available even when
/// zero workspace windows are open or the Settings window is key (`window.new`, `app.settings`).
@MainActor
struct AppCommandHandler {
    var canOpenSettings: () -> Bool
    var openSettings: () -> Void
    var openNewWindow: () -> Void
    var openWorkspaceWindow: ((WorkspaceLocation) -> Void)? = nil
    var openFolder: (() -> Void)? = nil
}

/// Platform-agnostic command router (Mac Catalyst and iPadOS) that keeps active workspace
/// dispatch reachable from `SpitiCommands` and `SpitiMacAppDelegate` even when first responder
/// is inside a `UITextView`, `UICollectionView`, or modal `.sheet`.
@MainActor
final class WorkspaceCommandRouter: ObservableObject {
    static let shared = WorkspaceCommandRouter()

    private struct SceneEntry {
        weak var dispatcher: (any WorkspaceCommandDispatcher)?
        weak var catalog: (any CommandTargetCatalog)?
        var capabilities: CommandMenuCapabilities
    }

    private let sceneRegistry = SceneRegistry<SceneEntry>(tracker: .shared)
    private var appHandler: AppCommandHandler?
    private var dispatcherWaiters: [UUID: CheckedContinuation<Bool, Never>] = [:]
    private var activeSceneObserverID: Int?

    @Published private(set) var menuCapabilities = CommandMenuCapabilities()

    init() {
        activeSceneObserverID = ActiveSceneTracker.shared.addObserver { [weak self] in
            self?.syncActiveCapabilities()
        }
    }

    var activeCatalog: (any CommandTargetCatalog)? {
        activeSceneEntry?.catalog
    }

    var hasActiveDispatcher: Bool {
        activeSceneEntry?.dispatcher != nil
    }

    static func isAppScopedCommand(_ id: String) -> Bool {
        let normalized = CommandID.normalize(id)
        return normalized == CommandID.newWindow
            || normalized == CommandID.openFolder
            || normalized == CommandID.settings
            || normalized == CommandID.addDevice
    }

    @discardableResult
    func openNewWindowIfAvailable() -> Bool {
        guard let appHandler else { return false }
        appHandler.openNewWindow()
        return true
    }

    @discardableResult
    func openWorkspaceWindowIfAvailable(_ location: WorkspaceLocation) -> Bool {
        guard let openWorkspace = appHandler?.openWorkspaceWindow else { return false }
        openWorkspace(location)
        return true
    }

    @discardableResult
    func openFolderPickerIfAvailable() -> Bool {
        guard let openFolder = appHandler?.openFolder else { return false }
        openFolder()
        return true
    }

    /// Waits up to `timeout` for a workspace dispatcher to register. If `timeout` elapses
    /// (or the task is cancelled), the waiter is removed before returning `false` so a late
    /// registration can never wake or execute an expired request.
    func waitForActiveDispatcher(timeout: Duration = .seconds(5)) async -> Bool {
        if hasActiveDispatcher { return true }
        let token = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if self.hasActiveDispatcher {
                    continuation.resume(returning: true)
                    return
                }
                self.dispatcherWaiters[token] = continuation
                Task { @MainActor [weak self] in
                    try? await Task.sleep(for: timeout)
                    guard let self, let pending = self.dispatcherWaiters.removeValue(forKey: token) else {
                        return
                    }
                    pending.resume(returning: self.hasActiveDispatcher)
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                guard let self, let pending = self.dispatcherWaiters.removeValue(forKey: token) else {
                    return
                }
                pending.resume(returning: false)
            }
        }
    }

    private func notifyDispatcherWaiters() {
        guard hasActiveDispatcher, !dispatcherWaiters.isEmpty else { return }
        let waiters = dispatcherWaiters
        dispatcherWaiters.removeAll()
        for (_, continuation) in waiters {
            continuation.resume(returning: true)
        }
    }

    func setAppHandler(_ handler: AppCommandHandler) {
        self.appHandler = handler
    }

    @discardableResult
    func register(
        sceneID: String,
        dispatcher: any WorkspaceCommandDispatcher,
        capabilities: CommandMenuCapabilities,
        catalog: any CommandTargetCatalog,
        token: UUID = UUID()
    ) -> UUID {
        let assigned = sceneRegistry.register(
            sceneID: sceneID,
            entry: SceneEntry(
                dispatcher: dispatcher,
                catalog: catalog,
                capabilities: capabilities
            ),
            token: token
        )
        syncActiveCapabilities()
        notifyDispatcherWaiters()
        return assigned
    }

    func markActive(sceneID: String) {
        ActiveSceneTracker.shared.markActive(sceneID: sceneID)
    }

    func unregister(sceneID: String, token: UUID? = nil) {
        sceneRegistry.unregister(sceneID: sceneID, token: token)
        syncActiveCapabilities()
    }

    @discardableResult
    func dispatch(_ target: CommandTarget, input: String? = nil) -> CommandDispatchResult {
        #if targetEnvironment(macCatalyst)
        if case .command(let id) = target,
           id == CommandID.close,
           let keySceneID = ActiveSceneTracker.shared.currentKeySceneID(),
           sceneRegistry.entry(for: keySceneID) == nil {
            SpitiCommands.closeActiveMacWindow()
            return .executed
        }
        #endif

        if let dispatcher = activeSceneEntry?.dispatcher {
            return dispatcher.dispatch(target, input: input)
        }

        // App-level fallback when no workspace scene is active (e.g. Mac Catalyst with all workspace windows closed).
        if case .command(let id) = target {
            switch id {
            case CommandID.newWindow:
                if let appHandler {
                    appHandler.openNewWindow()
                    return .executed
                }
            case CommandID.openFolder:
                if let openFolder = appHandler?.openFolder {
                    openFolder()
                    return .executed
                }
            case CommandID.settings:
                if let appHandler, appHandler.canOpenSettings() {
                    appHandler.openSettings()
                    return .executed
                }
            default:
                break
            }
        }

        #if targetEnvironment(macCatalyst)
        if case .command(let id) = target, id == CommandID.close {
            SpitiCommands.closeActiveMacWindow()
            return .executed
        }
        #endif

        return .unavailable(reason: "No active workspace window")
    }

    /// Returns live command descriptors for all Mac app commands (built-ins + active Swift UI plugins),
    /// with availability evaluated from `activeSceneEntry`, `menuCapabilities`, and `appHandler`.
    func listCommandDescriptors() -> [AppCommandDescriptor] {
        let hasWindow = activeSceneEntry?.dispatcher != nil
        let caps = activeSceneEntry?.capabilities ?? CommandMenuCapabilities()
        let noWindowReason = "No active workspace window"

        struct Spec {
            let id: String
            let title: String
            let description: String
            let scope: String
            let mode: String
            let producesOutput: Bool
            let available: Bool
            let reason: String?
        }

        let specs: [Spec] = [
            Spec(
                id: CommandID.addDevice,
                title: "Add Device",
                description: "Start a device pairing offer and return the pairing token",
                scope: "app",
                mode: "headless",
                producesOutput: true,
                available: true,
                reason: nil
            ),
            Spec(
                id: CommandID.newWindow,
                title: "New Window",
                description: "Open a new Spiti+ workspace window",
                scope: "app",
                mode: "ui",
                producesOutput: false,
                available: hasWindow || appHandler != nil,
                reason: (hasWindow || appHandler != nil) ? nil : "App window handler unavailable"
            ),
            Spec(
                id: CommandID.openFolder,
                title: "Open Folder…",
                description: "Open any local directory as a Spiti+ workspace",
                scope: "app",
                mode: "ui",
                producesOutput: false,
                available: appHandler?.openFolder != nil,
                reason: appHandler?.openFolder != nil ? nil : "Folder picker unavailable"
            ),
            Spec(
                id: CommandID.settings,
                title: "Settings",
                description: "Open Spiti+ Settings",
                scope: "app",
                mode: "ui",
                producesOutput: false,
                available: hasWindow || (appHandler?.canOpenSettings() ?? false),
                reason: (hasWindow || (appHandler?.canOpenSettings() ?? false)) ? nil : "Settings unavailable"
            ),
            Spec(
                id: CommandID.close,
                title: "Close Pane or Window",
                description: "Close the active pane, tab, or window",
                scope: "window",
                mode: "ui",
                producesOutput: false,
                available: hasWindow ? caps.hasClosePaneOrTab : true,
                reason: (hasWindow && !caps.hasClosePaneOrTab) ? "Nothing closeable in active workspace" : nil
            ),
            Spec(
                id: CommandID.newNote,
                title: "New Note",
                description: "Create a new note in the current scope",
                scope: "window",
                mode: "ui",
                producesOutput: false,
                available: hasWindow && caps.hasActiveWorkspace,
                reason: hasWindow ? (caps.hasActiveWorkspace ? nil : "No active workspace") : noWindowReason
            ),
            Spec(
                id: CommandID.newNoteRoot,
                title: "New Note at Root",
                description: "Create a new note at the group root",
                scope: "window",
                mode: "ui",
                producesOutput: false,
                available: hasWindow && caps.hasActiveWorkspace,
                reason: hasWindow ? (caps.hasActiveWorkspace ? nil : "No active workspace") : noWindowReason
            ),
            Spec(
                id: CommandID.newView,
                title: "New View",
                description: "Create a new View in the active workspace",
                scope: "window",
                mode: "ui",
                producesOutput: false,
                available: hasWindow && caps.hasNewView,
                reason: hasWindow ? (caps.hasNewView ? nil : "Views unavailable in current workspace") : noWindowReason
            ),
            Spec(
                id: CommandID.newTemplate,
                title: "New Template",
                description: "Create a new template note in the current scope",
                scope: "window",
                mode: "ui",
                producesOutput: false,
                available: hasWindow && caps.hasActiveWorkspace,
                reason: hasWindow ? (caps.hasActiveWorkspace ? nil : "No active workspace") : noWindowReason
            ),
            Spec(
                id: CommandID.saveNote,
                title: "Save Note",
                description: "Explicitly save the active note",
                scope: "window",
                mode: "ui",
                producesOutput: false,
                available: hasWindow && caps.hasActiveWorkspace,
                reason: hasWindow ? (caps.hasActiveWorkspace ? nil : "No active workspace") : noWindowReason
            ),
            Spec(
                id: CommandID.launcher,
                title: "Open Command Palette",
                description: "Open the Quick Open / Command Palette launcher",
                scope: "window",
                mode: "ui",
                producesOutput: false,
                available: hasWindow && caps.hasActiveWorkspace,
                reason: hasWindow ? (caps.hasActiveWorkspace ? nil : "No active workspace") : noWindowReason
            ),
            Spec(
                id: CommandID.searchWorkspace,
                title: "Search",
                description: "Focus workspace search",
                scope: "window",
                mode: "ui",
                producesOutput: false,
                available: hasWindow && caps.hasActiveWorkspace,
                reason: hasWindow ? (caps.hasActiveWorkspace ? nil : "No active workspace") : noWindowReason
            ),
            Spec(
                id: CommandID.back,
                title: "Back",
                description: "Navigate back in history",
                scope: "window",
                mode: "ui",
                producesOutput: false,
                available: hasWindow && caps.canGoBack,
                reason: hasWindow ? (caps.canGoBack ? nil : "No back history") : noWindowReason
            ),
            Spec(
                id: CommandID.forward,
                title: "Forward",
                description: "Navigate forward in history",
                scope: "window",
                mode: "ui",
                producesOutput: false,
                available: hasWindow && caps.canGoForward,
                reason: hasWindow ? (caps.canGoForward ? nil : "No forward history") : noWindowReason
            ),
            Spec(
                id: CommandID.toggleSidebar,
                title: "Toggle Sidebar",
                description: "Show or hide the workspace sidebar",
                scope: "window",
                mode: "ui",
                producesOutput: false,
                available: hasWindow && caps.hasToggleSidebar,
                reason: hasWindow ? (caps.hasToggleSidebar ? nil : "Sidebar unavailable") : noWindowReason
            ),
            Spec(
                id: CommandID.toggleProperties,
                title: "Toggle Properties",
                description: "Show or hide the Properties inspector",
                scope: "window",
                mode: "ui",
                producesOutput: false,
                available: hasWindow && caps.hasToggleProperties,
                reason: hasWindow ? (caps.hasToggleProperties ? nil : "Properties inspector unavailable") : noWindowReason
            ),
            Spec(
                id: CommandID.newTab,
                title: "New Tab",
                description: "Open a new tab in the active window",
                scope: "window",
                mode: "ui",
                producesOutput: false,
                available: hasWindow && caps.hasNewTab,
                reason: hasWindow ? (caps.hasNewTab ? nil : "Tabs unavailable") : noWindowReason
            ),
            Spec(
                id: CommandID.reopenClosedTab,
                title: "Reopen Closed Tab",
                description: "Reopen the most recently closed tab or split pane",
                scope: "window",
                mode: "ui",
                producesOutput: false,
                available: hasWindow && caps.hasReopenClosedTab,
                reason: hasWindow ? (caps.hasReopenClosedTab ? nil : "No recently closed tab") : noWindowReason
            ),
            Spec(
                id: CommandID.splitVertically,
                title: "Split Vertically",
                description: "Split the active pane vertically",
                scope: "window",
                mode: "ui",
                producesOutput: false,
                available: hasWindow && caps.hasSplitVertically,
                reason: hasWindow ? (caps.hasSplitVertically ? nil : "Split panes unavailable") : noWindowReason
            ),
            Spec(
                id: CommandID.splitHorizontally,
                title: "Split Horizontally",
                description: "Split the active pane horizontally",
                scope: "window",
                mode: "ui",
                producesOutput: false,
                available: hasWindow && caps.hasSplitHorizontally,
                reason: hasWindow ? (caps.hasSplitHorizontally ? nil : "Split panes unavailable") : noWindowReason
            ),
            Spec(
                id: CommandID.editorToggleBold,
                title: "Editor: Toggle Bold",
                description: "Toggle bold formatting on the active selection or caret",
                scope: "window",
                mode: "ui",
                producesOutput: false,
                available: hasWindow && caps.canFormatProse,
                reason: hasWindow ? (caps.canFormatProse ? nil : "No editable prose block active") : noWindowReason
            ),
            Spec(
                id: CommandID.editorToggleBullet,
                title: "Editor: Toggle Bullet List",
                description: "Toggle bullet list formatting on the active line",
                scope: "window",
                mode: "ui",
                producesOutput: false,
                available: hasWindow && caps.canEditActiveNote,
                reason: hasWindow ? (caps.canEditActiveNote ? nil : "No editable note active") : noWindowReason
            ),
            Spec(
                id: CommandID.editorToggleChecklist,
                title: "Editor: Toggle Checklist",
                description: "Toggle checklist formatting on the active line",
                scope: "window",
                mode: "ui",
                producesOutput: false,
                available: hasWindow && caps.canEditActiveNote,
                reason: hasWindow ? (caps.canEditActiveNote ? nil : "No editable note active") : noWindowReason
            ),
            Spec(
                id: CommandID.editorHeading1,
                title: "Editor: Heading 1",
                description: "Format the active line as Heading 1",
                scope: "window",
                mode: "ui",
                producesOutput: false,
                available: hasWindow && caps.canEditActiveNote,
                reason: hasWindow ? (caps.canEditActiveNote ? nil : "No editable note active") : noWindowReason
            ),
            Spec(
                id: CommandID.editorHeading2,
                title: "Editor: Heading 2",
                description: "Format the active line as Heading 2",
                scope: "window",
                mode: "ui",
                producesOutput: false,
                available: hasWindow && caps.canEditActiveNote,
                reason: hasWindow ? (caps.canEditActiveNote ? nil : "No editable note active") : noWindowReason
            ),
            Spec(
                id: CommandID.editorHeading3,
                title: "Editor: Heading 3",
                description: "Format the active line as Heading 3",
                scope: "window",
                mode: "ui",
                producesOutput: false,
                available: hasWindow && caps.canEditActiveNote,
                reason: hasWindow ? (caps.canEditActiveNote ? nil : "No editable note active") : noWindowReason
            ),
            Spec(
                id: CommandID.editorBody,
                title: "Editor: Body",
                description: "Format the active line as Body text",
                scope: "window",
                mode: "ui",
                producesOutput: false,
                available: hasWindow && caps.canEditActiveNote,
                reason: hasWindow ? (caps.canEditActiveNote ? nil : "No editable note active") : noWindowReason
            ),
            Spec(
                id: CommandID.editorCreatePage,
                title: "Editor: Create Page from Selection",
                description: "Promote the selected text or line into a linked child page",
                scope: "window",
                mode: "ui",
                producesOutput: false,
                available: hasWindow && caps.canEditActiveNote,
                reason: hasWindow ? (caps.canEditActiveNote ? nil : "No editable note active") : noWindowReason
            ),
            Spec(
                id: CommandID.editorAttachPhoto,
                title: "Editor: Attach Photo",
                description: "Insert a photo from your library into the active note",
                scope: "window",
                mode: "ui",
                producesOutput: false,
                available: hasWindow && caps.canEditActiveNote,
                reason: hasWindow ? (caps.canEditActiveNote ? nil : "No editable note active") : noWindowReason
            ),
            Spec(
                id: CommandID.editorRecordVoiceNote,
                title: "Editor: Record Voice Note",
                description: "Record and attach a voice note to the active note",
                scope: "window",
                mode: "ui",
                producesOutput: false,
                available: hasWindow && caps.canEditActiveNote,
                reason: hasWindow ? (caps.canEditActiveNote ? nil : "No editable note active") : noWindowReason
            ),
            Spec(
                id: CommandID.editorChooseFile,
                title: "Editor: Choose File",
                description: "Attach a file to the active note",
                scope: "window",
                mode: "ui",
                producesOutput: false,
                available: hasWindow && caps.canEditActiveNote,
                reason: hasWindow ? (caps.canEditActiveNote ? nil : "No editable note active") : noWindowReason
            ),
            Spec(
                id: CommandID.editorToggleToolbar,
                title: "Editor: Toggle Toolbar",
                description: "Show or hide the Mac editor formatting toolbar",
                scope: "app",
                mode: "ui",
                producesOutput: false,
                available: true,
                reason: nil
            ),
        ]

        var result = specs.map { spec in
            AppCommandDescriptor(
                id: spec.id,
                title: spec.title,
                description: spec.description,
                scope: spec.scope,
                executionMode: spec.mode,
                inputSchema: [:],
                producesOutput: spec.producesOutput,
                available: spec.available,
                unavailableReason: spec.reason,
                source: "mac_app"
            )
        }

        if let pluginDescs = activeSceneEntry?.catalog?.activePluginCommandDescriptors() {
            var seen = Set(result.map(\.id))
            for desc in pluginDescs where seen.insert(desc.id).inserted {
                result.append(desc)
            }
        }

        return result.sorted { $0.id < $1.id }
    }

    private var activeSceneEntry: SceneEntry? {
        if let active = sceneRegistry.activeEntry, active.dispatcher != nil {
            return active
        }
        return sceneRegistry.allEntries.first(where: { $0.dispatcher != nil })
    }

    private func syncActiveCapabilities() {
        let next = activeSceneEntry?.capabilities ?? CommandMenuCapabilities()
        let launcherChanged = menuCapabilities.isLauncherOpen != next.isLauncherOpen
        guard menuCapabilities != next || launcherChanged else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let latest = self.activeSceneEntry?.capabilities ?? CommandMenuCapabilities()
            let didLauncherChange = self.menuCapabilities.isLauncherOpen != latest.isLauncherOpen
            if self.menuCapabilities != latest {
                self.menuCapabilities = latest
            }
            if didLauncherChange {
                KeymapStore.shared.notifyMenuSystemChanged()
            }
        }
    }
}

#if targetEnvironment(macCatalyst)
@MainActor
@Observable
final class MacKeyModifierState {
    var liveModifiers: NavigationModifiers = []
}

@MainActor
enum MacKeyModifiers {
    static let state = MacKeyModifierState()
    private static var hasInstalledLiveMonitor = false

    private static var rawFlags: NavigationModifiers = []
    private static var lastTouchUptime: TimeInterval = 0
    private static var suppressedHardwareFlags: NavigationModifiers = []
    private static let activeWindowSeconds: TimeInterval = 0.35

    /// Overridable hardware modifier source so unit tests stay deterministic without live NSEvent state.
    static var hardwareModifierProvider: () -> NavigationModifiers = {
        if let hardware = SpitiMacBridgeLoader.shared.currentModifierFlags() {
            return hardware
        }
        return state.liveModifiers
    }

    static func installLiveMonitorIfNeeded() {
        guard !hasInstalledLiveMonitor else { return }
        hasInstalledLiveMonitor = true
        SpitiMacBridgeLoader.shared.installModifierMonitor { modifiers in
            if state.liveModifiers != modifiers {
                state.liveModifiers = modifiers
                suppressedHardwareFlags = []
            }
        }
    }

    static func currentHardwareModifiers() -> NavigationModifiers {
        hardwareModifierProvider()
    }

    static var current: NavigationModifiers {
        var result: NavigationModifiers = []
        if !rawFlags.isEmpty,
           (ProcessInfo.processInfo.systemUptime - lastTouchUptime) <= activeWindowSeconds {
            result.formUnion(rawFlags)
        }
        let liveHardware = currentHardwareModifiers()
        if liveHardware != suppressedHardwareFlags {
            suppressedHardwareFlags = []
            result.formUnion(liveHardware)
        }
        return result
    }

    static func consumeCurrent() -> NavigationModifiers {
        let active = current
        clear()
        return active
    }

    static var isShiftPressed: Bool {
        current.contains(.shift)
    }

    static var isCommandPressed: Bool {
        current.contains(.command)
    }

    static var isOptionPressed: Bool {
        current.contains(.option)
    }

    static var isControlPressed: Bool {
        current.contains(.control)
    }

    static func record(flags: UIKeyModifierFlags) {
        rawFlags = NavigationModifiers(uiKeyModifierFlags: flags)
        lastTouchUptime = ProcessInfo.processInfo.systemUptime
        suppressedHardwareFlags = []
    }

    static func clear(suppressHardware: Bool = true) {
        rawFlags = []
        lastTouchUptime = 0
        if suppressHardware {
            suppressedHardwareFlags = currentHardwareModifiers()
        }
    }

    static func installTrackerIfNeeded(on window: UIWindow) {
        let alreadyInstalled = window.gestureRecognizers?.contains(where: { $0 is MacModifierTrackingGestureRecognizer }) ?? false
        guard !alreadyInstalled else { return }
        let recognizer = MacModifierTrackingGestureRecognizer()
        recognizer.delegate = recognizer
        window.addGestureRecognizer(recognizer)
    }
}

private final class MacModifierTrackingGestureRecognizer: UIGestureRecognizer, UIGestureRecognizerDelegate {
    override init(target: Any?, action: Selector?) {
        super.init(target: target, action: action)
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        true
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        let flags = event.modifierFlags
        MainActor.assumeIsolated {
            MacKeyModifiers.record(flags: flags)
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        let flags = event.modifierFlags
        MainActor.assumeIsolated {
            MacKeyModifiers.record(flags: flags)
        }
        state = .failed
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        MainActor.assumeIsolated {
            MacKeyModifiers.clear(suppressHardware: false)
        }
        state = .failed
    }
}
#endif

struct SpitiCommands: Commands {
    var canOpenSettings: Bool = false

    @ObservedObject private var keymap = KeymapStore.shared
    @ObservedObject private var router = WorkspaceCommandRouter.shared

    private var capabilities: CommandMenuCapabilities {
        router.menuCapabilities
    }

    private var isLauncherOpen: Bool {
        capabilities.isLauncherOpen
    }

    private func shortcut(for commandID: String) -> KeyboardShortcut? {
        keymap.activeShortcut(forCommandID: commandID, isLauncherOpen: isLauncherOpen)
    }

    var body: some Commands {
        CommandGroup(replacing: .appSettings) {
            Button("Settings…") {
                router.dispatch(.command(id: CommandID.settings))
            }
            .hotkeyShortcut(shortcut(for: CommandID.settings))
            .disabled(!canOpenSettings && !capabilities.hasActiveWorkspace)
        }

        CommandGroup(replacing: .newItem) {
            Button("New Note") {
                router.dispatch(.command(id: CommandID.newNote))
            }
            .hotkeyShortcut(shortcut(for: CommandID.newNote))
            .disabled(!capabilities.hasActiveWorkspace)

            Button("New Contact…") {
                router.dispatch(.command(id: CommandID.newContact))
            }
            .disabled(!capabilities.hasNewContact)

            Button("New View…") {
                router.dispatch(.command(id: CommandID.newView))
            }
            .disabled(!capabilities.hasNewView)

            Button("New Template") {
                router.dispatch(.command(id: CommandID.newTemplate))
            }
            .disabled(!capabilities.hasActiveWorkspace)

            Button("New Browser Tab") {
                router.dispatch(.command(id: CommandID.newBrowserTab))
            }
            .hotkeyShortcut(shortcut(for: CommandID.newBrowserTab))
            .disabled(!capabilities.hasNewBrowserTab)

            #if targetEnvironment(macCatalyst)
            Button("Open Folder…") {
                router.dispatch(.command(id: CommandID.openFolder))
            }
            .hotkeyShortcut(shortcut(for: CommandID.openFolder))

            Button("New Window") {
                router.dispatch(.command(id: CommandID.newWindow))
            }
            .hotkeyShortcut(shortcut(for: CommandID.newWindow))

            Divider()

            Button("New Tab") {
                router.dispatch(.command(id: CommandID.newTab))
            }
            .hotkeyShortcut(shortcut(for: CommandID.newTab))
            .disabled(!capabilities.hasNewTab)

            Button("Reopen Closed Tab") {
                router.dispatch(.command(id: CommandID.reopenClosedTab))
            }
            .hotkeyShortcut(shortcut(for: CommandID.reopenClosedTab))
            .disabled(!capabilities.hasReopenClosedTab)

            Button("Split Vertically") {
                router.dispatch(.command(id: CommandID.splitVertically))
            }
            .hotkeyShortcut(shortcut(for: CommandID.splitVertically))
            .disabled(!capabilities.hasSplitVertically)

            Button("Split Horizontally") {
                router.dispatch(.command(id: CommandID.splitHorizontally))
            }
            .hotkeyShortcut(shortcut(for: CommandID.splitHorizontally))
            .disabled(!capabilities.hasSplitHorizontally)
            #endif
        }

        CommandGroup(replacing: .saveItem) {
            Button("Save Note") {
                router.dispatch(.command(id: CommandID.saveNote))
            }
            .hotkeyShortcut(shortcut(for: CommandID.saveNote))
            .disabled(!capabilities.hasActiveWorkspace)
        }

        CommandGroup(after: .textEditing) {
            Divider()
            Button("Search…") {
                router.dispatch(.command(id: CommandID.searchWorkspace))
            }
            .hotkeyShortcut(shortcut(for: CommandID.searchWorkspace))
            .disabled(!capabilities.hasActiveWorkspace)
        }

        CommandMenu("Format") {
            Button("Bold") {
                router.dispatch(.command(id: CommandID.editorToggleBold))
            }
            .hotkeyShortcut(shortcut(for: CommandID.editorToggleBold))
            .disabled(!capabilities.canFormatProse)

            Divider()

            Button("Heading 1") {
                router.dispatch(.command(id: CommandID.editorHeading1))
            }
            .hotkeyShortcut(shortcut(for: CommandID.editorHeading1))
            .disabled(!capabilities.canEditActiveNote)

            Button("Heading 2") {
                router.dispatch(.command(id: CommandID.editorHeading2))
            }
            .hotkeyShortcut(shortcut(for: CommandID.editorHeading2))
            .disabled(!capabilities.canEditActiveNote)

            Button("Heading 3") {
                router.dispatch(.command(id: CommandID.editorHeading3))
            }
            .hotkeyShortcut(shortcut(for: CommandID.editorHeading3))
            .disabled(!capabilities.canEditActiveNote)

            Button("Body") {
                router.dispatch(.command(id: CommandID.editorBody))
            }
            .hotkeyShortcut(shortcut(for: CommandID.editorBody))
            .disabled(!capabilities.canEditActiveNote)

            Divider()

            Button("Toggle Bullet List") {
                router.dispatch(.command(id: CommandID.editorToggleBullet))
            }
            .hotkeyShortcut(shortcut(for: CommandID.editorToggleBullet))
            .disabled(!capabilities.canEditActiveNote)

            Button("Toggle Checklist") {
                router.dispatch(.command(id: CommandID.editorToggleChecklist))
            }
            .hotkeyShortcut(shortcut(for: CommandID.editorToggleChecklist))
            .disabled(!capabilities.canEditActiveNote)

            Button("Create Page from Selection") {
                router.dispatch(.command(id: CommandID.editorCreatePage))
            }
            .hotkeyShortcut(shortcut(for: CommandID.editorCreatePage))
            .disabled(!capabilities.canEditActiveNote)

            Divider()

            Button("Attach Photo…") {
                router.dispatch(.command(id: CommandID.editorAttachPhoto))
            }
            .hotkeyShortcut(shortcut(for: CommandID.editorAttachPhoto))
            .disabled(!capabilities.canEditActiveNote)

            if capabilities.canTakePhoto {
                Button("Take Photo…") {
                    router.dispatch(.command(id: CommandID.editorTakePhoto))
                }
                .hotkeyShortcut(shortcut(for: CommandID.editorTakePhoto))
                .disabled(!capabilities.canEditActiveNote)
            }

            Button("Record Voice Note…") {
                router.dispatch(.command(id: CommandID.editorRecordVoiceNote))
            }
            .hotkeyShortcut(shortcut(for: CommandID.editorRecordVoiceNote))
            .disabled(!capabilities.canEditActiveNote)

            Button("Choose File…") {
                router.dispatch(.command(id: CommandID.editorChooseFile))
            }
            .hotkeyShortcut(shortcut(for: CommandID.editorChooseFile))
            .disabled(!capabilities.canEditActiveNote)

            #if targetEnvironment(macCatalyst)
            Divider()

            Button(capabilities.isEditorToolbarVisible ? "Hide Editor Toolbar" : "Show Editor Toolbar") {
                router.dispatch(.command(id: CommandID.editorToggleToolbar))
            }
            .hotkeyShortcut(shortcut(for: CommandID.editorToggleToolbar))
            #endif
        }

        CommandMenu("Go") {
            Button("Launcher…") {
                router.dispatch(.command(id: CommandID.launcher))
            }
            .hotkeyShortcut(shortcut(for: CommandID.launcher))
            .disabled(!capabilities.hasActiveWorkspace)

            Divider()

            Button("Home") {
                router.dispatch(.command(id: CommandID.goHome))
            }
            .hotkeyShortcut(shortcut(for: CommandID.goHome))
            .disabled(!capabilities.hasActiveWorkspace)

            Divider()

            Button("Back") {
                router.dispatch(.command(id: CommandID.back))
            }
            .hotkeyShortcut(shortcut(for: CommandID.back))
            .disabled(!capabilities.canGoBack)

            Button("Forward") {
                router.dispatch(.command(id: CommandID.forward))
            }
            .hotkeyShortcut(shortcut(for: CommandID.forward))
            .disabled(!capabilities.canGoForward)

            Button("Focus Location Bar") {
                router.dispatch(.command(id: CommandID.focusLocationBar))
            }
            .hotkeyShortcut(shortcut(for: CommandID.focusLocationBar))
            .disabled(!capabilities.hasFocusLocationBar)

            #if targetEnvironment(macCatalyst)
            Divider()

            Button("Toggle Sidebar") {
                router.dispatch(.command(id: CommandID.toggleSidebar))
            }
            .hotkeyShortcut(shortcut(for: CommandID.toggleSidebar))
            .disabled(!capabilities.hasToggleSidebar)

            Button("Toggle Properties") {
                router.dispatch(.command(id: CommandID.toggleProperties))
            }
            .hotkeyShortcut(shortcut(for: CommandID.toggleProperties))
            .disabled(!capabilities.hasToggleProperties)
            #endif

            Button(capabilities.isShowingHiddenPaths ? "Hide Hidden Paths" : "Show Hidden Paths") {
                router.dispatch(.command(id: CommandID.toggleHiddenPaths))
            }
            .hotkeyShortcut(shortcut(for: CommandID.toggleHiddenPaths))
            .disabled(!capabilities.hasToggleHiddenPaths)

            #if targetEnvironment(macCatalyst)
            Divider()

            Button("Focus Pane Left") {
                router.dispatch(.command(id: CommandID.focusPaneLeft))
            }
            .hotkeyShortcut(shortcut(for: CommandID.focusPaneLeft))
            .disabled(!capabilities.hasFocusPane)

            Button("Focus Pane Right") {
                router.dispatch(.command(id: CommandID.focusPaneRight))
            }
            .hotkeyShortcut(shortcut(for: CommandID.focusPaneRight))
            .disabled(!capabilities.hasFocusPane)

            Button("Focus Pane Up") {
                router.dispatch(.command(id: CommandID.focusPaneUp))
            }
            .hotkeyShortcut(shortcut(for: CommandID.focusPaneUp))
            .disabled(!capabilities.hasFocusPane)

            Button("Focus Pane Down") {
                router.dispatch(.command(id: CommandID.focusPaneDown))
            }
            .hotkeyShortcut(shortcut(for: CommandID.focusPaneDown))
            .disabled(!capabilities.hasFocusPane)

            Divider()

            Button("Previous Tab") {
                router.dispatch(.command(id: CommandID.previousTab))
            }
            .hotkeyShortcut(shortcut(for: CommandID.previousTab))
            .disabled(!capabilities.hasPreviousTab)

            Button("Next Tab") {
                router.dispatch(.command(id: CommandID.nextTab))
            }
            .hotkeyShortcut(shortcut(for: CommandID.nextTab))
            .disabled(!capabilities.hasNextTab)

            Divider()

            ForEach(0..<9, id: \.self) { index in
                if let tabID = CommandID.selectTab(index: index) {
                    Button("Tab \(index + 1)") {
                        router.dispatch(.command(id: tabID))
                    }
                    .hotkeyShortcut(shortcut(for: tabID))
                    .disabled(!capabilities.hasSelectTabAtIndex)
                }
            }
            #endif
        }

        CommandMenu("Shortcuts") {
            let entries = keymap.customShortcutEntries
            if entries.isEmpty {
                Text("No Custom Shortcuts")
            } else {
                ForEach(entries) { entry in
                    Button(keymap.title(for: entry.target)) {
                        router.dispatch(entry.target)
                    }
                    .hotkeyShortcut(
                        keymap.activeShortcut(for: entry.target, isLauncherOpen: isLauncherOpen)
                    )
                    .disabled(!capabilities.hasActiveWorkspace)
                }
            }
        }
    }

    #if targetEnvironment(macCatalyst)
    @MainActor
    static func closeActiveMacWindow() {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let targetScene = scenes.first(where: { scene in
            scene.activationState == .foregroundActive && scene.windows.contains(where: \.isKeyWindow)
        }) ?? scenes.first(where: { $0.activationState == .foregroundActive })
        guard let targetScene else { return }
        UIApplication.shared.requestSceneSessionDestruction(targetScene.session, options: nil, errorHandler: nil)
    }
    #endif
}
