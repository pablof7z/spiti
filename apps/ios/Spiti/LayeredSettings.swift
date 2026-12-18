import Foundation

enum FontSetting: Equatable, Hashable, Sendable {
    case `default`
    case serif
    case mono
    case custom(String)

    static let maxRawUTF8Bytes = 128

    init?(rawValue: String) {
        let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              trimmed.utf8.count <= Self.maxRawUTF8Bytes,
              !trimmed.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
        else {
            return nil
        }
        switch trimmed.lowercased() {
        case "default":
            self = .default
        case "serif":
            self = .serif
        case "mono", "monospace", "monospaced":
            self = .mono
        default:
            self = .custom(trimmed)
        }
    }

    var rawValue: String {
        switch self {
        case .default: return "default"
        case .serif: return "serif"
        case .mono: return "mono"
        case .custom(let family): return family
        }
    }

    var displayName: String {
        switch self {
        case .default: return "System Default"
        case .serif: return "Serif"
        case .mono: return "Monospace"
        case .custom(let family): return family
        }
    }

    static let presets: [FontSetting] = [.default, .serif, .mono]
}

enum HeadingFontSetting: Equatable, Hashable, Sendable {
    case sameAsBody
    case font(FontSetting)

    init?(rawValue: String) {
        let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              trimmed.utf8.count <= FontSetting.maxRawUTF8Bytes,
              !trimmed.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
        else {
            return nil
        }
        switch trimmed.lowercased() {
        case "body", "same", "same_as_body", "inherit":
            self = .sameAsBody
        default:
            guard let setting = FontSetting(rawValue: trimmed) else { return nil }
            self = .font(setting)
        }
    }

    var rawValue: String {
        switch self {
        case .sameAsBody: return "body"
        case .font(let setting): return setting.rawValue
        }
    }

    var displayName: String {
        switch self {
        case .sameAsBody: return "Same as Body"
        case .font(let setting): return setting.displayName
        }
    }

    func resolved(with bodyFont: FontSetting) -> FontSetting {
        switch self {
        case .sameAsBody: return bodyFont
        case .font(let setting): return setting
        }
    }
}

extension HeadingFontSetting: Codable {
    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        guard let parsed = HeadingFontSetting(rawValue: raw) else {
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Invalid HeadingFontSetting value"
            )
        }
        self = parsed
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

enum FontSizeSetting: String, CaseIterable, Equatable, Hashable, Sendable, Identifiable {
    case extraSmall = "xs"
    case small = "small"
    case `default` = "default"
    case large = "large"
    case extraLarge = "xl"
    case extraExtraLarge = "xxl"

    var id: String { rawValue }

    init?(rawValue: String) {
        let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch trimmed {
        case "xs", "extra_small", "extra-small":
            self = .extraSmall
        case "s", "small":
            self = .small
        case "m", "medium", "default", "normal":
            self = .default
        case "l", "large":
            self = .large
        case "xl", "extra_large", "extra-large":
            self = .extraLarge
        case "xxl", "extra_extra_large", "extra-extra-large", "huge":
            self = .extraExtraLarge
        default:
            return nil
        }
    }

    var displayName: String {
        switch self {
        case .extraSmall: return "Extra Small"
        case .small: return "Small"
        case .default: return "Default"
        case .large: return "Large"
        case .extraLarge: return "Extra Large"
        case .extraExtraLarge: return "Huge"
        }
    }

    var scaleFactor: CGFloat {
        switch self {
        case .extraSmall: return 0.82
        case .small: return 0.90
        case .default: return 1.00
        case .large: return 1.12
        case .extraLarge: return 1.25
        case .extraExtraLarge: return 1.40
        }
    }
}

extension FontSizeSetting: Codable {
    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        guard let parsed = FontSizeSetting(rawValue: raw) else {
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Invalid FontSizeSetting value"
            )
        }
        self = parsed
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

struct AppearanceSettings: Equatable, Hashable, Sendable {
    var bodyFont: FontSetting = .default
    var headingFont: HeadingFontSetting = .sameAsBody
    var fontSize: FontSizeSetting = .default

    static let `default` = AppearanceSettings()

    var effectiveHeadingFont: FontSetting {
        headingFont.resolved(with: bodyFont)
    }
}

enum FolderSortField: String, CaseIterable, Codable, Equatable, Hashable, Sendable, Identifiable {
    case alphabetical = "alphabetical"
    case createdAt = "created_at"
    case updatedAt = "updated_at"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .alphabetical: return "Alphabetical"
        case .createdAt: return "Creation Time"
        case .updatedAt: return "Last Changed"
        }
    }

    var shortName: String {
        switch self {
        case .alphabetical: return "Name"
        case .createdAt: return "Created"
        case .updatedAt: return "Changed"
        }
    }

    var systemImage: String {
        switch self {
        case .alphabetical: return "textformat.abc"
        case .createdAt: return "calendar"
        case .updatedAt: return "clock.arrow.circlepath"
        }
    }

    var defaultDirection: FolderSortDirection {
        switch self {
        case .alphabetical: return .ascending
        case .createdAt, .updatedAt: return .descending
        }
    }

    func directionDisplayName(_ direction: FolderSortDirection) -> String {
        switch self {
        case .alphabetical:
            return direction == .ascending ? "A to Z" : "Z to A"
        case .createdAt, .updatedAt:
            return direction == .ascending ? "Oldest First" : "Newest First"
        }
    }
}

enum FolderSortDirection: String, CaseIterable, Codable, Equatable, Hashable, Sendable, Identifiable {
    case ascending = "asc"
    case descending = "desc"

    var id: String { rawValue }

    var systemImage: String {
        switch self {
        case .ascending: return "arrow.up"
        case .descending: return "arrow.down"
        }
    }
}

struct FolderSortKey: Equatable, Hashable, Sendable {
    let title: String
    let createdAt: Date?
    let updatedAt: Date?
    let tieBreaker: String
}

enum FolderCollapseWindow: String, CaseIterable, Codable, Equatable, Hashable, Sendable, Identifiable {
    case oneHour = "1h"
    case oneDay = "24h"
    case oneWeek = "7d"
    case never = "never"

    static let `default`: FolderCollapseWindow = .oneHour

    var id: String { rawValue }

    init?(rawValue: String) {
        let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch trimmed {
        case "1h", "hour", "one_hour":
            self = .oneHour
        case "24h", "1d", "day", "one_day":
            self = .oneDay
        case "7d", "1w", "week", "one_week":
            self = .oneWeek
        case "never", "off", "none":
            self = .never
        default:
            return nil
        }
    }

    var displayName: String {
        switch self {
        case .oneHour: return "After 1 Hour"
        case .oneDay: return "After 1 Day"
        case .oneWeek: return "After 1 Week"
        case .never: return "Never"
        }
    }

    var shortName: String {
        switch self {
        case .oneHour: return "1h"
        case .oneDay: return "1d"
        case .oneWeek: return "7d"
        case .never: return "Never"
        }
    }

    /// Time interval before an inactive sibling collapses, or `nil` when `.never`.
    var timeInterval: TimeInterval? {
        switch self {
        case .oneHour: return 3600
        case .oneDay: return 24 * 3600
        case .oneWeek: return 7 * 24 * 3600
        case .never: return nil
        }
    }
}

struct FolderSortSetting: Equatable, Hashable, Sendable {
    var field: FolderSortField
    var direction: FolderSortDirection

    static let `default` = FolderSortSetting(field: .alphabetical, direction: .ascending)

    init(field: FolderSortField, direction: FolderSortDirection) {
        self.field = field
        self.direction = direction
    }

    init?(rawValue: String) {
        let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty else { return nil }
        let isDescending = trimmed.hasPrefix("-")
        let key = isDescending ? String(trimmed.dropFirst()) : trimmed
        let field: FolderSortField
        switch key {
        case "alphabetical", "title", "name":
            field = .alphabetical
        case "created_at", "createdat", "created":
            field = .createdAt
        case "updated_at", "updatedat", "updated", "modified", "changed":
            field = .updatedAt
        default:
            return nil
        }
        self.field = field
        self.direction = isDescending ? .descending : .ascending
    }

    var rawValue: String {
        direction == .descending ? "-\(field.rawValue)" : field.rawValue
    }

    var shortSummary: String {
        switch field {
        case .alphabetical:
            return direction == .ascending ? "A–Z" : "Z–A"
        case .createdAt:
            return direction == .ascending ? "Created ↑" : "Created ↓"
        case .updatedAt:
            return direction == .ascending ? "Changed ↑" : "Changed ↓"
        }
    }

    var accessibilityDescription: String {
        "\(field.displayName), \(field.directionDisplayName(direction))"
    }

    func isOrderedBefore(_ lhs: FolderSortKey, _ rhs: FolderSortKey) -> Bool {
        switch field {
        case .alphabetical:
            let titleOrder = lhs.title.localizedStandardCompare(rhs.title)
            if titleOrder != .orderedSame {
                return direction == .ascending ? (titleOrder == .orderedAscending) : (titleOrder == .orderedDescending)
            }
            let pathOrder = lhs.tieBreaker.localizedCaseInsensitiveCompare(rhs.tieBreaker)
            return direction == .ascending ? (pathOrder == .orderedAscending) : (pathOrder == .orderedDescending)

        case .createdAt:
            let lDate = lhs.createdAt ?? lhs.updatedAt
            let rDate = rhs.createdAt ?? rhs.updatedAt
            if let result = compareDates(lDate, rDate) {
                return result
            }
            return tieBreakByTitle(lhs, rhs)

        case .updatedAt:
            if let result = compareDates(lhs.updatedAt, rhs.updatedAt) {
                return result
            }
            return tieBreakByTitle(lhs, rhs)
        }
    }

    private func compareDates(_ lhs: Date?, _ rhs: Date?) -> Bool? {
        switch (lhs, rhs) {
        case let (l?, r?) where l != r:
            return direction == .ascending ? (l < r) : (l > r)
        case (_?, nil):
            return true
        case (nil, _?):
            return false
        default:
            return nil
        }
    }

    private func tieBreakByTitle(_ lhs: FolderSortKey, _ rhs: FolderSortKey) -> Bool {
        let titleOrder = lhs.title.localizedStandardCompare(rhs.title)
        if titleOrder != .orderedSame {
            return titleOrder == .orderedAscending
        }
        return lhs.tieBreaker.localizedCaseInsensitiveCompare(rhs.tieBreaker) == .orderedAscending
    }
}

extension FontSetting: Codable {
    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        guard let parsed = FontSetting(rawValue: raw) else {
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Invalid FontSetting value"
            )
        }
        self = parsed
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

enum SettingsJSONValue: Equatable, Sendable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([SettingsJSONValue])
    case object([String: SettingsJSONValue])
}

extension SettingsJSONValue: Codable {
    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let b = try? container.decode(Bool.self) {
            self = .bool(b)
        } else if let n = try? container.decode(Double.self) {
            self = .number(n)
        } else if let s = try? container.decode(String.self) {
            self = .string(s)
        } else if let a = try? container.decode([SettingsJSONValue].self) {
            self = .array(a)
        } else if let o = try? container.decode([String: SettingsJSONValue].self) {
            self = .object(o)
        } else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unsupported JSON value")
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null: try container.encodeNil()
        case .bool(let b): try container.encode(b)
        case .number(let n): try container.encode(n)
        case .string(let s): try container.encode(s)
        case .array(let a): try container.encode(a)
        case .object(let o): try container.encode(o)
        }
    }
}

/// Extensible per-scope JSON settings container that preserves unknown and reserved keys
/// (such as `auto_hide_properties` and future path-scoped `members`) across round-trips.
struct SettingsNode: Equatable, Sendable {
    var raw: [String: SettingsJSONValue]

    init(raw: [String: SettingsJSONValue] = [:]) {
        self.raw = raw
    }

    var isEmpty: Bool { raw.isEmpty }

    private func appearanceString(forKey key: String) -> String? {
        guard case .object(let appearance) = raw["appearance"],
              case .string(let value) = appearance[key]
        else {
            return nil
        }
        return value
    }

    private mutating func setAppearanceString(_ newValue: String?, forKey key: String) {
        var appearance: [String: SettingsJSONValue]
        if case .object(let existing) = raw["appearance"] {
            appearance = existing
        } else {
            appearance = [:]
        }
        if let newValue {
            appearance[key] = .string(newValue)
        } else {
            appearance.removeValue(forKey: key)
        }
        if appearance.isEmpty {
            raw.removeValue(forKey: "appearance")
        } else {
            raw["appearance"] = .object(appearance)
        }
    }

    var appearanceFont: FontSetting? {
        get { appearanceString(forKey: "font").flatMap(FontSetting.init(rawValue:)) }
        set { setAppearanceString(newValue?.rawValue, forKey: "font") }
    }

    var appearanceHeadingFont: HeadingFontSetting? {
        get { appearanceString(forKey: "heading_font").flatMap(HeadingFontSetting.init(rawValue:)) }
        set { setAppearanceString(newValue?.rawValue, forKey: "heading_font") }
    }

    var appearanceFontSize: FontSizeSetting? {
        get { appearanceString(forKey: "font_size").flatMap(FontSizeSetting.init(rawValue:)) }
        set { setAppearanceString(newValue?.rawValue, forKey: "font_size") }
    }

    var hasAppearanceOverrides: Bool {
        appearanceFont != nil || appearanceHeadingFont != nil || appearanceFontSize != nil
    }

    var isHidden: Bool? {
        get {
            if case .bool(let flag) = raw["hidden"] {
                return flag
            }
            return nil
        }
        set {
            if let newValue {
                raw["hidden"] = .bool(newValue)
            } else {
                raw.removeValue(forKey: "hidden")
            }
        }
    }

    var folderSort: FolderSortSetting? {
        get {
            if case .string(let rawSort) = raw["sort"] {
                return FolderSortSetting(rawValue: rawSort)
            }
            return nil
        }
        set {
            if let newValue {
                raw["sort"] = .string(newValue.rawValue)
            } else {
                raw.removeValue(forKey: "sort")
            }
        }
    }

    var folderCollapseWindow: FolderCollapseWindow? {
        get {
            if case .string(let rawWindow) = raw["collapse_after"] {
                return FolderCollapseWindow(rawValue: rawWindow)
            }
            return nil
        }
        set {
            if let newValue {
                raw["collapse_after"] = .string(newValue.rawValue)
            } else {
                raw.removeValue(forKey: "collapse_after")
            }
        }
    }

    var defaultViewsSeeded: Bool {
        get {
            if case .bool(let flag) = raw["default_views_seeded"] {
                return flag
            }
            return false
        }
        set {
            raw["default_views_seeded"] = .bool(newValue)
        }
    }

    /// Personal sidebar pins keyed by member ID (`<uuid>` or `"local"`), stored in root `.settings.json`
    /// so each member's pins sync across their own devices without affecting other household members.
    var pinnedPathsByPerson: [String: [String]] {
        get {
            guard case .object(let dict) = raw["pinned_by_person"] else { return [:] }
            var result: [String: [String]] = [:]
            for (personKey, value) in dict {
                guard case .array(let items) = value else { continue }
                result[personKey] = items.compactMap { item in
                    if case .string(let path) = item { return path }
                    return nil
                }
            }
            return result
        }
        set {
            var dict: [String: SettingsJSONValue] = [:]
            for (personKey, paths) in newValue {
                dict[personKey] = .array(paths.map { .string($0) })
            }
            raw["pinned_by_person"] = .object(dict)
        }
    }

    var childrenMap: [String: SettingsNode] {
        guard case .object(let children) = raw["children"] else { return [:] }
        var result: [String: SettingsNode] = [:]
        for (key, value) in children {
            if case .object(let childObj) = value {
                result[key] = SettingsNode(raw: childObj)
            }
        }
        return result
    }

    func child(named stem: String) -> SettingsNode? {
        guard case .object(let children) = raw["children"] else { return nil }
        let target = stem.lowercased()
        for (key, value) in children where key.lowercased() == target {
            if case .object(let childObj) = value {
                return SettingsNode(raw: childObj)
            }
        }
        return nil
    }

    mutating func setChild(_ node: SettingsNode?, named stem: String) {
        var children: [String: SettingsJSONValue]
        if case .object(let existing) = raw["children"] {
            children = existing
        } else {
            children = [:]
        }
        let target = stem.lowercased()
        let existingKey = children.keys.first { $0.lowercased() == target }
        if let node, !node.isEmpty {
            let keyToUse = existingKey ?? stem
            children[keyToUse] = .object(node.raw)
        } else if let existingKey {
            children.removeValue(forKey: existingKey)
        }
        if children.isEmpty {
            raw.removeValue(forKey: "children")
        } else {
            raw["children"] = .object(children)
        }
    }

    func jsonString() -> String? {
        guard !isEmpty else { return nil }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(SettingsJSONValue.object(raw)) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func fromJSON(_ string: String) -> SettingsNode? {
        guard let data = string.data(using: .utf8),
              let decoded = try? JSONDecoder().decode(SettingsJSONValue.self, from: data),
              case .object(let map) = decoded
        else {
            return nil
        }
        return SettingsNode(raw: map)
    }
}

extension SettingsNode: Codable {
    init(from decoder: Decoder) throws {
        let value = try SettingsJSONValue(from: decoder)
        guard case .object(let map) = value else {
            throw DecodingError.dataCorrupted(
                .init(codingPath: decoder.codingPath, debugDescription: "Expected JSON object for SettingsNode")
            )
        }
        self.raw = map
    }

    func encode(to encoder: Encoder) throws {
        try SettingsJSONValue.object(raw).encode(to: encoder)
    }
}

struct LocalSettingsDocument: Codable, Equatable, Sendable {
    static let currentSchemaVersion = 1
    static let localGroupKey = "local"

    var schemaVersion: Int
    var app: SettingsNode
    var groupPaths: [String: [String: SettingsNode]]

    init(
        schemaVersion: Int = Self.currentSchemaVersion,
        app: SettingsNode = SettingsNode(),
        groupPaths: [String: [String: SettingsNode]] = [:]
    ) {
        self.schemaVersion = schemaVersion
        self.app = app
        self.groupPaths = groupPaths
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion
        case app
        case groupPaths
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.schemaVersion = try container.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? Self.currentSchemaVersion
        self.app = try container.decodeIfPresent(SettingsNode.self, forKey: .app) ?? SettingsNode()
        self.groupPaths = try container.decodeIfPresent([String: [String: SettingsNode]].self, forKey: .groupPaths) ?? [:]
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(schemaVersion, forKey: .schemaVersion)
        try container.encode(app, forKey: .app)
        try container.encode(groupPaths, forKey: .groupPaths)
    }

    @discardableResult
    mutating func pruneGroup(_ groupID: UUID) -> Bool {
        let target = groupID.uuidString.lowercased()
        let pathKeys = groupPaths.keys.filter { $0.lowercased() == target }
        for key in pathKeys {
            groupPaths.removeValue(forKey: key)
        }
        return !pathKeys.isEmpty
    }
}

struct LocalSettingsStore {
    let storageDirectory: URL
    let fileURL: URL

    init(storageDirectory: URL) {
        self.storageDirectory = storageDirectory
        self.fileURL = storageDirectory.appendingPathComponent("local-settings.json")
    }

    func load() -> LocalSettingsDocument {
        guard let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode(LocalSettingsDocument.self, from: data)
        else {
            return LocalSettingsDocument()
        }
        return decoded
    }

    func save(_ document: LocalSettingsDocument) throws {
        try FileManager.default.createDirectory(
            at: storageDirectory,
            withIntermediateDirectories: true,
            attributes: [.protectionKey: FileProtectionType.complete]
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(document)
        try data.write(to: fileURL, options: [.atomic, .completeFileProtection])
    }
}

enum SettingsWriteScope: String, CaseIterable, Identifiable, Sendable {
    case everyoneInGroup
    case onlyForMe

    var id: String { rawValue }

    var title: String {
        switch self {
        case .everyoneInGroup: return "Everyone in Group"
        case .onlyForMe: return "Only for Me"
        }
    }
}

enum FontSettingSource: Equatable, Sendable {
    case systemDefault
    case sharedPath(String)
    case appPersonal
    case personalPath(String)

    var description: String {
        switch self {
        case .systemDefault:
            return "System Default"
        case .sharedPath(let path):
            return path == "/" ? "Group Root (Shared)" : "\(path) (Shared)"
        case .appPersonal:
            return "App Appearance (Personal)"
        case .personalPath(let path):
            return path == "/" ? "Group Root (Only for Me)" : "\(path) (Only for Me)"
        }
    }
}

struct ResolvedSetting<Value: Equatable & Sendable>: Equatable, Sendable {
    let value: Value
    let source: FontSettingSource
    let inheritedForPersonal: Value
    let inheritedForShared: Value
    let explicitPersonal: Value?
    let explicitShared: Value?
}

typealias ResolvedFont = ResolvedSetting<FontSetting>

struct ResolvedAppearance: Equatable, Sendable {
    let bodyFont: ResolvedSetting<FontSetting>
    let headingFont: ResolvedSetting<HeadingFontSetting>
    let fontSize: ResolvedSetting<FontSizeSetting>

    var effective: AppearanceSettings {
        AppearanceSettings(
            bodyFont: bodyFont.value,
            headingFont: headingFont.value,
            fontSize: fontSize.value
        )
    }
}

struct SettingsPathTarget: Equatable, Sendable {
    let scopePath: String
    let isDirectory: Bool
    let displayTitle: String
}

enum LayeredSettingsResolver {
    static func normalizePath(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = trimmed
            .split(separator: "/", omittingEmptySubsequences: true)
            .map(String.init)
        guard !parts.isEmpty else { return "/" }
        return "/" + parts.joined(separator: "/")
    }

    /// Maps a workspace note path to its canonical scope path:
    /// - root note -> `/`
    /// - folder index note under `trips/` -> `/trips`
    /// - `trips/athens.md` -> `/trips/athens`
    static func scopePath(forNotePath notePath: String, in catalog: LogicalPathCatalog) -> String {
        let companion = catalog.companionDirectory(forStorage: notePath)
        return normalizePath(companion)
    }

    static func target(
        forNotePath notePath: String,
        title: String? = nil,
        in catalog: LogicalPathCatalog
    ) -> SettingsPathTarget {
        let scope = scopePath(forNotePath: notePath, in: catalog)
        let isDir = scope == "/" || catalog.isFolderReadme(forStorage: notePath)
        let label = title?.trimmingCharacters(in: .whitespacesAndNewlines)
        let displayTitle: String
        if scope == "/" {
            displayTitle = "Group Root (/)"
        } else if let label, !label.isEmpty {
            displayTitle = "\(label) (\(scope))"
        } else {
            displayTitle = scope
        }
        return SettingsPathTarget(scopePath: scope, isDirectory: isDir, displayTitle: displayTitle)
    }

    /// Returns ancestors from shallowest (`"/"`) to deepest (`normalizedPath`).
    static func ancestors(of path: String) -> [String] {
        let normalized = normalizePath(path)
        if normalized == "/" { return ["/"] }
        let parts = normalized.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        var result = ["/"]
        var current = ""
        for part in parts {
            current += "/" + part
            result.append(current)
        }
        return result
    }

    static func parentAndStem(of normalizedPath: String) -> (parentDir: String, stem: String)? {
        let normalized = normalizePath(normalizedPath)
        guard normalized != "/" else { return nil }
        let parts = normalized.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        guard let stem = parts.last else { return nil }
        let parentParts = parts.dropLast()
        let parentDir = parentParts.isEmpty ? "/" : "/" + parentParts.joined(separator: "/")
        return (parentDir, stem)
    }

    // MARK: - Lookup Helpers

    private static func sharedDirectoryNode(
        at normalizedPath: String,
        in shared: [String: SettingsNode]
    ) -> SettingsNode? {
        let targetKey = normalizePath(normalizedPath).lowercased()
        for (key, node) in shared where normalizePath(key).lowercased() == targetKey {
            return node
        }
        return nil
    }

    /// Reads the effective shared value configured at `normalizedPath`, checking:
    /// 1. `<normalizedPath>/.settings.json` root
    /// 2. `<parentDir>/.settings.json` → `children[stem]`
    static func explicitSharedValue<Value>(
        keyPath: KeyPath<SettingsNode, Value?>,
        at normalizedPath: String,
        in shared: [String: SettingsNode]
    ) -> Value? {
        let normalized = normalizePath(normalizedPath)
        if let dirValue = sharedDirectoryNode(at: normalized, in: shared)?[keyPath: keyPath] {
            return dirValue
        }
        if let (parentDir, stem) = parentAndStem(of: normalized),
           let childValue = sharedDirectoryNode(at: parentDir, in: shared)?.child(named: stem)?[keyPath: keyPath]
        {
            return childValue
        }
        return nil
    }

    static func explicitPersonalValue<Value>(
        keyPath: KeyPath<SettingsNode, Value?>,
        groupKey: String,
        at normalizedPath: String,
        in local: LocalSettingsDocument
    ) -> Value? {
        guard let groupMap = local.groupPaths[groupKey] else { return nil }
        let targetKey = normalizePath(normalizedPath).lowercased()
        for (key, node) in groupMap where normalizePath(key).lowercased() == targetKey {
            return node[keyPath: keyPath]
        }
        return nil
    }

    static func explicitSharedFont(
        at normalizedPath: String,
        in shared: [String: SettingsNode]
    ) -> FontSetting? {
        explicitSharedValue(keyPath: \.appearanceFont, at: normalizedPath, in: shared)
    }

    static func explicitPersonalFont(
        groupKey: String,
        at normalizedPath: String,
        in local: LocalSettingsDocument
    ) -> FontSetting? {
        explicitPersonalValue(keyPath: \.appearanceFont, groupKey: groupKey, at: normalizedPath, in: local)
    }

    // MARK: - Resolution

    static func resolve<Value: Equatable & Sendable>(
        keyPath: KeyPath<SettingsNode, Value?>,
        defaultValue: Value,
        groupKey: String,
        path: String,
        local: LocalSettingsDocument,
        shared: [String: SettingsNode]
    ) -> ResolvedSetting<Value> {
        let normalized = normalizePath(path)
        let explicitPersonal = explicitPersonalValue(keyPath: keyPath, groupKey: groupKey, at: normalized, in: local)
        let explicitShared = explicitSharedValue(keyPath: keyPath, at: normalized, in: shared)

        let (value, source) = resolveEffective(
            keyPath: keyPath,
            defaultValue: defaultValue,
            groupKey: groupKey,
            normalizedPath: normalized,
            local: local,
            shared: shared,
            skipPersonalAtLeaf: false
        )
        let (inheritedForPersonal, _) = resolveEffective(
            keyPath: keyPath,
            defaultValue: defaultValue,
            groupKey: groupKey,
            normalizedPath: normalized,
            local: local,
            shared: shared,
            skipPersonalAtLeaf: true
        )
        let inheritedForShared = resolveSharedOnly(
            keyPath: keyPath,
            defaultValue: defaultValue,
            normalizedPath: normalized,
            shared: shared,
            skipSharedAtLeaf: true
        )

        return ResolvedSetting(
            value: value,
            source: source,
            inheritedForPersonal: inheritedForPersonal,
            inheritedForShared: inheritedForShared,
            explicitPersonal: explicitPersonal,
            explicitShared: explicitShared
        )
    }

    static func resolveAppearance(
        groupKey: String,
        path: String,
        local: LocalSettingsDocument,
        shared: [String: SettingsNode]
    ) -> ResolvedAppearance {
        ResolvedAppearance(
            bodyFont: resolveFont(groupKey: groupKey, path: path, local: local, shared: shared),
            headingFont: resolveHeadingFont(groupKey: groupKey, path: path, local: local, shared: shared),
            fontSize: resolveFontSize(groupKey: groupKey, path: path, local: local, shared: shared)
        )
    }

    static func resolveFont(
        groupKey: String,
        path: String,
        local: LocalSettingsDocument,
        shared: [String: SettingsNode]
    ) -> ResolvedFont {
        resolve(keyPath: \.appearanceFont, defaultValue: .default, groupKey: groupKey, path: path, local: local, shared: shared)
    }

    static func resolveHeadingFont(
        groupKey: String,
        path: String,
        local: LocalSettingsDocument,
        shared: [String: SettingsNode]
    ) -> ResolvedSetting<HeadingFontSetting> {
        resolve(keyPath: \.appearanceHeadingFont, defaultValue: .sameAsBody, groupKey: groupKey, path: path, local: local, shared: shared)
    }

    static func resolveFontSize(
        groupKey: String,
        path: String,
        local: LocalSettingsDocument,
        shared: [String: SettingsNode]
    ) -> ResolvedSetting<FontSizeSetting> {
        resolve(keyPath: \.appearanceFontSize, defaultValue: .default, groupKey: groupKey, path: path, local: local, shared: shared)
    }

    private static func resolveEffective<Value: Equatable>(
        keyPath: KeyPath<SettingsNode, Value?>,
        defaultValue: Value,
        groupKey: String,
        normalizedPath: String,
        local: LocalSettingsDocument,
        shared: [String: SettingsNode],
        skipPersonalAtLeaf: Bool
    ) -> (Value, FontSettingSource) {
        let chain = ancestors(of: normalizedPath)
        // Walk deepest-first for non-root paths (depth >= 1). Page/path settings are strictly group-level (shared).
        for index in stride(from: chain.count - 1, through: 1, by: -1) {
            let current = chain[index]
            if let sharedVal = explicitSharedValue(keyPath: keyPath, at: current, in: shared) {
                return (sharedVal, .sharedPath(current))
            }
        }
        // Depth 0 ("/"): shared group root > app-level personal default (when non-default) > system default.
        if let rootShared = explicitSharedValue(keyPath: keyPath, at: "/", in: shared) {
            return (rootShared, .sharedPath("/"))
        }
        if let appVal = local.app[keyPath: keyPath], appVal != defaultValue {
            return (appVal, .appPersonal)
        }
        return (defaultValue, .systemDefault)
    }

    private static func resolveSharedOnly<Value>(
        keyPath: KeyPath<SettingsNode, Value?>,
        defaultValue: Value,
        normalizedPath: String,
        shared: [String: SettingsNode],
        skipSharedAtLeaf: Bool
    ) -> Value {
        let chain = ancestors(of: normalizedPath)
        for index in stride(from: chain.count - 1, through: 0, by: -1) {
            if skipSharedAtLeaf && index == chain.count - 1 { continue }
            if let sharedVal = explicitSharedValue(keyPath: keyPath, at: chain[index], in: shared) {
                return sharedVal
            }
        }
        return defaultValue
    }

    // MARK: - Auto-Pruning Mutations

    static func setAppValue<Value: Equatable>(
        _ value: Value,
        keyPath: WritableKeyPath<SettingsNode, Value?>,
        defaultValue: Value,
        in local: inout LocalSettingsDocument
    ) {
        local.app[keyPath: keyPath] = (value == defaultValue) ? nil : value
    }

    /// Updates app-level font. Setting `.default` removes `appearance.font` from `local.app`.
    static func setAppFont(_ font: FontSetting, in local: inout LocalSettingsDocument) {
        setAppValue(font, keyPath: \.appearanceFont, defaultValue: .default, in: &local)
    }

    static func setAppHeadingFont(_ font: HeadingFontSetting, in local: inout LocalSettingsDocument) {
        setAppValue(font, keyPath: \.appearanceHeadingFont, defaultValue: .sameAsBody, in: &local)
    }

    static func setAppFontSize(_ size: FontSizeSetting, in local: inout LocalSettingsDocument) {
        setAppValue(size, keyPath: \.appearanceFontSize, defaultValue: .default, in: &local)
    }

    static func setPersonalPathValue<Value: Equatable & Sendable>(
        _ value: Value,
        keyPath: WritableKeyPath<SettingsNode, Value?>,
        defaultValue: Value,
        groupKey: String,
        path: String,
        local: inout LocalSettingsDocument,
        shared: [String: SettingsNode]
    ) {
        let normalized = normalizePath(path)
        let resolved = resolve(
            keyPath: keyPath,
            defaultValue: defaultValue,
            groupKey: groupKey,
            path: normalized,
            local: local,
            shared: shared
        )
        let shouldPrune = (value == resolved.inheritedForPersonal)

        var groupMap = local.groupPaths[groupKey] ?? [:]
        let targetKey = normalized.lowercased()
        let existingKey = groupMap.keys.first { normalizePath($0).lowercased() == targetKey }
        let storageKey = existingKey ?? normalized
        var node = existingKey.flatMap { groupMap[$0] } ?? SettingsNode()

        node[keyPath: keyPath] = shouldPrune ? nil : value

        if node.isEmpty {
            if let existingKey {
                groupMap.removeValue(forKey: existingKey)
            }
        } else {
            groupMap[storageKey] = node
        }

        if groupMap.isEmpty {
            local.groupPaths.removeValue(forKey: groupKey)
        } else {
            local.groupPaths[groupKey] = groupMap
        }
    }

    /// Updates personal font for `(groupKey, path)`.
    /// If `font == resolved.inheritedForPersonal`, removes the override and prunes empty containers.
    static func setPersonalPathFont(
        _ font: FontSetting,
        groupKey: String,
        path: String,
        local: inout LocalSettingsDocument,
        shared: [String: SettingsNode]
    ) {
        setPersonalPathValue(
            font,
            keyPath: \.appearanceFont,
            defaultValue: .default,
            groupKey: groupKey,
            path: path,
            local: &local,
            shared: shared
        )
    }

    static func setPersonalPathHeadingFont(
        _ font: HeadingFontSetting,
        groupKey: String,
        path: String,
        local: inout LocalSettingsDocument,
        shared: [String: SettingsNode]
    ) {
        setPersonalPathValue(
            font,
            keyPath: \.appearanceHeadingFont,
            defaultValue: .sameAsBody,
            groupKey: groupKey,
            path: path,
            local: &local,
            shared: shared
        )
    }

    static func setPersonalPathFontSize(
        _ size: FontSizeSetting,
        groupKey: String,
        path: String,
        local: inout LocalSettingsDocument,
        shared: [String: SettingsNode]
    ) {
        setPersonalPathValue(
            size,
            keyPath: \.appearanceFontSize,
            defaultValue: .default,
            groupKey: groupKey,
            path: path,
            local: &local,
            shared: shared
        )
    }

    /// Computes the directory path and next `SettingsNode?` to persist for a shared path appearance edit.
    /// - For directory targets (`/` or folder index notes), writes to `<dir>/.settings.json` root.
    /// - For named-page targets (`trips/athens.md`), writes to `/trips/.settings.json` → `children["athens"]`
    ///   (unless `/trips/athens/.settings.json` already exists on disk/CRDT), avoiding phantom empty folders.
    /// - Preserves unknown/reserved keys and returns `node = nil` when the resulting directory node is empty.
    static func updatedSharedDirectoryNode<Value: Equatable & Sendable>(
        _ value: Value,
        keyPath: WritableKeyPath<SettingsNode, Value?>,
        defaultValue: Value,
        target: SettingsPathTarget,
        shared: [String: SettingsNode]
    ) -> (directoryPath: String, node: SettingsNode?) {
        let normalized = normalizePath(target.scopePath)
        let inherited = resolveSharedOnly(
            keyPath: keyPath,
            defaultValue: defaultValue,
            normalizedPath: normalized,
            shared: shared,
            skipSharedAtLeaf: true
        )
        let shouldPrune = (value == inherited)

        let existingDirKey = shared.keys.first { normalizePath($0).lowercased() == normalized.lowercased() }
        let writeToOwnDirectory = target.isDirectory || normalized == "/" || existingDirKey != nil

        if writeToOwnDirectory {
            let dirPath = existingDirKey ?? normalized
            var node = existingDirKey.flatMap { shared[$0] } ?? SettingsNode()
            node[keyPath: keyPath] = shouldPrune ? nil : value
            return (dirPath, node.isEmpty ? nil : node)
        }

        // Write into containing directory's `.settings.json` under `children[stem]`.
        guard let (parentDir, stem) = parentAndStem(of: normalized) else {
            let dirPath = existingDirKey ?? "/"
            var node = existingDirKey.flatMap { shared[$0] } ?? SettingsNode()
            node[keyPath: keyPath] = shouldPrune ? nil : value
            return (dirPath, node.isEmpty ? nil : node)
        }
        let existingParentKey = shared.keys.first { normalizePath($0).lowercased() == parentDir.lowercased() }
        let dirPath = existingParentKey ?? parentDir
        var parentNode = existingParentKey.flatMap { shared[$0] } ?? SettingsNode()
        var childNode = parentNode.child(named: stem) ?? SettingsNode()
        childNode[keyPath: keyPath] = shouldPrune ? nil : value
        parentNode.setChild(childNode.isEmpty ? nil : childNode, named: stem)
        return (dirPath, parentNode.isEmpty ? nil : parentNode)
    }

    static func updatedSharedDirectoryNodeForFont(
        _ font: FontSetting,
        target: SettingsPathTarget,
        shared: [String: SettingsNode]
    ) -> (directoryPath: String, node: SettingsNode?) {
        updatedSharedDirectoryNode(font, keyPath: \.appearanceFont, defaultValue: .default, target: target, shared: shared)
    }

    static func updatedSharedDirectoryNodeForHeadingFont(
        _ font: HeadingFontSetting,
        target: SettingsPathTarget,
        shared: [String: SettingsNode]
    ) -> (directoryPath: String, node: SettingsNode?) {
        updatedSharedDirectoryNode(font, keyPath: \.appearanceHeadingFont, defaultValue: .sameAsBody, target: target, shared: shared)
    }

    static func updatedSharedDirectoryNodeForFontSize(
        _ size: FontSizeSetting,
        target: SettingsPathTarget,
        shared: [String: SettingsNode]
    ) -> (directoryPath: String, node: SettingsNode?) {
        updatedSharedDirectoryNode(size, keyPath: \.appearanceFontSize, defaultValue: .default, target: target, shared: shared)
    }

    /// Reads the root `.settings.json` node using `"/"` (or any normalized root key).
    static func rootSharedNode(in shared: [String: SettingsNode]) -> (key: String, node: SettingsNode) {
        if let existingKey = shared.keys.first(where: { normalizePath($0) == "/" }),
           let existing = shared[existingKey] {
            return (existingKey, existing)
        }
        return ("/", SettingsNode())
    }

    /// Returns the personal pinned note/view paths for `personKey`, or `nil` if never initialized.
    static func pinnedPaths(for personKey: String, in shared: [String: SettingsNode]) -> [String]? {
        let root = rootSharedNode(in: shared).node
        return root.pinnedPathsByPerson[personKey]
    }

    /// Updates `pinned_by_person[personKey]` in root `.settings.json` while preserving all other keys and members.
    static func updatedRootNodeForPinnedPaths(
        _ paths: [String],
        personKey: String,
        shared: [String: SettingsNode]
    ) -> (directoryPath: String, node: SettingsNode) {
        let (key, existing) = rootSharedNode(in: shared)
        var node = existing
        var map = node.pinnedPathsByPerson
        map[personKey] = paths
        node.pinnedPathsByPerson = map
        return (key, node)
    }

    static func updatedRootNodeMarkingDefaultViewsSeeded(
        shared: [String: SettingsNode]
    ) -> (directoryPath: String, node: SettingsNode) {
        let (key, existing) = rootSharedNode(in: shared)
        var node = existing
        node.defaultViewsSeeded = true
        return (key, node)
    }

    // MARK: - Hidden Paths

    struct HiddenPathOverride: Equatable, Identifiable, Sendable {
        let scopePath: String
        let isSharedHidden: Bool
        let isPersonalHidden: Bool

        var id: String { scopePath }
    }

    fileprivate static func collectNodeValues<Value>(
        groupKey: String,
        local: LocalSettingsDocument,
        shared: [String: SettingsNode],
        includeRoot: Bool,
        extract: (SettingsNode) -> Value?
    ) -> (shared: [String: Value], personal: [String: Value]) {
        var sValues: [String: Value] = [:]
        // Populate parent `children[stem]` entries first, then directory-level root entries so
        // directory-level settings always override parent `children[stem]` (matching `explicitSharedValue`
        // regardless of Swift Dictionary iteration order).
        for (dirPath, node) in shared {
            let normDir = normalizePath(dirPath)
            for (stem, child) in node.childrenMap {
                if let value = extract(child) {
                    let childPath = normDir == "/" ? "/\(stem)" : "\(normDir)/\(stem)"
                    let normChild = normalizePath(childPath)
                    if includeRoot || normChild != "/" {
                        sValues[normChild.lowercased()] = value
                    }
                }
            }
        }
        for (dirPath, node) in shared {
            let normDir = normalizePath(dirPath)
            if (includeRoot || normDir != "/"), let value = extract(node) {
                sValues[normDir.lowercased()] = value
            }
        }
        var pValues: [String: Value] = [:]
        if let personalMap = local.groupPaths[groupKey] {
            for (path, node) in personalMap {
                let norm = normalizePath(path)
                if (includeRoot || norm != "/"), let value = extract(node) {
                    pValues[norm.lowercased()] = value
                }
            }
        }
        return (sValues, pValues)
    }

    struct HiddenSettingsSignature: Equatable, Sendable {
        let sharedFlags: [String: Bool]
        let personalFlags: [String: Bool]

        init(groupKey: String, local: LocalSettingsDocument, shared: [String: SettingsNode]) {
            let collected = LayeredSettingsResolver.collectNodeValues(
                groupKey: groupKey,
                local: local,
                shared: shared,
                includeRoot: false,
                extract: \.isHidden
            )
            self.sharedFlags = collected.shared
            self.personalFlags = collected.personal
        }

        /// Fast O(depth) hidden check equivalent to `LayeredSettingsResolver.resolveHidden(...).value`
        /// using the already-normalized `sharedFlags` table and `LayeredSettingsResolver.normalizePath(_:)`.
        func isHidden(scopePath: String) -> Bool {
            guard !sharedFlags.isEmpty else { return false }
            let normalized = LayeredSettingsResolver.normalizePath(scopePath)
            let chain = LayeredSettingsResolver.ancestors(of: normalized)
            guard chain.count > 1 else { return false }
            for index in stride(from: chain.count - 1, through: 1, by: -1) {
                if let flag = sharedFlags[chain[index].lowercased()] {
                    return flag
                }
            }
            return false
        }

        var hasAnyHiddenPath: Bool {
            sharedFlags.values.contains(true) || personalFlags.values.contains(true)
        }
    }

    struct FolderSortAndCollapseSignature: Equatable, Sendable {
        struct Entry: Equatable, Sendable {
            let sort: FolderSortSetting?
            let collapse: FolderCollapseWindow?
        }

        let sharedEntries: [String: Entry]
        let personalEntries: [String: Entry]

        init(groupKey: String, local: LocalSettingsDocument, shared: [String: SettingsNode]) {
            let collected = LayeredSettingsResolver.collectNodeValues(
                groupKey: groupKey,
                local: local,
                shared: shared,
                includeRoot: true
            ) { node -> Entry? in
                guard node.folderSort != nil || node.folderCollapseWindow != nil else { return nil }
                return Entry(sort: node.folderSort, collapse: node.folderCollapseWindow)
            }
            self.sharedEntries = collected.shared
            self.personalEntries = collected.personal
        }
    }

    /// Resolves whether `path` is hidden (inherited from non-root ancestor paths).
    /// Group root `"/"` is never hidden.
    static func resolveHidden(
        groupKey: String,
        path: String,
        local: LocalSettingsDocument,
        shared: [String: SettingsNode]
    ) -> ResolvedSetting<Bool> {
        let normalized = normalizePath(path)
        guard normalized != "/" else {
            return ResolvedSetting(
                value: false,
                source: .systemDefault,
                inheritedForPersonal: false,
                inheritedForShared: false,
                explicitPersonal: nil,
                explicitShared: nil
            )
        }

        let explicitPersonal = explicitPersonalValue(keyPath: \.isHidden, groupKey: groupKey, at: normalized, in: local)
        let explicitShared = explicitSharedValue(keyPath: \.isHidden, at: normalized, in: shared)

        let (value, source) = resolveHiddenEffective(
            groupKey: groupKey,
            normalizedPath: normalized,
            local: local,
            shared: shared,
            skipPersonalAtLeaf: false
        )
        let (inheritedForPersonal, _) = resolveHiddenEffective(
            groupKey: groupKey,
            normalizedPath: normalized,
            local: local,
            shared: shared,
            skipPersonalAtLeaf: true
        )
        let inheritedForShared = resolveHiddenSharedOnly(
            normalizedPath: normalized,
            shared: shared,
            skipSharedAtLeaf: true
        )

        return ResolvedSetting(
            value: value,
            source: source,
            inheritedForPersonal: inheritedForPersonal,
            inheritedForShared: inheritedForShared,
            explicitPersonal: explicitPersonal,
            explicitShared: explicitShared
        )
    }

    private static func resolveHiddenEffective(
        groupKey: String,
        normalizedPath: String,
        local: LocalSettingsDocument,
        shared: [String: SettingsNode],
        skipPersonalAtLeaf: Bool
    ) -> (Bool, FontSettingSource) {
        let chain = ancestors(of: normalizedPath)
        guard chain.count > 1 else { return (false, .systemDefault) }
        for index in stride(from: chain.count - 1, through: 1, by: -1) {
            let current = chain[index]
            if let sharedVal = explicitSharedValue(keyPath: \.isHidden, at: current, in: shared) {
                return (sharedVal, .sharedPath(current))
            }
        }
        return (false, .systemDefault)
    }

    private static func resolveHiddenSharedOnly(
        normalizedPath: String,
        shared: [String: SettingsNode],
        skipSharedAtLeaf: Bool
    ) -> Bool {
        let chain = ancestors(of: normalizedPath)
        guard chain.count > 1 else { return false }
        for index in stride(from: chain.count - 1, through: 1, by: -1) {
            if skipSharedAtLeaf && index == chain.count - 1 { continue }
            if let sharedVal = explicitSharedValue(keyPath: \.isHidden, at: chain[index], in: shared) {
                return sharedVal
            }
        }
        return false
    }

    static func setPersonalPathHidden(
        _ hidden: Bool,
        groupKey: String,
        path: String,
        local: inout LocalSettingsDocument,
        shared: [String: SettingsNode]
    ) {
        let normalized = normalizePath(path)
        guard normalized != "/" else { return }
        let resolved = resolveHidden(
            groupKey: groupKey,
            path: normalized,
            local: local,
            shared: shared
        )
        let shouldPrune = (hidden == resolved.inheritedForPersonal)

        var groupMap = local.groupPaths[groupKey] ?? [:]
        let targetKey = normalized.lowercased()
        let existingKey = groupMap.keys.first { normalizePath($0).lowercased() == targetKey }
        let storageKey = existingKey ?? normalized
        var node = existingKey.flatMap { groupMap[$0] } ?? SettingsNode()

        node.isHidden = shouldPrune ? nil : hidden

        if node.isEmpty {
            if let existingKey {
                groupMap.removeValue(forKey: existingKey)
            }
        } else {
            groupMap[storageKey] = node
        }

        if groupMap.isEmpty {
            local.groupPaths.removeValue(forKey: groupKey)
        } else {
            local.groupPaths[groupKey] = groupMap
        }
    }

    static func updatedSharedDirectoryNodeForHidden(
        _ hidden: Bool,
        target: SettingsPathTarget,
        shared: [String: SettingsNode]
    ) -> (directoryPath: String, node: SettingsNode?)? {
        let normalized = normalizePath(target.scopePath)
        guard normalized != "/" else { return nil }
        let inherited = resolveHiddenSharedOnly(
            normalizedPath: normalized,
            shared: shared,
            skipSharedAtLeaf: true
        )
        let shouldPrune = (hidden == inherited)

        let existingDirKey = shared.keys.first { normalizePath($0).lowercased() == normalized.lowercased() }
        let writeToOwnDirectory = target.isDirectory || existingDirKey != nil

        if writeToOwnDirectory {
            let dirPath = existingDirKey ?? normalized
            var node = existingDirKey.flatMap { shared[$0] } ?? SettingsNode()
            node.isHidden = shouldPrune ? nil : hidden
            return (dirPath, node.isEmpty ? nil : node)
        }

        guard let (parentDir, stem) = parentAndStem(of: normalized) else { return nil }
        let existingParentKey = shared.keys.first { normalizePath($0).lowercased() == parentDir.lowercased() }
        let dirPath = existingParentKey ?? parentDir
        var parentNode = existingParentKey.flatMap { shared[$0] } ?? SettingsNode()
        var childNode = parentNode.child(named: stem) ?? SettingsNode()
        childNode.isHidden = shouldPrune ? nil : hidden
        parentNode.setChild(childNode.isEmpty ? nil : childNode, named: stem)
        return (dirPath, parentNode.isEmpty ? nil : parentNode)
    }

    /// Returns all non-root paths explicitly marked hidden (shared or personal) in sorted order.
    static func explicitHiddenPathOverrides(
        groupKey: String,
        local: LocalSettingsDocument,
        shared: [String: SettingsNode]
    ) -> [HiddenPathOverride] {
        var displayByLower: [String: String] = [:]
        var sharedHidden: Set<String> = []

        for (dirPath, node) in shared {
            let normDir = normalizePath(dirPath)
            if normDir != "/", node.isHidden == true {
                let lower = normDir.lowercased()
                displayByLower[lower] = displayByLower[lower] ?? normDir
                sharedHidden.insert(lower)
            }
            for (stem, child) in node.childrenMap where child.isHidden == true {
                let childPath = normDir == "/" ? "/\(stem)" : "\(normDir)/\(stem)"
                let normChild = normalizePath(childPath)
                guard normChild != "/" else { continue }
                let lower = normChild.lowercased()
                displayByLower[lower] = displayByLower[lower] ?? normChild
                sharedHidden.insert(lower)
            }
        }

        return displayByLower
            .sorted { $0.value.localizedCaseInsensitiveCompare($1.value) == .orderedAscending }
            .map { lower, displayPath in
                HiddenPathOverride(
                    scopePath: displayPath,
                    isSharedHidden: sharedHidden.contains(lower),
                    isPersonalHidden: false
                )
            }
    }

    // MARK: - Folder Sort

    /// Resolves the per-folder sort setting for `path` (does not inherit from ancestors;
    /// defaults to alphabetical ascending).
    static func resolveFolderSort(
        groupKey: String,
        path: String,
        local: LocalSettingsDocument,
        shared: [String: SettingsNode]
    ) -> FolderSortSetting {
        let normalized = normalizePath(path)
        if let personal = explicitPersonalValue(keyPath: \.folderSort, groupKey: groupKey, at: normalized, in: local) {
            return personal
        }
        if let sharedVal = explicitSharedValue(keyPath: \.folderSort, at: normalized, in: shared) {
            return sharedVal
        }
        return .default
    }

    static func updatedSharedDirectoryNodeForFolderSort(
        _ sort: FolderSortSetting,
        target: SettingsPathTarget,
        shared: [String: SettingsNode]
    ) -> (directoryPath: String, node: SettingsNode?) {
        updatedSharedDirectoryNodesForFolderSort(sort, target: target, shared: shared).first
            ?? (normalizePath(target.scopePath), nil)
    }

    static func updatedSharedDirectoryNodesForFolderSort(
        _ sort: FolderSortSetting,
        target: SettingsPathTarget,
        shared: [String: SettingsNode]
    ) -> [(directoryPath: String, node: SettingsNode?)] {
        let normalized = normalizePath(target.scopePath)
        let shouldPrune = (sort == .default)

        let existingDirKey = shared.keys.first { normalizePath($0).lowercased() == normalized.lowercased() }
        let writeToOwnDirectory = target.isDirectory || existingDirKey != nil || normalized == "/"

        if writeToOwnDirectory {
            let dirPath = existingDirKey ?? normalized
            var node = existingDirKey.flatMap { shared[$0] } ?? SettingsNode()
            node.folderSort = shouldPrune ? nil : sort
            var updates: [(directoryPath: String, node: SettingsNode?)] = [(dirPath, node.isEmpty ? nil : node)]

            // Also clear any stale parent `children[stem]` override so resetting to default
            // cannot fall back to an older file-backed child entry.
            if let (parentDir, stem) = parentAndStem(of: normalized),
               let existingParentKey = shared.keys.first(where: { normalizePath($0).lowercased() == parentDir.lowercased() }),
               var parentNode = shared[existingParentKey],
               var childNode = parentNode.child(named: stem),
               childNode.folderSort != nil {
                childNode.folderSort = nil
                parentNode.setChild(childNode.isEmpty ? nil : childNode, named: stem)
                updates.append((existingParentKey, parentNode.isEmpty ? nil : parentNode))
            }
            return updates
        }

        guard let (parentDir, stem) = parentAndStem(of: normalized) else {
            var node = shared["/"] ?? SettingsNode()
            node.folderSort = shouldPrune ? nil : sort
            return [("/", node.isEmpty ? nil : node)]
        }
        let existingParentKey = shared.keys.first { normalizePath($0).lowercased() == parentDir.lowercased() }
        let dirPath = existingParentKey ?? parentDir
        var parentNode = existingParentKey.flatMap { shared[$0] } ?? SettingsNode()
        var childNode = parentNode.child(named: stem) ?? SettingsNode()
        childNode.folderSort = shouldPrune ? nil : sort
        parentNode.setChild(childNode.isEmpty ? nil : childNode, named: stem)
        return [(dirPath, parentNode.isEmpty ? nil : parentNode)]
    }

    static func setPersonalPathFolderSort(
        _ sort: FolderSortSetting,
        groupKey: String,
        path: String,
        local: inout LocalSettingsDocument,
        shared: [String: SettingsNode] = [:]
    ) {
        let normalized = normalizePath(path)
        let sharedValue = explicitSharedValue(keyPath: \.folderSort, at: normalized, in: shared) ?? .default
        let shouldPrune = (sort == sharedValue)
        var groupMap = local.groupPaths[groupKey] ?? [:]
        let targetKey = normalized.lowercased()
        let existingKey = groupMap.keys.first { normalizePath($0).lowercased() == targetKey }
        let storageKey = existingKey ?? normalized
        var node = existingKey.flatMap { groupMap[$0] } ?? SettingsNode()
        node.folderSort = shouldPrune ? nil : sort

        if node.isEmpty {
            if let existingKey {
                groupMap.removeValue(forKey: existingKey)
            }
        } else {
            groupMap[storageKey] = node
        }

        if groupMap.isEmpty {
            local.groupPaths.removeValue(forKey: groupKey)
        } else {
            local.groupPaths[groupKey] = groupMap
        }
    }

    // MARK: - Folder Collapse Window

    /// Resolves the per-folder inactivity window before collapsing siblings (non-inheriting;
    /// defaults to 1 hour).
    static func resolveFolderCollapseWindow(
        groupKey: String,
        path: String,
        local: LocalSettingsDocument,
        shared: [String: SettingsNode]
    ) -> FolderCollapseWindow {
        let normalized = normalizePath(path)
        if let personal = explicitPersonalValue(keyPath: \.folderCollapseWindow, groupKey: groupKey, at: normalized, in: local) {
            return personal
        }
        if let sharedVal = explicitSharedValue(keyPath: \.folderCollapseWindow, at: normalized, in: shared) {
            return sharedVal
        }
        return .default
    }

    static func updatedSharedDirectoryNodeForFolderCollapseWindow(
        _ window: FolderCollapseWindow,
        target: SettingsPathTarget,
        shared: [String: SettingsNode]
    ) -> (directoryPath: String, node: SettingsNode?) {
        updatedSharedDirectoryNodesForFolderCollapseWindow(window, target: target, shared: shared).first
            ?? (normalizePath(target.scopePath), nil)
    }

    static func updatedSharedDirectoryNodesForFolderCollapseWindow(
        _ window: FolderCollapseWindow,
        target: SettingsPathTarget,
        shared: [String: SettingsNode]
    ) -> [(directoryPath: String, node: SettingsNode?)] {
        let normalized = normalizePath(target.scopePath)
        let shouldPrune = (window == .default)

        let existingDirKey = shared.keys.first { normalizePath($0).lowercased() == normalized.lowercased() }
        let writeToOwnDirectory = target.isDirectory || existingDirKey != nil || normalized == "/"

        if writeToOwnDirectory {
            let dirPath = existingDirKey ?? normalized
            var node = existingDirKey.flatMap { shared[$0] } ?? SettingsNode()
            node.folderCollapseWindow = shouldPrune ? nil : window
            var updates: [(directoryPath: String, node: SettingsNode?)] = [(dirPath, node.isEmpty ? nil : node)]

            if let (parentDir, stem) = parentAndStem(of: normalized),
               let existingParentKey = shared.keys.first(where: { normalizePath($0).lowercased() == parentDir.lowercased() }),
               var parentNode = shared[existingParentKey],
               var childNode = parentNode.child(named: stem),
               childNode.folderCollapseWindow != nil {
                childNode.folderCollapseWindow = nil
                parentNode.setChild(childNode.isEmpty ? nil : childNode, named: stem)
                updates.append((existingParentKey, parentNode.isEmpty ? nil : parentNode))
            }
            return updates
        }

        guard let (parentDir, stem) = parentAndStem(of: normalized) else {
            var node = shared["/"] ?? SettingsNode()
            node.folderCollapseWindow = shouldPrune ? nil : window
            return [("/", node.isEmpty ? nil : node)]
        }
        let existingParentKey = shared.keys.first { normalizePath($0).lowercased() == parentDir.lowercased() }
        let dirPath = existingParentKey ?? parentDir
        var parentNode = existingParentKey.flatMap { shared[$0] } ?? SettingsNode()
        var childNode = parentNode.child(named: stem) ?? SettingsNode()
        childNode.folderCollapseWindow = shouldPrune ? nil : window
        parentNode.setChild(childNode.isEmpty ? nil : childNode, named: stem)
        return [(dirPath, parentNode.isEmpty ? nil : parentNode)]
    }

    static func setPersonalPathFolderCollapseWindow(
        _ window: FolderCollapseWindow,
        groupKey: String,
        path: String,
        local: inout LocalSettingsDocument,
        shared: [String: SettingsNode] = [:]
    ) {
        let normalized = normalizePath(path)
        let sharedValue = explicitSharedValue(keyPath: \.folderCollapseWindow, at: normalized, in: shared) ?? .default
        let shouldPrune = (window == sharedValue)
        var groupMap = local.groupPaths[groupKey] ?? [:]
        let targetKey = normalized.lowercased()
        let existingKey = groupMap.keys.first { normalizePath($0).lowercased() == targetKey }
        let storageKey = existingKey ?? normalized
        var node = existingKey.flatMap { groupMap[$0] } ?? SettingsNode()
        node.folderCollapseWindow = shouldPrune ? nil : window

        if node.isEmpty {
            if let existingKey {
                groupMap.removeValue(forKey: existingKey)
            }
        } else {
            groupMap[storageKey] = node
        }

        if groupMap.isEmpty {
            local.groupPaths.removeValue(forKey: groupKey)
        } else {
            local.groupPaths[groupKey] = groupMap
        }
    }
}
