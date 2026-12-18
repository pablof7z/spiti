import Foundation
import Security
import SpitiPluginKit

public enum MosaicoKeychainError: LocalizedError {
    case osStatus(OSStatus)

    public var errorDescription: String? {
        if case .osStatus(let status) = self {
            return "Keychain error (\(status))."
        }
        return "Keychain error."
    }
}

/// Device-local Keychain storage for the Mosaico operator signing key (`nsec`).
/// Never synced in Loro `.settings.json` and never leaves this device.
public enum MosaicoKeychainStore {
    private static let service = "app.pfer.spiti.plugin.mosaico"
    private static let account = "operator-nsec"

    public static func loadNsec() -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess, let data = item as? Data else {
            return nil
        }
        let value = String(data: data, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return (value?.isEmpty == false) ? value : nil
    }

    /// Updates the Keychain item in place when it already exists, falling back to
    /// `SecItemAdd` only on `errSecItemNotFound`, so a failed write never deletes
    /// an existing key.
    public static func saveNsec(_ nsec: String) throws {
        let trimmed = nsec.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let data = trimmed.data(using: .utf8) else {
            try deleteNsec()
            return
        }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        let update: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        let updateStatus = SecItemUpdate(query as CFDictionary, update as CFDictionary)
        if updateStatus == errSecSuccess {
            return
        }
        if updateStatus != errSecItemNotFound {
            throw MosaicoKeychainError.osStatus(updateStatus)
        }
        var attributes = query
        attributes[kSecValueData as String] = data
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let addStatus = SecItemAdd(attributes as CFDictionary, nil)
        guard addStatus == errSecSuccess else {
            throw MosaicoKeychainError.osStatus(addStatus)
        }
    }

    public static func deleteNsec() throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw MosaicoKeychainError.osStatus(status)
        }
    }
}

/// Device-local Mosaico settings (`relay` in `UserDefaults`, `nsec` in Apple Keychain).
@MainActor
public final class MosaicoLocalSettingsStore: ObservableObject {
    public static let shared = MosaicoLocalSettingsStore()
    public static let didChangeNotification = Notification.Name("SpitiPluginLocalConfigDidChange")

    private static let relayDefaultsKey = "spiti.plugin.mosaico.relayURL"
    private let defaults: UserDefaults

    @Published public var relayURL: String
    @Published public private(set) var hasStoredNsec: Bool
    @Published public private(set) var revision: Int = 0

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.relayURL = defaults.string(forKey: Self.relayDefaultsKey) ?? ""
        self.hasStoredNsec = MosaicoKeychainStore.loadNsec() != nil
    }

    public func saveRelayURL(_ raw: String, context: any PluginHostContext) throws {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let candidateJSON = try encodeConfigJSON(
            relay: trimmed,
            nsec: MosaicoKeychainStore.loadNsec()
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

    public func saveNsec(_ raw: String, context: any PluginHostContext) throws {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        // Validate nsec in Rust before touching Keychain.
        let candidateJSON = try encodeConfigJSON(relay: relayURL, nsec: trimmed)
        try context.setPluginLocalConfig(pluginID: "mosaico", configJSON: candidateJSON)
        do {
            try MosaicoKeychainStore.saveNsec(trimmed)
        } catch {
            // Roll back Rust in-memory config to the last actually persisted Keychain state.
            try? syncToRust(context: context)
            throw error
        }
        hasStoredNsec = MosaicoKeychainStore.loadNsec() != nil
        broadcastChange()
    }

    public func clearNsec(context: any PluginHostContext) throws {
        try MosaicoKeychainStore.deleteNsec()
        hasStoredNsec = false
        try syncToRust(context: context)
        broadcastChange()
    }

    public func syncToRust(context: any PluginHostContext) throws {
        let json = try encodeConfigJSON(
            relay: relayURL,
            nsec: MosaicoKeychainStore.loadNsec()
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
