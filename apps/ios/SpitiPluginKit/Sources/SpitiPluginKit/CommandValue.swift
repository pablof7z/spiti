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

    /// Strict string accessor (no silent coercion of numbers or booleans).
    public var stringValue: String? {
        if case .string(let value) = self {
            return value
        }
        return nil
    }

    public var nonEmptyTrimmedString: String? {
        guard let trimmed = stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    public var intValue: Int64? {
        if case .int(let value) = self {
            return value
        }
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
        if case .bool(let value) = self {
            return value
        }
        return nil
    }

    public var objectValue: [String: CommandValue]? {
        if case .object(let map) = self {
            return map
        }
        return nil
    }

    public var arrayValue: [CommandValue]? {
        if case .array(let items) = self {
            return items
        }
        return nil
    }

    /// Non-empty trimmed string values extracted from `.array([.string(...)])` or a single `.string(...)`.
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

    /// True when the value represents a meaningfully bound command argument
    /// (non-null, non-empty string, or non-empty array).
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

    /// Concise human display string for omnibar pills, pins, and settings rows.
    public var displayText: String {
        switch self {
        case .string(let s): return s
        case .int(let i): return String(i)
        case .unsignedInt(let i): return String(i)
        case .double(let d): return String(d)
        case .bool(let b): return b ? "true" : "false"
        case .null: return "null"
        case .array, .object:
            return encodedJSONString() ?? ""
        }
    }

    /// Reads an object field by its exact ID.
    public func field(_ id: String) -> CommandValue? {
        objectValue?[id]
    }

    public static func decodeJSONData(_ data: Data) throws -> CommandValue {
        try JSONDecoder().decode(CommandValue.self, from: data)
    }

    public static func decodeJSONString(_ json: String) throws -> CommandValue {
        guard let data = json.data(using: .utf8) else {
            throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "Invalid UTF-8 JSON string"))
        }
        return try decodeJSONData(data)
    }

    public func encodedJSONData(sortedKeys: Bool = false) throws -> Data {
        let encoder = JSONEncoder()
        if sortedKeys {
            encoder.outputFormatting = [.sortedKeys]
        }
        return try encoder.encode(self)
    }

    public func encodedJSONString(sortedKeys: Bool = false) -> String? {
        guard let data = try? encodedJSONData(sortedKeys: sortedKeys) else { return nil }
        return String(data: data, encoding: .utf8)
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
        case .null:
            try container.encodeNil()
        case .bool(let v):
            try container.encode(v)
        case .int(let v):
            try container.encode(v)
        case .unsignedInt(let v):
            try container.encode(v)
        case .double(let v):
            try container.encode(v)
        case .string(let v):
            try container.encode(v)
        case .array(let v):
            try container.encode(v)
        case .object(let v):
            try container.encode(v)
        }
    }
}

/// Extensible semantic type identifier for command input parameters and output fields.
/// `.string` is untyped and never participates in automatic pipeline field matching.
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
