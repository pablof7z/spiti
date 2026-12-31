import Foundation

public struct RecentSearchEntry: Codable, Equatable, Hashable, Identifiable {
    public var id: String
    public var summary: String
    public var query: String
    public var filter: FilterGroup
    public var sort: SortSpec
    public var viewAs: ViewPresentation
    public var notesLayout: NotesViewLayout
    public var todoLayout: TodoViewLayout
    public var calendarLayout: CalendarViewLayout
    public var usedAt: Date

    public init(
        id: String = UUID().uuidString,
        summary: String,
        query: String,
        filter: FilterGroup,
        sort: SortSpec = .defaultRecent,
        viewAs: ViewPresentation = .notes,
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
    public func displaySummary(roster: HouseholdRoster?) -> String {
        let formatted = ViewRuleFormatter.englishSummary(
            for: filter,
            query: query,
            roster: roster
        ).trimmingCharacters(in: .whitespacesAndNewlines)
        return formatted.isEmpty ? summary : formatted
    }

    /// Dedup key so repeating the same query + filter moves it to the top instead of duplicating.
    /// Formats without a roster so member renames keep the same dedup key.
    public var semanticKey: String {
        let normalizedSummary = displaySummary(roster: nil)
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return "\(normalizedSummary)|\(trimmedQuery)|\(viewAs.rawValue)"
    }
}

public struct RecentSearchesSnapshot: Codable, Equatable {
    public static let currentVersion = 1
    public var version: Int = Self.currentVersion
    public var items: [RecentSearchEntry] = []

    public init(
        version: Int = Self.currentVersion,
        items: [RecentSearchEntry] = []
    ) {
        self.version = version
        self.items = items
    }
}

/// Persists recent searches per group locally in `<rootDirectory>/recent-searches.json`.
public final class RecentSearchesStore {
    public static let maxEntries = 12
    private let fileURL: URL
    private(set) var snapshot: RecentSearchesSnapshot

    public init(rootDirectory: URL) {
        self.fileURL = rootDirectory.appendingPathComponent("recent-searches.json", isDirectory: false)
        self.snapshot = Self.load(from: fileURL)
    }

    public var entries: [RecentSearchEntry] {
        snapshot.items
    }

    @discardableResult
    public func record(_ entry: RecentSearchEntry) -> [RecentSearchEntry] {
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
    public func delete(id: String) -> [RecentSearchEntry] {
        var updated = snapshot
        updated.items.removeAll { $0.id == id }
        persistIfChanged(updated)
        return entries
    }

    @discardableResult
    public func clear() -> [RecentSearchEntry] {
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
