package io.f7z.spiti.domain.views

sealed interface InlineWorkspaceBlock {
    data class View(val rawJson: String) : InlineWorkspaceBlock
    data class Column(val spec: InlineKanbanColumn?) : InlineWorkspaceBlock

    companion object {
        fun parse(language: String?, source: String): InlineWorkspaceBlock? = when {
            language.equals(ViewDocument.FENCE_LANGUAGE, ignoreCase = true) -> View(source)
            language.equals(InlineKanbanColumn.LANGUAGE, ignoreCase = true) -> Column(InlineKanbanColumn.parse(source))
            else -> null
        }
    }
}

sealed interface InlineWorkspaceContent {
    data class View(
        val view: WorkspaceView,
        val evaluation: ViewEvaluationResult?,
        val fullViewPath: String?,
    ) : InlineWorkspaceContent

    data class Column(val view: WorkspaceView, val bucket: KanbanBucket) : InlineWorkspaceContent

    data class Unavailable(
        val issue: InlineWorkspaceIssue,
        val boardPath: String? = null,
    ) : InlineWorkspaceContent
}

sealed interface InlineWorkspaceIssue {
    data object InvalidView : InlineWorkspaceIssue
    data object InvalidColumn : InlineWorkspaceIssue
    data object MissingBoard : InlineWorkspaceIssue
    data class MissingBase(val path: String) : InlineWorkspaceIssue
    data class InvalidFilterPath(val operand: String) : InlineWorkspaceIssue
    data object ChainedBase : InlineWorkspaceIssue
    data object NotKanban : InlineWorkspaceIssue
    data object MissingColumn : InlineWorkspaceIssue
}

/** The Kanban column wire shared with Apple. Unknown keyed lines remain in the
 * source fence because reading a block never serializes it. */
data class InlineKanbanColumn(val path: String, val column: String) {
    fun match(buckets: List<KanbanBucket>): KanbanBucket? =
        buckets.firstOrNull { it.column.id == column }
            ?: buckets.firstOrNull { it.column.id.equals(column, ignoreCase = true) }
            ?: buckets.firstOrNull { it.column.title.trim().equals(column, ignoreCase = true) }

    fun format(): String = fencedBlock(LANGUAGE, "path: $path\ncolumn: $column")

    companion object {
        const val LANGUAGE = "kanban-column"

        fun parse(source: String): InlineKanbanColumn? {
            var path = ""
            var column = ""
            for (raw in source.lineSequence()) {
                val line = raw.trim()
                if (line.isEmpty() || line.startsWith("#")) continue
                val colon = line.indexOf(':')
                if (colon < 0) return null
                val rawValue = line.substring(colon + 1).trim()
                val quote = rawValue.firstOrNull()
                val value = if (
                    rawValue.length >= 2 && (quote == '"' || quote == '\'') && rawValue.last() == quote
                ) rawValue.substring(1, rawValue.lastIndex).trim() else rawValue
                when (line.substring(0, colon).trim().lowercase(java.util.Locale.ROOT)) {
                    "path" -> path = value
                    "column" -> column = value
                }
            }
            return if (path.isNotEmpty() && column.isNotEmpty()) InlineKanbanColumn(path, column) else null
        }
    }
}

internal fun fencedBlock(language: String, body: String): String {
    val marker = "`".repeat(maxOf(3, Regex("`+").findAll(body).maxOfOrNull { it.value.length + 1 } ?: 3))
    return "$marker$language\n$body\n$marker"
}
