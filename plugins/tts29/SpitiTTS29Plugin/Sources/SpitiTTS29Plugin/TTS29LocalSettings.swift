import Foundation
import Security
import SpitiPluginKit

/// Device-local TTS29 connection & signing settings (never synced in `.settings.json`).
@MainActor
public final class TTS29LocalSettingsStore: ObservableObject {
    public static let shared = TTS29LocalSettingsStore()

    private enum Keys {
        static let relay = "spiti.tts29.relay"
        static let groupID = "spiti.tts29.groupID"
        static let blossomURLs = "spiti.tts29.blossomURLs"
        static let keychainService = "app.pfer.spiti.tts29"
        static let keychainAccount = "nsec"
    }

    @Published public var relayURL: String
    @Published public var groupID: String
    @Published public var blossomURLsText: String
    @Published public private(set) var hasSigningKey: Bool

    private init() {
        let defaults = UserDefaults.standard
        self.relayURL = defaults.string(forKey: Keys.relay) ?? ""
        self.groupID = defaults.string(forKey: Keys.groupID) ?? ""
        self.blossomURLsText = defaults.string(forKey: Keys.blossomURLs) ?? ""
        self.hasSigningKey = Self.readKeychainNsec() != nil
    }

    public var parsedBlossomURLs: [String] {
        blossomURLsText
            .split(whereSeparator: { $0 == "\n" || $0 == "," })
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    public func save(
        relayURL: String,
        groupID: String,
        blossomURLsText: String,
        newNsec: String?,
        clearNsec: Bool = false,
        context: any PluginHostContext
    ) throws {
        let trimmedRelay = relayURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedGroup = groupID.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedBlossom = blossomURLsText.trimmingCharacters(in: .whitespacesAndNewlines)

        let effectiveNsec: String?
        if clearNsec {
            effectiveNsec = nil
        } else if let newNsec, !newNsec.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            effectiveNsec = newNsec.trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
            effectiveNsec = Self.readKeychainNsec()
        }

        let payload = LocalConfigPayload(
            relay: trimmedRelay.isEmpty ? nil : trimmedRelay,
            groupID: trimmedGroup.isEmpty ? nil : trimmedGroup,
            nsec: effectiveNsec,
            blossomURLs: trimmedBlossom
                .split(whereSeparator: { $0 == "\n" || $0 == "," })
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
        )
        let data = try JSONEncoder().encode(payload)
        let json = String(data: data, encoding: .utf8) ?? "{}"
        try context.setPluginLocalConfig(pluginID: "tts29", configJSON: json)

        let defaults = UserDefaults.standard
        defaults.set(trimmedRelay, forKey: Keys.relay)
        defaults.set(trimmedGroup, forKey: Keys.groupID)
        defaults.set(trimmedBlossom, forKey: Keys.blossomURLs)

        if clearNsec {
            Self.deleteKeychainNsec()
        } else if let newNsec, !newNsec.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            Self.writeKeychainNsec(newNsec.trimmingCharacters(in: .whitespacesAndNewlines))
        }

        self.relayURL = trimmedRelay
        self.groupID = trimmedGroup
        self.blossomURLsText = trimmedBlossom
        self.hasSigningKey = Self.readKeychainNsec() != nil
    }

    public func syncToRust(context: any PluginHostContext) throws {
        let trimmedRelay = relayURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedGroup = groupID.trimmingCharacters(in: .whitespacesAndNewlines)
        let payload = LocalConfigPayload(
            relay: trimmedRelay.isEmpty ? nil : trimmedRelay,
            groupID: trimmedGroup.isEmpty ? nil : trimmedGroup,
            nsec: Self.readKeychainNsec(),
            blossomURLs: parsedBlossomURLs
        )
        let data = try JSONEncoder().encode(payload)
        let json = String(data: data, encoding: .utf8) ?? "{}"
        try context.setPluginLocalConfig(pluginID: "tts29", configJSON: json)
    }

    private struct LocalConfigPayload: Encodable {
        let relay: String?
        let groupID: String?
        let nsec: String?
        let blossomURLs: [String]

        enum CodingKeys: String, CodingKey {
            case relay, nsec
            case groupID = "group_id"
            case blossomURLs = "blossom_urls"
        }
    }

    private static func readKeychainNsec() -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Keys.keychainService,
            kSecAttrAccount as String: Keys.keychainAccount,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess,
              let data = result as? Data,
              let value = String(data: data, encoding: .utf8),
              !value.isEmpty else {
            return nil
        }
        return value
    }

    private static func writeKeychainNsec(_ value: String) {
        deleteKeychainNsec()
        guard let data = value.data(using: .utf8) else { return }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Keys.keychainService,
            kSecAttrAccount as String: Keys.keychainAccount,
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        SecItemAdd(query as CFDictionary, nil)
    }

    private static func deleteKeychainNsec() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Keys.keychainService,
            kSecAttrAccount as String: Keys.keychainAccount,
        ]
        SecItemDelete(query as CFDictionary)
    }
}
