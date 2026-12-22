import Foundation
import NotesPeer

/// Canonical case-folded logical path (trimmed, with a leading `/`; never strips `.md`).
/// Persisted paths are validated at the wire boundary. Display casing and storage paths are resolved via `LogicalPathCatalog`.
struct CanonicalLogicalPath: Codable, Hashable, Sendable, CustomStringConvertible {
    let rawValue: String
    let authoredPath: String
    let leaf: String?

    static let root = CanonicalLogicalPath("/")

    init(_ logicalPath: String) {
        let normalized = LayeredSettingsResolver.normalizePath(logicalPath).precomposedStringWithCanonicalMapping
        if let identity = parseLogicalPathIdentity(path: normalized) {
            self.init(identity)
        } else {
            self.init(authoredPath: normalized, key: logicalPathComparisonKey(path: normalized), leaf: nil)
        }
    }

    private init(authoredPath: String, key: String, leaf: String?) {
        self.authoredPath = authoredPath
        rawValue = key
        self.leaf = leaf
    }

    private init(_ identity: LogicalPathIdentity) {
        self.init(authoredPath: identity.authoredPath, key: identity.comparisonKey, leaf: identity.leaf)
    }

    init?(catalogIdentity logicalPath: String) {
        guard let identity = parseLogicalPathIdentity(path: logicalPath) else { return nil }
        self.init(identity)
    }

    init(storageDirectory directory: String) {
        if let identity = storageDirectoryScopeIdentity(directory: directory) {
            self.init(identity)
        } else {
            self.init(directory)
        }
    }

    var ancestors: [Self] {
        logicalPathAncestors(path: authoredPath).map(Self.init)
    }

    /// Returns `true` when `self` equals `ancestor` or sits anywhere beneath `ancestor`.
    func isEqualOrDescendant(of ancestor: CanonicalLogicalPath) -> Bool {
        if self == ancestor || ancestor.isRoot {
            return true
        }
        return ancestors.contains(ancestor)
    }

    /// Rewrites `self` when it equals or sits beneath `oldAncestor`, replacing that prefix with `newAncestor`.
    func replacingAncestor(_ oldAncestor: CanonicalLogicalPath, with newAncestor: CanonicalLogicalPath) -> CanonicalLogicalPath? {
        guard !oldAncestor.isRoot else { return nil }
        if self == oldAncestor {
            return newAncestor
        }
        guard ancestors.contains(oldAncestor) else { return nil }
        let suffix = String(rawValue.dropFirst(oldAncestor.rawValue.count))
        if newAncestor.isRoot {
            return CanonicalLogicalPath(suffix)
        }
        return CanonicalLogicalPath(newAncestor.rawValue + suffix)
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.rawValue == rhs.rawValue
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(rawValue)
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        guard let path = Self(catalogIdentity: raw) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid logical path")
        }
        self = path
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(authoredPath)
    }

    var isRoot: Bool {
        rawValue == "/"
    }

    /// Slash-trimmed relative directory form (empty string for root `/`),
    /// used when interfacing with `LauncherScope` and directory-based lookups.
    var relativeDirectoryPath: String {
        isRoot ? "" : String(rawValue.dropFirst())
    }

    /// Joins an optional scope path with a user-typed relative query for locked command prompts.
    /// Returns `nil` only when both scope (root/nil) and trimmed input are empty.
    static func resolvedPromptPath(
        scopePath: CanonicalLogicalPath?,
        input rawInput: String
    ) -> CanonicalLogicalPath? {
        let relative = rawInput
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if !relative.isEmpty {
            if let scopeDir = scopePath?.relativeDirectoryPath, !scopeDir.isEmpty {
                return CanonicalLogicalPath("/\(scopeDir)/\(relative)")
            }
            return CanonicalLogicalPath("/\(relative)")
        }
        if let scopePath, !scopePath.isRoot {
            return scopePath
        }
        return nil
    }

    var description: String {
        rawValue
    }
}
