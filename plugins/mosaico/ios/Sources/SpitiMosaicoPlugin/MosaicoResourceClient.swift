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

/// Typed resource, streaming, virtual action, and note-binding client for the Mosaico plugin.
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

    private struct DirectReadChannelDeltaParams: Encodable, Sendable {
        let channel: String
        let relay: String?
        let sinceCreatedAt: UInt64

        enum CodingKeys: String, CodingKey {
            case channel, relay
            case sinceCreatedAt = "since_created_at"
        }
    }

    private struct DirectConversationStreamParams: Encodable, Sendable {
        let channel: String
        let relay: String?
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

    static func subscribeSession(
        logicalPath: String,
        context: any PluginHostContext
    ) -> AsyncThrowingStream<UInt64, Error> {
        context.subscribeVirtualStream(at: logicalPath)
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

    static func readChannelDelta(
        source: MosaicoChannelSource,
        existing: MosaicoChannelPayload,
        context: any PluginHostContext
    ) async throws -> TypedVirtualResource<MosaicoChannelPayload> {
        guard case .direct(let channel, let relay) = source,
              let maxTimestamp = existing.messages.map(\.createdAt).max(),
              maxTimestamp > 0 else {
            return try await readChannel(source: source, context: context)
        }
        let envelope = try await context.queryPlugin(
            pluginID: "mosaico",
            queryID: "read_channel_delta",
            params: DirectReadChannelDeltaParams(
                channel: channel,
                relay: relay,
                sinceCreatedAt: maxTimestamp
            ),
            as: DirectReadEnvelope.self
        )
        let merged = Self.mergeChannelDelta(existing: existing, delta: envelope.payload)
        return TypedVirtualResource(payload: merged, cursor: envelope.cursor)
    }

    static func mergeChannelDelta(
        existing: MosaicoChannelPayload,
        delta: MosaicoChannelPayload
    ) -> MosaicoChannelPayload {
        var messages = existing.messages
        var indexByID: [String: Int] = Dictionary(
            uniqueKeysWithValues: messages.enumerated().map { ($0.element.id, $0.offset) }
        )
        for incoming in delta.messages {
            if let existingIdx = indexByID[incoming.id] {
                messages[existingIdx] = incoming
            } else {
                indexByID[incoming.id] = messages.count
                messages.append(incoming)
            }
        }
        messages.sort { lhs, rhs in
            if lhs.createdAt != rhs.createdAt {
                return lhs.createdAt < rhs.createdAt
            }
            return lhs.id < rhs.id
        }
        return MosaicoChannelPayload(
            channel: delta.channel.isEmpty ? existing.channel : delta.channel,
            about: delta.about,
            onlineAgents: delta.onlineAgents,
            messages: messages
        )
    }

    static func subscribeChannel(
        source: MosaicoChannelSource,
        context: any PluginHostContext
    ) -> AsyncThrowingStream<UInt64, Error> {
        switch source {
        case .mounted(let logicalPath):
            return context.subscribeVirtualStream(at: logicalPath)
        case .direct(let channel, let relay):
            return context.subscribePluginStream(
                pluginID: "mosaico",
                streamID: "conversation",
                params: DirectConversationStreamParams(channel: channel, relay: relay)
            )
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
