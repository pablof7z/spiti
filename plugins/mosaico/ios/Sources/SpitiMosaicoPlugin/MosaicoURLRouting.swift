import Foundation
import SpitiPluginKit
import SwiftUI

/// Serializable pane descriptor payload for a `mosaico://<channel>/?agent=<handle>` pane.
public struct MosaicoChannelPanePayload: Codable, Equatable, Hashable, Sendable {
    public let channel: String?
    public let channelID: String?
    public let agent: String?
    public let agentKey: String?
    public let relay: String?

    public init(channel: String?, channelID: String? = nil, agent: String? = nil, agentKey: String? = nil, relay: String? = nil) {
        self.channel = channel
        self.channelID = channelID
        self.agent = agent
        self.agentKey = agentKey
        self.relay = relay
    }

    public func encodedJSON() -> String {
        guard let data = try? JSONEncoder().encode(self),
              let string = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return string
    }

    public static func decode(from json: String) -> MosaicoChannelPanePayload? {
        guard let data = json.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(MosaicoChannelPanePayload.self, from: data)
    }
}

/// Unified channel transport so `MosaicoChannelView` works identically whether opened
/// from a sidebar mount (`logicalPath`) or directly from a `mosaico://` URI pane without a mount.
public enum MosaicoChannelSource: Equatable, Hashable, Sendable {
    case mounted(logicalPath: String)
    case direct(channel: String, relay: String? = nil)

    public var identityKey: String {
        switch self {
        case .mounted(let path): return "mounted:\(path)"
        case .direct(let channel, let relay): return "direct:\(relay ?? ""):\(channel)"
        }
    }

    private func directParameters(channel: String, relay: String?) -> [String: Any] {
        var parameters: [String: Any] = ["channel": channel]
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
        case .direct(let channel, let relay):
            let paramsData = try JSONSerialization.data(withJSONObject: directParameters(channel: channel, relay: relay))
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
        case .direct(let channel, let relay):
            var body = directParameters(channel: channel, relay: relay)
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

    @MainActor
    public func sendReply(
        context: any PluginHostContext,
        target: String,
        message: String
    ) async -> (updated: MosaicoChannelPayload?, cursor: String?, error: String?) {
        do {
            switch self {
            case .mounted(let logicalPath):
                let body = try JSONSerialization.data(
                    withJSONObject: ["target": target, "message": message]
                )
                let json = String(data: body, encoding: .utf8) ?? "{}"
                let result = try await context.invokeVirtualAction(
                    at: logicalPath,
                    actionID: "send_to_session",
                    payloadJSON: json
                )
                let updated = result.updatedPayload.flatMap {
                    try? JSONDecoder().decode(MosaicoChannelPayload.self, from: $0.bytes)
                }
                return (updated, result.updatedPayload?.cursor, result.ok ? nil : (result.message ?? "Send failed"))
            case .direct(let channel, let relay):
                var params = directParameters(channel: channel, relay: relay)
                params["target"] = target
                params["message"] = message
                let body = try JSONSerialization.data(withJSONObject: params)
                let json = String(data: body, encoding: .utf8) ?? "{}"
                let result = try await context.invokePluginAction(
                    pluginID: "mosaico",
                    actionID: "send_channel_message",
                    paramsJSON: json
                )
                let envelope = result.payloadJSON.data(using: .utf8).flatMap {
                    try? JSONDecoder().decode(DirectActionPayloadEnvelope.self, from: $0)
                }
                return (envelope?.payload, envelope?.cursor, result.ok ? nil : (result.message ?? "Send failed"))
            }
        } catch {
            return (nil, nil, error.localizedDescription)
        }
    }

    @MainActor
    public func answerQuestion(
        context: any PluginHostContext,
        questionEventID: String,
        answers: [MosaicoQuestionAnswer]
    ) async -> (updated: MosaicoChannelPayload?, cursor: String?, error: String?) {
        let encodedAnswers = answers.map { ans -> [String: Any] in
            ["question_id": ans.questionId, "values": ans.values]
        }
        do {
            switch self {
            case .mounted(let logicalPath):
                let body = try JSONSerialization.data(
                    withJSONObject: [
                        "question_event_id": questionEventID,
                        "answers": encodedAnswers,
                    ]
                )
                let json = String(data: body, encoding: .utf8) ?? "{}"
                let result = try await context.invokeVirtualAction(
                    at: logicalPath,
                    actionID: "answer_question",
                    payloadJSON: json
                )
                let updated = result.updatedPayload.flatMap {
                    try? JSONDecoder().decode(MosaicoChannelPayload.self, from: $0.bytes)
                }
                return (updated, result.updatedPayload?.cursor, result.ok ? nil : (result.message ?? "Could not submit answer"))
            case .direct(let channel, let relay):
                var params = directParameters(channel: channel, relay: relay)
                params["question_event_id"] = questionEventID
                params["answers"] = encodedAnswers
                let body = try JSONSerialization.data(withJSONObject: params)
                let json = String(data: body, encoding: .utf8) ?? "{}"
                let result = try await context.invokePluginAction(
                    pluginID: "mosaico",
                    actionID: "answer_channel_question",
                    paramsJSON: json
                )
                let envelope = result.payloadJSON.data(using: .utf8).flatMap {
                    try? JSONDecoder().decode(DirectActionPayloadEnvelope.self, from: $0)
                }
                return (envelope?.payload, envelope?.cursor, result.ok ? nil : (result.message ?? "Could not submit answer"))
            }
        } catch {
            return (nil, nil, error.localizedDescription)
        }
    }
}

/// Pure parser for `mosaico://<channel>[/<subchannel>][/?agent=<handle>]` (and triple-slash form).
public enum MosaicoURLParser {
    public static let scheme = "mosaico"
    public static let channelPaneKind = "channel"

    public static func parseChannelURL(_ url: URL) -> MosaicoChannelPanePayload? {
        guard url.scheme?.lowercased() == scheme else { return nil }
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return nil
        }

        var segments: [String] = []
        if let host = components.host, !host.isEmpty {
            segments.append(host)
        }
        let pathSegments = components.path
            .split(separator: "/")
            .map(String.init)
            .filter { !$0.isEmpty }
        segments.append(contentsOf: pathSegments)

        let cleanedSegments = segments
            .map { seg in
                var s = seg.trimmingCharacters(in: .whitespacesAndNewlines)
                while s.hasPrefix("#") { s.removeFirst() }
                return s
            }
            .filter { !$0.isEmpty }

        let channel = cleanedSegments.isEmpty ? nil : cleanedSegments.joined(separator: "/")
        let channelID = components.queryItems?.first(where: { $0.name == "channel_id" })?.value
        guard channel != nil || channelID?.isEmpty == false else { return nil }

        let rawAgent = components.queryItems?
            .first(where: { $0.name.lowercased() == "agent" })?
            .value
        let normalizedAgent: String? = rawAgent.flatMap { raw in
            var norm = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            while norm.hasPrefix("@") { norm.removeFirst() }
            norm = norm.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return norm.isEmpty ? nil : norm
        }

        let agentKey = components.queryItems?.first(where: { $0.name == "agent_key" })?.value
        let relay = components.queryItems?.first(where: { $0.name == "relay" })?.value
        if let relay {
            guard let relayURL = URLComponents(string: relay),
                  let scheme = relayURL.scheme?.lowercased(), ["ws", "wss"].contains(scheme),
                  relayURL.host?.isEmpty == false else { return nil }
        }
        return MosaicoChannelPanePayload(
            channel: channel, channelID: channelID, agent: normalizedAgent, agentKey: agentKey, relay: relay
        )
    }
}

extension MosaicoUIPlugin: PluginURLHandling, PluginPaneProviding {
    public func resolveURL(_ url: URL) -> PluginURLResolution {
        guard url.scheme?.lowercased() == MosaicoURLParser.scheme else {
            return .unhandled
        }
        guard let payload = MosaicoURLParser.parseChannelURL(url) else {
            return .invalid
        }
        let title = payload.channel.map { "#\($0)" } ?? String(localized: "Mosaico Channel")
        let descriptor = PluginPaneDescriptor(
            pluginID: pluginID,
            paneKind: MosaicoURLParser.channelPaneKind,
            payloadJSON: payload.encodedJSON(),
            title: title,
            systemImage: "number"
        )
        return .pane(
            PluginURLPane(
                descriptor: descriptor,
                actionTitle: String(localized: "Open Mosaico Channel"),
                dispositionSupport: .allPaneTargets(default: .currentPane)
            )
        )
    }

    public func makePaneView(
        paneID: UUID,
        descriptor: PluginPaneDescriptor,
        isActive: Bool,
        context: any PluginHostContext
    ) -> AnyView? {
        guard descriptor.pluginID == pluginID,
              descriptor.paneKind == MosaicoURLParser.channelPaneKind else {
            return nil
        }
        guard let payload = MosaicoChannelPanePayload.decode(from: descriptor.payloadJSON),
              let channel = payload.channelID ?? payload.channel else {
            return AnyView(
                ContentUnavailableView(
                    "Invalid Mosaico Link",
                    systemImage: "exclamationmark.triangle",
                    description: Text("This pane is missing a valid Mosaico channel.")
                )
            )
        }
        return AnyView(
            MosaicoChannelView(
                source: .direct(channel: channel, relay: payload.relay),
                context: context,
                initialTargetHandle: payload.agent,
                initialTargetKey: payload.agentKey
            )
        )
    }

    public func panePresentation(
        paneID: UUID,
        descriptor: PluginPaneDescriptor,
        context: any PluginHostContext
    ) -> PluginPanePresentation {
        let payload = MosaicoChannelPanePayload.decode(from: descriptor.payloadJSON)
        let subtitle = payload?.agent.map { "@\($0)" }
        return PluginPanePresentation(
            subtitle: subtitle,
            icon: .systemSymbol("number")
        )
    }
}
