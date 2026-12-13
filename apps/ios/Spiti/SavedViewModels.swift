import Foundation

enum SavedViewScope: String, Codable, CaseIterable, Hashable, Sendable {
    case household
    case personal

    var label: String {
        switch self {
        case .household: return "Household"
        case .personal: return "Personal"
        }
    }
}

enum SavedViewPresentation: String, Codable, CaseIterable, Identifiable, Hashable, Sendable {
    case notes
    case todos
    case calendar
    case contacts

    var id: String { rawValue }

    var label: String {
        switch self {
        case .notes: return "Notes"
        case .todos: return "Todos"
        case .calendar: return "Calendar"
        case .contacts: return "Contacts"
        }
    }

    var defaultIcon: String {
        switch self {
        case .notes: return "doc.text.magnifyingglass"
        case .todos: return "checklist"
        case .calendar: return "calendar"
        case .contacts: return "person.crop.circle"
        }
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
    case week
    case agenda

    var id: String { rawValue }

    var label: String {
        switch self {
        case .month: return "Month"
        case .week: return "Week"
        case .agenda: return "Agenda"
        }
    }
}

enum SavedViewSortField: String, Codable, CaseIterable, Identifiable, Hashable, Sendable {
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

enum SavedViewSortDirection: String, Codable, CaseIterable, Hashable, Sendable {
    case ascending
    case descending

    var label: String {
        switch self {
        case .ascending: return "Ascending"
        case .descending: return "Descending"
        }
    }
}

struct SavedViewSort: Codable, Equatable, Hashable, Sendable {
    var field: SavedViewSortField
    var direction: SavedViewSortDirection

    static let defaultRecent = SavedViewSort(field: .updatedAt, direction: .descending)
    static let defaultDueAscending = SavedViewSort(field: .due, direction: .ascending)
    static let defaultTitle = SavedViewSort(field: .title, direction: .ascending)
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

enum FilterField: Codable, Equatable, Hashable, Sendable {
    case type
    case status
    case assigned
    case path
    case tags
    case due
    case date
    case dateRange
    case createdAt
    case updatedAt
    case text
    case property(String)

    var label: String {
        switch self {
        case .type: return "Type"
        case .status: return "Status"
        case .assigned: return "Assigned"
        case .path: return "Path"
        case .tags: return "Tags"
        case .due: return "Due Date"
        case .date: return "Date"
        case .dateRange: return "Date Range"
        case .createdAt: return "Created"
        case .updatedAt: return "Updated"
        case .text: return "Text"
        case .property(let key): return key
        }
    }

    static var standardFields: [FilterField] {
        [.type, .status, .assigned, .path, .tags, .due, .date, .createdAt, .updatedAt, .text]
    }

    var isDateField: Bool {
        switch self {
        case .due, .date, .dateRange, .createdAt, .updatedAt:
            return true
        default:
            return false
        }
    }

    var defaultOperator: FilterOperator {
        switch self {
        case .type, .status: return .equals
        case .assigned, .tags: return .inList
        case .path: return .startsWith
        case .text: return .contains
        case .due, .date, .dateRange, .createdAt, .updatedAt: return .lessThanOrEqual
        case .property: return .equals
        }
    }

    var allowedOperators: [FilterOperator] {
        switch self {
        case .type, .status:
            return [.equals, .notEquals]
        case .assigned, .tags:
            return [.inList, .notInList, .isEmpty, .exists]
        case .path:
            return [.startsWith, .notEquals]
        case .text:
            return [.contains, .notEquals]
        case .due, .date, .dateRange, .createdAt, .updatedAt:
            return [.lessThanOrEqual, .lessThan, .greaterThanOrEqual, .greaterThan, .equals, .exists, .isEmpty]
        case .property:
            return [.equals, .notEquals, .contains, .exists, .isEmpty]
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

    private var rawKindString: String {
        switch self {
        case .type: return "type"
        case .status: return "status"
        case .assigned: return "assigned"
        case .path: return "path"
        case .tags: return "tags"
        case .due: return "due"
        case .date: return "date"
        case .dateRange: return "date_range"
        case .createdAt: return "created_at"
        case .updatedAt: return "updated_at"
        case .text: return "text"
        case .property(let key): return "property:\(key)"
        }
    }

    private static func fromRawString(_ raw: String) -> FilterField {
        switch raw.lowercased() {
        case "type": return .type
        case "status": return .status
        case "assigned": return .assigned
        case "path": return .path
        case "tags": return .tags
        case "due": return .due
        case "date": return .date
        case "date_range", "daterange", "date-range": return .dateRange
        case "created_at", "createdat": return .createdAt
        case "updated_at", "updatedat": return .updatedAt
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

enum FilterDateValue: Codable, Equatable, Hashable, Sendable {
    case absolute(String)
    case relativeDays(Int)
    case preset(DateFilterPreset)

    var displayLabel: String {
        switch self {
        case .absolute(let iso):
            return iso
        case .relativeDays(let days):
            if days == 0 { return "Today" }
            if days > 0 { return "Today + \(days)d" }
            return "Today - \(abs(days))d"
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

    var ruleCount: Int {
        children.reduce(0) { acc, node in
            switch node {
            case .rule: return acc + 1
            case .group(let sub): return acc + sub.ruleCount
            }
        }
    }
}

indirect enum FilterNode: Codable, Equatable, Hashable, Identifiable, Sendable {
    case rule(FilterRule)
    case group(FilterGroup)

    var id: String {
        switch self {
        case .rule(let r): return r.id
        case .group(let g): return g.id
        }
    }
}

enum SavedViewAssigneeToken {
    static let currentUser = "current_user"
    static let unassigned = "unassigned"
}

struct SavedView: Codable, Equatable, Hashable, Identifiable, Sendable {
    var id: String
    var title: String
    var icon: String?
    var scope: SavedViewScope
    var isPinned: Bool
    var filter: FilterGroup
    var sort: SavedViewSort
    var viewAs: SavedViewPresentation
    var notesLayout: NotesViewLayout
    var todoLayout: TodoViewLayout
    var calendarLayout: CalendarViewLayout
    var showMatchingCount: Bool
    var showUnreadIndicator: Bool
    var order: Int

    init(
        id: String = UUID().uuidString,
        title: String,
        icon: String? = nil,
        scope: SavedViewScope = .household,
        isPinned: Bool = true,
        filter: FilterGroup = FilterGroup(),
        sort: SavedViewSort = .defaultRecent,
        viewAs: SavedViewPresentation = .notes,
        notesLayout: NotesViewLayout = .list,
        todoLayout: TodoViewLayout = .nested,
        calendarLayout: CalendarViewLayout = .month,
        showMatchingCount: Bool = true,
        showUnreadIndicator: Bool = false,
        order: Int = 0
    ) {
        self.id = id
        self.title = title
        self.icon = icon
        self.scope = scope
        self.isPinned = isPinned
        self.filter = filter
        self.sort = sort
        self.viewAs = viewAs
        self.notesLayout = notesLayout
        self.todoLayout = todoLayout
        self.calendarLayout = calendarLayout
        self.showMatchingCount = showMatchingCount
        self.showUnreadIndicator = showUnreadIndicator
        self.order = order
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, icon, scope, isPinned, filter, sort, viewAs
        case notesLayout, todoLayout, calendarLayout
        case showMatchingCount, showUnreadIndicator, order
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
        icon = try c.decodeIfPresent(String.self, forKey: .icon)
        scope = try c.decodeIfPresent(SavedViewScope.self, forKey: .scope) ?? .household
        isPinned = try c.decodeIfPresent(Bool.self, forKey: .isPinned) ?? true
        filter = try c.decodeIfPresent(FilterGroup.self, forKey: .filter) ?? FilterGroup()
        sort = try c.decodeIfPresent(SavedViewSort.self, forKey: .sort) ?? .defaultRecent
        viewAs = try c.decodeIfPresent(SavedViewPresentation.self, forKey: .viewAs) ?? .notes
        notesLayout = try c.decodeIfPresent(NotesViewLayout.self, forKey: .notesLayout) ?? .list
        todoLayout = try c.decodeIfPresent(TodoViewLayout.self, forKey: .todoLayout) ?? .nested
        calendarLayout = try c.decodeIfPresent(CalendarViewLayout.self, forKey: .calendarLayout) ?? .month
        showMatchingCount = try c.decodeIfPresent(Bool.self, forKey: .showMatchingCount) ?? true
        showUnreadIndicator = try c.decodeIfPresent(Bool.self, forKey: .showUnreadIndicator) ?? false
        order = try c.decodeIfPresent(Int.self, forKey: .order) ?? 0
    }

    var effectiveIcon: String {
        if let icon, !icon.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return icon
        }
        return viewAs.defaultIcon
    }

    static let defaultTodosID = "default-todos"
    static let defaultCalendarID = "default-calendar"
    static let defaultContactsID = "default-contacts"

    static var defaultHouseholdViews: [SavedView] {
        [
            SavedView(
                id: defaultTodosID,
                title: "Todos",
                icon: "checklist",
                scope: .household,
                isPinned: true,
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
                showUnreadIndicator: false,
                order: 0
            ),
            SavedView(
                id: defaultCalendarID,
                title: "Calendar",
                icon: "calendar",
                scope: .household,
                isPinned: true,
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
                showUnreadIndicator: false,
                order: 1
            ),
            SavedView(
                id: defaultContactsID,
                title: "Contacts",
                icon: "person.crop.circle",
                scope: .household,
                isPinned: true,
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
                showUnreadIndicator: true,
                order: 2
            )
        ]
    }
}

struct SavedViewSidebarSummary: Equatable, Hashable, Identifiable {
    let view: SavedView
    let matchingCount: Int
    let hasUnread: Bool

    var id: String { view.id }
}

/// Formats filter rules and groups into natural English phrases for pills and live previews.
enum SavedViewRuleFormatter {
    static func englishPhrase(for rule: FilterRule, roster: HouseholdRoster?) -> String {
        let isNegated = (rule.op == .notEquals || rule.op == .notInList)

        switch rule.field {
        case .tags:
            if rule.op == .isEmpty { return "untagged" }
            if rule.op == .exists { return "has any tag" }
            let tags = rule.value.listValue.map { "#\($0.trimmingCharacters(in: CharacterSet(charactersIn: "# ")))" }
            guard !tags.isEmpty else { return isNegated ? "not tagged" : "tagged" }
            let joined = joinWithOr(tags)
            return isNegated ? "not tagged \(joined)" : "tagged \(joined)"

        case .assigned:
            if rule.op == .isEmpty { return "unassigned" }
            if rule.op == .exists { return "assigned to anyone" }
            let names = rule.value.listValue.map { displayAssigneeName($0, roster: roster) }
            guard !names.isEmpty else { return isNegated ? "not assigned" : "assigned" }
            let joined = joinWithOr(names)
            return isNegated ? "not assigned to \(joined)" : "assigned to \(joined)"

        case .type:
            let labels = rule.value.listValue.map { displayTypeName($0) }
            guard !labels.isEmpty else { return "any type" }
            let joined = joinWithOr(labels)
            return isNegated ? "not \(joined)" : "type is \(joined)"

        case .status:
            let statuses = rule.value.listValue.map { $0.lowercased() }
            if rule.op == .notEquals && statuses == ["done"] {
                return "status is open"
            }
            guard !statuses.isEmpty else { return "any status" }
            let joined = joinWithOr(statuses)
            return isNegated ? "status is not \(joined)" : "status is \(joined)"

        case .path:
            let paths = rule.value.listValue
            guard !paths.isEmpty else { return "anywhere" }
            let joined = joinWithOr(paths)
            return isNegated ? "not in \(joined)" : "in \(joined)"

        case .text:
            let query = rule.value.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !query.isEmpty else { return isNegated ? "does not contain text" : "contains text" }
            return isNegated ? "does not contain \"\(query)\"" : "contains \"\(query)\""

        case .due, .date, .dateRange, .createdAt, .updatedAt:
            let fieldName: String = switch rule.field {
            case .due: "due"
            case .date: "date"
            case .dateRange: "date range"
            case .createdAt: "created"
            case .updatedAt: "updated"
            default: rule.field.label.lowercased()
            }
            if rule.op == .exists { return "has \(fieldName)" }
            if rule.op == .isEmpty { return "no \(fieldName)" }
            if case .date(let d) = rule.value {
                switch d {
                case .preset(let preset):
                    return isNegated ? "\(fieldName) is not \(preset.label.lowercased())" : "\(fieldName) \(preset.label.lowercased())"
                case .relativeDays(let days):
                    let when = days == 0 ? "today" : (days > 0 ? "today + \(days)d" : "today - \(abs(days))d")
                    return "\(fieldName) \(rule.op.label) \(when)"
                case .absolute(let iso):
                    return "\(fieldName) \(rule.op.label) \(iso)"
                }
            }
            return "\(fieldName) \(rule.op.label) \(rule.value.stringValue)"

        case .property(let key):
            if rule.op == .exists { return "\(key) is set" }
            if rule.op == .isEmpty { return "\(key) is empty" }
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

    private static func joinWithOr(_ items: [String]) -> String {
        if items.count == 1 { return items[0] }
        return items.joined(separator: " or ")
    }

    private static func displayAssigneeName(_ token: String, roster: HouseholdRoster?) -> String {
        let lower = token.lowercased()
        if lower == SavedViewAssigneeToken.currentUser || lower == "me" { return "me" }
        if lower == SavedViewAssigneeToken.unassigned { return "unassigned" }
        if let uuid = UUID(uuidString: token),
           let member = roster?.members.first(where: { $0.id == uuid }) {
            return member.name
        }
        return token
    }

    private static func displayTypeName(_ token: String) -> String {
        switch token.lowercased() {
        case "todo", "todos": return "todo"
        case "note", "notes": return "note"
        case "calendar", "event", "events": return "calendar"
        case "contact", "contacts": return "contact"
        default: return token
        }
    }
}
