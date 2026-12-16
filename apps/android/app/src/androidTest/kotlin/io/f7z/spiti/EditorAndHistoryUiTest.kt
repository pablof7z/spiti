package io.f7z.spiti

import android.graphics.Bitmap
import androidx.compose.foundation.layout.Column
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.test.ExperimentalTestApi
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.assertIsFocused
import androidx.compose.ui.test.assertIsEnabled
import androidx.compose.ui.test.assertIsNotEnabled
import androidx.compose.ui.test.assertTextContains
import androidx.compose.ui.test.click
import androidx.compose.ui.test.doubleClick
import androidx.compose.ui.test.hasSetTextAction
import androidx.compose.ui.test.hasTestTag
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.isToggleable
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.onAllNodesWithTag
import androidx.compose.ui.test.onFirst
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performKeyInput
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.test.performScrollToIndex
import androidx.compose.ui.test.performScrollToNode
import androidx.compose.ui.test.performTextInput
import androidx.compose.ui.test.performTextReplacement
import androidx.compose.ui.test.performTouchInput
import androidx.compose.ui.test.pressKey
import androidx.test.ext.junit.runners.AndroidJUnit4
import io.f7z.spiti.domain.markdown.ChecklistSegment
import io.f7z.spiti.domain.markdown.NoteDocument
import io.f7z.spiti.domain.markdown.SegmentedDocumentCodec
import io.f7z.spiti.domain.workspace.HouseholdMember
import io.f7z.spiti.domain.workspace.HouseholdRoster
import io.f7z.spiti.domain.workspace.NoteChangeEntry
import io.f7z.spiti.domain.workspace.NoteChangeInput
import io.f7z.spiti.domain.workspace.PresenceInput
import io.f7z.spiti.domain.workspace.WorkspaceIndex
import io.f7z.spiti.ui.editor.MarkdownReadContent
import io.f7z.spiti.ui.editor.NoteChangesScreen
import io.f7z.spiti.ui.editor.PageSettingsSheet
import io.f7z.spiti.ui.editor.PendingSubNote
import io.f7z.spiti.ui.editor.PendingSubNoteEditorScreen
import io.f7z.spiti.ui.editor.PromotedSubNoteResult
import io.f7z.spiti.ui.editor.SegmentedNoteEditorScreen
import io.f7z.spiti.ui.theme.SpitiTheme
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import java.io.ByteArrayOutputStream
import java.time.Instant
import java.time.temporal.ChronoUnit

@RunWith(AndroidJUnit4::class)
class EditorAndHistoryUiTest {

    @get:Rule
    val composeRule = createComposeRule()

    private val aliceId = "11111111-1111-1111-1111-111111111111"
    private val bobId = "22222222-2222-2222-2222-222222222222"

    private fun testRoster(currentMemberId: String = aliceId): HouseholdRoster = HouseholdRoster(
        currentMemberId = currentMemberId,
        members = listOf(
            HouseholdMember(id = aliceId, name = "Alice", detail = "Admin", active = true),
            HouseholdMember(id = bobId, name = "Bob", detail = "Member", active = true),
        ),
    )

    private fun tinyPngBytes(): ByteArray {
        val bmp = Bitmap.createBitmap(4, 4, Bitmap.Config.ARGB_8888)
        bmp.eraseColor(0xFF336699.toInt())
        val out = ByteArrayOutputStream()
        bmp.compress(Bitmap.CompressFormat.PNG, 100, out)
        return out.toByteArray()
    }

    @Test
    fun readingAndEditingModeDoubleTapToolbarAutocompleteAndInlinePropertyPromotion() {
        val initialMarkdown = """
            |---
            |due: 2026-12-25
            |category: home
            |---
            |# Family Plan
            |
            |Bring **snacks** #planning with [@Alice](household-member:$aliceId) and [[groceries.md]].
            |
            |> Pack warm coats
            |
            |- [ ] Bring the map
            |
            |- [[groceries.md|Groceries list]]
            |- [[archived/child.md|Archived child]]
            |
            || Item | Qty |
            || --- | --- |
            || Apples | 4 |
            |
            |![Kitchen](assets/20261214-abcdef12.jpg)
            |
            |```cards
            |- [[groceries.md|My groceries]]
            |colors: [hsl(240, 100%, 50%)]
            |```
        """.trimMargin()

        val initialNotes = mapOf(
            "family-plan.md" to initialMarkdown,
            "groceries.md" to "# Groceries\n\n- [ ] Milk #shop\n",
            "archived/README.md" to "---\narchived: true\n---\n# Archived\n",
            "archived/child.md" to "# Child\n",
        )
        val index = WorkspaceIndex.build(
            paths = initialNotes.keys.toList(),
            textForPath = { initialNotes[it].orEmpty() },
        )
        val photoBytes = tinyPngBytes()
        var latestSaved = initialMarkdown
        var openedNote: String? = null

        composeRule.setContent {
            SpitiTheme {
                var markdown by remember { mutableStateOf(initialMarkdown) }
                var isEditing by remember { mutableStateOf(false) }

                SegmentedNoteEditorScreen(
                    notePath = "family-plan.md",
                    markdown = markdown,
                    isEditing = isEditing,
                    isPendingSync = false,
                    roster = testRoster(),
                    collaborators = listOf(
                        PresenceInput(endpoint = aliceId, name = "Alice", editing = true),
                    ),
                    autoHidePropertyKeys = listOf("category"),
                    workspaceIndex = index,
                    notesMap = initialNotes + ("family-plan.md" to markdown),
                    onSaveNote = { _, updated ->
                        markdown = updated
                        latestSaved = updated
                    },
                    onSaveLinkedNote = {},
                    onSaveAsset = { _, _ -> true },
                    readAssetBytes = { path -> if (path == "assets/20261214-abcdef12.jpg") photoBytes else null },
                    onEditingModeChange = { isEditing = it },
                    onOpenNote = { openedNote = it },
                    onOpenTag = {},
                )
            }
        }

        // Reading mode renders live presence, property summary (honoring autoHidePropertyKeys),
        // GFM table, and uncropped inline photo card.
        composeRule.onNodeWithTag("live-presence-banner").assertIsDisplayed()
        composeRule.onNodeWithTag("properties-summary-header").assertIsDisplayed()
        composeRule.onNodeWithText("category: home", substring = true).assertDoesNotExist()
        composeRule.onNodeWithTag("note-reading-title").assertIsDisplayed()
        composeRule.onNodeWithTag("note-reader-list").performScrollToNode(hasTestTag("markdown-table"))
        composeRule.onNodeWithTag("markdown-table").assertIsDisplayed()
        composeRule.onNodeWithTag("note-reader-list").performScrollToNode(hasTestTag("inline-photo-card"))
        composeRule.onNodeWithTag("inline-photo-card").assertIsDisplayed()

        composeRule.onNodeWithTag("note-reader-list").performScrollToNode(hasTestTag("markdown-card-0"))
        composeRule.onNodeWithTag("markdown-card-0").performClick()
        assertEquals("groceries.md", openedNote)
        composeRule.onNodeWithTag("note-editor-field").assertDoesNotExist()

        composeRule.onNodeWithTag("note-reader-list").performScrollToNode(hasTestTag("markdown-link-row-0"))
        composeRule.onNodeWithText("Archived child").assertDoesNotExist()
        composeRule.onNodeWithTag("markdown-link-row-0").performClick()
        assertEquals("groceries.md", openedNote)
        composeRule.onNodeWithTag("note-editor-field").assertDoesNotExist()

        // Edit one table cell in place and preserve the other document blocks.
        composeRule.onNodeWithTag("note-reader-list").performScrollToNode(hasTestTag("table-cell-0-1"))
        composeRule.onNodeWithTag("table-cell-0-1").performClick()
        composeRule.onNodeWithTag("table-cell-editor").performTextReplacement("7")
        composeRule.onNodeWithTag("toolbar-done").performClick()
        assertTrue(NoteDocument(latestSaved).body.contains("| Apples | 7 |"))

        // Tap ordinary prose once. The note stays mounted and the checklist remains interactive.
        composeRule.onNodeWithTag("note-reader-list").performScrollToNode(hasText("Bring snacks", substring = true))
        composeRule.onNodeWithText("Bring snacks", substring = true).performTouchInput {
            click(Offset(1f, 2f))
        }
        composeRule.waitUntil(5_000) {
            composeRule.onAllNodesWithTag("note-editor-field").fetchSemanticsNodes().isNotEmpty()
        }
        composeRule.onNodeWithTag("editor-formatting-toolbar").assertIsDisplayed()

        composeRule.onNodeWithTag("note-editor-field").performTextInput("A")
        assertTrue(NoteDocument(latestSaved).body.contains("ABring **snacks**"))

        // Trigger inline property promotion under `# Family Plan` (`Key: value` + Enter).
        composeRule.onNodeWithTag("note-editor-field").performTextReplacement("Priority: High")
        composeRule.onNodeWithTag("note-editor-field").performTextInput("\n")
        composeRule.waitUntil(5_000) {
            NoteDocument(latestSaved).propertyValue("Priority") == "High"
        }
        assertEquals("High", NoteDocument(latestSaved).propertyValue("Priority"))

        // Trigger `@` autocomplete popover and select Alice.
        composeRule.onNodeWithTag("note-editor-field").performTextReplacement("Body text\nPing @Al")
        composeRule.waitUntil(5_000) {
            composeRule.onAllNodesWithTag("editor-autocomplete-popover").fetchSemanticsNodes().isNotEmpty()
        }
        composeRule.onNodeWithTag("autocomplete-item-member:$aliceId").performClick()

        // Done dismisses focus without replacing the note.
        composeRule.onNodeWithTag("toolbar-bold").performClick()
        composeRule.onNodeWithTag("toolbar-done").performClick()
        composeRule.onNodeWithTag("note-reader-list").assertIsDisplayed()
        composeRule.onNodeWithTag("note-editor-field").assertDoesNotExist()
        assertTrue(NoteDocument(latestSaved).body.contains("[@Alice](household-member:$aliceId)"))
        assertTrue(NoteDocument(latestSaved).body.contains("- [ ] Bring the map"))
        assertTrue(NoteDocument(latestSaved).body.endsWith(NoteDocument(initialMarkdown).body.substringAfter("- [ ] Bring the map").replace("| Apples | 4 |", "| Apples | 7 |")))
    }

    @OptIn(ExperimentalTestApi::class)
    @Test
    fun hardwareArrowsAndDeleteLeaveNoEmptyProseFields() {
        val initial = "# Plan\n\nDisposable\n\n- [ ] Keep this\n"
        var saved = initial
        composeRule.setContent {
            var markdown by remember { mutableStateOf(initial) }
            SpitiTheme {
                SegmentedNoteEditorScreen(
                    notePath = "plan.md",
                    markdown = markdown,
                    isEditing = true,
                    isPendingSync = false,
                    roster = null,
                    collaborators = emptyList(),
                    autoHidePropertyKeys = emptyList(),
                    workspaceIndex = WorkspaceIndex.build(listOf("plan.md"), textForPath = { markdown }),
                    notesMap = mapOf("plan.md" to markdown),
                    onSaveNote = { _, updated ->
                        markdown = updated
                        saved = updated
                    },
                    onSaveLinkedNote = {},
                    onSaveAsset = { _, _ -> true },
                    readAssetBytes = { null },
                    onEditingModeChange = {},
                    onOpenNote = {},
                    onOpenTag = {},
                )
            }
        }
        val title = composeRule.onNodeWithTag("note-reading-title")
        val prose = composeRule.onNodeWithTag("note-editor-field")
        val checklistInput = composeRule.onNode(hasSetTextAction() and hasText("Keep this"))
        title.assertIsFocused().performKeyInput { pressKey(Key.DirectionDown) }
        prose.assertIsFocused().performTextReplacement("")
        prose.performKeyInput { pressKey(Key.Delete) }
        checklistInput.assertIsFocused().performKeyInput { pressKey(Key.DirectionDown) }
        prose.assertIsFocused().performTextInput(" ")
        composeRule.onNodeWithTag("toolbar-done").performClick()
        prose.assertDoesNotExist()
        composeRule.runOnIdle {
            assertFalse(saved.contains("Disposable"))
            assertTrue(saved.contains("- [ ] Keep this"))
            assertTrue(saved.lineSequence().none { it.isNotEmpty() && it.isBlank() })
        }
    }

    @OptIn(ExperimentalTestApi::class)
    @Test
    fun hardwareArrowsTraverseProseTableAndLinks() {
        val markdown = """
            # Plan

            Before table

            | Item | Count |
            | --- | --- |
            | Apple | 2 |

            Between table and links

            - [First](first.md)
            - [Second](second.md)

            After links
        """.trimIndent()
        val notes = mapOf("plan.md" to markdown, "first.md" to "# First", "second.md" to "# Second")
        composeRule.setContent {
            SpitiTheme {
                SegmentedNoteEditorScreen(
                    notePath = "plan.md",
                    markdown = markdown,
                    isEditing = true,
                    isPendingSync = false,
                    roster = null,
                    collaborators = emptyList(),
                    autoHidePropertyKeys = emptyList(),
                    workspaceIndex = WorkspaceIndex.build(notes.keys.toList(), textForPath = { notes.getValue(it) }),
                    notesMap = notes,
                    onSaveNote = { _, _ -> },
                    onSaveLinkedNote = {},
                    onSaveAsset = { _, _ -> true },
                    readAssetBytes = { null },
                    onEditingModeChange = {},
                    onOpenNote = {},
                    onOpenTag = {},
                )
            }
        }
        val prose = composeRule.onNodeWithTag("note-editor-field")
        val cell = composeRule.onNodeWithTag("table-cell-editor")
        composeRule.onNodeWithTag("note-reading-title").performKeyInput { pressKey(Key.DirectionDown) }
        prose.assertIsFocused().assertTextContains("Before table").performKeyInput { pressKey(Key.DirectionDown) }
        cell.assertIsFocused().assertTextContains("Item").performKeyInput { pressKey(Key.DirectionDown) }
        cell.assertIsFocused().assertTextContains("Apple").performKeyInput { pressKey(Key.DirectionDown) }
        prose.assertIsFocused().assertTextContains("Between table and links").performKeyInput { pressKey(Key.DirectionUp) }
        cell.assertIsFocused().assertTextContains("2").performKeyInput { pressKey(Key.DirectionDown) }
        prose.assertIsFocused().performKeyInput { pressKey(Key.DirectionDown) }
        composeRule.onNodeWithTag("markdown-link-edit-title-0").assertIsFocused().performKeyInput { pressKey(Key.DirectionDown) }
        composeRule.onNodeWithTag("markdown-link-edit-title-1").assertIsFocused().performKeyInput { pressKey(Key.Enter) }
        composeRule.onNodeWithTag("markdown-link-draft").assertIsFocused().performKeyInput { pressKey(Key.DirectionDown) }
        prose.assertIsFocused().assertTextContains("After links")
    }

    @Test
    fun linkComposerPrefersExistingExactTitleBeyondEightPartialMatches() {
        val initial = "# Plan\n\n- [[first.md]]\n"
        val candidates = (1..9).associate { "kitchen-$it.md" to "# Kitchen $it" } +
            ("exact.md" to "# Kitchen") + ("first.md" to "# First")
        var saved = initial
        composeRule.setContent {
            var markdown by remember { mutableStateOf(initial) }
            val notes = candidates + ("plan.md" to markdown)
            SpitiTheme {
                SegmentedNoteEditorScreen(
                    notePath = "plan.md", markdown = markdown, isEditing = false, isPendingSync = false,
                    roster = null, collaborators = emptyList(), autoHidePropertyKeys = emptyList(),
                    workspaceIndex = WorkspaceIndex.build(notes.keys.toList(), textForPath = { notes.getValue(it) }),
                    notesMap = notes,
                    onSaveNote = { _, updated ->
                        markdown = updated
                        saved = updated
                    },
                    onSaveLinkedNote = {}, onSaveAsset = { _, _ -> true }, readAssetBytes = { null },
                    onEditingModeChange = {}, onOpenNote = {}, onOpenTag = {},
                )
            }
        }
        composeRule.onNodeWithTag("markdown-link-display-title-0").performTouchInput { click() }
        composeRule.onNodeWithTag("markdown-add-linked-row").performClick()
        composeRule.onNodeWithTag("markdown-link-draft").performTextInput("Kitchen")
        composeRule.onNodeWithContentDescription("Add link").performClick()
        composeRule.runOnIdle {
            assertEquals("# Plan\n\n- [[first.md]]\n- [[exact.md]]\n", saved)
        }
    }

    @Test
    fun iPhoneLogicalLinksOpenSoloAndShadowedReadmes() {
        val notes = mapOf(
            "projects/README.md" to "# Projects landing page",
            "today.md" to "# Today's note",
            "today/README.md" to "# Today's README",
        )
        val opened = mutableListOf<String>()
        composeRule.setContent {
            SpitiTheme {
                MarkdownReadContent(
                    markdown = "- [[/projects]]\n- [[/today/README]]\n",
                    sourcePath = "README.md",
                    notesMap = notes,
                    roster = null,
                    assetRevision = 0,
                    readAssetBytes = { null },
                    onOpenLightbox = { _, _ -> },
                    onOpenNote = { opened.add(it) },
                    onOpenTag = {},
                )
            }
        }
        composeRule.onNodeWithTag("markdown-link-row-0").performClick()
        composeRule.onNodeWithTag("markdown-link-row-1").performClick()
        composeRule.runOnIdle {
            assertEquals(listOf("projects/README.md", "today/README.md"), opened)
        }
    }

    @Test
    fun checklistToggleSubtreeSinkingQuickAddAssignAndPendingSubNote() {
        val initialMarkdown = """
            |# Errands
            |
            |- [ ] Prepare trip
            |  - [ ] Book tickets
            |- [ ] Buy milk
        """.trimMargin()

        val initialSegmented = SegmentedDocumentCodec.parse(NoteDocument(initialMarkdown).body)
        val checklistIdx = initialSegmented.segments.indexOfFirst { it is ChecklistSegment }

        var latestParent = initialMarkdown
        val promotedNotes = mutableListOf<PromotedSubNoteResult>()
        var openedPendingSubNote: PendingSubNote? = null

        composeRule.setContent {
            SpitiTheme {
                var notesMap by remember {
                    mutableStateOf(mapOf("errands.md" to initialMarkdown))
                }
                var pendingSubNote by remember { mutableStateOf<PendingSubNote?>(null) }

                val currentIndex = remember(notesMap) {
                    WorkspaceIndex.build(
                        paths = notesMap.keys.toList(),
                        textForPath = { notesMap[it].orEmpty() },
                    )
                }

                val activePending = pendingSubNote
                if (activePending != null) {
                    PendingSubNoteEditorScreen(
                        pending = activePending,
                        existingPaths = notesMap.keys,
                        parentMarkdown = notesMap[activePending.parentPath].orEmpty(),
                        roster = testRoster(),
                        notesMap = notesMap,
                        onPromoteAndSave = { result, onFinished ->
                            promotedNotes.add(result)
                            notesMap = notesMap +
                                (result.parentPath to result.parentMarkdown) +
                                (result.childPath to result.childMarkdown)
                            onFinished(true)
                        },
                        onSaveChildNote = { path, updated ->
                            notesMap = notesMap + (path to updated)
                        },
                        onCancel = { pendingSubNote = null },
                    )
                } else {
                    SegmentedNoteEditorScreen(
                        notePath = "errands.md",
                        markdown = notesMap["errands.md"].orEmpty(),
                        isEditing = false,
                        isPendingSync = false,
                        roster = testRoster(),
                        collaborators = emptyList(),
                        autoHidePropertyKeys = emptyList(),
                        workspaceIndex = currentIndex,
                        notesMap = notesMap,
                        onSaveNote = { path, updated ->
                            notesMap = notesMap + (path to updated)
                            if (path == "errands.md") latestParent = updated
                        },
                        onSaveLinkedNote = { result ->
                            promotedNotes.add(result)
                            notesMap = notesMap +
                                (result.parentPath to result.parentMarkdown) +
                                (result.childPath to result.childMarkdown)
                            latestParent = result.parentMarkdown
                        },
                        onSaveAsset = { _, _ -> true },
                        readAssetBytes = { null },
                        onEditingModeChange = {},
                        onOpenNote = {},
                        onOpenTag = {},
                        onOpenPendingSubNote = { pending ->
                            openedPendingSubNote = pending
                            pendingSubNote = pending
                        },
                    )
                }
            }
        }

        // Toggle `Prepare trip` checkbox -> checked parent + `Book tickets` subtree sink below `Buy milk`.
        composeRule.onAllNodes(isToggleable()).onFirst().performClick()
        composeRule.waitUntil(5_000) {
            val body = NoteDocument(latestParent).body
            val milkPos = body.indexOf("Buy milk")
            val preparePos = body.indexOf("- [x] Prepare trip")
            val bookPos = body.indexOf("Book tickets")
            milkPos >= 0 && preparePos > milkPos && bookPos > preparePos
        }

        // Focus `Buy milk` and assign Alice -> promotes Option A child note `errands/buy-milk.md`.
        composeRule.onNodeWithText("Buy milk").performClick()
        composeRule.waitUntil(5_000) {
            composeRule.onAllNodes(isToggleable()).fetchSemanticsNodes().isNotEmpty() &&
                runCatching { composeRule.onNodeWithText("Assign").assertIsDisplayed(); true }.getOrDefault(false)
        }
        composeRule.onNodeWithText("Assign").performClick()
        composeRule.onNodeWithText("Alice").performClick()
        composeRule.waitUntil(5_000) { promotedNotes.isNotEmpty() }

        val firstPromotion = promotedNotes.first()
        assertEquals("errands/buy-milk.md", firstPromotion.childPath)
        assertTrue(firstPromotion.parentMarkdown.contains("[Buy milk](errands/buy-milk.md)"))
        assertEquals("[@Alice](household-member:$aliceId)", NoteDocument(firstPromotion.childMarkdown).assignedTo)

        // Quick-add `+` adds a blank checklist item in Reading mode and focuses it.
        val countBeforeQuickAdd = (SegmentedDocumentCodec.parse(NoteDocument(latestParent).body)
            .segments[checklistIdx] as ChecklistSegment).items.size
        composeRule.onNodeWithTag("checklist-quick-add-$checklistIdx").performClick()
        composeRule.waitUntil(5_000) {
            val seg = SegmentedDocumentCodec.parse(NoteDocument(latestParent).body)
                .segments[checklistIdx] as ChecklistSegment
            seg.items.size == countBeforeQuickAdd + 1
        }

        // Type title into the newly added checklist item and tap `Create Note` -> lazy `PendingSubNote`.
        val newTitleField = composeRule.onNode(hasSetTextAction() and hasText("To-do"))
        newTitleField.performClick()
        newTitleField.performTextInput("Call plumber")
        composeRule.onNodeWithText("Create Note").performClick()
        composeRule.waitUntil(5_000) {
            composeRule.onAllNodesWithTag("pending-subnote-editor").fetchSemanticsNodes().isNotEmpty()
        }
        assertNotNull(openedPendingSubNote)
        val countBeforePendingEdit = promotedNotes.size
        // Unmodified `# Title` must stay unpersisted when navigating Done immediately.
        composeRule.onNodeWithTag("pending-subnote-done").performClick()
        assertEquals(countBeforePendingEdit, promotedNotes.size)
    }

    @Test
    fun contactNoteAutoExpandsPropertiesWithQuickActions() {
        val contactMarkdown = """
            |---
            |type: contact
            |phone: +30 210 555 0100
            |email: plumber@example.com
            |---
            |# Yannis
        """.trimMargin()

        val index = WorkspaceIndex.build(
            paths = listOf("contact.md"),
            textForPath = { contactMarkdown },
        )

        composeRule.setContent {
            SpitiTheme {
                SegmentedNoteEditorScreen(
                    notePath = "contact.md",
                    markdown = contactMarkdown,
                    isEditing = false,
                    isPendingSync = false,
                    roster = testRoster(),
                    collaborators = emptyList(),
                    autoHidePropertyKeys = emptyList(),
                    workspaceIndex = index,
                    notesMap = mapOf("contact.md" to contactMarkdown),
                    onSaveNote = { _, _ -> },
                    onSaveLinkedNote = {},
                    onSaveAsset = { _, _ -> true },
                    readAssetBytes = { null },
                    onEditingModeChange = {},
                    onOpenNote = {},
                    onOpenTag = {},
                )
            }
        }

        // `type: contact` opens properties panel expanded automatically with phone/email quick actions.
        composeRule.onNodeWithTag("inline-properties-panel").assertIsDisplayed()
        composeRule.onNodeWithTag("property-call-phone").assertIsDisplayed()
        composeRule.onNodeWithTag("property-sms-phone").assertIsDisplayed()
        composeRule.onNodeWithTag("property-email-email").assertIsDisplayed()
    }

    @Test
    fun lockedNoteEnforcesReadOnlyAndUuidUnlockGate() {
        val lockedMarkdown = """
            |---
            |lock: true
            |locked_by: "[@Alice](household-member:$aliceId)"
            |---
            |# Secret House Plan
            |
            |- [ ] Keep safe
        """.trimMargin()

        var modeChangeCount = 0
        var unlockCount = 0
        val index = WorkspaceIndex.build(
            paths = listOf("secret.md"),
            textForPath = { lockedMarkdown },
        )

        composeRule.setContent {
            SpitiTheme {
                var viewerId by remember { mutableStateOf(bobId) }
                var viewerName by remember { mutableStateOf("Bob") }
                var showSettings by remember { mutableStateOf(false) }

                Column {
                    TextButton(
                        onClick = { showSettings = true },
                        modifier = Modifier.testTag("test-open-settings"),
                    ) {
                        Text("Settings")
                    }
                    TextButton(
                        onClick = {
                            viewerId = aliceId
                            viewerName = "Alice"
                        },
                        modifier = Modifier.testTag("test-switch-alice"),
                    ) {
                        Text("Switch Alice")
                    }

                    SegmentedNoteEditorScreen(
                        notePath = "secret.md",
                        markdown = lockedMarkdown,
                        isEditing = false,
                        isPendingSync = false,
                        roster = testRoster(currentMemberId = viewerId),
                        collaborators = listOf(PresenceInput(endpoint = bobId, name = "Bob", editing = true)),
                        autoHidePropertyKeys = emptyList(),
                        workspaceIndex = index,
                        notesMap = mapOf("secret.md" to lockedMarkdown),
                        onSaveNote = { _, _ -> },
                        onSaveLinkedNote = {},
                        onSaveAsset = { _, _ -> true },
                        readAssetBytes = { null },
                        onEditingModeChange = { modeChangeCount += 1 },
                        onOpenNote = {},
                        onOpenTag = {},
                    )
                }

                if (showSettings) {
                    PageSettingsSheet(
                        notePath = "secret.md",
                        noteTitle = "Secret House Plan",
                        document = NoteDocument(lockedMarkdown),
                        roster = testRoster(currentMemberId = viewerId),
                        displayName = viewerName,
                        canViewChanges = true,
                        onToggleLock = { unlockCount += 1 },
                        onOpenProperties = {},
                        onOpenChanges = {},
                        onDismiss = { showSettings = false },
                    )
                }
            }
        }

        // Locked badge visible; presence hidden when locked; checklist disabled; quick-add absent; double-tap blocked.
        composeRule.onNodeWithTag("note-locked-badge").assertIsDisplayed()
        composeRule.onNodeWithTag("live-presence-banner").assertDoesNotExist()
        composeRule.onAllNodes(isToggleable()).onFirst().assertIsNotEnabled()
        composeRule.onAllNodesWithTag("checklist-quick-add-1").apply {
            assertEquals(0, fetchSemanticsNodes().size)
        }
        composeRule.onNodeWithTag("note-reading-title").performTouchInput { doubleClick() }
        composeRule.waitForIdle()
        assertEquals(0, modeChangeCount)
        assertFalse(
            composeRule.onAllNodesWithTag("note-editor-field").fetchSemanticsNodes().isNotEmpty(),
        )

        // Bob cannot unlock (different member UUID).
        composeRule.onNodeWithTag("test-open-settings").performClick()
        composeRule.onNodeWithTag("page-settings-locked-info").assertIsDisplayed()
        composeRule.onNodeWithTag("page-settings-lock-toggle").assertDoesNotExist()

        // Dismiss sheet by pressing Back or tapping Properties which calls onDismiss, then switch to Alice.
        composeRule.onNodeWithTag("page-settings-properties").performClick()
        composeRule.onNodeWithTag("test-switch-alice").performClick()
        composeRule.onNodeWithTag("test-open-settings").performClick()
        composeRule.onNodeWithTag("page-settings-lock-toggle").assertIsDisplayed().performClick()
        assertEquals(1, unlockCount)
    }

    @Test
    fun noteChangesDayGroupingAgentBadgeDiffToggleAndLockedRestoreGate() {
        val now = Instant.now()
        val v1 = "# Groceries\n\n- [ ] Milk\n"
        val v2 = "# Groceries\n\n- [ ] Milk\n- [ ] Bread\n"
        val v3 = "# Groceries\n\n- [ ] Oat milk\n- [ ] Bread\n"

        val changes = listOf(
            NoteChangeEntry.from(
                change = NoteChangeInput(
                    id = "c3",
                    timestampMs = now.toEpochMilli(),
                    authorId = aliceId,
                    authorName = "Alice",
                    isLocalDevice = true,
                    markdown = v3,
                    previousMarkdown = v2,
                    addedLines = 1,
                    removedLines = 1,
                ),
                isCurrent = true,
                localDisplayName = "Alice",
                roster = testRoster(),
            ),
            NoteChangeEntry.from(
                change = NoteChangeInput(
                    id = "c2",
                    timestampMs = now.minus(1, ChronoUnit.HOURS).toEpochMilli(),
                    agentSessionId = "session-1",
                    agentSessionTitle = "Pantry Sync",
                    markdown = v2,
                    previousMarkdown = v1,
                    addedLines = 1,
                    removedLines = 0,
                ),
                isCurrent = false,
                localDisplayName = "Alice",
                roster = testRoster(),
            ),
            NoteChangeEntry.from(
                change = NoteChangeInput(
                    id = "c1",
                    timestampMs = now.minus(1, ChronoUnit.DAYS).toEpochMilli(),
                    authorId = bobId,
                    authorName = "Bob",
                    markdown = v1,
                    previousMarkdown = null,
                    addedLines = 3,
                    removedLines = 0,
                ),
                isCurrent = false,
                localDisplayName = "Alice",
                roster = testRoster(),
            ),
        )

        var restoredMarkdown: String? = null

        composeRule.setContent {
            SpitiTheme {
                var locked by remember { mutableStateOf(false) }

                NoteChangesScreen(
                    noteTitle = "Groceries",
                    isLocked = locked,
                    changes = changes,
                    roster = testRoster(),
                    localAvatarBytes = null,
                    onBack = {},
                    onRestoreVersion = { restored ->
                        restoredMarkdown = restored
                        locked = true
                    },
                )
            }
        }

        // Day headers + Current + Agent session badge.
        composeRule.onNodeWithTag("note-changes-screen").assertIsDisplayed()
        composeRule.onNodeWithText("Today").assertIsDisplayed()
        composeRule.onNodeWithText("Yesterday").assertIsDisplayed()
        composeRule.onNodeWithText("Current").assertIsDisplayed()
        composeRule.onNodeWithText("Agent \u00B7 Pantry Sync").assertIsDisplayed()

        // Open revision row 1 (Agent edit), verify Diff & Full Note toggle, then restore.
        composeRule.onNodeWithTag("change-row-1").performClick()
        composeRule.onNodeWithTag("change-detail-screen").assertIsDisplayed()
        composeRule.onNodeWithTag("change-diff-card").performScrollTo().assertIsDisplayed()
        composeRule.onNodeWithTag("change-mode-full").performClick()
        composeRule.onNodeWithTag("change-full-note-card").performScrollTo().assertIsDisplayed()
        composeRule.onNodeWithTag("change-mode-diff").performClick()

        composeRule.onNodeWithTag("restore-version-button").assertIsEnabled().performClick()
        composeRule.onNodeWithTag("confirm-restore-button").performClick()
        assertEquals(v2, restoredMarkdown)

        // Restore pops back to the changes list; re-open row 1 to verify locked detail disables Restore with notice.
        composeRule.onNodeWithTag("change-row-1").performClick()
        composeRule.onNodeWithTag("changes-locked-notice").assertIsDisplayed()
        composeRule.onNodeWithTag("restore-version-button").assertIsNotEnabled()
    }
}
