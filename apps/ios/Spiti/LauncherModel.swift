import Foundation

// MARK: - Launcher Tabs & Persistent Keys

enum LauncherTab: Int, CaseIterable, Identifiable, Hashable, Sendable {
    case pinned = 1
    case recent = 2
    case commands = 3
    case paths = 4

    var id: Int { rawValue }

    var systemImage: String {
        switch self {
        case .pinned: return "pin"
        case .recent: return "clock"
        case .commands: return "command"
        case .paths: return "folder"
        }
    }

    var selectedSystemImage: String {
        switch self {
        case .pinned: return "pin.fill"
        case .recent: return "clock.fill"
        case .commands: return "command"
        case .paths: return "folder.fill"
        }
    }

    var title: String {
        switch self {
        case .pinned: return "Pinned"
        case .recent: return "Recent"
        case .commands: return "Commands"
        case .paths: return "Paths"
        }
    }

    var shortcutHint: String {
        "⌘\(rawValue)"
    }
}

/// Stable, Codable identity for any pinnable or MRU-tracked item in the unified launcher.
enum LauncherItemKey: Codable, Hashable, Sendable {
    case note(path: String)
    case folder(directory: String)
    case command(id: String)
    case scopedCommand(id: String, scopeDirectory: String)
    case quickAction(definedAtScopePath: String, actionID: String, anchorScopePath: String)

    static func notePath(_ rawPath: String) -> LauncherItemKey {
        .note(path: rawPath.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
    }

    static func folderDirectory(_ rawDirectory: String) -> LauncherItemKey {
        let dir = rawDirectory
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            .lowercased()
        return .folder(directory: dir)
    }

    static func globalCommand(id: String) -> LauncherItemKey {
        .command(id: id.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
    }

    static func boundCommand(id: String, scopeDirectory: String) -> LauncherItemKey {
        let dir = scopeDirectory
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            .lowercased()
        return .scopedCommand(
            id: id.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
            scopeDirectory: dir
        )
    }

    static func quickAction(resolved: ResolvedPathQuickAction) -> LauncherItemKey {
        .quickAction(
            definedAtScopePath: LayeredSettingsResolver.normalizePath(resolved.definedAtScopePath).lowercased(),
            actionID: resolved.action.id.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
            anchorScopePath: LayeredSettingsResolver.normalizePath(resolved.anchorScopePath).lowercased()
        )
    }

    var storageID: String {
        switch self {
        case .note(let path):
            return "note:\(path)"
        case .folder(let directory):
            return "folder:\(directory)"
        case .command(let id):
            return "cmd:\(id)"
        case .scopedCommand(let id, let scopeDirectory):
            return "scoped-cmd:\(id)@\(scopeDirectory)"
        case .quickAction(let definedAt, let actionID, let anchor):
            return "qa:\(definedAt)::\(actionID)@\(anchor)"
        }
    }
}

// MARK: - Launcher Pin Store & Unified History Store

final class LauncherPinStore {
    private let defaults: UserDefaults
    private let storageKey: String

    init(namespace: String, defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.storageKey = "spiti.launcherPins.v1.\(namespace)"
    }

    func pinnedKeys() -> [LauncherItemKey] {
        guard let data = defaults.data(forKey: storageKey),
              let decoded = try? JSONDecoder().decode([LauncherItemKey].self, from: data) else {
            return []
        }
        return decoded
    }

    func pinnedKeySet() -> Set<LauncherItemKey> {
        Set(pinnedKeys())
    }

    func isPinned(_ key: LauncherItemKey) -> Bool {
        pinnedKeySet().contains(key)
    }

    @discardableResult
    func togglePin(_ key: LauncherItemKey) -> Bool {
        togglePin(primaryKey: key, aliasKeys: [])
    }

    @discardableResult
    func togglePin(primaryKey: LauncherItemKey, aliasKeys: [LauncherItemKey]) -> Bool {
        var keys = pinnedKeys()
        let matching = Set([primaryKey] + aliasKeys)
        if keys.contains(where: { matching.contains($0) }) {
            keys.removeAll(where: { matching.contains($0) })
            save(keys)
            return false
        } else {
            keys.insert(primaryKey, at: 0)
            save(keys)
            return true
        }
    }

    func setPinned(_ pinned: Bool, for key: LauncherItemKey) {
        var keys = pinnedKeys()
        keys.removeAll(where: { $0 == key })
        if pinned {
            keys.insert(key, at: 0)
        }
        save(keys)
    }

    func clear() {
        defaults.removeObject(forKey: storageKey)
    }

    private func save(_ keys: [LauncherItemKey]) {
        guard let data = try? JSONEncoder().encode(keys) else { return }
        defaults.set(data, forKey: storageKey)
    }
}

struct LauncherHistoryEntry: Codable, Equatable, Sendable {
    let key: LauncherItemKey
    var useCount: Int
    var lastUsedAt: Date
}

final class LauncherHistoryStore {
    static let maxEntries = 100

    private let defaults: UserDefaults
    private let storageKey: String

    init(namespace: String, defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.storageKey = "spiti.launcherHistory.v1.\(namespace)"
    }

    func allEntries() -> [LauncherItemKey: LauncherHistoryEntry] {
        guard let data = defaults.data(forKey: storageKey),
              let decoded = try? JSONDecoder().decode([LauncherHistoryEntry].self, from: data) else {
            return [:]
        }
        var map: [LauncherItemKey: LauncherHistoryEntry] = [:]
        map.reserveCapacity(decoded.count)
        for entry in decoded {
            map[entry.key] = entry
        }
        return map
    }

    func sortedEntries() -> [LauncherHistoryEntry] {
        allEntries().values.sorted { lhs, rhs in
            if lhs.lastUsedAt != rhs.lastUsedAt {
                return lhs.lastUsedAt > rhs.lastUsedAt
            }
            if lhs.useCount != rhs.useCount {
                return lhs.useCount > rhs.useCount
            }
            return lhs.key.storageID < rhs.key.storageID
        }
    }

    func entry(for key: LauncherItemKey) -> LauncherHistoryEntry? {
        allEntries()[key]
    }

    func recordUse(key: LauncherItemKey, at date: Date = Date()) {
        var entries = allEntries()
        var current = entries[key] ?? LauncherHistoryEntry(key: key, useCount: 0, lastUsedAt: date)
        current.useCount += 1
        current.lastUsedAt = max(current.lastUsedAt, date)
        entries[key] = current
        save(entries)
    }

    func recordOpen(path: String, at date: Date = Date()) {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        recordUse(key: .notePath(trimmed), at: date)
    }

    func clear() {
        defaults.removeObject(forKey: storageKey)
    }

    private func save(_ entries: [LauncherItemKey: LauncherHistoryEntry]) {
        let sorted = entries.values.sorted { lhs, rhs in
            if lhs.lastUsedAt != rhs.lastUsedAt {
                return lhs.lastUsedAt > rhs.lastUsedAt
            }
            return lhs.useCount > rhs.useCount
        }
        let capped = Array(sorted.prefix(Self.maxEntries))
        guard let data = try? JSONEncoder().encode(capped) else { return }
        defaults.set(data, forKey: storageKey)
    }
}

// MARK: - Fuzzy Matcher & Path Formatting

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
    /// (e.g. `"projects/spiti"` -> `"projects/spiti.md"`, `"trips/Crete Plan"` -> `"trips/Crete-Plan.md"`).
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

enum CommandPalettePathFormatter {
    static func relativePath(for rawPath: String) -> String {
        if let normalized = WorkspacePath.normalize(rawPath) {
            return normalized
        }
        var trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasPrefix("/") {
            trimmed.removeFirst()
        }
        return trimmed
    }

    static func fullFilePath(for rawPath: String, mirrorFolderURL: URL) -> String {
        let relative = relativePath(for: rawPath)
        guard !relative.isEmpty else { return mirrorFolderURL.path }
        return mirrorFolderURL.appendingPathComponent(relative, isDirectory: false).path
    }

    static func wikilink(for rawPath: String, in catalog: LogicalPathCatalog = .empty) -> String {
        let relative = relativePath(for: rawPath)
        let logical = catalog.logicalPath(forStorage: relative)
        let inner = logical == "/" ? "README" : String(logical.dropFirst())
        return "[[\(inner)]]"
    }

    static func spitiLink(for rawPath: String, groupID: UUID?) -> String {
        let relative = relativePath(for: rawPath)
        if let deepLink = SpitiNoteDeepLink(groupID: groupID, path: relative) {
            return deepLink.url.absoluteString
        }
        var components = URLComponents()
        components.scheme = "spiti"
        components.host = "note"
        components.queryItems = [
            URLQueryItem(name: "group", value: groupID?.uuidString.lowercased() ?? SpitiNoteDeepLink.localGroupToken),
            URLQueryItem(name: "path", value: relative),
        ]
        return components.url?.absoluteString ?? "spiti://note?path=\(relative)"
    }
}

// MARK: - Breadcrumbs, Scope & Bound Targets

struct QuickOpenBreadcrumb: Equatable, Hashable {
    let directoryPath: String
    let title: String
    let icon: String?
}

struct LauncherScope: Equatable, Hashable {
    let directoryPath: String
    let breadcrumbs: [QuickOpenBreadcrumb]

    func popped() -> LauncherScope? {
        guard breadcrumbs.count > 1 else { return nil }
        let next = Array(breadcrumbs.dropLast())
        guard let lastDir = next.last?.directoryPath else { return nil }
        return LauncherScope(directoryPath: lastDir, breadcrumbs: next)
    }

    func truncated(to index: Int) -> LauncherScope? {
        guard breadcrumbs.indices.contains(index) else { return nil }
        let slice = Array(breadcrumbs.prefix(index + 1))
        guard let lastDir = slice.last?.directoryPath else { return nil }
        return LauncherScope(directoryPath: lastDir, breadcrumbs: slice)
    }

    /// Switching to Pinned (`⌘1`) or Recent (`⌘2`) exits any active path scope;
    /// Commands (`⌘3`) and Paths (`⌘4`) preserve it.
    static func resolvedScope(forSwitchingTo tab: LauncherTab, current: LauncherScope?) -> LauncherScope? {
        switch tab {
        case .pinned, .recent:
            return nil
        case .commands, .paths:
            return current
        }
    }
}

/// Human-readable target for a bound command or quick action (e.g. `[pod0-icon] Pod0`).
/// Rendered inline as `[action-icon] Action Title on [target-icon] Target` at root,
/// and omitted inside a scope where the scope chip already displays the target.
struct LauncherBoundTarget: Equatable, Hashable {
    let directoryPath: String
    let ownerNotePath: String?
    let title: String
    let icon: String?
}

// MARK: - Unified Commands & Launcher Items

enum LauncherCommandCategory: String, CaseIterable, Hashable, Sendable {
    case quickActions
    case create
    case note
    case clipboard
    case navigation
    case views
    case groups
    case window
    case settings

    var title: String {
        switch self {
        case .quickActions: return "Quick Action"
        case .create: return "Create"
        case .note: return "Note"
        case .clipboard: return "Clipboard"
        case .navigation: return "Navigation"
        case .views: return "Views"
        case .groups: return "Groups"
        case .window: return "Window"
        case .settings: return "Settings"
        }
    }
}

struct LauncherCommandDescriptor: Equatable, Hashable {
    let id: String
    let pinKey: LauncherItemKey
    let title: String
    /// Plain-language description only — NEVER a raw slash file path.
    let subtitle: String?
    let category: LauncherCommandCategory
    let systemImage: String
    let keywords: [String]
    let hotkeyAction: HotkeyAction?
    let acceptsTypedTitle: Bool
    let isDestructive: Bool
    let boundTarget: LauncherBoundTarget?
    let footerVerb: String

    init(
        id: String,
        pinKey: LauncherItemKey? = nil,
        title: String,
        subtitle: String? = nil,
        category: LauncherCommandCategory,
        systemImage: String,
        keywords: [String] = [],
        hotkeyAction: HotkeyAction? = nil,
        acceptsTypedTitle: Bool = false,
        isDestructive: Bool = false,
        boundTarget: LauncherBoundTarget? = nil,
        footerVerb: String = "run"
    ) {
        self.id = id
        self.pinKey = pinKey ?? .globalCommand(id: id)
        self.title = title
        self.subtitle = subtitle
        self.category = category
        self.systemImage = systemImage
        self.keywords = keywords
        self.hotkeyAction = hotkeyAction
        self.acceptsTypedTitle = acceptsTypedTitle
        self.isDestructive = isDestructive
        self.boundTarget = boundTarget
        self.footerVerb = footerVerb
    }
}

struct LauncherCommand {
    let descriptor: LauncherCommandDescriptor
    let perform: @MainActor (_ typedTitle: String?) -> Void

    var id: String { descriptor.id }
    var pinKey: LauncherItemKey { descriptor.pinKey }
}

struct LauncherItem: Identifiable, Equatable {
    enum Kind: Equatable {
        case note(path: String, title: String, icon: String?, openCount: Int)
        case folder(path: String)
        case create(path: String)
        case command(descriptor: LauncherCommandDescriptor, typedTitle: String?)
    }

    let kind: Kind
    let breadcrumbs: [QuickOpenBreadcrumb]
    let matchedTitleIndices: Set<Int>
    let isLauncherPinned: Bool
    let isHidden: Bool

    init(
        kind: Kind,
        breadcrumbs: [QuickOpenBreadcrumb] = [],
        matchedTitleIndices: Set<Int> = [],
        isLauncherPinned: Bool = false,
        isHidden: Bool = false
    ) {
        self.kind = kind
        self.breadcrumbs = breadcrumbs
        self.matchedTitleIndices = matchedTitleIndices
        self.isLauncherPinned = isLauncherPinned
        self.isHidden = isHidden
    }

    var id: String {
        switch kind {
        case .note(let path, _, _, _):
            return "note:\(path)"
        case .folder(let path):
            return "folder:\(path)"
        case .create(let path):
            return "create:\(path)"
        case .command(let descriptor, let typedTitle):
            if let typedTitle, !typedTitle.isEmpty {
                return "cmd:\(descriptor.pinKey.storageID):\(typedTitle)"
            }
            return "cmd:\(descriptor.pinKey.storageID)"
        }
    }

    var pinKey: LauncherItemKey? {
        switch kind {
        case .note(let path, _, _, _):
            return .notePath(path)
        case .folder(let path):
            return .folderDirectory(path)
        case .create:
            return nil
        case .command(let descriptor, _):
            return descriptor.pinKey
        }
    }

    var notePath: String? {
        if case .note(let path, _, _, _) = kind { return path }
        return nil
    }

    var folderPath: String? {
        if case .folder(let path) = kind { return path }
        return nil
    }

    var createPath: String? {
        if case .create(let path) = kind { return path }
        return nil
    }

    var commandDescriptor: LauncherCommandDescriptor? {
        if case .command(let descriptor, _) = kind { return descriptor }
        return nil
    }

    var commandTypedTitle: String? {
        if case .command(_, let typedTitle) = kind { return typedTitle }
        return nil
    }

    var boundTarget: LauncherBoundTarget? {
        commandDescriptor?.boundTarget
    }

    var displayTitle: String {
        switch kind {
        case .note(let path, let title, _, _):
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
        case .command(let descriptor, _):
            return descriptor.title
        }
    }

    var icon: String? {
        if case .note(_, _, let icon, _) = kind { return icon }
        return nil
    }

    var isCreate: Bool {
        if case .create = kind { return true }
        return false
    }

    var isFolder: Bool {
        if case .folder = kind { return true }
        return false
    }

    var isCommand: Bool {
        if case .command = kind { return true }
        return false
    }

    var footerVerb: String {
        switch kind {
        case .create: return "create"
        case .command(let descriptor, _): return descriptor.footerVerb
        case .note, .folder: return "open"
        }
    }

    /// Human-readable footer target label (NEVER exposes raw slash paths).
    var footerTargetLabel: String {
        switch kind {
        case .note, .folder:
            return displayTitle
        case .create:
            return displayTitle
        case .command(let descriptor, let typedTitle):
            if let typedTitle, !typedTitle.isEmpty {
                return "\(descriptor.title) “\(typedTitle)”"
            }
            if let target = descriptor.boundTarget {
                return "\(descriptor.title) on \(target.title)"
            }
            return descriptor.title
        }
    }
}

// MARK: - Selection Helpers

enum LauncherSelection {
    static func resolve(currentID: String?, in items: [LauncherItem]) -> String? {
        if let currentID, items.contains(where: { $0.id == currentID }) {
            return currentID
        }
        return items.first?.id
    }

    static func moved(from currentID: String?, by delta: Int, in items: [LauncherItem]) -> String? {
        guard !items.isEmpty else { return nil }
        guard let currentID,
              let index = items.firstIndex(where: { $0.id == currentID }) else {
            return delta >= 0 ? items.first?.id : items.last?.id
        }
        let count = items.count
        let nextIndex = ((index + delta) % count + count) % count
        return items[nextIndex].id
    }
}

// MARK: - Unified Launcher Ranker

enum LauncherRanker {
    /// Strips a leading `>` command prefix if present.
    static func parseCommandPrefix(_ rawQuery: String) -> (isCommandMode: Bool, query: String) {
        let trimmed = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix(">") {
            let inner = String(trimmed.dropFirst()).trimmingCharacters(in: .whitespacesAndNewlines)
            return (true, inner)
        }
        return (false, trimmed)
    }

    /// Strips the leading active-scope breadcrumb prefix from an item's breadcrumbs
    /// so rows inside a scoped launcher never repeat the already-shown scope chip.
    static func relativeBreadcrumbs(
        for item: LauncherItem,
        in scope: LauncherScope?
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

    /// Recovers canonical mixed-case directory path from workspace entries / path catalog
    /// when resolving lowercased persistent keys (pinned / MRU bound commands and quick actions).
    static func canonicalDirectoryPath(
        for rawDirectory: String,
        entries: [WorkspaceEntrySummary],
        pathCatalog existingCatalog: LogicalPathCatalog? = nil
    ) -> String {
        let trimmed = rawDirectory
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !trimmed.isEmpty else { return "" }
        let catalog = existingCatalog ?? LogicalPathCatalog(storagePaths: entries.map(\.path))
        if let ownerPath = catalog.resolveStoragePath(forLogical: "/\(trimmed)") {
            let companionDir = catalog.companionDirectory(forStorage: ownerPath)
            if !companionDir.isEmpty {
                return companionDir
            }
        }
        let lowerPrefix = trimmed.lowercased() + "/"
        if let sample = entries.first(where: { $0.path.lowercased().hasPrefix(lowerPrefix) }) {
            return String(sample.path.prefix(trimmed.count))
        }
        return trimmed
    }

    /// Returns all pin keys that identify a note (its direct note key plus its companion folder key,
    /// in case the folder was pinned before gaining a README/owning note).
    static func pinKeys(
        forNotePath path: String,
        pathCatalog: LogicalPathCatalog
    ) -> [LauncherItemKey] {
        let noteKey = LauncherItemKey.notePath(path)
        let companionDir = pathCatalog.companionDirectory(forStorage: path)
        guard !companionDir.isEmpty else { return [noteKey] }
        return [noteKey, .folderDirectory(companionDir)]
    }

    static func isPinnedNote(
        path: String,
        in pinnedSet: Set<LauncherItemKey>,
        pathCatalog: LogicalPathCatalog
    ) -> Bool {
        pinKeys(forNotePath: path, pathCatalog: pathCatalog).contains(where: { pinnedSet.contains($0) })
    }

    /// Resolves a human-readable `LauncherBoundTarget` for a workspace directory or note path.
    static func resolveTarget(
        forDirectory rawDirectory: String,
        entries: [WorkspaceEntrySummary],
        pathCatalog existingCatalog: LogicalPathCatalog? = nil
    ) -> LauncherBoundTarget {
        let catalog = existingCatalog ?? LogicalPathCatalog(storagePaths: entries.map(\.path))
        let dir = rawDirectory
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let logical = dir.isEmpty ? WorkspacePath.rootLogicalPath : "/\(dir)"
        if let ownerPath = catalog.resolveStoragePath(forLogical: logical),
           let entry = entries.first(where: { $0.path.caseInsensitiveCompare(ownerPath) == .orderedSame }) {
            let trimmedTitle = entry.title.trimmingCharacters(in: .whitespacesAndNewlines)
            let title = trimmedTitle.isEmpty
                ? (dir.isEmpty ? "Home" : WorkspacePath.displayName(forDirectory: dir))
                : trimmedTitle
            return LauncherBoundTarget(
                directoryPath: dir,
                ownerNotePath: entry.path,
                title: title,
                icon: entry.icon
            )
        }
        let fallbackTitle = dir.isEmpty ? "Home" : WorkspacePath.displayName(forDirectory: dir)
        return LauncherBoundTarget(
            directoryPath: dir,
            ownerNotePath: nil,
            title: fallbackTitle,
            icon: nil
        )
    }

    static func scopeForTab(
        item: LauncherItem,
        entries: [WorkspaceEntrySummary],
        pathCatalog existingPathCatalog: LogicalPathCatalog? = nil
    ) -> LauncherScope? {
        let catalog = existingPathCatalog ?? LogicalPathCatalog(storagePaths: entries.map(\.path))
        let readmeByDir = makeReadmeDirectoryMap(from: entries, catalog: catalog)
        switch item.kind {
        case .folder(let path):
            let dir = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            guard !dir.isEmpty else { return nil }
            return LauncherScope(
                directoryPath: dir,
                breadcrumbs: makeBreadcrumbs(forDirectory: dir, readmeByDir: readmeByDir)
            )
        case .note(let path, _, _, _):
            let dir = catalog.companionDirectory(forStorage: path)
            guard !dir.isEmpty else { return nil }
            return LauncherScope(
                directoryPath: dir,
                breadcrumbs: makeBreadcrumbs(forDirectory: dir, readmeByDir: readmeByDir)
            )
        case .create, .command:
            return nil
        }
    }

    static func rank(
        tab: LauncherTab,
        query rawQuery: String,
        entries: [WorkspaceEntrySummary],
        pinnedKeys: [LauncherItemKey] = [],
        history: [LauncherItemKey: LauncherHistoryEntry] = [:],
        globalCommands: [LauncherCommandDescriptor] = [],
        scopedCommands: [LauncherCommandDescriptor] = [],
        resolvedKeyCommands: [LauncherItemKey: LauncherCommandDescriptor] = [:],
        activeFolder: String? = nil,
        scopeDirectory: String? = nil,
        limit: Int = 50,
        includeHidden: Bool = false,
        isHiddenFolder: ((String) -> Bool)? = nil,
        pathCatalog existingPathCatalog: LogicalPathCatalog? = nil
    ) -> [LauncherItem] {
        let parsed = parseCommandPrefix(rawQuery)
        let query = parsed.query
        let pathCatalog = existingPathCatalog ?? LogicalPathCatalog(storagePaths: entries.map(\.path))
        let normalizedScopeDir = scopeDirectory?.trimmingCharacters(in: CharacterSet(charactersIn: "/")) ?? ""
        let normalizedActiveFolder = activeFolder?.trimmingCharacters(in: CharacterSet(charactersIn: "/")).lowercased() ?? ""
        let pinnedSet = Set(pinnedKeys)
        let allVisibleEntries = includeHidden ? entries : entries.filter { !$0.isHidden }
        let readmeByDir = makeReadmeDirectoryMap(from: entries, catalog: pathCatalog)

        // Leading `>` forces command-only mode anywhere (scoped or root).
        if parsed.isCommandMode {
            let activeCommands = normalizedScopeDir.isEmpty ? globalCommands : scopedCommands
            return rankCommandsOnly(
                query: query,
                commands: activeCommands,
                history: history,
                pinnedSet: pinnedSet,
                limit: limit
            )
        }

        // Inside a path scope (drilled in via Tab):
        if !normalizedScopeDir.isEmpty {
            if tab == .commands {
                return rankCommandsOnly(
                    query: query,
                    commands: scopedCommands,
                    history: history,
                    pinnedSet: pinnedSet,
                    limit: limit
                )
            }
            return rankScoped(
                query: query,
                scopeDirectory: normalizedScopeDir,
                allEntries: entries,
                visibleEntries: allVisibleEntries,
                pathCatalog: pathCatalog,
                readmeByDir: readmeByDir,
                history: history,
                pinnedSet: pinnedSet,
                scopedCommands: scopedCommands,
                includeHidden: includeHidden,
                isHiddenFolder: isHiddenFolder,
                limit: limit
            )
        }

        // At root: dispatch by active LauncherTab.
        switch tab {
        case .pinned:
            return rankPinned(
                query: query,
                pinnedKeys: pinnedKeys,
                allEntries: entries,
                visibleEntries: allVisibleEntries,
                pathCatalog: pathCatalog,
                readmeByDir: readmeByDir,
                history: history,
                globalCommands: globalCommands,
                resolvedKeyCommands: resolvedKeyCommands,
                includeHidden: includeHidden,
                isHiddenFolder: isHiddenFolder,
                limit: limit
            )

        case .recent:
            if query.isEmpty {
                return rankRecentEmptyQuery(
                    allEntries: entries,
                    visibleEntries: allVisibleEntries,
                    pathCatalog: pathCatalog,
                    readmeByDir: readmeByDir,
                    history: history,
                    pinnedSet: pinnedSet,
                    globalCommands: globalCommands,
                    resolvedKeyCommands: resolvedKeyCommands,
                    activeFolder: normalizedActiveFolder,
                    includeHidden: includeHidden,
                    isHiddenFolder: isHiddenFolder,
                    limit: limit
                )
            }
            return rankUnifiedSearch(
                query: query,
                allEntries: entries,
                visibleEntries: allVisibleEntries,
                pathCatalog: pathCatalog,
                readmeByDir: readmeByDir,
                history: history,
                pinnedSet: pinnedSet,
                commands: globalCommands,
                activeFolder: normalizedActiveFolder,
                includeHidden: includeHidden,
                isHiddenFolder: isHiddenFolder,
                limit: limit
            )

        case .commands:
            return rankCommandsOnly(
                query: query,
                commands: globalCommands,
                history: history,
                pinnedSet: pinnedSet,
                limit: limit
            )

        case .paths:
            if query.isEmpty {
                return rankPathsEmptyQuery(
                    entries: allVisibleEntries,
                    pathCatalog: pathCatalog,
                    readmeByDir: readmeByDir,
                    history: history,
                    pinnedSet: pinnedSet,
                    activeFolder: normalizedActiveFolder,
                    limit: limit
                )
            }
            return rankUnifiedSearch(
                query: query,
                allEntries: entries,
                visibleEntries: allVisibleEntries,
                pathCatalog: pathCatalog,
                readmeByDir: readmeByDir,
                history: history,
                pinnedSet: pinnedSet,
                commands: [], // Paths only at root
                activeFolder: normalizedActiveFolder,
                includeHidden: includeHidden,
                isHiddenFolder: isHiddenFolder,
                limit: limit
            )
        }
    }

    // MARK: - Key Resolution for Pinned & Recent

    private static func resolveKey(
        _ key: LauncherItemKey,
        allEntries: [WorkspaceEntrySummary],
        visibleEntries: [WorkspaceEntrySummary],
        pathCatalog: LogicalPathCatalog,
        readmeByDir: [String: WorkspaceEntrySummary],
        history: [LauncherItemKey: LauncherHistoryEntry],
        pinnedSet: Set<LauncherItemKey>,
        commandLookup: [LauncherItemKey: LauncherCommandDescriptor],
        includeHidden: Bool,
        isHiddenFolder: ((String) -> Bool)?
    ) -> LauncherItem? {
        switch key {
        case .note(let lowerPath):
            guard let entry = visibleEntries.first(where: { $0.path.lowercased() == lowerPath }) else {
                return nil
            }
            let parentDir = WorkspacePath.parentDirectory(of: entry.path)
            return LauncherItem(
                kind: .note(
                    path: entry.path,
                    title: entry.title,
                    icon: entry.icon,
                    openCount: history[key]?.useCount ?? 0
                ),
                breadcrumbs: makeBreadcrumbs(forDirectory: parentDir, readmeByDir: readmeByDir),
                isLauncherPinned: isPinnedNote(path: entry.path, in: pinnedSet, pathCatalog: pathCatalog),
                isHidden: entry.isHidden
            )

        case .folder(let lowerDir):
            guard !lowerDir.isEmpty else { return nil }
            // If the folder gained an owning note/README, resolve to that note cleanly.
            if let ownerPath = pathCatalog.resolveStoragePath(forLogical: "/\(lowerDir)"),
               let entry = visibleEntries.first(where: { $0.path.caseInsensitiveCompare(ownerPath) == .orderedSame }) {
                let parentDir = WorkspacePath.parentDirectory(of: entry.path)
                let noteKey = LauncherItemKey.notePath(entry.path)
                return LauncherItem(
                    kind: .note(
                        path: entry.path,
                        title: entry.title,
                        icon: entry.icon,
                        openCount: history[noteKey]?.useCount ?? history[key]?.useCount ?? 0
                    ),
                    breadcrumbs: makeBreadcrumbs(forDirectory: parentDir, readmeByDir: readmeByDir),
                    isLauncherPinned: pinnedSet.contains(key) || pinnedSet.contains(noteKey),
                    isHidden: entry.isHidden
                )
            }
            let prefix = lowerDir + "/"
            guard let sampleEntry = allEntries.first(where: { $0.path.lowercased().hasPrefix(prefix) }) else {
                return nil
            }
            let folderHidden = isHiddenFolder?(lowerDir) ?? false
            if !includeHidden && folderHidden { return nil }
            // Preserve original casing from workspace paths.
            let casedDir = String(sampleEntry.path.prefix(lowerDir.count))
            let parentDir = WorkspacePath.parentDirectory(of: casedDir)
            return LauncherItem(
                kind: .folder(path: casedDir + "/"),
                breadcrumbs: makeBreadcrumbs(forDirectory: parentDir, readmeByDir: readmeByDir),
                isLauncherPinned: pinnedSet.contains(key),
                isHidden: folderHidden
            )

        case .command, .scopedCommand, .quickAction:
            guard let descriptor = commandLookup[key] else { return nil }
            return LauncherItem(
                kind: .command(descriptor: descriptor, typedTitle: nil),
                breadcrumbs: [],
                isLauncherPinned: pinnedSet.contains(key),
                isHidden: false
            )
        }
    }

    private static func makeCommandLookup(
        globalCommands: [LauncherCommandDescriptor],
        resolvedKeyCommands: [LauncherItemKey: LauncherCommandDescriptor]
    ) -> [LauncherItemKey: LauncherCommandDescriptor] {
        var map = resolvedKeyCommands
        for cmd in globalCommands {
            if map[cmd.pinKey] == nil {
                map[cmd.pinKey] = cmd
            }
        }
        return map
    }

    // MARK: - Tab 1: Pinned

    private static func rankPinned(
        query: String,
        pinnedKeys: [LauncherItemKey],
        allEntries: [WorkspaceEntrySummary],
        visibleEntries: [WorkspaceEntrySummary],
        pathCatalog: LogicalPathCatalog,
        readmeByDir: [String: WorkspaceEntrySummary],
        history: [LauncherItemKey: LauncherHistoryEntry],
        globalCommands: [LauncherCommandDescriptor],
        resolvedKeyCommands: [LauncherItemKey: LauncherCommandDescriptor],
        includeHidden: Bool,
        isHiddenFolder: ((String) -> Bool)?,
        limit: Int
    ) -> [LauncherItem] {
        guard !pinnedKeys.isEmpty else { return [] }
        let pinnedSet = Set(pinnedKeys)
        let commandLookup = makeCommandLookup(globalCommands: globalCommands, resolvedKeyCommands: resolvedKeyCommands)

        var resolvedItems: [LauncherItem] = []
        var seenIDs = Set<String>()
        for key in pinnedKeys {
            guard let item = resolveKey(
                key,
                allEntries: allEntries,
                visibleEntries: visibleEntries,
                pathCatalog: pathCatalog,
                readmeByDir: readmeByDir,
                history: history,
                pinnedSet: pinnedSet,
                commandLookup: commandLookup,
                includeHidden: includeHidden,
                isHiddenFolder: isHiddenFolder
            ) else { continue }
            if seenIDs.insert(item.id).inserted {
                resolvedItems.append(item)
            }
        }

        if query.isEmpty {
            return Array(resolvedItems.prefix(limit))
        }

        let tokens = query.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        var scored: [(item: LauncherItem, score: Int, index: Int)] = []
        for (index, item) in resolvedItems.enumerated() {
            guard let match = scorePinnedItem(item, query: query, tokens: tokens) else { continue }
            let highlighted = LauncherItem(
                kind: item.kind,
                breadcrumbs: item.breadcrumbs,
                matchedTitleIndices: match.titleIndices,
                isLauncherPinned: item.isLauncherPinned,
                isHidden: item.isHidden
            )
            scored.append((highlighted, match.score, index))
        }
        scored.sort { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            return lhs.index < rhs.index
        }
        return Array(scored.prefix(limit).map(\.item))
    }

    private static func scorePinnedItem(
        _ item: LauncherItem,
        query: String,
        tokens: [String]
    ) -> (score: Int, titleIndices: Set<Int>)? {
        switch item.kind {
        case .command(let descriptor, _):
            return evaluateCommand(descriptor: descriptor, query: query, tokens: tokens)
        case .note(_, _, _, _), .folder(_), .create(_):
            var bestScore: Int?
            var titleIndices: Set<Int> = []
            if let m = QuickOpenFuzzyMatcher.match(query: query, candidate: item.displayTitle) {
                bestScore = m.score + 200
                titleIndices = Set(m.matchedIndices)
            }
            let crumbText = item.breadcrumbs.map(\.title).joined(separator: " ")
            if !crumbText.isEmpty,
               let m = QuickOpenFuzzyMatcher.match(query: query, candidate: "\(crumbText) \(item.displayTitle)") {
                let s = m.score + 100
                if bestScore == nil || s > bestScore! { bestScore = s }
            }
            if bestScore == nil && tokens.count > 1 {
                let combined = "\(crumbText) \(item.displayTitle)"
                var total = 0
                for token in tokens {
                    guard let m = QuickOpenFuzzyMatcher.match(query: token, candidate: combined) else {
                        return nil
                    }
                    total += m.score
                }
                bestScore = total
            }
            guard let score = bestScore else { return nil }
            return (score, titleIndices)
        }
    }

    // MARK: - Tab 2: Recent (Empty Query)

    private static func rankRecentEmptyQuery(
        allEntries: [WorkspaceEntrySummary],
        visibleEntries: [WorkspaceEntrySummary],
        pathCatalog: LogicalPathCatalog,
        readmeByDir: [String: WorkspaceEntrySummary],
        history: [LauncherItemKey: LauncherHistoryEntry],
        pinnedSet: Set<LauncherItemKey>,
        globalCommands: [LauncherCommandDescriptor],
        resolvedKeyCommands: [LauncherItemKey: LauncherCommandDescriptor],
        activeFolder: String,
        includeHidden: Bool,
        isHiddenFolder: ((String) -> Bool)?,
        limit: Int
    ) -> [LauncherItem] {
        let commandLookup = makeCommandLookup(globalCommands: globalCommands, resolvedKeyCommands: resolvedKeyCommands)
        let sortedHistory = history.values.sorted { lhs, rhs in
            if lhs.lastUsedAt != rhs.lastUsedAt {
                return lhs.lastUsedAt > rhs.lastUsedAt
            }
            if lhs.useCount != rhs.useCount {
                return lhs.useCount > rhs.useCount
            }
            return lhs.key.storageID < rhs.key.storageID
        }

        var results: [LauncherItem] = []
        var seenIDs = Set<String>()

        for entry in sortedHistory {
            guard results.count < limit else { break }
            guard let item = resolveKey(
                entry.key,
                allEntries: allEntries,
                visibleEntries: visibleEntries,
                pathCatalog: pathCatalog,
                readmeByDir: readmeByDir,
                history: history,
                pinnedSet: pinnedSet,
                commandLookup: commandLookup,
                includeHidden: includeHidden,
                isHiddenFolder: isHiddenFolder
            ) else { continue }
            if seenIDs.insert(item.id).inserted {
                results.append(item)
            }
        }

        // Cold-start / sparse fallback: append recent/workspace-pinned notes so the list is never blank.
        if results.count < limit {
            let fallbackNotes = rankPathsEmptyQuery(
                entries: visibleEntries,
                pathCatalog: pathCatalog,
                readmeByDir: readmeByDir,
                history: history,
                pinnedSet: pinnedSet,
                activeFolder: activeFolder,
                limit: limit
            )
            for item in fallbackNotes {
                guard results.count < limit else { break }
                if seenIDs.insert(item.id).inserted {
                    results.append(item)
                }
            }
        }

        return results
    }

    // MARK: - Tab 3: Commands Only

    private static func rankCommandsOnly(
        query: String,
        commands: [LauncherCommandDescriptor],
        history: [LauncherItemKey: LauncherHistoryEntry],
        pinnedSet: Set<LauncherItemKey>,
        limit: Int
    ) -> [LauncherItem] {
        guard !commands.isEmpty else { return [] }

        if query.isEmpty {
            var recentItems: [(date: Date, cmd: LauncherCommandDescriptor)] = []
            var restItems: [LauncherCommandDescriptor] = []
            for cmd in commands {
                if let hist = history[cmd.pinKey] {
                    recentItems.append((hist.lastUsedAt, cmd))
                } else {
                    restItems.append(cmd)
                }
            }
            recentItems.sort { $0.date > $1.date }
            let ordered = recentItems.map(\.cmd) + restItems
            return ordered.prefix(limit).map { cmd in
                LauncherItem(
                    kind: .command(descriptor: cmd, typedTitle: nil),
                    isLauncherPinned: pinnedSet.contains(cmd.pinKey)
                )
            }
        }

        let tokens = query.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        var scored: [(index: Int, item: LauncherItem, score: Int)] = []
        scored.reserveCapacity(commands.count)
        var matchedIDs = Set<String>()

        for (index, cmd) in commands.enumerated() {
            guard let eval = evaluateCommand(descriptor: cmd, query: query, tokens: tokens) else {
                continue
            }
            let recencyBoost = history[cmd.pinKey] != nil ? 16 : 0
            let pinBoost = pinnedSet.contains(cmd.pinKey) ? 12 : 0
            matchedIDs.insert(cmd.id)
            scored.append((
                index: index,
                item: LauncherItem(
                    kind: .command(descriptor: cmd, typedTitle: nil),
                    matchedTitleIndices: eval.titleIndices,
                    isLauncherPinned: pinnedSet.contains(cmd.pinKey)
                ),
                score: eval.score + recencyBoost + pinBoost
            ))
        }

        scored.sort { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            return lhs.index < rhs.index
        }

        var results = Array(scored.prefix(limit).map(\.item))
        if results.isEmpty {
            for cmd in commands where cmd.acceptsTypedTitle && !matchedIDs.contains(cmd.id) {
                guard results.count < limit else { break }
                results.append(LauncherItem(
                    kind: .command(descriptor: cmd, typedTitle: query),
                    isLauncherPinned: pinnedSet.contains(cmd.pinKey)
                ))
            }
        }
        return results
    }

    // MARK: - Tab 4 (Empty): Paths Only

    private static func rankPathsEmptyQuery(
        entries: [WorkspaceEntrySummary],
        pathCatalog: LogicalPathCatalog,
        readmeByDir: [String: WorkspaceEntrySummary],
        history: [LauncherItemKey: LauncherHistoryEntry],
        pinnedSet: Set<LauncherItemKey>,
        activeFolder: String,
        limit: Int
    ) -> [LauncherItem] {
        let sorted = entries.sorted { lhs, rhs in
            let lKey = LauncherItemKey.notePath(lhs.path)
            let rKey = LauncherItemKey.notePath(rhs.path)
            if lhs.isPinned != rhs.isPinned { return lhs.isPinned && !rhs.isPinned }
            let lh = history[lKey]
            let rh = history[rKey]
            let lCount = lh?.useCount ?? 0
            let rCount = rh?.useCount ?? 0
            if lCount != rCount { return lCount > rCount }
            let lOpened = lh?.lastUsedAt ?? .distantPast
            let rOpened = rh?.lastUsedAt ?? .distantPast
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
            let key = LauncherItemKey.notePath(entry.path)
            return LauncherItem(
                kind: .note(
                    path: entry.path,
                    title: entry.title,
                    icon: entry.icon,
                    openCount: history[key]?.useCount ?? 0
                ),
                breadcrumbs: makeBreadcrumbs(forDirectory: parentDir, readmeByDir: readmeByDir),
                isLauncherPinned: isPinnedNote(path: entry.path, in: pinnedSet, pathCatalog: pathCatalog),
                isHidden: entry.isHidden
            )
        }
    }

    // MARK: - Scoped Ranking (Drilled into a Path via Tab)

    private static func rankScoped(
        query: String,
        scopeDirectory: String,
        allEntries: [WorkspaceEntrySummary],
        visibleEntries: [WorkspaceEntrySummary],
        pathCatalog: LogicalPathCatalog,
        readmeByDir: [String: WorkspaceEntrySummary],
        history: [LauncherItemKey: LauncherHistoryEntry],
        pinnedSet: Set<LauncherItemKey>,
        scopedCommands: [LauncherCommandDescriptor],
        includeHidden: Bool,
        isHiddenFolder: ((String) -> Bool)?,
        limit: Int
    ) -> [LauncherItem] {
        let scopePrefixLower = scopeDirectory.lowercased() + "/"
        let scopedEntries = visibleEntries.filter { $0.path.lowercased().hasPrefix(scopePrefixLower) }

        if query.isEmpty {
            let scopeBreadcrumbs = makeBreadcrumbs(forDirectory: scopeDirectory, readmeByDir: readmeByDir)
            var results: [LauncherItem] = []
            var excludedLowerPath: String?

            if let ownerStoragePath = pathCatalog.resolveStoragePath(forLogical: "/\(scopeDirectory)"),
               let ownerEntry = allEntries.first(where: { $0.path.caseInsensitiveCompare(ownerStoragePath) == .orderedSame }) {
                excludedLowerPath = ownerEntry.path.lowercased()
                let key = LauncherItemKey.notePath(ownerEntry.path)
                results.append(LauncherItem(
                    kind: .note(
                        path: ownerEntry.path,
                        title: ownerEntry.title,
                        icon: ownerEntry.icon,
                        openCount: history[key]?.useCount ?? 0
                    ),
                    breadcrumbs: scopeBreadcrumbs,
                    isLauncherPinned: isPinnedNote(path: ownerEntry.path, in: pinnedSet, pathCatalog: pathCatalog),
                    isHidden: ownerEntry.isHidden
                ))
            } else {
                let folderPath = scopeDirectory + "/"
                let key = LauncherItemKey.folderDirectory(scopeDirectory)
                results.append(LauncherItem(
                    kind: .folder(path: folderPath),
                    breadcrumbs: scopeBreadcrumbs,
                    isLauncherPinned: pinnedSet.contains(key)
                ))
            }

            let childEntries = scopedEntries.filter { $0.path.lowercased() != excludedLowerPath }
            let remainingLimit = max(0, limit - results.count)
            if remainingLimit > 0 {
                results.append(contentsOf: rankPathsEmptyQuery(
                    entries: childEntries,
                    pathCatalog: pathCatalog,
                    readmeByDir: readmeByDir,
                    history: history,
                    pinnedSet: pinnedSet,
                    activeFolder: scopeDirectory.lowercased(),
                    limit: remainingLimit
                ))
            }

            for cmd in scopedCommands {
                guard results.count < limit else { break }
                results.append(LauncherItem(
                    kind: .command(descriptor: cmd, typedTitle: nil),
                    breadcrumbs: scopeBreadcrumbs,
                    isLauncherPinned: pinnedSet.contains(cmd.pinKey)
                ))
            }

            return results
        }

        return rankUnifiedSearch(
            query: query,
            allEntries: allEntries,
            visibleEntries: scopedEntries,
            pathCatalog: pathCatalog,
            readmeByDir: readmeByDir,
            history: history,
            pinnedSet: pinnedSet,
            commands: scopedCommands,
            activeFolder: scopeDirectory.lowercased(),
            scopeDirectory: scopeDirectory,
            includeHidden: includeHidden,
            isHiddenFolder: isHiddenFolder,
            limit: limit
        )
    }

    // MARK: - Unified Search (Paths + Optional Commands + Create)

    private static func rankUnifiedSearch(
        query: String,
        allEntries: [WorkspaceEntrySummary],
        visibleEntries: [WorkspaceEntrySummary],
        pathCatalog: LogicalPathCatalog,
        readmeByDir: [String: WorkspaceEntrySummary],
        history: [LauncherItemKey: LauncherHistoryEntry],
        pinnedSet: Set<LauncherItemKey>,
        commands: [LauncherCommandDescriptor],
        activeFolder: String,
        scopeDirectory: String = "",
        includeHidden: Bool,
        isHiddenFolder: ((String) -> Bool)?,
        limit: Int
    ) -> [LauncherItem] {
        let foldedQuery = query.lowercased()
        let normalizedQuery = QuickOpenPathFormatting.normalizedMatchPath(query)
        let strippedQuery = normalizedQuery.isEmpty ? query : normalizedQuery
        let foldedStrippedQuery = strippedQuery.lowercased()
        let existingLowerPaths = Set(allEntries.map { $0.path.lowercased() })
        let scopePrefixLower = scopeDirectory.isEmpty ? "" : scopeDirectory.lowercased() + "/"

        struct ScoredCandidate {
            let item: LauncherItem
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
        scored.reserveCapacity(visibleEntries.count + commands.count + 8)

        // 1. Score matching notes
        for entry in visibleEntries {
            let isFolderIndex = pathCatalog.isFolderReadme(forStorage: entry.path)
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
            let foldedFilename = isFolderIndex ? "" : split.filename.lowercased()
            let foldedTitle = entry.title.lowercased()
            let leafFolderName = split.leafFolder.hasSuffix("/") ? String(split.leafFolder.dropLast()) : split.leafFolder
            let foldedLeafFolder = leafFolderName.lowercased()
            let segments = foldedPath.split(separator: "/").map(String.init)

            let exactStoragePathMatch = entry.path.lowercased() == foldedQuery
                || entry.path.lowercased() == foldedStrippedQuery
            let pathMatch = QuickOpenFuzzyMatcher.match(query: strippedQuery, candidate: displayPath)
            let filenameMatch = isFolderIndex ? nil : QuickOpenFuzzyMatcher.match(query: strippedQuery, candidate: split.filename)
            let titleMatch = entry.title.isEmpty ? nil : QuickOpenFuzzyMatcher.match(query: query, candidate: entry.title)

            guard exactStoragePathMatch || pathMatch != nil || filenameMatch != nil || titleMatch != nil else { continue }

            let tier: Int
            let fuzzyScore: Int

            if entry.path == query || entry.path == strippedQuery || displayPath == strippedQuery {
                tier = 0
                fuzzyScore = 10_000
            } else if exactStoragePathMatch || foldedPath == foldedStrippedQuery {
                tier = 1
                fuzzyScore = 9_500
            } else if foldedFilename == foldedStrippedQuery
                        || (isFolderIndex && !foldedLeafFolder.isEmpty && foldedLeafFolder == foldedStrippedQuery)
                        || (!foldedTitle.isEmpty && foldedTitle == foldedQuery) {
                tier = 2
                let filenameExact = foldedFilename == foldedStrippedQuery
                let folderIndexExact = isFolderIndex && !foldedLeafFolder.isEmpty && foldedLeafFolder == foldedStrippedQuery
                fuzzyScore = filenameExact ? 9_200 : (folderIndexExact ? 9_100 : 9_000)
            } else if foldedFilename.hasPrefix(foldedStrippedQuery)
                        || (isFolderIndex && !foldedLeafFolder.isEmpty && foldedLeafFolder.hasPrefix(foldedStrippedQuery))
                        || (!foldedTitle.isEmpty && foldedTitle.hasPrefix(foldedQuery)) {
                tier = 3
                if foldedFilename.hasPrefix(foldedStrippedQuery) {
                    fuzzyScore = 8_200 - (split.filename.count - strippedQuery.count)
                } else if isFolderIndex && !foldedLeafFolder.isEmpty && foldedLeafFolder.hasPrefix(foldedStrippedQuery) {
                    fuzzyScore = 8_100 - (leafFolderName.count - strippedQuery.count)
                } else {
                    fuzzyScore = 8_000 - (entry.title.count - query.count)
                }
            } else if segments.contains(foldedStrippedQuery) || foldedPath.hasPrefix(foldedStrippedQuery) {
                tier = 4
                let exactSegment = segments.contains(foldedStrippedQuery)
                fuzzyScore = (exactSegment ? 7_600 : 7_400) - min(displayPath.count, 100)
            } else if segments.contains(where: { $0.hasPrefix(foldedStrippedQuery) })
                        || foldedFilename.contains(foldedStrippedQuery)
                        || (!foldedTitle.isEmpty && foldedTitle.contains(foldedQuery))
                        || foldedPath.contains(foldedStrippedQuery) {
                tier = 5
                let inFilename = foldedFilename.contains(foldedStrippedQuery)
                let inTitle = !foldedTitle.isEmpty && foldedTitle.contains(foldedQuery)
                let segmentPrefix = segments.contains(where: { $0.hasPrefix(foldedStrippedQuery) })
                fuzzyScore = (inFilename ? 6_300 : (inTitle ? 6_200 : (segmentPrefix ? 6_100 : 6_000))) - min(displayPath.count, 100)
            } else {
                tier = 6
                let bestFilename = filenameMatch.map { $0.score + 20 } ?? Int.min
                let bestPath = pathMatch?.score ?? Int.min
                let bestTitle = titleMatch.map { $0.score + 10 } ?? Int.min
                fuzzyScore = max(bestFilename, max(bestPath, bestTitle))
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

            let key = LauncherItemKey.notePath(entry.path)
            let hist = history[key]
            let entryFolder = WorkspacePath.parentDirectory(of: entry.path).lowercased()
            let inActive = !activeFolder.isEmpty && entryFolder == activeFolder
            let isPinnedInLauncher = isPinnedNote(path: entry.path, in: pinnedSet, pathCatalog: pathCatalog)
            let item = LauncherItem(
                kind: .note(
                    path: entry.path,
                    title: entry.title,
                    icon: entry.icon,
                    openCount: hist?.useCount ?? 0
                ),
                breadcrumbs: makeBreadcrumbs(forDirectory: parentDir, readmeByDir: readmeByDir),
                matchedTitleIndices: titleMatchIndices,
                isLauncherPinned: isPinnedInLauncher,
                isHidden: entry.isHidden
            )
            scored.append(ScoredCandidate(
                item: item,
                tier: tier,
                fuzzyScore: fuzzyScore,
                isPinned: isPinnedInLauncher || entry.isPinned,
                openCount: hist?.useCount ?? 0,
                lastOpenedAt: hist?.lastUsedAt ?? .distantPast,
                isInActiveFolder: inActive,
                updatedAt: entry.updatedAt,
                sortPath: entry.path
            ))
        }

        // 2. Score matching folders (without owning note/README)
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
            if pathCatalog.resolveStoragePath(forLogical: "/\(folderDir)") != nil {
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
            if foldedFolder == foldedStrippedQuery + "/" || foldedLeaf == foldedStrippedQuery {
                tier = 2
                score = 9_050 - min(folder.count, 100)
            } else if foldedLeaf.hasPrefix(foldedStrippedQuery) || foldedFolder.hasPrefix(foldedStrippedQuery) {
                tier = 3
                score = (foldedLeaf.hasPrefix(foldedStrippedQuery) ? 8_050 : 7_950) - min(folder.count, 100)
            } else if foldedLeaf.contains(foldedStrippedQuery) {
                tier = 5
                score = 6_250 - min(folder.count, 100)
            } else {
                tier = 6
                score = match.score - 20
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
            let key = LauncherItemKey.folderDirectory(folderDir)
            let hist = history[key]
            let parentDir = WorkspacePath.parentDirectory(of: folderDir)
            let item = LauncherItem(
                kind: .folder(path: folder),
                breadcrumbs: makeBreadcrumbs(forDirectory: parentDir, readmeByDir: readmeByDir),
                matchedTitleIndices: folderTitleIndices,
                isLauncherPinned: pinnedSet.contains(key),
                isHidden: folderHidden
            )
            scored.append(ScoredCandidate(
                item: item,
                tier: tier,
                fuzzyScore: score,
                isPinned: pinnedSet.contains(key),
                openCount: hist?.useCount ?? 0,
                lastOpenedAt: hist?.lastUsedAt ?? .distantPast,
                isInActiveFolder: false,
                updatedAt: .distantPast,
                sortPath: folder
            ))
        }

        // 3. Score matching commands / PathQuickActions
        var matchedCommandIDs = Set<String>()
        if !commands.isEmpty {
            let scopeBreadcrumbs = scopeDirectory.isEmpty
                ? []
                : makeBreadcrumbs(forDirectory: scopeDirectory, readmeByDir: readmeByDir)
            let tokens = query.split(whereSeparator: { $0.isWhitespace }).map(String.init)
            for cmd in commands {
                guard let eval = evaluateCommand(descriptor: cmd, query: query, tokens: tokens) else {
                    continue
                }
                let foldedCmdTitle = cmd.title.lowercased()
                let tier: Int
                let score: Int
                if foldedCmdTitle == foldedQuery {
                    tier = 2
                    score = 9_100
                } else if foldedCmdTitle.hasPrefix(foldedQuery) {
                    tier = 3
                    score = 8_000
                } else if foldedCmdTitle.contains(foldedQuery) {
                    tier = 5
                    score = 6_200
                } else {
                    tier = 6
                    score = eval.score
                }

                matchedCommandIDs.insert(cmd.id)
                let hist = history[cmd.pinKey]
                let item = LauncherItem(
                    kind: .command(descriptor: cmd, typedTitle: nil),
                    breadcrumbs: scopeBreadcrumbs,
                    matchedTitleIndices: eval.titleIndices,
                    isLauncherPinned: pinnedSet.contains(cmd.pinKey)
                )
                scored.append(ScoredCandidate(
                    item: item,
                    tier: tier,
                    fuzzyScore: score,
                    isPinned: pinnedSet.contains(cmd.pinKey),
                    openCount: hist?.useCount ?? 0,
                    lastOpenedAt: hist?.lastUsedAt ?? .distantPast,
                    isInActiveFolder: false,
                    updatedAt: .distantPast,
                    sortPath: "cmd:\(cmd.title)"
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

        // 4. Create-on-Enter target (+ scoped creation-capable actions pre-bound to typed title)
        let trimmedRelativeQuery = query.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let rawCreateInput = scopeDirectory.isEmpty
            ? query
            : (trimmedRelativeQuery.isEmpty ? "" : "\(scopeDirectory)/\(trimmedRelativeQuery)")
        if let createPath = QuickOpenPathFormatting.normalizedCreatePath(from: rawCreateInput),
           !existingLowerPaths.contains(createPath.lowercased()),
           pathCatalog.resolveStoragePath(forLogical: LogicalPathCatalog.empty.logicalPath(forStorage: createPath)) == nil {
            let createDir = WorkspacePath.parentDirectory(of: createPath)
            let createBreadcrumbs = makeBreadcrumbs(forDirectory: createDir, readmeByDir: readmeByDir)
            let createItem = LauncherItem(
                kind: .create(path: createPath),
                breadcrumbs: createBreadcrumbs
            )

            var creationGroup: [LauncherItem] = [createItem]
            if !scopeDirectory.isEmpty && !commands.isEmpty {
                let typedTitle = QuickOpenPathFormatting.initialTitle(forNotePath: createPath)
                let creationActions = commands.filter { $0.acceptsTypedTitle && !matchedCommandIDs.contains($0.id) }
                for action in creationActions {
                    creationGroup.append(LauncherItem(
                        kind: .command(descriptor: action, typedTitle: typedTitle.isEmpty ? nil : typedTitle),
                        breadcrumbs: createBreadcrumbs,
                        isLauncherPinned: pinnedSet.contains(action.pinKey)
                    ))
                }
            }

            let hasNoteOrCommandMatch = results.contains { !$0.isFolder }
            if !hasNoteOrCommandMatch {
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

    // MARK: - Command Matching

    private static func evaluateCommand(
        descriptor: LauncherCommandDescriptor,
        query: String,
        tokens: [String]
    ) -> (score: Int, titleIndices: Set<Int>)? {
        var bestScore: Int?
        var titleIndices: Set<Int> = []

        if let titleMatch = QuickOpenFuzzyMatcher.match(query: query, candidate: descriptor.title) {
            bestScore = titleMatch.score + 200
            titleIndices = Set(titleMatch.matchedIndices)
        }

        if let targetTitle = descriptor.boundTarget?.title, !targetTitle.isEmpty {
            let combined = "\(descriptor.title) \(targetTitle)"
            if let m = QuickOpenFuzzyMatcher.match(query: query, candidate: combined) {
                let s = m.score + 140
                if bestScore == nil || s > bestScore! { bestScore = s }
            }
        }

        let combinedCategoryTitle = "\(descriptor.category.title) \(descriptor.title)"
        if let combinedMatch = QuickOpenFuzzyMatcher.match(query: query, candidate: combinedCategoryTitle) {
            let candidateScore = combinedMatch.score + 120
            if bestScore == nil || candidateScore > bestScore! {
                bestScore = candidateScore
            }
            if titleIndices.isEmpty {
                let prefixOffset = descriptor.category.title.count + 1
                titleIndices = Set(
                    combinedMatch.matchedIndices.compactMap { idx in
                        idx >= prefixOffset ? idx - prefixOffset : nil
                    }
                )
            }
        }

        if let subtitle = descriptor.subtitle,
           let subtitleMatch = QuickOpenFuzzyMatcher.match(query: query, candidate: subtitle) {
            let candidateScore = subtitleMatch.score + 50
            if bestScore == nil || candidateScore > bestScore! {
                bestScore = candidateScore
            }
        }

        if let categoryMatch = QuickOpenFuzzyMatcher.match(query: query, candidate: descriptor.category.title) {
            let candidateScore = categoryMatch.score + 30
            if bestScore == nil || candidateScore > bestScore! {
                bestScore = candidateScore
            }
        }

        for keyword in descriptor.keywords {
            if let kwMatch = QuickOpenFuzzyMatcher.match(query: query, candidate: keyword) {
                let candidateScore = kwMatch.score + 80
                if bestScore == nil || candidateScore > bestScore! {
                    bestScore = candidateScore
                }
            }
        }

        // Multi-token fallback (e.g. "note trash" or "copy path"): every token must match at least one field.
        if bestScore == nil && tokens.count > 1 {
            var totalScore = 0
            var collectedTitleIndices: Set<Int> = []
            for token in tokens {
                var tokenBest: Int?
                if let m = QuickOpenFuzzyMatcher.match(query: token, candidate: descriptor.title) {
                    tokenBest = m.score + 100
                    collectedTitleIndices.formUnion(m.matchedIndices)
                }
                if let targetTitle = descriptor.boundTarget?.title,
                   let m = QuickOpenFuzzyMatcher.match(query: token, candidate: targetTitle) {
                    let s = m.score + 70
                    if tokenBest == nil || s > tokenBest! { tokenBest = s }
                }
                if let subtitle = descriptor.subtitle,
                   let m = QuickOpenFuzzyMatcher.match(query: token, candidate: subtitle) {
                    let s = m.score + 30
                    if tokenBest == nil || s > tokenBest! { tokenBest = s }
                }
                if let m = QuickOpenFuzzyMatcher.match(query: token, candidate: descriptor.category.title) {
                    let s = m.score + 20
                    if tokenBest == nil || s > tokenBest! { tokenBest = s }
                }
                for keyword in descriptor.keywords {
                    if let m = QuickOpenFuzzyMatcher.match(query: token, candidate: keyword) {
                        let s = m.score + 50
                        if tokenBest == nil || s > tokenBest! { tokenBest = s }
                    }
                }
                guard let resolved = tokenBest else {
                    return nil
                }
                totalScore += resolved
            }
            bestScore = totalScore
            titleIndices = collectedTitleIndices
        }

        guard let finalScore = bestScore else { return nil }
        return (finalScore, titleIndices)
    }

    // MARK: - Breadcrumb Helpers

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
                ? WorkspacePath.displayName(forDirectory: accumulated)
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
