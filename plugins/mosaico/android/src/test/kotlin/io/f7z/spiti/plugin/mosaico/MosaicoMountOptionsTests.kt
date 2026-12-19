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

    private fun draft(binding: PluginMountBinding): MosaicoMountDraft =
        MosaicoMountOptions.decode(binding.optionsJson).draft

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

        saveMosaicoMount(
            host, original, "/ignored",
            draft(original).toggle(MosaicoMountFilter.EXCLUDE_CHANNELS, "#A/private"),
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
        val changed = draft(original)
            .toggle(MosaicoMountFilter.INCLUDE_WORKSPACES, "ALPHA")
            .toggle(MosaicoMountFilter.INCLUDE_WORKSPACES, "BETA")
        saveMosaicoMount(host, original, "", changed)

        assertEquals(emptyList<String>(), draft(host.mount!!)[MosaicoMountFilter.INCLUDE_WORKSPACES])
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
        val changed = draft(original).toggle(MosaicoMountFilter.INCLUDE_CHANNELS, "#main/private")
        val newer = original.copy(optionsJson = """{"include_channels":["#main/releases"]}""")
        val host = MountHost(newer)
        assertThrows(IllegalStateException::class.java) { saveMosaicoMount(host, original, "", changed) }
        assertEquals(newer, host.mount)

        host.mount = original.copy(optionsJson = """{"include_channels":["#main/news"],"exclude_channels":["#MAIN/PRIVATE"]}""")
        assertThrows(IllegalStateException::class.java) { saveMosaicoMount(host, original, "", changed) }

        host.mount = null
        assertThrows(IllegalStateException::class.java) { saveMosaicoMount(host, original, "", changed) }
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
        val changed = draft(original).toggle(MosaicoMountFilter.EXCLUDE_CHANNELS, "#main/private")

        val failure = assertThrows(IllegalStateException::class.java) {
            saveMosaicoMount(host, original, "", changed)
        }

        assertEquals("Mount changed after the draft was patched.", failure.message)
        assertEquals(newer, host.mount)
        assertEquals(0, host.creations)
        assertEquals(0, host.edits)
    }

    @Test
    fun scopesChannelsAndMovesASelectionBetweenOppositeLists() {
        var edit = MosaicoMountDraft()
            .toggle(MosaicoMountFilter.INCLUDE_WORKSPACES, "Alpha")
            .toggle(MosaicoMountFilter.EXCLUDE_WORKSPACES, "Beta")
            .toggle(MosaicoMountFilter.EXCLUDE_CHANNELS, "#alpha/private")
            .toggle(MosaicoMountFilter.INCLUDE_CHANNELS, "#ALPHA/private")
        assertEquals(emptyList<String>(), edit[MosaicoMountFilter.EXCLUDE_CHANNELS])
        assertEquals(listOf("#ALPHA/private"), edit[MosaicoMountFilter.INCLUDE_CHANNELS])

        val catalog = MosaicoCatalog(
            channels = listOf(
                MosaicoCatalogChannel("#alpha/news", "alpha"),
                MosaicoCatalogChannel("#beta/news", "BETA"),
                MosaicoCatalogChannel("#gamma/news", "gamma"),
            ),
        )
        assertEquals(listOf("#alpha/news"), catalog.eligibleChannels(edit).map { it.path })
        edit = edit.toggle(MosaicoMountFilter.INCLUDE_WORKSPACES, "alpha")
        assertEquals(listOf("#alpha/news", "#gamma/news"), catalog.eligibleChannels(edit).map { it.path })
        assertEquals(listOf("#ALPHA/private"), edit[MosaicoMountFilter.INCLUDE_CHANNELS])
    }

    @Test
    fun createsOnlyAtAnAvailablePath() {
        val host = MountHost().apply { pathTaken = true }
        assertThrows(IllegalStateException::class.java) {
            saveMosaicoMount(host, null, "/mosaico", MosaicoMountDraft())
        }
        assertEquals(0, host.creations)

        host.pathTaken = false
        host.canonicalPath = "/projects/agents"
        val rawPath = " /projects/agents/ "
        saveMosaicoMount(host, null, rawPath, MosaicoMountDraft())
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
