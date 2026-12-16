package io.f7z.spiti

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.hasTestTag
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollToNode
import androidx.compose.ui.test.performTextInput
import androidx.test.ext.junit.runners.AndroidJUnit4
import io.f7z.spiti.domain.markdown.NoteDocument
import io.f7z.spiti.domain.views.KanbanBoardConfig
import io.f7z.spiti.domain.views.SavedView
import io.f7z.spiti.domain.views.SavedViewPresentation
import io.f7z.spiti.domain.workspace.WorkspaceIndex
import io.f7z.spiti.ui.theme.SpitiTheme
import io.f7z.spiti.ui.views.SavedViewScreen
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith

@RunWith(AndroidJUnit4::class)
class KanbanBoardUiTest {
    @get:Rule
    val composeRule = createComposeRule()

    @Test
    fun foldMoveAndCreateUseTheViewAndNoteCallbacks() {
        val notes = mutableStateMapOf("card.md" to "# Existing card")
        var savedConfig = KanbanBoardConfig.defaults
        composeRule.setContent {
            var view by remember { mutableStateOf(SavedView(
                id = "views/work.md",
                title = "Work",
                viewAs = SavedViewPresentation.KANBAN,
                kanbanConfig = savedConfig,
            )) }
            val snapshot = notes.toMap()
            val index = remember(snapshot) { WorkspaceIndex.build(snapshot.keys.toList(), snapshot::getValue) }
            SpitiTheme {
                SavedViewScreen(
                    view = view,
                    index = index,
                    notesMap = snapshot,
                    onSaveView = { view = it },
                    onOpenPage = {},
                    onSaveNote = { path, markdown -> notes[path] = markdown },
                    onCreateCalendarNote = { path, markdown -> notes[path] = markdown; null },
                    onSaveKanbanConfig = { config ->
                        savedConfig = config
                        view = view.copy(kanbanConfig = config)
                    },
                    onMoveKanbanNote = { path, previous, markdown ->
                        assertEquals(notes[path], previous)
                        notes[path] = markdown
                    },
                )
            }
        }

        val list = composeRule.onNodeWithTag("kanban-column-list")
        list.performScrollToNode(hasTestTag("kanban-column-done"))
        composeRule.onNodeWithTag("kanban-column-done").performClick()
        composeRule.runOnIdle { assertFalse(savedConfig.columns.single { it.id == "done" }.startsFolded) }

        list.performScrollToNode(hasTestTag("kanban-move-card.md"))
        composeRule.onNodeWithTag("kanban-move-card.md").performClick()
        composeRule.onNodeWithTag("kanban-move-to-done").performClick()
        composeRule.runOnIdle { assertEquals("done", NoteDocument(notes.getValue("card.md")).propertyValue("status")) }
        list.performScrollToNode(hasTestTag("kanban-card-card.md"))
        composeRule.onNodeWithTag("kanban-card-card.md").assertIsDisplayed()

        list.performScrollToNode(hasTestTag("kanban-add-done"))
        composeRule.onNodeWithTag("kanban-add-done").performClick()
        list.performScrollToNode(hasTestTag("kanban-composer-title"))
        composeRule.onNodeWithTag("kanban-composer-title").performTextInput("Finished the report")
        list.performScrollToNode(hasTestTag("kanban-compose-submit"))
        composeRule.onNodeWithTag("kanban-compose-submit").performClick()
        composeRule.runOnIdle {
            assertEquals("done", NoteDocument(notes.getValue("finished-the-report.md")).propertyValue("status"))
        }
    }
}
