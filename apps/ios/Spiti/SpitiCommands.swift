import SwiftUI
import UIKit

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

    private func canRunBuiltIn(_ id: String) -> Bool {
        guard let availability = CommandRegistry.builtInsByID[id]?.availability else { return false }
        return availability.unavailableReason(
            hasWindow: router.hasActiveDispatcher, capabilities: capabilities
        ) == nil
    }

    private func shortcut(for commandID: String) -> KeyboardShortcut? {
        keymap.activeShortcut(forCommandID: commandID, isLauncherOpen: isLauncherOpen)
    }

    var body: some Commands {
        CommandGroup(replacing: .appSettings) {
            Button("Settings…") {
                router.dispatchInteractive(.command(id: CommandID.settings))
            }
            .hotkeyShortcut(shortcut(for: CommandID.settings))
            .disabled(!canOpenSettings && !capabilities.hasActiveWorkspace)
        }

        CommandGroup(replacing: .newItem) {
            Button("New Note") {
                router.dispatchInteractive(.command(id: CommandID.newNote))
            }
            .hotkeyShortcut(shortcut(for: CommandID.newNote))
            .disabled(!canRunBuiltIn(CommandID.newNote))

            Button("New Contact…") {
                router.dispatchInteractive(.command(id: CommandID.newContact))
            }
            .hotkeyShortcut(shortcut(for: CommandID.newContact))
            .disabled(!canRunBuiltIn(CommandID.newContact))

            Button("New View…") {
                router.dispatchInteractive(.command(id: CommandID.newView))
            }
            .hotkeyShortcut(shortcut(for: CommandID.newView))
            .disabled(!canRunBuiltIn(CommandID.newView))

            Button("New Template") {
                router.dispatchInteractive(.command(id: CommandID.newTemplate))
            }
            .hotkeyShortcut(shortcut(for: CommandID.newTemplate))
            .disabled(!capabilities.hasActiveWorkspace)

            Button("New Browser Tab") {
                router.dispatchInteractive(.command(id: CommandID.newBrowserTab))
            }
            .hotkeyShortcut(shortcut(for: CommandID.newBrowserTab))
            .disabled(!canRunBuiltIn(CommandID.newBrowserTab))

            #if targetEnvironment(macCatalyst)
            Button("Open Folder…") {
                router.dispatchInteractive(.command(id: CommandID.openFolder))
            }
            .hotkeyShortcut(shortcut(for: CommandID.openFolder))

            Button("New Window") {
                router.dispatchInteractive(.command(id: CommandID.newWindow))
            }
            .hotkeyShortcut(shortcut(for: CommandID.newWindow))

            Divider()

            Button("New Tab") {
                router.dispatchInteractive(.command(id: CommandID.newTab))
            }
            .hotkeyShortcut(shortcut(for: CommandID.newTab))
            .disabled(!canRunBuiltIn(CommandID.newTab))

            Button("Reopen Closed Tab") {
                router.dispatchInteractive(.command(id: CommandID.reopenClosedTab))
            }
            .hotkeyShortcut(shortcut(for: CommandID.reopenClosedTab))
            .disabled(!canRunBuiltIn(CommandID.reopenClosedTab))

            Button("Split Vertically") {
                router.dispatchInteractive(.command(id: CommandID.splitVertically))
            }
            .hotkeyShortcut(shortcut(for: CommandID.splitVertically))
            .disabled(!canRunBuiltIn(CommandID.splitVertically))

            Button("Split Horizontally") {
                router.dispatchInteractive(.command(id: CommandID.splitHorizontally))
            }
            .hotkeyShortcut(shortcut(for: CommandID.splitHorizontally))
            .disabled(!canRunBuiltIn(CommandID.splitHorizontally))
            #endif
        }

        CommandGroup(replacing: .saveItem) {
            Button("Save Note") {
                router.dispatchInteractive(.command(id: CommandID.saveNote))
            }
            .hotkeyShortcut(shortcut(for: CommandID.saveNote))
            .disabled(!canRunBuiltIn(CommandID.saveNote))
        }

        CommandGroup(after: .textEditing) {
            Divider()
            Button("Search…") {
                router.dispatchInteractive(.command(id: CommandID.searchWorkspace))
            }
            .hotkeyShortcut(shortcut(for: CommandID.searchWorkspace))
            .disabled(!capabilities.hasActiveWorkspace)
        }

        CommandMenu("Format") {
            Button("Bold") {
                router.dispatchInteractive(.command(id: CommandID.editorToggleBold))
            }
            .hotkeyShortcut(shortcut(for: CommandID.editorToggleBold))
            .disabled(!capabilities.canFormatProse)

            Divider()

            Button("Heading 1") {
                router.dispatchInteractive(.command(id: CommandID.editorHeading1))
            }
            .hotkeyShortcut(shortcut(for: CommandID.editorHeading1))
            .disabled(!capabilities.canEditActiveNote)

            Button("Heading 2") {
                router.dispatchInteractive(.command(id: CommandID.editorHeading2))
            }
            .hotkeyShortcut(shortcut(for: CommandID.editorHeading2))
            .disabled(!capabilities.canEditActiveNote)

            Button("Heading 3") {
                router.dispatchInteractive(.command(id: CommandID.editorHeading3))
            }
            .hotkeyShortcut(shortcut(for: CommandID.editorHeading3))
            .disabled(!capabilities.canEditActiveNote)

            Button("Body") {
                router.dispatchInteractive(.command(id: CommandID.editorBody))
            }
            .hotkeyShortcut(shortcut(for: CommandID.editorBody))
            .disabled(!capabilities.canEditActiveNote)

            Divider()

            Button("Toggle Bullet List") {
                router.dispatchInteractive(.command(id: CommandID.editorToggleBullet))
            }
            .hotkeyShortcut(shortcut(for: CommandID.editorToggleBullet))
            .disabled(!capabilities.canEditActiveNote)

            Button("Toggle Checklist") {
                router.dispatchInteractive(.command(id: CommandID.editorToggleChecklist))
            }
            .hotkeyShortcut(shortcut(for: CommandID.editorToggleChecklist))
            .disabled(!capabilities.canEditActiveNote)

            Button("Create Page from Selection") {
                router.dispatchInteractive(.command(id: CommandID.editorCreatePage))
            }
            .hotkeyShortcut(shortcut(for: CommandID.editorCreatePage))
            .disabled(!capabilities.canEditActiveNote)

            Divider()

            Button("Attach Photo…") {
                router.dispatchInteractive(.command(id: CommandID.editorAttachPhoto))
            }
            .hotkeyShortcut(shortcut(for: CommandID.editorAttachPhoto))
            .disabled(!capabilities.canEditActiveNote)

            if capabilities.canTakePhoto {
                Button("Take Photo…") {
                    router.dispatchInteractive(.command(id: CommandID.editorTakePhoto))
                }
                .hotkeyShortcut(shortcut(for: CommandID.editorTakePhoto))
                .disabled(!capabilities.canEditActiveNote)
            }

            Button("Record Voice Note…") {
                router.dispatchInteractive(.command(id: CommandID.editorRecordVoiceNote))
            }
            .hotkeyShortcut(shortcut(for: CommandID.editorRecordVoiceNote))
            .disabled(!capabilities.canEditActiveNote)

            Button("Choose File…") {
                router.dispatchInteractive(.command(id: CommandID.editorChooseFile))
            }
            .hotkeyShortcut(shortcut(for: CommandID.editorChooseFile))
            .disabled(!capabilities.canEditActiveNote)

            #if targetEnvironment(macCatalyst)
            Divider()

            Button(capabilities.isEditorToolbarVisible ? "Hide Editor Toolbar" : "Show Editor Toolbar") {
                router.dispatchInteractive(.command(id: CommandID.editorToggleToolbar))
            }
            .hotkeyShortcut(shortcut(for: CommandID.editorToggleToolbar))
            #endif
        }

        CommandMenu("Go") {
            Button("Launcher…") {
                router.dispatchInteractive(.command(id: CommandID.launcher))
            }
            .hotkeyShortcut(shortcut(for: CommandID.launcher))
            .disabled(!capabilities.hasActiveWorkspace)

            Divider()

            Button("Home") {
                router.dispatchInteractive(.command(id: CommandID.goHome))
            }
            .hotkeyShortcut(shortcut(for: CommandID.goHome))
            .disabled(!capabilities.hasActiveWorkspace)

            Divider()

            Button("Back") {
                router.dispatchInteractive(.command(id: CommandID.back))
            }
            .hotkeyShortcut(shortcut(for: CommandID.back))
            .disabled(!canRunBuiltIn(CommandID.back))

            Button("Forward") {
                router.dispatchInteractive(.command(id: CommandID.forward))
            }
            .hotkeyShortcut(shortcut(for: CommandID.forward))
            .disabled(!canRunBuiltIn(CommandID.forward))

            Button("Focus Location Bar") {
                router.dispatchInteractive(.command(id: CommandID.focusLocationBar))
            }
            .hotkeyShortcut(shortcut(for: CommandID.focusLocationBar))
            .disabled(!capabilities.hasFocusLocationBar)

            #if targetEnvironment(macCatalyst)
            Divider()

            Button("Toggle Sidebar") {
                router.dispatchInteractive(.command(id: CommandID.toggleSidebar))
            }
            .hotkeyShortcut(shortcut(for: CommandID.toggleSidebar))
            .disabled(!canRunBuiltIn(CommandID.toggleSidebar))

            Button("Toggle Properties") {
                router.dispatchInteractive(.command(id: CommandID.toggleProperties))
            }
            .hotkeyShortcut(shortcut(for: CommandID.toggleProperties))
            .disabled(!canRunBuiltIn(CommandID.toggleProperties))
            #endif

            Button(capabilities.isShowingHiddenPaths ? "Hide Hidden Paths" : "Show Hidden Paths") {
                router.dispatchInteractive(.command(id: CommandID.toggleHiddenPaths))
            }
            .hotkeyShortcut(shortcut(for: CommandID.toggleHiddenPaths))
            .disabled(!capabilities.hasToggleHiddenPaths)

            #if targetEnvironment(macCatalyst)
            Divider()

            Button("Focus Pane Left") {
                router.dispatchInteractive(.command(id: CommandID.focusPaneLeft))
            }
            .hotkeyShortcut(shortcut(for: CommandID.focusPaneLeft))
            .disabled(!capabilities.hasFocusPane)

            Button("Focus Pane Right") {
                router.dispatchInteractive(.command(id: CommandID.focusPaneRight))
            }
            .hotkeyShortcut(shortcut(for: CommandID.focusPaneRight))
            .disabled(!capabilities.hasFocusPane)

            Button("Focus Pane Up") {
                router.dispatchInteractive(.command(id: CommandID.focusPaneUp))
            }
            .hotkeyShortcut(shortcut(for: CommandID.focusPaneUp))
            .disabled(!capabilities.hasFocusPane)

            Button("Focus Pane Down") {
                router.dispatchInteractive(.command(id: CommandID.focusPaneDown))
            }
            .hotkeyShortcut(shortcut(for: CommandID.focusPaneDown))
            .disabled(!capabilities.hasFocusPane)

            Divider()

            Button("Previous Tab") {
                router.dispatchInteractive(.command(id: CommandID.previousTab))
            }
            .hotkeyShortcut(shortcut(for: CommandID.previousTab))
            .disabled(!canRunBuiltIn(CommandID.previousTab))

            Button("Next Tab") {
                router.dispatchInteractive(.command(id: CommandID.nextTab))
            }
            .hotkeyShortcut(shortcut(for: CommandID.nextTab))
            .disabled(!canRunBuiltIn(CommandID.nextTab))

            Divider()

            ForEach(0..<9, id: \.self) { index in
                if let tabID = CommandID.selectTab(index: index) {
                    Button("Tab \(index + 1)") {
                        router.dispatchInteractive(.command(id: tabID))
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
                        router.dispatchInteractive(entry.target)
                    }
                    .hotkeyShortcut(
                        keymap.activeShortcut(for: entry.target, isLauncherOpen: isLauncherOpen)
                    )
                    .disabled(!capabilities.hasActiveWorkspace)
                }
            }
        }
    }
}
