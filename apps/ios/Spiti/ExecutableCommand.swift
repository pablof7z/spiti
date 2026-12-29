import Foundation
import SpitiPluginKit

/// Parameter IDs for `workspace.switch-group`.
enum SwitchGroupCommandArgs {
    static let group = "group"
}

/// Parameter IDs for the 7 path actions.
enum PathActionCommandArgs {
    static let path = "path"
}

/// Single authoritative descriptor for any parameterized or value-returning command
/// (built-in, UI plugin, or daemon headless command).
///
/// Consumed uniformly by Omnibar composition & `|` piping, `MacHooksSettingsView`,
/// and `WorkspaceCommandRouter.listCommandDescriptors()`.
struct ExecutableCommandDescriptor: Identifiable, Equatable, Hashable, Sendable {
    let id: String
    let title: String
    let subtitle: String?
    let systemImage: String
    let parameterSummary: String?
    let parameters: [CommandParameter]
    let outputFields: [PluginCommandOutputField]
    let scope: String
    let executionMode: String
    let source: String
    var supportsPipelineExecution = true
    var requiresInteractiveUI = false
    var requiresMountedEditor = false
    var headlessActionID: String? = nil

    var producesOutput: Bool {
        !outputFields.isEmpty
    }

    var openTargetCapabilities: OpenTargetCapabilities? {
        OpenTargetCapabilities(from: parameters)
    }

    var launcherTextParameterID: String? {
        parameters.launcherTextParameterID
    }

    func outputValue(_ field: String, from result: CommandValue) -> CommandValue? {
        result.field(field)
    }

    var inputSchema: [String: CommandValue] {
        let resolved = ParameterTypeRegistry.shared.resolveSchema(base: parameters)
        var schema: [String: CommandValue] = [:]
        for param in resolved.parameters {
            schema[param.id] = .string(param.semanticType.rawValue)
        }
        return schema
    }

    func appCommandDescriptor(available: Bool, unavailableReason: String? = nil) -> AppCommandDescriptor {
        AppCommandDescriptor(
            id: id,
            title: title,
            description: subtitle ?? title,
            scope: scope,
            executionMode: executionMode,
            inputSchema: inputSchema,
            producesOutput: producesOutput,
            outputFields: outputFields,
            available: available,
            unavailableReason: unavailableReason,
            source: source
        )
    }

    /// True if any parameter accepts a non-`.string` semantic type emitted by `upstreamFields`.
    func matchingAutoBindings(
        from upstreamFields: [PipelineUpstreamField]
    ) -> [String: CommandStepArgument] {
        var bindings: [String: CommandStepArgument] = [:]
        for param in parameters where param.semanticType.isTypedForPipeAutoBinding {
            let acceptedTypes: [CommandSemanticType]
            if id == CommandID.openURI && param.semanticType == .disposition {
                acceptedTypes = [.disposition, .pane, .tab]
            } else {
                acceptedTypes = [param.semanticType]
            }
            let match = acceptedTypes.lazy.compactMap { type -> PipelineUpstreamField? in
                let guaranteed = upstreamFields.last(where: {
                    $0.field.semanticType == type && $0.field.mayBeMissing != true
                })
                return guaranteed ?? upstreamFields.last(where: { $0.field.semanticType == type })
            }.first
            if let match {
                bindings[param.id] = .output(stepIndex: match.stepIndex, field: match.field.id)
            }
        }
        return bindings
    }
}

/// Authoritative behavior definitions for built-in executable commands.
/// Parameters are declared solely in `BuiltInCommandCatalog.swift` and projected here.
enum BuiltInExecutableCommands {
    static var openURI: ExecutableCommandDescriptor {
        CommandRegistry.builtInsByID[CommandID.openURI]!.executableDescriptor()
    }

    static var newNote: ExecutableCommandDescriptor {
        CommandRegistry.builtInsByID[CommandID.newNote]!.executableDescriptor()
    }

    static var newTemplate: ExecutableCommandDescriptor {
        CommandRegistry.builtInsByID[CommandID.newTemplate]!.executableDescriptor()
    }

    static var newContact: ExecutableCommandDescriptor {
        CommandRegistry.builtInsByID[CommandID.newContact]!.executableDescriptor()
    }

    static var newView: ExecutableCommandDescriptor {
        CommandRegistry.builtInsByID[CommandID.newView]!.executableDescriptor()
    }

    static var layoutSwitch: ExecutableCommandDescriptor {
        CommandRegistry.builtInsByID[CommandID.layoutSwitch]!.executableDescriptor()
    }

    static var switchGroup: ExecutableCommandDescriptor {
        CommandRegistry.builtInsByID[CommandID.switchGroup]!.executableDescriptor()
    }

    static var clipboardCopy: ExecutableCommandDescriptor {
        CommandRegistry.builtInsByID[CommandID.clipboardCopy]!.executableDescriptor()
    }

    static var launcherOpen: ExecutableCommandDescriptor {
        CommandRegistry.builtInsByID[CommandID.launcher]!.executableDescriptor()
    }

    struct Definition: Sendable {
        let id: String
        let title: String
        let subtitle: String?
        let systemImage: String
        let parameterSummary: String?
        var scope: String = "window"
        var executionMode: String = "ui"
        let launcherCategory: LauncherCommandCategory
        let launcherKeywords: [String]
        let launcherFooterVerb: String
        let showsCreationLocation: Bool
        let complete: @MainActor @Sendable (String, String, WorkspaceStore?) -> [PluginCommandCompletion]
        let display: @MainActor @Sendable (String, CommandValue, WorkspaceStore?) -> String?
        var formatTitle: (@MainActor @Sendable ([String: CommandValue], WorkspaceStore?) -> String)? = nil
        let dispatch: @MainActor @Sendable (WorkspaceSceneCommandDispatcher, CommandInvocationInput, Bool) async -> CommandDispatchResult
    }

    static let openURIDefinition = Definition(
        id: CommandID.openURI,
        title: "Open",
        subtitle: "Open a path, URI, or current pane",
        systemImage: "arrow.up.forward.app",
        parameterSummary: "Open {\(OpenURIArguments.Parameter.uri.rawValue)}",
        launcherCategory: .navigation,
        launcherKeywords: ["url", "uri", "link", "open", "path", "browser", "web", "window"],
        launcherFooterVerb: "open",
        showsCreationLocation: false,
        complete: { _, _, _ in [] },
        display: { parameter, value, _ in displayOpenURIArgument(parameterID: parameter, value: value) },
        dispatch: { dispatcher, input, canPrompt in
            await dispatcher.dispatchOpenURICommand(input, canPrompt: canPrompt)
        }
    )

    static let newNoteDefinition = Definition(
        id: CommandID.newNote,
        title: "New Note",
        subtitle: "Create a blank note or use a template",
        systemImage: "square.and.pencil",
        parameterSummary: "New {template} in {directory}",
        launcherCategory: .note,
        launcherKeywords: ["create", "draft", "document", "add"],
        launcherFooterVerb: "create",
        showsCreationLocation: true,
        complete: { parameter, query, store in
            NewNoteCommandArgs.completions(parameterID: parameter, query: query, store: store)
        },
        display: { parameter, value, store in
            guard let path = value.stringValue else { return nil }
            return NewNoteCommandArgs.displayTitle(parameterID: parameter, value: path, store: store) ?? path
        },
        formatTitle: { arguments, store in
            NewNoteCommandArgs.formattedTitle(boundArguments: arguments, store: store)
        },
        dispatch: { dispatcher, input, _ in dispatcher.dispatchNewNoteCommand(input) }
    )

    static let newTemplateDefinition = Definition(
        id: CommandID.newTemplate,
        title: "New Template",
        subtitle: "Create a new template note",
        systemImage: NoteDocument.DocumentKind.template.defaultSystemIcon,
        parameterSummary: "New Template in {directory}",
        launcherCategory: .note,
        launcherKeywords: ["create", "template", "add"],
        launcherFooterVerb: "create",
        showsCreationLocation: true,
        complete: { parameter, query, store in
            NewNoteCommandArgs.completions(parameterID: parameter, query: query, store: store)
        },
        display: { parameter, value, store in
            guard let path = value.stringValue else { return nil }
            return NewNoteCommandArgs.displayTitle(parameterID: parameter, value: path, store: store) ?? path
        },
        formatTitle: { arguments, store in
            NewNoteCommandArgs.formattedScopedCreationTitle(base: "New Template", boundArguments: arguments, store: store)
        },
        dispatch: { dispatcher, input, _ in dispatcher.dispatchNewTemplateCommand(input) }
    )

    static let newContactDefinition = Definition(
        id: CommandID.newContact,
        title: "New Contact",
        subtitle: "Create a new contact note",
        systemImage: "person.badge.plus",
        parameterSummary: "New Contact in {directory}",
        launcherCategory: .note,
        launcherKeywords: ["create", "person", "contact", "add"],
        launcherFooterVerb: "create",
        showsCreationLocation: true,
        complete: { parameter, query, store in
            NewNoteCommandArgs.completions(parameterID: parameter, query: query, store: store)
        },
        display: { parameter, value, store in
            guard let path = value.stringValue else { return nil }
            return NewNoteCommandArgs.displayTitle(parameterID: parameter, value: path, store: store) ?? path
        },
        formatTitle: { arguments, store in
            NewNoteCommandArgs.formattedScopedCreationTitle(base: "New Contact", boundArguments: arguments, store: store)
        },
        dispatch: { dispatcher, input, _ in await dispatcher.dispatchNewContactCommand(input) }
    )

    static let newViewDefinition = Definition(
        id: CommandID.newView,
        title: "New View",
        subtitle: "Create a new View note",
        systemImage: "doc.text.magnifyingglass",
        parameterSummary: "New View in {directory}",
        launcherCategory: .views,
        launcherKeywords: ["create", "view", "kanban", "calendar", "todos", "contacts", "add"],
        launcherFooterVerb: "create",
        showsCreationLocation: true,
        complete: { parameter, query, store in
            NewNoteCommandArgs.completions(parameterID: parameter, query: query, store: store)
        },
        display: { parameter, value, store in
            guard let path = value.stringValue else { return nil }
            return NewNoteCommandArgs.displayTitle(parameterID: parameter, value: path, store: store) ?? path
        },
        formatTitle: { arguments, store in
            NewNoteCommandArgs.formattedScopedCreationTitle(base: "New View", boundArguments: arguments, store: store)
        },
        dispatch: { dispatcher, input, _ in await dispatcher.dispatchNewViewCommand(input) }
    )

    static let layoutSwitchDefinition = Definition(
        id: CommandID.layoutSwitch,
        title: "Layout: Switch to",
        subtitle: "Switch workspace layout",
        systemImage: "square.grid.2x2",
        parameterSummary: "Layout: Switch to {layout}",
        launcherCategory: .navigation,
        launcherKeywords: ["layout", "workspace", "space", "switch"],
        launcherFooterVerb: "switch",
        showsCreationLocation: false,
        complete: { parameter, query, store in
            LayoutSwitchArgs.completions(parameterID: parameter, query: query, store: store)
        },
        display: { parameter, value, store in
            guard let raw = value.stringValue else { return nil }
            return LayoutSwitchArgs.displayTitle(parameterID: parameter, value: raw, store: store)
        },
        dispatch: { dispatcher, input, canPrompt in
            await dispatcher.dispatchLayoutSwitchCommand(input, canPrompt: canPrompt)
        }
    )

    static let switchGroupDefinition = Definition(
        id: CommandID.switchGroup,
        title: "Switch Group",
        subtitle: "Switch to another workspace group",
        systemImage: "person.2",
        parameterSummary: "Switch Group: {group}",
        launcherCategory: .navigation,
        launcherKeywords: ["group", "workspace", "switch", "household"],
        launcherFooterVerb: "switch",
        showsCreationLocation: false,
        complete: { parameter, query, _ in
            SwitchGroupCommandArgs.completions(parameterID: parameter, query: query)
        },
        display: { parameter, value, _ in
            guard let raw = value.stringValue else { return nil }
            return SwitchGroupCommandArgs.displayTitle(parameterID: parameter, value: raw)
        },
        formatTitle: { arguments, _ in
            if let groupID = arguments[SwitchGroupCommandArgs.group]?.nonEmptyTrimmedString,
               let label = SwitchGroupCommandArgs.displayTitle(parameterID: SwitchGroupCommandArgs.group, value: groupID) {
                return "Switch Group: \(label)"
            }
            return "Switch Group"
        },
        dispatch: { dispatcher, input, canPrompt in
            await dispatcher.dispatchSwitchGroupCommand(input, canPrompt: canPrompt)
        }
    )

    static let clipboardCopyDefinition = Definition(
        id: CommandID.clipboardCopy,
        title: "Copy",
        subtitle: "Copy text to the clipboard",
        systemImage: "doc.on.clipboard",
        parameterSummary: "Copy {\(ClipboardCopyArgs.text)}",
        launcherCategory: .clipboard,
        launcherKeywords: ["copy", "clipboard", "link"],
        launcherFooterVerb: "copy",
        showsCreationLocation: false,
        complete: { _, _, _ in [] },
        display: { _, value, _ in value.stringValue },
        dispatch: { dispatcher, input, canPrompt in
            await dispatcher.dispatchClipboardCopyCommand(input, canPrompt: canPrompt)
        }
    )

    static let launcherOpenDefinition = Definition(
        id: CommandID.launcher,
        title: "Launcher",
        subtitle: "Open the unified Cmd+P launcher",
        systemImage: "magnifyingglass",
        parameterSummary: nil,
        launcherCategory: .navigation,
        launcherKeywords: ["launcher", "omnibar", "palette", "quick open", "commands"],
        launcherFooterVerb: "open",
        showsCreationLocation: false,
        complete: { parameter, query, store in
            LauncherCommandArgs.completions(parameterID: parameter, query: query, store: store)
        },
        display: { parameter, value, store in
            guard let raw = value.stringValue else { return nil }
            return LauncherCommandArgs.displayTitle(parameterID: parameter, value: raw, store: store)
        },
        formatTitle: { arguments, store in
            LauncherCommandArgs.formattedTitle(boundArguments: arguments, store: store)
        },
        dispatch: { dispatcher, input, _ in
            dispatcher.dispatchLauncherOpenCommand(input)
        }
    )

    // MARK: - 7 Path Actions

    static let togglePinNoteDefinition = makePathActionDefinition(
        id: CommandID.togglePinNote,
        title: "Pin / Unpin Note",
        subtitle: "Toggle sidebar pin for a note",
        systemImage: "pin",
        keywords: ["pin", "unpin", "favorite", "sidebar"],
        footerVerb: "pin"
    )

    static let pageSettingsDefinition = makePathActionDefinition(
        id: CommandID.pageSettings,
        title: "Page Settings",
        subtitle: "Open settings and quick actions for a note",
        systemImage: "slider.horizontal.3",
        keywords: ["page", "settings", "properties", "quick actions", "icon", "appearance", "views", "versions", "history"],
        footerVerb: "open"
    )

    static let copyURIDefinition = makePathActionDefinition(
        id: CommandID.copyURI,
        title: "Copy URI",
        subtitle: "Copy canonical spiti:// link for a note",
        systemImage: "link",
        keywords: ["copy", "uri", "url", "link", "spiti", "path", "relative", "deep link"],
        footerVerb: "copy"
    )

    static let copyFullPathDefinition = makePathActionDefinition(
        id: CommandID.copyFullPath,
        title: "Copy Absolute Path",
        subtitle: "Copy disk path for a note",
        systemImage: "doc.on.clipboard",
        keywords: ["copy", "absolute", "full", "path", "mirror", "disk", "file"],
        footerVerb: "copy"
    )

    static let copyMarkdownDefinition = makePathActionDefinition(
        id: CommandID.copyMarkdown,
        title: "Copy Markdown Content",
        subtitle: "Copy raw Markdown source for a note",
        systemImage: "doc.plaintext",
        keywords: ["copy", "markdown", "md", "content", "source", "text"],
        footerVerb: "copy"
    )

    static let archiveNoteDefinition = makePathActionDefinition(
        id: CommandID.archiveNote,
        title: "Archive / Unarchive Note",
        subtitle: "Toggle archive state for a note",
        systemImage: "archivebox",
        keywords: ["archive", "unarchive", "restore", "hide", "done"],
        footerVerb: "archive"
    )

    static let deleteNoteDefinition = makePathActionDefinition(
        id: CommandID.deleteNote,
        title: "Delete Note",
        subtitle: "Delete a note",
        systemImage: "trash",
        keywords: ["delete", "remove", "trash"],
        footerVerb: "delete"
    )

    private static func makePathActionDefinition(
        id: String,
        title: String,
        subtitle: String,
        systemImage: String,
        keywords: [String],
        footerVerb: String
    ) -> Definition {
        Definition(
            id: id,
            title: title,
            subtitle: subtitle,
            systemImage: systemImage,
            parameterSummary: "\(title): {path}",
            scope: "path",
            executionMode: "ui",
            launcherCategory: .note,
            launcherKeywords: keywords,
            launcherFooterVerb: footerVerb,
            showsCreationLocation: false,
            complete: { parameter, query, store in
                PathActionCommandArgs.completions(parameterID: parameter, query: query, store: store)
            },
            display: { parameter, value, store in
                guard let raw = value.stringValue else { return nil }
                return PathActionCommandArgs.displayTitle(parameterID: parameter, value: raw, store: store)
            },
            dispatch: { dispatcher, input, _ in
                await dispatcher.dispatchPathActionCommand(id: id, input: input)
            }
        )
    }

    static var definitions: [Definition] { CommandRegistry.builtIns.compactMap(\.executable) }
    static var all: [ExecutableCommandDescriptor] {
        CommandRegistry.builtIns.compactMap { $0.executable != nil ? $0.executableDescriptor() : nil }
    }

    static func definition(for id: String) -> Definition? {
        CommandRegistry.builtInsByID[CommandID.normalize(id)]?.executable
    }

    static func descriptor(for id: String) -> ExecutableCommandDescriptor? {
        guard let builtIn = CommandRegistry.builtInsByID[CommandID.normalize(id)],
              builtIn.executable != nil || !builtIn.parameters.isEmpty else { return nil }
        return builtIn.executableDescriptor()
    }

    private static func displayOpenURIArgument(parameterID: String, value: CommandValue) -> String? {
        guard parameterID == CommandParameterID.disposition, let raw = value.stringValue else {
            return nil
        }
        return LiveTargetHandle(raw)?.staleLabel
    }
}

@MainActor
private extension SwitchGroupCommandArgs {
    static func completions(parameterID: String, query: String) -> [PluginCommandCompletion] {
        guard parameterID == SwitchGroupCommandArgs.group else { return [] }
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return GroupRegistry.activeGroups.compactMap { entry in
            let addressString = entry.groupID.map(SpitiWorkspaceAddress.forGroupID)?.hostString
                ?? SpitiWorkspaceAddress.defaultLocal.hostString
            if !q.isEmpty,
               !entry.name.lowercased().contains(q),
               !addressString.lowercased().contains(q) {
                return nil
            }
            return PluginCommandCompletion(
                id: addressString,
                title: entry.name,
                subtitle: entry.isLocalOnly ? "Local" : "Shared group",
                systemImage: entry.isLocalOnly ? "folder" : "person.2",
                section: "Groups"
            )
        }
    }

    static func displayTitle(parameterID: String, value: String) -> String? {
        guard parameterID == SwitchGroupCommandArgs.group else { return nil }
        let groups = GroupRegistry.activeGroups
        if let address = SpitiWorkspaceAddress(wireHost: value) {
            if let entry = groups.first(where: {
                ($0.groupID.map(SpitiWorkspaceAddress.forGroupID) ?? .defaultLocal) == address
            }) {
                return entry.name
            }
        }
        return value
    }
}

@MainActor
private extension PathActionCommandArgs {
    static func completions(
        parameterID: String, query: String, store: WorkspaceStore?
    ) -> [PluginCommandCompletion] {
        guard parameterID == PathActionCommandArgs.path, let store else { return [] }
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return store.index.entries.compactMap { entry in
            let logical = store.pathCatalog.canonicalLogicalPath(forStorage: entry.path)
            let title = entry.title.isEmpty ? (logical.leaf ?? logical.authoredPath) : entry.title
            if !q.isEmpty,
               !title.lowercased().contains(q),
               !logical.rawValue.lowercased().contains(q) {
                return nil
            }
            return PluginCommandCompletion(
                id: logical.authoredPath,
                title: title,
                subtitle: logical.authoredPath,
                systemImage: "doc.text"
            )
        }
    }

    static func displayTitle(parameterID: String, value: String, store: WorkspaceStore?) -> String? {
        guard parameterID == PathActionCommandArgs.path else { return nil }
        let canonical = CanonicalLogicalPath(value)
        if let store,
           let entry = store.index.entries.first(where: { store.pathCatalog.canonicalLogicalPath(forStorage: $0.path) == canonical }),
           !entry.title.isEmpty {
            return entry.title
        }
        return canonical.leaf ?? value
    }
}

@MainActor
private extension NewNoteCommandArgs {
    static func completions(
        parameterID: String, query: String, store: WorkspaceStore?
    ) -> [PluginCommandCompletion] {
        guard let store else { return [] }
        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        switch parameterID {
        case NewNoteCommandArgs.template:
            let templates = TemplateChoice.options(from: store.allTemplates)
            return templates.compactMap { choice in
                if !trimmedQuery.isEmpty,
                   !choice.label.lowercased().contains(trimmedQuery),
                   !choice.logicalPath.rawValue.lowercased().contains(trimmedQuery) {
                    return nil
                }
                return PluginCommandCompletion(
                    id: choice.logicalPath.rawValue,
                    title: choice.label,
                    subtitle: choice.displayPath,
                    systemImage: NoteDocument.DocumentKind.template.defaultSystemIcon
                )
            }
        case NewNoteCommandArgs.directory:
            var dirs: [String] = ["/"]
            var seen: Set<String> = ["/"]
            for entry in store.index.entries {
                let logical = store.pathCatalog.canonicalLogicalPath(forStorage: entry.path)
                for ancestor in logical.ancestors {
                    let key = ancestor.rawValue.lowercased()
                    if seen.insert(key).inserted {
                        dirs.append(ancestor.authoredPath)
                    }
                }
            }
            return dirs.sorted().compactMap { dir in
                if !trimmedQuery.isEmpty, !dir.lowercased().contains(trimmedQuery) {
                    return nil
                }
                return PluginCommandCompletion(
                    id: dir,
                    title: dir == "/" ? "Workspace Root (/)" : dir,
                    subtitle: nil,
                    systemImage: "folder"
                )
            }
        default:
            return []
        }
    }

    static func displayTitle(parameterID: String, value: String, store: WorkspaceStore?) -> String? {
        guard let store else { return nil }
        switch parameterID {
        case NewNoteCommandArgs.template:
            let canonical = CanonicalLogicalPath(value)
            if let match = TemplateChoice.options(from: store.allTemplates).first(where: { $0.logicalPath == canonical }) {
                return match.label
            }
            return canonical.leaf ?? value
        case NewNoteCommandArgs.directory:
            let canonical = CanonicalLogicalPath(value)
            if canonical.isRoot { return "Root" }
            if let scope = LauncherRanker.scope(
                for: canonical,
                entries: store.index.entries,
                pathCatalog: store.pathCatalog
            ), !scope.breadcrumbs.isEmpty {
                return scope.breadcrumbs.map(\.title).joined(separator: " › ")
            }
            return canonical.leaf.map { WorkspacePath.displayName(forDirectory: $0) } ?? value
        default:
            return value
        }
    }

    static func formattedTitle(boundArguments: [String: CommandValue], store: WorkspaceStore?) -> String {
        let templateVal = boundArguments[NewNoteCommandArgs.template]?.nonEmptyTrimmedString
        let dirVal = boundArguments[NewNoteCommandArgs.directory]?.nonEmptyTrimmedString

        let base: String
        if let templateVal, !templateVal.isEmpty {
            let label = displayTitle(parameterID: template, value: templateVal, store: store) ?? templateVal
            base = "New \(label)"
        } else {
            base = "New Note"
        }

        if let dirVal, !dirVal.isEmpty {
            let dirLabel = displayTitle(parameterID: directory, value: dirVal, store: store) ?? dirVal
            return "\(base) in \(dirLabel)"
        }
        return base
    }

    static func formattedScopedCreationTitle(
        base: String,
        boundArguments: [String: CommandValue],
        store: WorkspaceStore?
    ) -> String {
        if let dirVal = boundArguments[directory]?.nonEmptyTrimmedString, !dirVal.isEmpty {
            let dirLabel = displayTitle(parameterID: directory, value: dirVal, store: store) ?? dirVal
            return "\(base) in \(dirLabel)"
        }
        return base
    }
}

@MainActor
private extension LayoutSwitchArgs {
    static func completions(
        parameterID: String, query: String, store: WorkspaceStore?
    ) -> [PluginCommandCompletion] {
        guard parameterID == LayoutSwitchArgs.layout, let store else { return [] }
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return store.layouts.compactMap { layout in
            let rootTitles = layout.rootPaths.map { rootPath in
                WorkspaceSidebarTree.node(forLogicalPath: rootPath, in: store.sidebarTree)?.title
                    ?? WorkspacePath.displayName(forDirectory: CanonicalLogicalPath(rootPath).relativeDirectoryPath)
            }
            let label = SidebarSwitcherLayoutPresentation.displayLabel(for: layout, sidebarTree: store.sidebarTree)
            if !q.isEmpty {
                let haystack = ([label, layout.name, layout.id.rawValue] + rootTitles + layout.rootPaths)
                    .joined(separator: " ")
                    .lowercased()
                guard haystack.contains(q) else { return nil }
            }
            return PluginCommandCompletion(
                id: layout.id.rawValue,
                title: label,
                subtitle: rootTitles.isEmpty ? "Full workspace" : rootTitles.joined(separator: ", "),
                systemImage: "square.grid.2x2",
                section: "Layouts"
            )
        }
    }

    static func displayTitle(parameterID: String, value: String, store: WorkspaceStore?) -> String? {
        guard parameterID == LayoutSwitchArgs.layout else { return nil }
        guard let layoutID = WorkspaceLayoutID(validated: value) else { return value }
        guard let store else { return layoutID.isDefault ? "Default" : value }
        return SidebarSwitcherLayoutPresentation.displayLabel(for: store.layout(id: layoutID), sidebarTree: store.sidebarTree)
    }
}

@MainActor
private extension LauncherCommandArgs {
    static func completions(
        parameterID: String, query: String, store: WorkspaceStore?
    ) -> [PluginCommandCompletion] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch parameterID {
        case LauncherCommandArgs.tab:
            return LauncherTab.allCases.compactMap { tab in
                if !q.isEmpty,
                   !tab.title.lowercased().contains(q),
                   !tab.wireValue.lowercased().contains(q) {
                    return nil
                }
                return PluginCommandCompletion(
                    id: tab.wireValue,
                    title: tab.title,
                    subtitle: nil,
                    systemImage: tab.systemImage
                )
            }
        case LauncherCommandArgs.scope:
            guard let store else { return [] }
            var seen: Set<String> = []
            var paths: [CanonicalLogicalPath] = []
            for entry in store.index.entries where entry.isDiscoveryAdmitted {
                let logical = store.pathCatalog.canonicalLogicalPath(forStorage: entry.path)
                for candidate in logical.ancestors where !candidate.isRoot {
                    if seen.insert(candidate.rawValue).inserted {
                        paths.append(candidate)
                    }
                }
            }
            return paths
                .sorted { $0.authoredPath.localizedCaseInsensitiveCompare($1.authoredPath) == .orderedAscending }
                .compactMap { path in
                    let authored = path.authoredPath
                    if !q.isEmpty, !authored.lowercased().contains(q) { return nil }
                    return PluginCommandCompletion(
                        id: authored,
                        title: authored,
                        subtitle: nil,
                        systemImage: "folder"
                    )
                }
        default:
            return []
        }
    }

    static func displayTitle(parameterID: String, value: String, store: WorkspaceStore?) -> String? {
        switch parameterID {
        case LauncherCommandArgs.tab:
            return LauncherTab(wireValue: value)?.title ?? value
        case LauncherCommandArgs.scope:
            let canonical = CanonicalLogicalPath(value)
            if canonical.isRoot { return "Root" }
            if let store,
               let scope = LauncherRanker.scope(for: canonical, entries: store.index.entries, pathCatalog: store.pathCatalog),
               !scope.breadcrumbs.isEmpty {
                return scope.breadcrumbs.map(\.title).joined(separator: " › ")
            }
            return canonical.authoredPath
        default:
            return value
        }
    }

    static func formattedTitle(boundArguments: [String: CommandValue], store: WorkspaceStore?) -> String {
        var parts: [String] = []
        if let rawTab = boundArguments[LauncherCommandArgs.tab]?.nonEmptyTrimmedString {
            parts.append(LauncherTab(wireValue: rawTab)?.title ?? rawTab)
        }
        if let rawScope = boundArguments[LauncherCommandArgs.scope]?.nonEmptyTrimmedString {
            let scopeLabel = displayTitle(parameterID: LauncherCommandArgs.scope, value: rawScope, store: store) ?? rawScope
            parts.append(scopeLabel)
        }
        if let rawQuery = boundArguments[LauncherCommandArgs.query]?.nonEmptyTrimmedString {
            parts.append("“\(rawQuery)”")
        }
        return parts.isEmpty ? "Launcher" : "Launcher: \(parts.joined(separator: " · "))"
    }
}
