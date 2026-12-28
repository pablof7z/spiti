#if targetEnvironment(macCatalyst)
import Combine
import Foundation
import SpitiPluginKit

enum HookEventKind: String, CaseIterable, Codable, Identifiable, Hashable, Sendable {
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

enum HookConfigSourceKind: String, Codable, Equatable, Sendable {
    case configJson = "config_json"
    case hooksJson = "hooks_json"

    var displayName: String {
        switch self {
        case .configJson: return "config.json"
        case .hooksJson: return "hooks.json"
        }
    }
}

enum HookTestOrigin: String, CaseIterable, Identifiable, Hashable, Sendable {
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

enum HookContextFieldKind: String, CaseIterable, Codable, Identifiable, Hashable, Sendable {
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

struct HookAppCommandModel: Codable, Equatable, Hashable, Sendable {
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

enum HookExecutionModeKind: String, CaseIterable, Identifiable, Sendable {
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

struct HookConfigModel: Codable, Equatable, Identifiable, Sendable {
    var id: String
    var enabled: Bool
    var group: String?
    var events: [HookEventKind]
    var paths: [String]
    var attachmentKinds: [String]
    var frontmatter: [String: String]
    var whereClause: CommandValue?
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
        case attachmentKinds = "attachment_kinds"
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
        attachmentKinds: [String] = [],
        frontmatter: [String: String] = [:],
        whereClause: CommandValue? = nil,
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
        self.attachmentKinds = attachmentKinds
        self.frontmatter = frontmatter
        self.whereClause = whereClause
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
        attachmentKinds = try c.decodeIfPresent([String].self, forKey: .attachmentKinds) ?? []
        frontmatter = try c.decodeIfPresent([String: String].self, forKey: .frontmatter) ?? [:]
        whereClause = try c.decodeIfPresent(CommandValue.self, forKey: .whereClause)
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
        if !attachmentKinds.isEmpty {
            try c.encode(attachmentKinds, forKey: .attachmentKinds)
        }
        if !frontmatter.isEmpty {
            try c.encode(frontmatter, forKey: .frontmatter)
        }
        if let whereClause {
            try c.encode(whereClause, forKey: .whereClause)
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

struct HookLogRecord: Codable, Equatable, Identifiable, Sendable {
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

struct ManagedHookRecord: Decodable, Equatable, Identifiable, Sendable {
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

struct HooksStatusModel: Decodable, Equatable, Sendable {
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

struct HookApplyOutcomeModel: Decodable, Equatable, Sendable {
    let saved: Bool
    let activated: Bool
    let conflict: Bool
    let error: String?
    let status: HooksStatusModel
}

struct HookTestMatchOutcome: Codable, Equatable, Sendable {
    let matched: Bool
    let reason: String
}

struct HookRuleEditorDraft: Equatable, Sendable {
    var config: HookConfigModel
    var pathsText: String
    var frontmatterText: String
    var whereClauseText: String

    init(
        config: HookConfigModel,
        pathsText: String,
        frontmatterText: String,
        whereClauseText: String
    ) {
        self.config = config
        self.pathsText = pathsText
        self.frontmatterText = frontmatterText
        self.whereClauseText = whereClauseText
    }

    static func from(_ config: HookConfigModel) -> HookRuleEditorDraft {
        let fmLines = config.frontmatter
            .sorted { $0.key < $1.key }
            .map { "\($0.key)=\($0.value)" }
            .joined(separator: "\n")
        return HookRuleEditorDraft(
            config: config,
            pathsText: config.paths.joined(separator: "\n"),
            frontmatterText: fmLines,
            whereClauseText: HookWhereClauseCodec.format(config.whereClause)
        )
    }

    func materialize() throws -> HookConfigModel {
        var copy = config
        if copy.appCommand != nil {
            copy.includeBody = false
            copy.includeDiff = false
        }
        copy.paths = pathsText
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        var fm: [String: String] = [:]
        for line in frontmatterText.split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty, let eq = trimmed.firstIndex(of: "=") else { continue }
            let key = String(trimmed[..<eq]).trimmingCharacters(in: .whitespaces)
            let val = String(trimmed[trimmed.index(after: eq)...]).trimmingCharacters(in: .whitespaces)
            if !key.isEmpty {
                fm[key] = val
            }
        }
        copy.frontmatter = fm
        copy.whereClause = try HookWhereClauseCodec.parse(whereClauseText)
        return copy
    }
}

enum MacHooksClientError: LocalizedError, Equatable, Sendable {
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
    func listCommands() async throws -> [AppCommandDescriptor]
    func mergeCommandCatalogs(_ commands: [AppCommandDescriptor]) async throws -> [AppCommandDescriptor]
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

    init(service: MacHooksService = MacControlHostBridge.shared) {
        self.service = service
    }

    func refreshAvailableCommands() async {
        let daemon = (try? await service.listCommands()) ?? []
        let app = await WorkspaceCommandRouter.shared.listCommandDescriptors(excluding: Set(daemon.map(\.id)))
        let merged: [AppCommandDescriptor]
        do {
            merged = try await service.mergeCommandCatalogs(daemon + app)
        } catch {
            errorMessage = error.localizedDescription
            availableCommands = []
            return
        }
        availableCommands = merged.sorted { lhs, rhs in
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
    func saveDraft(originalID: String?, draft: HookRuleEditorDraft) async -> Bool {
        statusBanner = nil
        lastTestResult = nil
        let config: HookConfigModel
        do {
            config = try draft.materialize()
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
        return await saveHook(originalID: originalID, draft: config)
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

    func testDraft(
        draft: HookRuleEditorDraft,
        group: String?,
        path: String,
        event: HookEventKind,
        origin: HookTestOrigin
    ) async {
        statusBanner = nil
        lastTestResult = nil
        let config: HookConfigModel
        do {
            config = try draft.materialize()
        } catch {
            errorMessage = error.localizedDescription
            return
        }
        await testMatch(
            draft: config,
            group: group,
            path: path,
            event: event,
            origin: origin
        )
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
