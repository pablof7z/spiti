package io.f7z.spiti.domain.views

import io.f7z.spiti.domain.markdown.NoteDocument
import io.f7z.spiti.domain.workspace.WorkspacePath
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import java.util.Locale

@Serializable
enum class ArchiveFilterMode {
    @SerialName("exclude") EXCLUDE,
    @SerialName("include") INCLUDE,
    @SerialName("only") ONLY;

    val label: String
        get() = when (this) {
            EXCLUDE -> "Exclude archived"
            INCLUDE -> "Include archived"
            ONLY -> "Archived only"
        }

    fun matches(isArchived: Boolean): Boolean = when (this) {
        EXCLUDE -> !isArchived
        INCLUDE -> true
        ONLY -> isArchived
    }
}

@Serializable
enum class KanbanColumnColor {
    @SerialName("blue") BLUE,
    @SerialName("indigo") INDIGO,
    @SerialName("purple") PURPLE,
    @SerialName("pink") PINK,
    @SerialName("red") RED,
    @SerialName("orange") ORANGE,
    @SerialName("yellow") YELLOW,
    @SerialName("green") GREEN,
    @SerialName("teal") TEAL,
    @SerialName("slate") SLATE
}

/**
 * Writable mutations derived from a Kanban column's [FilterGroup] when moving or creating a card.
 * Mirrors iOS `KanbanColumnWriteAction` (commit `c1d5241bab`).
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

@Serializable
enum class KanbanChildNotesMode {
    @SerialName("separate") SEPARATE,
    @SerialName("grouped") GROUPED,
    @SerialName("hidden") HIDDEN,
}

@Serializable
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

    /**
     * Walks [filter] (across both `all` and `any` groups) and extracts every writable mutation
     * (path directory moves, property values/removals, assignee changes, and tags) while skipping
     * read-only predicates like `created_at`, `updated_at`, `presence`, or negations.
     */
    fun extractWriteActions(): List<KanbanColumnWriteAction> {
        if (isFallback) return emptyList()
        val actions = mutableListOf<KanbanColumnWriteAction>()

        fun visit(group: FilterGroup) {
            for (node in group.children) {
                when (node) {
                    is FilterNode.Group -> visit(node.group)
                    is FilterNode.Rule -> appendAction(node.rule, actions)
                }
            }
        }

        visit(filter)
        return actions
    }

    private fun appendAction(rule: FilterRule, actions: MutableList<KanbanColumnWriteAction>) {
        when (val field = rule.field) {
            FilterField.Path -> {
                if (rule.op != FilterOperator.STARTS_WITH &&
                    rule.op != FilterOperator.EQUALS &&
                    rule.op != FilterOperator.IN_LIST
                ) return
                val raw = rule.value.listValue.firstOrNull()?.trim('/', ' ')?.takeIf(String::isNotEmpty) ?: return
                val dir = if (raw.endsWith(".md", ignoreCase = true)) {
                    WorkspacePath.parentDirectory("/$raw").trim('/', ' ')
                } else {
                    raw
                }
                if (dir.isNotEmpty()) {
                    actions += KanbanColumnWriteAction.MoveToDirectory(dir)
                }
            }

            FilterField.Assigned -> {
                if (rule.op == FilterOperator.IS_EMPTY) {
                    actions += KanbanColumnWriteAction.ClearAssignee
                    return
                }
                if (rule.op != FilterOperator.EQUALS && rule.op != FilterOperator.IN_LIST) return
                val token = rule.value.listValue.firstOrNull()?.trim()?.takeIf(String::isNotEmpty) ?: return
                if (token.equals(ViewAssigneeToken.UNASSIGNED, ignoreCase = true)) {
                    actions += KanbanColumnWriteAction.ClearAssignee
                } else {
                    actions += KanbanColumnWriteAction.SetAssignee(token)
                }
            }

            FilterField.Tags -> {
                if (rule.op != FilterOperator.EQUALS && rule.op != FilterOperator.IN_LIST) return
                val tags = rule.value.listValue
                    .map { it.trim().trimStart('#').trim() }
                    .filter { it.isNotEmpty() }
                if (tags.isNotEmpty()) {
                    actions += KanbanColumnWriteAction.AddTags(tags)
                }
            }

            FilterField.Status -> {
                if (rule.op == FilterOperator.IS_EMPTY) {
                    actions += KanbanColumnWriteAction.RemoveProperty("status")
                } else if (rule.op == FilterOperator.EQUALS || rule.op == FilterOperator.IN_LIST) {
                    val value = rule.value.listValue.firstOrNull()?.trim()?.takeIf(String::isNotEmpty) ?: return
                    actions += KanbanColumnWriteAction.SetProperty("status", value)
                }
            }

            is FilterField.Property -> {
                val key = field.key.trim()
                if (!KanbanBoard.writableKey(key)) return
                if (KanbanBoard.isAssignee(key)) {
                    if (rule.op == FilterOperator.IS_EMPTY) {
                        actions += KanbanColumnWriteAction.ClearAssignee
                    } else if (rule.op == FilterOperator.EQUALS || rule.op == FilterOperator.IN_LIST) {
                        val value = rule.value.listValue.firstOrNull()?.trim()?.takeIf(String::isNotEmpty) ?: return
                        actions += KanbanColumnWriteAction.SetAssignee(value)
                    }
                    return
                }
                if (rule.op == FilterOperator.IS_EMPTY) {
                    actions += KanbanColumnWriteAction.RemoveProperty(key)
                } else if (rule.op == FilterOperator.EQUALS || rule.op == FilterOperator.IN_LIST) {
                    if (rule.value is FilterValue.DateVal) return
                    val value = rule.value.listValue.firstOrNull()?.trim()?.takeIf(String::isNotEmpty) ?: return
                    if (value.equals(ViewAssigneeToken.CURRENT_USER, ignoreCase = true)) {
                        actions += KanbanColumnWriteAction.SetPropertyToCurrentUser(key)
                    } else {
                        actions += KanbanColumnWriteAction.SetProperty(key, value)
                    }
                }
            }

            else -> Unit
        }
    }
}

@Serializable
data class KanbanBoardConfig(
    val columns: List<KanbanColumn>,
    val childNotes: KanbanChildNotesMode = KanbanChildNotesMode.SEPARATE,
    val openTarget: String? = null,
) {
    fun withColumnFolded(id: String, folded: Boolean): KanbanBoardConfig =
        copy(columns = columns.map { if (it.id == id) it.copy(startsFolded = folded) else it })

    companion object {
        const val FALLBACK_ID = "__maybe__"

        fun fallback(folded: Boolean = false) =
            KanbanColumn(FALLBACK_ID, "Maybe?", KanbanColumnColor.INDIGO, folded, isFallback = true)

        val defaults = KanbanBoardConfig(listOf(
            statusColumn("not-now", "Not Now", KanbanColumnColor.SLATE),
            fallback(),
            statusColumn("done", "Done", KanbanColumnColor.GREEN),
        ))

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
