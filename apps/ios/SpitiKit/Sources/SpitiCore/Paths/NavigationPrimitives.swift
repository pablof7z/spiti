import Foundation

/// Non-`@Published` bidirectional opaque handle table keyed by stable domain identifiers.
/// Keeps transient command handles out of SwiftUI view state while ensuring handles are
/// deterministic per live object and pruned when the underlying object closes.
@MainActor
public final class OpaqueHandleTable<Key: Hashable> {
    public let prefix: String
    private var keyToToken: [Key: UUID] = [:]
    private var tokenToKey: [UUID: Key] = [:]

    public init(prefix: String) {
        self.prefix = prefix
    }

    public func handle(for key: Key) -> String {
        let token: UUID
        if let existing = keyToToken[key] {
            token = existing
        } else {
            let fresh = UUID()
            keyToToken[key] = fresh
            tokenToKey[fresh] = key
            token = fresh
        }
        return Self.format(prefix: prefix, token: token)
    }

    public func existingHandle(for key: Key) -> String? {
        keyToToken[key].map { Self.format(prefix: prefix, token: $0) }
    }

    public func key(forHandle raw: String) -> Key? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let prefixWithColon = "\(prefix):"
        guard trimmed.lowercased().hasPrefix(prefixWithColon.lowercased()) else { return nil }
        let suffix = String(trimmed.dropFirst(prefixWithColon.count))
        guard let uuid = UUID(uuidString: suffix) else { return nil }
        return tokenToKey[uuid]
    }

    public func remove(key: Key) {
        guard let token = keyToToken.removeValue(forKey: key) else { return }
        tokenToKey.removeValue(forKey: token)
    }

    public func remove<S: Sequence>(keys: S) where S.Element == Key {
        for key in keys {
            remove(key: key)
        }
    }

    public func removeAll() {
        keyToToken.removeAll()
        tokenToKey.removeAll()
    }

    private static func format(prefix: String, token: UUID) -> String {
        "\(prefix):\(token.uuidString.lowercased())"
    }
}

/// Typed placement result returned by workspace navigation entry points so callers
/// know whether navigation succeeded and which live pane received the destination.
public enum NavigationPlacement: Equatable, Sendable {
    case placed(paneID: UUID)
    case openedWithoutPane
    case failed

    public var didOpen: Bool {
        self != .failed
    }

    public var paneID: UUID? {
        if case .placed(let id) = self { return id }
        return nil
    }
}

/// Sendable creation outcome returned by interactive contact/view creation sheets.
public struct CreatedNoteResult: Equatable, Sendable {
    public let storagePath: String
    public let placement: NavigationPlacement

    public init(storagePath: String, placement: NavigationPlacement) {
        self.storagePath = storagePath
        self.placement = placement
    }
}
