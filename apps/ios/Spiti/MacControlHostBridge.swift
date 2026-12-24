#if targetEnvironment(macCatalyst)
import Foundation
import SpitiHost

/// Hosts the `ControlRequest` Unix-domain socket (`~/.spiti/daemon/spiti.sock`) directly
/// inside `Spiti+.app` on macOS, backed by `SpitiHost.MacControlHostServer` and sharing
/// live in-process `LocalNotes` / `CheckpointStore` instances with the Mac UI.
final class MacControlHostBridge: @unchecked Sendable {
    static let shared = MacControlHostBridge()

    static var defaultSocketPath: String {
        let env = ProcessInfo.processInfo.environment
        if let override = env["SPITI_PEER_SOCKET"], !override.isEmpty {
            return (override as NSString).expandingTildeInPath
        }
        let home = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
        if env["SPITI_DEV_ISOLATION"] == "1" {
            return home.appendingPathComponent(".spiti/dev/spiti.sock").path
        }
        return home.appendingPathComponent(".spiti/daemon/spiti.sock").path
    }

    static var defaultConfigPath: String {
        let env = ProcessInfo.processInfo.environment
        if let override = env["SPITI_DAEMON_CONFIG"], !override.isEmpty {
            return (override as NSString).expandingTildeInPath
        }
        let home = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
        if env["SPITI_DEV_ISOLATION"] == "1" {
            return home.appendingPathComponent(".spiti/dev/config.json").path
        }
        return home.appendingPathComponent(".spiti/daemon/config.json").path
    }

    private let server = MacControlHostServer()
    private let lock = NSLock()
    private var activeSocketPath: String?

    init() {}

    deinit {
        stop()
    }

    @discardableResult
    func start(
        socketPath: String = defaultSocketPath,
        configPath: String? = defaultConfigPath
    ) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if activeSocketPath == socketPath {
            return true
        }
        let started = server.start(socketPath: socketPath, configPath: configPath)
        if started {
            activeSocketPath = socketPath
        }
        return started
    }

    @discardableResult
    func registerGroup(groupID: UUID, statePath: String, markdownDir: String) -> Bool {
        server.registerGroup(
            groupId: groupID.uuidString.lowercased(),
            statePath: statePath,
            markdownDir: markdownDir
        )
    }

    func unregisterGroup(groupID: UUID) {
        server.unregisterGroup(groupId: groupID.uuidString.lowercased())
    }

    func setUiCommandBridge(_ bridge: MacUiCommandBridge?) {
        server.setUiCommandBridge(bridge: bridge)
    }

    func stop() {
        lock.lock()
        activeSocketPath = nil
        lock.unlock()
        server.stop()
    }

    func hooksStatusJSON() throws -> String {
        try server.hooksStatusJson()
    }

    func hooksReloadJSON() throws -> String {
        try server.hooksReloadJson()
    }

    func hookSetEnabledJSON(
        expectedRevision: String,
        hookID: String?,
        enabled: Bool
    ) throws -> String {
        try server.hookSetEnabledJson(
            expectedRevision: expectedRevision,
            hookId: hookID,
            enabled: enabled
        )
    }

    func hookSaveJSON(
        expectedRevision: String,
        originalID: String?,
        hookJSON: String
    ) throws -> String {
        try server.hookSaveJson(
            expectedRevision: expectedRevision,
            originalId: originalID,
            hookJson: hookJSON
        )
    }

    func hookTestMatchJSON(
        hookJSON: String,
        group: String?,
        path: String,
        event: String,
        origin: String?
    ) throws -> String {
        try server.hookTestMatchJson(
            hookJson: hookJSON,
            group: group,
            path: path,
            event: event,
            origin: origin
        )
    }

    func listCommandsJSON() throws -> String {
        try server.listCommandsJson()
    }

    static func decodeCommandList(_ json: String) throws -> [AppCommandDescriptor] {
        struct Response: Decodable { let commands: [AppCommandDescriptor] }
        return try JSONDecoder().decode(Response.self, from: Data(json.utf8)).commands
    }

    static func mergeCommandCatalogs(_ commands: [AppCommandDescriptor]) throws -> [AppCommandDescriptor] {
        let json = String(decoding: try JSONEncoder().encode(commands), as: UTF8.self)
        let merged = try mergeCommandCatalogsJson(commandsJson: json)
        return try JSONDecoder().decode([AppCommandDescriptor].self, from: Data(merged.utf8))
    }
}
#endif
