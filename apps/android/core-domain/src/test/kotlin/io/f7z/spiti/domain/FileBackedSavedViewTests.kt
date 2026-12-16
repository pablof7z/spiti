package io.f7z.spiti.domain

import io.f7z.spiti.domain.markdown.NoteDocument
import io.f7z.spiti.domain.views.ArchiveFilterMode
import io.f7z.spiti.domain.views.AttachedViewSpec
import io.f7z.spiti.domain.views.DateWindowDirection
import io.f7z.spiti.domain.views.FilterDateValue
import io.f7z.spiti.domain.views.FilterField
import io.f7z.spiti.domain.views.FilterNode
import io.f7z.spiti.domain.views.FilterOperator
import io.f7z.spiti.domain.views.FilterValue
import io.f7z.spiti.domain.views.SavedView
import io.f7z.spiti.domain.views.SavedViewDocument
import io.f7z.spiti.domain.views.SavedViewEvaluator
import io.f7z.spiti.domain.views.SavedViewPresentation
import io.f7z.spiti.domain.views.SavedViewQueryWire
import io.f7z.spiti.domain.views.SavedViewResolution
import io.f7z.spiti.domain.views.SavedViewSort
import io.f7z.spiti.domain.views.SettingsNode
import io.f7z.spiti.domain.workspace.WorkspaceIndex
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.time.Instant
import java.time.ZoneId

class FileBackedSavedViewTests {
    @Test
    fun `file views read and write the Swift payload while keeping frontmatter and unknown keys`() {
        val markdown = """
            ---
            type: view
            icon: rectangle.split.3x1
            color: mint
            ---
            # Projects

            ```spiti-view
            {
                "where": {"all":[["type","=","note"],["path","under","Projects"]]},
                "sort": "-updatedAt",
                "viewAs": "kanban",
                "archived": "include",
                "kanbanConfig": {
                    "columns": [
                        {"id":"not-now","title":"Not Now","color":"slate","startsFolded":1,"rules":[]},
                        {"id":"done","title":"Done","color":"green","rules":[{"id":"done-status","key":"status","target":{"kind":"value","value":"done"}}]}
                    ],
                    "showMaybeColumn": 1,
                    "maybeStartsFolded": 1
                },
                "extensionData": {"a":true}
            }
            ```
        """.trimIndent()
        val path = "views/work.md"
        val view = checkNotNull(SavedViewDocument.parse(path, markdown))
        assertEquals(path, view.id)
        assertEquals("Projects", view.title)
        assertEquals("rectangle.split.3x1", view.icon)
        assertEquals(SavedViewPresentation.KANBAN, view.viewAs)
        assertEquals(ArchiveFilterMode.INCLUDE, view.archived)
        assertEquals(SavedViewSort.DEFAULT_RECENT, view.sort)
        assertFalse(view.isPinned)
        assertEquals(listOf("not-now", "__maybe__", "done"), view.effectiveKanbanConfig.columns.map { it.id })
        assertTrue(view.effectiveKanbanConfig.columns[1].startsFolded)
        assertTrue(view.effectiveKanbanConfig.columns[1].rules.isEmpty())

        val edited = view.copy(title = "Work", icon = null)
        val serialized = SavedViewDocument.serialize(edited, markdown)
        assertEquals("mint", NoteDocument(serialized).propertyValue("color"))
        assertNull(NoteDocument(serialized).propertyValue("icon"))
        val wire = Json.parseToJsonElement(checkNotNull(SavedViewDocument.extractViewBlockJSON(serialized))) as JsonObject
        assertEquals(JsonPrimitive("-updatedAt"), wire["sort"])
        assertEquals(Json.parseToJsonElement("""{"a":true}"""), wire["extensionData"])
        assertEquals(edited, SavedViewDocument.parse(path, serialized))
    }

    @Test
    fun `host attachments read Yams sequences and preserve adjacent source when replacing a view`() {
        val host = """
            ---
            color: blue
            views:
            - /views/base
            - id: next
              name: Next
              extends: /views/base
              archived: include
              viewAs: calendar
              sort: due
              where:
                all:
                - - due
                  - '>='
                  - [0, days, in the future]
                - any: [[tags, in, [urgent]], [mentions, in, [current_user]]]
              extra:
                useMemberColor: true
            project: North
            ---
            # Host
        """.trimIndent()
        val entries = SavedViewDocument.attachedViews(host)
        assertEquals(listOf("note:views/base.md", "overlay:next"), entries.map { it.id })
        val overlay = (entries[1] as AttachedViewSpec.Overlay).overlay
        assertEquals("views/base.md", overlay.extendsPath)
        assertEquals(SavedViewPresentation.CALENDAR, overlay.viewAs)
        val base = SavedViewDocument.parse("views/base.md", """
            ---
            type: view
            ---
            # Base
            ```spiti-view
            {"where":{"any":[["path","under","north"],["path","under","south"]]},"showMatchingCount":false}
            ```
        """.trimIndent())!!
        val result = SavedViewDocument.resolve(entries[1], "project.md") { base }
        val view = checkNotNull(result.resolvedView)
        assertEquals("project.md#view:next", view.id)
        assertEquals(5, view.filter.ruleCount)
        assertEquals(ArchiveFilterMode.INCLUDE, view.archived)
        assertFalse(view.showMatchingCount)
        assertEquals(SavedViewResolution.UnresolvedBase("views/base.md"), SavedViewDocument.resolve(entries.first(), "project.md") { null })
        assertEquals(
            SavedViewResolution.ChainedExtensionNotAllowed("views/base.md"),
            SavedViewDocument.resolve(entries[1], "project.md") { base.copy(extendsPath = "views/other.md") },
        )

        val updated = SavedViewDocument.settingAttachedViews(host, entries.reversed())
        assertEquals(entries.map { it.id }.reversed(), SavedViewDocument.attachedViews(updated).map { it.id })
        assertEquals(overlay.extraFields, (SavedViewDocument.attachedViews(updated).first() as AttachedViewSpec.Overlay).overlay.extraFields)
        assertEquals("blue", NoteDocument(updated).propertyValue("color"))
        assertEquals("North", NoteDocument(updated).propertyValue("project"))
        assertEquals("# Host", NoteDocument(updated).body)
        assertTrue(SavedViewDocument.attachedViews(SavedViewDocument.settingAttachedViews(updated, emptyList())).isEmpty())
    }

    @Test
    fun `relative date windows decode as editable rules and use local days across DST`() {
        val wire = Json.parseToJsonElement(
            """{"all":[{"all":[["due",">=",[0,"days","in the future"]],["due","<=",[1,"days","in the future"]]]}]}"""
        )
        val filter = SavedViewQueryWire.decodeFilter(wire)
        val rule = (filter.children.single() as FilterNode.Rule).rule
        assertEquals(FilterField.Due, rule.field)
        assertEquals(FilterOperator.EQUALS, rule.op)
        assertEquals(FilterValue.DateVal(FilterDateValue.Window(DateWindowDirection.NEXT, 1)), rule.value)
        assertEquals(wire, SavedViewQueryWire.encodeFilter(filter))
        val notes = mapOf(
            "sunday.md" to "---\ndue: 2026-03-08\n---\n# Sunday",
            "monday.md" to "---\ndue: 2026-03-09\n---\n# Monday",
        )
        val index = WorkspaceIndex.build(notes.keys.toList(), notes::getValue)
        val context = SavedViewEvaluator.Context(
            index = index,
            textForPath = notes::getValue,
            currentMemberId = null,
            now = Instant.parse("2026-03-08T04:30:00Z"),
            zoneId = ZoneId.of("America/New_York"),
        )
        val result = SavedViewEvaluator.evaluate(SavedView(title = "Next day", filter = filter), context = context)
        assertEquals(setOf("sunday.md"), result.matchingNotePaths)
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
        val index = WorkspaceIndex.build(notes.keys.toList(), notes::getValue)
        val context = SavedViewEvaluator.Context(index, notes::getValue, member)
        fun paths(query: String? = null, archive: ArchiveFilterMode = ArchiveFilterMode.EXCLUDE): Set<String> {
            val filter = SavedViewQueryWire.decodeFilter(query?.let { Json.parseToJsonElement(it) })
            return SavedViewEvaluator.evaluate(SavedView(title = "View", filter = filter, archived = archive), context = context).matchingNotePaths
        }
        assertEquals(setOf("assigned.md", "mentioned.md"), paths())
        assertEquals(setOf("assigned.md"), paths("""["assigned","in",["current_user"]]"""))
        assertEquals(setOf("mentioned.md"), paths("""["mentions","in",["current_user"]]"""))
        assertEquals(setOf("archive.md", "archive/child.md"), paths(archive = ArchiveFilterMode.ONLY))
        assertEquals(setOf("views/query.md"), paths("""["type","=","view"]"""))
        assertEquals("archive.md", index.entry("archive/child.md")?.archivedAncestorPath)
    }

    @Test
    fun `explicitly empty pins are distinct from unset pins and keep other settings intact`() {
        val original = checkNotNull(SettingsNode.fromJson(
            """{"pinned_by_person":{"friend":["old.md"],"legacy":{"keep":true}},"appearance":{"font":"serif"}}"""
        ))
        assertNull(original.pinnedPathsForPerson("local"))
        val updated = original.withPinnedPathsForPerson("local", emptyList())
        assertEquals(emptyList<String>(), updated.pinnedPathsForPerson("local"))
        assertEquals(listOf("old.md"), updated.pinnedPathsForPerson("friend"))
        assertEquals(
            Json.parseToJsonElement("""{"pinned_by_person":{"friend":["old.md"],"legacy":{"keep":true},"local":[]},"appearance":{"font":"serif"}}"""),
            Json.parseToJsonElement(checkNotNull(updated.toJsonString())),
        )
    }
}
