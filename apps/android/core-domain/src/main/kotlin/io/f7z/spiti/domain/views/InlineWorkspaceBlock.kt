package io.f7z.spiti.domain.views

sealed interface InlineWorkspaceBlock {
    data class View(val payload: ViewDocument.BlockPayload?) : InlineWorkspaceBlock
    data class Column(val spec: InlineKanbanColumn?) : InlineWorkspaceBlock

    companion object {
        fun parse(language: String?, source: String): InlineWorkspaceBlock? = when {
            language.equals(ViewDocument.FENCE_LANGUAGE, ignoreCase = true) -> View(ViewDocument.parseBlockForExecution(source))
            language.equals(InlineKanbanColumn.LANGUAGE, ignoreCase = true) -> Column(InlineKanbanColumn.parse(source))
            else -> null
        }
    }

    fun resolve(
        hostPath: String,
        context: ViewEvaluator.Context,
        directory: String?,
        bindPath: (operand: String, directory: String?) -> String?,
        directoryForDefinition: (String) -> String? = context.index.notePaths::containingDirectory,
        lookupView: (String) -> WorkspaceView?,
    ): InlineWorkspaceContent {
        val catalog = context.index.notePaths
        var boardPath: String? = null
        val resolution = when (this) {
            is View -> {
                val definition = payload ?: return InlineWorkspaceContent.Unavailable(InlineWorkspaceIssue.InvalidView)
                ViewDocument.resolveInline(definition, hostPath, catalog, directory, bindPath, directoryForDefinition, lookupView)
            }
            is Column -> {
                val column = spec ?: return InlineWorkspaceContent.Unavailable(InlineWorkspaceIssue.InvalidColumn)
                val board = ViewDocument.resolvePath(column.path, hostPath, catalog, lookupView)
                    ?: return InlineWorkspaceContent.Unavailable(InlineWorkspaceIssue.MissingBoard)
                boardPath = board.id
                ViewDocument.resolveForExecution(board, catalog, directoryForDefinition, bindPath, lookupView)
            }
        }
        val view = when (resolution) {
            is ViewResolution.Resolved -> resolution.view
            is ViewResolution.UnresolvedBase -> return InlineWorkspaceContent.Unavailable(
                InlineWorkspaceIssue.MissingBase(resolution.missingPath),
                boardPath,
            )
            is ViewResolution.ChainedExtensionNotAllowed -> return InlineWorkspaceContent.Unavailable(
                InlineWorkspaceIssue.ChainedBase,
                boardPath,
            )
            is ViewResolution.InvalidFilterPath -> return InlineWorkspaceContent.Unavailable(
                InlineWorkspaceIssue.InvalidFilterPath(resolution.operand),
                boardPath,
            )
            is ViewResolution.InvalidDefinition -> return InlineWorkspaceContent.Unavailable(
                InlineWorkspaceIssue.InvalidView,
                boardPath,
            )
        }
        return when (this) {
            is View -> {
                val base = (resolution as ViewResolution.Resolved).basePath?.let(lookupView)
                val fullPath = base?.id?.takeIf {
                    payload?.filter?.isEmpty != false &&
                        view.archived == base.archived && (payload?.sort == null || view.sort == base.sort) &&
                        view.viewAs == base.viewAs && view.todoLayout == base.todoLayout &&
                        view.notesLayout == base.notesLayout && view.calendarLayout == base.calendarLayout &&
                        view.kanbanConfig == base.kanbanConfig
                }
                val evaluation = if (view.viewAs == ViewPresentation.TODOS) ViewEvaluator.evaluate(view, context = context) else null
                InlineWorkspaceContent.View(view, evaluation, fullPath)
            }
            is Column -> {
                if (view.viewAs != ViewPresentation.KANBAN) {
                    return InlineWorkspaceContent.Unavailable(InlineWorkspaceIssue.NotKanban, boardPath)
                }
                val buckets = ViewEvaluator.evaluate(view, context = context).kanbanBoard?.buckets.orEmpty()
                val bucket = checkNotNull(spec).match(buckets)
                    ?: return InlineWorkspaceContent.Unavailable(InlineWorkspaceIssue.MissingColumn, boardPath)
                InlineWorkspaceContent.Column(view, bucket)
            }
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
