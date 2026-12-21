import Foundation
import NotesPeer

/// Canonical frontmatter property type backed by `notes_peer::property_schema::FfiPropertyType`.
enum PropertyType: String, CaseIterable, Codable, Equatable, Hashable, Sendable, Identifiable {
    case string = "string"
    case number = "number"
    case boolean = "boolean"
    case date = "date"
    case datetime = "datetime"
    case dateRange = "date_range"
    case path = "path"
    case entityMember = "entity:member"

    var id: String { rawValue }

    init(ffi: FfiPropertyType) {
        switch ffi {
        case .string: self = .string
        case .number: self = .number
        case .boolean: self = .boolean
        case .date: self = .date
        case .datetime: self = .datetime
        case .dateRange: self = .dateRange
        case .path: self = .path
        case .entityMember: self = .entityMember
        }
    }

    var ffi: FfiPropertyType {
        switch self {
        case .string: return .string
        case .number: return .number
        case .boolean: return .boolean
        case .date: return .date
        case .datetime: return .datetime
        case .dateRange: return .dateRange
        case .path: return .path
        case .entityMember: return .entityMember
        }
    }

    var displayName: String {
        switch self {
        case .string: return "Text"
        case .number: return "Number"
        case .boolean: return "Checkbox"
        case .date: return "Date"
        case .datetime: return "Date & Time"
        case .dateRange: return "Date Range"
        case .path: return "Note Path"
        case .entityMember: return "Member"
        }
    }

    var systemImage: String {
        switch self {
        case .string: return "textformat"
        case .number: return "number"
        case .boolean: return "checkmark.square"
        case .date: return "calendar"
        case .datetime: return "calendar.badge.clock"
        case .dateRange: return "calendar.day.timeline.left"
        case .path: return "doc.text"
        case .entityMember: return "person"
        }
    }

    var isTemporal: Bool {
        switch self {
        case .date, .datetime, .dateRange: return true
        default: return false
        }
    }
}

/// Tolerant parsed representation of a frontmatter property value.
enum ParsedPropertyValue: Equatable, Hashable, Sendable {
    case text(String)
    case number(Double, raw: String)
    case boolean(Bool)
    case date(isoDate: String, date: Date)
    case datetime(isoDate: String, date: Date, raw: String)
    case dateRange(WorkspaceDateRange)
    case path(String)
    case entityMember(memberID: UUID, fallbackLabel: String?)
    case mismatch(raw: String)
}

/// Equality used by textual property filters and their inverted postings.
struct PropertyEqualityKey: Hashable {
    private let value: String

    init(_ raw: String) {
        value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: .caseInsensitive, locale: nil)
    }

    var isEmpty: Bool { value.isEmpty }
}

/// Single Swift facade over Rust `notes_peer::property_schema` functions.
enum PropertySchema {
    static func normalizeKey(_ raw: String) -> String {
        normalizePropertyKey(raw: raw)
    }

    static func isSystemKey(_ raw: String) -> Bool {
        isSystemPropertyKey(raw: raw)
    }

    static func isPluginComputedKey(_ raw: String) -> Bool {
        isPluginComputedPropertyKey(raw: raw)
    }

    static func resolvedScalar(
        forKey key: String,
        authored: [String: String],
        computed: [String: String],
        ownedKeys: Set<String>,
        isComplete: Bool = false
    ) -> String? {
        let canonical = normalizeKey(key)
        if isComplete { return authored[canonical] }
        if let value = computed[canonical] { return value }
        guard !ownedKeys.contains(canonical), !isPluginComputedKey(canonical) else { return nil }
        return authored[canonical]
    }

    static func inferType(fromRawValue rawValue: String) -> PropertyType {
        PropertyType(ffi: inferPropertyType(rawValue: rawValue))
    }

    static func parseYAMLScalar(_ raw: String) -> String? {
        parsePropertyYamlScalar(raw: raw)
    }

    static func formattedSummaryValue(
        _ parsed: ParsedPropertyValue,
        raw: String,
        roster: HouseholdRoster?,
        showUnresolvedReference: Bool = true
    ) -> String {
        switch parsed {
        case .entityMember(let memberID, let fallback):
            if let roster, let member = roster.members.first(where: { $0.id == memberID }) {
                return member.choiceLabel(in: roster)
            }
            return fallback ?? (showUnresolvedReference ? raw : "")
        case .boolean(let b):
            return b ? "Yes" : "No"
#if os(iOS)
        case .date(_, let date), .datetime(_, let date, _):
            return WorkspaceDateDisplay.formatted(date)
#else
        case .date(let iso, _), .datetime(let iso, _, _):
            return iso
#endif
        case .dateRange(let range):
            return range.formattedYAML()
        case .number(_, let numRaw):
            return numRaw
        case .path(let logical):
            return logical
        case .text(let s):
            return s
        case .mismatch(let rawText):
            return rawText
        }
    }

    static func formatYAMLScalar(_ value: String, as type: PropertyType) -> String? {
        formatPropertyYamlScalar(value: value, propertyType: type.ffi)
    }

    static func parseValue(
        _ rawValue: String,
        as type: PropertyType,
        calendar: Calendar = .current
    ) -> ParsedPropertyValue {
        switch parsePropertyValue(rawValue: rawValue, propertyType: type.ffi) {
        case .text(let value):
            return .text(value)
        case .number(let value, let raw):
            return .number(value, raw: raw)
        case .boolean(let value):
            return .boolean(value)
        case .date(let isoDate):
            if let date = NoteDocument.parseISODate(isoDate, calendar: calendar) {
                return .date(isoDate: isoDate, date: date)
            }
            return .mismatch(raw: rawValue)
        case .datetime(let isoDate, let hour, let minute, let second, let raw):
            if let absolute = (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(raw))
                ?? (try? Date.ISO8601FormatStyle().parse(raw)) {
                return .datetime(isoDate: isoDate, date: absolute, raw: raw)
            }
            if let base = NoteDocument.parseISODate(isoDate, calendar: calendar),
               let full = calendar.date(
                   bySettingHour: Int(hour),
                   minute: Int(minute),
                   second: Int(second),
                   of: base
               ) {
                return .datetime(isoDate: isoDate, date: full, raw: raw)
            }
            return .mismatch(raw: rawValue)
        case .dateRange(let startISO, let startHour, let startMin, let endISO, let endHour, let endMin, let hasTime, _):
            guard let startBase = NoteDocument.parseISODate(startISO, calendar: calendar),
                  let endBase = NoteDocument.parseISODate(endISO, calendar: calendar)
            else {
                return .mismatch(raw: rawValue)
            }
            let start = if let h = startHour, let m = startMin {
                calendar.date(bySettingHour: Int(h), minute: Int(m), second: 0, of: startBase) ?? startBase
            } else {
                calendar.startOfDay(for: startBase)
            }
            let end = if let h = endHour, let m = endMin {
                calendar.date(bySettingHour: Int(h), minute: Int(m), second: 0, of: endBase) ?? endBase
            } else {
                calendar.startOfDay(for: endBase)
            }
            return .dateRange(WorkspaceDateRange(start: start, end: max(start, end), hasTime: hasTime))
        case .path(let path):
            return .path(path)
        case .entityMember(let memberIDString, let fallbackLabel):
            if let uuid = UUID(uuidString: memberIDString) {
                return .entityMember(memberID: uuid, fallbackLabel: fallbackLabel)
            }
            return .mismatch(raw: rawValue)
        case .mismatch(let raw):
            return .mismatch(raw: raw)
        }
    }
}

/// Synced workspace-level map of `<normalized_key> -> PropertyType`, backed by `PROPERTY_SCHEMA_ROOM`.
struct PropertyRegistry: Equatable, Hashable, Sendable {
    static let empty = PropertyRegistry(typesByNormalizedKey: [:])

    private(set) var typesByNormalizedKey: [String: PropertyType]

    init(typesByNormalizedKey: [String: PropertyType] = [:]) {
        var normalized: [String: PropertyType] = [:]
        normalized.reserveCapacity(typesByNormalizedKey.count)
        for (k, v) in typesByNormalizedKey {
            let norm = PropertySchema.normalizeKey(k)
            if !norm.isEmpty && !PropertySchema.isSystemKey(norm) {
                normalized[norm] = v
            }
        }
        self.typesByNormalizedKey = normalized
    }

    init(wireMap: [String: String]) {
        var parsed: [String: PropertyType] = [:]
        parsed.reserveCapacity(wireMap.count)
        for (rawKey, rawWire) in wireMap {
            if let ty = PropertyType(rawValue: rawWire.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()) {
                let norm = PropertySchema.normalizeKey(rawKey)
                if !norm.isEmpty && !PropertySchema.isSystemKey(norm) {
                    parsed[norm] = ty
                }
            }
        }
        self.typesByNormalizedKey = parsed
    }

    var wireMap: [String: String] {
        typesByNormalizedKey.mapValues(\.rawValue)
    }

    var allRegisteredKeys: [String] {
        typesByNormalizedKey.keys.sorted()
    }

    func registeredType(forKey key: String) -> PropertyType? {
        typesByNormalizedKey[PropertySchema.normalizeKey(key)]
    }

    /// Resolves the effective `PropertyType` for `key`:
    /// 1. Explicit workspace registry entry if present.
    /// 2. Pure syntax-only inference from `sampleRawValue` if provided.
    /// 3. `.string` otherwise.
    func resolvedType(forKey key: String, sampleRawValue: String? = nil) -> PropertyType {
        if let explicit = registeredType(forKey: key) {
            return explicit
        }
        if let sampleRawValue {
            return PropertySchema.inferType(fromRawValue: sampleRawValue)
        }
        return .string
    }

    mutating func setType(_ type: PropertyType?, forKey key: String) {
        let norm = PropertySchema.normalizeKey(key)
        guard !norm.isEmpty, !PropertySchema.isSystemKey(norm) else { return }
        if let type {
            typesByNormalizedKey[norm] = type
        } else {
            typesByNormalizedKey.removeValue(forKey: norm)
        }
    }
}
