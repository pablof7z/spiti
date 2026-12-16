package io.f7z.spiti

import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.hasAnyDescendant
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.isOn
import androidx.compose.ui.test.isToggleable
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import androidx.compose.ui.test.onAllNodesWithTag
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onFirst
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.test.performTextInput
import androidx.compose.ui.test.performTextReplacement
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import io.f7z.spiti.domain.invites.NotesInviteLinkParser
import kotlinx.coroutines.runBlocking
import org.junit.Rule
import org.junit.Test
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.rules.ExternalResource
import org.junit.rules.RuleChain
import org.junit.runner.RunWith

@RunWith(AndroidJUnit4::class)
class OnboardingAndShellUiTest {

    private val resetRule = object : ExternalResource() {
        override fun before() {
            val targetContext = InstrumentationRegistry.getInstrumentation().targetContext
            val app = targetContext.applicationContext as SpitiApplication
            runBlocking {
                app.resetForInstrumentationTest(localFixture = true)
            }
        }
    }

    private val composeRule = createAndroidComposeRule<MainActivity>()

    @get:Rule
    val ruleChain: RuleChain = RuleChain.outerRule(resetRule).around(composeRule)

    @Test
    fun onboardingCreateGroupAndDrawerNavigation() {
        composeRule.waitUntil(10_000) {
            composeRule.onAllNodesWithTag("onboarding-create-group").fetchSemanticsNodes().isNotEmpty()
        }

        // Verify Join a Group options (QR scanner + manual link paste)
        composeRule.onNodeWithTag("onboarding-join-group").performClick()
        composeRule.onNodeWithTag("join-scan-qr").assertIsDisplayed()
        composeRule.onNodeWithTag("join-link-input").assertIsDisplayed()
        composeRule.onNodeWithTag("join-paste-link").assertIsDisplayed()
        composeRule.onNodeWithContentDescription("Back").performClick()

        // Complete Create a Group onboarding
        createGroupFromOnboarding(groupName = "Casa Athens", displayName = "Pablo")

        // Verify sidebar / split-pane navigation
        openSidebarIfCompact()
        composeRule.onNodeWithTag("sidebar-group-switcher").assertIsDisplayed()
        composeRule.onNode(
            hasText("Casa Athens") and androidx.compose.ui.test.hasTestTag("sidebar-group-switcher")
        ).assertIsDisplayed()
        composeRule.onNodeWithTag("sidebar-home").assertIsDisplayed()
        composeRule.onNodeWithTag("sidebar-agent").assertIsDisplayed()

        composeRule.onNodeWithText("Todos").performClick()
        composeRule.onNodeWithText("No open todos").assertIsDisplayed()

        openSidebarIfCompact()
        composeRule.onNodeWithText("Calendar").performClick()
        composeRule.waitUntil(10_000) {
            composeRule.onAllNodesWithText("No events on this day").fetchSemanticsNodes().isNotEmpty() ||
                composeRule.onAllNodesWithText("No dated notes or events").fetchSemanticsNodes().isNotEmpty()
        }

        openSidebarIfCompact()
        composeRule.onNodeWithText("Contacts").performClick()
        composeRule.onNodeWithText("No contacts yet").assertIsDisplayed()

        openSidebarIfCompact()
        composeRule.onNodeWithTag("sidebar-home").performClick()
        composeRule.onNodeWithTag("note-edit-toggle").assertIsDisplayed()
    }

    @Test
    fun createEditNoteToggleChecklistAndAppearInNotesTree() {
        createGroupFromOnboarding(groupName = "Family Home", displayName = "Elena")

        // Create a new note and enter editing mode
        composeRule.onNodeWithTag("shell-new-note-button").performClick()
        composeRule.waitUntil(10_000) {
            composeRule.onAllNodesWithTag("note-editor-field").fetchSemanticsNodes().isNotEmpty()
        }

        val editor = composeRule.onNodeWithTag("note-editor-field")
        editor.performTextReplacement("# Groceries\n\n- [ ] Whole milk #shop\n- [ ] Olive oil")
        composeRule.onNodeWithTag("toolbar-done").performClick()

        // Reading mode renders title and checklist items
        composeRule.waitUntil(10_000) {
            composeRule.onAllNodesWithText("Whole milk #shop").fetchSemanticsNodes().isNotEmpty()
        }
        composeRule.onNodeWithText("Whole milk #shop").assertIsDisplayed()
        composeRule.onNodeWithText("Olive oil").assertIsDisplayed()

        // Toggle the first checklist item directly in Reading mode (toggleAndSort moves checked items down)
        composeRule.onAllNodes(isToggleable()).onFirst().performClick()
        composeRule.waitUntil(10_000) {
            composeRule.onAllNodes(isToggleable() and isOn()).fetchSemanticsNodes().isNotEmpty()
        }

        // Verify the created note shows in the Notes sidebar tree
        openSidebarIfCompact()
        composeRule.onNodeWithTag("sidebar-note-new-note.md").performScrollTo().assertIsDisplayed()
        composeRule.onNode(
            hasText("Groceries") and androidx.compose.ui.test.hasTestTag("sidebar-note-new-note.md")
        ).assertIsDisplayed()
    }

    @Test
    fun dirtyNoteBelongsToTheGroupWhereItWasEdited() {
        createGroupFromOnboarding(groupName = "First Group", displayName = "Elena")
        val app = InstrumentationRegistry.getInstrumentation().targetContext.applicationContext as SpitiApplication
        val store = app.workspaceStore
        val firstGroup = requireNotNull(store.uiState.value.activeGroupId)
        store.createGroup("Second Group", "Elena")
        composeRule.waitUntil(10_000) { store.uiState.value.activeGroupName == "Second Group" }
        val secondGroup = requireNotNull(store.uiState.value.activeGroupId)
        val secondOriginal = store.uiState.value.notesMap["README.md"]
        store.switchGroup(firstGroup)
        composeRule.waitUntil(10_000) { store.uiState.value.activeGroupId == firstGroup }

        composeRule.onNodeWithTag("note-edit-toggle").performClick()
        val draft = "# First Group\n\nEdited in the first group"
        composeRule.onNodeWithTag("note-editor-field").performTextReplacement(draft)
        composeRule.runOnIdle { store.switchGroup(secondGroup) }
        composeRule.waitUntil(10_000) { store.uiState.value.activeGroupId == secondGroup }
        assertEquals(secondOriginal, store.uiState.value.notesMap["README.md"])

        store.switchGroup(firstGroup)
        composeRule.waitUntil(10_000) { store.uiState.value.activeGroupId == firstGroup }
        assertEquals(draft, store.uiState.value.notesMap["README.md"])
    }

    @Test
    fun noteLinkWaitsForTheSavedGroupRegistry() {
        createGroupFromOnboarding(groupName = "Linked Group", displayName = "Elena")
        val app = InstrumentationRegistry.getInstrumentation().targetContext.applicationContext as SpitiApplication
        val store = app.workspaceStore
        val targetGroup = requireNotNull(store.uiState.value.activeGroupId)
        store.createGroup("Other Group", "Elena")
        composeRule.waitUntil(10_000) { store.uiState.value.activeGroupName == "Other Group" }

        runBlocking { store.resetForTest(localFixture = true) }
        val link = requireNotNull(NotesInviteLinkParser.buildNoteDeepLinkUrl(targetGroup, "README.md"))
        composeRule.runOnIdle {
            store.handleIncomingLink(link)
            assertNull(store.uiState.value.errorMessage)
        }
        runBlocking { store.reloadAfterTestReset() }
        composeRule.waitUntil(10_000) { store.uiState.value.activeGroupId == targetGroup }
        assertEquals("# Linked Group\n", store.uiState.value.notesMap["README.md"])
    }

    @Test
    fun settingsProfileMembersInvitePropertiesAndDevices() {
        createGroupFromOnboarding(groupName = "Studio", displayName = "Pablo")

        openSidebarIfCompact()
        composeRule.onNodeWithTag("sidebar-settings-button").performClick()

        // Update Profile name
        composeRule.onNodeWithTag("settings-profile-row").performClick()
        composeRule.onNodeWithTag("settings-profile-name-input").performTextReplacement("Pablo F.")
        composeRule.onNodeWithTag("settings-profile-save").performClick()

        composeRule.waitUntil(10_000) {
            composeRule.onAllNodesWithTag("settings-groups-row").fetchSemanticsNodes().isNotEmpty() &&
                composeRule.onAllNodesWithText("Pablo F.").fetchSemanticsNodes().isNotEmpty()
        }

        // Open Groups -> Active Group -> Members -> Generate Invite QR
        composeRule.onNodeWithTag("settings-groups-row").performScrollTo().performClick()
        composeRule.onNodeWithText("Studio").performClick()
        composeRule.onNodeWithTag("group-name-input").assertIsDisplayed()
        composeRule.onNodeWithTag("group-members-row").performClick()

        composeRule.onNodeWithTag("group-invite-member-button").performClick()
        composeRule.onNodeWithTag("invite-recipient-name").performTextInput("Maria")
        composeRule.onNodeWithTag("invite-create-button").performClick()
        composeRule.waitUntil(10_000) {
            composeRule.onAllNodesWithTag("invite-qr-image").fetchSemanticsNodes().isNotEmpty()
        }
        composeRule.onNodeWithTag("invite-qr-image").assertIsDisplayed()
        composeRule.onNodeWithText("Done").performClick()

        composeRule.onNodeWithContentDescription("Actions for Maria").performClick()
        composeRule.onNodeWithText("Hide").performClick()
        composeRule.waitUntil(10_000) {
            composeRule.onAllNodesWithText("Maria").fetchSemanticsNodes().isEmpty()
        }
        composeRule.onNodeWithText("Maria").assertDoesNotExist()
        composeRule.onNodeWithContentDescription("Show hidden members").performClick()
        composeRule.onNodeWithContentDescription("Actions for Maria").performClick()
        composeRule.onNodeWithText("Unhide").performClick()
        composeRule.onNodeWithContentDescription("Hide hidden members").performClick()
        composeRule.waitUntil(10_000) {
            composeRule.onAllNodesWithText("Maria").fetchSemanticsNodes().isNotEmpty()
        }
        composeRule.onNodeWithText("Maria").assertIsDisplayed()

        // Back to Group Detail -> Group Properties (auto_hide_properties)
        composeRule.onNodeWithContentDescription("Back").performClick()
        composeRule.onNodeWithTag("group-properties-row").performClick()
        composeRule.onNodeWithTag("group-property-add-input").performTextInput("category")
        composeRule.onNodeWithTag("group-property-add-button").performClick()
        composeRule.waitUntil(10_000) {
            composeRule.onAllNodesWithText("category").fetchSemanticsNodes().isNotEmpty()
        }
        composeRule.onNodeWithText("category").assertIsDisplayed()

        // Navigate back to Settings root -> Devices
        composeRule.onNodeWithContentDescription("Back").performClick()
        composeRule.onNodeWithContentDescription("Back").performClick()
        composeRule.onNodeWithContentDescription("Back").performClick()

        composeRule.onNodeWithTag("settings-devices-row").performScrollTo().performClick()
        composeRule.onNodeWithTag("devices-add-button").assertIsDisplayed()
        composeRule.onNodeWithTag("devices-link-existing-button").assertIsDisplayed()
        composeRule.waitUntil(10_000) {
            composeRule.onAllNodesWithText("This device", substring = true).fetchSemanticsNodes().isNotEmpty()
        }
    }

    private fun createGroupFromOnboarding(groupName: String, displayName: String) {
        composeRule.waitUntil(10_000) {
            composeRule.onAllNodesWithTag("onboarding-create-group").fetchSemanticsNodes().isNotEmpty()
        }
        composeRule.onNodeWithTag("onboarding-create-group").performClick()
        composeRule.onNodeWithTag("create-group-name").performTextInput(groupName)
        composeRule.onNodeWithTag("create-group-display-name").performTextInput(displayName)
        composeRule.onNodeWithTag("create-group-submit").performClick()
        composeRule.waitUntil(15_000) {
            composeRule.onAllNodesWithTag("shell-new-note-button").fetchSemanticsNodes().isNotEmpty()
        }
    }

    private fun openSidebarIfCompact() {
        if (composeRule.onAllNodesWithTag("sidebar-open-button").fetchSemanticsNodes().isNotEmpty()) {
            composeRule.onNodeWithTag("sidebar-open-button").performClick()
        }
        composeRule.waitUntil(10_000) {
            composeRule.onAllNodesWithTag("sidebar-home").fetchSemanticsNodes().isNotEmpty()
        }
    }
}
