package io.f7z.spiti

import android.os.SystemClock
import android.view.KeyEvent
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import androidx.compose.ui.test.onAllNodesWithTag
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performTextInput
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import io.f7z.spiti.domain.views.PathQuickAction
import io.f7z.spiti.domain.views.PathQuickActions
import io.f7z.spiti.domain.views.QuickActionProperty
import io.f7z.spiti.domain.views.SettingsNode
import kotlinx.coroutines.runBlocking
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
            openInEditMode = false,
        )
        compose.runOnIdle {
            val current = store.uiState.value.sharedPathSettings["/"] ?: SettingsNode()
            store.updateSharedPathSettings("/", PathQuickActions.withActions(current, listOf(action)))
        }
        compose.waitUntil(10_000) {
            store.uiState.value.sharedPathSettings["/"]?.let(PathQuickActions::fromNode)?.isNotEmpty() == true
        }
        compose.onNodeWithContentDescription("Quick Actions").performClick()
        compose.onNodeWithText("Log a task").performClick()

        val path = "tasks/task-for-workshop.md"
        compose.waitUntil(10_000) {
            store.uiState.value.destination.activeNotePath == path &&
                store.uiState.value.notesMap[path]?.contains("Recorded by Ada.") == true
        }
        assertTrue(store.uiState.value.notesMap[path].orEmpty().contains("Open"))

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
