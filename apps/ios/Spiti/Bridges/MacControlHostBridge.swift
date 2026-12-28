#if targetEnvironment(macCatalyst)
import Foundation
import SpitiHost

/// Hosts the `ControlRequest` Unix-domain socket (`~/.spiti/daemon/spiti.sock`) directly
/// inside `Spiti+.app` on macOS, backed by `SpitiHost.MacControlHostServer` and sharing
/// live in-process `LocalNotes` / `CheckpointStore` instances with the Mac UI.
final class MacControlHostBridge: MacHooksService, @unchecked Sendable {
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

    // MARK: - MacHooksService (Typed UniFFI JSON Boundary)

    func status() async throws -> HooksStatusModel {
        do {
            return try await callDecoding { [server] in
                try server.hooksStatusJson()
            }
        } catch MacHooksClientError.hostUnavailable {
            let started = try await BlockingFFIRunner.call { [self] in
                self.start()
            }
            if started {
                return try await callDecoding { [server] in
                    try server.hooksStatusJson()
                }
            }
            throw MacHooksClientError.hostUnavailable("Spiti+ local host is not running.")
        }
    }

    func reloadFromDisk() async throws -> HookApplyOutcomeModel {
        try await callDecoding { [server] in
            try server.hooksReloadJson()
        }
    }

    func setEnabled(
        expectedRevision: String,
        hookID: String?,
        enabled: Bool
    ) async throws -> HookApplyOutcomeModel {
        try await callDecoding { [server] in
            try server.hookSetEnabledJson(
                expectedRevision: expectedRevision,
                hookId: hookID,
                enabled: enabled
            )
        }
    }

    func saveHook(
        expectedRevision: String,
        originalID: String?,
        draft: HookConfigModel
    ) async throws -> HookApplyOutcomeModel {
        try await callDecoding { [server] in
            let hookJSON = try Self.encodeDraftJSON(draft)
            return try server.hookSaveJson(
                expectedRevision: expectedRevision,
                originalId: originalID,
                hookJson: hookJSON
            )
        }
    }

    func testMatch(
        draft: HookConfigModel,
        group: String?,
        path: String,
        event: HookEventKind,
        origin: HookTestOrigin
    ) async throws -> HookTestMatchOutcome {
        let trimmedGroup = group?.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedGroup = (trimmedGroup?.isEmpty == false) ? trimmedGroup : nil
        return try await callDecoding { [server] in
            let hookJSON = try Self.encodeDraftJSON(draft)
            return try server.hookTestMatchJson(
                hookJson: hookJSON,
                group: normalizedGroup,
                path: path,
                event: event.rawValue,
                origin: origin.rawValue
            )
        }
    }

    func listCommands() async throws -> [AppCommandDescriptor] {
        struct Response: Decodable, Sendable {
            let commands: [AppCommandDescriptor]
        }
        let response: Response = try await callDecoding { [server] in
            try server.listCommandsJson()
        }
        return response.commands
    }

    func mergeCommandCatalogs(_ commands: [AppCommandDescriptor]) async throws -> [AppCommandDescriptor] {
        try await BlockingFFIRunner.call {
            do {
                let json = String(decoding: try JSONEncoder().encode(commands), as: UTF8.self)
                let merged = try mergeCommandCatalogsJson(commandsJson: json)
                return try JSONDecoder().decode([AppCommandDescriptor].self, from: Data(merged.utf8))
            } catch let err as MacHooksError {
                throw Self.translate(err)
            }
        }
    }

    private func callDecoding<T: Decodable & Sendable>(
        _ work: @escaping @Sendable () throws -> String
    ) async throws -> T {
        try await BlockingFFIRunner.call {
            do {
                let json = try work()
                return try JSONDecoder().decode(T.self, from: Data(json.utf8))
            } catch let err as MacHooksError {
                throw Self.translate(err)
            }
        }
    }

    private static func encodeDraftJSON(_ draft: HookConfigModel) throws -> String {
        let data = try JSONEncoder().encode(draft)
        guard let str = String(data: data, encoding: .utf8) else {
            throw MacHooksClientError.invalidDraft("Could not encode hook draft.")
        }
        return str
    }

    private static func translate(_ error: MacHooksError) -> MacHooksClientError {
        switch error {
        case .HostNotRunning(let detail):
            return .hostUnavailable(detail)
        case .OperationFailed(let detail):
            return .hostRejected(detail)
        }
    }
}
#endif
