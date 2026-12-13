import SwiftUI

struct WorkspaceCommandActions {
    let openQuickSwitcher: () -> Void
    let showHome: () -> Void
    let showAgent: () -> Void
    let showCalendar: () -> Void
    let showTodos: () -> Void
    let showContacts: () -> Void
    let newNote: () -> Void
    let showSearch: () -> Void
    let showSettings: () -> Void
    let goBack: (() -> Void)?
    let goForward: (() -> Void)?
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

            Button("Notes") {
                actions?.showHome()
            }
            .keyboardShortcut("1", modifiers: .command)
            .disabled(actions == nil)

            Button("Agent") {
                actions?.showAgent()
            }
            .keyboardShortcut("2", modifiers: .command)
            .disabled(actions == nil)

            Button("Calendar") {
                actions?.showCalendar()
            }
            .keyboardShortcut("3", modifiers: .command)
            .disabled(actions == nil)

            Button("Todos") {
                actions?.showTodos()
            }
            .keyboardShortcut("4", modifiers: .command)
            .disabled(actions == nil)

            Button("Contacts") {
                actions?.showContacts()
            }
            .keyboardShortcut("5", modifiers: .command)
            .disabled(actions == nil)

            Button("Search") {
                actions?.showSearch()
            }
            .keyboardShortcut("6", modifiers: .command)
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
        }
    }
}
