import Foundation
import NotesPeer

/// Canonical case-folded logical path (trimmed, with a leading `/`; never strips `.md`).
/// Persisted paths are validated at the wire boundary. Display casing and storage paths are resolved via `LogicalPathCatalog`.
public struct CanonicalLogicalPath: Codable, Hashable, Sendable, CustomStringConvertible {
    public let rawValue: String
    public let authoredPath: String
    public let leaf: String?

    public static let root = CanonicalLogicalPath("/")

    public init(_ logicalPath: String) {
        let trimmed = logicalPath.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalized = LayeredSettingsResolver.normalizePath(trimmed).precomposedStringWithCanonicalMapping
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

    public init?(catalogIdentity logicalPath: String) {
        guard let identity = parseLogicalPathIdentity(path: logicalPath) else { return nil }
        self.init(identity)
    }

    /// Absolute authored paths can be relocated without an invoking note's context.
    public init?(absoluteReference: String) {
        guard absoluteReference.hasPrefix("/") else { return nil }
        self.init(absoluteReference)
    }

    public struct Relocation {
        private let mapping: [CanonicalLogicalPath: CanonicalLogicalPath]
        private let ancestors: [(CanonicalLogicalPath, CanonicalLogicalPath)]

        public init?(_ mapping: [CanonicalLogicalPath: CanonicalLogicalPath]) {
            // The nearest renamed ancestor takes precedence for descendants.
            let ancestors = mapping.filter { !$0.key.isRoot && $0.key != $0.value }
                .sorted { $0.key.ancestors.count > $1.key.ancestors.count }
            guard !ancestors.isEmpty else { return nil }
            self.mapping = mapping
            self.ancestors = ancestors.map { ($0.key, $0.value) }
        }

        public func resolve(_ path: CanonicalLogicalPath) -> CanonicalLogicalPath {
            if let exact = mapping[path] { return exact }
            for (oldAncestor, newAncestor) in ancestors {
                if let rewritten = path.replacingAncestor(oldAncestor, with: newAncestor) {
                    return rewritten
                }
            }
            return path
        }
    }

    public init(storageDirectory directory: String) {
        if let identity = storageDirectoryScopeIdentity(directory: directory) {
            self.init(identity)
        } else {
            self.init(directory)
        }
    }

    public var ancestors: [Self] {
        logicalPathAncestors(path: authoredPath).map(Self.init)
    }

    /// Returns `true` when `self` equals `ancestor` or sits anywhere beneath `ancestor`.
    public func isEqualOrDescendant(of ancestor: CanonicalLogicalPath) -> Bool {
        if self == ancestor || ancestor.isRoot {
            return true
        }
        return ancestors.contains(ancestor)
    }

    /// Rewrites `self` when it equals or sits beneath `oldAncestor`, replacing that prefix with `newAncestor`.
    public func replacingAncestor(_ oldAncestor: CanonicalLogicalPath, with newAncestor: CanonicalLogicalPath) -> CanonicalLogicalPath? {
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

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.rawValue == rhs.rawValue
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(rawValue)
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalized = LayeredSettingsResolver.normalizePath(trimmed).precomposedStringWithCanonicalMapping
        guard let path = Self(catalogIdentity: normalized) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid logical path")
        }
        self = path
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(authoredPath)
    }

    public var isRoot: Bool {
        rawValue == "/"
    }

    /// Slash-trimmed relative directory form (empty string for root `/`),
    /// used when interfacing with `LauncherScope` and directory-based lookups.
    public var relativeDirectoryPath: String {
        isRoot ? "" : String(rawValue.dropFirst())
    }

    /// Joins an optional scope path with a user-typed query for locked command prompts.
    /// An explicit leading `/` resolves as an absolute workspace path regardless of `scopePath`.
    /// Returns `nil` only when both scope (root/nil) and trimmed input are empty.
    public static func resolvedPromptPath(
        scopePath: CanonicalLogicalPath?,
        input rawInput: String
    ) -> CanonicalLogicalPath? {
        let trimmed = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("/") {
            return CanonicalLogicalPath(trimmed)
        }
        let relative = trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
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

    public var description: String {
        rawValue
    }
}
