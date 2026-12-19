package io.f7z.spiti.plugin.mosaico

import io.f7z.spiti.pluginkit.InMemoryPlainStorage
import io.f7z.spiti.pluginkit.InMemorySecretStorage
import io.f7z.spiti.pluginkit.PluginHostContext
import io.f7z.spiti.pluginkit.SpitiLocalStore
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.TestScope
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test

class MosaicoUIPluginTests {
    @Test
    fun decodesChannelWithStructuredQuestions() {
        val json = """
            {
              "channel": "#household",
              "group_id": "grp-1",
              "cursor": "c-1",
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
        assertEquals(1, payload.messages.size)
        assertEquals(1, payload.messages[0].questions.size)
        assertEquals(MosaicoQuestionKind.SINGLE_CHOICE, payload.messages[0].questions[0].kind)
        assertEquals(2, payload.messages[0].questions[0].options.size)
    }

    @Test
    fun computedMetadataMapsSessionPropertiesToUnansweredQuestions() {
        val snapshot = MosaicoSessionPropertiesSnapshot(
            revision = "rev-2",
            sessions = mapOf(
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
            snapshot = snapshot,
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
        assertTrue(json.contains("wss://relay.mosaico.example"))
        assertTrue(json.contains("user_nsec"))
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
