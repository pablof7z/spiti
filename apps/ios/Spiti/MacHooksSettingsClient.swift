#if targetEnvironment(macCatalyst)
import Darwin
import Foundation
import SwiftUI

enum HookEventKind: String, CaseIterable, Codable, Identifiable, Hashable {
    case noteCreated = "note.created"
    case noteSaved = "note.saved"
    case noteUpdated = "note.updated"
    case noteDeleted = "note.deleted"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .noteCreated: return "Note Created"
        case .noteSaved: return "Note Saved"
        case .noteUpdated: return "Note Updated"
        case .noteDeleted: return "Note Deleted"
        }
    }
}

enum HookConfigSourceKind: String, Codable, Equatable {
    case configJson = "config_json"
    case hooksJson = "hooks_json"

    var displayName: String {
        switch self {
        case .configJson: return "config.json"
        case .hooksJson: return "hooks.json"
        }
    }
}

enum HookTestOrigin: String, CaseIterable, Identifiable, Hashable {
    case humanUI = "human_ui"
    case remote = "remote"
    case cliAgent = "cli_agent"
    case hookLoopback = "hook_loopback"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .humanUI: return "Human UI"
        case .remote: return "Remote Sync"
        case .cliAgent: return "CLI / Agent"
        case .hookLoopback: return "Hook Write-Back"
        }
    }
}

struct HookPluginActionModel: Codable, Equatable, Hashable {
    var pluginId: String
    var actionId: String
    var arguments: [String: String]

    enum CodingKeys: String, CodingKey {
        case pluginId = "plugin_id"
        case actionId = "action_id"
        case arguments
    }

    init(pluginId: String = "", actionId: String = "", arguments: [String: String] = [:]) {
        self.pluginId = pluginId
        self.actionId = actionId
        self.arguments = arguments
    }
}

enum HookExecutionModeKind: String, CaseIterable, Identifiable {
    case shell = "shell"
    case pluginAction = "plugin_action"

    var id: String { rawValue }
    var displayName: String {
        switch self {
        case .shell: return "Shell Command"
        case .pluginAction: return "Plugin Action"
        }
    }
}

struct HookConfigModel: Codable, Equatable, Identifiable {
    var id: String
    var enabled: Bool
    var group: String?
    var events: [HookEventKind]
    var paths: [String]
    var frontmatter: [String: String]
    var whereClauseJSON: String?
    var viewPath: String?
    var viewAs: String?
    var timeZone: String?
    var asMember: String?
    var ignoreLocal: Bool
    var ignoreAgentEdits: Bool
    var debounceSecs: UInt64
    var timeoutSecs: UInt64
    var command: [String]
    var pluginAction: HookPluginActionModel?
    var includeBody: Bool
    var includeDiff: Bool

    var executionMode: HookExecutionModeKind {
        pluginAction != nil ? .pluginAction : .shell
    }

    enum CodingKeys: String, CodingKey {
        case id
        case enabled
        case group
        case events
        case paths
        case frontmatter
        case whereClause = "where"
        case viewPath = "view_path"
        case viewAs = "view_as"
        case timeZone = "time_zone"
        case asMember = "as_member"
        case ignoreLocal = "ignore_local"
        case ignoreAgentEdits = "ignore_agent_edits"
        case debounceSecs = "debounce_secs"
        case timeoutSecs = "timeout_secs"
        case command
        case pluginAction = "plugin_action"
        case includeBody = "include_body"
        case includeDiff = "include_diff"
    }

    init(
        id: String,
        enabled: Bool = true,
        group: String? = nil,
        events: [HookEventKind] = [.noteSaved],
        paths: [String] = [],
        frontmatter: [String: String] = [:],
        whereClauseJSON: String? = nil,
        viewPath: String? = nil,
        viewAs: String? = nil,
        timeZone: String? = nil,
        asMember: String? = nil,
        ignoreLocal: Bool = true,
        ignoreAgentEdits: Bool = true,
        debounceSecs: UInt64 = 5,
        timeoutSecs: UInt64 = 30,
        command: [String] = [""],
        pluginAction: HookPluginActionModel? = nil,
        includeBody: Bool = false,
        includeDiff: Bool = false
    ) {
        self.id = id
        self.enabled = enabled
        self.group = group
        self.events = events
        self.paths = paths
        self.frontmatter = frontmatter
        self.whereClauseJSON = whereClauseJSON
        self.viewPath = viewPath
        self.viewAs = viewAs
        self.timeZone = timeZone
        self.asMember = asMember
        self.ignoreLocal = ignoreLocal
        self.ignoreAgentEdits = ignoreAgentEdits
        self.debounceSecs = debounceSecs
        self.timeoutSecs = timeoutSecs
        self.command = command
        self.pluginAction = pluginAction
        self.includeBody = includeBody
        self.includeDiff = includeDiff
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        group = try c.decodeIfPresent(String.self, forKey: .group)
        events = try c.decodeIfPresent([HookEventKind].self, forKey: .events) ?? [.noteUpdated]
        paths = try c.decodeIfPresent([String].self, forKey: .paths) ?? []
        frontmatter = try c.decodeIfPresent([String: String].self, forKey: .frontmatter) ?? [:]
        if let rawWhere = try c.decodeIfPresent(SettingsJSONValue.self, forKey: .whereClause),
           let data = try? JSONEncoder().encode(rawWhere),
           let str = String(data: data, encoding: .utf8) {
            whereClauseJSON = str
        } else {
            whereClauseJSON = nil
        }
        viewPath = try c.decodeIfPresent(String.self, forKey: .viewPath)
        viewAs = try c.decodeIfPresent(String.self, forKey: .viewAs)
        timeZone = try c.decodeIfPresent(String.self, forKey: .timeZone)
        asMember = try c.decodeIfPresent(String.self, forKey: .asMember)
        ignoreLocal = try c.decodeIfPresent(Bool.self, forKey: .ignoreLocal) ?? true
        ignoreAgentEdits = try c.decodeIfPresent(Bool.self, forKey: .ignoreAgentEdits) ?? true
        debounceSecs = try c.decodeIfPresent(UInt64.self, forKey: .debounceSecs) ?? 5
        timeoutSecs = try c.decodeIfPresent(UInt64.self, forKey: .timeoutSecs) ?? 30
        command = try c.decodeIfPresent([String].self, forKey: .command) ?? []
        pluginAction = try c.decodeIfPresent(HookPluginActionModel.self, forKey: .pluginAction)
        includeBody = try c.decodeIfPresent(Bool.self, forKey: .includeBody) ?? false
        includeDiff = try c.decodeIfPresent(Bool.self, forKey: .includeDiff) ?? false
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(enabled, forKey: .enabled)
        if let group = group?.trimmingCharacters(in: .whitespacesAndNewlines), !group.isEmpty {
            try c.encode(group, forKey: .group)
        }
        try c.encode(events, forKey: .events)
        if !paths.isEmpty {
            try c.encode(paths, forKey: .paths)
        }
        if !frontmatter.isEmpty {
            try c.encode(frontmatter, forKey: .frontmatter)
        }
        if let rawWhere = whereClauseJSON?.trimmingCharacters(in: .whitespacesAndNewlines),
           !rawWhere.isEmpty {
            guard let data = rawWhere.data(using: .utf8),
                  let parsed = try? JSONDecoder().decode(SettingsJSONValue.self, from: data) else {
                throw MacHooksClientError.invalidDraft("Where condition must be valid JSON.")
            }
            try c.encode(parsed, forKey: .whereClause)
        }
        if let viewPath = viewPath?.trimmingCharacters(in: .whitespacesAndNewlines), !viewPath.isEmpty {
            try c.encode(viewPath, forKey: .viewPath)
        }
        if let viewAs = viewAs?.trimmingCharacters(in: .whitespacesAndNewlines), !viewAs.isEmpty {
            try c.encode(viewAs, forKey: .viewAs)
        }
        if let timeZone = timeZone?.trimmingCharacters(in: .whitespacesAndNewlines), !timeZone.isEmpty {
            try c.encode(timeZone, forKey: .timeZone)
        }
        if let asMember = asMember?.trimmingCharacters(in: .whitespacesAndNewlines), !asMember.isEmpty {
            try c.encode(asMember, forKey: .asMember)
        }
        try c.encode(ignoreLocal, forKey: .ignoreLocal)
        try c.encode(ignoreAgentEdits, forKey: .ignoreAgentEdits)
        try c.encode(debounceSecs, forKey: .debounceSecs)
        try c.encode(timeoutSecs, forKey: .timeoutSecs)
        if let pluginAction {
            try c.encode(pluginAction, forKey: .pluginAction)
        } else {
            try c.encode(command, forKey: .command)
        }
        try c.encode(includeBody, forKey: .includeBody)
        try c.encode(includeDiff, forKey: .includeDiff)
    }
}

struct HookLogRecord: Codable, Equatable, Identifiable {
    let timestampMs: Int64
    let hookId: String
    let event: HookEventKind
    let group: String
    let path: String
    let status: String
    let exitCode: Int?
    let durationMs: UInt64
    let error: String?

    var id: String { "\(hookId)-\(timestampMs)-\(path)" }

    enum CodingKeys: String, CodingKey {
        case timestampMs = "timestamp_ms"
        case hookId = "hook_id"
        case event
        case group
        case path
        case status
        case exitCode = "exit_code"
        case durationMs = "duration_ms"
        case error
    }
}

struct ManagedHookRecord: Decodable, Equatable, Identifiable {
    let config: HookConfigModel
    let source: HookConfigSourceKind
    let effectiveEnabled: Bool
    let lastRun: HookLogRecord?
    let lastError: DaemonHookError?

    var id: String { config.id }

    enum CodingKeys: String, CodingKey {
        case config
        case source
        case effectiveEnabled = "effective_enabled"
        case lastRun = "last_run"
        case lastError = "last_error"
    }
}

struct HooksStatusModel: Decodable, Equatable {
    let hostKind: String
    let socketPath: String?
    let configPath: String
    let companionHooksPath: String
    let hooksLogPath: String
    let activeRevision: String
    let savedRevision: String
    let diskRevision: String
    let diskChanged: Bool
    let hooksEnabled: Bool
    let hooks: [ManagedHookRecord]
    let recentLogs: [HookLogRecord]

    enum CodingKeys: String, CodingKey {
        case hostKind = "host_kind"
        case socketPath = "socket_path"
        case configPath = "config_path"
        case companionHooksPath = "companion_hooks_path"
        case hooksLogPath = "hooks_log_path"
        case activeRevision = "active_revision"
        case savedRevision = "saved_revision"
        case diskRevision = "disk_revision"
        case diskChanged = "disk_changed"
        case hooksEnabled = "hooks_enabled"
        case hooks
        case recentLogs = "recent_logs"
    }

    var hostDisplayName: String {
        switch hostKind {
        case "embedded_mac_app": return "Spiti+ Mac App (Embedded Host)"
        case "standalone_daemon": return "Spiti Daemon"
        default: return hostKind
        }
    }

    var shortActiveRevision: String { String(activeRevision.prefix(8)) }
    var shortSavedRevision: String { String(savedRevision.prefix(8)) }
}

struct HookApplyOutcomeModel: Decodable, Equatable {
    let saved: Bool
    let activated: Bool
    let conflict: Bool
    let error: String?
    let status: HooksStatusModel
}

struct HookTestMatchOutcome: Codable, Equatable {
    let matched: Bool
    let reason: String
}

enum MacHooksClientError: LocalizedError, Equatable {
    case hostUnavailable(String)
    case unauthorized(String)
    case invalidDraft(String)
    case hostRejected(String)

    var errorDescription: String? {
        switch self {
        case .hostUnavailable(let msg): return msg
        case .unauthorized(let msg): return msg
        case .invalidDraft(let msg): return msg
        case .hostRejected(let msg): return msg
        }
    }
}

protocol MacHooksHostTransport: Sendable {
    func sendRequest(_ requestJSON: Data) async throws -> Data
}

struct UnixSocketMacHooksTransport: MacHooksHostTransport {
    let socketPath: String

    init(socketPath: String = MacControlHostBridge.defaultSocketPath) {
        self.socketPath = socketPath
    }

    func sendRequest(_ requestJSON: Data) async throws -> Data {
        let path = socketPath
        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    let response = try Self.sendSync(socketPath: path, payload: requestJSON)
                    continuation.resume(returning: response)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private static func sendSync(socketPath: String, payload: Data) throws -> Data {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw MacHooksClientError.hostUnavailable("Could not create Unix socket (errno \(errno)).")
        }
        defer { close(fd) }

        var timeout = timeval(tv_sec: 10, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let pathBytes = Array(socketPath.utf8)
        let maxLen = MemoryLayout.size(ofValue: addr.sun_path) - 1
        guard pathBytes.count <= maxLen else {
            throw MacHooksClientError.hostUnavailable("Control socket path is too long.")
        }
        withUnsafeMutableBytes(of: &addr.sun_path) { rawBuf in
            rawBuf.initializeMemory(as: UInt8.self, repeating: 0)
            for (i, byte) in pathBytes.enumerated() {
                rawBuf[i] = byte
            }
        }

        let connectRes = withUnsafePointer(to: &addr) { ptr -> Int32 in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { saPtr in
                connect(fd, saPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard connectRes == 0 else {
            throw MacHooksClientError.hostUnavailable(
                "Hook host is unavailable at \(socketPath). Confirm Spiti+ is running its local host."
            )
        }

        var line = payload
        line.append(0x0A)
        try line.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var written = 0
            while written < raw.count {
                let n = Darwin.write(fd, base.advanced(by: written), raw.count - written)
                if n <= 0 {
                    throw MacHooksClientError.hostUnavailable("Failed writing request to hook host.")
                }
                written += n
            }
        }
        Darwin.shutdown(fd, SHUT_WR)

        var response = Data()
        var chunk = [UInt8](repeating: 0, count: 4096)
        while true {
            let n = Darwin.read(fd, &chunk, chunk.count)
            if n > 0 {
                response.append(contentsOf: chunk[0..<n])
                if response.contains(0x0A) { break }
            } else if n == 0 {
                break
            } else {
                throw MacHooksClientError.hostUnavailable("Lost connection waiting for hook host reply.")
            }
        }
        guard !response.isEmpty else {
            throw MacHooksClientError.hostUnavailable("Hook host closed connection without replying.")
        }
        return response
    }
}

private struct HostRPCEnvelope: Decodable {
    let ok: Bool
    let error: String?
    let message: String?
}

@MainActor
final class MacHooksSettingsViewModel: ObservableObject {
    @Published private(set) var status: HooksStatusModel?
    @Published private(set) var isLoading = false
    @Published private(set) var isApplying = false
    @Published private(set) var errorMessage: String?
    @Published private(set) var conflictDetected = false
    @Published private(set) var statusBanner: String?
    @Published private(set) var lastTestResult: HookTestMatchOutcome?
    @Published private(set) var isTestingMatch = false

    private let transport: MacHooksHostTransport

    init(transport: MacHooksHostTransport = UnixSocketMacHooksTransport()) {
        self.transport = transport
    }

    func refresh() async {
        isLoading = true
        defer { isLoading = false }
        do {
            let data = try await send(["op": "hooks_status"])
            let decoded = try JSONDecoder().decode(HooksStatusModel.self, from: data)
            status = decoded
            errorMessage = nil
            conflictDetected = decoded.diskChanged
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func reloadFromDisk() async {
        isApplying = true
        defer { isApplying = false }
        do {
            let data = try await send(["op": "hooks_reload"])
            let outcome = try JSONDecoder().decode(HookApplyOutcomeModel.self, from: data)
            status = outcome.status
            conflictDetected = outcome.conflict
            if let err = outcome.error {
                errorMessage = err
                statusBanner = nil
            } else {
                errorMessage = nil
                statusBanner = "Reloaded hooks (revision \(outcome.status.shortActiveRevision))."
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func setGlobalEnabled(_ enabled: Bool) async {
        guard let rev = status?.activeRevision else { return }
        await setEnabled(expectedRevision: rev, hookID: nil, enabled: enabled)
    }

    func setRuleEnabled(hookID: String, enabled: Bool) async {
        guard let rev = status?.activeRevision else { return }
        await setEnabled(expectedRevision: rev, hookID: hookID, enabled: enabled)
    }

    private func setEnabled(expectedRevision: String, hookID: String?, enabled: Bool) async {
        isApplying = true
        defer { isApplying = false }
        var body: [String: Any] = [
            "op": "hook_set_enabled",
            "expected_revision": expectedRevision,
            "enabled": enabled,
        ]
        if let hookID {
            body["hook_id"] = hookID
        }
        do {
            let data = try await send(body)
            let outcome = try JSONDecoder().decode(HookApplyOutcomeModel.self, from: data)
            status = outcome.status
            conflictDetected = outcome.conflict
            if let err = outcome.error {
                errorMessage = err
                statusBanner = nil
            } else {
                errorMessage = nil
                if let hookID {
                    statusBanner = enabled
                        ? (outcome.status.hooksEnabled ? "Resumed \(hookID)." : "Enabled \(hookID) (still paused globally).")
                        : "Paused \(hookID)."
                } else {
                    statusBanner = enabled ? "Resumed all hooks." : "Paused all hooks globally."
                }
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    @discardableResult
    func saveHook(originalID: String?, draft: HookConfigModel) async -> Bool {
        guard let rev = status?.activeRevision else {
            errorMessage = "Hook host is not loaded. Refresh before applying changes."
            return false
        }
        isApplying = true
        defer { isApplying = false }

        do {
            let hookData = try JSONEncoder().encode(draft)
            guard let hookObj = try JSONSerialization.jsonObject(with: hookData) as? [String: Any] else {
                throw MacHooksClientError.invalidDraft("Could not encode hook draft.")
            }
            var req: [String: Any] = [
                "op": "hook_save",
                "expected_revision": rev,
                "hook": hookObj,
            ]
            if let originalID {
                req["original_id"] = originalID
            }
            let data = try await send(req)
            let outcome = try JSONDecoder().decode(HookApplyOutcomeModel.self, from: data)
            status = outcome.status
            conflictDetected = outcome.conflict
            if let err = outcome.error {
                errorMessage = err
                statusBanner = nil
                return false
            }
            errorMessage = nil
            statusBanner = "Applied \(draft.id) (revision \(outcome.status.shortActiveRevision))."
            return outcome.activated
        } catch {
            errorMessage = error.localizedDescription
            statusBanner = nil
            return false
        }
    }

    func testMatch(
        draft: HookConfigModel,
        group: String?,
        path: String,
        event: HookEventKind,
        origin: HookTestOrigin
    ) async {
        isTestingMatch = true
        defer { isTestingMatch = false }
        lastTestResult = nil
        do {
            let hookData = try JSONEncoder().encode(draft)
            guard let hookObj = try JSONSerialization.jsonObject(with: hookData) as? [String: Any] else {
                throw MacHooksClientError.invalidDraft("Could not encode hook draft.")
            }
            var req: [String: Any] = [
                "op": "hook_test_match",
                "hook": hookObj,
                "path": path,
                "event": event.rawValue,
                "origin": origin.rawValue,
            ]
            if let group = group?.trimmingCharacters(in: .whitespacesAndNewlines), !group.isEmpty {
                req["group"] = group
            }
            let data = try await send(req)
            let outcome = try JSONDecoder().decode(HookTestMatchOutcome.self, from: data)
            lastTestResult = outcome
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func send(_ dict: [String: Any]) async throws -> Data {
        let reqData = try JSONSerialization.data(withJSONObject: dict)
        let raw = try await transport.sendRequest(reqData)
        let envelope = try JSONDecoder().decode(HostRPCEnvelope.self, from: raw)
        if !envelope.ok {
            let message = envelope.message ?? envelope.error ?? "Hook host rejected request."
            if envelope.error == "unauthorized" {
                throw MacHooksClientError.unauthorized(message)
            }
            throw MacHooksClientError.hostRejected(message)
        }
        return raw
    }
}
#endif
