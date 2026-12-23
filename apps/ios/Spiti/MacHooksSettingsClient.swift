#if targetEnvironment(macCatalyst)
import Foundation
import SpitiHost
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

enum HookContextFieldKind: String, CaseIterable, Codable, Identifiable, Hashable {
    case path
    case event
    case group
    case author
    case frontmatter
    case diff
    case body

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .path: return "Note Path"
        case .event: return "Event Kind"
        case .group: return "Space"
        case .author: return "Author"
        case .frontmatter: return "Frontmatter"
        case .diff: return "Diff (Updates Only)"
        case .body: return "Full Body"
        }
    }
}

struct HookAppCommandModel: Codable, Equatable, Hashable {
    var commandId: String
    var arguments: [String: String]
    var context: [HookContextFieldKind]
    var activate: Bool

    enum CodingKeys: String, CodingKey {
        case commandId = "command_id"
        case arguments
        case context
        case activate
    }

    init(
        commandId: String = "",
        arguments: [String: String] = [:],
        context: [HookContextFieldKind] = [.path, .event],
        activate: Bool = false
    ) {
        self.commandId = commandId
        self.arguments = arguments
        self.context = context
        self.activate = activate
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        commandId = try c.decode(String.self, forKey: .commandId)
        arguments = try c.decodeIfPresent([String: String].self, forKey: .arguments) ?? [:]
        context = try c.decodeIfPresent([HookContextFieldKind].self, forKey: .context) ?? []
        activate = try c.decodeIfPresent(Bool.self, forKey: .activate) ?? false
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(commandId, forKey: .commandId)
        if !arguments.isEmpty {
            try c.encode(arguments, forKey: .arguments)
        }
        if !context.isEmpty {
            try c.encode(context, forKey: .context)
        }
        if activate {
            try c.encode(activate, forKey: .activate)
        }
    }
}

enum HookExecutionModeKind: String, CaseIterable, Identifiable {
    case appCommand = "app_command"
    case shell = "shell"

    var id: String { rawValue }
    var displayName: String {
        switch self {
        case .appCommand: return "App Command"
        case .shell: return "Shell Command"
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
    var appCommand: HookAppCommandModel?
    var includeBody: Bool
    var includeDiff: Bool

    var executionMode: HookExecutionModeKind {
        appCommand != nil ? .appCommand : .shell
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
        case appCommand = "app_command"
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
        appCommand: HookAppCommandModel? = nil,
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
        self.appCommand = appCommand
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
        appCommand = try c.decodeIfPresent(HookAppCommandModel.self, forKey: .appCommand)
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
        if let appCommand {
            try c.encode(appCommand, forKey: .appCommand)
            try c.encode(false, forKey: .includeBody)
            try c.encode(false, forKey: .includeDiff)
        } else {
            try c.encode(command, forKey: .command)
            try c.encode(includeBody, forKey: .includeBody)
            try c.encode(includeDiff, forKey: .includeDiff)
        }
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
    case invalidDraft(String)
    case hostRejected(String)

    var errorDescription: String? {
        switch self {
        case .hostUnavailable(let msg): return msg
        case .invalidDraft(let msg): return msg
        case .hostRejected(let msg): return msg
        }
    }
}

protocol MacHooksService: Sendable {
    func status() async throws -> HooksStatusModel
    func reloadFromDisk() async throws -> HookApplyOutcomeModel
    func setEnabled(
        expectedRevision: String,
        hookID: String?,
        enabled: Bool
    ) async throws -> HookApplyOutcomeModel
    func saveHook(
        expectedRevision: String,
        originalID: String?,
        draft: HookConfigModel
    ) async throws -> HookApplyOutcomeModel
    func testMatch(
        draft: HookConfigModel,
        group: String?,
        path: String,
        event: HookEventKind,
        origin: HookTestOrigin
    ) async throws -> HookTestMatchOutcome
    func listCommandsJSON() async throws -> String
}

struct InProcessMacHooksService: MacHooksService {
    private let bridge: MacControlHostBridge

    init(bridge: MacControlHostBridge = .shared) {
        self.bridge = bridge
    }

    func status() async throws -> HooksStatusModel {
        do {
            return try await runInProcess {
                try bridge.hooksStatusJSON()
            }
        } catch MacHooksClientError.hostUnavailable {
            if bridge.start() {
                return try await runInProcess {
                    try bridge.hooksStatusJSON()
                }
            }
            throw MacHooksClientError.hostUnavailable("Spiti+ local host is not running.")
        }
    }

    func reloadFromDisk() async throws -> HookApplyOutcomeModel {
        try await runInProcess {
            try bridge.hooksReloadJSON()
        }
    }

    func setEnabled(
        expectedRevision: String,
        hookID: String?,
        enabled: Bool
    ) async throws -> HookApplyOutcomeModel {
        try await runInProcess {
            try bridge.hookSetEnabledJSON(
                expectedRevision: expectedRevision,
                hookID: hookID,
                enabled: enabled
            )
        }
    }

    func saveHook(
        expectedRevision: String,
        originalID: String?,
        draft: HookConfigModel
    ) async throws -> HookApplyOutcomeModel {
        let hookJSON = try Self.encodeDraftJSON(draft)
        return try await runInProcess {
            try bridge.hookSaveJSON(
                expectedRevision: expectedRevision,
                originalID: originalID,
                hookJSON: hookJSON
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
        let hookJSON = try Self.encodeDraftJSON(draft)
        let trimmedGroup = group?.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedGroup = (trimmedGroup?.isEmpty == false) ? trimmedGroup : nil
        return try await runInProcess {
            try bridge.hookTestMatchJSON(
                hookJSON: hookJSON,
                group: normalizedGroup,
                path: path,
                event: event.rawValue,
                origin: origin.rawValue
            )
        }
    }

    func listCommandsJSON() async throws -> String {
        try await Task.detached(priority: .userInitiated) {
            try bridge.listCommandsJSON()
        }.value
    }

    private static func encodeDraftJSON(_ draft: HookConfigModel) throws -> String {
        let data = try JSONEncoder().encode(draft)
        guard let str = String(data: data, encoding: .utf8) else {
            throw MacHooksClientError.invalidDraft("Could not encode hook draft.")
        }
        return str
    }

    private func runInProcess<T: Decodable & Sendable>(
        _ work: @escaping @Sendable () throws -> String
    ) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    let json = try work()
                    let decoded = try JSONDecoder().decode(T.self, from: Data(json.utf8))
                    continuation.resume(returning: decoded)
                } catch let err as MacHooksError {
                    switch err {
                    case .HostNotRunning(let detail):
                        continuation.resume(throwing: MacHooksClientError.hostUnavailable(detail))
                    case .OperationFailed(let detail):
                        continuation.resume(throwing: MacHooksClientError.hostRejected(detail))
                    }
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }
}

private struct DaemonCommandDescriptor: Decodable {
    let id: String
    let title: String
    let description: String
    let scope: String
    let executionMode: String
    let producesOutput: Bool
    let available: Bool
    let unavailableReason: String?
    let source: String?

    enum CodingKeys: String, CodingKey {
        case id
        case title
        case description
        case scope
        case executionMode = "execution_mode"
        case producesOutput = "produces_output"
        case available
        case unavailableReason = "unavailable_reason"
        case source
    }

    func toAppCommandDescriptor() -> AppCommandDescriptor {
        AppCommandDescriptor(
            id: id,
            title: title,
            description: description,
            scope: scope,
            executionMode: executionMode,
            inputSchema: [:],
            producesOutput: producesOutput,
            available: available,
            unavailableReason: unavailableReason,
            source: source ?? "daemon"
        )
    }
}

private struct ListCommandsResponseEnvelope: Decodable {
    let commands: [DaemonCommandDescriptor]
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
    @Published private(set) var availableCommands: [AppCommandDescriptor] = []

    private let service: MacHooksService

    init(service: MacHooksService = InProcessMacHooksService()) {
        self.service = service
    }

    func refreshAvailableCommands() async {
        var mergedByID: [String: AppCommandDescriptor] = [:]
        // Start with UI/router descriptors, then overlay daemon headless descriptors so
        // compiled headless plugin actions keep `executionMode == "headless"`.
        for cmd in WorkspaceCommandRouter.shared.listCommandDescriptors() {
            mergedByID[cmd.id.lowercased()] = cmd
        }
        if let raw = try? await service.listCommandsJSON(),
           let data = raw.data(using: .utf8),
           let envelope = try? JSONDecoder().decode(ListCommandsResponseEnvelope.self, from: data) {
            for cmd in envelope.commands {
                let descriptor = cmd.toAppCommandDescriptor()
                mergedByID[descriptor.id.lowercased()] = descriptor
            }
        }
        availableCommands = mergedByID.values.sorted { lhs, rhs in
            if lhs.executionMode != rhs.executionMode {
                return lhs.executionMode == "headless"
            }
            return lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
        }
    }

    func refresh() async {
        isLoading = true
        defer { isLoading = false }
        do {
            let decoded = try await service.status()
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
            let outcome = try await service.reloadFromDisk()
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
        do {
            let outcome = try await service.setEnabled(
                expectedRevision: expectedRevision,
                hookID: hookID,
                enabled: enabled
            )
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
            errorMessage = "Hooks store is not loaded. Refresh before applying changes."
            return false
        }
        isApplying = true
        defer { isApplying = false }

        do {
            let outcome = try await service.saveHook(
                expectedRevision: rev,
                originalID: originalID,
                draft: draft
            )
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
            let outcome = try await service.testMatch(
                draft: draft,
                group: group,
                path: path,
                event: event,
                origin: origin
            )
            lastTestResult = outcome
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
#endif
