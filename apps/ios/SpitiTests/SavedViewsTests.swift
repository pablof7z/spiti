import XCTest
@testable import Spiti

@MainActor
final class SavedViewsTests: XCTestCase {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("spiti-saved-views-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    func testPathPrefixMatching() {
        XCTAssertTrue(SavedViewEvaluator.matchesPathPrefix("path1.md", prefix: "/path1"))
        XCTAssertTrue(SavedViewEvaluator.matchesPathPrefix("path1/README.md", prefix: "/path1"))
        XCTAssertTrue(SavedViewEvaluator.matchesPathPrefix("path1/path2.md", prefix: "/path1"))
        XCTAssertTrue(SavedViewEvaluator.matchesPathPrefix("projects/move-to-platy-gialos/packing.md", prefix: "/projects/move-to-platy-gialos"))
        XCTAssertFalse(SavedViewEvaluator.matchesPathPrefix("path10.md", prefix: "/path1"))
        XCTAssertFalse(SavedViewEvaluator.matchesPathPrefix("other/path1.md", prefix: "/path1"))
    }

    func testComplexNestedAllAnyPredicateWithRelativeDatesTagsAndDynamicMe() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try WorkspaceStore(rootDirectory: dir)
        let aliceID = UUID()
        let bobID = UUID()
        let calendar = Calendar(identifier: .gregorian)
        let now = NoteDocument.parseISODate("2026-12-13")!

        // Matches: under /projects/move-to-platy-gialos, open todo, assigned to Alice (Me), created <= 7d ago, tagged #option1, not #option3
        store.edit(
            "projects/move-to-platy-gialos/movers.md",
            text: """
            ---
            created_at: 2026-12-01
            due: 2026-12-15
            Assigned to: "[@Alice](household-member:\(aliceID.uuidString.lowercased()))"
            ---
            # Movers

            - [ ] Call moving company #option1
            - [x] Already booked #option1
            - [ ] Excluded task #option1 #option3
            """
        )

        // Matches via second OR branch (due >= TODAY + 7 days) and unassigned
        store.edit(
            "projects/move-to-platy-gialos/utilities.md",
            text: """
            ---
            created_at: 2026-12-12
            due: 2026-12-25
            ---
            # Utilities

            - [ ] Transfer electricity #option2
            """
        )

        // Does NOT match: assigned to Bob (not Me and not unassigned)
        store.edit(
            "projects/move-to-platy-gialos/bob-task.md",
            text: """
            ---
            created_at: 2026-12-01
            Assigned to: "[@Bob](household-member:\(bobID.uuidString.lowercased()))"
            ---
            # Bob Task

            - [ ] Bob's chore #option1
            """
        )

        // Does NOT match: outside path
        store.edit(
            "other/errands.md",
            text: """
            ---
            created_at: 2026-12-01
            ---
            # Errands

            - [ ] Outside project #option1
            """
        )

        let filter = FilterGroup(
            match: .all,
            children: [
                .rule(FilterRule(field: .type, op: .equals, value: .string("todo"))),
                .rule(FilterRule(field: .status, op: .notEquals, value: .string("done"))),
                .rule(FilterRule(field: .assigned, op: .inList, value: .stringList([SavedViewAssigneeToken.currentUser, SavedViewAssigneeToken.unassigned]))),
                .rule(FilterRule(field: .path, op: .startsWith, value: .string("/projects/move-to-platy-gialos"))),
                .group(FilterGroup(
                    match: .any,
                    children: [
                        .rule(FilterRule(field: .createdAt, op: .lessThanOrEqual, value: .date(.relativeDays(-7)))),
                        .rule(FilterRule(field: .due, op: .greaterThanOrEqual, value: .date(.relativeDays(7))))
                    ]
                )),
                .rule(FilterRule(field: .tags, op: .inList, value: .stringList(["option1", "option2"]))),
                .rule(FilterRule(field: .tags, op: .notInList, value: .stringList(["option3", "option4"])))
            ]
        )

        let view = SavedView(
            title: "Move Tasks",
            filter: filter,
            sort: SavedViewSort(field: .due, direction: .descending),
            viewAs: .todos,
            todoLayout: .nested,
            showMatchingCount: true,
            showUnreadIndicator: true
        )

        // Evaluate as Alice
        let aliceContext = SavedViewEvaluator.Context(
            index: store.index,
            textForPath: { store.text(for: $0) },
            currentMemberID: aliceID,
            unseenPaths: ["projects/move-to-platy-gialos/movers.md"],
            now: now,
            calendar: calendar
        )
        let aliceResult = SavedViewEvaluator.evaluate(view: view, context: aliceContext)
        XCTAssertEqual(aliceResult.matchingCount, 2)
        XCTAssertTrue(aliceResult.hasUnread)
        // Due date descending: utilities (Dec 25) before movers (Dec 15)
        XCTAssertEqual(aliceResult.todoGroups.map(\.pagePath), [
            "projects/move-to-platy-gialos/utilities.md",
            "projects/move-to-platy-gialos/movers.md"
        ])
        let moversItems = aliceResult.todoGroups[1].items.map(\.displayText)
        XCTAssertEqual(moversItems, ["Call moving company #option1"])

        // Evaluate as Bob -> dynamic `current_user` switches from Alice to Bob!
        let bobContext = SavedViewEvaluator.Context(
            index: store.index,
            textForPath: { store.text(for: $0) },
            currentMemberID: bobID,
            unseenPaths: ["projects/move-to-platy-gialos/movers.md"],
            now: now,
            calendar: calendar
        )
        let bobResult = SavedViewEvaluator.evaluate(view: view, context: bobContext)
        XCTAssertEqual(bobResult.matchingCount, 2)
        // Bob does not match movers.md (unseen), so unread is false for Bob!
        XCTAssertFalse(bobResult.hasUnread)
        let bobPaths = Set(bobResult.todoGroups.map(\.pagePath))
        XCTAssertEqual(bobPaths, [
            "projects/move-to-platy-gialos/utilities.md",
            "projects/move-to-platy-gialos/bob-task.md"
        ])
    }

    func testHouseholdViewsPreserveRootAppearanceAndSeededFlag() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try WorkspaceStore(rootDirectory: dir)
        // Pre-seeded defaults exist on fresh workspace
        XCTAssertEqual(store.householdSavedViews.map(\.id), [
            SavedView.defaultTodosID,
            SavedView.defaultCalendarID,
            SavedView.defaultContactsID
        ])

        // Write a root appearance font first
        var rootNode = SettingsNode()
        rootNode.appearanceFont = .serif
        try store.notes.setPathSettings(path: "/", settingsJson: rootNode.jsonString())
        try store.reload()

        // Save custom household view -> must preserve appearance.font = serif!
        let custom = SavedView(
            id: "custom-move",
            title: "Move",
            scope: .household,
            viewAs: .todos,
            todoLayout: .list
        )
        try store.saveHouseholdViews(store.householdSavedViews + [custom])

        let rootAfter = LayeredSettingsResolver.rootSharedNode(in: store.sharedPathSettings).node
        XCTAssertEqual(rootAfter.appearanceFont, .serif)
        XCTAssertTrue(rootAfter.savedViewsSeeded)
        XCTAssertEqual(store.householdSavedViews.count, 4)
        XCTAssertEqual(store.savedView(id: "custom-move")?.todoLayout, .list)

        // Deleting all household views keeps saved_views_seeded = true so defaults do not reappear
        try store.saveHouseholdViews([])
        XCTAssertEqual(store.householdSavedViews, [])
    }

    func testPersonalViewsStoreRoundTripAndIsolation() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try WorkspaceStore(rootDirectory: dir)
        let personal = SavedView(
            id: "my-personal",
            title: "My Errands",
            scope: .personal,
            isPinned: true,
            viewAs: .notes
        )
        store.upsertPersonalSavedView(personal)
        XCTAssertEqual(store.personalSavedViews.count, 1)
        XCTAssertTrue(store.allPinnedViews.contains(where: { $0.id == "my-personal" }))

        // Reloading from disk preserves personal views without touching household views
        let reloaded = try WorkspaceStore(rootDirectory: dir)
        XCTAssertEqual(reloaded.personalSavedViews.map(\.id), ["my-personal"])
        XCTAssertFalse(reloaded.householdSavedViews.contains(where: { $0.id == "my-personal" }))

        reloaded.deletePersonalSavedView(id: "my-personal")
        XCTAssertTrue(reloaded.personalSavedViews.isEmpty)
    }

    func testCreatedAtStampingAndUnquotedParsing() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try WorkspaceStore(rootDirectory: dir)
        let createdPath = store.createNote(title: "Fresh Note")
        let doc = NoteDocument(store.text(for: createdPath))
        XCTAssertNotNil(doc.createdAt)
        XCTAssertNotNil(store.index.entry(forPath: createdPath)?.createdAt)
        // created_at is a reserved built-in field and does not pollute customProperties
        XCTAssertFalse(doc.customProperties.contains(where: { $0.id == "created_at" }))

        // Unquoted YYYY-MM-DD manual backfill also parses cleanly
        let manual = NoteDocument("---\ncreated_at: 2026-12-05\n---\n# Old Note\n")
        XCTAssertNotNil(manual.createdAt)

        // Missing created_at does not match strict created_at range filter
        store.edit("legacy.md", text: "# Legacy\nNo created_at")
        let recentView = SavedView(
            title: "Recent Created",
            filter: FilterGroup(children: [
                .rule(FilterRule(field: .createdAt, op: .greaterThanOrEqual, value: .date(.relativeDays(-7))))
            ]),
            viewAs: .notes
        )
        let eval = store.evaluateSavedView(recentView)
        XCTAssertTrue(eval.matchingNotePaths.contains(createdPath.lowercased()))
        XCTAssertFalse(eval.matchingNotePaths.contains("legacy.md"))
    }

    func testDoneOnlyTodoViewAndEmptyNestedOrGroupAndMixedCaseUnseen() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try WorkspaceStore(rootDirectory: dir)
        store.edit(
            "Projects/DoneList.md",
            text: """
            # Done List

            - [x] Finished task #home
            - [ ] Still open #home
            """
        )

        let doneView = SavedView(
            title: "Completed",
            filter: FilterGroup(
                match: .all,
                children: [
                    .rule(FilterRule(field: .type, op: .equals, value: .string("todo"))),
                    .rule(FilterRule(field: .status, op: .equals, value: .string("done")))
                ]
            ),
            viewAs: .todos
        )

        let eval = SavedViewEvaluator.evaluate(
            view: doneView,
            context: SavedViewEvaluator.Context(
                index: store.index,
                textForPath: { store.text(for: $0) },
                currentMemberID: nil,
                unseenPaths: ["Projects/DoneList.md"] // mixed case
            )
        )
        XCTAssertEqual(eval.matchingCount, 1)
        XCTAssertTrue(eval.hasUnread)

        let allowedIDs = Set(eval.todoGroups.flatMap(\.allItems).map(\.id))
        let outline = store.index.todoOutline(
            filter: .init(),
            sort: .mostRecent,
            allowedItemIDs: allowedIDs,
            includeMatchedCompletedInSections: true
        )
        XCTAssertEqual(outline.sections.count, 1)
        XCTAssertEqual(outline.sections[0].rows.map(\.item.displayText), ["Finished task #home"])

        // Empty nested group inside Any (OR) must NOT match everything
        let emptyNestedOr = SavedView(
            title: "Narrow OR",
            filter: FilterGroup(
                match: .any,
                children: [
                    .group(FilterGroup(match: .all, children: [])),
                    .rule(FilterRule(field: .tags, op: .inList, value: .stringList(["nonexistent"])))
                ]
            ),
            viewAs: .notes
        )
        let orEval = store.evaluateSavedView(emptyNestedOr)
        XCTAssertEqual(orEval.matchingCount, 0)

        // Duplicate view IDs passed to sidebar controller must not crash
        let controller = WorkspaceSidebarOutlineController()
        controller.loadViewIfNeeded()
        let dup = SavedViewSidebarSummary(view: doneView, matchingCount: 1, hasUnread: true)
        controller.update(
            mode: .fullSidebar,
            tree: [],
            savedViews: [dup, dup],
            pinnedItems: [],
            rootIcon: nil,
            selection: .home,
            expandedNodeIDs: []
        )
    }

    func testEnglishFormatterRecentSearchesAndNotesCardLayout() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let pabloID = UUID()
        let marinaID = UUID()
        let eleniID = UUID()
        let roster = HouseholdRoster(
            currentMemberID: marinaID,
            members: [
                HouseholdMember(id: pabloID, name: "Pablo", detail: nil, active: true, avatarData: nil),
                HouseholdMember(id: marinaID, name: "Marina", detail: nil, active: true, avatarData: nil),
                HouseholdMember(id: eleniID, name: "Eleni", detail: nil, active: true, avatarData: nil)
            ]
        )

        let tagged = FilterRule(field: .tags, op: .inList, value: .stringList(["1", "2"]))
        XCTAssertEqual(SavedViewRuleFormatter.englishPhrase(for: tagged, roster: roster), "Tagged #1 or #2")

        let notTagged = FilterRule(field: .tags, op: .notInList, value: .stringList(["1", "2"]))
        XCTAssertEqual(SavedViewRuleFormatter.englishPhrase(for: notTagged, roster: roster), "Not tagged #1 or #2")

        let unassignedOnly = FilterRule(field: .assigned, op: .inList, value: .stringList([SavedViewAssigneeToken.unassigned]))
        XCTAssertEqual(SavedViewRuleFormatter.englishPhrase(for: unassignedOnly, roster: roster), "Unassigned")

        let currentUserOnly = FilterRule(field: .assigned, op: .inList, value: .stringList([SavedViewAssigneeToken.currentUser]))
        XCTAssertEqual(SavedViewRuleFormatter.englishPhrase(for: currentUserOnly, roster: roster), "Assigned to current user")

        let unassignedAndPeople = FilterRule(
            field: .assigned,
            op: .inList,
            value: .stringList([SavedViewAssigneeToken.unassigned, pabloID.uuidString, eleniID.uuidString, marinaID.uuidString])
        )
        XCTAssertEqual(
            SavedViewRuleFormatter.englishPhrase(for: unassignedAndPeople, roster: roster),
            "Unassigned or assigned to Pablo, Eleni, or Marina"
        )

        let assigned = FilterRule(field: .assigned, op: .inList, value: .stringList([marinaID.uuidString, eleniID.uuidString]))
        let combined = FilterGroup(match: .all, children: [.rule(notTagged), .rule(assigned)])
        XCTAssertEqual(
            SavedViewRuleFormatter.englishSummary(for: combined, roster: roster),
            "Not tagged #1 or #2 and Assigned to Marina or Eleni"
        )

        let textRule = FilterRule(field: .text, op: .contains, value: .string("plumber"))
        XCTAssertEqual(SavedViewRuleFormatter.englishPhrase(for: textRule, roster: roster), "Contains \"plumber\"")

        // RecentSearchesStore records, dedupes, persists, and clears
        let store = try WorkspaceStore(rootDirectory: dir)
        store.recordRecentSearch(RecentSearchEntry(summary: "tagged #marina", query: "", filter: FilterGroup(children: [.rule(tagged)])))
        store.recordRecentSearch(RecentSearchEntry(summary: "\"plumber\"", query: "plumber", filter: FilterGroup()))
        store.recordRecentSearch(RecentSearchEntry(summary: "tagged #marina", query: "", filter: FilterGroup(children: [.rule(tagged)])))
        XCTAssertEqual(store.recentSearches.count, 2)
        XCTAssertEqual(store.recentSearches[0].summary, "tagged #marina")

        let reloaded = try WorkspaceStore(rootDirectory: dir)
        XCTAssertEqual(reloaded.recentSearches.map(\.summary), ["tagged #marina", "\"plumber\""])
        reloaded.clearRecentSearches()
        XCTAssertTrue(reloaded.recentSearches.isEmpty)

        // NotesViewLayout.cards persists cleanly
        let cardView = SavedView(id: "cards-view", title: "Board", viewAs: .notes, notesLayout: .cards)
        let encoded = try JSONEncoder().encode(cardView)
        let decoded = try JSONDecoder().decode(SavedView.self, from: encoded)
        XCTAssertEqual(decoded.notesLayout, .cards)
    }

    func testTodoViewSwitchedToNotesShowsContainingNotes() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try WorkspaceStore(rootDirectory: dir)
        store.edit("kitchen.md", text: "# Kitchen\n\n- [ ] Fix sink\n")
        store.edit("done-list.md", text: "# Done List\n\n- [x] Already finished\n")
        store.edit("plain-note.md", text: "# Plain Note\n\nNo todos here.\n")

        let openTodosAsNotes = SavedView(
            title: "Todos as Notes",
            filter: FilterGroup(
                match: .all,
                children: [
                    .rule(FilterRule(field: .type, op: .inList, value: .stringList(["todo"]))),
                    .rule(FilterRule(field: .status, op: .inList, value: .stringList(["open"])))
                ]
            ),
            viewAs: .notes
        )
        let result = store.evaluateSavedView(openTodosAsNotes)
        XCTAssertEqual(result.entries.map(\.path), ["kitchen.md"])
        XCTAssertEqual(result.matchingCount, 1)
    }
}
