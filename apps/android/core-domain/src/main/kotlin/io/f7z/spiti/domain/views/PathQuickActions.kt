package io.f7z.spiti.domain.views

import io.f7z.spiti.domain.markdown.NoteDocument
import io.f7z.spiti.domain.markdown.WorkspaceDateRange
import io.f7z.spiti.domain.workspace.HouseholdRoster
import io.f7z.spiti.domain.workspace.WorkspacePath
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.decodeFromJsonElement
import kotlinx.serialization.json.encodeToJsonElement
import org.yaml.snakeyaml.LoaderOptions
import org.yaml.snakeyaml.Yaml
import org.yaml.snakeyaml.constructor.SafeConstructor
import java.time.Instant
import java.time.ZoneId
import java.time.temporal.ChronoUnit
import java.util.Locale

@Serializable
enum class QuickActionScope(val label: String) {
    @SerialName("self") THIS_PATH("This path"),
    @SerialName("children") CHILDREN("Direct children"),
    @SerialName("descendants") DESCENDANTS("This path and descendants"),
}

@Serializable
enum class QuickActionOpenMode {
    @SerialName("split_right") SPLIT_RIGHT,
    @SerialName("split_below") SPLIT_BELOW,
    @SerialName("current_pane") CURRENT_PANE,
    @SerialName("new_tab") NEW_TAB,
}

@Serializable
data class QuickActionProperty(
    val key: String,
    @SerialName("value") val defaultValue: String? = null,
    @SerialName("allowed_values") val allowedValues: List<String> = emptyList(),
) {
    val normalizedKey: String get() = NoteDocument.normalizedKey(key)
}

@Serializable
data class PathQuickAction(
    val name: String,
    val id: String = "",
    val icon: String = "plus.circle",
    val scope: QuickActionScope = QuickActionScope.THIS_PATH,
    @SerialName("target_path") val targetPath: String = "",
    @SerialName("template_path") val templatePath: String? = null,
    @SerialName("body_template") val bodyTemplate: String? = null,
    @SerialName("default_title") val defaultTitle: String? = null,
    @SerialName("open_mode") val openMode: QuickActionOpenMode = QuickActionOpenMode.SPLIT_RIGHT,
    @SerialName("open_in_edit_mode") val openInEditMode: Boolean = true,
    val properties: List<QuickActionProperty> = emptyList(),
    val order: Int = 0,
)

enum class QuickActionSurface { PAGE, SIDEBAR, PALETTE }

data class ResolvedQuickAction(
    val action: PathQuickAction,
    val definedAt: String,
    val anchor: String,
    val targetDirectory: String,
    val personal: Boolean,
) {
    val id: String get() = "${definedAt.lowercase(Locale.ROOT)}::${action.id.lowercase(Locale.ROOT)}::${anchor.lowercase(Locale.ROOT)}"
}

object PathQuickActions {
    private const val KEY = "quick_actions"
    private val wire = Json(SettingsNode.settingsJson) { encodeDefaults = false }
    private val knownKeys = setOf(
        "id", "name", "icon", "scope", "target_path", "template_path", "body_template",
        "default_title", "open_mode", "open_in_edit_mode", "properties", "order",
    )
    private val systemProperties = setOf(
        "created_at", "created by", "pinned", "archived", "lock", "locked_by", "locked by", "views",
    )
    private val ordering = compareBy<PathQuickAction> { it.order }
        .thenBy { it.name.lowercase(Locale.ROOT) }
        .thenBy { it.id.lowercase(Locale.ROOT) }

    fun supportsProperty(key: String): Boolean =
        NoteDocument.normalizedKey(key).let { it.isNotEmpty() && it !in systemProperties } &&
            key.none { it.isISOControl() || it == '\u2028' || it == '\u2029' }

    fun choices(raw: List<String>): List<String> =
        raw.map(String::trim).filter(String::isNotEmpty).distinctBy { it.lowercase(Locale.ROOT) }

    fun fromNode(node: SettingsNode): List<PathQuickAction>? {
        val records = when (val value = node.raw[KEY]) {
            is JsonObject -> value.entries.sortedBy { it.key }.map { (id, field) -> id to field }
            is JsonArray -> value.map { "" to it }
            else -> return null
        }
        val used = mutableSetOf<String>()
        return records.mapIndexedNotNull { index, (id, value) ->
            val action = runCatching { wire.decodeFromJsonElement<PathQuickAction>(value) }.getOrNull()
                ?.takeIf { it.name.isNotBlank() } ?: return@mapIndexedNotNull null
            val stableId = action.id.trim().ifEmpty { id.ifEmpty { makeId(action.name, used) } }
            if (!used.add(stableId.lowercase(Locale.ROOT))) return@mapIndexedNotNull null
            action.copy(
                id = stableId,
                name = action.name.trim(),
                order = if (id.isEmpty() && action.order == 0) index else action.order,
                properties = action.properties
                    .filter { supportsProperty(it.key) }
                    .map { it.copy(key = it.key.trim(), allowedValues = choices(it.allowedValues)) }
                    .distinctBy { it.normalizedKey },
            )
        }.sortedWith(ordering)
    }

    private fun makeId(name: String, used: Set<String>): String {
        val slug = WorkspacePath.slugify(name).ifEmpty { "action" }
        return generateSequence(1) { it + 1 }.map { if (it == 1) slug else "$slug-$it" }
            .first { it.lowercase(Locale.ROOT) !in used }
    }

    fun withActions(node: SettingsNode, actions: List<PathQuickAction>): SettingsNode {
        val old = node.raw[KEY] as? JsonObject
        val parsedIds = fromNode(node).orEmpty().mapTo(mutableSetOf()) { it.id.lowercase(Locale.ROOT) }
        val records = old.orEmpty().filterKeys { it.lowercase(Locale.ROOT) !in parsedIds }.toMutableMap()
        val used = records.keys.mapTo(mutableSetOf()) { it.lowercase(Locale.ROOT) }
        actions.filter { it.name.isNotBlank() }.forEachIndexed { index, action ->
            val id = action.id.takeIf { it.isNotBlank() && it.lowercase(Locale.ROOT) !in used }
                ?: makeId(action.name, used)
            used.add(id.lowercase(Locale.ROOT))
            val encoded = wire.encodeToJsonElement(action.copy(id = "", order = index)) as JsonObject
            val prior = old?.entries?.firstOrNull { it.key.equals(id, ignoreCase = true) }?.value as? JsonObject
            records[id] = JsonObject(prior.orEmpty().filterKeys { it !in knownKeys } + encoded)
        }
        return SettingsNode(if (records.isEmpty()) node.raw - KEY else node.raw + (KEY to JsonObject(records)))
    }

    fun definedShared(path: String, shared: Map<String, SettingsNode>): List<PathQuickAction> =
        LayeredSettingsResolver.explicitSharedValue(::fromNode, path, shared).orEmpty()

    fun definedPersonal(path: String, groupId: String, local: LocalSettingsDocument): List<PathQuickAction> =
        LayeredSettingsResolver.explicitPersonalValue(::fromNode, groupId, path, local).orEmpty()

    fun updatedPersonal(
        actions: List<PathQuickAction>,
        path: String,
        groupId: String,
        local: LocalSettingsDocument,
    ): LocalSettingsDocument {
        val group = local.groupPaths[groupId].orEmpty().toMutableMap()
        val normalized = LayeredSettingsResolver.normalizePath(path)
        val key = group.keys.firstOrNull {
            LayeredSettingsResolver.normalizePath(it).equals(normalized, ignoreCase = true)
        } ?: normalized
        val next = withActions(group[key] ?: SettingsNode(), actions)
        if (next.isEmpty) group.remove(key) else group[key] = next
        return local.copy(groupPaths = if (group.isEmpty()) local.groupPaths - groupId else local.groupPaths + (groupId to group))
    }

    fun updatedShared(
        actions: List<PathQuickAction>,
        target: SettingsPathTarget,
        shared: Map<String, SettingsNode>,
    ): Map<String, SettingsNode?> {
        val normalized = LayeredSettingsResolver.normalizePath(target.scopePath)
        fun storedKey(path: String) = shared.keys.firstOrNull {
            LayeredSettingsResolver.normalizePath(it).equals(path, ignoreCase = true)
        }
        val directKey = storedKey(normalized)
        val parentAndStem = LayeredSettingsResolver.parentAndStem(normalized)
        val updates = linkedMapOf<String, SettingsNode?>()
        if (target.isDirectory || normalized == "/" || directKey != null) {
            val key = directKey ?: normalized
            updates[key] = withActions(shared[key] ?: SettingsNode(), actions).takeUnless { it.isEmpty }
            parentAndStem?.let { (parent, stem) ->
                val key = storedKey(parent) ?: return@let
                val node = shared.getValue(key)
                val child = node.child(stem) ?: return@let
                if (KEY in child.raw) {
                    updates[key] = node.withChild(withActions(child, emptyList()).takeUnless { it.isEmpty }, stem)
                        .takeUnless { it.isEmpty }
                }
            }
        } else if (parentAndStem != null) {
            val (parent, stem) = parentAndStem
            val key = storedKey(parent) ?: parent
            val node = shared[key] ?: SettingsNode()
            val child = withActions(node.child(stem) ?: SettingsNode(), actions).takeUnless { it.isEmpty }
            updates[key] = node.withChild(child, stem).takeUnless { it.isEmpty }
        }
        return updates
    }

    private fun actionsAt(
        path: String,
        groupId: String,
        local: LocalSettingsDocument,
        shared: Map<String, SettingsNode>,
    ): List<Pair<PathQuickAction, Boolean>> =
        (definedPersonal(path, groupId, local).map { it to true } +
            definedShared(path, shared).map { it to false })
            .distinctBy { it.first.id.lowercase(Locale.ROOT) }
            .sortedWith { left, right -> ordering.compare(left.first, right.first) }

    fun resolve(
        scopePath: String,
        surface: QuickActionSurface,
        groupId: String,
        local: LocalSettingsDocument,
        shared: Map<String, SettingsNode>,
    ): List<ResolvedQuickAction> {
        val chain = LayeredSettingsResolver.ancestors(scopePath)
        val current = chain.last()
        val seen = mutableSetOf<Pair<String, String>>()
        return buildList {
            for (index in chain.indices.reversed()) {
                val definedAt = chain[index]
                val depth = chain.lastIndex - index
                for ((action, personal) in actionsAt(definedAt, groupId, local, shared)) {
                    val anchor = when (action.scope) {
                        QuickActionScope.THIS_PATH -> definedAt.takeIf { depth == 0 }
                        QuickActionScope.CHILDREN -> when {
                            depth == 1 -> current
                            depth > 1 && surface == QuickActionSurface.PALETTE -> chain[index + 1]
                            else -> null
                        }
                        QuickActionScope.DESCENDANTS -> current
                    } ?: continue
                    val target = targetDirectory(action.targetPath, anchor) ?: continue
                    if (seen.add(action.id.lowercase(Locale.ROOT) to anchor.lowercase(Locale.ROOT))) {
                        add(ResolvedQuickAction(action, definedAt, anchor, target, personal))
                    }
                }
            }
        }
    }

    private fun cleanPath(raw: String): String? {
        if (raw.any { it == '\\' || it.isISOControl() }) return null
        val parts = raw.split('/').map(String::trim).filter { it.isNotEmpty() && it != "." }
        if (".." in parts) return null
        return parts.joinToString("/")
    }

    fun targetDirectory(target: String, anchor: String): String? {
        val relative = cleanPath(target) ?: return null
        val base = if (target.trimStart().startsWith('/')) "" else cleanPath(anchor) ?: return null
        val combined = listOf(base, relative, "__probe__.md").filter(String::isNotEmpty).joinToString("/")
        return WorkspacePath.normalize(combined)?.let(WorkspacePath::parentDirectory)
    }

    fun templateCandidates(template: String, definedAt: String, anchor: String): List<String> {
        val relative = cleanPath(template) ?: return emptyList()
        if (relative.isEmpty()) return emptyList()
        val candidates = mutableListOf(relative)
        if (!template.trimStart().startsWith('/')) {
            for (scope in listOf(anchor, definedAt)) {
                targetDirectory("", scope)?.takeIf(String::isNotEmpty)?.let { candidates.add("$it/$relative") }
            }
        }
        return candidates.mapNotNull(WorkspacePath::normalize).distinctBy { it.lowercase(Locale.ROOT) }
    }

    fun allowedPropertyValues(
        notePath: String,
        noteType: String?,
        groupId: String,
        local: LocalSettingsDocument,
        shared: Map<String, SettingsNode>,
    ): Map<String, List<String>> {
        val noteDirectory = WorkspacePath.parentDirectory(notePath).lowercase(Locale.ROOT)
        val chain = LayeredSettingsResolver.ancestors(LayeredSettingsResolver.scopePath(notePath))
        val extra = buildSet {
            for ((path, node) in shared) {
                val scope = LayeredSettingsResolver.normalizePath(path)
                add(scope)
                for (child in node.childrenMap.keys) add(LayeredSettingsResolver.normalizePath("$scope/$child"))
            }
            local.groupPaths[groupId]?.keys?.mapTo(this, LayeredSettingsResolver::normalizePath)
        }.filter { candidate -> chain.none { it.equals(candidate, ignoreCase = true) } }
            .sortedWith(compareByDescending<String> { it.count { ch -> ch == '/' } }.thenBy { it.lowercase(Locale.ROOT) })

        return buildMap {
            for (scope in chain.asReversed() + extra) {
                val index = chain.indexOf(scope)
                for ((action, _) in actionsAt(scope, groupId, local, shared)) {
                    val declaredType = action.properties.firstOrNull { it.normalizedKey == "type" }?.defaultValue
                    if (!noteType.isNullOrBlank() && !declaredType.isNullOrBlank() &&
                        !declaredType.equals(noteType, ignoreCase = true)
                    ) continue
                    val anchors = if (index < 0) {
                        if (action.targetPath.trimStart().startsWith('/')) listOf(scope) else emptyList()
                    } else when (action.scope) {
                        QuickActionScope.THIS_PATH -> listOf(scope)
                        QuickActionScope.CHILDREN -> listOfNotNull(chain.getOrNull(index + 1))
                        QuickActionScope.DESCENDANTS -> chain.drop(index)
                    }
                    val relevant = anchors.any { anchor ->
                        val target = targetDirectory(action.targetPath, anchor)?.lowercase(Locale.ROOT)
                        target != null && (target.isEmpty() || noteDirectory == target || noteDirectory.startsWith("$target/"))
                    }
                    if (relevant) {
                        action.properties.filter { it.allowedValues.isNotEmpty() }.forEach { property ->
                            putIfAbsent(property.normalizedKey, property.allowedValues)
                        }
                    }
                }
            }
        }
    }

    data class RenderContext(
        val anchorTitle: String,
        val anchorSlug: String,
        val displayName: String,
        val roster: HouseholdRoster?,
        val now: Instant = Instant.now(),
        val zone: ZoneId = ZoneId.systemDefault(),
    )

    data class RenderedNote(val slug: String, val markdown: String)

    private val placeholder = Regex("""\{\{(date|datetime|parent|parent_slug|user)\}\}""")
    private val leadingTitle = Regex("""\A(?:[ \t]*\r?\n)*[ \t]*#(?:[ \t]+([^\r\n]*))?(?:\r?\n|\z)""")

    fun render(
        action: PathQuickAction,
        templateMarkdown: String?,
        context: RenderContext,
    ): RenderedNote {
        val tokens = mapOf(
            "date" to context.now.atZone(context.zone).toLocalDate().toString(),
            "datetime" to context.now.truncatedTo(ChronoUnit.SECONDS).toString(),
            "parent" to context.anchorTitle,
            "parent_slug" to context.anchorSlug,
            "user" to context.displayName,
        )
        fun substitute(text: String): String = placeholder.replace(text) { tokens.getValue(it.groupValues[1]) }
        val (body, templateProperties) = readTemplate(templateMarkdown)
        val templateBody = substitute(body ?: action.bodyTemplate.orEmpty()).replace("\r\n", "\n")
        val heading = leadingTitle.find(templateBody)
        val title = action.defaultTitle?.let(::substitute)?.trim()?.takeIf(String::isNotEmpty)
            ?: heading?.groupValues?.get(1)?.trim().orEmpty()
        val singleLineTitle = title.lineSequence().joinToString(" ") { it.trim() }
        val rest = (if (heading == null) templateBody else templateBody.substring(heading.range.last + 1)).trimStart('\n')
        val assembled = if (rest.isBlank()) "# $singleLineTitle\n" else "# $singleLineTitle\n\n${rest.trimEnd('\n')}\n"
        var markdown = NoteDocument(assembled).settingCreatedAt(context.now)
        context.roster?.let { roster ->
            roster.currentMember?.reference(roster)?.let {
                markdown = NoteDocument(markdown).settingPerson(NoteDocument.PersonField.CREATED_BY, it)
            }
        }
        for (property in templateProperties + action.properties) {
            if (!supportsProperty(property.key)) continue
            val value = property.defaultValue?.let(::substitute).orEmpty()
            if (value.isEmpty() && property.allowedValues.isEmpty()) continue
            markdown = setProperty(NoteDocument(markdown), property, value, context.roster)
        }
        val slug = WorkspacePath.slugify(singleLineTitle).ifEmpty {
            WorkspacePath.slugify(action.name.replace(Regex("""^(?i:new|add|create)\s+"""), "")).ifEmpty { "note" }
        }
        return RenderedNote(slug, markdown)
    }

    private fun readTemplate(markdown: String?): Pair<String?, List<QuickActionProperty>> {
        if (markdown == null) return null to emptyList()
        val doc = NoteDocument(markdown)
        if (doc.canEditProperties) {
            val properties = buildList {
                doc.noteType?.let { add(QuickActionProperty("type", it)) }
                doc.propertyValue("icon")?.let { add(QuickActionProperty("icon", it)) }
                doc.dueDateString?.let { add(QuickActionProperty("due", it)) }
                doc.calendarDateString?.let { add(QuickActionProperty("date", it)) }
                doc.dateRangeString?.let { add(QuickActionProperty("date-range", it)) }
                doc.assignedTo?.let { add(QuickActionProperty("assigned to", it)) }
                doc.customProperties.filter { it.id != "type" }.forEach {
                    add(QuickActionProperty(it.key, it.value))
                }
            }
            return doc.body to properties
        }
        val lines = markdown.replace("\r\n", "\n").split('\n')
        if (lines.firstOrNull()?.trim() != "---") return doc.body to emptyList()
        val end = lines.indices.drop(1).firstOrNull { lines[it].trim() in setOf("---", "...") }
            ?: return doc.body to emptyList()
        val yaml = lines.subList(1, end).joinToString("\n")
        val properties = runCatching {
            Yaml(SafeConstructor(LoaderOptions())).load<Map<Any?, Any?>>(yaml)
        }.getOrNull().orEmpty().mapNotNull { (rawKey, rawValue) ->
            val key = rawKey as? String ?: return@mapNotNull null
            val value = when (rawValue) {
                is String -> rawValue.takeUnless { '\n' in it || '\r' in it }
                is Boolean, is Number -> rawValue.toString()
                is java.util.Date -> rawValue.toInstant().toString().substringBefore('T')
                else -> null
            } ?: return@mapNotNull null
            QuickActionProperty(key, value)
        }
        return lines.drop(end + 1).joinToString("\n") to properties
    }

    private fun setProperty(
        doc: NoteDocument,
        property: QuickActionProperty,
        value: String,
        roster: HouseholdRoster?,
    ): String = runCatching {
        when (property.normalizedKey) {
            "type" -> if (value.isEmpty()) {
                doc.settingProperty("type", "", doc.customProperties.firstOrNull { it.id == "type" }?.key)
            } else {
                doc.settingType(value)
            }
            "icon" -> if (value.isEmpty()) doc.source else doc.settingRawIconProperty(value)
            "assigned to" -> {
                val member = roster?.let { available ->
                    available.memberForReference(value) ?: available.choices.firstOrNull {
                        it.name.equals(value, ignoreCase = true) || it.choiceLabel(available).equals(value, ignoreCase = true)
                    }
                }
                if (value.isEmpty()) doc.source else doc.settingPerson(
                    NoteDocument.PersonField.ASSIGNED_TO,
                    if (member == null || roster == null) value else member.reference(roster),
                )
            }
            else -> when {
                NoteDocument.BuiltInField.isDueKey(property.key) -> doc.settingDueDate(value)
                NoteDocument.BuiltInField.isDateKey(property.key) ->
                    NoteDocument.extractCalendarISODate(value)?.let(doc::settingCalendarDate) ?: doc.source
                NoteDocument.BuiltInField.isDateRangeKey(property.key) -> {
                    WorkspaceDateRange.parse(value)?.let(doc::settingDateRange) ?: doc.source
                }
                else -> doc.settingProperty(property.key, value, doc.customProperties.firstOrNull {
                    NoteDocument.normalizedKey(it.key) == property.normalizedKey
                }?.key)
            }
        }
    }.getOrDefault(doc.source)
}
