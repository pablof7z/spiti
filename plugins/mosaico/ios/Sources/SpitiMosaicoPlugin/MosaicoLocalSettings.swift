import Foundation
import SpitiPluginKit

/// Syncs shared device-local Nostr settings (`relay` and `nsec` from `SpitiLocalStore`) into the Mosaico Rust provider.
@MainActor
public final class MosaicoLocalSettingsStore: ObservableObject {
    public static let shared = MosaicoLocalSettingsStore()
    public static let didChangeNotification = SpitiLocalStore.didChangeNotification

    @Published public private(set) var revision: Int = 0

    private struct LocalConfigPayload: Encodable, Sendable {
        let relay: String?
        let nsec: String?
    }

    public init() {}

    public func syncToRust(context: any PluginHostContext) throws {
        let rawRelay = context.localStore.string(forKey: SpitiLocalStore.Keys.nostrRelay)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let rawNsec = context.localStore.secret(forKey: SpitiLocalStore.Keys.nostrNsec)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let config = LocalConfigPayload(
            relay: rawRelay?.isEmpty == false ? rawRelay : nil,
            nsec: rawNsec?.isEmpty == false ? rawNsec : nil
        )
        try context.setPluginLocalConfig(config, for: "mosaico")
        revision &+= 1
    }
}
