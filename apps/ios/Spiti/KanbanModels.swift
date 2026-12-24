import Foundation

enum KanbanColumnColor: String, Codable, CaseIterable, Identifiable, Hashable, Sendable {
    case blue
    case indigo
    case purple
    case pink
    case red
    case orange
    case yellow
    case green
    case teal
    case slate

    var id: String { rawValue }

    var label: String {
        switch self {
        case .blue: return "Blue"
        case .indigo: return "Indigo"
        case .purple: return "Purple"
        case .pink: return "Pink"
        case .red: return "Red"
        case .orange: return "Orange"
        case .yellow: return "Yellow"
        case .green: return "Green"
        case .teal: return "Teal"
        case .slate: return "Slate"
        }
    }
}

/// Writable mutations derived from a Kanban column's `FilterGroup` when moving or creating a card.
enum KanbanColumnWriteAction: Equatable, Hashable, Sendable {
    case setProperty(key: String, value: String)
    case removeProperty(key: String)
    case setPropertyToCurrentUser(key: String)
    case addTags([String])
    case moveToDirectory(String)
}

enum KanbanChildNotesMode: String, Codable, CaseIterable, Identifiable, Hashable, Sendable {
    case separate
    case grouped
    case hidden

    var id: String { rawValue }

    var label: String {
        switch self {
        case .separate: return "Separate"
        case .grouped: return "Grouped"
        case .hidden: return "Hidden"
        }
    }

    var accessibilityDescription: String {
        switch self {
        case .separate:
            return "Separate cards. Every matching nested note appears as its own card in its column."
        case .grouped:
            return "Grouped under parent. Direct matching child notes attach as compact rows at the bottom of their parent card."
        case .hidden:
            return "Hidden. Matching child notes are omitted and only top-level matching notes appear as cards."
        }
    }

    init(from decoder: Decoder) throws {
        let single = try decoder.singleValueContainer()
        let raw = try single.decode(String.self)
        if let parsed = KanbanChildNotesMode(rawValue: raw) {
            self = parsed
            return
        }
        if decoder.requiresCanonicalViewQuery {
            throw ViewQueryError.invalid("Unknown Kanban childNotes mode '\(raw)'. Use separate, grouped, or hidden.")
        }
        self = .separate
    }

    func encode(to encoder: Encoder) throws {
        var single = encoder.singleValueContainer()
        try single.encode(rawValue)
    }
}

struct KanbanColumn: Codable, Equatable, Hashable, Identifiable, Sendable {
    var id: String
    var title: String
    var color: KanbanColumnColor
    var startsFolded: Bool
    var isFallback: Bool
    var filter: FilterGroup
    var childPropertyKey: String?

    init(
        id: String = UUID().uuidString,
        title: String,
        color: KanbanColumnColor = .blue,
        startsFolded: Bool = false,
        isFallback: Bool = false,
        filter: FilterGroup = FilterGroup(),
        childPropertyKey: String? = nil
    ) {
        self.id = id
        self.title = title
        self.color = color
        self.startsFolded = startsFolded
        self.isFallback = isFallback
        self.filter = isFallback ? FilterGroup() : filter
        self.childPropertyKey = Self.normalizedChildPropertyKey(childPropertyKey)
    }

    private enum CodingKeys: String, CodingKey, CaseIterable {
        case id
        case title
        case color
        case startsFolded
        case isFallback
        case filter
        case childPropertyKey
    }

    init(from decoder: Decoder) throws {
        try decoder.rejectUnknownViewFields(CodingKeys.allCases.map(\.stringValue))
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
        color = try c.decode(KanbanColumnColor.self, forKey: .color)
        startsFolded = try c.decodeIfPresent(Bool.self, forKey: .startsFolded) ?? false
        isFallback = try c.decodeIfPresent(Bool.self, forKey: .isFallback) ?? false
        let decodedFilter = try c.decodeIfPresent(FilterGroup.self, forKey: .filter) ?? FilterGroup()
        filter = isFallback ? FilterGroup() : decodedFilter
        childPropertyKey = Self.normalizedChildPropertyKey(
            try c.decodeIfPresent(String.self, forKey: .childPropertyKey)
        )
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(title, forKey: .title)
        try c.encode(color, forKey: .color)
        try c.encode(startsFolded, forKey: .startsFolded)
        if isFallback {
            try c.encode(true, forKey: .isFallback)
        }
        if !isFallback, !filter.children.isEmpty {
            try c.encode(filter, forKey: .filter)
        }
        if let key = trimmedChildPropertyKey {
            try c.encode(key, forKey: .childPropertyKey)
        }
    }

    static func == (lhs: KanbanColumn, rhs: KanbanColumn) -> Bool {
        lhs.id == rhs.id
            && lhs.title == rhs.title
            && lhs.color == rhs.color
            && lhs.startsFolded == rhs.startsFolded
            && lhs.isFallback == rhs.isFallback
            && lhs.childPropertyKey == rhs.childPropertyKey
            && lhs.filter.semanticallyEquals(rhs.filter)
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
        hasher.combine(title)
        hasher.combine(color)
        hasher.combine(startsFolded)
        hasher.combine(isFallback)
        hasher.combine(childPropertyKey)
        filter.hashSemantically(into: &hasher)
    }

    static func normalizedChildPropertyKey(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    var trimmedChildPropertyKey: String? {
        Self.normalizedChildPropertyKey(childPropertyKey)
    }

    var trimmedTitle: String {
        title.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var hasMatchingCriteria: Bool {
        !isFallback && !filter.children.isEmpty
    }

    var isValid: Bool {
        guard !trimmedTitle.isEmpty else { return false }
        if isFallback { return true }
        return !filter.children.isEmpty
    }

    var acceptsCardDrop: Bool {
        !isFallback && !extractWriteActions().isEmpty
    }

    static func defaultFallback(startsFolded: Bool = false) -> KanbanColumn {
        KanbanColumn(
            id: KanbanBoardConfig.maybeColumnID,
            title: "Maybe?",
            color: .indigo,
            startsFolded: startsFolded,
            isFallback: true,
            filter: FilterGroup()
        )
    }

    /// Walks `filter` (across both `all` and `any` groups) and extracts every writable mutation
    /// (path directory moves, property values/removals, assignee changes, and tags) while skipping
    /// read-only predicates like `created_at`, `updated_at`, `presence`, or negations.
    func extractWriteActions() -> [KanbanColumnWriteAction] {
        guard !isFallback else { return [] }
        var actions: [KanbanColumnWriteAction] = []

        func visit(_ group: FilterGroup) {
            for node in group.children {
                switch node {
                case .group(let nested):
                    visit(nested)
                case .rule(let rule):
                    appendAction(for: rule, into: &actions)
                }
            }
        }

        visit(filter)
        return actions
    }

    private func appendAction(for rule: FilterRule, into actions: inout [KanbanColumnWriteAction]) {
        switch rule.field {
        case .path:
            guard rule.op == .startsWith || rule.op == .equals || rule.op == .inList else { return }
            guard let raw = rule.value.listValue.first?.trimmingCharacters(in: CharacterSet(charactersIn: "/ ")),
                  !raw.isEmpty else { return }
            let dir = raw.lowercased().hasSuffix(".md")
                ? WorkspacePath.parentDirectory(of: "/\(raw)").trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
                : raw
            if !dir.isEmpty {
                actions.append(.moveToDirectory(dir))
            }

        case .tags:
            guard rule.op == .equals || rule.op == .inList else { return }
            let tags = rule.value.listValue
                .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "# \t\n")) }
                .filter { !$0.isEmpty }
            if !tags.isEmpty {
                actions.append(.addTags(tags))
            }

        case .property(let rawKey):
            let key = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !key.isEmpty,
                  NoteDocument.isValidKey(key),
                  !PropertySchema.isSystemKey(key) else { return }
            if rule.op == .isEmpty {
                actions.append(.removeProperty(key: key))
            } else if rule.op == .equals || rule.op == .inList {
                if case .date = rule.value { return }
                guard let val = rule.value.listValue.first?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !val.isEmpty else { return }
                if val.lowercased() == ViewAssigneeToken.currentUser {
                    actions.append(.setPropertyToCurrentUser(key: key))
                } else {
                    actions.append(.setProperty(key: key, value: val))
                }
            }

        default:
            break
        }
    }
}

enum KanbanNoteOpenTarget: String, Codable, CaseIterable, Identifiable, Hashable, Sendable {
    case currentPane = "current_pane"
    case splitRight = "split_right"
    case splitBelow = "split_below"
    case foregroundTab = "foreground_tab"
    case backgroundTab = "background_tab"
    case newWindow = "new_window"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .currentPane: return "Current Pane"
        case .splitRight: return "Split Right"
        case .splitBelow: return "Split Below"
        case .foregroundTab: return "Foreground Tab"
        case .backgroundTab: return "Background Tab"
        case .newWindow: return "New Window"
        }
    }

    var systemImage: String {
        switch self {
        case .currentPane: return "rectangle"
        case .splitRight: return "rectangle.split.2x1"
        case .splitBelow: return "rectangle.split.1x2"
        case .foregroundTab: return "plus.rectangle.on.rectangle"
        case .backgroundTab: return "rectangle.on.rectangle"
        case .newWindow: return "macwindow.badge.plus"
        }
    }
}

struct KanbanBoardConfig: Codable, Equatable, Hashable, Sendable {
    static let maybeColumnID = "__maybe__"
    static let defaultNotNowID = "not-now"
    static let defaultDoneID = "done"

    var columns: [KanbanColumn]
    var childNotes: KanbanChildNotesMode
    var openTarget: KanbanNoteOpenTarget

    init(
        columns: [KanbanColumn],
        childNotes: KanbanChildNotesMode = .separate,
        openTarget: KanbanNoteOpenTarget = .currentPane
    ) {
        self.columns = columns
        self.childNotes = childNotes
        self.openTarget = openTarget
    }

    private enum CodingKeys: String, CodingKey, CaseIterable {
        case columns
        case childNotes
        case openTarget
    }

    init(from decoder: Decoder) throws {
        try decoder.rejectUnknownViewFields(CodingKeys.allCases.map(\.stringValue))
        let c = try decoder.container(keyedBy: CodingKeys.self)
        columns = try c.decode([KanbanColumn].self, forKey: .columns)
        childNotes = try c.decodeIfPresent(KanbanChildNotesMode.self, forKey: .childNotes) ?? .separate
        openTarget = try c.decodeIfPresent(KanbanNoteOpenTarget.self, forKey: .openTarget) ?? .currentPane
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(columns, forKey: .columns)
        if childNotes != .separate {
            try c.encode(childNotes, forKey: .childNotes)
        }
        if openTarget != .currentPane {
            try c.encode(openTarget, forKey: .openTarget)
        }
    }

    mutating func setColumnFolded(_ folded: Bool, forBucketID bucketID: String) {
        if let idx = columns.firstIndex(where: { $0.id == bucketID }) {
            columns[idx].startsFolded = folded
        }
    }

    @discardableResult
    mutating func moveColumn(id sourceID: String, toPositionOf targetID: String) -> Bool {
        guard sourceID != targetID,
              let fromIndex = columns.firstIndex(where: { $0.id == sourceID }),
              let toIndex = columns.firstIndex(where: { $0.id == targetID }) else {
            return false
        }
        let moved = columns.remove(at: fromIndex)
        columns.insert(moved, at: toIndex)
        return true
    }

    @discardableResult
    mutating func reorderColumns(to orderedIDs: [String]) -> Bool {
        let byID = Dictionary(uniqueKeysWithValues: columns.map { ($0.id, $0) })
        var seen: Set<String> = []
        var reordered: [KanbanColumn] = []
        reordered.reserveCapacity(columns.count)
        for id in orderedIDs where seen.insert(id).inserted {
            if let column = byID[id] {
                reordered.append(column)
            }
        }
        for column in columns where !seen.contains(column.id) {
            reordered.append(column)
        }
        guard reordered.map(\.id) != columns.map(\.id) else { return false }
        columns = reordered
        return true
    }

    static var fizzyDefaults: KanbanBoardConfig {
        KanbanBoardConfig(
            columns: [
                KanbanColumn(
                    id: defaultNotNowID,
                    title: "Not Now",
                    color: .slate,
                    startsFolded: true,
                    filter: FilterGroup(children: [
                        .rule(FilterRule(id: "not-now-status", field: .property("status"), op: .equals, value: .string("not-now")))
                    ])
                ),
                .defaultFallback(startsFolded: false),
                KanbanColumn(
                    id: defaultDoneID,
                    title: "Done",
                    color: .green,
                    startsFolded: true,
                    filter: FilterGroup(children: [
                        .rule(FilterRule(id: "done-status", field: .property("status"), op: .equals, value: .string("done")))
                    ])
                )
            ]
        )
    }
}

/// Static satisfiability validator for Kanban column rules against a resolved view's `where` filter.
/// Prevents unreachable columns (where no note could simultaneously satisfy the view filter and the column rules)
/// and selects a satisfiable conjunctive branch for card creation defaults.
enum KanbanColumnValidator {
    private static let maxDNFBranches = 64

    private enum ColumnConstraint: Equatable {
        case empty(displayKey: String)
        case value(displayKey: String, value: String)
        case currentUser(displayKey: String)

        var displayKey: String {
            switch self {
            case .empty(let key), .value(let key, _), .currentUser(let key):
                return key
            }
        }
    }

    static func validate(
        columns: [KanbanColumn],
        against viewFilter: FilterGroup
    ) -> [String: String] {
        var issues: [String: String] = [:]
        for column in columns {
            if let issue = validate(column: column, against: viewFilter) {
                issues[column.id] = issue
            }
        }
        return issues
    }

    static func validate(
        column: KanbanColumn,
        against viewFilter: FilterGroup
    ) -> String? {
        if let internalConflict = extractColumnConstraints(for: column).conflict {
            return internalConflict
        }
        guard let branches = expandDNF(viewFilter, limit: maxDNFBranches) else {
            return nil
        }
        guard !branches.isEmpty else { return nil }
        let constraints = extractColumnConstraints(for: column).constraints

        var reasons: [String] = []
        for branch in branches {
            if let reason = branchConflictReason(branch: branch, constraints: constraints) {
                if !reasons.contains(reason) {
                    reasons.append(reason)
                }
            } else {
                return nil
            }
        }
        if reasons.isEmpty {
            return "This column's rules can never match notes in this view."
        }
        if reasons.count == 1 {
            return "Unreachable column: \(reasons[0])."
        }
        return "Unreachable column: \(reasons.joined(separator: "; "))."
    }

    static func bestSatisfiableBranch(
        for column: KanbanColumn?,
        in viewFilter: FilterGroup
    ) -> [FilterRule]? {
        guard let branches = expandDNF(viewFilter, limit: maxDNFBranches), !branches.isEmpty else {
            return nil
        }
        let constraints: [String: ColumnConstraint]
        if let column {
            let extracted = extractColumnConstraints(for: column)
            if extracted.conflict != nil { return nil }
            constraints = extracted.constraints
        } else {
            constraints = [:]
        }

        let satisfiable = branches.filter { branch in
            branchConflictReason(branch: branch, constraints: constraints) == nil
        }
        guard !satisfiable.isEmpty else { return nil }

        // Prefer branches that introduce the fewest path constraints (so e.g. `status = planning`
        // uses the `status exists` branch rather than forcing `/inbox`), then fewest total rules.
        return satisfiable.min { lhs, rhs in
            let lhsPathCount = lhs.filter { $0.field == .path && ($0.op == .startsWith || $0.op == .equals || $0.op == .inList) }.count
            let rhsPathCount = rhs.filter { $0.field == .path && ($0.op == .startsWith || $0.op == .equals || $0.op == .inList) }.count
            if lhsPathCount != rhsPathCount {
                return lhsPathCount < rhsPathCount
            }
            return lhs.count < rhs.count
        }
    }

    private static func extractColumnConstraints(
        for column: KanbanColumn
    ) -> (constraints: [String: ColumnConstraint], conflict: String?) {
        guard !column.isFallback, column.filter.match == .all else { return ([:], nil) }
        var map: [String: ColumnConstraint] = [:]
        for node in column.filter.children {
            guard case .rule(let rule) = node else { continue }
            let displayKey: String
            let next: ColumnConstraint
            switch rule.field {
            case .property(let rawKey):
                displayKey = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !displayKey.isEmpty else { continue }
                if rule.op == .isEmpty {
                    next = .empty(displayKey: displayKey)
                } else if (rule.op == .equals || rule.op == .inList),
                          rule.value.listValue.count == 1,
                          let raw = rule.value.listValue.first?.trimmingCharacters(in: .whitespacesAndNewlines),
                          !raw.isEmpty {
                    if raw.lowercased() == ViewAssigneeToken.currentUser {
                        next = .currentUser(displayKey: displayKey)
                    } else {
                        next = .value(displayKey: displayKey, value: raw)
                    }
                } else {
                    continue
                }
            default:
                continue
            }

            let key = displayKey.lowercased()
            if let existing = map[key] {
                switch (existing, next) {
                case (.empty, .empty), (.currentUser, .currentUser):
                    break
                case (.value(_, let a), .value(_, let b)) where a.caseInsensitiveCompare(b) == .orderedSame:
                    break
                default:
                    return ([:], "Column has conflicting filters for '\(displayKey)'.")
                }
            } else {
                map[key] = next
            }
        }
        return (map, nil)
    }

    private static func expandDNF(_ group: FilterGroup, limit: Int) -> [[FilterRule]]? {
        guard !group.children.isEmpty else { return [[]] }
        switch group.match {
        case .any:
            var result: [[FilterRule]] = []
            for child in group.children {
                guard let childBranches = expandChild(child, limit: limit) else { return nil }
                result.append(contentsOf: childBranches)
                if result.count > limit { return nil }
            }
            return result
        case .all:
            var acc: [[FilterRule]] = [[]]
            for child in group.children {
                guard let childBranches = expandChild(child, limit: limit) else { return nil }
                var next: [[FilterRule]] = []
                next.reserveCapacity(min(limit, acc.count * childBranches.count))
                for lhs in acc {
                    for rhs in childBranches {
                        next.append(lhs + rhs)
                        if next.count > limit { return nil }
                    }
                }
                acc = next
            }
            return acc
        }
    }

    private static func expandChild(_ node: FilterNode, limit: Int) -> [[FilterRule]]? {
        switch node {
        case .rule(let rule):
            return [[rule]]
        case .group(let group):
            return expandDNF(group, limit: limit)
        }
    }

    private static func branchConflictReason(
        branch: [FilterRule],
        constraints: [String: ColumnConstraint]
    ) -> String? {
        if let pathReason = pathConflictReason(in: branch) {
            return pathReason
        }
        for rule in branch {
            switch rule.field {
            case .property(let rawKey):
                let key = rawKey.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                guard let constraint = constraints[key] else { continue }
                if let reason = propertyConflictReason(rule: rule, constraint: constraint) {
                    return reason
                }
            default:
                continue
            }
        }
        return nil
    }

    private static func normalizePath(_ raw: String) -> String {
        raw.trimmingCharacters(in: CharacterSet(charactersIn: "/ ")).lowercased()
    }

    private static func isPath(_ path: String, under prefix: String) -> Bool {
        if prefix.isEmpty { return true }
        return path == prefix || path.hasPrefix(prefix + "/")
    }

    private static func isPathExcluded(_ candidate: String, excludedPrefixSet: Set<String>) -> Bool {
        guard !excludedPrefixSet.isEmpty else { return false }
        if excludedPrefixSet.contains(candidate) { return true }
        var end = candidate.endIndex
        while let slash = candidate[..<end].lastIndex(of: "/") {
            if excludedPrefixSet.contains(String(candidate[..<slash])) {
                return true
            }
            end = slash
        }
        return false
    }

    private static func pathConflictReason(in branch: [FilterRule]) -> String? {
        var requiredPrefixes: [String] = []
        var requiredExact: String?
        var excludedPrefixes: [String] = []
        var excludedExact: Set<String> = []
        var requiredInLists: [[String]] = []

        // This check reasons about whole subtrees. Bounded rules are checked
        // against the actual candidate path when the View is evaluated.
        for rule in branch where rule.field == .path && rule.value.maxPathDepth == nil {
            switch rule.op {
            case .startsWith:
                let p = normalizePath(rule.value.stringValue)
                if !p.isEmpty { requiredPrefixes.append(p) }
            case .equals:
                let p = normalizePath(rule.value.stringValue)
                if !p.isEmpty {
                    if let existing = requiredExact, existing != p {
                        return "path cannot equal both '/\(existing)' and '/\(p)'"
                    }
                    requiredExact = p
                }
            case .notEquals:
                let p = normalizePath(rule.value.stringValue)
                if !p.isEmpty { excludedExact.insert(p) }
            case .inList:
                let list = rule.value.listValue.map(normalizePath).filter { !$0.isEmpty }
                if !list.isEmpty { requiredInLists.append(list) }
            case .notInList:
                let list = rule.value.listValue.map(normalizePath).filter { !$0.isEmpty }
                excludedPrefixes.append(contentsOf: list)
            default:
                break
            }
        }

        // Pairwise check required prefixes: two `path under` constraints are compatible iff one is under the other.
        for i in 0..<requiredPrefixes.count {
            for j in (i + 1)..<requiredPrefixes.count {
                let a = requiredPrefixes[i]
                let b = requiredPrefixes[j]
                if !isPath(a, under: b) && !isPath(b, under: a) {
                    return "path cannot be under both '/\(a)' and '/\(b)'"
                }
            }
        }

        let deepestRequired = requiredPrefixes.max(by: { $0.count < $1.count }) ?? ""

        if let exact = requiredExact {
            if !isPath(exact, under: deepestRequired) {
                return "path '/\(exact)' is not under '/\(deepestRequired)'"
            }
            if excludedExact.contains(exact) {
                return "path '/\(exact)' is excluded"
            }
            if let ex = excludedPrefixes.first(where: { isPath(exact, under: $0) }) {
                return "path '/\(exact)' is excluded by '/\(ex)'"
            }
        } else if !deepestRequired.isEmpty {
            if let ex = excludedPrefixes.first(where: { isPath(deepestRequired, under: $0) }) {
                return "path '/\(deepestRequired)' is excluded by '/\(ex)'"
            }
        }

        let excludedPrefixSet = Set(excludedPrefixes)
        for list in requiredInLists {
            let anyCompatible = list.contains { candidate in
                let prefixOK = deepestRequired.isEmpty || isPath(candidate, under: deepestRequired) || isPath(deepestRequired, under: candidate)
                let exactOK = requiredExact.map { isPath($0, under: candidate) } ?? true
                let notExcluded = !isPathExcluded(candidate, excludedPrefixSet: excludedPrefixSet)
                return prefixOK && exactOK && notExcluded
            }
            if !anyCompatible {
                return "required path filter conflicts with excluded or narrowed paths"
            }
        }
        return nil
    }

    private static func propertyConflictReason(
        rule: FilterRule,
        constraint: ColumnConstraint
    ) -> String? {
        let key = constraint.displayKey
        switch constraint {
        case .empty:
            switch rule.op {
            case .exists:
                return "'\(key)' must be empty, but the view requires '\(key)' to be set"
            case .equals:
                let val = rule.value.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
                if !val.isEmpty {
                    return "'\(key)' must be empty, but the view requires '\(key)' = '\(val)'"
                }
            case .contains, .startsWith:
                let val = rule.value.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
                if !val.isEmpty {
                    return "'\(key)' must be empty, but the view requires '\(key)' to match '\(val)'"
                }
            case .inList:
                let list = rule.value.listValue.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
                if !list.isEmpty {
                    return "'\(key)' must be empty, but the view requires '\(key)' to be set"
                }
            default:
                break
            }
        case .value(_, let colVal):
            let lowerCol = colVal.lowercased()
            switch rule.op {
            case .isEmpty:
                return "'\(key)' = '\(colVal)' conflicts with the view requiring '\(key)' to be empty"
            case .equals:
                let val = rule.value.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
                if !val.isEmpty && val.lowercased() != lowerCol {
                    return "'\(key)' = '\(colVal)' conflicts with the view requiring '\(key)' = '\(val)'"
                }
            case .notEquals:
                let val = rule.value.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
                if !val.isEmpty && val.lowercased() == lowerCol {
                    return "'\(key)' = '\(colVal)' is excluded by the view"
                }
            case .inList:
                let list = rule.value.listValue.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
                if !list.isEmpty && !list.contains(where: { $0.lowercased() == lowerCol }) {
                    return "'\(key)' = '\(colVal)' is not allowed by the view filter"
                }
            case .notInList:
                let list = rule.value.listValue.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
                if list.contains(where: { $0.lowercased() == lowerCol }) {
                    return "'\(key)' = '\(colVal)' is excluded by the view filter"
                }
            case .contains:
                let val = rule.value.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
                if !val.isEmpty && !lowerCol.contains(val.lowercased()) {
                    return "'\(key)' = '\(colVal)' does not contain '\(val)'"
                }
            case .startsWith:
                let val = rule.value.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
                if !val.isEmpty && !lowerCol.hasPrefix(val.lowercased()) {
                    return "'\(key)' = '\(colVal)' does not start with '\(val)'"
                }
            default:
                break
            }
        case .currentUser:
            if rule.op == .isEmpty {
                return "'\(key)' requires current user, but the view requires '\(key)' to be empty"
            }
        }
        return nil
    }
}
