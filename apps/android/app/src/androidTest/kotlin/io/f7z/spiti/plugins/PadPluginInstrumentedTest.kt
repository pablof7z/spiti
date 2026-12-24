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
                assertTrue("Expected pad create ok", created.ok)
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
                assertTrue(listed.ok)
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
                assertTrue(replied.ok)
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
                assertTrue(afterReopen.ok)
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
                assertTrue(deleted.ok)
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
}
