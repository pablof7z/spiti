import Foundation
import NotesPeer
#if canImport(UIKit)
import SwiftUI
#endif

/// Direction for a single `SortClause`.
enum SortDirection: String, CaseIterable, Codable, Equatable, Hashable, Sendable, Identifiable {
    case ascending = "asc"
    case descending = "desc"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .ascending: return "Ascending"
        case .descending: return "Descending"
        }
    }

    var systemImage: String {
        switch self {
        case .ascending: return "arrow.up"
        case .descending: return "arrow.down"
        }
    }

    var toggled: SortDirection {
        self == .ascending ? .descending : .ascending
    }

    init(from decoder: Decoder) throws {
        let single = try decoder.singleValueContainer()
        let raw = try single.decode(String.self).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch raw {
        case "asc", "ascending":
            self = .ascending
        case "desc", "descending":
            self = .descending
        default:
            throw ViewQueryError.invalid("Unknown sort direction '\(raw)'. Use ascending or descending.")
        }
    }
}

/// Key targeted by a `SortClause`. Supports built-in attributes as well as arbitrary
/// frontmatter properties and plugin-computed virtual attributes (`property:<key>`).
enum SortKey: Equatable, Hashable, Sendable, Identifiable {
    case title
    case createdAt
    case updatedAt
    case lastPresence
    case matchingCount
    case property(String)

    static let standardViewKeys: [SortKey] = [.updatedAt, .createdAt, .title, .matchingCount]
    static let standardFolderKeys: [SortKey] = [.title, .createdAt, .updatedAt]
    static let standardTodoKeys: [SortKey] = [.updatedAt, .title, .matchingCount]

    var id: String { wireKey }

    var wireKey: String {
        switch self {
        case .title: return "title"
        case .createdAt: return "createdAt"
        case .updatedAt: return "updatedAt"
        case .lastPresence: return "lastPresence"
        case .matchingCount: return "matchingCount"
        case .property(let key):
            return "property:\(Self.canonicalPropertyKey(key))"
        }
    }

    var label: String {
        switch self {
        case .title: return "Name"
        case .createdAt: return "Created Date"
        case .updatedAt: return "Updated Date"
        case .lastPresence: return "Last Presence"
        case .matchingCount: return "Item Count"
        case .property(let key): return key
        }
    }

    var folderDisplayName: String {
        switch self {
        case .title: return "Alphabetical"
        case .createdAt: return "Creation Time"
        case .updatedAt: return "Last Changed"
        case .lastPresence: return "Last Presence"
        case .matchingCount: return "Item Count"
        case .property(let key): return key
        }
    }

    var shortName: String {
        switch self {
        case .title: return "Name"
        case .createdAt: return "Created"
        case .updatedAt: return "Changed"
        case .lastPresence: return "Presence"
        case .matchingCount: return "Count"
        case .property(let key): return key
        }
    }

    var systemImage: String {
        switch self {
        case .title: return "textformat.abc"
        case .createdAt: return "calendar"
        case .updatedAt: return "clock.arrow.circlepath"
        case .lastPresence: return "person.wave.2"
        case .matchingCount: return "number"
        case .property: return "tag"
        }
    }

    var defaultDirection: SortDirection {
        switch self {
        case .title:
            return .ascending
        case .createdAt, .updatedAt, .lastPresence, .matchingCount, .property:
            return .descending
        }
    }

    func directionDisplayName(_ direction: SortDirection) -> String {
        switch self {
        case .title:
            return direction == .ascending ? "A to Z" : "Z to A"
        case .createdAt, .updatedAt, .lastPresence:
            return direction == .ascending ? "Oldest First" : "Newest First"
        case .matchingCount:
            return direction == .ascending ? "Fewest First" : "Most First"
        case .property:
            return direction == .ascending ? "Ascending" : "Descending"
        }
    }

    var isCustomProperty: Bool {
        if case .property = self { return true }
        return false
    }

    static func canonicalPropertyKey(_ raw: String) -> String {
        PropertySchema.normalizeKey(raw)
    }

    /// Parses a wire key name (without leading `-`).
    /// When `strict` is true (canonical View query decoding), only canonical built-in names
    /// or explicit `property:<non-empty>` keys are accepted.
    /// When `strict` is false (settings decoding), short aliases such as
    /// `alphabetical`, `created_at`, and `updated_at` are also accepted.
    init?(wireKey raw: String, strict: Bool = false) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let lower = trimmed.lowercased()
        if lower.hasPrefix("property:") {
            let propKey = String(trimmed.dropFirst("property:".count))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !propKey.isEmpty else { return nil }
            self = .property(Self.canonicalPropertyKey(propKey))
            return
        }
        if strict {
            switch trimmed {
            case "title": self = .title
            case "createdAt": self = .createdAt
            case "updatedAt": self = .updatedAt
            case "lastPresence": self = .lastPresence
            case "matchingCount": self = .matchingCount
            default: return nil
            }
            return
        }
        switch lower {
        case "alphabetical", "title", "name":
            self = .title
        case "created_at", "createdat", "created":
            self = .createdAt
        case "updated_at", "updatedat", "updated", "modified", "changed":
            self = .updatedAt
        case "last_presence", "lastpresence", "presence_at":
            self = .lastPresence
        case "matching_count", "matchingcount":
            self = .matchingCount
        default:
            return nil
        }
    }
}

/// A single key + direction pair in a `SortSpec`.
struct SortClause: Codable, Equatable, Hashable, Sendable, Identifiable {
    var key: SortKey
    var direction: SortDirection

    var id: String { wireToken }

    init(key: SortKey, direction: SortDirection) {
        self.key = key
        self.direction = direction
    }

    init?(wireToken: String, strict: Bool = false) {
        let trimmed = wireToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let descending = trimmed.hasPrefix("-")
        let keyPart = descending ? String(trimmed.dropFirst()) : trimmed
        guard let parsedKey = SortKey(wireKey: keyPart, strict: strict) else { return nil }
        self.key = parsedKey
        self.direction = descending ? .descending : .ascending
    }

    var wireToken: String {
        (direction == .descending ? "-" : "") + key.wireKey
    }

    init(from decoder: Decoder) throws {
        guard let raw = try? decoder.singleValueContainer().decode(String.self) else {
            throw ViewQueryError.invalid("Expected a sort clause string such as -updatedAt or -property:priority.")
        }
        guard let parsed = SortClause(wireToken: raw, strict: decoder.requiresCanonicalViewQuery) else {
            throw ViewQueryError.invalid(
                "Unknown sort '\(raw)'. Use updatedAt, createdAt, title, lastPresence, matchingCount, or property:<key>."
            )
        }
        self = parsed
    }

    func encode(to encoder: Encoder) throws {
        var single = encoder.singleValueContainer()
        try single.encode(wireToken)
    }
}

/// Standalone, serializable ordering primitive orthogonal to `FilterGroup`.
/// Evaluates `clauses` lexicographically with NULLS LAST and canonical path tie-breaking,
/// and optionally bounds the sorted output to at most `limit` items.
struct SortSpec: Codable, Equatable, Hashable, Sendable {
    var clauses: [SortClause]
    var limit: Int? = nil

    private enum ObjectCodingKeys: String, CodingKey {
        case by
        case limit
    }

    static let defaultFolder = SortSpec(key: .title, direction: .ascending)
    static let defaultRecent = SortSpec(key: .updatedAt, direction: .descending)
    static let defaultTitle = SortSpec(key: .title, direction: .ascending)
    static let presetLimits: [Int] = [5, 10, 20, 50]

    // Todos presets (replaces standalone TodoSortOption)
    static let todoMostRecent = SortSpec(key: .updatedAt, direction: .descending)
    static let todoOldestFirst = SortSpec(key: .updatedAt, direction: .ascending)
    static let todoPageName = SortSpec(key: .title, direction: .ascending)
    static let todoMostTodos = SortSpec(key: .matchingCount, direction: .descending)

    static let todoPresets: [(spec: SortSpec, label: String, systemImage: String)] = [
        (.todoMostRecent, "Most Recent", "clock"),
        (.todoOldestFirst, "Oldest First", "clock.arrow.circlepath"),
        (.todoPageName, "Page Name", "textformat.abc"),
        (.todoMostTodos, "Most Todos", "number"),
    ]

    init(clauses: [SortClause], limit: Int? = nil) {
        self.clauses = clauses.isEmpty ? [SortClause(key: .title, direction: .ascending)] : clauses
        self.limit = limit
    }

    init(key: SortKey, direction: SortDirection, limit: Int? = nil) {
        self.clauses = [SortClause(key: key, direction: direction)]
        self.limit = limit
    }

    init?(rawValue: String, strict: Bool = false) {
        guard let clause = SortClause(wireToken: rawValue, strict: strict) else { return nil }
        self.clauses = [clause]
        self.limit = nil
    }

    private static func parseClauses(from jsonValue: SettingsJSONValue, strict: Bool) -> [SortClause]? {
        switch jsonValue {
        case .string(let token):
            guard let clause = SortClause(wireToken: token, strict: strict) else { return nil }
            return [clause]
        case .array(let items):
            var parsed: [SortClause] = []
            parsed.reserveCapacity(items.count)
            for item in items {
                guard case .string(let token) = item,
                      let clause = SortClause(wireToken: token, strict: strict) else {
                    return nil
                }
                parsed.append(clause)
            }
            return parsed.isEmpty ? nil : parsed
        default:
            return nil
        }
    }

    init?(jsonValue: SettingsJSONValue, strict: Bool = false) {
        if let parsed = Self.parseClauses(from: jsonValue, strict: strict) {
            self.clauses = parsed
            self.limit = nil
            return
        }
        guard case .object(let dict) = jsonValue,
              let byValue = dict["by"],
              let parsed = Self.parseClauses(from: byValue, strict: strict) else {
            return nil
        }
        if let limitValue = dict["limit"] {
            guard case .number(let rawLimit) = limitValue,
                  rawLimit.isFinite,
                  rawLimit.rounded() == rawLimit,
                  rawLimit >= 1,
                  rawLimit <= Double(Int.max) else {
                return nil
            }
            self.limit = Int(rawLimit)
        } else {
            self.limit = nil
        }
        self.clauses = parsed
    }

    init(from decoder: Decoder) throws {
        if let single = try? decoder.singleValueContainer(),
           let token = try? single.decode(String.self) {
            guard let clause = SortClause(wireToken: token, strict: decoder.requiresCanonicalViewQuery) else {
                throw ViewQueryError.invalid(
                    "Unknown sort '\(token)'. Use updatedAt, createdAt, due, title, lastPresence, matchingCount, or property:<key>."
                )
            }
            self.clauses = [clause]
            self.limit = nil
            return
        }
        if let single = try? decoder.singleValueContainer(),
           let tokens = try? single.decode([String].self) {
            guard !tokens.isEmpty else {
                throw ViewQueryError.invalid("Sort array must contain at least one sort clause.")
            }
            var parsed: [SortClause] = []
            parsed.reserveCapacity(tokens.count)
            for token in tokens {
                guard let clause = SortClause(wireToken: token, strict: decoder.requiresCanonicalViewQuery) else {
                    throw ViewQueryError.invalid(
                        "Unknown sort '\(token)'. Use updatedAt, createdAt, due, title, lastPresence, matchingCount, or property:<key>."
                    )
                }
                parsed.append(clause)
            }
            self.clauses = parsed
            self.limit = nil
            return
        }
        if let container = try? decoder.container(keyedBy: ObjectCodingKeys.self),
           container.contains(.by) {
            if decoder.requiresCanonicalViewQuery {
                let keys = try decoder.container(keyedBy: ViewQueryKey.self)
                for key in keys.allKeys where ObjectCodingKeys(rawValue: key.stringValue) == nil {
                    throw ViewQueryError.invalid("Unknown sort option '\(key.stringValue)'. Use by or limit.")
                }
            }
            let tokens: [String]
            if let singleToken = try? container.decode(String.self, forKey: .by) {
                tokens = [singleToken]
            } else if let arrayTokens = try? container.decode([String].self, forKey: .by) {
                guard !arrayTokens.isEmpty else {
                    throw ViewQueryError.invalid("Sort array must contain at least one sort clause.")
                }
                tokens = arrayTokens
            } else {
                throw ViewQueryError.invalid("Expected 'by' to be a sort string or array of sort clauses.")
            }
            var parsed: [SortClause] = []
            parsed.reserveCapacity(tokens.count)
            for token in tokens {
                guard let clause = SortClause(wireToken: token, strict: decoder.requiresCanonicalViewQuery) else {
                    throw ViewQueryError.invalid(
                        "Unknown sort '\(token)'. Use updatedAt, createdAt, due, title, lastPresence, matchingCount, or property:<key>."
                    )
                }
                parsed.append(clause)
            }
            self.clauses = parsed
            self.limit = try Self.validatedLimit(container.decodeIfPresent(Int.self, forKey: .limit))
            return
        }
        throw ViewQueryError.invalid("Expected a sort string such as -updatedAt, an array of sort clauses, or {\"by\": ..., \"limit\": ...}.")
    }

    static func validatedLimit(_ limit: Int?) throws -> Int? {
        if let limit, limit <= 0 {
            throw ViewQueryError.invalid("Sort limit must be greater than 0.")
        }
        return limit
    }

    func encode(to encoder: Encoder) throws {
        if let limit {
            var container = encoder.container(keyedBy: ObjectCodingKeys.self)
            if clauses.count == 1, let first = clauses.first {
                try container.encode(first.wireToken, forKey: .by)
            } else {
                try container.encode(clauses.map(\.wireToken), forKey: .by)
            }
            try container.encode(limit, forKey: .limit)
            return
        }
        var single = encoder.singleValueContainer()
        if clauses.count == 1, let first = clauses.first {
            try single.encode(first.wireToken)
        } else {
            try single.encode(clauses.map(\.wireToken))
        }
    }

    func toJSONValue() -> SettingsJSONValue {
        let clausesValue: SettingsJSONValue = if clauses.count == 1, let first = clauses.first {
            .string(first.wireToken)
        } else {
            .array(clauses.map { .string($0.wireToken) })
        }
        if let limit {
            return .object([
                "by": clausesValue,
                "limit": .number(Double(limit)),
            ])
        }
        return clausesValue
    }

    /// Canonical single-clause wire token (for storage keys / single-clause contexts).
    var rawValue: String {
        primary.wireToken
    }

    var primary: SortClause {
        clauses.first ?? SortClause(key: .title, direction: .ascending)
    }

    var secondary: SortClause? {
        clauses.count > 1 ? clauses[1] : nil
    }

    var key: SortKey {
        get { primary.key }
        set {
            if clauses.isEmpty {
                clauses = [SortClause(key: newValue, direction: newValue.defaultDirection)]
            } else {
                clauses[0].key = newValue
            }
        }
    }

    var direction: SortDirection {
        get { primary.direction }
        set {
            if clauses.isEmpty {
                clauses = [SortClause(key: .title, direction: newValue)]
            } else {
                clauses[0].direction = newValue
            }
        }
    }

    var isCompound: Bool {
        clauses.count > 1
    }

    var isCustom: Bool {
        isCompound || primary.key.isCustomProperty || primary.key == .lastPresence
    }

    func withPrimary(_ key: SortKey, direction: SortDirection? = nil) -> SortSpec {
        let dir = direction ?? key.defaultDirection
        return SortSpec(clauses: [SortClause(key: key, direction: dir)], limit: limit)
    }

    func withSecondary(_ clause: SortClause?) -> SortSpec {
        if let clause, clause.key != primary.key {
            return SortSpec(clauses: [primary, clause], limit: limit)
        }
        return SortSpec(clauses: [primary], limit: limit)
    }

    func withLimit(_ limit: Int?) -> SortSpec {
        SortSpec(clauses: clauses, limit: limit.map { max(1, $0) })
    }

    var shortSummary: String {
        let arrow = direction == .ascending ? "↑" : "↓"
        let base: String
        switch primary.key {
        case .title:
            base = direction == .ascending ? "A–Z" : "Z–A"
        default:
            base = "\(primary.key.shortName) \(arrow)"
        }
        let ordered: String
        if let second = secondary {
            let sArrow = second.direction == .ascending ? "↑" : "↓"
            ordered = "\(base), \(second.key.shortName) \(sArrow)"
        } else {
            ordered = base
        }
        if let limit {
            return "\(ordered) · Top \(limit)"
        }
        return ordered
    }

    var accessibilityDescription: String {
        let primaryDesc = "\(primary.key.folderDisplayName), \(primary.key.directionDisplayName(primary.direction))"
        let orderedDesc: String
        if let second = secondary {
            let secondDesc = "\(second.key.folderDisplayName), \(second.key.directionDisplayName(second.direction))"
            orderedDesc = "\(primaryDesc), then \(secondDesc)"
        } else {
            orderedDesc = primaryDesc
        }
        if let limit {
            return "\(orderedDesc), limit \(limit)"
        }
        return orderedDesc
    }

    /// Decodes a persisted Todo sort preference string (preset token or JSON `SortSpec`).
    static func fromStoredTodoSort(_ raw: String?) -> SortSpec {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return .todoMostRecent
        }
        switch raw {
        case "mostRecent": return .todoMostRecent
        case "oldestFirst": return .todoOldestFirst
        case "pageName": return .todoPageName
        case "mostTodos": return .todoMostTodos
        default:
            if let data = raw.data(using: .utf8),
               let decoded = try? JSONDecoder().decode(SortSpec.self, from: data) {
                return decoded
            }
            if let single = SortSpec(rawValue: raw) {
                return single
            }
            return .todoMostRecent
        }
    }

    func encodedForStoredPreference() -> String {
        if clauses.count == 1 && limit == nil {
            return primary.wireToken
        }
        if let data = try? JSONEncoder().encode(self),
           let text = String(data: data, encoding: .utf8) {
            return text
        }
        return primary.wireToken
    }
}

// MARK: - Typed Sort Values & ItemSorter (Decorate-Sort-Undecorate)

/// Typed value extracted once per item before sorting.
/// Deterministic mixed-type rank (`date < number < boolean < string < missing`) guarantees
/// strict weak ordering even when heterogeneous frontmatter shares a property key.
enum SortValue: Equatable, Hashable, Sendable {
    case date(Date)
    case number(Double)
    case boolean(Bool)
    case string(String)
    case missing

    private var typeRank: Int {
        switch self {
        case .date: return 0
        case .number: return 1
        case .boolean: return 2
        case .string: return 3
        case .missing: return 4
        }
    }

    static func parse(
        raw: String?,
        as type: PropertyType? = nil,
        roster: HouseholdRoster? = nil
    ) -> SortValue {
        guard let raw else { return .missing }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .missing }

        let resolvedType = type ?? PropertySchema.inferType(fromRawValue: trimmed)
        switch PropertySchema.parseValue(trimmed, as: resolvedType) {
        case .date(_, let date):
            return .date(date)
        case .datetime(_, let date, _):
            return .date(date)
        case .dateRange(let range):
            return .date(range.start)
        case .number(let num, _):
            return num.isFinite ? .number(num) : .string(trimmed)
        case .boolean(let flag):
            return .boolean(flag)
        case .entityMember(let memberID, let fallback):
            if let member = roster?.members.first(where: { $0.id == memberID }) {
                return .string(member.name)
            }
            return .string(fallback ?? memberID.uuidString)
        case .path(let path):
            return .string(path)
        case .text(let value):
            return .string(value)
        case .mismatch(let rawText):
            return .string(rawText)
        }
    }

    /// Compares two values with `NULLS LAST` semantics (missing always sorts after present
    /// regardless of direction) and natural case-insensitive collation for strings.
    static func compare(_ lhs: SortValue, _ rhs: SortValue, direction: SortDirection) -> ComparisonResult {
        switch (lhs, rhs) {
        case (.missing, .missing):
            return .orderedSame
        case (.missing, _):
            return .orderedDescending
        case (_, .missing):
            return .orderedAscending
        case let (.date(l), .date(r)):
            if l == r { return .orderedSame }
            let asc = l < r
            return (direction == .ascending ? asc : !asc) ? .orderedAscending : .orderedDescending
        case let (.number(l), .number(r)):
            if l == r { return .orderedSame }
            let asc = l < r
            return (direction == .ascending ? asc : !asc) ? .orderedAscending : .orderedDescending
        case let (.boolean(l), .boolean(r)):
            if l == r { return .orderedSame }
            // false < true, so descending puts true first (e.g. unanswered questions at top).
            let asc = !l && r
            return (direction == .ascending ? asc : !asc) ? .orderedAscending : .orderedDescending
        case let (.string(l), .string(r)):
            let cmp = l.localizedStandardCompare(r)
            if cmp == .orderedSame { return .orderedSame }
            if direction == .ascending { return cmp }
            return cmp == .orderedAscending ? .orderedDescending : .orderedAscending
        default:
            // Mixed types under the same key: deterministic type-rank order preserves strict weak ordering.
            return lhs.typeRank < rhs.typeRank ? .orderedAscending : .orderedDescending
        }
    }
}

/// Lightweight projection of any sortable item (note summary, sidebar node, link-list item, todo group, calendar item).
struct SortableItem: Sendable {
    let title: String
    let canonicalPath: String
    let createdAt: Date?
    let updatedAt: Date?
    let lastPresence: Date?
    let matchingCount: Int?
    let resolvedProperties: [String: PropertyObservation]?
    let roster: HouseholdRoster?

    init(
        title: String,
        canonicalPath: String,
        createdAt: Date? = nil,
        updatedAt: Date? = nil,
        lastPresence: Date? = nil,
        matchingCount: Int? = nil,
        resolvedProperties: [String: PropertyObservation]? = nil,
        roster: HouseholdRoster? = nil
    ) {
        self.title = title
        self.canonicalPath = canonicalPath
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.lastPresence = lastPresence
        self.matchingCount = matchingCount
        self.resolvedProperties = resolvedProperties
        self.roster = roster
    }

    func value(for key: SortKey) -> SortValue {
        switch key {
        case .title:
            let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? .missing : .string(trimmed)
        case .createdAt:
            return createdAt.map(SortValue.date) ?? .missing
        case .updatedAt:
            return updatedAt.map(SortValue.date) ?? .missing
        case .lastPresence:
            return lastPresence.map(SortValue.date) ?? .missing
        case .matchingCount:
            return matchingCount.map { .number(Double($0)) } ?? .missing
        case .property(let rawKey):
            let canonical = SortKey.canonicalPropertyKey(rawKey)
            guard let observation = resolvedProperties?[canonical] else { return .missing }
            return SortValue.parse(raw: observation.raw, as: PropertyType(ffi: observation.propertyType), roster: roster)
        }
    }
}

/// Stable checkpoint rows with an optional live property projection from the peer.
struct QueryPropertyRows: Sendable {
    let rows: [String: [String: PropertyObservation]]
    let liveValues: [String: [String: PropertyObservation]]?

    func observation(for key: String, path: String) -> PropertyObservation? {
        guard let row = rows[path] else { return nil }
        guard let liveValues else { return row[key] }
        let captured = row[key].flatMap { $0.provider == .presence ? nil : $0 }
        guard let observed = liveValues[path]?[key] else { return captured }
        if observed.provider == .presence || captured?.provider == .authored { return observed }
        return captured ?? observed
    }

    func row(for path: String) -> [String: PropertyObservation]? {
        guard let row = rows[path] else { return nil }
        guard let liveValues else { return row }
        let stable = row.filter { $0.value.provider != .presence }
        return stable.merging(liveValues[path] ?? [:]) { captured, observed in
            observed.provider == .presence || captured.provider == .authored ? observed : captured
        }
    }
}

/// External metadata sources needed when sorting items by plugin-computed, presence, or typed property keys.
struct ItemSortContext: Sendable {
    let presenceByPath: [String: NotePresenceInfo]
    let roster: HouseholdRoster?
    private let propertyRows: QueryPropertyRows

    static let empty = ItemSortContext(roster: nil)

    init(
        presenceByPath: [String: NotePresenceInfo] = [:],
        roster: HouseholdRoster?,
        resolvedPropertiesByPath: [String: [String: PropertyObservation]] = [:],
        livePropertiesByPath: [String: [String: PropertyObservation]]? = nil
    ) {
        self.init(
            presenceByPath: presenceByPath, roster: roster,
            propertyRows: QueryPropertyRows(rows: resolvedPropertiesByPath, liveValues: livePropertiesByPath)
        )
    }

    init(presenceByPath: [String: NotePresenceInfo], roster: HouseholdRoster?, propertyRows: QueryPropertyRows) {
        var normalizedPresence: [String: NotePresenceInfo] = [:]
        normalizedPresence.reserveCapacity(presenceByPath.count)
        for (path, info) in presenceByPath {
            normalizedPresence[path.lowercased()] = info
        }
        self.presenceByPath = normalizedPresence
        self.roster = roster
        self.propertyRows = propertyRows
    }

    func properties(for path: String) -> [String: PropertyObservation]? {
        propertyRows.row(for: path)
    }

    func lastPresence(forPath path: String) -> Date? {
        presenceByPath[path.lowercased()]?.lastSeenAt
    }

    func sortableItem(for entry: WorkspaceEntrySummary) -> SortableItem {
        let lowerPath = entry.path.lowercased()
        return SortableItem(
            title: entry.title,
            canonicalPath: entry.path,
            createdAt: entry.createdAt,
            updatedAt: entry.updatedAt,
            lastPresence: presenceByPath[lowerPath]?.lastSeenAt,
            matchingCount: nil,
            resolvedProperties: properties(for: entry.path),
            roster: roster
        )
    }
}

/// Shared, deterministic item sorter using Decorate-Sort-Undecorate.
enum ItemSorter {
    private struct Decorated<T> {
        let item: T
        let values: [SortValue]
        let title: String
        let canonicalPath: String
    }

    static func sort<T>(
        _ items: [T],
        by spec: SortSpec,
        project: (T) -> SortableItem
    ) -> [T] {
        if let limit = spec.limit {
            if limit <= 0 { return [] }
            if items.count <= 1 { return Array(items.prefix(limit)) }
        } else if items.count <= 1 {
            return items
        }
        let clauses = spec.clauses
        let decorated: [Decorated<T>] = items.map { item in
            let projected = project(item)
            let values = clauses.map { projected.value(for: $0.key) }
            return Decorated(
                item: item,
                values: values,
                title: projected.title,
                canonicalPath: projected.canonicalPath
            )
        }
        let sorted = decorated.sorted { lhs, rhs in
            for (idx, clause) in clauses.enumerated() {
                let cmp = SortValue.compare(lhs.values[idx], rhs.values[idx], direction: clause.direction)
                if cmp != .orderedSame {
                    return cmp == .orderedAscending
                }
            }
            let titleCmp = lhs.title.localizedStandardCompare(rhs.title)
            if titleCmp != .orderedSame {
                return titleCmp == .orderedAscending
            }
            return lhs.canonicalPath.localizedCaseInsensitiveCompare(rhs.canonicalPath) == .orderedAscending
        }
        if let limit = spec.limit {
            return Array(sorted.prefix(limit).map(\.item))
        }
        return sorted.map(\.item)
    }

    /// Compares two pre-projected items directly (for callers that already have two `SortableItem`s).
    static func isOrderedBefore(_ lhs: SortableItem, _ rhs: SortableItem, by spec: SortSpec) -> Bool {
        for clause in spec.clauses {
            let cmp = SortValue.compare(lhs.value(for: clause.key), rhs.value(for: clause.key), direction: clause.direction)
            if cmp != .orderedSame {
                return cmp == .orderedAscending
            }
        }
        let titleCmp = lhs.title.localizedStandardCompare(rhs.title)
        if titleCmp != .orderedSame {
            return titleCmp == .orderedAscending
        }
        return lhs.canonicalPath.localizedCaseInsensitiveCompare(rhs.canonicalPath) == .orderedAscending
    }
}

#if canImport(UIKit)
// MARK: - Shared Custom Sort Submenu & Editor

/// Option shown in a Custom Sort submenu or secondary tie-breaker picker.
struct CustomSortKeyOption: Identifiable, Hashable {
    let key: SortKey
    let label: String
    let isPlugin: Bool

    var id: String { key.wireKey }

    @MainActor
    static func availableOptions(
        index: WorkspaceIndex,
        pluginHost: SpitiPluginHost
    ) -> [CustomSortKeyOption] {
        var seen = Set<String>()
        var options: [CustomSortKeyOption] = []

        // Plugin-computed virtual attributes first
        for descriptor in pluginHost.computedPropertyDescriptors {
            let canonical = SortKey.canonicalPropertyKey(descriptor.key)
            guard !canonical.isEmpty, seen.insert(canonical).inserted else { continue }
            options.append(
                CustomSortKeyOption(
                    key: .property(canonical),
                    label: descriptor.label,
                    isPlugin: true
                )
            )
        }

        // Persisted plugin-owned property descriptors
        for descriptor in pluginHost.persistedPluginPropertyDescriptors {
            let canonical = SortKey.canonicalPropertyKey(descriptor.key)
            guard !canonical.isEmpty, seen.insert(canonical).inserted else { continue }
            options.append(
                CustomSortKeyOption(
                    key: .property(canonical),
                    label: descriptor.label.isEmpty ? descriptor.key : descriptor.label,
                    isPlugin: true
                )
            )
        }

        // Frontmatter property keys discovered in the workspace index
        for rawKey in index.allPropertyKeys.sorted(by: { $0.localizedStandardCompare($1) == .orderedAscending }) {
            let canonical = SortKey.canonicalPropertyKey(rawKey)
            guard !canonical.isEmpty, seen.insert(canonical).inserted else { continue }
            options.append(
                CustomSortKeyOption(
                    key: .property(canonical),
                    label: rawKey,
                    isPlugin: false
                )
            )
        }

        return options
    }
}

/// Reusable "Custom Sort" submenu that plugs into View, Search, and Folder sort menus.
/// Keeps top-level menus uncluttered while exposing frontmatter properties, plugin-computed
/// properties, and optional secondary tie-breaker clauses.
struct CustomSortSubmenu: View {
    let currentSort: SortSpec
    let standardKeys: [SortKey]
    let propertyOptions: [CustomSortKeyOption]
    let onSelectSort: (SortSpec) -> Void

    var body: some View {
        Menu {
            if !propertyOptions.isEmpty {
                let pluginOptions = propertyOptions.filter(\.isPlugin)
                let frontmatterOptions = propertyOptions.filter { !$0.isPlugin }

                if !pluginOptions.isEmpty {
                    Section("Plugin Properties") {
                        ForEach(pluginOptions) { option in
                            propertyButton(option)
                        }
                    }
                }

                if !frontmatterOptions.isEmpty {
                    Section("Properties") {
                        ForEach(frontmatterOptions) { option in
                            propertyButton(option)
                        }
                    }
                }
            }

            Section("Presence") {
                Button {
                    selectPrimary(.lastPresence)
                } label: {
                    if currentSort.primary.key == .lastPresence {
                        Label(SortKey.lastPresence.label, systemImage: currentSort.primary.direction.systemImage)
                    } else {
                        Text(SortKey.lastPresence.label)
                    }
                }
            }

            Menu("Then By (Tie-Breaker)") {
                Button {
                    onSelectSort(currentSort.withSecondary(nil))
                } label: {
                    if currentSort.secondary == nil {
                        Label("None (Name)", systemImage: "checkmark")
                    } else {
                        Text("None (Name)")
                    }
                }

                Divider()

                ForEach(standardKeys.filter { $0 != currentSort.primary.key }) { key in
                    Button {
                        if let existing = currentSort.secondary, existing.key == key {
                            onSelectSort(currentSort.withSecondary(SortClause(key: key, direction: existing.direction.toggled)))
                        } else {
                            onSelectSort(currentSort.withSecondary(SortClause(key: key, direction: key.defaultDirection)))
                        }
                    } label: {
                        if let existing = currentSort.secondary, existing.key == key {
                            Label(key.label, systemImage: existing.direction.systemImage)
                        } else {
                            Text(key.label)
                        }
                    }
                }

                if !propertyOptions.isEmpty {
                    Divider()
                    ForEach(propertyOptions.filter { $0.key != currentSort.primary.key }) { option in
                        Button {
                            if let existing = currentSort.secondary, existing.key == option.key {
                                onSelectSort(currentSort.withSecondary(SortClause(key: option.key, direction: existing.direction.toggled)))
                            } else {
                                onSelectSort(currentSort.withSecondary(SortClause(key: option.key, direction: option.key.defaultDirection)))
                            }
                        } label: {
                            if let existing = currentSort.secondary, existing.key == option.key {
                                Label(option.label, systemImage: existing.direction.systemImage)
                            } else {
                                Text(option.label)
                            }
                        }
                    }
                }
            }
        } label: {
            if currentSort.isCustom {
                Label("Custom Sort: \(currentSort.shortSummary)", systemImage: "line.3.horizontal.decrease.circle.fill")
            } else {
                Label("Custom Sort…", systemImage: "line.3.horizontal.decrease.circle")
            }
        }
    }

    private func propertyButton(_ option: CustomSortKeyOption) -> some View {
        Button {
            selectPrimary(option.key)
        } label: {
            if currentSort.primary.key == option.key {
                Label(option.label, systemImage: currentSort.primary.direction.systemImage)
            } else {
                Text(option.label)
            }
        }
    }

    private func selectPrimary(_ key: SortKey) {
        if currentSort.primary.key == key {
            var next = currentSort
            next.direction = currentSort.direction.toggled
            onSelectSort(next)
        } else {
            var next = currentSort.withPrimary(key, direction: key.defaultDirection)
            if let secondary = currentSort.secondary, secondary.key != key {
                next = next.withSecondary(secondary)
            }
            onSelectSort(next)
        }
    }
}
#endif
