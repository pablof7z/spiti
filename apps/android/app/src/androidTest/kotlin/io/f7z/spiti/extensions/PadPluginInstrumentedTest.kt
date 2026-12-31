package io.f7z.spiti.extensions

import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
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

                val padStore = peer.padStore()
                val created = padStore.createThread(
                    logicalPath = "/draft",
                    utf16Start = 9u,
                    utf16End = 22u,
                    body = "Tighten this intro",
                    author = "Pablo",
                    role = "human",
                )
                threadId = created.threadId

                val threads = padStore.listThreads("/draft", "Pablo", "human")
                assertEquals(1, threads.size)
                assertEquals("Tighten this intro", threads[0].messages[0].body)

                padStore.replyThread("/draft", threadId, "Agreed, done.", "Agent", "agent")
            } finally {
                peer.close()
            }

            val reopened = LocalNotes.open(dbFile.absolutePath)
            try {
                val padStore = reopened.padStore()
                val threads = padStore.listThreads("/draft", "Pablo", "human")
                assertEquals(1, threads.size)
                assertEquals(2, threads[0].messages.size)
                assertEquals("Agreed, done.", threads[0].messages[1].body)

                padStore.deleteThread("/draft", threadId, "Pablo", "human")
                assertTrue(padStore.listThreads("/draft", "Pablo", "human").isEmpty())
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
            val padStore = peer.padStore()
            val q = padStore.createQuestion(
                logicalPath = "/draft",
                utf16Start = 9u,
                utf16End = 17u,
                prompt = "When should we send it?",
                options = listOf("Tuesday"),
                author = "Reviewer",
                role = "human",
            )
            padStore.replyThread("/draft", q.threadId, "Tuesday works.", "Reviewer", "human")
            val threads = padStore.listThreads("/draft", "Reviewer", "human")
            assertEquals(1, threads.size)
            assertEquals(2, threads[0].messages.size)
        } finally {
            peer.close()
            dir.deleteRecursively()
        }
    }
}
