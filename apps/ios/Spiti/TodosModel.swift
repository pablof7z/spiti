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
    var isChecked = false
    var parentID: String?
    var siblingGroup = ""
    var linkTarget: String?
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
    var completedItems: [WorkspaceTodoItem] = []
    var allItems: [WorkspaceTodoItem] {
        (items + completedItems).sorted { $0.lineLocation < $1.lineLocation }
    }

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
            return ("Due \(Self.dueDateFormatter.string(from: target))", false, false)
        }
    }

    private static let dueDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.setLocalizedDateFormatFromTemplate("EEE MMM d")
        return formatter
    }()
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

    let sourceGroups: [WorkspaceTodoPageGroup]
    var groups: [WorkspaceTodoPageGroup] { sourceGroups.filter { !$0.items.isEmpty } }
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
        self.sourceGroups = groups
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
        includeCompleted: Bool = false,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> [WorkspaceTodoPageGroup] {
        let prepared = WorkspaceFilterMatcher.PreparedQuery(filter: filter, now: now, calendar: calendar)

        var matchedGroups: [WorkspaceTodoPageGroup] = []
        matchedGroups.reserveCapacity(groups.count)

        for group in includeCompleted ? sourceGroups : groups {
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

            let filteredItems = (includeCompleted ? group.allItems : group.items).filter { item in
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

    func sortGroups(_ groups: [WorkspaceTodoPageGroup], by option: TodoSortOption, openCounts: [String: Int] = [:]) -> [WorkspaceTodoPageGroup] {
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
                let lhsOpen = openCounts[lhs.pagePath] ?? lhs.items.count { !$0.isChecked }
                let rhsOpen = openCounts[rhs.pagePath] ?? rhs.items.count { !$0.isChecked }
                if lhsOpen != rhsOpen { return lhsOpen > rhsOpen }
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
        var completedItems: [WorkspaceTodoItem] = []
        let structure = MarkdownBlocks.ListStructure(blocks: metadata.blocks)
        var knownChecklists: [Int: String] = [:]

        for (index, block) in metadata.blocks.enumerated() {
            guard case .checklist(let checked, let indentLevel) = block.kind else {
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

            let id = "\(summary.path)#\(block.rawRange.location)"
            var parent = structure.parents[index]
            while let ancestor = parent, knownChecklists[ancestor] == nil {
                parent = structure.parents[ancestor]
            }
            knownChecklists[index] = id
            let item = WorkspaceTodoItem(
                id: id,
                pagePath: summary.path,
                lineLocation: block.rawRange.location,
                occurrenceIndex: checked ? completedItems.count : items.count,
                indentLevel: indentLevel,
                rawLineText: block.rawText,
                displayText: display,
                itemTags: itemTags,
                effectiveTags: effectiveTags,
                mentionedMemberIDs: mentionedIDs,
                effectiveMemberIDs: effectiveMemberIDs,
                mentionedFallbackNames: mentionedNames,
                isChecked: checked,
                parentID: parent.flatMap { knownChecklists[$0] },
                siblingGroup: structure.siblingGroup(at: index),
                linkTarget: block.linkTarget
            )
            if checked { completedItems.append(item) } else { items.append(item) }
        }

        guard !items.isEmpty || !completedItems.isEmpty else { return nil }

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
            items: items,
            completedItems: completedItems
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
                count: group.allItems.count
            ))
            if !group.isContact, let folder = group.topLevelFolder {
                folderSet.insert(folder)
            }
            for item in group.allItems {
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

struct WorkspaceTodoOutline {
    struct Row: Identifiable {
        let item: WorkspaceTodoItem
        let depth: Int
        let parentTitle: String?
        let parentID: String?
        let linkedNote: WorkspaceEntrySummary?

        var id: String { item.id }
    }

    struct Section: Identifiable {
        let page: WorkspaceTodoPageGroup
        let rows: [Row]
        let recentlyCompletedRows: [Row]
        let openCount: Int
        let completedCount: Int

        var id: String { page.pagePath }
    }

    let sections: [Section]
    let openCount: Int
    let completedCount: Int
    let hiddenCompletedCount: Int
    let hiddenCompletedRows: [Row]
}

extension WorkspaceIndex {
    func checklistLinkedNote(_ target: String?, from path: String) -> WorkspaceEntrySummary? {
        guard let target, let resolved = WorkspacePath.resolveLink(target, from: path),
              let note = entry(forPath: resolved), note.path != path else { return nil }
        return note
    }

    static func checklistPreview(for note: WorkspaceEntrySummary?, itemTitle: String) -> String? {
        guard let note, let preview = note.checklistPreview else { return nil }
        let lines = preview.split(separator: "\n")
        if lines.first.map(String.init) == itemTitle {
            let remainder = lines.dropFirst().joined(separator: "\n")
            return remainder.isEmpty ? nil : remainder
        }
        return preview
    }

    func todoOutline(
        filter: WorkspaceFilterState,
        sort: TodoSortOption,
        scope: WorkspaceScope = .home,
        sessionCompletedIDs: Set<String> = [],
        includeHiddenCompleted: Bool = false,
        allowedItemIDs: Set<String>? = nil,
        nonMatchingItemIDs: Set<String> = [],
        includeMatchedCompletedInSections: Bool = false
    ) -> WorkspaceTodoOutline {
        let pages = todos.sourceGroups
        let items = pages.flatMap(\.allItems)
        let itemsByID = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0) })
        let pagesByPath = Dictionary(uniqueKeysWithValues: pages.map { ($0.pagePath, $0) })
        let linkedNotes = items.reduce(into: [String: WorkspaceEntrySummary]()) { links, item in
            links[item.id] = checklistLinkedNote(item.linkTarget, from: item.pagePath)
        }
        let rootsByFile = Dictionary(grouping: items.filter { $0.parentID == nil }, by: \.pagePath)
        var parentByID = items.reduce(into: [String: String]()) { $0[$1.id] = $1.parentID }

        // A linked file has one display parent inside the active scope. Prefer the link in its owning companion tree.
        let candidates = items
            .filter { linkedNotes[$0.id] != nil && scope.contains(path: $0.pagePath) }
            .sorted { lhs, rhs in
                func companionDepth(_ item: WorkspaceTodoItem) -> Int {
                    let directory = WorkspacePath.companionDirectory(for: item.pagePath)
                    let target = linkedNotes[item.id]?.path.lowercased() ?? ""
                    if directory.isEmpty { return 0 }
                    return target.hasPrefix(directory.lowercased() + "/") ? directory.count : -1
                }
                let lhsDepth = companionDepth(lhs)
                let rhsDepth = companionDepth(rhs)
                if lhsDepth != rhsDepth { return lhsDepth > rhsDepth }
                if lhs.pagePath != rhs.pagePath { return lhs.pagePath < rhs.pagePath }
                return lhs.lineLocation < rhs.lineLocation
            }
        var assignedFiles = Set<String>()
        for item in candidates {
            guard let target = linkedNotes[item.id]?.path,
                  !assignedFiles.contains(target), let roots = rootsByFile[target] else { continue }
            var node: WorkspaceTodoItem? = item
            while let current = node, current.pagePath != target {
                node = parentByID[current.id].flatMap { itemsByID[$0] }
            }
            guard node == nil else { continue }
            assignedFiles.insert(target)
            for root in roots { parentByID[root.id] = item.id }
        }

        func rootItem(for item: WorkspaceTodoItem) -> WorkspaceTodoItem {
            var root = item
            while let parent = parentByID[root.id].flatMap({ itemsByID[$0] }) {
                root = parent
            }
            return root
        }

        let allMatches = todos.filteredAndSorted(filter: filter, sort: sort, includeCompleted: true)
            .flatMap(\.items)
        let matches = allMatches.filter { item in
            if let allowedItemIDs, !allowedItemIDs.contains(item.id) { return false }
            return scope.contains(path: item.pagePath) || scope.contains(path: rootItem(for: item).pagePath)
        }
        let open = matches.filter { !$0.isChecked && !nonMatchingItemIDs.contains($0.id) }
        var visible = Set<String>()
        var visiblePagePaths = Set<String>()
        var openByFile: [String: Int] = [:]
        var completedByFile: [String: Int] = [:]
        var rootPathByItemID: [String: String] = [:]

        for item in matches {
            var root = item
            let isRetainedNonMatching = nonMatchingItemIDs.contains(item.id)
            let showInline = !item.isChecked || includeMatchedCompletedInSections || isRetainedNonMatching
            if showInline { visible.insert(root.id) }
            while let parent = parentByID[root.id].flatMap({ itemsByID[$0] }) {
                root = parent
                if showInline { visible.insert(root.id) }
            }
            rootPathByItemID[item.id] = root.pagePath
            if showInline {
                visiblePagePaths.insert(root.pagePath)
            }
            if item.isChecked && !includeMatchedCompletedInSections {
                completedByFile[root.pagePath, default: 0] += 1
            } else if !isRetainedNonMatching {
                openByFile[root.pagePath, default: 0] += 1
            }
        }

        var recentlyCompletedByFile: [String: [WorkspaceTodoOutline.Row]] = [:]
        var hiddenCompletedByFile: [String: [WorkspaceTodoOutline.Row]] = [:]
        var hiddenCompletedCount = 0

        for item in matches where item.isChecked && !visible.contains(item.id) {
            let sectionPath = rootPathByItemID[item.id] ?? item.pagePath
            let parentID = parentByID[item.id]
            let parentTitle = parentID.flatMap { itemsByID[$0]?.displayText }
            let row = WorkspaceTodoOutline.Row(
                item: item,
                depth: 0,
                parentTitle: parentTitle,
                parentID: parentID,
                linkedNote: linkedNotes[item.id]
            )
            if sessionCompletedIDs.contains(item.id) {
                recentlyCompletedByFile[sectionPath, default: []].append(row)
            } else {
                hiddenCompletedCount += 1
                if includeHiddenCompleted {
                    hiddenCompletedByFile[sectionPath, default: []].append(row)
                }
            }
        }

        let shown = items.filter { visible.contains($0.id) }
        let children = Dictionary(grouping: shown.filter { parentByID[$0.id] != nil }) {
            parentByID[$0.id]
        }
        let roots = Dictionary(grouping: shown.filter { parentByID[$0.id] == nil }, by: \.pagePath)
        let activePagePaths = Set(openByFile.keys)
            .union(recentlyCompletedByFile.keys)
            .union(visiblePagePaths)
        let orderedPages = todos.sortGroups(
            activePagePaths.compactMap { pagesByPath[$0] },
            by: sort,
            openCounts: openByFile
        )
        let sections = orderedPages.map { page -> WorkspaceTodoOutline.Section in
            let path = page.pagePath
            var rows: [WorkspaceTodoOutline.Row] = []
            func append(_ item: WorkspaceTodoItem, depth: Int, parentTitle: String?) {
                rows.append(.init(item: item, depth: depth, parentTitle: parentTitle,
                                  parentID: parentByID[item.id], linkedNote: linkedNotes[item.id]))
                for child in children[item.id] ?? [] {
                    append(child, depth: depth + 1, parentTitle: item.displayText)
                }
            }
            for item in roots[path] ?? [] { append(item, depth: 0, parentTitle: nil) }
            let recentRows = (recentlyCompletedByFile[path] ?? []).sorted {
                if $0.item.pagePath != $1.item.pagePath {
                    return $0.item.pagePath < $1.item.pagePath
                }
                return $0.item.lineLocation < $1.item.lineLocation
            }
            return .init(
                page: page,
                rows: rows,
                recentlyCompletedRows: recentRows,
                openCount: openByFile[path, default: 0],
                completedCount: completedByFile[path, default: 0]
            )
        }

        let hiddenRows: [WorkspaceTodoOutline.Row]
        if includeHiddenCompleted && !hiddenCompletedByFile.isEmpty {
            let hiddenPages = todos.sortGroups(
                hiddenCompletedByFile.keys.compactMap { pagesByPath[$0] },
                by: sort,
                openCounts: openByFile
            )
            hiddenRows = hiddenPages.flatMap { page in
                (hiddenCompletedByFile[page.pagePath] ?? []).sorted {
                    if $0.item.pagePath != $1.item.pagePath {
                        return $0.item.pagePath < $1.item.pagePath
                    }
                    return $0.item.lineLocation < $1.item.lineLocation
                }
            }
        } else {
            hiddenRows = []
        }

        return .init(
            sections: sections,
            openCount: open.count,
            completedCount: matches.filter(\.isChecked).count,
            hiddenCompletedCount: hiddenCompletedCount,
            hiddenCompletedRows: hiddenRows
        )
    }
}
