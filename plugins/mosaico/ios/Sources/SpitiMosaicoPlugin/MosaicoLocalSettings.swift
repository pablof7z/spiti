import Foundation
import SpitiPluginKit

/// Device-local Mosaico settings (`relay` in `UserDefaults`; `nsec` read from shared `SpitiLocalStore`).
@MainActor
public final class MosaicoLocalSettingsStore: ObservableObject {
    public static let shared = MosaicoLocalSettingsStore()
    public static let didChangeNotification = SpitiLocalStore.didChangeNotification

    private static let relayDefaultsKey = "spiti.plugin.mosaico.relayURL"
    private let defaults: UserDefaults

    @Published public var relayURL: String
    @Published public private(set) var revision: Int = 0

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.relayURL = defaults.string(forKey: Self.relayDefaultsKey) ?? ""
    }

    public func saveRelayURL(_ raw: String, context: any PluginHostContext) throws {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let candidateJSON = try encodeConfigJSON(
            relay: trimmed,
            nsec: context.localStore.secret(forKey: SpitiLocalStore.Keys.nostrNsec)
        )
        // Validate in Rust before persisting locally.
        try context.setPluginLocalConfig(pluginID: "mosaico", configJSON: candidateJSON)
        relayURL = trimmed
        if trimmed.isEmpty {
            defaults.removeObject(forKey: Self.relayDefaultsKey)
        } else {
            defaults.set(trimmed, forKey: Self.relayDefaultsKey)
        }
        broadcastChange()
    }

    public func syncToRust(context: any PluginHostContext) throws {
        let json = try encodeConfigJSON(
            relay: relayURL,
            nsec: context.localStore.secret(forKey: SpitiLocalStore.Keys.nostrNsec)
        )
        try context.setPluginLocalConfig(pluginID: "mosaico", configJSON: json)
    }

    private func broadcastChange() {
        revision &+= 1
        NotificationCenter.default.post(name: Self.didChangeNotification, object: nil)
    }

    private func encodeConfigJSON(relay: String, nsec: String?) throws -> String {
        var payload: [String: String] = [:]
        let trimmedRelay = relay.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedRelay.isEmpty {
            payload["relay"] = trimmedRelay
        }
        if let nsec = nsec?.trimmingCharacters(in: .whitespacesAndNewlines), !nsec.isEmpty {
            payload["nsec"] = nsec
        }
        let data = try JSONSerialization.data(
            withJSONObject: payload,
            options: [.withoutEscapingSlashes]
        )
        return String(data: data, encoding: .utf8) ?? "{}"
    }
}
