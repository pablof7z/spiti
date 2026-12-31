import Foundation
import SpitiExtensionPoints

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

/// Typed resource, streaming, virtual action, and note-binding client for the Mosaico module.
@MainActor
enum MosaicoResourceClient {
    static func readRoster(
        at logicalPath: String,
        runtime: MosaicoRuntime
    ) async throws -> MosaicoRosterPayload {
        try await runtime.requireClient().readRoster(at: logicalPath)
    }

    static func readRosters(
        mounts: [MountPoint],
        runtime: MosaicoRuntime
    ) async -> [MosaicoRosterPayload] {
        guard let client = runtime.client else { return [] }
        var rosters: [MosaicoRosterPayload] = []
        rosters.reserveCapacity(mounts.count)
        for mount in mounts {
            guard !Task.isCancelled else { break }
            if let roster = try? await client.readRoster(at: mount.logicalPath) {
                rosters.append(roster)
            }
        }
        return rosters
    }

    static func readSession(
        at logicalPath: String,
        runtime: MosaicoRuntime
    ) async throws -> MosaicoSessionResource {
        try await runtime.requireClient().readSession(at: logicalPath)
    }

    static func subscribeSession(
        logicalPath: String,
        runtime: MosaicoRuntime
    ) -> AsyncThrowingStream<UInt64, Error> {
        guard let client = runtime.client else {
            return AsyncThrowingStream { $0.finish() }
        }
        return client.subscribeVirtualPath(logicalPath)
    }

    static func readChannel(
        source: MosaicoChannelSource,
        runtime: MosaicoRuntime
    ) async throws -> MosaicoChannelResource {
        let client = try runtime.requireClient()
        switch source {
        case .mounted(let logicalPath):
            return try await client.readChannelMounted(at: logicalPath)
        case .direct(let channel, let relay):
            return try await client.readChannelDirect(channel: channel, relay: relay)
        }
    }

    static func readChannelDelta(
        source: MosaicoChannelSource,
        existing: MosaicoChannelPayload,
        runtime: MosaicoRuntime
    ) async throws -> MosaicoChannelResource {
        guard case .direct(let channel, let relay) = source,
              let maxTimestamp = existing.messages.map(\.createdAt).max(),
              maxTimestamp > 0 else {
            return try await readChannel(source: source, runtime: runtime)
        }
        let delta = try await runtime.requireClient().readChannelDeltaDirect(
            channel: channel,
            relay: relay,
            sinceCreatedAt: maxTimestamp
        )
        let merged = Self.mergeChannelDelta(existing: existing, delta: delta.payload)
        return MosaicoChannelResource(payload: merged, cursor: delta.cursor)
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
        runtime: MosaicoRuntime
    ) -> AsyncThrowingStream<UInt64, Error> {
        guard let client = runtime.client else {
            return AsyncThrowingStream { $0.finish() }
        }
        switch source {
        case .mounted(let logicalPath):
            return client.subscribeVirtualPath(logicalPath)
        case .direct(let channel, let relay):
            return client.subscribeChannelDirect(channel: channel, relay: relay)
        }
    }

    static func invokeSessionAction(
        _ action: MosaicoResourceAction,
        at logicalPath: String,
        runtime: MosaicoRuntime
    ) async -> (updated: MosaicoSessionPayload?, cursor: String?, error: String?) {
        do {
            let client = try runtime.requireClient()
            let result: MosaicoSessionActionResult
            switch action {
            case .reply(let target, let message):
                result = try await client.sendSessionReply(at: logicalPath, target: target, message: message)
            case .answer(let eventID, let answers):
                result = try await client.answerSessionQuestion(at: logicalPath, questionEventID: eventID, answers: answers)
            }
            return (result.updated, result.cursor, nil)
        } catch {
            return (nil, nil, error.localizedDescription)
        }
    }

    static func invokeChannelAction(
        _ action: MosaicoResourceAction,
        source: MosaicoChannelSource,
        runtime: MosaicoRuntime
    ) async -> (updated: MosaicoChannelPayload?, cursor: String?, error: String?) {
        do {
            let client = try runtime.requireClient()
            let result: MosaicoChannelActionResult
            switch source {
            case .mounted(let logicalPath):
                switch action {
                case .reply(let target, let message):
                    result = try await client.sendChannelReplyMounted(at: logicalPath, target: target, message: message)
                case .answer(let eventID, let answers):
                    result = try await client.answerChannelQuestionMounted(at: logicalPath, questionEventID: eventID, answers: answers)
                }
            case .direct(let channel, let relay):
                switch action {
                case .reply(let target, let message):
                    result = try await client.sendChannelReplyDirect(channel: channel, relay: relay, target: target, message: message)
                case .answer(let eventID, let answers):
                    result = try await client.answerChannelQuestionDirect(channel: channel, relay: relay, questionEventID: eventID, answers: answers)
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
        runtime: MosaicoRuntime
    ) async throws {
        try await runtime.requireClient().setNoteEnabled(
            enabled,
            at: logicalPath,
            author: runtime.services.editor.currentUserName
        )
    }

    static func setNoteAgent(
        _ agent: String?,
        at logicalPath: String,
        runtime: MosaicoRuntime
    ) async throws {
        try await runtime.requireClient().setNoteAgent(
            agent,
            at: logicalPath,
            author: runtime.services.editor.currentUserName
        )
    }

    static func sendHeadlessAction(
        at logicalPath: String,
        actionID: String,
        payload: [String: CommandValue],
        invocationContext: CommandValue?,
        runtime: MosaicoRuntime
    ) async throws -> [String: CommandValue] {
        try await runtime.requireClient().sendHeadlessAction(
            at: logicalPath,
            actionID: actionID,
            payload: payload,
            invocationContext: invocationContext
        )
    }
}
