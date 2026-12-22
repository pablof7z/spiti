package io.f7z.spiti.ui.commands

import io.f7z.spiti.domain.views.LocalSettingsDocument
import io.f7z.spiti.domain.views.PathQuickAction
import io.f7z.spiti.domain.views.PathQuickActions
import io.f7z.spiti.domain.views.QuickActionSurface
import io.f7z.spiti.domain.views.QuickActionPathIdentity
import io.f7z.spiti.domain.views.TemplateNoteReference
import io.f7z.spiti.domain.views.SettingsNode
import io.f7z.spiti.state.WorkspaceUiState
import io.f7z.spiti.state.launchableInWorkspace
import io.f7z.spiti.state.prepareQuickActionDraft
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class WorkspaceQuickActionsTest {
    @Test
    fun templateOverrideDoesNotExposeTheShadowedInlineAction() {
        val shared = PathQuickActions.withActions(SettingsNode(), listOf(
            PathQuickAction(name = "Shared brief", id = "brief", bodyTemplate = "Inline fallback"),
            PathQuickAction(name = "Plain action", id = "plain", bodyTemplate = "Plain body"),
        ))
        val local = PathQuickActions.updatedPersonal(
            listOf(PathQuickAction(name = "Template brief", id = "brief", templatePath = TemplateNoteReference("/templates/brief"))),
            "/", "group", LocalSettingsDocument(),
        )
        val resolved = PathQuickActions.resolve(listOf(QuickActionPathIdentity("/", "/")), QuickActionSurface.PAGE, "group", local, mapOf("/" to shared)) { _, _ -> "" }
        val template = resolved.single { it.action.id == "brief" }
        assertEquals("/templates/brief", template.action.templatePath?.path)
        assertNull(prepareQuickActionDraft(WorkspaceUiState(), template) { error("Unavailable actions must not resolve a path") })
        assertEquals(listOf("plain"), resolved.launchableInWorkspace().map { it.action.id })
    }
}
