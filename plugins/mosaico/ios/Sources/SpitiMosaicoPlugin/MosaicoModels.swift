import Foundation
import SpitiPluginKit

public enum MosaicoQuestionKind: String, Hashable, Codable, Sendable {
    case singleChoice = "single_choice"
    case multipleChoice = "multiple_choice"
    case freeform = "freeform"
}

public struct MosaicoQuestionOption: Identifiable, Hashable, Codable, Sendable {
    public let id: String
    public let title: String
    public let description: String?

    public init(id: String, title: String, description: String? = nil) {
        self.id = id
        self.title = title
        self.description = description
    }
}

public struct MosaicoSessionPropertyState: Hashable, Codable, Sendable {
    public let unansweredQuestions: Bool?
    public let unansweredCount: Int
    public let complete: Bool

    enum CodingKeys: String, CodingKey {
        case unansweredQuestions = "unanswered_questions"
        case unansweredCount = "unanswered_count"
        case complete
    }

    public init(unansweredQuestions: Bool?, unansweredCount: Int, complete: Bool) {
        self.unansweredQuestions = unansweredQuestions
        self.unansweredCount = unansweredCount
        self.complete = complete
    }
}

public struct MosaicoSessionPropertiesSnapshot: Hashable, Codable, Sendable {
    public let revision: String
    public let sessions: [String: MosaicoSessionPropertyState]

    public init(revision: String, sessions: [String: MosaicoSessionPropertyState]) {
        self.revision = revision
        self.sessions = sessions
    }
}

public struct MosaicoWaitSessionPropertiesResponse: Hashable, Codable, Sendable {
    public let changed: Bool
    public let snapshot: MosaicoSessionPropertiesSnapshot

    public init(changed: Bool, snapshot: MosaicoSessionPropertiesSnapshot) {
        self.changed = changed
        self.snapshot = snapshot
    }
}

public struct MosaicoQuestion: Identifiable, Hashable, Codable, Sendable {
    public let id: String
    public let kind: MosaicoQuestionKind
    public let shortTitle: String
    public let title: String
    public let description: String?
    public let options: [MosaicoQuestionOption]

    enum CodingKeys: String, CodingKey {
        case id, kind, title, description, options
        case shortTitle = "short_title"
    }

    public init(
        id: String,
        kind: MosaicoQuestionKind,
        shortTitle: String = "",
        title: String,
        description: String? = nil,
        options: [MosaicoQuestionOption] = []
    ) {
        self.id = id
        self.kind = kind
        self.shortTitle = shortTitle
        self.title = title
        self.description = description
        self.options = options
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(String.self, forKey: .id)
        self.kind = try c.decode(MosaicoQuestionKind.self, forKey: .kind)
        self.shortTitle = try c.decodeIfPresent(String.self, forKey: .shortTitle) ?? ""
        self.title = try c.decode(String.self, forKey: .title)
        self.description = try c.decodeIfPresent(String.self, forKey: .description)
        self.options = try c.decodeIfPresent([MosaicoQuestionOption].self, forKey: .options) ?? []
    }

    public var displayShortTitle: String {
        let trimmed = shortTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? title : trimmed
    }
}

public struct MosaicoQuestionAnswer: Hashable, Codable, Sendable {
    public let questionId: String
    public let values: [String]

    enum CodingKeys: String, CodingKey {
        case questionId = "question_id"
        case values
    }

    public init(questionId: String, values: [String]) {
        self.questionId = questionId
        self.values = values
    }
}

public struct MosaicoAnswerSummary: Hashable, Codable, Sendable {
    public let eventId: String
    public let author: String
    public let createdAt: UInt64
    public let answers: [MosaicoQuestionAnswer]

    enum CodingKeys: String, CodingKey {
        case eventId = "event_id"
        case author
        case createdAt = "created_at"
        case answers
    }

    public init(
        eventId: String,
        author: String,
        createdAt: UInt64,
        answers: [MosaicoQuestionAnswer]
    ) {
        self.eventId = eventId
        self.author = author
        self.createdAt = createdAt
        self.answers = answers
    }
}

public struct MosaicoMessage: Identifiable, Hashable, Codable, Sendable {
    public let id: String
    public let from: String
    public let isSelf: Bool
    public let recipients: [String]
    public let body: String
    public let createdAt: UInt64
    public let questions: [MosaicoQuestion]
    public let answer: MosaicoAnswerSummary?

    enum CodingKeys: String, CodingKey {
        case id, from, recipients, body, questions, answer
        case isSelf = "is_self"
        case createdAt = "created_at"
    }

    public init(
        id: String,
        from: String,
        isSelf: Bool = false,
        recipients: [String],
        body: String,
        createdAt: UInt64,
        questions: [MosaicoQuestion] = [],
        answer: MosaicoAnswerSummary? = nil
    ) {
        self.id = id
        self.from = from
        self.isSelf = isSelf
        self.recipients = recipients
        self.body = body
        self.createdAt = createdAt
        self.questions = questions
        self.answer = answer
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(String.self, forKey: .id)
        self.from = try c.decode(String.self, forKey: .from)
        self.isSelf = try c.decodeIfPresent(Bool.self, forKey: .isSelf) ?? false
        self.recipients = try c.decodeIfPresent([String].self, forKey: .recipients) ?? []
        self.body = try c.decode(String.self, forKey: .body)
        self.createdAt = try c.decode(UInt64.self, forKey: .createdAt)
        self.questions = try c.decodeIfPresent([MosaicoQuestion].self, forKey: .questions) ?? []
        self.answer = try c.decodeIfPresent(MosaicoAnswerSummary.self, forKey: .answer)
    }

    public var hasUnansweredQuestions: Bool {
        !questions.isEmpty && answer == nil
    }
}

public struct MosaicoSessionSummary: Identifiable, Hashable, Codable, Sendable {
    public var id: String { handle }
    public let handle: String
    public let agent: String
    public let state: String
    public let title: String
    public let activity: String
    public let host: String
    public let running: Bool
    public let channels: [String]

    public init(
        handle: String,
        agent: String,
        state: String,
        title: String,
        activity: String = "",
        host: String = "",
        running: Bool = true,
        channels: [String] = []
    ) {
        self.handle = handle
        self.agent = agent
        self.state = state
        self.title = title
        self.activity = activity
        self.host = host
        self.running = running
        self.channels = channels
    }
}

public struct MosaicoPermanentAgent: Identifiable, Hashable, Codable, Sendable {
    public var id: String { slug }
    public let slug: String
    public let harness: String
    public let useCriteria: String
    public let sourceKind: String?
    public let description: String?

    enum CodingKeys: String, CodingKey {
        case slug, harness, description
        case useCriteria = "use_criteria"
        case sourceKind = "source_kind"
    }

    public init(
        slug: String,
        harness: String,
        useCriteria: String = "",
        sourceKind: String? = nil,
        description: String? = nil
    ) {
        self.slug = slug
        self.harness = harness
        self.useCriteria = useCriteria
        self.sourceKind = sourceKind
        self.description = description
    }

    public var stableIdentityKey: String {
        "mosaico:agent:\(slug.lowercased())"
    }

    public var identityDetail: String {
        let trimmedHarness = harness.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmedHarness.isEmpty ? "Mosaico agent" : "Mosaico · \(trimmedHarness)"
    }

    public var displayDescription: String {
        if let description, !description.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return description
        }
        if !useCriteria.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return useCriteria
        }
        switch sourceKind {
        case "configured":
            return "Configured agent"
        case "native_profile":
            return "Native agent profile"
        case "generic":
            let label = harness.isEmpty ? "Mosaico" : harness.capitalized
            return "Generic \(label) agent"
        default:
            return harness.isEmpty ? "Mosaico agent" : harness
        }
    }
}

public struct MosaicoChannelPayload: Hashable, Codable, Sendable {
    public let channel: String
    public let about: String
    public let onlineAgents: [MosaicoSessionSummary]
    public let messages: [MosaicoMessage]

    enum CodingKeys: String, CodingKey {
        case channel, about, messages
        case onlineAgents = "online_agents"
    }

    public init(
        channel: String,
        about: String = "",
        onlineAgents: [MosaicoSessionSummary] = [],
        messages: [MosaicoMessage] = []
    ) {
        self.channel = channel
        self.about = about
        self.onlineAgents = onlineAgents
        self.messages = messages
    }
}

public struct MosaicoSessionPayload: Hashable, Codable, Sendable {
    public let handle: String
    public let agent: String
    public let state: String
    public let title: String
    public let activity: String
    public let host: String
    public let channels: [String]
    public let messages: [MosaicoMessage]

    public init(
        handle: String,
        agent: String,
        state: String,
        title: String,
        activity: String = "",
        host: String = "",
        channels: [String] = [],
        messages: [MosaicoMessage] = []
    ) {
        self.handle = handle
        self.agent = agent
        self.state = state
        self.title = title
        self.activity = activity
        self.host = host
        self.channels = channels
        self.messages = messages
    }
}

public struct MosaicoRosterPayload: Hashable, Codable, Sendable {
    public let workspace: String?
    public let sessions: [MosaicoSessionSummary]
    public let permanentAgents: [MosaicoPermanentAgent]

    enum CodingKeys: String, CodingKey {
        case workspace, sessions
        case permanentAgents = "permanent_agents"
    }

    public init(
        workspace: String? = nil,
        sessions: [MosaicoSessionSummary] = [],
        permanentAgents: [MosaicoPermanentAgent] = []
    ) {
        self.workspace = workspace
        self.sessions = sessions
        self.permanentAgents = permanentAgents
    }
}

public struct MosaicoCatalogChannel: Hashable, Codable, Sendable {
    public let path: String
    public let workspace: String
    public let about: String

    public init(path: String, workspace: String, about: String = "") {
        self.path = path
        self.workspace = workspace
        self.about = about
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.path = try c.decode(String.self, forKey: .path)
        self.workspace = try c.decodeIfPresent(String.self, forKey: .workspace) ?? ""
        self.about = try c.decodeIfPresent(String.self, forKey: .about) ?? ""
    }
}

public struct MosaicoCatalog: Hashable, Codable, Sendable {
    public let workspaces: [String]
    public let channels: [MosaicoCatalogChannel]

    public init(workspaces: [String] = [], channels: [MosaicoCatalogChannel] = []) {
        self.workspaces = workspaces
        self.channels = channels
    }
}

public enum MosaicoViewMode: String, CaseIterable, Identifiable, Hashable, Codable, Sendable {
    case all
    case channels
    case sessions

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .all: return "All (Channels & Sessions)"
        case .channels: return "Channels"
        case .sessions: return "Sessions"
        }
    }
}

public struct MosaicoMountOptions: Hashable, Codable, Sendable {
    public var view: MosaicoViewMode
    public var workspace: String?
    public var includeWorkspaces: [String]
    public var excludeWorkspaces: [String]
    public var includeChannels: [String]
    public var excludeChannels: [String]
    public var includeStoppedSessions: Bool

    enum CodingKeys: String, CodingKey {
        case view
        case workspace
        case includeWorkspaces = "include_workspaces"
        case excludeWorkspaces = "exclude_workspaces"
        case includeChannels = "include_channels"
        case excludeChannels = "exclude_channels"
        case includeStoppedSessions = "include_stopped_sessions"
    }

    public init(
        view: MosaicoViewMode = .all,
        workspace: String? = nil,
        includeWorkspaces: [String] = [],
        excludeWorkspaces: [String] = [],
        includeChannels: [String] = [],
        excludeChannels: [String] = [],
        includeStoppedSessions: Bool = false
    ) {
        self.view = view
        self.workspace = workspace
        self.includeWorkspaces = includeWorkspaces
        self.excludeWorkspaces = excludeWorkspaces
        self.includeChannels = includeChannels
        self.excludeChannels = excludeChannels
        self.includeStoppedSessions = includeStoppedSessions
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.view = try c.decodeIfPresent(MosaicoViewMode.self, forKey: .view) ?? .all
        self.workspace = try c.decodeIfPresent(String.self, forKey: .workspace)
        self.includeWorkspaces = try c.decodeIfPresent([String].self, forKey: .includeWorkspaces) ?? []
        self.excludeWorkspaces = try c.decodeIfPresent([String].self, forKey: .excludeWorkspaces) ?? []
        self.includeChannels = try c.decodeIfPresent([String].self, forKey: .includeChannels) ?? []
        self.excludeChannels = try c.decodeIfPresent([String].self, forKey: .excludeChannels) ?? []
        self.includeStoppedSessions = try c.decodeIfPresent(Bool.self, forKey: .includeStoppedSessions) ?? false
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        if view != .all {
            try c.encode(view, forKey: .view)
        }
        if let workspace, !workspace.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            try c.encode(workspace, forKey: .workspace)
        }
        if !includeWorkspaces.isEmpty {
            try c.encode(includeWorkspaces, forKey: .includeWorkspaces)
        }
        if !excludeWorkspaces.isEmpty {
            try c.encode(excludeWorkspaces, forKey: .excludeWorkspaces)
        }
        if !includeChannels.isEmpty {
            try c.encode(includeChannels, forKey: .includeChannels)
        }
        if !excludeChannels.isEmpty {
            try c.encode(excludeChannels, forKey: .excludeChannels)
        }
        if includeStoppedSessions {
            try c.encode(true, forKey: .includeStoppedSessions)
        }
    }

    public static func decode(fromJSON raw: String) -> MosaicoMountOptions {
        guard let data = raw.data(using: .utf8),
              let decoded = try? JSONDecoder().decode(MosaicoMountOptions.self, from: data) else {
            return MosaicoMountOptions()
        }
        return decoded
    }

    public func encodeToJSON() -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(self),
              let str = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return str
    }
}

enum MosaicoMountFilter: String, CaseIterable {
    case includeWorkspaces = "include_workspaces"
    case excludeWorkspaces = "exclude_workspaces"
    case includeChannels = "include_channels"
    case excludeChannels = "exclude_channels"

    var title: String {
        switch self {
        case .includeWorkspaces: "Include Workspaces"
        case .excludeWorkspaces: "Exclude Workspaces"
        case .includeChannels: "Include Channels"
        case .excludeChannels: "Exclude Channels"
        }
    }

    var emptyHint: String {
        switch self {
        case .includeWorkspaces: "Leave unselected to include all workspaces on the relay."
        case .excludeWorkspaces: "Select workspaces to hide from this mount."
        case .includeChannels: "Leave unselected to include all channels."
        case .excludeChannels: "Select channels to hide from this mount."
        }
    }
}

struct MosaicoMountFilterEdit {
    let filter: MosaicoMountFilter
    let value: String?
}

public struct MosaicoPickerItem: Identifiable, Hashable, Codable, Sendable {
    public let id: String
    public let value: String
    public let description: String
    public let selected: Bool
    public let available: Bool

    public init(id: String, value: String, description: String = "", selected: Bool, available: Bool = true) {
        self.id = id
        self.value = value
        self.description = description
        self.selected = selected
        self.available = available
    }
}

struct MosaicoMountFilterState: Decodable {
    let selections: [String: [String]]
    let rows: [String: [MosaicoPickerItem]]

    @MainActor
    static func load(
        context: any PluginHostContext,
        filters: [String: Any],
        catalog: MosaicoCatalog,
        edit: MosaicoMountFilterEdit?
    ) async throws -> Self {
        var request: [String: Any] = [
            "filters": filters,
            "catalog": try JSONSerialization.jsonObject(with: JSONEncoder().encode(catalog))
        ]
        if let edit {
            var operation: [String: Any] = ["filter": edit.filter.rawValue]
            operation["value"] = edit.value
            request["edit"] = operation
        }
        let params = String(decoding: try JSONSerialization.data(withJSONObject: request), as: UTF8.self)
        let data = try await context.queryPlugin(pluginID: "mosaico", queryID: "mount_filters", paramsJSON: params)
        return try JSONDecoder().decode(Self.self, from: data)
    }
}


struct MosaicoMountDraft: Encodable {
    let view: MosaicoViewMode
    let includeStoppedSessions: Bool
    let selections: [String: [String]]

    enum CodingKeys: String, CodingKey {
        case view, selections
        case includeStoppedSessions = "include_stopped_sessions"
    }
}

private enum MosaicoMountSaveError: LocalizedError {
    case groupChanged
    case mountMissing
    case mountReplaced
    case invalidOptions
    case pathTaken(String)

    var errorDescription: String? {
        switch self {
        case .groupChanged: "The active group changed. Reopen the mount before saving."
        case .mountMissing: "This mount is no longer available."
        case .mountReplaced: "This mount moved or was replaced. Reopen it before saving."
        case .invalidOptions: "Couldn't read the mount options."
        case .pathTaken(let path): "\(path) already exists. Choose a new path."
        }
    }
}

@MainActor
func saveMosaicoMount(
    context: any PluginHostContext,
    original: PluginMountBinding?,
    newPath: String,
    draft: MosaicoMountDraft,
    expectedGroupID: String?
) async throws -> PluginMountBinding {
    guard context.activeGroupID == expectedGroupID else {
        throw MosaicoMountSaveError.groupChanged
    }
    let current: PluginMountBinding?
    if let original {
        guard let found = context.mountBindings(for: "mosaico").first(where: { $0.id == original.id }) else {
            throw MosaicoMountSaveError.mountMissing
        }
        guard found.sourceToken == original.sourceToken else {
            throw MosaicoMountSaveError.mountReplaced
        }
        current = found
    } else {
        current = nil
    }

    func optionObject(_ raw: String) throws -> [String: Any] {
        let decoded = try JSONSerialization.jsonObject(with: Data(raw.utf8))
        guard let options = decoded as? [String: Any] else {
            throw MosaicoMountSaveError.invalidOptions
        }
        return options
    }

    let startingOptions = original?.optionsJSON ?? "{}"
    let request = [
        "original": try optionObject(startingOptions),
        "current": try optionObject(current?.optionsJSON ?? startingOptions),
        "draft": try JSONSerialization.jsonObject(with: JSONEncoder().encode(draft))
    ] as [String: Any]
    let params = String(decoding: try JSONSerialization.data(withJSONObject: request), as: UTF8.self)
    let payload = try await context.queryPlugin(pluginID: "mosaico", queryID: "patch_mount_options", paramsJSON: params)
    try Task.checkCancellation()
    guard context.activeGroupID == expectedGroupID else {
        throw MosaicoMountSaveError.groupChanged
    }
    let options = String(decoding: payload, as: UTF8.self)
    _ = try optionObject(options)

    if let current {
        try context.updateMountOptions(current, optionsJSON: options)
        return PluginMountBinding(
            id: current.id,
            pluginID: current.pluginID,
            mountPath: current.mountPath,
            pattern: current.pattern,
            optionsJSON: options,
            sourceToken: current.sourceToken
        )
    }

    guard !context.pathExists(newPath) else {
        throw MosaicoMountSaveError.pathTaken(newPath)
    }
    let created = PluginMountBinding(
        id: MosaicoMountEditorView.deriveMountID(for: newPath),
        pluginID: "mosaico",
        mountPath: newPath,
        optionsJSON: options
    )
    try context.upsertMount(created)
    return created
}
