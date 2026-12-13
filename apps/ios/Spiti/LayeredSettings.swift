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

    var appearanceFont: FontSetting? {
        get {
            guard case .object(let appearance) = raw["appearance"],
                  case .string(let fontRaw) = appearance["font"]
            else {
                return nil
            }
            return FontSetting(rawValue: fontRaw)
        }
        set {
            var appearance: [String: SettingsJSONValue]
            if case .object(let existing) = raw["appearance"] {
                appearance = existing
            } else {
                appearance = [:]
            }
            if let newValue {
                appearance["font"] = .string(newValue.rawValue)
            } else {
                appearance.removeValue(forKey: "font")
            }
            if appearance.isEmpty {
                raw.removeValue(forKey: "appearance")
            } else {
                raw["appearance"] = .object(appearance)
            }
        }
    }

    var autoHideProperties: [String]? {
        get {
            guard case .array(let items) = raw["auto_hide_properties"] else { return nil }
            return items.compactMap {
                if case .string(let value) = $0 { return value }
                return nil
            }
        }
        set {
            if let newValue {
                raw["auto_hide_properties"] = .array(newValue.map { .string($0) })
            } else {
                raw.removeValue(forKey: "auto_hide_properties")
            }
        }
    }

    var savedViewsSeeded: Bool {
        get {
            if case .bool(let flag) = raw["saved_views_seeded"] {
                return flag
            }
            return false
        }
        set {
            raw["saved_views_seeded"] = .bool(newValue)
        }
    }

    /// Household-shared saved views stored as a JSON object keyed by view ID so Loro
    /// CRDT-merges concurrent offline edits per view rather than LWW-overwriting an array.
    var savedViewsMap: [String: SavedView]? {
        get {
            guard case .object(let dict) = raw["saved_views"] else { return nil }
            var decoded: [String: SavedView] = [:]
            let decoder = JSONDecoder()
            for (id, value) in dict {
                guard let data = try? JSONEncoder().encode(value),
                      var view = try? decoder.decode(SavedView.self, from: data)
                else { continue }
                view.scope = .household
                decoded[id] = view
            }
            return decoded
        }
        set {
            guard let newValue else {
                raw.removeValue(forKey: "saved_views")
                return
            }
            var dict: [String: SettingsJSONValue] = [:]
            let encoder = JSONEncoder()
            let decoder = JSONDecoder()
            for (id, item) in newValue {
                var householdItem = item
                householdItem.scope = .household
                if let data = try? encoder.encode(householdItem),
                   let jsonVal = try? decoder.decode(SettingsJSONValue.self, from: data) {
                    dict[id] = jsonVal
                }
            }
            raw["saved_views"] = .object(dict)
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

struct ResolvedFont: Equatable, Sendable {
    let value: FontSetting
    let source: FontSettingSource
    let inheritedForPersonal: FontSetting
    let inheritedForShared: FontSetting
    let explicitPersonal: FontSetting?
    let explicitShared: FontSetting?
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
    /// - `README.md` -> `/`
    /// - `trips/README.md` -> `/trips`
    /// - `trips/athens.md` -> `/trips/athens`
    static func scopePath(forNotePath notePath: String) -> String {
        let companion = WorkspacePath.companionDirectory(for: notePath)
        return normalizePath(companion)
    }

    static func target(forNotePath notePath: String, title: String? = nil) -> SettingsPathTarget {
        let scope = scopePath(forNotePath: notePath)
        let isDir = scope == "/" || WorkspacePath.isReadme(notePath)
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

    /// Reads the effective shared font configured at `normalizedPath`, checking:
    /// 1. `<normalizedPath>/.settings.json` root (`appearance.font`)
    /// 2. `<parentDir>/.settings.json` → `children[stem].appearance.font`
    static func explicitSharedFont(
        at normalizedPath: String,
        in shared: [String: SettingsNode]
    ) -> FontSetting? {
        let normalized = normalizePath(normalizedPath)
        if let dirFont = sharedDirectoryNode(at: normalized, in: shared)?.appearanceFont {
            return dirFont
        }
        if let (parentDir, stem) = parentAndStem(of: normalized),
           let childFont = sharedDirectoryNode(at: parentDir, in: shared)?.child(named: stem)?.appearanceFont
        {
            return childFont
        }
        return nil
    }

    static func explicitPersonalFont(
        groupKey: String,
        at normalizedPath: String,
        in local: LocalSettingsDocument
    ) -> FontSetting? {
        guard let groupMap = local.groupPaths[groupKey] else { return nil }
        let targetKey = normalizePath(normalizedPath).lowercased()
        for (key, node) in groupMap where normalizePath(key).lowercased() == targetKey {
            return node.appearanceFont
        }
        return nil
    }

    // MARK: - Resolution

    static func resolveFont(
        groupKey: String,
        path: String,
        local: LocalSettingsDocument,
        shared: [String: SettingsNode]
    ) -> ResolvedFont {
        let normalized = normalizePath(path)
        let explicitPersonal = explicitPersonalFont(groupKey: groupKey, at: normalized, in: local)
        let explicitShared = explicitSharedFont(at: normalized, in: shared)

        let (value, source) = resolveEffective(
            groupKey: groupKey,
            normalizedPath: normalized,
            local: local,
            shared: shared,
            skipPersonalAtLeaf: false
        )
        let (inheritedForPersonal, _) = resolveEffective(
            groupKey: groupKey,
            normalizedPath: normalized,
            local: local,
            shared: shared,
            skipPersonalAtLeaf: true
        )
        let inheritedForShared = resolveSharedOnly(
            normalizedPath: normalized,
            shared: shared,
            skipSharedAtLeaf: true
        )

        return ResolvedFont(
            value: value,
            source: source,
            inheritedForPersonal: inheritedForPersonal,
            inheritedForShared: inheritedForShared,
            explicitPersonal: explicitPersonal,
            explicitShared: explicitShared
        )
    }

    private static func resolveEffective(
        groupKey: String,
        normalizedPath: String,
        local: LocalSettingsDocument,
        shared: [String: SettingsNode],
        skipPersonalAtLeaf: Bool
    ) -> (FontSetting, FontSettingSource) {
        let chain = ancestors(of: normalizedPath)
        // Walk deepest-first for non-root paths (depth >= 1).
        for index in stride(from: chain.count - 1, through: 1, by: -1) {
            let current = chain[index]
            let isLeaf = (index == chain.count - 1)
            if !(isLeaf && skipPersonalAtLeaf),
               let personal = explicitPersonalFont(groupKey: groupKey, at: current, in: local)
            {
                return (personal, .personalPath(current))
            }
            if let sharedFont = explicitSharedFont(at: current, in: shared) {
                return (sharedFont, .sharedPath(current))
            }
        }
        // Depth 0 ("/"): personal group root > app-level personal (when non-default) > shared root > system default.
        let rootIsLeaf = (chain.count == 1)
        if !(rootIsLeaf && skipPersonalAtLeaf),
           let rootPersonal = explicitPersonalFont(groupKey: groupKey, at: "/", in: local)
        {
            return (rootPersonal, .personalPath("/"))
        }
        if let appFont = local.app.appearanceFont, appFont != .default {
            return (appFont, .appPersonal)
        }
        if let rootShared = explicitSharedFont(at: "/", in: shared) {
            return (rootShared, .sharedPath("/"))
        }
        return (.default, .systemDefault)
    }

    private static func resolveSharedOnly(
        normalizedPath: String,
        shared: [String: SettingsNode],
        skipSharedAtLeaf: Bool
    ) -> FontSetting {
        let chain = ancestors(of: normalizedPath)
        for index in stride(from: chain.count - 1, through: 0, by: -1) {
            if skipSharedAtLeaf && index == chain.count - 1 { continue }
            if let sharedFont = explicitSharedFont(at: chain[index], in: shared) {
                return sharedFont
            }
        }
        return .default
    }

    // MARK: - Auto-Pruning Mutations

    /// Updates app-level font. Setting `.default` removes `appearance.font` from `local.app`.
    static func setAppFont(_ font: FontSetting, in local: inout LocalSettingsDocument) {
        local.app.appearanceFont = (font == .default) ? nil : font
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
        let normalized = normalizePath(path)
        let resolved = resolveFont(groupKey: groupKey, path: normalized, local: local, shared: shared)
        let shouldPrune = (font == resolved.inheritedForPersonal)

        var groupMap = local.groupPaths[groupKey] ?? [:]
        let targetKey = normalized.lowercased()
        let existingKey = groupMap.keys.first { normalizePath($0).lowercased() == targetKey }
        let storageKey = existingKey ?? normalized
        var node = existingKey.flatMap { groupMap[$0] } ?? SettingsNode()

        node.appearanceFont = shouldPrune ? nil : font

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

    /// Computes the directory path and next `SettingsNode?` to persist for a shared path font edit.
    /// - For directory targets (`/` or `trips/README.md`), writes to `<dir>/.settings.json` root.
    /// - For named-page targets (`trips/athens.md`), writes to `/trips/.settings.json` → `children["athens"]`
    ///   (unless `/trips/athens/.settings.json` already exists on disk/CRDT), avoiding phantom empty folders.
    /// - Preserves unknown/reserved keys and returns `node = nil` when the resulting directory node is empty.
    static func updatedSharedDirectoryNodeForFont(
        _ font: FontSetting,
        target: SettingsPathTarget,
        shared: [String: SettingsNode]
    ) -> (directoryPath: String, node: SettingsNode?) {
        let normalized = normalizePath(target.scopePath)
        let inherited = resolveSharedOnly(normalizedPath: normalized, shared: shared, skipSharedAtLeaf: true)
        let shouldPrune = (font == inherited)

        let existingDirKey = shared.keys.first { normalizePath($0).lowercased() == normalized.lowercased() }
        let writeToOwnDirectory = target.isDirectory || normalized == "/" || existingDirKey != nil

        if writeToOwnDirectory {
            let dirPath = existingDirKey ?? normalized
            var node = existingDirKey.flatMap { shared[$0] } ?? SettingsNode()
            node.appearanceFont = shouldPrune ? nil : font
            return (dirPath, node.isEmpty ? nil : node)
        }

        // Write into containing directory's `.settings.json` under `children[stem]`.
        guard let (parentDir, stem) = parentAndStem(of: normalized) else {
            let dirPath = existingDirKey ?? "/"
            var node = existingDirKey.flatMap { shared[$0] } ?? SettingsNode()
            node.appearanceFont = shouldPrune ? nil : font
            return (dirPath, node.isEmpty ? nil : node)
        }
        let existingParentKey = shared.keys.first { normalizePath($0).lowercased() == parentDir.lowercased() }
        let dirPath = existingParentKey ?? parentDir
        var parentNode = existingParentKey.flatMap { shared[$0] } ?? SettingsNode()
        var childNode = parentNode.child(named: stem) ?? SettingsNode()
        childNode.appearanceFont = shouldPrune ? nil : font
        parentNode.setChild(childNode.isEmpty ? nil : childNode, named: stem)
        return (dirPath, parentNode.isEmpty ? nil : parentNode)
    }

    /// Reads the root `.settings.json` node using `"/"` (or any normalized root key).
    static func rootSharedNode(in shared: [String: SettingsNode]) -> (key: String, node: SettingsNode) {
        if let existingKey = shared.keys.first(where: { normalizePath($0) == "/" }),
           let existing = shared[existingKey] {
            return (existingKey, existing)
        }
        return ("/", SettingsNode())
    }

    /// Returns the active household saved views, pre-seeding defaults when `saved_views_seeded` is false.
    static func resolvedHouseholdSavedViews(in shared: [String: SettingsNode]) -> [SavedView] {
        let root = rootSharedNode(in: shared).node
        if let map = root.savedViewsMap {
            return map.values.sorted {
                if $0.order != $1.order { return $0.order < $1.order }
                return $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending
            }
        }
        if root.savedViewsSeeded {
            return []
        }
        return SavedView.defaultHouseholdViews
    }

    /// Computes the next root `.settings.json` node for saving household views while preserving
    /// `appearance`, `children`, and any unknown keys.
    static func updatedRootNodeForSavedViews(
        _ views: [SavedView],
        shared: [String: SettingsNode]
    ) -> (directoryPath: String, node: SettingsNode) {
        let (key, existing) = rootSharedNode(in: shared)
        var node = existing
        node.savedViewsSeeded = true
        var map: [String: SavedView] = [:]
        for (index, item) in views.enumerated() {
            var copy = item
            copy.scope = .household
            copy.order = index
            map[copy.id] = copy
        }
        node.savedViewsMap = map
        return (key, node)
    }
}
