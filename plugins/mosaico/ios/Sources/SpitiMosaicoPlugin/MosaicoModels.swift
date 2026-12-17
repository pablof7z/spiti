import Foundation

public struct MosaicoMessage: Identifiable, Hashable, Codable, Sendable {
    public let id: String
    public let from: String
    public let recipients: [String]
    public let body: String
    public let createdAt: UInt64

    enum CodingKeys: String, CodingKey {
        case id, from, recipients, body
        case createdAt = "created_at"
    }

    public init(id: String, from: String, recipients: [String], body: String, createdAt: UInt64) {
        self.id = id
        self.from = from
        self.recipients = recipients
        self.body = body
        self.createdAt = createdAt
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

    enum CodingKeys: String, CodingKey {
        case slug, harness
        case useCriteria = "use_criteria"
    }

    public init(slug: String, harness: String, useCriteria: String = "") {
        self.slug = slug
        self.harness = harness
        self.useCriteria = useCriteria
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
