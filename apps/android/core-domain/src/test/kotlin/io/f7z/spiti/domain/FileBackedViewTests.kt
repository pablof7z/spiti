package io.f7z.spiti.domain

import io.f7z.spiti.domain.views.ViewStickyRetention
import io.f7z.spiti.domain.markdown.MarkdownFence
import io.f7z.spiti.domain.markdown.NoteDocument
import io.f7z.spiti.domain.markdown.PropertyType
import io.f7z.spiti.domain.views.DateWindowDirection
import io.f7z.spiti.domain.views.FilterDateValue
import io.f7z.spiti.domain.views.FilterField
import io.f7z.spiti.domain.views.FilterGroup
import io.f7z.spiti.domain.views.FilterNode
import io.f7z.spiti.domain.views.FilterOperator
import io.f7z.spiti.domain.views.FilterRule
import io.f7z.spiti.domain.views.FilterValue
import io.f7z.spiti.domain.views.InlineKanbanColumn
import io.f7z.spiti.domain.views.RecentSearchEntry
import io.f7z.spiti.domain.views.RecentSearchesStore
import io.f7z.spiti.domain.views.WorkspaceView
import io.f7z.spiti.domain.views.ViewDocument
import io.f7z.spiti.domain.views.ViewEvaluator
import io.f7z.spiti.domain.views.ViewPresentation
import io.f7z.spiti.domain.views.ViewQueryWire
import io.f7z.spiti.domain.views.ViewResolution
import io.f7z.spiti.domain.views.SortSpec
import io.f7z.spiti.domain.views.SettingsNode
import io.f7z.spiti.domain.workspace.WorkspaceIndex
import io.f7z.spiti.domain.workspace.ObservedProperty
import io.f7z.spiti.domain.workspace.WorkspacePath
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import java.time.Instant
import java.time.ZoneId

class FileBackedViewTests {
    private fun fixture(name: String): String {
        val relativePath = "tests/fixtures/views/$name"
        return generateSequence(File(".").canonicalFile) { it.parentFile }
            .map { File(it, relativePath) }.first(File::isFile).readText()
    }

    @Test
    fun `file views read and write the Swift payload while keeping frontmatter and unknown keys`() {
        val markdown = fixture("file-backed-kanban.md")
        val path = "views/work.md"
        val view = checkNotNull(ViewDocument.parse(path, markdown))
        assertEquals(path, view.id)
        assertEquals("Projects", view.title)
        assertEquals("rectangle.split.3x1", view.icon)
        assertEquals(ViewPresentation.KANBAN, view.viewAs)
        assertEquals(SortSpec.DEFAULT_RECENT, view.sort)
        assertFalse(view.isPinned)
        assertEquals(listOf("not-now", "__maybe__", "done"), view.effectiveKanbanConfig.columns.map { it.id })
        assertTrue(view.effectiveKanbanConfig.columns[1].startsFolded)
        assertTrue(view.effectiveKanbanConfig.columns[1].filter.isEmpty)

        val edited = view.copy(title = "Work", icon = null)
        val serialized = ViewDocument.serialize(edited, markdown)
        assertEquals("mint", NoteDocument(serialized).propertyValue("color"))
        assertNull(NoteDocument(serialized).propertyValue("icon"))
        val wire = Json.parseToJsonElement(checkNotNull(ViewDocument.extractViewBlockJSON(serialized))) as JsonObject
        assertEquals(JsonPrimitive("-updatedAt"), wire["sort"])
        assertEquals(Json.parseToJsonElement("""{"a":true}"""), wire["extensionData"])
        assertEquals(edited, ViewDocument.parse(path, serialized))
    }

    @Test
    fun `View edits retain surrounding CRLF Markdown and nested wire extensions`() {
        val source = listOf(
            "---", "type: view", "---", "", "# Trips", "", "Intro with **formatting**.", "",
            "~~~~ spiti-view",
            """{"viewAs":"kanban","future":{"value":1},"kanbanConfig":{"futureBoard":3,"columns":[{"id":"ready","title":"Ready","futureColumn":{"flag":true}}]}}""",
            "~~~~", "", "Keep this tail with its trailing spaces.  ", "",
        ).joinToString("\r\n")
        val path = "views/trips.md"
        val view = checkNotNull(ViewDocument.parse(path, source))
        val folded = view.effectiveKanbanConfig.withColumnFolded("ready", true)
        val saved = ViewDocument.serialize(view.copy(title = "Travel", kanbanConfig = folded), source)
        val before = checkNotNull(MarkdownFence.find(source, ViewDocument.FENCE_LANGUAGE))
        val after = checkNotNull(MarkdownFence.find(saved, ViewDocument.FENCE_LANGUAGE))

        assertEquals(source.substring(0, before.body.start).replace("# Trips", "# Travel"), saved.substring(0, after.body.start))
        assertEquals(source.substring(before.body.endExclusive), saved.substring(after.body.endExclusive))
        assertFalse(Regex("(?<!\r)\n").containsMatchIn(saved))
        val fields = Json.parseToJsonElement(after.body.substring(saved)).jsonObject
        val config = fields.getValue("kanbanConfig").jsonObject
        val column = config.getValue("columns").jsonArray.single().jsonObject
        assertEquals(Json.parseToJsonElement("""{"value":1}"""), fields["future"])
        assertEquals(JsonPrimitive(3), config["futureBoard"])
        assertEquals(Json.parseToJsonElement("""{"flag":true}"""), column["futureColumn"])
        assertTrue(checkNotNull(ViewDocument.parse(path, saved)).effectiveKanbanConfig.columns.single().startsFolded)
    }

    @Test
    fun `empty View fences are filled without disturbing adjoining prose`() {
        val prefix = "---\r\ntype: view\r\n---\r\n# Trips\r\n\r\nIntro.\r\n\r\n```spiti-view\r\n"
        val suffix = "```\r\n\r\nTail."
        val path = "views/trips.md"
        for (blankLine in listOf("", "\r\n")) {
            val source = prefix + blankLine + suffix
            val view = checkNotNull(ViewDocument.parse(path, source))
            val saved = ViewDocument.serialize(view.copy(viewAs = ViewPresentation.TODOS), source)
            val fence = checkNotNull(MarkdownFence.find(saved, ViewDocument.FENCE_LANGUAGE))
            assertEquals(prefix, saved.substring(0, fence.body.start))
            assertEquals("\r\n$suffix", saved.substring(fence.body.endExclusive))
            assertEquals(ViewPresentation.TODOS, ViewDocument.parse(path, saved)?.viewAs)
        }
    }

    @Test
    fun `inline Kanban references remove just one matching outer quote pair`() {
        val parsed = InlineKanbanColumn.parse("path: 'trips/board'\ncolumn: \"'ready'\"")
        assertEquals(InlineKanbanColumn("trips/board", "'ready'"), parsed)
    }

    @Test
    fun `file views resolve single-level base extension and reject missing or chained bases`() {
        val base = ViewDocument.parse("views/base.md", """
            ---
            type: view
            ---
            # Base
            ```spiti-view
            {"where":{"any":[["path","under","north"],["path","under","south"]]},"showMatchingCount":false}
            ```
        """.trimIndent())!!
        val child = ViewDocument.parse("views/child.md", """
            ---
            type: view
            ---
            # Child
            ```spiti-view
            {"extends":"views/base","where":["status","=","open"],"archived":"include"}
            ```
        """.trimIndent())!!
        val catalog = WorkspacePath.Catalog(listOf("views/base.md", "views/child.md"))
        val views = mapOf("views/base.md" to base)
        val result = ViewDocument.resolve(child) { wanted ->
            catalog.existingLink(wanted, WorkspacePath.ROOT_README)?.let(views::get)
        }
        val view = checkNotNull(result.resolvedView)
        assertEquals("views/child.md", view.id)
        assertEquals(3, view.filter.ruleCount)
        assertEquals(ViewResolution.UnresolvedBase("views/base"), ViewDocument.resolve(child) { null })
        assertEquals(
            ViewResolution.ChainedExtensionNotAllowed("views/base.md"),
            ViewDocument.resolve(child) { base.copy(extendsPath = "views/other.md") },
        )
    }

    @Test
    fun `recent searches persist filters in canonical ViewQueryWire JSON`() {
        val dir = createTempDir("spiti-recent-wire-")
        try {
            val filter = FilterGroup(
                children = listOf(
                    FilterNode.Rule(FilterRule(field = FilterField.Tags, op = FilterOperator.IN_LIST, value = FilterValue.StringList(listOf("urgent")))),
                    FilterNode.Rule(FilterRule(field = FilterField.Due, op = FilterOperator.LESS_THAN_OR_EQUAL, value = FilterValue.DateVal(FilterDateValue.RelativeDays(7)))),
                )
            )
            RecentSearchesStore(dir).record(RecentSearchEntry(summary = "Urgent soon", query = "", filter = filter))
            val raw = File(dir, "recent-searches.json").readText()
            assertFalse(raw.contains("\"_0\""))
            assertTrue(raw.contains("\"all\""))
            val reloaded = RecentSearchesStore(dir).entries.single()
            assertEquals(ViewQueryWire.encodeFilter(filter), ViewQueryWire.encodeFilter(reloaded.filter))
        } finally {
            dir.deleteRecursively()
        }
    }

    @Test
    fun `relative date windows decode as editable rules and use local days across DST`() {
        val wire = Json.parseToJsonElement(
            """{"all":[{"all":[["due",">=",[0,"days","in the future"]],["due","<=",[1,"days","in the future"]]]}]}"""
        )
        val filter = ViewQueryWire.decodeFilter(wire)
        val rule = (filter.children.single() as FilterNode.Rule).rule
        assertEquals(FilterField.Due, rule.field)
        assertEquals(FilterOperator.EQUALS, rule.op)
        assertEquals(FilterValue.DateVal(FilterDateValue.Window(DateWindowDirection.NEXT, 1)), rule.value)
        assertEquals(wire, ViewQueryWire.encodeFilter(filter))
        val notes = mapOf(
            "sunday.md" to "---\ndue: 2026-03-08\n---\n# Sunday",
            "monday.md" to "---\ndue: 2026-03-09\n---\n# Monday",
        )
        val index = WorkspaceIndex.build(notes.keys.toList(), notes::getValue)
        val context = ViewEvaluator.Context(
            index = index,
            textForPath = notes::getValue,
            currentMemberId = null,
            now = Instant.parse("2026-03-08T04:30:00Z"),
            zoneId = ZoneId.of("America/New_York"),
        )
        val result = ViewEvaluator.evaluate(WorkspaceView(title = "Next day", filter = filter), context = context)
        assertEquals(setOf("sunday.md"), result.matchingNotePaths)
    }

    @Test
    fun `bounded paths round trip and exclude only matching levels`() {
        val notes = listOf(
            "work/README.md", "work/child/README.md", "work/child/deep.md",
            "personal/child.md", "workshop/child.md",
        ).associateWith { "# Test note" }
        val index = WorkspaceIndex.build(notes.keys.toList(), notes::getValue)
        val context = ViewEvaluator.Context(index, notes::getValue, null)
        fun paths(op: String, depth: Int): Set<String> {
            val query = Json.parseToJsonElement(
                """{"all":[["path","$op",{"paths":["/WORK","/personal"],"maxDepth":$depth}]]}""",
            )
            val filter = ViewQueryWire.decodeFilter(query)
            assertEquals(query, ViewQueryWire.encodeFilter(filter))
            val view = WorkspaceView(title = "Depth", filter = filter)
            return ViewEvaluator.evaluate(view, context = context).matchingNotePaths
        }
        assertEquals(setOf("work/child/readme.md", "personal/child.md"), paths("in", 1))
        assertEquals(setOf("work/child/readme.md", "work/child/deep.md", "personal/child.md"), paths("in", 2))
        assertEquals(setOf("work/readme.md", "work/child/deep.md", "workshop/child.md"), paths("not in", 1))
    }

    @Test
    fun `missing rule operand rejects a stored view`() {
        val source = "---\ntype: view\n---\n# Broken\n\n```spiti-view\n{\"where\":[\"text\",\"contains\"]}\n```\n"
        assertNull(ViewDocument.parseForExecution("views/broken.md", source))
        assertEquals("Broken", ViewDocument.parse("views/broken.md", source)?.title)
    }

    @Test
    fun `stored view validates row properties even when not rendered`() {
        assertNull(ViewDocument.parseBlockForExecution("""{"rowProperties":42}"""))
        assertNull(ViewDocument.parseBlockForExecution("""{"rowProperties":[42]}"""))
        assertNull(ViewDocument.parseBlockForExecution("""{"where":["created_at",">","garbage"]}"""))
        assertNull(ViewDocument.parseBlockForExecution("""{"where":["property:deadline",">","garbage"]}"""))
        assertNotNull(ViewDocument.parseBlockForExecution("""{"where":["property:effort",">","2"]}"""))
        assertNotNull(ViewDocument.parseBlockForExecution("""{"rowProperties":["status"]}"""))
    }

    @Test
    fun `view uses the checkpoint property and archive observations`() {
        val notes = mapOf(
            "note.md" to "---\npriority: guessed\n---\n# Note\n",
            "archive/child.md" to "# Child\n",
        )
        val projection = notes.keys.associateWith {
            mapOf("priority" to ObservedProperty("confirmed", PropertyType.STRING), "rank" to ObservedProperty("12.0", PropertyType.NUMBER))
        }
        val index = WorkspaceIndex.PageCache().build(
            paths = notes.keys.toList(), textForPath = notes::getValue, modifiedAtMsForPath = { 0L },
            resolvedPropertiesByPath = projection,
            archiveAncestors = mapOf("archive/child.md" to "archive.md"),
            activePaths = setOf("note.md"),
        )
        val filter = ViewQueryWire.decodeFilter(Json.parseToJsonElement(
            """{"all":[["property:priority","=","confirmed"],["property:rank",">","10"]]}""",
        ))
        val context = ViewEvaluator.Context(index, notes::getValue, null)
        val view = WorkspaceView(title = "Confirmed", filter = filter)
        assertEquals(setOf("note.md"), ViewEvaluator.evaluate(view, context = context).matchingNotePaths)
    }

    @Test
    fun `live plugin rows provide typed values without reopening archived notes`() {
        val key = "test:ready"
        val notes = mapOf("active.md" to "# Active", "archived.md" to "# Archived")
        val checkpoint = WorkspaceIndex.PageCache().build(
            paths = notes.keys.toList(), textForPath = notes::getValue, modifiedAtMsForPath = { 0L },
            resolvedPropertiesByPath = notes.keys.associateWith { emptyMap() },
            activePaths = setOf("active.md"),
            unavailablePropertyKeys = setOf(key),
        )
        val filter = ViewQueryWire.decodeFilter(Json.parseToJsonElement("""["property:test:ready","=","true"]"""))
        val view = WorkspaceView(title = "Ready", filter = filter)
        assertNotNull(ViewEvaluator.validationError(view, checkpoint))
        val properties = notes.keys.associateWith { mapOf(key to ObservedProperty("true", PropertyType.BOOLEAN)) }
        val index = checkpoint.withLiveProperties(properties, setOf(key))
        assertNull(ViewEvaluator.validationError(view, index))
        val context = ViewEvaluator.Context(index, notes::getValue, null)
        assertEquals(setOf("active.md"), ViewEvaluator.evaluate(view, context = context).matchingNotePaths)
    }

    @Test
    fun `an archived shadowed readme leaves the sibling branch active`() {
        val notes = mapOf(
            "work.md" to "# Work\n",
            "work/README.md" to "---\narchived: true\n---\n# Old overview\n#retired\n- [ ] Archived task\n",
            "work/child.md" to "# Active child\n#live\n- [ ] Active task\n",
        )
        val index = WorkspaceIndex.PageCache().build(
            notes.keys.toList(), notes::getValue, { 0L },
            activePaths = setOf("work.md", "work/child.md"),
        )

        assertEquals(true, index.entry("work/README.md")?.isArchived)
        assertEquals(false, index.entry("work/child.md")?.isArchived)
        assertEquals(listOf("work/child.md"), index.todos.sourceGroups.map { it.pagePath })
        assertEquals(listOf("live"), index.allTags.map { it.tag })
    }

    @Test
    fun `retained view results drop files that become archived`() {
        val path = "note.md"
        val markdown = "---\ndate: 2026-12-21\n---\n# Note\n- [ ] Task\n"
        val active = WorkspaceIndex.build(listOf(path), { markdown })
        val archivedMarkdown = NoteDocument(markdown).settingArchived(true)
        val archived = WorkspaceIndex.PageCache().build(listOf(path), { archivedMarkdown }, { 0L }, activePaths = emptySet())
        for (presentation in listOf(ViewPresentation.NOTES, ViewPresentation.TODOS, ViewPresentation.CALENDAR)) {
            val view = WorkspaceView(title = "View", viewAs = presentation)
            val retention = ViewStickyRetention()
            val key = ViewStickyRetention.ResetKey(view.id, view.filter, view.viewAs)
            val before = ViewEvaluator.evaluate(view, context = ViewEvaluator.Context(active, { markdown }, null))
            assertTrue(before.matchingNotePaths.contains(path))
            retention.sync(before, key, active)
            val after = ViewEvaluator.evaluate(view, context = ViewEvaluator.Context(archived, { archivedMarkdown }, null))
            assertTrue(retention.resolved(after, key, view, archived).isEmpty(presentation))
        }
    }

    @Test
    fun `view evaluation distinguishes mentions and assignments and hides archive descendants`() {
        val member = "11111111-1111-4111-8111-111111111111"
        val ref = "[@Alice](household-member:$member)"
        val notes = mapOf(
            "assigned.md" to "---\nAssigned to: \"$ref\"\n---\n# Assigned",
            "mentioned.md" to "# Mentioned\n\nAsk $ref.",
            "archive.md" to "---\narchived: true\n---\n# Archived",
            "archive/child.md" to "# Child",
            "views/query.md" to "---\ntype: view\n---\n# View",
        )
        val index = WorkspaceIndex.PageCache().build(
            notes.keys.toList(), notes::getValue, { 0L },
            archiveAncestors = mapOf("archive/child.md" to "archive.md"),
            activePaths = setOf("assigned.md", "mentioned.md", "views/query.md"),
        )
        val context = ViewEvaluator.Context(index, notes::getValue, member)
        fun paths(query: String? = null): Set<String> {
            val filter = ViewQueryWire.decodeFilter(query?.let { Json.parseToJsonElement(it) })
            return ViewEvaluator.evaluate(WorkspaceView(title = "View", filter = filter), context = context).matchingNotePaths
        }
        assertEquals(setOf("assigned.md", "mentioned.md"), paths())
        assertEquals(setOf("assigned.md"), paths("""["assigned","in",["current_user"]]"""))
        assertEquals(setOf("mentioned.md"), paths("""["mentions","in",["current_user"]]"""))
        assertNull(ViewDocument.parseBlockForExecution("""{"archived":"only"}"""))
        assertEquals(setOf("views/query.md"), paths("""["type","=","view"]"""))
        assertEquals("archive.md", index.entry("archive/child.md")?.archivedAncestorPath)
    }

    @Test
    fun `kanban view round-trip preserves canonical openTarget and rejects disallowed tokens`() {
        val originalMarkdown = """
            ---
            type: view
            ---

            # Work Board

            ```spiti-view
            {"viewAs":"kanban","kanbanConfig":{"columns":[{"id":"todo","title":"To Do","color":"blue","startsFolded":false}],"openTarget":"split-right"}}
            ```
        """.trimIndent()

        val parsed = checkNotNull(ViewDocument.parse("work/board.md", originalMarkdown))
        assertEquals(io.f7z.spiti.domain.views.OpenDisposition.SPLIT_RIGHT, parsed.kanbanConfig?.openTarget)

        val folded = parsed.copy(kanbanConfig = parsed.kanbanConfig?.withColumnFolded("todo", true))
        val serialized = ViewDocument.serialize(folded, existingMarkdown = originalMarkdown)
        val reparsed = checkNotNull(ViewDocument.parse("work/board.md", serialized))
        assertEquals(true, reparsed.kanbanConfig?.columns?.first()?.startsFolded)
        assertEquals(io.f7z.spiti.domain.views.OpenDisposition.SPLIT_RIGHT, reparsed.kanbanConfig?.openTarget)

        val disallowedMarkdown = originalMarkdown.replace("\"split-right\"", "\"background-tab\"")
        assertNull(ViewDocument.parseForExecution("work/board.md", disallowedMarkdown))
        val invalidMarkdown = originalMarkdown.replace("\"split-right\"", "\"background_tab\"")
        assertNull(ViewDocument.parseForExecution("work/board.md", invalidMarkdown))
    }

    @Test
    fun `default views seeded flag preserves unknown settings keys`() {
        val original = checkNotNull(SettingsNode.fromJson(
            """{"extra":{"keep":true},"appearance":{"font":"serif"}}"""
        ))
        val updated = original.withDefaultViewsSeeded(true)
        assertEquals(
            Json.parseToJsonElement("""{"extra":{"keep":true},"appearance":{"font":"serif"},"default_views_seeded":true}"""),
            Json.parseToJsonElement(checkNotNull(updated.toJsonString())),
        )
    }
}
