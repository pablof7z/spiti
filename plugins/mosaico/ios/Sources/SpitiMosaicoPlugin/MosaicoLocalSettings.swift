import Foundation
import SpitiExtensionPoints

/// Syncs shared device-local Nostr settings (`relay` and `nsec` from `SpitiLocalStore`) into the Mosaico Rust client.
@MainActor
public final class MosaicoLocalSettingsStore: ObservableObject {
    public static let shared = MosaicoLocalSettingsStore()
    public static let didChangeNotification = SpitiLocalStore.didChangeNotification

    @Published public private(set) var revision: Int = 0

    public init() {}

    public func syncToRust(runtime: MosaicoRuntime) throws {
        guard let client = runtime.client else { return }
        let localStore = runtime.services.store.localStore
        let rawRelay = localStore.string(forKey: SpitiLocalStore.Keys.nostrRelay)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let rawNsec = localStore.secret(forKey: SpitiLocalStore.Keys.nostrNsec)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        try client.updateLocalConfig(
            relay: rawRelay?.isEmpty == false ? rawRelay : nil,
            nsec: rawNsec?.isEmpty == false ? rawNsec : nil
        )
        revision &+= 1
        runtime.services.workspace.invalidateVirtualMounts(for: "mosaico")
    }
}
