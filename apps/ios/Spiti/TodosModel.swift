import Foundation

/// Canonical content model for checklist rows across notes, Todo views, and inline Todo views.
/// Keeps resolved child-note titles strictly plain text while allowing raw inline Markdown everywhere else.
enum ChecklistRowContent: Equatable {
    case linkedNoteTitle(String)
    case inlineMarkdown(String)

    /// Conservative fast check used to keep plain/linked-note rows combined as single accessibility buttons
    /// while preserving individual link elements when inline Markdown may contain clickable links.
    var mayContainInlineLinks: Bool {
        switch self {
        case .linkedNoteTitle:
            return false
        case .inlineMarkdown(let markdown):
            return markdown.contains("[")
                || markdown.contains("://")
                || markdown.contains("www.")
                || markdown.contains("@")
                || markdown.contains(".")
        }
    }
}

struct WorkspaceTodoItem: Equatable, Identifiable, Hashable {
    let id: String
    let pagePath: String
    let lineLocation: Int
    let occurrenceIndex: Int
    let indentLevel: Int
    let rawLineText: String
    let rawContent: String
    let displayText: String
    let itemTags: [String]
    let effectiveTags: Set<String>
    let mentionedMemberIDs: [UUID]
    let effectiveMentionedMemberIDs: Set<UUID>
    let memberEntityIDs: Set<UUID>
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
    let pageTags: [String]
    let memberEntityIDs: Set<UUID>
    let frontmatterProperties: [String: String]
    let items: [WorkspaceTodoItem]
    var completedItems: [WorkspaceTodoItem] = []
    var allItems: [WorkspaceTodoItem] {
        (items + completedItems).sorted { $0.lineLocation < $1.lineLocation }
    }

    struct FilterMetadata {
        let pageProperties: [String: String]
        let itemMentionedMemberIDs: Set<UUID>
        fileprivate let linkedEntry: WorkspaceEntrySummary?

        var propertySourcePath: String? { linkedEntry?.path }

        var properties: [String: String] {
            guard let linkedEntry else { return pageProperties }
            return pageProperties.merging(linkedEntry.frontmatterProperties) { _, linkedValue in linkedValue }
        }

        var mentionedMemberIDs: Set<UUID> {
            guard let linkedEntry else { return itemMentionedMemberIDs }
            return itemMentionedMemberIDs.union(linkedEntry.mentionedMemberIDs)
        }
    }

    /// The linked note's properties override the page for this checklist row.
    func filterMetadata(
        for item: WorkspaceTodoItem,
        pathCatalog: LogicalPathCatalog,
        entryForLowerPath: (String) -> WorkspaceEntrySummary?
    ) -> FilterMetadata {
        let linkedEntry = WorkspaceIndex.linkedEntry(
            item.linkTarget,
            from: pagePath,
            pathCatalog: pathCatalog,
            entryForLowerPath: entryForLowerPath
        )
        return FilterMetadata(
            pageProperties: frontmatterProperties,
            itemMentionedMemberIDs: item.effectiveMentionedMemberIDs,
            linkedEntry: linkedEntry
        )
    }

    var id: String { pagePath }
}

enum TodoSortStorage {
    static let storageKey = "todos-sort-order"
}

struct WorkspaceTodoSnapshot: Equatable {
    static let empty = WorkspaceTodoSnapshot(
        groups: [],
        totalOpenCount: 0
    )

    let sourceGroups: [WorkspaceTodoPageGroup]
    var groups: [WorkspaceTodoPageGroup] { sourceGroups.filter { !$0.items.isEmpty } }
    let totalOpenCount: Int

    init(
        groups: [WorkspaceTodoPageGroup],
        totalOpenCount: Int
    ) {
        self.sourceGroups = groups
        self.totalOpenCount = totalOpenCount
    }

    func sortGroups(
        _ groups: [WorkspaceTodoPageGroup],
        by spec: SortSpec,
        openCounts: [String: Int] = [:],
        index: WorkspaceIndex? = nil,
        sortContext: ItemSortContext = .empty
    ) -> [WorkspaceTodoPageGroup] {
        ItemSorter.sort(groups, by: spec) { group in
            let entry = index?.entry(forPath: group.pagePath)
            let count = openCounts[group.pagePath] ?? group.items.count { !$0.isChecked }
            return SortableItem(
                title: group.title,
                canonicalPath: group.pagePath,
                createdAt: entry?.createdAt,
                updatedAt: group.updatedAt,
                lastPresence: sortContext.lastPresence(forPath: group.pagePath),
                matchingCount: count,
                properties: entry?.frontmatterProperties ?? group.frontmatterProperties,
                pluginProperties: sortContext.pluginProperties(forPath: group.pagePath),
                propertyRegistry: sortContext.propertyRegistry,
                roster: sortContext.roster
            )
        }
    }
}

enum WorkspaceTodoExtractor {
    /// Resolves effective completion state for link-only checklist items from each linked note's
    /// canonical `checked` property (`linkedEntry?.checkedProperty ?? item.isChecked`), re-partitioning
    /// `items` (open) vs `completedItems` (done) so counts and views stay consistent.
    static func resolvingLinkedChecked(
        groups: [WorkspaceTodoPageGroup],
        pathCatalog: LogicalPathCatalog,
        entryForLowerPath: (String) -> WorkspaceEntrySummary?
    ) -> [WorkspaceTodoPageGroup] {
        groups.map { group in
            var open: [WorkspaceTodoItem] = []
            var completed: [WorkspaceTodoItem] = []
            var changed = false
            for var item in group.allItems {
                if let linked = WorkspaceIndex.linkedEntry(
                    item.linkTarget,
                    from: group.pagePath,
                    pathCatalog: pathCatalog,
                    entryForLowerPath: entryForLowerPath
                ),
                   let linkedChecked = linked.checkedProperty,
                   linkedChecked != item.isChecked {
                    item.isChecked = linkedChecked
                    changed = true
                }
                if item.isChecked {
                    completed.append(item)
                } else {
                    open.append(item)
                }
            }
            guard changed else { return group }
            return WorkspaceTodoPageGroup(
                pagePath: group.pagePath,
                title: group.title,
                icon: group.icon,
                isContact: group.isContact,
                directoryLabel: group.directoryLabel,
                topLevelFolder: group.topLevelFolder,
                updatedAt: group.updatedAt,
                pageTags: group.pageTags,
                memberEntityIDs: group.memberEntityIDs,
                frontmatterProperties: group.frontmatterProperties,
                items: open,
                completedItems: completed
            )
        }
    }

    static func extractPageGroup(
        summary: WorkspaceEntrySummary,
        document: NoteDocument,
        pageMetadata: WorkspacePageFilterMetadata? = nil,
        roster: HouseholdRoster? = nil
    ) -> (group: WorkspaceTodoPageGroup, fallbackNames: [UUID: String])? {
        let metadata = pageMetadata ?? WorkspacePageFilterMetadata.extract(summary: summary, document: document, roster: roster)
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

            let mentions = WorkspaceMentions.extract(from: rawContent, roster: roster)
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

            let effectiveMentionedMemberIDs = metadata.nonChecklistMentionedMemberIDs.union(mentionedIDs)
            let memberEntityIDs = metadata.memberEntityIDs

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
                rawContent: rawContent,
                displayText: display,
                itemTags: itemTags,
                effectiveTags: effectiveTags,
                mentionedMemberIDs: mentionedIDs,
                effectiveMentionedMemberIDs: effectiveMentionedMemberIDs,
                memberEntityIDs: memberEntityIDs,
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
            pageTags: metadata.nonChecklistTags,
            memberEntityIDs: metadata.memberEntityIDs,
            frontmatterProperties: metadata.frontmatterProperties,
            items: items,
            completedItems: completedItems
        )
        return (group, fallbackNames)
    }

    static func buildSnapshot(
        groups: [WorkspaceTodoPageGroup],
        fallbackNames: [UUID: String] = [:]
    ) -> WorkspaceTodoSnapshot {
        _ = fallbackNames
        let totalOpen = groups.reduce(0) { $0 + $1.items.count }
        return WorkspaceTodoSnapshot(
            groups: groups,
            totalOpenCount: totalOpen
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
        var displayTitle: String { linkedNote?.title ?? item.displayText }
        var content: ChecklistRowContent {
            if let linkedNote {
                return .linkedNoteTitle(linkedNote.title)
            }
            return .inlineMarkdown(item.rawContent)
        }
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
        WorkspaceIndex.linkedNote(
            target,
            from: path,
            pathCatalog: pathCatalog,
            entryForLowerPath: { entry(forPath: $0) }
        )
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
        sort: SortSpec,
        sortContext: ItemSortContext = .empty,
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
            .filter { linkedNotes[$0.id] != nil && scope.contains(path: $0.pagePath, in: pathCatalog) }
            .sorted { lhs, rhs in
                func companionDepth(_ item: WorkspaceTodoItem) -> Int {
                    let directory = pathCatalog.companionDirectory(forStorage: item.pagePath)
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

        let matches = items.filter { item in
            if let allowedItemIDs, !allowedItemIDs.contains(item.id) { return false }
            return scope.contains(path: item.pagePath, in: pathCatalog) || scope.contains(path: rootItem(for: item).pagePath, in: pathCatalog)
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
                if let allowedItemIDs,
                   !allowedItemIDs.contains(parent.id),
                   let parentEntry = entry(forPath: parent.pagePath),
                   parentEntry.isArchived || parentEntry.isHidden {
                    break
                }
                root = parent
                if showInline { visible.insert(root.id) }
            }
            rootPathByItemID[item.id] = root.pagePath
            if showInline {
                visiblePagePaths.insert(root.pagePath)
            }
            if item.isChecked {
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
            let parentTitle = parentID.flatMap { linkedNotes[$0]?.title ?? itemsByID[$0]?.displayText }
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
            openCounts: openByFile,
            index: self,
            sortContext: sortContext
        )
        let sections = orderedPages.map { page -> WorkspaceTodoOutline.Section in
            let path = page.pagePath
            var rows: [WorkspaceTodoOutline.Row] = []
            func append(_ item: WorkspaceTodoItem, depth: Int, parentTitle: String?) {
                rows.append(.init(item: item, depth: depth, parentTitle: parentTitle,
                                  parentID: parentByID[item.id], linkedNote: linkedNotes[item.id]))
                let rowTitle = linkedNotes[item.id]?.title ?? item.displayText
                for child in children[item.id] ?? [] {
                    append(child, depth: depth + 1, parentTitle: rowTitle)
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
                openCounts: openByFile,
                index: self,
                sortContext: sortContext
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

struct WorkspacePageFilterMetadata {
    let blocks: [MarkdownBlock]
    let nonChecklistTags: [String]
    let nonChecklistTagSet: Set<String>
    let allPageTags: [String]
    let allPageTagSet: Set<String>
    let memberEntityIDs: Set<UUID>
    let nonChecklistMentionedMemberIDs: Set<UUID>
    let allMentionedMemberIDs: Set<UUID>
    let bodyMentionedFallbackNames: [String]
    let fallbackNames: [UUID: String]
    let topLevelFolder: String?
    let frontmatterProperties: [String: String]

    static func extract(
        summary: WorkspaceEntrySummary,
        document: NoteDocument,
        roster: HouseholdRoster? = nil,
        propertyRegistry: PropertyRegistry = .empty
    ) -> WorkspacePageFilterMetadata {
        let blocks = MarkdownBlocks.parse(document.body)

        var nonChecklistOrdered: [String] = []
        var nonChecklistSet = Set<String>()
        var allTagsOrdered: [String] = []
        var allTagsSet = Set<String>()

        var fallbackNames: [UUID: String] = [:]
        var memberEntityIDs = Set<UUID>()
        for entry in document.typedProperties(registry: propertyRegistry) {
            if case .entityMember(let memberID, let label) = entry.parsed {
                memberEntityIDs.insert(memberID)
                if let label, !label.isEmpty, fallbackNames[memberID] == nil {
                    fallbackNames[memberID] = label
                }
            }
        }

        var nonChecklistMentionedIDs = Set<UUID>()
        var allMentionedIDs = Set<UUID>()
        var bodyMentionedNames: [String] = []

        for block in blocks where block.kind != .codeBlock {
            for tag in WorkspaceHashtags.extract(from: block.rawText) {
                if allTagsSet.insert(tag).inserted {
                    allTagsOrdered.append(tag)
                }
                if !block.isChecklist && nonChecklistSet.insert(tag).inserted {
                    nonChecklistOrdered.append(tag)
                }
            }
            for mention in WorkspaceMentions.extract(from: block.rawText, roster: roster) {
                allMentionedIDs.insert(mention.id)
                if !block.isChecklist {
                    nonChecklistMentionedIDs.insert(mention.id)
                }
                bodyMentionedNames.append(mention.name)
                if fallbackNames[mention.id] == nil {
                    fallbackNames[mention.id] = mention.name
                }
            }
        }

        var frontmatterProperties: [String: String] = [:]
        for prop in document.searchableScalarProperties {
            let key = PropertySchema.normalizeKey(prop.key)
            let val = prop.value.trimmingCharacters(in: .whitespacesAndNewlines)
            if !key.isEmpty && !val.isEmpty {
                frontmatterProperties[key] = val
            }
        }
        if document.isPinned {
            frontmatterProperties["pinned"] = "true"
        }
        if document.isArchived {
            frontmatterProperties["archived"] = "true"
        }
        if let icon = document.icon {
            frontmatterProperties["icon"] = icon
        }

        return WorkspacePageFilterMetadata(
            blocks: blocks,
            nonChecklistTags: nonChecklistOrdered,
            nonChecklistTagSet: nonChecklistSet,
            allPageTags: allTagsOrdered,
            allPageTagSet: allTagsSet,
            memberEntityIDs: memberEntityIDs,
            nonChecklistMentionedMemberIDs: nonChecklistMentionedIDs,
            allMentionedMemberIDs: allMentionedIDs,
            bodyMentionedFallbackNames: bodyMentionedNames,
            fallbackNames: fallbackNames,
            topLevelFolder: topLevelFolder(for: summary.path),
            frontmatterProperties: frontmatterProperties
        )
    }

    static func extractMentions(from text: String, roster: HouseholdRoster? = nil) -> [(id: UUID, name: String)] {
        WorkspaceMentions.extract(from: text, roster: roster)
    }

    static func topLevelFolder(for path: String) -> String? {
        let parts = path.split(separator: "/").map(String.init)
        guard parts.count >= 2 else { return nil }
        return parts.first
    }
}
