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

    static var deleteCommand: ExecutableCommandDescriptor {
        CommandRegistry.builtInsByID[CommandID.deleteCommand]!.executableDescriptor()
    }

    static var editCommand: ExecutableCommandDescriptor {
        CommandRegistry.builtInsByID[CommandID.editCommand]!.executableDescriptor()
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
        var isDestructive: Bool = false
        let complete: @MainActor @Sendable (String, String, WorkspaceStore?) -> [PluginCommandCompletion]
        let display: @MainActor @Sendable (String, CommandValue, WorkspaceStore?) -> String?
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
        complete: { parameter, query, store in
            OpenURIArguments.completions(parameterID: parameter, query: query, store: store)
        },
        display: { parameter, value, store in displayOpenURIArgument(parameterID: parameter, value: value, store: store) },
        dispatch: { dispatcher, input, canPrompt in
            await dispatcher.dispatchOpenURICommand(input, canPrompt: canPrompt)
        }
    )

    static let newNoteDefinition = Definition(
        id: CommandID.newNote,
        title: "New Note",
        subtitle: "Create a blank note or use a template",
        systemImage: "square.and.pencil",
        parameterSummary: "New {template|Note} in {directory}",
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

    static let deleteCommandDefinition = Definition(
        id: CommandID.deleteCommand,
        title: "Delete User Command",
        subtitle: "Delete saved user commands",
        systemImage: "trash",
        parameterSummary: "Delete {\(DeleteCommandArgs.command)}",
        launcherCategory: .settings,
        launcherKeywords: ["delete", "remove", "saved", "command", "pipeline", "user", "trash"],
        launcherFooterVerb: "delete",
        showsCreationLocation: false,
        isDestructive: true,
        complete: { parameter, query, store in
            parameter == DeleteCommandArgs.command ? SavedCommandCompletions.completions(query: query, store: store) : []
        },
        display: { parameter, value, store in
            parameter == DeleteCommandArgs.command ? SavedCommandCompletions.displayTitle(for: value, store: store) : nil
        },
        dispatch: { dispatcher, input, canPrompt in
            await dispatcher.dispatchDeleteCommand(input, canPrompt: canPrompt)
        }
    )

    static let editCommandDefinition = Definition(
        id: CommandID.editCommand,
        title: "Edit User Command",
        subtitle: "Change a saved command’s name or icon",
        systemImage: "pencil",
        parameterSummary: "Edit {\(EditCommandArgs.command)}",
        launcherCategory: .settings,
        launcherKeywords: ["edit", "rename", "icon", "emoji", "symbol", "saved", "command", "pipeline", "user"],
        launcherFooterVerb: "save",
        showsCreationLocation: false,
        complete: { parameter, query, store in
            parameter == EditCommandArgs.command ? SavedCommandCompletions.completions(query: query, store: store) : []
        },
        display: { parameter, value, store in
            switch parameter {
            case EditCommandArgs.command:
                return SavedCommandCompletions.displayTitle(for: value, store: store)
            case EditCommandArgs.name, EditCommandArgs.icon:
                return value.nonEmptyTrimmedString
            default:
                return nil
            }
        },
        dispatch: { dispatcher, input, canPrompt in
            await dispatcher.dispatchEditCommand(input, canPrompt: canPrompt)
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

    @MainActor
    private static func displayOpenURIArgument(
        parameterID: String,
        value: CommandValue,
        store: WorkspaceStore?
    ) -> String? {
        guard let raw = value.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        if parameterID == CommandParameterID.disposition {
            return LiveTargetHandle(raw)?.staleLabel
        }
        if parameterID == OpenURIArguments.Parameter.uri.rawValue {
            if let url = WorkspacePath.webURL(from: raw) {
                let host = WorkspacePath.displayHost(for: url)
                let path = url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                let query = url.query.map { "?\($0)" } ?? ""
                if path.isEmpty && query.isEmpty {
                    return host
                }
                return "\(host)/\(path)\(query)"
            }
            if let canonical = CanonicalLogicalPath(absoluteReference: raw), let store {
                if let storagePath = store.pathCatalog.resolveStoragePath(forLogical: canonical.authoredPath),
                   let entry = store.index.entry(forPath: storagePath),
                   !entry.title.isEmpty {
                    return entry.title
                }
            }
            return raw
        }
        return nil
    }
}

@MainActor
private enum SavedCommandCompletions {
    static func completions(query: String, store: WorkspaceStore?) -> [PluginCommandCompletion] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let definitions: [(id: String, title: String, icon: String?, steps: [CommandPipelineStep])]
        if let store, store.groupID == nil {
            definitions = store.commandCatalog.savedCommands().map { ($0.id, $0.title, $0.icon, $0.steps) }
        } else {
            definitions = CompositeCommandRegistry.shared.all.map {
                ($0.id.uuidString.lowercased(), $0.title, $0.icon, $0.steps)
            }
        }
        return definitions.compactMap { pipeline in
            let subtitle: String
            let defaultSystemImage: String
            if pipeline.steps.count == 1, let step = pipeline.steps.first {
                let formatted = store?.commandCatalog.formattedTitle(
                    canonicalCommandID: step.commandID,
                    boundArguments: step.literalArguments
                ) ?? ""
                subtitle = formatted.isEmpty
                    ? (CommandRegistry.builtInsByID[step.commandID]?.title ?? step.commandID)
                    : formatted
                defaultSystemImage = store?.commandCatalog.command(id: step.commandID)?.systemImage ?? "command"
            } else {
                let joined = pipeline.steps.compactMap { step -> String? in
                    let formatted = store?.commandCatalog.formattedTitle(
                        canonicalCommandID: step.commandID,
                        boundArguments: step.literalArguments
                    ) ?? ""
                    return formatted.isEmpty
                        ? (CommandRegistry.builtInsByID[step.commandID]?.title ?? step.commandID)
                        : formatted
                }.joined(separator: " | ")
                subtitle = joined.isEmpty ? "Saved command (\(pipeline.steps.count) steps)" : joined
                defaultSystemImage = "arrow.triangle.branch"
            }
            if !q.isEmpty,
               !pipeline.title.lowercased().contains(q),
               !subtitle.lowercased().contains(q) {
                return nil
            }
            return PluginCommandCompletion(
                id: pipeline.id,
                title: pipeline.title,
                subtitle: subtitle,
                systemImage: CommandPipeline.normalizedIcon(pipeline.icon) ?? defaultSystemImage,
                section: "Saved Commands"
            )
        }
    }

    static func displayTitle(for value: CommandValue, store: WorkspaceStore?) -> String? {
        let ids = value.stringArrayValues
        guard !ids.isEmpty else { return nil }
        let titles = ids.map { raw in
            if WorkspaceCommandFileBridge.contains(raw) {
                return store?.commandCatalog.savedCommand(id: raw)?.title ?? "Unavailable Saved Command"
            }
            return UUID(uuidString: raw).flatMap { CompositeCommandRegistry.shared.pipeline(id: $0)?.title } ?? raw
        }
        return titles.count <= 2 ? titles.joined(separator: ", ") : "\(titles.count) commands"
    }
}

@MainActor
private extension SwitchGroupCommandArgs {
    static func completions(parameterID: String, query: String) -> [PluginCommandCompletion] {
        guard parameterID == SwitchGroupCommandArgs.group else { return [] }
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return GroupRegistry.activeGroups.compactMap { entry in
            let addressString = (entry.isLocalOnly ? SpitiWorkspaceAddress.defaultLocal : SpitiWorkspaceAddress.forWorkspaceName(entry.name)).hostString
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
                ($0.isLocalOnly ? SpitiWorkspaceAddress.defaultLocal : SpitiWorkspaceAddress.forWorkspaceName($0.name)) == address
            }) {
                return entry.name
            }
        }
        return value
    }
}

@MainActor
enum WorkspacePathCompletionRanker {
    static func rankItems(
        query: String,
        store: WorkspaceStore,
        activeFolder: String? = nil,
        limit: Int = 50
    ) -> [LauncherItem] {
        let entries = store.index.entries.filter(\.isDiscoveryAdmitted)
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let input = LauncherInput(text: trimmed, query: trimmed, mode: .search)
        let ranked = LauncherRanker.rank(
            tab: .paths,
            input: input,
            entries: entries,
            pinnedTargets: store.launcherPins.pinnedTargets(),
            history: store.launcherHistory.allEntries(),
            activeFolder: activeFolder,
            limit: limit,
            includeHidden: store.showHiddenPaths,
            isHiddenFolder: { store.isHidden(in: $0) },
            pathCatalog: store.pathCatalog
        )
        return ranked.filter { $0.notePath != nil || $0.isFolder }
    }

    static func completion(for item: LauncherItem) -> PluginCommandCompletion? {
        guard let logical = item.target?.openLogicalPath else { return nil }
        let subtitle = item.breadcrumbs.isEmpty
            ? nil
            : item.breadcrumbs.map(\.title).joined(separator: " › ")
        return PluginCommandCompletion(
            id: logical.authoredPath,
            title: item.displayTitle,
            subtitle: subtitle,
            systemImage: "doc.text"
        )
    }

    static func resolvedOptions(
        query: String,
        store: WorkspaceStore,
        allowsFreeformPath: Bool = true,
        scopePath: CanonicalLogicalPath? = nil,
        activeFolder: String? = nil,
        limit: Int = 50
    ) -> [ParameterizedCommandCatalog.ResolvedPickerOption] {
        let items = rankItems(query: query, store: store, activeFolder: activeFolder, limit: limit)
        var options: [ParameterizedCommandCatalog.ResolvedPickerOption] = items.compactMap { item in
            guard let completion = completion(for: item) else { return nil }
            return ParameterizedCommandCatalog.ResolvedPickerOption(completion: completion, pathItem: item)
        }
        if allowsFreeformPath {
            let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty,
               let resolved = CanonicalLogicalPath.resolvedPromptPath(scopePath: scopePath, input: trimmed) {
                let target = resolved.authoredPath
                if !options.contains(where: { $0.completion.id.caseInsensitiveCompare(target) == .orderedSame }) {
                    let displayTitle = resolved.isRoot
                        ? "Root"
                        : (resolved.leaf.map { WorkspacePath.displayName(forDirectory: $0) } ?? target)
                    let freeform = PluginCommandCompletion(
                        id: target,
                        title: "Use “\(displayTitle)”",
                        subtitle: target,
                        systemImage: "doc.badge.plus"
                    )
                    options.append(ParameterizedCommandCatalog.ResolvedPickerOption(completion: freeform, pathItem: nil))
                }
            }
        }
        return options
    }

    static func completions(
        query: String,
        store: WorkspaceStore?,
        activeFolder: String? = nil,
        limit: Int = 50
    ) -> [PluginCommandCompletion] {
        guard let store else { return [] }
        return rankItems(query: query, store: store, activeFolder: activeFolder, limit: limit)
            .compactMap(completion(for:))
    }

    static func item(forLogicalPath raw: String, in store: WorkspaceStore) -> LauncherItem? {
        guard let canonical = CanonicalLogicalPath(absoluteReference: raw) else { return nil }
        guard let storagePath = store.pathCatalog.resolveStoragePath(for: canonical),
              let entry = store.index.entry(forPath: storagePath) else {
            return nil
        }
        let entries = store.index.entries.filter(\.isDiscoveryAdmitted)
        let parentDir = WorkspacePath.parentDirectory(of: entry.path)
        let parentScope: CanonicalLogicalPath? = parentDir.isEmpty
            ? nil
            : store.pathCatalog.scope(forStorageDirectory: parentDir)
        let scope = LauncherRanker.scope(
            for: parentScope,
            entries: entries,
            pathCatalog: store.pathCatalog
        )
        return LauncherItem(
            kind: .note(path: entry.path, title: entry.title, icon: entry.icon),
            target: .openPath(canonical),
            breadcrumbs: scope?.breadcrumbs ?? [],
            isHidden: entry.isHidden
        )
    }
}

@MainActor
extension OpenURIArguments {
    static func typedURICompletion(
        for query: String,
        store: WorkspaceStore
    ) -> PluginCommandCompletion? {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if case .workspace = WorkspaceURIAddress(trimmed).destination {
            return PluginCommandCompletion(
                id: trimmed,
                title: trimmed,
                subtitle: String(localized: "Open Spiti+ link"),
                systemImage: "link"
            )
        }
        guard let urlInput = LauncherRanker.classifyURL(trimmed),
              let resolved = WorkspaceNavigator.resolveURL(
                  urlInput.text,
                  inferring: urlInput.browserAddress,
                  pluginHost: store.pluginHost
              ) else {
            return nil
        }
        let urlString = resolved.url.absoluteString
        switch resolved.destination {
        case .browser:
            let host = WorkspacePath.displayHost(for: resolved.url)
            let path = resolved.url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            let querySuffix = resolved.url.query.map { "?\($0)" } ?? ""
            let display = (path.isEmpty && querySuffix.isEmpty) ? host : "\(host)/\(path)\(querySuffix)"
            return PluginCommandCompletion(
                id: urlString,
                title: display,
                subtitle: urlString,
                systemImage: "globe"
            )
        case .plugin(let pane):
            return PluginCommandCompletion(
                id: urlString,
                title: trimmed,
                subtitle: pane.actionTitle,
                systemImage: pane.descriptor.systemImage
            )
        case .system:
            return PluginCommandCompletion(
                id: urlString,
                title: trimmed,
                subtitle: String(localized: "Open with System"),
                systemImage: "arrow.up.right.square"
            )
        }
    }

    static func resolvedOptions(
        query: String,
        store: WorkspaceStore,
        scopePath: CanonicalLogicalPath? = nil,
        activeFolder: String? = nil,
        limit: Int = 50
    ) -> [ParameterizedCommandCatalog.ResolvedPickerOption] {
        let typedURI = typedURICompletion(for: query, store: store)
        var options: [ParameterizedCommandCatalog.ResolvedPickerOption] = []
        if let typedURI {
            options.append(ParameterizedCommandCatalog.ResolvedPickerOption(completion: typedURI, pathItem: nil))
        }
        let pathOptions = WorkspacePathCompletionRanker.resolvedOptions(
            query: query,
            store: store,
            allowsFreeformPath: typedURI == nil,
            scopePath: scopePath,
            activeFolder: activeFolder,
            limit: limit
        )
        options.append(contentsOf: pathOptions)
        return options
    }

    static func completions(
        parameterID: String,
        query: String,
        store: WorkspaceStore?
    ) -> [PluginCommandCompletion] {
        guard parameterID == Parameter.uri.rawValue, let store else { return [] }
        return resolvedOptions(query: query, store: store).map(\.completion)
    }
}

@MainActor
private extension PathActionCommandArgs {
    static func completions(
        parameterID: String, query: String, store: WorkspaceStore?
    ) -> [PluginCommandCompletion] {
        guard parameterID == PathActionCommandArgs.path else { return [] }
        return WorkspacePathCompletionRanker.completions(query: query, store: store)
    }

    static func displayTitle(parameterID: String, value: String, store: WorkspaceStore?) -> String? {
        guard parameterID == PathActionCommandArgs.path else { return nil }
        let canonical = CanonicalLogicalPath(value)
        if let store {
            return leafTitle(for: canonical, in: store)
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
                let item = WorkspacePathCompletionRanker.item(forLogicalPath: choice.logicalPath.authoredPath, in: store)
                let subtitle = item.flatMap {
                    $0.breadcrumbs.isEmpty ? nil : $0.breadcrumbs.map(\.title).joined(separator: " › ")
                }
                return PluginCommandCompletion(
                    id: choice.logicalPath.rawValue,
                    title: choice.label,
                    subtitle: subtitle,
                    systemImage: NoteDocument.DocumentKind.template.defaultSystemIcon
                )
            }
        case NewNoteCommandArgs.directory:
            return WorkspacePathCompletionRanker.completions(query: query, store: store)
        default:
            return []
        }
    }

    static func displayTitle(parameterID: String, value: String, store: WorkspaceStore?) -> String? {
        guard let store else { return nil }
        switch parameterID {
        case NewNoteCommandArgs.template:
            let canonical = CanonicalLogicalPath(value)
            if let storagePath = store.pathCatalog.resolveStoragePath(forLogical: canonical.authoredPath),
               let entry = store.index.entry(forPath: storagePath),
               entry.isTemplate,
               !entry.title.isEmpty {
                return entry.title
            }
            return canonical.leaf ?? value
        case NewNoteCommandArgs.directory:
            let canonical = CanonicalLogicalPath(value)
            if canonical.isRoot { return "Root" }
            return leafTitle(for: canonical, in: store)
        default:
            return value
        }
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
            return WorkspacePathCompletionRanker.completions(query: query, store: store)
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
            if let store {
                return leafTitle(for: canonical, in: store)
            }
            return canonical.leaf.map { WorkspacePath.displayName(forDirectory: $0) } ?? canonical.authoredPath
        case LauncherCommandArgs.query:
            return "“\(value)”"
        default:
            return value
        }
    }
}

@MainActor
private func leafTitle(for canonical: CanonicalLogicalPath, in store: WorkspaceStore) -> String {
    if canonical.isRoot { return "Root" }
    if let storagePath = store.pathCatalog.resolveStoragePath(forLogical: canonical.authoredPath),
       let entry = store.index.entry(forPath: storagePath) {
        let trimmed = entry.title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            return trimmed
        }
    }
    if let leaf = canonical.leaf, !leaf.isEmpty {
        return WorkspacePath.displayName(forDirectory: leaf)
    }
    return canonical.authoredPath
}
