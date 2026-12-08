import Foundation

struct WorkspaceTodoItem: Equatable, Identifiable, Hashable {
    let id: String
    let pagePath: String
    let lineLocation: Int
    let occurrenceIndex: Int
    let indentLevel: Int
    let rawLineText: String
    let displayText: String
    let itemTags: [String]
    let effectiveTags: Set<String>
    let mentionedMemberIDs: [UUID]
    let effectiveMemberIDs: Set<UUID>
    let mentionedFallbackNames: [String]
}

struct WorkspaceTodoPageGroup: Equatable, Identifiable, Hashable {
    let pagePath: String
    let title: String
    let icon: String?
    let isContact: Bool
    let directoryLabel: String?
    let topLevelFolder: String?
    let updatedAt: Date
    let dueDate: Date?
    let pageTags: [String]
    let assignedToMemberID: UUID?
    let assignedToFallbackName: String?
    let frontmatterProperties: [String: String]
    let items: [WorkspaceTodoItem]

    var id: String { pagePath }

    func dueLabel(relativeTo now: Date = Date(), calendar: Calendar = .current) -> (text: String, isOverdue: Bool, isToday: Bool)? {
        guard let dueDate else { return nil }
        let today = calendar.startOfDay(for: now)
        let target = calendar.startOfDay(for: dueDate)
        let days = calendar.dateComponents([.day], from: today, to: target).day ?? 0
        if days < 0 {
            let overdueDays = abs(days)
            return (overdueDays == 1 ? "1 day overdue" : "\(overdueDays) days overdue", true, false)
        } else if days == 0 {
            return ("Due today", false, true)
        } else if days == 1 {
            return ("Due tomorrow", false, false)
        } else {
            let formatter = DateFormatter()
            formatter.setLocalizedDateFormatFromTemplate("EEE MMM d")
            return ("Due \(formatter.string(from: target))", false, false)
        }
    }
}

struct WorkspaceTodoPageOption: Equatable, Identifiable, Hashable {
    let path: String
    let title: String
    let count: Int

    var id: String { path }
}

enum TodoDueFilter: String, CaseIterable, Identifiable, Hashable {
    case all
    case overdue
    case dueThisWeek
    case hasDueDate

    var id: String { rawValue }

    var label: String {
        switch self {
        case .all: return "Any Due Date"
        case .overdue: return "Overdue"
        case .dueThisWeek: return "Due This Week"
        case .hasDueDate: return "Has Due Date"
        }
    }

    var chipLabel: String {
        switch self {
        case .all: return "Any Due"
        case .overdue: return "Overdue"
        case .dueThisWeek: return "Due Soon"
        case .hasDueDate: return "Has Due Date"
        }
    }
}

enum TodoPersonFilter: Equatable, Hashable {
    case all
    case member(UUID)
    case unassigned
}

enum TodoScopeFilter: Equatable, Hashable {
    case all
    case notesOnly
    case contactsOnly
    case folder(String)
    case page(String)
}

struct TodoFilterState: Equatable, Hashable {
    var searchQuery: String = ""
    var due: TodoDueFilter = .all
    var selectedTags: Set<String> = []
    var person: TodoPersonFilter = .all
    var scope: TodoScopeFilter = .all
    var pathPattern: TodoPathPatternFilter? = nil
    var propertyFilters: [TodoPropertyFilter] = []

    init(
        searchQuery: String = "",
        due: TodoDueFilter = .all,
        selectedTags: Set<String> = [],
        person: TodoPersonFilter = .all,
        scope: TodoScopeFilter = .all,
        pathPattern: TodoPathPatternFilter? = nil,
        propertyFilters: [TodoPropertyFilter] = []
    ) {
        self.searchQuery = searchQuery
        self.due = due
        self.selectedTags = selectedTags
        self.person = person
        self.scope = scope
        self.pathPattern = pathPattern
        self.propertyFilters = propertyFilters
    }

    init(
        searchQuery: String = "",
        due: TodoDueFilter = .all,
        selectedTag: String?,
        person: TodoPersonFilter = .all,
        scope: TodoScopeFilter = .all,
        pathPattern: TodoPathPatternFilter? = nil,
        propertyFilters: [TodoPropertyFilter] = []
    ) {
        self.init(
            searchQuery: searchQuery,
            due: due,
            selectedTags: selectedTag.map { [$0] } ?? [],
            person: person,
            scope: scope,
            pathPattern: pathPattern,
            propertyFilters: propertyFilters
        )
    }

    var selectedTag: String? {
        get { selectedTags.sorted().first }
        set {
            if let value = newValue?.trimmingCharacters(in: CharacterSet(charactersIn: "# ")).lowercased(),
               !value.isEmpty {
                selectedTags = [value]
            } else {
                selectedTags = []
            }
        }
    }

    var sortedSelectedTags: [String] {
        selectedTags.sorted()
    }

    var trimmedQuery: String {
        searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var activeFacetCount: Int {
        var count = 0
        if due != .all { count += 1 }
        count += selectedTags.count
        if person != .all { count += 1 }
        if scope != .all { count += 1 }
        if pathPattern != nil { count += 1 }
        count += propertyFilters.count
        return count
    }

    var hasFacetFilters: Bool {
        activeFacetCount > 0
    }

    var hasAnyFilter: Bool {
        hasFacetFilters || !trimmedQuery.isEmpty
    }

    mutating func reset() {
        searchQuery = ""
        due = .all
        selectedTags = []
        person = .all
        scope = .all
        pathPattern = nil
        propertyFilters = []
    }
}

enum TodoSortOption: String, CaseIterable, Identifiable, Hashable {
    case mostRecent
    case oldestFirst
    case dueDate
    case pageName
    case mostTodos

    static let storageKey = "todos-sort-order"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .mostRecent: return "Most Recent"
        case .oldestFirst: return "Oldest First"
        case .dueDate: return "Due Date"
        case .pageName: return "Page Name"
        case .mostTodos: return "Most Todos"
        }
    }

    var systemImage: String {
        switch self {
        case .mostRecent: return "clock"
        case .oldestFirst: return "clock.arrow.circlepath"
        case .dueDate: return "calendar"
        case .pageName: return "textformat.abc"
        case .mostTodos: return "number"
        }
    }
}

struct CompletedTodoUndo: Equatable, Identifiable {
    let id = UUID()
    let pagePath: String
    let displayText: String
    let checkedRawLine: String
    let movedLineLocation: Int
}

struct WorkspaceTodoSnapshot: Equatable {
    static let empty = WorkspaceTodoSnapshot(
        groups: [],
        totalOpenCount: 0,
        todoTags: [],
        todoFolders: [],
        todoPages: [],
        todoMentionedMemberIDs: [],
        fallbackNamesByMemberID: [:]
    )

    let groups: [WorkspaceTodoPageGroup]
    let totalOpenCount: Int
    let todoTags: [WorkspaceTagSummary]
    let todoFolders: [String]
    let todoPages: [WorkspaceTodoPageOption]
    let todoMentionedMemberIDs: Set<UUID>
    let fallbackNamesByMemberID: [UUID: String]

    func filteredAndSorted(
        filter: TodoFilterState,
        sort: TodoSortOption,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> [WorkspaceTodoPageGroup] {
        let query = filter.trimmedQuery
        let queryTag = query.hasPrefix("#") ? String(query.dropFirst()).lowercased() : nil
        let typoQuery = query.isEmpty ? nil : TypoQuery(query)
        let normalizedTags = Set(
            filter.selectedTags
                .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "# ")).lowercased() }
                .filter { !$0.isEmpty }
        )

        let startOfToday = calendar.startOfDay(for: now)
        let weekCutoff = calendar.date(byAdding: .day, value: 7, to: startOfToday) ?? startOfToday

        var matchedGroups: [WorkspaceTodoPageGroup] = []
        matchedGroups.reserveCapacity(groups.count)

        for group in groups {
            guard matchesScope(group, scope: filter.scope) else { continue }
            guard matchesDue(group, due: filter.due, startOfToday: startOfToday, weekCutoff: weekCutoff, calendar: calendar) else { continue }
            if let pathPattern = filter.pathPattern, !pathPattern.matches(group.pagePath) {
                continue
            }
            if !filter.propertyFilters.isEmpty {
                let matchesAllProperties = filter.propertyFilters.allSatisfy { prop in
                    guard let value = group.frontmatterProperties[prop.normalizedKey] else { return false }
                    return value.caseInsensitiveCompare(prop.value) == .orderedSame
                }
                if !matchesAllProperties { continue }
            }

            let pageMatchesQuery = query.isEmpty ? false : matchesPageMetadata(group, query: query, queryTag: queryTag, typoQuery: typoQuery)

            let filteredItems = group.items.filter { item in
                if !normalizedTags.isEmpty && normalizedTags.isDisjoint(with: item.effectiveTags) {
                    return false
                }
                if !matchesPerson(item, person: filter.person) {
                    return false
                }
                if !query.isEmpty && !pageMatchesQuery {
                    if !matchesItemQuery(item, query: query, queryTag: queryTag, typoQuery: typoQuery) {
                        return false
                    }
                }
                return true
            }

            if !filteredItems.isEmpty {
                matchedGroups.append(WorkspaceTodoPageGroup(
                    pagePath: group.pagePath,
                    title: group.title,
                    icon: group.icon,
                    isContact: group.isContact,
                    directoryLabel: group.directoryLabel,
                    topLevelFolder: group.topLevelFolder,
                    updatedAt: group.updatedAt,
                    dueDate: group.dueDate,
                    pageTags: group.pageTags,
                    assignedToMemberID: group.assignedToMemberID,
                    assignedToFallbackName: group.assignedToFallbackName,
                    frontmatterProperties: group.frontmatterProperties,
                    items: filteredItems
                ))
            }
        }

        return sortGroups(matchedGroups, by: sort)
    }

    private func matchesScope(_ group: WorkspaceTodoPageGroup, scope: TodoScopeFilter) -> Bool {
        switch scope {
        case .all:
            return true
        case .notesOnly:
            return !group.isContact
        case .contactsOnly:
            return group.isContact
        case .folder(let folder):
            return group.topLevelFolder?.caseInsensitiveCompare(folder) == .orderedSame
        case .page(let path):
            return group.pagePath.caseInsensitiveCompare(path) == .orderedSame
        }
    }

    private func matchesDue(
        _ group: WorkspaceTodoPageGroup,
        due: TodoDueFilter,
        startOfToday: Date,
        weekCutoff: Date,
        calendar: Calendar
    ) -> Bool {
        switch due {
        case .all:
            return true
        case .hasDueDate:
            return group.dueDate != nil
        case .overdue:
            guard let dueDate = group.dueDate else { return false }
            return calendar.startOfDay(for: dueDate) < startOfToday
        case .dueThisWeek:
            guard let dueDate = group.dueDate else { return false }
            return calendar.startOfDay(for: dueDate) <= weekCutoff
        }
    }

    private func matchesPerson(_ item: WorkspaceTodoItem, person: TodoPersonFilter) -> Bool {
        switch person {
        case .all:
            return true
        case .member(let id):
            return item.effectiveMemberIDs.contains(id)
        case .unassigned:
            return item.effectiveMemberIDs.isEmpty
        }
    }

    private func matchesPageMetadata(
        _ group: WorkspaceTodoPageGroup,
        query: String,
        queryTag: String?,
        typoQuery: TypoQuery?
    ) -> Bool {
        if let queryTag, !queryTag.isEmpty,
           group.pageTags.contains(where: { $0.contains(queryTag) }) {
            return true
        }
        let fields = [group.title, group.pagePath]
            + [group.directoryLabel, group.assignedToFallbackName].compactMap { $0 }
            + group.pageTags
        if fields.contains(where: { $0.localizedCaseInsensitiveContains(query) }) {
            return true
        }
        if let typoQuery {
            let typoFields = [group.title, group.pagePath] + [group.directoryLabel, group.assignedToFallbackName].compactMap { $0 }
            if typoFields.contains(where: typoQuery.matches) {
                return true
            }
        }
        return false
    }

    private func matchesItemQuery(
        _ item: WorkspaceTodoItem,
        query: String,
        queryTag: String?,
        typoQuery: TypoQuery?
    ) -> Bool {
        if let queryTag, !queryTag.isEmpty,
           item.effectiveTags.contains(where: { $0.contains(queryTag) }) {
            return true
        }
        if item.displayText.localizedCaseInsensitiveContains(query) {
            return true
        }
        if item.itemTags.contains(where: { $0.localizedCaseInsensitiveContains(query) }) {
            return true
        }
        if item.mentionedFallbackNames.contains(where: { $0.localizedCaseInsensitiveContains(query) }) {
            return true
        }
        if let typoQuery {
            let typoFields = [item.displayText] + item.mentionedFallbackNames
            if typoFields.contains(where: typoQuery.matches) {
                return true
            }
        }
        return false
    }

    private func sortGroups(_ groups: [WorkspaceTodoPageGroup], by option: TodoSortOption) -> [WorkspaceTodoPageGroup] {
        groups.sorted { lhs, rhs in
            switch option {
            case .mostRecent:
                if lhs.updatedAt != rhs.updatedAt { return lhs.updatedAt > rhs.updatedAt }
                return compareTitleThenPath(lhs, rhs)
            case .oldestFirst:
                if lhs.updatedAt != rhs.updatedAt { return lhs.updatedAt < rhs.updatedAt }
                return compareTitleThenPath(lhs, rhs)
            case .dueDate:
                switch (lhs.dueDate, rhs.dueDate) {
                case let (l?, r?) where l != r:
                    return l < r
                case (.some, .none):
                    return true
                case (.none, .some):
                    return false
                default:
                    if lhs.updatedAt != rhs.updatedAt { return lhs.updatedAt > rhs.updatedAt }
                    return compareTitleThenPath(lhs, rhs)
                }
            case .pageName:
                return compareTitleThenPath(lhs, rhs)
            case .mostTodos:
                if lhs.items.count != rhs.items.count { return lhs.items.count > rhs.items.count }
                if lhs.updatedAt != rhs.updatedAt { return lhs.updatedAt > rhs.updatedAt }
                return compareTitleThenPath(lhs, rhs)
            }
        }
    }

    private func compareTitleThenPath(_ lhs: WorkspaceTodoPageGroup, _ rhs: WorkspaceTodoPageGroup) -> Bool {
        let titleOrder = lhs.title.localizedCaseInsensitiveCompare(rhs.title)
        if titleOrder != .orderedSame {
            return titleOrder == .orderedAscending
        }
        return lhs.pagePath.localizedCaseInsensitiveCompare(rhs.pagePath) == .orderedAscending
    }
}

enum WorkspaceTodoExtractor {
    private static let mentionRegex = try! NSRegularExpression(
        pattern: #"\[@([^\[\]\r\n]+)\]\(household-member:([0-9a-fA-F-]{36})\)"#
    )

    static func extractPageGroup(
        summary: WorkspaceEntrySummary,
        document: NoteDocument
    ) -> (group: WorkspaceTodoPageGroup, fallbackNames: [UUID: String])? {
        let blocks = MarkdownBlocks.parse(document.body)
        let assignedRef = document.assignedTo
        let assignedID = assignedRef.flatMap(HouseholdMember.id(for:))
        let assignedFallback = assignedRef.map(HouseholdMember.fallbackName(for:))
        var pageLevelTagsOrdered: [String] = []
        var pageTagSet = Set<String>()
        for block in blocks where !block.isChecklist && block.kind != .codeBlock {
            for tag in WorkspaceHashtags.extract(from: block.rawText) {
                if pageTagSet.insert(tag).inserted {
                    pageLevelTagsOrdered.append(tag)
                }
            }
        }

        var fallbackNames: [UUID: String] = [:]
        if let assignedID, let assignedFallback, !assignedFallback.isEmpty {
            fallbackNames[assignedID] = assignedFallback
        }

        var items: [WorkspaceTodoItem] = []
        var occurrence = 0

        for block in blocks {
            guard case .checklist(let checked, let indentLevel) = block.kind, !checked else {
                continue
            }

            let rawContent: String
            if block.contentRange.length > 0 {
                let nsBody = document.body as NSString
                rawContent = nsBody.substring(with: block.contentRange)
            } else {
                rawContent = block.displayText
            }

            let display = cleanDisplayText(from: block.linkTarget != nil ? block.displayText : rawContent)
            guard !display.isEmpty else { continue }

            let itemTags = WorkspaceHashtags.extract(from: rawContent)
            let effectiveTags = pageTagSet.union(itemTags)

            let mentions = extractMentions(from: rawContent)
            var mentionedIDs: [UUID] = []
            var mentionedNames: [String] = []
            for mention in mentions {
                if !mentionedIDs.contains(mention.id) {
                    mentionedIDs.append(mention.id)
                }
                mentionedNames.append(mention.name)
                if fallbackNames[mention.id] == nil {
                    fallbackNames[mention.id] = mention.name
                }
            }

            var effectiveMemberIDs = Set(mentionedIDs)
            if let assignedID {
                effectiveMemberIDs.insert(assignedID)
            }

            items.append(WorkspaceTodoItem(
                id: "\(summary.path)#\(block.rawRange.location)",
                pagePath: summary.path,
                lineLocation: block.rawRange.location,
                occurrenceIndex: occurrence,
                indentLevel: indentLevel,
                rawLineText: block.rawText,
                displayText: display,
                itemTags: itemTags,
                effectiveTags: effectiveTags,
                mentionedMemberIDs: mentionedIDs,
                effectiveMemberIDs: effectiveMemberIDs,
                mentionedFallbackNames: mentionedNames
            ))
            occurrence += 1
        }

        guard !items.isEmpty else { return nil }

        var frontmatterProperties: [String: String] = [:]
        for prop in document.customProperties {
            let key = prop.key.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let val = prop.value.trimmingCharacters(in: .whitespacesAndNewlines)
            if !key.isEmpty && !val.isEmpty {
                frontmatterProperties[key] = val
            }
        }
        if let dueStr = document.dueDateString {
            frontmatterProperties["due"] = dueStr
        }
        if document.isPinned {
            frontmatterProperties["pinned"] = "true"
        }
        if let icon = document.icon {
            frontmatterProperties["icon"] = icon
        }

        let topFolder = topLevelFolder(for: summary.path)
        let group = WorkspaceTodoPageGroup(
            pagePath: summary.path,
            title: summary.title,
            icon: summary.icon,
            isContact: summary.isContact,
            directoryLabel: summary.directoryLabel,
            topLevelFolder: topFolder,
            updatedAt: summary.updatedAt,
            dueDate: summary.dueDate,
            pageTags: pageLevelTagsOrdered,
            assignedToMemberID: assignedID,
            assignedToFallbackName: assignedFallback,
            frontmatterProperties: frontmatterProperties,
            items: items
        )
        return (group, fallbackNames)
    }

    static func buildSnapshot(
        groups: [WorkspaceTodoPageGroup],
        fallbackNames: [UUID: String]
    ) -> WorkspaceTodoSnapshot {
        var totalOpen = 0
        var tagCounts: [String: Int] = [:]
        var folderSet = Set<String>()
        var memberIDs = Set<UUID>()
        var pageOptions: [WorkspaceTodoPageOption] = []

        for group in groups {
            totalOpen += group.items.count
            pageOptions.append(WorkspaceTodoPageOption(
                path: group.pagePath,
                title: group.title,
                count: group.items.count
            ))
            if let folder = group.topLevelFolder,
               folder.caseInsensitiveCompare(WorkspacePath.crmDirectory) != .orderedSame {
                folderSet.insert(folder)
            }
            for item in group.items {
                for tag in item.effectiveTags {
                    tagCounts[tag, default: 0] += 1
                }
                memberIDs.formUnion(item.effectiveMemberIDs)
            }
        }

        let todoTags = tagCounts
            .map { WorkspaceTagSummary(tag: $0.key, count: $0.value) }
            .sorted { ($0.count, $1.tag) > ($1.count, $0.tag) }
        let todoFolders = folderSet.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
        let todoPages = pageOptions.sorted { lhs, rhs in
            let order = lhs.title.localizedCaseInsensitiveCompare(rhs.title)
            return order == .orderedSame
                ? lhs.path.localizedCaseInsensitiveCompare(rhs.path) == .orderedAscending
                : order == .orderedAscending
        }

        return WorkspaceTodoSnapshot(
            groups: groups,
            totalOpenCount: totalOpen,
            todoTags: todoTags,
            todoFolders: todoFolders,
            todoPages: todoPages,
            todoMentionedMemberIDs: memberIDs,
            fallbackNamesByMemberID: fallbackNames
        )
    }

    static func cleanDisplayText(from rawContent: String) -> String {
        NoteSummary.plainLine(from: Substring(rawContent))
    }

    private static func extractMentions(from text: String) -> [(id: UUID, name: String)] {
        let ns = text as NSString
        let matches = mentionRegex.matches(in: text, range: NSRange(location: 0, length: ns.length))
        return matches.compactMap { match in
            let name = ns.substring(with: match.range(at: 1))
            let uuidString = ns.substring(with: match.range(at: 2))
            guard let id = UUID(uuidString: uuidString) else { return nil }
            return (id, name)
        }
    }

    private static func topLevelFolder(for path: String) -> String? {
        let parts = path.split(separator: "/").map(String.init)
        guard parts.count >= 2 else { return nil }
        return parts.first
    }
}
