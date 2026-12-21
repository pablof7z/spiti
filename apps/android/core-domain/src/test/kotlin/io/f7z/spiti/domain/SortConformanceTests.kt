package io.f7z.spiti.domain

import io.f7z.spiti.domain.markdown.MarkdownBlocks
import io.f7z.spiti.domain.markdown.PropertyRegistry
import io.f7z.spiti.domain.markdown.PropertyType
import io.f7z.spiti.domain.workspace.ObservedProperty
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
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.jsonObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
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
        assertEquals(listOf("b.md", "a.md", "c.md"), ViewEvaluator.sortEntries(index.entries, reopened.sort, ItemSortContext(resolvedPropertiesByPath = index.resolvedPropertiesByPath)).map { it.path })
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
            resolvedPropertiesByPath = paths.zip(listOf("2", "10", "1", "1")).associate { (path, priority) ->
                path to mapOf("priority" to ObservedProperty(priority, PropertyType.NUMBER))
            },
        )
        val ordered = ItemSorter.sort(paths, sort) { path -> context.forPath("Same title", path) }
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
    fun explicitLimitSurvivesAViewEditAndCapsResultsAfterSorting() {
        val viewPath = "views/plans.md"
        val original = """
            ---
            type: view
            ---
            # Plans

            ```spiti-view
            {"sort":{"by":["title","-property:priority"],"limit":2,"extension":{"kept":true}},"where":["path","under","plans"],"future":true}
            ```
        """.trimIndent()

        val view = checkNotNull(ViewDocument.parse(viewPath, original))
        val wire = Json.parseToJsonElement("""{"by":["title","-property:priority"],"limit":2}""")
        val edited = ViewDocument.serialize(view.copy(title = "Current Plans"), original)
        val reopened = checkNotNull(ViewDocument.parse(viewPath, edited))
        assertEquals(wire, reopened.sort.toJsonElement())
        assertEquals(1, reopened.filter.ruleCount)
        val editedPayload = checkNotNull(ViewDocument.extractViewBlockJSON(edited))
        val editedFields = Json.parseToJsonElement(editedPayload).jsonObject
        assertEquals(Json.parseToJsonElement("""["path","under","plans"]"""), editedFields["where"])
        assertEquals(JsonPrimitive(true), editedFields["future"])
        assertEquals(
            Json.parseToJsonElement("""{"kept":true}"""),
            editedFields["sort"]?.jsonObject?.get("extension"),
        )
        val reversed = Json.parseToJsonElement("""{"by":["-title","-property:priority"],"limit":2}""")
        assertEquals(reversed, reopened.sort.withPrimary(reopened.sort.primary.key).toJsonElement())

        val rows = listOf(
            SortableItem("Later", "later.md"),
            SortableItem("First", "low.md", resolvedProperties = mapOf("priority" to ObservedProperty("2", PropertyType.NUMBER))),
            SortableItem("First", "high.md", resolvedProperties = mapOf("priority" to ObservedProperty("10", PropertyType.NUMBER))),
        )
        assertEquals(listOf("high.md", "low.md"), ItemSorter.sort(rows, reopened.sort) { it }.map { it.path })
    }

    @Test
    fun wireLimitUsesAnUnquotedPositiveIntegerWithoutClamping() {
        val wire = Json.parseToJsonElement("""{"by":"title","limit":9223372036854775807}""")
        assertEquals(wire, SortSpec.decodeStrict(wire).toJsonElement())
        for (invalid in listOf("0", "-1", "1.5", "\"3\"", "true", "9223372036854775808")) {
            assertNull(SortSpec.decode(Json.parseToJsonElement("""{"by":"title","limit":$invalid}""")))
        }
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
        val ordered = ViewEvaluator.sortEntries(index.entries, sort, ItemSortContext(resolvedPropertiesByPath = index.resolvedPropertiesByPath))
        assertEquals(listOf("apple.md", "false.md"), ordered.map { it.path })
    }

    @Test
    fun customPropertiesKeepMixedTypeRankAndNaturalTextOrdering() {
        val sort = SortSpec.decodeStrict(Json.parseToJsonElement(""""-property:p""""))
        val rows = listOf(
            SortableItem("item", "missing.md"),
            SortableItem("item", "text-3.md", resolvedProperties = mapOf("p" to ObservedProperty("Part 3", PropertyType.STRING))),
            SortableItem("item", "number.md", resolvedProperties = mapOf("p" to ObservedProperty("20", PropertyType.NUMBER))),
            SortableItem("item", "text-12.md", resolvedProperties = mapOf("p" to ObservedProperty("Part 12", PropertyType.STRING))),
            SortableItem("item", "date.md", resolvedProperties = mapOf("p" to ObservedProperty("2026-12-19", PropertyType.DATE))),
            SortableItem("item", "boolean.md", resolvedProperties = mapOf("p" to ObservedProperty("true", PropertyType.BOOLEAN))),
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
