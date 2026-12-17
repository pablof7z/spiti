package io.f7z.spiti.domain.views

import io.f7z.spiti.domain.markdown.NoteDocument
import io.f7z.spiti.domain.workspace.WorkspacePath
import kotlinx.serialization.SerializationException
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.booleanOrNull
import kotlinx.serialization.json.decodeFromJsonElement
import kotlinx.serialization.json.encodeToJsonElement
import kotlinx.serialization.json.intOrNull

sealed interface SavedViewResolution {
    val resolvedView: SavedView? get() = (this as? Resolved)?.view

    data class Resolved(val view: SavedView, val basePath: String? = null) : SavedViewResolution
    data class UnresolvedBase(val missingPath: String) : SavedViewResolution
    data class ChainedExtensionNotAllowed(val basePath: String) : SavedViewResolution
}

object SavedViewDocument {
    val starterViews: List<SavedView> = listOf(
        SavedView(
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
                            value = FilterValue.Str("todo")
                        )
                    ),
                    FilterNode.Rule(
                        FilterRule(
                            id = "default-todos-status",
                            field = FilterField.Status,
                            op = FilterOperator.NOT_EQUALS,
                            value = FilterValue.Str("done")
                        )
                    )
                )
            ),
            sort = SavedViewSort.DEFAULT_RECENT,
            viewAs = SavedViewPresentation.TODOS,
            notesLayout = NotesViewLayout.LIST,
            todoLayout = TodoViewLayout.NESTED,
            calendarLayout = CalendarViewLayout.MONTH,
            showMatchingCount = true,
            showUnreadIndicator = false,
            order = 0,
        ),
        SavedView(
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
                            value = FilterValue.Str("calendar")
                        )
                    )
                )
            ),
            sort = SavedViewSort.DEFAULT_DUE_ASCENDING,
            viewAs = SavedViewPresentation.CALENDAR,
            notesLayout = NotesViewLayout.LIST,
            todoLayout = TodoViewLayout.NESTED,
            calendarLayout = CalendarViewLayout.MONTH,
            showMatchingCount = false,
            showUnreadIndicator = false,
            order = 1,
        ),
        SavedView(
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
                            value = FilterValue.Str("contact")
                        )
                    )
                )
            ),
            sort = SavedViewSort.DEFAULT_TITLE,
            viewAs = SavedViewPresentation.CONTACTS,
            notesLayout = NotesViewLayout.LIST,
            todoLayout = TodoViewLayout.NESTED,
            calendarLayout = CalendarViewLayout.MONTH,
            showMatchingCount = false,
            showUnreadIndicator = true,
            order = 2,
        ),
    )

    private val wireJson = Json(SettingsNode.settingsJson) {
        prettyPrint = true
    }
    private val wireKeys = setOf(
        "extends", "where", "archived", "sort", "viewAs", "notesLayout", "todoLayout", "calendarLayout",
        "kanbanConfig", "showMatchingCount", "showUnreadIndicator",
    )

    fun extractViewBlockJSON(body: String): String? {
        val lines = body.lineSequence().iterator()
        for (line in lines) {
            if (line.trim() !in setOf("```spiti-view", "``` spiti-view")) continue
            val collected = mutableListOf<String>()
            for (inner in lines) {
                if (inner.trim() == "```") return collected.joinToString("\n")
                collected.add(inner)
            }
        }
        return null
    }

    fun parse(path: String, markdown: String): SavedView? {
        val doc = NoteDocument(markdown)
        if (!doc.isView) return null
        val title = doc.title?.takeUnless { it.isBlank() } ?: WorkspacePath.displayName(path)
        val icon = doc.propertyValue("icon")
        val defaults = SavedView(id = path, title = title, icon = icon, isPinned = false, filter = FilterGroup(id = "where"))
        val json = extractViewBlockJSON(doc.body) ?: return defaults
        return runCatching {
            val wire = wireJson.parseToJsonElement(json) as? JsonObject ?: throw SerializationException("Expected view object")
            defaults.copy(
                extendsPath = wire.string("extends")?.trim()?.ifEmpty { null },
                filter = SavedViewQueryWire.decodeFilter(wire["where"]),
                archived = wire.decode<ArchiveFilterMode>("archived") ?: defaults.archived,
                sort = wire["sort"]?.takeUnless { it == JsonNull }?.let(SavedViewQueryWire::decodeSort) ?: defaults.sort,
                viewAs = wire.decode<SavedViewPresentation>("viewAs") ?: defaults.viewAs,
                notesLayout = wire.decode<NotesViewLayout>("notesLayout") ?: defaults.notesLayout,
                todoLayout = wire.decode<TodoViewLayout>("todoLayout") ?: defaults.todoLayout,
                calendarLayout = wire.decode<CalendarViewLayout>("calendarLayout") ?: defaults.calendarLayout,
                kanbanConfig = wire.decodeKanban(),
                showMatchingCount = wire.decode<Boolean>("showMatchingCount") ?: defaults.showMatchingCount,
                showUnreadIndicator = wire.decode<Boolean>("showUnreadIndicator") ?: defaults.showUnreadIndicator,
            )
        }.getOrDefault(defaults)
    }

    fun serialize(view: SavedView, existingMarkdown: String? = null): String {
        var doc = NoteDocument(existingMarkdown.orEmpty())
        val priorFields = extractViewBlockJSON(doc.body)?.let { json ->
            runCatching { wireJson.parseToJsonElement(json) as? JsonObject }.getOrNull()
        }.orEmpty()
        if (!doc.isView) doc = NoteDocument(doc.settingType("view"))
        val icon = view.icon?.trim()?.ifEmpty { null }
        if (icon != doc.propertyValue("icon")) doc = NoteDocument(doc.settingRawIconProperty(icon))
        val fields = priorFields.filterKeys { it !in wireKeys }.toMutableMap()
        view.extendsPath?.takeUnless { it.isBlank() }?.let { fields["extends"] = JsonPrimitive(it) }
        fields["where"] = SavedViewQueryWire.encodeFilter(view.filter)
        if (view.archived != ArchiveFilterMode.EXCLUDE) fields["archived"] = wireJson.encodeToJsonElement(view.archived)
        fields["sort"] = SavedViewQueryWire.encodeSort(view.sort)
        fields["viewAs"] = wireJson.encodeToJsonElement(view.viewAs)
        fields["notesLayout"] = wireJson.encodeToJsonElement(view.notesLayout)
        fields["todoLayout"] = wireJson.encodeToJsonElement(view.todoLayout)
        fields["calendarLayout"] = wireJson.encodeToJsonElement(view.calendarLayout)
        view.kanbanConfig?.let { fields["kanbanConfig"] = encodeKanban(it) }
        fields["showMatchingCount"] = JsonPrimitive(view.showMatchingCount)
        fields["showUnreadIndicator"] = JsonPrimitive(view.showUnreadIndicator)
        val canonical = SettingsNode.canonicalizeObject(JsonObject(fields))
        val title = view.title.trim().ifEmpty { WorkspacePath.displayName(view.id) }
        return doc.replacingBody("# $title\n\n```spiti-view\n${wireJson.encodeToString(canonical)}\n```\n")
    }

    fun normalizedViewPath(raw: String): String {
        val trimmed = raw.trim(' ', '/', '\t', '\r', '\n')
        if (trimmed.isEmpty() || trimmed.endsWith(".md", ignoreCase = true)) return trimmed
        return "$trimmed.md"
    }

    fun conjoin(base: FilterGroup, overlay: FilterGroup): FilterGroup {
        if (base.isEmpty) return overlay
        if (overlay.isEmpty) return base
        fun terms(group: FilterGroup, prefix: String): List<FilterNode> {
            fun rekey(node: FilterNode, path: String): FilterNode = when (node) {
                is FilterNode.Rule -> FilterNode.Rule(node.rule.copy(id = path))
                is FilterNode.Group -> FilterNode.Group(node.group.copy(
                    id = path,
                    children = node.group.children.mapIndexed { index, child -> rekey(child, "$path/$index") },
                ))
            }
            val groupNode = rekey(FilterNode.Group(group), prefix) as FilterNode.Group
            return if (group.match == FilterMatchMode.ALL) groupNode.group.children else listOf(groupNode)
        }
        return FilterGroup(id = "resolved-where", children = terms(base, "base") + terms(overlay, "overlay"))
    }

    fun resolve(view: SavedView, lookupView: (String) -> SavedView?): SavedViewResolution {
        val basePath = view.extendsPath?.takeUnless { it.isBlank() }?.let(::normalizedViewPath)
            ?: return SavedViewResolution.Resolved(view)
        val base = lookupView(basePath) ?: return SavedViewResolution.UnresolvedBase(basePath)
        if (!base.extendsPath.isNullOrBlank()) return SavedViewResolution.ChainedExtensionNotAllowed(basePath)
        return SavedViewResolution.Resolved(view.copy(
            filter = conjoin(base.filter, view.filter),
            archived = if (view.archived == ArchiveFilterMode.EXCLUDE) base.archived else view.archived,
            kanbanConfig = view.kanbanConfig ?: base.kanbanConfig,
        ), basePath)
    }

    private fun JsonObject.decodeKanban(): KanbanBoardConfig? {
        val data = this["kanbanConfig"]?.takeUnless { it == JsonNull } as? JsonObject ?: return null
        val rawColumns = data["columns"] as? JsonArray ?: throw SerializationException("Expected Kanban columns")
        val columns = rawColumns.map { rawColumn ->
            val raw = rawColumn as? JsonObject ?: throw SerializationException("Expected a Kanban column")
            val fallback = raw.flexibleBoolean("isFallback")
            val fields = raw + mapOf(
                "startsFolded" to JsonPrimitive(raw.flexibleBoolean("startsFolded")),
                "isFallback" to JsonPrimitive(fallback),
                "rules" to if (fallback) JsonArray(emptyList()) else (raw["rules"] ?: JsonArray(emptyList())),
            )
            val column = wireJson.decodeFromJsonElement<KanbanColumn>(JsonObject(fields))
            column.copy(childPropertyKey = column.childPropertyKey?.trim()?.takeIf(String::isNotEmpty))
        }.toMutableList()
        if (data.flexibleBoolean("showMaybeColumn") && columns.none { it.isFallback }) {
            val first = columns.firstOrNull()
            val position = if (first?.id == "not-now" || first?.title?.trim().equals("Not Now", ignoreCase = true)) 1 else 0
            columns.add(position, KanbanBoardConfig.fallback(data.flexibleBoolean("maybeStartsFolded")))
        }
        val childNotes = data["childNotes"]?.takeUnless { it == JsonNull }?.let {
            runCatching { wireJson.decodeFromJsonElement<KanbanChildNotesMode>(it) }.getOrNull()
        } ?: KanbanChildNotesMode.SEPARATE
        return KanbanBoardConfig(columns, childNotes)
    }

    private fun encodeKanban(config: KanbanBoardConfig): JsonObject {
        val columns = config.columns.map { column ->
            val normalized = column.copy(
                rules = if (column.isFallback) emptyList() else column.rules,
                childPropertyKey = column.childPropertyKey?.trim()?.takeIf(String::isNotEmpty),
            )
            val fields = wireJson.encodeToJsonElement(normalized) as JsonObject
            if (column.isFallback) fields else JsonObject(fields - "isFallback")
        }
        return JsonObject(buildMap {
            put("columns", JsonArray(columns))
            if (config.childNotes != KanbanChildNotesMode.SEPARATE) {
                put("childNotes", wireJson.encodeToJsonElement(config.childNotes))
            }
        })
    }

    private fun JsonObject.flexibleBoolean(key: String): Boolean {
        val value = (this[key] as? JsonPrimitive)?.takeUnless { it.isString }
        return value?.booleanOrNull ?: (value?.intOrNull?.let { it != 0 } ?: false)
    }

    private inline fun <reified T> JsonObject.decode(key: String): T? =
        this[key]?.takeUnless { it == JsonNull }?.let { wireJson.decodeFromJsonElement<T>(it) }

    private fun JsonObject.string(key: String): String? =
        (this[key] as? JsonPrimitive)?.takeIf { it.isString }?.content
}
