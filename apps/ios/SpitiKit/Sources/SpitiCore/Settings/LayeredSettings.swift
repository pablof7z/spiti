import Foundation
import NotesPeer

public enum FontSetting: Equatable, Hashable, Sendable {
    case `default`
    case serif
    case mono
    case custom(String)

    public static let maxRawUTF8Bytes = 128

    public init?(rawValue: String) {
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

    public var rawValue: String {
        switch self {
        case .default: return "default"
        case .serif: return "serif"
        case .mono: return "mono"
        case .custom(let family): return family
        }
    }

    public var displayName: String {
        switch self {
        case .default: return "System Default"
        case .serif: return "Serif"
        case .mono: return "Monospace"
        case .custom(let family): return family
        }
    }

    public static let presets: [FontSetting] = [.default, .serif, .mono]
}

public enum HeadingFontSetting: Equatable, Hashable, Sendable {
    case sameAsBody
    case font(FontSetting)

    public init?(rawValue: String) {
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

    public var rawValue: String {
        switch self {
        case .sameAsBody: return "body"
        case .font(let setting): return setting.rawValue
        }
    }

    public var displayName: String {
        switch self {
        case .sameAsBody: return "Same as Body"
        case .font(let setting): return setting.displayName
        }
    }

    public func resolved(with bodyFont: FontSetting) -> FontSetting {
        switch self {
        case .sameAsBody: return bodyFont
        case .font(let setting): return setting
        }
    }
}

extension HeadingFontSetting: Codable {
    public init(from decoder: Decoder) throws {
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

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

public enum FontSizeSetting: String, CaseIterable, Equatable, Hashable, Sendable, Identifiable {
    case extraSmall = "xs"
    case small = "small"
    case `default` = "default"
    case large = "large"
    case extraLarge = "xl"
    case extraExtraLarge = "xxl"

    public var id: String { rawValue }

    public init?(rawValue: String) {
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

    public var displayName: String {
        switch self {
        case .extraSmall: return "Extra Small"
        case .small: return "Small"
        case .default: return "Default"
        case .large: return "Large"
        case .extraLarge: return "Extra Large"
        case .extraExtraLarge: return "Huge"
        }
    }

    public var scaleFactor: CGFloat {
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
    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        guard let parsed = FontSizeSetting(rawValue: try container.decode(String.self)) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid FontSizeSetting value")
        }
        self = parsed
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

public enum ContentWidthSetting: String, CaseIterable, Equatable, Hashable, Sendable, Identifiable {
    case narrow = "narrow", `default` = "default", wide = "wide", full = "full"

    public var id: String { rawValue }

    public init?(rawValue: String) {
        switch rawValue.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "narrow": self = .narrow
        case "default", "standard", "normal", "medium": self = .default
        case "wide": self = .wide
        case "full", "full_width", "full-width": self = .full
        default: return nil
        }
    }

    public var displayName: String {
        switch self {
        case .narrow: return "Narrow"
        case .default: return "Standard"
        case .wide: return "Wide"
        case .full: return "Full Width"
        }
    }

    public var maxWidth: CGFloat? {
        switch self {
        case .narrow: return 620
        case .default: return 760
        case .wide: return 960
        case .full: return nil
        }
    }

    public var frameMaxWidth: CGFloat { maxWidth ?? .infinity }
}

extension ContentWidthSetting: Codable {
    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        guard let parsed = ContentWidthSetting(rawValue: try container.decode(String.self)) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid ContentWidthSetting value")
        }
        self = parsed
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

public struct AppearanceSettings: Equatable, Hashable, Sendable {
    public var bodyFont: FontSetting = .default
    public var headingFont: HeadingFontSetting = .sameAsBody
    public var fontSize: FontSizeSetting = .default
    public var contentWidth: ContentWidthSetting = .default

    public static let `default` = AppearanceSettings()

    public var effectiveHeadingFont: FontSetting {
        headingFont.resolved(with: bodyFont)
    }

    public init(
        bodyFont: FontSetting = .default,
        headingFont: HeadingFontSetting = .sameAsBody,
        fontSize: FontSizeSetting = .default,
        contentWidth: ContentWidthSetting = .default
    ) {
        self.bodyFont = bodyFont
        self.headingFont = headingFont
        self.fontSize = fontSize
        self.contentWidth = contentWidth
    }
}

public enum FolderCollapseWindow: String, CaseIterable, Codable, Equatable, Hashable, Sendable, Identifiable {
    case oneHour = "1h"
    case oneDay = "24h"
    case oneWeek = "7d"
    case never = "never"

    public static let `default`: FolderCollapseWindow = .oneHour

    public var id: String { rawValue }

    public init?(rawValue: String) {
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

    public var displayName: String {
        switch self {
        case .oneHour: return "After 1 Hour"
        case .oneDay: return "After 1 Day"
        case .oneWeek: return "After 1 Week"
        case .never: return "Never"
        }
    }

    public var shortName: String {
        switch self {
        case .oneHour: return "1h"
        case .oneDay: return "1d"
        case .oneWeek: return "7d"
        case .never: return "Never"
        }
    }

    /// Time interval before an inactive sibling collapses, or `nil` when `.never`.
    public var timeInterval: TimeInterval? {
        switch self {
        case .oneHour: return 3600
        case .oneDay: return 24 * 3600
        case .oneWeek: return 7 * 24 * 3600
        case .never: return nil
        }
    }
}

extension FontSetting: Codable {
    public init(from decoder: Decoder) throws {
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

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

public enum SettingsJSONValue: Equatable, Sendable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([SettingsJSONValue])
    case object([String: SettingsJSONValue])
}

extension SettingsJSONValue: Codable {
    public init(from decoder: Decoder) throws {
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

    public func encode(to encoder: Encoder) throws {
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
public struct SettingsNode: Equatable, Sendable {
    public var raw: [String: SettingsJSONValue]

    public init(raw: [String: SettingsJSONValue] = [:]) {
        self.raw = raw
    }

    public var isEmpty: Bool { raw.isEmpty }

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

    public var appearanceFont: FontSetting? {
        get { appearanceString(forKey: "font").flatMap(FontSetting.init(rawValue:)) }
        set { setAppearanceString(newValue?.rawValue, forKey: "font") }
    }

    public var appearanceHeadingFont: HeadingFontSetting? {
        get { appearanceString(forKey: "heading_font").flatMap(HeadingFontSetting.init(rawValue:)) }
        set { setAppearanceString(newValue?.rawValue, forKey: "heading_font") }
    }

    public var appearanceFontSize: FontSizeSetting? {
        get { appearanceString(forKey: "font_size").flatMap(FontSizeSetting.init(rawValue:)) }
        set { setAppearanceString(newValue?.rawValue, forKey: "font_size") }
    }

    public var appearanceContentWidth: ContentWidthSetting? {
        get { appearanceString(forKey: "content_width").flatMap(ContentWidthSetting.init(rawValue:)) }
        set { setAppearanceString(newValue?.rawValue, forKey: "content_width") }
    }

    public var hasAppearanceOverrides: Bool {
        appearanceFont != nil || appearanceHeadingFont != nil || appearanceFontSize != nil || appearanceContentWidth != nil
    }

    public var isHidden: Bool? {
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

    public var folderSort: SortSpec? {
        get {
            guard let rawSort = raw["sort"] else { return nil }
            return SortSpec(jsonValue: rawSort, strict: false)
        }
        set {
            if let newValue {
                raw["sort"] = newValue.toJSONValue()
            } else {
                raw.removeValue(forKey: "sort")
            }
        }
    }

    public var folderCollapseWindow: FolderCollapseWindow? {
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

    public var defaultViewsSeeded: Bool {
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

    public var childrenMap: [String: SettingsNode] {
        guard case .object(let children) = raw["children"] else { return [:] }
        var result: [String: SettingsNode] = [:]
        for (key, value) in children {
            if case .object(let childObj) = value {
                result[key] = SettingsNode(raw: childObj)
            }
        }
        return result
    }

    public func child(named stem: String) -> SettingsNode? {
        guard case .object(let children) = raw["children"] else { return nil }
        let target = logicalPathComparisonKey(path: stem)
        for (key, value) in children where logicalPathComparisonKey(path: key) == target {
            if case .object(let childObj) = value {
                return SettingsNode(raw: childObj)
            }
        }
        return nil
    }

    public mutating func setChild(_ node: SettingsNode?, named stem: String) {
        var children: [String: SettingsJSONValue]
        if case .object(let existing) = raw["children"] {
            children = existing
        } else {
            children = [:]
        }
        let target = logicalPathComparisonKey(path: stem)
        let existingKey = children.keys.first { logicalPathComparisonKey(path: $0) == target }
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
}

extension SettingsNode: Codable {
    public init(from decoder: Decoder) throws {
        let value = try SettingsJSONValue(from: decoder)
        guard case .object(let map) = value else {
            throw DecodingError.dataCorrupted(
                .init(codingPath: decoder.codingPath, debugDescription: "Expected JSON object for SettingsNode")
            )
        }
        self.raw = map
    }

    public func encode(to encoder: Encoder) throws {
        try SettingsJSONValue.object(raw).encode(to: encoder)
    }
}

public struct LocalSettingsDocument: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 1
    public var schemaVersion: Int
    public var app: SettingsNode

    public init(
        schemaVersion: Int = Self.currentSchemaVersion,
        app: SettingsNode = SettingsNode()
    ) {
        self.schemaVersion = schemaVersion
        self.app = app
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion
        case app
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.schemaVersion = try container.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? Self.currentSchemaVersion
        self.app = try container.decodeIfPresent(SettingsNode.self, forKey: .app) ?? SettingsNode()
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(schemaVersion, forKey: .schemaVersion)
        try container.encode(app, forKey: .app)
    }
}

public enum FontSettingSource: Equatable, Sendable {
    case systemDefault
    case sharedPath(String)
    case appPersonal

    public var description: String {
        switch self {
        case .systemDefault:
            return "System Default"
        case .sharedPath(let path):
            return path == "/" ? "Group Root (Shared)" : "\(path) (Shared)"
        case .appPersonal:
            return "App Appearance (Personal)"
        }
    }
}

public struct ResolvedSetting<Value: Equatable & Sendable>: Equatable, Sendable {
    public let value: Value
    public let source: FontSettingSource
    public let inheritedForShared: Value
    public let explicitShared: Value?

    public init(
        value: Value,
        source: FontSettingSource,
        inheritedForShared: Value,
        explicitShared: Value?
    ) {
        self.value = value
        self.source = source
        self.inheritedForShared = inheritedForShared
        self.explicitShared = explicitShared
    }
}

public typealias ResolvedFont = ResolvedSetting<FontSetting>

public struct ResolvedAppearance: Equatable, Sendable {
    public let bodyFont: ResolvedSetting<FontSetting>
    public let headingFont: ResolvedSetting<HeadingFontSetting>
    public let fontSize: ResolvedSetting<FontSizeSetting>
    public let contentWidth: ResolvedSetting<ContentWidthSetting>

    public var effective: AppearanceSettings {
        AppearanceSettings(
            bodyFont: bodyFont.value,
            headingFont: headingFont.value,
            fontSize: fontSize.value,
            contentWidth: contentWidth.value
        )
    }

    public init(
        bodyFont: ResolvedSetting<FontSetting>,
        headingFont: ResolvedSetting<HeadingFontSetting>,
        fontSize: ResolvedSetting<FontSizeSetting>,
        contentWidth: ResolvedSetting<ContentWidthSetting>
    ) {
        self.bodyFont = bodyFont
        self.headingFont = headingFont
        self.fontSize = fontSize
        self.contentWidth = contentWidth
    }
}

public struct SettingsPathTarget: Equatable, Sendable {
    public let scopePath: String
    public let isDirectory: Bool
    public let displayTitle: String

    public init(
        scopePath: String,
        isDirectory: Bool,
        displayTitle: String
    ) {
        self.scopePath = scopePath
        self.isDirectory = isDirectory
        self.displayTitle = displayTitle
    }
}

public enum LayeredSettingsResolver {
    public static func normalizePath(_ raw: String) -> String {
        let parts = raw.unicodeScalars.split(separator: "/").map(String.init)
        guard !parts.isEmpty else { return "/" }
        return "/" + parts.joined(separator: "/")
    }

    /// Maps a workspace note path to its canonical scope path:
    /// - root note -> `/`
    /// - folder index note under `trips/` -> `/trips`
    /// - `trips/athens.md` -> `/trips/athens`
    public static func scopePath(forNotePath notePath: String, in catalog: LogicalPathCatalog) -> String {
        let companion = catalog.companionDirectory(forStorage: notePath)
        return normalizePath(companion)
    }

    public static func target(
        forNotePath notePath: String,
        title: String? = nil,
        in catalog: LogicalPathCatalog
    ) -> SettingsPathTarget {
        let scope = scopePath(forNotePath: notePath, in: catalog)
        let isDir = scope == "/" || catalog.hasChildren(forStorage: notePath)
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
    public static func ancestors(of path: String) -> [String] {
        let normalized = normalizePath(path)
        if normalized == "/" { return ["/"] }
        let parts = normalized.unicodeScalars.split(separator: "/").map(String.init)
        var result = ["/"]
        var current = ""
        for part in parts {
            current += "/" + part
            result.append(current)
        }
        return result
    }

    public static func parentAndStem(of normalizedPath: String) -> (parentDir: String, stem: String)? {
        let normalized = normalizePath(normalizedPath)
        guard normalized != "/" else { return nil }
        let parts = normalized.unicodeScalars.split(separator: "/").map(String.init)
        guard let stem = parts.last else { return nil }
        let parentParts = parts.dropLast()
        let parentDir = parentParts.isEmpty ? "/" : "/" + parentParts.joined(separator: "/")
        return (parentDir, stem)
    }

    // MARK: - Lookup Helpers

    private static func sharedDirectoryNode(
        at scope: CanonicalLogicalPath,
        in shared: [String: SettingsNode]
    ) -> SettingsNode? {
        shared.first { CanonicalLogicalPath($0.key) == scope }?.value
    }

    /// Reads the directory-level setting first, then the entry under its parent’s children.
    public static func explicitSharedValue<Value>(
        keyPath: KeyPath<SettingsNode, Value?>,
        at scope: CanonicalLogicalPath,
        in shared: [String: SettingsNode]
    ) -> Value? {
        if let dirValue = sharedDirectoryNode(at: scope, in: shared)?[keyPath: keyPath] {
            return dirValue
        }
        guard let parent = scope.ancestors.dropLast().last, let leaf = scope.leaf else { return nil }
        return sharedDirectoryNode(at: parent, in: shared)?.child(named: leaf)?[keyPath: keyPath]
    }

    public static func explicitSharedValue<Value>(
        keyPath: KeyPath<SettingsNode, Value?>,
        at normalizedPath: String,
        in shared: [String: SettingsNode]
    ) -> Value? {
        explicitSharedValue(keyPath: keyPath, at: CanonicalLogicalPath(normalizedPath), in: shared)
    }

    public static func explicitSharedFont(
        at normalizedPath: String,
        in shared: [String: SettingsNode]
    ) -> FontSetting? {
        explicitSharedValue(keyPath: \.appearanceFont, at: normalizedPath, in: shared)
    }

    // MARK: - Resolution

    public static func resolve<Value: Equatable & Sendable>(
        keyPath: KeyPath<SettingsNode, Value?>,
        defaultValue: Value,
        path: String,
        local: LocalSettingsDocument,
        shared: [String: SettingsNode]
    ) -> ResolvedSetting<Value> {
        let normalized = normalizePath(path)
        let explicitShared = explicitSharedValue(keyPath: keyPath, at: normalized, in: shared)

        let (value, source) = resolveEffective(
            keyPath: keyPath,
            defaultValue: defaultValue,
            normalizedPath: normalized,
            local: local,
            shared: shared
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
            inheritedForShared: inheritedForShared,
            explicitShared: explicitShared
        )
    }

    public static func resolveAppearance(
        path: String,
        local: LocalSettingsDocument,
        shared: [String: SettingsNode]
    ) -> ResolvedAppearance {
        ResolvedAppearance(
            bodyFont: resolveFont(path: path, local: local, shared: shared),
            headingFont: resolveHeadingFont(path: path, local: local, shared: shared),
            fontSize: resolveFontSize(path: path, local: local, shared: shared),
            contentWidth: resolveContentWidth(path: path, local: local, shared: shared)
        )
    }

    public static func resolveFont(path: String, local: LocalSettingsDocument, shared: [String: SettingsNode]) -> ResolvedFont {
        resolve(keyPath: \.appearanceFont, defaultValue: .default, path: path, local: local, shared: shared)
    }

    public static func resolveHeadingFont(path: String, local: LocalSettingsDocument, shared: [String: SettingsNode]) -> ResolvedSetting<HeadingFontSetting> {
        resolve(keyPath: \.appearanceHeadingFont, defaultValue: .sameAsBody, path: path, local: local, shared: shared)
    }

    public static func resolveFontSize(path: String, local: LocalSettingsDocument, shared: [String: SettingsNode]) -> ResolvedSetting<FontSizeSetting> {
        resolve(keyPath: \.appearanceFontSize, defaultValue: .default, path: path, local: local, shared: shared)
    }

    public static func resolveContentWidth(path: String, local: LocalSettingsDocument, shared: [String: SettingsNode]) -> ResolvedSetting<ContentWidthSetting> {
        resolve(keyPath: \.appearanceContentWidth, defaultValue: .default, path: path, local: local, shared: shared)
    }

    private static func resolveEffective<Value: Equatable>(
        keyPath: KeyPath<SettingsNode, Value?>,
        defaultValue: Value,
        normalizedPath: String,
        local: LocalSettingsDocument,
        shared: [String: SettingsNode]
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

    public static func setAppValue<Value: Equatable>(
        _ value: Value,
        keyPath: WritableKeyPath<SettingsNode, Value?>,
        defaultValue: Value,
        in local: inout LocalSettingsDocument
    ) {
        local.app[keyPath: keyPath] = (value == defaultValue) ? nil : value
    }

    /// Updates app-level font. Setting `.default` removes `appearance.font` from `local.app`.
    public static func setAppFont(_ font: FontSetting, in local: inout LocalSettingsDocument) {
        setAppValue(font, keyPath: \.appearanceFont, defaultValue: .default, in: &local)
    }

    public static func setAppHeadingFont(_ font: HeadingFontSetting, in local: inout LocalSettingsDocument) {
        setAppValue(font, keyPath: \.appearanceHeadingFont, defaultValue: .sameAsBody, in: &local)
    }

    public static func setAppFontSize(_ size: FontSizeSetting, in local: inout LocalSettingsDocument) {
        setAppValue(size, keyPath: \.appearanceFontSize, defaultValue: .default, in: &local)
    }

    public static func setAppContentWidth(_ width: ContentWidthSetting, in local: inout LocalSettingsDocument) {
        setAppValue(width, keyPath: \.appearanceContentWidth, defaultValue: .default, in: &local)
    }

    /// Computes the directory `.settings.json` updates to persist for a shared path appearance edit.
    /// - For directory targets (`/` or folder index notes), writes to `<dir>/.settings.json` root
    ///   and clears any stale parent `children[stem]` entry for the same key.
    /// - For named-page targets (`trips/athens.md`), writes to `/trips/.settings.json` → `children["athens"]`
    ///   (unless `/trips/athens/.settings.json` already exists on disk/CRDT), avoiding phantom empty folders.
    /// - Preserves unknown/reserved keys and emits `node = nil` when the resulting directory node is empty.
    public static func updatedSharedDirectoryNodes<Value: Equatable & Sendable>(
        _ value: Value,
        keyPath: WritableKeyPath<SettingsNode, Value?>,
        defaultValue: Value,
        target: SettingsPathTarget,
        shared: [String: SettingsNode]
    ) -> [(directoryPath: String, node: SettingsNode?)] {
        let normalized = normalizePath(target.scopePath)
        let inherited = resolveSharedOnly(
            keyPath: keyPath,
            defaultValue: defaultValue,
            normalizedPath: normalized,
            shared: shared,
            skipSharedAtLeaf: true
        )
        let shouldPrune = (value == inherited)
        return updatedSharedDirectoryNodes(
            target: target,
            shared: shared,
            mutate: { $0[keyPath: keyPath] = shouldPrune ? nil : value },
            clearChild: { $0[keyPath: keyPath] = nil },
            isSetInNode: { $0[keyPath: keyPath] != nil }
        )
    }

    public static func updatedSharedDirectoryNodesForFont(
        _ font: FontSetting,
        target: SettingsPathTarget,
        shared: [String: SettingsNode]
    ) -> [(directoryPath: String, node: SettingsNode?)] {
        updatedSharedDirectoryNodes(font, keyPath: \.appearanceFont, defaultValue: .default, target: target, shared: shared)
    }

    public static func updatedSharedDirectoryNodesForHeadingFont(
        _ font: HeadingFontSetting,
        target: SettingsPathTarget,
        shared: [String: SettingsNode]
    ) -> [(directoryPath: String, node: SettingsNode?)] {
        updatedSharedDirectoryNodes(font, keyPath: \.appearanceHeadingFont, defaultValue: .sameAsBody, target: target, shared: shared)
    }

    public static func updatedSharedDirectoryNodesForFontSize(
        _ size: FontSizeSetting,
        target: SettingsPathTarget,
        shared: [String: SettingsNode]
    ) -> [(directoryPath: String, node: SettingsNode?)] {
        updatedSharedDirectoryNodes(size, keyPath: \.appearanceFontSize, defaultValue: .default, target: target, shared: shared)
    }

    public static func updatedSharedDirectoryNodesForContentWidth(
        _ width: ContentWidthSetting,
        target: SettingsPathTarget,
        shared: [String: SettingsNode]
    ) -> [(directoryPath: String, node: SettingsNode?)] {
        updatedSharedDirectoryNodes(width, keyPath: \.appearanceContentWidth, defaultValue: .default, target: target, shared: shared)
    }

    /// Reads the root `.settings.json` node using `"/"` (or any normalized root key).
    public static func rootSharedNode(in shared: [String: SettingsNode]) -> (key: String, node: SettingsNode) {
        if let existingKey = shared.keys.first(where: { normalizePath($0) == "/" }),
           let existing = shared[existingKey] {
            return (existingKey, existing)
        }
        return ("/", SettingsNode())
    }

    /// Returns the personal pinned note/view paths for `personKey`, or `nil` if never initialized.
    public static func updatedRootNodeMarkingDefaultViewsSeeded(
        shared: [String: SettingsNode]
    ) -> (directoryPath: String, node: SettingsNode) {
        let (key, existing) = rootSharedNode(in: shared)
        var node = existing
        node.defaultViewsSeeded = true
        return (key, node)
    }

    // MARK: - Hidden Paths

    public struct HiddenPathOverride: Equatable, Identifiable, Sendable {
        public let scopePath: String
        public let isSharedHidden: Bool

        public var id: String { scopePath }

        public init(
            scopePath: String,
            isSharedHidden: Bool
        ) {
            self.scopePath = scopePath
            self.isSharedHidden = isSharedHidden
        }
    }

    fileprivate static func collectNodeValues<Value>(
        shared: [String: SettingsNode],
        includeRoot: Bool,
        extract: (SettingsNode) -> Value?
    ) -> [String: Value] {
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
        return sValues
    }

    public struct HiddenSettingsSignature: Equatable, Sendable {
        public let sharedFlags: [String: Bool]

        public init(shared: [String: SettingsNode]) {
            self.sharedFlags = LayeredSettingsResolver.collectNodeValues(
                shared: shared,
                includeRoot: false,
                extract: \.isHidden
            )
        }

        /// Fast O(depth) hidden check equivalent to `LayeredSettingsResolver.resolveHidden(...).value`
        /// using the already-normalized `sharedFlags` table and `LayeredSettingsResolver.normalizePath(_:)`.
        public func isHidden(scopePath: String) -> Bool {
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

        public var hasAnyHiddenPath: Bool {
            sharedFlags.values.contains(true)
        }
    }

    public struct FolderSortAndCollapseSignature: Equatable, Sendable {
        public struct Entry: Equatable, Sendable {
            public let sort: SortSpec?
            public let collapse: FolderCollapseWindow?

            public init(
                sort: SortSpec?,
                collapse: FolderCollapseWindow?
            ) {
                self.sort = sort
                self.collapse = collapse
            }
        }

        public let sharedEntries: [String: Entry]

        public init(shared: [String: SettingsNode]) {
            self.sharedEntries = LayeredSettingsResolver.collectNodeValues(
                shared: shared,
                includeRoot: true
            ) { node -> Entry? in
                guard node.folderSort != nil || node.folderCollapseWindow != nil else { return nil }
                return Entry(sort: node.folderSort, collapse: node.folderCollapseWindow)
            }
        }
    }

    /// Resolves whether `path` is hidden (inherited from non-root ancestor paths).
    /// Group root `"/"` is never hidden.
    public static func resolveHidden(
        path: String,
        shared: [String: SettingsNode]
    ) -> ResolvedSetting<Bool> {
        let normalized = normalizePath(path)
        guard normalized != "/" else {
            return ResolvedSetting(
                value: false,
                source: .systemDefault,
                inheritedForShared: false,
                explicitShared: nil
            )
        }

        let explicitShared = explicitSharedValue(keyPath: \.isHidden, at: normalized, in: shared)
        let (value, source) = resolveHiddenEffective(
            normalizedPath: normalized,
            shared: shared
        )
        let inheritedForShared = resolveHiddenSharedOnly(
            normalizedPath: normalized,
            shared: shared,
            skipSharedAtLeaf: true
        )

        return ResolvedSetting(
            value: value,
            source: source,
            inheritedForShared: inheritedForShared,
            explicitShared: explicitShared
        )
    }

    private static func resolveHiddenEffective(
        normalizedPath: String,
        shared: [String: SettingsNode]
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

    public static func updatedSharedDirectoryNodesForHidden(
        _ hidden: Bool,
        target: SettingsPathTarget,
        shared: [String: SettingsNode]
    ) -> [(directoryPath: String, node: SettingsNode?)] {
        let normalized = normalizePath(target.scopePath)
        guard normalized != "/" else { return [] }
        let inherited = resolveHiddenSharedOnly(
            normalizedPath: normalized,
            shared: shared,
            skipSharedAtLeaf: true
        )
        let shouldPrune = (hidden == inherited)
        return updatedSharedDirectoryNodes(
            target: target,
            shared: shared,
            mutate: { $0.isHidden = shouldPrune ? nil : hidden },
            clearChild: { $0.isHidden = nil },
            isSetInNode: { $0.isHidden != nil }
        )
    }

    /// Returns all non-root paths explicitly marked hidden in sorted order.
    public static func explicitHiddenPathOverrides(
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
                    isSharedHidden: sharedHidden.contains(lower)
                )
            }
    }

    // MARK: - Folder Sort

    /// Resolves the per-folder sort setting for `path` (does not inherit from ancestors;
    /// defaults to alphabetical ascending).
    public static func resolveFolderSort(
        path: String,
        shared: [String: SettingsNode]
    ) -> SortSpec {
        let normalized = normalizePath(path)
        return explicitSharedValue(keyPath: \.folderSort, at: normalized, in: shared) ?? .defaultFolder
    }

    public static func updatedSharedDirectoryNodes(
        target: SettingsPathTarget,
        shared: [String: SettingsNode],
        mutate: (inout SettingsNode) -> Void,
        clearChild: (inout SettingsNode) -> Void,
        isSetInNode: (SettingsNode) -> Bool
    ) -> [(directoryPath: String, node: SettingsNode?)] {
        let normalized = normalizePath(target.scopePath)
        let existingDirKey = shared.keys.first { normalizePath($0).lowercased() == normalized.lowercased() }
        let writeToOwnDirectory = target.isDirectory || existingDirKey != nil || normalized == "/"

        if writeToOwnDirectory {
            let dirPath = existingDirKey ?? normalized
            var node = existingDirKey.flatMap { shared[$0] } ?? SettingsNode()
            mutate(&node)
            var updates: [(directoryPath: String, node: SettingsNode?)] = [(dirPath, node.isEmpty ? nil : node)]

            if let (parentDir, stem) = parentAndStem(of: normalized),
               let existingParentKey = shared.keys.first(where: { normalizePath($0).lowercased() == parentDir.lowercased() }),
               var parentNode = shared[existingParentKey],
               var childNode = parentNode.child(named: stem),
               isSetInNode(childNode) {
                clearChild(&childNode)
                parentNode.setChild(childNode.isEmpty ? nil : childNode, named: stem)
                updates.append((existingParentKey, parentNode.isEmpty ? nil : parentNode))
            }
            return updates
        }

        guard let (parentDir, stem) = parentAndStem(of: normalized) else {
            var node = shared["/"] ?? SettingsNode()
            mutate(&node)
            return [("/", node.isEmpty ? nil : node)]
        }
        let existingParentKey = shared.keys.first { normalizePath($0).lowercased() == parentDir.lowercased() }
        let dirPath = existingParentKey ?? parentDir
        var parentNode = existingParentKey.flatMap { shared[$0] } ?? SettingsNode()
        var childNode = parentNode.child(named: stem) ?? SettingsNode()
        mutate(&childNode)
        parentNode.setChild(childNode.isEmpty ? nil : childNode, named: stem)
        return [(dirPath, parentNode.isEmpty ? nil : parentNode)]
    }

    public static func updatedSharedDirectoryNodesForFolderSort(
        _ sort: SortSpec,
        target: SettingsPathTarget,
        shared: [String: SettingsNode]
    ) -> [(directoryPath: String, node: SettingsNode?)] {
        let nextSort: SortSpec? = (sort == .defaultFolder) ? nil : sort
        return updatedSharedDirectoryNodes(
            target: target,
            shared: shared,
            mutate: { $0.folderSort = nextSort },
            clearChild: { $0.folderSort = nil },
            isSetInNode: { $0.folderSort != nil }
        )
    }

    // MARK: - Folder Collapse Window

    /// Resolves the per-folder inactivity window before collapsing siblings (non-inheriting;
    /// defaults to 1 hour).
    public static func resolveFolderCollapseWindow(
        path: String,
        shared: [String: SettingsNode]
    ) -> FolderCollapseWindow {
        let normalized = normalizePath(path)
        return explicitSharedValue(keyPath: \.folderCollapseWindow, at: normalized, in: shared) ?? .default
    }

    public static func updatedSharedDirectoryNodesForFolderCollapseWindow(
        _ window: FolderCollapseWindow,
        target: SettingsPathTarget,
        shared: [String: SettingsNode]
    ) -> [(directoryPath: String, node: SettingsNode?)] {
        let nextWindow: FolderCollapseWindow? = (window == .default) ? nil : window
        return updatedSharedDirectoryNodes(
            target: target,
            shared: shared,
            mutate: { $0.folderCollapseWindow = nextWindow },
            clearChild: { $0.folderCollapseWindow = nil },
            isSetInNode: { $0.folderCollapseWindow != nil }
        )
    }
}
