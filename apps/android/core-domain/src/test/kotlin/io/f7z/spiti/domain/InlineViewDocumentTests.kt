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
import io.f7z.spiti.domain.views.ViewEvaluator
import io.f7z.spiti.domain.views.ViewPresentation
import io.f7z.spiti.domain.views.ViewQueryWire
import io.f7z.spiti.domain.views.ViewResolution
import io.f7z.spiti.domain.views.WorkspaceView
import io.f7z.spiti.domain.workspace.WorkspaceIndex
import io.f7z.spiti.domain.workspace.WorkspacePath
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.jsonObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class InlineViewDocumentTests {
    private val unchangedPath: (String, String?) -> String? = { path, _ -> path }

    @Test
    fun `inherited relative paths bind at the source of each rule`() {
        val basePath = "base/team.md"
        val derivedPath = "other/project.md"
        val catalog = WorkspacePath.Catalog(listOf(basePath, derivedPath))
        fun note(path: String, payload: String) = checkNotNull(
            ViewDocument.parseForExecution(path, "---\ntype: view\n---\n# View\n\n```spiti-view\n$payload\n```\n")
        )
        val base = note(basePath, """{"where":["path","under","./work"]}""")
        val overlay = """{"extends":"../base/team","where":["path","under","./review"]}"""
        val derived = note(derivedPath, overlay)
        val bind: (String, String?) -> String? = { operand, directory ->
            if (operand.startsWith("./")) directory?.let { "${it.trimEnd('/')}/${operand.removePrefix("./")}" }
            else operand
        }
        val lookup: (String) -> WorkspaceView? = { path -> base.takeIf { it.id == path } }
        val named = ViewDocument.resolveForExecution(derived, catalog, catalog::containingDirectory, bind, lookup)
        val inline = ViewDocument.resolveInline(
            checkNotNull(ViewDocument.parseBlockForExecution(overlay)), derivedPath, catalog, "/other", bind,
            lookupView = lookup,
        )
        val expected = Json.parseToJsonElement("""{"all":[["path","under","/base/work"],["path","under","/other/review"]]}""")
        assertEquals(expected, ViewQueryWire.encodeFilter(checkNotNull(named.resolvedView).filter))
        assertEquals(expected, ViewQueryWire.encodeFilter(checkNotNull(inline.resolvedView).filter))
    }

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
        val resolution = ViewDocument.resolveInline(inline, hostPath, paths, "/plans", unchangedPath) { target ->
            listOf(base, root).firstOrNull { it.id == target }
        } as ViewResolution.Resolved
        assertEquals(basePath, resolution.basePath)
        assertEquals("Open work", resolution.view.title)
        assertEquals(ViewPresentation.TODOS, resolution.view.viewAs)
        assertEquals(TodoViewLayout.GROUPED, resolution.view.todoLayout)
        assertEquals(ArchiveFilterMode.EXCLUDE, resolution.view.archived)
        assertEquals(base.sort.copy(limit = 2L), resolution.view.sort)
        assertEquals(3, resolution.view.filter.ruleCount)
        assertEquals(
            ViewResolution.ChainedExtensionNotAllowed(basePath),
            ViewDocument.resolveInline(inline, hostPath, paths, "/plans", unchangedPath) { target ->
                base.copy(extendsPath = "another").takeIf { it.id == target }
            },
        )
    }

    @Test
    fun `inline path filters bind to their host and preserve authored rules`() {
        val basePath = "shared/views/base.md"
        val source = """
            {"extends":"/shared/views/base","where":{"all":[
              ["path","in",{"paths":["./work"],"maxDepth":1}],
              ["path","not in",["./work/private","/outside"]],
              ["path","not in",["bare"]]
            ]}}
        """.trimIndent()
        val base = checkNotNull(ViewDocument.parse(basePath, """
            ---
            type: view
            ---
            # Base
            ```spiti-view
            {"where":{"any":[["path","under","./work"],["path","under","/other"]]}}
            ```
        """.trimIndent()))
        val inline = checkNotNull(ViewDocument.parseBlock(source))
        val originalBase = ViewQueryWire.encodeFilter(base.filter)
        val originalInline = ViewQueryWire.encodeFilter(checkNotNull(inline.filter))
        val notes = mapOf(
            "projects/spiti/overview.md" to "# Spiti",
            "projects/other/overview.md" to "# Other",
            "projects/spiti/work/next.md" to "# Next",
            "projects/spiti/work/private.md" to "# Private",
            "projects/spiti/work/next/deep.md" to "# Too deep",
            "projects/spiti/workshop/next.md" to "# Different scope",
            "projects/other/work/new.md" to "# New",
            "shared/views/work/next.md" to "# Base directory must not match",
        )
        val index = WorkspaceIndex.build(notes.keys.toList(), notes::getValue)
        val catalog = WorkspacePath.Catalog(notes.keys + basePath)
        val context = ViewEvaluator.Context(index, notes::getValue, null)
        val unbound = checkNotNull(
            ViewDocument.resolveInline(inline, "projects/spiti/overview.md", catalog, "/projects/spiti", unchangedPath) { base }
                .resolvedView,
        )
        assertTrue(ViewEvaluator.evaluate(unbound, context = context).matchingNotePaths.isEmpty())
        fun paths(host: String, directory: String): Set<String> {
            val calls = mutableListOf<String>()
            val view = checkNotNull(ViewDocument.resolveInline(inline, host, catalog, directory, { operand, scope ->
                assertEquals(directory, scope)
                calls += operand
                when (operand) {
                    "./work" -> "$directory/work"
                    "./work/private" -> "$directory/work/private"
                    else -> operand
                }
            }) { base.takeIf { view -> view.id == it } }.resolvedView)
            assertEquals(listOf("./work", "/other", "./work", "./work/private", "/outside", "bare"), calls)
            return ViewEvaluator.evaluate(view, context = context).matchingNotePaths
        }

        assertEquals(setOf("projects/spiti/work/next.md"), paths("projects/spiti/overview.md", "/projects/spiti"))
        assertEquals(setOf("projects/other/work/new.md"), paths("projects/other/overview.md", "/projects/other"))
        assertEquals(originalBase, ViewQueryWire.encodeFilter(base.filter))
        assertEquals(originalInline, ViewQueryWire.encodeFilter(checkNotNull(inline.filter)))
    }

    @Test
    fun `an unresolved relative operand rejects the whole filter without changing its source`() {
        val payload = checkNotNull(ViewDocument.parseBlock("""{"where":{"any":[["path","under","../../../work"],["status","=","done"]]}}"""))
        val hostPath = "projects/spiti/overview.md"
        val catalog = WorkspacePath.Catalog(listOf(hostPath))
        val original = ViewQueryWire.encodeFilter(checkNotNull(payload.filter))
        assertEquals(
            ViewResolution.InvalidFilterPath("../../../work"),
            ViewDocument.resolveInline(payload, hostPath, catalog, "/projects/spiti", { _, _ -> null }) { null },
        )
        assertEquals(original, ViewQueryWire.encodeFilter(checkNotNull(payload.filter)))
    }

    @Test
    fun `renaming a view preserves a fence with unsupported query options`() {
        val source = """
            ---
            type: view
            ---
            # Before

            ```spiti-view
            {"sort":{"by":["title"],"limit":3},"where":["path","under","plans"],"viewAs":"future-layout"}
            ```
        """.trimIndent()
        val view = checkNotNull(ViewDocument.parse("view.md", source))
        assertNull(ViewDocument.parseBlock(checkNotNull(ViewDocument.extractViewBlockJSON(source))))

        val renamed = ViewDocument.serialize(view.copy(title = "After"), source)

        assertEquals(source.replace("# Before", "# After"), renamed)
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

    @Test
    fun `file and inline views inherit omitted options without losing explicit defaults on save`() {
        val basePath = "plans/shared.md"
        val hostPath = "plans/detail.md"
        fun note(title: String, payload: String) =
            "---\ntype: view\n---\n# $title\n\n```spiti-view\n$payload\n```\n"

        val base = checkNotNull(ViewDocument.parse(basePath, note("Shared", """
            {
              "viewAs":"todos",
              "todoLayout":"grouped",
              "sort":["-property:priority","title"],
              "archived":"include",
              "showMatchingCount":false,
              "showUnreadIndicator":true,
              "where":{"all":[["property:priority","=","high"]]}
            }
        """.trimIndent())))
        val fields = """{"extends":"shared","where":["status","!=","done"],"future":{"value":true}}"""
        val original = note("Detail", fields)
        val fileView = checkNotNull(ViewDocument.parse(hostPath, original))
        val catalog = WorkspacePath.Catalog(listOf(basePath, hostPath))
        val lookup: (String) -> WorkspaceView? = { target ->
            base.takeIf { it.id == target }
        }
        fun resolveFile(view: WorkspaceView) =
            checkNotNull(ViewDocument.resolve(view) { ViewDocument.resolvePath(it, hostPath, catalog, lookup) }.resolvedView)

        val inline = checkNotNull(ViewDocument.parseBlock(fields))
        val resolvedInline = checkNotNull(
            ViewDocument.resolveInline(inline, hostPath, catalog, "/plans", unchangedPath, lookupView = lookup).resolvedView,
        )
        val resolved = resolveFile(fileView)
        assertEquals(resolvedInline.viewAs, resolved.viewAs)
        assertEquals(resolvedInline.todoLayout, resolved.todoLayout)
        assertEquals(resolved.sort.copy(limit = 10L), resolvedInline.sort)
        assertEquals(resolvedInline.archived, resolved.archived)
        assertEquals(resolvedInline.filter, resolved.filter)
        assertTrue(!resolved.showMatchingCount)
        assertTrue(resolved.showUnreadIndicator)

        val renamed = ViewDocument.serialize(fileView.copy(title = "Renamed"), original)
        val renamedWire = Json.parseToJsonElement(checkNotNull(ViewDocument.extractViewBlockJSON(renamed))).jsonObject
        assertTrue("future" in renamedWire)
        assertTrue("archived" !in renamedWire)
        assertTrue("sort" !in renamedWire)
        assertTrue("todoLayout" !in renamedWire)
        assertEquals(resolved.sort, resolveFile(checkNotNull(ViewDocument.parse(hostPath, renamed))).sort)

        val explicitSource = note("Explicit", """{"extends":"shared","archived":"exclude","viewAs":"notes","showMatchingCount":true}""")
        val explicit = checkNotNull(ViewDocument.parse(hostPath, explicitSource))
        val explicitRoundTrip = checkNotNull(ViewDocument.parse(hostPath, ViewDocument.serialize(explicit, explicitSource)))
        assertEquals(explicit, explicitRoundTrip)
        val overridden = resolveFile(explicitRoundTrip)
        assertEquals(ArchiveFilterMode.EXCLUDE, overridden.archived)
        assertEquals(ViewPresentation.NOTES, overridden.viewAs)
        assertTrue(overridden.showMatchingCount)
        assertEquals(resolved.sort, overridden.sort)

        val authorDefault = fileView.copy(authoredOptions = fileView.authoredOptions.orEmpty() + ViewDocument.Option.ARCHIVED)
        val editedBody = ViewDocument.serialize(authorDefault, original)
        assertEquals(ArchiveFilterMode.EXCLUDE, resolveFile(checkNotNull(ViewDocument.parse(hostPath, editedBody))).archived)
    }

}
