import Foundation

// MARK: - Launcher Tabs & Persistent Keys

enum LauncherTab: Int, CaseIterable, Codable, Identifiable, Hashable, Sendable {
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

// MARK: - Launcher Pin Store & Unified History Store

final class LauncherPinStore {
    private let defaults: UserDefaults
    private let storageKey: String
    private var cachedData: Data?
    private var cachedEntries: [PinnedLauncherEntry] = []

    init(namespace: String, defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.storageKey = "spiti.launcherPins.v3.\(namespace)"
    }

    func pinnedEntries() -> [PinnedLauncherEntry] {
        let data = defaults.data(forKey: storageKey)
        if data != cachedData {
            cachedData = data
            cachedEntries = data.flatMap {
                try? JSONDecoder().decode([PinnedLauncherEntry].self, from: $0)
            } ?? []
        }
        return cachedEntries
    }

    func pinnedTargets() -> [CommandTarget] {
        pinnedEntries().map(\.target)
    }

    func pinnedTargetSet() -> Set<CommandTarget> {
        Set(pinnedTargets())
    }

    func disposition(for target: CommandTarget) -> PinnedOpenDisposition? {
        pinnedEntries().first(where: { $0.target == target })?.disposition
    }

    func isPinned(_ target: CommandTarget) -> Bool {
        pinnedTargetSet().contains(target)
    }

    @discardableResult
    func togglePin(_ target: CommandTarget, disposition: PinnedOpenDisposition? = nil) -> Bool {
        var entries = pinnedEntries()
        if entries.contains(where: { $0.target == target }) {
            entries.removeAll(where: { $0.target == target })
            save(entries)
            return false
        } else {
            entries.insert(PinnedLauncherEntry(target: target, disposition: disposition), at: 0)
            save(entries)
            return true
        }
    }

    private func save(_ entries: [PinnedLauncherEntry]) {
        guard let data = try? JSONEncoder().encode(entries) else { return }
        defaults.set(data, forKey: storageKey)
        cachedData = data
        cachedEntries = entries
    }
}

struct LauncherHistoryEntry: Codable, Equatable, Sendable {
    let target: CommandTarget
    var useCount: Int
    var lastUsedAt: Date

    static func isMoreRecent(_ lhs: LauncherHistoryEntry, _ rhs: LauncherHistoryEntry) -> Bool {
        if lhs.lastUsedAt != rhs.lastUsedAt {
            return lhs.lastUsedAt > rhs.lastUsedAt
        }
        if lhs.useCount != rhs.useCount {
            return lhs.useCount > rhs.useCount
        }
        return lhs.target.storageID < rhs.target.storageID
    }
}

final class LauncherHistoryStore {
    static let maxEntries = 100

    private let defaults: UserDefaults
    private let storageKey: String
    private var cachedData: Data?
    private var cachedEntries: [CommandTarget: LauncherHistoryEntry] = [:]

    init(namespace: String, defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.storageKey = "spiti.launcherHistory.v2.\(namespace)"
    }

    func allEntries() -> [CommandTarget: LauncherHistoryEntry] {
        let data = defaults.data(forKey: storageKey)
        if data != cachedData {
            cachedData = data
            let decoded = data.flatMap {
                try? JSONDecoder().decode([LauncherHistoryEntry].self, from: $0)
            } ?? []
            cachedEntries = Dictionary(decoded.map { ($0.target, $0) }, uniquingKeysWith: { _, latest in latest })
        }
        return cachedEntries
    }

    func recordUse(target: CommandTarget, at date: Date = Date()) {
        var entries = allEntries()
        var current = entries[target] ?? LauncherHistoryEntry(target: target, useCount: 0, lastUsedAt: date)
        current.useCount += 1
        current.lastUsedAt = max(current.lastUsedAt, date)
        entries[target] = current
        save(entries)
    }

    private func save(_ entries: [CommandTarget: LauncherHistoryEntry]) {
        let sorted = entries.values.sorted(by: LauncherHistoryEntry.isMoreRecent)
        let capped = Array(sorted.prefix(Self.maxEntries))
        guard let data = try? JSONEncoder().encode(capped) else { return }
        defaults.set(data, forKey: storageKey)
        cachedData = data
        cachedEntries = Dictionary(uniqueKeysWithValues: capped.map { ($0.target, $0) })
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
        guard !rawQuery.isEmpty, !rawCandidate.isEmpty else { return nil }
        if rawQuery.utf8.allSatisfy({ $0 < 128 }) && rawCandidate.utf8.allSatisfy({ $0 < 128 }) {
            return matchASCII(query: rawQuery, candidate: rawCandidate)
        }
        return matchUnicode(query: rawQuery, candidate: rawCandidate)
    }

    @inline(__always)
    private static func asciiLower(_ b: UInt8) -> UInt8 {
        (b >= 65 && b <= 90) ? (b &+ 32) : b
    }

    @inline(__always)
    private static func asciiBytesMatch(_ qLower: UInt8, _ cLower: UInt8) -> Bool {
        if qLower == cLower { return true }
        // ' ' = 32, '-' = 45, '_' = 95
        if (qLower == 32 || qLower == 45) && (cLower == 32 || cLower == 45 || cLower == 95) { return true }
        return false
    }

    private static func matchASCII(query rawQuery: String, candidate rawCandidate: String) -> QuickOpenFuzzyMatch? {
        let qCount = rawQuery.utf8.count
        let cCount = rawCandidate.utf8.count
        guard qCount > 0, cCount > 0, qCount <= cCount else { return nil }

        let qBytes = Array(rawQuery.utf8).map(asciiLower)
        let cBytes = Array(rawCandidate.utf8)

        var positions = [Int]()
        positions.reserveCapacity(qCount)

        var cIndex = 0
        for qi in 0..<qCount {
            let qb = qBytes[qi]
            var found = false
            while cIndex < cCount {
                if asciiBytesMatch(qb, asciiLower(cBytes[cIndex])) {
                    positions.append(cIndex)
                    cIndex += 1
                    found = true
                    break
                }
                cIndex += 1
            }
            if !found { return nil }
        }

        var bestPositions = positions
        var bestScore = scoreMatchASCII(positions: positions, candidate: cBytes)

        if qCount > 1 {
            let lastPos = positions[qCount - 1]
            var tightened = [Int](repeating: 0, count: qCount)
            tightened[qCount - 1] = lastPos
            var searchEnd = lastPos - 1
            var valid = true
            var qi = qCount - 2
            while qi >= 0 {
                let qb = qBytes[qi]
                var found = false
                var idx = searchEnd
                while idx >= 0 {
                    if asciiBytesMatch(qb, asciiLower(cBytes[idx])) {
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
                qi -= 1
            }
            if valid {
                let tightScore = scoreMatchASCII(positions: tightened, candidate: cBytes)
                if tightScore > bestScore {
                    bestScore = tightScore
                    bestPositions = tightened
                }
            }
        }

        var segPositions = [Int]()
        segPositions.reserveCapacity(qCount)
        var start = 1
        while start <= cCount - qCount {
            let prev = cBytes[start - 1]
            // '/' = 47, ' ' = 32, '-' = 45, '_' = 95
            if prev == 47 || prev == 32 || prev == 45 || prev == 95 {
                segPositions.removeAll(keepingCapacity: true)
                var idx = start
                var ok = true
                for qi in 0..<qCount {
                    let qb = qBytes[qi]
                    var found = false
                    while idx < cCount {
                        if asciiBytesMatch(qb, asciiLower(cBytes[idx])) {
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
                    let segScore = scoreMatchASCII(positions: segPositions, candidate: cBytes)
                    if segScore > bestScore {
                        bestScore = segScore
                        bestPositions = segPositions
                    }
                }
            }
            start += 1
        }

        return QuickOpenFuzzyMatch(score: bestScore, matchedIndices: bestPositions)
    }

    private static func scoreMatchASCII(positions: [Int], candidate: [UInt8]) -> Int {
        guard let first = positions.first, let last = positions.last else { return 0 }
        var score = 0
        var consecutive = 0

        for i in 0..<positions.count {
            let pos = positions[i]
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
                if prev == 47 { // '/'
                    score += 28
                } else if prev == 45 || prev == 95 || prev == 32 || prev == 46 { // '-', '_', ' ', '.'
                    score += 18
                } else {
                    let cur = candidate[pos]
                    if (cur >= 65 && cur <= 90) && (prev >= 97 && prev <= 122) {
                        score += 14
                    }
                }
            }
        }

        let span = last - first + 1
        let extraSpan = max(0, span - positions.count)
        score -= extraSpan * 3
        score -= min(first, 20)
        score -= min(candidate.count / 4, 15)
        return score
    }

    private static func matchUnicode(query rawQuery: String, candidate rawCandidate: String) -> QuickOpenFuzzyMatch? {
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
    /// Normalizes a logical path for canonical filter comparison: trimmed, lowercase,
    /// no trailing slash, guaranteed leading `/` (root is `"/"`).
    /// Never strips `.md` — literal `.md` logical paths like `/projects/workout.md` stay intact.
    static func normalizedFilterPath(_ raw: String) -> String {
        CanonicalLogicalPath(raw).rawValue
    }

    /// Normalizes a logical path or query for case-preserving fuzzy matching:
    /// trims whitespace and leading/trailing slashes without stripping literal `.md`.
    static func normalizedMatchPath(_ raw: String) -> String {
        raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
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
        WorkspacePath.fileStem(for: path, in: .empty)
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

    static func uri(
        for rawPath: String,
        in catalog: LogicalPathCatalog = .empty,
        groupName: String?
    ) -> String {
        let relative = relativePath(for: rawPath)
        let logical = catalog.logicalPath(forStorage: relative)
        if let deepLink = SpitiNoteDeepLink(groupName: groupName, path: logical) {
            return deepLink.uri.absoluteString
        }
        let slug = groupName.map(SpitiNoteDeepLink.slugifyGroupName) ?? ""
        let host = slug.isEmpty ? SpitiNoteDeepLink.localGroupToken : slug
        let normalizedLogical = logical.hasPrefix("/") ? logical : "/\(logical)"
        return "spiti://\(host)\(normalizedLogical)"
    }
}

// MARK: - Breadcrumbs, Scope & Bound Targets

struct QuickOpenBreadcrumb: Equatable, Hashable {
    let logicalPath: CanonicalLogicalPath
    let directoryPath: String
    let title: String
    let icon: String?
}

struct LauncherScope: Equatable, Hashable {
    let logicalPath: CanonicalLogicalPath
    let directoryPath: String
    let breadcrumbs: [QuickOpenBreadcrumb]
    let mode: LauncherScopeMode

    init(
        logicalPath: CanonicalLogicalPath,
        directoryPath: String,
        breadcrumbs: [QuickOpenBreadcrumb],
        mode: LauncherScopeMode = .subtree
    ) {
        self.logicalPath = logicalPath
        self.directoryPath = directoryPath
        self.breadcrumbs = breadcrumbs
        self.mode = mode
    }

    func popped(hasVisibleDescendants: Bool) -> LauncherScope? {
        if mode == .actions && hasVisibleDescendants {
            return LauncherScope(
                logicalPath: logicalPath,
                directoryPath: directoryPath,
                breadcrumbs: breadcrumbs,
                mode: .subtree
            )
        }
        guard breadcrumbs.count > 1 else { return nil }
        let next = Array(breadcrumbs.dropLast())
        guard let last = next.last else { return nil }
        return LauncherScope(
            logicalPath: last.logicalPath,
            directoryPath: last.directoryPath,
            breadcrumbs: next,
            mode: .subtree
        )
    }

    func truncated(to index: Int) -> LauncherScope? {
        guard breadcrumbs.indices.contains(index) else { return nil }
        let slice = Array(breadcrumbs.prefix(index + 1))
        guard let last = slice.last else { return nil }
        return LauncherScope(
            logicalPath: last.logicalPath,
            directoryPath: last.directoryPath,
            breadcrumbs: slice,
            mode: .subtree
        )
    }

    /// Switching to Pinned (`⌘1`) or Recent (`⌘2`) exits any active path scope;
    /// Commands (`⌘3`) preserves it; Paths (`⌘4`) unwinds `.actions` back to `.subtree` (or parent).
    static func resolvedScope(
        forSwitchingTo tab: LauncherTab,
        current: LauncherScope?,
        hasVisibleDescendants: Bool
    ) -> LauncherScope? {
        switch tab {
        case .pinned, .recent:
            return nil
        case .commands:
            return current
        case .paths:
            guard let current else { return nil }
            return current.mode == .actions
                ? current.popped(hasVisibleDescendants: hasVisibleDescendants)
                : current
        }
    }
}

/// Human-readable target for a bound or pinned command (e.g. `[pod0-icon] Pod0`).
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
    case pinned
    case create
    case editor
    case note
    case clipboard
    case navigation
    case views
    case groups
    case window
    case settings

    var title: String {
        switch self {
        case .pinned: return "Pinned"
        case .create: return "Create"
        case .editor: return "Editor"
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
    let target: CommandTarget
    let title: String
    /// Plain-language description only — NEVER a raw slash file path.
    let subtitle: String?
    let category: LauncherCommandCategory
    let systemImage: String
    let keywords: [String]
    let acceptsTypedTitle: Bool
    let isDestructive: Bool
    let boundTarget: LauncherBoundTarget?
    let footerVerb: String
    let dispositionSupport: DispositionSupport

    init(
        target: CommandTarget,
        title: String,
        subtitle: String? = nil,
        category: LauncherCommandCategory,
        systemImage: String,
        keywords: [String] = [],
        acceptsTypedTitle: Bool = false,
        isDestructive: Bool = false,
        boundTarget: LauncherBoundTarget? = nil,
        footerVerb: String = "run",
        dispositionSupport: DispositionSupport = .none
    ) {
        self.target = target
        self.title = title
        self.subtitle = subtitle
        self.category = category
        self.systemImage = systemImage
        self.keywords = keywords
        self.acceptsTypedTitle = acceptsTypedTitle
        self.isDestructive = isDestructive
        self.boundTarget = boundTarget
        self.footerVerb = footerVerb
        self.dispositionSupport = dispositionSupport
    }
}

struct LauncherCommand {
    let descriptor: LauncherCommandDescriptor
    let perform: @MainActor (_ typedTitle: String?, _ disposition: OpenDisposition?) -> Void

    var target: CommandTarget { descriptor.target }
}

struct LauncherURLAction: Equatable {
    enum Operation: Hashable {
        case open
        case openExternally
        case copy
    }

    let target: ResolvedWorkspaceURL
    let operation: Operation

    static func available(for target: ResolvedWorkspaceURL) -> [LauncherURLAction] {
        let operations: [Operation]
        switch target.destination {
        case .browser, .plugin: operations = [.open, .openExternally, .copy]
        case .system: operations = [.open, .copy]
        }
        return operations.map { LauncherURLAction(target: target, operation: $0) }
    }

    func matchesSelection(_ other: LauncherURLAction) -> Bool {
        guard operation == other.operation, target.url == other.target.url else { return false }
        if case .plugin(let pane) = target.destination,
           case .plugin(let otherPane) = other.target.destination {
            return pane.descriptor.pluginID == otherPane.descriptor.pluginID
        }
        return target.destination == other.target.destination
    }

    var title: String {
        switch operation {
        case .openExternally: return String(localized: "Open Externally")
        case .copy: return String(localized: "Copy Link")
        case .open:
            switch target.destination {
            case .browser: return String(localized: "Open in Spiti+ Browser")
            case .plugin(let pane): return pane.actionTitle
            case .system: return String(localized: "Open with System")
            }
        }
    }

    var systemImage: String {
        switch operation {
        case .openExternally: return "arrow.up.right.square"
        case .copy: return "link"
        case .open:
            switch target.destination {
            case .browser: return "globe"
            case .plugin(let pane): return pane.descriptor.systemImage
            case .system: return "arrow.up.right.square"
            }
        }
    }
}

struct LauncherItem: Identifiable, Equatable {
    enum ID: Hashable, Sendable {
        case note(String)
        case folder(String)
        case create(String)
        case command(CommandTarget, typedTitle: String?)
        case urlAction(URL, LauncherURLAction.Operation)
    }

    enum Kind: Equatable {
        case note(path: String, title: String, icon: String?)
        case folder(path: String)
        case create(path: String)
        case command(descriptor: LauncherCommandDescriptor, typedTitle: String?)
        case urlAction(LauncherURLAction)
    }

    let kind: Kind
    let target: CommandTarget?
    let breadcrumbs: [QuickOpenBreadcrumb]
    let matchedTitleIndices: Set<Int>
    let isLauncherPinned: Bool
    let isHidden: Bool

    init(
        kind: Kind,
        target: CommandTarget? = nil,
        breadcrumbs: [QuickOpenBreadcrumb] = [],
        matchedTitleIndices: Set<Int> = [],
        isLauncherPinned: Bool = false,
        isHidden: Bool = false
    ) {
        self.kind = kind
        if let target {
            self.target = target
        } else {
            switch kind {
            case .note(let path, _, _):
                self.target = .path(LogicalPathCatalog.empty.canonicalLogicalPath(forStorage: path))
            case .folder(let path):
                self.target = .path(CanonicalLogicalPath(path))
            case .create, .urlAction:
                self.target = nil
            case .command(let descriptor, _):
                self.target = descriptor.target
            }
        }
        self.breadcrumbs = breadcrumbs
        self.matchedTitleIndices = matchedTitleIndices
        self.isLauncherPinned = isLauncherPinned
        self.isHidden = isHidden
    }

    var id: ID {
        switch kind {
        case .note(let path, _, _):
            return .note(path)
        case .folder(let path):
            return .folder(path)
        case .create(let path):
            return .create(path)
        case .command(let descriptor, let typedTitle):
            return .command(descriptor.target, typedTitle: typedTitle?.isEmpty == false ? typedTitle : nil)
        case .urlAction(let action):
            return .urlAction(action.target.url, action.operation)
        }
    }

    var notePath: String? {
        if case .note(let path, _, _) = kind { return path }
        return nil
    }

    var createPath: String? {
        if case .create(let path) = kind { return path }
        return nil
    }

    var urlAction: LauncherURLAction? {
        if case .urlAction(let action) = kind { return action }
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

    var dispositionSupport: DispositionSupport {
        switch kind {
        case .note, .folder:
            return .allPaneTargets(default: .currentPane)
        case .urlAction(let action):
            guard action.operation == .open else { return .none }
            switch action.target.destination {
            case .browser:
                return .webLink(surface: .launcher)
            case .plugin(let pane):
                return pane.dispositionSupport.dispositionSupport
            case .system:
                return .none
            }
        case .command(let descriptor, _):
            return descriptor.dispositionSupport
        case .create:
            return .allPaneTargets(default: .currentPane)
        }
    }

    var displayTitle: String {
        switch kind {
        case .note(let path, let title, _):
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
        case .urlAction(let action):
            return action.title
        }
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
        case .urlAction(let action): return action.operation == .copy ? "copy" : "open"
        case .note, .folder: return "open"
        }
    }

    /// Human-readable footer target label (NEVER exposes raw slash paths).
    var footerTargetLabel: String {
        switch kind {
        case .note, .folder, .urlAction:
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
    static func resolve(currentID: LauncherItem.ID?, in items: [LauncherItem]) -> LauncherItem.ID? {
        if let currentID, items.contains(where: { $0.id == currentID }) {
            return currentID
        }
        return items.first?.id
    }

    static func moved(from currentID: LauncherItem.ID?, by delta: Int, in items: [LauncherItem]) -> LauncherItem.ID? {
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

/// Omnibox input classification for pasted or typed web URLs.
struct LauncherURLInput: Equatable {
    let text: String
    let browserAddress: WorkspaceWebAddress?
}

struct LauncherInput: Equatable {
    enum Mode: Equatable {
        case search
        case command
        case bareHost(ResolvedWorkspaceURL)
        case absoluteURL(ResolvedWorkspaceURL)
        case invalidURL
    }

    let text: String
    let query: String
    let mode: Mode

    var canCreateNote: Bool {
        switch mode {
        case .search, .bareHost: return true
        case .command, .absoluteURL, .invalidURL: return false
        }
    }

    var urlTarget: ResolvedWorkspaceURL? {
        switch mode {
        case .bareHost(let target), .absoluteURL(let target): return target
        default: return nil
        }
    }
}

enum LauncherTabTransition: Equatable {
    case enterSubtree(CanonicalLogicalPath)
    case lockTargetActions(CanonicalLogicalPath)
    case composeCommand
    case fillQuery(String)
    case none
}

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

    static func classifyURL(_ query: String) -> LauncherURLInput? {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let web = inferredBrowserAddress(from: trimmed)
        if web == nil {
            guard WorkspacePath.isExternalURL(trimmed), let colon = trimmed.firstIndex(of: ":") else { return nil }
            // A word followed by a colon and a space is also common in titles and commands.
            if trimmed[trimmed.index(after: colon)...].first?.isWhitespace == true,
               !OpenableWorkspaceAddress.hasReservedScheme(trimmed) {
                return nil
            }
        }
        return LauncherURLInput(text: trimmed, browserAddress: web)
    }

    private static func inferredBrowserAddress(from query: String) -> WorkspaceWebAddress? {
        guard let address = OpenableWorkspaceAddress.bareWebAddress(from: query),
              let host = address.url.host?.lowercased() else { return nil }
        if address.url.port != nil || OpenableWorkspaceAddress.isLocalWebHost(host) { return address }
        // A bare Markdown filename belongs to workspace search.
        if host.hasSuffix(".md") { return nil }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        if labels.count == 4 && labels.allSatisfy({ UInt8($0) != nil }) { return address }
        guard labels.count >= 2, labels.allSatisfy({ !$0.isEmpty }),
              let suffix = labels.last, suffix.count >= 2,
              suffix.allSatisfy({ $0.isASCII && $0.isLetter }) else { return nil }
        return address
    }

    static func resolveInput(
        _ text: String,
        resolveURL: (String, WorkspaceWebAddress?) -> ResolvedWorkspaceURL? = {
            WorkspaceNavigator.resolveURL($0, inferring: $1)
        }
    ) -> LauncherInput {
        let parsed = parseCommandPrefix(text)
        let mode: LauncherInput.Mode
        if parsed.isCommandMode {
            mode = .command
        } else if let urlInput = classifyURL(parsed.query) {
            if let target = resolveURL(urlInput.text, urlInput.browserAddress) {
                mode = target.isInferred ? .bareHost(target) : .absoluteURL(target)
            } else {
                mode = .invalidURL
            }
        } else {
            mode = .search
        }
        return LauncherInput(text: text, query: parsed.query, mode: mode)
    }

    /// Excludes view-open commands (whose `target` is `.path`) when paths are also shown,
    /// preventing duplicate rows alongside the view's own note entry.
    static func nonViewCommands(from commands: [LauncherCommandDescriptor]) -> [LauncherCommandDescriptor] {
        commands.filter { !$0.target.isPath }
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

    /// Canonical `CommandTarget` for a storage path via `LogicalPathCatalog`.
    static func pathTarget(
        forStoragePath path: String,
        pathCatalog: LogicalPathCatalog
    ) -> CommandTarget {
        .path(pathCatalog.canonicalLogicalPath(forStorage: path))
    }

    static func isPinnedNote(
        path: String,
        in pinnedSet: Set<CommandTarget>,
        pathCatalog: LogicalPathCatalog
    ) -> Bool {
        pinnedSet.contains(pathTarget(forStoragePath: path, pathCatalog: pathCatalog))
    }

    static func canonicalDirectory(
        for logicalPath: CanonicalLogicalPath,
        pathCatalog: LogicalPathCatalog
    ) -> String? {
        guard !logicalPath.isRoot,
              let canonicalDir = pathCatalog.storageDirectory(for: logicalPath),
              !canonicalDir.isEmpty else {
            return nil
        }
        return canonicalDir
    }

    static func scope(
        for pathScope: LauncherPathScope?,
        entries: [WorkspaceEntrySummary],
        pathCatalog existingPathCatalog: LogicalPathCatalog? = nil
    ) -> LauncherScope? {
        guard let pathScope, !pathScope.path.isRoot else { return nil }
        let catalog = existingPathCatalog ?? LogicalPathCatalog(storagePaths: entries.map(\.path))
        guard let canonicalDir = canonicalDirectory(for: pathScope.path, pathCatalog: catalog) else { return nil }
        let readmeByDir = makeReadmeDirectoryMap(from: entries, catalog: catalog)
        return LauncherScope(
            logicalPath: pathScope.path,
            directoryPath: canonicalDir,
            breadcrumbs: makeBreadcrumbs(forDirectory: canonicalDir, readmeByDir: readmeByDir, pathCatalog: catalog),
            mode: pathScope.mode
        )
    }

    static func resolveTarget(
        forScope scope: CanonicalLogicalPath,
        entries: [WorkspaceEntrySummary],
        pathCatalog existingCatalog: LogicalPathCatalog? = nil
    ) -> LauncherBoundTarget? {
        let pathCatalog = existingCatalog ?? LogicalPathCatalog(storagePaths: entries.map(\.path))
        guard let target = pathCatalog.resolveScope(scope) else { return nil }
        let dir = target.directory
        if let ownerPath = target.ownerPath,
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

    static func visibleParentScopes(
        from entries: [WorkspaceEntrySummary],
        includeHidden: Bool,
        pathCatalog: LogicalPathCatalog
    ) -> Set<CanonicalLogicalPath> {
        var parents = Set<CanonicalLogicalPath>()
        for entry in entries where entry.isDiscoveryAdmitted && (includeHidden || !entry.isHidden) {
            let entryScope = pathCatalog.canonicalLogicalPath(forStorage: entry.path)
            for ancestor in entryScope.ancestors where !ancestor.isRoot && ancestor != entryScope {
                parents.insert(ancestor)
            }
        }
        return parents
    }

    static func tabTransition(
        for item: LauncherItem,
        currentScope: LauncherScope?,
        isParameterizedCommand: Bool,
        visibleParentScopes: Set<CanonicalLogicalPath>,
        pathCatalog: LogicalPathCatalog,
        mode: LauncherDrillMode = .tab
    ) -> LauncherTabTransition {
        if item.isCommand { return isParameterizedCommand ? .composeCommand : .none }
        if item.urlAction != nil || item.isCreate { return .none }
        if item.isFolder || item.notePath != nil,
           case .path(let logicalPath) = item.target,
           canonicalDirectory(for: logicalPath, pathCatalog: pathCatalog) != nil {
            if mode == .rightArrow || currentScope?.logicalPath == logicalPath || !visibleParentScopes.contains(logicalPath) {
                return .lockTargetActions(logicalPath)
            }
            return .enterSubtree(logicalPath)
        }
        return .fillQuery(item.displayTitle)
    }

    static func tabHintLabel(
        for item: LauncherItem,
        currentScope: LauncherScope?,
        visibleParentScopes: Set<CanonicalLogicalPath>,
        pathCatalog: LogicalPathCatalog
    ) -> String? {
        switch tabTransition(
            for: item,
            currentScope: currentScope,
            isParameterizedCommand: false,
            visibleParentScopes: visibleParentScopes,
            pathCatalog: pathCatalog
        ) {
        case .enterSubtree:
            return "scope"
        case .lockTargetActions:
            return "actions"
        case .composeCommand, .fillQuery, .none:
            return nil
        }
    }

    private struct RankContext {
        let allEntries: [WorkspaceEntrySummary]
        let visibleEntries: [WorkspaceEntrySummary]
        let pathCatalog: LogicalPathCatalog
        let readmeByDir: [CanonicalLogicalPath: WorkspaceEntrySummary]
        let history: [CommandTarget: LauncherHistoryEntry]
        let pinnedSet: Set<CommandTarget>
        let globalCommands: [LauncherCommandDescriptor]
        let scopedCommands: [LauncherCommandDescriptor]
        let resolvedKeyCommands: [CommandTarget: LauncherCommandDescriptor]
        let activeFolder: String
        let includeHidden: Bool
        let isHiddenFolder: ((CanonicalLogicalPath) -> Bool)?
        let limit: Int
        let bareURL: ResolvedWorkspaceURL?

        func commandLookup() -> [CommandTarget: LauncherCommandDescriptor] {
            var map = resolvedKeyCommands
            for cmd in globalCommands where map[cmd.target] == nil {
                map[cmd.target] = cmd
            }
            return map
        }
    }

    static func rank(
        tab: LauncherTab,
        input: LauncherInput,
        entries: [WorkspaceEntrySummary],
        pinnedTargets: [CommandTarget] = [],
        history: [CommandTarget: LauncherHistoryEntry] = [:],
        globalCommands: [LauncherCommandDescriptor] = [],
        scopedCommands: [LauncherCommandDescriptor] = [],
        resolvedKeyCommands: [CommandTarget: LauncherCommandDescriptor] = [:],
        activeFolder: String? = nil,
        scope: LauncherPathScope? = nil,
        limit: Int = 50,
        includeHidden: Bool = false,
        isHiddenFolder: ((CanonicalLogicalPath) -> Bool)? = nil,
        pathCatalog existingPathCatalog: LogicalPathCatalog? = nil
    ) -> [LauncherItem] {
        let query = input.query
        let bareURL: ResolvedWorkspaceURL?
        switch input.mode {
        case .absoluteURL(let target):
            return LauncherURLAction.available(for: target).prefix(limit).map { LauncherItem(kind: .urlAction($0)) }
        case .invalidURL:
            return []
        case .bareHost(let target):
            bareURL = target
        case .search, .command:
            bareURL = nil
        }
        let pathCatalog = existingPathCatalog ?? LogicalPathCatalog(storagePaths: entries.map(\.path))
        let activeScope: LauncherPathScope? = scope.flatMap { $0.path.isRoot ? nil : $0 }
        let normalizedActiveFolder = activeFolder?.trimmingCharacters(in: CharacterSet(charactersIn: "/")).lowercased() ?? ""
        let context = RankContext(
            allEntries: entries,
            visibleEntries: includeHidden ? entries : entries.filter { !$0.isHidden },
            pathCatalog: pathCatalog,
            readmeByDir: makeReadmeDirectoryMap(from: entries, catalog: pathCatalog),
            history: history,
            pinnedSet: Set(pinnedTargets),
            globalCommands: globalCommands,
            scopedCommands: scopedCommands,
            resolvedKeyCommands: resolvedKeyCommands,
            activeFolder: normalizedActiveFolder,
            includeHidden: includeHidden,
            isHiddenFolder: isHiddenFolder,
            limit: limit,
            bareURL: bareURL
        )

        // Leading `>` forces command-only mode anywhere (scoped or root).
        if input.mode == .command {
            let activeCommands = activeScope == nil ? globalCommands : scopedCommands
            return rankCommandsOnly(query: query, commands: activeCommands, context: context)
        }

        // Inside a path scope (drilled in via Tab):
        if let activeScope {
            if activeScope.mode == .actions || tab == .commands {
                return rankCommandsOnly(query: query, commands: scopedCommands, context: context)
            }
            return rankScoped(query: query, scope: activeScope.path, context: context)
        }

        // At root: dispatch by active LauncherTab.
        switch tab {
        case .pinned:
            return rankPinned(query: query, pinnedTargets: pinnedTargets, context: context)

        case .recent:
            if query.isEmpty {
                return rankRecentEmptyQuery(context: context)
            }
            return rankUnifiedSearch(
                query: query,
                visibleEntries: context.visibleEntries,
                commands: globalCommands,
                activeFolder: normalizedActiveFolder,
                context: context
            )

        case .commands:
            return rankCommandsOnly(query: query, commands: globalCommands, context: context)

        case .paths:
            if query.isEmpty {
                return rankPathsEmptyQuery(
                    entries: context.visibleEntries,
                    activeFolder: normalizedActiveFolder,
                    limit: limit,
                    context: context
                )
            }
            return rankUnifiedSearch(
                query: query,
                visibleEntries: context.visibleEntries,
                commands: [], // Paths only at root
                activeFolder: normalizedActiveFolder,
                context: context
            )
        }
    }

    // MARK: - Note Construction & Key Resolution

    private static func makeNoteItem(
        for entry: WorkspaceEntrySummary,
        context: RankContext,
        breadcrumbs: [QuickOpenBreadcrumb]? = nil,
        matchedTitleIndices: Set<Int> = [],
        isPinnedOverride: Bool? = nil
    ) -> LauncherItem {
        let resolvedBreadcrumbs = breadcrumbs ?? makeBreadcrumbs(
            forDirectory: WorkspacePath.parentDirectory(of: entry.path),
            readmeByDir: context.readmeByDir,
            pathCatalog: context.pathCatalog
        )
        let target = pathTarget(forStoragePath: entry.path, pathCatalog: context.pathCatalog)
        let isPinned = isPinnedOverride ?? context.pinnedSet.contains(target)
        return LauncherItem(
            kind: .note(path: entry.path, title: entry.title, icon: entry.icon),
            target: target,
            breadcrumbs: resolvedBreadcrumbs,
            matchedTitleIndices: matchedTitleIndices,
            isLauncherPinned: isPinned,
            isHidden: entry.isHidden
        )
    }

    private static func resolveTarget(
        _ target: CommandTarget,
        context: RankContext,
        commandLookup: [CommandTarget: LauncherCommandDescriptor]
    ) -> LauncherItem? {
        switch target {
        case .path(let canonicalPath):
            if let storagePath = context.pathCatalog.resolveStoragePath(for: canonicalPath),
               let entry = context.visibleEntries.first(where: { $0.path.caseInsensitiveCompare(storagePath) == .orderedSame }) {
                return makeNoteItem(for: entry, context: context)
            }
            guard let casedDir = context.pathCatalog.existingFolderDirectory(for: canonicalPath) else { return nil }
            let folderHidden = context.isHiddenFolder?(canonicalPath) ?? false
            if !context.includeHidden && folderHidden { return nil }
            let parentDir = WorkspacePath.parentDirectory(of: casedDir)
            return LauncherItem(
                kind: .folder(path: casedDir + "/"),
                target: target,
                breadcrumbs: makeBreadcrumbs(forDirectory: parentDir, readmeByDir: context.readmeByDir, pathCatalog: context.pathCatalog),
                isLauncherPinned: context.pinnedSet.contains(target),
                isHidden: folderHidden
            )

        case .command, .parameterizedCommand, .scopedCommand, .launcherPreset, .pipeline:
            guard let descriptor = commandLookup[target] else { return nil }
            return LauncherItem(
                kind: .command(descriptor: descriptor, typedTitle: nil),
                target: target,
                breadcrumbs: [],
                isLauncherPinned: context.pinnedSet.contains(target),
                isHidden: false
            )
        }
    }

    private static func resolveUniqueItems(
        for targets: [CommandTarget],
        context: RankContext,
        limit: Int? = nil
    ) -> [LauncherItem] {
        let commandLookup = context.commandLookup()
        var items: [LauncherItem] = []
        var seenIDs = Set<LauncherItem.ID>()
        for target in targets {
            if let limit, items.count >= limit { break }
            guard let item = resolveTarget(target, context: context, commandLookup: commandLookup) else { continue }
            if seenIDs.insert(item.id).inserted {
                items.append(item)
            }
        }
        return items
    }

    // MARK: - Tab 1: Pinned

    private static func rankPinned(
        query: String,
        pinnedTargets: [CommandTarget],
        context: RankContext
    ) -> [LauncherItem] {
        guard !pinnedTargets.isEmpty else { return [] }
        let resolvedItems = resolveUniqueItems(for: pinnedTargets, context: context)

        if query.isEmpty {
            return Array(resolvedItems.prefix(context.limit))
        }

        let tokens = query.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        var scored: [(item: LauncherItem, score: Int, index: Int)] = []
        for (index, item) in resolvedItems.enumerated() {
            guard let match = scorePinnedItem(item, query: query, tokens: tokens) else { continue }
            let highlighted = LauncherItem(
                kind: item.kind,
                target: item.target,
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
        return Array(scored.prefix(context.limit).map(\.item))
    }

    private static func scorePinnedItem(
        _ item: LauncherItem,
        query: String,
        tokens: [String]
    ) -> (score: Int, titleIndices: Set<Int>)? {
        switch item.kind {
        case .command(let descriptor, _):
            return evaluateCommand(descriptor: descriptor, query: query, tokens: tokens)
        case .note, .folder, .create, .urlAction:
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

    private static func rankRecentEmptyQuery(context: RankContext) -> [LauncherItem] {
        let sortedKeys = context.history.values
            .sorted(by: LauncherHistoryEntry.isMoreRecent)
            .map(\.target)
        var results = resolveUniqueItems(for: sortedKeys, context: context, limit: context.limit)
        var seenIDs = Set(results.map(\.id))

        // Cold-start / sparse fallback: append recent/workspace-pinned notes so the list is never blank.
        if results.count < context.limit {
            let fallbackNotes = rankPathsEmptyQuery(
                entries: context.visibleEntries,
                activeFolder: context.activeFolder,
                limit: context.limit,
                context: context
            )
            for item in fallbackNotes {
                guard results.count < context.limit else { break }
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
        context: RankContext
    ) -> [LauncherItem] {
        guard !commands.isEmpty else { return [] }

        if query.isEmpty {
            var recentItems: [(date: Date, cmd: LauncherCommandDescriptor)] = []
            var restItems: [LauncherCommandDescriptor] = []
            for cmd in commands {
                if let hist = context.history[cmd.target] {
                    recentItems.append((hist.lastUsedAt, cmd))
                } else {
                    restItems.append(cmd)
                }
            }
            recentItems.sort { $0.date > $1.date }
            let ordered = recentItems.map(\.cmd) + restItems
            return ordered.prefix(context.limit).map { cmd in
                LauncherItem(
                    kind: .command(descriptor: cmd, typedTitle: nil),
                    target: cmd.target,
                    isLauncherPinned: context.pinnedSet.contains(cmd.target)
                )
            }
        }

        let tokens = query.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        var scored: [(index: Int, item: LauncherItem, score: Int)] = []
        scored.reserveCapacity(commands.count)
        var matchedTargets = Set<CommandTarget>()

        for (index, cmd) in commands.enumerated() {
            guard let eval = evaluateCommand(descriptor: cmd, query: query, tokens: tokens) else {
                continue
            }
            let recencyBoost = context.history[cmd.target] != nil ? 16 : 0
            let pinBoost = context.pinnedSet.contains(cmd.target) ? 12 : 0
            matchedTargets.insert(cmd.target)
            scored.append((
                index: index,
                item: LauncherItem(
                    kind: .command(descriptor: cmd, typedTitle: nil),
                    target: cmd.target,
                    matchedTitleIndices: eval.titleIndices,
                    isLauncherPinned: context.pinnedSet.contains(cmd.target)
                ),
                score: eval.score + recencyBoost + pinBoost
            ))
        }

        scored.sort { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            return lhs.index < rhs.index
        }

        var results = Array(scored.prefix(context.limit).map(\.item))
        if results.isEmpty {
            for cmd in commands where cmd.acceptsTypedTitle && !matchedTargets.contains(cmd.target) {
                guard results.count < context.limit else { break }
                results.append(LauncherItem(
                    kind: .command(descriptor: cmd, typedTitle: query),
                    target: cmd.target,
                    isLauncherPinned: context.pinnedSet.contains(cmd.target)
                ))
            }
        }
        return results
    }

    // MARK: - Tab 4 (Empty): Paths Only

    private static func rankPathsEmptyQuery(
        entries: [WorkspaceEntrySummary],
        activeFolder: String,
        limit: Int,
        context: RankContext
    ) -> [LauncherItem] {
        let checkActiveFolder = !activeFolder.isEmpty
        let candidates = entries.map { entry -> (entry: WorkspaceEntrySummary, useCount: Int, lastUsedAt: Date, isInActiveFolder: Bool) in
            let target = pathTarget(forStoragePath: entry.path, pathCatalog: context.pathCatalog)
            let history = context.history[target]
            let isInActiveFolder = checkActiveFolder && WorkspacePath.parentDirectory(of: entry.path).lowercased() == activeFolder
            return (entry, history?.useCount ?? 0, history?.lastUsedAt ?? .distantPast, isInActiveFolder)
        }
        let sorted = candidates.sorted { lhs, rhs in
            if lhs.entry.isPinned != rhs.entry.isPinned { return lhs.entry.isPinned && !rhs.entry.isPinned }
            if lhs.useCount != rhs.useCount { return lhs.useCount > rhs.useCount }
            if lhs.lastUsedAt != rhs.lastUsedAt { return lhs.lastUsedAt > rhs.lastUsedAt }
            if lhs.isInActiveFolder != rhs.isInActiveFolder { return lhs.isInActiveFolder && !rhs.isInActiveFolder }
            if lhs.entry.updatedAt != rhs.entry.updatedAt { return lhs.entry.updatedAt > rhs.entry.updatedAt }
            return lhs.entry.path.localizedCaseInsensitiveCompare(rhs.entry.path) == .orderedAscending
        }
        return sorted.prefix(limit).map { makeNoteItem(for: $0.entry, context: context) }
    }

    // MARK: - Scoped Ranking (Drilled into a Path via Tab)

    private static func rankScoped(
        query: String,
        scope: CanonicalLogicalPath,
        context: RankContext
    ) -> [LauncherItem] {
        guard let resolvedScope = context.pathCatalog.resolveScope(scope) else { return [] }
        let scopeDirectory = resolvedScope.directory
        let scopedEntries = context.visibleEntries.filter { resolvedScope.contains(storagePath: $0.path) }

        if query.isEmpty {
            let scopeBreadcrumbs = makeBreadcrumbs(forDirectory: scopeDirectory, readmeByDir: context.readmeByDir, pathCatalog: context.pathCatalog)
            var results: [LauncherItem] = []
            var excludedLowerPath: String?

            if let ownerStoragePath = resolvedScope.ownerPath,
               let ownerEntry = context.allEntries.first(where: { $0.path.caseInsensitiveCompare(ownerStoragePath) == .orderedSame }) {
                excludedLowerPath = ownerEntry.path.lowercased()
                results.append(makeNoteItem(for: ownerEntry, context: context, breadcrumbs: scopeBreadcrumbs))
            } else {
                let folderPath = scopeDirectory + "/"
                let target = CommandTarget.path(scope)
                results.append(LauncherItem(
                    kind: .folder(path: folderPath),
                    target: target,
                    breadcrumbs: scopeBreadcrumbs,
                    isLauncherPinned: context.pinnedSet.contains(target)
                ))
            }

            let childEntries = scopedEntries.filter { $0.path.lowercased() != excludedLowerPath }
            let remainingLimit = max(0, context.limit - results.count)
            if remainingLimit > 0 {
                results.append(contentsOf: rankPathsEmptyQuery(
                    entries: childEntries,
                    activeFolder: scopeDirectory.lowercased(),
                    limit: remainingLimit,
                    context: context
                ))
            }

            for cmd in context.scopedCommands {
                guard results.count < context.limit else { break }
                results.append(LauncherItem(
                    kind: .command(descriptor: cmd, typedTitle: nil),
                    target: cmd.target,
                    breadcrumbs: scopeBreadcrumbs,
                    isLauncherPinned: context.pinnedSet.contains(cmd.target)
                ))
            }

            return results
        }

        return rankUnifiedSearch(
            query: query,
            visibleEntries: scopedEntries,
            commands: context.scopedCommands,
            activeFolder: scopeDirectory.lowercased(),
            scope: resolvedScope,
            context: context
        )
    }

    // MARK: - Unified Search (Paths + Optional Commands + Create)

    private static func rankUnifiedSearch(
        query: String,
        visibleEntries: [WorkspaceEntrySummary],
        commands: [LauncherCommandDescriptor],
        activeFolder: String,
        scope: LogicalPathCatalog.ResolvedScope? = nil,
        context: RankContext
    ) -> [LauncherItem] {
        let foldedQuery = query.lowercased()
        let normalizedQuery = QuickOpenPathFormatting.normalizedMatchPath(query)
        let strippedQuery = normalizedQuery.isEmpty ? query : normalizedQuery
        let foldedStrippedQuery = strippedQuery.lowercased()
        let scopeDirectory = scope?.directory ?? ""
        let anchorSegments = (scopeDirectory.isEmpty ? activeFolder : scopeDirectory).split(separator: "/")

        enum ScoredPayload {
            case note(entry: WorkspaceEntrySummary, titleMatch: QuickOpenFuzzyMatch?, isPinnedInLauncher: Bool)
            case folder(path: String, folderDir: String, leafName: String, isHidden: Bool, target: CommandTarget)
            case command(descriptor: LauncherCommandDescriptor, titleIndices: Set<Int>)
        }

        struct ScoredCandidate {
            let payload: ScoredPayload
            let tier: Int
            let fuzzyScore: Int
            let isPinned: Bool
            let openCount: Int
            let lastOpenedAt: Date
            let proximity: LauncherPathProximity
            let updatedAt: Date
            let sortPath: String
        }

        var scored: [ScoredCandidate] = []
        scored.reserveCapacity(min(visibleEntries.count, 512) + commands.count + 8)

        // 1. Score matching notes (defer LauncherItem, breadcrumbs, and title highlights until top-N selection)
        for entry in visibleEntries {
            let isFolderIndex = context.pathCatalog.isFolderReadme(forStorage: entry.path)
            let parentDir = WorkspacePath.parentDirectory(of: entry.path)
            let displayPath = context.pathCatalog.displayPath(forStorage: entry.path, relativeTo: scope)

            let pathMatch = QuickOpenFuzzyMatcher.match(query: strippedQuery, candidate: displayPath)
            let titleMatch = entry.title.isEmpty ? nil : QuickOpenFuzzyMatcher.match(query: query, candidate: entry.title)
            let exactStoragePathMatch = (pathMatch == nil && titleMatch == nil)
                ? (entry.path.caseInsensitiveCompare(foldedQuery) == .orderedSame
                   || entry.path.caseInsensitiveCompare(foldedStrippedQuery) == .orderedSame)
                : (entry.path.caseInsensitiveCompare(foldedQuery) == .orderedSame
                   || entry.path.caseInsensitiveCompare(foldedStrippedQuery) == .orderedSame)

            // Note: filename is a substring of displayPath, so if pathMatch is nil, filenameMatch is also nil
            // unless exactStoragePathMatch or titleMatch succeeded.
            guard exactStoragePathMatch || pathMatch != nil || titleMatch != nil else { continue }

            let foldedPath = displayPath.lowercased()
            let filename = isFolderIndex ? "" : WorkspacePath.fileStem(for: entry.path, in: context.pathCatalog)
            let foldedFilename = filename.lowercased()
            let foldedTitle = entry.title.lowercased()
            let leafFolderSub = parentDir.split(separator: "/").last ?? ""
            let foldedLeafFolder = leafFolderSub.lowercased()
            let filenameMatch = (isFolderIndex || pathMatch == nil)
                ? nil
                : QuickOpenFuzzyMatcher.match(query: strippedQuery, candidate: filename)

            var hasExactSegment = false
            var hasPrefixSegment = false
            for seg in foldedPath.split(separator: "/") {
                if seg == foldedStrippedQuery {
                    hasExactSegment = true
                    hasPrefixSegment = true
                    break
                } else if !hasPrefixSegment && seg.hasPrefix(foldedStrippedQuery) {
                    hasPrefixSegment = true
                }
            }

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
                    fuzzyScore = 8_200 - (filename.count - strippedQuery.count)
                } else if isFolderIndex && !foldedLeafFolder.isEmpty && foldedLeafFolder.hasPrefix(foldedStrippedQuery) {
                    fuzzyScore = 8_100 - (leafFolderSub.count - strippedQuery.count)
                } else {
                    fuzzyScore = 8_000 - (entry.title.count - query.count)
                }
            } else if hasExactSegment || foldedPath.hasPrefix(foldedStrippedQuery) {
                tier = 4
                fuzzyScore = (hasExactSegment ? 7_600 : 7_400) - min(displayPath.count, 100)
            } else if hasPrefixSegment
                        || foldedFilename.contains(foldedStrippedQuery)
                        || (!foldedTitle.isEmpty && foldedTitle.contains(foldedQuery))
                        || foldedPath.contains(foldedStrippedQuery) {
                tier = 5
                let inFilename = foldedFilename.contains(foldedStrippedQuery)
                let inTitle = !foldedTitle.isEmpty && foldedTitle.contains(foldedQuery)
                fuzzyScore = (inFilename ? 6_300 : (inTitle ? 6_200 : (hasPrefixSegment ? 6_100 : 6_000))) - min(displayPath.count, 100)
            } else {
                tier = 6
                let bestFilename = filenameMatch.map { $0.score + 20 } ?? Int.min
                let bestPath = pathMatch?.score ?? Int.min
                let bestTitle = titleMatch.map { $0.score + 10 } ?? Int.min
                fuzzyScore = max(bestFilename, max(bestPath, bestTitle))
            }

            let target = pathTarget(forStoragePath: entry.path, pathCatalog: context.pathCatalog)
            let hist = context.history[target]
            let proximity = LauncherPathProximity.compute(anchorSegments: anchorSegments, candidateDir: parentDir, isFolderCandidate: isFolderIndex)
            let isPinnedInLauncher = context.pinnedSet.contains(target)
            scored.append(ScoredCandidate(
                payload: .note(entry: entry, titleMatch: titleMatch, isPinnedInLauncher: isPinnedInLauncher),
                tier: tier,
                fuzzyScore: fuzzyScore,
                isPinned: isPinnedInLauncher || entry.isPinned,
                openCount: hist?.useCount ?? 0,
                lastOpenedAt: hist?.lastUsedAt ?? .distantPast,
                proximity: proximity,
                updatedAt: entry.updatedAt,
                sortPath: entry.path
            ))
        }

        // 2. Score matching folders (without owning note/README)
        var folders = Set<String>()
        for entry in visibleEntries {
            var dir = WorkspacePath.parentDirectory(of: entry.path)
            while !dir.isEmpty {
                let candidate = dir + "/"
                if !folders.insert(candidate).inserted {
                    break // Ancestors already inserted
                }
                dir = WorkspacePath.parentDirectory(of: dir)
            }
        }
        for folder in folders {
            let folderDir = folder.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            if let scope, !scope.contains(storagePath: folderDir) {
                continue
            }
            let folderScope = context.pathCatalog.scope(forStorageDirectory: folderDir)
            let folderHidden = context.isHiddenFolder?(folderScope) ?? false
            if !context.includeHidden && folderHidden {
                continue
            }
            if context.pathCatalog.resolveStoragePath(for: folderScope) != nil {
                continue
            }
            if foldedQuery.hasSuffix("/") && folder.lowercased() == foldedQuery {
                continue
            }
            let relativeFolder = scope?.relativeStoragePath(folder) ?? folder
            let matchFolder = QuickOpenPathFormatting.normalizedMatchPath(relativeFolder)
            guard let match = QuickOpenFuzzyMatcher.match(query: strippedQuery, candidate: matchFolder) else { continue }
            let leafName = folderDir.split(separator: "/").last.map(String.init) ?? folderDir
            let foldedLeaf = leafName.lowercased()
            let foldedFolder = relativeFolder.lowercased()

            let tier: Int
            let score: Int
            if foldedFolder == foldedStrippedQuery + "/" || foldedLeaf == foldedStrippedQuery {
                tier = 2
                score = 9_100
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
            let target = CommandTarget.path(folderScope)
            let hist = context.history[target]
            let proximity = LauncherPathProximity.compute(anchorSegments: anchorSegments, candidateDir: folderDir, isFolderCandidate: true)
            scored.append(ScoredCandidate(
                payload: .folder(path: folder, folderDir: folderDir, leafName: leafName, isHidden: folderHidden, target: target),
                tier: tier,
                fuzzyScore: score,
                isPinned: context.pinnedSet.contains(target),
                openCount: hist?.useCount ?? 0,
                lastOpenedAt: hist?.lastUsedAt ?? .distantPast,
                proximity: proximity,
                updatedAt: .distantPast,
                sortPath: folder
            ))
        }

        // 3. Score matching commands / pinned commands
        var matchedCommandTargets = Set<CommandTarget>()
        if !commands.isEmpty {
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

                matchedCommandTargets.insert(cmd.target)
                let hist = context.history[cmd.target]
                scored.append(ScoredCandidate(
                    payload: .command(descriptor: cmd, titleIndices: eval.titleIndices),
                    tier: tier,
                    fuzzyScore: score,
                    isPinned: context.pinnedSet.contains(cmd.target),
                    openCount: hist?.useCount ?? 0,
                    lastOpenedAt: hist?.lastUsedAt ?? .distantPast,
                    proximity: .unrelated,
                    updatedAt: .distantPast,
                    sortPath: "cmd:\(cmd.title)"
                ))
            }
        }

        scored.sort { lhs, rhs in
            if lhs.tier != rhs.tier { return lhs.tier < rhs.tier }
            if lhs.tier <= 2 && lhs.proximity != rhs.proximity { return lhs.proximity < rhs.proximity }
            if lhs.fuzzyScore != rhs.fuzzyScore { return lhs.fuzzyScore > rhs.fuzzyScore }
            if lhs.proximity != rhs.proximity { return lhs.proximity < rhs.proximity }
            if lhs.isPinned != rhs.isPinned { return lhs.isPinned && !rhs.isPinned }
            if lhs.openCount != rhs.openCount { return lhs.openCount > rhs.openCount }
            if lhs.lastOpenedAt != rhs.lastOpenedAt { return lhs.lastOpenedAt > rhs.lastOpenedAt }
            if lhs.updatedAt != rhs.updatedAt { return lhs.updatedAt > rhs.updatedAt }
            return lhs.sortPath.localizedCaseInsensitiveCompare(rhs.sortPath) == .orderedAscending
        }

        // Materialize LauncherItem + breadcrumbs + title highlight indices ONLY for the top `limit` winners.
        let scopeBreadcrumbs = scopeDirectory.isEmpty
            ? []
            : makeBreadcrumbs(forDirectory: scopeDirectory, readmeByDir: context.readmeByDir, pathCatalog: context.pathCatalog)

        var results: [LauncherItem] = []
        results.reserveCapacity(min(scored.count, context.limit) + 2)
        for candidate in scored.prefix(context.limit) {
            switch candidate.payload {
            case .note(let entry, let titleMatch, let isPinnedInLauncher):
                let titleMatchIndices: Set<Int> = {
                    guard !entry.title.isEmpty else { return [] }
                    if entry.title.caseInsensitiveCompare(query) == .orderedSame {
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
                results.append(makeNoteItem(
                    for: entry,
                    context: context,
                    matchedTitleIndices: titleMatchIndices,
                    isPinnedOverride: isPinnedInLauncher
                ))

            case .folder(let folder, let folderDir, let leafName, let folderHidden, let target):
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
                let parentDir = WorkspacePath.parentDirectory(of: folderDir)
                results.append(LauncherItem(
                    kind: .folder(path: folder),
                    target: target,
                    breadcrumbs: makeBreadcrumbs(forDirectory: parentDir, readmeByDir: context.readmeByDir, pathCatalog: context.pathCatalog),
                    matchedTitleIndices: folderTitleIndices,
                    isLauncherPinned: context.pinnedSet.contains(target),
                    isHidden: folderHidden
                ))

            case .command(let cmd, let titleIndices):
                results.append(LauncherItem(
                    kind: .command(descriptor: cmd, typedTitle: nil),
                    target: cmd.target,
                    breadcrumbs: scopeBreadcrumbs,
                    matchedTitleIndices: titleIndices,
                    isLauncherPinned: context.pinnedSet.contains(cmd.target)
                ))
            }
        }
        // An inferred host yields to matching notes and commands.
        let bareTarget = scopeDirectory.isEmpty ? context.bareURL : nil
        if let target = bareTarget {
            let actions = LauncherURLAction.available(for: target).map { LauncherItem(kind: .urlAction($0)) }
            if results.contains(where: { !$0.isFolder }) {
                let visibleActions = actions.prefix(max(0, context.limit - 1))
                let overflow = max(0, results.count + visibleActions.count - context.limit)
                results.removeLast(overflow)
                results.append(contentsOf: visibleActions)
            } else {
                results.insert(contentsOf: actions, at: 0)
            }
        }

        // 5. Create-on-Enter target (+ scoped creation-capable actions pre-bound to typed title)
        let trimmedRelativeQuery = query.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let rawCreateInput = scopeDirectory.isEmpty
            ? query
            : (trimmedRelativeQuery.isEmpty ? "" : "\(scopeDirectory)/\(trimmedRelativeQuery)")
        if let createPath = QuickOpenPathFormatting.normalizedCreatePath(from: rawCreateInput),
           !context.allEntries.contains(where: { $0.path.caseInsensitiveCompare(createPath) == .orderedSame }),
           context.pathCatalog.resolveStoragePath(forLogical: LogicalPathCatalog.empty.logicalPath(forStorage: createPath)) == nil {
            let createDir = WorkspacePath.parentDirectory(of: createPath)
            let createBreadcrumbs = makeBreadcrumbs(forDirectory: createDir, readmeByDir: context.readmeByDir, pathCatalog: context.pathCatalog)
            let createItem = LauncherItem(
                kind: .create(path: createPath),
                breadcrumbs: createBreadcrumbs
            )

            var creationGroup: [LauncherItem] = [createItem]
            if !scopeDirectory.isEmpty && !commands.isEmpty {
                let typedTitle = QuickOpenPathFormatting.initialTitle(forNotePath: createPath)
                let creationActions = commands.filter { $0.acceptsTypedTitle && !matchedCommandTargets.contains($0.target) }
                for action in creationActions {
                    creationGroup.append(LauncherItem(
                        kind: .command(descriptor: action, typedTitle: typedTitle.isEmpty ? nil : typedTitle),
                        target: action.target,
                        breadcrumbs: createBreadcrumbs,
                        isLauncherPinned: context.pinnedSet.contains(action.target)
                    ))
                }
            }

            let hasPrimaryMatch = results.contains { !$0.isFolder }
            if !hasPrimaryMatch {
                results.insert(contentsOf: creationGroup, at: 0)
            } else if bareTarget != nil {
                results.append(contentsOf: creationGroup.prefix(max(0, context.limit - results.count)))
            } else {
                let overflow = max(0, (results.count + creationGroup.count) - context.limit)
                if overflow > 0 {
                    results.removeLast(min(overflow, results.count))
                }
                results.append(contentsOf: creationGroup)
            }
        }

        return Array(results.prefix(context.limit))
    }

    // MARK: - Command Matching

    private static func evaluateCommand(
        descriptor: LauncherCommandDescriptor,
        query: String,
        tokens: [String]
    ) -> (score: Int, titleIndices: Set<Int>)? {
        var bestScore: Int?
        var titleIndices: Set<Int> = []

        func consider(_ match: QuickOpenFuzzyMatch?, bonus: Int) {
            guard let match else { return }
            let candidateScore = match.score + bonus
            if bestScore == nil || candidateScore > bestScore! {
                bestScore = candidateScore
            }
        }

        if let titleMatch = QuickOpenFuzzyMatcher.match(query: query, candidate: descriptor.title) {
            consider(titleMatch, bonus: 200)
            titleIndices = Set(titleMatch.matchedIndices)
        }

        if let targetTitle = descriptor.boundTarget?.title, !targetTitle.isEmpty {
            consider(QuickOpenFuzzyMatcher.match(query: query, candidate: "\(descriptor.title) \(targetTitle)"), bonus: 140)
        }

        let combinedCategoryTitle = "\(descriptor.category.title) \(descriptor.title)"
        if let combinedMatch = QuickOpenFuzzyMatcher.match(query: query, candidate: combinedCategoryTitle) {
            consider(combinedMatch, bonus: 120)
            if titleIndices.isEmpty {
                let prefixOffset = descriptor.category.title.count + 1
                titleIndices = Set(
                    combinedMatch.matchedIndices.compactMap { idx in
                        idx >= prefixOffset ? idx - prefixOffset : nil
                    }
                )
            }
        }

        if let subtitle = descriptor.subtitle {
            consider(QuickOpenFuzzyMatcher.match(query: query, candidate: subtitle), bonus: 50)
        }
        consider(QuickOpenFuzzyMatcher.match(query: query, candidate: descriptor.category.title), bonus: 30)
        for keyword in descriptor.keywords {
            consider(QuickOpenFuzzyMatcher.match(query: query, candidate: keyword), bonus: 80)
        }

        // Multi-token fallback (e.g. "note trash" or "copy path"): every token must match at least one field.
        if bestScore == nil && tokens.count > 1 {
            var totalScore = 0
            var collectedTitleIndices: Set<Int> = []
            for token in tokens {
                var tokenBest: Int?
                func considerToken(_ match: QuickOpenFuzzyMatch?, bonus: Int) {
                    guard let match else { return }
                    let candidateScore = match.score + bonus
                    if tokenBest == nil || candidateScore > tokenBest! {
                        tokenBest = candidateScore
                    }
                }
                if let m = QuickOpenFuzzyMatcher.match(query: token, candidate: descriptor.title) {
                    considerToken(m, bonus: 100)
                    collectedTitleIndices.formUnion(m.matchedIndices)
                }
                if let targetTitle = descriptor.boundTarget?.title {
                    considerToken(QuickOpenFuzzyMatcher.match(query: token, candidate: targetTitle), bonus: 70)
                }
                if let subtitle = descriptor.subtitle {
                    considerToken(QuickOpenFuzzyMatcher.match(query: token, candidate: subtitle), bonus: 30)
                }
                considerToken(QuickOpenFuzzyMatcher.match(query: token, candidate: descriptor.category.title), bonus: 20)
                for keyword in descriptor.keywords {
                    considerToken(QuickOpenFuzzyMatcher.match(query: token, candidate: keyword), bonus: 50)
                }
                guard let resolved = tokenBest else { return nil }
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
        catalog: LogicalPathCatalog
    ) -> [CanonicalLogicalPath: WorkspaceEntrySummary] {
        var map: [CanonicalLogicalPath: WorkspaceEntrySummary] = [:]
        for entry in entries {
            map[catalog.canonicalLogicalPath(forStorage: entry.path)] = entry
        }
        return map
    }

    private static func makeBreadcrumbs(
        forDirectory directory: String,
        readmeByDir: [CanonicalLogicalPath: WorkspaceEntrySummary],
        pathCatalog: LogicalPathCatalog
    ) -> [QuickOpenBreadcrumb] {
        pathCatalog.scopeAncestors(forStorageDirectory: directory).map { ancestor in
            let readme = readmeByDir[ancestor.scope]
            let rawTitle = readme?.title.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let title = rawTitle.isEmpty
                ? WorkspacePath.displayName(forDirectory: ancestor.directory)
                : rawTitle
            return QuickOpenBreadcrumb(
                logicalPath: ancestor.scope,
                directoryPath: ancestor.directory,
                title: title,
                icon: readme?.icon
            )
        }
    }
}
