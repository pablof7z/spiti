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
    let dispositionSupport: PluginDispositionSupport?
    let scope: String
    let executionMode: String
    let source: String
    var returnsUnstructuredValue = false

    static func unparameterized(
        id: String, title: String, subtitle: String?, scope: String, executionMode: String,
        producesOutput: Bool = false, systemImage: String = "command"
    ) -> ExecutableCommandDescriptor {
        ExecutableCommandDescriptor(
            id: id, title: title, subtitle: subtitle, systemImage: systemImage,
            parameterSummary: nil, parameters: [], outputFields: [], dispositionSupport: nil,
            scope: scope, executionMode: executionMode, source: "mac_app",
            returnsUnstructuredValue: producesOutput
        )
    }

    var producesOutput: Bool {
        returnsUnstructuredValue || !outputFields.isEmpty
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
            if let match = upstreamFields.last(where: { $0.field.semanticType == param.semanticType }) {
                bindings[param.id] = .output(stepIndex: match.stepIndex, field: match.field.id)
            }
        }
        return bindings
    }
}

/// Authoritative catalog of built-in parameterized commands (single source of truth).
enum BuiltInExecutableCommands {
    static let openURI = ExecutableCommandDescriptor(
        id: CommandID.openURI,
        title: "Open URI",
        subtitle: "Open a URI or prepare a named pane target",
        systemImage: "arrow.up.forward.app",
        parameterSummary: "Open {uri} in {disposition}",
        parameters: [
            PluginCommandParameter(
                id: "uri",
                placeholder: "uri",
                kind: .text,
                semanticType: .uri,
                isOptional: true
            ),
            PluginCommandParameter(
                id: "disposition",
                placeholder: "disposition",
                kind: .entity,
                semanticType: .string,
                isOptional: true
            ),
            PluginCommandParameter(
                id: "target",
                placeholder: "pane target",
                kind: .text,
                semanticType: .pane,
                isOptional: true
            ),
            PluginCommandParameter(
                id: "width",
                placeholder: "width (px or fraction)",
                kind: .text,
                semanticType: .string,
                isOptional: true
            ),
        ],
        outputFields: [
            PluginCommandOutputField(id: "pane", label: "Pane Target", semanticType: .pane),
            PluginCommandOutputField(id: "uri", label: "URI", semanticType: .uri),
        ],
        dispositionSupport: .allPaneTargets(default: .currentPane),
        scope: "window",
        executionMode: "ui",
        source: "mac_app"
    )

    static let newNote = ExecutableCommandDescriptor(
        id: CommandID.newNote,
        title: "New Note",
        subtitle: "Create a blank note or use a template",
        systemImage: "square.and.pencil",
        parameterSummary: "New {template} in {directory}",
        parameters: [
            PluginCommandParameter(id: NewNoteCommandArgs.template, placeholder: "template", kind: .path, isOptional: true),
            PluginCommandParameter(id: NewNoteCommandArgs.directory, placeholder: "folder", kind: .path, isOptional: true),
            PluginCommandParameter(id: NewNoteCommandArgs.title, placeholder: "title", kind: .text, isOptional: true),
        ],
        outputFields: [],
        dispositionSupport: .allPaneTargets(default: .currentPane),
        scope: "window",
        executionMode: "ui",
        source: "mac_app"
    )

    static let newContact = ExecutableCommandDescriptor.unparameterized(
        id: CommandID.newContact, title: "New Contact", subtitle: "Open the New Contact form",
        scope: "window", executionMode: "ui", systemImage: "person.badge.plus"
    )

    static let newView = ExecutableCommandDescriptor.unparameterized(
        id: CommandID.newView, title: "New View", subtitle: "Open the New View form",
        scope: "window", executionMode: "ui", systemImage: "doc.text.magnifyingglass"
    )

    struct Definition: Sendable {
        let descriptor: ExecutableCommandDescriptor
        let launcherCategory: LauncherCommandCategory
        let launcherKeywords: [String]
        let launcherFooterVerb: String
        let showsCreationLocation: Bool
        let composesInLauncher: Bool
        let complete: @Sendable (String, String) -> [PluginCommandCompletion]
        let display: @Sendable (String, CommandValue) -> String?
        var launcherTextParameterID: String? = nil
        let dispatch: @MainActor @Sendable (WorkspaceRootView, CommandInvocationInput, Bool) async -> CommandDispatchResult
    }

    static let definitions = [
        Definition(
            descriptor: openURI,
            launcherCategory: .navigation,
            launcherKeywords: ["url", "link", "open"],
            launcherFooterVerb: "open",
            showsCreationLocation: false,
            composesInLauncher: true,
            complete: { parameter, query in completeOpenURIArgument(parameterID: parameter, query: query) },
            display: { parameter, value in displayOpenURIArgument(parameterID: parameter, value: value) },
            dispatch: { workspace, input, canPrompt in
                await workspace.dispatchOpenURICommand(input, canPrompt: canPrompt)
            }
        ),
        Definition(
            descriptor: newNote,
            launcherCategory: .note,
            launcherKeywords: ["create", "draft", "document", "add"],
            launcherFooterVerb: "create",
            showsCreationLocation: true,
            composesInLauncher: false,
            complete: { _, _ in [] },
            display: { _, _ in nil },
            launcherTextParameterID: NewNoteCommandArgs.title,
            dispatch: { workspace, input, _ in workspace.dispatchNewNoteCommand(input) }
        ),
        Definition(
            descriptor: newContact, launcherCategory: .note,
            launcherKeywords: ["create", "person", "contact", "add"], launcherFooterVerb: "create",
            showsCreationLocation: true, composesInLauncher: false,
            complete: { _, _ in [] }, display: { _, _ in nil },
            dispatch: { workspace, input, _ in workspace.dispatchNewContactCommand(input) }
        ),
        Definition(
            descriptor: newView, launcherCategory: .views,
            launcherKeywords: ["create", "view", "kanban", "calendar", "todos", "contacts", "add"], launcherFooterVerb: "create",
            showsCreationLocation: true, composesInLauncher: false,
            complete: { _, _ in [] }, display: { _, _ in nil },
            dispatch: { workspace, input, _ in workspace.dispatchNewViewCommand(input) }
        ),
    ]

    static var all: [ExecutableCommandDescriptor] { definitions.map(\.descriptor) }

    static func definition(for id: String) -> Definition? {
        let normalized = CommandID.normalize(id)
        return definitions.first { $0.descriptor.id == normalized }
    }

    static func descriptor(for id: String) -> ExecutableCommandDescriptor? {
        all.first { $0.id == CommandID.normalize(id) }
    }

    static func completeArgument(commandID: String, parameterID: String, query: String) -> [PluginCommandCompletion] {
        definition(for: commandID)?.complete(parameterID, query) ?? []
    }

    static func displayTitle(commandID: String, parameterID: String, value: CommandValue) -> String? {
        definition(for: commandID)?.display(parameterID, value)
    }

    private static func completeOpenURIArgument(parameterID: String, query: String) -> [PluginCommandCompletion] {
        guard parameterID == "disposition" else { return [] }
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
        guard parameterID == "disposition",
              let raw = value.stringValue else {
            return nil
        }
        return OpenDisposition(wireValue: raw)?.presentation(surface: .launcher, support: .none).actionTitle ?? raw
    }
}
