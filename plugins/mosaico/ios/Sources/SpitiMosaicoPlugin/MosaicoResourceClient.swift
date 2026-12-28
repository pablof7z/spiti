import Foundation
import SpitiPluginKit

/// The action and message schema shared by mounted and direct Mosaico transports.
enum MosaicoResourceAction: Sendable {
    case reply(target: String, message: String)
    case answer(questionEventID: String, answers: [MosaicoQuestionAnswer])

    var id: String {
        switch self {
        case .reply: return "send_to_session"
        case .answer: return "answer_question"
        }
    }
}

/// Typed resource, polling, virtual action, and note-binding client for the Mosaico plugin.
@MainActor
enum MosaicoResourceClient {
    private struct ReplyPayload: Encodable, Sendable {
        let target: String
        let message: String
    }

    private struct AnswerPayload: Encodable, Sendable {
        let questionEventID: String
        let answers: [MosaicoQuestionAnswer]

        enum CodingKeys: String, CodingKey {
            case questionEventID = "question_event_id"
            case answers
        }
    }

    private struct DirectReadChannelParams: Encodable, Sendable {
        let channel: String
        let relay: String?
    }

    private struct DirectPollChannelParams: Encodable, Sendable {
        let channel: String
        let relay: String?
        let sinceCursor: String?

        enum CodingKeys: String, CodingKey {
            case channel, relay
            case sinceCursor = "since_cursor"
        }
    }

    private struct DirectChannelReplyParams: Encodable, Sendable {
        let channel: String
        let relay: String?
        let target: String
        let message: String
    }

    private struct DirectChannelAnswerParams: Encodable, Sendable {
        let channel: String
        let relay: String?
        let questionEventID: String
        let answers: [MosaicoQuestionAnswer]

        enum CodingKeys: String, CodingKey {
            case channel, relay, answers
            case questionEventID = "question_event_id"
        }
    }

    private struct DirectReadEnvelope: Decodable, Sendable {
        let cursor: String?
        let payload: MosaicoChannelPayload
    }

    private struct DirectPollEnvelope: Decodable, Sendable {
        let changed: Bool
        let cursor: String?
        let payload: MosaicoChannelPayload?
    }

    private struct SetEnabledPayload: Encodable, Sendable {
        let enabled: Bool
    }

    private struct SetAgentPayload: Encodable, Sendable {
        let agent: String?

        private enum CodingKeys: String, CodingKey {
            case agent
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            if let agent {
                try container.encode(agent, forKey: .agent)
            } else {
                try container.encodeNil(forKey: .agent)
            }
        }
    }

    static func readRoster(
        at logicalPath: String,
        context: any PluginHostContext
    ) async throws -> MosaicoRosterPayload {
        try await context.readVirtualResource(MosaicoRosterPayload.self, at: logicalPath).payload
    }

    static func readRosters(
        mounts: [PluginMountPoint],
        context: any PluginHostContext
    ) async -> [MosaicoRosterPayload] {
        var rosters: [MosaicoRosterPayload] = []
        rosters.reserveCapacity(mounts.count)
        for mount in mounts {
            guard !Task.isCancelled else { break }
            if let resource = try? await context.readVirtualResource(MosaicoRosterPayload.self, at: mount.logicalPath) {
                rosters.append(resource.payload)
            }
        }
        return rosters
    }

    static func readSession(
        at logicalPath: String,
        context: any PluginHostContext
    ) async throws -> TypedVirtualResource<MosaicoSessionPayload> {
        try await context.readVirtualResource(MosaicoSessionPayload.self, at: logicalPath)
    }

    static func pollSession(
        at logicalPath: String,
        sinceCursor: String?,
        timeoutMs: UInt32 = 3000,
        context: any PluginHostContext
    ) async throws -> TypedVirtualDelta<MosaicoSessionPayload>? {
        try await context.pollVirtualDelta(
            MosaicoSessionPayload.self,
            at: logicalPath,
            sinceCursor: sinceCursor,
            timeoutMs: timeoutMs
        )
    }

    static func readChannel(
        source: MosaicoChannelSource,
        context: any PluginHostContext
    ) async throws -> TypedVirtualResource<MosaicoChannelPayload> {
        switch source {
        case .mounted(let logicalPath):
            return try await context.readVirtualResource(MosaicoChannelPayload.self, at: logicalPath)
        case .direct(let channel, let relay):
            let envelope = try await context.queryPlugin(
                pluginID: "mosaico",
                queryID: "read_channel",
                params: DirectReadChannelParams(channel: channel, relay: relay),
                as: DirectReadEnvelope.self
            )
            return TypedVirtualResource(payload: envelope.payload, cursor: envelope.cursor)
        }
    }

    static func pollChannel(
        source: MosaicoChannelSource,
        sinceCursor: String?,
        timeoutMs: UInt32 = 25_000,
        context: any PluginHostContext
    ) async throws -> TypedVirtualDelta<MosaicoChannelPayload>? {
        switch source {
        case .mounted(let logicalPath):
            return try await context.pollVirtualDelta(
                MosaicoChannelPayload.self,
                at: logicalPath,
                sinceCursor: sinceCursor,
                timeoutMs: timeoutMs
            )
        case .direct(let channel, let relay):
            let envelope = try await context.queryPlugin(
                pluginID: "mosaico",
                queryID: "poll_channel",
                params: DirectPollChannelParams(channel: channel, relay: relay, sinceCursor: sinceCursor),
                as: DirectPollEnvelope.self
            )
            guard envelope.changed, let payload = envelope.payload, let cursor = envelope.cursor else {
                return nil
            }
            return TypedVirtualDelta(payload: payload, cursor: cursor)
        }
    }

    static func invokeSessionAction(
        _ action: MosaicoResourceAction,
        at logicalPath: String,
        context: any PluginHostContext
    ) async -> (updated: MosaicoSessionPayload?, cursor: String?, error: String?) {
        do {
            let result = try await invokeMountedAction(
                action,
                at: logicalPath,
                returning: MosaicoSessionPayload.self,
                context: context
            )
            return (result.updated, result.cursor, nil)
        } catch {
            return (nil, nil, error.localizedDescription)
        }
    }

    static func invokeChannelAction(
        _ action: MosaicoResourceAction,
        source: MosaicoChannelSource,
        context: any PluginHostContext
    ) async -> (updated: MosaicoChannelPayload?, cursor: String?, error: String?) {
        do {
            let result: TypedPluginActionResult<MosaicoChannelPayload>
            switch source {
            case .mounted(let logicalPath):
                result = try await invokeMountedAction(
                    action,
                    at: logicalPath,
                    returning: MosaicoChannelPayload.self,
                    context: context
                )
            case .direct(let channel, let relay):
                switch action {
                case .reply(let target, let message):
                    result = try await context.invokePluginAction(
                        pluginID: "mosaico",
                        actionID: action.id,
                        params: DirectChannelReplyParams(
                            channel: channel,
                            relay: relay,
                            target: target,
                            message: message
                        ),
                        returning: MosaicoChannelPayload.self
                    )
                case .answer(let eventID, let answers):
                    result = try await context.invokePluginAction(
                        pluginID: "mosaico",
                        actionID: action.id,
                        params: DirectChannelAnswerParams(
                            channel: channel,
                            relay: relay,
                            questionEventID: eventID,
                            answers: answers
                        ),
                        returning: MosaicoChannelPayload.self
                    )
                }
            }
            return (result.updated, result.cursor, nil)
        } catch {
            return (nil, nil, error.localizedDescription)
        }
    }

    static func setNoteEnabled(
        _ enabled: Bool,
        at logicalPath: String,
        context: any PluginHostContext
    ) async throws {
        try await context.noteData.invokeNoteAction(
            for: logicalPath,
            pluginID: "mosaico",
            actionID: "set_enabled",
            payload: SetEnabledPayload(enabled: enabled),
            author: context.editor.currentUserName,
            role: "human"
        )
    }

    static func setNoteAgent(
        _ agent: String?,
        at logicalPath: String,
        context: any PluginHostContext
    ) async throws {
        try await context.noteData.invokeNoteAction(
            for: logicalPath,
            pluginID: "mosaico",
            actionID: "set_agent",
            payload: SetAgentPayload(agent: agent),
            author: context.editor.currentUserName,
            role: "human"
        )
    }

    static func sendHeadlessAction(
        at logicalPath: String,
        actionID: String,
        payload: [String: CommandValue],
        invocationContext: CommandValue?,
        context: any PluginHostContext
    ) async throws -> [String: CommandValue] {
        let value = try await context.noteData.invokeNoteAction(
            for: logicalPath,
            pluginID: "mosaico",
            actionID: actionID,
            payload: CommandValue.object(payload),
            author: "",
            role: "human",
            invocationContext: invocationContext,
            returning: CommandValue.self
        )
        guard case .object(let values) = value else {
            throw PluginTransportError.providerFailure("The action returned an invalid result.")
        }
        return values
    }

    private static func invokeMountedAction<Payload: Decodable & Sendable>(
        _ action: MosaicoResourceAction,
        at logicalPath: String,
        returning responseType: Payload.Type,
        context: any PluginHostContext
    ) async throws -> TypedPluginActionResult<Payload> {
        switch action {
        case .reply(let target, let message):
            return try await context.invokeVirtualAction(
                at: logicalPath,
                actionID: action.id,
                payload: ReplyPayload(target: target, message: message),
                returning: responseType
            )
        case .answer(let eventID, let answers):
            return try await context.invokeVirtualAction(
                at: logicalPath,
                actionID: action.id,
                payload: AnswerPayload(questionEventID: eventID, answers: answers),
                returning: responseType
            )
        }
    }
}
