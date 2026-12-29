import Foundation
import SpitiPluginKit

struct BuiltInCommandAvailability: Equatable, Sendable {
    var capability: (KeyPath<CommandMenuCapabilities, Bool> & Sendable)? = nil
    var explanation: String? = nil
    var requiresWindow = true

    func unavailableReason(hasWindow: Bool, capabilities: CommandMenuCapabilities) -> String? {
        if requiresWindow && !hasWindow { return "No active workspace window" }
        if let capability, !capabilities[keyPath: capability] {
            return explanation ?? "Command unavailable in the active workspace"
        }
        return nil
    }
}

struct BuiltInCommandDiscovery: Equatable, Sendable {
    enum Scope: String, Sendable {
        case window
        case path
    }

    var scope: Scope
    var description: String
    var capability: (KeyPath<CommandMenuCapabilities, Bool> & Sendable)? = nil
    var unavailableReason: String? = nil
    var requiresWindow = true

    var availability: BuiltInCommandAvailability {
        .init(capability: capability, explanation: unavailableReason, requiresWindow: requiresWindow)
    }
}

struct BuiltInCommandDefinition: Identifiable, Sendable {
    let id: String
    let title: String
    let subtitle: String?
    let scope: KeymapScope
    let host: ShortcutHost
    let isMacOnly: Bool
    let macDefault: HotkeyBinding?
    let iPadDefault: HotkeyBinding?

    /// Sole authoritative owner of base `CommandParameter`s for this built-in command.
    var parameters: [CommandParameter] = []
    var discovery: BuiltInCommandDiscovery? = nil
    var outputFields: [PluginCommandOutputField] = []
    var requiresInteractiveUI = false
    var requiresNoteContext = false
    var requiresStandaloneInvocation = false
    var unmanagedWindowAction: UnmanagedWindowAction? = nil
    var executable: BuiltInExecutableCommands.Definition? = nil
    var executableAvailability: BuiltInCommandAvailability? = nil

    var availability: BuiltInCommandAvailability? { executableAvailability ?? discovery?.availability }
    var openTargetCapabilities: OpenTargetCapabilities? { OpenTargetCapabilities(from: parameters) }
    var launcherTextParameterID: String? { parameters.launcherTextParameterID }
    var supportsPipelineExecution: Bool { !requiresStandaloneInvocation }
    var requiresMountedEditor: Bool { CommandID.editorAction(for: id) != nil }

    func executableDescriptor(
        scope overrideScope: String? = nil,
        executionMode overrideMode: String? = nil
    ) -> ExecutableCommandDescriptor {
        if let executable {
            return ExecutableCommandDescriptor(
                id: id,
                title: executable.title,
                subtitle: executable.subtitle,
                systemImage: executable.systemImage,
                parameterSummary: executable.parameterSummary,
                parameters: parameters,
                outputFields: outputFields,
                scope: overrideScope ?? executable.scope,
                executionMode: overrideMode ?? executable.executionMode,
                source: "mac_app",
                supportsPipelineExecution: supportsPipelineExecution,
                requiresInteractiveUI: requiresInteractiveUI,
                requiresMountedEditor: requiresMountedEditor
            )
        }
        return ExecutableCommandDescriptor(
            id: id,
            title: title,
            subtitle: discovery?.description ?? subtitle,
            systemImage: "command",
            parameterSummary: nil,
            parameters: parameters,
            outputFields: outputFields,
            scope: overrideScope ?? discovery?.scope.rawValue ?? "window",
            executionMode: overrideMode ?? "ui",
            source: "mac_app",
            supportsPipelineExecution: supportsPipelineExecution,
            requiresInteractiveUI: requiresInteractiveUI,
            requiresMountedEditor: requiresMountedEditor
        )
    }

    enum UnmanagedWindowAction: Equatable, Sendable {
        case close

        #if targetEnvironment(macCatalyst)
        @MainActor
        func perform(sceneID: String) -> Bool {
            switch self {
            case .close: return ActiveSceneTracker.shared.closeWindow(sceneID: sceneID)
            }
        }
        #endif
    }

    enum ContextRequirement {
        case none, note, editorSelection
    }

    var contextRequirement: ContextRequirement {
        if let action = CommandID.editorAction(for: id) {
            if case .attach = action { return .note }
            return .editorSelection
        }
        return requiresNoteContext ? .note : .none
    }

    var target: CommandTarget {
        .command(id: id)
    }

    func defaultBinding(isMac: Bool) -> HotkeyBinding? {
        isMac ? macDefault : iPadDefault
    }
}

/// Authoritative registry of built-in Spiti+ commands with default bindings, shortcut hosts,
/// and the single authoritative `parameters: [CommandParameter]` declaration for every built-in.
enum CommandRegistry {
    private static let paneDispositionCapabilities: OpenTargetCapabilities = {
        #if targetEnvironment(macCatalyst)
        .allPaneTargets(default: .currentPane)
        #else
        OpenTargetCapabilities(defaultDisposition: .currentPane, supported: [.currentPane])
        #endif
    }()

    private static let optionalPathParameter = CommandParameter(
        id: "path",
        placeholder: "note",
        kind: .path,
        semanticType: .path,
        isOptional: true,
        implicitInput: .invocationPath,
        acceptsFreeformPath: false
    )

    static let builtIns: [BuiltInCommandDefinition] = [
        // General
        executable(
            BuiltInExecutableCommands.openURIDefinition,
            parameters: [
                CommandParameter(
                    id: OpenURIArguments.Parameter.uri.rawValue,
                    placeholder: "path or URI",
                    kind: .text,
                    semanticType: .uri,
                    isOptional: false
                ),
                .disposition(capabilities: paneDispositionCapabilities),
            ],
            host: .dynamicShortcutsMenu,
            outputFields: CommandOutputSchemas.workspaceObject
        ),
        executable(
            BuiltInExecutableCommands.newNoteDefinition,
            parameters: [
                CommandParameter(
                    id: NewNoteCommandArgs.template,
                    placeholder: "template",
                    kind: .path,
                    isOptional: true,
                    acceptsFreeformPath: false
                ),
                CommandParameter(
                    id: NewNoteCommandArgs.directory,
                    placeholder: "path",
                    kind: .path,
                    semanticType: .path,
                    isOptional: true
                ),
                CommandParameter(
                    id: NewNoteCommandArgs.title,
                    placeholder: "title",
                    kind: .text,
                    isOptional: true,
                    reuse: .perInvocation,
                    acceptsLauncherText: true
                ),
                .disposition(capabilities: .allPaneTargets(default: .currentPane)),
            ],
            host: .menuBar,
            binding: HotkeyBinding(key: .character("n"), modifiers: .command),
            availability: .init(
                capability: \CommandMenuCapabilities.hasActiveWorkspace, explanation: "No active workspace"
            ),
            outputFields: CommandOutputSchemas.workspaceObject
        ),
        executable(
            BuiltInExecutableCommands.newTemplateDefinition,
            parameters: [
                CommandParameter(
                    id: NewNoteCommandArgs.directory,
                    placeholder: "path",
                    kind: .path,
                    semanticType: .path,
                    isOptional: true
                ),
                CommandParameter(
                    id: NewNoteCommandArgs.title,
                    placeholder: "title",
                    kind: .text,
                    isOptional: true,
                    reuse: .perInvocation,
                    acceptsLauncherText: true
                ),
                .disposition(capabilities: .allPaneTargets(default: .currentPane)),
            ],
            host: .menuBar,
            availability: .init(
                capability: \CommandMenuCapabilities.hasActiveWorkspace, explanation: "No active workspace"
            ),
            outputFields: CommandOutputSchemas.workspaceObject
        ),
        executable(
            BuiltInExecutableCommands.switchGroupDefinition,
            parameters: [
                CommandParameter(
                    id: SwitchGroupCommandArgs.group,
                    placeholder: "group",
                    kind: .entity,
                    semanticType: .string,
                    isOptional: false
                ),
                .disposition(capabilities: .windowOnly),
            ],
            host: .dynamicShortcutsMenu,
            availability: .init(requiresWindow: true),
            outputFields: CommandOutputSchemas.window
        ),
        executable(
            BuiltInExecutableCommands.clipboardCopyDefinition,
            parameters: [
                CommandParameter(
                    id: ClipboardCopyArgs.text,
                    placeholder: "text",
                    kind: .text,
                    semanticType: .string,
                    isOptional: false
                ),
            ],
            host: .dynamicShortcutsMenu,
            availability: .init(requiresWindow: false)
        ),
        executable(
            BuiltInExecutableCommands.deleteCommandDefinition,
            parameters: [
                CommandParameter(
                    id: DeleteCommandArgs.command,
                    placeholder: "command",
                    kind: .entity,
                    semanticType: .string,
                    isOptional: false,
                    allowsMultiple: true
                ),
            ],
            host: .dynamicShortcutsMenu,
            availability: .init(requiresWindow: false)
        ),
        executable(
            BuiltInExecutableCommands.editCommandDefinition,
            parameters: [
                CommandParameter(
                    id: EditCommandArgs.command,
                    placeholder: "command",
                    kind: .entity,
                    semanticType: .string,
                    isOptional: false
                ),
                CommandParameter(
                    id: EditCommandArgs.name,
                    placeholder: "name",
                    kind: .text,
                    semanticType: .string,
                    isOptional: true
                ),
                CommandParameter(
                    id: EditCommandArgs.icon,
                    placeholder: "icon",
                    kind: .text,
                    semanticType: .string,
                    isOptional: true
                ),
            ],
            host: .dynamicShortcutsMenu,
            availability: .init(requiresWindow: false)
        ),
        BuiltInCommandDefinition(
            id: CommandID.newWindow, title: "New Window", subtitle: "Open a new workspace window",
            scope: .global, host: .menuBar, isMacOnly: true,
            macDefault: HotkeyBinding(key: .character("n"), modifiers: [.command, .shift]),
            iPadDefault: nil,
            outputFields: CommandOutputSchemas.window
        ),
        BuiltInCommandDefinition(
            id: CommandID.openFolder, title: "Open Folder…", subtitle: "Open any local directory as a workspace",
            scope: .global, host: .menuBar, isMacOnly: true,
            macDefault: HotkeyBinding(key: .character("o"), modifiers: [.command, .shift]),
            iPadDefault: nil,
            outputFields: CommandOutputSchemas.folderWindow,
            requiresInteractiveUI: true
        ),
        BuiltInCommandDefinition(
            id: CommandID.saveNote, title: "Save Note", subtitle: nil,
            scope: .global, host: .menuBar, isMacOnly: false,
            macDefault: HotkeyBinding(key: .character("s"), modifiers: .command),
            iPadDefault: HotkeyBinding(key: .character("s"), modifiers: .command),
            discovery: .init(scope: .path, description: "Flush and save the active note", capability: \CommandMenuCapabilities.canEditActiveNote, unavailableReason: "No editable note active"),
            requiresNoteContext: true, requiresStandaloneInvocation: true
        ),
        // 7 Path actions (registered with optional `path` implicitInput: .invocationPath)
        executable(
            BuiltInExecutableCommands.togglePinNoteDefinition,
            parameters: [optionalPathParameter],
            host: .dynamicShortcutsMenu,
            availability: .init(capability: \CommandMenuCapabilities.hasActiveWorkspace, explanation: "No active workspace"),
            requiresNoteContext: true
        ),
        executable(
            BuiltInExecutableCommands.pageSettingsDefinition,
            parameters: [optionalPathParameter],
            host: .dynamicShortcutsMenu,
            availability: .init(capability: \CommandMenuCapabilities.hasActiveWorkspace, explanation: "No active workspace"),
            requiresInteractiveUI: true,
            requiresNoteContext: true
        ),
        executable(
            BuiltInExecutableCommands.copyURIDefinition,
            parameters: [optionalPathParameter],
            host: .dynamicShortcutsMenu,
            availability: .init(capability: \CommandMenuCapabilities.hasActiveWorkspace, explanation: "No active workspace"),
            requiresNoteContext: true
        ),
        executable(
            BuiltInExecutableCommands.copyFullPathDefinition,
            parameters: [optionalPathParameter],
            host: .dynamicShortcutsMenu,
            availability: .init(capability: \CommandMenuCapabilities.hasActiveWorkspace, explanation: "No active workspace"),
            requiresNoteContext: true
        ),
        executable(
            BuiltInExecutableCommands.copyMarkdownDefinition,
            parameters: [optionalPathParameter],
            host: .dynamicShortcutsMenu,
            availability: .init(capability: \CommandMenuCapabilities.hasActiveWorkspace, explanation: "No active workspace"),
            requiresNoteContext: true
        ),
        executable(
            BuiltInExecutableCommands.archiveNoteDefinition,
            parameters: [optionalPathParameter],
            host: .dynamicShortcutsMenu,
            availability: .init(capability: \CommandMenuCapabilities.hasActiveWorkspace, explanation: "No active workspace"),
            requiresNoteContext: true
        ),
        executable(
            BuiltInExecutableCommands.deleteNoteDefinition,
            parameters: [optionalPathParameter],
            host: .dynamicShortcutsMenu,
            availability: .init(capability: \CommandMenuCapabilities.hasActiveWorkspace, explanation: "No active workspace"),
            requiresInteractiveUI: true,
            requiresNoteContext: true
        ),
        BuiltInCommandDefinition(
            id: CommandID.insertInlineView, title: "Insert Inline View", subtitle: "Embed a live View in the current note",
            scope: .global, host: .dynamicShortcutsMenu, isMacOnly: false,
            macDefault: nil, iPadDefault: nil,
            requiresInteractiveUI: true
        ),
        BuiltInCommandDefinition(
            id: CommandID.insertKanbanColumn, title: "Insert Kanban Column", subtitle: "Embed a Kanban board column in the current note",
            scope: .global, host: .dynamicShortcutsMenu, isMacOnly: false,
            macDefault: nil,
            iPadDefault: nil,
            requiresInteractiveUI: true
        ),
        BuiltInCommandDefinition(
            id: CommandID.settings, title: "Settings", subtitle: "Open Spiti+ Settings",
            scope: .global, host: .menuBar, isMacOnly: false,
            macDefault: HotkeyBinding(key: .character(","), modifiers: .command),
            iPadDefault: HotkeyBinding(key: .character(","), modifiers: .command),
            requiresInteractiveUI: true
        ),
        BuiltInCommandDefinition(
            id: CommandID.resetAllHotkeys, title: "Reset All Hotkeys", subtitle: "Restore all keyboard shortcuts to defaults",
            scope: .global, host: .dynamicShortcutsMenu, isMacOnly: false,
            macDefault: nil,
            iPadDefault: nil,
            requiresInteractiveUI: true
        ),
        BuiltInCommandDefinition(
            id: CommandID.addDevice, title: "Add a Device", subtitle: "Create a pairing link for another device",
            scope: .global, host: .dynamicShortcutsMenu, isMacOnly: false,
            macDefault: nil,
            iPadDefault: nil,
            outputFields: CommandOutputSchemas.pairingURI
        ),
        BuiltInCommandDefinition(
            id: CommandID.close, title: "Close", subtitle: "Pane, tab, or window",
            scope: .global, host: .menuBar, isMacOnly: true,
            macDefault: HotkeyBinding(key: .character("w"), modifiers: .command),
            iPadDefault: nil,
            discovery: .init(scope: .window, description: "Close the active pane, tab, or window", requiresWindow: false),
            unmanagedWindowAction: .close
        ),

        // Search & Launcher
        executable(
            BuiltInExecutableCommands.launcherOpenDefinition,
            parameters: [
                CommandParameter(
                    id: LauncherCommandArgs.tab,
                    placeholder: "tab",
                    kind: .entity,
                    semanticType: .string,
                    isOptional: true,
                    allowedValues: LauncherTab.allCases.map { .string($0.wireValue) }
                ),
                CommandParameter(
                    id: LauncherCommandArgs.scope,
                    placeholder: "path",
                    kind: .path,
                    semanticType: .path,
                    isOptional: true,
                    acceptsFreeformPath: false
                ),
                CommandParameter(
                    id: LauncherCommandArgs.query,
                    placeholder: "query",
                    kind: .text,
                    semanticType: .string,
                    isOptional: true
                ),
            ],
            host: .menuBar,
            binding: HotkeyBinding(key: .character("p"), modifiers: .command),
            availability: .init(requiresWindow: true),
            requiresInteractiveUI: true,
            requiresStandaloneInvocation: true
        ),
        BuiltInCommandDefinition(
            id: CommandID.searchWorkspace, title: "Search", subtitle: nil,
            scope: .global, host: .menuBar, isMacOnly: false,
            macDefault: HotkeyBinding(key: .character("f"), modifiers: [.command, .shift]),
            iPadDefault: HotkeyBinding(key: .character("f"), modifiers: [.command, .shift]),
            discovery: .init(scope: .window, description: "Open workspace search")
        ),
        BuiltInCommandDefinition(
            id: CommandID.launcherTogglePin, title: "Pin Result in Launcher", subtitle: nil,
            scope: .launcher, host: .launcher, isMacOnly: false,
            macDefault: HotkeyBinding(key: .character("p"), modifiers: .option),
            iPadDefault: HotkeyBinding(key: .character("p"), modifiers: .option)
        ),
        BuiltInCommandDefinition(
            id: CommandID.launcherRecordHotkey, title: "Record Hotkey in Launcher", subtitle: "Assign shortcut to highlighted item",
            scope: .launcher, host: .launcher, isMacOnly: false,
            macDefault: HotkeyBinding(key: .character("k"), modifiers: [.command, .shift]),
            iPadDefault: HotkeyBinding(key: .character("k"), modifiers: [.command, .shift])
        ),

        // Navigation
        BuiltInCommandDefinition(
            id: CommandID.back, title: "Back", subtitle: nil,
            scope: .global, host: .menuBar, isMacOnly: false,
            macDefault: HotkeyBinding(key: .character("["), modifiers: .command),
            iPadDefault: HotkeyBinding(key: .character("["), modifiers: .command),
            discovery: .init(scope: .window, description: "Navigate back in pane history", capability: \CommandMenuCapabilities.canGoBack, unavailableReason: "No back history"),
            outputFields: CommandOutputSchemas.workspaceObject
        ),
        BuiltInCommandDefinition(
            id: CommandID.forward, title: "Forward", subtitle: nil,
            scope: .global, host: .menuBar, isMacOnly: false,
            macDefault: HotkeyBinding(key: .character("]"), modifiers: .command),
            iPadDefault: HotkeyBinding(key: .character("]"), modifiers: .command),
            discovery: .init(scope: .window, description: "Navigate forward in pane history", capability: \CommandMenuCapabilities.canGoForward, unavailableReason: "No forward history"),
            outputFields: CommandOutputSchemas.workspaceObject
        ),
        BuiltInCommandDefinition(
            id: CommandID.focusLocationBar, title: "Focus Location Bar", subtitle: nil,
            scope: .global, host: .menuBar, isMacOnly: false,
            macDefault: HotkeyBinding(key: .character("l"), modifiers: .command),
            iPadDefault: HotkeyBinding(key: .character("l"), modifiers: .command)
        ),
        BuiltInCommandDefinition(
            id: CommandID.toggleSidebar, title: "Toggle Sidebar", subtitle: nil,
            scope: .global, host: .menuBar, isMacOnly: true,
            macDefault: HotkeyBinding(key: .character("b"), modifiers: [.command, .shift]),
            iPadDefault: nil,
            discovery: .init(scope: .window, description: "Show or hide the workspace sidebar", capability: \CommandMenuCapabilities.hasToggleSidebar)
        ),
        BuiltInCommandDefinition(
            id: CommandID.toggleProperties, title: "Toggle Properties", subtitle: nil,
            scope: .global, host: .menuBar, isMacOnly: true,
            macDefault: HotkeyBinding(key: .character("i"), modifiers: [.command, .option]),
            iPadDefault: nil,
            discovery: .init(scope: .path, description: "Show or hide note properties", capability: \CommandMenuCapabilities.hasToggleProperties, unavailableReason: "No active note"),
            requiresNoteContext: true
        ),
        BuiltInCommandDefinition(
            id: CommandID.toggleHiddenPaths, title: "Show Hidden Paths", subtitle: nil,
            scope: .global, host: .menuBar, isMacOnly: false,
            macDefault: HotkeyBinding(key: .character("."), modifiers: [.command, .shift]),
            iPadDefault: HotkeyBinding(key: .character("."), modifiers: [.command, .shift])
        ),
        BuiltInCommandDefinition(
            id: CommandID.goHome, title: "Home", subtitle: nil,
            scope: .global, host: .menuBar, isMacOnly: false,
            macDefault: nil,
            iPadDefault: HotkeyBinding(key: .character("1"), modifiers: .command),
            parameters: [.disposition(capabilities: .allPaneTargets(default: .currentPane))],
            discovery: .init(scope: .window, description: "Navigate to workspace home"),
            outputFields: CommandOutputSchemas.workspaceObject
        ),
        BuiltInCommandDefinition(
            id: CommandID.calendarToday, title: "Jump to Today", subtitle: "Calendar view",
            scope: .global, host: .viewLocal, isMacOnly: false,
            macDefault: HotkeyBinding(key: .character("t"), modifiers: [.command, .control]),
            iPadDefault: HotkeyBinding(key: .character("t"), modifiers: .command)
        ),
        BuiltInCommandDefinition(
            id: CommandID.layoutNew, title: "Layout: New Layout…", subtitle: "Create a live workspace layout",
            scope: .global, host: .dynamicShortcutsMenu, isMacOnly: false,
            macDefault: nil, iPadDefault: nil,
            discovery: .init(scope: .window, description: "Create a live workspace layout", capability: \CommandMenuCapabilities.hasActiveWorkspace, unavailableReason: "No active workspace"),
            outputFields: CommandOutputSchemas.layout,
            requiresInteractiveUI: true
        ),
        BuiltInCommandDefinition(
            id: CommandID.layoutEditCurrent, title: "Layout: Edit Current Layout…", subtitle: "Rename, change icon, or edit workspace roots",
            scope: .global, host: .dynamicShortcutsMenu, isMacOnly: false,
            macDefault: nil, iPadDefault: nil,
            discovery: .init(scope: .window, description: "Edit the current workspace layout", capability: \CommandMenuCapabilities.hasActiveWorkspace, unavailableReason: "No active workspace"),
            outputFields: CommandOutputSchemas.layout,
            requiresInteractiveUI: true
        ),
        BuiltInCommandDefinition(
            id: CommandID.layoutDeleteCurrent, title: "Layout: Delete Current Layout…", subtitle: "Remove the active custom layout",
            scope: .global, host: .dynamicShortcutsMenu, isMacOnly: false,
            macDefault: nil, iPadDefault: nil,
            requiresInteractiveUI: true
        ),
        executable(
            BuiltInExecutableCommands.layoutSwitchDefinition,
            parameters: [
                CommandParameter(
                    id: LayoutSwitchArgs.layout,
                    placeholder: "layout",
                    kind: .entity,
                    semanticType: .layout,
                    isOptional: false
                ),
                .disposition(capabilities: .windowOnly),
            ],
            host: .dynamicShortcutsMenu,
            outputFields: CommandOutputSchemas.layout
        ),

        // Tabs (Mac)
        BuiltInCommandDefinition(
            id: CommandID.newTab, title: "New Tab", subtitle: nil,
            scope: .global, host: .menuBar, isMacOnly: true,
            macDefault: HotkeyBinding(key: .character("t"), modifiers: .command),
            iPadDefault: nil,
            discovery: .init(scope: .window, description: "Open a new workspace tab", capability: \CommandMenuCapabilities.hasNewTab),
            outputFields: CommandOutputSchemas.newTab
        ),
        BuiltInCommandDefinition(
            id: CommandID.reopenClosedTab, title: "Reopen Closed Tab", subtitle: nil,
            scope: .global, host: .menuBar, isMacOnly: true,
            macDefault: HotkeyBinding(key: .character("t"), modifiers: [.command, .shift]),
            iPadDefault: nil,
            discovery: .init(scope: .window, description: "Reopen the most recently closed tab or split pane", capability: \CommandMenuCapabilities.hasReopenClosedTab, unavailableReason: "No recently closed tab"),
            outputFields: CommandOutputSchemas.tab
        ),
        BuiltInCommandDefinition(
            id: CommandID.previousTab, title: "Previous Tab", subtitle: nil,
            scope: .global, host: .menuBar, isMacOnly: true,
            macDefault: HotkeyBinding(key: .character("["), modifiers: [.command, .shift]),
            iPadDefault: nil,
            discovery: .init(scope: .window, description: "Switch to the previous tab", capability: \CommandMenuCapabilities.hasPreviousTab),
            outputFields: CommandOutputSchemas.tab
        ),
        BuiltInCommandDefinition(
            id: CommandID.nextTab, title: "Next Tab", subtitle: nil,
            scope: .global, host: .menuBar, isMacOnly: true,
            macDefault: HotkeyBinding(key: .character("]"), modifiers: [.command, .shift]),
            iPadDefault: nil,
            discovery: .init(scope: .window, description: "Switch to the next tab", capability: \CommandMenuCapabilities.hasNextTab),
            outputFields: CommandOutputSchemas.tab
        ),
    ] + (0..<9).map { index in
        BuiltInCommandDefinition(
            id: CommandID.numberedTabIDs[index],
            title: "Tab \(index + 1)",
            subtitle: nil,
            scope: .global,
            host: .menuBar,
            isMacOnly: true,
            macDefault: HotkeyBinding(key: .character("\(index + 1)"), modifiers: .command),
            iPadDefault: nil,
            discovery: .init(scope: .window, description: "Switch to tab \(index + 1)", capability: \CommandMenuCapabilities.hasSelectTabAtIndex, unavailableReason: "Tabs unavailable"),
            outputFields: CommandOutputSchemas.tab
        )
    } + [
        // Split Panes (Mac)
        BuiltInCommandDefinition(
            id: CommandID.splitVertically, title: "Split Vertically", subtitle: nil,
            scope: .global, host: .menuBar, isMacOnly: true,
            macDefault: HotkeyBinding(key: .character("d"), modifiers: .command),
            iPadDefault: nil,
            discovery: .init(scope: .window, description: "Split the active pane vertically", capability: \CommandMenuCapabilities.hasSplitVertically),
            outputFields: CommandOutputSchemas.pane
        ),
        BuiltInCommandDefinition(
            id: CommandID.splitHorizontally, title: "Split Horizontally", subtitle: nil,
            scope: .global, host: .menuBar, isMacOnly: true,
            macDefault: HotkeyBinding(key: .character("d"), modifiers: [.command, .shift]),
            iPadDefault: nil,
            discovery: .init(scope: .window, description: "Split the active pane horizontally", capability: \CommandMenuCapabilities.hasSplitHorizontally),
            outputFields: CommandOutputSchemas.pane
        ),
        BuiltInCommandDefinition(
            id: CommandID.focusPaneLeft, title: "Focus Pane Left", subtitle: nil,
            scope: .global, host: .menuBar, isMacOnly: true,
            macDefault: HotkeyBinding(key: .leftArrow, modifiers: [.command, .option]),
            iPadDefault: nil,
            discovery: .init(scope: .window, description: "Move focus to the pane on the left", capability: \CommandMenuCapabilities.hasFocusPane),
            outputFields: CommandOutputSchemas.pane
        ),
        BuiltInCommandDefinition(
            id: CommandID.focusPaneRight, title: "Focus Pane Right", subtitle: nil,
            scope: .global, host: .menuBar, isMacOnly: true,
            macDefault: HotkeyBinding(key: .rightArrow, modifiers: [.command, .option]),
            iPadDefault: nil,
            discovery: .init(scope: .window, description: "Move focus to the pane on the right", capability: \CommandMenuCapabilities.hasFocusPane),
            outputFields: CommandOutputSchemas.pane
        ),
        BuiltInCommandDefinition(
            id: CommandID.focusPaneUp, title: "Focus Pane Up", subtitle: nil,
            scope: .global, host: .menuBar, isMacOnly: true,
            macDefault: HotkeyBinding(key: .upArrow, modifiers: [.command, .option]),
            iPadDefault: nil,
            discovery: .init(scope: .window, description: "Move focus to the pane above", capability: \CommandMenuCapabilities.hasFocusPane),
            outputFields: CommandOutputSchemas.pane
        ),
        BuiltInCommandDefinition(
            id: CommandID.focusPaneDown, title: "Focus Pane Down", subtitle: nil,
            scope: .global, host: .menuBar, isMacOnly: true,
            macDefault: HotkeyBinding(key: .downArrow, modifiers: [.command, .option]),
            iPadDefault: nil,
            discovery: .init(scope: .window, description: "Move focus to the pane below", capability: \CommandMenuCapabilities.hasFocusPane),
            outputFields: CommandOutputSchemas.pane
        ),

        // Editor
        BuiltInCommandDefinition(
            id: CommandID.editorToggleBold, title: "Editor: Toggle Bold", subtitle: nil,
            scope: .global, host: .menuBar, isMacOnly: false,
            macDefault: HotkeyBinding(key: .character("b"), modifiers: .command),
            iPadDefault: HotkeyBinding(key: .character("b"), modifiers: .command),
            discovery: .init(scope: .path, description: "Toggle bold formatting in editor", capability: \CommandMenuCapabilities.canFormatProse, unavailableReason: "No editable prose active")
        ),
        BuiltInCommandDefinition(
            id: CommandID.editorToggleBullet, title: "Editor: Toggle Bullet List", subtitle: nil,
            scope: .global, host: .menuBar, isMacOnly: false,
            macDefault: HotkeyBinding(key: .character("8"), modifiers: [.command, .shift]),
            iPadDefault: HotkeyBinding(key: .character("8"), modifiers: [.command, .shift]),
            discovery: .init(scope: .path, description: "Toggle bullet list in editor", capability: \CommandMenuCapabilities.canFormatProse, unavailableReason: "No editable prose active")
        ),
        BuiltInCommandDefinition(
            id: CommandID.editorToggleChecklist, title: "Editor: Toggle Checklist", subtitle: nil,
            scope: .global, host: .menuBar, isMacOnly: false,
            macDefault: HotkeyBinding(key: .character("l"), modifiers: [.command, .shift]),
            iPadDefault: HotkeyBinding(key: .character("l"), modifiers: [.command, .shift]),
            discovery: .init(scope: .path, description: "Toggle checklist in editor", capability: \CommandMenuCapabilities.canFormatProse, unavailableReason: "No editable prose active")
        ),
        BuiltInCommandDefinition(
            id: CommandID.editorHeading1, title: "Editor: Heading 1", subtitle: nil,
            scope: .global, host: .menuBar, isMacOnly: false,
            macDefault: HotkeyBinding(key: .character("1"), modifiers: [.command, .option]),
            iPadDefault: HotkeyBinding(key: .character("1"), modifiers: [.command, .option]),
            discovery: .init(scope: .window, description: "Format the active line as Heading 1", capability: \CommandMenuCapabilities.canEditActiveNote, unavailableReason: "No editable note active")
        ),
        BuiltInCommandDefinition(
            id: CommandID.editorHeading2, title: "Editor: Heading 2", subtitle: nil,
            scope: .global, host: .menuBar, isMacOnly: false,
            macDefault: HotkeyBinding(key: .character("2"), modifiers: [.command, .option]),
            iPadDefault: HotkeyBinding(key: .character("2"), modifiers: [.command, .option]),
            discovery: .init(scope: .window, description: "Format the active line as Heading 2", capability: \CommandMenuCapabilities.canEditActiveNote, unavailableReason: "No editable note active")
        ),
        BuiltInCommandDefinition(
            id: CommandID.editorHeading3, title: "Editor: Heading 3", subtitle: nil,
            scope: .global, host: .menuBar, isMacOnly: false,
            macDefault: HotkeyBinding(key: .character("3"), modifiers: [.command, .option]),
            iPadDefault: HotkeyBinding(key: .character("3"), modifiers: [.command, .option]),
            discovery: .init(scope: .window, description: "Format the active line as Heading 3", capability: \CommandMenuCapabilities.canEditActiveNote, unavailableReason: "No editable note active")
        ),
        BuiltInCommandDefinition(
            id: CommandID.editorBody, title: "Editor: Body", subtitle: nil,
            scope: .global, host: .menuBar, isMacOnly: false,
            macDefault: HotkeyBinding(key: .character("0"), modifiers: [.command, .option]),
            iPadDefault: HotkeyBinding(key: .character("0"), modifiers: [.command, .option]),
            discovery: .init(scope: .window, description: "Format the active line as Body text", capability: \CommandMenuCapabilities.canEditActiveNote, unavailableReason: "No editable note active")
        ),
        BuiltInCommandDefinition(
            id: CommandID.editorCreatePage, title: "Editor: Create Page from Selection", subtitle: nil,
            scope: .global, host: .menuBar, isMacOnly: false,
            macDefault: nil, iPadDefault: nil,
            discovery: .init(scope: .window, description: "Promote the selected text or line into a linked child page", capability: \CommandMenuCapabilities.canEditActiveNote, unavailableReason: "No editable note active"),
            outputFields: CommandOutputSchemas.workspaceObject
        ),
        BuiltInCommandDefinition(
            id: CommandID.editorAttachPhoto, title: "Editor: Attach Photo", subtitle: nil,
            scope: .global, host: .menuBar, isMacOnly: false,
            macDefault: nil, iPadDefault: nil,
            discovery: .init(scope: .window, description: "Insert a photo from your library into the active note", capability: \CommandMenuCapabilities.canEditActiveNote, unavailableReason: "No editable note active"),
            outputFields: CommandOutputSchemas.attachment,
            requiresInteractiveUI: true
        ),
        BuiltInCommandDefinition(
            id: CommandID.editorTakePhoto, title: "Editor: Take Photo", subtitle: nil,
            scope: .global, host: .menuBar, isMacOnly: false,
            macDefault: nil, iPadDefault: nil,
            discovery: .init(scope: .window, description: "Take a photo and attach it to the active note", capability: \CommandMenuCapabilities.canTakePhoto, unavailableReason: "Camera unavailable"),
            outputFields: CommandOutputSchemas.attachment,
            requiresInteractiveUI: true
        ),
        BuiltInCommandDefinition(
            id: CommandID.editorRecordVoiceNote, title: "Editor: Record Voice Note", subtitle: nil,
            scope: .global, host: .menuBar, isMacOnly: false,
            macDefault: nil, iPadDefault: nil,
            discovery: .init(scope: .window, description: "Record and attach a voice note to the active note", capability: \CommandMenuCapabilities.canEditActiveNote, unavailableReason: "No editable note active"),
            outputFields: CommandOutputSchemas.attachment,
            requiresInteractiveUI: true
        ),
        BuiltInCommandDefinition(
            id: CommandID.editorChooseFile, title: "Editor: Choose File", subtitle: nil,
            scope: .global, host: .menuBar, isMacOnly: false,
            macDefault: nil, iPadDefault: nil,
            discovery: .init(scope: .window, description: "Attach a file to the active note", capability: \CommandMenuCapabilities.canEditActiveNote, unavailableReason: "No editable note active"),
            outputFields: CommandOutputSchemas.attachment,
            requiresInteractiveUI: true
        ),
        BuiltInCommandDefinition(
            id: CommandID.editorToggleToolbar, title: "Editor: Toggle Toolbar", subtitle: "Show or hide the Mac editor toolbar",
            scope: .global, host: .menuBar, isMacOnly: true,
            macDefault: nil, iPadDefault: nil
        ),
        executable(
            BuiltInExecutableCommands.newContactDefinition,
            parameters: [
                CommandParameter(
                    id: NewNoteCommandArgs.directory,
                    placeholder: "path",
                    kind: .path,
                    semanticType: .path,
                    isOptional: true
                ),
                CommandParameter(
                    id: NewNoteCommandArgs.title,
                    placeholder: "name",
                    kind: .text,
                    isOptional: true,
                    reuse: .perInvocation,
                    acceptsLauncherText: true
                ),
                .disposition(capabilities: .allPaneTargets(default: .currentPane)),
            ],
            host: .menuBar,
            availability: .init(
                capability: \CommandMenuCapabilities.hasNewContact, explanation: "Contacts unavailable in current workspace"
            ),
            outputFields: CommandOutputSchemas.workspaceObject,
            requiresInteractiveUI: true
        ),
        executable(
            BuiltInExecutableCommands.newViewDefinition,
            parameters: [
                CommandParameter(
                    id: NewNoteCommandArgs.directory,
                    placeholder: "path",
                    kind: .path,
                    semanticType: .path,
                    isOptional: true
                ),
                CommandParameter(
                    id: NewNoteCommandArgs.title,
                    placeholder: "title",
                    kind: .text,
                    isOptional: true,
                    reuse: .perInvocation,
                    acceptsLauncherText: true
                ),
                .disposition(capabilities: .allPaneTargets(default: .currentPane)),
            ],
            host: .menuBar,
            availability: .init(
                capability: \CommandMenuCapabilities.hasNewView, explanation: "Views unavailable in current workspace"
            ),
            outputFields: CommandOutputSchemas.workspaceObject,
            requiresInteractiveUI: true
        ),
    ]

    private static func executable(
        _ definition: BuiltInExecutableCommands.Definition,
        parameters: [CommandParameter],
        host: ShortcutHost,
        binding: HotkeyBinding? = nil,
        availability: BuiltInCommandAvailability = .init(),
        outputFields: [PluginCommandOutputField] = [],
        requiresInteractiveUI: Bool = false,
        requiresNoteContext: Bool = false,
        requiresStandaloneInvocation: Bool = false
    ) -> BuiltInCommandDefinition {
        BuiltInCommandDefinition(
            id: definition.id,
            title: definition.title,
            subtitle: definition.subtitle,
            scope: .global,
            host: host,
            isMacOnly: false,
            macDefault: binding,
            iPadDefault: binding,
            parameters: parameters,
            outputFields: outputFields,
            requiresInteractiveUI: requiresInteractiveUI,
            requiresNoteContext: requiresNoteContext,
            requiresStandaloneInvocation: requiresStandaloneInvocation,
            executable: definition,
            executableAvailability: availability
        )
    }

    static let builtInsByID: [String: BuiltInCommandDefinition] = {
        var map: [String: BuiltInCommandDefinition] = [:]
        for def in builtIns {
            map[def.id] = def
        }
        return map
    }()

    static func definition(for target: CommandTarget) -> BuiltInCommandDefinition? {
        guard case .command(let id) = target else { return nil }
        return builtInsByID[id]
    }

    static func scope(for target: CommandTarget) -> KeymapScope {
        definition(for: target)?.scope ?? .global
    }

    static func host(for target: CommandTarget) -> ShortcutHost {
        definition(for: target)?.host ?? .dynamicShortcutsMenu
    }
}
