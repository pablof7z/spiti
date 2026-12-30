import Foundation

struct WorkspaceScope: Equatable, Hashable {
    static let home = WorkspaceScope(rootPath: "")

    let rootPath: String

    init(rootPath: String) {
        let trimmed = rootPath.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed == WorkspacePath.rootLogicalPath {
            self.rootPath = ""
        } else if let normalized = WorkspacePath.normalize(trimmed) {
            self.rootPath = normalized
        } else {
            self.rootPath = ""
        }
    }

    var isHome: Bool {
        rootPath.isEmpty
    }

    func contains(path: String, in catalog: LogicalPathCatalog) -> Bool {
        if isHome { return true }
        let candidate = WorkspacePath.normalize(path) ?? path
        return catalog.resolveScope(forStorageOwner: rootPath).contains(storagePath: candidate, includingOwner: true)
    }

    func headerTitle(
        in index: WorkspaceIndex,
        textForPath: (String) -> String
    ) -> (title: String, isFilenameFallback: Bool) {
        if isHome {
            return ("Notes", false)
        }
        let body = NoteDocument(textForPath(rootPath)).body
        let summary = NoteSummary(text: body, pending: false, blocked: false, showsApproval: false)
        if !summary.isUntitled {
            return (summary.title, false)
        }
        let fallback = index.entry(forPath: rootPath)?.title ?? WorkspacePath.displayName(for: rootPath)
        return (fallback, false)
    }

    func relativeBreadcrumb(for path: String, in index: WorkspaceIndex) -> String? {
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

    static func relativeBreadcrumb(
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

struct WorkspaceLayoutID: RawRepresentable, Codable, Equatable, Hashable, Sendable, Identifiable {
    static let `default` = WorkspaceLayoutID(rawValue: "default")

    let rawValue: String

    var id: String { rawValue }

    var isDefault: Bool {
        rawValue == Self.default.rawValue
    }

    init(rawValue: String) {
        let normalized = rawValue.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        self.rawValue = Self.isValid(normalized) ? normalized : Self.default.rawValue
    }

    init?(validated raw: String) {
        let normalized = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard Self.isValid(normalized) else { return nil }
        self.rawValue = normalized
    }

    static func generate() -> WorkspaceLayoutID {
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

    init(from decoder: Decoder) throws {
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

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

struct WorkspaceLayoutScope: Equatable, Hashable, Sendable {
    static let fullVault = WorkspaceLayoutScope(layoutID: .default, rootPath: nil)

    let layoutID: WorkspaceLayoutID
    let rootPath: String?

    init(layoutID: WorkspaceLayoutID, rootPath: String?) {
        self.layoutID = layoutID
        if layoutID.isDefault {
            self.rootPath = nil
        } else {
            self.rootPath = rootPath.flatMap(Self.rootScopePath(from:))
        }
    }

    var isFullVault: Bool {
        rootPath == nil
    }

    /// Relative directory path without leading slash (e.g. `"projects/spiti"`), or `nil` for full vault.
    var rootDirectoryPath: String? {
        guard let rootPath else { return nil }
        let dir = CanonicalLogicalPath(rootPath).relativeDirectoryPath
        return dir.isEmpty ? nil : dir
    }

    var rootSegments: [String] {
        rootDirectoryPath?.split(separator: "/").map(String.init) ?? []
    }

    /// Validates and canonicalizes a non-root directory scope path, returning `nil` for the vault root.
    static func rootScopePath(from raw: String) -> String? {
        let canonical = CanonicalLogicalPath(raw)
        return canonical.isRoot ? nil : canonical.rawValue
    }

    func contains(path: String, in catalog: LogicalPathCatalog) -> Bool {
        guard let rootPath else { return true }
        let logical = CanonicalLogicalPath(catalog.logicalPath(forStorage: path))
        let root = CanonicalLogicalPath(rootPath)
        return logical == root || logical.rawValue.lowercased().hasPrefix("\(root.rawValue.lowercased())/")
    }

    // MARK: - Unified Display Path Projection

    /// Single authoritative parent-breadcrumb trimmer shared by Mac breadcrumbs and iOS/iPad
    /// back-button hierarchy menus. When a custom layout root is active, omits the layout root
    /// and every ancestor above it so `/path1/path2/path3/path4` displays as `path3 > path4`.
    func relativeParents(
        from parents: [WorkspaceHierarchyItem],
        currentPath: String?,
        hoistRootPath: String? = nil,
        pathCatalog: LogicalPathCatalog? = nil
    ) -> [WorkspaceHierarchyItem] {
        if let hoistRootPath, !hoistRootPath.isEmpty {
            if let currentPath, currentPath.caseInsensitiveCompare(hoistRootPath) == .orderedSame {
                return []
            }
            if let matchIndex = parents.firstIndex(where: { parent in
                if case .note(let parentPath) = parent.target {
                    return parentPath.caseInsensitiveCompare(hoistRootPath) == .orderedSame
                }
                return false
            }) {
                return Array(parents[matchIndex...])
            }
        }

        guard let normalizedRoot = rootPath?.lowercased() else {
            return parents
        }

        func matchesLayoutRoot(_ storagePath: String) -> Bool {
            let logical: String
            if let pathCatalog {
                logical = CanonicalLogicalPath(pathCatalog.logicalPath(forStorage: storagePath)).rawValue
            } else {
                logical = CanonicalLogicalPath(storagePath).rawValue
            }
            return logical.lowercased() == normalizedRoot
        }

        if let currentPath, matchesLayoutRoot(currentPath) {
            return []
        }
        if let matchIndex = parents.firstIndex(where: { parent in
            if case .note(let parentPath) = parent.target {
                return matchesLayoutRoot(parentPath)
            }
            return false
        }) {
            return Array(parents.dropFirst(matchIndex + 1))
        }
        return parents
    }

    /// Strips the active layout root prefix (and any additional drill-down scope prefix) from
    /// quick-open / launcher / command-picker breadcrumbs.
    func relativeBreadcrumbs(
        from breadcrumbs: [QuickOpenBreadcrumb],
        stripping additionalScopeBreadcrumbs: [QuickOpenBreadcrumb] = []
    ) -> [QuickOpenBreadcrumb] {
        var result = breadcrumbs
        if let rootDir = rootDirectoryPath {
            if let matchIndex = result.firstIndex(where: {
                $0.directoryPath.caseInsensitiveCompare(rootDir) == .orderedSame
            }) {
                result = Array(result.dropFirst(matchIndex + 1))
            }
        }
        if !additionalScopeBreadcrumbs.isEmpty {
            let scopeDir = additionalScopeBreadcrumbs.last?.directoryPath
            if let scopeDir,
               let matchIndex = result.firstIndex(where: {
                   $0.directoryPath.caseInsensitiveCompare(scopeDir) == .orderedSame
               }) {
                result = Array(result.dropFirst(matchIndex + 1))
            }
        }
        return result
    }

    /// Strips the active layout root prefix from a raw slash-separated directory label
    /// (used by Search, Cards, Calendar, and `[[` wikilink autocomplete).
    func relativeDirectoryLabel(for rawDirectoryLabel: String?) -> String? {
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
    func relativeBreadcrumbString(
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
    func applySearchOrdering<Item>(
        _ items: [Item],
        pathOf: (Item) -> String,
        in catalog: LogicalPathCatalog,
        strictOnly: Bool
    ) -> [Item] {
        applySearchOrdering(items, optionalPathOf: { pathOf($0) }, in: catalog, strictOnly: strictOnly)
    }

    /// Variant for heterogeneous result lists (e.g. Launcher commands + notes) where non-path items
    /// return `nil` from `optionalPathOf` and remain in the primary partition in both modes.
    func applySearchOrdering<Item>(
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
