import Foundation
import SpitiExtensionPoints
import SwiftUI

/// Serializable pane descriptor payload for a `mosaico://<channel>/?agent=<handle>` pane.
public struct MosaicoChannelPanePayload: PanePayload {
    public static let paneKind = "mosaico.channel"

    public let channel: String
    public let agent: String?
    public let relay: String?

    public init(channel: String, agent: String? = nil, relay: String? = nil) {
        self.channel = channel
        self.agent = agent
        self.relay = relay
    }
}

/// Pure parser for canonical `mosaico://<channel>[/<subchannel>][/?agent=<handle>&relay=<wss>]`.
public enum MosaicoURLParser {
    public static let scheme = "mosaico"
    public static let channelPaneKind = "mosaico.channel"

    public static func parseChannelURL(_ url: URL) -> MosaicoChannelPanePayload? {
        guard url.scheme?.lowercased() == scheme else { return nil }
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return nil
        }

        // Strict canonical form: non-empty host carries the root channel (reject `mosaico:///`).
        guard let rawHost = components.host, !rawHost.isEmpty else {
            return nil
        }
        var segments: [String] = [rawHost]
        let pathSegments = components.path
            .split(separator: "/")
            .map(String.init)
            .filter { !$0.isEmpty }
        segments.append(contentsOf: pathSegments)

        let cleanedSegments = segments
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard cleanedSegments.allSatisfy({ !$0.isEmpty && !$0.hasPrefix("#") }) else {
            return nil
        }
        let channel = cleanedSegments.joined(separator: "/")

        let rawAgent = components.queryItems?
            .first(where: { $0.name.lowercased() == "agent" })?
            .value
        let normalizedAgent = rawAgent.map(MosaicoModule.normalizeAgentHandle).flatMap {
            $0.isEmpty ? nil : $0
        }

        let relay = components.queryItems?.first(where: { $0.name == "relay" })?.value
        if let relay {
            guard let relayURL = URLComponents(string: relay),
                  let scheme = relayURL.scheme?.lowercased(), ["ws", "wss"].contains(scheme),
                  relayURL.host?.isEmpty == false else { return nil }
        }
        return MosaicoChannelPanePayload(
            channel: channel, agent: normalizedAgent, relay: relay
        )
    }
}

extension MosaicoController {
    func resolveURL(_ url: URL) -> URLResolution {
        guard url.scheme?.lowercased() == MosaicoURLParser.scheme else {
            return .unhandled
        }
        guard let payload = MosaicoURLParser.parseChannelURL(url) else {
            return .invalid
        }
        let title = "#\(payload.channel)"
        guard let descriptor = try? PaneDescriptor(
            payload: payload,
            title: title,
            systemImage: "number"
        ) else {
            return .invalid
        }
        return .pane(
            descriptor: descriptor,
            actionTitle: String(localized: "Open Mosaico Channel"),
            capabilities: .allPaneTargets(default: .currentPane)
        )
    }

    func makePaneView(
        payload: MosaicoChannelPanePayload,
        context: PaneContext<MosaicoChannelPanePayload>
    ) -> AnyView {
        AnyView(
            MosaicoChannelView(
                source: .direct(channel: payload.channel, relay: payload.relay),
                runtime: runtime,
                initialTargetHandle: payload.agent
            )
        )
    }

    func panePresentation(payload: MosaicoChannelPanePayload) -> PanePresentation {
        PanePresentation(
            subtitle: payload.agent.map { "@\($0)" },
            icon: .systemSymbol("number")
        )
    }
}
