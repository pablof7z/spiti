package io.f7z.spiti.plugin.pad

import io.f7z.spiti.extensionpoints.NoopPluginEditorHost
import io.f7z.spiti.extensionpoints.NoopPluginNoteDataHost
import io.f7z.spiti.extensionpoints.PluginEditorSelection
import io.f7z.spiti.extensionpoints.PluginNoteDataHost
import io.f7z.spiti.extensionpoints.SpitiServices
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

private class FakePadStoreClient(
    private val onList: (String) -> List<PadThreadDto> = { emptyList() },
) : PadStoreClient {
    override suspend fun listThreads(logicalPath: String, author: String, role: String): List<PadThreadDto> =
        onList(logicalPath)

    override suspend fun createThread(
        logicalPath: String,
        utf16Start: Int,
        utf16End: Int,
        body: String?,
        author: String,
        role: String,
    ): String = "t-created"

    override suspend fun replyThread(
        logicalPath: String,
        threadId: String,
        body: String,
        author: String,
        role: String,
    ): PadThreadDto = PadThreadDto(
        id = threadId,
        resolvedAnchor = PadResolvedAnchorDto("resolved", 0, 1, "x"),
    )

    override suspend fun deleteThread(logicalPath: String, threadId: String, author: String, role: String) {}
}

class PadUIPluginTests {
    @Test
    fun distinguishesHighlightsFromComments() {
        val highlight = PadThreadDto(
            id = "t-highlight-1",
            createdAtMs = 1700000000000L,
            resolvedAnchor = PadResolvedAnchorDto("resolved", 4, 12, "selected"),
            messages = emptyList(),
        )
        val comment = PadThreadDto(
            id = "t-comment-1",
            metadata = mapOf("priority" to "high"),
            createdAtMs = 1700000001000L,
            resolvedAnchor = PadResolvedAnchorDto("resolved", 20, 30, "paragraph"),
            messages = listOf(PadMessageDto("m-1", "human", "Pablo", "Tighten wording", 1700000001000L)),
        )

        assertTrue(highlight.isHighlight)
        assertEquals("Add Comment", highlight.commentAction)
        assertFalse(comment.isHighlight)
        assertEquals("Reply", comment.commentAction)
        assertEquals(listOf("priority" to "high"), comment.formattedMetadata())
    }

    @Test
    fun selectionActionsOfferHighlightAndCommentForRangeAndOnlyCommentForCaret() {
        val context = object : SpitiServices {}
        val plugin = PadUIPlugin(services = context, scope = TestScope(StandardTestDispatcher()))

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
        val context = object : SpitiServices {
            override val selectedLogicalPath: String = "/notes/doc"
        }
        val plugin = PadUIPlugin(services = context, scope = TestScope(StandardTestDispatcher()))
        val commands = plugin.launcherCommands(context)
        assertEquals(listOf("comment", "annotations"), commands.map { it.id })
    }

    @Test
    fun refreshThreadsPopulatesDecorationsWithoutBlocking() = runTest {
        val dispatcher = StandardTestDispatcher(testScheduler)
        var invalidatedPath: String? = null
        val thread = PadThreadDto(
            id = "t-1",
            createdAtMs = 1L,
            resolvedAnchor = PadResolvedAnchorDto("resolved", 0, 5, "Hello"),
            messages = listOf(PadMessageDto("m1", "human", "Alice", "Check", 1L)),
        )
        val fakeEditor = object : NoopPluginEditorHost() {
            override fun invalidateDecorations(logicalPath: String) {
                invalidatedPath = logicalPath
            }
        }
        val context = object : SpitiServices {
            override val editor = fakeEditor
        }
        val plugin = PadUIPlugin(
            services = context,
            makeStore = { FakePadStoreClient { listOf(thread) } },
            scope = TestScope(dispatcher),
        )

        val loaded = plugin.refreshThreads("/home", context)
        assertEquals(1, loaded.size)
        assertEquals("/home", invalidatedPath)

        val decorations = plugin.editorDecorations("/home", context)
        assertEquals(1, decorations.size)
        assertEquals("t-1", decorations[0].id)
        assertEquals(0, decorations[0].utf16Start)
        assertEquals(5, decorations[0].utf16EndExclusive)
    }

    @Test
    fun perPathDocumentRevisionOnlyRefetchesChangedNote() = runTest {
        val dispatcher = StandardTestDispatcher(testScheduler)
        val revisions = mutableMapOf("/note-a" to 1, "/note-b" to 1)
        val fetchedPaths = mutableListOf<String>()
        val thread = PadThreadDto(
            id = "t-1",
            createdAtMs = 1L,
            resolvedAnchor = PadResolvedAnchorDto("resolved", 0, 4, "Note"),
        )
        val fakeNoteData: PluginNoteDataHost = object : NoopPluginNoteDataHost() {
            override fun documentRevision(logicalPath: String): Int = revisions[logicalPath] ?: 0
        }
        val context = object : SpitiServices {
            override val noteData = fakeNoteData
        }
        val plugin = PadUIPlugin(
            services = context,
            makeStore = {
                FakePadStoreClient { path ->
                    fetchedPaths += path
                    listOf(thread)
                }
            },
            scope = TestScope(dispatcher),
        )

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
