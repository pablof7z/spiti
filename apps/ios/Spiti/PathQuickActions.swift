import Foundation
import Yams

enum QuickActionScope: String, Codable, CaseIterable, Equatable, Hashable, Sendable, Identifiable {
    case thisPath = "self"
    case directChildren = "children"
    case descendants = "descendants"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .thisPath: return "This Path"
        case .directChildren: return "Child Paths"
        case .descendants: return "This Path & Subpaths"
        }
    }

    func description(forScopePath scopePath: String) -> String {
        let normalized = LayeredSettingsResolver.normalizePath(scopePath)
        switch self {
        case .thisPath:
            return "Appears only on \(normalized)."
        case .directChildren:
            let sample = normalized == "/" ? "/project" : "\(normalized)/child"
            return "Appears on each direct child of \(normalized) (e.g. \(sample))."
        case .descendants:
            return "Appears on \(normalized) and every page inside it."
        }
    }
}

enum QuickActionOpenMode: String, Codable, CaseIterable, Equatable, Hashable, Sendable, Identifiable {
    case splitRight = "split_right"
    case splitBelow = "split_below"
    case currentPane = "current_pane"
    case newTab = "new_tab"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .splitRight: return "Split Right"
        case .splitBelow: return "Split Below"
        case .currentPane: return "Current Pane"
        case .newTab: return "New Tab"
        }
    }
}

struct QuickActionPropertySpec: Codable, Equatable, Hashable, Identifiable, Sendable {
    var key: String
    var defaultValue: String?
    var allowedValues: [String]

    var id: String {
        NoteDocument.normalizedKey(key)
    }

    init(key: String, defaultValue: String? = nil, allowedValues: [String] = []) {
        self.key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedDefault = defaultValue?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.defaultValue = (trimmedDefault?.isEmpty == false) ? trimmedDefault : nil
        self.allowedValues = Self.normalizedAllowedValues(allowedValues)
    }

    private enum CodingKeys: String, CodingKey {
        case key
        case defaultValue = "value"
        case allowedValues = "allowed_values"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let rawKey = try container.decode(String.self, forKey: .key)
        let rawDefault = try container.decodeIfPresent(String.self, forKey: .defaultValue)
        let rawAllowed = try container.decodeIfPresent([String].self, forKey: .allowedValues) ?? []
        self.init(key: rawKey, defaultValue: rawDefault, allowedValues: rawAllowed)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(key, forKey: .key)
        if let defaultValue, !defaultValue.isEmpty {
            try container.encode(defaultValue, forKey: .defaultValue)
        }
        if !allowedValues.isEmpty {
            try container.encode(allowedValues, forKey: .allowedValues)
        }
    }

    static func normalizedAllowedValues(_ values: [String]) -> [String] {
        var seen: Set<String> = []
        var result: [String] = []
        for raw in values {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let key = trimmed.lowercased()
            if seen.insert(key).inserted {
                result.append(trimmed)
            }
        }
        return result
    }

    static let forbiddenSystemKeys: Set<String> = [
        "created_at",
        "created by",
        "pinned",
        "archived",
        "lock",
        "locked_by",
        "locked by",
        "views",
    ]

    static func isSupportedKey(_ key: String) -> Bool {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, NoteDocument.isValidKey(trimmed) else { return false }
        return !forbiddenSystemKeys.contains(NoteDocument.normalizedKey(trimmed))
    }

    static func parseAllowedValuesCSV(_ raw: String) -> [String] {
        let parts = raw
            .split(whereSeparator: { $0 == "," || $0 == "\n" })
            .map(String.init)
        return normalizedAllowedValues(parts)
    }
}

struct PathQuickAction: Codable, Equatable, Hashable, Identifiable, Sendable {
    static let defaultIcon = "plus.circle"
    static let curatedIcons: [String] = [
        "plus.circle",
        "ant",
        "doc.badge.plus",
        "checklist",
        "lightbulb",
        "wrench.and.screwdriver",
        "bolt",
        "flag",
        "calendar.badge.plus",
        "bookmark",
        "tag",
        "sparkles",
        "tray.and.arrow.down",
        "hammer",
        "note.text.badge.plus",
        "person.badge.plus",
    ]

    var id: String
    var name: String
    var icon: String
    var scope: QuickActionScope
    var targetPath: String
    var templatePath: String?
    var bodyTemplate: String?
    var defaultTitle: String?
    var openMode: QuickActionOpenMode
    var openInEditMode: Bool
    var properties: [QuickActionPropertySpec]
    var order: Int

    init(
        id: String,
        name: String,
        icon: String = Self.defaultIcon,
        scope: QuickActionScope = .thisPath,
        targetPath: String = "",
        templatePath: String? = nil,
        bodyTemplate: String? = nil,
        defaultTitle: String? = nil,
        openMode: QuickActionOpenMode = .splitRight,
        openInEditMode: Bool = true,
        properties: [QuickActionPropertySpec] = [],
        order: Int = 0
    ) {
        self.id = id.trimmingCharacters(in: .whitespacesAndNewlines)
        self.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedIcon = icon.trimmingCharacters(in: .whitespacesAndNewlines)
        self.icon = trimmedIcon.isEmpty ? Self.defaultIcon : trimmedIcon
        self.scope = scope
        self.targetPath = targetPath.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedTemplate = templatePath?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.templatePath = (trimmedTemplate?.isEmpty == false) ? trimmedTemplate : nil
        let trimmedBody = bodyTemplate?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.bodyTemplate = (trimmedBody?.isEmpty == false) ? bodyTemplate : nil
        let trimmedTitle = defaultTitle?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.defaultTitle = (trimmedTitle?.isEmpty == false) ? trimmedTitle : nil
        self.openMode = openMode
        self.openInEditMode = openInEditMode
        self.properties = Self.deduplicatedProperties(properties)
        self.order = order
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case name
        case icon
        case scope
        case targetPath = "target_path"
        case templatePath = "template_path"
        case bodyTemplate = "body_template"
        case defaultTitle = "default_title"
        case openMode = "open_mode"
        case openInEditMode = "open_in_edit_mode"
        case properties
        case order
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let id = try container.decodeIfPresent(String.self, forKey: .id) ?? ""
        let name = try container.decode(String.self, forKey: .name)
        let icon = try container.decodeIfPresent(String.self, forKey: .icon) ?? Self.defaultIcon
        let scope = try container.decodeIfPresent(QuickActionScope.self, forKey: .scope) ?? .thisPath
        let targetPath = try container.decodeIfPresent(String.self, forKey: .targetPath) ?? ""
        let templatePath = try container.decodeIfPresent(String.self, forKey: .templatePath)
        let bodyTemplate = try container.decodeIfPresent(String.self, forKey: .bodyTemplate)
        let defaultTitle = try container.decodeIfPresent(String.self, forKey: .defaultTitle)
        let openMode = try container.decodeIfPresent(QuickActionOpenMode.self, forKey: .openMode) ?? .splitRight
        let openInEditMode = try container.decodeIfPresent(Bool.self, forKey: .openInEditMode) ?? true
        let properties = try container.decodeIfPresent([QuickActionPropertySpec].self, forKey: .properties) ?? []
        let order = try container.decodeIfPresent(Int.self, forKey: .order) ?? 0
        self.init(
            id: id,
            name: name,
            icon: icon,
            scope: scope,
            targetPath: targetPath,
            templatePath: templatePath,
            bodyTemplate: bodyTemplate,
            defaultTitle: defaultTitle,
            openMode: openMode,
            openInEditMode: openInEditMode,
            properties: properties,
            order: order
        )
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(name, forKey: .name)
        if icon != Self.defaultIcon {
            try container.encode(icon, forKey: .icon)
        }
        try container.encode(scope, forKey: .scope)
        if !targetPath.isEmpty {
            try container.encode(targetPath, forKey: .targetPath)
        }
        if let templatePath, !templatePath.isEmpty {
            try container.encode(templatePath, forKey: .templatePath)
        }
        if let bodyTemplate, !bodyTemplate.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            try container.encode(bodyTemplate, forKey: .bodyTemplate)
        }
        if let defaultTitle, !defaultTitle.isEmpty {
            try container.encode(defaultTitle, forKey: .defaultTitle)
        }
        try container.encode(openMode, forKey: .openMode)
        if !openInEditMode {
            try container.encode(openInEditMode, forKey: .openInEditMode)
        }
        if !properties.isEmpty {
            try container.encode(properties, forKey: .properties)
        }
        if order != 0 {
            try container.encode(order, forKey: .order)
        }
    }

    static func deduplicatedProperties(_ properties: [QuickActionPropertySpec]) -> [QuickActionPropertySpec] {
        var seen: Set<String> = []
        var result: [QuickActionPropertySpec] = []
        for prop in properties {
            let norm = prop.id
            guard !norm.isEmpty, NoteDocument.isValidKey(prop.key) else { continue }
            if seen.insert(norm).inserted {
                result.append(prop)
            }
        }
        return result
    }

    static func makeID(from name: String, existingIDs: Set<String>) -> String {
        let base = WorkspacePath.slugify(name)
        let root = base.isEmpty ? "action" : base
        let lowerExisting = Set(existingIDs.map { $0.lowercased() })
        if !lowerExisting.contains(root.lowercased()) {
            return root
        }
        var suffix = 2
        while lowerExisting.contains("\(root)-\(suffix)".lowercased()) {
            suffix += 1
        }
        return "\(root)-\(suffix)"
    }

    var declaredNoteType: String? {
        properties
            .first(where: { $0.id == "type" })?
            .defaultValue?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
    }
}

enum QuickActionSurface: Equatable, Sendable {
    case sidebarRow
    case pageHeader
    case commandPalette
}

struct ResolvedPathQuickAction: Equatable, Hashable, Identifiable, Sendable {
    let action: PathQuickAction
    let definedAtScopePath: String
    let anchorScopePath: String
    let targetDirectory: String
    let isPersonal: Bool

    var id: String {
        "\(definedAtScopePath.lowercased())::\(action.id.lowercased())::\(anchorScopePath.lowercased())"
    }

    var displayTargetPath: String {
        targetDirectory.isEmpty ? "/" : targetDirectory
    }
}

// MARK: - SettingsNode Persistence (CRDT-Safe Object Map + Array Fallback)

extension SettingsNode {
    static let quickActionsKey = "quick_actions"

    var quickActions: [PathQuickAction]? {
        get {
            guard let rawValue = raw[Self.quickActionsKey] else { return nil }
            let decoder = JSONDecoder()
            switch rawValue {
            case .object(let map):
                var parsed: [PathQuickAction] = []
                parsed.reserveCapacity(map.count)
                for (key, value) in map {
                    guard case .object = value,
                          let data = try? JSONEncoder().encode(value),
                          var action = try? decoder.decode(PathQuickAction.self, from: data)
                    else {
                        continue
                    }
                    if action.id.isEmpty {
                        action.id = key
                    }
                    guard !action.name.isEmpty, !action.id.isEmpty else { continue }
                    parsed.append(action)
                }
                return Self.sortedQuickActions(parsed)
            case .array(let list):
                var parsed: [PathQuickAction] = []
                parsed.reserveCapacity(list.count)
                var usedIDs: Set<String> = []
                for (index, item) in list.enumerated() {
                    guard case .object = item,
                          let data = try? JSONEncoder().encode(item),
                          var action = try? decoder.decode(PathQuickAction.self, from: data),
                          !action.name.isEmpty
                    else {
                        continue
                    }
                    if action.id.isEmpty {
                        action.id = PathQuickAction.makeID(from: action.name, existingIDs: usedIDs)
                    }
                    usedIDs.insert(action.id)
                    if action.order == 0 && index > 0 {
                        action.order = index
                    }
                    parsed.append(action)
                }
                return Self.sortedQuickActions(parsed)
            default:
                return nil
            }
        }
        set {
            guard let actions = newValue, !actions.isEmpty else {
                raw.removeValue(forKey: Self.quickActionsKey)
                return
            }
            let encoder = JSONEncoder()
            let decoder = JSONDecoder()
            var map: [String: SettingsJSONValue] = [:]
            var usedIDs: Set<String> = []
            for (index, item) in actions.enumerated() {
                var normalized = item
                guard !normalized.name.isEmpty else { continue }
                if normalized.id.isEmpty || usedIDs.contains(normalized.id.lowercased()) {
                    normalized.id = PathQuickAction.makeID(from: normalized.name, existingIDs: usedIDs)
                }
                usedIDs.insert(normalized.id.lowercased())
                normalized.order = index
                if let data = try? encoder.encode(normalized),
                   let jsonValue = try? decoder.decode(SettingsJSONValue.self, from: data) {
                    map[normalized.id] = jsonValue
                }
            }
            if map.isEmpty {
                raw.removeValue(forKey: Self.quickActionsKey)
            } else {
                raw[Self.quickActionsKey] = .object(map)
            }
        }
    }

    fileprivate static func sortedQuickActions(_ actions: [PathQuickAction]) -> [PathQuickAction] {
        actions.sorted { lhs, rhs in
            if lhs.order != rhs.order {
                return lhs.order < rhs.order
            }
            let nameOrder = lhs.name.localizedCaseInsensitiveCompare(rhs.name)
            if nameOrder != .orderedSame {
                return nameOrder == .orderedAscending
            }
            return lhs.id.localizedCaseInsensitiveCompare(rhs.id) == .orderedAscending
        }
    }
}

// MARK: - LayeredSettingsResolver Extensions for Quick Actions

extension LayeredSettingsResolver {
    static func explicitSharedQuickActions(
        at normalizedPath: String,
        in shared: [String: SettingsNode]
    ) -> [PathQuickAction] {
        explicitSharedValue(keyPath: \.quickActions, at: normalizedPath, in: shared) ?? []
    }

    static func explicitPersonalQuickActions(
        groupKey: String,
        at normalizedPath: String,
        in local: LocalSettingsDocument
    ) -> [PathQuickAction] {
        explicitPersonalValue(keyPath: \.quickActions, groupKey: groupKey, at: normalizedPath, in: local) ?? []
    }

    static func setPersonalPathQuickActions(
        _ actions: [PathQuickAction],
        groupKey: String,
        path: String,
        local: inout LocalSettingsDocument
    ) {
        let normalized = normalizePath(path)
        var groupMap = local.groupPaths[groupKey] ?? [:]
        let targetKey = normalized.lowercased()
        let existingKey = groupMap.keys.first { normalizePath($0).lowercased() == targetKey }
        let storageKey = existingKey ?? normalized
        var node = existingKey.flatMap { groupMap[$0] } ?? SettingsNode()

        node.quickActions = actions.isEmpty ? nil : actions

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

    static func updatedSharedDirectoryNodesForQuickActions(
        _ actions: [PathQuickAction],
        target: SettingsPathTarget,
        shared: [String: SettingsNode]
    ) -> [(directoryPath: String, node: SettingsNode?)] {
        let normalized = normalizePath(target.scopePath)
        let nextValue: [PathQuickAction]? = actions.isEmpty ? nil : actions

        let existingDirKey = shared.keys.first { normalizePath($0).lowercased() == normalized.lowercased() }
        let writeToOwnDirectory = target.isDirectory || normalized == "/" || existingDirKey != nil

        if writeToOwnDirectory {
            let dirPath = existingDirKey ?? normalized
            var node = existingDirKey.flatMap { shared[$0] } ?? SettingsNode()
            node.quickActions = nextValue
            var updates: [(directoryPath: String, node: SettingsNode?)] = [
                (dirPath, node.isEmpty ? nil : node),
            ]
            // Also clear any orphaned `children[stem].quick_actions` stored in the parent directory's `.settings.json`
            // (e.g. when a named page later gained its own directory `.settings.json`).
            if let (parentDir, stem) = parentAndStem(of: normalized),
               let existingParentKey = shared.keys.first(where: { normalizePath($0).lowercased() == parentDir.lowercased() }),
               var parentNode = shared[existingParentKey],
               var childNode = parentNode.child(named: stem),
               childNode.quickActions != nil {
                childNode.quickActions = nil
                parentNode.setChild(childNode.isEmpty ? nil : childNode, named: stem)
                updates.append((existingParentKey, parentNode.isEmpty ? nil : parentNode))
            }
            return updates
        }

        guard let (parentDir, stem) = parentAndStem(of: normalized) else {
            let dirPath = existingDirKey ?? "/"
            var node = existingDirKey.flatMap { shared[$0] } ?? SettingsNode()
            node.quickActions = nextValue
            return [(dirPath, node.isEmpty ? nil : node)]
        }
        let existingParentKey = shared.keys.first { normalizePath($0).lowercased() == parentDir.lowercased() }
        let dirPath = existingParentKey ?? parentDir
        var parentNode = existingParentKey.flatMap { shared[$0] } ?? SettingsNode()
        var childNode = parentNode.child(named: stem) ?? SettingsNode()
        childNode.quickActions = nextValue
        parentNode.setChild(childNode.isEmpty ? nil : childNode, named: stem)
        return [(dirPath, parentNode.isEmpty ? nil : parentNode)]
    }

    static func updatedSharedDirectoryNodeForQuickActions(
        _ actions: [PathQuickAction],
        target: SettingsPathTarget,
        shared: [String: SettingsNode]
    ) -> (directoryPath: String, node: SettingsNode?) {
        updatedSharedDirectoryNodesForQuickActions(actions, target: target, shared: shared)[0]
    }
}

// MARK: - Path Quick Actions Resolver & Markdown Renderer

enum PathQuickActionResolver {
    struct RenderContext: Equatable, Sendable {
        let anchorDisplayName: String
        let anchorSlug: String
        let currentUserDisplayName: String
        let currentMemberReference: String?
        let roster: HouseholdRoster?
        let now: Date

        init(
            anchorDisplayName: String,
            anchorSlug: String,
            currentUserDisplayName: String,
            currentMemberReference: String?,
            roster: HouseholdRoster? = nil,
            now: Date = Date()
        ) {
            self.anchorDisplayName = anchorDisplayName
            self.anchorSlug = anchorSlug
            self.currentUserDisplayName = currentUserDisplayName
            self.currentMemberReference = currentMemberReference
            self.roster = roster
            self.now = now
        }
    }

    struct RenderedNote: Equatable, Sendable {
        let markdown: String
        let title: String
        let suggestedSlug: String
    }

    /// Splits a user-entered relative/absolute path into trimmed non-empty segments, rejecting `..`,
    /// backslashes, and control characters, and stripping `.` segments.
    private static func cleanedPathSegments(_ raw: String) -> [String]? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return [] }
        if trimmed.contains("\\") || trimmed.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) {
            return nil
        }
        var segments: [String] = []
        for rawPart in trimmed.split(separator: "/", omittingEmptySubsequences: true) {
            let part = String(rawPart).trimmingCharacters(in: .whitespacesAndNewlines)
            if part.isEmpty || part == "." { continue }
            if part == ".." { return nil }
            segments.append(part)
        }
        return segments
    }

    /// Validates whether a user-entered target path is safe and accepted by Rust `WorkspacePath::parse`.
    static func isValidTargetPath(_ raw: String) -> Bool {
        guard let segments = cleanedPathSegments(raw) else { return false }
        if segments.isEmpty { return true }
        let probe = (segments + ["__probe__.md"]).joined(separator: "/")
        return WorkspacePath.normalize(probe) != nil
    }

    /// Resolves a quick action's `targetPath` relative to `anchorScopePath` (or workspace root if prefixed with `/`).
    /// Returns a normalized workspace directory path without leading/trailing `/` (empty string means workspace root).
    static func resolveTargetDirectory(targetPath: String, anchorScopePath: String) -> String {
        let trimmedTarget = targetPath.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedAnchor = LayeredSettingsResolver.normalizePath(anchorScopePath)
        let anchorSegments = normalizedAnchor
            .split(separator: "/", omittingEmptySubsequences: true)
            .map(String.init)

        guard isValidTargetPath(trimmedTarget),
              let targetSegments = cleanedPathSegments(trimmedTarget)
        else {
            return anchorSegments.joined(separator: "/")
        }

        let combined = trimmedTarget.hasPrefix("/") ? targetSegments : (anchorSegments + targetSegments)
        if combined.isEmpty { return "" }
        let probe = (combined + ["__probe__.md"]).joined(separator: "/")
        guard let normalizedProbe = WorkspacePath.normalize(probe) else {
            return anchorSegments.joined(separator: "/")
        }
        return WorkspacePath.parentDirectory(of: normalizedProbe)
    }

    /// Resolves a template path (workspace-relative, or relative to `anchorScopePath` / `definedAtScopePath`),
    /// normalizing `./` segments cleanly.
    static func candidateTemplatePaths(
        templatePath: String,
        definedAtScopePath: String,
        anchorScopePath: String
    ) -> [String] {
        let trimmed = templatePath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let segments = cleanedPathSegments(trimmed),
              !segments.isEmpty
        else {
            return []
        }
        let cleanedRelative = segments.joined(separator: "/")

        var candidates: [String] = []
        func appendNormalized(_ raw: String) {
            if let norm = WorkspacePath.normalize(raw),
               !candidates.contains(where: { $0.caseInsensitiveCompare(norm) == .orderedSame }) {
                candidates.append(norm)
            }
        }

        if trimmed.hasPrefix("/") {
            appendNormalized(cleanedRelative)
            return candidates
        }

        // Prefer workspace-relative exact path first (what note picker stores),
        // then anchor-relative, then defining-scope-relative.
        appendNormalized(cleanedRelative)

        let anchorDir = resolveTargetDirectory(targetPath: "", anchorScopePath: anchorScopePath)
        if !anchorDir.isEmpty {
            appendNormalized("\(anchorDir)/\(cleanedRelative)")
        }
        let definedDir = resolveTargetDirectory(targetPath: "", anchorScopePath: definedAtScopePath)
        if !definedDir.isEmpty {
            appendNormalized("\(definedDir)/\(cleanedRelative)")
        }
        return candidates
    }

    /// Collects actions explicitly defined at `scopePath`, merging personal over shared for matching IDs.
    static func combinedActionsDefined(
        atScopePath scopePath: String,
        groupKey: String,
        local: LocalSettingsDocument,
        shared: [String: SettingsNode]
    ) -> [(action: PathQuickAction, isPersonal: Bool)] {
        let normalized = LayeredSettingsResolver.normalizePath(scopePath)
        let personal = LayeredSettingsResolver.explicitPersonalQuickActions(
            groupKey: groupKey,
            at: normalized,
            in: local
        )
        let sharedList = LayeredSettingsResolver.explicitSharedQuickActions(
            at: normalized,
            in: shared
        )
        var seenIDs: Set<String> = []
        var combined: [(action: PathQuickAction, isPersonal: Bool)] = []
        for item in personal {
            let idKey = item.id.lowercased()
            if seenIDs.insert(idKey).inserted {
                combined.append((item, true))
            }
        }
        for item in sharedList {
            let idKey = item.id.lowercased()
            if seenIDs.insert(idKey).inserted {
                combined.append((item, false))
            }
        }
        return combined.sorted { lhs, rhs in
            if lhs.action.order != rhs.action.order {
                return lhs.action.order < rhs.action.order
            }
            let cmp = lhs.action.name.localizedCaseInsensitiveCompare(rhs.action.name)
            if cmp != .orderedSame { return cmp == .orderedAscending }
            return lhs.action.id.localizedCaseInsensitiveCompare(rhs.action.id) == .orderedAscending
        }
    }

    /// Resolves all Quick Actions applicable to `scopePath` for the requested UI surface.
    static func resolveActions(
        forScopePath scopePath: String,
        surface: QuickActionSurface,
        groupKey: String,
        local: LocalSettingsDocument,
        shared: [String: SettingsNode]
    ) -> [ResolvedPathQuickAction] {
        let normalized = LayeredSettingsResolver.normalizePath(scopePath)
        let chain = LayeredSettingsResolver.ancestors(of: normalized)
        var results: [ResolvedPathQuickAction] = []
        var seenActionIDs: Set<String> = []

        // Walk deepest-first so more specific path definitions take precedence.
        for ancestorIndex in stride(from: chain.count - 1, through: 0, by: -1) {
            let ancestor = chain[ancestorIndex]
            let depthBelowAncestor = (chain.count - 1) - ancestorIndex
            let defined = combinedActionsDefined(
                atScopePath: ancestor,
                groupKey: groupKey,
                local: local,
                shared: shared
            )

            for (action, isPersonal) in defined {
                let anchor: String?
                switch action.scope {
                case .thisPath:
                    anchor = (depthBelowAncestor == 0) ? ancestor : nil
                case .directChildren:
                    if depthBelowAncestor == 1 {
                        // Direct child of `ancestor` (e.g. `/projects/spiti` under `/projects`).
                        anchor = normalized
                    } else if depthBelowAncestor > 1 && surface == .commandPalette {
                        // Inside a direct child (e.g. `/projects/spiti/ideas/quick-actions`):
                        // still expose in Command Palette anchored to `/projects/spiti`!
                        anchor = chain[ancestorIndex + 1]
                    } else {
                        anchor = nil
                    }
                case .descendants:
                    anchor = normalized
                }

                guard let anchor else { continue }
                let dedupeKey = "\(action.id.lowercased())::\(anchor.lowercased())"
                guard seenActionIDs.insert(dedupeKey).inserted else { continue }

                let targetDir = resolveTargetDirectory(targetPath: action.targetPath, anchorScopePath: anchor)
                results.append(ResolvedPathQuickAction(
                    action: action,
                    definedAtScopePath: ancestor,
                    anchorScopePath: anchor,
                    targetDirectory: targetDir,
                    isPersonal: isPersonal
                ))
            }
        }
        return results
    }

    /// Returns Quick Actions inherited from ancestor paths (not defined directly at `scopePath`) that apply to `scopePath`.
    static func resolveInheritedActions(
        forScopePath scopePath: String,
        groupKey: String,
        local: LocalSettingsDocument,
        shared: [String: SettingsNode]
    ) -> [ResolvedPathQuickAction] {
        let normalized = LayeredSettingsResolver.normalizePath(scopePath)
        return resolveActions(
            forScopePath: normalized,
            surface: .pageHeader,
            groupKey: groupKey,
            local: local,
            shared: shared
        ).filter {
            $0.definedAtScopePath.caseInsensitiveCompare(normalized) != .orderedSame
        }
    }

    /// Resolves allowed property choices (`[normalizedKey: [String]]`) for a note at `notePath` (with optional `noteType`),
    /// inspecting both ancestor-scoped Quick Actions and cross-branch Quick Actions targeting workspace-absolute directories.
    static func resolveAllowedPropertyValues(
        forNotePath notePath: String,
        noteType: String?,
        groupKey: String,
        local: LocalSettingsDocument,
        shared: [String: SettingsNode]
    ) -> [String: [String]] {
        let noteDir = WorkspacePath.parentDirectory(of: notePath)
        let noteScope = LayeredSettingsResolver.scopePath(forNotePath: notePath)
        let chain = LayeredSettingsResolver.ancestors(of: noteScope)
        let normalizedNoteType = noteType?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        var resolved: [String: [String]] = [:]

        func applyChoicesIfMatchingType(_ action: PathQuickAction) {
            if let actionType = action.declaredNoteType, !actionType.isEmpty,
               let normalizedNoteType, !normalizedNoteType.isEmpty,
               actionType != normalizedNoteType {
                return
            }
            for spec in action.properties where !spec.allowedValues.isEmpty {
                let normKey = spec.id
                if resolved[normKey] == nil {
                    resolved[normKey] = spec.allowedValues
                }
            }
        }

        // 1. Walk ancestor chain deepest-first so closer actions win on key collisions.
        for ancestorIndex in stride(from: chain.count - 1, through: 0, by: -1) {
            let ancestor = chain[ancestorIndex]
            let defined = combinedActionsDefined(
                atScopePath: ancestor,
                groupKey: groupKey,
                local: local,
                shared: shared
            )

            for (action, _) in defined {
                guard action.properties.contains(where: { !$0.allowedValues.isEmpty }) else { continue }

                let candidateAnchors: [String]
                switch action.scope {
                case .thisPath:
                    candidateAnchors = [ancestor]
                case .directChildren:
                    if ancestorIndex + 1 < chain.count {
                        candidateAnchors = [chain[ancestorIndex + 1]]
                    } else {
                        candidateAnchors = []
                    }
                case .descendants:
                    candidateAnchors = Array(chain[ancestorIndex..<chain.count])
                }

                let targetMatches = candidateAnchors.contains { anchor in
                    let targetDir = resolveTargetDirectory(targetPath: action.targetPath, anchorScopePath: anchor)
                    return directory(noteDir, isWithin: targetDir)
                }
                guard targetMatches else { continue }
                applyChoicesIfMatchingType(action)
            }
        }

        // 2. Also inspect any non-ancestor scopes whose Quick Actions target a workspace-absolute directory (`/bugs`, etc.).
        let ancestorSetLower = Set(chain.map { $0.lowercased() })
        var extraScopes: Set<String> = []
        for (dirPath, node) in shared {
            let normDir = LayeredSettingsResolver.normalizePath(dirPath)
            if !ancestorSetLower.contains(normDir.lowercased()) {
                extraScopes.insert(normDir)
            }
            for stem in node.childrenMap.keys {
                let childScope = normDir == "/" ? "/\(stem)" : "\(normDir)/\(stem)"
                if !ancestorSetLower.contains(childScope.lowercased()) {
                    extraScopes.insert(childScope)
                }
            }
        }
        if let localGroup = local.groupPaths[groupKey] {
            for scopePath in localGroup.keys {
                let normScope = LayeredSettingsResolver.normalizePath(scopePath)
                if !ancestorSetLower.contains(normScope.lowercased()) {
                    extraScopes.insert(normScope)
                }
            }
        }

        let sortedExtraScopes = extraScopes.sorted { lhs, rhs in
            let lDepth = lhs.split(separator: "/").count
            let rDepth = rhs.split(separator: "/").count
            if lDepth != rDepth { return lDepth > rDepth }
            return lhs.localizedCaseInsensitiveCompare(rhs) == .orderedAscending
        }

        for scope in sortedExtraScopes {
            let defined = combinedActionsDefined(
                atScopePath: scope,
                groupKey: groupKey,
                local: local,
                shared: shared
            )
            for (action, _) in defined {
                guard action.targetPath.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("/"),
                      action.properties.contains(where: { !$0.allowedValues.isEmpty })
                else {
                    continue
                }
                let targetDir = resolveTargetDirectory(targetPath: action.targetPath, anchorScopePath: scope)
                guard directory(noteDir, isWithin: targetDir) else { continue }
                applyChoicesIfMatchingType(action)
            }
        }

        return resolved
    }

    private static func directory(_ noteDir: String, isWithin targetDir: String) -> Bool {
        let normNote = noteDir.trimmingCharacters(in: CharacterSet(charactersIn: "/")).lowercased()
        let normTarget = targetDir.trimmingCharacters(in: CharacterSet(charactersIn: "/")).lowercased()
        if normTarget.isEmpty { return true }
        return normNote == normTarget || normNote.hasPrefix(normTarget + "/")
    }

    // MARK: - Placeholder Substitution & Markdown Assembly

    static func substitutePlaceholders(_ raw: String, context: RenderContext) -> String {
        guard raw.contains("{{") else { return raw }
        let dateStr = NoteDocument.formatISODate(context.now)
        let datetimeStr = ISO8601DateFormatter().string(from: context.now)
        return raw
            .replacingOccurrences(of: "{{date}}", with: dateStr)
            .replacingOccurrences(of: "{{datetime}}", with: datetimeStr)
            .replacingOccurrences(of: "{{parent}}", with: context.anchorDisplayName)
            .replacingOccurrences(of: "{{parent_slug}}", with: context.anchorSlug)
            .replacingOccurrences(of: "{{user}}", with: context.currentUserDisplayName)
    }

    static func renderNote(
        resolved: ResolvedPathQuickAction,
        templateMarkdown: String?,
        context: RenderContext
    ) -> RenderedNote {
        let action = resolved.action
        let templateDoc = templateMarkdown.map { NoteDocument($0) }
        let extractedTemplate: (yamlMap: [String: Any], body: String)? = templateMarkdown.map {
            extractTemplateFrontmatterAndBody(from: $0, parsed: templateDoc!)
        }

        // 1. Determine raw template body (prefer template note over inline body template).
        let rawTemplateBody: String = {
            if let extractedTemplate {
                return substitutePlaceholders(extractedTemplate.body, context: context)
            }
            if let inlineBody = action.bodyTemplate {
                return substitutePlaceholders(inlineBody, context: context)
            }
            return ""
        }()

        // 2. Determine title and split any existing H1 from template body.
        let (templateH1, bodyWithoutLeadingH1) = splitLeadingHeading(from: rawTemplateBody)
        let explicitTitle = action.defaultTitle
            .map { substitutePlaceholders($0, context: context).trimmingCharacters(in: .whitespacesAndNewlines) }
        let finalTitle: String = {
            if let explicitTitle, !explicitTitle.isEmpty { return explicitTitle }
            if let templateH1, !templateH1.isEmpty { return templateH1 }
            return ""
        }()

        let assembledBody: String = {
            let headingLine = finalTitle.isEmpty ? "# \n" : "# \(finalTitle)\n"
            let trimmedRest = bodyWithoutLeadingH1.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmedRest.isEmpty {
                return headingLine
            }
            let leadingTrimmedRest = bodyWithoutLeadingH1.drop(while: { $0 == "\n" || $0 == "\r" })
            return headingLine + "\n" + String(leadingTrimmedRest) + (bodyWithoutLeadingH1.hasSuffix("\n") ? "" : "\n")
        }()

        // 3. Build frontmatter starting with created_at + created by.
        var working = assembledBody
        if let withCreated = try? NoteDocument(working).settingCreatedAt(context.now) {
            working = withCreated
        }
        if let memberRef = context.currentMemberReference,
           let withCreator = try? NoteDocument(working).settingPerson(.createdBy, reference: memberRef) {
            working = withCreator
        }

        // 4. Copy template note properties (excluding lock, archived, pinned, created_at, created by, views).
        if let templateDoc, templateDoc.canEditProperties {
            if let typeVal = templateDoc.noteType, !typeVal.isEmpty {
                let substituted = substitutePlaceholders(typeVal, context: context)
                working = (try? NoteDocument(working).settingType(substituted)) ?? working
            }
            if let iconVal = templateDoc.rawIconProperty, !iconVal.isEmpty {
                working = (try? NoteDocument(working).settingRawIconProperty(iconVal)) ?? working
            }
            if let dueVal = templateDoc.dueDateString {
                working = (try? NoteDocument(working).settingDueDate(dueVal)) ?? working
            }
            if let dateVal = templateDoc.calendarDateString {
                working = (try? NoteDocument(working).settingCalendarDate(dateVal)) ?? working
            }
            if let rangeVal = templateDoc.dateRange {
                working = (try? NoteDocument(working).settingDateRange(rangeVal)) ?? working
            }
            if let assigned = templateDoc.assignedTo {
                let resolvedRef = resolveMemberReference(assigned, roster: context.roster)
                working = (try? NoteDocument(working).settingPerson(.assignedTo, reference: resolvedRef)) ?? working
            }
            for prop in templateDoc.customProperties {
                let norm = prop.id
                guard norm != "type" else { continue }
                let substituted = substitutePlaceholders(prop.value, context: context)
                working = applyProperty(key: prop.key, value: substituted, to: working)
            }
        } else if let yamlMap = extractedTemplate?.yamlMap, !yamlMap.isEmpty {
            // Fallback for template notes with multiline YAML (opaque frontmatter in NoteDocument):
            // copy scalar properties while stripping system/reserved fields cleanly.
            for key in yamlMap.keys.sorted() {
                guard QuickActionPropertySpec.isSupportedKey(key),
                      let scalar = scalarString(from: yamlMap[key])
                else {
                    continue
                }
                let substituted = substitutePlaceholders(scalar, context: context)
                working = applyConfiguredProperty(
                    key: key,
                    value: substituted,
                    allowEmptyScalar: false,
                    roster: context.roster,
                    to: working
                )
            }
        }

        // 5. Apply quick action configured properties (overriding template values on matching keys).
        for spec in action.properties {
            let trimmedKey = spec.key.trimmingCharacters(in: .whitespacesAndNewlines)
            guard QuickActionPropertySpec.isSupportedKey(trimmedKey) else { continue }
            let resolvedValue: String = {
                if let rawDefault = spec.defaultValue {
                    return substitutePlaceholders(rawDefault, context: context)
                }
                return ""
            }()
            working = applyConfiguredProperty(
                key: trimmedKey,
                value: resolvedValue,
                allowEmptyScalar: !spec.allowedValues.isEmpty,
                roster: context.roster,
                to: working
            )
        }

        let slug = suggestedSlug(actionName: action.name, renderedTitle: finalTitle)
        return RenderedNote(markdown: working, title: finalTitle, suggestedSlug: slug)
    }

    private static func applyConfiguredProperty(
        key: String,
        value: String,
        allowEmptyScalar: Bool,
        roster: HouseholdRoster?,
        to markdown: String
    ) -> String {
        let normKey = NoteDocument.normalizedKey(key)
        if normKey == "type" {
            if !value.isEmpty {
                return (try? NoteDocument(markdown).settingType(value)) ?? markdown
            }
            if allowEmptyScalar {
                return applyProperty(key: "type", value: "", to: markdown)
            }
            return markdown
        }
        if normKey == "icon" {
            guard !value.isEmpty else { return markdown }
            return (try? NoteDocument(markdown).settingRawIconProperty(value)) ?? markdown
        }
        if normKey == "assigned to" {
            guard !value.isEmpty else { return markdown }
            let resolvedRef = resolveMemberReference(value, roster: roster)
            return (try? NoteDocument(markdown).settingPerson(.assignedTo, reference: resolvedRef)) ?? markdown
        }
        if NoteDocument.BuiltInField.isDueKey(key) {
            guard !value.isEmpty, NoteDocument.isValidISODate(value) else { return markdown }
            return (try? NoteDocument(markdown).settingDueDate(value)) ?? markdown
        }
        if NoteDocument.BuiltInField.isDateKey(key) {
            guard !value.isEmpty, let iso = NoteDocument.extractCalendarISODate(from: value) else { return markdown }
            return (try? NoteDocument(markdown).settingCalendarDate(iso)) ?? markdown
        }
        if NoteDocument.BuiltInField.isDateRangeKey(key) {
            guard !value.isEmpty, let range = WorkspaceDateRange.parse(value) else { return markdown }
            return (try? NoteDocument(markdown).settingDateRange(range)) ?? markdown
        }
        guard !NoteDocument.BuiltInField.isReserved(key) else { return markdown }
        if !value.isEmpty || allowEmptyScalar {
            return applyProperty(key: key, value: value, to: markdown)
        }
        return markdown
    }

    private static func resolveMemberReference(_ raw: String, roster: HouseholdRoster?) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let roster, !trimmed.isEmpty else { return trimmed }
        if let member = roster.member(for: trimmed) {
            return member.reference(in: roster)
        }
        if let match = roster.choices.first(where: {
            $0.name.caseInsensitiveCompare(trimmed) == .orderedSame
                || $0.choiceLabel(in: roster).caseInsensitiveCompare(trimmed) == .orderedSame
        }) {
            return match.reference(in: roster)
        }
        return trimmed
    }

    private static func extractTemplateFrontmatterAndBody(
        from markdown: String,
        parsed: NoteDocument
    ) -> (yamlMap: [String: Any], body: String) {
        if parsed.canEditProperties {
            return ([:], parsed.body)
        }
        // Handle opaque/multiline YAML frontmatter cleanly so raw `---...---` never leaks into the created note body.
        let lines = markdown.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        guard let first = lines.first,
              first.trimmingCharacters(in: .whitespacesAndNewlines) == "---"
        else {
            return ([:], markdown)
        }
        for idx in 1..<lines.count {
            let trimmed = lines[idx].trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed == "---" || trimmed == "..." {
                let yamlBlock = lines[1..<idx].joined(separator: "\n")
                let loaded = (try? Yams.load(yaml: yamlBlock) as? [String: Any]) ?? [:]
                let restLines = Array(lines.dropFirst(idx + 1))
                return (loaded, restLines.joined(separator: "\n"))
            }
        }
        return ([:], markdown)
    }

    private static func scalarString(from value: Any?) -> String? {
        switch value {
        case let str as String:
            return str.contains("\n") ? nil : str
        case let num as NSNumber:
            if CFGetTypeID(num) == CFBooleanGetTypeID() {
                return num.boolValue ? "true" : "false"
            }
            return num.stringValue
        default:
            return nil
        }
    }

    private static func applyProperty(key: String, value: String, to markdown: String) -> String {
        let doc = NoteDocument(markdown)
        let norm = NoteDocument.normalizedKey(key)
        if let existing = doc.customProperties.first(where: { $0.id == norm }) {
            return (try? doc.settingProperty(key: key, value: value, renaming: existing.key)) ?? markdown
        }
        return (try? doc.settingProperty(key: key, value: value)) ?? markdown
    }

    static func suggestedSlug(actionName: String, renderedTitle: String) -> String {
        let trimmedTitle = renderedTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedTitle.isEmpty {
            let slug = WorkspacePath.slugify(trimmedTitle)
            if !slug.isEmpty { return slug }
        }
        var trimmedName = actionName.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmedName.lowercased()
        for prefix in ["new ", "add ", "create "] where lower.hasPrefix(prefix) {
            let stripped = String(trimmedName.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
            if !stripped.isEmpty {
                trimmedName = stripped
                break
            }
        }
        let slug = WorkspacePath.slugify(trimmedName)
        return slug.isEmpty ? "note" : slug
    }

    private static func splitLeadingHeading(from body: String) -> (heading: String?, rest: String) {
        let lines = body.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var firstNonEmptyIndex: Int?
        for (idx, line) in lines.enumerated() {
            if !line.trimmingCharacters(in: .whitespaces).isEmpty {
                firstNonEmptyIndex = idx
                break
            }
        }
        guard let idx = firstNonEmptyIndex else {
            return (nil, "")
        }
        let firstLine = lines[idx].trimmingCharacters(in: .whitespaces)
        if firstLine == "#" {
            let restLines = Array(lines.dropFirst(idx + 1))
            return ("", restLines.joined(separator: "\n"))
        }
        if firstLine.hasPrefix("# ") {
            let heading = String(firstLine.dropFirst(2)).trimmingCharacters(in: .whitespacesAndNewlines)
            let restLines = Array(lines.dropFirst(idx + 1))
            return (heading, restLines.joined(separator: "\n"))
        }
        return (nil, body)
    }
}
