package io.f7z.spiti

import android.os.ParcelFileDescriptor
import android.os.SystemClock
import androidx.compose.foundation.layout.padding
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.assertIsNotEnabled
import androidx.compose.ui.test.assertIsSelected
import androidx.compose.ui.test.assertTextContains
import androidx.compose.ui.test.hasTestTag
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.longClick
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollToNode
import androidx.compose.ui.test.performTextInput
import androidx.compose.ui.test.performTextReplacement
import androidx.compose.ui.test.performTouchInput
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.dp
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import io.f7z.spiti.domain.markdown.NoteDocument
import io.f7z.spiti.domain.views.FilterField
import io.f7z.spiti.domain.views.FilterGroup
import io.f7z.spiti.domain.views.FilterNode
import io.f7z.spiti.domain.views.FilterOperator
import io.f7z.spiti.domain.views.FilterRule
import io.f7z.spiti.domain.views.FilterValue
import io.f7z.spiti.domain.views.KanbanBoardConfig
import io.f7z.spiti.domain.views.KanbanBoardResult
import io.f7z.spiti.domain.views.KanbanBucket
import io.f7z.spiti.domain.views.KanbanCardItem
import io.f7z.spiti.domain.views.KanbanChildCard
import io.f7z.spiti.domain.views.KanbanChildNotesMode
import io.f7z.spiti.domain.views.WorkspaceView
import io.f7z.spiti.domain.views.ViewPresentation
import io.f7z.spiti.domain.views.ViewEvalOptions
import io.f7z.spiti.domain.views.ViewDocument
import io.f7z.spiti.domain.views.ViewResolution
import io.f7z.spiti.domain.workspace.WorkspaceIndex
import io.f7z.spiti.ui.theme.SpitiTheme
import io.f7z.spiti.ui.views.KanbanColumnsDialog
import io.f7z.spiti.ui.views.KanbanScreen
import io.f7z.spiti.ui.views.ViewScreen
import kotlinx.coroutines.CompletableDeferred
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith

@RunWith(AndroidJUnit4::class)
class KanbanBoardUiTest {
    @get:Rule
    val composeRule = createComposeRule()

    @get:Rule
    val viewWorkspace = ViewEngineTestWorkspace()

    @Test
    fun foldMoveAndCreateUseTheViewAndNoteCallbacks() {
        val notes = mutableStateMapOf("projects/card.md" to "# Existing card")
        val base = WorkspaceView(
            id = "views/base.md",
            title = "Projects",
            filter = FilterGroup(children = listOf(FilterNode.Rule(FilterRule(
                field = FilterField.Path,
                op = FilterOperator.STARTS_WITH,
                value = FilterValue.Str("projects/"),
            )))),
        )
        val firstSave = CompletableDeferred<String>()
        var attempts = 0
        var savedConfig = KanbanBoardConfig.defaults
        val opened = mutableListOf<String>()
        composeRule.setContent {
            var view by remember { mutableStateOf(WorkspaceView(
                id = "views/work.md",
                title = "Work",
                viewAs = ViewPresentation.KANBAN,
                kanbanConfig = savedConfig,
                extendsPath = base.id,
            )) }
            val snapshot = notes.toMap()
            val index = remember(snapshot) { WorkspaceIndex.build(snapshot.keys.toList(), snapshot::getValue) }
            SpitiTheme {
                ViewScreen(
                    view = view,
                    index = index,
                    notesMap = snapshot,
                    onSaveView = { updated, _, _ ->
                        savedConfig = updated.effectiveKanbanConfig
                        view = updated
                        null
                    },
                    onOpenPage = { opened.add(it) },
                    onSaveNote = { path, markdown -> notes[path] = markdown },
                    onCreateCalendarNote = { path, markdown ->
                        attempts += 1
                        assertEquals("projects/finished-the-report.md", path)
                        if (attempts == 1) firstSave.await() else {
                            notes[path] = markdown
                            null
                        }
                    },
                    evaluateView = { draft, query, retention ->
                        viewWorkspace.evaluate(snapshot, draft, ViewEvalOptions(extraSearchText = query, stickyRetention = retention))
                    },
                    resolveForEvaluation = { draft ->
                        if (draft.extendsPath == base.id) ViewResolution.Resolved(draft.copy(filter = base.filter), base.id)
                        else ViewResolution.Resolved(draft)
                    },
                    onMoveKanbanNote = { path, previous, markdown ->
                        assertEquals(notes[path], previous)
                        notes[path] = markdown
                        true
                    },
                )
            }
        }

        val list = composeRule.onNodeWithTag("kanban-column-list")
        list.performScrollToNode(hasTestTag("kanban-column-done"))
        composeRule.onNodeWithTag("kanban-column-done").performClick()
        composeRule.runOnIdle { assertFalse(savedConfig.columns.single { it.id == "done" }.startsFolded) }

        val cardTag = "kanban-card-projects/card.md"
        list.performScrollToNode(hasTestTag(cardTag))
        composeRule.onNodeWithContentDescription("Move card").assertDoesNotExist()
        composeRule.onNodeWithTag(cardTag).performTouchInput { longClick() }
        composeRule.runOnIdle { assertEquals(emptyList<String>(), opened) }
        composeRule.onNodeWithTag("kanban-move-to-done").performClick()
        composeRule.runOnIdle { assertEquals("done", NoteDocument(notes.getValue("projects/card.md")).propertyValue("status")) }
        list.performScrollToNode(hasTestTag(cardTag))
        composeRule.onNodeWithTag(cardTag).assertIsDisplayed().performClick()
        composeRule.runOnIdle { assertEquals(listOf("projects/card.md"), opened) }

        list.performScrollToNode(hasTestTag("kanban-add-done"))
        composeRule.onNodeWithTag("kanban-add-done").performClick()
        list.performScrollToNode(hasTestTag("kanban-composer-title"))
        composeRule.onNodeWithTag("kanban-composer-title").performTextInput("Finished the report")
        list.performScrollToNode(hasTestTag("kanban-compose-submit"))
        composeRule.onNodeWithTag("kanban-compose-submit").performClick()
        composeRule.onNodeWithTag("kanban-compose-submit").assertIsNotEnabled()
        firstSave.complete("A note already exists. Try again.")
        list.performScrollToNode(hasTestTag("kanban-create-error"))
        composeRule.onNodeWithTag("kanban-create-error").assertIsDisplayed()
        list.performScrollToNode(hasTestTag("kanban-composer-title"))
        composeRule.onNodeWithTag("kanban-composer-title").assertTextContains("Finished the report")
        list.performScrollToNode(hasTestTag("kanban-compose-submit"))
        composeRule.onNodeWithTag("kanban-compose-submit").performClick()
        composeRule.runOnIdle {
            assertEquals("done", NoteDocument(notes.getValue("projects/finished-the-report.md")).propertyValue("status"))
        }
    }

    @Test
    fun wideBoardOffersContextMovesAndNativeDrag() {
        val path = "projects/card.md"
        val notes = mapOf(path to "# Existing card")
        val card = WorkspaceIndex.build(notes.keys.toList(), notes::getValue).entries.single()
        val columns = KanbanBoardConfig.defaults.columns.filterNot { it.isFallback }
        val buckets = listOf(
            KanbanBucket(columns.first().copy(startsFolded = false), listOf(KanbanCardItem(card))),
            KanbanBucket(columns.last(), emptyList()),
        )
        val movedTo = mutableListOf<String>()
        composeRule.setContent {
            CompositionLocalProvider(LocalDensity provides Density(1f)) {
                SpitiTheme {
                    KanbanScreen(
                        viewKey = "fixture",
                        board = KanbanBoardResult(buckets),
                        notesMap = notes,
                        issues = emptyMap(),
                        readOnly = false,
                        onOpenPage = { error("A long press should not open the card") },
                        onMove = { moved, column ->
                            assertEquals(path, moved)
                            movedTo.add(column.id)
                        },
                        onSetFolded = { _, _ -> },
                        onCreate = { _, _, _ -> null },
                        onEditColumns = {},
                        onEditFilters = {},
                        modifier = Modifier.padding(top = 120.dp),
                    )
                }
            }
        }
        val cardNode = composeRule.onNodeWithTag("kanban-card-$path")
        val source = cardNode.fetchSemanticsNode()
        val target = composeRule.onNodeWithTag("kanban-column-done").fetchSemanticsNode()
        val from = source.positionOnScreen + (source.boundsInRoot.center - source.boundsInRoot.topLeft)
        val to = target.positionOnScreen + (target.boundsInRoot.center - target.boundsInRoot.topLeft)
        dragThroughAndroid(from, to)
        composeRule.waitUntil(3_000) { movedTo.size == 1 }
        composeRule.runOnIdle { assertEquals("source $from target $to", listOf("done"), movedTo) }

        cardNode.performTouchInput { longClick() }
        composeRule.onNodeWithTag("kanban-move-to-done").assertIsDisplayed().performClick()
        composeRule.runOnIdle { assertEquals(listOf("done", "done"), movedTo) }
    }

    @Test
    fun groupedChildrenDiscloseAndOpenTheirOwnPages() {
        val parent = "projects/plan.md"
        val notes = mapOf(parent to "# Plan") + (1..6).associate { "projects/plan/task-$it.md" to "# Task $it" }
        val index = WorkspaceIndex.build(notes.keys.toList(), notes::getValue)
        val children = (1..6).map { indexInCard ->
            val entry = requireNotNull(index.entry("projects/plan/task-$indexInCard.md"))
            if (indexInCard == 2) KanbanChildCard(entry.copy(icon = "assets/icon.png"), "Long property value ".repeat(12))
            else KanbanChildCard(entry, "Blocked")
        }
        val card = KanbanCardItem(requireNotNull(index.entry(parent)), children)
        val opened = mutableListOf<String>()
        composeRule.setContent {
            SpitiTheme {
                KanbanScreen(
                    viewKey = "child-fixture",
                    board = KanbanBoardResult(listOf(KanbanBucket(KanbanBoardConfig.fallback(), listOf(card)))),
                    notesMap = notes,
                    issues = emptyMap(),
                    readOnly = false,
                    onOpenPage = { opened.add(it) },
                    onMove = { _, _ -> error("A child cannot be moved on its own") },
                    onSetFolded = { _, _ -> },
                    onCreate = { _, _, _ -> null },
                    onEditColumns = {},
                    onEditFilters = {},
                )
            }
        }
        val firstChild = composeRule.onNodeWithTag("kanban-child-row-projects/plan/task-1.md")
        firstChild.assertTextContains("Blocked").performClick()
        composeRule.onNodeWithText("Task 2").assertIsDisplayed()
        composeRule.onNodeWithText("assets/icon.png", substring = true).assertDoesNotExist()
        composeRule.onNodeWithTag("kanban-child-row-projects/plan/task-6.md").assertDoesNotExist()
        composeRule.onNodeWithText("Show 1 more").performClick()
        composeRule.onNodeWithTag("kanban-child-row-projects/plan/task-6.md").performClick()
        composeRule.onNodeWithText("Show less").performClick()
        composeRule.onNodeWithTag("kanban-card-$parent").performClick()
        composeRule.runOnIdle {
            assertEquals(listOf("projects/plan/task-1.md", "projects/plan/task-6.md", parent), opened)
        }
    }

    private fun dragThroughAndroid(from: Offset, to: Offset) {
        // Send a real system drag so WindowManager receives motion after the app starts the transfer.
        val automation = InstrumentationRegistry.getInstrumentation().uiAutomation
        fun touch(action: String, point: Offset) {
            val command = "input touchscreen motionevent $action ${point.x} ${point.y}"
            ParcelFileDescriptor.AutoCloseInputStream(automation.executeShellCommand(command)).use {
                check(it.bufferedReader().readText().isBlank())
            }
        }
        touch("DOWN", from)
        composeRule.mainClock.advanceTimeBy(800L)
        touch("MOVE", (from + to) / 2f)
        SystemClock.sleep(120)
        touch("MOVE", to)
        touch("UP", to)
    }

    @Test
    fun missingBaseHidesFallbackResultsAndCanBeReplaced() {
        val replacement = WorkspaceView(id = "views/work-base.md", title = "Work base")
        var storedBase: String? = null
        composeRule.setContent {
            var view by remember { mutableStateOf(WorkspaceView(
                id = "views/work.md",
                title = "Work",
                viewAs = ViewPresentation.KANBAN,
                extendsPath = "views/missing.md",
            )) }
            SpitiTheme {
                ViewScreen(
                    view = view,
                    index = WorkspaceIndex.build(emptyList(), { "" }),
                    notesMap = emptyMap(),
                    onSaveView = { updated, _, _ ->
                        storedBase = updated.extendsPath
                        view = updated
                        null
                    },
                    onOpenPage = {},
                    onSaveNote = { _, _ -> },
                    resolveForEvaluation = { draft ->
                        val ext = draft.extendsPath?.trim()?.takeIf(String::isNotEmpty)
                        when {
                            ext == null -> ViewResolution.Resolved(draft)
                            ext == replacement.id -> ViewResolution.Resolved(draft, replacement.id)
                            else -> ViewResolution.UnresolvedBase(ext)
                        }
                    },
                    evaluateView = { draft, query, retention ->
                        viewWorkspace.evaluate(emptyMap(), draft, ViewEvalOptions(extraSearchText = query, stickyRetention = retention))
                    },
                    baseViewCandidates = listOf(replacement),
                )
            }
        }

        composeRule.onNodeWithText("Base View Not Found").assertIsDisplayed()
        composeRule.onNodeWithTag("kanban-board").assertDoesNotExist()
        composeRule.onNodeWithText("Choose Base View").performClick()
        composeRule.onNodeWithText("Work base").performClick()
        composeRule.onNodeWithTag("kanban-board").assertIsDisplayed()
        composeRule.runOnIdle { assertEquals(replacement.id, storedBase) }
    }

    @Test
    fun remoteEditPreservesTheLocalDraftUntilReloadIsChosen() {
        var published by mutableStateOf(WorkspaceView(id = "views/work.md", title = "Work"))
        var source by mutableStateOf("# Work\n")
        var saves = 0
        composeRule.setContent {
            SpitiTheme {
                ViewScreen(
                    view = published,
                    sourceMarkdown = source,
                    index = WorkspaceIndex.build(emptyList(), { "" }),
                    notesMap = emptyMap(),
                    onSaveView = { _, _, _ -> saves += 1; null },
                    onOpenPage = {},
                    onSaveNote = { _, _ -> },
                )
            }
        }
        composeRule.onNodeWithTag("view-title-button").performClick()
        composeRule.onNodeWithTag("view-rename-input").performTextReplacement("My draft")
        composeRule.runOnIdle {
            published = published.copy(title = "Peer update")
            source = "# Peer update\n"
        }
        composeRule.onNodeWithText("Done").performClick()
        composeRule.onNodeWithText("My draft").assertIsDisplayed()
        composeRule.onNodeWithTag("view-save-button").assertIsNotEnabled()
        composeRule.onNodeWithText("Discard draft and reload").performClick()
        composeRule.onNodeWithText("Peer update").assertIsDisplayed()
        composeRule.runOnIdle { assertEquals(0, saves) }
    }

    @Test
    fun fallbackColumnCanMoveAndKeepsItsSettings() {
        val initial = KanbanBoardConfig.defaults.withColumnFolded(KanbanBoardConfig.FALLBACK_ID, true)
        var saved: KanbanBoardConfig? = null
        composeRule.setContent {
            SpitiTheme {
                KanbanColumnsDialog(initial = initial, onSave = { saved = it }, onDismiss = {})
            }
        }

        val fallbackId = KanbanBoardConfig.FALLBACK_ID
        composeRule.onNodeWithTag("kanban-drag-column-$fallbackId", useUnmergedTree = true).assertIsDisplayed()
        composeRule.onNodeWithTag("kanban-order-actions-$fallbackId").performClick()
        composeRule.onNodeWithText("Move column up").performClick()
        composeRule.onNodeWithText("Grouped").performClick().assertIsSelected()
        composeRule.onNodeWithTag("kanban-order-column-$fallbackId").performClick()
        composeRule.onNodeWithTag("kanban-child-property").performTextReplacement(" Phase ")
        composeRule.onNodeWithTag("kanban-save-columns").performClick()
        composeRule.onNodeWithTag("kanban-save-columns").performClick()
        composeRule.runOnIdle {
            assertEquals(KanbanChildNotesMode.GROUPED, saved?.childNotes)
            assertEquals(initial.columns[1].copy(childPropertyKey = "Phase"), saved?.columns?.first())
            assertEquals(listOf(fallbackId, "not-now", "done"), saved?.columns?.map { it.id })
        }
    }

}
