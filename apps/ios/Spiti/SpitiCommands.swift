import SwiftUI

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
}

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
    @FocusedValue(\.workspaceActions) private var actions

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

        #if targetEnvironment(macCatalyst)
        CommandGroup(replacing: .saveItem) {
            Button(actions?.closePaneOrTab != nil ? "Close Pane" : "Close Window") {
                if let closePaneOrTab = actions?.closePaneOrTab {
                    closePaneOrTab()
                } else {
                    Self.closeActiveMacWindow()
                }
            }
            .keyboardShortcut("w", modifiers: .command)
        }
        #endif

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
            #endif
        }
    }

    #if targetEnvironment(macCatalyst)
    @MainActor
    private static func closeActiveMacWindow() {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let targetScene = scenes.first(where: { scene in
            scene.activationState == .foregroundActive && scene.windows.contains(where: \.isKeyWindow)
        }) ?? scenes.first(where: { $0.activationState == .foregroundActive })
        guard let targetScene else { return }
        UIApplication.shared.requestSceneSessionDestruction(targetScene.session, options: nil, errorHandler: nil)
    }
    #endif
}
