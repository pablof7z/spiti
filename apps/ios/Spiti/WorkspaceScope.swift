import Foundation

struct WorkspaceScope: Equatable, Hashable {
    static let home = WorkspaceScope(rootPath: WorkspacePath.rootStoragePath)

    let rootPath: String

    init(rootPath: String) {
        let trimmed = rootPath.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || WorkspacePath.isRoot(trimmed) {
            self.rootPath = WorkspacePath.rootStoragePath
        } else if let normalized = WorkspacePath.normalize(trimmed) {
            self.rootPath = WorkspacePath.isRoot(normalized)
                ? WorkspacePath.rootStoragePath
                : normalized
        } else {
            self.rootPath = WorkspacePath.rootStoragePath
        }
    }

    var isHome: Bool {
        WorkspacePath.isRoot(rootPath)
    }

    func contains(path: String, in catalog: LogicalPathCatalog) -> Bool {
        if isHome { return true }
        let candidate = WorkspacePath.normalize(path) ?? path
        if candidate.caseInsensitiveCompare(rootPath) == .orderedSame {
            return true
        }
        let dir = catalog.companionDirectory(forStorage: rootPath)
        guard !dir.isEmpty else { return true }
        return candidate.lowercased().hasPrefix(dir.lowercased() + "/")
    }

    func headerTitle(
        in index: WorkspaceIndex,
        textForPath: (String) -> String
    ) -> (title: String, isFilenameFallback: Bool) {
        let body = NoteDocument(textForPath(rootPath)).body
        let summary = NoteSummary(text: body, pending: false, blocked: false, showsApproval: false)
        if isHome {
            return (summary.isUntitled ? "Home" : summary.title, false)
        }
        if !summary.isUntitled {
            return (summary.title, false)
        }
        let fallback = index.entry(forPath: rootPath)?.title ?? WorkspacePath.displayName(for: rootPath)
        return (fallback, false)
    }

    func relativeBreadcrumb(for path: String, in index: WorkspaceIndex) -> String? {
        let candidate = WorkspacePath.normalize(path) ?? path
        if candidate.caseInsensitiveCompare(rootPath) == .orderedSame
            || WorkspacePath.isRoot(candidate) {
            return nil
        }

        let candidateLogical = index.pathCatalog.logicalPath(forStorage: candidate)
        guard candidateLogical != "/" else { return nil }
        let logicalParts = candidateLogical.split(separator: "/").map(String.init)
        let ancestorSegments = Array(logicalParts.dropLast(1))
        guard !ancestorSegments.isEmpty else { return nil }

        let scopeSegments: [String] = isHome
            ? []
            : index.pathCatalog.companionDirectory(forStorage: rootPath)
                .split(separator: "/").map(String.init)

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
    static let fullVault = WorkspaceLayoutScope(layoutID: .default, rootPaths: [])

    let layoutID: WorkspaceLayoutID
    let rootPaths: [String]

    init(layoutID: WorkspaceLayoutID, rootPaths: [String]) {
        self.layoutID = layoutID
        if layoutID.isDefault {
            self.rootPaths = []
        } else {
            var seen = Set<String>()
            var cleaned: [String] = []
            for raw in rootPaths {
                guard let normalized = Self.rootScopePath(from: raw) else { continue }
                let lower = normalized.lowercased()
                if seen.insert(lower).inserted {
                    cleaned.append(normalized)
                }
            }
            self.rootPaths = cleaned
        }
    }

    var isFullVault: Bool {
        rootPaths.isEmpty
    }

    /// Validates and canonicalizes a non-root directory scope path, returning `nil` for the vault root.
    static func rootScopePath(from raw: String) -> String? {
        let canonical = CanonicalLogicalPath(raw)
        return canonical.isRoot ? nil : canonical.rawValue
    }

    func contains(path: String, in catalog: LogicalPathCatalog) -> Bool {
        if isFullVault { return true }
        let logical = CanonicalLogicalPath(catalog.logicalPath(forStorage: path))
        for root in rootPaths {
            let rootPath = CanonicalLogicalPath(root)
            if logical == rootPath || logical.rawValue.lowercased().hasPrefix("\(rootPath.rawValue.lowercased())/") {
                return true
            }
        }
        return false
    }

    func suggestedRootToAdd(forOutOfScopePath path: String, in catalog: LogicalPathCatalog) -> String? {
        if catalog.isFolderReadme(forStorage: path) {
            return Self.rootScopePath(from: catalog.logicalPath(forStorage: path))
        }
        guard let containing = catalog.containingDirectory(forStorage: path),
              !containing.isRoot else {
            return nil
        }
        return containing.rawValue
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
