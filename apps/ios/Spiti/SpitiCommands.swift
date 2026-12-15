import SwiftUI
#if targetEnvironment(macCatalyst)
import UIKit
#endif

struct WorkspaceCommandActions {
    let openQuickSwitcher: () -> Void
    let showHome: () -> Void
    let showAgent: (() -> Void)?
    let newNote: () -> Void
    let showSearch: () -> Void
    let showSettings: () -> Void
    let goBack: (() -> Void)?
    let goForward: (() -> Void)?
    var newTab: (() -> Void)? = nil
    var splitVertically: (() -> Void)? = nil
    var splitHorizontally: (() -> Void)? = nil
    var closePaneOrTab: (() -> Void)? = nil
    var focusPane: ((SplitDirection) -> Void)? = nil
    var previousTab: (() -> Void)? = nil
    var nextTab: (() -> Void)? = nil
    var selectTabAtIndex: ((Int) -> Void)? = nil
    var toggleSidebar: (() -> Void)? = nil
}

#if targetEnvironment(macCatalyst)
/// Keeps active workspace command actions reachable from the macOS menu bar even when
/// first responder is inside a UIKit view (`UITextView` / `UICollectionView`) where
/// SwiftUI's `@FocusedValue` can momentarily resolve to `nil`.
@MainActor
final class MacWorkspaceCommandRouter: ObservableObject {
    static let shared = MacWorkspaceCommandRouter()
    @Published var actions: WorkspaceCommandActions?
}

@MainActor
enum MacKeyModifiers {
    private static var rawShiftPressed: Bool = false
    private static var rawCommandPressed: Bool = false
    private static var lastTouchUptime: TimeInterval = 0
    private static let activeWindowSeconds: TimeInterval = 0.35

    static var isShiftPressed: Bool {
        rawShiftPressed && (ProcessInfo.processInfo.systemUptime - lastTouchUptime) <= activeWindowSeconds
    }

    static var isCommandPressed: Bool {
        rawCommandPressed && (ProcessInfo.processInfo.systemUptime - lastTouchUptime) <= activeWindowSeconds
    }

    static func record(flags: UIKeyModifierFlags) {
        rawShiftPressed = flags.contains(.shift)
        rawCommandPressed = flags.contains(.command)
        lastTouchUptime = ProcessInfo.processInfo.systemUptime
    }

    static func clear() {
        rawShiftPressed = false
        rawCommandPressed = false
        lastTouchUptime = 0
    }

    static func installTrackerIfNeeded(on window: UIWindow) {
        let alreadyInstalled = window.gestureRecognizers?.contains(where: { $0 is MacShiftTrackingGestureRecognizer }) ?? false
        guard !alreadyInstalled else { return }
        let recognizer = MacShiftTrackingGestureRecognizer()
        recognizer.delegate = recognizer
        window.addGestureRecognizer(recognizer)
    }
}

private final class MacShiftTrackingGestureRecognizer: UIGestureRecognizer, UIGestureRecognizerDelegate {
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

private struct WorkspaceCommandActionsKey: FocusedValueKey {
    typealias Value = WorkspaceCommandActions
}

extension FocusedValues {
    var workspaceActions: WorkspaceCommandActions? {
        get { self[WorkspaceCommandActionsKey.self] }
        set { self[WorkspaceCommandActionsKey.self] = newValue }
    }
}

struct SpitiCommands: Commands {
    var openSettings: (() -> Void)? = nil
    var createNewNote: (() -> Void)? = nil
    @FocusedValue(\.workspaceActions) private var focusedActions
    #if targetEnvironment(macCatalyst)
    @ObservedObject private var commandRouter = MacWorkspaceCommandRouter.shared
    #endif

    private var actions: WorkspaceCommandActions? {
        #if targetEnvironment(macCatalyst)
        focusedActions ?? commandRouter.actions
        #else
        focusedActions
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
            .keyboardShortcut(",", modifiers: .command)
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
            .keyboardShortcut("n", modifiers: .command)
            .disabled(actions == nil && createNewNote == nil)

            #if targetEnvironment(macCatalyst)
            Divider()

            Button("New Tab") {
                actions?.newTab?()
            }
            .keyboardShortcut("t", modifiers: .command)
            .disabled(actions?.newTab == nil)

            Button("Split Vertically") {
                actions?.splitVertically?()
            }
            .keyboardShortcut("d", modifiers: .command)
            .disabled(actions?.splitVertically == nil)

            Button("Split Horizontally") {
                actions?.splitHorizontally?()
            }
            .keyboardShortcut("d", modifiers: [.command, .shift])
            .disabled(actions?.splitHorizontally == nil)
            #endif
        }

        CommandGroup(after: .textEditing) {
            Divider()
            Button("Search Workspace…") {
                actions?.showSearch()
            }
            .keyboardShortcut("k", modifiers: .command)
            .disabled(actions == nil)

            Button("Find in All Notes…") {
                actions?.showSearch()
            }
            .keyboardShortcut("f", modifiers: [.command, .shift])
            .disabled(actions == nil)
        }

        CommandMenu("Go") {
            Button("Quick Open…") {
                actions?.openQuickSwitcher()
            }
            .keyboardShortcut("o", modifiers: .command)
            .disabled(actions == nil)

            Divider()

            #if targetEnvironment(macCatalyst)
            Button("Home") {
                actions?.showHome()
            }
            .disabled(actions == nil)

            Button("Agent") {
                actions?.showAgent?()
            }
            .disabled(actions?.showAgent == nil)

            Button("Search") {
                actions?.showSearch()
            }
            .disabled(actions == nil)
            #else
            Button("Home") {
                actions?.showHome()
            }
            .keyboardShortcut("1", modifiers: .command)
            .disabled(actions == nil)

            Button("Agent") {
                actions?.showAgent?()
            }
            .keyboardShortcut("2", modifiers: .command)
            .disabled(actions?.showAgent == nil)

            Button("Search") {
                actions?.showSearch()
            }
            .keyboardShortcut("3", modifiers: .command)
            .disabled(actions == nil)
            #endif

            Divider()

            Button("Back") {
                actions?.goBack?()
            }
            .keyboardShortcut("[", modifiers: .command)
            .disabled(actions?.goBack == nil)

            Button("Forward") {
                actions?.goForward?()
            }
            .keyboardShortcut("]", modifiers: .command)
            .disabled(actions?.goForward == nil)

            #if targetEnvironment(macCatalyst)
            Divider()

            Button("Toggle Sidebar") {
                actions?.toggleSidebar?()
            }
            .keyboardShortcut("b", modifiers: [.command, .shift])
            .disabled(actions?.toggleSidebar == nil)

            Divider()

            Button("Focus Pane Left") {
                actions?.focusPane?(.left)
            }
            .keyboardShortcut(.leftArrow, modifiers: [.command, .option])
            .disabled(actions?.focusPane == nil)

            Button("Focus Pane Right") {
                actions?.focusPane?(.right)
            }
            .keyboardShortcut(.rightArrow, modifiers: [.command, .option])
            .disabled(actions?.focusPane == nil)

            Button("Focus Pane Up") {
                actions?.focusPane?(.up)
            }
            .keyboardShortcut(.upArrow, modifiers: [.command, .option])
            .disabled(actions?.focusPane == nil)

            Button("Focus Pane Down") {
                actions?.focusPane?(.down)
            }
            .keyboardShortcut(.downArrow, modifiers: [.command, .option])
            .disabled(actions?.focusPane == nil)

            Divider()

            Button("Previous Tab") {
                actions?.previousTab?()
            }
            .keyboardShortcut("[", modifiers: [.command, .shift])
            .disabled(actions?.previousTab == nil)

            Button("Next Tab") {
                actions?.nextTab?()
            }
            .keyboardShortcut("]", modifiers: [.command, .shift])
            .disabled(actions?.nextTab == nil)

            Divider()

            ForEach(0..<9, id: \.self) { index in
                Button("Tab \(index + 1)") {
                    actions?.selectTabAtIndex?(index)
                }
                .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: .command)
                .disabled(actions?.selectTabAtIndex == nil)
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
