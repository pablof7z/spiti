package io.f7z.spiti.plugin.mosaico

import io.f7z.spiti.pluginkit.PluginHostContext
import io.f7z.spiti.pluginkit.PluginMountBinding
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.booleanOrNull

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
)

@Serializable
internal data class MosaicoMountFilterEdit(val filter: String, val value: String)

@Serializable
internal data class MosaicoMountFilterRow(
    val id: String,
    val value: String,
    val description: String,
    val selected: Boolean,
    val available: Boolean,
)

@Serializable
internal data class MosaicoMountFilterState(
    val selections: Map<String, List<String>>,
    val rows: Map<String, List<MosaicoMountFilterRow>>,
) {
    fun filterInput(): JsonObject = JsonObject(
        selections.mapValues { (_, values) -> JsonArray(values.map(::JsonPrimitive)) },
    )
}

@Serializable
private data class MosaicoMountFilterRequest(
    val filters: JsonObject,
    val catalog: MosaicoCatalog,
    val edit: MosaicoMountFilterEdit? = null,
)

internal suspend fun loadMosaicoMountFilters(
    context: PluginHostContext,
    filters: JsonObject,
    catalog: MosaicoCatalog,
    edit: MosaicoMountFilterEdit? = null,
): MosaicoMountFilterState {
    val request = MosaicoWireJson.codec.encodeToString(MosaicoMountFilterRequest(filters, catalog, edit))
    val payload = context.queryPlugin(MOSAICO_PLUGIN_ID, "mount_filters", request)
    return MosaicoWireJson.codec.decodeFromString<MosaicoMountFilterState>(payload.toString(Charsets.UTF_8))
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


}

internal data class MosaicoMountDraft(
    val view: MosaicoMountView = MosaicoMountView.ALL,
    val includeStopped: Boolean = false,
    val selections: Map<String, List<String>> = emptyMap(),
) {
    operator fun get(filter: MosaicoMountFilter): List<String> = selections[filter.key].orEmpty()
}

internal class MosaicoMountOptions private constructor(private val raw: JsonObject) {
    val relay: String? get() = raw.text("relay")?.trim()?.takeIf(String::isNotEmpty)

    val filterInput: JsonObject
        get() = JsonObject(raw.filterKeys { key -> key == "workspace" || MosaicoMountFilter.entries.any { it.key == key } })

    fun draft(selections: Map<String, List<String>> = emptyMap()): MosaicoMountDraft = MosaicoMountDraft(
        view = MosaicoMountView.entries.firstOrNull { it.wireName == raw.text("view") } ?: MosaicoMountView.ALL,
        includeStopped = (raw["include_stopped_sessions"] as? JsonPrimitive)?.booleanOrNull == true,
        selections = selections,
    )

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

@Serializable
private data class MosaicoMountOptionDraft(
    val view: String,
    @SerialName("include_stopped_sessions") val includeStopped: Boolean,
    val selections: Map<String, List<String>>,
)

internal suspend fun saveMosaicoMount(
    context: PluginHostContext,
    original: PluginMountBinding?,
    enteredPath: String,
    next: MosaicoMountDraft,
    expectedGroupId: String?,
): PluginMountBinding {
    checkNotNull(expectedGroupId) { "Open a group before editing a mount." }
    val draft = MosaicoMountOptionDraft(next.view.wireName, next.includeStopped, next.selections)
    return context.saveMountOptions(
        expectedGroupId = expectedGroupId,
        pluginId = MOSAICO_PLUGIN_ID,
        original = original,
        path = if (original == null) enteredPath else null,
        editsJson = MosaicoWireJson.codec.encodeToString(draft),
    )
}
