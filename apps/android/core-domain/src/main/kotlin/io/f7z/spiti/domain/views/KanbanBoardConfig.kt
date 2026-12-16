package io.f7z.spiti.domain.views

import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable

@Serializable
enum class ArchiveFilterMode {
    @SerialName("exclude") EXCLUDE,
    @SerialName("include") INCLUDE,
    @SerialName("only") ONLY;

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

@Serializable
enum class KanbanRuleKind {
    @SerialName("value") VALUE,
    @SerialName("empty") EMPTY,
    @SerialName("currentUser") CURRENT_USER
}

@Serializable
data class KanbanRuleTarget(val kind: KanbanRuleKind, val value: String? = null)

@Serializable
data class KanbanPropertyRule(val id: String, val key: String, val target: KanbanRuleTarget)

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
    val rules: List<KanbanPropertyRule> = emptyList(),
    val childPropertyKey: String? = null,
)

@Serializable
data class KanbanBoardConfig(
    val columns: List<KanbanColumn>,
    val childNotes: KanbanChildNotesMode = KanbanChildNotesMode.SEPARATE,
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
            KanbanColumn(id, title, color, startsFolded = true, rules = listOf(
                KanbanPropertyRule("$id-status", "status", KanbanRuleTarget(KanbanRuleKind.VALUE, id))
            ))
    }
}
