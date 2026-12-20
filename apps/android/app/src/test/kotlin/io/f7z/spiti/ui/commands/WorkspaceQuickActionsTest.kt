package io.f7z.spiti.ui.commands

import io.f7z.spiti.domain.views.LocalSettingsDocument
import io.f7z.spiti.domain.views.PathQuickAction
import io.f7z.spiti.domain.views.PathQuickActions
import io.f7z.spiti.domain.views.QuickActionSurface
import io.f7z.spiti.domain.views.SettingsNode
import org.junit.Assert.assertEquals
import org.junit.Test

class WorkspaceQuickActionsTest {
    @Test
    fun templateOverrideDoesNotExposeTheShadowedInlineAction() {
        val shared = PathQuickActions.withActions(SettingsNode(), listOf(
            PathQuickAction(name = "Shared brief", id = "brief", bodyTemplate = "Inline fallback"),
            PathQuickAction(name = "Plain action", id = "plain", bodyTemplate = "Plain body"),
        ))
        val local = PathQuickActions.updatedPersonal(
            listOf(PathQuickAction(name = "Template brief", id = "brief", templatePath = "/templates/brief")),
            "/", "group", LocalSettingsDocument(),
        )
        val resolved = PathQuickActions.resolve("/", QuickActionSurface.PAGE, "group", local, mapOf("/" to shared))
        assertEquals("/templates/brief", resolved.single { it.action.id == "brief" }.action.templatePath)
        assertEquals(listOf("plain"), resolved.launchableInWorkspace().map { it.action.id })
    }
}
