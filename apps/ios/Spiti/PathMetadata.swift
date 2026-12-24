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

enum HistoryMetadataField: String, CaseIterable {
    case createdAt = "created_at"
    case creator = "created_by"
    case updatedAt = "updated_at"
    case updatedBy = "updated_by"

    var label: String {
        switch self {
        case .createdAt: "Created"
        case .creator: "Created by"
        case .updatedAt: "Updated"
        case .updatedBy: "Updated by"
        }
    }
}

/// Push-based per-path metadata store. Each subsystem (Loro, Presence, Plugins, Frontmatter)
/// pushes only its own slice for changed paths without triggering re-reads of other sources.
struct PathMetadataStore: Equatable {
    private var slicesByPath: [String: [PathMetadataSource: [PathMetadataField]]] = [:]

    private static func storageKey(_ path: String) -> String {
        path.lowercased()
    }

    mutating func update(path: String, source: PathMetadataSource, fields: [PathMetadataField]) {
        let key = Self.storageKey(path)
        if fields.isEmpty {
            slicesByPath[key]?.removeValue(forKey: source)
            if slicesByPath[key]?.isEmpty == true {
                slicesByPath.removeValue(forKey: key)
            }
        } else {
            slicesByPath[key, default: [:]][source] = fields
        }
    }

    @discardableResult
    mutating func replaceSource(_ source: PathMetadataSource, byPath: [String: [PathMetadataField]]) -> Bool {
        var normalizedByPath: [String: [PathMetadataField]] = [:]
        normalizedByPath.reserveCapacity(byPath.count)
        for (path, fields) in byPath {
            normalizedByPath[Self.storageKey(path)] = fields
        }
        var changed = false
        for pathKey in Array(slicesByPath.keys) where normalizedByPath[pathKey] == nil {
            if slicesByPath[pathKey]?.removeValue(forKey: source) != nil {
                changed = true
            }
            if slicesByPath[pathKey]?.isEmpty == true {
                slicesByPath.removeValue(forKey: pathKey)
            }
        }
        for (pathKey, fields) in normalizedByPath {
            let existing = slicesByPath[pathKey]?[source]
            if fields.isEmpty {
                if existing != nil {
                    changed = true
                }
            } else if existing != fields {
                changed = true
            }
            update(path: pathKey, source: source, fields: fields)
        }
        return changed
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

    mutating func removePath(_ path: String) {
        slicesByPath.removeValue(forKey: Self.storageKey(path))
    }

    mutating func removeAll() {
        slicesByPath.removeAll()
    }

    /// Returns merged metadata fields for `path` ordered by source precedence, deduplicated by key
    /// so higher-precedence sources (e.g. Loro) always win over lower-precedence ones.
    func fields(for path: String, frontmatter: [PathMetadataField]? = nil) -> [PathMetadataField] {
        var bySource = slicesByPath[Self.storageKey(path)] ?? [:]
        if let frontmatter {
            bySource[.frontmatter] = frontmatter
        }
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
                key: HistoryMetadataField.createdAt.rawValue,
                label: HistoryMetadataField.createdAt.label,
                value: .date(createdAt),
                isReadOnly: true,
                source: .loro
            ))
        }
        if let createdByName = createdByName?.trimmingCharacters(in: .whitespacesAndNewlines),
           !createdByName.isEmpty {
            fields.append(PathMetadataField(
                key: HistoryMetadataField.creator.rawValue,
                label: HistoryMetadataField.creator.label,
                value: .person(id: createdByID, name: createdByName),
                isReadOnly: true,
                source: .loro
            ))
        }
        if let updatedAt, updatedAt > .distantPast {
            fields.append(PathMetadataField(
                key: HistoryMetadataField.updatedAt.rawValue,
                label: HistoryMetadataField.updatedAt.label,
                value: .date(updatedAt),
                isReadOnly: true,
                source: .loro
            ))
        }
        if let updatedByName = updatedByName?.trimmingCharacters(in: .whitespacesAndNewlines),
           !updatedByName.isEmpty {
            fields.append(PathMetadataField(
                key: HistoryMetadataField.updatedBy.rawValue,
                label: HistoryMetadataField.updatedBy.label,
                value: .person(id: updatedByID, name: updatedByName),
                isReadOnly: true,
                source: .loro
            ))
        }
        return fields
    }
}
