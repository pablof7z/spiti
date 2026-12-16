package io.f7z.spiti

import android.os.Build
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import androidx.compose.ui.test.onAllNodesWithTag
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performTextReplacement
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertNull
import org.junit.Assume.assumeTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.ExternalResource
import org.junit.rules.RuleChain
import org.junit.runner.RunWith
import java.io.File

@RunWith(AndroidJUnit4::class)
class LiveAppExchangeUiTest {
    private val invite = InstrumentationRegistry.getArguments().getString("spitiLiveAppInvite").orEmpty()
    private val resetRule = object : ExternalResource() {
        override fun before() {
            assumeTrue("Requires a disposable emulator and an invite from the iPhone app", invite.isNotBlank())
            check(Build.HARDWARE == "ranchu") { "Use a disposable Android emulator" }
            val app = InstrumentationRegistry.getInstrumentation()
                .targetContext.applicationContext as SpitiApplication
            runBlocking { app.resetForInstrumentationTest(localFixture = false) }
        }
    }
    private val composeRule = createAndroidComposeRule<MainActivity>()

    @get:Rule
    val rules: RuleChain = RuleChain.outerRule(resetRule).around(composeRule)

    @Test
    fun joinIphoneGroupAndExchangeNotes() {
        val app = InstrumentationRegistry.getInstrumentation()
            .targetContext.applicationContext as SpitiApplication
        composeRule.waitUntil(20_000) {
            composeRule.onAllNodesWithTag("onboarding-join-group").fetchSemanticsNodes().isNotEmpty()
        }
        composeRule.onNodeWithTag("onboarding-join-group").performClick()
        composeRule.onNodeWithTag("join-link-input").performTextReplacement(invite)
        composeRule.onNodeWithTag("join-submit").performClick()
        composeRule.waitUntil(90_000) {
            app.workspaceStore.uiState.value.errorMessage != null ||
                composeRule.onAllNodesWithTag("shell-new-note-button").fetchSemanticsNodes().isNotEmpty()
        }
        assertNull("Android could not join the synthetic iPhone group", app.workspaceStore.uiState.value.errorMessage)
        composeRule.waitUntil(40_000) {
            composeRule.onAllNodesWithText("iPhone live exchange marker", substring = true)
                .fetchSemanticsNodes().isNotEmpty()
        }

        composeRule.onNodeWithTag("shell-new-note-button").performClick()
        composeRule.onNodeWithTag("note-reading-title").performTextReplacement("Android Live Note")
        composeRule.onNodeWithTag("empty-note-edit-button").performClick()
        composeRule.onNodeWithTag("note-editor-field").performTextReplacement("Android live exchange marker")
        composeRule.onNodeWithTag("toolbar-done").performClick()
        composeRule.onNodeWithText("Android live exchange marker").assertIsDisplayed()
        val files = InstrumentationRegistry.getInstrumentation().targetContext.filesDir
        composeRule.waitUntil(150_000) { File(files, "spiti-iphone-received").isFile }
    }
}
