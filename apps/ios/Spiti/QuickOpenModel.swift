import Foundation

struct QuickOpenHistoryEntry: Codable, Equatable {
    var openCount: Int
    var lastOpenedAt: Date
}

final class QuickOpenHistoryStore {
    private let defaults: UserDefaults
    private let storageKey: String

    init(namespace: String, defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.storageKey = "spiti.quickOpenHistory.v1.\(namespace)"
    }

    func allEntries() -> [String: QuickOpenHistoryEntry] {
        guard let data = defaults.data(forKey: storageKey),
              let decoded = try? JSONDecoder().decode([String: QuickOpenHistoryEntry].self, from: data) else {
            return [:]
        }
        return decoded
    }

    func entry(for path: String) -> QuickOpenHistoryEntry? {
        allEntries()[path.lowercased()]
    }

    func recordOpen(path: String, at date: Date = Date()) {
        let key = path.lowercased()
        guard !key.isEmpty else { return }
        var entries = allEntries()
        var current = entries[key] ?? QuickOpenHistoryEntry(openCount: 0, lastOpenedAt: date)
        current.openCount += 1
        current.lastOpenedAt = max(current.lastOpenedAt, date)
        entries[key] = current
        save(entries)
    }

    private func save(_ entries: [String: QuickOpenHistoryEntry]) {
        guard let data = try? JSONEncoder().encode(entries) else { return }
        defaults.set(data, forKey: storageKey)
    }
}

struct QuickOpenFuzzyMatch: Equatable {
    let score: Int
    let matchedIndices: [Int]
}

enum QuickOpenFuzzyMatcher {
    /// Case-insensitive subsequence fuzzy matcher favoring contiguous runs,
    /// word/path boundaries, earlier positions, and tight spans.
    static func match(query rawQuery: String, candidate rawCandidate: String) -> QuickOpenFuzzyMatch? {
        let query = Array(rawQuery.lowercased())
        let candidate = Array(rawCandidate)
        let folded = Array(rawCandidate.lowercased())
        guard !query.isEmpty, !folded.isEmpty, query.count <= folded.count else { return nil }

        // Forward greedy pass to find first valid subsequence, then refine from the end
        // to tighten the span (e.g. matching "pln" in "projects/PLxN" rather than "P.../L.../N...").
        var positions: [Int] = []
        positions.reserveCapacity(query.count)

        var cIndex = 0
        for qChar in query {
            var found = false
            while cIndex < folded.count {
                if charactersMatch(qChar, folded[cIndex]) {
                    positions.append(cIndex)
                    cIndex += 1
                    found = true
                    break
                }
                cIndex += 1
            }
            if !found { return nil }
        }

        // Backward tightening pass: pull earlier matches as close as possible to the last match
        // when it improves boundary alignment or compactness.
        var bestPositions = positions
        var bestScore = scoreMatch(positions: positions, candidate: candidate, folded: folded)

        if positions.count > 1, let lastPos = positions.last {
            var tightened = Array(repeating: 0, count: query.count)
            tightened[query.count - 1] = lastPos
            var searchEnd = lastPos - 1
            var valid = true
            for qi in stride(from: query.count - 2, through: 0, by: -1) {
                var found = false
                var idx = searchEnd
                while idx >= 0 {
                    if charactersMatch(query[qi], folded[idx]) {
                        tightened[qi] = idx
                        searchEnd = idx - 1
                        found = true
                        break
                    }
                    idx -= 1
                }
                if !found {
                    valid = false
                    break
                }
            }
            if valid {
                let tightScore = scoreMatch(positions: tightened, candidate: candidate, folded: folded)
                if tightScore > bestScore {
                    bestScore = tightScore
                    bestPositions = tightened
                }
            }
        }

        // Also try matching starting at each path or word boundary to catch strong filename and title word matches.
        for start in candidate.indices where start > 0 {
            let prev = candidate[start - 1]
            guard prev == "/" || prev == " " || prev == "-" || prev == "_" else { continue }
            var segPositions: [Int] = []
            segPositions.reserveCapacity(query.count)
            var idx = start
            var ok = true
            for qChar in query {
                var found = false
                while idx < folded.count {
                    if charactersMatch(qChar, folded[idx]) {
                        segPositions.append(idx)
                        idx += 1
                        found = true
                        break
                    }
                    idx += 1
                }
                if !found {
                    ok = false
                    break
                }
            }
            if ok {
                let segScore = scoreMatch(positions: segPositions, candidate: candidate, folded: folded)
                if segScore > bestScore {
                    bestScore = segScore
                    bestPositions = segPositions
                }
            }
        }

        return QuickOpenFuzzyMatch(score: bestScore, matchedIndices: bestPositions)
    }

    private static func charactersMatch(_ q: Character, _ c: Character) -> Bool {
        if q == c { return true }
        if (q == " " || q == "-") && (c == " " || c == "-" || c == "_") { return true }
        return false
    }

    private static func scoreMatch(positions: [Int], candidate: [Character], folded: [Character]) -> Int {
        guard let first = positions.first, let last = positions.last else { return 0 }
        var score = 0
        var consecutive = 0

        for (i, pos) in positions.enumerated() {
            score += 10
            if i > 0 && pos == positions[i - 1] + 1 {
                consecutive += 1
                score += 16 + consecutive * 4
            } else {
                consecutive = 0
                if i > 0 {
                    let gap = pos - positions[i - 1] - 1
                    score -= min(gap * 2, 16)
                }
            }

            if pos == 0 {
                score += 24
            } else {
                let prev = candidate[pos - 1]
                if prev == "/" {
                    score += 28
                } else if prev == "-" || prev == "_" || prev == " " || prev == "." {
                    score += 18
                } else if candidate[pos].isUppercase && prev.isLowercase {
                    score += 14
                }
            }
        }

        let span = last - first + 1
        let extraSpan = max(0, span - positions.count)
        score -= extraSpan * 3
        score -= min(first, 20)
        // Prefer shorter overall candidates on equal match quality.
        score -= min(folded.count / 4, 15)
        return score
    }
}

enum QuickOpenPathFormatting {
    struct SplitPath: Equatable {
        /// Muted parent path segments (e.g. `"projects/"`, or `"/"` for root files).
        let parentPrefix: String
        /// Accent-colored immediate folder segment (e.g. `"renovation/"`, or `""` for root files).
        let leafFolder: String
        /// Filename without `.md` extension (or `""` for folder rows).
        let filename: String
    }

    /// Normalizes a logical path for canonical filter comparison: trimmed, lowercase,
    /// no trailing slash, guaranteed leading `/` (root is `"/"`).
    /// Never strips `.md` — literal `.md` logical paths like `/projects/workout.md` stay intact.
    static func normalizedFilterPath(_ raw: String) -> String {
        let trimmed = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            .lowercased()
        return trimmed.isEmpty ? "/" : "/\(trimmed)"
    }

    /// Normalizes a logical path or query for case-preserving fuzzy matching:
    /// trims whitespace and leading/trailing slashes without stripping literal `.md`.
    static func normalizedMatchPath(_ raw: String) -> String {
        raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }

    static func split(notePath: String, in catalog: LogicalPathCatalog = .empty) -> SplitPath {
        if catalog.isFolderReadme(forStorage: notePath) {
            let dir = WorkspacePath.parentDirectory(of: notePath)
            guard !dir.isEmpty else {
                return SplitPath(parentPrefix: "/", leafFolder: "", filename: "README")
            }
            if let prevSlash = dir.lastIndex(of: "/") {
                let parentPrefix = String(dir[...prevSlash])
                let leafFolder = String(dir[dir.index(after: prevSlash)...]) + "/"
                return SplitPath(parentPrefix: parentPrefix, leafFolder: leafFolder, filename: "README")
            }
            return SplitPath(parentPrefix: "", leafFolder: "\(dir)/", filename: "README")
        }
        let logical = catalog.logicalPath(forStorage: notePath)
        let stripped = logical == "/" ? "README" : String(logical.dropFirst())
        guard let lastSlash = stripped.lastIndex(of: "/") else {
            return SplitPath(parentPrefix: "/", leafFolder: "", filename: stripped)
        }
        let folderWithSlash = String(stripped[...lastSlash])
        let filename = String(stripped[stripped.index(after: lastSlash)...])
        let folderNoTrailing = String(folderWithSlash.dropLast())
        if let prevSlash = folderNoTrailing.lastIndex(of: "/") {
            let parentPrefix = String(folderNoTrailing[...prevSlash])
            let leafFolder = String(folderNoTrailing[folderNoTrailing.index(after: prevSlash)...]) + "/"
            return SplitPath(parentPrefix: parentPrefix, leafFolder: leafFolder, filename: filename)
        }
        return SplitPath(parentPrefix: "", leafFolder: folderWithSlash, filename: filename)
    }

    static func split(folderPath: String) -> SplitPath {
        let normalized = folderPath.hasSuffix("/") ? folderPath : folderPath + "/"
        let noTrailing = String(normalized.dropLast())
        if let prevSlash = noTrailing.lastIndex(of: "/") {
            let parentPrefix = String(noTrailing[...prevSlash])
            let leafFolder = String(noTrailing[noTrailing.index(after: prevSlash)...]) + "/"
            return SplitPath(parentPrefix: parentPrefix, leafFolder: leafFolder, filename: "")
        }
        return SplitPath(parentPrefix: "", leafFolder: normalized, filename: "")
    }

    /// Formats a user-typed path into a valid workspace `.md` path while preserving typed uppercase
    /// (e.g. `"projects/README"` -> `"projects/README.md"`, `"trips/Crete Plan"` -> `"trips/Crete-Plan.md"`).
    static func normalizedCreatePath(from rawInput: String) -> String? {
        var text = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        // Support `>` as path separator just like smooth-new-file.
        text = text.replacingOccurrences(of: #" *-*> *"#, with: "/", options: .regularExpression)
        text = text.replacingOccurrences(of: #" */ *"#, with: "/", options: .regularExpression)
        while text.hasPrefix("/") {
            text.removeFirst()
        }
        guard !text.isEmpty else { return nil }

        let endsWithSlash = text.hasSuffix("/")
        var parts = text.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        if endsWithSlash {
            parts.removeLast()
        }

        let illegal = CharacterSet(charactersIn: "\\:*?\"<>|\0")
        var cleaned: [String] = []
        for part in parts {
            let trimmed = part.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, trimmed != ".", trimmed != ".." else { return nil }
            guard trimmed.rangeOfCharacter(from: illegal) == nil else { return nil }
            // Convert internal whitespace runs to single hyphens, preserving typed case.
            let hyphenated = trimmed.replacingOccurrences(of: #"\s+"#, with: "-", options: .regularExpression)
            guard !hyphenated.isEmpty, !hyphenated.hasPrefix(".") else { return nil }
            cleaned.append(hyphenated)
        }

        guard !cleaned.isEmpty else { return nil }
        return cleaned.joined(separator: "/") + ".md"
    }

    /// Human-readable title for the initial `# Heading` of a newly created note.
    static func initialTitle(forNotePath path: String) -> String {
        let split = self.split(notePath: path)
        let rawName: String
        if split.filename.caseInsensitiveCompare("README") == .orderedSame, !split.leafFolder.isEmpty {
            rawName = String(split.leafFolder.dropLast())
        } else {
            rawName = split.filename
        }
        return rawName
            .replacingOccurrences(of: "-", with: " ")
            .replacingOccurrences(of: "_", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

struct QuickOpenBreadcrumb: Equatable, Hashable {
    let directoryPath: String
    let title: String
    let icon: String?
}

struct QuickOpenScope: Equatable, Hashable {
    let directoryPath: String
    let breadcrumbs: [QuickOpenBreadcrumb]

    func popped() -> QuickOpenScope? {
        guard breadcrumbs.count > 1 else { return nil }
        let next = Array(breadcrumbs.dropLast())
        guard let lastDir = next.last?.directoryPath else { return nil }
        return QuickOpenScope(directoryPath: lastDir, breadcrumbs: next)
    }

    func truncated(to index: Int) -> QuickOpenScope? {
        guard breadcrumbs.indices.contains(index) else { return nil }
        let slice = Array(breadcrumbs.prefix(index + 1))
        guard let lastDir = slice.last?.directoryPath else { return nil }
        return QuickOpenScope(directoryPath: lastDir, breadcrumbs: slice)
    }
}

enum QuickOpenActionCategory: String, Equatable, Hashable {
    case quickAction
    case create
    case command

    var badgeLabel: String {
        switch self {
        case .quickAction: return "Quick Action"
        case .create: return "Create"
        case .command: return "Command"
        }
    }
}

struct QuickOpenActionDescriptor: Equatable, Hashable {
    let id: String
    let title: String
    let subtitle: String?
    let systemImage: String
    let keywords: [String]
    let category: QuickOpenActionCategory
    let acceptsTypedTitle: Bool
    let isDestructive: Bool
    let footerVerb: String
    let footerTarget: String

    init(
        id: String,
        title: String,
        subtitle: String?,
        systemImage: String,
        keywords: [String],
        category: QuickOpenActionCategory,
        acceptsTypedTitle: Bool,
        isDestructive: Bool = false,
        footerVerb: String,
        footerTarget: String
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.systemImage = systemImage
        self.keywords = keywords
        self.category = category
        self.acceptsTypedTitle = acceptsTypedTitle
        self.isDestructive = isDestructive
        self.footerVerb = footerVerb
        self.footerTarget = footerTarget
    }
}

struct QuickOpenItem: Identifiable, Equatable {
    enum Kind: Equatable {
        case note(path: String, title: String, icon: String?, isPinned: Bool, openCount: Int)
        case folder(path: String)
        case create(path: String)
        case action(descriptor: QuickOpenActionDescriptor, typedTitle: String?)
    }

    let kind: Kind
    let splitPath: QuickOpenPathFormatting.SplitPath
    let breadcrumbs: [QuickOpenBreadcrumb]
    let matchedPathIndices: Set<Int>
    let matchedTitleIndices: Set<Int>
    let logicalPath: String?
    let isFolderReadme: Bool
    let isHidden: Bool

    init(
        kind: Kind,
        splitPath: QuickOpenPathFormatting.SplitPath,
        breadcrumbs: [QuickOpenBreadcrumb] = [],
        matchedPathIndices: Set<Int>,
        matchedTitleIndices: Set<Int> = [],
        logicalPath: String? = nil,
        isFolderReadme: Bool = false,
        isHidden: Bool = false
    ) {
        self.kind = kind
        self.splitPath = splitPath
        self.breadcrumbs = breadcrumbs
        self.matchedPathIndices = matchedPathIndices
        self.matchedTitleIndices = matchedTitleIndices
        self.logicalPath = logicalPath
        self.isFolderReadme = isFolderReadme
        self.isHidden = isHidden
    }

    var id: String {
        switch kind {
        case .note(let path, _, _, _, _): return "note:\(path)"
        case .folder(let path): return "folder:\(path)"
        case .create(let path): return "create:\(path)"
        case .action(let descriptor, _): return "action:\(descriptor.id)"
        }
    }

    var notePath: String? {
        if case .note(let path, _, _, _, _) = kind { return path }
        return nil
    }

    var displayTitle: String {
        switch kind {
        case .note(let path, let title, _, _, _):
            let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? WorkspacePath.displayName(for: path) : trimmed
        case .folder(let path):
            let trimmed = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            if let last = trimmed.split(separator: "/").last {
                return String(last)
            }
            return trimmed.isEmpty ? "/" : trimmed
        case .create(let path):
            return QuickOpenPathFormatting.initialTitle(forNotePath: path)
        case .action(let descriptor, _):
            return descriptor.title
        }
    }

    var icon: String? {
        if case .note(_, _, let icon, _, _) = kind { return icon }
        return nil
    }

    var isPinned: Bool {
        if case .note(_, _, _, let isPinned, _) = kind { return isPinned }
        return false
    }

    var isCreate: Bool {
        if case .create = kind { return true }
        return false
    }

    var isFolder: Bool {
        if case .folder = kind { return true }
        return false
    }

    var isAction: Bool {
        if case .action = kind { return true }
        return false
    }

    var actionDescriptor: QuickOpenActionDescriptor? {
        if case .action(let descriptor, _) = kind { return descriptor }
        return nil
    }

    var actionTypedTitle: String? {
        if case .action(_, let typedTitle) = kind { return typedTitle }
        return nil
    }

    /// Text inserted into the input field when pressing `Tab`.
    var completionText: String {
        switch kind {
        case .note(let path, _, _, _, _):
            if let logicalPath {
                if logicalPath == "/" { return "" }
                let trimmed = String(logicalPath.dropFirst())
                return isFolderReadme ? "\(trimmed)/" : trimmed
            }
            if WorkspacePath.isReadme(path) {
                let dir = WorkspacePath.parentDirectory(of: path)
                return dir.isEmpty ? "" : "\(dir)/"
            }
            return LogicalPathCatalog.empty.companionDirectory(forStorage: path)
        case .folder(let path):
            return path.hasSuffix("/") ? path : path + "/"
        case .create(let path):
            if WorkspacePath.isReadme(path) {
                let dir = WorkspacePath.parentDirectory(of: path)
                return dir.isEmpty ? "" : "\(dir)/"
            }
            return LogicalPathCatalog.empty.companionDirectory(forStorage: path)
        case .action(let descriptor, _):
            return descriptor.title
        }
    }

    /// Target path displayed in the bottom footer (`Press ↵ to open/create <path>`).
    var footerTargetPath: String {
        switch kind {
        case .note(let path, _, _, _, _):
            if let logicalPath {
                if logicalPath == "/" { return "/" }
                return String(logicalPath.dropFirst())
            }
            if WorkspacePath.isReadme(path) {
                let dir = WorkspacePath.parentDirectory(of: path)
                return dir.isEmpty ? "/" : dir
            }
            return LogicalPathCatalog.empty.companionDirectory(forStorage: path)
        case .folder(let path):
            let dir = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            return dir.isEmpty ? "/" : dir
        case .create(let path):
            if WorkspacePath.isReadme(path) {
                let dir = WorkspacePath.parentDirectory(of: path)
                return dir.isEmpty ? "/" : dir
            }
            return LogicalPathCatalog.empty.companionDirectory(forStorage: path)
        case .action(let descriptor, let typedTitle):
            if let typedTitle, !typedTitle.isEmpty {
                return "\(descriptor.title) “\(typedTitle)”"
            }
            return descriptor.footerTarget
        }
    }

    var footerVerb: String {
        switch kind {
        case .create: return "create"
        case .action(let descriptor, _): return descriptor.footerVerb
        case .note, .folder: return "open"
        }
    }
}

enum QuickOpenSelection {
    static func resolve(currentID: String?, in items: [QuickOpenItem]) -> String? {
        if let currentID, items.contains(where: { $0.id == currentID }) {
            return currentID
        }
        return items.first?.id
    }

    static func moved(from currentID: String?, by delta: Int, in items: [QuickOpenItem]) -> String? {
        guard !items.isEmpty else { return nil }
        let currentIndex = currentID.flatMap { id in
            items.firstIndex(where: { $0.id == id })
        } ?? 0
        let nextIndex = (currentIndex + delta + items.count) % items.count
        return items[nextIndex].id
    }
}

enum QuickOpenRanker {
    /// Strips the leading active-scope breadcrumb prefix from an item's breadcrumbs
    /// so rows inside a scoped Quick Open never repeat the already-shown scope pill.
    static func relativeBreadcrumbs(
        for item: QuickOpenItem,
        in scope: QuickOpenScope?
    ) -> [QuickOpenBreadcrumb] {
        guard let scope, !scope.breadcrumbs.isEmpty else { return item.breadcrumbs }
        let prefixCount = scope.breadcrumbs.count
        guard item.breadcrumbs.count >= prefixCount else { return item.breadcrumbs }
        for index in 0..<prefixCount {
            if item.breadcrumbs[index].directoryPath.caseInsensitiveCompare(scope.breadcrumbs[index].directoryPath) != .orderedSame {
                return item.breadcrumbs
            }
        }
        return Array(item.breadcrumbs.dropFirst(prefixCount))
    }

    static func scopeForTab(
        item: QuickOpenItem,
        entries: [WorkspaceEntrySummary]
    ) -> QuickOpenScope? {
        let readmeByDir = makeReadmeDirectoryMap(from: entries)
        switch item.kind {
        case .folder(let path):
            let dir = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            guard !dir.isEmpty else { return nil }
            return QuickOpenScope(
                directoryPath: dir,
                breadcrumbs: makeBreadcrumbs(forDirectory: dir, readmeByDir: readmeByDir)
            )
        case .note(let path, _, _, _, _):
            let dir: String
            if item.isFolderReadme || WorkspacePath.isReadme(path) {
                dir = WorkspacePath.parentDirectory(of: path)
            } else if let logical = item.logicalPath, logical != "/" {
                dir = String(logical.dropFirst())
            } else {
                dir = LogicalPathCatalog.empty.companionDirectory(forStorage: path)
            }
            guard !dir.isEmpty else { return nil }
            return QuickOpenScope(
                directoryPath: dir,
                breadcrumbs: makeBreadcrumbs(forDirectory: dir, readmeByDir: readmeByDir)
            )
        case .create, .action:
            return nil
        }
    }

    static func rank(
        query rawQuery: String,
        entries: [WorkspaceEntrySummary],
        history: [String: QuickOpenHistoryEntry],
        activeFolder: String? = nil,
        scopeDirectory: String? = nil,
        scopedActions: [QuickOpenActionDescriptor] = [],
        commandsOnly: Bool = false,
        limit: Int = 50,
        includeHidden: Bool = false,
        isHiddenFolder: ((String) -> Bool)? = nil,
        pathCatalog existingPathCatalog: LogicalPathCatalog? = nil
    ) -> [QuickOpenItem] {
        let query = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let pathCatalog = existingPathCatalog ?? LogicalPathCatalog(storagePaths: entries.map(\.path))
        let normalizedScopeDir = scopeDirectory?.trimmingCharacters(in: CharacterSet(charactersIn: "/")) ?? ""
        let scopePrefixLower = normalizedScopeDir.isEmpty ? "" : normalizedScopeDir.lowercased() + "/"
        let normalizedActiveFolder = activeFolder?.trimmingCharacters(in: CharacterSet(charactersIn: "/")).lowercased() ?? ""
        let allVisibleEntries = includeHidden ? entries : entries.filter { !$0.isHidden }
        let visibleEntries = normalizedScopeDir.isEmpty
            ? allVisibleEntries
            : allVisibleEntries.filter { $0.path.lowercased().hasPrefix(scopePrefixLower) }

        if commandsOnly {
            return rankCommandsOnly(
                query: query,
                scopeDirectory: normalizedScopeDir,
                allEntries: entries,
                pathCatalog: pathCatalog,
                scopedActions: scopedActions,
                limit: limit
            )
        }

        if query.isEmpty {
            if !normalizedScopeDir.isEmpty {
                return rankScopedEmptyQuery(
                    scopeDirectory: normalizedScopeDir,
                    scopedEntries: visibleEntries,
                    allEntries: entries,
                    pathCatalog: pathCatalog,
                    history: history,
                    scopedActions: scopedActions,
                    limit: limit
                )
            }
            return rankEmptyQuery(
                entries: visibleEntries,
                allEntries: entries,
                pathCatalog: pathCatalog,
                history: history,
                activeFolder: normalizedActiveFolder,
                limit: limit
            )
        }

        let foldedQuery = query.lowercased()
        let normalizedQuery = QuickOpenPathFormatting.normalizedMatchPath(query)
        let strippedQuery = normalizedQuery.isEmpty ? query : normalizedQuery
        let foldedStrippedQuery = strippedQuery.lowercased()
        let existingLowerPaths = Set(entries.map { $0.path.lowercased() })
        let readmeByDir = makeReadmeDirectoryMap(from: entries, catalog: pathCatalog)

        struct ScoredCandidate {
            let item: QuickOpenItem
            let tier: Int
            let fuzzyScore: Int
            let isPinned: Bool
            let openCount: Int
            let lastOpenedAt: Date
            let isInActiveFolder: Bool
            let updatedAt: Date
            let sortPath: String
        }

        var scored: [ScoredCandidate] = []
        scored.reserveCapacity(visibleEntries.count + 8)

        for entry in visibleEntries {
            let isReadme = pathCatalog.isFolderReadme(forStorage: entry.path)
            let parentDir = WorkspacePath.parentDirectory(of: entry.path)
            let entryLogical = pathCatalog.logicalPath(forStorage: entry.path)
            let fullDisplayPath = entryLogical == "/" ? "/" : String(entryLogical.dropFirst())
            let displayPath: String = {
                if !scopePrefixLower.isEmpty, fullDisplayPath.lowercased().hasPrefix(scopePrefixLower) {
                    return String(fullDisplayPath.dropFirst(scopePrefixLower.count))
                }
                return fullDisplayPath
            }()
            let foldedPath = displayPath.lowercased()
            let split = QuickOpenPathFormatting.split(notePath: entry.path, in: pathCatalog)
            let foldedFilename = isReadme ? "" : split.filename.lowercased()
            let foldedTitle = entry.title.lowercased()
            let leafFolderName = split.leafFolder.hasSuffix("/") ? String(split.leafFolder.dropLast()) : split.leafFolder
            let foldedLeafFolder = leafFolderName.lowercased()
            let segments = foldedPath.split(separator: "/").map(String.init)

            let exactStoragePathMatch = entry.path.lowercased() == foldedQuery
                || entry.path.lowercased() == foldedStrippedQuery
            let pathMatch = QuickOpenFuzzyMatcher.match(query: strippedQuery, candidate: displayPath)
            let filenameMatch = isReadme ? nil : QuickOpenFuzzyMatcher.match(query: strippedQuery, candidate: split.filename)
            let titleMatch = entry.title.isEmpty ? nil : QuickOpenFuzzyMatcher.match(query: query, candidate: entry.title)

            guard exactStoragePathMatch || pathMatch != nil || filenameMatch != nil || titleMatch != nil else { continue }

            let tier: Int
            let fuzzyScore: Int
            let matchedIndices: Set<Int>

            if entry.path == query || entry.path == strippedQuery || displayPath == strippedQuery {
                tier = 0
                fuzzyScore = 10_000
                matchedIndices = Set(0..<displayPath.count)
            } else if exactStoragePathMatch || foldedPath == foldedStrippedQuery {
                tier = 1
                fuzzyScore = 9_500
                matchedIndices = Set(0..<displayPath.count)
            } else if foldedFilename == foldedStrippedQuery
                        || (isReadme && !foldedLeafFolder.isEmpty && foldedLeafFolder == foldedStrippedQuery)
                        || (!foldedTitle.isEmpty && foldedTitle == foldedQuery) {
                tier = 2
                let filenameExact = foldedFilename == foldedStrippedQuery
                let readmeFolderExact = isReadme && !foldedLeafFolder.isEmpty && foldedLeafFolder == foldedStrippedQuery
                fuzzyScore = filenameExact ? 9_200 : (readmeFolderExact ? 9_100 : 9_000)
                if filenameExact {
                    let offset = displayPath.count - split.filename.count
                    matchedIndices = Set(offset..<displayPath.count)
                } else if let pathMatch {
                    matchedIndices = Set(pathMatch.matchedIndices)
                } else {
                    matchedIndices = []
                }
            } else if foldedFilename.hasPrefix(foldedStrippedQuery)
                        || (isReadme && !foldedLeafFolder.isEmpty && foldedLeafFolder.hasPrefix(foldedStrippedQuery))
                        || (!foldedTitle.isEmpty && foldedTitle.hasPrefix(foldedQuery)) {
                tier = 3
                if foldedFilename.hasPrefix(foldedStrippedQuery) {
                    fuzzyScore = 8_200 - (split.filename.count - strippedQuery.count)
                    let offset = displayPath.count - split.filename.count
                    matchedIndices = Set(offset..<(offset + strippedQuery.count))
                } else if isReadme && !foldedLeafFolder.isEmpty && foldedLeafFolder.hasPrefix(foldedStrippedQuery) {
                    fuzzyScore = 8_100 - (leafFolderName.count - strippedQuery.count)
                    matchedIndices = Set(pathMatch?.matchedIndices ?? [])
                } else {
                    fuzzyScore = 8_000 - (entry.title.count - query.count)
                    matchedIndices = Set(pathMatch?.matchedIndices ?? [])
                }
            } else if segments.contains(foldedStrippedQuery) || foldedPath.hasPrefix(foldedStrippedQuery) {
                tier = 4
                let exactSegment = segments.contains(foldedStrippedQuery)
                fuzzyScore = (exactSegment ? 7_600 : 7_400) - min(displayPath.count, 100)
                if let range = foldedPath.range(of: foldedStrippedQuery) {
                    let start = foldedPath.distance(from: foldedPath.startIndex, to: range.lowerBound)
                    matchedIndices = Set(start..<(start + foldedStrippedQuery.count))
                } else {
                    matchedIndices = Set(pathMatch?.matchedIndices ?? [])
                }
            } else if segments.contains(where: { $0.hasPrefix(foldedStrippedQuery) })
                        || foldedFilename.contains(foldedStrippedQuery)
                        || (!foldedTitle.isEmpty && foldedTitle.contains(foldedQuery))
                        || foldedPath.contains(foldedStrippedQuery) {
                // Any contiguous substring match (filename, title, or path segment) beats scattered fuzzy matches.
                tier = 5
                let inFilename = foldedFilename.contains(foldedStrippedQuery)
                let inTitle = !foldedTitle.isEmpty && foldedTitle.contains(foldedQuery)
                let segmentPrefix = segments.contains(where: { $0.hasPrefix(foldedStrippedQuery) })
                fuzzyScore = (inFilename ? 6_300 : (inTitle ? 6_200 : (segmentPrefix ? 6_100 : 6_000))) - min(displayPath.count, 100)
                if let range = foldedPath.range(of: foldedStrippedQuery) {
                    let start = foldedPath.distance(from: foldedPath.startIndex, to: range.lowerBound)
                    matchedIndices = Set(start..<(start + foldedStrippedQuery.count))
                } else {
                    matchedIndices = Set(pathMatch?.matchedIndices ?? [])
                }
            } else {
                // Scattered fuzzy match: compare filename, title, and path scores on the same tier.
                tier = 6
                let bestFilename = filenameMatch.map { $0.score + 20 } ?? Int.min
                let bestPath = pathMatch?.score ?? Int.min
                let bestTitle = titleMatch.map { $0.score + 10 } ?? Int.min
                fuzzyScore = max(bestFilename, max(bestPath, bestTitle))
                if let filenameMatch, bestFilename >= bestPath && bestFilename >= bestTitle {
                    let offset = displayPath.count - split.filename.count
                    matchedIndices = Set(filenameMatch.matchedIndices.map { $0 + offset })
                } else if let pathMatch {
                    matchedIndices = Set(pathMatch.matchedIndices)
                } else {
                    matchedIndices = []
                }
            }

            let titleMatchIndices: Set<Int> = {
                guard !entry.title.isEmpty else { return [] }
                if foldedTitle == foldedQuery {
                    return Set(0..<entry.title.count)
                }
                if let range = entry.title.range(of: query, options: .caseInsensitive) {
                    let start = entry.title.distance(from: entry.title.startIndex, to: range.lowerBound)
                    let length = entry.title.distance(from: range.lowerBound, to: range.upperBound)
                    return Set(start..<(start + length))
                }
                if let titleMatch {
                    return Set(titleMatch.matchedIndices)
                }
                return []
            }()

            let hist = history[entry.path.lowercased()]
            let entryFolder = WorkspacePath.parentDirectory(of: entry.path).lowercased()
            let inActive = !normalizedActiveFolder.isEmpty && entryFolder == normalizedActiveFolder
            let item = QuickOpenItem(
                kind: .note(
                    path: entry.path,
                    title: entry.title,
                    icon: entry.icon,
                    isPinned: entry.isPinned,
                    openCount: hist?.openCount ?? 0
                ),
                splitPath: split,
                breadcrumbs: makeBreadcrumbs(forDirectory: parentDir, readmeByDir: readmeByDir),
                matchedPathIndices: matchedIndices,
                matchedTitleIndices: titleMatchIndices,
                logicalPath: entryLogical,
                isFolderReadme: isReadme,
                isHidden: entry.isHidden
            )
            scored.append(ScoredCandidate(
                item: item,
                tier: tier,
                fuzzyScore: fuzzyScore,
                isPinned: entry.isPinned,
                openCount: hist?.openCount ?? 0,
                lastOpenedAt: hist?.lastOpenedAt ?? .distantPast,
                isInActiveFolder: inActive,
                updatedAt: entry.updatedAt,
                sortPath: entry.path
            ))
        }

        // Also include existing folders so `Tab` can complete into a directory for creating a note inside it,
        // and so matching a folder name (e.g. "former" -> "Archive/Former Contacts/") ranks above arbitrary
        // child notes inside that folder (like "Archive/Former Contacts/_a.md").
        var folders = Set<String>()
        for entry in visibleEntries {
            var dir = WorkspacePath.parentDirectory(of: entry.path)
            while !dir.isEmpty {
                folders.insert(dir + "/")
                dir = WorkspacePath.parentDirectory(of: dir)
            }
        }
        for folder in folders {
            let folderDir = folder.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            if !scopePrefixLower.isEmpty, !folderDir.lowercased().hasPrefix(scopePrefixLower) {
                continue
            }
            let folderHidden = isHiddenFolder?(folderDir) ?? false
            if !includeHidden && folderHidden {
                continue
            }
            // Skip folder rows when that folder already has a README note, because opening either opens the same page.
            if existingLowerPaths.contains("\(folderDir.lowercased())/readme.md") {
                continue
            }
            if foldedQuery.hasSuffix("/") && folder.lowercased() == foldedQuery {
                continue
            }
            let relativeFolder: String = {
                if !scopePrefixLower.isEmpty, folder.lowercased().hasPrefix(scopePrefixLower) {
                    return String(folder.dropFirst(scopePrefixLower.count))
                }
                return folder
            }()
            let matchFolder = QuickOpenPathFormatting.normalizedMatchPath(relativeFolder)
            guard let match = QuickOpenFuzzyMatcher.match(query: strippedQuery, candidate: matchFolder) else { continue }
            let split = QuickOpenPathFormatting.split(folderPath: folder)
            let leafName = split.leafFolder.hasSuffix("/") ? String(split.leafFolder.dropLast()) : split.leafFolder
            let foldedLeaf = leafName.lowercased()
            let foldedFolder = relativeFolder.lowercased()

            let tier: Int
            let score: Int
            let matchedIndices: Set<Int>
            if foldedFolder == foldedStrippedQuery + "/" || foldedLeaf == foldedStrippedQuery {
                tier = 2
                score = 9_050 - min(folder.count, 100)
                if let range = foldedFolder.range(of: foldedStrippedQuery) {
                    let start = foldedFolder.distance(from: foldedFolder.startIndex, to: range.lowerBound)
                    matchedIndices = Set(start..<(start + foldedStrippedQuery.count))
                } else {
                    matchedIndices = Set(match.matchedIndices)
                }
            } else if foldedLeaf.hasPrefix(foldedStrippedQuery) || foldedFolder.hasPrefix(foldedStrippedQuery) {
                tier = 3
                score = (foldedLeaf.hasPrefix(foldedStrippedQuery) ? 8_050 : 7_950) - min(folder.count, 100)
                if let range = foldedFolder.range(of: foldedStrippedQuery) {
                    let start = foldedFolder.distance(from: foldedFolder.startIndex, to: range.lowerBound)
                    matchedIndices = Set(start..<(start + foldedStrippedQuery.count))
                } else {
                    matchedIndices = Set(match.matchedIndices)
                }
            } else if foldedLeaf.contains(foldedStrippedQuery) {
                tier = 5
                score = 6_250 - min(folder.count, 100)
                if let range = foldedFolder.range(of: foldedStrippedQuery) {
                    let start = foldedFolder.distance(from: foldedFolder.startIndex, to: range.lowerBound)
                    matchedIndices = Set(start..<(start + foldedStrippedQuery.count))
                } else {
                    matchedIndices = Set(match.matchedIndices)
                }
            } else {
                tier = 6
                score = match.score - 20
                matchedIndices = Set(match.matchedIndices)
            }
            let folderTitleIndices: Set<Int> = {
                if let range = leafName.range(of: strippedQuery, options: .caseInsensitive) {
                    let start = leafName.distance(from: leafName.startIndex, to: range.lowerBound)
                    let length = leafName.distance(from: range.lowerBound, to: range.upperBound)
                    return Set(start..<(start + length))
                }
                if let leafMatch = QuickOpenFuzzyMatcher.match(query: strippedQuery, candidate: leafName) {
                    return Set(leafMatch.matchedIndices)
                }
                return []
            }()
            let item = QuickOpenItem(
                kind: .folder(path: folder),
                splitPath: split,
                breadcrumbs: makeBreadcrumbs(forDirectory: folderDir, readmeByDir: readmeByDir),
                matchedPathIndices: matchedIndices,
                matchedTitleIndices: folderTitleIndices,
                isHidden: folderHidden
            )
            scored.append(ScoredCandidate(
                item: item,
                tier: tier,
                fuzzyScore: score,
                isPinned: false,
                openCount: 0,
                lastOpenedAt: .distantPast,
                isInActiveFolder: false,
                updatedAt: .distantPast,
                sortPath: folder
            ))
        }

        // Also match path-scoped actions & commands when scoped to a directory/note.
        var matchedActionIDs = Set<String>()
        if !normalizedScopeDir.isEmpty && !scopedActions.isEmpty {
            let actionScopeBreadcrumbs = makeBreadcrumbs(forDirectory: normalizedScopeDir, readmeByDir: readmeByDir)
            for action in scopedActions {
                let foldedActionTitle = action.title.lowercased()
                let titleMatch = QuickOpenFuzzyMatcher.match(query: query, candidate: action.title)
                let keywordMatch = action.keywords
                    .compactMap { QuickOpenFuzzyMatcher.match(query: query, candidate: $0) }
                    .max(by: { $0.score < $1.score })
                guard titleMatch != nil || keywordMatch != nil else { continue }

                let tier: Int
                let score: Int
                let titleIndices: Set<Int>
                if foldedActionTitle == foldedQuery {
                    tier = 2
                    score = 9_100
                    titleIndices = Set(0..<action.title.count)
                } else if foldedActionTitle.hasPrefix(foldedQuery) {
                    tier = 3
                    score = 8_000
                    titleIndices = Set(0..<min(query.count, action.title.count))
                } else if let range = action.title.range(of: query, options: .caseInsensitive) {
                    tier = 5
                    score = 6_200
                    let start = action.title.distance(from: action.title.startIndex, to: range.lowerBound)
                    let length = action.title.distance(from: range.lowerBound, to: range.upperBound)
                    titleIndices = Set(start..<(start + length))
                } else if let titleMatch {
                    tier = 6
                    score = titleMatch.score
                    titleIndices = Set(titleMatch.matchedIndices)
                } else {
                    tier = 6
                    score = (keywordMatch?.score ?? 0) - 40
                    titleIndices = []
                }

                matchedActionIDs.insert(action.id)
                let item = QuickOpenItem(
                    kind: .action(descriptor: action, typedTitle: nil),
                    splitPath: QuickOpenPathFormatting.SplitPath(parentPrefix: "", leafFolder: "", filename: ""),
                    breadcrumbs: actionScopeBreadcrumbs,
                    matchedPathIndices: [],
                    matchedTitleIndices: titleIndices
                )
                scored.append(ScoredCandidate(
                    item: item,
                    tier: tier,
                    fuzzyScore: score,
                    isPinned: false,
                    openCount: 0,
                    lastOpenedAt: .distantPast,
                    isInActiveFolder: false,
                    updatedAt: .distantPast,
                    sortPath: "action:\(action.title)"
                ))
            }
        }

        scored.sort { lhs, rhs in
            if lhs.tier != rhs.tier { return lhs.tier < rhs.tier }
            if lhs.fuzzyScore != rhs.fuzzyScore { return lhs.fuzzyScore > rhs.fuzzyScore }
            if lhs.isPinned != rhs.isPinned { return lhs.isPinned && !rhs.isPinned }
            if lhs.openCount != rhs.openCount { return lhs.openCount > rhs.openCount }
            if lhs.lastOpenedAt != rhs.lastOpenedAt { return lhs.lastOpenedAt > rhs.lastOpenedAt }
            if lhs.isInActiveFolder != rhs.isInActiveFolder { return lhs.isInActiveFolder && !rhs.isInActiveFolder }
            if lhs.updatedAt != rhs.updatedAt { return lhs.updatedAt > rhs.updatedAt }
            return lhs.sortPath.localizedCaseInsensitiveCompare(rhs.sortPath) == .orderedAscending
        }

        var results = Array(scored.prefix(limit).map(\.item))

        // Create-on-Enter target: if the typed path is valid and does not already exist,
        // place it first when there are no matching notes, or append it so the user can pick/create it.
        let trimmedRelativeQuery = query.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let rawCreateInput = normalizedScopeDir.isEmpty
            ? query
            : (trimmedRelativeQuery.isEmpty ? "" : "\(normalizedScopeDir)/\(trimmedRelativeQuery)")
        if let createPath = QuickOpenPathFormatting.normalizedCreatePath(from: rawCreateInput),
           !existingLowerPaths.contains(createPath.lowercased()),
           pathCatalog.resolveStoragePath(forLogical: LogicalPathCatalog.empty.logicalPath(forStorage: createPath)) == nil {
            let createDir = WorkspacePath.parentDirectory(of: createPath)
            let createBreadcrumbs = makeBreadcrumbs(forDirectory: createDir, readmeByDir: readmeByDir)
            let createItem = QuickOpenItem(
                kind: .create(path: createPath),
                splitPath: QuickOpenPathFormatting.split(notePath: createPath),
                breadcrumbs: createBreadcrumbs,
                matchedPathIndices: []
            )

            // When scoped, also offer creation-capable Quick Actions, New View, and New Contact
            // pre-bound to the typed title.
            var creationGroup: [QuickOpenItem] = [createItem]
            if !normalizedScopeDir.isEmpty && !scopedActions.isEmpty {
                let typedTitle = QuickOpenPathFormatting.initialTitle(forNotePath: createPath)
                let creationActions = scopedActions.filter { $0.acceptsTypedTitle && !matchedActionIDs.contains($0.id) }
                for action in creationActions {
                    creationGroup.append(QuickOpenItem(
                        kind: .action(descriptor: action, typedTitle: typedTitle.isEmpty ? nil : typedTitle),
                        splitPath: QuickOpenPathFormatting.SplitPath(parentPrefix: "", leafFolder: "", filename: ""),
                        breadcrumbs: createBreadcrumbs,
                        matchedPathIndices: []
                    ))
                }
            }

            let hasNoteOrActionMatch = results.contains { !$0.isFolder }
            if !hasNoteOrActionMatch {
                results.insert(contentsOf: creationGroup, at: 0)
            } else {
                let overflow = max(0, (results.count + creationGroup.count) - limit)
                if overflow > 0 {
                    results.removeLast(min(overflow, results.count))
                }
                results.append(contentsOf: creationGroup)
            }
        }

        return Array(results.prefix(limit))
    }

    private static func rankScopedEmptyQuery(
        scopeDirectory: String,
        scopedEntries: [WorkspaceEntrySummary],
        allEntries: [WorkspaceEntrySummary],
        pathCatalog: LogicalPathCatalog,
        history: [String: QuickOpenHistoryEntry],
        scopedActions: [QuickOpenActionDescriptor],
        limit: Int
    ) -> [QuickOpenItem] {
        let readmeByDir = makeReadmeDirectoryMap(from: allEntries, catalog: pathCatalog)
        let readmeTargetLower = "\(scopeDirectory.lowercased())/readme.md"
        let siblingNoteTargetLower = "\(scopeDirectory.lowercased()).md"
        let scopeBreadcrumbs = makeBreadcrumbs(forDirectory: scopeDirectory, readmeByDir: readmeByDir)

        var results: [QuickOpenItem] = []
        var excludedLowerPath: String?

        if let readmeEntry = allEntries.first(where: { $0.path.lowercased() == readmeTargetLower }) {
            excludedLowerPath = readmeEntry.path.lowercased()
            results.append(QuickOpenItem(
                kind: .note(
                    path: readmeEntry.path,
                    title: readmeEntry.title,
                    icon: readmeEntry.icon,
                    isPinned: readmeEntry.isPinned,
                    openCount: history[readmeEntry.path.lowercased()]?.openCount ?? 0
                ),
                splitPath: QuickOpenPathFormatting.split(notePath: readmeEntry.path, in: pathCatalog),
                breadcrumbs: scopeBreadcrumbs,
                matchedPathIndices: [],
                logicalPath: pathCatalog.logicalPath(forStorage: readmeEntry.path),
                isFolderReadme: true,
                isHidden: readmeEntry.isHidden
            ))
        } else if let siblingEntry = allEntries.first(where: { $0.path.lowercased() == siblingNoteTargetLower }) {
            excludedLowerPath = siblingEntry.path.lowercased()
            results.append(QuickOpenItem(
                kind: .note(
                    path: siblingEntry.path,
                    title: siblingEntry.title,
                    icon: siblingEntry.icon,
                    isPinned: siblingEntry.isPinned,
                    openCount: history[siblingEntry.path.lowercased()]?.openCount ?? 0
                ),
                splitPath: QuickOpenPathFormatting.split(notePath: siblingEntry.path, in: pathCatalog),
                breadcrumbs: scopeBreadcrumbs,
                matchedPathIndices: [],
                logicalPath: pathCatalog.logicalPath(forStorage: siblingEntry.path),
                isFolderReadme: false,
                isHidden: siblingEntry.isHidden
            ))
        } else {
            let folderPath = scopeDirectory + "/"
            results.append(QuickOpenItem(
                kind: .folder(path: folderPath),
                splitPath: QuickOpenPathFormatting.split(folderPath: folderPath),
                breadcrumbs: scopeBreadcrumbs,
                matchedPathIndices: []
            ))
        }

        let childEntries = scopedEntries.filter { $0.path.lowercased() != excludedLowerPath }
        let remainingLimit = max(0, limit - results.count)
        if remainingLimit > 0 {
            results.append(contentsOf: rankEmptyQuery(
                entries: childEntries,
                allEntries: allEntries,
                pathCatalog: pathCatalog,
                history: history,
                activeFolder: scopeDirectory.lowercased(),
                limit: remainingLimit
            ))
        }

        // Append scoped Quick Actions, creation options, and path-aware commands below child notes.
        for action in scopedActions {
            guard results.count < limit else { break }
            results.append(QuickOpenItem(
                kind: .action(descriptor: action, typedTitle: nil),
                splitPath: QuickOpenPathFormatting.SplitPath(parentPrefix: "", leafFolder: "", filename: ""),
                breadcrumbs: scopeBreadcrumbs,
                matchedPathIndices: []
            ))
        }

        return results
    }

    private static func rankCommandsOnly(
        query: String,
        scopeDirectory: String,
        allEntries: [WorkspaceEntrySummary],
        pathCatalog: LogicalPathCatalog,
        scopedActions: [QuickOpenActionDescriptor],
        limit: Int
    ) -> [QuickOpenItem] {
        guard !scopedActions.isEmpty else { return [] }
        let readmeByDir = makeReadmeDirectoryMap(from: allEntries, catalog: pathCatalog)
        let scopeBreadcrumbs = scopeDirectory.isEmpty
            ? []
            : makeBreadcrumbs(forDirectory: scopeDirectory, readmeByDir: readmeByDir)
        let emptySplit = QuickOpenPathFormatting.SplitPath(parentPrefix: "", leafFolder: "", filename: "")

        if query.isEmpty {
            return scopedActions.prefix(limit).map { action in
                QuickOpenItem(
                    kind: .action(descriptor: action, typedTitle: nil),
                    splitPath: emptySplit,
                    breadcrumbs: scopeBreadcrumbs,
                    matchedPathIndices: []
                )
            }
        }

        let foldedQuery = query.lowercased()
        var scored: [(item: QuickOpenItem, tier: Int, score: Int, index: Int)] = []
        var matchedIDs = Set<String>()

        for (index, action) in scopedActions.enumerated() {
            let foldedActionTitle = action.title.lowercased()
            let titleMatch = QuickOpenFuzzyMatcher.match(query: query, candidate: action.title)
            let keywordMatch = action.keywords
                .compactMap { QuickOpenFuzzyMatcher.match(query: query, candidate: $0) }
                .max(by: { $0.score < $1.score })
            guard titleMatch != nil || keywordMatch != nil else { continue }

            let tier: Int
            let score: Int
            let titleIndices: Set<Int>
            if foldedActionTitle == foldedQuery {
                tier = 2
                score = 9_100
                titleIndices = Set(0..<action.title.count)
            } else if foldedActionTitle.hasPrefix(foldedQuery) {
                tier = 3
                score = 8_000
                titleIndices = Set(0..<min(query.count, action.title.count))
            } else if let range = action.title.range(of: query, options: .caseInsensitive) {
                tier = 5
                score = 6_200
                let start = action.title.distance(from: action.title.startIndex, to: range.lowerBound)
                let length = action.title.distance(from: range.lowerBound, to: range.upperBound)
                titleIndices = Set(start..<(start + length))
            } else if let titleMatch {
                tier = 6
                score = titleMatch.score
                titleIndices = Set(titleMatch.matchedIndices)
            } else {
                tier = 6
                score = (keywordMatch?.score ?? 0) - 40
                titleIndices = []
            }

            matchedIDs.insert(action.id)
            scored.append((
                item: QuickOpenItem(
                    kind: .action(descriptor: action, typedTitle: nil),
                    splitPath: emptySplit,
                    breadcrumbs: scopeBreadcrumbs,
                    matchedPathIndices: [],
                    matchedTitleIndices: titleIndices
                ),
                tier: tier,
                score: score,
                index: index
            ))
        }

        scored.sort { lhs, rhs in
            if lhs.tier != rhs.tier { return lhs.tier < rhs.tier }
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            return lhs.index < rhs.index
        }

        var results = Array(scored.prefix(limit).map(\.item))
        if results.isEmpty {
            let typedTitle = query.trimmingCharacters(in: .whitespacesAndNewlines)
            for action in scopedActions where action.acceptsTypedTitle && !matchedIDs.contains(action.id) {
                guard results.count < limit else { break }
                results.append(QuickOpenItem(
                    kind: .action(descriptor: action, typedTitle: typedTitle.isEmpty ? nil : typedTitle),
                    splitPath: emptySplit,
                    breadcrumbs: scopeBreadcrumbs,
                    matchedPathIndices: []
                ))
            }
        }
        return results
    }

    private static func rankEmptyQuery(
        entries: [WorkspaceEntrySummary],
        allEntries: [WorkspaceEntrySummary],
        pathCatalog: LogicalPathCatalog,
        history: [String: QuickOpenHistoryEntry],
        activeFolder: String,
        limit: Int
    ) -> [QuickOpenItem] {
        let readmeByDir = makeReadmeDirectoryMap(from: allEntries, catalog: pathCatalog)
        let sorted = entries.sorted { lhs, rhs in
            if lhs.isPinned != rhs.isPinned { return lhs.isPinned && !rhs.isPinned }
            let lh = history[lhs.path.lowercased()]
            let rh = history[rhs.path.lowercased()]
            let lCount = lh?.openCount ?? 0
            let rCount = rh?.openCount ?? 0
            if lCount != rCount { return lCount > rCount }
            let lOpened = lh?.lastOpenedAt ?? .distantPast
            let rOpened = rh?.lastOpenedAt ?? .distantPast
            if lOpened != rOpened { return lOpened > rOpened }
            if !activeFolder.isEmpty {
                let lActive = WorkspacePath.parentDirectory(of: lhs.path).lowercased() == activeFolder
                let rActive = WorkspacePath.parentDirectory(of: rhs.path).lowercased() == activeFolder
                if lActive != rActive { return lActive && !rActive }
            }
            if lhs.updatedAt != rhs.updatedAt { return lhs.updatedAt > rhs.updatedAt }
            return lhs.path.localizedCaseInsensitiveCompare(rhs.path) == .orderedAscending
        }

        return sorted.prefix(limit).map { entry in
            let parentDir = WorkspacePath.parentDirectory(of: entry.path)
            return QuickOpenItem(
                kind: .note(
                    path: entry.path,
                    title: entry.title,
                    icon: entry.icon,
                    isPinned: entry.isPinned,
                    openCount: history[entry.path.lowercased()]?.openCount ?? 0
                ),
                splitPath: QuickOpenPathFormatting.split(notePath: entry.path, in: pathCatalog),
                breadcrumbs: makeBreadcrumbs(forDirectory: parentDir, readmeByDir: readmeByDir),
                matchedPathIndices: [],
                logicalPath: pathCatalog.logicalPath(forStorage: entry.path),
                isFolderReadme: pathCatalog.isFolderReadme(forStorage: entry.path),
                isHidden: entry.isHidden
            )
        }
    }

    private static func makeReadmeDirectoryMap(
        from entries: [WorkspaceEntrySummary],
        catalog existingCatalog: LogicalPathCatalog? = nil
    ) -> [String: WorkspaceEntrySummary] {
        let catalog = existingCatalog ?? LogicalPathCatalog(storagePaths: entries.map(\.path))
        var map: [String: WorkspaceEntrySummary] = [:]
        for entry in entries {
            let logical = catalog.logicalPath(forStorage: entry.path)
            let dirKey = logical.trimmingCharacters(in: CharacterSet(charactersIn: "/")).lowercased()
            map[dirKey] = entry
        }
        return map
    }

    private static func makeBreadcrumbs(
        forDirectory directory: String,
        readmeByDir: [String: WorkspaceEntrySummary]
    ) -> [QuickOpenBreadcrumb] {
        let trimmed = directory.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !trimmed.isEmpty else { return [] }
        let parts = trimmed.split(separator: "/").map(String.init)
        var crumbs: [QuickOpenBreadcrumb] = []
        crumbs.reserveCapacity(parts.count)
        var accumulated = ""
        for part in parts {
            accumulated = accumulated.isEmpty ? part : "\(accumulated)/\(part)"
            let readme = readmeByDir[accumulated.lowercased()]
            let rawTitle = readme?.title.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let title = rawTitle.isEmpty
                ? WorkspacePath.displayName(for: "\(accumulated)/README.md")
                : rawTitle
            crumbs.append(QuickOpenBreadcrumb(
                directoryPath: accumulated,
                title: title,
                icon: readme?.icon
            ))
        }
        return crumbs
    }
}
