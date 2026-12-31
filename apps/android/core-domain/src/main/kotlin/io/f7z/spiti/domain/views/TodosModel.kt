package io.f7z.spiti.domain.views

import io.f7z.spiti.domain.workspace.DueLabel
import io.f7z.spiti.domain.workspace.WorkspaceEntrySummary
import io.f7z.spiti.domain.workspace.WorkspaceIndex
import java.time.LocalDate
import java.time.format.DateTimeFormatter
import java.time.temporal.ChronoUnit
import java.util.Locale

data class WorkspaceTodoItem(
    val id: String,
    val pagePath: String,
    val lineLocation: Int,
    val occurrenceIndex: Int,
    val indentLevel: Int,
    val rawLineText: String,
    val displayText: String,
    val isChecked: Boolean = false,
    val parentId: String? = null,
    val siblingGroup: String = "",
    val linkTarget: String? = null,
    val linkedNoteTitle: String? = null,
    val linkedNotePath: String? = null,
) {
    fun retainCompletion(previous: Set<String>, movedToLine: Int): Set<String> {
        val moved = idAt(pagePath, movedToLine)
        return if (isChecked) previous - id - moved else previous - id + moved
    }

    companion object {
        fun idAt(pagePath: String, lineLocation: Int): String = "$pagePath#$lineLocation"
    }
}

data class WorkspaceTodoPageGroup(
    val pagePath: String,
    val title: String,
    val icon: String?,
    val isContact: Boolean,
    val directoryLabel: String?,
    val topLevelFolder: String? = null,
    val updatedAtMs: Long,
    val dueDate: LocalDate? = null,
    val pageTags: List<String> = emptyList(),
    val assignedToMemberId: String? = null,
    val assignedToFallbackName: String? = null,
    val frontmatterProperties: Map<String, String> = emptyMap(),
    val items: List<WorkspaceTodoItem>,
    val completedItems: List<WorkspaceTodoItem> = emptyList(),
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
                    isToday = false,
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

data class WorkspaceTodoOutline(
    val sections: List<Section>,
    val openCount: Int,
    val completedCount: Int,
    val hiddenCompletedCount: Int,
    val hiddenCompletedRows: List<Row>,
) {
    data class Row(
        val item: WorkspaceTodoItem,
        val depth: Int,
        val parentTitle: String?,
        val parentId: String?,
        val linkedNote: WorkspaceEntrySummary?,
    ) {
        val id: String get() = item.id
    }

    data class Section(
        val page: WorkspaceTodoPageGroup,
        val rows: List<Row>,
        val recentlyCompletedRows: List<Row>,
        val openCount: Int,
        val completedCount: Int,
    ) {
        val id: String get() = page.pagePath
    }
}

fun WorkspaceIndex.checklistLinkedNote(target: String?, fromPath: String): WorkspaceEntrySummary? {
    if (target == null) return null
    val resolved = notePaths.existingLink(target, fromPath) ?: return null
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

/**
 * Builds the nested UI outline directly from Rust-evaluated `todoGroups`.
 * Preserves Rust's canonical page ordering without re-filtering or re-sorting.
 */
fun WorkspaceIndex.todoOutlineFromGroups(
    groups: List<WorkspaceTodoPageGroup>,
    sessionCompletedIds: Set<String> = emptySet(),
    includeHiddenCompleted: Boolean = false,
    nonMatchingItemIds: Set<String> = emptySet(),
    includeMatchedCompletedInSections: Boolean = false,
): WorkspaceTodoOutline {
    val items = groups.flatMap { it.allItems }
    val itemsById = items.associateBy { it.id }
    val linkedNotes = items.associate { item ->
        val note = item.linkedNotePath?.let(::entry) ?: checklistLinkedNote(item.linkTarget, item.pagePath)
        item.id to note
    }
    val rootsByFile = items.filter { it.parentId == null }.groupBy { it.pagePath }
    val parentById = items.associate { it.id to it.parentId }.toMutableMap()

    fun companionDepth(item: WorkspaceTodoItem): Int {
        val directory = notePaths.companionDirectory(item.pagePath)
        val target = linkedNotes[item.id]?.path?.lowercase(Locale.ROOT) ?: ""
        if (directory.isEmpty()) return 0
        return if (target.startsWith("${directory.lowercase(Locale.ROOT)}/")) directory.length else -1
    }

    val candidates = items
        .filter { linkedNotes[it.id] != null }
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

    val visible = mutableSetOf<String>()
    val visiblePagePaths = mutableSetOf<String>()
    val openByFile = mutableMapOf<String, Int>()
    val completedByFile = mutableMapOf<String, Int>()
    val rootPathByItemId = mutableMapOf<String, String>()

    for (item in items) {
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
        if (showInline) visiblePagePaths.add(root.pagePath)
        if (item.isChecked && !includeMatchedCompletedInSections) {
            completedByFile[root.pagePath] = (completedByFile[root.pagePath] ?: 0) + 1
        } else if (!isRetainedNonMatching) {
            openByFile[root.pagePath] = (openByFile[root.pagePath] ?: 0) + 1
        }
    }

    val recentlyCompletedByFile = mutableMapOf<String, MutableList<WorkspaceTodoOutline.Row>>()
    val hiddenCompletedByFile = mutableMapOf<String, MutableList<WorkspaceTodoOutline.Row>>()
    var hiddenCompletedCount = 0

    for (item in items) {
        if (!item.isChecked || item.id in visible) continue
        val sectionPath = rootPathByItemId[item.id] ?: item.pagePath
        val parentId = parentById[item.id]
        val parentTitle = parentId?.let { itemsById[it]?.displayText }
        val row = WorkspaceTodoOutline.Row(
            item = item,
            depth = 0,
            parentTitle = parentTitle,
            parentId = parentId,
            linkedNote = linkedNotes[item.id],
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
    val orderedPages = groups.filter { it.pagePath in activePagePaths }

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
                    linkedNote = linkedNotes[item.id],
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
            if (a.item.pagePath != b.item.pagePath) a.item.pagePath.compareTo(b.item.pagePath)
            else a.item.lineLocation.compareTo(b.item.lineLocation)
        }
        val hydratedPage = if (page.dueDate == null) {
            val due = entry(path)?.dueDate
            if (due != null) page.copy(dueDate = due) else page
        } else {
            page
        }
        WorkspaceTodoOutline.Section(
            page = hydratedPage,
            rows = rows,
            recentlyCompletedRows = recentRows,
            openCount = openByFile[path] ?: 0,
            completedCount = completedByFile[path] ?: 0,
        )
    }

    val hiddenRows = if (includeHiddenCompleted && hiddenCompletedByFile.isNotEmpty()) {
        groups.filter { it.pagePath in hiddenCompletedByFile }.flatMap { page ->
            (hiddenCompletedByFile[page.pagePath] ?: emptyList()).sortedWith { a, b ->
                if (a.item.pagePath != b.item.pagePath) a.item.pagePath.compareTo(b.item.pagePath)
                else a.item.lineLocation.compareTo(b.item.lineLocation)
            }
        }
    } else {
        emptyList()
    }

    return WorkspaceTodoOutline(
        sections = sections,
        openCount = items.count { !it.isChecked && it.id !in nonMatchingItemIds },
        completedCount = items.count { it.isChecked },
        hiddenCompletedCount = hiddenCompletedCount,
        hiddenCompletedRows = hiddenRows,
    )
}
