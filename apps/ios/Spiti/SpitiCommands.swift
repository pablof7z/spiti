import SwiftUI
#if targetEnvironment(macCatalyst)
import UIKit
#endif

struct WorkspaceCommandActions {
    let openLauncher: () -> Void
    let showHome: () -> Void
    let showAgent: (() -> Void)?
    let newNote: () -> Void
    var newContact: (() -> Void)? = nil
    var newView: (() -> Void)? = nil
    let saveNote: () -> Void
    let showSearch: () -> Void
    let showSettings: () -> Void
    let goBack: (() -> Void)?
    let goForward: (() -> Void)?
    var newTab: (() -> Void)? = nil
    var newBrowserTab: (() -> Void)? = nil
    var splitVertically: (() -> Void)? = nil
    var splitHorizontally: (() -> Void)? = nil
    var closePaneOrTab: (() -> Void)? = nil
    var focusPane: ((SplitDirection) -> Void)? = nil
    var previousTab: (() -> Void)? = nil
    var nextTab: (() -> Void)? = nil
    var selectTabAtIndex: ((Int) -> Void)? = nil
    var toggleSidebar: (() -> Void)? = nil
    var toggleProperties: (() -> Void)? = nil
    var toggleHiddenPaths: (() -> Void)? = nil
    var isShowingHiddenPaths: Bool = false
    var isLauncherOpen: Bool = false
    var focusLocationBar: (() -> Void)? = nil
}

#if targetEnvironment(macCatalyst)
/// Keeps active workspace command actions reachable from the macOS menu bar even when
/// first responder is inside a UIKit view (`UITextView` / `UICollectionView`) where
/// SwiftUI's `@FocusedValue` can momentarily resolve to `nil`.
///
/// Tracks actions per `UIWindowScene` persistent identifier so multiple open windows
/// (potentially showing different groups) each receive shortcuts when key.
@MainActor
final class MacWorkspaceCommandRouter: ObservableObject {
    static let shared = MacWorkspaceCommandRouter()
    private var actionsBySceneID: [String: WorkspaceCommandActions] = [:]
    private var lastActiveSceneID: String?
    @Published private(set) var revision: Int = 0

    var actions: WorkspaceCommandActions? {
        if let keySceneID = Self.currentKeySceneID(), let resolved = actionsBySceneID[keySceneID] {
            return resolved
        }
        if let lastActiveSceneID, let resolved = actionsBySceneID[lastActiveSceneID] {
            return resolved
        }
        return actionsBySceneID.values.first
    }

    func register(actions: WorkspaceCommandActions, forSceneID sceneID: String) {
        actionsBySceneID[sceneID] = actions
        if Self.currentKeySceneID() == sceneID || lastActiveSceneID == nil {
            lastActiveSceneID = sceneID
        }
    }

    func markActive(sceneID: String) {
        if actionsBySceneID[sceneID] != nil {
            lastActiveSceneID = sceneID
            revision &+= 1
        }
    }

    func unregister(sceneID: String) {
        actionsBySceneID.removeValue(forKey: sceneID)
        if lastActiveSceneID == sceneID {
            lastActiveSceneID = Self.currentKeySceneID() ?? actionsBySceneID.keys.first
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

/// Stable reference box so `.focusedSceneValue` can carry an `Equatable` capability snapshot
/// without re-evaluating `SpitiCommands` (and rebuilding the macOS menu bar) on every body render.
@MainActor
final class WorkspaceCommandActionsBox {
    var actions: WorkspaceCommandActions?
}

struct FocusedWorkspaceCommands: Equatable {
    let boxID: ObjectIdentifier
    let hasShowAgent: Bool
    let canGoBack: Bool
    let canGoForward: Bool
    let hasNewTab: Bool
    let hasNewBrowserTab: Bool
    let hasSplitVertically: Bool
    let hasSplitHorizontally: Bool
    let hasClosePaneOrTab: Bool
    let hasFocusPane: Bool
    let hasPreviousTab: Bool
    let hasNextTab: Bool
    let hasSelectTabAtIndex: Bool
    let hasToggleSidebar: Bool
    let hasToggleProperties: Bool
    let hasToggleHiddenPaths: Bool
    let isShowingHiddenPaths: Bool
    let isLauncherOpen: Bool
    let hasFocusLocationBar: Bool
    private let box: WorkspaceCommandActionsBox

    @MainActor
    init(box: WorkspaceCommandActionsBox, actions: WorkspaceCommandActions) {
        box.actions = actions
        self.box = box
        self.boxID = ObjectIdentifier(box)
        self.hasShowAgent = actions.showAgent != nil
        self.canGoBack = actions.goBack != nil
        self.canGoForward = actions.goForward != nil
        self.hasNewTab = actions.newTab != nil
        self.hasNewBrowserTab = actions.newBrowserTab != nil
        self.hasSplitVertically = actions.splitVertically != nil
        self.hasSplitHorizontally = actions.splitHorizontally != nil
        self.hasClosePaneOrTab = actions.closePaneOrTab != nil
        self.hasFocusPane = actions.focusPane != nil
        self.hasPreviousTab = actions.previousTab != nil
        self.hasNextTab = actions.nextTab != nil
        self.hasSelectTabAtIndex = actions.selectTabAtIndex != nil
        self.hasToggleSidebar = actions.toggleSidebar != nil
        self.hasToggleProperties = actions.toggleProperties != nil
        self.hasToggleHiddenPaths = actions.toggleHiddenPaths != nil
        self.isShowingHiddenPaths = actions.isShowingHiddenPaths
        self.isLauncherOpen = actions.isLauncherOpen
        self.hasFocusLocationBar = actions.focusLocationBar != nil
    }

    @MainActor
    var actions: WorkspaceCommandActions? {
        box.actions
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.boxID == rhs.boxID
            && lhs.hasShowAgent == rhs.hasShowAgent
            && lhs.canGoBack == rhs.canGoBack
            && lhs.canGoForward == rhs.canGoForward
            && lhs.hasNewTab == rhs.hasNewTab
            && lhs.hasNewBrowserTab == rhs.hasNewBrowserTab
            && lhs.hasSplitVertically == rhs.hasSplitVertically
            && lhs.hasSplitHorizontally == rhs.hasSplitHorizontally
            && lhs.hasClosePaneOrTab == rhs.hasClosePaneOrTab
            && lhs.hasFocusPane == rhs.hasFocusPane
            && lhs.hasPreviousTab == rhs.hasPreviousTab
            && lhs.hasNextTab == rhs.hasNextTab
            && lhs.hasSelectTabAtIndex == rhs.hasSelectTabAtIndex
            && lhs.hasToggleSidebar == rhs.hasToggleSidebar
            && lhs.hasToggleProperties == rhs.hasToggleProperties
            && lhs.hasToggleHiddenPaths == rhs.hasToggleHiddenPaths
            && lhs.isShowingHiddenPaths == rhs.isShowingHiddenPaths
            && lhs.isLauncherOpen == rhs.isLauncherOpen
            && lhs.hasFocusLocationBar == rhs.hasFocusLocationBar
    }
}

private struct WorkspaceCommandActionsKey: FocusedValueKey {
    typealias Value = FocusedWorkspaceCommands
}

extension FocusedValues {
    var workspaceCommands: FocusedWorkspaceCommands? {
        get { self[WorkspaceCommandActionsKey.self] }
        set { self[WorkspaceCommandActionsKey.self] = newValue }
    }
}

struct SpitiCommands: Commands {
    var openSettings: (() -> Void)? = nil
    var createNewNote: (() -> Void)? = nil
    var openNewWindow: (() -> Void)? = nil
    var joinedGroups: [JoinedGroupEntry] = []
    var openGroupInNewWindow: ((JoinedGroupEntry) -> Void)? = nil
    @FocusedValue(\.workspaceCommands) private var focusedCommands
    @ObservedObject private var hotkeys = HotkeysStore.shared
    #if targetEnvironment(macCatalyst)
    @ObservedObject private var commandRouter = MacWorkspaceCommandRouter.shared
    #endif

    private var actions: WorkspaceCommandActions? {
        #if targetEnvironment(macCatalyst)
        focusedCommands?.actions ?? commandRouter.actions
        #else
        focusedCommands?.actions
        #endif
    }

    var body: some Commands {
        CommandGroup(replacing: .appSettings) {
            Button("Settings…") {
                if let openSettings {
                    openSettings()
                } else {
                    actions?.showSettings()
                }
            }
            .hotkeyShortcut(hotkeys.activeShortcut(for: .settings))
            .disabled(openSettings == nil && actions == nil)
        }

        CommandGroup(replacing: .newItem) {
            Button("New Note") {
                if let actions {
                    actions.newNote()
                } else {
                    createNewNote?()
                }
            }
            .hotkeyShortcut(hotkeys.activeShortcut(for: .newNote))
            .disabled(actions == nil && createNewNote == nil)

            Button("New Contact…") {
                actions?.newContact?()
            }
            .disabled(actions?.newContact == nil)

            Button("New View…") {
                actions?.newView?()
            }
            .disabled(actions?.newView == nil)

            #if targetEnvironment(macCatalyst)
            Button("New Window") {
                openNewWindow?()
            }
            .keyboardShortcut("n", modifiers: [.command, .shift])
            .disabled(openNewWindow == nil)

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
                actions?.newTab?()
            }
            .hotkeyShortcut(hotkeys.activeShortcut(for: .newTab))
            .disabled(actions?.newTab == nil)

            Button("New Browser Tab") {
                actions?.newBrowserTab?()
            }
            .hotkeyShortcut(hotkeys.activeShortcut(for: .newBrowserTab))
            .disabled(actions?.newBrowserTab == nil)

            Button("Split Vertically") {
                actions?.splitVertically?()
            }
            .hotkeyShortcut(hotkeys.activeShortcut(for: .splitVertically))
            .disabled(actions?.splitVertically == nil)

            Button("Split Horizontally") {
                actions?.splitHorizontally?()
            }
            .hotkeyShortcut(hotkeys.activeShortcut(for: .splitHorizontally))
            .disabled(actions?.splitHorizontally == nil)
            #endif
        }

        CommandGroup(replacing: .saveItem) {
            Button("Save Note") {
                actions?.saveNote()
            }
            .hotkeyShortcut(hotkeys.activeShortcut(for: .saveNote))
            .disabled(actions == nil)
        }

        CommandGroup(after: .textEditing) {
            Divider()
            Button("Search Workspace…") {
                actions?.showSearch()
            }
            .hotkeyShortcut(hotkeys.activeShortcut(for: .searchWorkspace))
            .disabled(actions == nil)

            Button("Find in All Notes…") {
                actions?.showSearch()
            }
            .hotkeyShortcut(hotkeys.activeShortcut(for: .findInAllNotes))
            .disabled(actions == nil)
        }

        CommandMenu("Go") {
            Button("Launcher…") {
                actions?.openLauncher()
            }
            .hotkeyShortcut(hotkeys.activeShortcut(for: .launcher))
            .disabled(actions == nil)

            Divider()

            Button("Home") {
                actions?.showHome()
            }
            .hotkeyShortcut(hotkeys.activeShortcut(for: .goHome))
            .disabled(actions == nil || actions?.isLauncherOpen == true)

            Button("Agent") {
                actions?.showAgent?()
            }
            .hotkeyShortcut(hotkeys.activeShortcut(for: .goAgent))
            .disabled(actions?.showAgent == nil || actions?.isLauncherOpen == true)

            Button("Search") {
                actions?.showSearch()
            }
            .hotkeyShortcut(hotkeys.activeShortcut(for: .goSearch))
            .disabled(actions == nil || actions?.isLauncherOpen == true)

            Divider()

            Button("Back") {
                actions?.goBack?()
            }
            .hotkeyShortcut(hotkeys.activeShortcut(for: .back))
            .disabled(actions?.goBack == nil)

            Button("Forward") {
                actions?.goForward?()
            }
            .hotkeyShortcut(hotkeys.activeShortcut(for: .forward))
            .disabled(actions?.goForward == nil)

            #if targetEnvironment(macCatalyst)
            Button("Focus Location Bar") {
                actions?.focusLocationBar?()
            }
            .keyboardShortcut("l", modifiers: .command)
            .disabled(actions?.focusLocationBar == nil)

            Divider()

            Button("Toggle Sidebar") {
                actions?.toggleSidebar?()
            }
            .hotkeyShortcut(hotkeys.activeShortcut(for: .toggleSidebar))
            .disabled(actions?.toggleSidebar == nil)

            Button("Toggle Properties") {
                actions?.toggleProperties?()
            }
            .hotkeyShortcut(hotkeys.activeShortcut(for: .toggleProperties))
            .disabled(actions?.toggleProperties == nil)
            #endif

            Button(actions?.isShowingHiddenPaths == true ? "Hide Hidden Paths" : "Show Hidden Paths") {
                actions?.toggleHiddenPaths?()
            }
            .hotkeyShortcut(hotkeys.activeShortcut(for: .toggleHiddenPaths))
            .disabled(actions?.toggleHiddenPaths == nil)

            #if targetEnvironment(macCatalyst)

            Divider()

            Button("Focus Pane Left") {
                actions?.focusPane?(.left)
            }
            .hotkeyShortcut(hotkeys.activeShortcut(for: .focusPaneLeft))
            .disabled(actions?.focusPane == nil)

            Button("Focus Pane Right") {
                actions?.focusPane?(.right)
            }
            .hotkeyShortcut(hotkeys.activeShortcut(for: .focusPaneRight))
            .disabled(actions?.focusPane == nil)

            Button("Focus Pane Up") {
                actions?.focusPane?(.up)
            }
            .hotkeyShortcut(hotkeys.activeShortcut(for: .focusPaneUp))
            .disabled(actions?.focusPane == nil)

            Button("Focus Pane Down") {
                actions?.focusPane?(.down)
            }
            .hotkeyShortcut(hotkeys.activeShortcut(for: .focusPaneDown))
            .disabled(actions?.focusPane == nil)

            Divider()

            Button("Previous Tab") {
                actions?.previousTab?()
            }
            .hotkeyShortcut(hotkeys.activeShortcut(for: .previousTab))
            .disabled(actions?.previousTab == nil)

            Button("Next Tab") {
                actions?.nextTab?()
            }
            .hotkeyShortcut(hotkeys.activeShortcut(for: .nextTab))
            .disabled(actions?.nextTab == nil)

            Divider()

            ForEach(0..<9, id: \.self) { index in
                Button("Tab \(index + 1)") {
                    actions?.selectTabAtIndex?(index)
                }
                .hotkeyShortcut(HotkeyAction.selectTab(index: index).flatMap { hotkeys.activeShortcut(for: $0) })
                .disabled(actions?.selectTabAtIndex == nil || actions?.isLauncherOpen == true)
            }
            #endif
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
