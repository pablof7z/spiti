#if targetEnvironment(macCatalyst)
import Foundation
import SpitiCore
import SpitiHost
import SpitiExtensionPoints

public struct MacAppRunCommand: Equatable, Sendable {
    public let id: String
    public let activate: Bool
    public let allowPrompt: Bool
    public let path: String?
    public let workspaceGroupID: UUID?
    public let invocationContext: CommandValue?
    public let arguments: [String: CommandValue]

    public init(
        id: String,
        activate: Bool = true,
        allowPrompt: Bool = false,
        path: String? = nil,
        workspaceGroupID: UUID? = nil,
        invocationContext: CommandValue? = nil,
        arguments: [String: CommandValue] = [:]
    ) {
        self.id = id
        self.activate = activate
        self.allowPrompt = allowPrompt
        self.path = path
        self.workspaceGroupID = workspaceGroupID
        self.invocationContext = invocationContext
        self.arguments = arguments
    }
}

public enum MacAppCommandError: LocalizedError, Equatable, Sendable {
    case unknownCommand(String)
    case invalidParameter(String)

    public var errorDescription: String? {
        switch self {
        case .unknownCommand(let command):
            return "Unknown command: \(command)"
        case .invalidParameter(let message):
            return message
        }
    }
}

public enum MacAppCommand: Decodable, Equatable, Sendable {
    case ping
    case listCommands
    case run(MacAppRunCommand)

    private enum CodingKeys: String, CodingKey {
        case command
        case params
    }

    private struct RawRunParams: Decodable {
        let id: String?
        let activate: Bool?
        let allowPrompt: Bool?
        let path: String?
        let workspaceGroupID: UUID?
        let invocationContext: CommandValue?
        let arguments: [String: CommandValue]?

        private enum CodingKeys: String, CodingKey {
            case id
            case activate
            case allowPrompt = "allow_prompt"
            case path
            case workspaceGroupID = "workspace_address"
            case invocationContext = "invocation_context"
            case arguments
        }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let command = try container.decode(String.self, forKey: .command)
        switch command {
        case "ping":
            self = .ping
        case "list-commands":
            self = .listCommands
        case "run":
            let rawParams = try container.decodeIfPresent(RawRunParams.self, forKey: .params)
            let normalizedID = CommandID.normalize(rawParams?.id ?? "")
            guard !normalizedID.isEmpty else {
                throw MacAppCommandError.invalidParameter("Missing or invalid 'id' parameter.")
            }
            self = .run(MacAppRunCommand(
                id: normalizedID,
                activate: rawParams?.activate ?? true,
                allowPrompt: rawParams?.allowPrompt ?? false,
                path: rawParams?.path,
                workspaceGroupID: rawParams?.workspaceGroupID,
                invocationContext: rawParams?.invocationContext,
                arguments: rawParams?.arguments ?? [:]
            ))
        default:
            throw MacAppCommandError.unknownCommand(command)
        }
    }
}

public struct MacAppCommandResponse: Codable, Equatable, Sendable {
    public let ok: Bool
    public let error: String?
    public let result: CommandValue?
    public let commands: [AppCommandDescriptor]?
    public let unavailable: Bool

    public init(
        ok: Bool,
        error: String?,
        result: CommandValue? = nil,
        commands: [AppCommandDescriptor]? = nil,
        unavailable: Bool = false
    ) {
        self.ok = ok
        self.error = error
        self.result = result
        self.commands = commands
        self.unavailable = unavailable
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.ok = try container.decode(Bool.self, forKey: .ok)
        self.error = try container.decodeIfPresent(String.self, forKey: .error)
        self.result = try container.decodeIfPresent(CommandValue.self, forKey: .result)
        self.commands = try container.decodeIfPresent([AppCommandDescriptor].self, forKey: .commands)
        self.unavailable = try container.decodeIfPresent(Bool.self, forKey: .unavailable) ?? false
    }

    public static let success = MacAppCommandResponse(ok: true, error: nil, result: nil)

    public static func success(result: CommandValue?) -> MacAppCommandResponse {
        MacAppCommandResponse(ok: true, error: nil, result: result)
    }

    public static func success(result: String) -> MacAppCommandResponse {
        MacAppCommandResponse(ok: true, error: nil, result: .string(result))
    }

    public static func success(commands: [AppCommandDescriptor]) -> MacAppCommandResponse {
        MacAppCommandResponse(ok: true, error: nil, result: nil, commands: commands)
    }

    public static func failure(_ message: String) -> MacAppCommandResponse {
        MacAppCommandResponse(ok: false, error: message, result: nil)
    }

    public static func unavailable(_ message: String) -> MacAppCommandResponse {
        MacAppCommandResponse(ok: false, error: message, result: nil, unavailable: true)
    }
}

private final class SwiftMacUiCommandBridge: MacUiCommandBridge, @unchecked Sendable {
    private let handler: @MainActor (MacAppCommand) async -> MacAppCommandResponse

    init(handler: @escaping @MainActor (MacAppCommand) async -> MacAppCommandResponse) {
        self.handler = handler
    }

    func handleCommandJson(requestJson: String) async -> String {
        let response: MacAppCommandResponse
        do {
            let data = Data(requestJson.utf8)
            let command = try JSONDecoder().decode(MacAppCommand.self, from: data)
            if case .ping = command {
                response = .success
            } else {
                response = await handler(command)
            }
        } catch let error as MacAppCommandError {
            response = .failure(error.localizedDescription)
        } catch {
            response = .failure("Invalid command payload: \(error.localizedDescription)")
        }

        guard let encoded = try? JSONEncoder().encode(response),
              let str = String(data: encoded, encoding: .utf8)
        else {
            return #"{"ok":false,"error":"Failed to encode command response"}"#
        }
        return str
    }
}

/// In-process Mac UI command handler bridge attached to `MacControlHostBridge.shared`
/// (serving UI commands over the unified `spiti.sock` control socket).
public final class MacAppCommandServer: @unchecked Sendable {
    public static let shared = MacAppCommandServer()

    private let lock = NSLock()
    private var activeBridge: MacUiCommandBridge?

    public var uiCommandBridge: MacUiCommandBridge? {
        lock.lock()
        defer { lock.unlock() }
        return activeBridge
    }

    public init() {}

    deinit {
        stop()
    }

    public func register(
        handler: @escaping @MainActor (MacAppCommand) async -> MacAppCommandResponse
    ) {
        let bridge = SwiftMacUiCommandBridge(handler: handler)
        lock.lock()
        activeBridge = bridge
        lock.unlock()
    }

    public func stop() {
        lock.lock()
        activeBridge = nil
        lock.unlock()
    }

    @MainActor
    public static func activateApplication() {
        guard let nsAppClass = NSClassFromString("NSApplication") as? NSObject.Type else { return }
        let sharedSel = NSSelectorFromString("sharedApplication")
        guard nsAppClass.responds(to: sharedSel),
              let sharedApp = nsAppClass.perform(sharedSel)?.takeUnretainedValue()
        else {
            return
        }
        let activateSel = NSSelectorFromString("activateIgnoringOtherApps:")
        guard let imp = (sharedApp as AnyObject).method?(for: activateSel) else { return }
        typealias ActivateFn = @convention(c) (AnyObject, Selector, Bool) -> Void
        let fn = unsafeBitCast(imp, to: ActivateFn.self)
        fn(sharedApp, activateSel, true)
    }
}
#endif
