import Foundation

/// Source of a metadata field attached to a workspace note path.
/// Precedence order is fixed: `loro > presence > plugin > frontmatter`, so lower-precedence
/// sources (such as stale YAML frontmatter keys) can never override authoritative CRDT metadata.
enum PathMetadataSource: Hashable, Comparable {
    case loro
    case presence
    case plugin(String)
    case frontmatter

    var precedence: Int {
        switch self {
        case .loro: return 0
        case .presence: return 1
        case .plugin: return 2
        case .frontmatter: return 3
        }
    }

    var idPrefix: String {
        switch self {
        case .loro: return "loro"
        case .presence: return "presence"
        case .plugin(let name): return "plugin-\(name)"
        case .frontmatter: return "frontmatter"
        }
    }

    static func < (lhs: Self, rhs: Self) -> Bool {
        if lhs.precedence != rhs.precedence {
            return lhs.precedence < rhs.precedence
        }
        if case .plugin(let leftName) = lhs, case .plugin(let rightName) = rhs {
            return leftName < rightName
        }
        return false
    }
}

enum WorkspaceDateDisplay {
    static let relativeThreshold: TimeInterval = 7 * 24 * 60 * 60

    private static let formatterLock = NSLock()
    private static let compactComponentsFormatter: DateComponentsFormatter = {
        let formatter = DateComponentsFormatter()
        formatter.unitsStyle = .abbreviated
        formatter.allowedUnits = [.day, .hour, .minute]
        formatter.maximumUnitCount = 1
        return formatter
    }()
    private static let abbreviatedRelativeFormatter: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .abbreviated
        return formatter
    }()

    static func formatted(
        _ date: Date,
        now: Date = Date(),
        includeTimeWhenAbsolute: Bool = false
    ) -> String {
        let interval = now.timeIntervalSince(date)
        if interval >= 0 && interval < 60 {
            return "Just now"
        }
        if interval >= 60 && interval < relativeThreshold {
            formatterLock.lock()
            let compact = compactComponentsFormatter.string(from: interval)
            formatterLock.unlock()
            if let compact, !compact.isEmpty {
                return compact
            }
        }
        if interval < 0 && abs(interval) < relativeThreshold {
            formatterLock.lock()
            let relative = abbreviatedRelativeFormatter.localizedString(for: date, relativeTo: now)
            formatterLock.unlock()
            return relative
        }
        return includeTimeWhenAbsolute
            ? date.formatted(date: .abbreviated, time: .shortened)
            : date.formatted(date: .abbreviated, time: .omitted)
    }
}

enum PathMetadataValue: Equatable, Hashable {
    case date(Date)
    case person(id: UUID?, name: String)
    case text(String)

    func displayText(
        roster: HouseholdRoster? = nil,
        now: Date = Date(),
        includeTimeWhenAbsolute: Bool = false
    ) -> String {
        switch self {
        case .date(let date):
            return WorkspaceDateDisplay.formatted(
                date,
                now: now,
                includeTimeWhenAbsolute: includeTimeWhenAbsolute
            )
        case .person(let id, let fallbackName):
            if let id, let member = roster?.members.first(where: { $0.id == id }) {
                return member.choiceLabel(in: roster!)
            }
            return fallbackName
        case .text(let value):
            return value
        }
    }
}

struct PathMetadataField: Identifiable, Equatable, Hashable {
    let key: String
    let label: String
    let value: PathMetadataValue
    let isReadOnly: Bool
    let source: PathMetadataSource

    var id: String { "\(source.idPrefix)-\(key)" }
}

/// Exact per-path changed-key diff returned by `PathMetadataStore` mutations.
struct PathMetadataDiff: Equatable, Sendable {
    /// Map of lowercased storage path -> set of normalized property keys whose value changed
    /// (added, modified, or removed).
    var changedKeysByPath: [String: Set<String>]

    static let empty = PathMetadataDiff(changedKeysByPath: [:])

    var isEmpty: Bool { changedKeysByPath.isEmpty }
}

/// Push-based per-path metadata store. Each subsystem (Loro, Presence, Plugins, Frontmatter)
/// pushes only its own slice for changed paths without triggering re-reads of other sources.
struct PathMetadataStore: Equatable {
    private var slicesByPath: [String: [PathMetadataSource: [PathMetadataField]]] = [:]

    private static func storageKey(_ path: String) -> String {
        path.lowercased()
    }

    private static func normalizedFieldMap(_ fields: [PathMetadataField]?) -> [String: PathMetadataValue] {
        guard let fields, !fields.isEmpty else { return [:] }
        var map: [String: PathMetadataValue] = [:]
        map.reserveCapacity(fields.count)
        for field in fields {
            let key = PropertySchema.normalizeKey(field.key)
            if !key.isEmpty, map[key] == nil {
                map[key] = field.value
            }
        }
        return map
    }

    @discardableResult
    mutating func update(
        path: String,
        source: PathMetadataSource,
        fields: [PathMetadataField]
    ) -> Set<String> {
        let key = Self.storageKey(path)
        let previousMap = Self.normalizedFieldMap(slicesByPath[key]?[source])
        let nextMap = Self.normalizedFieldMap(fields)

        if fields.isEmpty {
            slicesByPath[key]?.removeValue(forKey: source)
            if slicesByPath[key]?.isEmpty == true {
                slicesByPath.removeValue(forKey: key)
            }
        } else {
            slicesByPath[key, default: [:]][source] = fields
        }

        if previousMap == nextMap {
            return []
        }
        var changedKeys = Set<String>()
        for (propKey, oldValue) in previousMap where nextMap[propKey] != oldValue {
            changedKeys.insert(propKey)
        }
        for (propKey, newValue) in nextMap where previousMap[propKey] != newValue {
            changedKeys.insert(propKey)
        }
        return changedKeys
    }

    @discardableResult
    mutating func replaceSource(
        _ source: PathMetadataSource,
        byPath: [String: [PathMetadataField]]
    ) -> PathMetadataDiff {
        var normalizedByPath: [String: [PathMetadataField]] = [:]
        normalizedByPath.reserveCapacity(byPath.count)
        for (path, fields) in byPath {
            normalizedByPath[Self.storageKey(path)] = fields
        }
        var changedKeysByPath: [String: Set<String>] = [:]
        for pathKey in Array(slicesByPath.keys) where normalizedByPath[pathKey] == nil {
            let changed = update(path: pathKey, source: source, fields: [])
            if !changed.isEmpty {
                changedKeysByPath[pathKey, default: []].formUnion(changed)
            }
        }
        for (pathKey, fields) in normalizedByPath {
            let changed = update(path: pathKey, source: source, fields: fields)
            if !changed.isEmpty {
                changedKeysByPath[pathKey, default: []].formUnion(changed)
            }
        }
        return PathMetadataDiff(changedKeysByPath: changedKeysByPath)
    }

    @discardableResult
    mutating func patchSource(
        _ source: PathMetadataSource,
        upserts: [String: [PathMetadataField]],
        removals: Set<String>
    ) -> PathMetadataDiff {
        var changedKeysByPath: [String: Set<String>] = [:]
        var normalizedUpserts: [String: [PathMetadataField]] = [:]
        normalizedUpserts.reserveCapacity(upserts.count)
        for (path, fields) in upserts {
            normalizedUpserts[Self.storageKey(path)] = fields
        }
        for path in removals {
            let pathKey = Self.storageKey(path)
            guard normalizedUpserts[pathKey] == nil else { continue }
            let changed = update(path: pathKey, source: source, fields: [])
            if !changed.isEmpty {
                changedKeysByPath[pathKey, default: []].formUnion(changed)
            }
        }
        for (pathKey, fields) in normalizedUpserts {
            let changed = update(path: pathKey, source: source, fields: fields)
            if !changed.isEmpty {
                changedKeysByPath[pathKey, default: []].formUnion(changed)
            }
        }
        return PathMetadataDiff(changedKeysByPath: changedKeysByPath)
    }

    func pluginProperties(forStoragePath storagePath: String) -> [String: String] {
        guard let bySource = slicesByPath[Self.storageKey(storagePath)] else {
            return [:]
        }
        return Self.extractPluginProperties(from: bySource)
    }

    func pluginPropertySnapshot() -> [String: [String: String]] {
        var snapshot: [String: [String: String]] = [:]
        for (pathKey, bySource) in slicesByPath {
            let fields = Self.extractPluginProperties(from: bySource)
            if !fields.isEmpty {
                snapshot[pathKey] = fields
            }
        }
        return snapshot
    }

    private static func extractPluginProperties(
        from bySource: [PathMetadataSource: [PathMetadataField]]
    ) -> [String: String] {
        var fields: [String: String] = [:]
        for source in bySource.keys.sorted() {
            guard case .plugin = source else { continue }
            for field in bySource[source, default: []] {
                let key = PropertySchema.normalizeKey(field.key)
                guard !key.isEmpty, fields[key] == nil else { continue }
                switch field.value {
                case .date(let date):
                    fields[key] = date.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
                case .person(let id, _):
                    if let id { fields[key] = HouseholdMember.memberDestination(for: id) }
                case .text(let value):
                    fields[key] = value
                }
            }
        }
        return fields
    }

    @discardableResult
    mutating func removePath(_ path: String) -> Set<String> {
        let key = Self.storageKey(path)
        guard let removed = slicesByPath.removeValue(forKey: key) else {
            return []
        }
        var removedKeys = Set<String>()
        for fields in removed.values {
            for field in fields {
                let propKey = PropertySchema.normalizeKey(field.key)
                if !propKey.isEmpty {
                    removedKeys.insert(propKey)
                }
            }
        }
        return removedKeys
    }

    mutating func removeAll() {
        slicesByPath.removeAll()
    }

    /// Returns merged metadata fields for `path` ordered by source precedence, deduplicated by key
    /// so higher-precedence sources (e.g. Loro) always win over lower-precedence ones.
    func fields(for path: String) -> [PathMetadataField] {
        guard let bySource = slicesByPath[Self.storageKey(path)], !bySource.isEmpty else { return [] }
        var seenKeys = Set<String>()
        var result: [PathMetadataField] = []
        for source in bySource.keys.sorted() {
            guard let sourceFields = bySource[source] else { continue }
            for field in sourceFields {
                let normalizedKey = PropertySchema.normalizeKey(field.key)
                if seenKeys.insert(normalizedKey).inserted {
                    result.append(field)
                }
            }
        }
        return result
    }

    var fieldLabelsByKey: [String: String] {
        var labels: [String: String] = [:]
        for path in slicesByPath.keys.sorted() {
            for field in fields(for: path) {
                let key = PropertySchema.normalizeKey(field.key)
                if labels[key] == nil { labels[key] = field.label }
            }
        }
        return labels
    }

    func readOnlyFields(for path: String) -> [PathMetadataField] {
        fields(for: path).filter(\.isReadOnly)
    }

    static func loroFields(
        createdAt: Date?,
        createdByID: UUID?,
        createdByName: String?,
        updatedAt: Date?,
        updatedByID: UUID?,
        updatedByName: String?
    ) -> [PathMetadataField] {
        var fields: [PathMetadataField] = []
        if let createdAt, createdAt > .distantPast {
            fields.append(PathMetadataField(
                key: "created_at",
                label: "Created",
                value: .date(createdAt),
                isReadOnly: true,
                source: .loro
            ))
        }
        if let createdByName = createdByName?.trimmingCharacters(in: .whitespacesAndNewlines),
           !createdByName.isEmpty {
            fields.append(PathMetadataField(
                key: "created_by",
                label: "Created by",
                value: .person(id: createdByID, name: createdByName),
                isReadOnly: true,
                source: .loro
            ))
        }
        if let updatedAt, updatedAt > .distantPast {
            fields.append(PathMetadataField(
                key: "updated_at",
                label: "Updated",
                value: .date(updatedAt),
                isReadOnly: true,
                source: .loro
            ))
        }
        if let updatedByName = updatedByName?.trimmingCharacters(in: .whitespacesAndNewlines),
           !updatedByName.isEmpty {
            fields.append(PathMetadataField(
                key: "updated_by",
                label: "Updated by",
                value: .person(id: updatedByID, name: updatedByName),
                isReadOnly: true,
                source: .loro
            ))
        }
        return fields
    }
}
