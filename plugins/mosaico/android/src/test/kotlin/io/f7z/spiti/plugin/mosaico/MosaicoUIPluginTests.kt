package io.f7z.spiti.plugin.mosaico

import io.f7z.spiti.extensionpoints.ExtensionHost
import io.f7z.spiti.extensionpoints.PluginMountBinding
import io.f7z.spiti.extensionpoints.PluginMountPoint
import io.f7z.spiti.extensionpoints.SpitiLocalStore
import io.f7z.spiti.extensionpoints.SpitiServices
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.emptyFlow
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test

class MosaicoUIPluginTests {
    @Test
    fun syncLocalConfigPushesNostrRelayAndNsecToTypedClient() {
        val store = SpitiLocalStore()
        store.set("wss://relay.example", SpitiLocalStore.Keys.NOSTR_RELAY)
        store.setSecret("nsec1test", SpitiLocalStore.Keys.NOSTR_NSEC)

        var capturedRelay: String? = null
        var capturedNsec: String? = null
        val client = object : MosaicoBackendClient {
            override fun updateLocalConfig(relay: String?, nsec: String?) {
                capturedRelay = relay
                capturedNsec = nsec
            }
            override suspend fun loadCatalog(relay: String?) = MosaicoCatalog()
            override suspend fun editMountFilters(filters: MosaicoMountFiltersInput, catalog: MosaicoCatalog, edit: MosaicoMountFilterEdit?) =
                MosaicoMountFilterState(emptyMap(), emptyMap())
            override suspend fun saveMountOptions(expectedGroupId: String, original: PluginMountBinding?, path: String?, draft: MosaicoMountDraft) =
                PluginMountBinding("m1", MOSAICO_PLUGIN_ID, path)
            override suspend fun readRoster(logicalPath: String) = MosaicoRosterPayload()
            override suspend fun readSession(logicalPath: String) = MosaicoSessionPayload()
            override suspend fun readChannelMounted(logicalPath: String) = MosaicoChannelPayload()
            override suspend fun sendSessionReply(logicalPath: String, target: String, message: String) = null
            override suspend fun answerSessionQuestion(logicalPath: String, questionEventId: String, answers: List<MosaicoQuestionAnswer>) = null
            override suspend fun sendChannelReplyMounted(logicalPath: String, target: String, message: String) = null
            override suspend fun answerChannelQuestionMounted(logicalPath: String, questionEventId: String, answers: List<MosaicoQuestionAnswer>) = null
            override suspend fun sessionPropertiesDelta(handles: List<String>, sinceRevision: Long, relay: String?) = MosaicoSessionPropertiesDelta()
            override fun subscribeRoster(): Flow<ULong> = emptyFlow()
            override fun subscribeVirtualPath(logicalPath: String): Flow<ULong> = emptyFlow()
        }
        val services = object : SpitiServices {
            override val localStore: SpitiLocalStore = store
        }
        val host = ExtensionHost(services)
        host.register(MosaicoModule(makeClient = { client }))
        host.notifyWorkspaceAttached()

        assertEquals("wss://relay.example", capturedRelay)
        assertEquals("nsec1test", capturedNsec)
        assertTrue("mosaico" in host.editor.registeredFenceLanguages)
        assertNotNull(host.virtualMounts.makeResourceView("mosaico.channel", "/mosaico/channels/general"))
        assertNotNull(host.virtualMounts.makeResourceView("mosaico.session", "/mosaico/sessions/builder"))
        assertNotNull(host.virtualMounts.makeResourceView("mosaico.roster", "/mosaico/roster"))
    }

    @Test
    fun metadataFieldsByLogicalPathProjectsCompleteSessionQuestionStates() {
        val bindings = listOf("/notes/a" to "@Builder", "/notes/b" to "tester", "/notes/c" to "incomplete")
        val sessions = mapOf(
            "builder" to MosaicoSessionPropertyState(unansweredQuestions = true, unansweredCount = 1, complete = true),
            "tester" to MosaicoSessionPropertyState(unansweredQuestions = false, unansweredCount = 0, complete = true),
            "incomplete" to MosaicoSessionPropertyState(unansweredQuestions = true, unansweredCount = 1, complete = false),
        )
        val projected = MosaicoUIPlugin.metadataFieldsByLogicalPath(bindings, sessions)
        assertEquals("true", projected["/notes/a"]?.single()?.value)
        assertEquals("false", projected["/notes/b"]?.single()?.value)
        assertTrue("/notes/c" !in projected)
    }

    @Test
    fun launcherCommandsIncludeOpenRosterWhenMountExists() {
        val services = object : SpitiServices {
            override fun mountPoints(pluginId: String): List<PluginMountPoint> = listOf(
                PluginMountPoint("m-1", "/mosaico", "/", "mosaico", MOSAICO_PLUGIN_ID, true),
            )
        }
        val plugin = MosaicoUIPlugin(services = services)
        val commands = plugin.launcherCommands()
        assertEquals(listOf("open-roster", "mount-view"), commands.map { it.id })
    }
}
