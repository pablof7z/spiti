package io.f7z.spiti.plugin.mosaico

import io.f7z.spiti.extensionpoints.PluginMountBinding
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.emptyFlow
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

private open class StubMosaicoBackendClient : MosaicoBackendClient {
    override fun updateLocalConfig(relay: String?, nsec: String?) {}
    override suspend fun loadCatalog(relay: String?): MosaicoCatalog = MosaicoCatalog()
    override suspend fun editMountFilters(
        filters: MosaicoMountFiltersInput,
        catalog: MosaicoCatalog,
        edit: MosaicoMountFilterEdit?,
    ): MosaicoMountFilterState = MosaicoMountFilterState(emptyMap(), emptyMap())
    override suspend fun saveMountOptions(
        expectedGroupId: String,
        original: PluginMountBinding?,
        path: String?,
        draft: MosaicoMountDraft,
    ): PluginMountBinding = original ?: PluginMountBinding("m-1", MOSAICO_PLUGIN_ID, path)
    override suspend fun readRoster(logicalPath: String): MosaicoRosterPayload = MosaicoRosterPayload()
    override suspend fun readSession(logicalPath: String): MosaicoSessionPayload = MosaicoSessionPayload()
    override suspend fun readChannelMounted(logicalPath: String): MosaicoChannelPayload = MosaicoChannelPayload()
    override suspend fun sendSessionReply(logicalPath: String, target: String, message: String): MosaicoSessionPayload? = null
    override suspend fun answerSessionQuestion(logicalPath: String, questionEventId: String, answers: List<MosaicoQuestionAnswer>): MosaicoSessionPayload? = null
    override suspend fun sendChannelReplyMounted(logicalPath: String, target: String, message: String): MosaicoChannelPayload? = null
    override suspend fun answerChannelQuestionMounted(logicalPath: String, questionEventId: String, answers: List<MosaicoQuestionAnswer>): MosaicoChannelPayload? = null
    override suspend fun sessionPropertiesDelta(handles: List<String>, sinceRevision: Long, relay: String?): MosaicoSessionPropertiesDelta = MosaicoSessionPropertiesDelta()
    override fun subscribeRoster(): Flow<ULong> = emptyFlow()
    override fun subscribeVirtualPath(logicalPath: String): Flow<ULong> = emptyFlow()
}

class MosaicoMountOptionsTests {
    @Test
    fun decodesViewIncludeStoppedRelayAndFilters() {
        val options = MosaicoMountOptions.decode(
            """{"view":"channels","include_stopped_sessions":true,"relay":"wss://relay.example","include_workspaces":["household"],"exclude_channels":["household/noise"]}""",
        )
        assertEquals("wss://relay.example", options.relay)
        assertEquals(listOf("household"), options.filterInput.includeWorkspaces)
        assertEquals(listOf("household/noise"), options.filterInput.excludeChannels)
        val draft = options.draft()
        assertEquals(MosaicoMountView.CHANNELS, draft.view)
        assertTrue(draft.includeStopped)
    }

    @Test
    fun saveMosaicoMountForwardsTypedDraftToBackendClient() = runTest {
        var savedGroup: String? = null
        var savedPath: String? = null
        var savedDraft: MosaicoMountDraft? = null
        val client = object : StubMosaicoBackendClient() {
            override suspend fun saveMountOptions(
                expectedGroupId: String,
                original: PluginMountBinding?,
                path: String?,
                draft: MosaicoMountDraft,
            ): PluginMountBinding {
                savedGroup = expectedGroupId
                savedPath = path
                savedDraft = draft
                return PluginMountBinding("m-new", MOSAICO_PLUGIN_ID, path)
            }
        }
        val draft = MosaicoMountDraft(
            view = MosaicoMountView.SESSIONS,
            includeStopped = true,
            selections = mapOf("include_workspaces" to listOf("spiti")),
        )
        val binding = saveMosaicoMount(client, original = null, enteredPath = "/mosaico", next = draft, expectedGroupId = "g-1")
        assertEquals("m-new", binding.id)
        assertEquals("g-1", savedGroup)
        assertEquals("/mosaico", savedPath)
        assertEquals(draft, savedDraft)
    }

    @Test
    fun editMountFiltersPassesStructuredFiltersAndEdit() = runTest {
        var capturedFilters: MosaicoMountFiltersInput? = null
        var capturedEdit: MosaicoMountFilterEdit? = null
        val client = object : StubMosaicoBackendClient() {
            override suspend fun editMountFilters(
                filters: MosaicoMountFiltersInput,
                catalog: MosaicoCatalog,
                edit: MosaicoMountFilterEdit?,
            ): MosaicoMountFilterState {
                capturedFilters = filters
                capturedEdit = edit
                return MosaicoMountFilterState(
                    selections = mapOf("include_workspaces" to listOf("household")),
                    rows = emptyMap(),
                )
            }
        }
        val catalog = MosaicoCatalog(workspaces = listOf("household"))
        val state = loadMosaicoMountFilters(
            client = client,
            filters = MosaicoMountFiltersInput(workspace = "household"),
            catalog = catalog,
            edit = MosaicoMountFilterEdit("include_workspaces", "household"),
        )
        assertEquals("household", capturedFilters?.workspace)
        assertEquals("household", capturedEdit?.value)
        assertEquals(listOf("household"), state.filterInput().includeWorkspaces)
        assertNull(state.filterInput().workspace)
    }
}
