import Foundation

struct RecentSearchEntry: Codable, Equatable, Hashable, Identifiable {
    var id: String
    var summary: String
    var query: String
    var filter: FilterGroup
    var sort: SavedViewSort
    var viewAs: SavedViewPresentation
    var notesLayout: NotesViewLayout
    var todoLayout: TodoViewLayout
    var calendarLayout: CalendarViewLayout
    var usedAt: Date

    init(
        id: String = UUID().uuidString,
        summary: String,
        query: String,
        filter: FilterGroup,
        sort: SavedViewSort = .defaultRecent,
        viewAs: SavedViewPresentation = .notes,
        notesLayout: NotesViewLayout = .list,
        todoLayout: TodoViewLayout = .nested,
        calendarLayout: CalendarViewLayout = .month,
        usedAt: Date = Date()
    ) {
        self.id = id
        self.summary = summary
        self.query = query
        self.filter = filter
        self.sort = sort
        self.viewAs = viewAs
        self.notesLayout = notesLayout
        self.todoLayout = todoLayout
        self.calendarLayout = calendarLayout
        self.usedAt = usedAt
    }

    /// Formats the display text dynamically from the saved filter and query using the current roster,
    /// falling back to the persisted summary if formatting yields empty text.
    func displaySummary(roster: HouseholdRoster?) -> String {
        let formatted = SavedViewRuleFormatter.englishSummary(
            for: filter,
            query: query,
            roster: roster
        ).trimmingCharacters(in: .whitespacesAndNewlines)
        return formatted.isEmpty ? summary : formatted
    }

    /// Dedup key so repeating the same query + filter moves it to the top instead of duplicating.
    /// Formats without a roster so member renames keep the same dedup key.
    var semanticKey: String {
        let normalizedSummary = displaySummary(roster: nil)
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return "\(normalizedSummary)|\(trimmedQuery)|\(viewAs.rawValue)"
    }
}

struct RecentSearchesSnapshot: Codable, Equatable {
    static let currentVersion = 1
    var version: Int = Self.currentVersion
    var items: [RecentSearchEntry] = []
}

/// Persists recent searches per group locally in `<rootDirectory>/recent-searches.json`.
final class RecentSearchesStore {
    static let maxEntries = 12
    private let fileURL: URL
    private(set) var snapshot: RecentSearchesSnapshot

    init(rootDirectory: URL) {
        self.fileURL = rootDirectory.appendingPathComponent("recent-searches.json", isDirectory: false)
        self.snapshot = Self.load(from: fileURL)
    }

    var entries: [RecentSearchEntry] {
        snapshot.items
    }

    @discardableResult
    func record(_ entry: RecentSearchEntry) -> [RecentSearchEntry] {
        let trimmedSummary = entry.summary.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedSummary.isEmpty else { return entries }
        var updated = snapshot
        let key = entry.semanticKey
        updated.items.removeAll { $0.semanticKey == key }
        updated.items.insert(entry, at: 0)
        if updated.items.count > Self.maxEntries {
            updated.items = Array(updated.items.prefix(Self.maxEntries))
        }
        persistIfChanged(updated)
        return entries
    }

    @discardableResult
    func delete(id: String) -> [RecentSearchEntry] {
        var updated = snapshot
        updated.items.removeAll { $0.id == id }
        persistIfChanged(updated)
        return entries
    }

    @discardableResult
    func clear() -> [RecentSearchEntry] {
        var updated = snapshot
        updated.items.removeAll()
        persistIfChanged(updated)
        return entries
    }

    private func persistIfChanged(_ updated: RecentSearchesSnapshot) {
        guard updated != snapshot else { return }
        snapshot = updated
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(updated)
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try data.write(to: fileURL, options: .atomic)
        } catch {
            // Non-fatal local convenience cache
        }
    }

    private static func load(from url: URL) -> RecentSearchesSnapshot {
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode(RecentSearchesSnapshot.self, from: data)
        else {
            return RecentSearchesSnapshot()
        }
        return decoded
    }
}
