package io.f7z.spiti.domain

import io.f7z.spiti.domain.markdown.MarkdownBlocks
import io.f7z.spiti.domain.markdown.MarkdownFence
import io.f7z.spiti.domain.markdown.ChecklistSegment
import io.f7z.spiti.domain.markdown.SegmentedDocumentCodec
import io.f7z.spiti.domain.views.ArchiveFilterMode
import io.f7z.spiti.domain.views.InlineKanbanColumn
import io.f7z.spiti.domain.views.KanbanBucket
import io.f7z.spiti.domain.views.KanbanColumn
import io.f7z.spiti.domain.views.KanbanColumnColor
import io.f7z.spiti.domain.views.TodoViewLayout
import io.f7z.spiti.domain.views.ViewDocument
import io.f7z.spiti.domain.views.ViewPresentation
import io.f7z.spiti.domain.views.ViewResolution
import io.f7z.spiti.domain.workspace.WorkspacePath
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class InlineViewDocumentTests {
    @Test
    fun `inline version inherits omitted settings and resolves a host relative base`() {
        val basePath = "plans/shared.md"
        val hostPath = "plans/agenda.md"
        val base = checkNotNull(ViewDocument.parse(basePath, """
            ---
            type: view
            ---
            # Shared checklist
            ```spiti-view
            {"sort":["-property:priority","title"],"archived":"only","viewAs":"todos","todoLayout":"grouped",
             "where":{"any":[["path","under","plans"],["path","under","kitchen"]]}}
            ```
        """.trimIndent()))
        val root = base.copy(id = "shared.md", title = "Workspace checklist")
        val paths = WorkspacePath.Catalog(listOf(basePath, hostPath, root.id))
        val inline = checkNotNull(ViewDocument.parseBlock("""
            {"extends":"./shared","title":"Open work","archived":"exclude","limit":2,
             "where":{"all":[["status","!=","done"]]}}
        """.trimIndent()))
        val resolution = ViewDocument.resolveInline(inline, hostPath, paths) { target ->
            listOf(base, root).firstOrNull { it.id == target }
        } as ViewResolution.Resolved
        assertEquals(basePath, resolution.basePath)
        assertEquals("Open work", resolution.view.title)
        assertEquals(ViewPresentation.TODOS, resolution.view.viewAs)
        assertEquals(TodoViewLayout.GROUPED, resolution.view.todoLayout)
        assertEquals(ArchiveFilterMode.EXCLUDE, resolution.view.archived)
        assertEquals(base.sort, resolution.view.sort)
        assertEquals(3, resolution.view.filter.ruleCount)
        assertEquals(2, inline.effectiveLimit)
        assertEquals(
            ViewResolution.ChainedExtensionNotAllowed(basePath),
            ViewDocument.resolveInline(inline, hostPath, paths) { target ->
                base.copy(extendsPath = "another").takeIf { it.id == target }
            },
        )
    }

    @Test
    fun `closed fences retain canonical ranges and unrelated source`() {
        val source = "Before\r\n\r\n~~~~spiti-view\r\n" +
            "{\"viewAs\":\"todos\",\"unknown\":{\"preserve\":true}}\r\n~~~~\r\n\r\nAfter"
        val fence = checkNotNull(MarkdownFence.find(source, ViewDocument.FENCE_LANGUAGE))
        val payload = fence.body.substring(source)
        assertEquals(payload, ViewDocument.extractViewBlockJSON(source))
        assertTrue(fence.range.substring(source).startsWith("~~~~spiti-view"))
        assertTrue(fence.range.substring(source).endsWith("~~~~"))
        val editedPayload = payload.replace("todos", "notes")
        val editedSource = source.replaceRange(fence.body.start, fence.body.endExclusive, editedPayload)
        assertEquals(source.replace("todos", "notes"), editedSource)
        assertTrue(ViewDocument.parseBlock(editedPayload)?.viewAs == ViewPresentation.NOTES)
        assertNull(ViewDocument.extractViewBlockJSON("~~~spiti-view\n{}"))
    }

    @Test
    fun `kanban column prefers ID over a case insensitive title while ignoring extension fields`() {
        val payload = checkNotNull(InlineKanbanColumn.parse("""
            # description
            path: "chores"
            column: 'now'
            future-key: keep this
        """.trimIndent()))
        val titled = KanbanBucket(KanbanColumn(id = "a", title = "Now", color = KanbanColumnColor.BLUE), emptyList())
        val stableId = KanbanBucket(KanbanColumn(id = "NOW", title = "Today", color = KanbanColumnColor.BLUE), emptyList())
        assertEquals("chores", payload.path)
        assertEquals(stableId, payload.match(listOf(titled, stableId)))
        assertEquals(titled, payload.match(listOf(titled)))
        assertNull(InlineKanbanColumn.parse("path: chores\n# missing column"))
    }

    @Test
    fun `checked checklist changes rebase on unrelated edits but refuse changed or ambiguous targets`() {
        val original = "# Plan\n\n- [ ] Walk the dog\n"
        val toggledLine = original.indexOf("- [ ]")
        val changedProse = original.replace("# Plan", "# Detailed plan")
        val result = checkNotNull(MarkdownBlocks.checkedChecklistToggle(original, changedProse, toggledLine))
        assertEquals("# Detailed plan\n\n- [x] Walk the dog\n", result.body)
        assertNull(MarkdownBlocks.checkedChecklistToggle(original, original.replace("dog", "cat"), toggledLine))
        assertNull(MarkdownBlocks.checkedChecklistToggle(original, original + "- [ ] Walk the dog\n", toggledLine))
    }

    @Test
    fun `toggling preserves CRLF fences and moves the intended line`() {
        val original = "# Plan\r\n\r\n~~~spiti-view\r\n{\"viewAs\":\"todos\",\"future\":true}\r\n~~~\r\n\r\n" +
            "- [ ] Walk the dog\r\n- [ ] Pack lunch\r\n"
        val expected = original.replace(
            "- [ ] Walk the dog\r\n- [ ] Pack lunch",
            "- [ ] Pack lunch\r\n- [x] Walk the dog",
        )
        val result = checkNotNull(MarkdownBlocks.checkedChecklistToggle(original, original, original.indexOf("- [ ]")))
        assertEquals(expected, result.body)
        assertEquals(expected.indexOf("- [x]"), result.movedToLine)
    }

    @Test
    fun `four-space marker remains inside every fence reader`() {
        val source = "~~~spiti-view\n{}\n    ~~~\n- [ ] Code stays code\n~~~\n\n- [ ] Real task"
        val fence = checkNotNull(MarkdownFence.find(source, ViewDocument.FENCE_LANGUAGE))
        assertTrue(fence.body.substring(source).contains("    ~~~"))
        assertTrue(fence.body.substring(source).contains("Code stays code"))
        assertEquals(
            listOf(fence.lineRange),
            SegmentedDocumentCodec.fencedCodeRanges(source),
        )
        assertEquals(
            listOf("Real task"),
            SegmentedDocumentCodec.parse(source).segments.filterIsInstance<ChecklistSegment>().flatMap { section ->
                section.items.map { it.title }
            },
        )
        assertEquals(
            listOf("Real task"),
            MarkdownBlocks.parse(source).filter { it.isChecklist }.map { it.displayText },
        )
    }

}
