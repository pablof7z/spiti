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

    static func updatedSharedDirectoryNodeForQuickActions(
        _ actions: [PathQuickAction],
        target: SettingsPathTarget,
        shared: [String: SettingsNode]
    ) -> (directoryPath: String, node: SettingsNode?) {
        let normalized = normalizePath(target.scopePath)
        let nextValue: [PathQuickAction]? = actions.isEmpty ? nil : actions

        let existingDirKey = shared.keys.first { normalizePath($0).lowercased() == normalized.lowercased() }
        let writeToOwnDirectory = target.isDirectory || normalized == "/" || existingDirKey != nil

        if writeToOwnDirectory {
            let dirPath = existingDirKey ?? normalized
            var node = existingDirKey.flatMap { shared[$0] } ?? SettingsNode()
            node.quickActions = nextValue
            return (dirPath, node.isEmpty ? nil : node)
        }

        guard let (parentDir, stem) = parentAndStem(of: normalized) else {
            let dirPath = existingDirKey ?? "/"
            var node = existingDirKey.flatMap { shared[$0] } ?? SettingsNode()
            node.quickActions = nextValue
            return (dirPath, node.isEmpty ? nil : node)
        }
        let existingParentKey = shared.keys.first { normalizePath($0).lowercased() == parentDir.lowercased() }
        let dirPath = existingParentKey ?? parentDir
        var parentNode = existingParentKey.flatMap { shared[$0] } ?? SettingsNode()
        var childNode = parentNode.child(named: stem) ?? SettingsNode()
        childNode.quickActions = nextValue
        parentNode.setChild(childNode.isEmpty ? nil : childNode, named: stem)
        return (dirPath, parentNode.isEmpty ? nil : parentNode)
    }
}

// MARK: - Path Quick Actions Resolver & Markdown Renderer

enum PathQuickActionResolver {
    struct RenderContext: Equatable, Sendable {
        let anchorDisplayName: String
        let anchorSlug: String
        let currentUserDisplayName: String
        let currentMemberReference: String?
        let now: Date

        init(
            anchorDisplayName: String,
            anchorSlug: String,
            currentUserDisplayName: String,
            currentMemberReference: String?,
            now: Date = Date()
        ) {
            self.anchorDisplayName = anchorDisplayName
            self.anchorSlug = anchorSlug
            self.currentUserDisplayName = currentUserDisplayName
            self.currentMemberReference = currentMemberReference
            self.now = now
        }
    }

    struct RenderedNote: Equatable, Sendable {
        let markdown: String
        let title: String
        let suggestedSlug: String
    }

    /// Validates whether a user-entered target path is safe (no `..` traversal or null/control chars).
    static func isValidTargetPath(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return true }
        if trimmed.contains("\\") || trimmed.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) {
            return false
        }
        let segments = trimmed.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        for segment in segments {
            if segment == ".." { return false }
        }
        return true
    }

    /// Resolves a quick action's `targetPath` relative to `anchorScopePath` (or workspace root if prefixed with `/`).
    /// Returns a normalized workspace directory path without leading/trailing `/` (empty string means workspace root).
    static func resolveTargetDirectory(targetPath: String, anchorScopePath: String) -> String {
        let trimmedTarget = targetPath.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedAnchor = LayeredSettingsResolver.normalizePath(anchorScopePath)
        let anchorSegments = normalizedAnchor
            .split(separator: "/", omittingEmptySubsequences: true)
            .map(String.init)

        guard isValidTargetPath(trimmedTarget) else {
            return anchorSegments.joined(separator: "/")
        }

        let targetSegments = trimmedTarget
            .split(separator: "/", omittingEmptySubsequences: true)
            .map(String.init)
            .filter { $0 != "." && !$0.isEmpty }

        if trimmedTarget.hasPrefix("/") {
            return targetSegments.joined(separator: "/")
        }
        return (anchorSegments + targetSegments).joined(separator: "/")
    }

    /// Resolves a template path (workspace-relative, or relative to `anchorScopePath` / `definedAtScopePath`).
    static func candidateTemplatePaths(
        templatePath: String,
        definedAtScopePath: String,
        anchorScopePath: String
    ) -> [String] {
        let trimmed = templatePath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, isValidTargetPath(trimmed) else { return [] }

        var candidates: [String] = []
        func appendNormalized(_ raw: String) {
            if let norm = WorkspacePath.normalize(raw), !candidates.contains(where: { $0.caseInsensitiveCompare(norm) == .orderedSame }) {
                candidates.append(norm)
            }
        }

        if trimmed.hasPrefix("/") {
            appendNormalized(String(trimmed.dropFirst()))
            return candidates
        }

        // Prefer workspace-relative exact path first (what note picker stores),
        // then anchor-relative, then defining-scope-relative.
        appendNormalized(trimmed)

        let anchorDir = resolveTargetDirectory(targetPath: "", anchorScopePath: anchorScopePath)
        if !anchorDir.isEmpty {
            appendNormalized("\(anchorDir)/\(trimmed)")
        }
        let definedDir = resolveTargetDirectory(targetPath: "", anchorScopePath: definedAtScopePath)
        if !definedDir.isEmpty {
            appendNormalized("\(definedDir)/\(trimmed)")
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
    /// inspecting Quick Actions whose resolved target directory contains `notePath`.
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

        // Walk deepest-first so closer actions win if two actions define choices for the same property key.
        for ancestorIndex in stride(from: chain.count - 1, through: 0, by: -1) {
            let ancestor = chain[ancestorIndex]
            let defined = combinedActionsDefined(
                atScopePath: ancestor,
                groupKey: groupKey,
                local: local,
                shared: shared
            )

            for (action, _) in defined {
                let propertiesWithChoices = action.properties.filter { !$0.allowedValues.isEmpty }
                guard !propertiesWithChoices.isEmpty else { continue }

                // Determine the anchor path for this action along `chain`.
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

                // If the action declares a specific `type` (e.g. `type: bug`) and the note has a different `type`, skip.
                if let actionType = action.declaredNoteType, !actionType.isEmpty,
                   let normalizedNoteType, !normalizedNoteType.isEmpty,
                   actionType != normalizedNoteType {
                    continue
                }

                for spec in propertiesWithChoices {
                    let normKey = spec.id
                    if resolved[normKey] == nil {
                        resolved[normKey] = spec.allowedValues
                    }
                }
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

        // 1. Determine raw template body (prefer template note over inline body template).
        let rawTemplateBody: String = {
            if let templateDoc {
                return substitutePlaceholders(templateDoc.body, context: context)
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

        // 4. Copy template note properties (excluding lock, archived, created_at, created by, views).
        if let templateDoc {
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
                working = (try? NoteDocument(working).settingPerson(.assignedTo, reference: assigned)) ?? working
            }
            for prop in templateDoc.customProperties {
                let norm = prop.id
                guard norm != "type" else { continue }
                let substituted = substitutePlaceholders(prop.value, context: context)
                working = applyProperty(key: prop.key, value: substituted, to: working)
            }
        }

        // 5. Apply quick action configured properties (overriding template values on matching keys).
        for spec in action.properties {
            let trimmedKey = spec.key.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedKey.isEmpty, NoteDocument.isValidKey(trimmedKey) else { continue }
            let normKey = NoteDocument.normalizedKey(trimmedKey)
            let resolvedValue: String = {
                if let rawDefault = spec.defaultValue {
                    return substitutePlaceholders(rawDefault, context: context)
                }
                return ""
            }()

            if normKey == "type" {
                if !resolvedValue.isEmpty {
                    working = (try? NoteDocument(working).settingType(resolvedValue)) ?? working
                }
            } else if normKey == "icon" {
                if !resolvedValue.isEmpty {
                    working = (try? NoteDocument(working).settingRawIconProperty(resolvedValue)) ?? working
                }
            } else if normKey == "assigned to" {
                if !resolvedValue.isEmpty {
                    working = (try? NoteDocument(working).settingPerson(.assignedTo, reference: resolvedValue)) ?? working
                }
            } else if normKey == "created by" {
                if !resolvedValue.isEmpty {
                    working = (try? NoteDocument(working).settingPerson(.createdBy, reference: resolvedValue)) ?? working
                }
            } else {
                // Keep empty scalar if allowedValues are defined so the picker row is immediately visible.
                if !resolvedValue.isEmpty || !spec.allowedValues.isEmpty {
                    working = applyProperty(key: trimmedKey, value: resolvedValue, to: working)
                }
            }
        }

        let slug = suggestedSlug(actionName: action.name, renderedTitle: finalTitle)
        return RenderedNote(markdown: working, title: finalTitle, suggestedSlug: slug)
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
        if firstLine.hasPrefix("# ") {
            let heading = String(firstLine.dropFirst(2)).trimmingCharacters(in: .whitespacesAndNewlines)
            let restLines = Array(lines.dropFirst(idx + 1))
            return (heading, restLines.joined(separator: "\n"))
        }
        return (nil, body)
    }
}
