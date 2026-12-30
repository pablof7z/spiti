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
        if let override = env["SPITI_APP_SOCKET"], !override.isEmpty {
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

    func attachCommandServer(_ commandServer: MacAppCommandServer) {
        server.setUiCommandBridge(bridge: commandServer.uiCommandBridge)
    }

    struct LocalWorkspaceMatch: Sendable {
        let id: String
        let rootPath: String
        let name: String
        let relativePath: String?
        let groupID: UUID?
    }

    static func registerOrResolveLocalWorkspace(
        folderPath: String,
        baseDirOverride: String?
    ) throws -> LocalWorkspaceMatch {
        let matched = try localWorkspaceRegisterOrResolve(
            folderPath: folderPath,
            baseDirOverride: baseDirOverride
        )
        return LocalWorkspaceMatch(
            id: matched.record.id,
            rootPath: matched.record.rootPath,
            name: matched.record.name,
            relativePath: matched.relativePath,
            groupID: matched.record.groupId.flatMap(UUID.init(uuidString:))
        )
    }

    static func updateLocalWorkspaceGroup(
        id: String,
        groupID: UUID,
        name: String,
        baseDirOverride: String?
    ) throws {
        _ = try localWorkspaceUpdateGroup(
            id: id,
            groupId: groupID.uuidString.lowercased(),
            name: name,
            baseDirOverride: baseDirOverride
        )
    }

    static func removeLocalWorkspace(
        id: String,
        baseDirOverride: String?
    ) throws {
        _ = try localWorkspaceRemove(
            id: id,
            baseDirOverride: baseDirOverride
        )
    }

    func stop() {
        lock.lock()
        activeSocketPath = nil
        lock.unlock()
        server.stop()
    }

    // MARK: - Command Discovery (Typed UniFFI JSON Boundary)

    func listCommands() async throws -> [AppCommandDescriptor] {
        struct Response: Decodable, Sendable {
            let commands: [AppCommandDescriptor]
        }
        let response: Response = try await BlockingFFIRunner.call { [server] in
            let json = try server.listCommandsJson()
            return try JSONDecoder().decode(Response.self, from: Data(json.utf8))
        }
        return response.commands
    }
}
#endif
