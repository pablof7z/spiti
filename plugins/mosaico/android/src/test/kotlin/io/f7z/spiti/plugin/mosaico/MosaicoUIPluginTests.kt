package io.f7z.spiti.plugin.mosaico

import io.f7z.spiti.pluginkit.InMemoryPlainStorage
import io.f7z.spiti.pluginkit.InMemorySecretStorage
import io.f7z.spiti.pluginkit.PluginActionResult
import io.f7z.spiti.pluginkit.PluginHostContext
import io.f7z.spiti.pluginkit.SpitiLocalStore
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.runTest
import kotlinx.serialization.json.Json
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Test

class MosaicoUIPluginTests {
    @Test
    fun decodesChannelWithStructuredQuestions() {
        val json = """
            {
              "channel": "#household",
              "about": "Household work",
              "online_agents": [
                {"handle":"atlas","agent":"codex","state":"working","title":"Rollout","activity":"Checking build"}
              ],
              "messages": [
                {
                  "id": "evt-1",
                  "from": "@atlas",
                  "is_self": false,
                  "recipients": ["@pablo"],
                  "body": "Pick a rollout option",
                  "created_at": 1700000000,
                  "questions": [
                    {
                      "id": "q1",
                      "kind": "single_choice",
                      "short_title": "Rollout",
                      "title": "Which rollout?",
                      "options": [
                        { "id": "a", "title": "Staged" },
                        { "id": "b", "title": "All at once" }
                      ]
                    }
                  ]
                }
              ]
            }
        """.trimIndent()
        val payload = MosaicoWireJson.decodeChannel(json.toByteArray(Charsets.UTF_8))
        assertNotNull(payload)
        assertEquals("#household", payload!!.channel)
        assertEquals("atlas", payload.onlineAgents.single().handle)
        assertEquals(1, payload.messages.size)
        assertEquals(1, payload.messages[0].questions.size)
        assertEquals(MosaicoQuestionKind.SINGLE_CHOICE, payload.messages[0].questions[0].kind)
        assertEquals(2, payload.messages[0].questions[0].options.size)
    }

    @Test
    fun computedMetadataMapsSessionPropertiesToUnansweredQuestions() {
        val delta = MosaicoSessionPropertiesDelta(
            revision = 2L,
            fullSnapshot = true,
            changed = mapOf(
                "atlas-agy" to MosaicoSessionPropertyState(unansweredQuestions = true, unansweredCount = 1, complete = true),
                "idle-agy" to MosaicoSessionPropertyState(unansweredQuestions = false, unansweredCount = 0, complete = true),
                "pending-agy" to MosaicoSessionPropertyState(unansweredQuestions = null, unansweredCount = 0, complete = false),
            ),
        )
        val mapped = MosaicoUIPlugin.metadataFieldsByLogicalPath(
            bindings = listOf(
                "/projects/spiti/work/a" to "@Atlas-Agy",
                "/projects/spiti/work/b" to "idle-agy",
                "/projects/spiti/work/c" to "pending-agy",
            ),
            sessions = delta.changed,
        )
        assertEquals(2, mapped.size)
        assertEquals("true", mapped["/projects/spiti/work/a"]?.single()?.value)
        assertEquals("false", mapped["/projects/spiti/work/b"]?.single()?.value)
    }

    @Test
    fun buildsLocalConfigJsonFromSpitiLocalStore() {
        val localStore = SpitiLocalStore(InMemoryPlainStorage(), InMemorySecretStorage())
        localStore.set("wss://relay.mosaico.example", SpitiLocalStore.Keys.NOSTR_RELAY)
        localStore.setSecret("a".repeat(64), SpitiLocalStore.Keys.NOSTR_NSEC)
        val json = MosaicoUIPlugin.buildLocalConfigJson(localStore)
        val expected = """{"relay":"wss://relay.mosaico.example","nsec":"${"a".repeat(64)}"}"""
        assertEquals(Json.parseToJsonElement(expected), Json.parseToJsonElement(json))
    }

    @Test
    fun decodesProviderRosterAndSessionFields() {
        val roster = checkNotNull(MosaicoWireJson.decodeRoster(
            """
            {"workspace":"household","sessions":[{"handle":"atlas","state":"idle","title":"Android","activity":"Ready"}],
             "permanent_agents":[{"slug":"codex","harness":"codex","use_criteria":"Code review"}]}
            """.trimIndent().encodeToByteArray(),
        )).allEntries()
        assertEquals(listOf("atlas", "codex"), roster.map { it.handle })
        assertEquals(listOf("Android", "@codex"), roster.map { it.displayName })
        assertEquals(listOf("Ready", "Code review"), roster.map { it.status })
        assertEquals(listOf(false, true), roster.map { it.isPermanent })

        val session = checkNotNull(MosaicoWireJson.decodeSession(
            """{"handle":"atlas","title":"Android","activity":"Ready","host":"M1","state":"idle"}""".encodeToByteArray(),
        ))
        assertEquals("Android", session.title)
        assertEquals("Ready", session.activity)
    }

    @Test
    fun sendsProviderActionNamesAndPayloads() = runTest {
        val calls = mutableListOf<Triple<String, String, String>>()
        val context = object : PluginHostContext {
            override suspend fun invokeVirtualAction(
                logicalPath: String,
                actionId: String,
                payloadJson: String,
            ): PluginActionResult {
                calls += Triple(logicalPath, actionId, payloadJson)
                return PluginActionResult(ok = true)
            }
        }
        val channel = "/mosaico/channels/household"
        context.sendMosaicoMessage(channel, "atlas", "Ready")
        context.answerMosaicoQuestion(channel, "evt-1", listOf(MosaicoQuestionAnswer("q1", listOf("a"))))
        assertEquals(listOf(channel, channel), calls.map { it.first })
        assertEquals(listOf("send_to_session", "answer_question"), calls.map { it.second })
        assertEquals(
            Json.parseToJsonElement("""{"target":"atlas","message":"Ready"}"""),
            Json.parseToJsonElement(calls[0].third),
        )
        assertEquals(
            Json.parseToJsonElement("""{"question_event_id":"evt-1","answers":[{"question_id":"q1","values":["a"]}]}"""),
            Json.parseToJsonElement(calls[1].third),
        )
    }

    @Test
    fun handlesAllMosaicoResourceKindsAndSettingsEntry() {
        val plugin = MosaicoUIPlugin(scope = TestScope(StandardTestDispatcher()))
        val context = object : PluginHostContext {}
        assertNotNull(plugin.appSettingsEntry(context))
        assertNotNull(plugin.makeResourceView("mosaico.channel", "/mosaico/channels/household", context))
        assertNotNull(plugin.makeResourceView("mosaico.session", "/mosaico/sessions/atlas", context))
        assertNotNull(plugin.makeResourceView("mosaico.roster", "/mosaico/roster", context))
        assertNotNull(plugin.makeResourceView("mosaico.channels_index", "/mosaico/channels", context))
        assertNotNull(plugin.makeResourceView("mosaico.sessions_index", "/mosaico/sessions", context))
    }
}
