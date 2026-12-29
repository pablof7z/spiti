package io.f7z.spiti.domain.views

import io.f7z.spiti.domain.markdown.MarkdownFence
import io.f7z.spiti.domain.markdown.NoteDocument
import io.f7z.spiti.domain.markdown.SegmentedDocumentCodec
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

sealed interface ViewResolution {
    val resolvedView: WorkspaceView? get() = (this as? Resolved)?.view

    data class Resolved(val view: WorkspaceView, val basePath: String? = null) : ViewResolution
    data class UnresolvedBase(val missingPath: String) : ViewResolution
    data class ChainedExtensionNotAllowed(val basePath: String) : ViewResolution
    data class InvalidFilterPath(val operand: String) : ViewResolution
    data class InvalidDefinition(val message: String) : ViewResolution
}

object ViewDocument {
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
                            value = FilterValue.Str("calendar")
                        )
                    )
                )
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
                            value = FilterValue.Str("contact")
                        )
                    )
                )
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

    private val wireJson = Json(SettingsNode.settingsJson) {
        prettyPrint = true
    }
    const val FENCE_LANGUAGE = "spiti-view"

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

    private const val RETIRED_ARCHIVE_MODE = "archived"
    private val wireKeys = Option.entries.mapTo(mutableSetOf("extends", RETIRED_ARCHIVE_MODE)) { it.wireKey }

    /** A fence distinguishes an unset field from a deliberate override of its default. */
    data class BlockPayload(
        val title: String?,
        val icon: String?,
        val extendsPath: String?,
        val filter: FilterGroup?,
        val sort: SortSpec?,
        val viewAs: ViewPresentation?,
        val notesLayout: NotesViewLayout?,
        val todoLayout: TodoViewLayout?,
        val calendarLayout: CalendarViewLayout?,
        val kanbanConfig: KanbanBoardConfig?,
        val showMatchingCount: Boolean?,
        val showUnreadIndicator: Boolean?,
        val limit: Int?,
    ) {
        internal val authoredOptions: Set<Option> get() = buildSet {
            if (filter != null) add(Option.FILTER)
            if (sort != null) add(Option.SORT)
            if (limit != null) add(Option.LIMIT)
            if (viewAs != null) add(Option.PRESENTATION)
            if (notesLayout != null) add(Option.NOTES_LAYOUT)
            if (todoLayout != null) add(Option.TODO_LAYOUT)
            if (calendarLayout != null) add(Option.CALENDAR_LAYOUT)
            if (kanbanConfig != null) add(Option.KANBAN_CONFIG)
            if (showMatchingCount != null) add(Option.SHOW_COUNT)
            if (showUnreadIndicator != null) add(Option.SHOW_UNREAD)
        }

        internal fun applyTo(defaults: WorkspaceView) = defaults.copy(
            filter = filter?.let { conjoin(defaults.filter, it) } ?: defaults.filter,
            sort = (sort ?: defaults.sort).let { ordering ->
                ordering.copy(limit = limit?.toLong() ?: ordering.limit)
            },
            viewAs = viewAs ?: defaults.viewAs,
            notesLayout = notesLayout ?: defaults.notesLayout,
            todoLayout = todoLayout ?: defaults.todoLayout,
            calendarLayout = calendarLayout ?: defaults.calendarLayout,
            kanbanConfig = kanbanConfig ?: defaults.kanbanConfig,
            showMatchingCount = showMatchingCount ?: defaults.showMatchingCount,
            showUnreadIndicator = showUnreadIndicator ?: defaults.showUnreadIndicator,
        )
    }

    private fun WorkspaceView.blockPayload(): BlockPayload {
        val fields = authoredOptions
        val explicitLimit = if (fields?.contains(Option.LIMIT) == true) sort.limit?.toInt() else null
        val ordering = if (explicitLimit != null) sort.copy(limit = null) else sort
        fun <T> option(key: Option, value: T, isDefault: Boolean): T? =
            if (fields == null || key in fields || !isDefault) value else null
        return BlockPayload(
            title = title,
            icon = icon,
            extendsPath = extendsPath,
            filter = option(Option.FILTER, filter, filter.isEmpty),
            sort = option(Option.SORT, ordering, ordering == SortSpec.DEFAULT_RECENT),
            viewAs = option(Option.PRESENTATION, viewAs, viewAs == ViewPresentation.NOTES),
            notesLayout = option(Option.NOTES_LAYOUT, notesLayout, notesLayout == NotesViewLayout.LIST),
            todoLayout = option(Option.TODO_LAYOUT, todoLayout, todoLayout == TodoViewLayout.NESTED),
            calendarLayout = option(Option.CALENDAR_LAYOUT, calendarLayout, calendarLayout == CalendarViewLayout.MONTH),
            kanbanConfig = kanbanConfig,
            showMatchingCount = option(Option.SHOW_COUNT, showMatchingCount, showMatchingCount),
            showUnreadIndicator = option(Option.SHOW_UNREAD, showUnreadIndicator, !showUnreadIndicator),
            limit = explicitLimit,
        )
    }

    fun extractViewBlockJSON(body: String): String? =
        MarkdownFence.find(body, FENCE_LANGUAGE)?.body?.substring(body)

    fun parseBlock(json: String): BlockPayload? = decodeBlock(json, strict = false)

    fun parseBlockForExecution(json: String): BlockPayload? = decodeBlock(json, strict = true)

    private fun decodeBlock(json: String, strict: Boolean): BlockPayload? = runCatching {
        val wire = wireJson.parseToJsonElement(json) as? JsonObject ?: throw SerializationException("Expected view object")
        if (strict) {
            val unknown = wire.keys - wireKeys - setOf("title", "icon", "rowProperties", "limit")
            if (unknown.isNotEmpty()) throw SerializationException("Unknown View option: ${unknown.first()}")
            for (key in listOf("title", "icon", "extends")) wire.decode<String>(key)
            wire["rowProperties"]?.takeUnless { it == JsonNull }?.let { rows ->
                if (rows !is JsonArray || rows.any { it !is JsonPrimitive || !it.isString }) {
                    throw SerializationException("Expected View rowProperties strings")
                }
            }
        }
        val retiredMode = wire.decode<String>(RETIRED_ARCHIVE_MODE)?.lowercase()
        if (retiredMode != null && retiredMode != "include" && retiredMode != "exclude") {
            throw SerializationException("This View uses an unsupported archived mode. Open archived notes by exact path.")
        }
        BlockPayload(
            title = wire.nonEmptyString("title"),
            icon = wire.nonEmptyString("icon"),
            extendsPath = wire.nonEmptyString("extends"),
            filter = wire["where"]?.takeUnless { it == JsonNull }?.let { ViewQueryWire.decodeFilter(it, strict) },
            sort = wire["sort"]?.takeUnless { it == JsonNull }?.let(ViewQueryWire::decodeSort),
            viewAs = wire.decode<ViewPresentation>("viewAs"),
            notesLayout = wire.decode<NotesViewLayout>("notesLayout"),
            todoLayout = wire.decode<TodoViewLayout>("todoLayout"),
            calendarLayout = wire.decode<CalendarViewLayout>("calendarLayout"),
            kanbanConfig = wire.decodeKanban(strict),
            showMatchingCount = wire.decode<Boolean>("showMatchingCount"),
            showUnreadIndicator = wire.decode<Boolean>("showUnreadIndicator"),
            limit = SortSpec.validatedLimit(wire.decode<Int>("limit")?.toLong())?.toInt(),
        )
    }.getOrNull()

    fun parse(path: String, markdown: String): WorkspaceView? = parseDocument(path, markdown, requiresDefinition = false)

    fun parseForExecution(path: String, markdown: String): WorkspaceView? = parseDocument(path, markdown, requiresDefinition = true)

    private fun parseDocument(path: String, markdown: String, requiresDefinition: Boolean): WorkspaceView? {
        val doc = NoteDocument(markdown)
        if (!doc.isView) return null
        val title = doc.title?.takeUnless { it.isBlank() } ?: WorkspacePath.displayName(path)
        val icon = doc.propertyValue("icon")
        val defaults = WorkspaceView(
            id = path, title = title, icon = icon, isPinned = false,
            filter = FilterGroup(id = "where"), authoredOptions = emptySet(),
        )
        val payload = extractViewBlockJSON(doc.body)?.let { decodeBlock(it, strict = requiresDefinition) }
            ?: return defaults.takeUnless { requiresDefinition }
        return payload.applyTo(defaults).copy(
            extendsPath = payload.extendsPath,
            authoredOptions = payload.authoredOptions,
        )
    }

    fun resolvePath(
        target: String,
        hostPath: String,
        catalog: WorkspacePath.Catalog,
        lookupView: (String) -> WorkspaceView?,
    ): WorkspaceView? = catalog.existingDocumentReference(target, hostPath)?.let(lookupView)

    fun resolveInline(
        payload: BlockPayload,
        hostPath: String,
        catalog: WorkspacePath.Catalog,
        directory: String?,
        bindPath: (operand: String, directory: String?) -> String?,
        lookupView: (String) -> WorkspaceView?,
    ): ViewResolution {
        val defaultPresentation = payload.viewAs
            ?: if (payload.todoLayout != null) ViewPresentation.TODOS else ViewPresentation.NOTES
        val id = "$hostPath#inline-view"
        val defaults = WorkspaceView(
            id = id,
            title = defaultPresentation.label,
            filter = FilterGroup(id = "where"),
            isPinned = false,
            viewAs = defaultPresentation,
        )
        val authored = resolveUsingBase(payload.extendsPath, { resolvePath(it, hostPath, catalog, lookupView) }) { base ->
            val merged = payload.applyTo(base ?: defaults)
            val limit = payload.limit?.coerceIn(1, 100)?.toLong()
                ?: payload.sort?.limit ?: base?.sort?.limit ?: 10L
            merged.copy(
                id = id,
                title = payload.title ?: base?.title ?: defaults.title,
                icon = payload.icon ?: base?.icon,
                extendsPath = base?.id,
                isPinned = false,
                showUnreadIndicator = false,
                sort = merged.sort.copy(limit = limit),
            )
        }
        if (authored !is ViewResolution.Resolved) return authored
        return try {
            val filter = bindFilter(authored.view.filter, directory, bindPath)
            authored.copy(view = authored.view.copy(filter = filter))
        } catch (error: InvalidPathOperand) {
            ViewResolution.InvalidFilterPath(error.operand)
        }
    }

    fun resolveForExecution(
        view: WorkspaceView,
        catalog: WorkspacePath.Catalog,
        directoryForDefinition: (String) -> String?,
        bindPath: (String, String?) -> String?,
        lookupView: (String) -> WorkspaceView?,
    ): ViewResolution = try {
        fun bound(definition: WorkspaceView): WorkspaceView =
            definition.copy(filter = bindFilter(definition.filter, directoryForDefinition(definition.id), bindPath))
        resolve(bound(view)) { target -> resolvePath(target, view.id, catalog, lookupView)?.let(::bound) }
    } catch (error: InvalidPathOperand) {
        ViewResolution.InvalidFilterPath(error.operand)
    }

    private fun bindFilter(filter: FilterGroup, directory: String?, bindPath: (String, String?) -> String?): FilterGroup =
        filter.bindPathOperands { operand -> bindPath(operand, directory) ?: throw InvalidPathOperand(operand) }

    private class InvalidPathOperand(val operand: String) : Exception()

    private fun FilterGroup.bindPathOperands(bind: (String) -> String): FilterGroup = copy(
        children = children.map { node ->
            when (node) {
                is FilterNode.Group -> FilterNode.Group(node.group.bindPathOperands(bind))
                is FilterNode.Rule -> {
                    if (node.rule.field != FilterField.Path) return@map node
                    val value = when (val operand = node.rule.value) {
                        is FilterValue.Str -> FilterValue.Str(bind(operand.value))
                        is FilterValue.StringList -> FilterValue.StringList(operand.values.map(bind))
                        is FilterValue.BoundedPaths -> operand.copy(paths = operand.paths.map(bind))
                        is FilterValue.DateVal, FilterValue.None -> operand
                    }
                    FilterNode.Rule(node.rule.copy(value = value))
                }
            }
        },
    )

    /** Serialize recognized insertion fields without touching any existing source. */
    fun formatInline(extending: String? = null): String {
        val fields = if (extending == null) {
            mapOf("viewAs" to JsonPrimitive("todos"), "todoLayout" to JsonPrimitive("nested"))
        } else {
            mapOf("extends" to JsonPrimitive(extending))
        }
        return writingFence("", JsonObject(fields))
    }

    fun serialize(view: WorkspaceView, existingMarkdown: String? = null): String {
        var doc = NoteDocument(existingMarkdown.orEmpty())
        val priorJSON = extractViewBlockJSON(doc.body)
        val priorPayload = priorJSON?.let(::parseBlock)
        if (!doc.isView) doc = NoteDocument(doc.settingType("view"))
        val icon = view.icon?.trim()?.ifEmpty { null }
        if (icon != doc.propertyValue("icon")) doc = NoteDocument(doc.settingRawIconProperty(icon))
        val payload = view.blockPayload()
        val title = view.title.trim().ifEmpty { WorkspacePath.displayName(view.id) }
        val eol = newlineOf(doc.body, newlineOf(doc.source))
        val body = when {
            doc.title == title -> doc.body
            doc.title != null -> SegmentedDocumentCodec.updatingLeadingTitleInBody(doc.body, title)
            doc.body.isEmpty() -> "# $title$eol"
            else -> "# $title$eol$eol${doc.body}"
        }
        // A metadata-only edit can retain a query that this client cannot decode.
        if (priorJSON != null && priorPayload == null &&
            payload.authoredOptions.isEmpty() && payload.extendsPath == null
        ) {
            return doc.replacingBody(body)
        }
        val priorFields = priorJSON?.let { json ->
            runCatching { wireJson.parseToJsonElement(json) as? JsonObject }.getOrNull()
        }.orEmpty()
        val fields = priorFields.filterKeys { it !in wireKeys }.toMutableMap()
        payload.extendsPath?.takeUnless { it.isBlank() }?.let { fields["extends"] = JsonPrimitive(it) }
        payload.filter?.let { filter ->
            val previous = priorFields[Option.FILTER.wireKey].takeIf { filter == priorPayload?.filter }
            fields[Option.FILTER.wireKey] = previous ?: ViewQueryWire.encodeFilter(filter)
        }
        payload.sort?.let { sort ->
            val previous = priorFields[Option.SORT.wireKey].takeIf { sort == priorPayload?.sort }
            fields[Option.SORT.wireKey] = previous ?: ViewQueryWire.encodeSort(sort)
        }
        payload.limit?.let { fields[Option.LIMIT.wireKey] = JsonPrimitive(it) }
        payload.viewAs?.let { fields[Option.PRESENTATION.wireKey] = wireJson.encodeToJsonElement(it) }
        payload.notesLayout?.let { fields[Option.NOTES_LAYOUT.wireKey] = wireJson.encodeToJsonElement(it) }
        payload.todoLayout?.let { fields[Option.TODO_LAYOUT.wireKey] = wireJson.encodeToJsonElement(it) }
        payload.calendarLayout?.let { fields[Option.CALENDAR_LAYOUT.wireKey] = wireJson.encodeToJsonElement(it) }
        payload.kanbanConfig?.let {
            fields[Option.KANBAN_CONFIG.wireKey] = encodeKanban(it, priorFields[Option.KANBAN_CONFIG.wireKey] as? JsonObject)
        }
        payload.showMatchingCount?.let { fields[Option.SHOW_COUNT.wireKey] = JsonPrimitive(it) }
        payload.showUnreadIndicator?.let { fields[Option.SHOW_UNREAD.wireKey] = JsonPrimitive(it) }
        return doc.replacingBody(writingFence(body, JsonObject(fields), eol))
    }

    /** Updates just the payload range of an existing fence, or emits a new fence. */
    private fun writingFence(body: String, fields: JsonObject, eol: String = "\n"): String {
        val canonical = SettingsNode.canonicalizeObject(fields)
        val json = wireJson.encodeToString(canonical)
        val existing = MarkdownFence.find(body, FENCE_LANGUAGE)
        if (existing != null) {
            val previous = existing.body.substring(body)
            if (runCatching { wireJson.parseToJsonElement(previous) }.getOrNull() == canonical) return body
            val payloadStart = existing.body.start
            val fenceEol = if (body.getOrNull(payloadStart - 2) == '\r') "\r\n" else "\n"
            val separator = if (existing.body.isEmpty && !body.startsWith(fenceEol, payloadStart)) fenceEol else ""
            val replacement = json.replace("\n", fenceEol) + separator
            return body.replaceRange(existing.body.start, existing.body.endExclusive, replacement)
        }
        val block = fencedBlock(FENCE_LANGUAGE, json).replace("\n", eol)
        if (body.isEmpty()) return block

        // Add the View before an unfinished code block so it stays a top-level fence.
        val insertion = MarkdownFence.scan(body).lastOrNull()?.takeUnless { it.isClosed }?.range?.start
            ?: body.length
        val before = body.substring(0, insertion)
        val after = body.substring(insertion)
        val separator = when {
            before.isEmpty() || before.endsWith(eol + eol) -> ""
            before.endsWith(eol) -> eol
            else -> eol + eol
        }
        return before + separator + block + eol + (if (after.isNotEmpty()) eol else "") + after
    }

    private fun newlineOf(source: String, fallback: String = "\n"): String {
        val firstNewline = source.indexOf('\n')
        return when {
            firstNewline < 0 -> fallback
            firstNewline > 0 && source[firstNewline - 1] == '\r' -> "\r\n"
            else -> "\n"
        }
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

    fun resolve(view: WorkspaceView, lookupView: (String) -> WorkspaceView?): ViewResolution =
        resolveUsingBase(view.extendsPath, lookupView) { base ->
            if (base == null) view else view.blockPayload().applyTo(base).copy(
                id = view.id,
                title = view.title,
                icon = view.icon,
                extendsPath = base.id,
                isPinned = view.isPinned,
                order = view.order,
                authoredOptions = view.authoredOptions,
            )
        }

    private fun resolveUsingBase(
        extendsPath: String?,
        lookupView: (String) -> WorkspaceView?,
        merge: (WorkspaceView?) -> WorkspaceView,
    ): ViewResolution {
        val target = extendsPath?.trim()?.takeIf(String::isNotEmpty) ?: return ViewResolution.Resolved(merge(null))
        val base = lookupView(target) ?: return ViewResolution.UnresolvedBase(target)
        if (!base.extendsPath.isNullOrBlank()) return ViewResolution.ChainedExtensionNotAllowed(base.id)
        return ViewResolution.Resolved(merge(base), base.id)
    }

    private val kanbanConfigKeys = setOf("columns", "childNotes", "openTarget")
    private val kanbanColumnKeys = setOf("id", "title", "color", "startsFolded", "isFallback", "filter", "childPropertyKey")

    private fun JsonObject.decodeKanban(strict: Boolean): KanbanBoardConfig? {
        val config = this["kanbanConfig"]?.takeUnless { it == JsonNull } ?: return null
        val data = config as? JsonObject ?: throw SerializationException("Expected Kanban configuration")
        if (strict && data.keys.any { it !in kanbanConfigKeys }) {
            throw SerializationException("Unknown Kanban configuration option")
        }
        val rawColumns = data["columns"] as? JsonArray ?: throw SerializationException("Expected Kanban columns")
        val columns = rawColumns.map { rawColumn ->
            val raw = rawColumn as? JsonObject ?: throw SerializationException("Expected a Kanban column")
            if (strict && raw.keys.any { it !in kanbanColumnKeys }) {
                throw SerializationException("Unknown Kanban column option")
            }
            val fallback = raw.flexibleBoolean("isFallback")
            val id = raw.string("id") ?: throw SerializationException("Expected Kanban column id")
            val title = raw.string("title") ?: ""
            val color = raw.decode<KanbanColumnColor>("color") ?: KanbanColumnColor.BLUE
            val startsFolded = raw.flexibleBoolean("startsFolded")
            val filter = if (fallback) FilterGroup(id = "where") else ViewQueryWire.decodeFilter(raw["filter"], strict)
            val childPropertyKey = raw.string("childPropertyKey")?.trim()?.takeIf(String::isNotEmpty)
            KanbanColumn(
                id = id,
                title = title,
                color = color,
                startsFolded = startsFolded,
                isFallback = fallback,
                filter = filter,
                childPropertyKey = childPropertyKey,
            )
        }.toMutableList()
        if (data.flexibleBoolean("showMaybeColumn") && columns.none { it.isFallback }) {
            val first = columns.firstOrNull()
            val position = if (first?.id == "not-now" || first?.title?.trim().equals("Not Now", ignoreCase = true)) 1 else 0
            columns.add(position, KanbanBoardConfig.fallback(data.flexibleBoolean("maybeStartsFolded")))
        }
        val childNotes = data["childNotes"]?.takeUnless { it == JsonNull }?.let {
            runCatching { wireJson.decodeFromJsonElement<KanbanChildNotesMode>(it) }.getOrNull()
        } ?: KanbanChildNotesMode.SEPARATE
        val rawOpenTarget = data.string("openTarget")?.trim()?.takeIf(String::isNotEmpty)
        val openTarget = if (rawOpenTarget != null) {
            val parsed = DispositionKind.parseWire(rawOpenTarget)
                ?: throw IllegalArgumentException("Unsupported Kanban openTarget '$rawOpenTarget'")
            if (!KanbanOpenTargets.isAllowed(parsed)) {
                throw IllegalArgumentException("Disallowed Kanban openTarget '$rawOpenTarget'")
            }
            parsed
        } else {
            KanbanOpenTargets.defaultDisposition
        }
        return KanbanBoardConfig(columns, childNotes, openTarget)
    }

    private fun encodeKanban(config: KanbanBoardConfig, previous: JsonObject?): JsonObject {
        val previousColumns = (previous?.get("columns") as? JsonArray).orEmpty().filterIsInstance<JsonObject>()
            .associateBy { it.string("id") }
        val columns = config.columns.map { column ->
            val childPropertyKey = column.childPropertyKey?.trim()?.takeIf(String::isNotEmpty)
            JsonObject(buildMap {
                previousColumns[column.id]?.filterKeys { it !in kanbanColumnKeys }?.let { putAll(it) }
                put("id", JsonPrimitive(column.id))
                put("title", JsonPrimitive(column.title))
                put("color", wireJson.encodeToJsonElement(column.color))
                put("startsFolded", JsonPrimitive(column.startsFolded))
                if (column.isFallback) {
                    put("isFallback", JsonPrimitive(true))
                } else if (column.filter.children.isNotEmpty()) {
                    put("filter", ViewQueryWire.encodeFilter(column.filter))
                }
                if (childPropertyKey != null) {
                    put("childPropertyKey", JsonPrimitive(childPropertyKey))
                }
            })
        }
        val knownConfigKeys = kanbanConfigKeys + setOf("showMaybeColumn", "maybeStartsFolded")
        return JsonObject(buildMap {
            previous?.filterKeys { it !in knownConfigKeys }?.let { putAll(it) }
            put("columns", JsonArray(columns))
            if (config.childNotes != KanbanChildNotesMode.SEPARATE) {
                put("childNotes", wireJson.encodeToJsonElement(config.childNotes))
            }
            if (config.openTarget != KanbanOpenTargets.defaultDisposition && KanbanOpenTargets.isAllowed(config.openTarget)) {
                put("openTarget", JsonPrimitive(config.openTarget.wireValue))
            }
        })
    }

    private fun JsonObject.flexibleBoolean(key: String): Boolean {
        val value = (this[key] as? JsonPrimitive)?.takeUnless { it.isString }
        return value?.booleanOrNull ?: (value?.intOrNull?.let { it != 0 } ?: false)
    }

    private inline fun <reified T> JsonObject.decode(key: String): T? =
        this[key]?.takeUnless { it == JsonNull }?.let { wireJson.decodeFromJsonElement<T>(it) }

    private fun JsonObject.nonEmptyString(key: String): String? = string(key)?.trim()?.takeIf(String::isNotEmpty)

    private fun JsonObject.string(key: String): String? =
        (this[key] as? JsonPrimitive)?.takeIf { it.isString }?.content
}
