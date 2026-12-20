import Foundation

/// Canonical case-folded logical path (trimmed, leading `/`, lowercased; never strips `.md`).
/// Custom single-value `Codable` routes `init(from:)` through `init(_:)` so unnormalized strings
/// can never enter `rawValue`. Display casing and storage paths are resolved via `LogicalPathCatalog`.
struct CanonicalLogicalPath: Codable, Hashable, Sendable, CustomStringConvertible {
    let rawValue: String

    static let root = CanonicalLogicalPath("/")

    init(_ logicalPath: String) {
        let normalized = LayeredSettingsResolver.normalizePath(logicalPath).lowercased()
        self.rawValue = normalized.isEmpty ? "/" : normalized
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        self.init(raw)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    var isRoot: Bool {
        rawValue == "/"
    }

    /// Slash-trimmed relative directory form (empty string for root `/`),
    /// used when interfacing with `LauncherScope` and directory-based lookups.
    var relativeDirectoryPath: String {
        isRoot ? "" : String(rawValue.dropFirst())
    }

    var lastSegment: String {
        rawValue.split(separator: "/").last.map(String.init) ?? ""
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
