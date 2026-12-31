package io.f7z.spiti.domain.views

import io.f7z.spiti.domain.workspace.NotePresenceSummary
import io.f7z.spiti.domain.workspace.ObservedProperty
import io.f7z.spiti.domain.workspace.WorkspaceEntrySummary
import java.time.ZoneId
import java.util.Locale

data class ViewLiveDependency(
    val referencedPropertyKeys: List<String> = emptyList(),
    val dependsOnPresenceInfo: Boolean = false,
    val pathScopePrefixes: List<String>? = null,
)

data class ViewEvalOptions(
    val extraSearchText: String = "",
    val restriction: FilterGroup? = null,
    val currentMemberIdOverride: String? = null,
    val currentMemberNamesOverride: List<String> = emptyList(),
    val presenceOverride: Map<String, NotePresenceSummary>? = null,
    val liveProperties: Map<String, Map<String, ObservedProperty>> = emptyMap(),
    val availableLivePropertyKeys: Set<String> = emptySet(),
    val unseenPaths: Set<String> = emptySet(),
    val hiddenPathPrefixes: List<String> = emptyList(),
    val includeHidden: Boolean = false,
    val includeViewNotes: Boolean = false,
    val excludingHostPath: String? = null,
    val candidatePath: String? = null,
    val stickyRetention: ViewStickyRetention.Input? = null,
    val usesSort: Boolean = true,
    val timeZone: String? = ZoneId.systemDefault().id,
    val nowMs: Long? = null,
)

data class ViewEvaluationResult(
    val entries: List<WorkspaceEntrySummary> = emptyList(),
    val todoGroups: List<WorkspaceTodoPageGroup> = emptyList(),
    val calendarItems: List<WorkspaceCalendarItem> = emptyList(),
    val kanbanBoard: KanbanBoardResult? = null,
    val matchingNotePaths: Set<String> = emptySet(),
    val matchingCount: Int = 0,
    val hasUnread: Boolean = false,
    val nonMatchingEntryPaths: Set<String> = emptySet(),
    val nonMatchingTodoIds: Set<String> = emptySet(),
    val nonMatchingTodoGroupPaths: Set<String> = emptySet(),
    val nonMatchingCalendarIds: Set<String> = emptySet(),
    val pageTodoSignatures: Map<String, List<ViewStickyRetention.PageTodoSignature>> = emptyMap(),
    val executionError: String? = null,
) {
    companion object {
        val EMPTY = ViewEvaluationResult()
    }
}

data class ResolvedViewEvaluation(
    val resolvedView: WorkspaceView,
    val baseViewPath: String?,
    val hasInlineOverrides: Boolean,
    val result: ViewEvaluationResult,
)

/**
 * Pure ephemeral UI session tracker for sticky retention.
 * All reconciliation, unioning, and canonical re-sorting are performed by Rust `ViewEngine`.
 */
class ViewStickyRetention {
    data class ResetKey(
        val viewId: String,
        val filter: FilterGroup,
        val viewAs: ViewPresentation,
        val searchQuery: String,
        val kanbanConfig: KanbanBoardConfig? = null,
    )

    data class RetainedTodo(
        val id: String,
        val pagePath: String,
        val displayText: String,
        val lineLocation: Int,
    )

    data class PageTodoSignature(
        val id: String,
        val displayText: String,
    )

    data class RetainedCalendarItem(
        val id: String,
        val pagePath: String,
    )

    data class Input(
        val retainedEntryPaths: List<String> = emptyList(),
        val retainedTodos: List<RetainedTodo> = emptyList(),
        val lastPageTodoSignatures: Map<String, List<PageTodoSignature>> = emptyMap(),
        val retainedCalendarItems: List<RetainedCalendarItem> = emptyList(),
    )

    private var resetKey: ResetKey? = null
    private var seenEntryPaths: LinkedHashSet<String> = linkedSetOf()
    private var seenTodos: List<RetainedTodo> = emptyList()
    private var seenCalendarItems: List<RetainedCalendarItem> = emptyList()
    private var lastPageTodoSignatures: Map<String, List<PageTodoSignature>> = emptyMap()

    fun inputFor(key: ResetKey): Input? {
        if (resetKey != key) return null
        if (seenEntryPaths.isEmpty() && seenTodos.isEmpty() && seenCalendarItems.isEmpty()) return null
        return Input(
            retainedEntryPaths = seenEntryPaths.toList(),
            retainedTodos = seenTodos,
            lastPageTodoSignatures = lastPageTodoSignatures,
            retainedCalendarItems = seenCalendarItems,
        )
    }

    fun record(evaluation: ViewEvaluationResult, key: ResetKey) {
        val nextEntries = evaluation.entries.mapTo(linkedSetOf()) { it.path.lowercase(Locale.ROOT) }
        val nextTodos = evaluation.todoGroups.flatMap { it.allItems }.map { item ->
            RetainedTodo(
                id = item.id,
                pagePath = item.pagePath.lowercase(Locale.ROOT),
                displayText = item.displayText,
                lineLocation = item.lineLocation,
            )
        }
        val nextCalendar = evaluation.calendarItems.map { item ->
            RetainedCalendarItem(
                id = item.id,
                pagePath = item.pagePath.lowercase(Locale.ROOT),
            )
        }
        resetKey = key
        seenEntryPaths = nextEntries
        seenTodos = nextTodos
        seenCalendarItems = nextCalendar
        lastPageTodoSignatures = evaluation.pageTodoSignatures
    }

    fun clear() {
        resetKey = null
        seenEntryPaths = linkedSetOf()
        seenTodos = emptyList()
        seenCalendarItems = emptyList()
        lastPageTodoSignatures = emptyMap()
    }

    companion object {
        const val NON_MATCHING_OPACITY = 0.45f
    }
}

/**
 * Pure-Kotlin port implemented in `:core-peer` by `ViewEngineBridge` via UniFFI
 * (`crates/notes-peer/src/view_engine/`).
 */
interface ViewEngineCodec {
    fun sortItems(items: List<SortableItem>, spec: SortSpec): List<Int>
    fun parseViewDocument(path: String, markdown: String, strict: Boolean): WorkspaceView?
    fun serializeViewDocument(view: WorkspaceView, existingMarkdown: String? = null): String
    fun parseInlineViewBlock(json: String, strict: Boolean): WorkspaceView?
    fun serializeInlineViewBlock(view: WorkspaceView): String
    fun extractViewLiveDependencies(view: WorkspaceView): ViewLiveDependency
    fun validateKanbanColumns(columns: List<KanbanColumn>, viewFilter: FilterGroup): Map<String, String>
    fun extractKanbanWriteActions(column: KanbanColumn): List<KanbanColumnWriteAction>
    fun parseSortSpec(raw: String, strict: Boolean): SortSpec?
}

object ViewEngineRuntime {
    @Volatile
    var codec: ViewEngineCodec = UninitializedViewEngineCodec

    fun sortItems(items: List<SortableItem>, spec: SortSpec): List<Int> =
        codec.sortItems(items, spec)

    fun parseViewDocument(path: String, markdown: String, strict: Boolean): WorkspaceView? =
        codec.parseViewDocument(path, markdown, strict)

    fun serializeViewDocument(view: WorkspaceView, existingMarkdown: String? = null): String =
        codec.serializeViewDocument(view, existingMarkdown)

    fun parseInlineViewBlock(json: String, strict: Boolean): WorkspaceView? =
        codec.parseInlineViewBlock(json, strict)

    fun serializeInlineViewBlock(view: WorkspaceView): String =
        codec.serializeInlineViewBlock(view)

    fun extractViewLiveDependencies(view: WorkspaceView): ViewLiveDependency =
        codec.extractViewLiveDependencies(view)

    fun validateKanbanColumns(columns: List<KanbanColumn>, viewFilter: FilterGroup): Map<String, String> =
        codec.validateKanbanColumns(columns, viewFilter)

    fun extractKanbanWriteActions(column: KanbanColumn): List<KanbanColumnWriteAction> =
        codec.extractKanbanWriteActions(column)

    fun parseSortSpec(raw: String, strict: Boolean): SortSpec? =
        codec.parseSortSpec(raw, strict)
}

private object UninitializedViewEngineCodec : ViewEngineCodec {
    private fun uninitialized(): Nothing = error(
        "ViewEngineRuntime.codec must be wired to ViewEngineBridge before use."
    )

    override fun sortItems(items: List<SortableItem>, spec: SortSpec): List<Int> = uninitialized()
    override fun parseViewDocument(path: String, markdown: String, strict: Boolean): WorkspaceView? = uninitialized()
    override fun serializeViewDocument(view: WorkspaceView, existingMarkdown: String?): String = uninitialized()
    override fun parseInlineViewBlock(json: String, strict: Boolean): WorkspaceView? = uninitialized()
    override fun serializeInlineViewBlock(view: WorkspaceView): String = uninitialized()
    override fun extractViewLiveDependencies(view: WorkspaceView): ViewLiveDependency = uninitialized()
    override fun validateKanbanColumns(columns: List<KanbanColumn>, viewFilter: FilterGroup): Map<String, String> = uninitialized()
    override fun extractKanbanWriteActions(column: KanbanColumn): List<KanbanColumnWriteAction> = uninitialized()
    override fun parseSortSpec(raw: String, strict: Boolean): SortSpec? = uninitialized()
}
