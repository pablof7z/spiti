import Foundation
import Security

public enum SpitiLocalStoreError: LocalizedError, Equatable {
    case osStatus(OSStatus)
    case invalidNsec
    case invalidRelayURL

    public var errorDescription: String? {
        switch self {
        case .osStatus(let status):
            return "Keychain error (\(status))."
        case .invalidNsec:
            return "Invalid signing key. Expected nsec1… or 64-character hex."
        case .invalidRelayURL:
            return "Invalid relay URL. Expected ws:// or wss://."
        }
    }
}

/// Backing store for device-local secrets (Keychain in production, in-memory in tests).
@MainActor
public protocol SpitiSecretStorage: AnyObject {
    func load(forKey key: String) -> String?
    func save(_ value: String, forKey key: String) throws
    func delete(forKey key: String) throws
}

/// Default Apple Keychain backend (`app.pfer.spiti.local`, device-local only).
@MainActor
public final class KeychainSecretStorage: SpitiSecretStorage {
    private let service: String

    public init(service: String = "app.pfer.spiti.local") {
        self.service = service
    }

    public func load(forKey key: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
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

    /// Updates in place when the item exists, falling back to `SecItemAdd` on
    /// `errSecItemNotFound` so a failed write never deletes an existing secret.
    public func save(_ value: String, forKey key: String) throws {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let data = trimmed.data(using: .utf8) else {
            try delete(forKey: key)
            return
        }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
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
            throw SpitiLocalStoreError.osStatus(updateStatus)
        }
        var attributes = query
        attributes[kSecValueData as String] = data
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let addStatus = SecItemAdd(attributes as CFDictionary, nil)
        guard addStatus == errSecSuccess else {
            throw SpitiLocalStoreError.osStatus(addStatus)
        }
    }

    public func delete(forKey key: String) throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
        ]
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw SpitiLocalStoreError.osStatus(status)
        }
    }
}

/// In-memory secret backend for unit tests (never touches the OS Keychain).
@MainActor
public final class InMemorySecretStorage: SpitiSecretStorage {
    private var values: [String: String] = [:]

    public init() {}

    public func load(forKey key: String) -> String? {
        guard let value = values[key]?.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty else {
            return nil
        }
        return value
    }

    public func save(_ value: String, forKey key: String) throws {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            values.removeValue(forKey: key)
        } else {
            values[key] = trimmed
        }
    }

    public func delete(forKey key: String) throws {
        values.removeValue(forKey: key)
    }
}

/// Shared device-local K/V and secret store provided by Spiti+ to the host app and plugins.
/// Plain values live in `UserDefaults`; secrets live in Apple Keychain (`ThisDeviceOnly`).
@MainActor
public final class SpitiLocalStore: ObservableObject {
    public static let shared = SpitiLocalStore()
    public static let didChangeNotification = Notification.Name("SpitiPluginLocalConfigDidChange")

    public enum Keys {
        public static let nostrNsec = "nostr.nsec"
        public static let nostrRelay = "nostr.relay"
    }

    private let defaults: UserDefaults
    private let secrets: any SpitiSecretStorage
    private let defaultsPrefix: String

    @Published public private(set) var revision: Int = 0

    public init(
        defaults: UserDefaults = .standard,
        secrets: (any SpitiSecretStorage)? = nil,
        defaultsPrefix: String = "spiti.local."
    ) {
        self.defaults = defaults
        self.secrets = secrets ?? KeychainSecretStorage()
        self.defaultsPrefix = defaultsPrefix
    }

    // MARK: - Plain Device-Local K/V

    public func string(forKey key: String) -> String? {
        guard let value = defaults.string(forKey: defaultsPrefix + key)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty else {
            return nil
        }
        return value
    }

    public func set(_ value: String?, forKey key: String) {
        let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if trimmed.isEmpty {
            defaults.removeObject(forKey: defaultsPrefix + key)
        } else {
            defaults.set(trimmed, forKey: defaultsPrefix + key)
        }
        broadcastChange()
    }

    // MARK: - Secret Device-Local K/V

    public func secret(forKey key: String) -> String? {
        secrets.load(forKey: key)
    }

    public func hasSecret(forKey key: String) -> Bool {
        secret(forKey: key) != nil
    }

    public func setSecret(_ value: String?, forKey key: String) throws {
        let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if trimmed.isEmpty {
            try secrets.delete(forKey: key)
        } else {
            try secrets.save(trimmed, forKey: key)
        }
        broadcastChange()
    }

    // MARK: - Nostr Validation

    /// Validates that a non-empty relay URL uses `ws://` or `wss://` with a non-empty host.
    public static func isValidRelayURL(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }
        guard let components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(),
              scheme == "wss" || scheme == "ws",
              let host = components.host,
              !host.isEmpty else {
            return false
        }
        return true
    }

    /// Validates that a non-empty signing key is either a bech32 `nsec1…` string (63 chars)
    /// or a 64-character hexadecimal private key.
    public static func isValidNsec(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }
        if trimmed.hasPrefix("nsec1") {
            let body = trimmed.dropFirst(5)
            guard body.count == 58 else { return false }
            let bech32Chars = CharacterSet(charactersIn: "qpzry9x8gf2tvdw0s3jn54khce6mua7l")
            return body.unicodeScalars.allSatisfy { bech32Chars.contains($0) }
        }
        if trimmed.count == 64 {
            let hexChars = CharacterSet(charactersIn: "0123456789abcdefABCDEF")
            return trimmed.unicodeScalars.allSatisfy { hexChars.contains($0) }
        }
        return false
    }

    private func broadcastChange() {
        revision &+= 1
        NotificationCenter.default.post(name: Self.didChangeNotification, object: nil)
    }
}
