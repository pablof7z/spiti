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
        facets: .empty
    )

    let groups: [WorkspaceTodoPageGroup]
    let totalOpenCount: Int
    let facets: WorkspaceFilterFacets

    var todoTags: [WorkspaceTagSummary] { facets.tags }
    var todoFolders: [String] { facets.folders }
    var todoPages: [WorkspaceTodoPageOption] { facets.pages }
    var todoMentionedMemberIDs: Set<UUID> { facets.mentionedMemberIDs }
    var fallbackNamesByMemberID: [UUID: String] { facets.fallbackNamesByMemberID }

    init(
        groups: [WorkspaceTodoPageGroup],
        totalOpenCount: Int,
        facets: WorkspaceFilterFacets
    ) {
        self.groups = groups
        self.totalOpenCount = totalOpenCount
        self.facets = facets
    }

    init(
        groups: [WorkspaceTodoPageGroup],
        totalOpenCount: Int,
        todoTags: [WorkspaceTagSummary],
        todoFolders: [String],
        todoPages: [WorkspaceTodoPageOption],
        todoMentionedMemberIDs: Set<UUID>,
        fallbackNamesByMemberID: [UUID: String]
    ) {
        self.init(
            groups: groups,
            totalOpenCount: totalOpenCount,
            facets: WorkspaceFilterFacets(
                tags: todoTags,
                folders: todoFolders,
                pages: todoPages,
                mentionedMemberIDs: todoMentionedMemberIDs,
                fallbackNamesByMemberID: fallbackNamesByMemberID
            )
        )
    }

    func filteredAndSorted(
        filter: WorkspaceFilterState,
        sort: TodoSortOption,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> [WorkspaceTodoPageGroup] {
        let prepared = WorkspaceFilterMatcher.PreparedQuery(filter: filter, now: now, calendar: calendar)

        var matchedGroups: [WorkspaceTodoPageGroup] = []
        matchedGroups.reserveCapacity(groups.count)

        for group in groups {
            guard WorkspaceFilterMatcher.matchesScope(
                isContact: group.isContact,
                topLevelFolder: group.topLevelFolder,
                pagePath: group.pagePath,
                scope: filter.scope
            ) else { continue }

            guard WorkspaceFilterMatcher.matchesDue(
                dueDate: group.dueDate,
                due: filter.due,
                prepared: prepared,
                calendar: calendar
            ) else { continue }

            guard WorkspaceFilterMatcher.matchesPathPattern(
                pagePath: group.pagePath,
                pathPattern: filter.pathPattern
            ) else { continue }

            guard WorkspaceFilterMatcher.matchesPropertyFilters(
                frontmatterProperties: group.frontmatterProperties,
                propertyFilters: filter.propertyFilters
            ) else { continue }

            let pageExactFields = [group.title, group.pagePath]
                + [group.directoryLabel, group.assignedToFallbackName].compactMap { $0 }
                + group.pageTags
            let pageTypoFields = [group.title, group.pagePath]
                + [group.directoryLabel, group.assignedToFallbackName].compactMap { $0 }
            let pageMatchesQuery = prepared.query.isEmpty
                ? false
                : WorkspaceFilterMatcher.matchesSearchFields(
                    prepared: prepared,
                    tags: group.pageTags,
                    exactFields: pageExactFields,
                    typoFields: pageTypoFields
                )

            let filteredItems = group.items.filter { item in
                guard WorkspaceFilterMatcher.matchesTags(effectiveTags: item.effectiveTags, prepared: prepared) else {
                    return false
                }
                guard WorkspaceFilterMatcher.matchesPerson(effectiveMemberIDs: item.effectiveMemberIDs, person: filter.person) else {
                    return false
                }
                if !prepared.query.isEmpty && !pageMatchesQuery {
                    let itemExactFields = [item.displayText] + item.itemTags + item.mentionedFallbackNames
                    let itemTypoFields = [item.displayText] + item.mentionedFallbackNames
                    guard WorkspaceFilterMatcher.matchesSearchFields(
                        prepared: prepared,
                        tags: item.effectiveTags,
                        exactFields: itemExactFields,
                        typoFields: itemTypoFields
                    ) else {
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
    static func extractPageGroup(
        summary: WorkspaceEntrySummary,
        document: NoteDocument,
        pageMetadata: WorkspacePageFilterMetadata? = nil
    ) -> (group: WorkspaceTodoPageGroup, fallbackNames: [UUID: String])? {
        let metadata = pageMetadata ?? WorkspacePageFilterMetadata.extract(summary: summary, document: document)
        var fallbackNames = metadata.fallbackNames
        var items: [WorkspaceTodoItem] = []
        var occurrence = 0

        for block in metadata.blocks {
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
            let effectiveTags = metadata.nonChecklistTagSet.union(itemTags)

            let mentions = WorkspacePageFilterMetadata.extractMentions(from: rawContent)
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
            if let assignedID = metadata.assignedToMemberID {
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

        let group = WorkspaceTodoPageGroup(
            pagePath: summary.path,
            title: summary.title,
            icon: summary.icon,
            isContact: summary.isContact,
            directoryLabel: summary.directoryLabel,
            topLevelFolder: metadata.topLevelFolder,
            updatedAt: summary.updatedAt,
            dueDate: summary.dueDate,
            pageTags: metadata.nonChecklistTags,
            assignedToMemberID: metadata.assignedToMemberID,
            assignedToFallbackName: metadata.assignedToFallbackName,
            frontmatterProperties: metadata.frontmatterProperties,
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
        var pageOptions: [WorkspaceFilterPageOption] = []

        for group in groups {
            totalOpen += group.items.count
            pageOptions.append(WorkspaceFilterPageOption(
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
            facets: WorkspaceFilterFacets(
                tags: todoTags,
                folders: todoFolders,
                pages: todoPages,
                mentionedMemberIDs: memberIDs,
                fallbackNamesByMemberID: fallbackNames
            )
        )
    }

    static func cleanDisplayText(from rawContent: String) -> String {
        NoteSummary.plainLine(from: Substring(rawContent))
    }
}
