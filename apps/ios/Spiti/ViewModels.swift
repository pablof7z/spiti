import Foundation

enum ViewPresentation: String, Codable, CaseIterable, Identifiable, Hashable, Sendable {
    case notes
    case todos
    case calendar
    case contacts
    case kanban

    var id: String { rawValue }

    var label: String {
        switch self {
        case .notes: return "Notes"
        case .todos: return "Todos"
        case .calendar: return "Calendar"
        case .contacts: return "Contacts"
        case .kanban: return "Kanban"
        }
    }

    var defaultIcon: String {
        switch self {
        case .notes: return "doc.text.magnifyingglass"
        case .todos: return "checklist"
        case .calendar: return "calendar"
        case .contacts: return "person.crop.circle"
        case .kanban: return "rectangle.split.3x1"
        }
    }
}

enum KanbanColumnColor: String, Codable, CaseIterable, Identifiable, Hashable, Sendable {
    case blue
    case indigo
    case purple
    case pink
    case red
    case orange
    case yellow
    case green
    case teal
    case slate

    var id: String { rawValue }

    var label: String {
        switch self {
        case .blue: return "Blue"
        case .indigo: return "Indigo"
        case .purple: return "Purple"
        case .pink: return "Pink"
        case .red: return "Red"
        case .orange: return "Orange"
        case .yellow: return "Yellow"
        case .green: return "Green"
        case .teal: return "Teal"
        case .slate: return "Slate"
        }
    }
}

/// Writable mutations derived from a Kanban column's `FilterGroup` when moving or creating a card.
enum KanbanColumnWriteAction: Equatable, Hashable, Sendable {
    case setProperty(key: String, value: String)
    case removeProperty(key: String)
    case setPropertyToCurrentUser(key: String)
    case setAssignee(token: String)
    case clearAssignee
    case addTags([String])
    case moveToDirectory(String)
}

enum KanbanChildNotesMode: String, Codable, CaseIterable, Identifiable, Hashable, Sendable {
    case separate
    case grouped
    case hidden

    var id: String { rawValue }

    var label: String {
        switch self {
        case .separate: return "Separate"
        case .grouped: return "Grouped"
        case .hidden: return "Hidden"
        }
    }

    var accessibilityDescription: String {
        switch self {
        case .separate:
            return "Separate cards. Every matching nested note appears as its own card in its column."
        case .grouped:
            return "Grouped under parent. Direct matching child notes attach as compact rows at the bottom of their parent card."
        case .hidden:
            return "Hidden. Matching child notes are omitted and only top-level matching notes appear as cards."
        }
    }

    init(from decoder: Decoder) throws {
        let single = try decoder.singleValueContainer()
        let raw = try single.decode(String.self)
        if let parsed = KanbanChildNotesMode(rawValue: raw) {
            self = parsed
            return
        }
        if decoder.requiresCanonicalViewQuery {
            throw ViewQueryError.invalid("Unknown Kanban childNotes mode '\(raw)'. Use separate, grouped, or hidden.")
        }
        self = .separate
    }

    func encode(to encoder: Encoder) throws {
        var single = encoder.singleValueContainer()
        try single.encode(rawValue)
    }
}

struct KanbanColumn: Codable, Equatable, Hashable, Identifiable, Sendable {
    var id: String
    var title: String
    var color: KanbanColumnColor
    var startsFolded: Bool
    var isFallback: Bool
    var filter: FilterGroup
    var childPropertyKey: String?

    init(
        id: String = UUID().uuidString,
        title: String,
        color: KanbanColumnColor = .blue,
        startsFolded: Bool = false,
        isFallback: Bool = false,
        filter: FilterGroup = FilterGroup(),
        childPropertyKey: String? = nil
    ) {
        self.id = id
        self.title = title
        self.color = color
        self.startsFolded = startsFolded
        self.isFallback = isFallback
        self.filter = isFallback ? FilterGroup() : filter
        self.childPropertyKey = Self.normalizedChildPropertyKey(childPropertyKey)
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case title
        case color
        case startsFolded
        case isFallback
        case filter
        case childPropertyKey
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
        color = try c.decode(KanbanColumnColor.self, forKey: .color)
        startsFolded = try c.decodeIfPresent(Bool.self, forKey: .startsFolded) ?? false
        isFallback = try c.decodeIfPresent(Bool.self, forKey: .isFallback) ?? false
        let decodedFilter = try c.decodeIfPresent(FilterGroup.self, forKey: .filter) ?? FilterGroup()
        filter = isFallback ? FilterGroup() : decodedFilter
        childPropertyKey = Self.normalizedChildPropertyKey(
            try c.decodeIfPresent(String.self, forKey: .childPropertyKey)
        )
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(title, forKey: .title)
        try c.encode(color, forKey: .color)
        try c.encode(startsFolded, forKey: .startsFolded)
        if isFallback {
            try c.encode(true, forKey: .isFallback)
        }
        if !isFallback, !filter.children.isEmpty {
            try c.encode(filter, forKey: .filter)
        }
        if let key = trimmedChildPropertyKey {
            try c.encode(key, forKey: .childPropertyKey)
        }
    }

    static func == (lhs: KanbanColumn, rhs: KanbanColumn) -> Bool {
        lhs.id == rhs.id
            && lhs.title == rhs.title
            && lhs.color == rhs.color
            && lhs.startsFolded == rhs.startsFolded
            && lhs.isFallback == rhs.isFallback
            && lhs.childPropertyKey == rhs.childPropertyKey
            && lhs.filter.semanticallyEquals(rhs.filter)
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
        hasher.combine(title)
        hasher.combine(color)
        hasher.combine(startsFolded)
        hasher.combine(isFallback)
        hasher.combine(childPropertyKey)
        filter.hashSemantically(into: &hasher)
    }

    static func normalizedChildPropertyKey(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    var trimmedChildPropertyKey: String? {
        Self.normalizedChildPropertyKey(childPropertyKey)
    }

    var trimmedTitle: String {
        title.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var hasMatchingCriteria: Bool {
        !isFallback && !filter.children.isEmpty
    }

    var isValid: Bool {
        guard !trimmedTitle.isEmpty else { return false }
        if isFallback { return true }
        return !filter.children.isEmpty
    }

    var acceptsCardDrop: Bool {
        !isFallback && !extractWriteActions().isEmpty
    }

    static func defaultFallback(startsFolded: Bool = false) -> KanbanColumn {
        KanbanColumn(
            id: KanbanBoardConfig.maybeColumnID,
            title: "Maybe?",
            color: .indigo,
            startsFolded: startsFolded,
            isFallback: true,
            filter: FilterGroup()
        )
    }

    /// Walks `filter` (across both `all` and `any` groups) and extracts every writable mutation
    /// (path directory moves, property values/removals, assignee changes, and tags) while skipping
    /// read-only predicates like `created_at`, `updated_at`, `presence`, or negations.
    func extractWriteActions() -> [KanbanColumnWriteAction] {
        guard !isFallback else { return [] }
        var actions: [KanbanColumnWriteAction] = []

        func visit(_ group: FilterGroup) {
            for node in group.children {
                switch node {
                case .group(let nested):
                    visit(nested)
                case .rule(let rule):
                    appendAction(for: rule, into: &actions)
                }
            }
        }

        visit(filter)
        return actions
    }

    private func appendAction(for rule: FilterRule, into actions: inout [KanbanColumnWriteAction]) {
        switch rule.field {
        case .path:
            guard rule.op == .startsWith || rule.op == .equals || rule.op == .inList else { return }
            guard let raw = rule.value.listValue.first?.trimmingCharacters(in: CharacterSet(charactersIn: "/ ")),
                  !raw.isEmpty else { return }
            let dir = raw.lowercased().hasSuffix(".md")
                ? WorkspacePath.parentDirectory(of: "/\(raw)").trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
                : raw
            if !dir.isEmpty {
                actions.append(.moveToDirectory(dir))
            }

        case .assigned:
            if rule.op == .isEmpty {
                actions.append(.clearAssignee)
                return
            }
            guard rule.op == .equals || rule.op == .inList else { return }
            guard let token = rule.value.listValue.first?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !token.isEmpty else { return }
            if token.lowercased() == ViewAssigneeToken.unassigned {
                actions.append(.clearAssignee)
            } else {
                actions.append(.setAssignee(token: token))
            }

        case .tags:
            guard rule.op == .equals || rule.op == .inList else { return }
            let tags = rule.value.listValue
                .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "# \t\n")) }
                .filter { !$0.isEmpty }
            if !tags.isEmpty {
                actions.append(.addTags(tags))
            }

        case .property(let rawKey):
            let key = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !key.isEmpty,
                  NoteDocument.isValidKey(key),
                  !NoteDocument.isNonWritableReservedPropertyKey(key) else { return }
            if NoteDocument.isAssigneePropertyKey(key) {
                if rule.op == .isEmpty {
                    actions.append(.clearAssignee)
                } else if rule.op == .equals || rule.op == .inList,
                          let val = rule.value.listValue.first?.trimmingCharacters(in: .whitespacesAndNewlines),
                          !val.isEmpty {
                    actions.append(.setAssignee(token: val))
                }
                return
            }
            if rule.op == .isEmpty {
                actions.append(.removeProperty(key: key))
            } else if rule.op == .equals || rule.op == .inList {
                if case .date = rule.value { return }
                guard let val = rule.value.listValue.first?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !val.isEmpty else { return }
                if val.lowercased() == ViewAssigneeToken.currentUser {
                    actions.append(.setPropertyToCurrentUser(key: key))
                } else {
                    actions.append(.setProperty(key: key, value: val))
                }
            }

        default:
            break
        }
    }
}

enum KanbanNoteOpenTarget: String, Codable, CaseIterable, Identifiable, Hashable, Sendable {
    case currentPane = "current_pane"
    case splitRight = "split_right"
    case splitBelow = "split_below"
    case foregroundTab = "foreground_tab"
    case backgroundTab = "background_tab"
    case newWindow = "new_window"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .currentPane: return "Current Pane"
        case .splitRight: return "Split Right"
        case .splitBelow: return "Split Below"
        case .foregroundTab: return "Foreground Tab"
        case .backgroundTab: return "Background Tab"
        case .newWindow: return "New Window"
        }
    }

    var systemImage: String {
        switch self {
        case .currentPane: return "rectangle"
        case .splitRight: return "rectangle.split.2x1"
        case .splitBelow: return "rectangle.split.1x2"
        case .foregroundTab: return "plus.rectangle.on.rectangle"
        case .backgroundTab: return "rectangle.on.rectangle"
        case .newWindow: return "macwindow.badge.plus"
        }
    }

    var openDisposition: OpenDisposition {
        switch self {
        case .currentPane: return .currentPane
        case .splitRight: return .split(.right)
        case .splitBelow: return .split(.down)
        case .foregroundTab: return .newTab
        case .backgroundTab: return .backgroundTab
        case .newWindow: return .newWindow
        }
    }
}

struct KanbanBoardConfig: Codable, Equatable, Hashable, Sendable {
    static let maybeColumnID = "__maybe__"
    static let defaultNotNowID = "not-now"
    static let defaultDoneID = "done"

    var columns: [KanbanColumn]
    var childNotes: KanbanChildNotesMode
    var openTarget: KanbanNoteOpenTarget

    init(
        columns: [KanbanColumn],
        childNotes: KanbanChildNotesMode = .separate,
        openTarget: KanbanNoteOpenTarget = .currentPane
    ) {
        self.columns = columns
        self.childNotes = childNotes
        self.openTarget = openTarget
    }

    private enum CodingKeys: String, CodingKey {
        case columns
        case childNotes
        case openTarget
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        columns = try c.decode([KanbanColumn].self, forKey: .columns)
        childNotes = try c.decodeIfPresent(KanbanChildNotesMode.self, forKey: .childNotes) ?? .separate
        openTarget = try c.decodeIfPresent(KanbanNoteOpenTarget.self, forKey: .openTarget) ?? .currentPane
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(columns, forKey: .columns)
        if childNotes != .separate {
            try c.encode(childNotes, forKey: .childNotes)
        }
        if openTarget != .currentPane {
            try c.encode(openTarget, forKey: .openTarget)
        }
    }

    mutating func setColumnFolded(_ folded: Bool, forBucketID bucketID: String) {
        if let idx = columns.firstIndex(where: { $0.id == bucketID }) {
            columns[idx].startsFolded = folded
        }
    }

    @discardableResult
    mutating func moveColumn(id sourceID: String, toPositionOf targetID: String) -> Bool {
        guard sourceID != targetID,
              let fromIndex = columns.firstIndex(where: { $0.id == sourceID }),
              let toIndex = columns.firstIndex(where: { $0.id == targetID }) else {
            return false
        }
        let moved = columns.remove(at: fromIndex)
        columns.insert(moved, at: toIndex)
        return true
    }

    @discardableResult
    mutating func reorderColumns(to orderedIDs: [String]) -> Bool {
        let byID = Dictionary(uniqueKeysWithValues: columns.map { ($0.id, $0) })
        var seen: Set<String> = []
        var reordered: [KanbanColumn] = []
        reordered.reserveCapacity(columns.count)
        for id in orderedIDs where seen.insert(id).inserted {
            if let column = byID[id] {
                reordered.append(column)
            }
        }
        for column in columns where !seen.contains(column.id) {
            reordered.append(column)
        }
        guard reordered.map(\.id) != columns.map(\.id) else { return false }
        columns = reordered
        return true
    }

    static var fizzyDefaults: KanbanBoardConfig {
        KanbanBoardConfig(
            columns: [
                KanbanColumn(
                    id: defaultNotNowID,
                    title: "Not Now",
                    color: .slate,
                    startsFolded: true,
                    filter: FilterGroup(children: [
                        .rule(FilterRule(id: "not-now-status", field: .property("status"), op: .equals, value: .string("not-now")))
                    ])
                ),
                .defaultFallback(startsFolded: false),
                KanbanColumn(
                    id: defaultDoneID,
                    title: "Done",
                    color: .green,
                    startsFolded: true,
                    filter: FilterGroup(children: [
                        .rule(FilterRule(id: "done-status", field: .property("status"), op: .equals, value: .string("done")))
                    ])
                )
            ]
        )
    }
}

enum NotesViewLayout: String, Codable, CaseIterable, Identifiable, Hashable, Sendable {
    case list
    case cards

    var id: String { rawValue }

    var label: String {
        switch self {
        case .list: return "List"
        case .cards: return "Cards"
        }
    }

    var systemImage: String {
        switch self {
        case .list: return "list.bullet"
        case .cards: return "square.grid.2x2"
        }
    }
}

enum TodoViewLayout: String, Codable, CaseIterable, Identifiable, Hashable, Sendable {
    case nested
    case grouped
    case list

    var id: String { rawValue }

    var label: String {
        switch self {
        case .nested: return "Nested"
        case .grouped: return "Grouped"
        case .list: return "List"
        }
    }

    var systemImage: String {
        switch self {
        case .nested: return "list.bullet.indent"
        case .grouped: return "list.bullet"
        case .list: return "list.bullet.rectangle"
        }
    }
}

enum CalendarViewLayout: String, Codable, CaseIterable, Identifiable, Hashable, Sendable {
    case month
    case agenda

    var id: String { rawValue }

    var label: String {
        switch self {
        case .month: return "Month"
        case .agenda: return "Agenda"
        }
    }
}

enum ViewSortField: String, Codable, CaseIterable, Identifiable, Hashable, Sendable {
    case updatedAt
    case createdAt
    case due
    case title
    case matchingCount

    var id: String { rawValue }

    var label: String {
        switch self {
        case .updatedAt: return "Updated Date"
        case .createdAt: return "Created Date"
        case .due: return "Due Date"
        case .title: return "Name"
        case .matchingCount: return "Item Count"
        }
    }
}

enum ViewSortDirection: String, Codable, CaseIterable, Hashable, Sendable {
    case ascending
    case descending

    var label: String {
        switch self {
        case .ascending: return "Ascending"
        case .descending: return "Descending"
        }
    }
}

struct ViewSort: Codable, Equatable, Hashable, Sendable {
    var field: ViewSortField
    var direction: ViewSortDirection

    static let defaultRecent = ViewSort(field: .updatedAt, direction: .descending)
    static let defaultDueAscending = ViewSort(field: .due, direction: .ascending)
    static let defaultTitle = ViewSort(field: .title, direction: .ascending)

    init(field: ViewSortField, direction: ViewSortDirection) {
        self.field = field
        self.direction = direction
    }

    init(from decoder: Decoder) throws {
        guard let value = try? decoder.singleValueContainer().decode(String.self) else {
            throw ViewQueryError.invalid("Expected a sort name such as due or -updatedAt.")
        }
        let descending = value.hasPrefix("-")
        let name = descending ? String(value.dropFirst()) : value
        guard let field = ViewSortField(rawValue: name) else {
            throw ViewQueryError.invalid("Unknown sort '\(value)'. Use updatedAt, createdAt, due, title, or matchingCount.")
        }
        self.init(field: field, direction: descending ? .descending : .ascending)
    }

    func encode(to encoder: Encoder) throws {
        var value = encoder.singleValueContainer()
        try value.encode((direction == .descending ? "-" : "") + field.rawValue)
    }
}

enum FilterMatchMode: String, Codable, CaseIterable, Hashable, Sendable {
    case all
    case any

    var label: String {
        switch self {
        case .all: return "All"
        case .any: return "Any"
        }
    }
}

struct NotePresenceInfo: Equatable, Hashable, Sendable {
    let activeCount: Int
    let lastSeenAt: Date
}

enum FilterField: Codable, Equatable, Hashable, Sendable {
    case type
    case status
    case assigned
    case mentions
    case path
    case tags
    case due
    case date
    case dateRange
    case createdAt
    case updatedAt
    case presence
    case lastPresence
    case text
    case property(String)

    var label: String {
        switch self {
        case .type: return "Type"
        case .status: return "Status"
        case .assigned: return "Assigned"
        case .mentions: return "Mentions"
        case .path: return "Path"
        case .tags: return "Tags"
        case .due: return "Due Date"
        case .date: return "Date"
        case .dateRange: return "Date Range"
        case .createdAt: return "Created"
        case .updatedAt: return "Updated"
        case .presence: return "Active Presence"
        case .lastPresence: return "Last Presence"
        case .text: return "Text"
        case .property(let key): return key
        }
    }

    static var standardFields: [FilterField] {
        [.type, .status, .assigned, .mentions, .path, .tags, .due, .date, .createdAt, .updatedAt, .presence, .lastPresence, .text]
    }

    var isDateField: Bool {
        switch self {
        case .due, .date, .dateRange, .createdAt, .updatedAt, .lastPresence:
            return true
        default:
            return false
        }
    }

    var defaultOperator: FilterOperator {
        switch self {
        case .type, .status: return .equals
        case .assigned, .mentions, .tags, .path: return .inList
        case .text: return .contains
        case .due, .date, .dateRange, .createdAt, .updatedAt: return .lessThanOrEqual
        case .presence: return .exists
        case .lastPresence: return .greaterThanOrEqual
        case .property: return .equals
        }
    }

    var allowedOperators: [FilterOperator] {
        switch self {
        case .type, .status:
            return [.equals, .notEquals]
        case .assigned, .tags:
            return [.inList, .notInList, .isEmpty, .exists]
        case .mentions:
            return [.inList, .notInList, .equals, .notEquals, .isEmpty, .exists]
        case .path:
            return [.inList, .notInList, .startsWith, .notEquals]
        case .text:
            return [.contains, .notEquals]
        case .presence:
            return [.exists, .isEmpty]
        case .due, .date, .dateRange, .createdAt, .updatedAt, .lastPresence:
            return [.lessThanOrEqual, .lessThan, .greaterThanOrEqual, .greaterThan, .equals, .exists, .isEmpty]
        case .property:
            return [.equals, .notEquals, .inList, .notInList, .contains, .lessThan, .lessThanOrEqual, .greaterThan, .greaterThanOrEqual, .exists, .isEmpty]
        }
    }

    private enum CodingKeys: String, CodingKey {
        case kind
        case key
    }

    init(from decoder: Decoder) throws {
        if let single = try? decoder.singleValueContainer(),
           let raw = try? single.decode(String.self) {
            self = Self.fromRawString(raw)
            return
        }
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try container.decode(String.self, forKey: .kind)
        if kind == "property" {
            let key = try container.decode(String.self, forKey: .key)
            self = .property(key)
        } else {
            self = Self.fromRawString(kind)
        }
    }

    func encode(to encoder: Encoder) throws {
        switch self {
        case .property(let key):
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode("property", forKey: .kind)
            try container.encode(key, forKey: .key)
        default:
            var single = encoder.singleValueContainer()
            try single.encode(rawKindString)
        }
    }

    fileprivate var rawKindString: String {
        switch self {
        case .type: return "type"
        case .status: return "status"
        case .assigned: return "assigned"
        case .mentions: return "mentions"
        case .path: return "path"
        case .tags: return "tags"
        case .due: return "due"
        case .date: return "date"
        case .dateRange: return "date_range"
        case .createdAt: return "created_at"
        case .updatedAt: return "updated_at"
        case .presence: return "presence"
        case .lastPresence: return "last_presence"
        case .text: return "text"
        case .property(let key): return "property:\(key)"
        }
    }

    private static func fromRawString(_ raw: String) -> FilterField {
        switch raw.lowercased() {
        case "type": return .type
        case "status": return .status
        case "assigned": return .assigned
        case "mentions": return .mentions
        case "path": return .path
        case "tags": return .tags
        case "due": return .due
        case "date": return .date
        case "date_range", "daterange", "date-range": return .dateRange
        case "created_at", "createdat": return .createdAt
        case "updated_at", "updatedat": return .updatedAt
        case "presence", "active_presence": return .presence
        case "last_presence", "lastpresence", "presence_at": return .lastPresence
        case "text": return .text
        default:
            if raw.lowercased().hasPrefix("property:") {
                return .property(String(raw.dropFirst("property:".count)))
            }
            return .property(raw)
        }
    }
}

enum FilterOperator: String, Codable, CaseIterable, Hashable, Sendable {
    case equals
    case notEquals
    case inList
    case notInList
    case startsWith
    case contains
    case lessThan
    case lessThanOrEqual
    case greaterThan
    case greaterThanOrEqual
    case exists
    case isEmpty

    var label: String {
        switch self {
        case .equals: return "is"
        case .notEquals: return "is not"
        case .inList: return "is any of"
        case .notInList: return "is none of"
        case .startsWith: return "starts with"
        case .contains: return "contains"
        case .lessThan: return "before"
        case .lessThanOrEqual: return "on or before"
        case .greaterThan: return "after"
        case .greaterThanOrEqual: return "on or after"
        case .exists: return "is set"
        case .isEmpty: return "is empty"
        }
    }

    var requiresValue: Bool {
        self != .exists && self != .isEmpty
    }
}

enum DateFilterPreset: String, Codable, CaseIterable, Identifiable, Hashable, Sendable {
    case overdue
    case today
    case next7Days
    case past7Days
    case hasDate

    var id: String { rawValue }

    var dateWindow: RelativeDateWindow? {
        switch self {
        case .past7Days: RelativeDateWindow(direction: .past, days: 7)
        case .next7Days: RelativeDateWindow(direction: .next, days: 7)
        default: nil
        }
    }

    var label: String {
        switch self {
        case .overdue: return "Overdue"
        case .today: return "Today"
        case .next7Days: return "Next 7 Days"
        case .past7Days: return "Past 7 Days"
        case .hasDate: return "Has Date"
        }
    }
}

struct RelativeDateWindow: Codable, Equatable, Hashable, Sendable {
    enum Direction: String, Codable, CaseIterable, Identifiable, Sendable {
        case past
        case next

        var id: String { rawValue }
        var label: String { self == .past ? "Past" : "Next" }
    }

    let direction: Direction
    let days: Int

    var bounds: ClosedRange<Int> {
        let amount = max(days, 0)
        return direction == .past ? -amount...0 : 0...amount
    }

    var label: String {
        "\(direction.label) \(days) \(days == 1 ? "day" : "days")"
    }
}

enum RelativeDateUnit: String, Codable, CaseIterable, Identifiable, Hashable, Sendable {
    case minutes
    case hours
    case days
    case weeks
    case months

    var id: String { rawValue }

    var singularLabel: String {
        switch self {
        case .minutes: return "minute"
        case .hours: return "hour"
        case .days: return "day"
        case .weeks: return "week"
        case .months: return "month"
        }
    }

    var pluralLabel: String { rawValue }

    func label(for amount: Int) -> String {
        abs(amount) == 1 ? singularLabel : pluralLabel
    }

    var isSubDay: Bool {
        self == .minutes || self == .hours
    }

    var calendarComponent: Calendar.Component {
        switch self {
        case .minutes: return .minute
        case .hours: return .hour
        case .days: return .day
        case .weeks: return .weekOfYear
        case .months: return .month
        }
    }
}

enum RelativeDateDirection: String, Codable, CaseIterable, Identifiable, Hashable, Sendable {
    case ago = "ago"
    case fromNow = "in the future"

    var id: String { rawValue }

    var label: String {
        self == .ago ? "ago" : "from now"
    }

    init?(wireValue: String) {
        switch wireValue.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "ago":
            self = .ago
        case "in the future", "from now":
            self = .fromNow
        default:
            return nil
        }
    }
}

enum FilterDateValue: Codable, Equatable, Hashable, Sendable {
    case absolute(String)
    case relativeDays(Int)
    case relative(amount: Int, unit: RelativeDateUnit, direction: RelativeDateDirection)
    case window(RelativeDateWindow)
    case preset(DateFilterPreset)

    var relativeComponents: (amount: Int, unit: RelativeDateUnit, direction: RelativeDateDirection)? {
        switch self {
        case .relative(let amount, let unit, let direction):
            return (max(amount, 0), unit, direction)
        case .relativeDays(let days):
            if days < 0 {
                return (abs(days), .days, .ago)
            }
            return (days, .days, .fromNow)
        default:
            return nil
        }
    }

    var displayLabel: String {
        switch self {
        case .absolute(let iso):
            return iso
        case .relativeDays(let days):
            if days == 0 { return "Today" }
            if days == 1 { return "Tomorrow" }
            if days == -1 { return "Yesterday" }
            if days > 0 { return "\(days) days from now" }
            return "\(abs(days)) days ago"
        case .relative(let amount, let unit, let direction):
            let clamped = max(amount, 0)
            if clamped == 0 {
                return unit.isSubDay ? "now" : "today"
            }
            return "\(clamped) \(unit.label(for: clamped)) \(direction.label)"
        case .window(let window):
            return window.label
        case .preset(let preset):
            return preset.label
        }
    }
}

enum FilterValue: Codable, Equatable, Hashable, Sendable {
    case string(String)
    case stringList([String])
    case date(FilterDateValue)
    case none

    var stringValue: String {
        switch self {
        case .string(let s): return s
        case .stringList(let list): return list.joined(separator: ", ")
        case .date(let d): return d.displayLabel
        case .none: return ""
        }
    }

    var listValue: [String] {
        switch self {
        case .stringList(let list): return list
        case .string(let s): return s.isEmpty ? [] : [s]
        default: return []
        }
    }
}

struct FilterRule: Codable, Equatable, Hashable, Identifiable, Sendable {
    var id: String
    var field: FilterField
    var op: FilterOperator
    var value: FilterValue

    init(
        id: String = UUID().uuidString,
        field: FilterField,
        op: FilterOperator,
        value: FilterValue = .none
    ) {
        self.id = id
        self.field = field
        self.op = op
        self.value = value
    }
}

struct FilterGroup: Codable, Equatable, Hashable, Identifiable, Sendable {
    var id: String
    var match: FilterMatchMode
    var children: [FilterNode]

    init(
        id: String = UUID().uuidString,
        match: FilterMatchMode = .all,
        children: [FilterNode] = []
    ) {
        self.id = id
        self.match = match
        self.children = children
    }

    init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer().decode([String: [FilterNode]].self)
        guard value.count == 1, let (name, children) = value.first,
              let match = FilterMatchMode(rawValue: name) else {
            throw ViewQueryError.invalid("Expected one all or any group.")
        }
        self.init(id: decoder.queryNodeID, match: match, children: children)
    }

    func encode(to encoder: Encoder) throws {
        var value = encoder.singleValueContainer()
        try value.encode([match.rawValue: children])
    }

    var isEmpty: Bool {
        children.isEmpty
    }

    var hasNestedGroups: Bool {
        if match == .any { return true }
        return children.contains { node in
            if case .group = node { return true }
            return false
        }
    }

    var dependsOnBodyOrUpdatedAt: Bool {
        children.contains(where: { node in
            switch node {
            case .rule(let rule):
                return rule.field == .text || rule.field == .updatedAt
            case .group(let group):
                return group.dependsOnBodyOrUpdatedAt
            }
        })
    }

    var ruleCount: Int {
        children.reduce(0) { acc, node in
            switch node {
            case .rule: return acc + 1
            case .group(let sub): return acc + sub.ruleCount
            }
        }
    }

    func semanticallyEquals(_ other: FilterGroup) -> Bool {
        guard match == other.match, children.count == other.children.count else { return false }
        for (lhs, rhs) in zip(children, other.children) {
            if !lhs.semanticallyEquals(rhs) { return false }
        }
        return true
    }

    func hashSemantically(into hasher: inout Hasher) {
        hasher.combine(match)
        hasher.combine(children.count)
        for child in children {
            child.hashSemantically(into: &hasher)
        }
    }
}

extension FilterNode {
    func semanticallyEquals(_ other: FilterNode) -> Bool {
        switch (self, other) {
        case (.rule(let a), .rule(let b)):
            return a.field == b.field && a.op == b.op && a.value == b.value
        case (.group(let a), .group(let b)):
            return a.semanticallyEquals(b)
        default:
            return false
        }
    }

    func hashSemantically(into hasher: inout Hasher) {
        switch self {
        case .rule(let r):
            hasher.combine(0)
            hasher.combine(r.field)
            hasher.combine(r.op)
            hasher.combine(r.value)
        case .group(let g):
            hasher.combine(1)
            g.hashSemantically(into: &hasher)
        }
    }
}

indirect enum FilterNode: Codable, Equatable, Hashable, Identifiable, Sendable {
    case rule(FilterRule)
    case group(FilterGroup)

    init(from decoder: Decoder) throws {
        if var values = try? decoder.unkeyedContainer() {
            self = .rule(try Self.decodeRule(&values, decoder: decoder))
        } else {
            let group = try FilterGroup(from: decoder)
            if !decoder.requiresCanonicalViewQuery, let window = Self.editableDateWindow(in: group) {
                self = .rule(window)
            } else {
                self = .group(group)
            }
        }
    }

    func encode(to encoder: Encoder) throws {
        switch self {
        case .group(let group):
            try group.encode(to: encoder)
        case .rule(let rule):
            if let expanded = Self.expandDateRule(rule) {
                try expanded.encode(to: encoder)
                return
            }
            var values = encoder.unkeyedContainer()
            try values.encode(rule.field.rawKindString)
            try values.encode(Self.operators.first { $0.value == rule.op }?.key ?? rule.op.rawValue)
            switch rule.value {
            case .none: break
            case .string(let value): try values.encode(value)
            case .stringList(let list): try values.encode(list)
            case .date(.absolute(let date)): try values.encode(date)
            case .date(.preset), .date(.window):
                throw ViewQueryError.invalid("Date presets and windows require a date field.")
            case .date(.relativeDays(let days)):
                var relative = values.nestedUnkeyedContainer()
                try relative.encode(days.magnitude)
                try relative.encode("days")
                try relative.encode(days < 0 ? "ago" : "in the future")
            case .date(.relative(let amount, let unit, let direction)):
                var relative = values.nestedUnkeyedContainer()
                try relative.encode(max(amount, 0))
                try relative.encode(unit.rawValue)
                try relative.encode(direction.rawValue)
            }
        }
    }

    private static func expandDateRule(_ rule: FilterRule) -> FilterNode? {
        guard rule.field.isDateField else { return nil }
        if case .date(.window(let window)) = rule.value {
            return expandDateWindow(window, rule: rule)
        }
        let preset: DateFilterPreset
        switch rule.value {
        case .date(.preset(let value)):
            preset = value
        case .string(let value):
            guard let stored = DateFilterPreset(rawValue: value) else { return nil }
            preset = stored
        default:
            return nil
        }

        func bound(_ op: FilterOperator, _ days: Int, suffix: String = "bound") -> FilterNode {
            .rule(FilterRule(id: "\(rule.id)-\(suffix)", field: rule.field, op: op, value: .date(.relativeDays(days))))
        }
        let missing: FilterNode = .rule(FilterRule(id: "\(rule.id)-missing", field: rule.field, op: .isEmpty))
        if !rule.op.requiresValue {
            return .rule(FilterRule(id: rule.id, field: rule.field, op: rule.op))
        }
        let negated = rule.op == .notEquals
        switch preset {
        case .hasDate:
            return negated ? missing : .rule(FilterRule(id: rule.id, field: rule.field, op: .exists))
        case .today:
            return bound(negated ? .notEquals : .equals, 0)
        case .overdue:
            if negated {
                return .group(FilterGroup(id: rule.id, match: .any, children: [missing, bound(.greaterThanOrEqual, 0)]))
            }
            return bound(.lessThan, 0)
        case .past7Days, .next7Days:
            return preset.dateWindow.map { expandDateWindow($0, rule: rule) }
        }
    }

    private static func expandDateWindow(_ window: RelativeDateWindow, rule: FilterRule) -> FilterNode {
        let bounds = window.bounds
        func bound(_ op: FilterOperator, _ days: Int, suffix: String) -> FilterNode {
            .rule(FilterRule(id: "\(rule.id)-\(suffix)", field: rule.field, op: op, value: .date(.relativeDays(days))))
        }
        if rule.op == .notEquals {
            let missing = FilterNode.rule(FilterRule(id: "\(rule.id)-missing", field: rule.field, op: .isEmpty))
            return .group(FilterGroup(id: rule.id, match: .any, children: [
                missing, bound(.lessThan, bounds.lowerBound, suffix: "lower"), bound(.greaterThan, bounds.upperBound, suffix: "upper")
            ]))
        }
        return .group(FilterGroup(id: rule.id, children: [
            bound(.greaterThanOrEqual, bounds.lowerBound, suffix: "lower"), bound(.lessThanOrEqual, bounds.upperBound, suffix: "upper")
        ]))
    }

    private static func editableDateWindow(in group: FilterGroup) -> FilterRule? {
        let negated = group.match == .any
        let first = negated ? 1 : 0
        guard group.children.count == first + 2,
              case .rule(let lower) = group.children[first],
              case .rule(let upper) = group.children[first + 1],
              lower.field.isDateField, lower.field == upper.field,
              lower.op == (negated ? .lessThan : .greaterThanOrEqual),
              upper.op == (negated ? .greaterThan : .lessThanOrEqual),
              case .date(.relativeDays(let start)) = lower.value,
              case .date(.relativeDays(let end)) = upper.value
        else { return nil }

        if negated {
            guard case .rule(let missing) = group.children[0],
                  missing.field == lower.field, missing.op == .isEmpty
            else { return nil }
        }
        let window: RelativeDateWindow
        if start == 0, end > 0 {
            window = RelativeDateWindow(direction: .next, days: end)
        } else if end == 0, start < 0, start != Int.min {
            window = RelativeDateWindow(direction: .past, days: -start)
        } else {
            return nil
        }
        return FilterRule(id: group.id, field: lower.field, op: negated ? .notEquals : .equals, value: .date(.window(window)))
    }

    private static let operators: [String: FilterOperator] = [
        "=": .equals, "!=": .notEquals, "in": .inList, "not in": .notInList,
        "under": .startsWith, "empty": .isEmpty,
        "<": .lessThan, "<=": .lessThanOrEqual, ">": .greaterThan, ">=": .greaterThanOrEqual
    ]

    private static func decodeRule(_ values: inout UnkeyedDecodingContainer, decoder: Decoder) throws -> FilterRule {
        let fieldDecoder = try values.superDecoder()
        let fieldName = try fieldDecoder.singleValueContainer().decode(String.self)
        let field = try FilterField(from: fieldDecoder)
        if case .property(let name) = field, !fieldName.lowercased().hasPrefix("property:") || name.isEmpty {
            throw ViewQueryError.invalid("Unknown field '\(fieldName)'. Use property:Name for a frontmatter property.")
        }
        let symbol = try values.decode(String.self)
        guard let op = operators[symbol] ?? FilterOperator(rawValue: symbol) else {
            throw ViewQueryError.invalid("Unknown operator '\(symbol)'.")
        }
        let strict = decoder.requiresCanonicalViewQuery
        let membership = op == .inList || op == .notInList
        let isMultiChoice = field == .type || field == .status
        let isNegatedDate = field.isDateField && op == .notEquals
        if strict, !field.allowedOperators.contains(op), !(isMultiChoice && membership), !isNegatedDate {
            throw ViewQueryError.invalid("Operator \(symbol) does not apply to \(fieldName).")
        }

        let isPropertyDateComparison: Bool
        if case .property = field {
            isPropertyDateComparison = (op == .lessThan || op == .lessThanOrEqual || op == .greaterThan || op == .greaterThanOrEqual)
        } else {
            isPropertyDateComparison = false
        }

        let value: FilterValue
        if values.isAtEnd {
            if strict, op.requiresValue {
                throw ViewQueryError.invalid("Expected a value for \(fieldName).")
            }
            value = .none
        } else if field.isDateField || isPropertyDateComparison {
            if strict, !op.requiresValue {
                throw ViewQueryError.invalid("Unexpected date for \(fieldName) \(symbol).")
            }
            value = try .date(dateValue(from: values.superDecoder(), op: op))
        } else if case .property = field {
            let valueDecoder = try values.superDecoder()
            if !membership, let relativeDate = try? Self.decodeRelativeDateTuple(from: valueDecoder) {
                value = .date(relativeDate)
            } else if let list = try? [String](from: valueDecoder) {
                if strict, !membership || list.isEmpty || list.contains(where: { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) {
                    throw ViewQueryError.invalid("Expected a non-empty list with in or not in for \(fieldName).")
                }
                value = .stringList(list)
            } else {
                let text = try String(from: valueDecoder)
                if strict, membership || !op.requiresValue || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    throw ViewQueryError.invalid("Invalid value for \(fieldName) \(symbol).")
                }
                value = .string(text)
            }
        } else if let list = try? values.decode([String].self) {
            if strict, !membership || list.isEmpty || list.contains(where: { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) {
                throw ViewQueryError.invalid("Expected a non-empty list with in or not in for \(fieldName).")
            }
            value = .stringList(list)
        } else {
            let text = try values.decode(String.self)
            if strict, membership || !op.requiresValue || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                throw ViewQueryError.invalid("Invalid value for \(fieldName) \(symbol).")
            }
            value = .string(text)
        }
        guard values.isAtEnd else {
            throw ViewQueryError.invalid("Unexpected extra value in the \(fieldName) rule.")
        }
        return FilterRule(id: decoder.queryNodeID, field: field, op: op, value: value)
    }

    private static func decodeRelativeDateTuple(from decoder: Decoder) throws -> FilterDateValue {
        var tuple = try decoder.unkeyedContainer()
        let count = try tuple.decode(UInt.self)
        let rawUnit = try tuple.decode(String.self)
        let rawDirection = try tuple.decode(String.self)
        guard let unit = RelativeDateUnit(rawValue: rawUnit.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()),
              let direction = RelativeDateDirection(wireValue: rawDirection),
              tuple.isAtEnd else {
            throw ViewQueryError.invalid("Expected [number, unit, \"ago\" or \"in the future\"] for a relative date.")
        }
        if unit == .days {
            switch direction {
            case .ago where count == Int.min.magnitude:
                return .relativeDays(Int.min)
            case .ago where count <= UInt(Int.max):
                return .relativeDays(-Int(count))
            case .fromNow where count <= UInt(Int.max):
                return .relativeDays(Int(count))
            default:
                throw ViewQueryError.invalid("Relative date count is out of range.")
            }
        }
        guard count <= UInt(Int.max) else {
            throw ViewQueryError.invalid("Relative date count is out of range.")
        }
        return .relative(amount: Int(count), unit: unit, direction: direction)
    }

    private static func dateValue(from decoder: Decoder, op: FilterOperator) throws -> FilterDateValue {
        if (try? decoder.unkeyedContainer()) != nil {
            return try decodeRelativeDateTuple(from: decoder)
        }

        let text = try decoder.singleValueContainer().decode(String.self)
        if !decoder.requiresCanonicalViewQuery {
            if text == "today", op != .equals, op != .notEquals {
                return .relativeDays(0)
            }
            if text.hasPrefix("today+") || text.hasPrefix("today-"), let days = Int(text.dropFirst("today".count)) {
                return .relativeDays(days)
            }
            if let preset = DateFilterPreset(rawValue: text) {
                return .preset(preset)
            }
            return .absolute(text)
        }
        if NoteDocument.parseFlexibleDate(text) != nil { return .absolute(text) }
        throw ViewQueryError.invalid("Expected a date such as 2026-12-14 or a relative date such as [7, \"days\", \"ago\"].")
    }

    var id: String {
        switch self {
        case .rule(let r): return r.id
        case .group(let g): return g.id
        }
    }
}

enum ViewAssigneeToken {
    static let currentUser = "current_user"
    static let unassigned = "unassigned"
}

enum ArchiveFilterMode: String, Codable, CaseIterable, Identifiable, Hashable, Sendable {
    case exclude
    case include
    case only

    var id: String { rawValue }

    var label: String {
        switch self {
        case .exclude: return "Exclude archived"
        case .include: return "Include archived"
        case .only: return "Only archived"
        }
    }

    var shortLabel: String {
        switch self {
        case .exclude: return "Exclude"
        case .include: return "Include"
        case .only: return "Only"
        }
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        guard let mode = ArchiveFilterMode(rawValue: raw.lowercased()) else {
            throw ViewQueryError.invalid("Unknown archived mode '\(raw)'. Use exclude, include, or only.")
        }
        self = mode
    }
}

struct WorkspaceView: Codable, Equatable, Hashable, Identifiable, Sendable {
    /// Canonical workspace note path (e.g. `"/views/todos.md"`), or a synthetic ID for ad-hoc Search/CLI queries.
    var id: String
    var title: String
    var icon: String?
    /// Optional path to a base view note (max 1 level of extension).
    var extendsPath: String?
    var filter: FilterGroup
    var archived: ArchiveFilterMode
    var sort: ViewSort
    var viewAs: ViewPresentation
    var notesLayout: NotesViewLayout
    var todoLayout: TodoViewLayout
    var calendarLayout: CalendarViewLayout
    var kanbanConfig: KanbanBoardConfig?
    var showMatchingCount: Bool
    var showUnreadIndicator: Bool

    init(
        id: String = UUID().uuidString,
        title: String,
        icon: String? = nil,
        extendsPath: String? = nil,
        filter: FilterGroup = FilterGroup(),
        archived: ArchiveFilterMode = .exclude,
        sort: ViewSort = .defaultRecent,
        viewAs: ViewPresentation = .notes,
        notesLayout: NotesViewLayout = .list,
        todoLayout: TodoViewLayout = .nested,
        calendarLayout: CalendarViewLayout = .month,
        kanbanConfig: KanbanBoardConfig? = nil,
        showMatchingCount: Bool = true,
        showUnreadIndicator: Bool = false
    ) {
        self.id = id
        self.title = title
        self.icon = icon
        self.extendsPath = extendsPath
        self.filter = filter
        self.archived = archived
        self.sort = sort
        self.viewAs = viewAs
        self.notesLayout = notesLayout
        self.todoLayout = todoLayout
        self.calendarLayout = calendarLayout
        self.kanbanConfig = kanbanConfig
        self.showMatchingCount = showMatchingCount
        self.showUnreadIndicator = showUnreadIndicator
    }

    var effectiveKanbanConfig: KanbanBoardConfig {
        kanbanConfig ?? .fizzyDefaults
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, icon
        case extendsPath = "extends"
        case archived
        case sort, viewAs
        case query = "where"
        case notesLayout, todoLayout, calendarLayout, kanbanConfig
        case showMatchingCount, showUnreadIndicator
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if decoder.requiresCanonicalViewQuery {
            let fields = try decoder.container(keyedBy: ViewQueryKey.self).allKeys
            let unknown = fields.filter { CodingKeys(rawValue: $0.stringValue) == nil }
            if let key = unknown.sorted(by: { $0.stringValue < $1.stringValue }).first {
                throw ViewQueryError.invalid("Unknown query field '\(key.stringValue)'. Use viewAs, sort, archived, or where.")
            }
            guard !fields.isEmpty else {
                throw ViewQueryError.invalid("Expected viewAs, sort, archived, or where in the query.")
            }
            id = try c.decodeIfPresent(String.self, forKey: .id) ?? "__cli_search__"
            title = try c.decodeIfPresent(String.self, forKey: .title) ?? "Search"
        } else {
            id = try c.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
            title = try c.decodeIfPresent(String.self, forKey: .title) ?? "View"
        }
        icon = try c.decodeIfPresent(String.self, forKey: .icon)
        let rawExtends = try c.decodeIfPresent(String.self, forKey: .extendsPath)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        extendsPath = (rawExtends?.isEmpty == false) ? rawExtends : nil
        if c.contains(.query) {
            switch try c.decode(FilterNode.self, forKey: .query) {
            case .group(let group): filter = group
            case .rule(let rule): filter = FilterGroup(id: "where", children: [.rule(rule)])
            }
        } else {
            filter = FilterGroup(id: "where")
        }
        sort = try c.decodeIfPresent(ViewSort.self, forKey: .sort) ?? .defaultRecent
        archived = try c.decodeIfPresent(ArchiveFilterMode.self, forKey: .archived) ?? .exclude
        viewAs = try c.decodeIfPresent(ViewPresentation.self, forKey: .viewAs) ?? .notes
        notesLayout = try c.decodeIfPresent(NotesViewLayout.self, forKey: .notesLayout) ?? .list
        todoLayout = try c.decodeIfPresent(TodoViewLayout.self, forKey: .todoLayout) ?? .nested
        calendarLayout = try c.decodeIfPresent(CalendarViewLayout.self, forKey: .calendarLayout) ?? .month
        kanbanConfig = try c.decodeIfPresent(KanbanBoardConfig.self, forKey: .kanbanConfig)
        showMatchingCount = try c.decodeIfPresent(Bool.self, forKey: .showMatchingCount) ?? true
        showUnreadIndicator = try c.decodeIfPresent(Bool.self, forKey: .showUnreadIndicator) ?? false
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(title, forKey: .title)
        try c.encodeIfPresent(icon, forKey: .icon)
        try c.encodeIfPresent(extendsPath, forKey: .extendsPath)
        try c.encode(filter, forKey: .query)
        if archived != .exclude {
            try c.encode(archived, forKey: .archived)
        }
        try c.encode(sort, forKey: .sort)
        try c.encode(viewAs, forKey: .viewAs)
        try c.encode(notesLayout, forKey: .notesLayout)
        try c.encode(todoLayout, forKey: .todoLayout)
        try c.encode(calendarLayout, forKey: .calendarLayout)
        try c.encodeIfPresent(kanbanConfig, forKey: .kanbanConfig)
        try c.encode(showMatchingCount, forKey: .showMatchingCount)
        try c.encode(showUnreadIndicator, forKey: .showUnreadIndicator)
    }

    var emojiIcon: String? {
        icon.flatMap { NoteDocument.isEmoji($0) ? $0 : nil }
    }

    var systemIcon: String {
        guard let icon, emojiIcon == nil, !icon.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return viewAs.defaultIcon
        }
        return icon
    }

    static var defaultHouseholdViews: [WorkspaceView] {
        [
            WorkspaceView(
                id: "views/todos.md",
                title: "Todos",
                icon: "checklist",
                filter: FilterGroup(
                    id: "default-todos-root",
                    match: .all,
                    children: [
                        .rule(FilterRule(id: "default-todos-type", field: .type, op: .equals, value: .string("todo"))),
                        .rule(FilterRule(id: "default-todos-status", field: .status, op: .notEquals, value: .string("done")))
                    ]
                ),
                sort: .defaultRecent,
                viewAs: .todos,
                todoLayout: .nested,
                calendarLayout: .month,
                showMatchingCount: true,
                showUnreadIndicator: false
            ),
            WorkspaceView(
                id: "views/calendar.md",
                title: "Calendar",
                icon: "calendar",
                filter: FilterGroup(
                    id: "default-calendar-root",
                    match: .all,
                    children: [
                        .rule(FilterRule(id: "default-calendar-type", field: .type, op: .equals, value: .string("calendar")))
                    ]
                ),
                sort: .defaultDueAscending,
                viewAs: .calendar,
                todoLayout: .nested,
                calendarLayout: .month,
                showMatchingCount: false,
                showUnreadIndicator: false
            ),
            WorkspaceView(
                id: "views/contacts.md",
                title: "Contacts",
                icon: "person.crop.circle",
                filter: FilterGroup(
                    id: "default-contacts-root",
                    match: .all,
                    children: [
                        .rule(FilterRule(id: "default-contacts-type", field: .type, op: .equals, value: .string("contact")))
                    ]
                ),
                sort: .defaultTitle,
                viewAs: .contacts,
                todoLayout: .nested,
                calendarLayout: .month,
                showMatchingCount: false,
                showUnreadIndicator: true
            )
        ]
    }

    static func makeNew(
        title: String,
        viewAs: ViewPresentation,
        directory: String = "",
        scopeToDirectory: Bool = true
    ) -> WorkspaceView {
        let cleanDir = directory.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        var rules: [FilterNode] = []
        switch viewAs {
        case .todos:
            rules.append(.rule(FilterRule(id: "new-view-todos-type", field: .type, op: .equals, value: .string("todo"))))
            rules.append(.rule(FilterRule(id: "new-view-todos-status", field: .status, op: .notEquals, value: .string("done"))))
        case .calendar:
            rules.append(.rule(FilterRule(id: "new-view-calendar-type", field: .type, op: .equals, value: .string("calendar"))))
        case .contacts:
            rules.append(.rule(FilterRule(id: "new-view-contacts-type", field: .type, op: .equals, value: .string("contact"))))
        case .notes, .kanban:
            break
        }
        if scopeToDirectory && !cleanDir.isEmpty {
            rules.append(.rule(FilterRule(id: "new-view-path-scope", field: .path, op: .inList, value: .stringList([cleanDir]))))
        }

        let sort: ViewSort
        switch viewAs {
        case .calendar: sort = .defaultDueAscending
        case .contacts: sort = .defaultTitle
        case .notes, .todos, .kanban: sort = .defaultRecent
        }

        return WorkspaceView(
            title: title,
            icon: viewAs.defaultIcon,
            filter: FilterGroup(id: "where", match: .all, children: rules),
            sort: sort,
            viewAs: viewAs,
            todoLayout: .nested,
            calendarLayout: .month,
            kanbanConfig: viewAs == .kanban ? .fizzyDefaults : nil,
            showMatchingCount: viewAs == .todos,
            showUnreadIndicator: false
        )
    }
}

enum ViewResolution: Equatable {
    case resolved(view: WorkspaceView, basePath: String?)
    case unresolvedBase(missingPath: String)
    case chainedExtensionNotAllowed(basePath: String)

    var resolvedView: WorkspaceView? {
        if case .resolved(let view, _) = self { return view }
        return nil
    }
}

/// Parses and serializes `spiti-view` JSON payloads for both file-backed `type: view` notes
/// and inline `` ```spiti-view `` blocks, and resolves 1-level `extends` inheritance.
enum ViewDocument {
    static let fenceLanguage = "spiti-view"

    /// Canonical `spiti-view` JSON schema shared by standalone view notes and inline view blocks.
    struct BlockPayload: Codable, Equatable, Sendable {
        static let defaultLimit = 10
        static let minLimit = 1
        static let maxLimit = 100

        var title: String?
        var icon: String?
        var extendsPath: String?
        var filter: FilterGroup?
        var archived: ArchiveFilterMode?
        var sort: ViewSort?
        var viewAs: ViewPresentation?
        var notesLayout: NotesViewLayout?
        var todoLayout: TodoViewLayout?
        var calendarLayout: CalendarViewLayout?
        var kanbanConfig: KanbanBoardConfig?
        var showMatchingCount: Bool?
        var showUnreadIndicator: Bool?
        var limit: Int?

        init(
            title: String? = nil,
            icon: String? = nil,
            extendsPath: String? = nil,
            filter: FilterGroup? = nil,
            archived: ArchiveFilterMode? = nil,
            sort: ViewSort? = nil,
            viewAs: ViewPresentation? = nil,
            notesLayout: NotesViewLayout? = nil,
            todoLayout: TodoViewLayout? = nil,
            calendarLayout: CalendarViewLayout? = nil,
            kanbanConfig: KanbanBoardConfig? = nil,
            showMatchingCount: Bool? = nil,
            showUnreadIndicator: Bool? = nil,
            limit: Int? = nil
        ) {
            self.title = Self.trimmedNonEmpty(title)
            self.icon = Self.trimmedNonEmpty(icon)
            self.extendsPath = Self.trimmedNonEmpty(extendsPath)
            self.filter = filter
            self.archived = archived
            self.sort = sort
            self.viewAs = viewAs
            self.notesLayout = notesLayout
            self.todoLayout = todoLayout
            self.calendarLayout = calendarLayout
            self.kanbanConfig = kanbanConfig
            self.showMatchingCount = showMatchingCount
            self.showUnreadIndicator = showUnreadIndicator
            self.limit = limit
        }

        init(from view: WorkspaceView) {
            self.init(
                extendsPath: view.extendsPath,
                filter: view.filter,
                archived: view.archived == .exclude ? nil : view.archived,
                sort: view.sort,
                viewAs: view.viewAs,
                notesLayout: view.notesLayout,
                todoLayout: view.todoLayout,
                calendarLayout: view.calendarLayout,
                kanbanConfig: view.kanbanConfig,
                showMatchingCount: view.showMatchingCount,
                showUnreadIndicator: view.showUnreadIndicator
            )
        }

        private enum CodingKeys: String, CodingKey {
            case title, icon
            case extendsPath = "extends"
            case filter = "where"
            case archived
            case sort, viewAs, notesLayout, todoLayout, calendarLayout, kanbanConfig
            case showMatchingCount, showUnreadIndicator
            case limit
        }

        private static func trimmedNonEmpty(_ value: String?) -> String? {
            let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines)
            return (trimmed?.isEmpty == false) ? trimmed : nil
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            title = Self.trimmedNonEmpty(try c.decodeIfPresent(String.self, forKey: .title))
            icon = Self.trimmedNonEmpty(try c.decodeIfPresent(String.self, forKey: .icon))
            extendsPath = Self.trimmedNonEmpty(try c.decodeIfPresent(String.self, forKey: .extendsPath))
            if let node = try c.decodeIfPresent(FilterNode.self, forKey: .filter) {
                switch node {
                case .group(let group):
                    filter = group
                case .rule(let rule):
                    filter = FilterGroup(id: "where", children: [.rule(rule)])
                }
            } else {
                filter = nil
            }
            archived = try c.decodeIfPresent(ArchiveFilterMode.self, forKey: .archived)
            sort = try c.decodeIfPresent(ViewSort.self, forKey: .sort)
            viewAs = try c.decodeIfPresent(ViewPresentation.self, forKey: .viewAs)
            notesLayout = try c.decodeIfPresent(NotesViewLayout.self, forKey: .notesLayout)
            todoLayout = try c.decodeIfPresent(TodoViewLayout.self, forKey: .todoLayout)
            calendarLayout = try c.decodeIfPresent(CalendarViewLayout.self, forKey: .calendarLayout)
            kanbanConfig = try c.decodeIfPresent(KanbanBoardConfig.self, forKey: .kanbanConfig)
            showMatchingCount = try c.decodeIfPresent(Bool.self, forKey: .showMatchingCount)
            showUnreadIndicator = try c.decodeIfPresent(Bool.self, forKey: .showUnreadIndicator)
            limit = try c.decodeIfPresent(Int.self, forKey: .limit)
        }

        func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            if let title = Self.trimmedNonEmpty(title) {
                try c.encode(title, forKey: .title)
            }
            if let icon = Self.trimmedNonEmpty(icon) {
                try c.encode(icon, forKey: .icon)
            }
            if let extendsPath = Self.trimmedNonEmpty(extendsPath) {
                try c.encode(extendsPath, forKey: .extendsPath)
            }
            if let filter, !filter.children.isEmpty {
                try c.encode(filter, forKey: .filter)
            }
            try c.encodeIfPresent(archived, forKey: .archived)
            try c.encodeIfPresent(sort, forKey: .sort)
            try c.encodeIfPresent(viewAs, forKey: .viewAs)
            try c.encodeIfPresent(notesLayout, forKey: .notesLayout)
            try c.encodeIfPresent(todoLayout, forKey: .todoLayout)
            try c.encodeIfPresent(calendarLayout, forKey: .calendarLayout)
            try c.encodeIfPresent(kanbanConfig, forKey: .kanbanConfig)
            try c.encodeIfPresent(showMatchingCount, forKey: .showMatchingCount)
            try c.encodeIfPresent(showUnreadIndicator, forKey: .showUnreadIndicator)
            if let limit {
                try c.encode(Self.clampedLimit(limit), forKey: .limit)
            }
        }

        static func clampedLimit(_ raw: Int) -> Int {
            min(max(raw, minLimit), maxLimit)
        }

        var effectiveLimit: Int {
            Self.clampedLimit(limit ?? Self.defaultLimit)
        }

        var hasMeaningfulConfiguration: Bool {
            extendsPath != nil
                || viewAs != nil
                || (filter != nil && !(filter?.children.isEmpty ?? true))
                || todoLayout != nil
                || notesLayout != nil
                || calendarLayout != nil
                || kanbanConfig != nil
                || sort != nil
                || archived != nil
                || title != nil
        }
    }

    enum BaseLookupResult {
        case none
        case found(WorkspaceView)
        case unresolvedBase(missingPath: String)
        case chainedExtensionNotAllowed(basePath: String)
    }

    static func resolveBase(
        extendsPath: String?,
        hostPath: String? = nil,
        lookupView: (String) -> WorkspaceView?,
        resolveRelativePath: ((String, String) -> String?)? = nil
    ) -> BaseLookupResult {
        guard let rawExtends = extendsPath?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawExtends.isEmpty else {
            return .none
        }
        let normalizedExtends = WorkspacePath.normalize(rawExtends) ?? rawExtends
        let base: WorkspaceView?
        if let direct = lookupView(rawExtends) ?? (normalizedExtends != rawExtends ? lookupView(normalizedExtends) : nil) {
            base = direct
        } else if let hostPath,
                  let rel = resolveRelativePath?(rawExtends, hostPath),
                  let relativeBase = lookupView(rel) {
            base = relativeBase
        } else {
            base = nil
        }
        guard let base else {
            return .unresolvedBase(missingPath: normalizedExtends)
        }
        if let chained = base.extendsPath?.trimmingCharacters(in: .whitespacesAndNewlines), !chained.isEmpty {
            return .chainedExtensionNotAllowed(basePath: base.id)
        }
        return .found(base)
    }

    static func merge(
        base: WorkspaceView,
        override payload: BlockPayload,
        id: String,
        fallbackTitle: String? = nil,
        fallbackIcon: String? = nil,
        inheritBaseIcon: Bool = true,
        showUnreadIndicator: Bool? = nil
    ) -> WorkspaceView {
        WorkspaceView(
            id: id,
            title: (payload.title?.isEmpty == false ? payload.title! : (fallbackTitle ?? base.title)),
            icon: payload.icon ?? fallbackIcon ?? (inheritBaseIcon ? base.icon : nil),
            extendsPath: base.id,
            filter: conjoin(base.filter, payload.filter ?? FilterGroup(id: "where")),
            archived: payload.archived ?? base.archived,
            sort: payload.sort ?? base.sort,
            viewAs: payload.viewAs ?? base.viewAs,
            notesLayout: payload.notesLayout ?? base.notesLayout,
            todoLayout: payload.todoLayout ?? base.todoLayout,
            calendarLayout: payload.calendarLayout ?? base.calendarLayout,
            kanbanConfig: payload.kanbanConfig ?? base.kanbanConfig,
            showMatchingCount: payload.showMatchingCount ?? base.showMatchingCount,
            showUnreadIndicator: showUnreadIndicator ?? payload.showUnreadIndicator ?? base.showUnreadIndicator
        )
    }

    static func extractViewBlockJSON(from body: String) -> String? {
        let lines = body.components(separatedBy: "\n")
        var inside = false
        var collected: [String] = []
        for rawLine in lines {
            let line = rawLine.hasSuffix("\r") ? String(rawLine.dropLast()) : rawLine
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if !inside {
                if trimmed == "```\(fenceLanguage)" || trimmed == "``` \(fenceLanguage)" {
                    inside = true
                }
            } else {
                if trimmed == "```" {
                    return collected.joined(separator: "\n")
                }
                collected.append(line)
            }
        }
        return nil
    }

    static func parse(path: String, markdown: String) -> WorkspaceView? {
        let doc = NoteDocument(markdown)
        guard doc.isView else { return nil }
        let noteSummary = NoteSummary(text: doc.body, pending: false, blocked: false, showsApproval: false)
        let fallbackTitle = WorkspacePath.displayName(for: path)
        let title = noteSummary.isUntitled ? fallbackTitle : noteSummary.title
        let icon = doc.rawIconProperty

        guard let json = extractViewBlockJSON(from: doc.body),
              let data = json.data(using: .utf8),
              let payload = try? JSONDecoder().decode(BlockPayload.self, from: data) else {
            return WorkspaceView(id: path, title: title, icon: icon, filter: FilterGroup(id: "where"))
        }

        let trimmedExtends = payload.extendsPath?.trimmingCharacters(in: .whitespacesAndNewlines)
        return WorkspaceView(
            id: path,
            title: title,
            icon: icon,
            extendsPath: (trimmedExtends?.isEmpty == false) ? trimmedExtends : nil,
            filter: payload.filter ?? FilterGroup(id: "where"),
            archived: payload.archived ?? .exclude,
            sort: payload.sort ?? .defaultRecent,
            viewAs: payload.viewAs ?? .notes,
            notesLayout: payload.notesLayout ?? .list,
            todoLayout: payload.todoLayout ?? .nested,
            calendarLayout: payload.calendarLayout ?? .month,
            kanbanConfig: payload.kanbanConfig,
            showMatchingCount: payload.showMatchingCount ?? true,
            showUnreadIndicator: payload.showUnreadIndicator ?? false
        )
    }

    static func serialize(_ view: WorkspaceView, existingMarkdown: String? = nil) -> String {
        let payload = BlockPayload(from: view)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let jsonString: String
        if let data = try? encoder.encode(payload), let str = String(data: data, encoding: .utf8) {
            jsonString = str
        } else {
            jsonString = "{}"
        }

        let cleanTitle = view.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let heading = cleanTitle.isEmpty ? WorkspacePath.displayName(for: view.id) : cleanTitle
        let body = "# \(heading)\n\n```\(fenceLanguage)\n\(jsonString)\n```\n"

        if let existingMarkdown {
            var working = existingMarkdown
            var doc = NoteDocument(working)
            if !doc.isView {
                working = (try? doc.settingProperty(key: "type", value: "view")) ?? working
                doc = NoteDocument(working)
            }
            let desiredIcon = view.icon?.trimmingCharacters(in: .whitespacesAndNewlines)
            if let desiredIcon, !desiredIcon.isEmpty {
                working = (try? doc.settingRawIconProperty(desiredIcon)) ?? working
                doc = NoteDocument(working)
            } else if doc.rawIconProperty != nil {
                working = (try? doc.settingRawIconProperty(nil)) ?? working
                doc = NoteDocument(working)
            }
            return doc.replacingBody(with: body)
        }

        var frontmatterLines = ["---", "type: view"]
        if let icon = view.icon?.trimmingCharacters(in: .whitespacesAndNewlines), !icon.isEmpty {
            frontmatterLines.append("icon: \(icon)")
        }
        frontmatterLines.append("---")
        return frontmatterLines.joined(separator: "\n") + "\n\n" + body
    }

    static func conjoin(_ base: FilterGroup, _ overlay: FilterGroup) -> FilterGroup {
        let baseEmpty = base.children.isEmpty
        let overlayEmpty = overlay.children.isEmpty
        if baseEmpty && overlayEmpty { return FilterGroup(id: "resolved-where", match: .all, children: []) }
        if baseEmpty { return overlay }
        if overlayEmpty { return base }

        var children: [FilterNode] = []
        if base.match == .all {
            children.append(contentsOf: base.children)
        } else {
            children.append(.group(base))
        }
        if overlay.match == .all {
            children.append(contentsOf: overlay.children)
        } else {
            children.append(.group(overlay))
        }
        return FilterGroup(id: "resolved-where", match: .all, children: children)
    }

    /// Resolves a file-backed view note, applying 1-level `extends` if present.
    static func resolve(
        _ view: WorkspaceView,
        lookupView: (String) -> WorkspaceView?
    ) -> ViewResolution {
        switch resolveBase(extendsPath: view.extendsPath, lookupView: lookupView) {
        case .none:
            return .resolved(view: view, basePath: nil)
        case .unresolvedBase(let missingPath):
            return .unresolvedBase(missingPath: missingPath)
        case .chainedExtensionNotAllowed(let basePath):
            return .chainedExtensionNotAllowed(basePath: basePath)
        case .found(let base):
            let merged = merge(
                base: base,
                override: BlockPayload(from: view),
                id: view.id,
                fallbackTitle: view.title,
                fallbackIcon: view.icon,
                inheritBaseIcon: false
            )
            return .resolved(view: merged, basePath: base.id)
        }
    }
}

/// Static satisfiability validator for Kanban column rules against a resolved view's `where` filter.
/// Prevents unreachable columns (where no note could simultaneously satisfy the view filter and the column rules)
/// and selects a satisfiable conjunctive branch for card creation defaults.
enum KanbanColumnValidator {
    private static let maxDNFBranches = 64

    private enum ColumnConstraint: Equatable {
        case empty(displayKey: String)
        case value(displayKey: String, value: String)
        case currentUser(displayKey: String)

        var displayKey: String {
            switch self {
            case .empty(let key), .value(let key, _), .currentUser(let key):
                return key
            }
        }
    }

    static func validate(
        columns: [KanbanColumn],
        against viewFilter: FilterGroup
    ) -> [String: String] {
        var issues: [String: String] = [:]
        for column in columns {
            if let issue = validate(column: column, against: viewFilter) {
                issues[column.id] = issue
            }
        }
        return issues
    }

    static func validate(
        column: KanbanColumn,
        against viewFilter: FilterGroup
    ) -> String? {
        if let internalConflict = extractColumnConstraints(for: column).conflict {
            return internalConflict
        }
        guard let branches = expandDNF(viewFilter, limit: maxDNFBranches) else {
            return nil
        }
        guard !branches.isEmpty else { return nil }
        let constraints = extractColumnConstraints(for: column).constraints

        var reasons: [String] = []
        for branch in branches {
            if let reason = branchConflictReason(branch: branch, constraints: constraints) {
                if !reasons.contains(reason) {
                    reasons.append(reason)
                }
            } else {
                return nil
            }
        }
        if reasons.isEmpty {
            return "This column's rules can never match notes in this view."
        }
        if reasons.count == 1 {
            return "Unreachable column: \(reasons[0])."
        }
        return "Unreachable column: \(reasons.joined(separator: "; "))."
    }

    static func bestSatisfiableBranch(
        for column: KanbanColumn?,
        in viewFilter: FilterGroup
    ) -> [FilterRule]? {
        guard let branches = expandDNF(viewFilter, limit: maxDNFBranches), !branches.isEmpty else {
            return nil
        }
        let constraints: [String: ColumnConstraint]
        if let column {
            let extracted = extractColumnConstraints(for: column)
            if extracted.conflict != nil { return nil }
            constraints = extracted.constraints
        } else {
            constraints = [:]
        }

        let satisfiable = branches.filter { branch in
            branchConflictReason(branch: branch, constraints: constraints) == nil
        }
        guard !satisfiable.isEmpty else { return nil }

        // Prefer branches that introduce the fewest path constraints (so e.g. `status = planning`
        // uses the `status exists` branch rather than forcing `/inbox`), then fewest total rules.
        return satisfiable.min { lhs, rhs in
            let lhsPathCount = lhs.filter { $0.field == .path && ($0.op == .startsWith || $0.op == .equals || $0.op == .inList) }.count
            let rhsPathCount = rhs.filter { $0.field == .path && ($0.op == .startsWith || $0.op == .equals || $0.op == .inList) }.count
            if lhsPathCount != rhsPathCount {
                return lhsPathCount < rhsPathCount
            }
            return lhs.count < rhs.count
        }
    }

    private static func extractColumnConstraints(
        for column: KanbanColumn
    ) -> (constraints: [String: ColumnConstraint], conflict: String?) {
        guard !column.isFallback, column.filter.match == .all else { return ([:], nil) }
        var map: [String: ColumnConstraint] = [:]
        for node in column.filter.children {
            guard case .rule(let rule) = node else { continue }
            let displayKey: String
            let next: ColumnConstraint
            switch rule.field {
            case .property(let rawKey):
                displayKey = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !displayKey.isEmpty else { continue }
                if rule.op == .isEmpty {
                    next = .empty(displayKey: displayKey)
                } else if (rule.op == .equals || rule.op == .inList),
                          rule.value.listValue.count == 1,
                          let raw = rule.value.listValue.first?.trimmingCharacters(in: .whitespacesAndNewlines),
                          !raw.isEmpty {
                    if raw.lowercased() == ViewAssigneeToken.currentUser {
                        next = .currentUser(displayKey: displayKey)
                    } else {
                        next = .value(displayKey: displayKey, value: raw)
                    }
                } else {
                    continue
                }
            case .assigned:
                displayKey = "assigned_to"
                if rule.op == .isEmpty {
                    next = .empty(displayKey: displayKey)
                } else if (rule.op == .equals || rule.op == .inList),
                          rule.value.listValue.count == 1,
                          let raw = rule.value.listValue.first?.trimmingCharacters(in: .whitespacesAndNewlines),
                          !raw.isEmpty {
                    let lower = raw.lowercased()
                    if lower == ViewAssigneeToken.unassigned {
                        next = .empty(displayKey: displayKey)
                    } else if lower == ViewAssigneeToken.currentUser || lower == "me" {
                        next = .currentUser(displayKey: displayKey)
                    } else {
                        next = .value(displayKey: displayKey, value: raw)
                    }
                } else {
                    continue
                }
            default:
                continue
            }

            let key = displayKey.lowercased()
            if let existing = map[key] {
                switch (existing, next) {
                case (.empty, .empty), (.currentUser, .currentUser):
                    break
                case (.value(_, let a), .value(_, let b)) where a.caseInsensitiveCompare(b) == .orderedSame:
                    break
                default:
                    return ([:], "Column has conflicting filters for '\(displayKey)'.")
                }
            } else {
                map[key] = next
            }
        }
        return (map, nil)
    }

    private static func expandDNF(_ group: FilterGroup, limit: Int) -> [[FilterRule]]? {
        guard !group.children.isEmpty else { return [[]] }
        switch group.match {
        case .any:
            var result: [[FilterRule]] = []
            for child in group.children {
                guard let childBranches = expandChild(child, limit: limit) else { return nil }
                result.append(contentsOf: childBranches)
                if result.count > limit { return nil }
            }
            return result
        case .all:
            var acc: [[FilterRule]] = [[]]
            for child in group.children {
                guard let childBranches = expandChild(child, limit: limit) else { return nil }
                var next: [[FilterRule]] = []
                next.reserveCapacity(min(limit, acc.count * childBranches.count))
                for lhs in acc {
                    for rhs in childBranches {
                        next.append(lhs + rhs)
                        if next.count > limit { return nil }
                    }
                }
                acc = next
            }
            return acc
        }
    }

    private static func expandChild(_ node: FilterNode, limit: Int) -> [[FilterRule]]? {
        switch node {
        case .rule(let rule):
            return [[rule]]
        case .group(let group):
            return expandDNF(group, limit: limit)
        }
    }

    private static func branchConflictReason(
        branch: [FilterRule],
        constraints: [String: ColumnConstraint]
    ) -> String? {
        if let pathReason = pathConflictReason(in: branch) {
            return pathReason
        }
        for rule in branch {
            switch rule.field {
            case .property(let rawKey):
                let key = rawKey.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                guard let constraint = constraints[key] else { continue }
                if let reason = propertyConflictReason(rule: rule, constraint: constraint) {
                    return reason
                }
            case .assigned:
                let assigneeConstraint = constraints.first { NoteDocument.isAssigneePropertyKey($0.key) }?.value
                guard let constraint = assigneeConstraint else { continue }
                if let reason = assignedConflictReason(rule: rule, constraint: constraint) {
                    return reason
                }
            default:
                continue
            }
        }
        return nil
    }

    private static func normalizePath(_ raw: String) -> String {
        raw.trimmingCharacters(in: CharacterSet(charactersIn: "/ ")).lowercased()
    }

    private static func isPath(_ path: String, under prefix: String) -> Bool {
        if prefix.isEmpty { return true }
        return path == prefix || path.hasPrefix(prefix + "/")
    }

    private static func pathConflictReason(in branch: [FilterRule]) -> String? {
        var requiredPrefixes: [String] = []
        var requiredExact: String?
        var excludedPrefixes: [String] = []
        var excludedExact: Set<String> = []
        var requiredInLists: [[String]] = []

        for rule in branch where rule.field == .path {
            switch rule.op {
            case .startsWith:
                let p = normalizePath(rule.value.stringValue)
                if !p.isEmpty { requiredPrefixes.append(p) }
            case .equals:
                let p = normalizePath(rule.value.stringValue)
                if !p.isEmpty {
                    if let existing = requiredExact, existing != p {
                        return "path cannot equal both '/\(existing)' and '/\(p)'"
                    }
                    requiredExact = p
                }
            case .notEquals:
                let p = normalizePath(rule.value.stringValue)
                if !p.isEmpty { excludedExact.insert(p) }
            case .inList:
                let list = rule.value.listValue.map(normalizePath).filter { !$0.isEmpty }
                if !list.isEmpty { requiredInLists.append(list) }
            case .notInList:
                let list = rule.value.listValue.map(normalizePath).filter { !$0.isEmpty }
                excludedPrefixes.append(contentsOf: list)
            default:
                break
            }
        }

        // Pairwise check required prefixes: two `path under` constraints are compatible iff one is under the other.
        for i in 0..<requiredPrefixes.count {
            for j in (i + 1)..<requiredPrefixes.count {
                let a = requiredPrefixes[i]
                let b = requiredPrefixes[j]
                if !isPath(a, under: b) && !isPath(b, under: a) {
                    return "path cannot be under both '/\(a)' and '/\(b)'"
                }
            }
        }

        let deepestRequired = requiredPrefixes.max(by: { $0.count < $1.count }) ?? ""

        if let exact = requiredExact {
            if !isPath(exact, under: deepestRequired) {
                return "path '/\(exact)' is not under '/\(deepestRequired)'"
            }
            if excludedExact.contains(exact) {
                return "path '/\(exact)' is excluded"
            }
            if let ex = excludedPrefixes.first(where: { isPath(exact, under: $0) }) {
                return "path '/\(exact)' is excluded by '/\(ex)'"
            }
        } else if !deepestRequired.isEmpty {
            if let ex = excludedPrefixes.first(where: { isPath(deepestRequired, under: $0) }) {
                return "path '/\(deepestRequired)' is excluded by '/\(ex)'"
            }
        }

        for list in requiredInLists {
            let anyCompatible = list.contains { candidate in
                let prefixOK = deepestRequired.isEmpty || isPath(candidate, under: deepestRequired) || isPath(deepestRequired, under: candidate)
                let exactOK = requiredExact.map { isPath($0, under: candidate) } ?? true
                let notExcluded = !excludedPrefixes.contains(where: { isPath(candidate, under: $0) })
                return prefixOK && exactOK && notExcluded
            }
            if !anyCompatible {
                return "required path filter conflicts with excluded or narrowed paths"
            }
        }
        return nil
    }

    private static func propertyConflictReason(
        rule: FilterRule,
        constraint: ColumnConstraint
    ) -> String? {
        let key = constraint.displayKey
        switch constraint {
        case .empty:
            switch rule.op {
            case .exists:
                return "'\(key)' must be empty, but the view requires '\(key)' to be set"
            case .equals:
                let val = rule.value.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
                if !val.isEmpty {
                    return "'\(key)' must be empty, but the view requires '\(key)' = '\(val)'"
                }
            case .contains, .startsWith:
                let val = rule.value.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
                if !val.isEmpty {
                    return "'\(key)' must be empty, but the view requires '\(key)' to match '\(val)'"
                }
            case .inList:
                let list = rule.value.listValue.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
                if !list.isEmpty {
                    return "'\(key)' must be empty, but the view requires '\(key)' to be set"
                }
            default:
                break
            }
        case .value(_, let colVal):
            let lowerCol = colVal.lowercased()
            switch rule.op {
            case .isEmpty:
                return "'\(key)' = '\(colVal)' conflicts with the view requiring '\(key)' to be empty"
            case .equals:
                let val = rule.value.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
                if !val.isEmpty && val.lowercased() != lowerCol {
                    return "'\(key)' = '\(colVal)' conflicts with the view requiring '\(key)' = '\(val)'"
                }
            case .notEquals:
                let val = rule.value.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
                if !val.isEmpty && val.lowercased() == lowerCol {
                    return "'\(key)' = '\(colVal)' is excluded by the view"
                }
            case .inList:
                let list = rule.value.listValue.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
                if !list.isEmpty && !list.contains(where: { $0.lowercased() == lowerCol }) {
                    return "'\(key)' = '\(colVal)' is not allowed by the view filter"
                }
            case .notInList:
                let list = rule.value.listValue.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
                if list.contains(where: { $0.lowercased() == lowerCol }) {
                    return "'\(key)' = '\(colVal)' is excluded by the view filter"
                }
            case .contains:
                let val = rule.value.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
                if !val.isEmpty && !lowerCol.contains(val.lowercased()) {
                    return "'\(key)' = '\(colVal)' does not contain '\(val)'"
                }
            case .startsWith:
                let val = rule.value.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
                if !val.isEmpty && !lowerCol.hasPrefix(val.lowercased()) {
                    return "'\(key)' = '\(colVal)' does not start with '\(val)'"
                }
            default:
                break
            }
        case .currentUser:
            if rule.op == .isEmpty {
                return "'\(key)' requires current user, but the view requires '\(key)' to be empty"
            }
        }
        return nil
    }

    private static func assignedConflictReason(
        rule: FilterRule,
        constraint: ColumnConstraint
    ) -> String? {
        let key = constraint.displayKey
        switch constraint {
        case .empty:
            switch rule.op {
            case .exists:
                return "'\(key)' must be empty, but the view requires an assignee"
            case .equals:
                let val = rule.value.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                if !val.isEmpty && val != ViewAssigneeToken.unassigned {
                    return "'\(key)' must be empty, but the view requires an assignee"
                }
            case .inList:
                let list = rule.value.listValue.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }.filter { !$0.isEmpty }
                if !list.isEmpty && !list.contains(ViewAssigneeToken.unassigned) {
                    return "'\(key)' must be empty, but the view requires an assignee"
                }
            default:
                break
            }
        case .value(_, let colVal):
            switch rule.op {
            case .isEmpty:
                return "'\(key)' = '\(colVal)' conflicts with the view requiring unassigned items"
            case .equals:
                let val = rule.value.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                if val == ViewAssigneeToken.unassigned {
                    return "'\(key)' = '\(colVal)' conflicts with the view requiring unassigned items"
                }
            case .inList:
                let list = rule.value.listValue.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }.filter { !$0.isEmpty }
                if list == [ViewAssigneeToken.unassigned] {
                    return "'\(key)' = '\(colVal)' conflicts with the view requiring unassigned items"
                }
            default:
                break
            }
        case .currentUser:
            switch rule.op {
            case .isEmpty:
                return "'\(key)' requires current user, but the view requires unassigned items"
            case .inList:
                let list = rule.value.listValue.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }.filter { !$0.isEmpty }
                if list == [ViewAssigneeToken.unassigned] {
                    return "'\(key)' requires current user, but the view requires unassigned items"
                }
            default:
                break
            }
        }
        return nil
    }
}

/// Computes deterministic initial folder path & frontmatter properties when creating a new card/note inside a view.
struct ViewCreationDefaults: Equatable {
    var folderPath: String
    var properties: [(key: String, value: String)]
    var tags: [String]
    var assignedTo: String?
    var type: String?

    static func == (lhs: ViewCreationDefaults, rhs: ViewCreationDefaults) -> Bool {
        lhs.folderPath == rhs.folderPath
            && lhs.properties.count == rhs.properties.count
            && zip(lhs.properties, rhs.properties).allSatisfy { $0.key == $1.key && $0.value == $1.value }
            && lhs.tags == rhs.tags
            && lhs.assignedTo == rhs.assignedTo
            && lhs.type == rhs.type
    }

    static func compute(
        from view: WorkspaceView,
        column: KanbanColumn? = nil,
        currentMemberReference: String? = nil,
        defaultFolder: String = ""
    ) -> ViewCreationDefaults {
        var folderPath = defaultFolder
        var propertyMap: [String: (key: String, value: String)] = [:]
        var tags: [String] = []
        var assignedTo: String?
        var typeValue: String?

        func applyRule(_ rule: FilterRule) {
            switch rule.field {
            case .path:
                if rule.op == .startsWith || rule.op == .equals {
                    let raw = rule.value.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !raw.isEmpty {
                        let candidate = normalizedFolder(raw)
                        if folderPath.isEmpty || candidate.count > folderPath.count {
                            folderPath = candidate
                        }
                    }
                } else if rule.op == .inList {
                    let list = rule.value.listValue.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
                    if list.count == 1 {
                        let candidate = normalizedFolder(list[0])
                        if folderPath.isEmpty || candidate.count > folderPath.count {
                            folderPath = candidate
                        }
                    }
                }
            case .property(let key):
                if rule.op == .equals || rule.op == .inList {
                    let values = rule.value.listValue.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
                    if values.count == 1 {
                        let val = values[0]
                        let trimmedKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !trimmedKey.isEmpty, !val.isEmpty, !NoteDocument.isNonWritableReservedPropertyKey(trimmedKey) {
                            propertyMap[trimmedKey.lowercased()] = (trimmedKey, val)
                        }
                    }
                }
            case .type:
                if rule.op == .equals {
                    let val = rule.value.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                    if !val.isEmpty, val != "note", val != "todo", val != "calendar" {
                        typeValue = val
                    }
                }
            case .assigned:
                if rule.op == .inList || rule.op == .equals {
                    let tokens = rule.value.listValue.filter { $0.lowercased() != ViewAssigneeToken.unassigned }
                    if tokens.count == 1 {
                        let token = tokens[0]
                        if token.lowercased() == ViewAssigneeToken.currentUser {
                            assignedTo = currentMemberReference
                        } else {
                            assignedTo = token
                        }
                    }
                }
            case .tags:
                if rule.op == .inList || rule.op == .equals {
                    for rawTag in rule.value.listValue {
                        let cleaned = rawTag.trimmingCharacters(in: CharacterSet(charactersIn: "# "))
                        if !cleaned.isEmpty, !tags.contains(cleaned) {
                            tags.append(cleaned)
                        }
                    }
                }
            default:
                break
            }
        }

        if let branch = KanbanColumnValidator.bestSatisfiableBranch(for: column, in: view.filter) {
            for rule in branch {
                applyRule(rule)
            }
        } else {
            func visit(_ group: FilterGroup) {
                guard group.match == .all else { return }
                for child in group.children {
                    switch child {
                    case .group(let nested):
                        visit(nested)
                    case .rule(let rule):
                        applyRule(rule)
                    }
                }
            }
            visit(view.filter)
        }

        if let column {
            for action in column.extractWriteActions() {
                switch action {
                case .moveToDirectory(let dir):
                    folderPath = normalizedFolder(dir)
                case .clearAssignee:
                    assignedTo = nil
                case .setAssignee(let token):
                    if token.lowercased() == ViewAssigneeToken.currentUser || token.lowercased() == "me" {
                        assignedTo = currentMemberReference
                    } else {
                        assignedTo = token
                    }
                case .removeProperty(let key):
                    propertyMap.removeValue(forKey: key.lowercased())
                case .setPropertyToCurrentUser(let key):
                    if let ref = currentMemberReference, !ref.isEmpty {
                        propertyMap[key.lowercased()] = (key, ref)
                    }
                case .setProperty(let key, let value):
                    propertyMap[key.lowercased()] = (key, value)
                case .addTags(let newTags):
                    for tag in newTags where !tags.contains(tag) {
                        tags.append(tag)
                    }
                }
            }
        }

        let orderedProperties = propertyMap.values.sorted { $0.key.lowercased() < $1.key.lowercased() }
        return ViewCreationDefaults(
            folderPath: folderPath,
            properties: orderedProperties,
            tags: tags,
            assignedTo: assignedTo,
            type: typeValue
        )
    }

    private static func normalizedFolder(_ raw: String) -> String {
        var cleaned = raw.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        if cleaned.lowercased().hasSuffix(".md") {
            let parent = WorkspacePath.parentDirectory(of: "/\(cleaned)")
            cleaned = parent.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        }
        return cleaned
    }
}

struct ViewSidebarSummary: Equatable, Hashable, Identifiable {
    let view: WorkspaceView
    let matchingCount: Int
    let hasUnread: Bool

    var id: String { view.id }
}

/// Formats filter rules and groups into natural English phrases for pills and live previews.
enum ViewRuleFormatter {
    static func englishPhrase(for rule: FilterRule, roster: HouseholdRoster?) -> String {
        let isNegated = (rule.op == .notEquals || rule.op == .notInList)

        switch rule.field {
        case .tags:
            if rule.op == .isEmpty { return "Untagged" }
            if rule.op == .exists { return "Any tag" }
            let tags = rule.value.listValue.map { "#\($0.trimmingCharacters(in: CharacterSet(charactersIn: "# ")))" }
            guard !tags.isEmpty else { return isNegated ? "Not tagged" : "Any tag" }
            let joined = joinWithOr(tags)
            return isNegated ? "Not tagged \(joined)" : "Tagged \(joined)"

        case .assigned:
            if rule.op == .isEmpty { return "Unassigned" }
            if rule.op == .exists { return "Assigned" }
            let tokens = rule.value.listValue
            let hasUnassigned = tokens.contains { $0.lowercased() == ViewAssigneeToken.unassigned }
            let people = tokens
                .filter { $0.lowercased() != ViewAssigneeToken.unassigned }
                .map { displayAssigneeName($0, roster: roster) }
            if isNegated {
                if hasUnassigned && people.isEmpty {
                    return "Assigned to someone"
                }
                if !hasUnassigned && !people.isEmpty {
                    return "Not assigned to \(joinWithOr(people))"
                }
                if hasUnassigned && !people.isEmpty {
                    return "Assigned to someone other than \(joinWithOr(people))"
                }
                return "Anyone"
            }
            if hasUnassigned && people.isEmpty {
                return "Unassigned"
            }
            if !hasUnassigned && !people.isEmpty {
                return "Assigned to \(joinWithOr(people))"
            }
            if hasUnassigned && !people.isEmpty {
                return "Unassigned or assigned to \(joinWithOr(people))"
            }
            return "Anyone"

        case .mentions:
            if rule.op == .isEmpty { return "No mentions" }
            if rule.op == .exists { return "Any mention" }
            let people = rule.value.listValue.map { displayAssigneeName($0, roster: roster) }
            guard !people.isEmpty else { return isNegated ? "No mentions" : "Any mention" }
            let joined = joinWithOr(people)
            return isNegated ? "Doesn't mention \(joined)" : "Mentions \(joined)"

        case .type:
            let labels = rule.value.listValue.map { displayTypeName($0) }
            guard !labels.isEmpty else { return "All types" }
            let joined = joinWithOr(labels)
            return isNegated ? "Not \(joined)" : joined.prefix(1).uppercased() + joined.dropFirst()

        case .status:
            let statuses = rule.value.listValue.map { displayStatusName($0) }
            if isNegated && rule.value.listValue.map({ $0.lowercased() }) == ["done"] {
                return "Open"
            }
            guard !statuses.isEmpty else { return "Any status" }
            let joined = joinWithOr(statuses)
            return isNegated ? "Not \(joined)" : joined.prefix(1).uppercased() + joined.dropFirst()

        case .path:
            let paths = rule.value.listValue
            guard !paths.isEmpty else { return "Anywhere" }
            let joined = joinWithOr(paths)
            return isNegated ? "Not in \(joined)" : "In \(joined)"

        case .text:
            let query = rule.value.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !query.isEmpty else { return isNegated ? "Doesn't contain text" : "Contains text" }
            return isNegated ? "Doesn't contain \"\(query)\"" : "Contains \"\(query)\""

        case .presence:
            return rule.op == .isEmpty ? "No active presence" : "Has active presence"

        case .due, .date, .dateRange, .createdAt, .updatedAt, .lastPresence:
            let fieldName: String = switch rule.field {
            case .due: "Due"
            case .date: "Date"
            case .dateRange: "Date"
            case .createdAt: "Created"
            case .updatedAt: "Updated"
            case .lastPresence: "Last presence"
            default: rule.field.label
            }
            if rule.op == .exists { return "Has \(fieldName.lowercased()) date" }
            if rule.op == .isEmpty { return "No \(fieldName.lowercased()) date" }
            if case .date(let d) = rule.value {
                switch d {
                case .preset(let preset):
                    return datePresetPhrase(field: rule.field, fieldName: fieldName, preset: preset, isNegated: isNegated)
                case .window(let window):
                    return dateWindowPhrase(fieldName: fieldName, window: window, isNegated: isNegated)
                case .relativeDays, .relative:
                    let when = d.displayLabel.lowercased()
                    return "\(fieldName) \(humanDateOperator(rule.op)) \(when)"
                case .absolute(let iso):
                    return "\(fieldName) \(humanDateOperator(rule.op)) \(iso)"
                }
            }
            return "\(fieldName) \(humanDateOperator(rule.op)) \(rule.value.stringValue)"

        case .property(let key):
            if rule.op == .exists { return "\(key) is set" }
            if rule.op == .isEmpty { return "\(key) is empty" }
            if case .date(let d) = rule.value {
                switch d {
                case .preset(let preset):
                    return datePresetPhrase(field: rule.field, fieldName: key, preset: preset, isNegated: isNegated)
                case .window(let window):
                    return dateWindowPhrase(fieldName: key, window: window, isNegated: isNegated)
                case .relativeDays, .relative:
                    return "\(key) \(humanDateOperator(rule.op)) \(d.displayLabel.lowercased())"
                case .absolute(let iso):
                    return "\(key) \(humanDateOperator(rule.op)) \(iso)"
                }
            }
            let values = rule.value.listValue
                .map { raw -> String in
                    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                    if trimmed.lowercased() == ViewAssigneeToken.currentUser {
                        return "current user"
                    }
                    return trimmed
                }
                .filter { !$0.isEmpty }
            if !values.isEmpty {
                let joined = joinWithOr(values)
                if isNegated { return "\(key) is not \(joined)" }
                if rule.op == .equals || rule.op == .inList { return "\(key) is \(joined)" }
            }
            return "\(key) \(rule.op.label) \(rule.value.stringValue)"
        }
    }

    static func englishSummary(for group: FilterGroup, query: String = "", roster: HouseholdRoster?) -> String {
        var parts: [String] = []
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            parts.append("\"\(trimmed)\"")
        }
        let connector = group.match == .all ? " and " : " or "
        let groupPhrases = group.children.compactMap { node -> String? in
            switch node {
            case .rule(let r):
                return englishPhrase(for: r, roster: roster)
            case .group(let sub):
                let inner = englishSummary(for: sub, roster: roster)
                return inner.isEmpty ? nil : "(\(inner))"
            }
        }
        if !groupPhrases.isEmpty {
            parts.append(groupPhrases.joined(separator: connector))
        }
        return parts.joined(separator: " and ")
    }

    private static func datePresetPhrase(
        field: FilterField,
        fieldName: String,
        preset: DateFilterPreset,
        isNegated: Bool
    ) -> String {
        switch preset {
        case .overdue:
            return isNegated ? "Not overdue" : "Overdue"
        case .today:
            return isNegated ? "Not \(fieldName.lowercased()) today" : "\(fieldName) today"
        case .next7Days, .past7Days:
            if let window = preset.dateWindow {
                return dateWindowPhrase(fieldName: fieldName, window: window, isNegated: isNegated)
            }
            return preset.label
        case .hasDate:
            let noun = (field == .due) ? "due date" : "date"
            return isNegated ? "No \(noun)" : "Has a \(noun)"
        }
    }

    private static func dateWindowPhrase(fieldName: String, window: RelativeDateWindow, isNegated: Bool) -> String {
        let prefix = isNegated ? "Not \(fieldName.lowercased())" : fieldName
        return "\(prefix) in the \(window.label.lowercased())"
    }

    private static func humanDateOperator(_ op: FilterOperator) -> String {
        switch op {
        case .lessThanOrEqual: return "on or before"
        case .lessThan: return "before"
        case .greaterThanOrEqual: return "on or after"
        case .greaterThan: return "after"
        case .equals: return "on"
        case .notEquals: return "not on"
        default: return op.label
        }
    }

    private static func joinWithOr(_ items: [String]) -> String {
        switch items.count {
        case 0: return ""
        case 1: return items[0]
        case 2: return "\(items[0]) or \(items[1])"
        default:
            let head = items.dropLast().joined(separator: ", ")
            return "\(head), or \(items.last!)"
        }
    }

    private static func displayAssigneeName(_ token: String, roster: HouseholdRoster?) -> String {
        let lower = token.lowercased()
        if lower == ViewAssigneeToken.currentUser || lower == "me" { return "current user" }
        if lower == ViewAssigneeToken.unassigned { return "unassigned" }
        if let uuid = UUID(uuidString: token),
           let member = roster?.members.first(where: { $0.id == uuid }) {
            return member.name
        }
        return token
    }

    private static func displayTypeName(_ token: String) -> String {
        switch token.lowercased() {
        case "todo", "todos": return "todos"
        case "note", "notes": return "notes"
        case "calendar", "event", "events": return "calendar"
        case "contact", "contacts": return "contacts"
        default: return token
        }
    }

    private static func displayStatusName(_ token: String) -> String {
        switch token.lowercased() {
        case "open": return "open"
        case "done", "completed": return "completed"
        default: return token.lowercased()
        }
    }
}

extension CodingUserInfoKey {
    static let requireCanonicalViewQuery = CodingUserInfoKey(rawValue: "requireCanonicalViewQuery")!
}

private extension Decoder {
    var requiresCanonicalViewQuery: Bool { userInfo[.requireCanonicalViewQuery] as? Bool == true }

    // Rule IDs drive the editor, not query evaluation. Positions keep those IDs
    // stable when a synced view is decoded again without storing them in the query.
    var queryNodeID: String { codingPath.map(\.stringValue).joined(separator: "/") }
}

private struct ViewQueryKey: CodingKey {
    let stringValue: String
    var intValue: Int? { nil }
    init(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { nil }
}

private enum ViewQueryError: LocalizedError {
    case invalid(String)

    var errorDescription: String? {
        switch self {
        case .invalid(let message): return message
        }
    }
}
