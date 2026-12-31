import Foundation

public struct WorkspaceScope: Equatable, Hashable {
    public static let home = WorkspaceScope(rootPath: "")

    public let rootPath: String

    public init(rootPath: String) {
        let trimmed = rootPath.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed == WorkspacePath.rootLogicalPath {
            self.rootPath = ""
        } else if let normalized = WorkspacePath.normalize(trimmed) {
            self.rootPath = normalized
        } else {
            self.rootPath = ""
        }
    }

    public var isHome: Bool {
        rootPath.isEmpty
    }

    public func contains(path: String, in catalog: LogicalPathCatalog) -> Bool {
        if isHome { return true }
        let candidate = WorkspacePath.normalize(path) ?? path
        return catalog.resolveScope(forStorageOwner: rootPath).contains(storagePath: candidate, includingOwner: true)
    }

    public func headerTitle(
        in index: WorkspaceIndex,
        textForPath: (String) -> String
    ) -> (title: String, isFilenameFallback: Bool) {
        if isHome {
            return ("Notes", false)
        }
        let body = NoteDocument(textForPath(rootPath)).body
        let summary = NoteSummary(text: body)
        if !summary.isUntitled {
            return (summary.title, false)
        }
        let fallback = index.entry(forPath: rootPath)?.title ?? WorkspacePath.displayName(for: rootPath)
        return (fallback, false)
    }

    public func relativeBreadcrumb(for path: String, in index: WorkspaceIndex) -> String? {
        let candidate = WorkspacePath.normalize(path) ?? path
        if !rootPath.isEmpty && candidate.caseInsensitiveCompare(rootPath) == .orderedSame {
            return nil
        }

        let scopeSegments: [String] = isHome
            ? []
            : index.pathCatalog.companionDirectory(forStorage: rootPath)
                .split(separator: "/").map(String.init)
        return Self.relativeBreadcrumb(for: candidate, in: index, strippingScopeSegments: scopeSegments)
    }

    public static func relativeBreadcrumb(
        for path: String,
        in index: WorkspaceIndex,
        strippingScopeSegments scopeSegments: [String]
    ) -> String? {
        let candidate = WorkspacePath.normalize(path) ?? path
        let candidateLogical = index.pathCatalog.logicalPath(forStorage: candidate)
        guard candidateLogical != "/" else { return nil }
        let logicalParts = candidateLogical.split(separator: "/").map(String.init)
        let ancestorSegments = Array(logicalParts.dropLast(1))
        guard !ancestorSegments.isEmpty else { return nil }

        var prefixLength = 0
        if !scopeSegments.isEmpty, ancestorSegments.count >= scopeSegments.count {
            let matchesPrefix = zip(ancestorSegments, scopeSegments).allSatisfy {
                $0.caseInsensitiveCompare($1) == .orderedSame
            }
            if matchesPrefix {
                prefixLength = scopeSegments.count
            }
        }

        guard prefixLength < ancestorSegments.count else { return nil }

        var titles: [String] = []
        var runningPath = ""
        for (idx, segment) in ancestorSegments.enumerated() {
            runningPath = runningPath.isEmpty ? segment : "\(runningPath)/\(segment)"
            guard idx >= prefixLength else { continue }
            let resolvedStorage = index.pathCatalog.resolveStoragePath(forLogical: "/\(runningPath)")
            let title = resolvedStorage.flatMap { index.entry(forPath: $0)?.title }
                ?? WorkspacePath.displayName(forDirectory: runningPath)
            titles.append(title)
        }
        return titles.isEmpty ? nil : titles.joined(separator: " › ")
    }
}

public struct WorkspaceLayoutID: RawRepresentable, Codable, Equatable, Hashable, Sendable, Identifiable {
    public static let `default` = WorkspaceLayoutID(rawValue: "default")

    public let rawValue: String

    public var id: String { rawValue }

    public var isDefault: Bool {
        rawValue == Self.default.rawValue
    }

    public init(rawValue: String) {
        let normalized = rawValue.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        self.rawValue = Self.isValid(normalized) ? normalized : Self.default.rawValue
    }

    public init?(validated raw: String) {
        let normalized = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard Self.isValid(normalized) else { return nil }
        self.rawValue = normalized
    }

    public static func generate() -> WorkspaceLayoutID {
        WorkspaceLayoutID(rawValue: UUID().uuidString.lowercased())
    }

    private static func isValid(_ value: String) -> Bool {
        guard !value.isEmpty, value.count <= 64 else { return false }
        return value.unicodeScalars.allSatisfy { scalar in
            (scalar.value >= 97 && scalar.value <= 122) // a-z
                || (scalar.value >= 48 && scalar.value <= 57) // 0-9
                || scalar == "-"
        }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        guard let valid = WorkspaceLayoutID(validated: raw) else {
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Invalid WorkspaceLayoutID '\(raw)'"
            )
        }
        self = valid
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

public struct WorkspaceLayoutScope: Equatable, Hashable, Sendable {
    public static let fullVault = WorkspaceLayoutScope(layoutID: .default, rootPath: nil)

    public let layoutID: WorkspaceLayoutID
    public let rootPath: String?

    public init(layoutID: WorkspaceLayoutID, rootPath: String?) {
        self.layoutID = layoutID
        if layoutID.isDefault {
            self.rootPath = nil
        } else {
            self.rootPath = rootPath.flatMap(Self.rootScopePath(from:))
        }
    }

    public var isFullVault: Bool {
        rootPath == nil
    }

    /// Relative directory path without leading slash (e.g. `"projects/spiti"`), or `nil` for full vault.
    public var rootDirectoryPath: String? {
        guard let rootPath else { return nil }
        let dir = CanonicalLogicalPath(rootPath).relativeDirectoryPath
        return dir.isEmpty ? nil : dir
    }

    public var rootSegments: [String] {
        rootDirectoryPath?.split(separator: "/").map(String.init) ?? []
    }

    /// Validates and canonicalizes a non-root directory scope path, returning `nil` for the vault root.
    public static func rootScopePath(from raw: String) -> String? {
        let canonical = CanonicalLogicalPath(raw)
        return canonical.isRoot ? nil : canonical.rawValue
    }

    public func contains(path: String, in catalog: LogicalPathCatalog) -> Bool {
        guard let rootPath else { return true }
        let logical = CanonicalLogicalPath(catalog.logicalPath(forStorage: path))
        let root = CanonicalLogicalPath(rootPath)
        return logical == root || logical.rawValue.lowercased().hasPrefix("\(root.rawValue.lowercased())/")
    }

    // MARK: - Unified Display Path Projection

    /// Strips the active layout root prefix from a raw slash-separated directory label
    /// (used by Search, Cards, Calendar, and `[[` wikilink autocomplete).
    public func relativeDirectoryLabel(for rawDirectoryLabel: String?) -> String? {
        guard let rawDirectoryLabel, !rawDirectoryLabel.isEmpty else { return nil }
        guard let rootDir = rootDirectoryPath else { return rawDirectoryLabel }
        let trimmed = rawDirectoryLabel.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if trimmed.caseInsensitiveCompare(rootDir) == .orderedSame {
            return nil
        }
        let prefix = "\(rootDir)/"
        if trimmed.count > prefix.count,
           trimmed.prefix(prefix.count).caseInsensitiveCompare(prefix) == .orderedSame {
            return String(trimmed.dropFirst(prefix.count))
        }
        return rawDirectoryLabel
    }

    /// Formats a `›`-joined relative breadcrumb string for a storage path under this layout
    /// (used by Todos and inline Views).
    public func relativeBreadcrumbString(
        forStoragePath path: String,
        in index: WorkspaceIndex,
        fallbackScope: WorkspaceScope = .home
    ) -> String? {
        if let rootDir = rootDirectoryPath {
            let logical = CanonicalLogicalPath(index.pathCatalog.logicalPath(forStorage: path)).relativeDirectoryPath
            if logical.caseInsensitiveCompare(rootDir) == .orderedSame {
                return nil
            }
            return WorkspaceScope.relativeBreadcrumb(
                for: path,
                in: index,
                strippingScopeSegments: rootSegments
            )
        }
        return fallbackScope.relativeBreadcrumb(for: path, in: index)
    }

    /// Boosts in-layout items ahead of out-of-scope items (or filters strictly to in-layout items)
    /// while preserving the caller's existing relative ranking within each partition.
    public func applySearchOrdering<Item>(
        _ items: [Item],
        pathOf: (Item) -> String,
        in catalog: LogicalPathCatalog,
        strictOnly: Bool
    ) -> [Item] {
        applySearchOrdering(items, optionalPathOf: { pathOf($0) }, in: catalog, strictOnly: strictOnly)
    }

    /// Variant for heterogeneous result lists (e.g. Launcher commands + notes) where non-path items
    /// return `nil` from `optionalPathOf` and remain in the primary partition in both modes.
    public func applySearchOrdering<Item>(
        _ items: [Item],
        optionalPathOf: (Item) -> String?,
        in catalog: LogicalPathCatalog,
        strictOnly: Bool
    ) -> [Item] {
        guard !isFullVault else { return items }
        var inScope: [Item] = []
        var outOfScope: [Item] = []
        inScope.reserveCapacity(items.count)
        for item in items {
            guard let path = optionalPathOf(item) else {
                inScope.append(item)
                continue
            }
            if contains(path: path, in: catalog) {
                inScope.append(item)
            } else if !strictOnly {
                outOfScope.append(item)
            }
        }
        return strictOnly ? inScope : (inScope + outOfScope)
    }
}
