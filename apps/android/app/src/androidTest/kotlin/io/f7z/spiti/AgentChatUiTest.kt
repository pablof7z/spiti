package io.f7z.spiti

import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.assertIsEnabled
import androidx.compose.ui.test.assertIsNotEnabled
import androidx.compose.ui.test.assertIsOff
import androidx.compose.ui.test.assertIsOn
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.onAllNodesWithTag
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performTextInput
import androidx.compose.ui.test.performTextReplacement
import androidx.datastore.preferences.core.PreferenceDataStoreFactory
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import io.f7z.spiti.domain.agent.AgentActivityItem
import io.f7z.spiti.domain.agent.AgentAuthSigner
import io.f7z.spiti.domain.agent.AgentAuthSigning
import io.f7z.spiti.domain.agent.AgentClientError
import io.f7z.spiti.domain.agent.AgentSendResult
import io.f7z.spiti.domain.agent.AgentServerStatus
import io.f7z.spiti.domain.agent.AgentSessionDetail
import io.f7z.spiti.domain.agent.AgentSessionStatus
import io.f7z.spiti.domain.agent.AgentSessionSummary
import io.f7z.spiti.domain.agent.AgentStopResult
import io.f7z.spiti.domain.agent.AgentStreamEvent
import io.f7z.spiti.domain.agent.AgentTranscriptItem
import io.f7z.spiti.domain.agent.AgentTurnStatus
import io.f7z.spiti.state.AgentBackend
import io.f7z.spiti.state.AgentPreferenceKeys
import io.f7z.spiti.state.AgentStore
import io.f7z.spiti.state.DataStoreAgentPreferences
import io.f7z.spiti.state.OkHttpAgentClient
import io.f7z.spiti.ui.agent.AgentChatScreen
import io.f7z.spiti.ui.agent.AgentGroupSettingsSection
import io.f7z.spiti.ui.agent.AgentSessionsScreen
import io.f7z.spiti.ui.theme.SpitiTheme
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.consumeAsFlow
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.flow
import kotlinx.coroutines.runBlocking
import okhttp3.Interceptor
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Protocol
import okhttp3.Response
import okhttp3.ResponseBody.Companion.toResponseBody
import okio.Buffer
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File
import java.io.IOException
import java.nio.charset.StandardCharsets
import java.util.UUID

@RunWith(AndroidJUnit4::class)
class AgentChatUiTest {

    @get:Rule
    val composeRule = createComposeRule()

    private val testDirs = mutableListOf<File>()
    private val testScopes = mutableListOf<CoroutineScope>()

    @After
    fun tearDown() {
        testScopes.forEach { it.cancel() }
        testDirs.forEach { it.deleteRecursively() }
    }

    private fun newTestDataStore(): Pair<DataStoreAgentPreferences, androidx.datastore.core.DataStore<androidx.datastore.preferences.core.Preferences>> {
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val dir = File(context.cacheDir, "agent-test-${UUID.randomUUID()}").apply { mkdirs() }
        testDirs.add(dir)
        val dsScope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
        testScopes.add(dsScope)
        val ds = PreferenceDataStoreFactory.create(
            scope = dsScope,
            produceFile = { File(dir, "agent_prefs.preferences_pb") },
        )
        return DataStoreAgentPreferences(ds) to ds
    }

    @Test
    fun dataStorePreferencesUseLowercasePerGroupKeysAndRetiredUrlFallback(): Unit = runBlocking {
        val (prefs, ds) = newTestDataStore()
        val upperGroup = "11111111-2222-3333-4444-555555555555".uppercase()
        val lowerGroup = upperGroup.lowercase()

        assertTrue(prefs.isEnabled(upperGroup))
        assertEquals(AgentAuthSigning.DEFAULT_BASE_URL, prefs.endpointUrl(upperGroup))

        prefs.setEnabled(upperGroup, false)
        assertFalse(prefs.isEnabled(lowerGroup))
        val snapshot = ds.data.first()
        assertEquals(true, snapshot[AgentPreferenceKeys.disabledKey(lowerGroup)])
        assertEquals("spiti-agent-disabled-$lowerGroup", AgentPreferenceKeys.disabledKey(upperGroup).name)

        prefs.setEndpointUrl(upperGroup, "https://agent.f7z.io/")
        assertEquals(AgentAuthSigning.DEFAULT_BASE_URL, prefs.endpointUrl(lowerGroup))

        prefs.setEndpointUrl(upperGroup, "https://custom.notes.test/agent/")
        assertEquals("https://custom.notes.test/agent", prefs.endpointUrl(lowerGroup))
        assertEquals(
            "https://custom.notes.test/agent",
            ds.data.first()[AgentPreferenceKeys.endpointKey(lowerGroup)],
        )

        prefs.setEndpointUrl(upperGroup, "   ")
        assertEquals(AgentAuthSigning.DEFAULT_BASE_URL, prefs.endpointUrl(lowerGroup))
        assertNull(ds.data.first()[AgentPreferenceKeys.endpointKey(lowerGroup)])
    }

    @Test
    fun okHttpClientSignsCanonicalV1PathRedactsLogsReplaysLastEventIdAndHandles423Paused(): Unit = runBlocking {
        val groupId = "550e8400-e293-41d4-a716-446655440000"
        val sessionId = "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee"
        val secretPrompt = "SECRET_PROMPT_DO_NOT_LOG_123"
        val secretDelta = "SECRET_DELTA_TEXT_456"

        val signedPayloads = mutableListOf<String>()
        val fakeSigner = object : AgentAuthSigner {
            override val endpointId: String = "79b5562e8fe654f94078b112e8a98ba7901f853ae695bed7e0e3910bad049664"
            override fun sign(payload: ByteArray): ByteArray {
                signedPayloads.add(String(payload, StandardCharsets.UTF_8))
                return ByteArray(64) { i -> (payload.size + i).toByte() }
            }
        }

        val logs = mutableListOf<String>()
        val capturedRequestHeaders = mutableListOf<Map<String, String>>()
        val capturedClientMessageIds = mutableListOf<String>()
        val capturedLastEventIds = mutableListOf<String?>()
        var failFirstSendWithIo = true
        var forcePaused = false
        var streamAttempt = 0

        val mockTransport = Interceptor { chain ->
            val req = chain.request()
            val path = req.url.encodedPath
            val headerMap = (0 until req.headers.size).associate { idx ->
                req.headers.name(idx) to req.headers.value(idx)
            }
            capturedRequestHeaders.add(headerMap)

            val bodyText = req.body?.let { body ->
                val buf = Buffer()
                body.writeTo(buf)
                buf.readUtf8()
            }.orEmpty()

            fun jsonResponse(code: Int, json: String): Response = Response.Builder()
                .request(req)
                .protocol(Protocol.HTTP_1_1)
                .code(code)
                .message("OK")
                .body(json.toResponseBody("application/json; charset=utf-8".toMediaType()))
                .build()

            when {
                req.method == "GET" && path == "/agent/v1/groups/$groupId/status" -> {
                    jsonResponse(
                        200,
                        """{"group_id":"$groupId","available":true,"paused":$forcePaused,"member_id":"m1","member_name":"Pablo"}""",
                    )
                }
                req.method == "GET" && path == "/agent/v1/groups/$groupId/sessions" -> {
                    jsonResponse(200, """{"sessions":[]}""")
                }
                req.method == "POST" && path == "/agent/v1/groups/$groupId/sessions" -> {
                    jsonResponse(
                        201,
                        """{"id":"$sessionId","group_id":"$groupId","title":"New session","status":"idle","source_channels":["app"],"created_at_ms":1000,"updated_at_ms":1000}""",
                    )
                }
                req.method == "POST" && path == "/agent/v1/groups/$groupId/sessions/$sessionId/messages" -> {
                    val match = Regex(""""client_message_id"\s*:\s*"([^"]+)"""").find(bodyText)
                    match?.groupValues?.get(1)?.let { capturedClientMessageIds.add(it) }
                    if (forcePaused) {
                        jsonResponse(423, """{"error":"agent_paused","message":"Household agent is paused."}""")
                    } else if (failFirstSendWithIo) {
                        failFirstSendWithIo = false
                        throw IOException("Simulated drop")
                    } else {
                        jsonResponse(
                            202,
                            """{"turn_id":"turn-1","status":"streaming","session_id":"$sessionId","deduplicated":false}""",
                        )
                    }
                }
                req.method == "GET" && path == "/agent/v1/groups/$groupId/sessions/$sessionId/stream" -> {
                    streamAttempt++
                    capturedLastEventIds.add(req.header("Last-Event-ID"))
                    val sse = if (streamAttempt == 1) {
                        buildString {
                            append(": keepalive\n\n")
                            append("id: 1\nevent: turn_started\ndata: {\"turn_id\":\"turn-1\"}\n\n")
                            append("id: 2\nevent: text_delta\ndata: {\"turn_id\":\"turn-1\",\"delta\":\"$secretDelta \"}\n\n")
                        }
                    } else {
                        buildString {
                            append("id: 3\nevent: note_link\ndata: {\"turn_id\":\"turn-1\",\"path\":\"projects/kitchen.md\",\"action\":\"edited\"}\n\n")
                            append("id: 4\nevent: turn_completed\ndata: {\"turn_id\":\"turn-1\",\"title\":\"Kitchen Plan\",\"edited_paths\":[\"projects/kitchen.md\"]}\n\n")
                        }
                    }
                    Response.Builder()
                        .request(req)
                        .protocol(Protocol.HTTP_1_1)
                        .code(200)
                        .message("OK")
                        .body(sse.toResponseBody("text/event-stream; charset=utf-8".toMediaType()))
                        .build()
                }
                else -> jsonResponse(404, """{"error":"not_found"}""")
            }
        }

        val okClient = OkHttpClient.Builder().addInterceptor(mockTransport).build()
        val backend = OkHttpAgentClient(
            baseUrl = "https://notes.f7z.io/agent",
            signer = fakeSigner,
            okHttpClient = okClient,
            diagnosticLogger = { logs.add(it) },
        )

        val (prefs, _) = newTestDataStore()
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val cacheRoot = File(context.filesDir, "spiti/groups/$groupId").also { testDirs.add(it) }

        val storeScope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
        testScopes.add(storeScope)
        val store = AgentStore(
            context = context,
            preferences = prefs,
            scope = storeScope,
        )
        store.configureWithCustomBackend(
            groupId = groupId,
            backend = backend,
            cacheDirectory = cacheRoot,
            endpointUrl = "https://notes.f7z.io/agent",
        )
        store.refreshSessions()

        // First send hits simulated IOException -> preserves client_message_id and keeps message retryable
        val firstSessionId = store.sendPrompt(secretPrompt, null)
        assertEquals(sessionId, firstSessionId)
        assertTrue(store.uiState.value.isOffline)
        assertEquals(1, capturedClientMessageIds.size)

        // Second send with same prompt reuses the exact client_message_id and completes SSE via Last-Event-ID reconnect
        val retriedId = store.sendPrompt(secretPrompt, firstSessionId)
        assertEquals(sessionId, retriedId)
        assertEquals(2, capturedClientMessageIds.size)
        assertEquals(capturedClientMessageIds[0], capturedClientMessageIds[1])

        // Wait for reconnect stream + cache persistence
        val deadline = System.currentTimeMillis() + 5_000
        while (System.currentTimeMillis() < deadline) {
            val transcript = store.uiState.value.transcripts[sessionId].orEmpty()
            val assistant = transcript.firstOrNull { it.role == AgentTranscriptItem.Role.ASSISTANT }
            if (assistant?.status == AgentTurnStatus.COMPLETED) break
            kotlinx.coroutines.delay(50)
        }

        val finalTranscript = store.uiState.value.transcripts[sessionId].orEmpty()
        val assistantMsg = finalTranscript.first { it.role == AgentTranscriptItem.Role.ASSISTANT }
        assertEquals(AgentTurnStatus.COMPLETED, assistantMsg.status)
        assertEquals("$secretDelta ", assistantMsg.text)
        assertEquals(listOf("projects/kitchen.md"), assistantMsg.editedPaths)
        assertEquals(listOf(null, "2"), capturedLastEventIds)

        // Verify canonical signing stripped `/agent` and signed `/v1/groups/...`
        assertTrue(signedPayloads.isNotEmpty())
        assertTrue(signedPayloads.all { payload ->
            val routeLine = payload.split('\n')[2]
            routeLine.startsWith("/v1/groups/") && !routeLine.contains("/agent/")
        })

        // Verify diagnostic logs redacted X-Spiti-Signature and never leaked prompt or text_delta
        assertTrue(logs.isNotEmpty())
        val rawSignatures = capturedRequestHeaders.mapNotNull { it["X-Spiti-Signature"] }
        assertTrue(rawSignatures.isNotEmpty())
        for (line in logs) {
            assertFalse("Signature leaked in log", rawSignatures.any { line.contains(it) })
            assertTrue("Expected redacted signature marker", line.contains("[REDACTED]"))
            assertFalse("Prompt leaked in log", line.contains(secretPrompt))
            assertFalse("text_delta leaked in log", line.contains(secretDelta))
        }

        // Verify offline transcript cache was written under context.filesDir/spiti/groups/<id>/agent-cache/
        val cacheFile = File(cacheRoot, "agent-cache/agent-cache.json")
        val cacheDeadline = System.currentTimeMillis() + 3_000
        while (!cacheFile.exists() && System.currentTimeMillis() < cacheDeadline) {
            kotlinx.coroutines.delay(50)
        }
        assertTrue("Expected cache file at ${cacheFile.absolutePath}", cacheFile.exists())

        // Verify 423 paused handling
        forcePaused = true
        store.sendPrompt("Another question", sessionId)
        assertTrue(store.uiState.value.isPaused)
        assertEquals(AgentClientError.Paused.userMessage, store.uiState.value.sendErrorMessage)
    }

    @Test
    fun sessionsListDisplaysBadgesStatusAndSupportsRenameAndDelete(): Unit = runBlocking {
        val groupId = "22222222-3333-4444-5555-666666666666"
        val (prefs, _) = newTestDataStore()
        val fakeBackend = FakeAgentBackend(
            initialSessions = listOf(
                AgentSessionSummary(
                    id = "s-running",
                    groupId = groupId,
                    title = "Crete Ferry Plan",
                    status = AgentSessionStatus.RUNNING,
                    lastMessagePreview = "Checking schedules",
                    sourceChannels = listOf("telegram", "app"),
                    createdAtMs = 1_000L,
                    updatedAtMs = System.currentTimeMillis(),
                ),
                AgentSessionSummary(
                    id = "s-idle",
                    groupId = groupId,
                    title = "Pantry Inventory",
                    status = AgentSessionStatus.IDLE,
                    lastMessagePreview = "Added olive oil",
                    sourceChannels = listOf("app"),
                    createdAtMs = 900L,
                    updatedAtMs = System.currentTimeMillis() - 120_000L,
                ),
            )
        )

        val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
        testScopes.add(scope)
        val store = AgentStore(preferences = prefs, scope = scope)
        store.configureWithCustomBackend(groupId = groupId, backend = fakeBackend)

        composeRule.setContent {
            SpitiTheme {
                AgentSessionsScreen(
                    agentStore = store,
                    groupName = "Casa Athens",
                    onOpenNote = {},
                )
            }
        }

        composeRule.waitUntil(5_000) {
            composeRule.onAllNodesWithTag("agent-session-row-s-running").fetchSemanticsNodes().isNotEmpty()
        }

        composeRule.onNodeWithText("Crete Ferry Plan").assertIsDisplayed()
        composeRule.onNodeWithText("Running").assertIsDisplayed()
        composeRule.onNodeWithText("Telegram").assertIsDisplayed()
        composeRule.onNodeWithText("Pantry Inventory").assertIsDisplayed()
        composeRule.onNodeWithText("Idle").assertIsDisplayed()

        // Rename idle session
        composeRule.onNodeWithTag("agent-session-menu-s-idle").performClick()
        composeRule.onNodeWithTag("agent-session-rename-s-idle").performClick()
        composeRule.onNodeWithTag("agent-rename-input").performTextReplacement("Kitchen Pantry")
        composeRule.onNodeWithTag("agent-rename-save").performClick()

        composeRule.waitUntil(5_000) {
            composeRule.onAllNodesWithText("Kitchen Pantry").fetchSemanticsNodes().isNotEmpty()
        }

        // Delete session
        composeRule.onNodeWithTag("agent-session-menu-s-idle").performClick()
        composeRule.onNodeWithTag("agent-session-delete-s-idle").performClick()

        composeRule.waitUntil(5_000) {
            composeRule.onAllNodesWithTag("agent-session-row-s-idle").fetchSemanticsNodes().isEmpty()
        }
    }

    @Test
    fun streamingChatRendersActivityDeltasNoteLinkChipAndHandlesPausedBanner(): Unit = runBlocking {
        val groupId = "33333333-4444-5555-6666-777777777777"
        val (prefs, _) = newTestDataStore()
        val fakeBackend = FakeAgentBackend()

        val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
        testScopes.add(scope)
        val store = AgentStore(preferences = prefs, scope = scope)
        store.configureWithCustomBackend(groupId = groupId, backend = fakeBackend)
        store.refreshSessions()

        val openedNotes = mutableListOf<String>()

        composeRule.setContent {
            SpitiTheme {
                AgentChatScreen(
                    agentStore = store,
                    initialSessionId = null,
                    onOpenNote = { path -> openedNotes.add(path) },
                )
            }
        }

        composeRule.onNodeWithTag("agent-composer-field").performTextInput("Plan kitchen renovation")
        composeRule.onNodeWithTag("agent-send-button").performClick()

        // Wait until stream is active and Stop button is shown
        composeRule.waitUntil(5_000) {
            composeRule.onAllNodesWithTag("agent-stop-button").fetchSemanticsNodes().isNotEmpty()
        }
        composeRule.onNodeWithTag("agent-stop-button").assertIsDisplayed()

        // Emit live activity and text_delta
        fakeBackend.emitStreamEvent(
            AgentStreamEvent.TurnStarted(seq = 1, turnId = "turn-1")
        )
        fakeBackend.emitStreamEvent(
            AgentStreamEvent.Activity(
                seq = 2,
                turnId = "turn-1",
                item = AgentActivityItem(
                    id = "act-1",
                    kind = AgentActivityItem.Kind.READING_NOTE,
                    label = "Reading projects/kitchen.md",
                    notePath = "projects/kitchen.md",
                    state = AgentActivityItem.State.RUNNING,
                ),
            )
        )
        fakeBackend.emitStreamEvent(
            AgentStreamEvent.TextDelta(seq = 3, turnId = "turn-1", delta = "Updated checklist in projects/kitchen.md.")
        )

        composeRule.waitUntil(5_000) {
            composeRule.onAllNodesWithText("Reading projects/kitchen.md").fetchSemanticsNodes().isNotEmpty()
        }
        composeRule.onNodeWithTag("agent-activity-act-1").assertIsDisplayed()
        composeRule.onNodeWithText("Updated checklist in projects/kitchen.md.", substring = true).assertIsDisplayed()

        // Emit note_link and turn_completed -> chip becomes tappable and Stop reverts to Send
        fakeBackend.emitStreamEvent(
            AgentStreamEvent.NoteLink(seq = 4, turnId = "turn-1", path = "projects/kitchen.md", action = "edited")
        )
        fakeBackend.emitStreamEvent(
            AgentStreamEvent.TurnCompleted(
                seq = 5,
                turnId = "turn-1",
                title = "Kitchen Plan",
                editedPaths = listOf("projects/kitchen.md"),
            )
        )

        composeRule.waitUntil(5_000) {
            composeRule.onAllNodesWithTag("agent-note-chip-projects/kitchen.md").fetchSemanticsNodes().isNotEmpty()
        }
        composeRule.onNodeWithTag("agent-note-chip-projects/kitchen.md").performClick()
        assertEquals(listOf("projects/kitchen.md"), openedNotes)

        // Trigger 423 paused on next prompt -> paused banner appears and composer disables
        fakeBackend.paused = true
        composeRule.onNodeWithTag("agent-composer-field").performTextInput("Follow up")
        composeRule.onNodeWithTag("agent-send-button").performClick()

        composeRule.waitUntil(5_000) {
            composeRule.onAllNodesWithTag("agent-chat-paused-banner").fetchSemanticsNodes().isNotEmpty()
        }
        composeRule.onNodeWithTag("agent-chat-paused-banner").assertIsDisplayed()
        composeRule.onNodeWithTag("agent-composer-field").assertIsNotEnabled()
    }

    @Test
    fun groupSettingsToggleAndCustomEndpointPersistInDataStore(): Unit = runBlocking {
        val groupId = "44444444-5555-6666-7777-888888888888"
        val (prefs, _) = newTestDataStore()
        val fakeBackend = FakeAgentBackend()

        val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
        testScopes.add(scope)
        val store = AgentStore(preferences = prefs, scope = scope)
        store.configureWithCustomBackend(groupId = groupId, backend = fakeBackend)

        composeRule.setContent {
            SpitiTheme {
                AgentGroupSettingsSection(
                    agentStore = store,
                    groupId = groupId,
                    autoCheckOnAppear = false,
                )
            }
        }

        composeRule.waitUntil(5_000) {
            composeRule.onAllNodesWithTag("group-agent-enabled").fetchSemanticsNodes().isNotEmpty()
        }
        composeRule.onNodeWithTag("group-agent-enabled").assertIsOn()

        // Edit custom endpoint URL and save
        composeRule.onNodeWithTag("group-agent-endpoint-field").performTextReplacement("http://10.0.2.2:3420")
        composeRule.onNodeWithTag("group-agent-endpoint-save").performClick()

        composeRule.waitUntil(5_000) {
            runBlocking { prefs.endpointUrl(groupId) == "http://10.0.2.2:3420" }
        }
        assertEquals("http://10.0.2.2:3420", prefs.endpointUrl(groupId))

        // Reset back to default
        composeRule.onNodeWithTag("group-agent-endpoint-reset").performClick()
        composeRule.waitUntil(5_000) {
            runBlocking { prefs.endpointUrl(groupId) == AgentAuthSigning.DEFAULT_BASE_URL }
        }

        // Toggle per-group Agent off -> persists disabled preference and hides endpoint field
        composeRule.onNodeWithTag("group-agent-enabled").performClick()
        composeRule.waitUntil(5_000) {
            composeRule.onAllNodesWithTag("group-agent-endpoint-field").fetchSemanticsNodes().isEmpty()
        }
        composeRule.onNodeWithTag("group-agent-enabled").assertIsOff()
        assertFalse(prefs.isEnabled(groupId))

        // Toggle back on
        composeRule.onNodeWithTag("group-agent-enabled").performClick()
        composeRule.waitUntil(5_000) {
            composeRule.onAllNodesWithTag("group-agent-endpoint-field").fetchSemanticsNodes().isNotEmpty()
        }
        composeRule.onNodeWithTag("group-agent-enabled").assertIsOn()
        assertTrue(prefs.isEnabled(groupId))
    }

    private class FakeAgentBackend(
        initialSessions: List<AgentSessionSummary> = emptyList(),
    ) : AgentBackend {
        var paused: Boolean = false
        private val sessions = initialSessions.associateBy { it.id }.toMutableMap()
        private val transcripts = mutableMapOf<String, List<AgentTranscriptItem>>()
        private var streamChannel = Channel<AgentStreamEvent>(Channel.UNLIMITED)

        fun emitStreamEvent(event: AgentStreamEvent) {
            streamChannel.trySend(event)
            if (event is AgentStreamEvent.TurnCompleted ||
                event is AgentStreamEvent.TurnStopped ||
                event is AgentStreamEvent.TurnFailed
            ) {
                streamChannel.close()
            }
        }

        override suspend fun fetchStatus(groupId: String): AgentServerStatus =
            AgentServerStatus(
                groupId = groupId,
                available = true,
                paused = paused,
                memberId = "member-1",
                memberName = "Pablo",
            )

        override suspend fun listSessions(groupId: String): List<AgentSessionSummary> =
            sessions.values.sortedByDescending { it.updatedAtMs }

        override suspend fun createSession(groupId: String, title: String?): AgentSessionSummary {
            val id = UUID.randomUUID().toString()
            val now = System.currentTimeMillis()
            val created = AgentSessionSummary(
                id = id,
                groupId = groupId,
                title = title?.takeIf { it.isNotBlank() } ?: "New session",
                status = AgentSessionStatus.IDLE,
                sourceChannels = listOf("app"),
                createdAtMs = now,
                updatedAtMs = now,
            )
            sessions[id] = created
            return created
        }

        override suspend fun fetchSessionDetail(groupId: String, sessionId: String): AgentSessionDetail {
            val session = sessions[sessionId] ?: throw AgentClientError.ServerError(404, "Session not found.")
            return AgentSessionDetail(
                session = session,
                transcript = transcripts[sessionId].orEmpty(),
                lastEventSeq = 0,
            )
        }

        override suspend fun renameSession(
            groupId: String,
            sessionId: String,
            title: String,
        ): AgentSessionSummary {
            val existing = sessions[sessionId] ?: throw AgentClientError.ServerError(404, "Session not found.")
            val updated = existing.copy(title = title, updatedAtMs = System.currentTimeMillis())
            sessions[sessionId] = updated
            return updated
        }

        override suspend fun deleteSession(groupId: String, sessionId: String) {
            sessions.remove(sessionId)
            transcripts.remove(sessionId)
        }

        override suspend fun sendMessage(
            groupId: String,
            sessionId: String,
            clientMessageId: String,
            text: String,
            streamingBehavior: String?,
        ): AgentSendResult {
            if (paused) throw AgentClientError.Paused
            streamChannel = Channel(Channel.UNLIMITED)
            return AgentSendResult(
                turnId = "turn-1",
                status = AgentTurnStatus.STREAMING,
                sessionId = sessionId,
                deduplicated = false,
            )
        }

        override suspend fun stopTurn(groupId: String, sessionId: String): AgentStopResult {
            emitStreamEvent(AgentStreamEvent.TurnStopped(seq = 99, turnId = "turn-1"))
            return AgentStopResult(turnId = "turn-1", status = "stopped")
        }

        override fun streamEvents(
            groupId: String,
            sessionId: String,
            afterSeq: Int,
        ): Flow<AgentStreamEvent> = streamChannel.consumeAsFlow()
    }
}
