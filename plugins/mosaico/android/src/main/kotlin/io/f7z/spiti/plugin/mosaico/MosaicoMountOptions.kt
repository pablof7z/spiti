package io.f7z.spiti.plugin.mosaico

import io.f7z.spiti.pluginkit.PluginHostContext
import io.f7z.spiti.pluginkit.PluginMountBinding
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.booleanOrNull
import java.util.Locale
import java.util.UUID

internal const val MOSAICO_PLUGIN_ID = "mosaico"

@Serializable
internal data class MosaicoCatalogChannel(
    val path: String,
    val workspace: String,
    val about: String = "",
)

@Serializable
internal data class MosaicoCatalog(
    val workspaces: List<String> = emptyList(),
    val channels: List<MosaicoCatalogChannel> = emptyList(),
) {
    fun eligibleChannels(draft: MosaicoMountDraft): List<MosaicoCatalogChannel> {
        val included = draft[MosaicoMountFilter.INCLUDE_WORKSPACES].mapTo(HashSet(), ::filterToken)
        val excluded = draft[MosaicoMountFilter.EXCLUDE_WORKSPACES].mapTo(HashSet(), ::filterToken)
        return channels.filter {
            val workspace = filterToken(it.workspace)
            (included.isEmpty() || workspace in included) && workspace !in excluded
        }
    }
}

internal enum class MosaicoMountView(val wireName: String, val title: String) {
    ALL("all", "Channels and sessions"),
    CHANNELS("channels", "Channels"),
    SESSIONS("sessions", "Sessions"),
}

internal enum class MosaicoMountFilter(val key: String, val title: String, val emptyLabel: String) {
    INCLUDE_WORKSPACES("include_workspaces", "Include workspaces", "All"),
    EXCLUDE_WORKSPACES("exclude_workspaces", "Exclude workspaces", "None"),
    INCLUDE_CHANNELS("include_channels", "Include channels", "All"),
    EXCLUDE_CHANNELS("exclude_channels", "Exclude channels", "None");

    val isWorkspace: Boolean
        get() = this == INCLUDE_WORKSPACES || this == EXCLUDE_WORKSPACES

    val opposite: MosaicoMountFilter
        get() = when (this) {
            INCLUDE_WORKSPACES -> EXCLUDE_WORKSPACES
            EXCLUDE_WORKSPACES -> INCLUDE_WORKSPACES
            INCLUDE_CHANNELS -> EXCLUDE_CHANNELS
            EXCLUDE_CHANNELS -> INCLUDE_CHANNELS
        }
}

internal fun filterToken(value: String): String =
    value.trim().trimStart('#').lowercase(Locale.ROOT)

internal data class MosaicoMountDraft(
    val view: MosaicoMountView = MosaicoMountView.ALL,
    val includeStopped: Boolean = false,
    val selections: Map<MosaicoMountFilter, List<String>> = emptyMap(),
) {
    operator fun get(filter: MosaicoMountFilter): List<String> = selections[filter].orEmpty()

    fun toggle(filter: MosaicoMountFilter, item: String): MosaicoMountDraft {
        val selected = this[filter]
        val token = filterToken(item)
        if (selected.any { filterToken(it) == token }) {
            return copy(selections = selections + (filter to selected.filterNot { filterToken(it) == token }))
        }
        return copy(
            selections = selections + mapOf(
                filter to (selected + item),
                filter.opposite to this[filter.opposite].filterNot { filterToken(it) == token },
            ),
        )
    }
}

/** Preserves the provider's JSON and patches only fields that the draft changed. */
internal class MosaicoMountOptions private constructor(private val raw: JsonObject) {
    val relay: String? get() = raw.text("relay")?.trim()?.takeIf(String::isNotEmpty)

    val draft: MosaicoMountDraft
        get() = MosaicoMountDraft(
            view = MosaicoMountView.entries.firstOrNull { it.wireName == raw.text("view") }
                ?: MosaicoMountView.ALL,
            includeStopped = (raw["include_stopped_sessions"] as? JsonPrimitive)?.booleanOrNull == true,
            selections = MosaicoMountFilter.entries.associateWith { filter ->
                val values = (raw[filter.key] as? JsonArray).orEmpty().mapNotNull { item ->
                    (item as? JsonPrimitive)?.takeIf { it.isString }?.content
                }
                val effective = if (filter == MosaicoMountFilter.INCLUDE_WORKSPACES) {
                    listOfNotNull(raw.text("workspace")) + values
                } else {
                    values
                }
                effective.filter { filterToken(it).isNotEmpty() }.distinctBy(::filterToken)
            },
        )

    fun applying(next: MosaicoMountDraft, to: MosaicoMountOptions): String {
        val initial = draft
        val current = to.draft
        val patched = to.raw.toMutableMap()

        fun <T> patch(key: String, baseValue: T, nextValue: T, value: JsonPrimitive) {
            if (nextValue == baseValue) return
            check(raw[key] == to.raw[key]) { "This mount changed. Reopen it before saving." }
            patched[key] = value
        }

        patch("view", initial.view, next.view, JsonPrimitive(next.view.wireName))
        patch("include_stopped_sessions", initial.includeStopped, next.includeStopped, JsonPrimitive(next.includeStopped))
        for (filter in MosaicoMountFilter.entries) {
            val selected = next[filter]
            if (selected == initial[filter]) continue
            val legacyWorkspaceUnchanged = filter != MosaicoMountFilter.INCLUDE_WORKSPACES ||
                raw["workspace"] == to.raw["workspace"]
            check(raw[filter.key] == to.raw[filter.key] && legacyWorkspaceUnchanged) {
                "${filter.title} changed. Reopen the mount before saving."
            }
            val opposite = filter.opposite
            if (next[opposite] == initial[opposite]) {
                val added = selected.map(::filterToken) - initial[filter].map(::filterToken).toSet()
                check(current[opposite].none { filterToken(it) in added }) {
                    "${opposite.title} changed. Reopen the mount before saving."
                }
            }
            if (selected.isEmpty()) patched.remove(filter.key)
            else patched[filter.key] = JsonArray(selected.map(::JsonPrimitive))
            if (filter == MosaicoMountFilter.INCLUDE_WORKSPACES) patched.remove("workspace")
        }
        return JsonObject(patched).toString()
    }

    companion object {
        fun decode(json: String): MosaicoMountOptions {
            val fields = MosaicoWireJson.codec.parseToJsonElement(json) as? JsonObject
                ?: error("Mount options must be a JSON object.")
            return MosaicoMountOptions(fields)
        }
    }
}

private fun JsonObject.text(key: String): String? =
    (get(key) as? JsonPrimitive)?.takeIf { it.isString }?.content

internal suspend fun loadMosaicoCatalog(context: PluginHostContext, relay: String?): MosaicoCatalog {
    val params = JsonObject(relay?.let { mapOf("relay" to JsonPrimitive(it)) }.orEmpty())
    val payload = context.queryPlugin(MOSAICO_PLUGIN_ID, "catalog", params.toString())
    return MosaicoWireJson.codec.decodeFromString<MosaicoCatalog>(payload.toString(Charsets.UTF_8))
}

internal fun normalizeMosaicoMountPath(raw: String): String? {
    val parts = raw.trim().split('/').filter(String::isNotEmpty)
    if (parts.isEmpty() || parts.any { it == "." || it == ".." }) return null
    return parts.joinToString("/", prefix = "/")
}

/** Rebase unchanged fields onto the latest snapshot and submit a checked edit. */
internal fun saveMosaicoMount(
    context: PluginHostContext,
    original: PluginMountBinding?,
    enteredPath: String,
    next: MosaicoMountDraft,
): PluginMountBinding {
    val initialOptions = MosaicoMountOptions.decode(original?.optionsJson ?: "{}")
    if (original == null) {
        val path = context.canonicalMountPath(enteredPath)
        check(!context.pathExists(path)) { "That path already exists. Choose a new path." }
        val created = PluginMountBinding(
            id = "mosaico-${UUID.randomUUID()}",
            pluginId = MOSAICO_PLUGIN_ID,
            mountPath = path,
            optionsJson = initialOptions.applying(next, initialOptions),
        )
        context.upsertMount(created)
        return created
    }

    val current = context.mountBindings(MOSAICO_PLUGIN_ID).firstOrNull { it.id == original.id }
        ?: error("This mount is no longer available.")
    val currentOptions = MosaicoMountOptions.decode(current.optionsJson)
    val updated = initialOptions.applying(next, currentOptions)
    context.updateMountOptions(current, updated)
    return current.copy(optionsJson = updated)
}
