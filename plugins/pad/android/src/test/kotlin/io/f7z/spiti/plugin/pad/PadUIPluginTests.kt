package io.f7z.spiti.plugin.pad

import io.f7z.spiti.pluginkit.PluginEditorOverlay
import io.f7z.spiti.pluginkit.PluginEditorSelection
import io.f7z.spiti.pluginkit.PluginHostContext
import io.f7z.spiti.pluginkit.PluginNoteActionResult
import io.f7z.spiti.pluginkit.PluginNoteDataHost
import io.f7z.spiti.pluginkit.NoopPluginNoteDataHost
import io.f7z.spiti.pluginkit.NoopPluginEditorHost
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class PadUIPluginTests {
    @Test
    fun decodesPadThreadsAndDistinguishesHighlightsFromComments() {
        val json = """
            {
              "threads": [
                {
                  "id": "t-highlight-1",
                  "metadata": {},
                  "created_at_ms": 1700000000000,
                  "resolved_anchor": { "status": "resolved", "utf16_start": 4, "utf16_end": 12, "exact": "selected" },
                  "messages": []
                },
                {
                  "id": "t-comment-1",
                  "metadata": { "priority": "high" },
                  "created_at_ms": 1700000001000,
                  "resolved_anchor": { "status": "resolved", "utf16_start": 20, "utf16_end": 30, "exact": "paragraph" },
                  "messages": [
                    { "id": "m-1", "role": "human", "author": "Pablo", "body": "Tighten wording", "at_ms": 1700000001000 }
                  ]
                }
              ]
            }
        """.trimIndent()

        val threads = PadWireJson.decodeThreads(json)
        assertEquals(2, threads.size)
        assertTrue(threads[0].isHighlight)
        assertEquals("Add Comment", threads[0].commentAction)
        assertFalse(threads[1].isHighlight)
        assertEquals("Reply", threads[1].commentAction)
        assertEquals(listOf("priority" to "high"), threads[1].formattedMetadata())
    }

    @Test
    fun selectionActionsOfferHighlightAndCommentForRangeAndOnlyCommentForCaret() {
        val plugin = PadUIPlugin(scope = TestScope(StandardTestDispatcher()))
        val context = object : PluginHostContext {}

        val collapsedActions = plugin.editorSelectionActions(
            PluginEditorSelection("/notes/doc", 5, 5, ""),
            context,
        )
        assertEquals(listOf("Comment Here"), collapsedActions.map { it.title })

        val rangeActions = plugin.editorSelectionActions(
            PluginEditorSelection("/notes/doc", 5, 14, "important"),
            context,
        )
        assertEquals(listOf("Highlight", "Comment on Selection"), rangeActions.map { it.title })
    }

    @Test
    fun launcherCommandsUseUnqualifiedLocalActionIds() {
        val plugin = PadUIPlugin(scope = TestScope(StandardTestDispatcher()))
        val context = object : PluginHostContext {
            override val selectedLogicalPath: String = "/notes/doc"
        }
        val commands = plugin.launcherCommands(context)
        assertEquals(listOf("comment", "annotations"), commands.map { it.id })
    }

    @Test
    fun refreshThreadsPopulatesDecorationsWithoutBlocking() = runTest {
        val dispatcher = StandardTestDispatcher(testScheduler)
        val plugin = PadUIPlugin(scope = TestScope(dispatcher))
        var invalidatedPath: String? = null
        val payload = """
            {"threads":[{"id":"t-1","metadata":{},"created_at_ms":1,"resolved_anchor":{"status":"resolved","utf16_start":0,"utf16_end":5,"exact":"Hello"},"messages":[{"id":"m1","role":"human","author":"Alice","body":"Check","at_ms":1}]}]}
        """.trimIndent()

        val fakeNoteData: PluginNoteDataHost = object : NoopPluginNoteDataHost() {
            override suspend fun invokeNoteAction(
                logicalPath: String,
                pluginId: String,
                actionId: String,
                payloadJson: String,
                author: String,
                role: String,
            ): PluginNoteActionResult = PluginNoteActionResult(ok = true, payloadJson = payload)
        }
        val fakeEditor = object : NoopPluginEditorHost() {
            override fun invalidateDecorations(logicalPath: String) {
                invalidatedPath = logicalPath
            }
        }
        val context = object : PluginHostContext {
            override val noteData = fakeNoteData
            override val editor = fakeEditor
        }

        val loaded = plugin.refreshThreads("/README", context)
        assertEquals(1, loaded.size)
        assertEquals("/README", invalidatedPath)

        val decorations = plugin.editorDecorations("/README", context)
        assertEquals(1, decorations.size)
        assertEquals("t-1", decorations[0].id)
        assertEquals(0, decorations[0].utf16Start)
        assertEquals(5, decorations[0].utf16EndExclusive)
    }

    @Test
    fun perPathDocumentRevisionOnlyRefetchesChangedNote() = runTest {
        val dispatcher = StandardTestDispatcher(testScheduler)
        val plugin = PadUIPlugin(scope = TestScope(dispatcher))
        val revisions = mutableMapOf("/note-a" to 1, "/note-b" to 1)
        val fetchedPaths = mutableListOf<String>()
        val payload = """
            {"threads":[{"id":"t-1","metadata":{},"created_at_ms":1,"resolved_anchor":{"status":"resolved","utf16_start":0,"utf16_end":4,"exact":"Note"},"messages":[]}]}
        """.trimIndent()

        val fakeNoteData: PluginNoteDataHost = object : NoopPluginNoteDataHost() {
            override fun documentRevision(logicalPath: String): Int = revisions[logicalPath] ?: 0
            override suspend fun invokeNoteAction(
                logicalPath: String,
                pluginId: String,
                actionId: String,
                payloadJson: String,
                author: String,
                role: String,
            ): PluginNoteActionResult {
                fetchedPaths += logicalPath
                return PluginNoteActionResult(ok = true, payloadJson = payload)
            }
        }
        val context = object : PluginHostContext {
            override val noteData = fakeNoteData
        }

        plugin.refreshThreads("/note-a", context)
        plugin.refreshThreads("/note-b", context)
        assertEquals(listOf("/note-a", "/note-b"), fetchedPaths)

        revisions["/note-a"] = 2
        assertEquals(1, plugin.editorDecorations("/note-b", context).size)
        testScheduler.advanceUntilIdle()
        assertEquals(listOf("/note-a", "/note-b"), fetchedPaths)

        plugin.editorDecorations("/note-a", context)
        testScheduler.advanceUntilIdle()
        assertEquals(listOf("/note-a", "/note-b", "/note-a"), fetchedPaths)
    }
}
