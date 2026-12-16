import Foundation

enum CommandPaletteCategory: String, CaseIterable, Hashable, Sendable {
    case quickActions
    case note
    case clipboard
    case navigation
    case views
    case groups
    case window
    case settings

    var title: String {
        switch self {
        case .quickActions: return "Quick Actions"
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

struct WorkspaceCommandItem: Identifiable {
    let id: String
    let title: String
    let subtitle: String?
    let category: CommandPaletteCategory
    let systemImage: String
    let keywords: [String]
    let hotkeyAction: HotkeyAction?
    let isDestructive: Bool
    let perform: @MainActor () -> Void

    init(
        id: String,
        title: String,
        subtitle: String? = nil,
        category: CommandPaletteCategory,
        systemImage: String,
        keywords: [String] = [],
        hotkeyAction: HotkeyAction? = nil,
        isDestructive: Bool = false,
        perform: @escaping @MainActor () -> Void
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.category = category
        self.systemImage = systemImage
        self.keywords = keywords
        self.hotkeyAction = hotkeyAction
        self.isDestructive = isDestructive
        self.perform = perform
    }
}

struct CommandPaletteMatch: Identifiable {
    let item: WorkspaceCommandItem
    let score: Int
    let matchedTitleIndices: Set<Int>
    let isRecent: Bool

    var id: String { item.id }
}

enum CommandPaletteFilter {
    static func filter(
        items: [WorkspaceCommandItem],
        query rawQuery: String,
        recentIDs: [String] = []
    ) -> [CommandPaletteMatch] {
        let trimmed = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let recentRank: [String: Int] = Dictionary(
            recentIDs.enumerated().map { ($0.element, $0.offset) },
            uniquingKeysWith: { first, _ in first }
        )

        if trimmed.isEmpty {
            var recents: [(rank: Int, item: WorkspaceCommandItem)] = []
            var rest: [WorkspaceCommandItem] = []
            for item in items {
                if let rank = recentRank[item.id] {
                    recents.append((rank, item))
                } else {
                    rest.append(item)
                }
            }
            recents.sort { $0.rank < $1.rank }
            let recentMatches = recents.map {
                CommandPaletteMatch(item: $0.item, score: 0, matchedTitleIndices: [], isRecent: true)
            }
            let restMatches = rest.map {
                CommandPaletteMatch(item: $0, score: 0, matchedTitleIndices: [], isRecent: false)
            }
            return recentMatches + restMatches
        }

        let tokens = trimmed
            .split(whereSeparator: { $0.isWhitespace })
            .map(String.init)

        var scored: [(index: Int, match: CommandPaletteMatch)] = []
        scored.reserveCapacity(items.count)

        for (index, item) in items.enumerated() {
            guard let evaluation = evaluate(item: item, query: trimmed, tokens: tokens) else {
                continue
            }
            let isRecent = recentRank[item.id] != nil
            let recencyBoost = recentRank[item.id].map { max(1, 16 - $0) } ?? 0
            let match = CommandPaletteMatch(
                item: item,
                score: evaluation.score + recencyBoost,
                matchedTitleIndices: evaluation.titleIndices,
                isRecent: isRecent
            )
            scored.append((index, match))
        }

        scored.sort { lhs, rhs in
            if lhs.match.score != rhs.match.score {
                return lhs.match.score > rhs.match.score
            }
            return lhs.index < rhs.index
        }

        return scored.map(\.match)
    }

    private static func evaluate(
        item: WorkspaceCommandItem,
        query: String,
        tokens: [String]
    ) -> (score: Int, titleIndices: Set<Int>)? {
        var bestScore: Int?
        var titleIndices: Set<Int> = []

        if let titleMatch = QuickOpenFuzzyMatcher.match(query: query, candidate: item.title) {
            bestScore = titleMatch.score + 200
            titleIndices = Set(titleMatch.matchedIndices)
        }

        let combinedCategoryTitle = "\(item.category.title) \(item.title)"
        if let combinedMatch = QuickOpenFuzzyMatcher.match(query: query, candidate: combinedCategoryTitle) {
            let candidateScore = combinedMatch.score + 120
            if bestScore == nil || candidateScore > bestScore! {
                bestScore = candidateScore
            }
            if titleIndices.isEmpty {
                let prefixOffset = item.category.title.count + 1
                titleIndices = Set(
                    combinedMatch.matchedIndices.compactMap { idx in
                        idx >= prefixOffset ? idx - prefixOffset : nil
                    }
                )
            }
        }

        if let subtitle = item.subtitle,
           let subtitleMatch = QuickOpenFuzzyMatcher.match(query: query, candidate: subtitle) {
            let candidateScore = subtitleMatch.score + 50
            if bestScore == nil || candidateScore > bestScore! {
                bestScore = candidateScore
            }
        }

        if let categoryMatch = QuickOpenFuzzyMatcher.match(query: query, candidate: item.category.title) {
            let candidateScore = categoryMatch.score + 30
            if bestScore == nil || candidateScore > bestScore! {
                bestScore = candidateScore
            }
        }

        for keyword in item.keywords {
            if let kwMatch = QuickOpenFuzzyMatcher.match(query: query, candidate: keyword) {
                let candidateScore = kwMatch.score + 80
                if bestScore == nil || candidateScore > bestScore! {
                    bestScore = candidateScore
                }
            }
        }

        // Multi-token fallback (e.g. "note delete" or "path copy"): every token must match at least one field.
        if bestScore == nil && tokens.count > 1 {
            var totalScore = 0
            var collectedTitleIndices: Set<Int> = []
            for token in tokens {
                var tokenBest: Int?
                if let m = QuickOpenFuzzyMatcher.match(query: token, candidate: item.title) {
                    tokenBest = m.score + 100
                    collectedTitleIndices.formUnion(m.matchedIndices)
                }
                if let subtitle = item.subtitle,
                   let m = QuickOpenFuzzyMatcher.match(query: token, candidate: subtitle) {
                    let s = m.score + 30
                    if tokenBest == nil || s > tokenBest! { tokenBest = s }
                }
                if let m = QuickOpenFuzzyMatcher.match(query: token, candidate: item.category.title) {
                    let s = m.score + 20
                    if tokenBest == nil || s > tokenBest! { tokenBest = s }
                }
                for keyword in item.keywords {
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
}

enum CommandPaletteSelection {
    static func resolve(currentID: String?, in matches: [CommandPaletteMatch]) -> String? {
        guard !matches.isEmpty else { return nil }
        if let currentID, matches.contains(where: { $0.id == currentID }) {
            return currentID
        }
        return matches.first?.id
    }

    static func moved(from currentID: String?, by delta: Int, in matches: [CommandPaletteMatch]) -> String? {
        guard !matches.isEmpty else { return nil }
        guard let currentID,
              let index = matches.firstIndex(where: { $0.id == currentID }) else {
            return delta >= 0 ? matches.first?.id : matches.last?.id
        }
        let count = matches.count
        let nextIndex = ((index + delta) % count + count) % count
        return matches[nextIndex].id
    }
}

final class CommandPaletteHistoryStore {
    static let shared = CommandPaletteHistoryStore()
    static let defaultStorageKey = "spiti.commandPalette.recentIDs.v1"
    static let maxEntries = 12

    private let defaults: UserDefaults
    private let storageKey: String

    init(
        defaults: UserDefaults = .standard,
        storageKey: String = CommandPaletteHistoryStore.defaultStorageKey
    ) {
        self.defaults = defaults
        self.storageKey = storageKey
    }

    func recentIDs() -> [String] {
        defaults.stringArray(forKey: storageKey) ?? []
    }

    func recordExecution(id: String) {
        let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        var current = recentIDs().filter { $0 != trimmed }
        current.insert(trimmed, at: 0)
        if current.count > Self.maxEntries {
            current = Array(current.prefix(Self.maxEntries))
        }
        defaults.set(current, forKey: storageKey)
    }

    func clear() {
        defaults.removeObject(forKey: storageKey)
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

    static func wikilink(for rawPath: String) -> String {
        let relative = relativePath(for: rawPath)
        let stripped: String
        if relative.lowercased().hasSuffix(".md") {
            stripped = String(relative.dropLast(3))
        } else {
            stripped = relative
        }
        return "[[\(stripped)]]"
    }

    static func spitiLink(for rawPath: String, groupID: UUID?) -> String {
        if let deepLink = SpitiNoteDeepLink(groupID: groupID, path: rawPath) {
            return deepLink.url.absoluteString
        }
        let relative = relativePath(for: rawPath)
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
