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
import org.yaml.snakeyaml.LoaderOptions
import org.yaml.snakeyaml.Yaml
import org.yaml.snakeyaml.constructor.SafeConstructor
import java.util.Locale

data class SavedViewOverlay(
    val id: String,
    val name: String,
    val icon: String? = null,
    val extendsPath: String? = null,
    val filter: FilterGroup = FilterGroup(id = "where"),
    val archived: ArchiveFilterMode? = null,
    val sort: SavedViewSort? = null,
    val viewAs: SavedViewPresentation? = null,
    val notesLayout: NotesViewLayout? = null,
    val todoLayout: TodoViewLayout? = null,
    val calendarLayout: CalendarViewLayout? = null,
    val kanbanConfig: KanbanBoardConfig? = null,
    val showMatchingCount: Boolean? = null,
    val showUnreadIndicator: Boolean? = null,
    val extraFields: Map<String, JsonElement> = emptyMap(),
)

sealed interface AttachedViewSpec {
    val id: String
    val displayName: String

    data class ViewNote(val path: String) : AttachedViewSpec {
        override val id: String get() = "note:${path.lowercase(Locale.ROOT)}"
        override val displayName: String get() = WorkspacePath.displayName(path)
    }

    data class Overlay(val overlay: SavedViewOverlay) : AttachedViewSpec {
        override val id: String get() = "overlay:${overlay.id}"
        override val displayName: String get() = overlay.name.trim().ifEmpty {
            overlay.extendsPath?.let(WorkspacePath::displayName) ?: "View"
        }
    }
}

sealed interface SavedViewResolution {
    val resolvedView: SavedView? get() = (this as? Resolved)?.view

    data class Resolved(val view: SavedView, val basePath: String? = null) : SavedViewResolution
    data class UnresolvedBase(val missingPath: String) : SavedViewResolution
    data class ChainedExtensionNotAllowed(val basePath: String) : SavedViewResolution
}

object SavedViewDocument {
    const val DEFAULT_TODOS_PATH = "views/todos.md"
    const val DEFAULT_CALENDAR_PATH = "views/calendar.md"
    const val DEFAULT_CONTACTS_PATH = "views/contacts.md"
    val defaultViewPaths = listOf(DEFAULT_TODOS_PATH, DEFAULT_CALENDAR_PATH, DEFAULT_CONTACTS_PATH)

    val defaultViews: List<SavedView>
        get() = defaultViewPaths.zip(SavedView.defaultHouseholdViews) { path, view ->
            view.copy(id = path, isPinned = false)
        }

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

    fun resolve(attached: AttachedViewSpec, hostPath: String, lookupView: (String) -> SavedView?): SavedViewResolution {
        if (attached is AttachedViewSpec.ViewNote) {
            val target = normalizedViewPath(attached.path)
            val view = lookupView(target) ?: return SavedViewResolution.UnresolvedBase(target)
            return resolve(view, lookupView)
        }
        val overlay = (attached as AttachedViewSpec.Overlay).overlay
        val basePath = overlay.extendsPath?.takeUnless { it.isBlank() }?.let(::normalizedViewPath)
        val base = if (basePath == null) SavedView(title = "View") else
            lookupView(basePath) ?: return SavedViewResolution.UnresolvedBase(basePath)
        if (basePath != null && !base.extendsPath.isNullOrBlank()) {
            return SavedViewResolution.ChainedExtensionNotAllowed(basePath)
        }
        return SavedViewResolution.Resolved(base.copy(
            id = "$hostPath#view:${overlay.id}",
            title = overlay.name.ifEmpty { base.title },
            icon = overlay.icon ?: base.icon,
            extendsPath = basePath,
            isPinned = false,
            filter = conjoin(base.filter, overlay.filter),
            archived = overlay.archived ?: base.archived,
            sort = overlay.sort ?: base.sort,
            viewAs = overlay.viewAs ?: base.viewAs,
            notesLayout = overlay.notesLayout ?: base.notesLayout,
            todoLayout = overlay.todoLayout ?: base.todoLayout,
            calendarLayout = overlay.calendarLayout ?: base.calendarLayout,
            kanbanConfig = overlay.kanbanConfig ?: base.kanbanConfig,
            showMatchingCount = overlay.showMatchingCount ?: base.showMatchingCount,
            showUnreadIndicator = overlay.showUnreadIndicator ?: base.showUnreadIndicator,
        ), basePath)
    }

    fun attachedViews(markdown: String): List<AttachedViewSpec> {
        val yaml = NoteDocument(markdown).attachedViewsYaml() ?: return emptyList()
        return runCatching {
            val options = LoaderOptions().apply {
                setAllowDuplicateKeys(false)
                setMaxAliasesForCollections(0)
                setNestingDepthLimit(32)
            }
            val decoded = Yaml(SafeConstructor(options)).load<Any?>(yaml) as? Map<*, *> ?: return emptyList()
            val list = decoded["views"] as? List<*> ?: return emptyList()
            list.mapIndexedNotNull { index, item -> parseAttachment(toJson(item), index) }
        }.getOrDefault(emptyList())
    }

    fun settingAttachedViews(markdown: String, views: List<AttachedViewSpec>): String {
        // JSON arrays are valid YAML flow sequences. This keeps edits local to the row.
        val encoded = views.takeUnless { it.isEmpty() }?.let {
            JsonArray(it.map(::encodeAttachment)).toString()
        }
        return NoteDocument(markdown).settingAttachedViewsYamlInline(encoded)
    }

    private fun parseAttachment(value: JsonElement, index: Int): AttachedViewSpec? {
        if (value is JsonPrimitive && value.isString) {
            return normalizedViewPath(value.content).takeUnless { it.isEmpty() }?.let { AttachedViewSpec.ViewNote(it) }
        }
        val wire = value as? JsonObject ?: return null
        val name = (wire.string("name") ?: wire.string("title")).orEmpty().trim()
        return AttachedViewSpec.Overlay(SavedViewOverlay(
            id = wire.string("id")?.trim() ?: name.lowercase(Locale.ROOT).replace(' ', '-').ifEmpty { "view-$index" },
            name = name,
            icon = wire.string("icon")?.trim()?.ifEmpty { null },
            extendsPath = wire.string("extends")?.let(::normalizedViewPath)?.ifEmpty { null },
            filter = decodeAttachmentFilter(wire["where"] ?: wire["filters"]),
            archived = wire.string("archived")?.lowercase(Locale.ROOT)?.let { raw ->
                ArchiveFilterMode.entries.firstOrNull { it.name.lowercase(Locale.ROOT) == raw }
            },
            sort = wire["sort"]?.takeUnless { it == JsonNull }?.let { runCatching { SavedViewQueryWire.decodeSort(it) }.getOrNull() },
            viewAs = wire.decode<SavedViewPresentation>("viewAs"),
            notesLayout = wire.decode<NotesViewLayout>("notesLayout"),
            todoLayout = wire.decode<TodoViewLayout>("todoLayout"),
            calendarLayout = wire.decode<CalendarViewLayout>("calendarLayout"),
            kanbanConfig = wire.decodeKanban(),
            showMatchingCount = wire.decode<Boolean>("showMatchingCount"),
            showUnreadIndicator = wire.decode<Boolean>("showUnreadIndicator"),
            extraFields = wire.filterKeys { it !in wireKeys && it !in setOf("id", "name", "title", "filters", "icon") },
        ))
    }

    private fun decodeAttachmentFilter(where: JsonElement?): FilterGroup {
        runCatching { SavedViewQueryWire.decodeFilter(where) }.getOrNull()?.let { return it }
        val shorthand = where as? JsonObject ?: return FilterGroup(id = "where")
        val rules = shorthand.entries.sortedBy { it.key }.mapNotNull { (key, element) ->
            val value = (element as? JsonPrimitive)?.content?.trim().orEmpty()
            if (value.isEmpty() || element == JsonNull) return@mapNotNull null
            val field = when (key.lowercase(Locale.ROOT)) {
                "path" -> FilterField.Path
                "type" -> FilterField.Type
                "tags", "tag" -> FilterField.Tags
                else -> FilterField.Property(key)
            }
            val op = when (field) {
                FilterField.Path -> FilterOperator.STARTS_WITH
                FilterField.Tags -> FilterOperator.IN_LIST
                else -> FilterOperator.EQUALS
            }
            val filterValue = if (field == FilterField.Tags) FilterValue.StringList(listOf(value)) else FilterValue.Str(value)
            FilterNode.Rule(FilterRule(id = "shorthand-$key", field = field, op = op, value = filterValue))
        }
        return FilterGroup(id = "where", children = rules)
    }

    private fun encodeAttachment(spec: AttachedViewSpec): JsonElement {
        if (spec is AttachedViewSpec.ViewNote) return JsonPrimitive(spec.path)
        val overlay = (spec as AttachedViewSpec.Overlay).overlay
        val fields = overlay.extraFields.toMutableMap()
        fields["id"] = JsonPrimitive(overlay.id)
        fields["name"] = JsonPrimitive(overlay.name)
        overlay.icon?.let { fields["icon"] = JsonPrimitive(it) }
        overlay.extendsPath?.let { fields["extends"] = JsonPrimitive(it) }
        if (!overlay.filter.isEmpty) fields["where"] = SavedViewQueryWire.encodeFilter(overlay.filter)
        overlay.archived?.let { fields["archived"] = wireJson.encodeToJsonElement(it) }
        overlay.sort?.let { fields["sort"] = SavedViewQueryWire.encodeSort(it) }
        overlay.viewAs?.let { fields["viewAs"] = wireJson.encodeToJsonElement(it) }
        overlay.notesLayout?.let { fields["notesLayout"] = wireJson.encodeToJsonElement(it) }
        overlay.todoLayout?.let { fields["todoLayout"] = wireJson.encodeToJsonElement(it) }
        overlay.calendarLayout?.let { fields["calendarLayout"] = wireJson.encodeToJsonElement(it) }
        overlay.kanbanConfig?.let { fields["kanbanConfig"] = encodeKanban(it) }
        overlay.showMatchingCount?.let { fields["showMatchingCount"] = JsonPrimitive(it) }
        overlay.showUnreadIndicator?.let { fields["showUnreadIndicator"] = JsonPrimitive(it) }
        return SettingsNode.canonicalizeObject(JsonObject(fields))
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

    private fun toJson(value: Any?): JsonElement = when (value) {
        null -> JsonNull
        is String -> JsonPrimitive(value)
        is Boolean -> JsonPrimitive(value)
        is Number -> JsonPrimitive(value)
        is List<*> -> JsonArray(value.map(::toJson))
        is Map<*, *> -> JsonObject(value.entries.mapNotNull { (key, child) ->
            (key as? String)?.let { it to toJson(child) }
        }.toMap())
        else -> JsonPrimitive(value.toString())
    }
}
