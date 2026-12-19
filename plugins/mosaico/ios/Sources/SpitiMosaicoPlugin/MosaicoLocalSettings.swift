import Foundation
import SpitiPluginKit

/// Syncs shared device-local Nostr settings (`relay` and `nsec` from `SpitiLocalStore`) into the Mosaico Rust provider.
@MainActor
public final class MosaicoLocalSettingsStore: ObservableObject {
    public static let shared = MosaicoLocalSettingsStore()
    public static let didChangeNotification = SpitiLocalStore.didChangeNotification

    @Published public private(set) var revision: Int = 0

    public init() {}

    public func syncToRust(context: any PluginHostContext) throws {
        let json = try encodeConfigJSON(
            relay: context.localStore.string(forKey: SpitiLocalStore.Keys.nostrRelay),
            nsec: context.localStore.secret(forKey: SpitiLocalStore.Keys.nostrNsec)
        )
        try context.setPluginLocalConfig(pluginID: "mosaico", configJSON: json)
        revision &+= 1
    }

    private func encodeConfigJSON(relay: String?, nsec: String?) throws -> String {
        var payload: [String: String] = [:]
        if let relay = relay?.trimmingCharacters(in: .whitespacesAndNewlines), !relay.isEmpty {
            payload["relay"] = relay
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
