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
}

/// Resolved live display metadata for a `CommandTarget`, used by Settings (even in Mac's separate
/// Settings window) to render live titles, icons, and stale-target indicators.
struct ResolvedCommandTargetInfo: Equatable, Sendable {
    let title: String
    let subtitle: String?
    let systemImage: String
    let isStale: Bool
}

@MainActor
protocol CommandTargetCatalog: AnyObject {
    func resolveInfo(for target: CommandTarget) -> ResolvedCommandTargetInfo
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

    private var entriesBySceneID: [String: SceneEntry] = [:]
    private var lastActiveSceneID: String?
    private var appHandler: AppCommandHandler?

    @Published private(set) var menuCapabilities = CommandMenuCapabilities()

    var activeCatalog: (any CommandTargetCatalog)? {
        activeSceneEntry?.catalog
    }

    func setAppHandler(_ handler: AppCommandHandler) {
        self.appHandler = handler
    }

    func register(
        sceneID: String,
        dispatcher: any WorkspaceCommandDispatcher,
        capabilities: CommandMenuCapabilities,
        catalog: any CommandTargetCatalog
    ) {
        entriesBySceneID[sceneID] = SceneEntry(
            dispatcher: dispatcher,
            catalog: catalog,
            capabilities: capabilities
        )
        if Self.currentKeySceneID() == sceneID || lastActiveSceneID == nil {
            lastActiveSceneID = sceneID
        }
        syncActiveCapabilities()
    }

    func markActive(sceneID: String) {
        guard entriesBySceneID[sceneID] != nil else { return }
        if lastActiveSceneID != sceneID {
            lastActiveSceneID = sceneID
        }
        syncActiveCapabilities()
    }

    func unregister(sceneID: String) {
        entriesBySceneID.removeValue(forKey: sceneID)
        if lastActiveSceneID == sceneID {
            lastActiveSceneID = Self.currentKeySceneID() ?? entriesBySceneID.keys.first
        }
        syncActiveCapabilities()
    }

    @discardableResult
    func dispatch(_ target: CommandTarget, input: String? = nil) -> CommandDispatchResult {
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

    private var activeSceneEntry: SceneEntry? {
        if let keySceneID = Self.currentKeySceneID(),
           let entry = entriesBySceneID[keySceneID],
           entry.dispatcher != nil {
            return entry
        }
        if let lastActiveSceneID,
           let entry = entriesBySceneID[lastActiveSceneID],
           entry.dispatcher != nil {
            return entry
        }
        return entriesBySceneID.values.first(where: { $0.dispatcher != nil })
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

    private static func currentKeySceneID() -> String? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        if let key = scenes.first(where: { scene in
            scene.activationState == .foregroundActive && scene.windows.contains(where: \.isKeyWindow)
        }) {
            return key.session.persistentIdentifier
        }
        return scenes.first(where: { $0.activationState == .foregroundActive })?.session.persistentIdentifier
    }
}

#if targetEnvironment(macCatalyst)
@MainActor
enum MacKeyModifiers {
    private static var rawFlags: NavigationModifiers = []
    private static var lastTouchUptime: TimeInterval = 0
    private static let activeWindowSeconds: TimeInterval = 0.35

    static var current: NavigationModifiers {
        guard !rawFlags.isEmpty,
              (ProcessInfo.processInfo.systemUptime - lastTouchUptime) <= activeWindowSeconds else {
            return []
        }
        return rawFlags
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
    }

    static func clear() {
        rawFlags = []
        lastTouchUptime = 0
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
            MacKeyModifiers.clear()
        }
        state = .failed
    }
}
#endif

struct SpitiCommands: Commands {
    var canOpenSettings: Bool = false
    var joinedGroups: [JoinedGroupEntry] = []
    var openGroupInNewWindow: ((JoinedGroupEntry) -> Void)? = nil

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

            #if targetEnvironment(macCatalyst)
            Button("New Window") {
                router.dispatch(.command(id: CommandID.newWindow))
            }
            .hotkeyShortcut(shortcut(for: CommandID.newWindow))

            if let openGroupInNewWindow, joinedGroups.count > 1 {
                Menu("New Window for Group") {
                    ForEach(joinedGroups) { entry in
                        Button(entry.name) {
                            openGroupInNewWindow(entry)
                        }
                    }
                }
            }

            Divider()

            Button("New Tab") {
                router.dispatch(.command(id: CommandID.newTab))
            }
            .hotkeyShortcut(shortcut(for: CommandID.newTab))
            .disabled(!capabilities.hasNewTab)

            Button("New Browser Tab") {
                router.dispatch(.command(id: CommandID.newBrowserTab))
            }
            .hotkeyShortcut(shortcut(for: CommandID.newBrowserTab))
            .disabled(!capabilities.hasNewBrowserTab)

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
            Button("Search Workspace…") {
                router.dispatch(.command(id: CommandID.searchWorkspace))
            }
            .hotkeyShortcut(shortcut(for: CommandID.searchWorkspace))
            .disabled(!capabilities.hasActiveWorkspace)

            Button("Find in All Notes…") {
                router.dispatch(.command(id: CommandID.findInAllNotes))
            }
            .hotkeyShortcut(shortcut(for: CommandID.findInAllNotes))
            .disabled(!capabilities.hasActiveWorkspace)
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

            Button("Search") {
                router.dispatch(.command(id: CommandID.goSearch))
            }
            .hotkeyShortcut(shortcut(for: CommandID.goSearch))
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

            #if targetEnvironment(macCatalyst)
            Button("Focus Location Bar") {
                router.dispatch(.command(id: CommandID.focusLocationBar))
            }
            .hotkeyShortcut(shortcut(for: CommandID.focusLocationBar))
            .disabled(!capabilities.hasFocusLocationBar)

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
