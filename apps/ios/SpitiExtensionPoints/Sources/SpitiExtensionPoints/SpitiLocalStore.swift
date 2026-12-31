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

/// Local device-only store for non-synced module settings and Keychain secrets.
@MainActor
public final class SpitiLocalStore {
    public static let didChangeNotification = Notification.Name("SpitiPluginLocalConfigDidChange")

    public enum Keys {
        public static let nostrNsec = "nostr.nsec"
        public static let nostrRelay = "nostr.relay"
    }

    public let secrets: any SpitiSecretStorage
    private let defaults: UserDefaults
    private let keyPrefix: String

    public init(
        secrets: (any SpitiSecretStorage)? = nil,
        defaults: UserDefaults = .standard,
        keyPrefix: String = "spiti.local."
    ) {
        self.secrets = secrets ?? KeychainSecretStorage()
        self.defaults = defaults
        self.keyPrefix = keyPrefix
    }

    public convenience init(
        defaults: UserDefaults,
        secrets: (any SpitiSecretStorage)? = nil,
        keyPrefix: String = "spiti.local."
    ) {
        self.init(secrets: secrets, defaults: defaults, keyPrefix: keyPrefix)
    }

    public func string(forKey key: String) -> String? {
        defaults.string(forKey: keyPrefix + key)
    }

    public func set(_ value: String?, forKey key: String) {
        setString(value, forKey: key)
    }

    public func setString(_ value: String?, forKey key: String) {
        if let value {
            defaults.set(value, forKey: keyPrefix + key)
        } else {
            defaults.removeObject(forKey: keyPrefix + key)
        }
        NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
    }

    public func secret(forKey key: String) -> String? {
        secrets.load(forKey: key)
    }

    public func setSecret(_ value: String?, forKey key: String) {
        if let value, !value.isEmpty {
            try? secrets.save(value, forKey: key)
        } else {
            try? secrets.delete(forKey: key)
        }
        NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
    }
}
