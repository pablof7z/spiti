package io.f7z.spiti.domain

import io.f7z.spiti.domain.markdown.NoteDocument
import io.f7z.spiti.domain.views.CommandPalette
import io.f7z.spiti.domain.views.CommandSearchItem
import io.f7z.spiti.domain.views.LayeredSettingsResolver
import io.f7z.spiti.domain.views.LocalSettingsDocument
import io.f7z.spiti.domain.views.PathQuickAction
import io.f7z.spiti.domain.views.PathQuickActions
import io.f7z.spiti.domain.views.QuickActionProperty
import io.f7z.spiti.domain.views.QuickActionScope
import io.f7z.spiti.domain.views.QuickActionSurface
import io.f7z.spiti.domain.views.SettingsNode
import org.junit.Assert.*
import org.junit.Test
import java.time.Instant
import java.time.ZoneId

class PathQuickActionsTest {
    @Test
    fun childActionAndLocalOverrideUseIphoneScopeRules() {
        val node = requireNotNull(SettingsNode.fromJson("""
            {"unknown":true,"children":{"Projects":{"quick_actions":{"new-bug":{
                "name":"New Bug","scope":"children","target_path":"bugs","default_title":"Bug in {{parent}}",
                "properties":[{"key":"status","allowed_values":["Open","Closed"]}],"open_in_edit_mode":false,"future_field":true
            }}}}}
        """.trimIndent()))
        val shared = mapOf("/" to node)
        val direct = PathQuickActions.resolve(
            "/projects/Spiti", QuickActionSurface.PAGE, "group", LocalSettingsDocument(), shared,
        ).single()
        assertEquals("/projects/Spiti", direct.anchor)
        assertEquals("projects/Spiti/bugs", direct.targetDirectory)
        assertTrue(PathQuickActions.resolve(
            "/projects/spiti/ideas", QuickActionSurface.PAGE, "group", LocalSettingsDocument(), shared,
        ).isEmpty())
        val local = PathQuickActions.updatedPersonal(
            listOf(direct.action.copy(name = "My Bug")), "/projects", "group", LocalSettingsDocument(),
        )
        val descendant = PathQuickActions.resolve(
            "/projects/spiti/ideas", QuickActionSurface.PALETTE, "group", local, shared,
        ).single()
        assertTrue(descendant.personal)
        assertEquals("/projects/spiti", descendant.anchor)
        assertEquals("My Bug", descendant.action.name)

        val target = LayeredSettingsResolver.target("projects.md")
        val edited = PathQuickActions.updatedShared(listOf(direct.action.copy(name = "Issue")), target, shared)
        val updated = requireNotNull(edited["/"])
        assertTrue(updated.raw.containsKey("unknown"))
        assertTrue(updated.toJsonString().orEmpty().contains("future_field"))
        assertFalse(updated.toJsonString().orEmpty().contains("open_in_edit_mode"))
        assertEquals("Issue", PathQuickActions.definedShared("/projects", mapOf("/" to updated)).single().name)
    }

    @Test
    fun targetsAreBoundedAndTemplatesPreferWorkspaceRelativePaths() {
        assertNull(PathQuickActions.targetDirectory("../escape", "/projects/spiti"))
        assertNull(PathQuickActions.targetDirectory("bad\\directory", "/projects/spiti"))
        assertNull(PathQuickActions.targetDirectory("private/NUL", "/projects/spiti"))
        assertEquals("shared/bugs", PathQuickActions.targetDirectory("/shared//./bugs", "/projects/spiti"))
        assertEquals(
            listOf("templates/bug.md", "projects/spiti/templates/bug.md", "projects/templates/bug.md"),
            PathQuickActions.templateCandidates("templates/bug.md", "/projects", "/projects/spiti"),
        )
        assertEquals(emptyList<String>(), PathQuickActions.templateCandidates("../bug.md", "/", "/"))
    }

    @Test
    fun renderExpandsCurrentContextAndRejectsPrivilegedTemplateFields() {
        val action = PathQuickAction(
            name = "New Bug",
            defaultTitle = "{{parent}}: {{date}}",
            bodyTemplate = "Inline fallback",
            properties = listOf(
                QuickActionProperty("status", "Open", listOf("Open", "Closed")),
                QuickActionProperty("archived", "true"),
            ),
        )
        val template = "---\ntype: bug\narchived: true\nstatus: Pending\nlong: |\n  paragraph\n---\n# Old title\n\nReport by {{user}}.\n"
        val result = PathQuickActions.render(action, template, PathQuickActions.RenderContext(
            "Spiti", "spiti", "Ada", null, Instant.parse("2026-12-16T00:01:00Z"), ZoneId.of("America/New_York"),
        ))
        val doc = NoteDocument(result.markdown)
        assertEquals("Spiti: 2026-12-15", doc.title)
        assertEquals("bug", doc.noteType)
        assertEquals("Open", doc.propertyValue("status"))
        assertNull(doc.propertyValue("created_at"))
        assertNull(doc.propertyValue("Created by"))
        assertFalse(doc.isArchived)
        assertTrue(doc.body.contains("Report by Ada."))
        assertFalse(doc.body.contains("Inline fallback"))
    }

    @Test
    fun editableTemplatesPreserveScalarsAndApplyTypedOverrides() {
        val template = "---\nType: meeting\nreply: \"yes\"\ndate-range: 2026-12-16 to 2026-12-17\n---\n# Meeting\n"
        val action = PathQuickAction(
            name = "New Meeting",
            properties = listOf(
                QuickActionProperty("type", allowedValues = listOf("meeting", "report")),
                QuickActionProperty("date", "{{datetime}}"),
            ),
        )
        val result = PathQuickActions.render(action, template, PathQuickActions.RenderContext(
            "Spiti", "spiti", "Ada", null, Instant.parse("2026-12-16T12:00:00Z"), ZoneId.of("UTC"),
        ))
        val doc = NoteDocument(result.markdown)
        assertEquals("", doc.propertyValue("type"))
        assertEquals("yes", doc.propertyValue("reply"))
        assertEquals("2026-12-16", doc.calendarDateString)
        assertEquals("2026-12-16 to 2026-12-17", doc.dateRangeString)
    }

    @Test
    fun nonAncestorAbsoluteTargetCanDefineAChoiceForItsNoteType() {
        val item = PathQuickAction(
            "Bug", "new-bug", scope = QuickActionScope.CHILDREN, targetPath = "/bugs",
            properties = listOf(
                QuickActionProperty("type", "bug"), QuickActionProperty("Status", allowedValues = listOf("Open", "open", "Closed")),
            ),
        )
        val shared = mapOf("/projects" to PathQuickActions.withActions(SettingsNode(), listOf(item)))
        assertEquals(listOf("Open", "Closed"), PathQuickActions.allowedPropertyValues(
            "bugs/one.md", "bug", "group", LocalSettingsDocument(), shared,
        )["status"])
        assertTrue(PathQuickActions.allowedPropertyValues("bugs/one.md", "task", "group", LocalSettingsDocument(), shared).isEmpty())
        assertTrue(PathQuickActions.allowedPropertyValues("bugs2/one.md", "bug", "group", LocalSettingsDocument(), shared).isEmpty())
    }

    @Test
    fun commandPaletteSearchesAcrossFieldsAndCyclesSelection() {
        val commands = listOf(
            CommandSearchItem("save", "Save note", "Note"),
            CommandSearchItem("link", "Copy Spiti link", "Clipboard", keywords = listOf("share URL")),
        )
        assertEquals("link", CommandPalette.filter(commands, "share copy", emptyList()).single().item.id)
        val recents = CommandPalette.filter(commands, "", listOf("link"))
        assertEquals(listOf("link", "save"), recents.map { it.item.id })
        assertEquals("link", CommandPalette.move("save", 1, recents))
    }
}
