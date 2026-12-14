import Foundation

enum AgentSessionStatus: String, Codable, Hashable {
    case idle
    case running
    case error
    case archived
}

enum AgentTurnStatus: String, Codable, Hashable {
    case queued
    case streaming
    case completed
    case stopped
    case failed
}

struct AgentSessionSummary: Identifiable, Codable, Hashable {
    let id: UUID
    let groupID: UUID
    var title: String
    var status: AgentSessionStatus
    var lastMessagePreview: String?
    var sourceChannels: [String]
    let createdAt: Date
    var updatedAt: Date

    enum CodingKeys: String, CodingKey {
        case id
        case groupID = "group_id"
        case title
        case status
        case lastMessagePreview = "last_message_preview"
        case sourceChannels = "source_channels"
        case createdAtMs = "created_at_ms"
        case updatedAtMs = "updated_at_ms"
    }

    init(
        id: UUID,
        groupID: UUID,
        title: String,
        status: AgentSessionStatus,
        lastMessagePreview: String? = nil,
        sourceChannels: [String] = ["app"],
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.groupID = groupID
        self.title = title
        self.status = status
        self.lastMessagePreview = lastMessagePreview
        self.sourceChannels = sourceChannels
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        groupID = try c.decode(UUID.self, forKey: .groupID)
        title = try c.decode(String.self, forKey: .title)
        status = (try? c.decode(AgentSessionStatus.self, forKey: .status)) ?? .idle
        lastMessagePreview = try c.decodeIfPresent(String.self, forKey: .lastMessagePreview)
        sourceChannels = (try? c.decode([String].self, forKey: .sourceChannels)) ?? []
        let createdMs = try c.decode(Int64.self, forKey: .createdAtMs)
        let updatedMs = try c.decode(Int64.self, forKey: .updatedAtMs)
        createdAt = Date(timeIntervalSince1970: TimeInterval(createdMs) / 1000.0)
        updatedAt = Date(timeIntervalSince1970: TimeInterval(updatedMs) / 1000.0)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(groupID, forKey: .groupID)
        try c.encode(title, forKey: .title)
        try c.encode(status, forKey: .status)
        try c.encodeIfPresent(lastMessagePreview, forKey: .lastMessagePreview)
        try c.encode(sourceChannels, forKey: .sourceChannels)
        try c.encode(Int64(createdAt.timeIntervalSince1970 * 1000.0), forKey: .createdAtMs)
        try c.encode(Int64(updatedAt.timeIntervalSince1970 * 1000.0), forKey: .updatedAtMs)
    }
}

struct AgentActivityItem: Identifiable, Codable, Equatable {
    enum Kind: String, Codable, Equatable {
        case thinking
        case webSearch
        case readingNote
        case editingNote
        case tool
    }

    enum State: String, Codable, Equatable {
        case running
        case done
        case error
    }

    let id: String
    var kind: Kind
    var label: String
    var notePath: String?
    var state: State

    enum CodingKeys: String, CodingKey {
        case id
        case kind
        case label
        case notePath = "note_path"
        case state
    }
}

struct AgentTranscriptItem: Identifiable, Codable, Equatable {
    enum Role: String, Codable, Equatable {
        case user
        case assistant
    }

    let id: String
    let turnID: String
    let role: Role
    var text: String
    var activities: [AgentActivityItem]
    var editedPaths: [String]
    var status: AgentTurnStatus
    let timestamp: Date

    enum CodingKeys: String, CodingKey {
        case id
        case turnID = "turn_id"
        case role
        case text
        case activities
        case editedPaths = "edited_paths"
        case status
        case timestampMs = "timestamp_ms"
    }

    init(
        id: String = UUID().uuidString,
        turnID: String,
        role: Role,
        text: String,
        activities: [AgentActivityItem] = [],
        editedPaths: [String] = [],
        status: AgentTurnStatus = .completed,
        timestamp: Date = Date()
    ) {
        self.id = id
        self.turnID = turnID
        self.role = role
        self.text = text
        self.activities = activities
        self.editedPaths = editedPaths
        self.status = status
        self.timestamp = timestamp
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        turnID = try c.decode(String.self, forKey: .turnID)
        role = try c.decode(Role.self, forKey: .role)
        text = try c.decode(String.self, forKey: .text)
        activities = (try? c.decode([AgentActivityItem].self, forKey: .activities)) ?? []
        editedPaths = (try? c.decode([String].self, forKey: .editedPaths)) ?? []
        status = (try? c.decode(AgentTurnStatus.self, forKey: .status)) ?? .completed
        let ms = (try? c.decode(Int64.self, forKey: .timestampMs)) ?? Int64(Date().timeIntervalSince1970 * 1000)
        timestamp = Date(timeIntervalSince1970: TimeInterval(ms) / 1000.0)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(turnID, forKey: .turnID)
        try c.encode(role, forKey: .role)
        try c.encode(text, forKey: .text)
        try c.encode(activities, forKey: .activities)
        try c.encode(editedPaths, forKey: .editedPaths)
        try c.encode(status, forKey: .status)
        try c.encode(Int64(timestamp.timeIntervalSince1970 * 1000.0), forKey: .timestampMs)
    }
}

struct AgentServerStatus: Codable, Equatable {
    let groupID: UUID
    let available: Bool
    let paused: Bool
    let memberID: String
    let memberName: String

    enum CodingKeys: String, CodingKey {
        case groupID = "group_id"
        case available
        case paused
        case memberID = "member_id"
        case memberName = "member_name"
    }
}

struct AgentSessionDetail: Codable, Equatable {
    let session: AgentSessionSummary
    let transcript: [AgentTranscriptItem]
    let lastEventSeq: Int

    enum CodingKeys: String, CodingKey {
        case session
        case transcript
        case lastEventSeq = "last_event_seq"
    }
}

struct AgentSendResult: Codable, Equatable {
    let turnID: String
    let status: AgentTurnStatus
    let sessionID: UUID
    let deduplicated: Bool

    enum CodingKeys: String, CodingKey {
        case turnID = "turn_id"
        case status
        case sessionID = "session_id"
        case deduplicated
    }
}

enum AgentStreamEvent: Equatable {
    case turnStarted(seq: Int, turnID: String)
    case textDelta(seq: Int, turnID: String, delta: String)
    case activity(seq: Int, turnID: String, item: AgentActivityItem)
    case noteLink(seq: Int, turnID: String, path: String, action: String)
    case turnCompleted(seq: Int, turnID: String, title: String?, editedPaths: [String])
    case turnStopped(seq: Int, turnID: String)
    case turnFailed(seq: Int, turnID: String, errorCode: String, message: String)

    var seq: Int {
        switch self {
        case .turnStarted(let s, _),
             .textDelta(let s, _, _),
             .activity(let s, _, _),
             .noteLink(let s, _, _, _),
             .turnCompleted(let s, _, _, _),
             .turnStopped(let s, _),
             .turnFailed(let s, _, _, _):
            return s
        }
    }
}

enum AgentClientError: LocalizedError, Equatable {
    case unconfigured
    case paused
    case unauthorized
    case groupNotConfigured
    case offline(String)
    case serverError(Int, String)

    var errorDescription: String? {
        switch self {
        case .unconfigured:
            return "No household agent is connected for this workspace."
        case .paused:
            return "The household agent is paused. Ask your household admin to resume it."
        case .unauthorized:
            return "This device isn’t authorized for the household agent."
        case .groupNotConfigured:
            return "This group doesn’t have a household agent yet."
        case .offline(let detail):
            return detail.isEmpty ? "Unable to reach the household agent." : detail
        case .serverError(_, let message):
            return message.isEmpty ? "The household agent couldn’t complete that request." : message
        }
    }
}

struct AgentCachePayload: Codable {
    let groupID: UUID
    var sessions: [AgentSessionSummary]
    var transcripts: [UUID: [AgentTranscriptItem]]
}
