package io.f7z.spiti.domain.views

enum class KanbanColumnColor {
    BLUE,
    INDIGO,
    PURPLE,
    PINK,
    RED,
    ORANGE,
    YELLOW,
    GREEN,
    TEAL,
    SLATE,
}

/**
 * Writable mutations derived from a Kanban column's [FilterGroup] when moving or creating a card.
 * Extraction is performed in Rust via `ViewEngineRuntime.extractKanbanWriteActions`.
 */
sealed interface KanbanColumnWriteAction {
    data class SetProperty(val key: String, val value: String) : KanbanColumnWriteAction
    data class RemoveProperty(val key: String) : KanbanColumnWriteAction
    data class SetPropertyToCurrentUser(val key: String) : KanbanColumnWriteAction
    data class SetAssignee(val token: String) : KanbanColumnWriteAction
    data object ClearAssignee : KanbanColumnWriteAction
    data class AddTags(val tags: List<String>) : KanbanColumnWriteAction
    data class MoveToDirectory(val directory: String) : KanbanColumnWriteAction
}

enum class KanbanChildNotesMode {
    SEPARATE,
    GROUPED,
    HIDDEN,
}

data class KanbanColumn(
    val id: String,
    val title: String,
    val color: KanbanColumnColor,
    val startsFolded: Boolean = false,
    val isFallback: Boolean = false,
    val filter: FilterGroup = FilterGroup(),
    val childPropertyKey: String? = null,
) {
    val hasMatchingCriteria: Boolean
        get() = !isFallback && filter.children.isNotEmpty()

    val acceptsCardDrop: Boolean
        get() = !isFallback && extractWriteActions().isNotEmpty()

    fun extractWriteActions(): List<KanbanColumnWriteAction> =
        if (isFallback) emptyList() else ViewEngineRuntime.extractKanbanWriteActions(this)
}

data class KanbanBoardConfig(
    val columns: List<KanbanColumn>,
    val childNotes: KanbanChildNotesMode = KanbanChildNotesMode.SEPARATE,
    val openTarget: DispositionKind = KanbanOpenTargets.defaultDisposition,
) {
    fun withColumnFolded(id: String, folded: Boolean): KanbanBoardConfig =
        copy(columns = columns.map { if (it.id == id) it.copy(startsFolded = folded) else it })

    companion object {
        const val FALLBACK_ID = "__maybe__"

        fun fallback(folded: Boolean = false) =
            KanbanColumn(FALLBACK_ID, "Maybe?", KanbanColumnColor.INDIGO, folded, isFallback = true)

        val defaults = KanbanBoardConfig(
            listOf(
                statusColumn("not-now", "Not Now", KanbanColumnColor.SLATE),
                fallback(),
                statusColumn("done", "Done", KanbanColumnColor.GREEN),
            )
        )

        private fun statusColumn(id: String, title: String, color: KanbanColumnColor) =
            KanbanColumn(
                id = id,
                title = title,
                color = color,
                startsFolded = true,
                filter = FilterGroup(
                    children = listOf(
                        FilterNode.Rule(
                            FilterRule(
                                id = "$id-status",
                                field = FilterField.Property("status"),
                                op = FilterOperator.EQUALS,
                                value = FilterValue.Str(id),
                            )
                        )
                    )
                ),
            )
    }
}
