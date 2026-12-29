import Foundation

/// Typed parameter slot declared by a composable command (plugin or built-in).
public struct CommandParameter: Identifiable, Equatable, Hashable, Codable, Sendable {
    public enum Kind: String, Equatable, Hashable, Codable, Sendable {
        /// Discrete choice completed live via `completeLauncherArgument` or `ParameterTypeRegistry`.
        case entity
        /// Workspace logical path input (resolved relative to the active scope).
        case path
        /// Free-text inline omnibar prompt (for example `{ask:...}` questions).
        case text
    }

    public enum ImplicitInput: String, Codable, Hashable, Sendable {
        case invocationPath
    }

    /// Controls automatic capture of values entered for a run when saving it for reuse.
    /// Saved commands may still choose a binding explicitly.
    public enum Reuse: String, Codable, Hashable, Sendable {
        case perInvocation
    }

    public let id: String
    public let placeholder: String
    public let kind: Kind
    public let semanticType: CommandSemanticType
    public let isOptional: Bool
    public let defaultValue: CommandValue?
    public let allowedValues: [CommandValue]?
    public let implicitInput: ImplicitInput?
    public let reuse: Reuse?
    /// Marks an argument the provider reads when declaring additional dynamic parameters.
    public let definesDynamicParameters: Bool?
    /// Explicit parameter IDs whose bound values may influence this parameter's completions.
    public let completionDependencyIDs: [String]
    /// Whether a `.path` parameter accepts freeform non-existent paths (defaults to `true` for `.path`).
    public let acceptsFreeformPath: Bool?
    /// Whether this parameter receives the user's typed launcher query text when invoked from the Omnibar.
    public let acceptsLauncherText: Bool?
    /// Whether this parameter accepts multiple discrete selections encoded as `CommandValue.array([.string(...)])`.
    public let allowsMultiple: Bool?

    public var allowsFreeformPath: Bool {
        acceptsFreeformPath ?? (kind == .path)
    }

    public var supportsMultipleSelection: Bool {
        allowsMultiple == true
    }

    public init(
        id: String,
        placeholder: String,
        kind: Kind,
        semanticType: CommandSemanticType = .string,
        isOptional: Bool = false,
        defaultValue: CommandValue? = nil,
        allowedValues: [CommandValue]? = nil,
        implicitInput: ImplicitInput? = nil,
        reuse: Reuse? = nil,
        definesDynamicParameters: Bool? = nil,
        completionDependencyIDs: [String] = [],
        acceptsFreeformPath: Bool? = nil,
        acceptsLauncherText: Bool? = nil,
        allowsMultiple: Bool? = nil
    ) {
        self.id = id
        self.placeholder = placeholder
        self.kind = kind
        self.semanticType = semanticType
        self.isOptional = isOptional
        self.defaultValue = defaultValue
        self.allowedValues = allowedValues
        self.implicitInput = implicitInput
        self.reuse = reuse
        self.definesDynamicParameters = definesDynamicParameters
        self.completionDependencyIDs = completionDependencyIDs
        self.acceptsFreeformPath = acceptsFreeformPath
        self.acceptsLauncherText = acceptsLauncherText
        self.allowsMultiple = allowsMultiple
    }
}

public extension Array where Element == CommandParameter {
    /// First parameter declared to receive the user's typed launcher query text, if any.
    var launcherTextParameterID: String? {
        first(where: { $0.acceptsLauncherText == true })?.id
    }

    /// Uniformly extracts `Disposition` from invocation arguments when this schema declares a `.disposition` parameter.
    func resolveDisposition(from arguments: [String: CommandValue]) -> Disposition? {
        guard let capabilities = OpenTargetCapabilities(from: self) else {
            return nil
        }
        if let parsed = Disposition(wireValue: arguments[CommandParameterID.disposition]?.stringValue),
           capabilities.supports(parsed.kind) {
            return parsed
        }
        return capabilities.defaultDisposition.defaultDisposition
    }
}

/// Plugin-authored dynamic parameters paired with their authoritative selector parent parameter ID.
public struct DynamicParameterGroup: Equatable, Hashable, Sendable {
    public let parentParameterID: String
    public let parameters: [CommandParameter]

    public init(parentParameterID: String, parameters: [CommandParameter]) {
        self.parentParameterID = parentParameterID
        self.parameters = parameters
    }
}

/// Named output field declared by a value-returning command for pipeline composition.
public struct PluginCommandOutputField: Identifiable, Equatable, Hashable, Codable, Sendable {
    public let id: String
    public let label: String
    public let semanticType: CommandSemanticType

    /// Conditional outputs remain available for explicit bindings.
    public let mayBeMissing: Bool?

    public init(id: String, label: String, semanticType: CommandSemanticType = .string, mayBeMissing: Bool? = nil) {
        self.id = id
        self.label = label
        self.semanticType = semanticType
        self.mayBeMissing = mayBeMissing
    }

    private enum CodingKeys: String, CodingKey {
        case id, label
        case semanticType = "semantic_type"
        case mayBeMissing = "may_be_missing"
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        label = try container.decode(String.self, forKey: .label)
        semanticType = CommandSemanticType(rawValue: try container.decode(String.self, forKey: .semanticType))
        mayBeMissing = try container.decodeIfPresent(Bool.self, forKey: .mayBeMissing)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(label, forKey: .label)
        try container.encode(semanticType.rawValue, forKey: .semanticType)
        try container.encode(mayBeMissing ?? false, forKey: .mayBeMissing)
    }
}

/// One live completion candidate returned for an `.entity` parameter slot in the omnibar.
public struct PluginCommandCompletion: Identifiable, Equatable, Hashable, Sendable {
    public let id: String
    public let title: String
    public let subtitle: String?
    public let systemImage: String?
    public let badge: String?
    public let section: String?

    public init(
        id: String,
        title: String,
        subtitle: String? = nil,
        systemImage: String? = nil,
        badge: String? = nil,
        section: String? = nil
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.systemImage = systemImage
        self.badge = badge
        self.section = section
    }
}

/// Runtime context and typed arguments passed to `PluginLauncherCommand.perform`.
public struct PluginCommandInvocation: Equatable, Sendable {
    public let logicalPath: String?
    public let selection: PluginEditorSelection?
    public let invocationContext: CommandValue?
    public let arguments: [String: CommandValue]

    public init(
        logicalPath: String? = nil,
        selection: PluginEditorSelection? = nil,
        invocationContext: CommandValue? = nil,
        arguments: [String: CommandValue] = [:]
    ) {
        self.logicalPath = logicalPath
        self.selection = selection
        self.invocationContext = invocationContext
        self.arguments = arguments
    }

    public func stringArgument(_ key: String) -> String? {
        arguments[key]?.nonEmptyTrimmedString
    }
}

/// A compiled action resolved by the host for a plugin's command composer.
public struct PluginHeadlessAction: Hashable, Sendable {
    public let pluginID: String
    public let actionID: String
    public let canonicalID: String
    public let outputFields: [PluginCommandOutputField]

    public init(pluginID: String, actionID: String, canonicalID: String, outputFields: [PluginCommandOutputField]) {
        self.pluginID = pluginID
        self.actionID = actionID
        self.canonicalID = canonicalID
        self.outputFields = outputFields
    }
}

/// Command contributed by an enabled plugin to the unified `⌘P` launcher and command router.
public struct PluginLauncherCommand: Identifiable {
    public enum Registration {
        case local(id: String, outputFields: [PluginCommandOutputField])
        case headless(PluginHeadlessAction)
    }

    public let id: String
    public let title: String
    public let subtitle: String?
    public let systemImage: String
    /// Natural-language summary template with `{param_id}` slots (e.g. `"Send {action} to {agent}"`).
    public let parameterSummary: String?
    public let parameters: [CommandParameter]
    public let outputFields: [PluginCommandOutputField]
    public let supportsPipelineExecution: Bool
    public let requiresInteractiveUI: Bool
    public let requiresMountedEditor: Bool
    /// The launcher prepares this same command for the registered daemon action.
    public let headlessAction: PluginHeadlessAction?
    public let perform: @MainActor (_ invocation: PluginCommandInvocation) async throws -> CommandValue?

    public var producesOutput: Bool {
        !outputFields.isEmpty
    }

    public var acceptsPathInput: Bool {
        parameters.contains(where: { $0.semanticType == .path })
    }

    public var openTargetCapabilities: OpenTargetCapabilities? {
        OpenTargetCapabilities(from: parameters)
    }

    public init(
        id: String,
        title: String,
        subtitle: String? = nil,
        systemImage: String,
        parameterSummary: String? = nil,
        parameters: [CommandParameter] = [],
        outputFields: [PluginCommandOutputField] = [],
        supportsPipelineExecution: Bool = true,
        requiresInteractiveUI: Bool = false,
        requiresMountedEditor: Bool = false,
        perform: @escaping @MainActor (_ invocation: PluginCommandInvocation) async throws -> CommandValue?
    ) {
        self.init(
            registration: .local(id: id, outputFields: outputFields), title: title, subtitle: subtitle,
            systemImage: systemImage, parameterSummary: parameterSummary, parameters: parameters,
            supportsPipelineExecution: supportsPipelineExecution,
            requiresInteractiveUI: requiresInteractiveUI, requiresMountedEditor: requiresMountedEditor,
            perform: perform
        )
    }

    public init(
        registration: Registration,
        title: String,
        subtitle: String? = nil,
        systemImage: String,
        parameterSummary: String? = nil,
        parameters: [CommandParameter] = [],
        supportsPipelineExecution: Bool = true,
        requiresInteractiveUI: Bool = false,
        requiresMountedEditor: Bool = false,
        perform: @escaping @MainActor (_ invocation: PluginCommandInvocation) async throws -> CommandValue?
    ) {
        switch registration {
        case .local(let id, let fields):
            self.id = id.trimmingCharacters(in: .whitespacesAndNewlines)
            self.outputFields = fields
            self.headlessAction = nil
        case .headless(let action):
            self.id = action.actionID
            self.outputFields = action.outputFields
            self.headlessAction = action
        }
        self.title = title
        self.subtitle = subtitle
        self.systemImage = systemImage
        self.parameterSummary = parameterSummary
        self.parameters = parameters
        self.supportsPipelineExecution = supportsPipelineExecution
        self.requiresInteractiveUI = requiresInteractiveUI
        self.requiresMountedEditor = requiresMountedEditor
        self.perform = perform
    }
}

/// Opt-in capability for contributing commands to the unified `⌘P` launcher.
@MainActor
public protocol PluginLauncherCommandProviding: SpitiUIPlugin {
    func launcherCommands(context: any PluginHostContext) -> [PluginLauncherCommand]

    /// Async completion provider for `.entity` parameter slots in the omnibar.
    /// Receives only the projected values declared in `parameter.completionDependencyIDs`.
    func completeLauncherArgument(
        commandID: String,
        parameterID: String,
        query: String,
        dependencyValues: [String: CommandValue],
        context: any PluginHostContext
    ) async -> [PluginCommandCompletion]

    /// Dynamic trailing parameter group for one declared `definesDynamicParameters == true` selector.
    func dynamicParameters(
        for commandID: String,
        selectorParameterID: String,
        selectorValue: CommandValue,
        context: any PluginHostContext
    ) async -> DynamicParameterGroup

    /// Synchronous display label resolver for persisted pins, recents, and hotkeys.
    func displayTitle(
        for commandID: String,
        parameterID: String,
        value: CommandValue,
        context: any PluginHostContext
    ) -> String?
}

public extension PluginLauncherCommandProviding {
    func completeLauncherArgument(
        commandID: String,
        parameterID: String,
        query: String,
        dependencyValues: [String: CommandValue],
        context: any PluginHostContext
    ) async -> [PluginCommandCompletion] {
        []
    }

    func dynamicParameters(
        for commandID: String,
        selectorParameterID: String,
        selectorValue: CommandValue,
        context: any PluginHostContext
    ) async -> DynamicParameterGroup {
        DynamicParameterGroup(parentParameterID: selectorParameterID, parameters: [])
    }

    func displayTitle(
        for commandID: String,
        parameterID: String,
        value: CommandValue,
        context: any PluginHostContext
    ) -> String? {
        nil
    }
}
