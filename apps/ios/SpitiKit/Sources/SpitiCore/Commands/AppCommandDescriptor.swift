import Foundation
import SpitiExtensionPoints

/// Wire-compatible command descriptor shared by Mac app `list-commands` IPC and daemon discovery.
public struct AppCommandDescriptor: Codable, Equatable, Sendable {
    public let id: String
    public let title: String
    public let description: String
    public let scope: String
    public let executionMode: String
    public let inputSchema: [String: CommandValue]
    public let producesOutput: Bool
    public let outputFields: [CommandOutputField]
    public let available: Bool
    public let unavailableReason: String?
    public let source: String

    private enum CodingKeys: String, CodingKey {
        case id
        case title
        case description
        case scope
        case executionMode = "execution_mode"
        case inputSchema = "input_schema"
        case producesOutput = "produces_output"
        case outputFields = "output_fields"
        case available
        case unavailableReason = "unavailable_reason"
        case source
    }

    public init(
        id: String,
        title: String,
        description: String,
        scope: String,
        executionMode: String,
        inputSchema: [String: CommandValue] = [:],
        producesOutput: Bool = false,
        outputFields: [CommandOutputField] = [],
        available: Bool = true,
        unavailableReason: String? = nil,
        source: String = "mac_app"
    ) {
        self.id = id
        self.title = title
        self.description = description
        self.scope = scope
        self.executionMode = executionMode
        self.inputSchema = inputSchema
        self.producesOutput = producesOutput
        self.outputFields = outputFields
        self.available = available
        self.unavailableReason = unavailableReason
        self.source = source
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
        description = try c.decodeIfPresent(String.self, forKey: .description) ?? ""
        scope = try c.decodeIfPresent(String.self, forKey: .scope) ?? "path"
        executionMode = try c.decodeIfPresent(String.self, forKey: .executionMode) ?? "headless"
        inputSchema = try c.decodeIfPresent([String: CommandValue].self, forKey: .inputSchema) ?? [:]
        producesOutput = try c.decodeIfPresent(Bool.self, forKey: .producesOutput) ?? false
        outputFields = try c.decodeIfPresent([CommandOutputField].self, forKey: .outputFields) ?? []
        available = try c.decodeIfPresent(Bool.self, forKey: .available) ?? true
        unavailableReason = try c.decodeIfPresent(String.self, forKey: .unavailableReason)
        source = try c.decodeIfPresent(String.self, forKey: .source) ?? "daemon"
    }
}
