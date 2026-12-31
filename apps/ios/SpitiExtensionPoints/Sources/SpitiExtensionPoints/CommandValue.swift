import Foundation

/// Lossless JSON value exchanged across Spiti+ commands, pipelines, hooks, and CLI (`serde_json::Value` 1:1).
public enum CommandValue: Hashable, Sendable {
    case string(String)
    case int(Int64)
    case unsignedInt(UInt64)
    case double(Double)
    case bool(Bool)
    case array([CommandValue])
    case object([String: CommandValue])
    case null

    public var stringValue: String? {
        if case .string(let value) = self { return value }
        return nil
    }

    public var nonEmptyTrimmedString: String? {
        guard let trimmed = stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    public var intValue: Int64? {
        if case .int(let value) = self { return value }
        return nil
    }

    public var doubleValue: Double? {
        switch self {
        case .double(let value): return value
        case .int(let value): return Double(value)
        case .unsignedInt(let value): return Double(value)
        default: return nil
        }
    }

    public var boolValue: Bool? {
        if case .bool(let value) = self { return value }
        return nil
    }

    public var objectValue: [String: CommandValue]? {
        if case .object(let map) = self { return map }
        return nil
    }

    public var arrayValue: [CommandValue]? {
        if case .array(let items) = self { return items }
        return nil
    }

    public var stringArrayValues: [String] {
        switch self {
        case .array(let items):
            return items.compactMap(\.nonEmptyTrimmedString)
        case .string:
            return nonEmptyTrimmedString.map { [$0] } ?? []
        default:
            return []
        }
    }

    public var isBoundValue: Bool {
        switch self {
        case .null:
            return false
        case .string(let s):
            return !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .array(let items):
            return !items.isEmpty
        case .int, .unsignedInt, .double, .bool, .object:
            return true
        }
    }

    public var canonicalStorageKey: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(self) else {
            return String(describing: self)
        }
        return String(decoding: data, as: UTF8.self)
    }

    public var displayText: String {
        switch self {
        case .string(let s): return s
        case .int(let i): return String(i)
        case .unsignedInt(let i): return String(i)
        case .double(let d): return String(d)
        case .bool(let b): return b ? "true" : "false"
        case .null: return "null"
        case .array, .object: return canonicalStorageKey
        }
    }

    public func field(_ id: String) -> CommandValue? {
        objectValue?[id]
    }
}

extension CommandValue: Codable {
    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let boolVal = try? container.decode(Bool.self) {
            self = .bool(boolVal)
        } else if let intVal = try? container.decode(Int64.self) {
            self = .int(intVal)
        } else if let unsignedVal = try? container.decode(UInt64.self) {
            self = .unsignedInt(unsignedVal)
        } else if let doubleVal = try? container.decode(Double.self) {
            self = .double(doubleVal)
        } else if let stringVal = try? container.decode(String.self) {
            self = .string(stringVal)
        } else if let arrayVal = try? container.decode([CommandValue].self) {
            self = .array(arrayVal)
        } else if let objectVal = try? container.decode([String: CommandValue].self) {
            self = .object(objectVal)
        } else {
            throw DecodingError.typeMismatch(
                CommandValue.self,
                .init(codingPath: decoder.codingPath, debugDescription: "Unsupported JSON value")
            )
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null: try container.encodeNil()
        case .bool(let v): try container.encode(v)
        case .int(let v): try container.encode(v)
        case .unsignedInt(let v): try container.encode(v)
        case .double(let v): try container.encode(v)
        case .string(let v): try container.encode(v)
        case .array(let v): try container.encode(v)
        case .object(let v): try container.encode(v)
        }
    }
}

public struct CommandSemanticType: RawRepresentable, Codable, Hashable, Sendable {
    public let rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    public static let string = CommandSemanticType(rawValue: "string")
    public static let uri = CommandSemanticType(rawValue: "uri")
    public static let pane = CommandSemanticType(rawValue: "pane")
    public static let path = CommandSemanticType(rawValue: "path")
    public static let tab = CommandSemanticType(rawValue: "tab")
    public static let window = CommandSemanticType(rawValue: "window")
    public static let layout = CommandSemanticType(rawValue: "layout")
    public static let attachment = CommandSemanticType(rawValue: "attachment")
    public static let attachmentList = CommandSemanticType(rawValue: "attachment-list")
    public static let annotation = CommandSemanticType(rawValue: "annotation")
    public static let disposition = CommandSemanticType(rawValue: "disposition")

    public var isTypedForPipeAutoBinding: Bool {
        self != .string
    }
}

public struct CommandParameter: Identifiable, Equatable, Hashable, Codable, Sendable {
    public enum Kind: String, Equatable, Hashable, Codable, Sendable {
        case entity
        case path
        case text
    }

    public enum ImplicitInput: String, Codable, Hashable, Sendable {
        case invocationPath
    }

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
    public let definesDynamicParameters: Bool?
    public let completionDependencyIDs: [String]
    public let acceptsFreeformPath: Bool?
    public let acceptsLauncherText: Bool?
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
    var launcherTextParameterID: String? {
        first(where: { $0.acceptsLauncherText == true })?.id
    }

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

public struct DynamicParameterGroup: Equatable, Hashable, Sendable {
    public let parentParameterID: String
    public let parameters: [CommandParameter]

    public init(parentParameterID: String, parameters: [CommandParameter]) {
        self.parentParameterID = parentParameterID
        self.parameters = parameters
    }
}

public struct CommandOutputField: Identifiable, Equatable, Hashable, Codable, Sendable {
    public let id: String
    public let label: String
    public let semanticType: CommandSemanticType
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

public struct CommandCompletion: Identifiable, Equatable, Hashable, Sendable {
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

public struct CommandInvocation: Equatable, Sendable {
    public let logicalPath: String?
    public let selection: EditorSelection?
    public let invocationContext: CommandValue?
    public let arguments: [String: CommandValue]

    public init(
        logicalPath: String? = nil,
        selection: EditorSelection? = nil,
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

public struct HeadlessCommandDescriptor: Hashable, Sendable {
    public let moduleID: String
    public let actionID: String
    public let canonicalID: String
    public let outputFields: [CommandOutputField]

    public init(
        moduleID: String,
        actionID: String,
        canonicalID: String? = nil,
        outputFields: [CommandOutputField] = []
    ) {
        self.moduleID = moduleID
        self.actionID = actionID
        self.canonicalID = canonicalID ?? "\(moduleID).\(actionID)"
        self.outputFields = outputFields
    }
}

public struct LauncherCommand: Identifiable {
    public let id: String
    public let title: String
    public let subtitle: String?
    public let systemImage: String
    public let parameterSummary: String?
    public let parameters: [CommandParameter]
    public let outputFields: [CommandOutputField]
    public let supportsPipelineExecution: Bool
    public let requiresInteractiveUI: Bool
    public let requiresMountedEditor: Bool
    public let headlessAction: HeadlessCommandDescriptor?
    public let perform: @MainActor (_ invocation: CommandInvocation) async throws -> CommandValue?

    public var producesOutput: Bool { !outputFields.isEmpty }
    public var acceptsPathInput: Bool { parameters.contains(where: { $0.semanticType == .path }) }
    public var openTargetCapabilities: OpenTargetCapabilities? { OpenTargetCapabilities(from: parameters) }

    public init(
        id: String,
        title: String,
        subtitle: String? = nil,
        systemImage: String,
        parameterSummary: String? = nil,
        parameters: [CommandParameter] = [],
        outputFields: [CommandOutputField] = [],
        supportsPipelineExecution: Bool = true,
        requiresInteractiveUI: Bool = false,
        requiresMountedEditor: Bool = false,
        headlessAction: HeadlessCommandDescriptor? = nil,
        perform: @escaping @MainActor (_ invocation: CommandInvocation) async throws -> CommandValue?
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.systemImage = systemImage
        self.parameterSummary = parameterSummary
        self.parameters = parameters
        self.outputFields = outputFields
        self.supportsPipelineExecution = supportsPipelineExecution
        self.requiresInteractiveUI = requiresInteractiveUI
        self.requiresMountedEditor = requiresMountedEditor
        self.headlessAction = headlessAction
        self.perform = perform
    }
}
