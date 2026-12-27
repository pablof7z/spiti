import Foundation
import SpitiPluginKit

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
    let parameters: [PluginCommandParameter]
    let outputFields: [PluginCommandOutputField]
    let dispositionSupport: DispositionSupport?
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

    func outputValue(_ field: String, from result: CommandValue) -> CommandValue? {
        result.field(field)
    }

    var inputSchema: [String: CommandValue] {
        var schema: [String: CommandValue] = [:]
        for param in parameters {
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
            // Prefer the most recent guaranteed upstream match, falling back to conditional
            // (`mayBeMissing == true`) outputs so real commands (e.g. mosaico.send -> open-uri) bind.
            let guaranteed = upstreamFields.last(where: {
                $0.field.semanticType == param.semanticType && $0.field.mayBeMissing != true
            })
            let fallback = upstreamFields.last(where: {
                $0.field.semanticType == param.semanticType
            })
            if let match = guaranteed ?? fallback {
                bindings[param.id] = .output(stepIndex: match.stepIndex, field: match.field.id)
            }
        }
        return bindings
    }
}

/// Authoritative catalog of built-in parameterized/executable commands (single source of truth).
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

    struct Definition: Sendable {
        let id: String
        let title: String
        let subtitle: String?
        let systemImage: String
        let parameterSummary: String?
        let parameters: [PluginCommandParameter]
        let dispositionSupport: DispositionSupport?
        var scope: String = "window"
        var executionMode: String = "ui"
        let launcherCategory: LauncherCommandCategory
        let launcherKeywords: [String]
        let launcherFooterVerb: String
        let showsCreationLocation: Bool
        let composesInLauncher: Bool
        let complete: @MainActor @Sendable (String, String, WorkspaceStore?) -> [PluginCommandCompletion]
        let display: @MainActor @Sendable (String, CommandValue, WorkspaceStore?) -> String?
        var formatTitle: (@MainActor @Sendable ([String: CommandValue], WorkspaceStore?) -> String)? = nil
        var launcherTextParameterID: String? = nil
        let dispatch: @MainActor @Sendable (WorkspaceSceneCommandDispatcher, CommandInvocationInput, Bool) async -> CommandDispatchResult
    }

    static let openURIDefinition = Definition(
        id: CommandID.openURI,
        title: "Open",
        subtitle: "Open a path, URI, or current pane",
        systemImage: "arrow.up.forward.app",
        parameterSummary: "Open {\(OpenURIArguments.Parameter.uri.rawValue)}",
        parameters: [
            PluginCommandParameter(
                id: OpenURIArguments.Parameter.uri.rawValue,
                placeholder: "path or URI",
                kind: .text,
                semanticType: .uri,
                isOptional: false
            ),
            PluginCommandParameter(
                id: OpenURIArguments.Parameter.target.rawValue,
                placeholder: "pane target",
                kind: .text,
                semanticType: .pane,
                isOptional: true
            ),
            PluginCommandParameter(
                id: OpenURIArguments.Parameter.width.rawValue,
                placeholder: "width (px or fraction)",
                kind: .text,
                semanticType: .string,
                isOptional: true
            ),
        ],
        dispositionSupport: .navigable(default: .currentPane, supported: Set(OpenURIArguments.supportedDispositions)),
        launcherCategory: .navigation,
        launcherKeywords: ["url", "uri", "link", "open", "path", "browser", "web", "window"],
        launcherFooterVerb: "open",
        showsCreationLocation: false,
        composesInLauncher: true,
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
        parameters: [
            PluginCommandParameter(
                id: NewNoteCommandArgs.template, placeholder: "template", kind: .path, isOptional: true, acceptsFreeformPath: false
            ),
            PluginCommandParameter(id: NewNoteCommandArgs.directory, placeholder: "folder", kind: .path, isOptional: true),
            PluginCommandParameter(
                id: NewNoteCommandArgs.title, placeholder: "title", kind: .text, isOptional: true, reuse: .perInvocation
            ),
        ],
        dispositionSupport: .allPaneTargets(default: .currentPane),
        launcherCategory: .note,
        launcherKeywords: ["create", "draft", "document", "add"],
        launcherFooterVerb: "create",
        showsCreationLocation: true,
        composesInLauncher: false,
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
        launcherTextParameterID: NewNoteCommandArgs.title,
        dispatch: { dispatcher, input, _ in dispatcher.dispatchNewNoteCommand(input) }
    )

    static let newTemplateDefinition = Definition(
        id: CommandID.newTemplate,
        title: "New Template",
        subtitle: "Create a new template note",
        systemImage: NoteDocument.DocumentKind.template.defaultSystemIcon,
        parameterSummary: "New Template in {directory}",
        parameters: [
            PluginCommandParameter(id: NewNoteCommandArgs.directory, placeholder: "folder", kind: .path, isOptional: true),
            PluginCommandParameter(
                id: NewNoteCommandArgs.title, placeholder: "title", kind: .text, isOptional: true, reuse: .perInvocation
            ),
        ],
        dispositionSupport: .allPaneTargets(default: .currentPane),
        launcherCategory: .note,
        launcherKeywords: ["create", "template", "add"],
        launcherFooterVerb: "create",
        showsCreationLocation: true,
        composesInLauncher: false,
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
        launcherTextParameterID: NewNoteCommandArgs.title,
        dispatch: { dispatcher, input, _ in dispatcher.dispatchNewTemplateCommand(input) }
    )

    static let newContactDefinition = Definition(
        id: CommandID.newContact,
        title: "New Contact",
        subtitle: "Create a new contact note",
        systemImage: "person.badge.plus",
        parameterSummary: "New Contact in {directory}",
        parameters: [
            PluginCommandParameter(id: NewNoteCommandArgs.directory, placeholder: "folder", kind: .path, isOptional: true),
            PluginCommandParameter(
                id: NewNoteCommandArgs.title, placeholder: "name", kind: .text, isOptional: true, reuse: .perInvocation
            ),
        ],
        dispositionSupport: .allPaneTargets(default: .currentPane),
        launcherCategory: .note,
        launcherKeywords: ["create", "person", "contact", "add"],
        launcherFooterVerb: "create",
        showsCreationLocation: true,
        composesInLauncher: false,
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
        launcherTextParameterID: NewNoteCommandArgs.title,
        dispatch: { dispatcher, input, _ in await dispatcher.dispatchNewContactCommand(input) }
    )

    static let newViewDefinition = Definition(
        id: CommandID.newView,
        title: "New View",
        subtitle: "Create a new View note",
        systemImage: "doc.text.magnifyingglass",
        parameterSummary: "New View in {directory}",
        parameters: [
            PluginCommandParameter(id: NewNoteCommandArgs.directory, placeholder: "folder", kind: .path, isOptional: true),
            PluginCommandParameter(
                id: NewNoteCommandArgs.title, placeholder: "title", kind: .text, isOptional: true, reuse: .perInvocation
            ),
        ],
        dispositionSupport: .allPaneTargets(default: .currentPane),
        launcherCategory: .views,
        launcherKeywords: ["create", "view", "kanban", "calendar", "todos", "contacts", "add"],
        launcherFooterVerb: "create",
        showsCreationLocation: true,
        composesInLauncher: false,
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
        launcherTextParameterID: NewNoteCommandArgs.title,
        dispatch: { dispatcher, input, _ in await dispatcher.dispatchNewViewCommand(input) }
    )

    static let layoutSwitchDefinition = Definition(
        id: CommandID.layoutSwitch,
        title: "Layout: Switch to",
        subtitle: "Switch workspace layout",
        systemImage: "square.grid.2x2",
        parameterSummary: "Layout: Switch to {layout}",
        parameters: [
            PluginCommandParameter(
                id: LayoutSwitchArgs.layout,
                placeholder: "layout",
                kind: .entity,
                semanticType: .layout,
                isOptional: false
            )
        ],
        dispositionSupport: nil,
        launcherCategory: .navigation,
        launcherKeywords: ["layout", "workspace", "space", "switch"],
        launcherFooterVerb: "switch",
        showsCreationLocation: false,
        composesInLauncher: true,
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

    static var definitions: [Definition] { CommandRegistry.builtIns.compactMap(\.executable) }
    static var all: [ExecutableCommandDescriptor] {
        CommandRegistry.builtIns.compactMap { $0.executable != nil ? $0.executableDescriptor() : nil }
    }

    static func definition(for id: String) -> Definition? {
        CommandRegistry.builtInsByID[CommandID.normalize(id)]?.executable
    }

    static func descriptor(for id: String) -> ExecutableCommandDescriptor? {
        guard let builtIn = CommandRegistry.builtInsByID[CommandID.normalize(id)],
              builtIn.executable != nil else { return nil }
        return builtIn.executableDescriptor()
    }

    private static func displayOpenURIArgument(parameterID: String, value: CommandValue) -> String? {
        guard let raw = value.stringValue else { return nil }
        switch OpenURIArguments.Parameter(rawValue: parameterID) {
        case .target: return PaneCommandTarget(raw)?.name ?? "Pane"
        case .uri, .width, nil: return nil
        }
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
                for: LauncherPathScope(path: canonical, mode: .subtree),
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
