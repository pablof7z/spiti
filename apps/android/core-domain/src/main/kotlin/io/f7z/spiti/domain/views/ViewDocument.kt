package io.f7z.spiti.domain.views

import io.f7z.spiti.domain.markdown.MarkdownFence
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive

sealed interface ViewResolution {
    val resolvedView: WorkspaceView? get() = (this as? Resolved)?.view

    data class Resolved(val view: WorkspaceView, val basePath: String? = null) : ViewResolution
    data class UnresolvedBase(val missingPath: String) : ViewResolution
    data class ChainedExtensionNotAllowed(val basePath: String) : ViewResolution
    data class InvalidFilterPath(val operand: String) : ViewResolution
    data class InvalidDefinition(val message: String) : ViewResolution
}

/**
 * Thin View document facade delegating parsing and serialization to canonical Rust `ViewEngine`.
 */
object ViewDocument {
    const val FENCE_LANGUAGE = "spiti-view"

    private val prettyJson = Json { prettyPrint = true }

    enum class Option(val wireKey: String) {
        FILTER("where"),
        SORT("sort"),
        LIMIT("limit"),
        PRESENTATION("viewAs"),
        NOTES_LAYOUT("notesLayout"),
        TODO_LAYOUT("todoLayout"),
        CALENDAR_LAYOUT("calendarLayout"),
        KANBAN_CONFIG("kanbanConfig"),
        SHOW_COUNT("showMatchingCount"),
        SHOW_UNREAD("showUnreadIndicator"),
    }

    val starterViews: List<WorkspaceView> = listOf(
        WorkspaceView(
            id = "views/todos.md",
            title = "Todos",
            icon = "checklist",
            isPinned = false,
            filter = FilterGroup(
                id = "default-todos-root",
                match = FilterMatchMode.ALL,
                children = listOf(
                    FilterNode.Rule(
                        FilterRule(
                            id = "default-todos-type",
                            field = FilterField.Type,
                            op = FilterOperator.EQUALS,
                            value = FilterValue.Str("todo"),
                        )
                    ),
                    FilterNode.Rule(
                        FilterRule(
                            id = "default-todos-status",
                            field = FilterField.Status,
                            op = FilterOperator.NOT_EQUALS,
                            value = FilterValue.Str("done"),
                        )
                    ),
                ),
            ),
            sort = SortSpec.DEFAULT_RECENT,
            viewAs = ViewPresentation.TODOS,
            notesLayout = NotesViewLayout.LIST,
            todoLayout = TodoViewLayout.NESTED,
            calendarLayout = CalendarViewLayout.MONTH,
            showMatchingCount = true,
            showUnreadIndicator = false,
            order = 0,
        ),
        WorkspaceView(
            id = "views/calendar.md",
            title = "Calendar",
            icon = "calendar",
            isPinned = false,
            filter = FilterGroup(
                id = "default-calendar-root",
                match = FilterMatchMode.ALL,
                children = listOf(
                    FilterNode.Rule(
                        FilterRule(
                            id = "default-calendar-type",
                            field = FilterField.Type,
                            op = FilterOperator.EQUALS,
                            value = FilterValue.Str("calendar"),
                        )
                    ),
                ),
            ),
            sort = SortSpec.DEFAULT_RECENT,
            viewAs = ViewPresentation.CALENDAR,
            notesLayout = NotesViewLayout.LIST,
            todoLayout = TodoViewLayout.NESTED,
            calendarLayout = CalendarViewLayout.MONTH,
            showMatchingCount = false,
            showUnreadIndicator = false,
            order = 1,
        ),
        WorkspaceView(
            id = "views/contacts.md",
            title = "Contacts",
            icon = "person.crop.circle",
            isPinned = false,
            filter = FilterGroup(
                id = "default-contacts-root",
                match = FilterMatchMode.ALL,
                children = listOf(
                    FilterNode.Rule(
                        FilterRule(
                            id = "default-contacts-type",
                            field = FilterField.Type,
                            op = FilterOperator.EQUALS,
                            value = FilterValue.Str("contact"),
                        )
                    ),
                ),
            ),
            sort = SortSpec.DEFAULT_TITLE,
            viewAs = ViewPresentation.CONTACTS,
            notesLayout = NotesViewLayout.LIST,
            todoLayout = TodoViewLayout.NESTED,
            calendarLayout = CalendarViewLayout.MONTH,
            showMatchingCount = false,
            showUnreadIndicator = true,
            order = 2,
        ),
    )

    fun extractViewBlockJSON(body: String): String? =
        MarkdownFence.find(body, FENCE_LANGUAGE)?.body?.substring(body)

    fun parse(path: String, markdown: String): WorkspaceView? =
        ViewEngineRuntime.parseViewDocument(path, markdown, strict = false)

    fun parseForExecution(path: String, markdown: String): WorkspaceView? =
        ViewEngineRuntime.parseViewDocument(path, markdown, strict = true)

    fun serialize(view: WorkspaceView, existingMarkdown: String? = null): String =
        ViewEngineRuntime.serializeViewDocument(view, existingMarkdown)

    fun formatInline(extending: String? = null): String {
        val fields = if (extending == null) {
            mapOf("viewAs" to JsonPrimitive("todos"), "todoLayout" to JsonPrimitive("nested"))
        } else {
            mapOf("extends" to JsonPrimitive(extending))
        }
        return fencedBlock(FENCE_LANGUAGE, prettyJson.encodeToString(JsonObject(fields)))
    }
}
