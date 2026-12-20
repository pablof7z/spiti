package io.f7z.spiti.domain

import io.f7z.spiti.domain.markdown.MarkdownBlocks
import io.f7z.spiti.domain.markdown.PropertyRegistry
import io.f7z.spiti.domain.views.ItemSortContext
import io.f7z.spiti.domain.views.ItemSorter
import io.f7z.spiti.domain.views.LayeredSettingsResolver
import io.f7z.spiti.domain.workspace.NotePresenceSummary
import io.f7z.spiti.domain.views.SettingsNode
import io.f7z.spiti.domain.views.SortSpec
import io.f7z.spiti.domain.views.SortableItem
import io.f7z.spiti.domain.views.ViewDocument
import io.f7z.spiti.domain.views.ViewEvaluator
import io.f7z.spiti.domain.workspace.WorkspaceIndex
import io.f7z.spiti.domain.workspace.WorkspacePath
import kotlinx.serialization.json.Json
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class SortConformanceTests {
    @Test
    fun unrelatedViewEditRetainsEveryClauseAndOrdersResults() {
        val path = "views/plans.md"
        val appleMarkdown = """
            ---
            type: view
            ---
            # Plans

            ```spiti-view
            {"sort":["-updatedAt","-property:priority","title"],"viewAs":"notes"}
            ```
        """.trimIndent()
        val decoded = checkNotNull(ViewDocument.parse(path, appleMarkdown))
        assertEquals(listOf("-updatedAt", "-property:priority", "title"), decoded.sort.clauses.map { it.wireToken })

        val edited = ViewDocument.serialize(decoded.copy(title = "Weekend Plans"), appleMarkdown)
        val reopened = checkNotNull(ViewDocument.parse(path, edited))
        assertEquals("Weekend Plans", reopened.title)
        assertEquals(decoded.sort, reopened.sort)

        val notes = mapOf(
            "a.md" to "---\npriority: \"2\"\n---\n# First\n",
            "b.md" to "---\npriority: \"10\"\n---\n# Second\n",
            "c.md" to "# Third\n",
        )
        val index = WorkspaceIndex.build(notes.keys.toList(), { notes[it].orEmpty() }, { 100L })
        assertEquals(listOf("b.md", "a.md", "c.md"), ViewEvaluator.sortEntries(index.entries, reopened.sort).map { it.path })
    }

    @Test
    fun folderUsesInheritedThirdClauseAndRealPresenceBeforeTheProperty() {
        val settings = checkNotNull(SettingsNode.fromJson("""{"sort":["title","-lastPresence","-property:priority"]}"""))
        val sort = LayeredSettingsResolver.resolveFolderSort("/projects/demo", "group", mapOf("/projects" to settings))
        assertEquals(3, sort.clauses.size)
        assertEquals(sort, SettingsNode.fromJson(checkNotNull(settings.toJsonString()))?.folderSort)
        val paths = listOf("a.md", "b.md", "c.md", "d.md")
        val context = ItemSortContext(
            mapOf(
                "a.md" to NotePresenceSummary(lastSeenMs = 10L),
                "b.md" to NotePresenceSummary(lastSeenMs = 10L),
                "c.md" to NotePresenceSummary(lastSeenMs = 20L),
            ),
        )
        val ordered = ItemSorter.sort(paths, sort) { path ->
            val priority = when (path) {
                "a.md" -> "2"
                "b.md" -> "10"
                else -> "1"
            }
            context.forPath("Same title", path, properties = mapOf("priority" to priority))
        }
        assertEquals(listOf("c.md", "b.md", "a.md", "d.md"), ordered)
    }

    @Test
    fun oldScalarAndObjectSortsDecodeIntoCanonicalTokens() {
        val scalar = Json.decodeFromString<SortSpec>(""" "-updatedAt" """)
        val oldObject = Json.decodeFromString<SortSpec>("""{"field":"updatedAt","direction":"descending"}""")
        assertEquals(scalar, oldObject)
        assertEquals(""""-updatedAt"""", Json.encodeToString(oldObject))
        assertEquals("property:due", Json.decodeFromString<SortSpec>("\"due\"").primary.wireToken)
    }

    @Test
    fun registeredTextSortsAsTextEvenWhenAValueLooksBoolean() {
        val notes = mapOf(
            "apple.md" to "---\nlabel-name: \"Apple\"\n---\n# Label\n",
            "false.md" to "---\nlabel-name: \"false\"\n---\n# Label\n",
        )
        val index = WorkspaceIndex.build(
            notes.keys.toList(), notes::getValue, propertyRegistry = PropertyRegistry.fromWireMap(mapOf("label name" to "string")),
        )
        val sort = SortSpec.decodeStrict(Json.parseToJsonElement("\"property:label name\""))
        val ordered = ViewEvaluator.sortEntries(index.entries, sort, ItemSortContext(propertyRegistry = index.propertyRegistry))
        assertEquals(listOf("apple.md", "false.md"), ordered.map { it.path })
    }

    @Test
    fun customPropertiesKeepMixedTypeRankAndNaturalTextOrdering() {
        val sort = SortSpec.decodeStrict(Json.parseToJsonElement(""""-property:p""""))
        val rows = listOf(
            SortableItem("item", "missing.md"),
            SortableItem("item", "text-3.md", properties = mapOf("p" to "Part 3")),
            SortableItem("item", "number.md", properties = mapOf("p" to "20")),
            SortableItem("item", "text-12.md", properties = mapOf("p" to "Part 12")),
            SortableItem("item", "date.md", properties = mapOf("p" to "2026-12-19")),
            SortableItem("item", "boolean.md", properties = mapOf("p" to "true")),
        )
        assertEquals(
            listOf("date.md", "number.md", "boolean.md", "text-12.md", "text-3.md", "missing.md"),
            ItemSorter.sort(rows, sort) { it }.map { it.path },
        )
    }

    @Test
    fun tts29ChecklistLinksUseTheSystemUriRoute() {
        val uri = "tts29://play/item-1"
        assertTrue(WorkspacePath.isExternalURL(uri))
        val link = MarkdownBlocks.parseItemLink("[Play memo]($uri)")
        assertEquals(uri, link.target)
        assertTrue(link.isExternal)
    }
}
