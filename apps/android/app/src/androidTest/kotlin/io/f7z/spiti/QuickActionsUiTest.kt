package io.f7z.spiti

import android.os.SystemClock
import android.view.KeyEvent
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.assertIsFocused
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import androidx.compose.ui.test.onAllNodesWithTag
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performTextInput
import androidx.compose.ui.test.performTextReplacement
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import io.f7z.spiti.domain.views.PathQuickAction
import io.f7z.spiti.domain.views.PathQuickActions
import io.f7z.spiti.domain.views.QuickActionProperty
import io.f7z.spiti.domain.views.SettingsNode
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.ExternalResource
import org.junit.rules.RuleChain
import org.junit.runner.RunWith

@RunWith(AndroidJUnit4::class)
class QuickActionsUiTest {
    private val app: SpitiApplication
        get() = InstrumentationRegistry.getInstrumentation().targetContext.applicationContext as SpitiApplication

    private val compose = createAndroidComposeRule<MainActivity>()

    @get:Rule
    val rules: RuleChain = RuleChain.outerRule(object : ExternalResource() {
        override fun before() {
            runBlocking { app.resetForInstrumentationTest(localFixture = true) }
        }
    }).around(compose)

    @Test
    fun settingsShowSharedActionsWhileLegacyPersonalOverridesStillRun() {
        val store = app.workspaceStore
        compose.runOnIdle { store.createGroup("Workshop", "Ada") }
        compose.waitUntil(15_000) { store.uiState.value.activeGroupId != null }
        val groupId = requireNotNull(store.uiState.value.activeGroupId)
        val shared = PathQuickAction(name = "Log a task", id = "log-task")
        val personal = shared.copy(name = "My task capture")
        compose.runOnIdle {
            val current = store.uiState.value
            val root = current.sharedPathSettings["/"] ?: SettingsNode()
            store.updateSharedPathSettings("/", PathQuickActions.withActions(root, listOf(shared)))
            store.updateLocalSettings(PathQuickActions.updatedPersonal(listOf(personal), "/", groupId, current.localSettings))
        }
        compose.waitUntil(10_000) {
            val current = store.uiState.value
            PathQuickActions.definedShared("/", current.sharedPathSettings).singleOrNull() == shared &&
                PathQuickActions.definedPersonal("/", groupId, current.localSettings).singleOrNull() == personal
        }

        compose.onNodeWithTag("note-more-menu").performClick()
        compose.onNodeWithText("Page Settings").performClick()
        compose.onNodeWithTag("page-settings-quick-actions").performClick()
        compose.onNodeWithText(shared.name).assertIsDisplayed()
        compose.onNodeWithText(personal.name).assertDoesNotExist()
        compose.onNodeWithText("Only for me").assertDoesNotExist()
        compose.onNodeWithText(shared.name).performClick()
        compose.onNodeWithText("Open for editing").assertDoesNotExist()
        compose.onNodeWithText("Cancel").performClick()
        compose.onNodeWithText("Done").performClick()

        compose.onNodeWithContentDescription("Quick Actions").performClick()
        compose.onNodeWithText(personal.name).assertIsDisplayed()
    }

    @Test
    fun pageActionCreatesAStoredNoteAndPaletteOpensFromTouchAndKeyboard() {
        val store = app.workspaceStore
        compose.runOnIdle { store.createGroup("Workshop", "Ada") }
        compose.waitUntil(15_000) { store.uiState.value.activeGroupId != null }
        val action = PathQuickAction(
            name = "Log a task",
            id = "log-task",
            targetPath = "/tasks",
            defaultTitle = "Task for {{parent}}",
            bodyTemplate = "Recorded by {{user}}.",
            properties = listOf(QuickActionProperty("status", "Open", listOf("Open", "Closed"))),
        )
        compose.runOnIdle {
            val current = store.uiState.value.sharedPathSettings["/"] ?: SettingsNode()
            store.updateSharedPathSettings("/", PathQuickActions.withActions(current, listOf(action)))
        }
        compose.waitUntil(10_000) {
            store.uiState.value.sharedPathSettings["/"]?.let(PathQuickActions::fromNode)?.isNotEmpty() == true
        }
        val original = store.uiState.value.notesMap
        fun openAction() {
            compose.onNodeWithContentDescription("Quick Actions").performClick()
            compose.onNodeWithText("Log a task").performClick()
            compose.onNodeWithTag("note-reading-title").assertIsFocused()
            compose.onNodeWithText("Recorded by Ada.").assertIsDisplayed()
        }
        openAction()
        compose.runOnIdle { compose.activity.onBackPressedDispatcher.onBackPressed() }
        compose.waitUntil(5_000) { store.uiState.value.destination.activeNotePath == "README.md" }
        assertEquals(original, store.uiState.value.notesMap)

        openAction()
        compose.onNodeWithTag("note-reading-title").performTextReplacement("Trip checklist")
        val path = "tasks/trip-checklist.md"
        compose.waitUntil(10_000) {
            store.uiState.value.destination.activeNotePath == path &&
                store.uiState.value.notesMap[path]?.contains("Recorded by Ada.") == true
        }
        assertTrue(store.uiState.value.notesMap[path].orEmpty().contains("Open"))
        compose.onNodeWithTag("note-reading-title").assertIsFocused()

        compose.onNodeWithTag("note-more-menu").performClick()
        compose.onNodeWithTag("open-command-palette").performClick()
        compose.onNodeWithTag("command-palette-search").performTextInput("copy markdown")
        compose.onNodeWithTag("command-copy-markdown").assertIsDisplayed().performClick()

        compose.runOnIdle {
            val now = SystemClock.uptimeMillis()
            compose.activity.dispatchKeyEvent(
                KeyEvent(now, now, KeyEvent.ACTION_DOWN, KeyEvent.KEYCODE_P, 0, KeyEvent.META_CTRL_ON),
            )
        }
        compose.waitUntil(10_000) { compose.onAllNodesWithTag("command-palette").fetchSemanticsNodes().isNotEmpty() }
        compose.onNodeWithTag("command-palette-search").assertIsDisplayed()
    }
}
