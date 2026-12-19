package io.f7z.spiti.domain.views

import io.f7z.spiti.domain.workspace.DomainCollator
import io.f7z.spiti.domain.workspace.WorkspacePath
import kotlinx.serialization.KSerializer
import kotlinx.serialization.Serializable
import kotlinx.serialization.SerializationException
import kotlinx.serialization.descriptors.SerialDescriptor
import kotlinx.serialization.descriptors.buildClassSerialDescriptor
import kotlinx.serialization.encodeToString
import kotlinx.serialization.encoding.Decoder
import kotlinx.serialization.encoding.Encoder
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonDecoder
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonEncoder
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.booleanOrNull
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.decodeFromJsonElement
import kotlinx.serialization.json.encodeToJsonElement
import java.io.File
import java.nio.charset.StandardCharsets
import java.util.Locale

sealed class FontSetting {
    data object Default : FontSetting()
    data object Serif : FontSetting()
    data object Mono : FontSetting()
    data class Custom(val family: String) : FontSetting()

    val rawValue: String
        get() = when (this) {
            Default -> "default"
            Serif -> "serif"
            Mono -> "mono"
            is Custom -> family
        }

    val displayName: String
        get() = when (this) {
            Default -> "System Default"
            Serif -> "Serif"
            Mono -> "Monospace"
            is Custom -> family
        }

    companion object {
        const val MAX_RAW_UTF8_BYTES = 128
        val presets: List<FontSetting>
            get() = listOf(Default, Serif, Mono)

        fun parse(rawValue: String): FontSetting? {
            val trimmed = rawValue.trim()
            if (trimmed.isEmpty()) return null
            if (trimmed.toByteArray(StandardCharsets.UTF_8).size > MAX_RAW_UTF8_BYTES) return null
            if (trimmed.any { Character.isISOControl(it) }) return null
            return when (trimmed.lowercase(Locale.ROOT)) {
                "default" -> Default
                "serif" -> Serif
                "mono", "monospace", "monospaced" -> Mono
                else -> Custom(trimmed)
            }
        }
    }
}

sealed class HeadingFontSetting {
    data object SameAsBody : HeadingFontSetting()
    data class Font(val setting: FontSetting) : HeadingFontSetting()

    val rawValue: String
        get() = when (this) {
            SameAsBody -> "body"
            is Font -> setting.rawValue
        }

    val displayName: String
        get() = when (this) {
            SameAsBody -> "Same as Body"
            is Font -> setting.displayName
        }

    fun resolved(bodyFont: FontSetting): FontSetting = when (this) {
        SameAsBody -> bodyFont
        is Font -> setting
    }

    companion object {
        fun parse(rawValue: String): HeadingFontSetting? {
            val trimmed = rawValue.trim()
            if (trimmed.isEmpty()) return null
            if (trimmed.toByteArray(StandardCharsets.UTF_8).size > FontSetting.MAX_RAW_UTF8_BYTES) return null
            if (trimmed.any { Character.isISOControl(it) }) return null
            return when (trimmed.lowercase(Locale.ROOT)) {
                "body", "same", "same_as_body", "inherit" -> SameAsBody
                else -> FontSetting.parse(trimmed)?.let { Font(it) }
            }
        }
    }
}

enum class FolderSortField(val rawValue: String, val displayName: String, val shortName: String) {
    ALPHABETICAL("alphabetical", "Alphabetical", "Name"),
    CREATED_AT("created_at", "Creation Time", "Created"),
    UPDATED_AT("updated_at", "Last Changed", "Changed");

    val defaultDirection: FolderSortDirection
        get() = when (this) {
            ALPHABETICAL -> FolderSortDirection.ASCENDING
            CREATED_AT, UPDATED_AT -> FolderSortDirection.DESCENDING
        }
}

enum class FolderSortDirection(val rawValue: String) {
    ASCENDING("asc"),
    DESCENDING("desc")
}

data class FolderSortSetting(
    val field: FolderSortField,
    val direction: FolderSortDirection,
) {
    val rawValue: String
        get() = if (direction == FolderSortDirection.DESCENDING) "-${this.field.rawValue}" else this.field.rawValue

    companion object {
        val DEFAULT = FolderSortSetting(FolderSortField.ALPHABETICAL, FolderSortDirection.ASCENDING)

        fun parse(rawValue: String): FolderSortSetting? {
            val trimmed = rawValue.trim().lowercase(Locale.ROOT)
            if (trimmed.isEmpty()) return null
            val isDescending = trimmed.startsWith("-")
            val key = if (isDescending) trimmed.drop(1) else trimmed
            val field = when (key) {
                "alphabetical", "title", "name" -> FolderSortField.ALPHABETICAL
                "created_at", "createdat", "created" -> FolderSortField.CREATED_AT
                "updated_at", "updatedat", "updated", "modified", "changed" -> FolderSortField.UPDATED_AT
                else -> return null
            }
            return FolderSortSetting(field, if (isDescending) FolderSortDirection.DESCENDING else FolderSortDirection.ASCENDING)
        }
    }
}

enum class FolderCollapseWindow(val rawValue: String, val displayName: String, val shortName: String, val millis: Long?) {
    ONE_HOUR("1h", "After 1 Hour", "1h", 3_600_000L),
    ONE_DAY("24h", "After 1 Day", "1d", 86_400_000L),
    ONE_WEEK("7d", "After 1 Week", "7d", 604_800_000L),
    NEVER("never", "Never", "Never", null);

    companion object {
        val DEFAULT = ONE_HOUR

        fun parse(rawValue: String): FolderCollapseWindow? = when (rawValue.trim().lowercase(Locale.ROOT)) {
            "1h", "hour", "one_hour" -> ONE_HOUR
            "24h", "1d", "day", "one_day" -> ONE_DAY
            "7d", "1w", "week", "one_week" -> ONE_WEEK
            "never", "off", "none" -> NEVER
            else -> null
        }
    }
}

enum class FontSizeSetting(val rawValue: String, val displayName: String, val scaleFactor: Float) {
    EXTRA_SMALL("xs", "Extra Small", 0.82f),
    SMALL("small", "Small", 0.90f),
    DEFAULT("default", "Default", 1.00f),
    LARGE("large", "Large", 1.12f),
    EXTRA_LARGE("xl", "Extra Large", 1.25f),
    EXTRA_EXTRA_LARGE("xxl", "Huge", 1.40f);

    val id: String get() = rawValue

    companion object {
        fun parse(rawValue: String): FontSizeSetting? {
            return when (rawValue.trim().lowercase(Locale.ROOT)) {
                "xs", "extra_small", "extra-small" -> EXTRA_SMALL
                "s", "small" -> SMALL
                "m", "medium", "default", "normal" -> DEFAULT
                "l", "large" -> LARGE
                "xl", "extra_large", "extra-large" -> EXTRA_LARGE
                "xxl", "extra_extra_large", "extra-extra-large", "huge" -> EXTRA_EXTRA_LARGE
                else -> null
            }
        }
    }
}

data class AppearanceSettings(
    val bodyFont: FontSetting = FontSetting.Default,
    val headingFont: HeadingFontSetting = HeadingFontSetting.SameAsBody,
    val fontSize: FontSizeSetting = FontSizeSetting.DEFAULT
) {
    val effectiveHeadingFont: FontSetting get() = headingFont.resolved(bodyFont)

    companion object {
        val DEFAULT = AppearanceSettings()
    }
}

/**
 * Extensible per-scope `.settings.json` container that preserves all unknown JSON keys
 * across read-modify-write cycles.
 */
@Serializable(with = SettingsNodeSerializer::class)
data class SettingsNode(
    val raw: Map<String, JsonElement> = emptyMap()
) {
    val isEmpty: Boolean get() = raw.isEmpty()

    private fun appearanceString(key: String): String? {
        val appearance = raw["appearance"] as? JsonObject ?: return null
        val prim = appearance[key] as? JsonPrimitive ?: return null
        return if (prim.isString) prim.content else null
    }

    private fun withAppearanceString(key: String, newValue: String?): SettingsNode {
        val appearance = ((raw["appearance"] as? JsonObject)?.toMutableMap() ?: mutableMapOf())
        if (newValue != null) {
            appearance[key] = JsonPrimitive(newValue)
        } else {
            appearance.remove(key)
        }
        val nextRaw = raw.toMutableMap()
        if (appearance.isEmpty()) {
            nextRaw.remove("appearance")
        } else {
            nextRaw["appearance"] = JsonObject(appearance)
        }
        return SettingsNode(nextRaw)
    }

    val appearanceFont: FontSetting?
        get() = appearanceString("font")?.let(FontSetting::parse)

    fun withAppearanceFont(font: FontSetting?): SettingsNode =
        withAppearanceString("font", font?.rawValue)

    val appearanceHeadingFont: HeadingFontSetting?
        get() = appearanceString("heading_font")?.let(HeadingFontSetting::parse)

    fun withAppearanceHeadingFont(font: HeadingFontSetting?): SettingsNode =
        withAppearanceString("heading_font", font?.rawValue)

    val appearanceFontSize: FontSizeSetting?
        get() = appearanceString("font_size")?.let(FontSizeSetting::parse)

    fun withAppearanceFontSize(size: FontSizeSetting?): SettingsNode =
        withAppearanceString("font_size", size?.rawValue)

    val hasAppearanceOverrides: Boolean
        get() = appearanceFont != null || appearanceHeadingFont != null || appearanceFontSize != null

    val defaultViewsSeeded: Boolean
        get() = (raw["default_views_seeded"] as? JsonPrimitive)?.booleanOrNull == true

    fun withDefaultViewsSeeded(seeded: Boolean): SettingsNode =
        SettingsNode(raw + ("default_views_seeded" to JsonPrimitive(seeded)))

    fun pinnedPathsForPerson(personKey: String): List<String>? {
        val people = raw["pinned_by_person"] as? JsonObject ?: return null
        val paths = people[personKey] as? JsonArray ?: return null
        return paths.mapNotNull { (it as? JsonPrimitive)?.takeIf(JsonPrimitive::isString)?.content }
    }

    fun withPinnedPathsForPerson(personKey: String, paths: List<String>): SettingsNode {
        val existing = (raw["pinned_by_person"] as? JsonObject).orEmpty()
        val updated = JsonObject(existing + (personKey to JsonArray(paths.map(::JsonPrimitive))))
        return SettingsNode(raw + ("pinned_by_person" to updated))
    }

    val folderSortSpec: SortSpec?
        get() = raw["sort"]?.let { SortSpec.decode(it, strict = false) }

    val folderSort: FolderSortSetting?
        get() = folderSortSpec?.primary?.let { primary ->
            val field = when (primary.key) {
                SortKey.Title -> FolderSortField.ALPHABETICAL
                SortKey.CreatedAt -> FolderSortField.CREATED_AT
                SortKey.UpdatedAt -> FolderSortField.UPDATED_AT
                else -> return@let null
            }
            val direction = if (primary.direction == SortDirection.DESCENDING) {
                FolderSortDirection.DESCENDING
            } else {
                FolderSortDirection.ASCENDING
            }
            FolderSortSetting(field, direction)
        }

    fun withFolderSort(sort: FolderSortSetting?): SettingsNode =
        if (sort == null) SettingsNode(raw - "sort") else SettingsNode(raw + ("sort" to JsonPrimitive(sort.rawValue)))

    val folderCollapseWindow: FolderCollapseWindow?
        get() = (raw["collapse_after"] as? JsonPrimitive)?.takeIf(JsonPrimitive::isString)?.content?.let(FolderCollapseWindow::parse)

    fun withFolderCollapseWindow(window: FolderCollapseWindow?): SettingsNode =
        if (window == null) SettingsNode(raw - "collapse_after") else SettingsNode(raw + ("collapse_after" to JsonPrimitive(window.rawValue)))

    val childrenMap: Map<String, SettingsNode>
        get() {
            val children = raw["children"] as? JsonObject ?: return emptyMap()
            val result = linkedMapOf<String, SettingsNode>()
            for ((key, value) in children) {
                if (value is JsonObject) {
                    result[key] = SettingsNode(value)
                }
            }
            return result
        }

    fun child(named: String): SettingsNode? {
        val children = raw["children"] as? JsonObject ?: return null
        val target = named.lowercase(Locale.ROOT)
        for ((key, value) in children) {
            if (key.lowercase(Locale.ROOT) == target && value is JsonObject) {
                return SettingsNode(value)
            }
        }
        return null
    }

    fun withChild(node: SettingsNode?, named: String): SettingsNode {
        val children = ((raw["children"] as? JsonObject)?.toMutableMap() ?: mutableMapOf())
        val target = named.lowercase(Locale.ROOT)
        val existingKey = children.keys.firstOrNull { it.lowercase(Locale.ROOT) == target }
        if (node != null && !node.isEmpty) {
            val keyToUse = existingKey ?: named
            children[keyToUse] = JsonObject(node.raw)
        } else if (existingKey != null) {
            children.remove(existingKey)
        }
        val nextRaw = raw.toMutableMap()
        if (children.isEmpty()) {
            nextRaw.remove("children")
        } else {
            nextRaw["children"] = JsonObject(children)
        }
        return SettingsNode(nextRaw)
    }

    fun toJsonString(): String? {
        if (isEmpty) return null
        return settingsJson.encodeToString(canonicalizeObject(JsonObject(raw)))
    }

    companion object {
        internal val settingsJson = Json {
            ignoreUnknownKeys = true
            encodeDefaults = true
            explicitNulls = false
            coerceInputValues = true
        }

        fun fromJson(string: String): SettingsNode? {
            val element = runCatching { settingsJson.parseToJsonElement(string) }.getOrNull()
                ?: return null
            val obj = element as? JsonObject ?: return null
            return SettingsNode(obj)
        }

        internal fun canonicalize(element: JsonElement): JsonElement = when (element) {
            is JsonObject -> canonicalizeObject(element)
            is JsonArray -> JsonArray(element.map(::canonicalize))
            else -> element
        }

        internal fun canonicalizeObject(obj: JsonObject): JsonObject {
            val sorted = linkedMapOf<String, JsonElement>()
            for (key in obj.keys.sorted()) {
                sorted[key] = canonicalize(obj[key]!!)
            }
            return JsonObject(sorted)
        }
    }
}

object SettingsNodeSerializer : KSerializer<SettingsNode> {
    override val descriptor: SerialDescriptor = buildClassSerialDescriptor("SettingsNode")

    override fun deserialize(decoder: Decoder): SettingsNode {
        val jsonDecoder = decoder as? JsonDecoder
            ?: throw SerializationException("SettingsNode requires JSON")
        val obj = jsonDecoder.decodeJsonElement() as? JsonObject
            ?: throw SerializationException("Expected JSON object for SettingsNode")
        return SettingsNode(obj)
    }

    override fun serialize(encoder: Encoder, value: SettingsNode) {
        val jsonEncoder = encoder as? JsonEncoder
            ?: throw SerializationException("SettingsNode requires JSON")
        jsonEncoder.encodeJsonElement(SettingsNode.canonicalizeObject(JsonObject(value.raw)))
    }
}

@Serializable
data class LocalSettingsDocument(
    val schemaVersion: Int = CURRENT_SCHEMA_VERSION,
    val app: SettingsNode = SettingsNode(),
    val groupPaths: Map<String, Map<String, SettingsNode>> = emptyMap()
) {
    companion object {
        const val CURRENT_SCHEMA_VERSION = 1
        const val LOCAL_GROUP_KEY = "local"
    }
}

class LocalSettingsStore(private val storageDirectory: File? = null) {
    private val file: File? = storageDirectory?.let { File(it, "local-settings.json") }
    private val json = Json {
        ignoreUnknownKeys = true
        prettyPrint = true
        encodeDefaults = true
        explicitNulls = false
        coerceInputValues = true
    }

    fun load(): LocalSettingsDocument {
        val target = file ?: return LocalSettingsDocument()
        if (!target.exists()) return LocalSettingsDocument()
        return runCatching {
            json.decodeFromString<LocalSettingsDocument>(target.readText(Charsets.UTF_8))
        }.getOrDefault(LocalSettingsDocument())
    }

    fun save(document: LocalSettingsDocument) {
        val target = file ?: return
        target.parentFile?.mkdirs()
        val encoded = json.encodeToString(document)
        val tmp = File(target.parentFile, "${target.name}.tmp")
        tmp.writeText(encoded, Charsets.UTF_8)
        if (!tmp.renameTo(target)) {
            target.writeText(encoded, Charsets.UTF_8)
            tmp.delete()
        }
    }
}

enum class SettingsWriteScope(val title: String) {
    EVERYONE_IN_GROUP("Everyone in Group"),
    ONLY_FOR_ME("Only for Me")
}

sealed class FontSettingSource {
    data object SystemDefault : FontSettingSource()
    data class SharedPath(val path: String) : FontSettingSource()
    data object AppPersonal : FontSettingSource()
    data class PersonalPath(val path: String) : FontSettingSource()

    val description: String
        get() = when (this) {
            SystemDefault -> "System Default"
            is SharedPath -> if (path == "/") "Group Root (Shared)" else "$path (Shared)"
            AppPersonal -> "App Appearance (Personal)"
            is PersonalPath -> if (path == "/") "Group Root (Only for Me)" else "$path (Only for Me)"
        }
}

data class ResolvedSetting<Value>(
    val value: Value,
    val source: FontSettingSource,
    val inheritedForPersonal: Value,
    val inheritedForShared: Value,
    val explicitPersonal: Value?,
    val explicitShared: Value?
)

typealias ResolvedFont = ResolvedSetting<FontSetting>

data class ResolvedAppearance(
    val bodyFont: ResolvedSetting<FontSetting>,
    val headingFont: ResolvedSetting<HeadingFontSetting>,
    val fontSize: ResolvedSetting<FontSizeSetting>
) {
    val effective: AppearanceSettings
        get() = AppearanceSettings(
            bodyFont = bodyFont.value,
            headingFont = headingFont.value,
            fontSize = fontSize.value
        )
}

data class SettingsPathTarget(
    val scopePath: String,
    val isDirectory: Boolean,
    val displayTitle: String
)

object LayeredSettingsResolver {
    fun normalizePath(raw: String): String {
        val parts = raw.trim().split('/').filter { it.isNotEmpty() }
        return if (parts.isEmpty()) "/" else "/" + parts.joinToString("/")
    }

    fun scopePath(forNotePath: String): String =
        normalizePath(WorkspacePath.companionDirectory(forNotePath))

    fun target(forNotePath: String, title: String? = null): SettingsPathTarget {
        val scope = scopePath(forNotePath)
        val isDir = scope == "/" || WorkspacePath.isReadme(forNotePath)
        val label = title?.trim()
        val displayTitle = when {
            scope == "/" -> "Group Root (/)"
            !label.isNullOrEmpty() -> "$label ($scope)"
            else -> scope
        }
        return SettingsPathTarget(scopePath = scope, isDirectory = isDir, displayTitle = displayTitle)
    }

    fun ancestors(path: String): List<String> {
        val normalized = normalizePath(path)
        if (normalized == "/") return listOf("/")
        val parts = normalized.split('/').filter { it.isNotEmpty() }
        val result = mutableListOf("/")
        var current = ""
        for (part in parts) {
            current += "/$part"
            result.add(current)
        }
        return result
    }

    fun parentAndStem(normalizedPath: String): Pair<String, String>? {
        val normalized = normalizePath(normalizedPath)
        if (normalized == "/") return null
        val parts = normalized.split('/').filter { it.isNotEmpty() }
        val stem = parts.lastOrNull() ?: return null
        val parentParts = parts.dropLast(1)
        val parentDir = if (parentParts.isEmpty()) "/" else "/" + parentParts.joinToString("/")
        return parentDir to stem
    }

    private fun sharedDirectoryNode(normalizedPath: String, shared: Map<String, SettingsNode>): SettingsNode? {
        val targetKey = normalizePath(normalizedPath).lowercase(Locale.ROOT)
        for ((key, node) in shared) {
            if (normalizePath(key).lowercase(Locale.ROOT) == targetKey) return node
        }
        return null
    }

    fun <V> explicitSharedValue(
        getter: (SettingsNode) -> V?,
        atNormalizedPath: String,
        inShared: Map<String, SettingsNode>
    ): V? {
        val normalized = normalizePath(atNormalizedPath)
        sharedDirectoryNode(normalized, inShared)?.let { node ->
            getter(node)?.let { return it }
        }
        val (parentDir, stem) = parentAndStem(normalized) ?: return null
        return sharedDirectoryNode(parentDir, inShared)?.child(stem)?.let(getter)
    }

    fun <V> explicitPersonalValue(
        getter: (SettingsNode) -> V?,
        groupKey: String,
        atNormalizedPath: String,
        inLocal: LocalSettingsDocument
    ): V? {
        val groupMap = inLocal.groupPaths[groupKey] ?: return null
        val targetKey = normalizePath(atNormalizedPath).lowercase(Locale.ROOT)
        for ((key, node) in groupMap) {
            if (normalizePath(key).lowercase(Locale.ROOT) == targetKey) {
                return getter(node)
            }
        }
        return null
    }

    fun <V> resolve(
        getter: (SettingsNode) -> V?,
        defaultValue: V,
        groupKey: String,
        path: String,
        local: LocalSettingsDocument,
        shared: Map<String, SettingsNode>
    ): ResolvedSetting<V> {
        val normalized = normalizePath(path)
        val explicitPersonal = explicitPersonalValue(getter, groupKey, normalized, local)
        val explicitShared = explicitSharedValue(getter, normalized, shared)

        val (value, source) = resolveEffective(
            getter, defaultValue, groupKey, normalized, local, shared, skipPersonalAtLeaf = false
        )
        val (inheritedForPersonal, _) = resolveEffective(
            getter, defaultValue, groupKey, normalized, local, shared, skipPersonalAtLeaf = true
        )
        val inheritedForShared = resolveSharedOnly(
            getter, defaultValue, normalized, shared, skipSharedAtLeaf = true
        )

        return ResolvedSetting(
            value = value,
            source = source,
            inheritedForPersonal = inheritedForPersonal,
            inheritedForShared = inheritedForShared,
            explicitPersonal = explicitPersonal,
            explicitShared = explicitShared
        )
    }

    fun resolveAppearance(
        groupKey: String,
        path: String,
        local: LocalSettingsDocument,
        shared: Map<String, SettingsNode>
    ): ResolvedAppearance = ResolvedAppearance(
        bodyFont = resolveFont(groupKey, path, local, shared),
        headingFont = resolveHeadingFont(groupKey, path, local, shared),
        fontSize = resolveFontSize(groupKey, path, local, shared)
    )

    fun resolveFont(
        groupKey: String,
        path: String,
        local: LocalSettingsDocument,
        shared: Map<String, SettingsNode>
    ): ResolvedFont = resolve(
        getter = { it.appearanceFont },
        defaultValue = FontSetting.Default,
        groupKey = groupKey,
        path = path,
        local = local,
        shared = shared
    )

    fun resolveHeadingFont(
        groupKey: String,
        path: String,
        local: LocalSettingsDocument,
        shared: Map<String, SettingsNode>
    ): ResolvedSetting<HeadingFontSetting> = resolve(
        getter = { it.appearanceHeadingFont },
        defaultValue = HeadingFontSetting.SameAsBody,
        groupKey = groupKey,
        path = path,
        local = local,
        shared = shared
    )

    fun resolveFontSize(
        groupKey: String,
        path: String,
        local: LocalSettingsDocument,
        shared: Map<String, SettingsNode>
    ): ResolvedSetting<FontSizeSetting> = resolve(
        getter = { it.appearanceFontSize },
        defaultValue = FontSizeSetting.DEFAULT,
        groupKey = groupKey,
        path = path,
        local = local,
        shared = shared
    )

    private fun <V> resolveEffective(
        getter: (SettingsNode) -> V?,
        defaultValue: V,
        groupKey: String,
        normalizedPath: String,
        local: LocalSettingsDocument,
        shared: Map<String, SettingsNode>,
        skipPersonalAtLeaf: Boolean
    ): Pair<V, FontSettingSource> {
        val chain = ancestors(normalizedPath)
        for (index in (chain.size - 1) downTo 1) {
            val current = chain[index]
            val isLeaf = index == chain.lastIndex
            if (!(isLeaf && skipPersonalAtLeaf)) {
                explicitPersonalValue(getter, groupKey, current, local)?.let {
                    return it to FontSettingSource.PersonalPath(current)
                }
            }
            explicitSharedValue(getter, current, shared)?.let {
                return it to FontSettingSource.SharedPath(current)
            }
        }
        val rootIsLeaf = chain.size == 1
        if (!(rootIsLeaf && skipPersonalAtLeaf)) {
            explicitPersonalValue(getter, groupKey, "/", local)?.let {
                return it to FontSettingSource.PersonalPath("/")
            }
        }
        val appVal = getter(local.app)
        if (appVal != null && appVal != defaultValue) {
            return appVal to FontSettingSource.AppPersonal
        }
        explicitSharedValue(getter, "/", shared)?.let {
            return it to FontSettingSource.SharedPath("/")
        }
        return defaultValue to FontSettingSource.SystemDefault
    }

    private fun <V> resolveSharedOnly(
        getter: (SettingsNode) -> V?,
        defaultValue: V,
        normalizedPath: String,
        shared: Map<String, SettingsNode>,
        skipSharedAtLeaf: Boolean
    ): V {
        val chain = ancestors(normalizedPath)
        for (index in chain.lastIndex downTo 0) {
            if (skipSharedAtLeaf && index == chain.lastIndex) continue
            explicitSharedValue(getter, chain[index], shared)?.let { return it }
        }
        return defaultValue
    }

    fun setAppFont(font: FontSetting, local: LocalSettingsDocument): LocalSettingsDocument =
        local.copy(
            app = local.app.withAppearanceFont(if (font == FontSetting.Default) null else font)
        )

    fun setAppHeadingFont(font: HeadingFontSetting, local: LocalSettingsDocument): LocalSettingsDocument =
        local.copy(
            app = local.app.withAppearanceHeadingFont(if (font == HeadingFontSetting.SameAsBody) null else font)
        )

    fun setAppFontSize(size: FontSizeSetting, local: LocalSettingsDocument): LocalSettingsDocument =
        local.copy(
            app = local.app.withAppearanceFontSize(if (size == FontSizeSetting.DEFAULT) null else size)
        )

    fun <V> setPersonalPathValue(
        value: V,
        getter: (SettingsNode) -> V?,
        setter: (SettingsNode, V?) -> SettingsNode,
        defaultValue: V,
        groupKey: String,
        path: String,
        local: LocalSettingsDocument,
        shared: Map<String, SettingsNode>
    ): LocalSettingsDocument {
        val normalized = normalizePath(path)
        val resolved = resolve(getter, defaultValue, groupKey, normalized, local, shared)
        val shouldPrune = value == resolved.inheritedForPersonal

        val groupMap = (local.groupPaths[groupKey] ?: emptyMap()).toMutableMap()
        val targetKey = normalized.lowercase(Locale.ROOT)
        val existingKey = groupMap.keys.firstOrNull { normalizePath(it).lowercase(Locale.ROOT) == targetKey }
        val storageKey = existingKey ?: normalized
        val node = setter(existingKey?.let { groupMap[it] } ?: SettingsNode(), if (shouldPrune) null else value)

        if (node.isEmpty) {
            if (existingKey != null) groupMap.remove(existingKey)
        } else {
            groupMap[storageKey] = node
        }

        val nextGroupPaths = local.groupPaths.toMutableMap()
        if (groupMap.isEmpty()) {
            nextGroupPaths.remove(groupKey)
        } else {
            nextGroupPaths[groupKey] = groupMap
        }
        return local.copy(groupPaths = nextGroupPaths)
    }

    fun setPersonalPathFont(
        font: FontSetting,
        groupKey: String,
        path: String,
        local: LocalSettingsDocument,
        shared: Map<String, SettingsNode>
    ): LocalSettingsDocument = setPersonalPathValue(
        value = font,
        getter = { it.appearanceFont },
        setter = { n, v -> n.withAppearanceFont(v) },
        defaultValue = FontSetting.Default,
        groupKey = groupKey,
        path = path,
        local = local,
        shared = shared
    )

    fun setPersonalPathHeadingFont(
        font: HeadingFontSetting,
        groupKey: String,
        path: String,
        local: LocalSettingsDocument,
        shared: Map<String, SettingsNode>
    ): LocalSettingsDocument = setPersonalPathValue(
        value = font,
        getter = { it.appearanceHeadingFont },
        setter = { n, v -> n.withAppearanceHeadingFont(v) },
        defaultValue = HeadingFontSetting.SameAsBody,
        groupKey = groupKey,
        path = path,
        local = local,
        shared = shared
    )

    fun setPersonalPathFontSize(
        size: FontSizeSetting,
        groupKey: String,
        path: String,
        local: LocalSettingsDocument,
        shared: Map<String, SettingsNode>
    ): LocalSettingsDocument = setPersonalPathValue(
        value = size,
        getter = { it.appearanceFontSize },
        setter = { n, v -> n.withAppearanceFontSize(v) },
        defaultValue = FontSizeSetting.DEFAULT,
        groupKey = groupKey,
        path = path,
        local = local,
        shared = shared
    )

    fun <V> updatedSharedDirectoryNode(
        value: V,
        getter: (SettingsNode) -> V?,
        setter: (SettingsNode, V?) -> SettingsNode,
        defaultValue: V,
        target: SettingsPathTarget,
        shared: Map<String, SettingsNode>
    ): Pair<String, SettingsNode?> {
        val normalized = normalizePath(target.scopePath)
        val inherited = resolveSharedOnly(getter, defaultValue, normalized, shared, skipSharedAtLeaf = true)
        val shouldPrune = value == inherited

        val existingDirKey = shared.keys.firstOrNull { normalizePath(it).equals(normalized, ignoreCase = true) }
        val writeToOwnDirectory = target.isDirectory || normalized == "/" || existingDirKey != null

        if (writeToOwnDirectory) {
            val dirPath = existingDirKey ?: normalized
            val node = setter(existingDirKey?.let { shared[it] } ?: SettingsNode(), if (shouldPrune) null else value)
            return dirPath to (if (node.isEmpty) null else node)
        }

        val parentStem = parentAndStem(normalized)
        if (parentStem == null) {
            val dirPath = existingDirKey ?: "/"
            val node = setter(existingDirKey?.let { shared[it] } ?: SettingsNode(), if (shouldPrune) null else value)
            return dirPath to (if (node.isEmpty) null else node)
        }
        val (parentDir, stem) = parentStem
        val existingParentKey = shared.keys.firstOrNull { normalizePath(it).equals(parentDir, ignoreCase = true) }
        val dirPath = existingParentKey ?: parentDir
        val parentNode = existingParentKey?.let { shared[it] } ?: SettingsNode()
        val childNode = setter(parentNode.child(stem) ?: SettingsNode(), if (shouldPrune) null else value)
        val updatedParent = parentNode.withChild(if (childNode.isEmpty) null else childNode, stem)
        return dirPath to (if (updatedParent.isEmpty) null else updatedParent)
    }

    fun updatedSharedDirectoryNodeForFont(
        font: FontSetting,
        target: SettingsPathTarget,
        shared: Map<String, SettingsNode>
    ): Pair<String, SettingsNode?> = updatedSharedDirectoryNode(
        value = font,
        getter = { it.appearanceFont },
        setter = { n, v -> n.withAppearanceFont(v) },
        defaultValue = FontSetting.Default,
        target = target,
        shared = shared
    )

    fun updatedSharedDirectoryNodeForHeadingFont(
        font: HeadingFontSetting,
        target: SettingsPathTarget,
        shared: Map<String, SettingsNode>
    ): Pair<String, SettingsNode?> = updatedSharedDirectoryNode(
        value = font,
        getter = { it.appearanceHeadingFont },
        setter = { n, v -> n.withAppearanceHeadingFont(v) },
        defaultValue = HeadingFontSetting.SameAsBody,
        target = target,
        shared = shared
    )

    fun updatedSharedDirectoryNodeForFontSize(
        size: FontSizeSetting,
        target: SettingsPathTarget,
        shared: Map<String, SettingsNode>
    ): Pair<String, SettingsNode?> = updatedSharedDirectoryNode(
        value = size,
        getter = { it.appearanceFontSize },
        setter = { n, v -> n.withAppearanceFontSize(v) },
        defaultValue = FontSizeSetting.DEFAULT,
        target = target,
        shared = shared
    )

    fun resolveFolderSort(
        targetPath: String,
        groupKey: String,
        shared: Map<String, SettingsNode>,
        local: LocalSettingsDocument = LocalSettingsDocument(),
    ): FolderSortSetting = resolve(
        getter = { it.folderSort },
        defaultValue = FolderSortSetting.DEFAULT,
        groupKey = groupKey,
        path = normalizePath(targetPath),
        local = local,
        shared = shared,
    ).value

    fun resolveFolderCollapseWindow(
        targetPath: String,
        groupKey: String,
        shared: Map<String, SettingsNode>,
        local: LocalSettingsDocument = LocalSettingsDocument(),
    ): FolderCollapseWindow = resolve(
        getter = { it.folderCollapseWindow },
        defaultValue = FolderCollapseWindow.DEFAULT,
        groupKey = groupKey,
        path = normalizePath(targetPath),
        local = local,
        shared = shared,
    ).value

    fun rootSharedNode(shared: Map<String, SettingsNode>): Pair<String, SettingsNode> {
        val existingKey = shared.keys.firstOrNull { normalizePath(it) == "/" }
        if (existingKey != null) {
            shared[existingKey]?.let { return existingKey to it }
        }
        return "/" to SettingsNode()
    }
}
