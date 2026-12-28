#if targetEnvironment(macCatalyst)
import Foundation
import SpitiHost
import SpitiPluginKit
import UIKit

struct MacAppRunCommand: Equatable, Sendable {
    let id: String
    let activate: Bool
    let path: String?
    let workspaceAddress: String?
    let invocationContext: CommandValue?
    let arguments: [String: CommandValue]

    init(
        id: String,
        activate: Bool = true,
        path: String? = nil,
        workspaceAddress: String? = nil,
        invocationContext: CommandValue? = nil,
        arguments: [String: CommandValue] = [:]
    ) {
        self.id = id
        self.activate = activate
        self.path = path
        self.workspaceAddress = workspaceAddress
        self.invocationContext = invocationContext
        self.arguments = arguments
    }
}

enum MacAppCommandError: LocalizedError, Equatable, Sendable {
    case unknownCommand(String)
    case invalidParameter(String)

    var errorDescription: String? {
        switch self {
        case .unknownCommand(let command):
            return "Unknown command: \(command)"
        case .invalidParameter(let message):
            return message
        }
    }
}

enum MacAppCommand: Decodable, Equatable, Sendable {
    case ping
    case listCommands(includeDynamicParameters: Bool)
    case run(MacAppRunCommand)

    private enum CodingKeys: String, CodingKey {
        case command
        case params
    }

    private struct RawListCommandsParams: Decodable {
        let includeDynamicParameters: Bool?

        private enum CodingKeys: String, CodingKey {
            case includeDynamicParameters = "include_dynamic_parameters"
        }
    }

    private struct RawRunParams: Decodable {
        let id: String?
        let activate: Bool?
        let path: String?
        let workspaceAddress: String?
        let invocationContext: CommandValue?
        let arguments: [String: CommandValue]?

        private enum CodingKeys: String, CodingKey {
            case id
            case activate
            case path
            case workspaceAddress = "workspace_address"
            case invocationContext = "invocation_context"
            case arguments
        }
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let command = try container.decode(String.self, forKey: .command)
        switch command {
        case "ping":
            self = .ping
        case "list-commands":
            let params = try container.decodeIfPresent(RawListCommandsParams.self, forKey: .params)
            self = .listCommands(includeDynamicParameters: params?.includeDynamicParameters ?? true)
        case "run":
            let rawParams = try container.decodeIfPresent(RawRunParams.self, forKey: .params)
            let normalizedID = CommandID.normalize(rawParams?.id ?? "")
            guard !normalizedID.isEmpty else {
                throw MacAppCommandError.invalidParameter("Missing or invalid 'id' parameter.")
            }
            let trimmedAddress = rawParams?.workspaceAddress?.trimmingCharacters(in: .whitespacesAndNewlines)
            self = .run(MacAppRunCommand(
                id: normalizedID,
                activate: rawParams?.activate ?? true,
                path: rawParams?.path,
                workspaceAddress: (trimmedAddress?.isEmpty == false) ? trimmedAddress : nil,
                invocationContext: rawParams?.invocationContext,
                arguments: rawParams?.arguments ?? [:]
            ))
        default:
            throw MacAppCommandError.unknownCommand(command)
        }
    }
}

struct MacAppCommandResponse: Codable, Equatable, Sendable {
    let ok: Bool
    let error: String?
    let result: CommandValue?
    let commands: [AppCommandDescriptor]?
    let unavailable: Bool

    init(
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

    static let success = MacAppCommandResponse(ok: true, error: nil, result: nil)

    static func success(result: CommandValue?) -> MacAppCommandResponse {
        MacAppCommandResponse(ok: true, error: nil, result: result)
    }

    static func success(result: String) -> MacAppCommandResponse {
        MacAppCommandResponse(ok: true, error: nil, result: .string(result))
    }

    static func success(commands: [AppCommandDescriptor]) -> MacAppCommandResponse {
        MacAppCommandResponse(ok: true, error: nil, result: nil, commands: commands)
    }

    static func failure(_ message: String) -> MacAppCommandResponse {
        MacAppCommandResponse(ok: false, error: message, result: nil)
    }

    static func unavailable(_ message: String) -> MacAppCommandResponse {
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

/// Local Unix-domain socket command server for the Mac Catalyst app, backed by
/// the shared Rust `spiti-host` (`SpitiHost.MacHostServer`) Tokio Unix socket server.
final class MacAppCommandServer: @unchecked Sendable {
    static let shared = MacAppCommandServer()

    static var defaultSocketPath: String {
        let env = ProcessInfo.processInfo.environment
        if let override = env["SPITI_APP_SOCKET"], !override.isEmpty {
            return (override as NSString).expandingTildeInPath
        }
        let home = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
        if env["SPITI_DEV_ISOLATION"] == "1" {
            return home.appendingPathComponent(".spiti/dev/mac-app.sock").path
        }
        return home.appendingPathComponent(".spiti/mac-app.sock").path
    }

    private let hostServer = MacHostServer()
    private let lock = NSLock()
    private var activeSocketPath: String?
    private var activeBridge: MacUiCommandBridge?

    var uiCommandBridge: MacUiCommandBridge? {
        lock.lock()
        defer { lock.unlock() }
        return activeBridge
    }

    init() {}

    deinit {
        stop()
    }

    @discardableResult
    func start(
        socketPath: String = defaultSocketPath,
        handler: @escaping @MainActor (MacAppCommand) async -> MacAppCommandResponse
    ) -> Bool {
        lock.lock()
        if activeSocketPath == socketPath {
            lock.unlock()
            return true
        }
        lock.unlock()

        let bridge = SwiftMacUiCommandBridge(handler: handler)
        let started = hostServer.start(socketPath: socketPath, bridge: bridge)
        if started {
            lock.lock()
            activeSocketPath = socketPath
            activeBridge = bridge
            lock.unlock()
        }
        return started
    }

    func stop() {
        lock.lock()
        activeSocketPath = nil
        activeBridge = nil
        lock.unlock()
        hostServer.stop()
    }

    @MainActor
    static func activateApplication() {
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
