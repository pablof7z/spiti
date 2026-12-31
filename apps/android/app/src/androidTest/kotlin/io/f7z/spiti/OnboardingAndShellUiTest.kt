package io.f7z.spiti

import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.assertTextContains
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
import androidx.compose.ui.test.longClick
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performTouchInput
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.test.performTextInput
import androidx.compose.ui.test.performTextReplacement
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.espresso.Espresso.pressBack
import androidx.test.platform.app.InstrumentationRegistry
import io.f7z.spiti.domain.invites.NotesInviteLinkParser
import io.f7z.spiti.domain.views.WorkspaceTodoItem
import io.f7z.spiti.state.WorkspaceDestination
import kotlinx.coroutines.runBlocking
import org.junit.Rule
import org.junit.Test
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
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
        pressBack()
        composeRule.onNodeWithTag("onboarding-create-group").assertIsDisplayed()

        // Complete Create a Group onboarding
        createGroupFromOnboarding(groupName = "Casa Athens", displayName = "Pablo")

        // Verify sidebar / split-pane navigation
        openSidebarIfCompact()
        composeRule.onNodeWithTag("sidebar-group-switcher").assertIsDisplayed()
        composeRule.onNode(
            hasText("Casa Athens") and androidx.compose.ui.test.hasTestTag("sidebar-group-switcher")
        ).assertIsDisplayed()
        composeRule.onNodeWithTag("sidebar-home").assertIsDisplayed()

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
        composeRule.onNodeWithTag("note-edit-toggle").assertDoesNotExist()
        composeRule.onNodeWithText("New Note").assertIsDisplayed()
    }

    @Test
    fun createEditNoteToggleChecklistAndAppearInNotesTree() {
        createGroupFromOnboarding(groupName = "Family Home", displayName = "Elena")

        // Edit the title and body directly in the note.
        composeRule.onNodeWithTag("shell-new-note-button").performClick()
        composeRule.waitUntil(10_000) {
            composeRule.onAllNodesWithText("New Note").fetchSemanticsNodes().isNotEmpty()
        }
        composeRule.onNodeWithTag("note-reading-title").performTextReplacement("Groceries")
        composeRule.onNodeWithTag("empty-note-edit-button").performClick()
        composeRule.onNodeWithTag("note-editor-field")
            .performTextReplacement("- [ ] Whole milk #shop\n- [ ] Olive oil")
        composeRule.onNodeWithTag("toolbar-done").performClick()

        // Done keeps the document mounted and reveals the new checklist widget.
        composeRule.waitUntil(10_000) {
            composeRule.onAllNodesWithText("Whole milk #shop").fetchSemanticsNodes().isNotEmpty()
        }
        composeRule.onNodeWithText("Whole milk #shop").assertIsDisplayed()
        composeRule.onNodeWithText("Olive oil").assertIsDisplayed()

        // Toggle the item directly without focusing a text field.
        composeRule.onAllNodes(isToggleable()).onFirst().performClick()
        composeRule.waitUntil(10_000) {
            composeRule.onAllNodes(isToggleable() and isOn()).fetchSemanticsNodes().isNotEmpty()
        }

        // Verify the created note shows in the Notes sidebar tree
        openSidebarIfCompact()
        composeRule.onNodeWithTag("sidebar-note-groceries.md").performScrollTo().assertIsDisplayed()
        composeRule.onNode(
            hasText("Groceries") and androidx.compose.ui.test.hasTestTag("sidebar-note-groceries.md")
        ).assertIsDisplayed()
    }

    @Test
    fun untouchedNewNoteAndQuickOpenDraftsStayOutOfTheWorkspace() {
        createGroupFromOnboarding(groupName = "Workshop", displayName = "Elena")
        val store = (composeRule.activity.application as SpitiApplication).workspaceStore
        val original = store.uiState.value.notesMap

        composeRule.onNodeWithTag("shell-new-note-button").performClick()
        composeRule.onNodeWithTag("note-reading-title").assertIsDisplayed()
        composeRule.onNodeWithTag("toolbar-done").performClick()
        composeRule.runOnIdle { composeRule.activity.onBackPressedDispatcher.onBackPressed() }
        composeRule.waitUntil(5_000) { store.uiState.value.destination == WorkspaceDestination.Home }
        assertEquals(original, store.uiState.value.notesMap)

        fun openCreateFromQuickOpen() {
            composeRule.onNodeWithTag("shell-search-button").performClick()
            composeRule.onNodeWithTag("search-query-field").performTextInput("projects/notes")
            composeRule.onNodeWithTag("quick-open-create-row").performClick()
            composeRule.onNodeWithTag("note-reading-title").assertIsDisplayed()
        }
        openCreateFromQuickOpen()
        composeRule.runOnIdle { composeRule.activity.onBackPressedDispatcher.onBackPressed() }
        composeRule.waitUntil(5_000) { store.uiState.value.destination == WorkspaceDestination.Home }
        assertEquals(original, store.uiState.value.notesMap)

        openCreateFromQuickOpen()
        composeRule.onNodeWithTag("note-reading-title").performTextReplacement("Renamed title")
        composeRule.onNodeWithTag("toolbar-done").performClick()
        composeRule.waitUntil(5_000) { store.uiState.value.notesMap["projects/notes.md"]?.contains("Renamed title") == true }
        assertEquals(original.keys + "projects/notes.md", store.uiState.value.notesMap.keys)
    }

    @Test
    fun dirtyNoteBelongsToTheGroupWhereItWasEdited() {
        createGroupFromOnboarding(groupName = "First Group", displayName = "Elena")
        val app = InstrumentationRegistry.getInstrumentation().targetContext.applicationContext as SpitiApplication
        val store = app.workspaceStore
        val firstGroup = requireNotNull(store.uiState.value.activeGroupId)
        store.createNoteAtPath("home.md", "# First Group\n")
        composeRule.waitUntil(10_000) { "home.md" in store.uiState.value.notesMap }
        store.createGroup("Second Group", "Elena")
        composeRule.waitUntil(10_000) { store.uiState.value.activeGroupName == "Second Group" }
        val secondGroup = requireNotNull(store.uiState.value.activeGroupId)
        store.createNoteAtPath("home.md", "# Second Group\n")
        composeRule.waitUntil(10_000) { "home.md" in store.uiState.value.notesMap }
        val secondOriginal = store.uiState.value.notesMap["home.md"]
        store.switchGroup(firstGroup)
        composeRule.waitUntil(10_000) { store.uiState.value.activeGroupId == firstGroup }
        store.openNote("home.md")
        composeRule.waitUntil(10_000) { store.uiState.value.destination.activeNotePath == "home.md" }

        composeRule.onNodeWithTag("empty-note-edit-button").performClick()
        val draft = "Edited in the first group"
        composeRule.onNodeWithTag("note-editor-field").performTextReplacement(draft)
        composeRule.runOnIdle { store.switchGroup(secondGroup) }
        composeRule.waitUntil(10_000) { store.uiState.value.activeGroupId == secondGroup }
        assertEquals(secondOriginal, store.uiState.value.notesMap["home.md"])

        store.switchGroup(firstGroup)
        composeRule.waitUntil(10_000) { store.uiState.value.activeGroupId == firstGroup }
        assertTrue(store.uiState.value.notesMap["home.md"].orEmpty().contains(draft))
    }

    @Test
    fun linkedListCreatesAndOpensACompanionPage() {
        createGroupFromOnboarding(groupName = "Linked pages", displayName = "Elena")
        val app = InstrumentationRegistry.getInstrumentation().targetContext.applicationContext as SpitiApplication
        val store = app.workspaceStore
        val parent = "projects/plan.md"
        store.createNoteAtPath(parent, "# Plan\n\n- [[existing.md]]\n")
        composeRule.waitUntil(10_000) { parent in store.uiState.value.notesMap }
        store.openNote(parent)
        composeRule.waitUntil(10_000) {
            composeRule.onAllNodesWithTag("markdown-link-row-0").fetchSemanticsNodes().isNotEmpty()
        }
        composeRule.onNodeWithTag("markdown-add-linked-row").assertDoesNotExist()
        composeRule.onNodeWithTag("markdown-link-display-title-0").performClick()
        composeRule.onNodeWithTag("markdown-add-linked-row").performClick()
        composeRule.onNodeWithTag("markdown-link-draft").performTextInput("Kitchen Plan")
        composeRule.onNodeWithContentDescription("Create page").performClick()
        val child = "projects/plan/kitchen-plan.md"
        composeRule.waitUntil(10_000) { child in store.uiState.value.notesMap }
        assertEquals("# Kitchen Plan\n", store.uiState.value.notesMap[child])
        assertTrue(store.uiState.value.notesMap.getValue(parent).contains("- [[plan/kitchen-plan.md]]"))
        composeRule.onNodeWithTag("markdown-link-row-1").performClick()
        composeRule.waitUntil(10_000) { store.uiState.value.destination.activeNotePath == child }
    }

    @Test
    fun editingALinkTitlePersistsWhenLeavingTheNoteWithTheFieldFocused() {
        createGroupFromOnboarding(groupName = "Linked pages", displayName = "Elena")
        val app = InstrumentationRegistry.getInstrumentation().targetContext.applicationContext as SpitiApplication
        val store = app.workspaceStore
        val parent = "projects/plan.md"
        store.createNoteAtPath(parent, "# Plan\n\n- [[existing.md]]\n")
        composeRule.waitUntil(10_000) { parent in store.uiState.value.notesMap }
        store.openNote(parent)
        composeRule.waitUntil(10_000) {
            composeRule.onAllNodesWithTag("markdown-link-display-title-0").fetchSemanticsNodes().isNotEmpty()
        }
        composeRule.onNodeWithTag("markdown-link-display-title-0").performClick()
        composeRule.onNodeWithTag("markdown-link-edit-title-0").performTextReplacement("New linked title")
        store.openNote("existing.md")
        composeRule.waitUntil(10_000) { store.uiState.value.destination.activeNotePath == "existing.md" }
        assertEquals("# Plan\n\n- [[existing.md|New linked title]]\n", store.uiState.value.notesMap[parent])
    }

    @Test
    fun deletedNoteOffersDraftRecoveryAndCanLeaveAfterDiscard() {
        createGroupFromOnboarding(groupName = "Draft recovery", displayName = "Elena")
        val app = InstrumentationRegistry.getInstrumentation().targetContext.applicationContext as SpitiApplication
        val store = app.workspaceStore
        val group = requireNotNull(store.uiState.value.activeGroupId)
        val path = "plan.md"
        val base = "# Plan\n\nOriginal.\n"
        val draft = "# Plan\n\nDraft to recover.\n"
        store.createNoteAtPath("home.md", "# Home\n")
        store.createNoteAtPath(path, base)
        composeRule.waitUntil(10_000) { "home.md" in store.uiState.value.notesMap && path in store.uiState.value.notesMap }
        store.openNote(path)
        composeRule.waitUntil(10_000) { store.uiState.value.destination.activeNotePath == path }
        composeRule.runOnIdle {
            store.stageEditorDraft(group, path, base, draft)
            requireNotNull(store.activeLocalNotesOrNull()).applyWorkspaceChanges(emptyList(), listOf(path))
            store.openNote("home.md")
        }
        composeRule.waitUntil(10_000) { store.uiState.value.editorSaveIssue != null }
        assertEquals(path, store.uiState.value.destination.activeNotePath)
        assertEquals(draft, store.uiState.value.editorSaveIssue?.markdown)
        composeRule.onNodeWithText("Copy draft").assertIsDisplayed()
        composeRule.onNodeWithText("Discard draft").performClick()
        composeRule.waitUntil(10_000) {
            store.uiState.value.editorSaveIssue == null &&
                store.uiState.value.destination == WorkspaceDestination.Home
        }
        composeRule.runOnIdle { store.openNote("home.md") }
        composeRule.waitUntil(10_000) { store.uiState.value.destination.activeNotePath == "home.md" }
        assertTrue(path !in store.uiState.value.notesMap)
    }

    @Test
    fun editorAcceptsInputFromItsPreviousSnapshotAndProtectsAConcurrentWrite() {
        createGroupFromOnboarding("Workshop", "Alex")
        val store = (composeRule.activity.application as SpitiApplication).workspaceStore
        val path = "plan.md"
        val initial = "# Plan\n\nStart.\n"
        val firstEdit = "# Plan\n\n(tent)\n"
        val secondEdit = "# Plan\n\n(tent) and lantern\n"
        val remote = "# Plan\n\nChanged by another editor.\n"
        val pending = "# Plan\n\n(tent) and lantern and map\n"

        composeRule.runOnIdle { store.createNoteAtPath(path, initial) }
        composeRule.waitUntil(10_000) { store.uiState.value.notesMap[path] == initial }
        composeRule.runOnIdle { store.openNote(path, startInEditing = true) }
        composeRule.waitUntil(10_000) { store.uiState.value.destination.activeNotePath == path }
        val group = checkNotNull(store.uiState.value.activeGroupId)
        composeRule.runOnIdle { store.stageEditorDraft(group, path, initial, firstEdit) }
        composeRule.waitUntil(10_000) { store.uiState.value.notesMap[path] == firstEdit }

        composeRule.runOnIdle { store.stageEditorDraft(group, path, initial, secondEdit) }
        composeRule.waitUntil(10_000) {
            assertNull(store.uiState.value.editorSaveIssue)
            store.uiState.value.notesMap[path] == secondEdit
        }

        val peer = checkNotNull(store.activeLocalNotesOrNull())
        composeRule.runOnIdle {
            peer.saveNote(path, remote)
            store.stageEditorDraft(group, path, firstEdit, pending)
            store.setEditingMode(false)
        }
        composeRule.waitUntil(10_000) { store.uiState.value.editorSaveIssue != null }
        assertEquals(pending, store.uiState.value.editorSaveIssue?.markdown)
        assertEquals(remote, peer.readNoteMarkdown(path))
    }

    @Test
    fun noteLinkWaitsForTheSavedGroupRegistry() {
        createGroupFromOnboarding(groupName = "Linked Group", displayName = "Elena")
        val app = InstrumentationRegistry.getInstrumentation().targetContext.applicationContext as SpitiApplication
        val store = app.workspaceStore
        val targetGroupId = requireNotNull(store.uiState.value.activeGroupId)
        val targetGroupName = store.uiState.value.activeGroupName
        store.createNoteAtPath("home.md", "# Linked Group\n")
        composeRule.waitUntil(10_000) { "home.md" in store.uiState.value.notesMap }
        store.createGroup("Other Group", "Elena")
        composeRule.waitUntil(10_000) { store.uiState.value.activeGroupName == "Other Group" }

        runBlocking { store.resetForTest(localFixture = true) }
        val link = requireNotNull(NotesInviteLinkParser.buildNoteUrl(targetGroupName, "home.md"))
        composeRule.runOnIdle {
            store.handleIncomingLink(link)
            assertNull(store.uiState.value.errorMessage)
        }
        runBlocking { store.reloadAfterTestReset() }
        composeRule.waitUntil(10_000) { store.uiState.value.activeGroupId == targetGroupId }
        assertEquals("# Linked Group\n", store.uiState.value.notesMap["home.md"])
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

    @Test
    fun editorPairsDelimitersAndPersistsTheTypedMarkdown() {
        createGroupFromOnboarding("Workshop", "Alex")
        val store = (composeRule.activity.application as SpitiApplication).workspaceStore
        val path = "packing.md"
        composeRule.runOnIdle { store.createNoteAtPath(path, "# Packing\n") }
        composeRule.waitUntil(10_000) { path in store.uiState.value.notesMap }
        composeRule.runOnIdle { store.openNote(path) }
        composeRule.onNodeWithTag("empty-note-edit-button").performClick()

        val field = composeRule.onNodeWithTag("note-editor-field")
        field.performTextInput("(")
        field.assertTextContains("()")
        field.performTextInput("tent")
        field.performTextInput(")")
        field.performTextInput(" and lantern")
        field.assertTextContains("(tent) and lantern")
        composeRule.onNodeWithTag("toolbar-done").performClick()

        composeRule.waitUntil(10_000) {
            val state = store.uiState.value
            assertNull("Saving the delimiter fixture failed", state.editorSaveIssue)
            state.notesMap[path]?.contains("(tent) and lantern") == true
        }
        composeRule.onNodeWithText("(tent) and lantern").assertIsDisplayed()
    }

    @Test
    fun inlineTodoChecksSourceWithoutRewritingItsFence() {
        createGroupFromOnboarding("Workshop", "Alex")
        val store = (composeRule.activity.application as SpitiApplication).workspaceStore
        val path = "morning.md"
        val payload = """{"title":"Today’s preparation","viewAs":"todos","limit":1,"where":{"all":[["status","!=","done"]]}}"""
        val unknownPayload = """{"viewAs":"todos","extension":{"keep":true}}"""
        val note = "# Morning\n\n```spiti-view\n$payload\n```\n\n- [ ] Pack lunch\n\n```spiti-view\n$unknownPayload\n```\n"
        composeRule.runOnIdle { store.createNoteAtPath(path, note) }
        composeRule.waitUntil(10_000) { store.uiState.value.notesMap[path]?.contains(payload) == true }
        composeRule.runOnIdle { store.openNote(path) }
        composeRule.waitUntil(10_000) {
            composeRule.onAllNodesWithTag("inline-workspace-view").fetchSemanticsNodes().isNotEmpty()
        }
        composeRule.onNodeWithText("Today’s preparation").assertIsDisplayed()
        val line = io.f7z.spiti.domain.markdown.NoteDocument(note).body.indexOf("- [ ]")
        composeRule.onNodeWithTag("todos-checkbox-${WorkspaceTodoItem.idAt(path, line)}").performClick()
        composeRule.waitUntil(10_000) {
            store.uiState.value.notesMap[path]?.contains("- [x] Pack lunch") == true
        }
        assertTrue(store.uiState.value.notesMap[path].orEmpty().contains(payload))
        assertTrue(store.uiState.value.notesMap[path].orEmpty().contains(unknownPayload))
    }

    @Test
    fun inlineKanbanMovesCardWithoutRewritingItsSourceNote() {
        createGroupFromOnboarding("Workshop", "Alex")
        val store = (composeRule.activity.application as SpitiApplication).workspaceStore
        val hostPath = "plans/weekend.md"
        val boardPath = "plans/board.md"
        val cardPath = "plans/porch.md"
        val host = """
            # Weekend
            ```kanban-column
            path: board
            column: CURRENT
            future-key: keep this
            ```
        """.trimIndent()
        val board = """
            ---
            type: view
            ---
            # Projects
            ```spiti-view
            {
              "viewAs":"kanban",
              "where":{"all":[["property:stage","not in",["archived"]]]},
              "kanbanConfig":{"columns":[
                {"id":"current","title":"In progress","color":"blue","filter":{"all":[["property:stage","=","current"]]}},
                {"id":"done","title":"Done","color":"green","filter":{"all":[["property:stage","=","done"]]}}
              ]}
            }
            ```
        """.trimIndent()
        val card = "---\nstage: current\nextra: keep\n---\n# Paint the porch"
        composeRule.runOnIdle {
            store.createNoteAtPath(boardPath, board)
            store.createNoteAtPath(cardPath, card)
            store.createNoteAtPath(hostPath, host)
        }
        composeRule.waitUntil(10_000) {
            store.uiState.value.notesMap.keys.containsAll(listOf(hostPath, boardPath, cardPath))
        }
        val originalHost = store.uiState.value.notesMap[hostPath]
        composeRule.runOnIdle { store.openNote(hostPath) }
        val cardTag = "kanban-card-$cardPath"
        composeRule.waitUntil(10_000) { composeRule.onAllNodesWithTag(cardTag).fetchSemanticsNodes().isNotEmpty() }
        composeRule.onNodeWithTag("inline-kanban-column").assertIsDisplayed()
        composeRule.onNodeWithTag(cardTag).performTouchInput { longClick() }
        composeRule.onNodeWithTag("kanban-move-to-done").performClick()
        composeRule.waitUntil(10_000) {
            store.uiState.value.notesMap[cardPath]?.let { markdown ->
                val updated = io.f7z.spiti.domain.markdown.NoteDocument(markdown)
                updated.propertyValue("stage") == "done" && updated.propertyValue("extra") == "keep"
            } == true
        }
        composeRule.onNodeWithText("No cards in this column.").assertIsDisplayed()
        assertEquals(originalHost, store.uiState.value.notesMap[hostPath])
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
