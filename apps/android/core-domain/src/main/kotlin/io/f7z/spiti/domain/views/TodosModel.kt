package io.f7z.spiti.domain.views

import io.f7z.spiti.domain.markdown.MarkdownBlockKind
import io.f7z.spiti.domain.markdown.MarkdownBlocks
import io.f7z.spiti.domain.markdown.MemberReference
import io.f7z.spiti.domain.markdown.NoteDocument
import io.f7z.spiti.domain.markdown.WorkspaceHashtags
import io.f7z.spiti.domain.workspace.DomainCollator
import io.f7z.spiti.domain.workspace.DomainPlainSummary
import io.f7z.spiti.domain.workspace.DueLabel
import io.f7z.spiti.domain.workspace.WorkspaceEntrySummary
import io.f7z.spiti.domain.workspace.WorkspaceIndex
import io.f7z.spiti.domain.workspace.WorkspacePath
import io.f7z.spiti.domain.workspace.WorkspaceScope
import io.f7z.spiti.domain.workspace.WorkspaceTagSummary
import java.time.LocalDate
import java.time.format.DateTimeFormatter
import java.time.temporal.ChronoUnit
import java.util.Locale
import java.util.UUID

data class WorkspaceTodoItem(
    val id: String,
    val pagePath: String,
    val lineLocation: Int,
    val occurrenceIndex: Int,
    val indentLevel: Int,
    val rawLineText: String,
    val displayText: String,
    val itemTags: List<String>,
    val effectiveTags: Set<String>,
    val mentionedMemberIds: List<String>,
    val effectiveMemberIds: Set<String>,
    val mentionedFallbackNames: List<String>,
    val isChecked: Boolean = false,
    val parentId: String? = null,
    val siblingGroup: String = "",
    val linkTarget: String? = null,
    val effectiveMentionedMemberIds: Set<String> = mentionedMemberIds.toSet(),
)

data class WorkspaceTodoPageGroup(
    val pagePath: String,
    val title: String,
    val icon: String?,
    val isContact: Boolean,
    val directoryLabel: String?,
    val topLevelFolder: String?,
    val updatedAtMs: Long,
    val dueDate: LocalDate?,
    val pageTags: List<String>,
    val assignedToMemberId: String?,
    val assignedToFallbackName: String?,
    val frontmatterProperties: Map<String, String>,
    val items: List<WorkspaceTodoItem>,
    val completedItems: List<WorkspaceTodoItem> = emptyList()
) {
    val id: String get() = pagePath

    val allItems: List<WorkspaceTodoItem>
        get() = (items + completedItems).sortedBy { it.lineLocation }

    fun dueLabel(today: LocalDate = LocalDate.now()): DueLabel? {
        val due = dueDate ?: return null
        val days = ChronoUnit.DAYS.between(today, due)
        return when {
            days < 0 -> {
                val overdueDays = -days
                DueLabel(
                    text = if (overdueDays == 1L) "1 day overdue" else "$overdueDays days overdue",
                    isOverdue = true,
                    isToday = false
                )
            }
            days == 0L -> DueLabel("Due today", isOverdue = false, isToday = true)
            days == 1L -> DueLabel("Due tomorrow", isOverdue = false, isToday = false)
            else -> DueLabel("Due ${due.format(dueFormatter)}", isOverdue = false, isToday = false)
        }
    }

    companion object {
        private val dueFormatter = DateTimeFormatter.ofPattern("EEE MMM d", Locale.ENGLISH)
    }
}

enum class TodoSortOption(val id: String, val label: String, val systemImage: String) {
    MOST_RECENT("mostRecent", "Most Recent", "clock"),
    OLDEST_FIRST("oldestFirst", "Oldest First", "clock.arrow.circlepath"),
    DUE_DATE("dueDate", "Due Date", "calendar"),
    PAGE_NAME("pageName", "Page Name", "textformat.abc"),
    MOST_TODOS("mostTodos", "Most Todos", "number");

    companion object {
        const val STORAGE_KEY = "todos-sort-order"
    }
}

data class CompletedTodoUndo(
    val id: String = UUID.randomUUID().toString(),
    val pagePath: String,
    val displayText: String,
    val checkedRawLine: String,
    val movedLineLocation: Int
)

data class WorkspaceTodoSnapshot(
    val sourceGroups: List<WorkspaceTodoPageGroup>,
    val totalOpenCount: Int,
    val facets: WorkspaceFilterFacets
) {
    val groups: List<WorkspaceTodoPageGroup>
        get() = sourceGroups.filter { it.items.isNotEmpty() }

    val todoTags: List<WorkspaceTagSummary> get() = facets.tags
    val todoFolders: List<String> get() = facets.folders
    val todoPages: List<WorkspaceTodoPageOption> get() = facets.pages
    val todoMentionedMemberIds: Set<String> get() = facets.mentionedMemberIds
    val fallbackNamesByMemberId: Map<String, String> get() = facets.fallbackNamesByMemberId

    fun filteredAndSorted(
        filter: WorkspaceFilterState,
        sort: TodoSortOption,
        includeCompleted: Boolean = false,
        today: LocalDate = LocalDate.now()
    ): List<WorkspaceTodoPageGroup> {
        val prepared = WorkspaceFilterMatcher.PreparedQuery(filter, today)
        val matchedGroups = mutableListOf<WorkspaceTodoPageGroup>()

        for (group in if (includeCompleted) sourceGroups else groups) {
            if (!WorkspaceFilterMatcher.matchesScope(
                    isContact = group.isContact,
                    topLevelFolder = group.topLevelFolder,
                    pagePath = group.pagePath,
                    scope = filter.scope
                )
            ) continue

            if (!WorkspaceFilterMatcher.matchesDue(group.dueDate, filter.due, prepared)) continue
            if (!WorkspaceFilterMatcher.matchesPathPattern(group.pagePath, filter.pathPattern)) continue
            if (!WorkspaceFilterMatcher.matchesPropertyFilters(group.frontmatterProperties, filter.propertyFilters)) continue

            val pageExactFields = listOfNotNull(group.title, group.pagePath, group.directoryLabel, group.assignedToFallbackName) +
                group.pageTags
            val pageTypoFields = listOfNotNull(group.title, group.pagePath, group.directoryLabel, group.assignedToFallbackName)
            val pageMatchesQuery = if (prepared.query.isEmpty()) {
                false
            } else {
                WorkspaceFilterMatcher.matchesSearchFields(
                    prepared = prepared,
                    tags = group.pageTags,
                    exactFields = pageExactFields,
                    typoFields = pageTypoFields
                )
            }

            val filteredItems = (if (includeCompleted) group.allItems else group.items).filter { item ->
                if (!WorkspaceFilterMatcher.matchesTags(item.effectiveTags, prepared)) return@filter false
                if (!WorkspaceFilterMatcher.matchesPerson(item.effectiveMemberIds, filter.person)) return@filter false
                if (prepared.query.isNotEmpty() && !pageMatchesQuery) {
                    val itemExactFields = listOf(item.displayText) + item.itemTags + item.mentionedFallbackNames
                    val itemTypoFields = listOf(item.displayText) + item.mentionedFallbackNames
                    if (!WorkspaceFilterMatcher.matchesSearchFields(
                            prepared = prepared,
                            tags = item.effectiveTags,
                            exactFields = itemExactFields,
                            typoFields = itemTypoFields
                        )
                    ) return@filter false
                }
                true
            }

            if (filteredItems.isNotEmpty()) {
                matchedGroups.add(group.copy(items = filteredItems, completedItems = emptyList()))
            }
        }

        return sortGroups(matchedGroups, sort)
    }

    fun sortGroups(
        groups: List<WorkspaceTodoPageGroup>,
        by: TodoSortOption,
        openCounts: Map<String, Int> = emptyMap()
    ): List<WorkspaceTodoPageGroup> = groups.sortedWith { lhs, rhs ->
        when (by) {
            TodoSortOption.MOST_RECENT -> {
                if (lhs.updatedAtMs != rhs.updatedAtMs) {
                    rhs.updatedAtMs.compareTo(lhs.updatedAtMs)
                } else {
                    compareTitleThenPath(lhs, rhs)
                }
            }
            TodoSortOption.OLDEST_FIRST -> {
                if (lhs.updatedAtMs != rhs.updatedAtMs) {
                    lhs.updatedAtMs.compareTo(rhs.updatedAtMs)
                } else {
                    compareTitleThenPath(lhs, rhs)
                }
            }
            TodoSortOption.DUE_DATE -> {
                val l = lhs.dueDate
                val r = rhs.dueDate
                when {
                    l != null && r != null && l != r -> l.compareTo(r)
                    l != null && r == null -> -1
                    l == null && r != null -> 1
                    lhs.updatedAtMs != rhs.updatedAtMs -> rhs.updatedAtMs.compareTo(lhs.updatedAtMs)
                    else -> compareTitleThenPath(lhs, rhs)
                }
            }
            TodoSortOption.PAGE_NAME -> compareTitleThenPath(lhs, rhs)
            TodoSortOption.MOST_TODOS -> {
                val lhsOpen = openCounts[lhs.pagePath] ?: lhs.items.count { !it.isChecked }
                val rhsOpen = openCounts[rhs.pagePath] ?: rhs.items.count { !it.isChecked }
                when {
                    lhsOpen != rhsOpen -> rhsOpen.compareTo(lhsOpen)
                    lhs.updatedAtMs != rhs.updatedAtMs -> rhs.updatedAtMs.compareTo(lhs.updatedAtMs)
                    else -> compareTitleThenPath(lhs, rhs)
                }
            }
        }
    }

    private fun compareTitleThenPath(lhs: WorkspaceTodoPageGroup, rhs: WorkspaceTodoPageGroup): Int {
        val titleOrder = DomainCollator.compareCaseInsensitive(lhs.title, rhs.title)
        return if (titleOrder != 0) titleOrder else DomainCollator.compareCaseInsensitive(lhs.pagePath, rhs.pagePath)
    }

    companion object {
        val EMPTY = WorkspaceTodoSnapshot(
            sourceGroups = emptyList(),
            totalOpenCount = 0,
            facets = WorkspaceFilterFacets.EMPTY
        )
    }
}

internal object WorkspaceTodoExtractor {
    fun extractPageGroup(
        summary: WorkspaceEntrySummary,
        document: NoteDocument,
        pageMetadata: WorkspacePageFilterMetadata? = null
    ): Pair<WorkspaceTodoPageGroup, Map<String, String>>? {
        val metadata = pageMetadata ?: WorkspacePageFilterMetadata.extract(summary, document)
        val fallbackNames = metadata.fallbackNames.toMutableMap()
        val items = mutableListOf<WorkspaceTodoItem>()
        val completedItems = mutableListOf<WorkspaceTodoItem>()
        val structure = MarkdownBlocks.ListStructure(metadata.blocks)
        val knownChecklists = mutableMapOf<Int, String>()

        for ((index, block) in metadata.blocks.withIndex()) {
            val kind = block.kind as? MarkdownBlockKind.Checklist
                ?: continue

            val rawContent = if (block.contentRange.length > 0) {
                block.contentRange.substring(document.body)
            } else {
                block.displayText
            }
            val display = cleanDisplayText(if (block.linkTarget != null) block.displayText else rawContent)
            if (display.isEmpty()) continue

            val itemTags = WorkspaceHashtags.extract(rawContent)
            val effectiveTags = metadata.nonChecklistTagSet + itemTags

            val mentions = MemberReference.extractMentions(rawContent)
            val mentionedIds = mutableListOf<String>()
            val mentionedNames = mutableListOf<String>()
            for ((mId, mName) in mentions) {
                if (mId !in mentionedIds) mentionedIds.add(mId)
                mentionedNames.add(mName)
                fallbackNames.putIfAbsent(mId, mName)
            }

            val effectiveMemberIds = mentionedIds.toMutableSet()
            metadata.assignedToMemberId?.let { effectiveMemberIds.add(it) }

            val rawLocation = block.rawRange.start
            val id = "${summary.path}#$rawLocation"
            var parent = structure.parents[index]
            while (parent != null && parent !in knownChecklists) {
                parent = structure.parents[parent]
            }
            knownChecklists[index] = id

            val item = WorkspaceTodoItem(
                id = id,
                pagePath = summary.path,
                lineLocation = rawLocation,
                occurrenceIndex = if (kind.checked) completedItems.size else items.size,
                indentLevel = kind.indentLevel,
                rawLineText = block.rawText,
                displayText = display,
                itemTags = itemTags,
                effectiveTags = effectiveTags,
                mentionedMemberIds = mentionedIds,
                effectiveMentionedMemberIds = metadata.nonChecklistMentionedMemberIds + mentionedIds,
                effectiveMemberIds = effectiveMemberIds,
                mentionedFallbackNames = mentionedNames,
                isChecked = kind.checked,
                parentId = parent?.let { knownChecklists[it] },
                siblingGroup = structure.siblingGroup(index),
                linkTarget = block.linkTarget
            )
            if (kind.checked) completedItems.add(item) else items.add(item)
        }

        if (items.isEmpty() && completedItems.isEmpty()) return null

        val group = WorkspaceTodoPageGroup(
            pagePath = summary.path,
            title = summary.title,
            icon = summary.icon,
            isContact = summary.isContact,
            directoryLabel = summary.directoryLabel,
            topLevelFolder = metadata.topLevelFolder,
            updatedAtMs = summary.updatedAtMs,
            dueDate = summary.dueDate,
            pageTags = metadata.nonChecklistTags,
            assignedToMemberId = metadata.assignedToMemberId,
            assignedToFallbackName = metadata.assignedToFallbackName,
            frontmatterProperties = metadata.frontmatterProperties,
            items = items,
            completedItems = completedItems
        )
        return group to fallbackNames
    }

    fun buildSnapshot(
        groups: List<WorkspaceTodoPageGroup>,
        fallbackNames: Map<String, String>
    ): WorkspaceTodoSnapshot {
        var totalOpen = 0
        val tagCounts = mutableMapOf<String, Int>()
        val folderSet = mutableSetOf<String>()
        val memberIds = mutableSetOf<String>()
        val pageOptions = mutableListOf<WorkspaceFilterPageOption>()

        for (group in groups) {
            totalOpen += group.items.size
            pageOptions.add(
                WorkspaceFilterPageOption(
                    path = group.pagePath,
                    title = group.title,
                    count = group.allItems.size
                )
            )
            if (!group.isContact && group.topLevelFolder != null) {
                folderSet.add(group.topLevelFolder)
            }
            for (item in group.allItems) {
                for (tag in item.effectiveTags) {
                    tagCounts[tag] = (tagCounts[tag] ?: 0) + 1
                }
                memberIds.addAll(item.effectiveMemberIds)
            }
        }

        val todoTags = tagCounts.entries
            .map { WorkspaceTagSummary(it.key, it.value) }
            .sortedWith { lhs, rhs ->
                if (lhs.count != rhs.count) rhs.count.compareTo(lhs.count) else lhs.tag.compareTo(rhs.tag)
            }
        val todoFolders = folderSet.sortedWith(DomainCollator::compareCaseInsensitive)
        val todoPages = pageOptions.sortedWith { lhs, rhs ->
            val cmp = DomainCollator.compareCaseInsensitive(lhs.title, rhs.title)
            if (cmp != 0) cmp else DomainCollator.compareCaseInsensitive(lhs.path, rhs.path)
        }

        return WorkspaceTodoSnapshot(
            sourceGroups = groups,
            totalOpenCount = totalOpen,
            facets = WorkspaceFilterFacets(
                tags = todoTags,
                folders = todoFolders,
                pages = todoPages,
                mentionedMemberIds = memberIds,
                fallbackNamesByMemberId = fallbackNames
            )
        )
    }

    fun cleanDisplayText(rawContent: String): String = DomainPlainSummary.plainLine(rawContent)
}

data class WorkspaceTodoOutline(
    val sections: List<Section>,
    val openCount: Int,
    val completedCount: Int,
    val hiddenCompletedCount: Int,
    val hiddenCompletedRows: List<Row>
) {
    data class Row(
        val item: WorkspaceTodoItem,
        val depth: Int,
        val parentTitle: String?,
        val parentId: String?,
        val linkedNote: WorkspaceEntrySummary?
    ) {
        val id: String get() = item.id
    }

    data class Section(
        val page: WorkspaceTodoPageGroup,
        val rows: List<Row>,
        val recentlyCompletedRows: List<Row>,
        val openCount: Int,
        val completedCount: Int
    ) {
        val id: String get() = page.pagePath
    }
}

fun WorkspaceIndex.checklistLinkedNote(target: String?, fromPath: String): WorkspaceEntrySummary? {
    if (target == null) return null
    val resolved = WorkspacePath.resolveLink(target, fromPath) ?: return null
    val note = entry(resolved) ?: return null
    return if (note.path != fromPath) note else null
}

fun checklistPreview(note: WorkspaceEntrySummary?, itemTitle: String): String? {
    val preview = note?.checklistPreview ?: return null
    val lines = preview.split('\n').filter { it.isNotEmpty() }
    if (lines.firstOrNull() == itemTitle) {
        val remainder = lines.drop(1).joinToString("\n")
        return remainder.ifEmpty { null }
    }
    return preview
}

fun WorkspaceIndex.todoOutline(
    filter: WorkspaceFilterState,
    sort: TodoSortOption,
    scope: WorkspaceScope = WorkspaceScope.home,
    sessionCompletedIds: Set<String> = emptySet(),
    includeHiddenCompleted: Boolean = false,
    allowedItemIds: Set<String>? = null,
    nonMatchingItemIds: Set<String> = emptySet(),
    includeMatchedCompletedInSections: Boolean = false,
    today: LocalDate = LocalDate.now()
): WorkspaceTodoOutline {
    val pages = todos.sourceGroups
    val items = pages.flatMap { it.allItems }
    val itemsById = items.associateBy { it.id }
    val pagesByPath = pages.associateBy { it.pagePath }
    val linkedNotes = items.associate { it.id to checklistLinkedNote(it.linkTarget, it.pagePath) }
    val rootsByFile = items.filter { it.parentId == null }.groupBy { it.pagePath }
    val parentById = items.associate { it.id to it.parentId }.toMutableMap()

    fun companionDepth(item: WorkspaceTodoItem): Int {
        val directory = WorkspacePath.companionDirectory(item.pagePath)
        val target = linkedNotes[item.id]?.path?.lowercase(Locale.ROOT) ?: ""
        if (directory.isEmpty()) return 0
        return if (target.startsWith("${directory.lowercase(Locale.ROOT)}/")) directory.length else -1
    }

    val candidates = items
        .filter { linkedNotes[it.id] != null && scope.contains(it.pagePath) }
        .sortedWith { lhs, rhs ->
            val ld = companionDepth(lhs)
            val rd = companionDepth(rhs)
            when {
                ld != rd -> rd.compareTo(ld)
                lhs.pagePath != rhs.pagePath -> lhs.pagePath.compareTo(rhs.pagePath)
                else -> lhs.lineLocation.compareTo(rhs.lineLocation)
            }
        }

    val assignedFiles = mutableSetOf<String>()
    for (item in candidates) {
        val target = linkedNotes[item.id]?.path ?: continue
        if (target in assignedFiles) continue
        val roots = rootsByFile[target] ?: continue
        var node: WorkspaceTodoItem? = item
        while (node != null && node.pagePath != target) {
            node = parentById[node.id]?.let { itemsById[it] }
        }
        if (node != null) continue
        assignedFiles.add(target)
        for (root in roots) {
            parentById[root.id] = item.id
        }
    }

    fun rootItem(item: WorkspaceTodoItem): WorkspaceTodoItem {
        var root = item
        while (true) {
            val parent = parentById[root.id]?.let { itemsById[it] } ?: break
            root = parent
        }
        return root
    }

    val allMatches = todos.filteredAndSorted(filter = filter, sort = sort, includeCompleted = true, today = today)
        .flatMap { it.items }
    val matches = allMatches.filter { item ->
        if (allowedItemIds != null && item.id !in allowedItemIds) return@filter false
        scope.contains(item.pagePath) || scope.contains(rootItem(item).pagePath)
    }
    val open = matches.filter { !it.isChecked && it.id !in nonMatchingItemIds }

    val visible = mutableSetOf<String>()
    val visiblePagePaths = mutableSetOf<String>()
    val openByFile = mutableMapOf<String, Int>()
    val completedByFile = mutableMapOf<String, Int>()
    val rootPathByItemId = mutableMapOf<String, String>()

    for (item in matches) {
        var root = item
        val isRetainedNonMatching = item.id in nonMatchingItemIds
        val showInline = !item.isChecked || includeMatchedCompletedInSections || isRetainedNonMatching
        if (showInline) visible.add(root.id)
        while (true) {
            val parent = parentById[root.id]?.let { itemsById[it] } ?: break
            root = parent
            if (showInline) visible.add(root.id)
        }
        rootPathByItemId[item.id] = root.pagePath
        if (showInline) {
            visiblePagePaths.add(root.pagePath)
        }
        if (item.isChecked && !includeMatchedCompletedInSections) {
            completedByFile[root.pagePath] = (completedByFile[root.pagePath] ?: 0) + 1
        } else if (!isRetainedNonMatching) {
            openByFile[root.pagePath] = (openByFile[root.pagePath] ?: 0) + 1
        }
    }

    val recentlyCompletedByFile = mutableMapOf<String, MutableList<WorkspaceTodoOutline.Row>>()
    val hiddenCompletedByFile = mutableMapOf<String, MutableList<WorkspaceTodoOutline.Row>>()
    var hiddenCompletedCount = 0

    for (item in matches) {
        if (!item.isChecked || item.id in visible) continue
        val sectionPath = rootPathByItemId[item.id] ?: item.pagePath
        val parentId = parentById[item.id]
        val parentTitle = parentId?.let { itemsById[it]?.displayText }
        val row = WorkspaceTodoOutline.Row(
            item = item,
            depth = 0,
            parentTitle = parentTitle,
            parentId = parentId,
            linkedNote = linkedNotes[item.id]
        )
        if (item.id in sessionCompletedIds) {
            recentlyCompletedByFile.getOrPut(sectionPath) { mutableListOf() }.add(row)
        } else {
            hiddenCompletedCount++
            if (includeHiddenCompleted) {
                hiddenCompletedByFile.getOrPut(sectionPath) { mutableListOf() }.add(row)
            }
        }
    }

    val shown = items.filter { it.id in visible }
    val children = shown.filter { parentById[it.id] != null }.groupBy { parentById[it.id]!! }
    val roots = shown.filter { parentById[it.id] == null }.groupBy { it.pagePath }
    val activePagePaths = (openByFile.keys + recentlyCompletedByFile.keys + visiblePagePaths).toSet()
    val orderedPages = todos.sortGroups(
        activePagePaths.mapNotNull { pagesByPath[it] },
        by = sort,
        openCounts = openByFile
    )

    val sections = orderedPages.map { page ->
        val path = page.pagePath
        val rows = mutableListOf<WorkspaceTodoOutline.Row>()
        fun append(item: WorkspaceTodoItem, depth: Int, parentTitle: String?) {
            rows.add(
                WorkspaceTodoOutline.Row(
                    item = item,
                    depth = depth,
                    parentTitle = parentTitle,
                    parentId = parentById[item.id],
                    linkedNote = linkedNotes[item.id]
                )
            )
            for (child in children[item.id].orEmpty()) {
                append(child, depth + 1, item.displayText)
            }
        }
        for (item in roots[path].orEmpty()) {
            append(item, 0, null)
        }
        val recentRows = (recentlyCompletedByFile[path] ?: emptyList()).sortedWith { a, b ->
            if (a.item.pagePath != b.item.pagePath) {
                a.item.pagePath.compareTo(b.item.pagePath)
            } else {
                a.item.lineLocation.compareTo(b.item.lineLocation)
            }
        }
        WorkspaceTodoOutline.Section(
            page = page,
            rows = rows,
            recentlyCompletedRows = recentRows,
            openCount = openByFile[path] ?: 0,
            completedCount = completedByFile[path] ?: 0
        )
    }

    val hiddenRows = if (includeHiddenCompleted && hiddenCompletedByFile.isNotEmpty()) {
        val hiddenPages = todos.sortGroups(
            hiddenCompletedByFile.keys.mapNotNull { pagesByPath[it] },
            by = sort,
            openCounts = openByFile
        )
        hiddenPages.flatMap { page ->
            (hiddenCompletedByFile[page.pagePath] ?: emptyList()).sortedWith { a, b ->
                if (a.item.pagePath != b.item.pagePath) {
                    a.item.pagePath.compareTo(b.item.pagePath)
                } else {
                    a.item.lineLocation.compareTo(b.item.lineLocation)
                }
            }
        }
    } else {
        emptyList()
    }

    return WorkspaceTodoOutline(
        sections = sections,
        openCount = open.size,
        completedCount = matches.count { it.isChecked },
        hiddenCompletedCount = hiddenCompletedCount,
        hiddenCompletedRows = hiddenRows
    )
}
