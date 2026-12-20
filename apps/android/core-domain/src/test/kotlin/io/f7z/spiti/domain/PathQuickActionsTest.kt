package io.f7z.spiti.domain

import io.f7z.spiti.domain.markdown.NoteDocument
import io.f7z.spiti.domain.views.CommandPalette
import io.f7z.spiti.domain.views.CommandSearchItem
import io.f7z.spiti.domain.views.LayeredSettingsResolver
import io.f7z.spiti.domain.views.LocalSettingsDocument
import io.f7z.spiti.domain.views.PathQuickAction
import io.f7z.spiti.domain.views.PathQuickActions
import io.f7z.spiti.domain.views.QuickActionProperty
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
                "properties":[{"key":"status","value":"Open"}],"open_in_edit_mode":false,"future_field":true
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
    fun editingSharedActionsKeepsTemplateReferencesAndRunsOnlyInlineActions() {
        val node = requireNotNull(SettingsNode.fromJson("""
            {"quick_actions":{
                "brief":{"name":"Brief","template_path":"/templates/brief"},
                "plain":{"name":"Plain","body_template":"Inline body"}
            }}
        """.trimIndent()))
        val actions = requireNotNull(PathQuickActions.fromNode(node))
        val edited = PathQuickActions.withActions(node, actions.map {
            if (it.id == "brief") it.copy(name = "Project brief") else it
        })
        val saved = requireNotNull(PathQuickActions.fromNode(edited)).first { it.id == "brief" }
        assertEquals("/templates/brief", saved.templatePath)
        assertEquals("Project brief", saved.name)
        assertEquals(listOf("plain"), PathQuickActions.resolve(
            "/", QuickActionSurface.PAGE, "group", LocalSettingsDocument(), mapOf("/" to edited),
        ).map { it.action.id })
    }

    @Test
    fun targetsAreBoundedAndRejectTraversal() {
        assertNull(PathQuickActions.targetDirectory("../escape", "/projects/spiti"))
        assertNull(PathQuickActions.targetDirectory("bad\\directory", "/projects/spiti"))
        assertNull(PathQuickActions.targetDirectory("private/NUL", "/projects/spiti"))
        assertEquals("shared/bugs", PathQuickActions.targetDirectory("/shared//./bugs", "/projects/spiti"))
    }

    @Test
    fun renderExpandsCurrentContextAndRejectsPrivilegedFields() {
        val action = PathQuickAction(
            name = "New Bug",
            defaultTitle = "{{parent}}: {{date}}",
            bodyTemplate = "Report by {{user}}.\n",
            properties = listOf(
                QuickActionProperty("type", "bug"),
                QuickActionProperty("status", "Open"),
                QuickActionProperty("archived", "true"),
                QuickActionProperty("empty-key", null),
            ),
        )
        val result = PathQuickActions.render(action, PathQuickActions.RenderContext(
            "Spiti", "spiti", "Ada", null, Instant.parse("2026-12-16T00:01:00Z"), ZoneId.of("America/New_York"),
        ))
        val doc = NoteDocument(result.markdown)
        assertEquals("Spiti: 2026-12-15", doc.title)
        assertEquals("bug", doc.noteType)
        assertEquals("Open", doc.propertyValue("status"))
        assertNull(doc.propertyValue("empty-key"))
        assertNull(doc.propertyValue("created_at"))
        assertNull(doc.propertyValue("Created by"))
        assertFalse(doc.isArchived)
        assertTrue(doc.body.contains("Report by Ada."))
    }

    @Test
    fun renderAppliesTypedDateProperty() {
        val action = PathQuickAction(
            name = "New Meeting",
            properties = listOf(
                QuickActionProperty("type", "meeting"),
                QuickActionProperty("date", "{{datetime}}"),
            ),
        )
        val result = PathQuickActions.render(action, PathQuickActions.RenderContext(
            "Spiti", "spiti", "Ada", null, Instant.parse("2026-12-16T12:00:00Z"), ZoneId.of("UTC"),
        ))
        val doc = NoteDocument(result.markdown)
        assertEquals("meeting", doc.noteType)
        assertEquals("2026-12-16", doc.calendarDateString)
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
