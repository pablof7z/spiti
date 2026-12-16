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
import io.f7z.spiti.domain.views.PersonalViewsStore
import io.f7z.spiti.domain.views.RecentSearchesStore
import io.f7z.spiti.domain.views.SavedView
import io.f7z.spiti.domain.views.SavedViewPresentation
import io.f7z.spiti.domain.views.SavedViewScope
import io.f7z.spiti.domain.views.SettingsNode
import io.f7z.spiti.domain.views.TodoViewLayout
import io.f7z.spiti.domain.workspace.HouseholdMember
import io.f7z.spiti.domain.workspace.HouseholdRoster
import io.f7z.spiti.domain.workspace.WorkspaceIndex
import io.f7z.spiti.domain.workspace.WorkspaceSidebarTree
import io.f7z.spiti.ui.settings.AppearanceSettingsScreen
import io.f7z.spiti.ui.shell.SearchAndQuickOpenScreen
import io.f7z.spiti.ui.theme.SpitiTheme
import io.f7z.spiti.ui.views.ContactsScreen
import io.f7z.spiti.ui.views.SavedViewScreen
import io.f7z.spiti.ui.views.TodosScreen
import io.f7z.spiti.ui.views.upsertSavedViewToStores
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
    fun savedViewFilterCurrentUserAndShareWritesSettingsJson() {
        val tempDir = Files.createTempDirectory("spiti-saved-views-test").toFile()
        val personalStore = PersonalViewsStore(tempDir)
        val pabloRef = testRoster().currentMember!!.reference
        val notes = mutableMapOf(
            "README.md" to "# Home\n",
            "tasks/mine.md" to "---\n\"Assigned to\": \"$pabloRef\"\n---\n# My Chores\n\n- [ ] Pay electric bill\n",
            "tasks/unassigned.md" to "# Open Repairs\n\n- [ ] Fix hinge\n",
        )
        var sharedSettings = mapOf(
            "/" to SettingsNode(mapOf("custom_extension" to JsonPrimitive("preserved")))
        )
        var savedViewCaptured: SavedView? = null

        composeRule.setContent {
            val index = remember {
                WorkspaceIndex.build(notes.keys.sorted(), { notes[it].orEmpty() })
            }
            var activeView by remember {
                mutableStateOf(SavedView.defaultHouseholdViews.first())
            }
            SpitiTheme {
                SavedViewScreen(
                    view = activeView,
                    index = index,
                    notesMap = notes,
                    roster = testRoster(),
                    onSaveView = { updated, _, _ ->
                        activeView = upsertSavedViewToStores(
                            view = updated,
                            currentSharedSettings = sharedSettings,
                            personalViewsStore = personalStore,
                            onWriteSharedRootSettings = { key, rootNode ->
                                sharedSettings = sharedSettings + (key to rootNode)
                            },
                        )
                        savedViewCaptured = activeView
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
        composeRule.onNodeWithTag("saved-view-filter-button").performClick()
        composeRule.onNodeWithTag("saved-view-filter-sheet").assertIsDisplayed()
        composeRule.onNodeWithTag("filter-category-assigned").performScrollTo().performClick()
        composeRule.onNodeWithTag("filter-assigned-current-user").performClick()
        composeRule.onNodeWithTag("filter-rule-apply-button").performScrollTo().performClick()
        composeRule.onNodeWithTag("filter-sheet-done").performScrollTo().performClick()

        // Wait until live draft filters down to Pablo's item only
        composeRule.waitUntil(5_000) {
            composeRule.onAllNodesWithText("Fix hinge").fetchSemanticsNodes().isEmpty()
        }
        composeRule.onNodeWithText("Pay electric bill").assertIsDisplayed()

        // Save the modified shared SavedView
        composeRule.onNodeWithTag("saved-view-save-button").performClick()
        composeRule.waitForIdle()

        val persistedRoot = sharedSettings["/"]!!
        assertEquals(JsonPrimitive("preserved"), persistedRoot.raw["custom_extension"])
        assertEquals(SavedViewScope.HOUSEHOLD, savedViewCaptured?.scope)
        val decodedViews = persistedRoot.savedViewsMap
        assertTrue(decodedViews != null && "default-todos" in decodedViews)
    }

    @Test
    fun todosScreenQuickAddShowCompletedAndUndoDelete() {
        val initialPacking = "# Packing\n\n- [ ] Milk\n- [x] Done Bread\n"
        val notes = mutableStateMapOf(
            "README.md" to "# Home\n",
            "trips/README.md" to "# Trips\n",
            "trips/packing.md" to initialPacking,
        )

        composeRule.setContent {
            val index = remember(notes.toMap()) {
                WorkspaceIndex.build(notes.keys.sorted(), { notes[it].orEmpty() })
            }
            SpitiTheme {
                TodosScreen(
                    index = index,
                    notesMap = notes,
                    roster = testRoster(),
                    todoLayout = TodoViewLayout.NESTED,
                    onOpenPage = {},
                    onSaveNote = { path, markdown -> notes[path] = markdown },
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
    fun calendarMonthWeekAgendaAndEventCreation() {
        val todayIso = NoteDocument.formatISODate(LocalDate.now())
        val notes = mutableStateMapOf(
            "README.md" to "# Home\n",
            "events/README.md" to "# Events\n",
            "events/picnic.md" to "---\ndate: $todayIso\n---\n# Family Picnic\n",
        )
        val view = SavedView(
            id = "events-calendar",
            title = "Events Calendar",
            viewAs = SavedViewPresentation.CALENDAR,
            calendarLayout = CalendarViewLayout.MONTH,
            filter = FilterGroup(children = listOf(
                FilterNode.Rule(FilterRule(
                    field = FilterField.Path,
                    op = FilterOperator.STARTS_WITH,
                    value = FilterValue.Str("/events/"),
                )),
            )),
        )

        val firstSave = CompletableDeferred<String>()
        var attempts = 0

        composeRule.setContent {
            val index = remember(notes.toMap()) {
                WorkspaceIndex.build(notes.keys.sorted(), { notes[it].orEmpty() })
            }
            val sidebar = remember(index) {
                WorkspaceSidebarTree.build(index.entries) { notes[it].orEmpty() }
            }
            SpitiTheme {
                SavedViewScreen(
                    view = view,
                    index = index,
                    notesMap = notes,
                    sidebarNodes = sidebar,
                    onSaveView = { _, _, _ -> null },
                    onOpenPage = {},
                    onSaveNote = { path, markdown -> notes[path] = markdown },
                    onCreateCalendarNote = { path, markdown ->
                        assertEquals("events/renew-passport.md", path)
                        attempts += 1
                        if (attempts == 1) firstSave.await() else {
                            notes[path] = markdown
                            null
                        }
                    },
                )
            }
        }

        // Month shows today's item in compact or expanded layout
        composeRule.onNodeWithTag("calendar-layout-week").performClick()
        composeRule.onNodeWithTag("calendar-layout-agenda").performClick()
        composeRule.onNodeWithText("Family Picnic").assertIsDisplayed()

        // Switch back to Month and create a new event
        composeRule.onNodeWithTag("calendar-layout-month").performClick()
        composeRule.onNodeWithTag("calendar-new-event-button").performClick()
        composeRule.onNodeWithTag("calendar-event-creation-sheet").assertIsDisplayed()

        composeRule.onNodeWithTag("calendar-event-kind-due").performClick()
        composeRule.onNodeWithTag("calendar-event-title-field").performTextInput("Renew Passport")
        composeRule.onNodeWithTag("calendar-event-save-button").performScrollTo().performClick()
        composeRule.onNodeWithTag("calendar-event-save-button").assertIsNotEnabled()
        firstSave.complete("A note already exists. Try again.")
        composeRule.onNodeWithText("A note already exists. Try again.").performScrollTo().assertIsDisplayed()
        composeRule.onNodeWithTag("calendar-event-title-field").performScrollTo().assertTextContains("Renew Passport")
        composeRule.onNodeWithTag("calendar-event-save-button").performScrollTo().performClick()

        composeRule.waitUntil(5_000) {
            composeRule.onAllNodesWithTag("calendar-event-creation-sheet").fetchSemanticsNodes().isEmpty()
        }
        val created = notes["events/renew-passport.md"]
        assertTrue(created != null && created.contains("due: $todayIso"))
    }

    @Test
    fun contactsSearchFilterAndCreateBlankContact() {
        val notes = mutableStateMapOf(
            "README.md" to "# Home\n",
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
        val personalViews = PersonalViewsStore(tempDir)

        val notes = mutableMapOf(
            "README.md" to "# Home\n",
            "trips/README.md" to "# Travel Plans\n",
            "trips/packing.md" to "# Packing List\n\nBring sunblock #travel\n",
        )
        var openedPath: String? = null
        var sharedSettings = mapOf(
            "/" to SettingsNode(mapOf("custom_flag" to JsonPrimitive(true)))
        )

        composeRule.setContent {
            val index = remember {
                WorkspaceIndex.build(notes.keys.sorted(), { notes[it].orEmpty() })
            }
            SpitiTheme {
                SearchAndQuickOpenScreen(
                    index = index,
                    notesMap = notes,
                    roster = testRoster(),
                    recentSearchesStore = recentStore,
                    onOpenNote = { openedPath = it },
                    onCreateNote = {},
                    onSaveView = { view ->
                        upsertSavedViewToStores(
                            view = view,
                            currentSharedSettings = sharedSettings,
                            personalViewsStore = personalViews,
                            onWriteSharedRootSettings = { k, n ->
                                sharedSettings = sharedSettings + (k to n)
                            },
                        )
                    },
                    onDismiss = {},
                )
            }
        }

        // Fuzzy Quick Open match for trips/packing.md
        composeRule.onNodeWithTag("search-query-field").performTextInput("pkng")
        composeRule.onNodeWithTag("quick-open-note-trips/packing.md").assertIsDisplayed()
        composeRule.onNodeWithText("Travel Plans").assertIsDisplayed()

        // Save search as a group view and keep the personal sidebar pin.
        composeRule.onNodeWithTag("search-save-view-button").performClick()
        composeRule.onNodeWithTag("save-view-title-input").performTextReplacement("Packing Search")
        composeRule.onNodeWithTag("save-view-confirm-button").performScrollTo().performClick()

        // Verify persisted in .settings.json with unknown key preserved & recent search recorded
        val rootAfterViewSave = sharedSettings["/"]!!
        assertEquals(JsonPrimitive(true), rootAfterViewSave.raw["custom_flag"])
        assertTrue(rootAfterViewSave.savedViewsMap!!.values.any { it.title == "Packing Search" })
        assertTrue(recentStore.entries.isNotEmpty())

        // Tapping Quick Open result opens it
        composeRule.onNodeWithTag("quick-open-note-trips/packing.md").performClick()
        assertEquals("trips/packing.md", openedPath)

        composeRule.onNodeWithTag("search-query-field").performTextReplacement("trips/")
        composeRule.onNodeWithTag("quick-open-folder-trips/").assertDoesNotExist()
        composeRule.onNodeWithTag("quick-open-note-trips/README.md").performClick()
        assertEquals("trips/README.md", openedPath)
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
                    groupKey = "group-1",
                    groupTitle = "Athens Home",
                    localSettings = localDoc,
                    sharedPathSettings = liveShared,
                    canEditShared = true,
                    onUpdateLocalSettings = { next ->
                        localDoc = next
                        localStore.save(next)
                    },
                    onUpdateSharedPathSettings = { pathKey, node ->
                        val next = if (node == null) {
                            liveShared - pathKey
                        } else {
                            liveShared + (pathKey to node)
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

        // Open Group Root override, ensure shared mode, and set Serif font preserving unknown keys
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
                groupKey = "group-1",
                path = "/trips",
                local = LocalSettingsDocument(),
                shared = sharedSettings,
            ).effective.bodyFont,
        )
    }
}
