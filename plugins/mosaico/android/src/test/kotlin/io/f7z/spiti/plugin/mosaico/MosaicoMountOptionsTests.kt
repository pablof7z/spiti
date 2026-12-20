package io.f7z.spiti.plugin.mosaico

import io.f7z.spiti.pluginkit.PluginHostContext
import io.f7z.spiti.pluginkit.PluginMountBinding
import kotlinx.coroutines.test.runTest
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.jsonObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class MosaicoMountOptionsTests {
    private class MountHost(private val saved: PluginMountBinding) : PluginHostContext {
        var request: SaveRequest? = null

        data class SaveRequest(
            val groupId: String,
            val pluginId: String,
            val original: PluginMountBinding?,
            val path: String?,
            val edits: JsonObject,
        )

        override suspend fun saveMountOptions(
            expectedGroupId: String,
            pluginId: String,
            original: PluginMountBinding?,
            path: String?,
            editsJson: String,
        ): PluginMountBinding {
            request = SaveRequest(expectedGroupId, pluginId, original, path, Json.parseToJsonElement(editsJson).jsonObject)
            return saved
        }
    }

    @Test
    fun forwardsOriginalPatternBindingAndTypedDraftToHost() = runTest {
        val original = PluginMountBinding(
            id = "shared-board",
            pluginId = MOSAICO_PLUGIN_ID,
            mountPath = null,
            pattern = "/projects/*/agents",
            optionsJson = """{"workspace":"Alpha","future":{"flag":true}}""",
            sourceToken = "nested",
        )
        val saved = original.copy(optionsJson = """{"view":"sessions","future":{"flag":true}}""")
        val host = MountHost(saved)

        val result = saveMosaicoMount(
            host,
            original,
            "/ignored",
            MosaicoMountDraft(
                view = MosaicoMountView.SESSIONS,
                includeStopped = true,
                selections = mapOf("include_workspaces" to emptyList()),
            ),
            "editing-group",
        )

        val request = checkNotNull(host.request)
        assertEquals("editing-group", request.groupId)
        assertEquals(MOSAICO_PLUGIN_ID, request.pluginId)
        assertEquals(original, request.original)
        assertNull(request.path)
        val edits = """{"view":"sessions","include_stopped_sessions":true,"selections":{"include_workspaces":[]}}"""
        assertEquals(Json.parseToJsonElement(edits), request.edits)
        assertEquals(saved, result)
    }

    @Test
    fun forwardsRawCreatePathAndReturnsHostAllocatedBinding() = runTest {
        val saved = PluginMountBinding("allocated-by-host", MOSAICO_PLUGIN_ID, "/projects/agents")
        val host = MountHost(saved)
        val rawPath = " /projects/agents/ "

        val result = saveMosaicoMount(host, null, rawPath, MosaicoMountDraft(), "editing-group")

        val request = checkNotNull(host.request)
        assertNull(request.original)
        assertEquals(rawPath, request.path)
        val edits = """{"view":"all","include_stopped_sessions":false,"selections":{}}"""
        assertEquals(Json.parseToJsonElement(edits), request.edits)
        assertEquals(saved, result)
    }

    @Test
    fun forwardsFilterEditsAndUsesProviderRowsEvenWithoutARelayCatalog() = runTest {
        val existing = MosaicoMountOptions.decode(
            """{"workspace":"Alpha","exclude_channels":["#Alpha/private"],"future":{"flag":true}}""",
        )
        val context = object : PluginHostContext {
            override suspend fun queryPlugin(pluginId: String, queryId: String, paramsJson: String): ByteArray {
                assertEquals(MOSAICO_PLUGIN_ID, pluginId)
                assertEquals("mount_filters", queryId)
                val expected = """
                    {"filters":{"workspace":"Alpha","exclude_channels":["#Alpha/private"]},
                     "catalog":{},"edit":{"filter":"exclude_channels","value":"#Alpha/private"}}
                """.trimIndent()
                assertEquals(Json.parseToJsonElement(expected), Json.parseToJsonElement(paramsJson))
                return """
                    {"selections":{"include_workspaces":["Alpha"],"exclude_channels":[]},
                     "rows":{"include_workspaces":[{"id":"alpha","value":"Alpha","description":"",
                              "selected":true,"available":false}]}}
                """.trimIndent().encodeToByteArray()
            }
        }
        val state = loadMosaicoMountFilters(
            context, existing.filterInput, MosaicoCatalog(),
            MosaicoMountFilterEdit("exclude_channels", "#Alpha/private"),
        )
        val row = state.rows.getValue("include_workspaces").single()
        assertEquals("alpha", row.id)
        assertEquals(true, row.selected)
        assertEquals(false, row.available)
        assertEquals(emptyList<String>(), state.selections["exclude_channels"])
    }

    @Test
    fun queriesCatalogUsingMountRelayOverride() = runTest {
        var received = ""
        val context = object : PluginHostContext {
            override suspend fun queryPlugin(pluginId: String, queryId: String, paramsJson: String): ByteArray {
                assertEquals(MOSAICO_PLUGIN_ID, pluginId)
                assertEquals("catalog", queryId)
                received = paramsJson
                return """
                    {"workspaces":["remote"],"channels":[{"path":"#remote/news","workspace":"remote","about":"Updates"}]}
                """.trimIndent().encodeToByteArray()
            }
        }
        val options = MosaicoMountOptions.decode("""{"relay":"wss://override.example"}""")
        val catalog = loadMosaicoCatalog(context, options.relay)
        assertEquals(Json.parseToJsonElement("""{"relay":"wss://override.example"}"""), Json.parseToJsonElement(received))
        assertEquals(listOf("remote"), catalog.workspaces)
        assertEquals("Updates", catalog.channels.single().about)
    }
}
