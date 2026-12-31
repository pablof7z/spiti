package io.f7z.spiti

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.assertIsNotEnabled
import androidx.compose.ui.test.assertTextContains
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.onAllNodesWithTag
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.test.performTextClearance
import androidx.compose.ui.test.performTextInput
import androidx.compose.ui.test.performTextReplacement
import androidx.test.ext.junit.runners.AndroidJUnit4
import io.f7z.spiti.domain.markdown.NoteDocument
import io.f7z.spiti.domain.views.CalendarViewLayout
import io.f7z.spiti.domain.views.FilterField
import io.f7z.spiti.domain.views.FilterGroup
import io.f7z.spiti.domain.views.FilterNode
import io.f7z.spiti.domain.views.FilterOperator
import io.f7z.spiti.domain.views.FilterRule
import io.f7z.spiti.domain.views.FilterValue
import io.f7z.spiti.domain.views.FontSetting
import io.f7z.spiti.domain.views.FontSizeSetting
import io.f7z.spiti.domain.views.LayeredSettingsResolver
import io.f7z.spiti.domain.views.LocalSettingsDocument
import io.f7z.spiti.domain.views.LocalSettingsStore
import io.f7z.spiti.domain.views.RecentSearchesStore
import io.f7z.spiti.domain.views.WorkspaceView
import io.f7z.spiti.domain.views.ViewEvalOptions
import io.f7z.spiti.domain.views.ViewDocument
import io.f7z.spiti.domain.views.ViewPresentation
import io.f7z.spiti.domain.views.SettingsNode
import io.f7z.spiti.domain.views.TodoViewLayout
import io.f7z.spiti.domain.workspace.HouseholdMember
import io.f7z.spiti.domain.workspace.HouseholdRoster
import io.f7z.spiti.domain.workspace.WorkspaceIndex
import io.f7z.spiti.domain.workspace.WorkspaceSidebarTree
import io.f7z.spiti.ui.settings.AppearanceSettingsScreen
import io.f7z.spiti.ui.commands.LauncherMode
import io.f7z.spiti.ui.shell.SearchAndQuickOpenScreen
import io.f7z.spiti.ui.shell.WorkspaceLauncherSession
import io.f7z.spiti.ui.theme.SpitiTheme
import io.f7z.spiti.ui.views.ContactsScreen
import io.f7z.spiti.ui.views.ViewScreen
import io.f7z.spiti.ui.views.TodosScreen
import kotlinx.coroutines.CompletableDeferred
import kotlinx.serialization.json.JsonPrimitive
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import java.nio.file.Files
import java.time.LocalDate

@RunWith(AndroidJUnit4::class)
class ViewsAndSearchUiTest {

    @get:Rule
    val composeRule = createComposeRule()

    @get:Rule
    val viewWorkspace = ViewEngineTestWorkspace()

    private fun testRoster(): HouseholdRoster = HouseholdRoster(
        currentMemberId = "11111111-1111-4111-8111-111111111111",
        members = listOf(
            HouseholdMember(
                id = "11111111-1111-4111-8111-111111111111",
                name = "Pablo",
                detail = null,
                active = true,
            ),
            HouseholdMember(
                id = "22222222-2222-4222-8222-222222222222",
                name = "Elena",
                detail = null,
                active = true,
            ),
        ),
    )

    @Test
    fun viewFilterCurrentUserAndSaveWritesViewNote() {
        val pabloRef = testRoster().currentMember!!.reference
        val starterTodos = ViewDocument.starterViews.first()
        val notes = mutableMapOf(
            "home.md" to "# Home\n",
            starterTodos.id to ViewDocument.serialize(starterTodos),
            "tasks/mine.md" to "---\n\"Assigned to\": \"$pabloRef\"\n---\n# My Chores\n\n- [ ] Pay electric bill\n",
            "tasks/unassigned.md" to "# Open Repairs\n\n- [ ] Fix hinge\n",
        )
        var viewCaptured: WorkspaceView? = null

        composeRule.setContent {
            val index = remember {
                WorkspaceIndex.build(notes.keys.sorted(), { notes[it].orEmpty() })
            }
            var activeView by remember {
                mutableStateOf(starterTodos)
            }
            SpitiTheme {
                ViewScreen(
                    view = activeView,
                    index = index,
                    notesMap = notes,
                    roster = testRoster(),
                    evaluateView = { view, query, retention ->
                        val member = checkNotNull(testRoster().currentMember)
                        viewWorkspace.evaluate(
                            notes, view,
                            ViewEvalOptions(
                                extraSearchText = query,
                                currentMemberIdOverride = member.id,
                                currentMemberNamesOverride = listOf(member.name),
                                stickyRetention = retention,
                            ),
                        )
                    },
                    onSaveView = { updated, _, _ ->
                        notes[updated.id] = ViewDocument.serialize(updated, notes[updated.id])
                        activeView = checkNotNull(ViewDocument.parse(updated.id, notes[updated.id]!!))
                        viewCaptured = activeView
                        null
                    },
                    onOpenPage = {},
                    onSaveNote = { p, m -> notes[p] = m },
                )
            }
        }

        // Both todos initially appear
        composeRule.onNodeWithText("Pay electric bill").assertIsDisplayed()
        composeRule.onNodeWithText("Fix hinge").assertIsDisplayed()

        // Open filter sheet and restrict to Current user
        composeRule.onNodeWithTag("view-filter-button").performClick()
        composeRule.onNodeWithTag("view-filter-sheet").assertIsDisplayed()
        composeRule.onNodeWithTag("filter-category-assigned").performScrollTo().performClick()
        composeRule.onNodeWithTag("filter-assigned-current-user").performClick()
        composeRule.onNodeWithTag("filter-rule-apply-button").performScrollTo().performClick()
        composeRule.onNodeWithTag("filter-sheet-done").performScrollTo().performClick()

        // Wait until live draft filters down to Pablo's item only
        composeRule.waitUntil(5_000) {
            composeRule.onAllNodesWithText("Fix hinge").fetchSemanticsNodes().isEmpty()
        }
        composeRule.onNodeWithText("Pay electric bill").assertIsDisplayed()

        // Save the modified file-backed WorkspaceView
        composeRule.onNodeWithTag("view-save-button").performClick()
        composeRule.waitForIdle()

        val reparsed = ViewDocument.parse(starterTodos.id, notes[starterTodos.id].orEmpty())
        assertEquals(starterTodos.id, viewCaptured?.id)
        assertTrue(reparsed != null && reparsed.filter.ruleCount >= 3)
    }

    @Test
    fun todosScreenQuickAddShowCompletedAndUndoDelete() {
        val initialPacking = "# Packing\n\n- [ ] Milk\n- [x] Done Bread\n"
        val notes = mutableStateMapOf(
            "home.md" to "# Home\n",
            "trips.md" to "# Trips\n",
            "trips/packing.md" to initialPacking,
        )

        val view = WorkspaceView(id = "todos", title = "Todos", viewAs = ViewPresentation.TODOS)
        composeRule.setContent {
            val snapshot = notes.toMap()
            val index = remember(snapshot) { WorkspaceIndex.build(snapshot.keys.sorted(), snapshot::getValue) }
            val evaluation = remember(snapshot) { viewWorkspace.evaluate(snapshot, view) }
            SpitiTheme {
                TodosScreen(
                    index = index,
                    notesMap = notes,
                    roster = testRoster(),
                    todoLayout = TodoViewLayout.NESTED,
                    todoGroups = evaluation.todoGroups,
                    onOpenPage = {},
                    onSaveNote = { path, markdown -> notes[path] = markdown },
                    onToggleChecklist = { _, _, _ -> error("This test does not toggle a checklist item") },
                )
            }
        }

        // Grouped header breadcrumb + open todo
        composeRule.onNodeWithText("Trips \u203A").assertIsDisplayed()
        composeRule.onNodeWithText("Packing").assertIsDisplayed()
        composeRule.onNodeWithText("Milk").assertIsDisplayed()

        // Toggle Show 1 completed
        composeRule.onNodeWithTag("todos-toggle-completed-button").performClick()
        composeRule.onNodeWithText("Done Bread").assertIsDisplayed()

        // Inline quick-add
        composeRule.onNodeWithTag("todos-quick-add-trips/packing.md").performClick()
        composeRule.onNodeWithTag("todos-quick-add-input-trips/packing.md").performTextInput("Sunscreen")
        composeRule.onNodeWithTag("todos-quick-add-submit-trips/packing.md").performClick()
        composeRule.onNodeWithText("Sunscreen").assertIsDisplayed()
        assertTrue(notes["trips/packing.md"]!!.contains("- [ ] Sunscreen"))

        // Delete Milk via overflow menu -> Undo via Snackbar
        val milkLineLoc = notes["trips/packing.md"]!!.indexOf("- [ ] Milk")
        val milkId = "trips/packing.md#$milkLineLoc"
        composeRule.onNodeWithTag("todos-more-$milkId").performClick()
        composeRule.onNodeWithTag("todos-delete-$milkId").performClick()

        composeRule.waitUntil(5_000) {
            composeRule.onAllNodesWithText("Undo").fetchSemanticsNodes().isNotEmpty()
        }
        assertFalse(notes["trips/packing.md"]!!.contains("- [ ] Milk"))

        composeRule.onNodeWithText("Undo").performClick()
        composeRule.waitUntil(5_000) {
            composeRule.onAllNodesWithText("Milk").fetchSemanticsNodes().isNotEmpty()
        }
        assertTrue(notes["trips/packing.md"]!!.contains("- [ ] Milk"))
    }

    @Test
    fun calendarMonthAndAgendaOnly() {
        val todayIso = NoteDocument.formatISODate(LocalDate.now())
        val notes = mutableStateMapOf(
            "home.md" to "# Home\n",
            "events.md" to "# Events\n",
            "events/picnic.md" to "---\ndate: $todayIso\n---\n# Family Picnic\n",
        )
        val view = WorkspaceView(
            id = "events-calendar",
            title = "Events Calendar",
            viewAs = ViewPresentation.CALENDAR,
            calendarLayout = CalendarViewLayout.MONTH,
            filter = FilterGroup(children = listOf(
                FilterNode.Rule(FilterRule(
                    field = FilterField.Path,
                    op = FilterOperator.STARTS_WITH,
                    value = FilterValue.Str("/events/"),
                )),
            )),
        )

        composeRule.setContent {
            val index = remember(notes.toMap()) {
                WorkspaceIndex.build(notes.keys.sorted(), { notes[it].orEmpty() })
            }
            val sidebar = remember(index) {
                WorkspaceSidebarTree.build(index.entries) { notes[it].orEmpty() }
            }
            SpitiTheme {
                ViewScreen(
                    view = view,
                    index = index,
                    notesMap = notes,
                    sidebarNodes = sidebar,
                    evaluateView = { draft, query, retention ->
                        viewWorkspace.evaluate(notes, draft, ViewEvalOptions(extraSearchText = query, stickyRetention = retention))
                    },
                    onSaveView = { _, _, _ -> null },
                    onOpenPage = {},
                    onSaveNote = { path, markdown -> notes[path] = markdown },
                )
            }
        }

        // Calendar is trimmed to Month and Agenda only (no Week view or in-calendar event creation)
        composeRule.onNodeWithTag("calendar-layout-week").assertDoesNotExist()
        composeRule.onNodeWithTag("calendar-new-event-button").assertDoesNotExist()
        composeRule.onNodeWithTag("calendar-layout-agenda").performClick()
        composeRule.onNodeWithText("Family Picnic").assertIsDisplayed()
        composeRule.onNodeWithTag("calendar-layout-month").performClick()
        composeRule.onNodeWithTag("calendar-period-title").assertIsDisplayed()
    }

    @Test
    fun contactsSearchFilterAndCreateBlankContact() {
        val notes = mutableStateMapOf(
            "home.md" to "# Home\n",
            "contacts/alice.md" to "---\ntype: contact\nphone: \"555-0100\"\n---\n# Alice Plumber\n\n#plumbing\n",
            "contacts/bob.md" to "---\ntype: contact\nrole: \"Painter\"\n---\n# Bob Painter\n\n#paint\n",
        )

        composeRule.setContent {
            val index = remember(notes.toMap()) {
                WorkspaceIndex.build(notes.keys.sorted(), { notes[it].orEmpty() })
            }
            SpitiTheme {
                ContactsScreen(
                    index = index,
                    notesMap = notes,
                    roster = testRoster(),
                    onOpenContact = {},
                    onCreateContactNote = { path, markdown -> notes[path] = markdown },
                )
            }
        }

        composeRule.onNodeWithText("Alice Plumber").assertIsDisplayed()
        composeRule.onNodeWithText("Bob Painter").assertIsDisplayed()

        // Filter by tag #paint
        composeRule.onNodeWithTag("contacts-filter-button").performClick()
        composeRule.onNodeWithTag("contacts-tag-paint").performClick()
        composeRule.onNodeWithTag("contacts-filter-done").performClick()

        composeRule.waitUntil(5_000) {
            composeRule.onAllNodesWithText("Alice Plumber").fetchSemanticsNodes().isEmpty()
        }
        composeRule.onNodeWithText("Bob Painter").assertIsDisplayed()

        // Clear tag filter
        composeRule.onNodeWithTag("contacts-active-clear").performClick()
        composeRule.onNodeWithText("Alice Plumber").assertIsDisplayed()

        // Search query
        composeRule.onNodeWithTag("contacts-search-field").performTextInput("Alice")
        composeRule.waitUntil(5_000) {
            composeRule.onAllNodesWithText("Bob Painter").fetchSemanticsNodes().isEmpty()
        }
        composeRule.onNodeWithTag("contacts-search-field").performTextClearance()

        // Create blank contact
        composeRule.onNodeWithTag("contacts-add-button").performClick()
        composeRule.onNodeWithTag("contacts-new-action").performClick()
        composeRule.onNodeWithTag("new-contact-name").performTextInput("Dr. Nikos")
        composeRule.onNodeWithTag("new-contact-phone").performTextInput("210-555-0199")
        composeRule.onNodeWithTag("new-contact-save").performScrollTo().performClick()

        composeRule.waitUntil(5_000) {
            notes.keys.any { it.contains("nikos") }
        }
        val createdMarkdown = notes.entries.first { it.key.contains("nikos") }.value
        assertTrue(NoteDocument(createdMarkdown).isContact)
        assertEquals("210-555-0199", NoteDocument(createdMarkdown).propertyValue("phone"))
    }

    @Test
    fun quickOpenRecentSearchesAndSaveView() {
        val tempDir = Files.createTempDirectory("spiti-quickopen-test").toFile()
        val recentStore = RecentSearchesStore(tempDir)

        val notes = mutableMapOf(
            "home.md" to "# Home\n",
            "trips.md" to "# Travel Plans\n",
            "trips/packing.md" to "# Packing List\n\nBring sunblock #travel\n",
        )
        val launcher = WorkspaceLauncherSession()
        var openedPath: String? = null
        val viewNotes = mutableMapOf<String, String>()

        composeRule.setContent {
            val index = remember {
                WorkspaceIndex.build(notes.keys.sorted(), { notes[it].orEmpty() })
            }
            SpitiTheme {
                SearchAndQuickOpenScreen(
                    index = index,
                    notesMap = notes,
                    roster = testRoster(),
                    launcher = launcher,
                    onRecordRecentSearch = { recentStore.record(it) },
                    onOpenNote = { openedPath = it },
                    onCreateNote = {},
                    onSaveView = { view ->
                        val path = "views/${view.title.lowercase().replace(' ', '-')}.md"
                        viewNotes[path] = ViewDocument.serialize(view.copy(id = path))
                    },
                )
            }
        }

        // Fuzzy Quick Open match for trips/packing.md
        composeRule.onNodeWithTag("search-query-field").performTextInput("pkng")
        composeRule.onNodeWithTag("quick-open-note-trips/packing.md").assertIsDisplayed()
        composeRule.onNodeWithText("Travel Plans").assertIsDisplayed()

        // Save search as a file-backed view note.
        composeRule.runOnIdle { launcher.mode = LauncherMode.SEARCH }
        composeRule.onNodeWithTag("search-save-view-button").performClick()
        composeRule.onNodeWithTag("save-view-title-input").performTextReplacement("Packing Search")
        composeRule.onNodeWithTag("save-view-confirm-button").performScrollTo().performClick()

        // Verify persisted as a file-backed view note & recent search recorded
        val savedPath = "views/packing-search.md"
        composeRule.runOnIdle {
            val markdown = checkNotNull(viewNotes[savedPath]) {
                "Expected $savedPath from the save callback. Saved paths: ${viewNotes.keys}"
            }
            val parsedView = checkNotNull(ViewDocument.parse(savedPath, markdown))
            assertEquals("Packing Search", parsedView.title)
            assertTrue(recentStore.entries.isNotEmpty())
        }

        // Tapping Quick Open result opens it
        composeRule.runOnIdle { launcher.mode = LauncherMode.QUICK_OPEN }
        composeRule.onNodeWithTag("quick-open-note-trips/packing.md").performClick()
        composeRule.runOnIdle { assertEquals("trips/packing.md", openedPath) }

        composeRule.onNodeWithTag("search-query-field").performTextReplacement("trips/")
        composeRule.onNodeWithTag("quick-open-folder-trips/").assertDoesNotExist()
        composeRule.onNodeWithTag("quick-open-note-trips.md").performClick()
        composeRule.runOnIdle { assertEquals("trips.md", openedPath) }
    }

    @Test
    fun layeredAppearanceSettingsPersistAndResolve() {
        val tempDir = Files.createTempDirectory("spiti-appearance-test").toFile()
        val localStore = LocalSettingsStore(tempDir)
        var sharedSettings = mapOf(
            "/" to SettingsNode(mapOf("custom_flag" to JsonPrimitive(true)))
        )

        composeRule.setContent {
            var localDoc by remember { mutableStateOf(localStore.load()) }
            var liveShared by remember { mutableStateOf(sharedSettings) }
            SpitiTheme {
                AppearanceSettingsScreen(
                    groupTitle = "Athens Home",
                    localSettings = localDoc,
                    sharedPathSettings = liveShared,
                    canEditShared = true,
                    onUpdateLocalSettings = { next ->
                        localDoc = next
                        localStore.save(next)
                    },
                    onUpdateSharedPathSettings = { updates ->
                        val next = liveShared.toMutableMap()
                        for ((pathKey, node) in updates) {
                            if (node == null) {
                                next.remove(pathKey)
                            } else {
                                next[pathKey] = node
                            }
                        }
                        liveShared = next
                        sharedSettings = next
                    },
                    onBack = {},
                )
            }
        }

        composeRule.onNodeWithTag("appearance-settings-screen").assertIsDisplayed()

        // Update app font size -> verified saved to localStore
        composeRule.onNodeWithTag("appearance-app-size-large").performClick()
        assertEquals(FontSizeSetting.LARGE, localStore.load().app.appearanceFontSize)

        // Open Group Root override and set Serif font preserving unknown keys
        composeRule.onNodeWithTag("appearance-override-group-root").performScrollTo().performClick()
        composeRule.onNodeWithTag("path-appearance-screen").assertIsDisplayed()
        composeRule.onNodeWithTag("path-appearance-font-row").performScrollTo().performClick()
        composeRule.onNodeWithTag("font-option-serif").performClick()

        val rootAfterFont = sharedSettings["/"]!!
        assertEquals(FontSetting.Serif, rootAfterFont.appearanceFont)
        assertEquals(JsonPrimitive(true), rootAfterFont.raw["custom_flag"])
        assertEquals(
            FontSetting.Serif,
            LayeredSettingsResolver.resolveAppearance(
                path = "/trips",
                local = LocalSettingsDocument(),
                shared = sharedSettings,
            ).effective.bodyFont,
        )
    }
}
