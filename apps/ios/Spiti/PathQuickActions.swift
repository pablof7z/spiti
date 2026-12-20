import Foundation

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
    case newWindow = "new_window"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .splitRight: return "Split Right"
        case .splitBelow: return "Split Below"
        case .currentPane: return "Current Pane"
        case .newTab: return "New Tab"
        case .newWindow: return "New Window"
        }
    }
}

extension NoteDocument.DraftProperty.Source {
    init(templatePath: CanonicalLogicalPath?) {
        self = templatePath == nil ? .inline : .template
    }
}

extension PathQuickAction {
    var templateOverrides: TemplateOverrides {
        let source = NoteDocument.DraftProperty.Source(templatePath: templatePath)
        return TemplateOverrides(
            title: defaultTitle,
            body: bodyTemplate,
            fallbackName: Self.fallbackNoteName(from: name),
            properties: properties.compactMap { property in
                guard let kind = NoteDocument.DraftProperty(key: property.key, source: source),
                      let value = property.defaultValue else { return nil }
                return TemplateOverrides.Property(kind: kind, value: value)
            }
        )
    }

    static func fallbackNoteName(from name: String) -> String {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmedName.lowercased()
        for prefix in ["new ", "add ", "create "] where lower.hasPrefix(prefix) {
            let stripped = trimmedName.dropFirst(prefix.count).trimmingCharacters(in: .whitespacesAndNewlines)
            if !stripped.isEmpty { return stripped }
        }
        return trimmedName
    }
}

struct QuickActionPropertySpec: Codable, Equatable, Hashable, Identifiable, Sendable {
    var key: String
    var defaultValue: String?

    var id: String {
        NoteDocument.normalizedKey(key)
    }

    init(key: String, defaultValue: String? = nil) {
        self.key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedDefault = defaultValue?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.defaultValue = (trimmedDefault?.isEmpty == false) ? trimmedDefault : nil
    }

    private enum CodingKeys: String, CodingKey {
        case key
        case defaultValue = "value"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let rawKey = try container.decode(String.self, forKey: .key)
        let rawDefault = try container.decodeIfPresent(String.self, forKey: .defaultValue)
        self.init(key: rawKey, defaultValue: rawDefault)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(key, forKey: .key)
        if let defaultValue, !defaultValue.isEmpty {
            try container.encode(defaultValue, forKey: .defaultValue)
        }
    }

    static func isSupportedKey(_ key: String, source: NoteDocument.DraftProperty.Source = .inline) -> Bool {
        NoteDocument.DraftProperty(key: key, source: source) != nil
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
    var templatePath: CanonicalLogicalPath?
    var bodyTemplate: String?
    var defaultTitle: String?
    var openMode: QuickActionOpenMode
    var properties: [QuickActionPropertySpec]
    var order: Int

    init(
        id: String,
        name: String,
        icon: String = Self.defaultIcon,
        scope: QuickActionScope = .thisPath,
        targetPath: String = "",
        templatePath: CanonicalLogicalPath? = nil,
        bodyTemplate: String? = nil,
        defaultTitle: String? = nil,
        openMode: QuickActionOpenMode = .splitRight,
        properties: [QuickActionPropertySpec] = [],
        order: Int = 0
    ) {
        self.id = id.trimmingCharacters(in: .whitespacesAndNewlines)
        self.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedIcon = icon.trimmingCharacters(in: .whitespacesAndNewlines)
        self.icon = trimmedIcon.isEmpty ? Self.defaultIcon : trimmedIcon
        self.scope = scope
        self.targetPath = targetPath.trimmingCharacters(in: .whitespacesAndNewlines)
        self.templatePath = templatePath
        let trimmedBody = bodyTemplate?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.bodyTemplate = (trimmedBody?.isEmpty == false) ? bodyTemplate : nil
        let trimmedTitle = defaultTitle?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.defaultTitle = (trimmedTitle?.isEmpty == false) ? trimmedTitle : nil
        self.openMode = openMode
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
        let templatePath = try container.decodeIfPresent(CanonicalLogicalPath.self, forKey: .templatePath)
        let bodyTemplate = try container.decodeIfPresent(String.self, forKey: .bodyTemplate)
        let defaultTitle = try container.decodeIfPresent(String.self, forKey: .defaultTitle)
        let openMode = try container.decodeIfPresent(QuickActionOpenMode.self, forKey: .openMode) ?? .splitRight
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
        try container.encodeIfPresent(templatePath, forKey: .templatePath)
        if let bodyTemplate, !bodyTemplate.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            try container.encode(bodyTemplate, forKey: .bodyTemplate)
        }
        if let defaultTitle, !defaultTitle.isEmpty {
            try container.encode(defaultTitle, forKey: .defaultTitle)
        }
        try container.encode(openMode, forKey: .openMode)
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
}

enum QuickActionSurface: Equatable, Sendable {
    case sidebarRow
    case pageHeader
    case commandPalette
}

struct ResolvedPathQuickAction: Equatable, Hashable, Identifiable, Sendable {
    let action: PathQuickAction
    let definedAtScopePath: CanonicalLogicalPath
    let anchorScopePath: CanonicalLogicalPath
    let targetDirectory: String
    let isPersonal: Bool

    var id: String {
        "\(definedAtScopePath.rawValue)::\(action.id.lowercased())::\(anchorScopePath.rawValue)"
    }

    var launcherCommandID: String {
        "quick-action.\(definedAtScopePath.rawValue).\(action.id.lowercased())"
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

// MARK: - Path Quick Actions Resolver

enum PathQuickActionResolver {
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

    /// Collects actions explicitly defined at `scopePath`, merging personal over shared for matching IDs.
    static func combinedActionsDefined(
        atScopePath scopePath: String,
        groupKey: String,
        local: LocalSettingsDocument,
        shared: [String: SettingsNode]
    ) -> [(action: PathQuickAction, isPersonal: Bool)] {
        let normalized = LayeredSettingsResolver.normalizePath(scopePath)
        let sharedList = LayeredSettingsResolver.explicitSharedQuickActions(
            at: normalized,
            in: shared
        )
        var seenIDs: Set<String> = []
        var combined: [(action: PathQuickAction, isPersonal: Bool)] = []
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
        struct ActionAnchor: Hashable {
            let actionID: String
            let scope: CanonicalLogicalPath
        }
        var seenActionIDs: Set<ActionAnchor> = []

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

            let definedScope = CanonicalLogicalPath(ancestor)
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
                let anchorScope = CanonicalLogicalPath(anchor)
                let dedupeKey = ActionAnchor(actionID: action.id.lowercased(), scope: anchorScope)
                guard seenActionIDs.insert(dedupeKey).inserted else { continue }

                let targetDir = resolveTargetDirectory(targetPath: action.targetPath, anchorScopePath: anchor)
                results.append(ResolvedPathQuickAction(
                    action: action,
                    definedAtScopePath: definedScope,
                    anchorScopePath: anchorScope,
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
        let canonicalScope = CanonicalLogicalPath(normalized)
        return resolveActions(
            forScopePath: normalized,
            surface: .pageHeader,
            groupKey: groupKey,
            local: local,
            shared: shared
        ).filter {
            $0.definedAtScopePath != canonicalScope
        }
    }
}
