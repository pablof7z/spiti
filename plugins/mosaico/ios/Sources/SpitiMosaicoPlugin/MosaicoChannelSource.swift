import Foundation
import SpitiPluginKit

/// Unified channel transport so `MosaicoChannelView` works identically whether opened
/// from a sidebar mount (`logicalPath`) or directly from a `mosaico://` URI pane without a mount.
public enum MosaicoChannelSource: Equatable, Hashable, Sendable {
    case mounted(logicalPath: String)
    case direct(channel: String?, relay: String? = nil, groupID: String? = nil)

    public var identityKey: String {
        switch self {
        case .mounted(let path): return "mounted:\(path)"
        case .direct(let channel, let relay, let groupID):
            return "direct:\(relay ?? ""):\(channel ?? ""):\(groupID ?? "")"
        }
    }

    private func directParameters(channel: String?, relay: String?, groupID: String?) -> [String: Any] {
        var parameters: [String: Any] = [:]
        parameters["channel"] = channel
        parameters["channel_id"] = groupID
        parameters["relay"] = relay
        return parameters
    }

    private struct DirectReadEnvelope: Decodable {
        let cursor: String?
        let payload: MosaicoChannelPayload
    }

    private struct DirectPollEnvelope: Decodable {
        let changed: Bool
        let cursor: String?
        let payload: MosaicoChannelPayload?
    }

    private struct DirectActionPayloadEnvelope: Decodable {
        let cursor: String?
        let payload: MosaicoChannelPayload?
    }

    @MainActor
    public func read(
        context: any PluginHostContext
    ) async throws -> (payload: MosaicoChannelPayload, cursor: String?) {
        switch self {
        case .mounted(let logicalPath):
            let artifact = try await context.readVirtualResource(at: logicalPath)
            let decoded = try JSONDecoder().decode(MosaicoChannelPayload.self, from: artifact.bytes)
            return (decoded, artifact.cursor)
        case .direct(let channel, let relay, let groupID):
            let paramsData = try JSONSerialization.data(withJSONObject: directParameters(channel: channel, relay: relay, groupID: groupID))
            let paramsJSON = String(data: paramsData, encoding: .utf8) ?? "{}"
            let bytes = try await context.queryPlugin(
                pluginID: "mosaico",
                queryID: "read_channel",
                paramsJSON: paramsJSON
            )
            let envelope = try JSONDecoder().decode(DirectReadEnvelope.self, from: bytes)
            return (envelope.payload, envelope.cursor)
        }
    }

    @MainActor
    public func poll(
        context: any PluginHostContext,
        sinceCursor: String?
    ) async throws -> (payload: MosaicoChannelPayload, cursor: String)? {
        switch self {
        case .mounted(let logicalPath):
            guard let delta = try await context.pollVirtualDelta(
                at: logicalPath,
                sinceCursor: sinceCursor,
                timeoutMs: 25_000
            ),
            let bytes = delta.payload?.bytes,
            let decoded = try? JSONDecoder().decode(MosaicoChannelPayload.self, from: bytes) else {
                return nil
            }
            return (decoded, delta.cursor)
        case .direct(let channel, let relay, let groupID):
            var body = directParameters(channel: channel, relay: relay, groupID: groupID)
            if let sinceCursor {
                body["since_cursor"] = sinceCursor
            }
            let paramsData = try JSONSerialization.data(withJSONObject: body)
            let paramsJSON = String(data: paramsData, encoding: .utf8) ?? "{}"
            let bytes = try await context.queryPlugin(
                pluginID: "mosaico",
                queryID: "poll_channel",
                paramsJSON: paramsJSON
            )
            let envelope = try JSONDecoder().decode(DirectPollEnvelope.self, from: bytes)
            guard envelope.changed,
                  let decoded = envelope.payload,
                  let cursor = envelope.cursor else {
                return nil
            }
            return (decoded, cursor)
        }
    }

    private struct Reply: Encodable {
        let target: String
        let message: String
    }

    @MainActor
    public func sendReply(
        context: any PluginHostContext,
        target: String,
        message: String
    ) async -> (updated: MosaicoChannelPayload?, cursor: String?, error: String?) {
        await invoke(
            context: context,
            mountedAction: "send_to_session",
            directAction: "send_channel_message",
            body: Reply(target: target, message: message),
            failure: "Send failed"
        )
    }

    @MainActor
    public func answerQuestion(
        context: any PluginHostContext,
        questionEventID: String,
        answers: [MosaicoQuestionAnswer]
    ) async -> (updated: MosaicoChannelPayload?, cursor: String?, error: String?) {
        await invoke(
            context: context,
            mountedAction: "answer_question",
            directAction: "answer_channel_question",
            body: MosaicoDeltaPoller.AnswerQuestionRequestBody(question_event_id: questionEventID, answers: answers),
            failure: "Could not submit answer"
        )
    }

    @MainActor
    private func invoke(
        context: any PluginHostContext,
        mountedAction: String,
        directAction: String,
        body: some Encodable,
        failure: String
    ) async -> (updated: MosaicoChannelPayload?, cursor: String?, error: String?) {
        do {
            let encoded = try JSONEncoder().encode(body)
            switch self {
            case .mounted(let logicalPath):
                let result = try await context.invokeVirtualAction(
                    at: logicalPath,
                    actionID: mountedAction,
                    payloadJSON: String(decoding: encoded, as: UTF8.self)
                )
                let updated = result.updatedPayload.flatMap {
                    try? JSONDecoder().decode(MosaicoChannelPayload.self, from: $0.bytes)
                }
                return (updated, result.updatedPayload?.cursor, result.ok ? nil : (result.message ?? failure))
            case .direct(let channel, let relay, let groupID):
                var params = directParameters(channel: channel, relay: relay, groupID: groupID)
                let arguments = try JSONSerialization.jsonObject(with: encoded) as? [String: Any] ?? [:]
                params.merge(arguments) { routeValue, _ in routeValue }
                let json = String(decoding: try JSONSerialization.data(withJSONObject: params), as: UTF8.self)
                let result = try await context.invokePluginAction(
                    pluginID: "mosaico",
                    actionID: directAction,
                    paramsJSON: json
                )
                let envelope = try? JSONDecoder().decode(DirectActionPayloadEnvelope.self, from: Data(result.payloadJSON.utf8))
                return (envelope?.payload, envelope?.cursor, result.ok ? nil : (result.message ?? failure))
            }
        } catch {
            return (nil, nil, error.localizedDescription)
        }
    }
}
