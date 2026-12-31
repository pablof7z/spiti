import Foundation
import NotesPeer

public enum FilterMatchMode: String, Codable, CaseIterable, Hashable, Sendable {
    case all
    case any

    public var label: String {
        switch self {
        case .all: return "All"
        case .any: return "Any"
        }
    }
}

public struct FilterFieldDateDefaults: Equatable, Hashable, Sendable {
    public let op: FilterOperator
    public let amount: Int
    public let unit: RelativeDateUnit
    public let direction: RelativeDateDirection

    public init(
        op: FilterOperator,
        amount: Int,
        unit: RelativeDateUnit,
        direction: RelativeDateDirection
    ) {
        self.op = op
        self.amount = amount
        self.unit = unit
        self.direction = direction
    }
}

public struct FilterFieldDescriptor: Equatable, Hashable, Sendable {
    public let wireName: String
    public let accessibilitySlug: String
    public let shortLabel: String
    public let builderTitle: String
    public let systemImage: String
    public let defaultOperator: FilterOperator
    public let allowedOperators: [FilterOperator]
    public var dateDefaults: FilterFieldDateDefaults? = nil

    public init(
        wireName: String,
        accessibilitySlug: String,
        shortLabel: String,
        builderTitle: String,
        systemImage: String,
        defaultOperator: FilterOperator,
        allowedOperators: [FilterOperator],
        dateDefaults: FilterFieldDateDefaults? = nil
    ) {
        self.wireName = wireName
        self.accessibilitySlug = accessibilitySlug
        self.shortLabel = shortLabel
        self.builderTitle = builderTitle
        self.systemImage = systemImage
        self.defaultOperator = defaultOperator
        self.allowedOperators = allowedOperators
        self.dateDefaults = dateDefaults
    }
}

public enum FilterField: Codable, Equatable, Hashable, Sendable {
    case type
    case status
    case mentions
    case path
    case tags
    case createdAt
    case updatedAt
    case presence
    case lastPresence
    case text
    case property(String)

    public static let standardFields: [FilterField] = [
        .type, .status, .mentions, .path, .tags, .createdAt, .updatedAt, .presence, .lastPresence, .text
    ]

    private static let standardDateOperators: [FilterOperator] = [
        .lessThanOrEqual, .lessThan, .greaterThanOrEqual, .greaterThan, .equals, .notEquals, .exists, .isEmpty
    ]
    private static let choiceOperators: [FilterOperator] = [.equals, .notEquals, .inList, .notInList]
    private static let mentionOperators: [FilterOperator] = [.inList, .notInList, .equals, .notEquals, .isEmpty, .exists]
    private static let propertyOperators: [FilterOperator] = [
        .equals, .notEquals, .inList, .notInList, .contains,
        .lessThan, .lessThanOrEqual, .greaterThan, .greaterThanOrEqual, .exists, .isEmpty
    ]
    private static let recentDaysDateDefaults = FilterFieldDateDefaults(op: .greaterThan, amount: 7, unit: .days, direction: .ago)
    private static let lastPresenceDateDefaults = FilterFieldDateDefaults(op: .greaterThanOrEqual, amount: 5, unit: .minutes, direction: .ago)
    private static let defaultPropertyDateDefaults = FilterFieldDateDefaults(op: .greaterThanOrEqual, amount: 7, unit: .days, direction: .ago)

    public var descriptor: FilterFieldDescriptor {
        switch self {
        case .type:
            FilterFieldDescriptor(wireName: "type", accessibilitySlug: "type", shortLabel: "Type", builderTitle: "Type", systemImage: "doc.on.doc", defaultOperator: .equals, allowedOperators: Self.choiceOperators)
        case .status:
            FilterFieldDescriptor(wireName: "status", accessibilitySlug: "status", shortLabel: "Todo Status", builderTitle: "Todo status", systemImage: "checkmark.circle", defaultOperator: .equals, allowedOperators: Self.choiceOperators)
        case .mentions:
            FilterFieldDescriptor(wireName: "mentions", accessibilitySlug: "mentions", shortLabel: "Mentions", builderTitle: "Mentions", systemImage: "at", defaultOperator: .inList, allowedOperators: Self.mentionOperators)
        case .path:
            FilterFieldDescriptor(wireName: "path", accessibilitySlug: "path", shortLabel: "Path", builderTitle: "Folder / Path", systemImage: "folder", defaultOperator: .inList, allowedOperators: [.inList, .notInList, .startsWith, .notEquals])
        case .tags:
            FilterFieldDescriptor(wireName: "tags", accessibilitySlug: "tags", shortLabel: "Tags", builderTitle: "Tags", systemImage: "number", defaultOperator: .inList, allowedOperators: [.inList, .notInList, .isEmpty, .exists])
        case .createdAt:
            FilterFieldDescriptor(wireName: "created_at", accessibilitySlug: "createdAt", shortLabel: "Created", builderTitle: "Created date", systemImage: "clock", defaultOperator: .lessThanOrEqual, allowedOperators: Self.standardDateOperators, dateDefaults: Self.recentDaysDateDefaults)
        case .updatedAt:
            FilterFieldDescriptor(wireName: "updated_at", accessibilitySlug: "updatedAt", shortLabel: "Updated", builderTitle: "Updated date", systemImage: "clock.arrow.circlepath", defaultOperator: .lessThanOrEqual, allowedOperators: Self.standardDateOperators, dateDefaults: Self.recentDaysDateDefaults)
        case .presence:
            FilterFieldDescriptor(wireName: "presence", accessibilitySlug: "presence", shortLabel: "Active Presence", builderTitle: "Active presence", systemImage: "person.wave.2", defaultOperator: .exists, allowedOperators: [.exists, .isEmpty])
        case .lastPresence:
            FilterFieldDescriptor(wireName: "last_presence", accessibilitySlug: "lastPresence", shortLabel: "Last Presence", builderTitle: "Last presence", systemImage: "clock.badge.checkmark", defaultOperator: .greaterThanOrEqual, allowedOperators: Self.standardDateOperators, dateDefaults: Self.lastPresenceDateDefaults)
        case .text:
            FilterFieldDescriptor(wireName: "text", accessibilitySlug: "text", shortLabel: "Text", builderTitle: "Contains text", systemImage: "text.magnifyingglass", defaultOperator: .contains, allowedOperators: [.contains, .notEquals])
        case .property(let key):
            FilterFieldDescriptor(wireName: "property:\(key)", accessibilitySlug: "property", shortLabel: key, builderTitle: key, systemImage: "list.bullet.rectangle", defaultOperator: .equals, allowedOperators: Self.propertyOperators, dateDefaults: Self.defaultPropertyDateDefaults)
        }
    }

    public var label: String { descriptor.shortLabel }
    public var builderTitle: String { descriptor.builderTitle }
    public var systemImage: String { descriptor.systemImage }
    public var accessibilitySlug: String { descriptor.accessibilitySlug }
    public var wireName: String { descriptor.wireName }
    public var defaultOperator: FilterOperator { descriptor.defaultOperator }
    public var allowedOperators: [FilterOperator] { descriptor.allowedOperators }
    public var dateDefaults: FilterFieldDateDefaults? { descriptor.dateDefaults }

    public var isDateField: Bool {
        switch self {
        case .createdAt, .updatedAt, .lastPresence:
            return true
        default:
            return false
        }
    }

    public var isPropertyField: Bool {
        if case .property = self { return true }
        return false
    }

    public func isDateField(in registry: PropertyRegistry) -> Bool {
        if isDateField { return true }
        if case .property(let key) = self {
            return registry.resolvedType(forKey: key).isTemporal
        }
        return false
    }

    public func defaultOperator(for propertyType: PropertyType) -> FilterOperator {
        switch propertyType {
        case .date, .datetime, .dateRange: return .lessThanOrEqual
        case .entityMember: return .inList
        case .boolean: return .equals
        case .number: return .equals
        case .path: return .inList
        case .string: return .equals
        }
    }

    public func allowedOperators(for propertyType: PropertyType) -> [FilterOperator] {
        switch propertyType {
        case .date, .datetime, .dateRange:
            return Self.standardDateOperators
        case .entityMember:
            return [.inList, .notInList, .equals, .notEquals, .isEmpty, .exists]
        case .boolean:
            return [.equals, .notEquals, .inList, .notInList, .exists, .isEmpty]
        case .number:
            return [.equals, .notEquals, .inList, .notInList, .lessThan, .lessThanOrEqual, .greaterThan, .greaterThanOrEqual, .exists, .isEmpty]
        case .path:
            return [.inList, .notInList, .startsWith, .equals, .notEquals, .exists, .isEmpty]
        case .string:
            return [.equals, .notEquals, .inList, .notInList, .contains, .startsWith, .exists, .isEmpty]
        }
    }

    private enum CodingKeys: String, CodingKey {
        case kind
        case key
    }

    public init(from decoder: Decoder) throws {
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

    public func encode(to encoder: Encoder) throws {
        switch self {
        case .property(let key):
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode("property", forKey: .kind)
            try container.encode(key, forKey: .key)
        default:
            var single = encoder.singleValueContainer()
            try single.encode(wireName)
        }
    }

    private static func fromRawString(_ raw: String) -> FilterField {
        switch raw.lowercased() {
        case "type": return .type
        case "status": return .status
        case "mentions": return .mentions
        case "path": return .path
        case "tags": return .tags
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

public enum FilterOperator: String, Codable, CaseIterable, Hashable, Sendable {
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

    private static let symbolMap: [String: FilterOperator] = [
        "=": .equals,
        "!=": .notEquals,
        "in": .inList,
        "not in": .notInList,
        "under": .startsWith,
        "empty": .isEmpty,
        "<": .lessThan,
        "<=": .lessThanOrEqual,
        ">": .greaterThan,
        ">=": .greaterThanOrEqual,
    ]

    public init?(wireSymbol: String) {
        if let mapped = Self.symbolMap[wireSymbol] {
            self = mapped
        } else if let direct = Self(rawValue: wireSymbol) {
            self = direct
        } else {
            return nil
        }
    }

    public var wireSymbol: String {
        switch self {
        case .equals: return "="
        case .notEquals: return "!="
        case .inList: return "in"
        case .notInList: return "not in"
        case .startsWith: return "under"
        case .isEmpty: return "empty"
        case .lessThan: return "<"
        case .lessThanOrEqual: return "<="
        case .greaterThan: return ">"
        case .greaterThanOrEqual: return ">="
        case .contains, .exists: return rawValue
        }
    }

    public var isNegated: Bool {
        self == .notEquals || self == .notInList
    }

    public var label: String {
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

    public var dateLabel: String {
        switch self {
        case .lessThanOrEqual: return "on or before"
        case .lessThan: return "before"
        case .greaterThanOrEqual: return "on or after"
        case .greaterThan: return "after"
        case .equals: return "on"
        case .notEquals: return "not on"
        default: return label
        }
    }

    public var requiresValue: Bool {
        self != .exists && self != .isEmpty
    }
}

public enum FilterTypeChoice: String, CaseIterable, Identifiable, Hashable, Sendable {
    case note
    case todo
    case calendar
    case contact
    case template

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .note: return "Notes"
        case .todo: return "Todos"
        case .calendar: return "Calendar"
        case .contact: return "Contacts"
        case .template: return "Templates"
        }
    }

    public var phraseLabel: String {
        switch self {
        case .note: return "notes"
        case .todo: return "todos"
        case .calendar: return "calendar"
        case .contact: return "contacts"
        case .template: return "templates"
        }
    }

    public var systemImage: String {
        switch self {
        case .note: return "doc.text"
        case .todo: return "checklist"
        case .calendar: return "calendar"
        case .contact: return "person.crop.circle"
        case .template: return "doc.on.doc"
        }
    }

    public func isVisible(for presentation: ViewPresentation) -> Bool {
        switch self {
        case .template:
            return presentation == .notes || presentation == .kanban
        default:
            return true
        }
    }

    public static func parse(_ token: String) -> FilterTypeChoice? {
        switch token.lowercased() {
        case "note", "notes": return .note
        case "todo", "todos": return .todo
        case "calendar", "event", "events": return .calendar
        case "contact", "contacts": return .contact
        case "template", "templates": return .template
        default: return nil
        }
    }
}

public enum FilterStatusChoice: String, CaseIterable, Identifiable, Hashable, Sendable {
    case open
    case done

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .open: return "Open"
        case .done: return "Done"
        }
    }

    public var phraseLabel: String {
        switch self {
        case .open: return "open"
        case .done: return "completed"
        }
    }

    public var systemImage: String {
        switch self {
        case .open: return "circle"
        case .done: return "checkmark.circle.fill"
        }
    }

    public static func parse(_ token: String) -> FilterStatusChoice? {
        switch token.lowercased() {
        case "open": return .open
        case "done", "completed": return .done
        default: return nil
        }
    }
}

public enum DateFilterPreset: String, Codable, CaseIterable, Identifiable, Hashable, Sendable {
    case overdue
    case today
    case next7Days
    case past7Days
    case hasDate

    public enum CanonicalSpec: Equatable, Hashable, Sendable {
        case presence(FilterOperator)
        case relativeDayComparison(op: FilterOperator, offsetDays: Int, includesMissing: Bool)
        case window(RelativeDateWindow, negated: Bool)
    }

    public var id: String { rawValue }

    public func canonicalSpec(negated: Bool) -> CanonicalSpec {
        switch self {
        case .hasDate:
            return .presence(negated ? .isEmpty : .exists)
        case .today:
            return .relativeDayComparison(op: negated ? .notEquals : .equals, offsetDays: 0, includesMissing: negated)
        case .overdue:
            return .relativeDayComparison(op: negated ? .greaterThanOrEqual : .lessThan, offsetDays: 0, includesMissing: negated)
        case .past7Days:
            return .window(RelativeDateWindow(direction: .past, days: 7), negated: negated)
        case .next7Days:
            return .window(RelativeDateWindow(direction: .next, days: 7), negated: negated)
        }
    }

    public var dateWindow: RelativeDateWindow? {
        if case .window(let window, _) = canonicalSpec(negated: false) {
            return window
        }
        return nil
    }

    public var label: String {
        switch self {
        case .overdue: return "Overdue"
        case .today: return "Today"
        case .next7Days: return "Next 7 Days"
        case .past7Days: return "Past 7 Days"
        case .hasDate: return "Has Date"
        }
    }
}

public struct RelativeDateWindow: Codable, Equatable, Hashable, Sendable {
    public enum Direction: String, Codable, CaseIterable, Identifiable, Sendable {
        case past
        case next

        public var id: String { rawValue }
        public var label: String { self == .past ? "Past" : "Next" }
    }

    public let direction: Direction
    public let days: Int

    public var bounds: ClosedRange<Int> {
        let amount = max(days, 0)
        return direction == .past ? -amount...0 : 0...amount
    }

    public var label: String {
        "\(direction.label) \(days) \(days == 1 ? "day" : "days")"
    }

    public init(
        direction: Direction,
        days: Int
    ) {
        self.direction = direction
        self.days = days
    }
}

public enum RelativeDateUnit: String, Codable, CaseIterable, Identifiable, Hashable, Sendable {
    case minutes
    case hours
    case days
    case weeks
    case months

    public var id: String { rawValue }

    public var singularLabel: String {
        switch self {
        case .minutes: return "minute"
        case .hours: return "hour"
        case .days: return "day"
        case .weeks: return "week"
        case .months: return "month"
        }
    }

    public var pluralLabel: String { rawValue }

    public func label(for amount: Int) -> String {
        abs(amount) == 1 ? singularLabel : pluralLabel
    }

    public var isSubDay: Bool {
        self == .minutes || self == .hours
    }

    public var calendarComponent: Calendar.Component {
        switch self {
        case .minutes: return .minute
        case .hours: return .hour
        case .days: return .day
        case .weeks: return .weekOfYear
        case .months: return .month
        }
    }
}

public enum RelativeDateDirection: String, Codable, CaseIterable, Identifiable, Hashable, Sendable {
    case ago = "ago"
    case fromNow = "in the future"

    public var id: String { rawValue }

    public var label: String {
        self == .ago ? "ago" : "from now"
    }

    public init?(wireValue: String) {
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

public enum FilterDateValue: Codable, Equatable, Hashable, Sendable {
    case absolute(String)
    case relativeDays(Int)
    case relative(amount: Int, unit: RelativeDateUnit, direction: RelativeDateDirection)
    case window(RelativeDateWindow)
    case preset(DateFilterPreset)

    public var relativeComponents: (amount: Int, unit: RelativeDateUnit, direction: RelativeDateDirection)? {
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

    public var displayLabel: String {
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

public struct BoundedPathFilter: Codable, Equatable, Hashable, Sendable {
    public let paths: [String]
    public let maxDepth: Int32

    public var depthLabel: String {
        maxDepth == 1 ? "Immediate Children" : "Up to \(maxDepth) Levels"
    }

    public init(
        paths: [String],
        maxDepth: Int32
    ) {
        self.paths = paths
        self.maxDepth = maxDepth
    }
}

public enum FilterValue: Codable, Equatable, Hashable, Sendable {
    case string(String)
    case stringList([String])
    case boundedPaths(BoundedPathFilter)
    case date(FilterDateValue)
    case none

    public var stringValue: String {
        switch self {
        case .string(let s): return s
        case .stringList, .boundedPaths: return listValue.joined(separator: ", ")
        case .date(let d): return d.displayLabel
        case .none: return ""
        }
    }

    public var maxPathDepth: Int32? {
        guard case .boundedPaths(let filter) = self else { return nil }
        return filter.maxDepth
    }

    public var listValue: [String] {
        switch self {
        case .stringList(let list): return list
        case .boundedPaths(let filter): return filter.paths
        case .string(let s): return s.isEmpty ? [] : [s]
        default: return []
        }
    }

    public var trimmedListValue: [String] {
        listValue.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

    public var propertyTextEqualityOperands: [PropertyTextEqualityOperand]? {
        if case .date = self { return nil }
        return trimmedListValue.map(PropertyTextEqualityOperand.init)
    }
}

public enum PropertyTextEqualityOperand {
    case currentUser
    case literal(PropertyEqualityKey)

    public init(_ token: String) {
        self = token.lowercased() == ViewAssigneeToken.currentUser
            ? .currentUser : .literal(PropertyEqualityKey(token))
    }
}

public enum ViewTypeOperand: Equatable {
    public static let frontmatterKey = "type"

    case todo
    case calendar
    case document(NoteDocument.DocumentKind)
    case custom(PropertyEqualityKey)

    public init(_ value: String) {
        switch classifyQueryType(value: value) {
        case .todo: self = .todo
        case .calendar: self = .calendar
        case .document(let kind): self = .document(kind)
        case .custom: self = .custom(PropertyEqualityKey(value))
        }
    }
}

public struct FilterRule: Codable, Equatable, Hashable, Identifiable, Sendable {
    public var id: String
    public var field: FilterField
    public var op: FilterOperator
    public var value: FilterValue

    public init(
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

public struct FilterGroup: Codable, Equatable, Hashable, Identifiable, Sendable {
    public var id: String
    public var match: FilterMatchMode
    public var children: [FilterNode]

    public init(
        id: String = UUID().uuidString,
        match: FilterMatchMode = .all,
        children: [FilterNode] = []
    ) {
        self.id = id
        self.match = match
        self.children = children
    }

    public init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer().decode([String: [FilterNode]].self)
        guard value.count == 1, let (name, children) = value.first,
              let match = FilterMatchMode(rawValue: name) else {
            throw ViewQueryError.invalid("Expected one all or any group.")
        }
        self.init(id: decoder.queryNodeID, match: match, children: children)
    }

    public func encode(to encoder: Encoder) throws {
        var value = encoder.singleValueContainer()
        try value.encode([match.rawValue: children])
    }

    public var isEmpty: Bool {
        children.isEmpty
    }

    public var hasNestedGroups: Bool {
        if match == .any { return true }
        return children.contains { node in
            if case .group = node { return true }
            return false
        }
    }

    public var dependsOnBodyOrUpdatedAt: Bool {
        children.contains(where: { node in
            switch node {
            case .rule(let rule):
                return rule.field == .text || rule.field == .updatedAt
            case .group(let group):
                return group.dependsOnBodyOrUpdatedAt
            }
        })
    }

    public var ruleCount: Int {
        children.reduce(0) { acc, node in
            switch node {
            case .rule: return acc + 1
            case .group(let sub): return acc + sub.ruleCount
            }
        }
    }

    public func semanticallyEquals(_ other: FilterGroup) -> Bool {
        guard match == other.match, children.count == other.children.count else { return false }
        for (lhs, rhs) in zip(children, other.children) {
            if !lhs.semanticallyEquals(rhs) { return false }
        }
        return true
    }

    public func hashSemantically(into hasher: inout Hasher) {
        hasher.combine(match)
        hasher.combine(children.count)
        for child in children {
            child.hashSemantically(into: &hasher)
        }
    }
}

public indirect enum FilterNode: Codable, Equatable, Hashable, Identifiable, Sendable {
    case rule(FilterRule)
    case group(FilterGroup)

    public var id: String {
        switch self {
        case .rule(let r): return r.id
        case .group(let g): return g.id
        }
    }

    public func semanticallyEquals(_ other: FilterNode) -> Bool {
        switch (self, other) {
        case (.rule(let a), .rule(let b)):
            return a.field == b.field && a.op == b.op && a.value == b.value
        case (.group(let a), .group(let b)):
            return a.semanticallyEquals(b)
        default:
            return false
        }
    }

    public func hashSemantically(into hasher: inout Hasher) {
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

    public init(from decoder: Decoder) throws {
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

    public func encode(to encoder: Encoder) throws {
        switch self {
        case .group(let group):
            try group.encode(to: encoder)
        case .rule(let rule):
            if let expanded = Self.expandDateRule(rule) {
                try expanded.encode(to: encoder)
                return
            }
            var values = encoder.unkeyedContainer()
            try values.encode(rule.field.wireName)
            try values.encode(rule.op.wireSymbol)
            switch rule.value {
            case .none: break
            case .string(let value): try values.encode(value)
            case .stringList(let list): try values.encode(list)
            case .boundedPaths(let filter): try values.encode(filter)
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
        guard rule.field.isDateField || rule.field.isPropertyField else { return nil }
        if case .date(.window(let window)) = rule.value {
            return expandDateWindow(window, rule: rule)
        }
        let preset: DateFilterPreset
        switch rule.value {
        case .date(.preset(let value)):
            preset = value
        case .string(let value) where rule.field.isDateField:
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
        switch preset.canonicalSpec(negated: rule.op == .notEquals) {
        case .presence(let presenceOp):
            return .rule(FilterRule(id: rule.id, field: rule.field, op: presenceOp))
        case .relativeDayComparison(let op, let offsetDays, let includesMissing):
            let comparison = bound(op, offsetDays)
            if includesMissing && op != .notEquals {
                return .group(FilterGroup(id: rule.id, match: .any, children: [missing, comparison]))
            }
            return comparison
        case .window(let window, _):
            return expandDateWindow(window, rule: rule)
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
              lower.field.isDateField || lower.field.isPropertyField, lower.field == upper.field,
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

    private static func decodeRule(_ values: inout UnkeyedDecodingContainer, decoder: Decoder) throws -> FilterRule {
        let fieldDecoder = try values.superDecoder()
        let fieldName = try fieldDecoder.singleValueContainer().decode(String.self)
        let field = try FilterField(from: fieldDecoder)
        if case .property(let name) = field, !fieldName.lowercased().hasPrefix("property:") || name.isEmpty {
            throw ViewQueryError.invalid("Unknown field '\(fieldName)'. Use property:Name for a frontmatter property.")
        }
        let symbol = try values.decode(String.self)
        guard let op = FilterOperator(wireSymbol: symbol) else {
            throw ViewQueryError.invalid("Unknown operator '\(symbol)'.")
        }
        let strict = decoder.requiresCanonicalViewQuery
        let membership = op == .inList || op == .notInList
        if strict, !field.allowedOperators.contains(op) {
            throw ViewQueryError.invalid("Operator \(symbol) does not apply to \(fieldName).")
        }

        let isPropertyComparison = field.isPropertyField &&
            (op == .lessThan || op == .lessThanOrEqual || op == .greaterThan || op == .greaterThanOrEqual)

        let value: FilterValue
        if values.isAtEnd {
            if strict, op.requiresValue {
                throw ViewQueryError.invalid("Expected a value for \(fieldName).")
            }
            value = .none
        } else if field.isDateField {
            if strict, !op.requiresValue {
                throw ViewQueryError.invalid("Unexpected date for \(fieldName) \(symbol).")
            }
            value = try .date(dateValue(from: values.superDecoder(), op: op))
        } else if isPropertyComparison {
            let valueDecoder = try values.superDecoder()
            if let text = try? String(from: valueDecoder),
               case .number = PropertySchema.parseValue(text, as: .number) {
                value = .string(text)
            } else {
                value = try .date(dateValue(from: valueDecoder, op: op))
            }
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
        } else if field == .path, let filter = try? values.decode(BoundedPathFilter.self) {
            guard field.allowedOperators.contains(op), filter.maxDepth > 0, !filter.paths.isEmpty,
                  !filter.paths.contains(where: { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else {
                throw ViewQueryError.invalid("Expected non-empty paths and a positive maxDepth.")
            }
            value = .boundedPaths(filter)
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
}

public enum ViewAssigneeToken {
    public static let currentUser = "current_user"
}
