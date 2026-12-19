package io.f7z.spiti.plugin.mosaico

import io.f7z.spiti.pluginkit.PluginHostContext
import io.f7z.spiti.pluginkit.PluginMountBinding
import kotlinx.coroutines.test.runTest
import kotlinx.serialization.json.Json
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Test

class MosaicoMountOptionsTests {
    private class MountHost(var mount: PluginMountBinding? = null) : PluginHostContext {
        var pathTaken = false
        var requestedPath: String? = null
        var canonicalPath = "/mosaico"
        var beforeUpdate: (() -> Unit)? = null
        var creations = 0
        var edits = 0

        override fun mountBindings(pluginId: String): List<PluginMountBinding> =
            listOfNotNull(mount?.takeIf { it.pluginId == pluginId })

        override fun canonicalMountPath(path: String, relativeTo: String?): String {
            requestedPath = path
            return canonicalPath
        }

        override fun pathExists(logicalPath: String): Boolean {
            assertEquals(canonicalPath, logicalPath)
            return pathTaken
        }

        override fun upsertMount(binding: PluginMountBinding) {
            mount = binding
            creations++
        }

        override fun updateMountOptions(expected: PluginMountBinding, optionsJson: String) {
            beforeUpdate?.invoke()
            check(mount == expected) { "Mount changed after the draft was patched." }
            mount = expected.copy(optionsJson = optionsJson)
            edits++
        }
    }

    private fun draft(binding: PluginMountBinding, vararg selections: Pair<String, List<String>>): MosaicoMountDraft =
        MosaicoMountOptions.decode(binding.optionsJson).draft(selections.toMap())

    private fun MosaicoMountDraft.withSelection(filter: MosaicoMountFilter, values: List<String>): MosaicoMountDraft =
        copy(selections = selections + (filter.key to values))

    @Test
    fun editingPatternMountKeepsMissingSelectionsAndUnrelatedFields() {
        val original = PluginMountBinding(
            id = "shared-board",
            pluginId = MOSAICO_PLUGIN_ID,
            mountPath = null,
            pattern = "/projects/*/agents",
            optionsJson = """
                {"relay":"wss://override.example","workspace":"A","include_workspaces":["B"],
                 "exclude_channels":["#A/archived"],"future":{"flag":[true,1]}}
            """.trimIndent(),
        )
        // Another client adds one unknown field while Android is editing.
        val current = original.copy(optionsJson = """
            {"relay":"wss://override.example","workspace":"A","include_workspaces":["B"],
             "exclude_channels":["#A/archived"],"future":{"flag":[true,1],"new":"value"}}
        """.trimIndent())
        val host = MountHost(current)

        val initial = draft(
            original,
            "include_workspaces" to listOf("A", "B"),
            "exclude_channels" to listOf("#A/archived"),
        )
        saveMosaicoMount(
            host, original, "/ignored", initial,
            initial.withSelection(MosaicoMountFilter.EXCLUDE_CHANNELS, listOf("#A/archived", "#A/private")),
        )

        val expected = """
            {"relay":"wss://override.example","workspace":"A","include_workspaces":["B"],
             "exclude_channels":["#A/archived","#A/private"],"future":{"flag":[true,1],"new":"value"}}
        """.trimIndent()
        assertEquals(Json.parseToJsonElement(expected), Json.parseToJsonElement(host.mount!!.optionsJson))
        assertEquals(current.copy(optionsJson = ""), host.mount!!.copy(optionsJson = ""))
        assertEquals(1, host.edits)
    }

    @Test
    fun clearingWorkspaceIncludesDoesNotRestoreLegacyWorkspace() {
        val original = PluginMountBinding(
            id = "legacy",
            pluginId = MOSAICO_PLUGIN_ID,
            mountPath = "/agents",
            optionsJson = """{"workspace":"Alpha","include_workspaces":["alpha","Beta"],"view":"channels"}""",
        )
        val host = MountHost(original)
        val initial = draft(original, "include_workspaces" to listOf("Alpha", "Beta"))
        val changed = initial.withSelection(MosaicoMountFilter.INCLUDE_WORKSPACES, emptyList())
        saveMosaicoMount(host, original, "", initial, changed)

        assertEquals(Json.parseToJsonElement("""{"view":"channels"}"""), Json.parseToJsonElement(host.mount!!.optionsJson))
    }

    @Test
    fun deletingOrChangingTheSameFilterPreventsAStaleSave() {
        val original = PluginMountBinding(
            id = "agents",
            pluginId = MOSAICO_PLUGIN_ID,
            mountPath = "/agents",
            optionsJson = """{"include_channels":["#main/news"]}""",
        )
        val initial = draft(original, "include_channels" to listOf("#main/news"))
        val changed = initial.withSelection(MosaicoMountFilter.INCLUDE_CHANNELS, listOf("#main/news", "#main/private"))
        val newer = original.copy(optionsJson = """{"include_channels":["#main/releases"]}""")
        val host = MountHost(newer)
        assertThrows(IllegalStateException::class.java) { saveMosaicoMount(host, original, "", initial, changed) }
        assertEquals(newer, host.mount)

        host.mount = original.copy(optionsJson = """{"include_channels":["#main/news"],"exclude_channels":["#MAIN/PRIVATE"]}""")
        assertThrows(IllegalStateException::class.java) { saveMosaicoMount(host, original, "", initial, changed) }

        host.mount = null
        assertThrows(IllegalStateException::class.java) { saveMosaicoMount(host, original, "", initial, changed) }
        assertNull(host.mount)
        assertEquals(0, host.creations)
        assertEquals(0, host.edits)
    }

    @Test
    fun aChangeDuringTheCheckedWriteDoesNotFallBackToCreatingAMount() {
        val original = PluginMountBinding("agents", MOSAICO_PLUGIN_ID, "/agents")
        val host = MountHost(original)
        val newer = original.copy(optionsJson = """{"future":true}""")
        host.beforeUpdate = { host.mount = newer }
        val initial = draft(original)
        val changed = initial.withSelection(MosaicoMountFilter.EXCLUDE_CHANNELS, listOf("#main/private"))

        val failure = assertThrows(IllegalStateException::class.java) {
            saveMosaicoMount(host, original, "", initial, changed)
        }

        assertEquals("Mount changed after the draft was patched.", failure.message)
        assertEquals(newer, host.mount)
        assertEquals(0, host.creations)
        assertEquals(0, host.edits)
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
    fun createsOnlyAtAnAvailablePath() {
        val host = MountHost().apply { pathTaken = true }
        assertThrows(IllegalStateException::class.java) {
            saveMosaicoMount(host, null, "/mosaico", MosaicoMountDraft(), MosaicoMountDraft())
        }
        assertEquals(0, host.creations)

        host.pathTaken = false
        host.canonicalPath = "/projects/agents"
        val rawPath = " /projects/agents/ "
        saveMosaicoMount(host, null, rawPath, MosaicoMountDraft(), MosaicoMountDraft())
        assertEquals(rawPath, host.requestedPath)
        assertEquals("/projects/agents", host.mount!!.mountPath)
        assertNull(host.mount!!.pattern)
        assertEquals(1, host.creations)
        assertEquals(0, host.edits)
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
