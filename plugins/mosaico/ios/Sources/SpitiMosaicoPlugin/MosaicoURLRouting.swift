import Foundation
import SpitiPluginKit
import SwiftUI

/// Serializable pane descriptor payload for a `mosaico://<channel>/?agent=<handle>` pane.
public struct MosaicoChannelPanePayload: Codable, Equatable, Hashable, Sendable {
    public let channel: String?
    public let agent: String?
    public let routeReference: String?
    public let relay: String?

    public init(channel: String?, agent: String? = nil, routeReference: String? = nil, relay: String? = nil) {
        self.channel = channel
        self.agent = agent
        self.routeReference = routeReference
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

private struct MosaicoRouteCoordinates: Decodable {
    let version: Int
    let groupID: String?
    let agentKey: String?

    enum CodingKeys: String, CodingKey {
        case version
        case groupID = "group_id"
        case agentKey = "agent_key"
    }

    static func decode(_ reference: String?) -> MosaicoRouteCoordinates? {
        guard let reference else { return nil }
        let base64 = reference.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        let padding = (4 - base64.utf8.count % 4) % 4
        guard let bytes = Data(base64Encoded: base64 + String(repeating: "=", count: padding)),
              let route = try? JSONDecoder().decode(Self.self, from: bytes), route.version == 1 else { return nil }
        return route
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
        let routeReference = components.queryItems?.first(where: { $0.name == "route" })?.value
        let coordinates = MosaicoRouteCoordinates.decode(routeReference)
        guard routeReference == nil || coordinates != nil,
              channel != nil || coordinates?.groupID?.isEmpty == false else { return nil }

        let rawAgent = components.queryItems?
            .first(where: { $0.name.lowercased() == "agent" })?
            .value
        let normalizedAgent: String? = rawAgent.flatMap { raw in
            var norm = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            while norm.hasPrefix("@") { norm.removeFirst() }
            norm = norm.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return norm.isEmpty ? nil : norm
        }

        let relay = components.queryItems?.first(where: { $0.name == "relay" })?.value
        if let relay {
            guard let relayURL = URLComponents(string: relay),
                  let scheme = relayURL.scheme?.lowercased(), ["ws", "wss"].contains(scheme),
                  relayURL.host?.isEmpty == false else { return nil }
        }
        return MosaicoChannelPanePayload(
            channel: channel, agent: normalizedAgent, routeReference: routeReference, relay: relay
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
        let payload = MosaicoChannelPanePayload.decode(from: descriptor.payloadJSON)
        let coordinates = MosaicoRouteCoordinates.decode(payload?.routeReference)
        guard let payload, coordinates?.groupID != nil || payload.channel != nil else {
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
                source: .direct(channel: payload.channel, relay: payload.relay, groupID: coordinates?.groupID),
                context: context,
                initialTargetHandle: payload.agent,
                initialTargetKey: coordinates?.agentKey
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
