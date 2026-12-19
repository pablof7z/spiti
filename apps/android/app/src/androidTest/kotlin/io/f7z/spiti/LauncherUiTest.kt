package io.f7z.spiti

import android.os.SystemClock
import android.view.KeyEvent
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.assertTextContains
import androidx.compose.ui.test.hasAnyAncestor
import androidx.compose.ui.test.hasTestTag
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performTextInput
import androidx.compose.ui.test.performTextReplacement
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import kotlinx.coroutines.runBlocking
import org.junit.Rule
import org.junit.Test
import org.junit.rules.ExternalResource
import org.junit.rules.RuleChain
import org.junit.runner.RunWith

@RunWith(AndroidJUnit4::class)
class LauncherUiTest {
    private val instrumentation = InstrumentationRegistry.getInstrumentation()
    private val app: SpitiApplication
        get() = instrumentation.targetContext.applicationContext as SpitiApplication
    private val compose = createAndroidComposeRule<MainActivity>()

    @get:Rule
    val rules: RuleChain = RuleChain.outerRule(object : ExternalResource() {
        override fun before() {
            runBlocking { app.resetForInstrumentationTest(localFixture = true) }
        }
    }).around(compose)

    @Test
    fun scopedSearchSurvivesModeChangesAndPresetShortcutRestoresIt() {
        val store = app.workspaceStore
        compose.runOnIdle { store.createGroup("Camp", "Ada") }
        compose.waitUntil(15_000) { store.uiState.value.activeGroupId != null }
        compose.runOnIdle {
            store.createNoteAtPath("plans/README.md", "# Trip plans")
            store.createNoteAtPath("plans/packing.md", "# Packing list\n\nRemember the weekendmap.")
            store.createNoteAtPath("errands.md", "# Local errands\n\nAlso mentions weekendmap.")
        }
        compose.waitUntil(10_000) {
            store.uiState.value.notesMap.keys.containsAll(listOf("plans/README.md", "plans/packing.md", "errands.md"))
        }
        compose.runOnIdle { store.openNote("plans/README.md") }
        compose.waitUntil(10_000) { store.uiState.value.destination.activeNotePath == "plans/README.md" }

        compose.onNodeWithTag("shell-search-button").performClick()
        chooseMode("Search")
        compose.onNodeWithTag("launcher-scope-menu").performClick()
        compose.onNodeWithText("Current page and children").performClick()
        compose.onNodeWithTag("search-query-field").performTextInput("weekendmap")
        assertScopedSearch()

        chooseMode("Commands")
        compose.onNodeWithTag("command-palette-search").performTextInput("home")
        chooseMode("Search")
        assertScopedSearch()

        compose.onNodeWithTag("launcher-more").performClick()
        compose.onNodeWithText("Save launcher preset").performClick()
        compose.onNodeWithTag("launcher-preset-name").performTextInput("Scoped packing")
        compose.onNodeWithTag("launcher-save-preset").performClick()
        compose.onNodeWithTag("hotkey-capture").assertIsDisplayed()
        pressF9()

        chooseMode("Commands")
        pressF9()
        assertScopedSearch()

        compose.onNodeWithTag("search-close-button").performClick()
        pressF9()
        assertScopedSearch()

        compose.onNodeWithTag("launcher-more").performClick()
        compose.onNodeWithText("Manage launcher presets").performClick()
        compose.onNodeWithTag("launcher-remove-preset-Scoped packing").performClick()
    }

    @Test
    fun mosaicoCommandCollectsPathInTheSameLauncherBeforeOpeningEditor() {
        val store = app.workspaceStore
        compose.runOnIdle { store.createGroup("Camp", "Ada") }
        compose.waitUntil(15_000) { store.uiState.value.activeGroupId != null }
        compose.runOnIdle { store.pluginHost.setPluginEnabled("mosaico", true) }
        compose.waitUntil(10_000) { store.pluginHost.isPluginEnabled("mosaico") }

        compose.onNodeWithTag("shell-search-button").performClick()
        chooseMode("Commands")
        compose.onNodeWithTag("command-palette-search").performTextInput("mount mosaico")
        val command = compose.onNodeWithTag("command-plugin.mosaico.mount-view")
        command.performClick()

        compose.onNodeWithTag("workspace-launcher").assertIsDisplayed()
        compose.onNodeWithTag("launcher-plugin-input").assertTextContains("mosaico")
        compose.onNodeWithContentDescription("Close launcher").performClick()
        command.assertIsDisplayed().performClick()
        compose.onNodeWithTag("launcher-plugin-input").performTextReplacement("/fixture-mosaico")
        compose.onNodeWithTag("launcher-plugin-submit").performClick()

        compose.onNodeWithTag("mosaico-mount-path").assertTextContains("/fixture-mosaico")
        compose.onNodeWithTag("workspace-launcher").assertDoesNotExist()
    }

    private fun chooseMode(name: String) {
        compose.onNodeWithTag("launcher-mode-menu").performClick()
        compose.onNodeWithText(name).performClick()
    }

    private fun assertScopedSearch() {
        compose.onNodeWithTag("search-query-field").assertTextContains("weekendmap")
        compose.onNodeWithTag("launcher-scope-menu").assertTextContains("Trip plans")
        val inLauncher = hasAnyAncestor(hasTestTag("workspace-launcher"))
        compose.onNode(inLauncher and hasText("Packing list")).assertIsDisplayed()
        compose.onNode(inLauncher and hasText("Local errands")).assertDoesNotExist()
    }

    private fun pressF9() {
        compose.waitForIdle()
        val timestamp = SystemClock.uptimeMillis()
        instrumentation.sendKeySync(KeyEvent(timestamp, timestamp, KeyEvent.ACTION_DOWN, KeyEvent.KEYCODE_F9, 0))
        instrumentation.sendKeySync(KeyEvent(timestamp, timestamp, KeyEvent.ACTION_UP, KeyEvent.KEYCODE_F9, 0))
        compose.waitForIdle()
    }
}
