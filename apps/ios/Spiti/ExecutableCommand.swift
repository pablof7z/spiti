import Foundation
import SpitiPluginKit

/// Single authoritative descriptor for any parameterized or value-returning command
/// (built-in, UI plugin, or daemon headless command).
///
/// Consumed uniformly by Omnibar composition & `|` piping, `CommandPipelineSettingsView`,
/// `MacHooksSettingsView`, and `WorkspaceCommandRouter.listCommandDescriptors()`.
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
    var projectsScalarOutput = false
    var headlessActionID: String? = nil

    static func unparameterized(
        id: String, title: String, subtitle: String?, scope: String, executionMode: String,
        systemImage: String = "command",
        supportsPipelineExecution: Bool = true,
        scalarOutput: PluginCommandOutputField? = nil
    ) -> ExecutableCommandDescriptor {
        ExecutableCommandDescriptor(
            id: id, title: title, subtitle: subtitle, systemImage: systemImage,
            parameterSummary: nil, parameters: [], outputFields: scalarOutput.map { [$0] } ?? [], dispositionSupport: nil,
            scope: scope, executionMode: executionMode, source: "mac_app",
            supportsPipelineExecution: supportsPipelineExecution,
            projectsScalarOutput: scalarOutput != nil
        )
    }

    var producesOutput: Bool {
        !outputFields.isEmpty
    }

    func outputValue(_ field: String, from result: CommandValue) -> CommandValue? {
        if projectsScalarOutput, outputFields.first?.id == field { return result }
        return result.field(field)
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
            // Prefer the most recent upstream step that produces a matching semantic type.
            if let match = upstreamFields.last(where: {
                $0.field.semanticType == param.semanticType && $0.field.mayBeMissing != true
            }) {
                bindings[param.id] = .output(stepIndex: match.stepIndex, field: match.field.id)
            }
        }
        return bindings
    }
}

/// Authoritative catalog of built-in parameterized commands (single source of truth).
enum BuiltInExecutableCommands {
    static let openURI = OpenURIArguments.descriptor

    static let newNote = ExecutableCommandDescriptor(
        id: CommandID.newNote,
        title: "New Note",
        subtitle: "Create a blank note or use a template",
        systemImage: "square.and.pencil",
        parameterSummary: "New {template} in {directory}",
        parameters: [
            PluginCommandParameter(id: NewNoteCommandArgs.template, placeholder: "template", kind: .path, isOptional: true),
            PluginCommandParameter(id: NewNoteCommandArgs.directory, placeholder: "folder", kind: .path, isOptional: true),
            PluginCommandParameter(
                id: NewNoteCommandArgs.title, placeholder: "title", kind: .text, isOptional: true, reuse: .perInvocation
            ),
        ],
        outputFields: [],
        dispositionSupport: .allPaneTargets(default: .currentPane),
        scope: "window",
        executionMode: "ui",
        source: "mac_app"
    )

    static let newContact = ExecutableCommandDescriptor.unparameterized(
        id: CommandID.newContact, title: "New Contact", subtitle: "Open the New Contact form",
        scope: "window", executionMode: "ui", systemImage: "person.badge.plus", supportsPipelineExecution: false
    )

    static let newView = ExecutableCommandDescriptor.unparameterized(
        id: CommandID.newView, title: "New View", subtitle: "Open the New View form",
        scope: "window", executionMode: "ui", systemImage: "doc.text.magnifyingglass", supportsPipelineExecution: false
    )

    struct Definition: Sendable {
        let descriptor: ExecutableCommandDescriptor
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
        descriptor: openURI,
        launcherCategory: .navigation,
        launcherKeywords: ["url", "link", "open"],
        launcherFooterVerb: "open",
        showsCreationLocation: false,
        composesInLauncher: true,
        complete: { parameter, query, _ in completeOpenURIArgument(parameterID: parameter, query: query) },
        display: { parameter, value, _ in displayOpenURIArgument(parameterID: parameter, value: value) },
        dispatch: { dispatcher, input, canPrompt in
            await dispatcher.dispatchOpenURICommand(input, canPrompt: canPrompt)
        }
    )

    static let newNoteDefinition = Definition(
        descriptor: newNote,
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

    static let newContactDefinition = Definition(
        descriptor: newContact, launcherCategory: .note,
        launcherKeywords: ["create", "person", "contact", "add"], launcherFooterVerb: "create",
        showsCreationLocation: true, composesInLauncher: false,
        complete: { _, _, _ in [] }, display: { _, _, _ in nil },
        dispatch: { dispatcher, input, _ in dispatcher.dispatchNewContactCommand(input) }
    )

    static let newViewDefinition = Definition(
        descriptor: newView, launcherCategory: .views,
        launcherKeywords: ["create", "view", "kanban", "calendar", "todos", "contacts", "add"], launcherFooterVerb: "create",
        showsCreationLocation: true, composesInLauncher: false,
        complete: { _, _, _ in [] }, display: { _, _, _ in nil },
        dispatch: { dispatcher, input, _ in dispatcher.dispatchNewViewCommand(input) }
    )

    static var definitions: [Definition] { CommandRegistry.builtIns.compactMap(\.executable) }
    static var all: [ExecutableCommandDescriptor] { definitions.map(\.descriptor) }

    static func definition(for id: String) -> Definition? {
        CommandRegistry.builtInsByID[CommandID.normalize(id)]?.executable
    }

    static func descriptor(for id: String) -> ExecutableCommandDescriptor? {
        definition(for: id)?.descriptor
    }

    private static func completeOpenURIArgument(parameterID: String, query: String) -> [PluginCommandCompletion] {
        guard parameterID == OpenURIArguments.Parameter.disposition.rawValue else { return [] }
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return OpenURIArguments.supportedDispositions
            .compactMap { disposition in
                guard let id = disposition.wireValue else { return nil }
                let presentation = disposition.presentation(surface: .launcher, support: .none)
                guard q.isEmpty || presentation.actionTitle.lowercased().contains(q) || id.contains(q) else { return nil }
                return PluginCommandCompletion(
                    id: id,
                    title: presentation.actionTitle,
                    subtitle: nil,
                    systemImage: presentation.systemImage,
                    section: "Open Disposition"
                )
            }
    }

    private static func displayOpenURIArgument(parameterID: String, value: CommandValue) -> String? {
        guard let raw = value.stringValue else { return nil }
        switch OpenURIArguments.Parameter(rawValue: parameterID) {
        case .target: return PaneCommandTarget(raw)?.name ?? "Pane"
        case .disposition: return OpenDisposition(wireValue: raw)?.presentation(surface: .launcher, support: .none).actionTitle ?? raw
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
            return value == "/" ? "Root" : value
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
}
