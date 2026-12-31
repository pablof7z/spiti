import Foundation

public enum ViewPresentation: String, Codable, CaseIterable, Identifiable, Hashable, Sendable {
    case notes
    case todos
    case calendar
    case contacts
    case kanban

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .notes: return "Notes"
        case .todos: return "Todos"
        case .calendar: return "Calendar"
        case .contacts: return "Contacts"
        case .kanban: return "Kanban"
        }
    }

    public var defaultIcon: String {
        switch self {
        case .notes: return "doc.text.magnifyingglass"
        case .todos: return "checklist"
        case .calendar: return "calendar"
        case .contacts: return "person.crop.circle"
        case .kanban: return "rectangle.split.3x1"
        }
    }
}

public enum NotesViewLayout: String, Codable, CaseIterable, Identifiable, Hashable, Sendable {
    case list
    case cards

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .list: return "List"
        case .cards: return "Cards"
        }
    }

    public var systemImage: String {
        switch self {
        case .list: return "list.bullet"
        case .cards: return "square.grid.2x2"
        }
    }
}

public enum TodoViewLayout: String, Codable, CaseIterable, Identifiable, Hashable, Sendable {
    case nested
    case grouped
    case list

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .nested: return "Nested"
        case .grouped: return "Grouped"
        case .list: return "List"
        }
    }

    public var systemImage: String {
        switch self {
        case .nested: return "list.bullet.indent"
        case .grouped: return "list.bullet"
        case .list: return "list.bullet.rectangle"
        }
    }
}

public enum CalendarViewLayout: String, Codable, CaseIterable, Identifiable, Hashable, Sendable {
    case month
    case agenda

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .month: return "Month"
        case .agenda: return "Agenda"
        }
    }
}

public struct NotePresenceInfo: Equatable, Hashable, Sendable {
    public let activeCount: Int
    public let lastSeenAt: Date

    public init(
        activeCount: Int,
        lastSeenAt: Date
    ) {
        self.activeCount = activeCount
        self.lastSeenAt = lastSeenAt
    }
}

public struct RowPropertyKey: Hashable, Codable, Sendable {
    public let rawValue: String

    public static let status = Self(rawValue: "status")
    public static let updatedAt = Self(rawValue: "updated_at")
    public static let unread = Self(rawValue: "unread")

    public static func custom(_ name: String) -> Self {
        Self(rawValue: "property:" + PropertySchema.normalizeKey(name))
    }

    public var customName: String? {
        let prefix = "property:"
        return rawValue.hasPrefix(prefix) ? String(rawValue.dropFirst(prefix.count)) : nil
    }

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        let key = Self(rawValue: raw)
        self = key.customName.map(Self.custom) ?? key
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    public static func unique(_ selection: [Self]?) -> [Self]? {
        guard let selection else { return nil }
        var seen = Set<Self>()
        return selection.filter { seen.insert($0).inserted }
    }
}

public struct WorkspaceView: Codable, Equatable, Hashable, Identifiable, Sendable {
    /// Canonical workspace note path (e.g. `"/views/todos.md"`), or a synthetic ID for ad-hoc Search/CLI queries.
    public var id: String
    public var title: String
    public var icon: String?
    /// Optional path to a base view note (max 1 level of extension).
    public var extendsPath: String?
    public var filter: FilterGroup

    public var sort: SortSpec
    public var viewAs: ViewPresentation
    public var notesLayout: NotesViewLayout
    public var todoLayout: TodoViewLayout
    public var calendarLayout: CalendarViewLayout
    public var kanbanConfig: KanbanBoardConfig?
    public var showMatchingCount: Bool
    public var showUnreadIndicator: Bool
    public var rowProperties: [RowPropertyKey]?

    public init(
        id: String = UUID().uuidString,
        title: String,
        icon: String? = nil,
        extendsPath: String? = nil,
        filter: FilterGroup = FilterGroup(),

        sort: SortSpec = .defaultRecent,
        viewAs: ViewPresentation = .notes,
        notesLayout: NotesViewLayout = .list,
        todoLayout: TodoViewLayout = .nested,
        calendarLayout: CalendarViewLayout = .month,
        kanbanConfig: KanbanBoardConfig? = nil,
        showMatchingCount: Bool = true,
        showUnreadIndicator: Bool = false,
        rowProperties: [RowPropertyKey]? = nil
    ) {
        self.id = id
        self.title = title
        self.icon = icon
        self.extendsPath = extendsPath
        self.filter = filter

        self.sort = sort
        self.viewAs = viewAs
        self.notesLayout = notesLayout
        self.todoLayout = todoLayout
        self.calendarLayout = calendarLayout
        self.kanbanConfig = kanbanConfig
        self.showMatchingCount = showMatchingCount
        self.showUnreadIndicator = showUnreadIndicator
        self.rowProperties = RowPropertyKey.unique(rowProperties)
    }

    public var effectiveKanbanConfig: KanbanBoardConfig {
        kanbanConfig ?? .fizzyDefaults
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, icon
        case extendsPath = "extends"
        case sort, viewAs
        case query = "where"
        case notesLayout, todoLayout, calendarLayout, kanbanConfig
        case showMatchingCount, showUnreadIndicator, rowProperties
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if decoder.requiresCanonicalViewQuery {
            let fields = try decoder.container(keyedBy: ViewQueryKey.self).allKeys
            let unknown = fields.filter { CodingKeys(rawValue: $0.stringValue) == nil }
            if let key = unknown.sorted(by: { $0.stringValue < $1.stringValue }).first {
                throw ViewQueryError.invalid("Unknown query field '\(key.stringValue)'. Use viewAs, sort, or where.")
            }
            guard !fields.isEmpty else {
                throw ViewQueryError.invalid("Expected viewAs, sort, or where in the query.")
            }
            id = try c.decodeIfPresent(String.self, forKey: .id) ?? "__cli_search__"
            title = try c.decodeIfPresent(String.self, forKey: .title) ?? "Search"
        } else {
            id = try c.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
            title = try c.decodeIfPresent(String.self, forKey: .title) ?? "View"
        }
        icon = try c.decodeIfPresent(String.self, forKey: .icon)
        let rawExtends = try c.decodeIfPresent(String.self, forKey: .extendsPath)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        extendsPath = (rawExtends?.isEmpty == false) ? rawExtends : nil
        if c.contains(.query) {
            switch try c.decode(FilterNode.self, forKey: .query) {
            case .group(let group): filter = group
            case .rule(let rule): filter = FilterGroup(id: "where", children: [.rule(rule)])
            }
        } else {
            filter = FilterGroup(id: "where")
        }
        sort = try c.decodeIfPresent(SortSpec.self, forKey: .sort) ?? .defaultRecent

        viewAs = try c.decodeIfPresent(ViewPresentation.self, forKey: .viewAs) ?? .notes
        notesLayout = try c.decodeIfPresent(NotesViewLayout.self, forKey: .notesLayout) ?? .list
        todoLayout = try c.decodeIfPresent(TodoViewLayout.self, forKey: .todoLayout) ?? .nested
        calendarLayout = try c.decodeIfPresent(CalendarViewLayout.self, forKey: .calendarLayout) ?? .month
        kanbanConfig = try c.decodeIfPresent(KanbanBoardConfig.self, forKey: .kanbanConfig)
        showMatchingCount = try c.decodeIfPresent(Bool.self, forKey: .showMatchingCount) ?? true
        showUnreadIndicator = try c.decodeIfPresent(Bool.self, forKey: .showUnreadIndicator) ?? false
        rowProperties = try RowPropertyKey.unique(c.decodeIfPresent([RowPropertyKey].self, forKey: .rowProperties))
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(title, forKey: .title)
        try c.encodeIfPresent(icon, forKey: .icon)
        try c.encodeIfPresent(extendsPath, forKey: .extendsPath)
        try c.encode(filter, forKey: .query)
        try c.encode(sort, forKey: .sort)
        try c.encode(viewAs, forKey: .viewAs)
        try c.encode(notesLayout, forKey: .notesLayout)
        try c.encode(todoLayout, forKey: .todoLayout)
        try c.encode(calendarLayout, forKey: .calendarLayout)
        try c.encodeIfPresent(kanbanConfig, forKey: .kanbanConfig)
        try c.encode(showMatchingCount, forKey: .showMatchingCount)
        try c.encode(showUnreadIndicator, forKey: .showUnreadIndicator)
        try c.encodeIfPresent(rowProperties, forKey: .rowProperties)
    }

    public var emojiIcon: String? {
        icon.flatMap { NoteDocument.isEmoji($0) ? $0 : nil }
    }

    public var systemIcon: String {
        guard let icon, emojiIcon == nil, !icon.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return viewAs.defaultIcon
        }
        return icon
    }

    public static var defaultHouseholdViews: [WorkspaceView] {
        [
            WorkspaceView(
                id: "views/todos.md",
                title: "Todos",
                icon: "checklist",
                filter: FilterGroup(
                    id: "default-todos-root",
                    match: .all,
                    children: [
                        .rule(FilterRule(id: "default-todos-type", field: .type, op: .equals, value: .string("todo"))),
                        .rule(FilterRule(id: "default-todos-status", field: .status, op: .notEquals, value: .string("done")))
                    ]
                ),
                sort: .defaultRecent,
                viewAs: .todos,
                todoLayout: .nested,
                calendarLayout: .month,
                showMatchingCount: true,
                showUnreadIndicator: false
            ),
            WorkspaceView(
                id: "views/calendar.md",
                title: "Calendar",
                icon: "calendar",
                filter: FilterGroup(
                    id: "default-calendar-root",
                    match: .all,
                    children: [
                        .rule(FilterRule(id: "default-calendar-type", field: .type, op: .equals, value: .string("calendar")))
                    ]
                ),
                sort: .defaultRecent,
                viewAs: .calendar,
                todoLayout: .nested,
                calendarLayout: .month,
                showMatchingCount: false,
                showUnreadIndicator: false
            ),
            WorkspaceView(
                id: "views/contacts.md",
                title: "Contacts",
                icon: "person.crop.circle",
                filter: FilterGroup(
                    id: "default-contacts-root",
                    match: .all,
                    children: [
                        .rule(FilterRule(id: "default-contacts-type", field: .type, op: .equals, value: .string("contact")))
                    ]
                ),
                sort: .defaultTitle,
                viewAs: .contacts,
                todoLayout: .nested,
                calendarLayout: .month,
                showMatchingCount: false,
                showUnreadIndicator: true
            )
        ]
    }

    public static func makeNew(
        title: String,
        viewAs: ViewPresentation,
        directory: String = "",
        scopeToDirectory: Bool = true
    ) -> WorkspaceView {
        let cleanDir = directory.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        var rules: [FilterNode] = []
        switch viewAs {
        case .todos:
            rules.append(.rule(FilterRule(id: "new-view-todos-type", field: .type, op: .equals, value: .string("todo"))))
            rules.append(.rule(FilterRule(id: "new-view-todos-status", field: .status, op: .notEquals, value: .string("done"))))
        case .calendar:
            rules.append(.rule(FilterRule(id: "new-view-calendar-type", field: .type, op: .equals, value: .string("calendar"))))
        case .contacts:
            rules.append(.rule(FilterRule(id: "new-view-contacts-type", field: .type, op: .equals, value: .string("contact"))))
        case .notes, .kanban:
            break
        }
        if scopeToDirectory && !cleanDir.isEmpty {
            rules.append(.rule(FilterRule(id: "new-view-path-scope", field: .path, op: .inList, value: .stringList([cleanDir]))))
        }

        let sort: SortSpec
        switch viewAs {
        case .contacts: sort = .defaultTitle
        case .notes, .todos, .kanban, .calendar: sort = .defaultRecent
        }

        return WorkspaceView(
            title: title,
            icon: viewAs.defaultIcon,
            filter: FilterGroup(id: "where", match: .all, children: rules),
            sort: sort,
            viewAs: viewAs,
            todoLayout: .nested,
            calendarLayout: .month,
            kanbanConfig: viewAs == .kanban ? .fizzyDefaults : nil,
            showMatchingCount: viewAs == .todos,
            showUnreadIndicator: false
        )
    }
}

public enum ViewResolution: Equatable {
    case resolved(view: WorkspaceView, basePath: String?)
    case unresolvedBase(missingPath: String)
    case chainedExtensionNotAllowed(basePath: String)
    case invalidDefinition(String)

    public var resolvedView: WorkspaceView? {
        if case .resolved(let view, _) = self { return view }
        return nil
    }
}

/// Computes deterministic initial folder path & frontmatter properties when creating a new card/note inside a view.
public struct ViewCreationDefaults: Equatable {
    public var folderPath: String
    public var properties: [(key: String, value: String)]
    public var tags: [String]
    public var type: String?

    public static func == (lhs: ViewCreationDefaults, rhs: ViewCreationDefaults) -> Bool {
        lhs.folderPath == rhs.folderPath
            && lhs.properties.count == rhs.properties.count
            && zip(lhs.properties, rhs.properties).allSatisfy { $0.key == $1.key && $0.value == $1.value }
            && lhs.tags == rhs.tags
            && lhs.type == rhs.type
    }

    public static func compute(
        from view: WorkspaceView,
        column: KanbanColumn? = nil,
        currentMemberReference: String? = nil,
        defaultFolder: String = ""
    ) -> ViewCreationDefaults {
        var folderPath = defaultFolder
        var propertyMap: [String: (key: String, value: String)] = [:]
        var tags: [String] = []
        var typeValue: String?

        func applyRule(_ rule: FilterRule) {
            switch rule.field {
            case .path:
                if rule.op == .startsWith || rule.op == .equals {
                    let raw = rule.value.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !raw.isEmpty {
                        let candidate = normalizedFolder(raw)
                        if folderPath.isEmpty || candidate.count > folderPath.count {
                            folderPath = candidate
                        }
                    }
                } else if rule.op == .inList {
                    let list = rule.value.listValue.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
                    if list.count == 1 {
                        let candidate = normalizedFolder(list[0])
                        if folderPath.isEmpty || candidate.count > folderPath.count {
                            folderPath = candidate
                        }
                    }
                }
            case .property(let key):
                if rule.op == .equals || rule.op == .inList {
                    let values = rule.value.listValue.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
                    if values.count == 1 {
                        let val = values[0]
                        let trimmedKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !trimmedKey.isEmpty, !val.isEmpty, !PropertySchema.isSystemKey(trimmedKey) {
                            let resolvedVal = (val.lowercased() == ViewAssigneeToken.currentUser)
                                ? (currentMemberReference ?? val)
                                : val
                            propertyMap[PropertySchema.normalizeKey(trimmedKey)] = (trimmedKey, resolvedVal)
                        }
                    }
                }
            case .type:
                if rule.op == .equals {
                    let val = rule.value.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                    if !val.isEmpty, val != "note", val != "todo", val != "calendar" {
                        typeValue = val
                    }
                }
            case .tags:
                if rule.op == .inList || rule.op == .equals {
                    for rawTag in rule.value.listValue {
                        let cleaned = rawTag.trimmingCharacters(in: CharacterSet(charactersIn: "# "))
                        if !cleaned.isEmpty, !tags.contains(cleaned) {
                            tags.append(cleaned)
                        }
                    }
                }
            default:
                break
            }
        }

        if let branch = KanbanColumnValidator.bestSatisfiableBranch(for: column, in: view.filter) {
            for rule in branch {
                applyRule(rule)
            }
        } else {
            func visit(_ group: FilterGroup) {
                guard group.match == .all else { return }
                for child in group.children {
                    switch child {
                    case .group(let nested):
                        visit(nested)
                    case .rule(let rule):
                        applyRule(rule)
                    }
                }
            }
            visit(view.filter)
        }

        if let column {
            for action in column.extractWriteActions() {
                switch action {
                case .moveToDirectory(let dir):
                    folderPath = normalizedFolder(dir)
                case .removeProperty(let key):
                    propertyMap.removeValue(forKey: PropertySchema.normalizeKey(key))
                case .setPropertyToCurrentUser(let key):
                    if let ref = currentMemberReference, !ref.isEmpty {
                        propertyMap[PropertySchema.normalizeKey(key)] = (key, ref)
                    }
                case .setProperty(let key, let value):
                    propertyMap[PropertySchema.normalizeKey(key)] = (key, value)
                case .addTags(let newTags):
                    for tag in newTags where !tags.contains(tag) {
                        tags.append(tag)
                    }
                }
            }
        }

        let orderedProperties = propertyMap.values.sorted { $0.key.lowercased() < $1.key.lowercased() }
        return ViewCreationDefaults(
            folderPath: folderPath,
            properties: orderedProperties,
            tags: tags,
            type: typeValue
        )
    }

    private static func normalizedFolder(_ raw: String) -> String {
        var cleaned = raw.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        if cleaned.lowercased().hasSuffix(".md") {
            let parent = WorkspacePath.parentDirectory(of: "/\(cleaned)")
            cleaned = parent.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        }
        return cleaned
    }

    public init(
        folderPath: String,
        properties: [(key: String, value: String)],
        tags: [String],
        type: String? = nil
    ) {
        self.folderPath = folderPath
        self.properties = properties
        self.tags = tags
        self.type = type
    }
}

public struct ViewSidebarSummary: Equatable, Hashable, Identifiable {
    public let view: WorkspaceView
    public let matchingCount: Int
    public let hasUnread: Bool

    public var id: String { view.id }

    public init(
        view: WorkspaceView,
        matchingCount: Int,
        hasUnread: Bool
    ) {
        self.view = view
        self.matchingCount = matchingCount
        self.hasUnread = hasUnread
    }
}

public struct ViewEvaluationResult: Equatable {
    public let entries: [WorkspaceEntrySummary]
    public let todoGroups: [WorkspaceTodoPageGroup]
    public let calendarItems: [WorkspaceCalendarItem]
    public let kanbanBoard: KanbanBoardResult?
    public let matchingNotePaths: Set<String>
    public let matchingCount: Int
    public let hasUnread: Bool
    public let nonMatchingEntryPaths: Set<String>
    public let nonMatchingTodoIDs: Set<String>
    public let nonMatchingTodoGroupPaths: Set<String>
    public let nonMatchingCalendarIDs: Set<String>
    public let pageTodoSignatures: [String: [ViewStickyRetention.PageTodoSignature]]
    public let executionError: String?

    public init(
        entries: [WorkspaceEntrySummary],
        todoGroups: [WorkspaceTodoPageGroup],
        calendarItems: [WorkspaceCalendarItem],
        kanbanBoard: KanbanBoardResult? = nil,
        matchingNotePaths: Set<String>,
        matchingCount: Int,
        hasUnread: Bool,
        nonMatchingEntryPaths: Set<String> = [],
        nonMatchingTodoIDs: Set<String> = [],
        nonMatchingTodoGroupPaths: Set<String> = [],
        nonMatchingCalendarIDs: Set<String> = [],
        pageTodoSignatures: [String: [ViewStickyRetention.PageTodoSignature]] = [:],
        executionError: String? = nil
    ) {
        self.entries = entries
        self.todoGroups = todoGroups
        self.calendarItems = calendarItems
        self.kanbanBoard = kanbanBoard
        self.matchingNotePaths = matchingNotePaths
        self.matchingCount = matchingCount
        self.hasUnread = hasUnread
        self.nonMatchingEntryPaths = nonMatchingEntryPaths
        self.nonMatchingTodoIDs = nonMatchingTodoIDs
        self.nonMatchingTodoGroupPaths = nonMatchingTodoGroupPaths
        self.nonMatchingCalendarIDs = nonMatchingCalendarIDs
        self.pageTodoSignatures = pageTodoSignatures
        self.executionError = executionError
    }

    public static let empty = ViewEvaluationResult(
        entries: [],
        todoGroups: [],
        calendarItems: [],
        kanbanBoard: nil,
        matchingNotePaths: [],
        matchingCount: 0,
        hasUnread: false
    )
}

public extension CodingUserInfoKey {
    static let requireCanonicalViewQuery = CodingUserInfoKey(rawValue: "requireCanonicalViewQuery")!
    static let allowRetiredViewOptions = CodingUserInfoKey(rawValue: "allowRetiredViewOptions")!
}

public extension Decoder {
    var requiresCanonicalViewQuery: Bool { userInfo[.requireCanonicalViewQuery] as? Bool == true }

    func rejectUnknownViewFields(_ allowed: [String]) throws {
        guard requiresCanonicalViewQuery else { return }
        let wire = try container(keyedBy: ViewQueryKey.self)
        if let key = wire.allKeys.first(where: { !allowed.contains($0.stringValue) }) {
            throw ViewQueryError.invalid("Unknown View option '\(key.stringValue)'.")
        }
    }

    // Rule IDs drive the editor, not query evaluation. Positions keep those IDs
    // stable when a synced view is decoded again without storing them in the query.
    var queryNodeID: String { codingPath.map(\.stringValue).joined(separator: "/") }
}

public struct ViewQueryKey: CodingKey {
    public let stringValue: String
    public var intValue: Int? { nil }
    public init(stringValue: String) { self.stringValue = stringValue }
    public init?(intValue: Int) { nil }
}

public enum ViewQueryError: LocalizedError {
    case invalid(String)
    case missingBase(view: String, base: String)
    case chainedBase(view: String, base: String)

    public var errorDescription: String? {
        switch self {
        case .invalid(let message): return message
        case .missingBase(let view, let base):
            return "View '\(view)' extends missing View '\(base)'."
        case .chainedBase(let view, let base):
            return "View '\(view)' cannot extend '\(base)' because it already extends a View."
        }
    }
}
