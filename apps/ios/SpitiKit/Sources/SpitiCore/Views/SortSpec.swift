import Foundation
import NotesPeer

/// Direction for a single `SortClause`.
public enum SortDirection: String, CaseIterable, Codable, Equatable, Hashable, Sendable, Identifiable {
    case ascending = "asc"
    case descending = "desc"

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .ascending: return "Ascending"
        case .descending: return "Descending"
        }
    }

    public var systemImage: String {
        switch self {
        case .ascending: return "arrow.up"
        case .descending: return "arrow.down"
        }
    }

    public var toggled: SortDirection {
        self == .ascending ? .descending : .ascending
    }

    public init(from decoder: Decoder) throws {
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
public enum SortKey: Equatable, Hashable, Sendable, Identifiable {
    case title
    case createdAt
    case updatedAt
    case lastPresence
    case matchingCount
    case property(String)

    public static let standardViewKeys: [SortKey] = [.updatedAt, .createdAt, .title, .matchingCount]
    public static let standardFolderKeys: [SortKey] = [.title, .createdAt, .updatedAt]
    public static let standardTodoKeys: [SortKey] = [.updatedAt, .title, .matchingCount]

    public var id: String { wireKey }

    public var wireKey: String {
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

    public var label: String {
        switch self {
        case .title: return "Name"
        case .createdAt: return "Created Date"
        case .updatedAt: return "Updated Date"
        case .lastPresence: return "Last Presence"
        case .matchingCount: return "Item Count"
        case .property(let key): return key
        }
    }

    public var folderDisplayName: String {
        switch self {
        case .title: return "Alphabetical"
        case .createdAt: return "Creation Time"
        case .updatedAt: return "Last Changed"
        case .lastPresence: return "Last Presence"
        case .matchingCount: return "Item Count"
        case .property(let key): return key
        }
    }

    public var shortName: String {
        switch self {
        case .title: return "Name"
        case .createdAt: return "Created"
        case .updatedAt: return "Changed"
        case .lastPresence: return "Presence"
        case .matchingCount: return "Count"
        case .property(let key): return key
        }
    }

    public var systemImage: String {
        switch self {
        case .title: return "textformat.abc"
        case .createdAt: return "calendar"
        case .updatedAt: return "clock.arrow.circlepath"
        case .lastPresence: return "person.wave.2"
        case .matchingCount: return "number"
        case .property: return "tag"
        }
    }

    public var defaultDirection: SortDirection {
        switch self {
        case .title:
            return .ascending
        case .createdAt, .updatedAt, .lastPresence, .matchingCount, .property:
            return .descending
        }
    }

    public func directionDisplayName(_ direction: SortDirection) -> String {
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

    public var isCustomProperty: Bool {
        if case .property = self { return true }
        return false
    }

    public static func canonicalPropertyKey(_ raw: String) -> String {
        PropertySchema.normalizeKey(raw)
    }

    /// Parses a wire key name (without leading `-`).
    /// When `strict` is true (canonical View query decoding), only canonical built-in names
    /// or explicit `property:<non-empty>` keys are accepted.
    /// When `strict` is false (settings decoding), short aliases such as
    /// `alphabetical`, `created_at`, and `updated_at` are also accepted.
    public init?(wireKey raw: String, strict: Bool = false) {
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
public struct SortClause: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var key: SortKey
    public var direction: SortDirection

    public var id: String { wireToken }

    public init(key: SortKey, direction: SortDirection) {
        self.key = key
        self.direction = direction
    }

    public init?(wireToken: String, strict: Bool = false) {
        let trimmed = wireToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let descending = trimmed.hasPrefix("-")
        let keyPart = descending ? String(trimmed.dropFirst()) : trimmed
        guard let parsedKey = SortKey(wireKey: keyPart, strict: strict) else { return nil }
        self.key = parsedKey
        self.direction = descending ? .descending : .ascending
    }

    public var wireToken: String {
        (direction == .descending ? "-" : "") + key.wireKey
    }

    public init(from decoder: Decoder) throws {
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

    public func encode(to encoder: Encoder) throws {
        var single = encoder.singleValueContainer()
        try single.encode(wireToken)
    }
}

/// Standalone, serializable ordering primitive orthogonal to `FilterGroup`.
/// Evaluates `clauses` lexicographically with NULLS LAST and canonical path tie-breaking,
/// and optionally bounds the sorted output to at most `limit` items.
public struct SortSpec: Codable, Equatable, Hashable, Sendable {
    public var clauses: [SortClause]
    public var limit: Int? = nil

    private enum ObjectCodingKeys: String, CodingKey {
        case by
        case limit
    }

    public static let defaultFolder = SortSpec(key: .title, direction: .ascending)
    public static let defaultRecent = SortSpec(key: .updatedAt, direction: .descending)
    public static let defaultTitle = SortSpec(key: .title, direction: .ascending)
    public static let presetLimits: [Int] = [5, 10, 20, 50]

    // Todos presets (replaces standalone TodoSortOption)
    public static let todoMostRecent = SortSpec(key: .updatedAt, direction: .descending)
    public static let todoOldestFirst = SortSpec(key: .updatedAt, direction: .ascending)
    public static let todoPageName = SortSpec(key: .title, direction: .ascending)
    public static let todoMostTodos = SortSpec(key: .matchingCount, direction: .descending)

    public static let todoPresets: [(spec: SortSpec, label: String, systemImage: String)] = [
        (.todoMostRecent, "Most Recent", "clock"),
        (.todoOldestFirst, "Oldest First", "clock.arrow.circlepath"),
        (.todoPageName, "Page Name", "textformat.abc"),
        (.todoMostTodos, "Most Todos", "number"),
    ]

    public init(clauses: [SortClause], limit: Int? = nil) {
        self.clauses = clauses.isEmpty ? [SortClause(key: .title, direction: .ascending)] : clauses
        self.limit = limit
    }

    public init(key: SortKey, direction: SortDirection, limit: Int? = nil) {
        self.clauses = [SortClause(key: key, direction: direction)]
        self.limit = limit
    }

    public init?(rawValue: String, strict: Bool = false) {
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

    public init?(jsonValue: SettingsJSONValue, strict: Bool = false) {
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

    public init(from decoder: Decoder) throws {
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

    public static func validatedLimit(_ limit: Int?) throws -> Int? {
        if let limit, limit <= 0 {
            throw ViewQueryError.invalid("Sort limit must be greater than 0.")
        }
        return limit
    }

    public func encode(to encoder: Encoder) throws {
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

    public func toJSONValue() -> SettingsJSONValue {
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
    public var rawValue: String {
        primary.wireToken
    }

    public var primary: SortClause {
        clauses.first ?? SortClause(key: .title, direction: .ascending)
    }

    public var secondary: SortClause? {
        clauses.count > 1 ? clauses[1] : nil
    }

    public var key: SortKey {
        get { primary.key }
        set {
            if clauses.isEmpty {
                clauses = [SortClause(key: newValue, direction: newValue.defaultDirection)]
            } else {
                clauses[0].key = newValue
            }
        }
    }

    public var direction: SortDirection {
        get { primary.direction }
        set {
            if clauses.isEmpty {
                clauses = [SortClause(key: .title, direction: newValue)]
            } else {
                clauses[0].direction = newValue
            }
        }
    }

    public var isCompound: Bool {
        clauses.count > 1
    }

    public var isCustom: Bool {
        isCompound || primary.key.isCustomProperty || primary.key == .lastPresence
    }

    public func withPrimary(_ key: SortKey, direction: SortDirection? = nil) -> SortSpec {
        let dir = direction ?? key.defaultDirection
        return SortSpec(clauses: [SortClause(key: key, direction: dir)], limit: limit)
    }

    public func withSecondary(_ clause: SortClause?) -> SortSpec {
        if let clause, clause.key != primary.key {
            return SortSpec(clauses: [primary, clause], limit: limit)
        }
        return SortSpec(clauses: [primary], limit: limit)
    }

    public func withLimit(_ limit: Int?) -> SortSpec {
        SortSpec(clauses: clauses, limit: limit.map { max(1, $0) })
    }

    public var shortSummary: String {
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

    public var accessibilityDescription: String {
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
}

// MARK: - SortableItem & ItemSorter (Backed by Canonical Rust ViewEngine)

/// Lightweight projection of any sortable item (note summary, sidebar node, link-list item, todo group, calendar item).
public struct SortableItem: Sendable {
    public let title: String
    public let canonicalPath: String
    public let createdAt: Date?
    public let updatedAt: Date?
    public let lastPresence: Date?
    public let matchingCount: Int?
    public let resolvedProperties: [String: PropertyObservation]?
    public let roster: HouseholdRoster?

    public init(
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
}

/// Stable checkpoint rows with an optional live property projection from the peer.
public struct QueryPropertyRows: Sendable {
    public let rows: [String: [String: PropertyObservation]]
    public let liveValues: [String: [String: PropertyObservation]]?

    public func observation(for key: String, path: String) -> PropertyObservation? {
        guard let row = rows[path] else { return nil }
        guard let liveValues else { return row[key] }
        let captured = row[key].flatMap { $0.provider == .presence ? nil : $0 }
        guard let observed = liveValues[path]?[key] else { return captured }
        if observed.provider == .presence || captured?.provider == .authored { return observed }
        return captured ?? observed
    }

    public func row(for path: String) -> [String: PropertyObservation]? {
        guard let row = rows[path] else { return nil }
        guard let liveValues else { return row }
        let stable = row.filter { $0.value.provider != .presence }
        return stable.merging(liveValues[path] ?? [:]) { captured, observed in
            observed.provider == .presence || captured.provider == .authored ? observed : captured
        }
    }

    public init(
        rows: [String: [String: PropertyObservation]],
        liveValues: [String: [String: PropertyObservation]]?
    ) {
        self.rows = rows
        self.liveValues = liveValues
    }
}

/// External metadata sources needed when sorting items by plugin-computed, presence, or typed property keys.
public struct ItemSortContext: Sendable {
    public let presenceByPath: [String: NotePresenceInfo]
    public let roster: HouseholdRoster?
    private let propertyRows: QueryPropertyRows

    public static let empty = ItemSortContext(roster: nil)

    public init(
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

    public init(presenceByPath: [String: NotePresenceInfo], roster: HouseholdRoster?, propertyRows: QueryPropertyRows) {
        var normalizedPresence: [String: NotePresenceInfo] = [:]
        normalizedPresence.reserveCapacity(presenceByPath.count)
        for (path, info) in presenceByPath {
            normalizedPresence[path.lowercased()] = info
        }
        self.presenceByPath = normalizedPresence
        self.roster = roster
        self.propertyRows = propertyRows
    }

    public func properties(for path: String) -> [String: PropertyObservation]? {
        propertyRows.row(for: path)
    }

    public func lastPresence(forPath path: String) -> Date? {
        presenceByPath[path.lowercased()]?.lastSeenAt
    }

    public func sortableItem(for entry: WorkspaceEntrySummary) -> SortableItem {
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

/// Shared, deterministic item sorter backed by canonical Rust `ViewEngine` (`sort_items`).
public enum ItemSorter {
    public static func sort<T>(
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
        let projected = items.map(project)
        let indices = ViewEngineBridge.sortItems(projected, by: spec)
        return indices.compactMap { idx in
            (idx >= 0 && idx < items.count) ? items[idx] : nil
        }
    }
}
