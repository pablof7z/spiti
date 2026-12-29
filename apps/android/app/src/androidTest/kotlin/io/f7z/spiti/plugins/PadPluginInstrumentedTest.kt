package io.f7z.spiti.plugins

import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import io.f7z.spiti.plugin.pad.PadWireJson
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import uniffi.notes_peer.LocalNotes
import java.io.File
import java.util.UUID

@RunWith(AndroidJUnit4::class)
class PadPluginInstrumentedTest {

    @Test
    fun padCreateReplyReopenAndDeleteRoundTripOverLoroSidecar() {
        val ctx = InstrumentationRegistry.getInstrumentation().targetContext
        val dir = File(ctx.cacheDir, "pad-plugin-test-${UUID.randomUUID()}").apply { mkdirs() }
        val dbFile = File(dir, "workspace.sqlite")
        try {
            val peer = LocalNotes.open(dbFile.absolutePath)
            val threadId: String
            try {
                peer.createGroup("Pad Test", "Pablo", localFixture = true)
                peer.saveNote("draft.md", "# Draft\n\nThis sentence needs review.\n")

                // Create anchored comment
                val created = peer.invokePluginNoteAction(
                    logicalPath = "/draft",
                    pluginId = "pad",
                    actionId = "create",
                    payloadJson = """{"utf16_start":9,"utf16_end":22,"body":"Tighten this intro"}""",
                    author = "Pablo",
                    role = "human",
                    invocationContextJson = null,
                )
                assertTrue("Expected pad create didMutate", created.didMutate)

                val listed = peer.invokePluginNoteAction(
                    logicalPath = "/draft",
                    pluginId = "pad",
                    actionId = "list",
                    payloadJson = "{}",
                    author = "Pablo",
                    role = "human",
                    invocationContextJson = null,
                )
                val threads = PadWireJson.decodeThreads(listed.payloadJson)
                assertEquals(1, threads.size)
                threadId = threads[0].id
                assertEquals("Tighten this intro", threads[0].messages[0].body)

                // Reply to thread
                val replied = peer.invokePluginNoteAction(
                    logicalPath = "/draft",
                    pluginId = "pad",
                    actionId = "reply",
                    payloadJson = """{"thread_id":"$threadId","body":"Agreed, done."}""",
                    author = "Agent",
                    role = "agent",
                    invocationContextJson = null,
                )
                assertTrue("Expected pad reply didMutate", replied.didMutate)
            } finally {
                peer.close()
            }

            // Reopen from disk and verify persistence
            val reopened = LocalNotes.open(dbFile.absolutePath)
            try {
                val afterReopen = reopened.invokePluginNoteAction(
                    logicalPath = "/draft",
                    pluginId = "pad",
                    actionId = "list",
                    payloadJson = "{}",
                    author = "Pablo",
                    role = "human",
                    invocationContextJson = null,
                )
                val threads = PadWireJson.decodeThreads(afterReopen.payloadJson)
                assertEquals(1, threads.size)
                assertEquals(2, threads[0].messages.size)
                assertEquals("Agreed, done.", threads[0].messages[1].body)

                // Delete thread
                val deleted = reopened.invokePluginNoteAction(
                    logicalPath = "/draft",
                    pluginId = "pad",
                    actionId = "delete",
                    payloadJson = """{"thread_id":"$threadId"}""",
                    author = "Pablo",
                    role = "human",
                    invocationContextJson = null,
                )
                assertTrue("Expected pad delete didMutate", deleted.didMutate)
                val afterDelete = reopened.invokePluginNoteAction(
                    logicalPath = "/draft",
                    pluginId = "pad",
                    actionId = "list",
                    payloadJson = "{}",
                    author = "Pablo",
                    role = "human",
                    invocationContextJson = null,
                )
                assertTrue(PadWireJson.decodeThreads(afterDelete.payloadJson).isEmpty())
            } finally {
                reopened.close()
            }
        } finally {
            dir.deleteRecursively()
        }
    }
    @Test
    fun mixedReviewPreservesMarkdownForTheExistingAndroidConversation() {
        val ctx = InstrumentationRegistry.getInstrumentation().targetContext
        val dir = File(ctx.cacheDir, "pad-mixed-review-${UUID.randomUUID()}").apply { mkdirs() }
        val peer = LocalNotes.open(File(dir, "workspace.sqlite").absolutePath)
        try {
            peer.createGroup("Pad Review", "Reviewer", localFixture = true)
            peer.saveNote("draft.md", "# Draft\n\nSend the notice Tuesday.\n")
            fun action(id: String, payload: String = "{}") = peer.invokePluginNoteAction(
                logicalPath = "/draft",
                pluginId = "pad",
                actionId = id,
                payloadJson = payload,
                author = "Reviewer",
                role = "human",
                invocationContextJson = null,
            )

            action(
                "create",
                """{"utf16_start":9,"utf16_end":17,"body":"When should we send it?","question":{"options":[{"wording":"Tuesday"}]}}""",
            )
            action("create", """{"utf16_start":18,"utf16_end":24,"body":"Include the handoff."}""")
            val initial = PadWireJson.decodeThreads(action("list").payloadJson)
            val question = initial.single { it.messages.first().body == "When should we send it?" }
            val comment = initial.single { it.messages.first().body == "Include the handoff." }

            val saved = action(
                "send-review",
                """{"entries":[
                    {"thread_id":"${question.id}","body":"Tuesday\n\n- **Checklist** is ready.","answer":{"wording":"Tuesday"}},
                    {"thread_id":"${comment.id}","body":"I added the handoff."}
                ]}""",
            )
            assertTrue(saved.didMutate)
            val appleReview = PadWireJson.decodeThreads(action("list").payloadJson)
            assertEquals(
                listOf("When should we send it?", "Tuesday\n\n- **Checklist** is ready."),
                appleReview.single { it.id == question.id }.messages.map { it.body },
            )

            val androidReply = action(
                "reply",
                """{"thread_id":"${comment.id}","body":"I can send the notice."}""",
            )
            assertTrue(androidReply.didMutate)
            val final = PadWireJson.decodeThreads(action("list").payloadJson)
            assertEquals(
                listOf("Include the handoff.", "I added the handoff.", "I can send the notice."),
                final.single { it.id == comment.id }.messages.map { it.body },
            )
        } finally {
            peer.close()
            dir.deleteRecursively()
        }
    }

}
