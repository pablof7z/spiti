package io.f7z.spiti.plugin.mosaico

import io.f7z.spiti.extensionpoints.PluginMountBinding
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.booleanOrNull

internal const val MOSAICO_PLUGIN_ID = "mosaico"

internal enum class MosaicoMountFilter(val key: String, val title: String, val emptyLabel: String) {
    INCLUDE_WORKSPACES("include_workspaces", "Include workspaces", "All"),
    EXCLUDE_WORKSPACES("exclude_workspaces", "Exclude workspaces", "None"),
    INCLUDE_CHANNELS("include_channels", "Include channels", "All"),
    EXCLUDE_CHANNELS("exclude_channels", "Exclude channels", "None"),
}

internal class MosaicoMountOptions private constructor(private val raw: JsonObject) {
    val relay: String? get() = raw.text("relay")?.trim()?.takeIf(String::isNotEmpty)

    val filterInput: MosaicoMountFiltersInput
        get() = MosaicoMountFiltersInput(
            workspace = raw.text("workspace"),
            includeWorkspaces = raw.stringList("include_workspaces"),
            excludeWorkspaces = raw.stringList("exclude_workspaces"),
            includeChannels = raw.stringList("include_channels"),
            excludeChannels = raw.stringList("exclude_channels"),
        )

    fun draft(selections: Map<String, List<String>> = emptyMap()): MosaicoMountDraft = MosaicoMountDraft(
        view = MosaicoMountView.entries.firstOrNull { it.wireName == raw.text("view") } ?: MosaicoMountView.ALL,
        includeStopped = (raw["include_stopped_sessions"] as? JsonPrimitive)?.booleanOrNull == true,
        selections = selections,
    )

    companion object {
        private val codec = Json {
            ignoreUnknownKeys = true
            isLenient = true
        }

        fun decode(json: String): MosaicoMountOptions {
            val fields = codec.parseToJsonElement(json) as? JsonObject
                ?: error("Mount options must be a JSON object.")
            return MosaicoMountOptions(fields)
        }
    }
}

private fun JsonObject.text(key: String): String? =
    (get(key) as? JsonPrimitive)?.takeIf { it.isString }?.content

private fun JsonObject.stringList(key: String): List<String> =
    (get(key) as? JsonArray)?.mapNotNull { (it as? JsonPrimitive)?.takeIf(JsonPrimitive::isString)?.content }
        .orEmpty()

internal suspend fun loadMosaicoMountFilters(
    client: MosaicoBackendClient,
    filters: MosaicoMountFiltersInput,
    catalog: MosaicoCatalog,
    edit: MosaicoMountFilterEdit? = null,
): MosaicoMountFilterState = client.editMountFilters(filters, catalog, edit)

internal suspend fun loadMosaicoCatalog(client: MosaicoBackendClient, relay: String?): MosaicoCatalog =
    client.loadCatalog(relay)

internal suspend fun saveMosaicoMount(
    client: MosaicoBackendClient,
    original: PluginMountBinding?,
    enteredPath: String,
    next: MosaicoMountDraft,
    expectedGroupId: String?,
): PluginMountBinding {
    checkNotNull(expectedGroupId) { "Open a group before editing a mount." }
    return client.saveMountOptions(
        expectedGroupId = expectedGroupId,
        original = original,
        path = if (original == null) enteredPath else null,
        draft = next,
    )
}
