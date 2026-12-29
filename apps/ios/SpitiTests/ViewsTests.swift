import SwiftUI
import UIKit
import XCTest
@testable import Spiti

@MainActor
final class ViewsTests: XCTestCase {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("spiti-views-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    func testPathPrefixMatching() {
        XCTAssertTrue(ViewEvaluator.matchesPathPrefix("path1.md", prefix: "/path1"))
        XCTAssertTrue(ViewEvaluator.matchesPathPrefix("path1.md", prefix: "/path1"))
        XCTAssertTrue(ViewEvaluator.matchesPathPrefix("path1/path2.md", prefix: "/path1"))
        XCTAssertTrue(ViewEvaluator.matchesPathPrefix("projects/move-to-platy-gialos/packing.md", prefix: "/projects/move-to-platy-gialos"))
        XCTAssertFalse(ViewEvaluator.matchesPathPrefix("path10.md", prefix: "/path1"))
        XCTAssertFalse(ViewEvaluator.matchesPathPrefix("other/path1.md", prefix: "/path1"))
        XCTAssertFalse(ViewEvaluator.matchesPathPrefix("path1.md", prefix: "/path1", strictDescendants: true))
        XCTAssertFalse(ViewEvaluator.matchesPathPrefix("path1.md", prefix: "/path1", strictDescendants: true))
        XCTAssertTrue(ViewEvaluator.matchesPathPrefix("path1/path2.md", prefix: "/path1", strictDescendants: true))
    }

    func testPathUnderExcludesContainerAndInlineViewExcludesHostNote() throws {
        let texts: [String: String] = [
            "projects/spiti/changelog.md": "# Changelog",
            "projects/spiti/changelog/2026-12-28-one.md": "# One",
            "projects/spiti/changelog/2026-12/20-old.md": "# Old",
        ]
        let index = WorkspaceIndex.build(
            paths: Array(texts.keys),
            textForPath: { texts[$0] ?? "" },
            modifiedAtForPath: { _ in Date() }
        )
        let context = ViewEvaluator.Context(
            index: index.withResolvedProperties(index.fixtureObservations()),
            textForPath: { texts[$0] ?? "" },
            currentMemberID: nil
        )

        let underView = WorkspaceView(
            title: "Under",
            filter: FilterGroup(children: [
                .rule(FilterRule(field: .path, op: .startsWith, value: .string("/projects/spiti/changelog")))
            ]),
            viewAs: .notes
        )
        let underResult = ViewEvaluator.evaluate(view: underView, context: context)
        XCTAssertEqual(
            underResult.matchingNotePaths,
            Set([
                "projects/spiti/changelog/2026-12-28-one.md",
                "projects/spiti/changelog/2026-12/20-old.md",
            ])
        )

        let inView = WorkspaceView(
            title: "In",
            filter: FilterGroup(children: [
                .rule(FilterRule(field: .path, op: .inList, value: .stringList(["/projects/spiti/changelog"])))
            ]),
            viewAs: .notes
        )
        let standaloneIn = ViewEvaluator.evaluate(view: inView, context: context)
        XCTAssertTrue(standaloneIn.matchingNotePaths.contains("projects/spiti/changelog.md"))

        let inlineContext = ViewEvaluator.Context(
            index: index.withResolvedProperties(index.fixtureObservations()),
            textForPath: { texts[$0] ?? "" },
            currentMemberID: nil,
            excludingHostPath: "projects/spiti/changelog.md"
        )
        let inlineIn = ViewEvaluator.evaluate(view: inView, context: inlineContext)
        XCTAssertFalse(inlineIn.matchingNotePaths.contains("projects/spiti/changelog.md"))
        XCTAssertEqual(
            inlineIn.matchingNotePaths,
            Set([
                "projects/spiti/changelog/2026-12-28-one.md",
                "projects/spiti/changelog/2026-12/20-old.md",
            ])
        )
    }

    func testBoundedPathQueryRoundTripAndIndexedResults() throws {
        let paths = ["work.md", "work/child.md", "work/nested/deep.md", "workshop/child.md"]
        let index = WorkspaceIndex.build(
            paths: paths,
            textForPath: { _ in "# Test note" },
            modifiedAtForPath: { _ in Date() }
        )
        let context = ViewEvaluator.Context(index: index.withResolvedProperties(index.fixtureObservations()), textForPath: { _ in "# Test note" }, currentMemberID: nil)
        for (op, depth, expected) in [
            ("in", 1, ["work/child.md"]),
            ("in", 2, ["work/child.md", "work/nested/deep.md"]),
            ("not in", 1, ["work.md", "work/nested/deep.md", "workshop/child.md"]),
        ] {
            let rule = Data("""
            ["path","\(op)",{"paths":["/WORK"],"maxDepth":\(depth)}]
            """.utf8)
            let node = try JSONDecoder().decode(FilterNode.self, from: rule)
            let roundTrip = try JSONDecoder().decode(FilterNode.self, from: JSONEncoder().encode(node))
            XCTAssertTrue(roundTrip.semanticallyEquals(node))
            let view = WorkspaceView(title: "Work", filter: FilterGroup(children: [roundTrip]), viewAs: .notes)
            XCTAssertEqual(ViewEvaluator.evaluate(view: view, context: context).matchingNotePaths, Set(expected))
        }
        XCTAssertTrue(ViewEvaluator.matchesPathPrefix("home.md", prefix: "/", maxDepth: 1))
        XCTAssertTrue(ViewEvaluator.matchesPathPrefix("work.md", prefix: "/", maxDepth: 1))
        XCTAssertFalse(ViewEvaluator.matchesPathPrefix("work/child.md", prefix: "/", maxDepth: 1))
        XCTAssertThrowsError(try JSONDecoder().decode(
            FilterNode.self,
            from: Data(#"["path","in",{"paths":["/work"],"maxDepth":0}]"#.utf8)
        ))
    }

    func testComplexNestedAllAnyPredicateWithRelativeDatesTagsAndDynamicMe() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let aliceID = UUID()
        let bobID = UUID()
        let calendar = Calendar(identifier: .gregorian)
        let now = NoteDocument.parseISODate("2026-12-13")!
        let dec1 = NoteDocument.parseISODate("2026-12-01")!
        let dec12 = NoteDocument.parseISODate("2026-12-12")!

        // Matches: under /projects/move-to-platy-gialos, open todo, assigned to Alice (Me), created <= 7d ago, tagged #option1, not #option3
        let texts: [String: String] = [
            "projects/move-to-platy-gialos/movers.md": """
            ---
            due: 2026-12-15
            Assigned to: "[@Alice](household-member:\(aliceID.uuidString.lowercased()))"
            ---
            # Movers

            - [ ] Call moving company #option1
            - [x] Already booked #option1
            - [ ] Excluded task #option1 #option3
            """,
            // Matches via second OR branch (due >= TODAY + 7 days) and unassigned
            "projects/move-to-platy-gialos/utilities.md": """
            ---
            due: 2026-12-25
            ---
            # Utilities

            - [ ] Transfer electricity #option2
            """,
            // Does NOT match: assigned to Bob (not Me and not unassigned)
            "projects/move-to-platy-gialos/bob-task.md": """
            ---
            Assigned to: "[@Bob](household-member:\(bobID.uuidString.lowercased()))"
            ---
            # Bob Task

            - [ ] Bob's chore #option1
            """,
            // Does NOT match: outside path
            "other/errands.md": """
            # Errands

            - [ ] Outside project #option1
            """,
        ]
        let createdDates: [String: Date] = [
            "projects/move-to-platy-gialos/movers.md": dec1,
            "projects/move-to-platy-gialos/utilities.md": dec12,
            "projects/move-to-platy-gialos/bob-task.md": dec1,
            "other/errands.md": dec1,
        ]
        let index = WorkspaceIndex.build(
            paths: Array(texts.keys).sorted(),
            textForPath: { texts[$0] ?? "" },
            modifiedAtForPath: { _ in now },
            createdAtForPath: { createdDates[$0] }
        )

        let filter = FilterGroup(
            match: .all,
            children: [
                .rule(FilterRule(field: .type, op: .equals, value: .string("todo"))),
                .rule(FilterRule(field: .status, op: .notEquals, value: .string("done"))),
                .group(FilterGroup(
                    match: .any,
                    children: [
                        .rule(FilterRule(field: .property("Assigned to"), op: .inList, value: .stringList([ViewAssigneeToken.currentUser]))),
                        .rule(FilterRule(field: .property("Assigned to"), op: .isEmpty, value: .none))
                    ]
                )),
                .rule(FilterRule(field: .path, op: .startsWith, value: .string("/projects/move-to-platy-gialos"))),
                .group(FilterGroup(
                    match: .any,
                    children: [
                        .rule(FilterRule(field: .createdAt, op: .lessThanOrEqual, value: .date(.relativeDays(-7)))),
                        .rule(FilterRule(field: .property("due"), op: .greaterThanOrEqual, value: .date(.relativeDays(7))))
                    ]
                )),
                .rule(FilterRule(field: .tags, op: .inList, value: .stringList(["option1", "option2"]))),
                .rule(FilterRule(field: .tags, op: .notInList, value: .stringList(["option3", "option4"])))
            ]
        )

        let view = WorkspaceView(
            title: "Move Tasks",
            filter: filter,
            sort: SortSpec(key: .property("due"), direction: .descending),
            viewAs: .todos,
            todoLayout: .nested,
            showMatchingCount: true,
            showUnreadIndicator: true
        )

        // Evaluate as Alice
        let aliceContext = ViewEvaluator.Context(
            index: index.withResolvedProperties(index.fixtureObservations()),
            textForPath: { texts[$0] ?? "" },
            currentMemberID: aliceID,
            unseenPaths: ["projects/move-to-platy-gialos/movers.md"],
            now: now,
            calendar: calendar
        )
        let aliceResult = ViewEvaluator.evaluate(view: view, context: aliceContext)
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
        let bobContext = ViewEvaluator.Context(
            index: index.withResolvedProperties(index.fixtureObservations()),
            textForPath: { texts[$0] ?? "" },
            currentMemberID: bobID,
            unseenPaths: ["projects/move-to-platy-gialos/movers.md"],
            now: now,
            calendar: calendar
        )
        let bobResult = ViewEvaluator.evaluate(view: view, context: bobContext)
        XCTAssertEqual(bobResult.matchingCount, 2)
        // Bob does not match movers.md (unseen), so unread is false for Bob!
        XCTAssertFalse(bobResult.hasUnread)
        let bobPaths = Set(bobResult.todoGroups.map(\.pagePath))
        XCTAssertEqual(bobPaths, [
            "projects/move-to-platy-gialos/utilities.md",
            "projects/move-to-platy-gialos/bob-task.md"
        ])
    }

    func testFileBackedViewsRoundTripAndMetaObjectExclusion() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try WorkspaceStore(rootDirectory: dir)
        store.seedDefaultViewNotesIfNeeded()
        XCTAssertEqual(Set(store.allViews.map(\.id)), Set(WorkspaceView.defaultHouseholdViews.map(\.id)))

        // Add a regular note and verify view notes do NOT pollute ordinary note queries
        store.edit("projects/spiti/card.md", text: "---\nstatus: backlog\n---\n# Card 1\n")
        let allNotesView = WorkspaceView(id: "__all__", title: "All Notes", viewAs: .notes)
        let evalAll = store.evaluateView(allNotesView)
        XCTAssertEqual(evalAll.entries.map(\.path), ["projects/spiti/card.md"])

        // Explicitly querying type == view includes view notes
        let viewsOnly = WorkspaceView(
            id: "__views__",
            title: "Views",
            filter: FilterGroup(match: .all, children: [
                .rule(FilterRule(field: .type, op: .equals, value: .string("view")))
            ]),
            viewAs: .notes
        )
        let evalViews = store.evaluateView(viewsOnly)
        XCTAssertEqual(evalViews.entries.count, 3)

        // Custom file-backed view round-trips title, icon, layout, and filter
        let custom = WorkspaceView(
            id: "views/move.md",
            title: "Move",
            icon: "📦",
            viewAs: .todos,
            todoLayout: .list
        )
        try store.saveViewNote(custom, at: custom.id)
        let reloaded = try WorkspaceStore(rootDirectory: dir)
        let parsed = try XCTUnwrap(reloaded.view(at: "views/move.md"))
        XCTAssertEqual(parsed.title, "Move")
        XCTAssertEqual(parsed.emojiIcon, "📦")
        XCTAssertEqual(parsed.todoLayout, .list)
    }

    func testOneLevelExtendsAndCreationDefaults() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try WorkspaceStore(rootDirectory: dir)
        store.edit("projects/spiti/a.md", text: "---\nstatus: backlog\n---\n# Spiti A\n")
        store.edit("projects/other/b.md", text: "---\nstatus: backlog\n---\n# Other B\n")

        let colBacklog = KanbanColumn(
            id: "backlog",
            title: "Backlog",
            filter: FilterGroup(children: [
                .rule(FilterRule(field: .property("status"), op: .equals, value: .string("backlog"))),
                .rule(FilterRule(field: .property("assigned_to"), op: .equals, value: .string("dev-agent")))
            ])
        )
        let baseBoard = WorkspaceView(
            id: "views/project-board.md",
            title: "Project Board",
            filter: FilterGroup(match: .all, children: [
                .rule(FilterRule(field: .property("status"), op: .notEquals, value: .string("archived")))
            ]),
            viewAs: .kanban,
            kanbanConfig: KanbanBoardConfig(columns: [colBacklog, .defaultFallback()])
        )
        try store.saveViewNote(baseBoard, at: baseBoard.id)

        // Create a 1-level extended view note (leading slash in extends is normalized)
        let scopedBoard = WorkspaceView(
            id: "projects/spiti/board.md",
            title: "Board",
            extendsPath: "/views/project-board.md",
            filter: FilterGroup(match: .all, children: [
                .rule(FilterRule(field: .path, op: .startsWith, value: .string("projects/spiti")))
            ]),
            viewAs: .kanban
        )
        try store.saveViewNote(scopedBoard, at: scopedBoard.id)

        let resolution = try XCTUnwrap(store.resolveView(at: scopedBoard.id))
        guard case .resolved(let resolvedView, let basePath) = resolution else {
            return XCTFail("Expected resolved view, got \(resolution)")
        }
        XCTAssertEqual(basePath, "views/project-board.md")
        XCTAssertEqual(resolvedView.viewAs, .kanban)

        let eval = store.evaluateView(resolvedView)
        XCTAssertTrue(eval.matchingNotePaths.contains("projects/spiti/a.md"))
        XCTAssertFalse(eval.matchingNotePaths.contains("projects/other/b.md"))

        // + New Card computes folder path + status + assigned_to while ignoring !=
        let defaults = ViewCreationDefaults.compute(from: resolvedView, column: colBacklog)
        XCTAssertEqual(defaults.folderPath, "projects/spiti")
        XCTAssertTrue(defaults.properties.contains { $0.key == "assigned_to" && $0.value == "dev-agent" })
        XCTAssertTrue(defaults.properties.contains { $0.key == "status" && $0.value == "backlog" })

        // 2nd-level extends is rejected cleanly
        let level1 = WorkspaceView(id: "views/l1.md", title: "L1", extendsPath: "views/project-board.md")
        let level2 = WorkspaceView(id: "views/l2.md", title: "L2", extendsPath: "views/l1.md")
        try store.saveViewNote(level1, at: level1.id)
        try store.saveViewNote(level2, at: level2.id)
        XCTAssertEqual(store.resolveView(at: "views/l2.md"), .chainedExtensionNotAllowed(basePath: "views/l1.md"))
    }

    func testPersonalPinningIsPerPersonAndPreservesRootAppearance() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try WorkspaceStore(rootDirectory: dir)
        store.seedDefaultViewNotesIfNeeded()
        store.edit("notes/groceries.md", text: "# Groceries\n")

        var rootNode = LayeredSettingsResolver.rootSharedNode(in: store.sharedPathSettings).node
        rootNode.appearanceFont = .serif
        try store.notes.setPathSettings(path: "/", settingsJson: rootNode.jsonString())
        try store.reload()

        let otherPerson = UUID().uuidString
        rootNode.raw["pinned_by_person"] = .object([otherPerson: .array([.string("notes/packing.md")])])
        rootNode.appearanceFontSize = .extraLarge
        try store.notes.setPathSettings(path: "/", settingsJson: rootNode.jsonString())

        try store.setPinned(true, path: "notes/groceries.md", in: .default)
        XCTAssertTrue(store.isPinned(path: "notes/groceries.md", in: .default))
        XCTAssertFalse(NoteDocument(store.text(for: "notes/groceries.md")).isPinned)

        let rootAfter = LayeredSettingsResolver.rootSharedNode(in: store.sharedPathSettings).node
        XCTAssertEqual(rootAfter.appearanceFont, .serif)
        XCTAssertEqual(rootAfter.appearanceFontSize, .extraLarge)
        XCTAssertEqual(
            rootAfter.raw["pinned_by_person"],
            .object([otherPerson: .array([.string("notes/packing.md")])])
        )
        XCTAssertTrue(store.pinnedPaths(for: .default).contains("notes/groceries.md"))

        try store.setPinned(false, path: "notes/groceries.md", in: .default)
        XCTAssertFalse(store.isPinned(path: "notes/groceries.md", in: .default))
    }

    func testCreatedAtOwnedByLoroAndNotStampedInFrontmatter() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try WorkspaceStore(rootDirectory: dir)
        let createdPath = store.createNote(title: "Fresh Note")
        let markdown = store.text(for: createdPath)
        XCTAssertFalse(markdown.contains("created_at"))
        XCTAssertFalse(markdown.contains("Created by"))
        XCTAssertNotNil(store.createdAt(for: createdPath))
        XCTAssertNotNil(store.index.entry(forPath: createdPath)?.createdAt)

        // Reloading from Loro preserves Loro-owned createdAt without any frontmatter.
        try store.reload()
        XCTAssertNotNil(store.index.entry(forPath: createdPath)?.createdAt)

        let recentView = WorkspaceView(
            title: "Recent Created",
            filter: FilterGroup(children: [
                .rule(FilterRule(field: .createdAt, op: .greaterThanOrEqual, value: .date(.relativeDays(-7))))
            ]),
            viewAs: .notes
        )
        let eval = store.evaluateView(recentView)
        XCTAssertTrue(eval.matchingNotePaths.contains(createdPath.lowercased()))

        // A note with missing createdAt does not match strict created_at range filter.
        let missingIndex = WorkspaceIndex.build(
            paths: ["legacy.md"],
            textForPath: { _ in "# Legacy\nNo created_at" },
            modifiedAtForPath: { _ in Date() },
            createdAtForPath: { _ in nil }
        )
        let missingEval = ViewEvaluator.evaluate(
            view: recentView,
            context: ViewEvaluator.Context(
                index: missingIndex.withResolvedProperties(missingIndex.fixtureObservations()),
                textForPath: { _ in "# Legacy\nNo created_at" },
                currentMemberID: nil
            )
        )
        XCTAssertFalse(missingEval.matchingNotePaths.contains("legacy.md"))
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

        let doneView = WorkspaceView(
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

        let eval = ViewEvaluator.evaluate(
            view: doneView,
            context: ViewEvaluator.Context(
                index: store.index.withResolvedProperties(store.index.fixtureObservations()),
                textForPath: { store.text(for: $0) },
                currentMemberID: nil,
                unseenPaths: ["Projects/DoneList.md"] // mixed case
            )
        )
        XCTAssertEqual(eval.matchingCount, 1)
        XCTAssertTrue(eval.hasUnread)

        let allowedIDs = Set(eval.todoGroups.flatMap(\.allItems).map(\.id))
        let outline = store.index.todoOutline(
            sort: .todoMostRecent,
            allowedItemIDs: allowedIDs,
            includeMatchedCompletedInSections: true
        )
        XCTAssertEqual(outline.sections.count, 1)
        XCTAssertEqual(outline.sections[0].rows.map(\.item.displayText), ["Finished task #home"])

        // Empty nested group inside Any (OR) must NOT match everything
        let emptyNestedOr = WorkspaceView(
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
        let orEval = store.evaluateView(emptyNestedOr)
        XCTAssertEqual(orEval.matchingCount, 0)

        // Pinned view summary dictionary passed to sidebar controller must not crash
        let controller = WorkspaceSidebarOutlineController()
        controller.loadViewIfNeeded()
        let dup = ViewSidebarSummary(view: doneView, matchingCount: 1, hasUnread: true)
        controller.update(
            mode: .fullSidebar,
            tree: [],
            pinnedViewSummariesByPath: [doneView.id.lowercased(): dup],
            pinnedItems: [],
            selection: .note(path: "home.md"),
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
        XCTAssertEqual(ViewRuleFormatter.englishPhrase(for: tagged, roster: roster), "Tagged #1 or #2")

        let notTagged = FilterRule(field: .tags, op: .notInList, value: .stringList(["1", "2"]))
        XCTAssertEqual(ViewRuleFormatter.englishPhrase(for: notTagged, roster: roster), "Not tagged #1 or #2")

        let emptyAssigned = FilterRule(field: .property("assigned_to"), op: .isEmpty, value: .none)
        XCTAssertFalse(ViewRuleFormatter.englishPhrase(for: emptyAssigned, roster: roster).isEmpty)

        let currentUserOnly = FilterRule(field: .property("assigned_to"), op: .inList, value: .stringList([ViewAssigneeToken.currentUser]))
        XCTAssertFalse(ViewRuleFormatter.englishPhrase(for: currentUserOnly, roster: roster).isEmpty)

        let assigned = FilterRule(field: .property("assigned_to"), op: .inList, value: .stringList([marinaID.uuidString, eleniID.uuidString]))
        let combined = FilterGroup(match: .all, children: [.rule(notTagged), .rule(assigned)])
        XCTAssertTrue(ViewRuleFormatter.englishSummary(for: combined, roster: roster).contains("Not tagged #1 or #2"))

        let textRule = FilterRule(field: .text, op: .contains, value: .string("plumber"))
        XCTAssertEqual(ViewRuleFormatter.englishPhrase(for: textRule, roster: roster), "Contains \"plumber\"")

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
        let cardView = WorkspaceView(id: "cards-view", title: "Board", viewAs: .notes, notesLayout: .cards)
        let encoded = try JSONEncoder().encode(cardView)
        let decoded = try JSONDecoder().decode(WorkspaceView.self, from: encoded)
        XCTAssertEqual(decoded.notesLayout, .cards)
    }

    func testTodoViewSwitchedToNotesShowsContainingNotes() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try WorkspaceStore(rootDirectory: dir)
        store.edit("kitchen.md", text: "# Kitchen\n\n- [ ] Fix sink\n")
        store.edit("done-list.md", text: "# Done List\n\n- [x] Already finished\n")
        store.edit("plain-note.md", text: "# Plain Note\n\nNo todos here.\n")

        let openTodosAsNotes = WorkspaceView(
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
        let result = store.evaluateView(openTodosAsNotes)
        XCTAssertEqual(result.entries.map(\.path), ["kitchen.md"])
        XCTAssertEqual(result.matchingCount, 1)
    }

    func testStickyRetentionKeepsToggledTodoInPlaceAndAllowsLiveAdditions() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try WorkspaceStore(rootDirectory: dir)
        store.edit("errands.md", text: "# Errands\n\n- [ ] Buy milk\n- [ ] Buy eggs\n")

        let openTodosView = WorkspaceView.defaultHouseholdViews.first { $0.viewAs == .todos }!
        let key = ViewStickyRetention.ResetKey(
            viewID: openTodosView.id,
            filter: openTodosView.filter,
            viewAs: openTodosView.viewAs,
            searchQuery: ""
        )

        var retention = ViewStickyRetention()
        let initialEval = store.evaluateView(openTodosView)
        retention.sync(with: initialEval, key: key, index: store.index)

        let initialItems = initialEval.todoGroups.flatMap(\.allItems)
        XCTAssertEqual(initialItems.count, 2)
        let milkItem = try XCTUnwrap(initialItems.first { $0.displayText == "Buy milk" })
        let eggsItem = try XCTUnwrap(initialItems.first { $0.displayText == "Buy eggs" })

        // Toggle "Buy milk" to done -> no longer matches `status != done`,
        // but must stay visible in place and be flagged as non-matching.
        let toggled = store.editTodoBranch(milkItem, action: .toggle, expectedSource: store.text(for: "errands.md"))
        XCTAssertNotNil(toggled)

        let afterToggleEval = store.evaluateView(openTodosView)
        XCTAssertEqual(afterToggleEval.matchingCount, 1)

        let resolvedAfterToggle = retention.resolved(
            against: afterToggleEval,
            key: key,
            view: openTodosView,
            index: store.index
        )
        XCTAssertEqual(resolvedAfterToggle.allowedTodoItemIDs, [milkItem.id, eggsItem.id])
        XCTAssertEqual(resolvedAfterToggle.nonMatchingTodoItemIDs, [milkItem.id])

        // Verify TodoOutline keeps the checked item inline in section.rows with openCount == 1
        let outline = store.index.todoOutline(
            sort: .todoMostRecent,
            allowedItemIDs: resolvedAfterToggle.allowedTodoItemIDs,
            nonMatchingItemIDs: resolvedAfterToggle.nonMatchingTodoItemIDs
        )
        XCTAssertEqual(outline.sections.count, 1)
        XCTAssertEqual(outline.sections[0].openCount, 1)
        XCTAssertEqual(outline.sections[0].rows.map(\.item.displayText), ["Buy milk", "Buy eggs"])
        XCTAssertTrue(outline.sections[0].rows[0].item.isChecked)

        // Toggle the remaining item ("Buy eggs") to done -> section STILL stays visible with openCount == 0
        let refreshedEggs = try XCTUnwrap(store.index.todos.sourceGroups.flatMap(\.allItems).first { $0.id == eggsItem.id })
        _ = store.editTodoBranch(refreshedEggs, action: .toggle, expectedSource: store.text(for: "errands.md"))
        let afterAllDoneEval = store.evaluateView(openTodosView)
        XCTAssertEqual(afterAllDoneEval.matchingCount, 0)

        let resolvedAllDone = retention.resolved(
            against: afterAllDoneEval,
            key: key,
            view: openTodosView,
            index: store.index
        )
        XCTAssertEqual(resolvedAllDone.nonMatchingTodoItemIDs, [milkItem.id, eggsItem.id])
        let allDoneOutline = store.index.todoOutline(
            sort: .todoMostRecent,
            allowedItemIDs: resolvedAllDone.allowedTodoItemIDs,
            nonMatchingItemIDs: resolvedAllDone.nonMatchingTodoItemIDs
        )
        XCTAssertEqual(allDoneOutline.sections.count, 1)
        XCTAssertEqual(allDoneOutline.sections[0].openCount, 0)
        XCTAssertEqual(allDoneOutline.sections[0].rows.count, 2)

        // Live addition: collaborator adds a new open item -> immediately pops into view (full opacity)
        store.edit("kitchen.md", text: "# Kitchen\n\n- [ ] Fix sink\n")
        let afterRemoteAddEval = store.evaluateView(openTodosView)
        let sinkItem = try XCTUnwrap(afterRemoteAddEval.todoGroups.flatMap(\.allItems).first { $0.displayText == "Fix sink" })
        let resolvedAfterAdd = retention.resolved(
            against: afterRemoteAddEval,
            key: key,
            view: openTodosView,
            index: store.index
        )
        XCTAssertTrue(resolvedAfterAdd.allowedTodoItemIDs.contains(sinkItem.id))
        XCTAssertFalse(resolvedAfterAdd.nonMatchingTodoItemIDs.contains(sinkItem.id))
        XCTAssertTrue(resolvedAfterAdd.nonMatchingTodoItemIDs.contains(milkItem.id))
        retention.sync(with: afterRemoteAddEval, key: key, index: store.index)

        // Reopening "Buy milk" returns it to matching (not in nonMatchingTodoItemIDs)
        let refreshedMilk = try XCTUnwrap(store.index.todos.sourceGroups.flatMap(\.allItems).first { $0.id == milkItem.id })
        _ = store.editTodoBranch(refreshedMilk, action: .toggle, expectedSource: store.text(for: "errands.md"))
        let afterReopenEval = store.evaluateView(openTodosView)
        let resolvedAfterReopen = retention.resolved(
            against: afterReopenEval,
            key: key,
            view: openTodosView,
            index: store.index
        )
        XCTAssertFalse(resolvedAfterReopen.nonMatchingTodoItemIDs.contains(milkItem.id))
        XCTAssertEqual(resolvedAfterReopen.nonMatchingTodoItemIDs, [eggsItem.id])

        // Navigating away clears retention so no-longer-matching items are dropped
        retention.clear()
        let resolvedAfterNavigate = retention.resolved(
            against: afterReopenEval,
            key: key,
            view: openTodosView,
            index: store.index
        )
        XCTAssertTrue(resolvedAfterNavigate.nonMatchingTodoItemIDs.isEmpty)
        XCTAssertFalse(resolvedAfterNavigate.allowedTodoItemIDs.contains(eggsItem.id))
        XCTAssertTrue(resolvedAfterNavigate.allowedTodoItemIDs.contains(milkItem.id))
        XCTAssertTrue(resolvedAfterNavigate.allowedTodoItemIDs.contains(sinkItem.id))
    }

    func testStickyRetentionForNotesDropsOnFilterChangeOrDeletion() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try WorkspaceStore(rootDirectory: dir)
        store.edit("urgent-a.md", text: "# Urgent A\n\nNeeds action #urgent\n")
        store.edit("urgent-b.md", text: "# Urgent B\n\nAlso #urgent\n")

        let urgentNotesView = WorkspaceView(
            id: "urgent-notes",
            title: "Urgent",
            filter: FilterGroup(children: [
                .rule(FilterRule(field: .tags, op: .inList, value: .stringList(["urgent"])))
            ]),
            viewAs: .notes
        )
        let key = ViewStickyRetention.ResetKey(
            viewID: urgentNotesView.id,
            filter: urgentNotesView.filter,
            viewAs: .notes,
            searchQuery: ""
        )

        var retention = ViewStickyRetention()
        retention.sync(with: store.evaluateView(urgentNotesView), key: key, index: store.index)

        // Remove #urgent from urgent-a.md -> stays visible as non-matching
        store.edit("urgent-a.md", text: "# Urgent A\n\nResolved now\n")
        let evalAfterUntag = store.evaluateView(urgentNotesView)
        let resolvedAfterUntag = retention.resolved(
            against: evalAfterUntag,
            key: key,
            view: urgentNotesView,
            index: store.index
        )
        XCTAssertEqual(Set(resolvedAfterUntag.entries.map(\.path)), ["urgent-a.md", "urgent-b.md"])
        XCTAssertEqual(resolvedAfterUntag.nonMatchingEntryPaths, ["urgent-a.md"])

        // Changing the search query resets retention immediately
        let narrowedKey = ViewStickyRetention.ResetKey(
            viewID: urgentNotesView.id,
            filter: urgentNotesView.filter,
            viewAs: .notes,
            searchQuery: "Urgent B"
        )
        let narrowedEval = store.evaluateView(urgentNotesView, extraSearchText: "Urgent B")
        let resolvedNarrowed = retention.resolved(
            against: narrowedEval,
            key: narrowedKey,
            view: urgentNotesView,
            index: store.index
        )
        XCTAssertEqual(resolvedNarrowed.entries.map(\.path), ["urgent-b.md"])
        XCTAssertTrue(resolvedNarrowed.nonMatchingEntryPaths.isEmpty)

        store.edit("urgent-a.md", text: "---\ntype: template\n---\n# Urgent A\n\nNeeds action #urgent\n")
        let resolvedAfterRetype = retention.resolved(
            against: store.evaluateView(urgentNotesView), key: key, view: urgentNotesView, index: store.index
        )
        XCTAssertEqual(resolvedAfterRetype.entries.map(\.path), ["urgent-b.md"])
        XCTAssertTrue(resolvedAfterRetype.nonMatchingEntryPaths.isEmpty)

        // Deleting a retained note drops it even within the same session
        try store.softDelete("urgent-a.md")
        let evalAfterDelete = store.evaluateView(urgentNotesView)
        let resolvedAfterDelete = retention.resolved(
            against: evalAfterDelete,
            key: key,
            view: urgentNotesView,
            index: store.index
        )
        XCTAssertEqual(resolvedAfterDelete.entries.map(\.path), ["urgent-b.md"])
        XCTAssertTrue(resolvedAfterDelete.nonMatchingEntryPaths.isEmpty)
    }

    func testStickyRetentionSurvivesByteOffsetShiftsAndBlocksHijacking() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try WorkspaceStore(rootDirectory: dir)
        store.edit("errands.md", text: "# Errands\n\n- [ ] Buy milk\n- [ ] Buy eggs\n")

        let openTodosView = WorkspaceView.defaultHouseholdViews.first { $0.viewAs == .todos }!
        let key = ViewStickyRetention.ResetKey(
            viewID: openTodosView.id,
            filter: openTodosView.filter,
            viewAs: .todos
        )

        var retention = ViewStickyRetention()
        let initialEval = store.evaluateView(openTodosView)
        retention.sync(with: initialEval, key: key, index: store.index)

        // Check off "Buy eggs" -> retained non-matching
        let eggs = try XCTUnwrap(initialEval.todoGroups.flatMap(\.allItems).first { $0.displayText == "Buy eggs" })
        _ = store.editTodoBranch(eggs, action: .toggle, expectedSource: store.text(for: "errands.md"))
        retention.sync(with: store.evaluateView(openTodosView), key: key, index: store.index)

        // Rename "Buy milk" above it to a longer string -> shifts "Buy eggs" byte offset!
        let milk = try XCTUnwrap(store.index.todos.sourceGroups.flatMap(\.allItems).first { $0.displayText == "Buy milk" })
        _ = store.editTodoBranch(milk, action: .rename("Buy organic oat milk"), expectedSource: store.text(for: "errands.md"))
        let afterRenameEval = store.evaluateView(openTodosView)
        let resolvedAfterRename = retention.resolved(against: afterRenameEval, key: key, view: openTodosView, index: store.index)
        let shiftedEggs = try XCTUnwrap(store.index.todos.sourceGroups.flatMap(\.allItems).first { $0.displayText == "Buy eggs" })
        XCTAssertNotEqual(shiftedEggs.id, eggs.id)
        XCTAssertTrue(resolvedAfterRename.nonMatchingTodoItemIDs.contains(shiftedEggs.id))
        XCTAssertTrue(resolvedAfterRename.allowedTodoItemIDs.contains(shiftedEggs.id))

        // Deleting the only open todo must NOT resurface an already-completed todo that shifts onto its offset
        store.edit("cleanup.md", text: "# Cleanup\n\n- [ ] Take out trash\n- [x] Already finished last week\n")
        var deleteRetention = ViewStickyRetention()
        let cleanupEval = store.evaluateView(openTodosView)
        deleteRetention.sync(with: cleanupEval, key: key, index: store.index)
        let trash = try XCTUnwrap(store.index.todos.sourceGroups.flatMap(\.allItems).first { $0.displayText == "Take out trash" })
        _ = store.editTodoBranch(trash, action: .remove, expectedSource: store.text(for: "cleanup.md"))
        let afterDeleteEval = store.evaluateView(openTodosView)
        let resolvedAfterDelete = deleteRetention.resolved(against: afterDeleteEval, key: key, view: openTodosView, index: store.index)
        let oldFinished = try XCTUnwrap(store.index.todos.sourceGroups.flatMap(\.allItems).first { $0.displayText == "Already finished last week" })
        XCTAssertFalse(resolvedAfterDelete.allowedTodoItemIDs.contains(oldFinished.id))
        XCTAssertFalse(resolvedAfterDelete.nonMatchingTodoItemIDs.contains(oldFinished.id))
    }

    func testStickyRetentionPrunesDeletedNotesTracksCalendarKindChangesAndSearchTodoGroups() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try WorkspaceStore(rootDirectory: dir)

        // 1. Deleted note recreated without matching tag must NOT reappear dimmed
        store.edit("urgent-a.md", text: "# Urgent A\n\nNeeds action #urgent\n")
        store.edit("urgent-b.md", text: "# Urgent B\n\nAlso #urgent\n")
        let urgentNotesView = WorkspaceView(
            id: "urgent-notes",
            title: "Urgent",
            filter: FilterGroup(children: [.rule(FilterRule(field: .tags, op: .inList, value: .stringList(["urgent"])))]),
            viewAs: .notes
        )
        let notesKey = ViewStickyRetention.ResetKey(viewID: urgentNotesView.id, filter: urgentNotesView.filter, viewAs: .notes)
        var notesRetention = ViewStickyRetention()
        notesRetention.sync(with: store.evaluateView(urgentNotesView), key: notesKey, index: store.index)

        try store.softDelete("urgent-a.md")
        notesRetention.sync(with: store.evaluateView(urgentNotesView), key: notesKey, index: store.index)
        store.edit("urgent-a.md", text: "# Brand New Note\n\nNo tag here\n")
        let resolvedRecreated = notesRetention.resolved(
            against: store.evaluateView(urgentNotesView),
            key: notesKey,
            view: urgentNotesView,
            index: store.index
        )
        XCTAssertEqual(resolvedRecreated.entries.map(\.path), ["urgent-b.md"])
        XCTAssertTrue(resolvedRecreated.nonMatchingEntryPaths.isEmpty)

        // 2. Calendar item changing from `due:` to `date:` stays retained and dimmed
        let todayISO = NoteDocument.formatISODate(Date())
        store.edit("dentist.md", text: "---\ndue: \(todayISO)\n---\n# Dentist\n")
        let dueView = WorkspaceView(
            id: "due-soon",
            title: "Due Soon",
            filter: FilterGroup(children: [
                .rule(FilterRule(field: .property("due"), op: .equals, value: .date(.preset(.next7Days))))
            ]),
            viewAs: .calendar
        )
        let calKey = ViewStickyRetention.ResetKey(viewID: dueView.id, filter: dueView.filter, viewAs: .calendar)
        var calRetention = ViewStickyRetention()
        calRetention.sync(with: store.evaluateView(dueView), key: calKey, index: store.index)

        store.edit("dentist.md", text: "---\ndate: \(todayISO)\n---\n# Dentist\n")
        let resolvedCal = calRetention.resolved(
            against: store.evaluateView(dueView),
            key: calKey,
            view: dueView,
            index: store.index
        )
        XCTAssertEqual(resolvedCal.calendarItems.map(\.pagePath), ["dentist.md"])
        XCTAssertEqual(resolvedCal.nonMatchingCalendarItemIDs, Set(resolvedCal.calendarItems.map(\.id)))

        // 3. Search todo group excludes non-matching sibling from live count/preview, and open non-matching todo isn't counted as completed
        store.edit("project.md", text: "# Project\n\n- [ ] Parent task\n  - [ ] Child task #urgent\n- [ ] Second #urgent\n")
        let urgentTodosView = WorkspaceView(
            id: "urgent-todos",
            title: "Urgent Todos",
            filter: FilterGroup(children: [
                .rule(FilterRule(field: .type, op: .equals, value: .string("todo"))),
                .rule(FilterRule(field: .tags, op: .inList, value: .stringList(["urgent"])))
            ]),
            viewAs: .todos
        )
        let todoKey = ViewStickyRetention.ResetKey(viewID: urgentTodosView.id, filter: urgentTodosView.filter, viewAs: .todos)
        var todoRetention = ViewStickyRetention()
        todoRetention.sync(with: store.evaluateView(urgentTodosView), key: todoKey, index: store.index)

        // Remove #urgent from Child task (remains unchecked) -> group still has Second #urgent live
        store.edit("project.md", text: "# Project\n\n- [ ] Parent task\n  - [ ] Child task\n- [ ] Second #urgent\n")
        let resolvedPartial = todoRetention.resolved(
            against: store.evaluateView(urgentTodosView),
            key: todoKey,
            view: urgentTodosView,
            index: store.index
        )
        XCTAssertEqual(resolvedPartial.todoGroups.first?.items.map(\.displayText), ["Second #urgent"])
        XCTAssertTrue(resolvedPartial.nonMatchingTodoGroupPaths.isEmpty)

        let partialOutline = store.index.todoOutline(
            sort: .todoMostRecent,
            allowedItemIDs: resolvedPartial.allowedTodoItemIDs,
            nonMatchingItemIDs: resolvedPartial.nonMatchingTodoItemIDs
        )
        XCTAssertEqual(partialOutline.completedCount, 0)

        // Remove #urgent from Second too -> whole group becomes non-matching (for .list layout dimming!)
        todoRetention.sync(with: store.evaluateView(urgentTodosView), key: todoKey, index: store.index)
        store.edit("project.md", text: "# Project\n\n- [ ] Parent task\n  - [ ] Child task\n- [ ] Second\n")
        let resolvedAllStale = todoRetention.resolved(
            against: store.evaluateView(urgentTodosView),
            key: todoKey,
            view: urgentTodosView,
            index: store.index
        )
        XCTAssertTrue(resolvedAllStale.nonMatchingTodoGroupPaths.contains("project.md"))
    }

    func testMultiPathTreeFilteringAndEvaluation() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try WorkspaceStore(rootDirectory: dir)
        store.edit("projects/kitchen.md", text: "# Kitchen\n")
        store.edit("projects/kitchen/tiles.md", text: "# Tiles\n")
        store.edit("projects/garden.md", text: "# Garden\n")
        store.edit("projects/garden/roses.md", text: "# Roses\n")
        store.edit("errands/groceries.md", text: "# Groceries\n")

        let tree = store.sidebarTree

        // Tree search preserves ancestors and auto-expands them
        let filtered = WorkspaceSidebarTree.filtered(tree, matching: "tiles")
        XCTAssertEqual(filtered.nodes.count, 1)
        XCTAssertFalse(filtered.expandedIDs.isEmpty)

        // Ancestor lookup reveals deeply nested selected paths
        let ancestors = WorkspaceSidebarTree.ancestorIDs(
            forFilterPaths: ["/projects/kitchen/tiles"],
            in: tree
        )
        XCTAssertFalse(ancestors.isEmpty)

        // Multi-path include (.inList) matches any selected path or descendant
        let includeMultiView = WorkspaceView(
            title: "Kitchen or Errands",
            filter: FilterGroup(children: [
                .rule(FilterRule(field: .path, op: .inList, value: .stringList(["/projects/kitchen", "/errands"])))
            ]),
            viewAs: .notes
        )
        let included = store.evaluateView(includeMultiView).matchingNotePaths
        XCTAssertTrue(included.contains("projects/kitchen.md"))
        XCTAssertTrue(included.contains("projects/kitchen/tiles.md"))
        XCTAssertTrue(included.contains("errands/groceries.md"))
        XCTAssertFalse(included.contains("projects/garden/roses.md"))

        // Multi-path exclude (.notInList) excludes all selected paths and their descendants
        let excludeMultiView = WorkspaceView(
            title: "Not Kitchen or Errands",
            filter: FilterGroup(children: [
                .rule(FilterRule(field: .path, op: .notInList, value: .stringList(["/projects/kitchen", "/errands"])))
            ]),
            viewAs: .notes
        )
        let excluded = store.evaluateView(excludeMultiView).matchingNotePaths
        XCTAssertFalse(excluded.contains("projects/kitchen/tiles.md"))
        XCTAssertFalse(excluded.contains("errands/groceries.md"))
        XCTAssertTrue(excluded.contains("projects/garden/roses.md"))
    }

    func testNotesViewNegatedTagFilterDoesNotLeakNoteViaUntaggedTodo() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try WorkspaceStore(rootDirectory: dir)
        store.edit("mixed.md", text: """
        # Mixed
        - [ ] Buy milk #groceries
        - [ ] Call plumber
        """)
        store.edit("clean.md", text: """
        # Clean
        - [ ] Water plants
        """)

        let view = WorkspaceView(
            title: "Exclude Groceries",
            filter: FilterGroup(children: [
                .rule(FilterRule(field: .tags, op: .notInList, value: .stringList(["groceries"])))
            ]),
            viewAs: .notes
        )
        let result = store.evaluateView(view)
        XCTAssertFalse(result.matchingNotePaths.contains("mixed.md"))
        XCTAssertTrue(result.matchingNotePaths.contains("clean.md"))
    }

    func testCompletedTodosViewCountsCompletedItemsInCompletedCountNotOpenCount() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try WorkspaceStore(rootDirectory: dir)
        store.edit("chores.md", text: """
        # Chores
        - [x] Done task one
        - [x] Done task two
        - [ ] Open task
        """)

        let completedIDs = Set(store.index.todos.sourceGroups.flatMap(\.allItems).filter(\.isChecked).map(\.id))
        let outline = store.index.todoOutline(
            sort: .todoMostRecent,
            scope: .home,
            allowedItemIDs: completedIDs,
            includeMatchedCompletedInSections: true
        )
        XCTAssertEqual(outline.openCount, 0)
        XCTAssertEqual(outline.completedCount, 2)
    }

    func testNestedFilterGroupVisibilityAndMutation() {
        let tagA = FilterRule(id: "tag-a", field: .tags, op: .inList, value: .stringList(["alpha"]))
        let tagB = FilterRule(id: "tag-b", field: .tags, op: .inList, value: .stringList(["beta"]))
        let nestedAny = FilterGroup(id: "nested-any", match: .any, children: [.rule(tagA), .rule(tagB)])
        let textRule = FilterRule(id: "text-1", field: .text, op: .contains, value: .string("kitchen"))

        var composed = FilterGroup(
            id: "__wrapped_search__",
            match: .all,
            children: [.group(nestedAny), .rule(textRule)]
        )

        XCTAssertEqual(composed.visibleEditorNodes.count, 2)
        XCTAssertEqual(composed.childGroup(id: "nested-any"), nestedAny)

        var narrowed = nestedAny
        narrowed.removeNode(id: "tag-a")
        composed.updateChildGroup(id: "nested-any", to: narrowed)
        XCTAssertEqual(composed.childGroup(id: "nested-any")?.children.count, 1)

        // Emptying a nested group prunes it from the parent.
        composed.updateChildGroup(id: "nested-any", to: FilterGroup(id: "nested-any", match: .any, children: []))
        XCTAssertNil(composed.childGroup(id: "nested-any"))
        XCTAssertEqual(composed.visibleEditorNodes.count, 1)
    }

    func testFilterCriterionEditorStatePreservesAbsoluteDate() {
        let rule = FilterRule(
            id: "abs-due",
            field: .property("due"),
            op: .greaterThanOrEqual,
            value: .date(.absolute("2026-12-25"))
        )
        let state = FilterCriterionEditorState(existingRuleID: rule.id, field: .property("due"), initialRule: rule, defaultPropertyMode: .date)

        XCTAssertTrue(state.useAbsoluteDate)
        XCTAssertEqual(state.dateTargetKind, .specificDate)
        XCTAssertFalse(state.showsExcludeSwitch)
        XCTAssertEqual(state.dateComparisonOp, .greaterThanOrEqual)
        XCTAssertEqual(state.builtRule, rule)
    }

    func testFilterCriterionEditorStatePreservesIsEmptyAndExistsRules() {
        let cases: [FilterRule] = [
            FilterRule(id: "r1", field: .tags, op: .isEmpty, value: .none),
            FilterRule(id: "r2", field: .tags, op: .exists, value: .none),
            FilterRule(id: "r3", field: .property("assigned_to"), op: .isEmpty, value: .none),
            FilterRule(id: "r4", field: .property("due"), op: .exists, value: .none),
            FilterRule(id: "r5", field: .property("due"), op: .isEmpty, value: .none),
            FilterRule(id: "r6", field: .property("priority"), op: .exists, value: .none),
            FilterRule(id: "r7", field: .property("priority"), op: .isEmpty, value: .none)
        ]

        for rule in cases {
            var state = FilterCriterionEditorState(existingRuleID: rule.id, field: rule.field, initialRule: rule)
            XCTAssertEqual(state.presenceOp, rule.op)
            XCTAssertFalse(state.showsExcludeSwitch)
            XCTAssertEqual(state.builtRule, rule)

            // Switching between .isEmpty and .exists updates cleanly without deleting the rule.
            let flipped: FilterOperator = (rule.op == .isEmpty) ? .exists : .isEmpty
            state.presenceOp = flipped
            XCTAssertEqual(state.builtRule, FilterRule(id: rule.id, field: rule.field, op: flipped, value: .none))
        }
    }

    func testRecentSearchEntryFormatsDynamicallyAfterMemberRename() {
        let aliceID = UUID()
        let initialRoster = HouseholdRoster(
            currentMemberID: aliceID,
            members: [HouseholdMember(id: aliceID, name: "Alice", detail: nil, active: true, avatarData: nil)]
        )
        let renamedRoster = HouseholdRoster(
            currentMemberID: aliceID,
            members: [HouseholdMember(id: aliceID, name: "Alicia", detail: nil, active: true, avatarData: nil)]
        )
        let filter = FilterGroup(children: [
            .rule(FilterRule(field: .mentions, op: .inList, value: .stringList([aliceID.uuidString])))
        ])

        let beforeRename = RecentSearchEntry(summary: "Mentions Alice", query: "", filter: filter)
        let afterRename = RecentSearchEntry(summary: "Mentions Alicia", query: "", filter: filter)

        XCTAssertEqual(beforeRename.displaySummary(roster: initialRoster), "Mentions Alice")
        XCTAssertEqual(beforeRename.displaySummary(roster: renamedRoster), "Mentions Alicia")
        XCTAssertEqual(beforeRename.semanticKey, afterRename.semanticKey)
    }

    func testFilterTagsUsesQuickOpenFuzzyMatcher() {
        let tags = [
            WorkspaceTagSummary(tag: "errands", count: 5),
            WorkspaceTagSummary(tag: "project-kitchen", count: 3),
            WorkspaceTagSummary(tag: "plumbing-repair-overhaul-job-kit", count: 8),
            WorkspaceTagSummary(tag: "kitchen", count: 2),
        ]

        let abbrMatches = FilterCriterionEditorView.filterTags(tags, matching: "#projkit")
        XCTAssertEqual(abbrMatches.first?.tag, "project-kitchen")
        XCTAssertFalse(abbrMatches.contains(where: { $0.tag == "errands" }))

        let exactPrefix = FilterCriterionEditorView.filterTags(tags, matching: "kit")
        XCTAssertEqual(exactPrefix.first?.tag, "kitchen")
    }

    func testStoredTodoSortDecodesLegacyAndCanonicalSpecs() {
        XCTAssertEqual(SortSpec.fromStoredTodoSort("dueDate"), .defaultRecent)
        XCTAssertEqual(SortSpec.fromStoredTodoSort("pageName"), .todoPageName)
        XCTAssertEqual(SortSpec.fromStoredTodoSort("mostTodos"), .todoMostTodos)
        XCTAssertEqual(SortSpec.fromStoredTodoSort("oldestFirst"), .todoOldestFirst)
        XCTAssertEqual(SortSpec.fromStoredTodoSort("mostRecent"), .todoMostRecent)
        XCTAssertEqual(SortSpec.fromStoredTodoSort("-property:priority"), SortSpec(key: .property("priority"), direction: .descending))
    }

    func testMentionsFilterAndStrictDecouplingFromAssigned() {
        let pabloID = UUID(uuidString: "11111111-1111-1111-1111-111111111111")!
        let eleniID = UUID(uuidString: "22222222-2222-2222-2222-222222222222")!
        let roster = HouseholdRoster(
            currentMemberID: pabloID,
            members: [
                HouseholdMember(id: pabloID, name: "Pablo", detail: nil, active: true),
                HouseholdMember(id: eleniID, name: "Eleni", detail: nil, active: true),
            ]
        )
        let now = Date()
        let texts: [String: String] = [
            "assigned-only.md": """
            ---
            Assigned to: "[@Pablo](household-member:\(pabloID.uuidString.lowercased()))"
            ---
            # Assigned Only
            - [ ] Pay electricity bill
            """,
            "plain-mention.md": """
            # Plain Mention
            hello, @Pablo can you check this?
            - [ ] Call plumber
            - [ ] Ask @Eleni about keys
            """,
            "structured-mention.md": """
            # Structured Mention
            Ping [@Pablo](household-member:\(pabloID.uuidString.lowercased())) tomorrow.
            """,
            "email-and-code.md": """
            # False Positives
            Email pablo@example.com or `@Pablo` or https://example.com/@Pablo
            ```
            @Pablo inside fence
            ```
            """,
        ]

        let index = WorkspaceIndex.build(
            paths: Array(texts.keys).sorted(),
            textForPath: { texts[$0] ?? "" },
            modifiedAtForPath: { _ in now },
            roster: roster
        )
        let context = ViewEvaluator.Context(
            index: index.withResolvedProperties(index.fixtureObservations()),
            textForPath: { texts[$0] ?? "" },
            currentMemberID: pabloID,
            roster: roster,
            now: now
        )

        // 1. Mentions: Me matches plain + structured mentions, excludes assigned-only and email/code.
        let mentionsMeView = WorkspaceView(
            id: "mentions-me",
            title: "Mentions Me",
            filter: FilterGroup(children: [
                .rule(FilterRule(field: .mentions, op: .inList, value: .stringList([ViewAssigneeToken.currentUser])))
            ]),
            viewAs: .notes
        )
        let mentionsMeResult = ViewEvaluator.evaluate(view: mentionsMeView, context: context)
        XCTAssertEqual(mentionsMeResult.matchingNotePaths, Set(["plain-mention.md", "structured-mention.md"]))

        // 2. Property Assigned to: Me matches assigned-only, NEVER mention-only notes.
        let assignedMeView = WorkspaceView(
            id: "assigned-me",
            title: "Assigned Me",
            filter: FilterGroup(children: [
                .rule(FilterRule(field: .property("Assigned to"), op: .inList, value: .stringList([ViewAssigneeToken.currentUser])))
            ]),
            viewAs: .notes
        )
        let assignedMeResult = ViewEvaluator.evaluate(view: assignedMeView, context: context)
        XCTAssertEqual(assignedMeResult.matchingNotePaths, Set(["assigned-only.md"]))

        // 3. Mentions: isEmpty matches assigned-only and email-and-code.
        let noMentionsView = WorkspaceView(
            id: "no-mentions",
            title: "No Mentions",
            filter: FilterGroup(children: [
                .rule(FilterRule(field: .mentions, op: .isEmpty, value: .none))
            ]),
            viewAs: .notes
        )
        let noMentionsResult = ViewEvaluator.evaluate(view: noMentionsView, context: context)
        XCTAssertEqual(noMentionsResult.matchingNotePaths, Set(["assigned-only.md", "email-and-code.md"]))

        // 4. Nested Any(Assigned: Me OR Mentions: Me) combines both cleanly.
        let eitherView = WorkspaceView(
            id: "either",
            title: "Assigned or Mentioned",
            filter: FilterGroup(match: .any, children: [
                .rule(FilterRule(field: .property("Assigned to"), op: .inList, value: .stringList([ViewAssigneeToken.currentUser]))),
                .rule(FilterRule(field: .mentions, op: .inList, value: .stringList([ViewAssigneeToken.currentUser]))),
            ]),
            viewAs: .notes
        )
        let eitherResult = ViewEvaluator.evaluate(view: eitherView, context: context)
        XCTAssertEqual(eitherResult.matchingNotePaths, Set(["assigned-only.md", "plain-mention.md", "structured-mention.md"]))

        // 5. Todos inheritance: page-level @Pablo inherited by both items; item-level @Eleni only on second item.
        let eleniTodosView = WorkspaceView(
            id: "eleni-todos",
            title: "Eleni Mentioned Todos",
            filter: FilterGroup(children: [
                .rule(FilterRule(field: .mentions, op: .inList, value: .stringList([eleniID.uuidString])))
            ]),
            viewAs: .todos
        )
        let eleniTodos = ViewEvaluator.evaluate(view: eleniTodosView, context: context)
        XCTAssertEqual(eleniTodos.matchingCount, 1)
        XCTAssertEqual(eleniTodos.todoGroups.first?.items.map { $0.displayText }, ["Ask @Eleni about keys"])

        let pabloTodosView = WorkspaceView(
            id: "pablo-todos",
            title: "Pablo Mentioned Todos",
            filter: FilterGroup(children: [
                .rule(FilterRule(field: .mentions, op: .inList, value: .stringList([pabloID.uuidString])))
            ]),
            viewAs: .todos
        )
        let pabloTodos = ViewEvaluator.evaluate(view: pabloTodosView, context: context)
        XCTAssertEqual(pabloTodos.matchingCount, 2)

        // 6. Tier 1 Search `@Pablo` matches notes mentioning Pablo.
        let quickSearch = ViewEvaluator.evaluate(
            view: WorkspaceView(id: "search", title: "Search", viewAs: .notes),
            extraSearchText: "@Pablo",
            context: context
        )
        XCTAssertEqual(quickSearch.matchingNotePaths, Set(["plain-mention.md", "structured-mention.md"]))
    }

    #if DEBUG && (targetEnvironment(simulator) || targetEnvironment(macCatalyst))
    @MainActor
    func testMentionsFilterCriterionEditorMountsNativeUIKitListAndSwitches() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try WorkspaceStore(rootDirectory: dir)
        let pabloID = UUID()
        let eleniID = UUID()
        store.setReviewRoster(HouseholdRoster(
            currentMemberID: pabloID,
            members: [
                HouseholdMember(id: pabloID, name: "Pablo", detail: nil, active: true),
                HouseholdMember(id: eleniID, name: "Eleni", detail: nil, active: true),
            ]
        ))

        var filter = FilterGroup()
        let view = NavigationStack {
            FilterCriterionEditorView(
                store: store,
                filter: Binding(get: { filter }, set: { filter = $0 }),
                existingRuleID: nil,
                field: .mentions,
                initialRule: nil,
                isStandalone: true
            )
        }
        let host = UIHostingController(rootView: view)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))

        func allDescendants(of root: UIView) -> [UIView] {
            var out: [UIView] = [root]
            for sub in root.subviews {
                out.append(contentsOf: allDescendants(of: sub))
            }
            return out
        }

        let views = allDescendants(of: host.view)
        let hasNativeList = views.contains { $0 is UICollectionView || $0 is UITableView }
        let switches = views.compactMap { $0 as? UISwitch }

        XCTAssertTrue(hasNativeList, "Expected native UICollectionView/UITableView backing FilterCriterionEditorView")
        XCTAssertGreaterThanOrEqual(switches.count, 5, "Expected native UISwitch controls for Current user, Any/No mentions, Exclude, and members")
        window.isHidden = true
    }
    #endif

    func testAdversarialAtMeDiacriticsAndLinkedChildTodoMentions() {
        let pabloID = UUID(uuidString: "11111111-1111-1111-1111-111111111111")!
        let jamesID = UUID(uuidString: "22222222-2222-2222-2222-222222222222")!
        let josefID = UUID(uuidString: "33333333-3333-3333-3333-333333333333")!
        let roster = HouseholdRoster(
            currentMemberID: pabloID,
            members: [
                HouseholdMember(id: pabloID, name: "Pablo", detail: nil, active: true),
                HouseholdMember(id: jamesID, name: "James", detail: nil, active: true),
                HouseholdMember(id: josefID, name: "Joséf", detail: nil, active: true),
            ]
        )
        let now = Date()
        let texts: [String: String] = [
            "pablo.md": "# Pablo\nhello @Pablo",
            "james.md": "# James\nhello @James",
            "josef.md": "# Josef\nhello @Joséf",
            "parent.md": "# Parent\n- [ ] [Fix sink](fix-sink.md)",
            "fix-sink.md": "# Fix sink\nAsk @Pablo where the shutoff valve is.",
        ]
        let index = WorkspaceIndex.build(
            paths: Array(texts.keys).sorted(),
            textForPath: { texts[$0] ?? "" },
            modifiedAtForPath: { _ in now },
            roster: roster
        )

        // 1. `@me` matches only currentMemberID (Pablo), never `James` (contains "me").
        let ctx = ViewEvaluator.Context(index: index.withResolvedProperties(index.fixtureObservations()), textForPath: { texts[$0] ?? "" }, currentMemberID: pabloID, roster: roster, now: now)
        let atMe = ViewEvaluator.evaluate(view: WorkspaceView(id: "s", title: "S", viewAs: .notes), extraSearchText: "@me", context: ctx)
        XCTAssertEqual(atMe.matchingNotePaths, Set(["pablo.md", "fix-sink.md", "parent.md"]))
        XCTAssertFalse(atMe.matchingNotePaths.contains("james.md"))

        // 2. `@me` with nil currentMemberID must not match `James`.
        let nilCtx = ViewEvaluator.Context(index: index.withResolvedProperties(index.fixtureObservations()), textForPath: { texts[$0] ?? "" }, currentMemberID: nil, roster: roster, now: now)
        let atMeNil = ViewEvaluator.evaluate(view: WorkspaceView(id: "s", title: "S", viewAs: .notes), extraSearchText: "@me", context: nilCtx)
        XCTAssertTrue(atMeNil.matchingNotePaths.isEmpty)

        // 3. `@jose` matches accented `Joséf` diacritic-insensitively.
        let atJose = ViewEvaluator.evaluate(view: WorkspaceView(id: "s", title: "S", viewAs: .notes), extraSearchText: "@jose", context: ctx)
        XCTAssertEqual(atJose.matchingNotePaths, Set(["josef.md"]))

        // 4. Linked child todo note mentioning @Pablo matches Mentions: Pablo in Todos view.
        let todosView = WorkspaceView(
            id: "todos-pablo",
            title: "Todos Pablo",
            filter: FilterGroup(children: [.rule(FilterRule(field: .mentions, op: .inList, value: .stringList([pabloID.uuidString])))]),
            viewAs: .todos
        )
        let todosResult = ViewEvaluator.evaluate(view: todosView, context: ctx)
        XCTAssertEqual(todosResult.matchingCount, 1)
        XCTAssertEqual(todosResult.matchingNotePaths, Set(["parent.md"]))
    }

    func testViewParsingAndResolutionAreDeterministic() throws {
        // 1. View note with no spiti-view code fence.
        let bareMarkdown = """
        ---
        type: view
        ---

        # Bare View
        """
        let bareA = ViewDocument.parse(path: "views/bare.md", markdown: bareMarkdown)
        let bareB = ViewDocument.parse(path: "views/bare.md", markdown: bareMarkdown)
        XCTAssertNotNil(bareA)
        XCTAssertEqual(bareA, bareB)

        // 2. View note with spiti-view JSON omitting `where`.
        let noWhereMarkdown = """
        ---
        type: view
        ---

        # All Notes

        ```spiti-view
        {
          "viewAs": "notes",
          "notesLayout": "list"
        }
        ```
        """
        let noWhereA = ViewDocument.parse(path: "views/all.md", markdown: noWhereMarkdown)
        let noWhereB = ViewDocument.parse(path: "views/all.md", markdown: noWhereMarkdown)
        XCTAssertNotNil(noWhereA)
        XCTAssertEqual(noWhereA, noWhereB)

        // 3. View note with `extends` and empty filters on both base and child.
        let childMarkdown = """
        ---
        type: view
        ---

        # Child View

        ```spiti-view
        {
          "extends": "views/all.md",
          "viewAs": "notes"
        }
        ```
        """
        func resolveChild() throws -> WorkspaceView {
            try ViewDocument.executionView(
                path: "views/child.md", markdown: childMarkdown, directory: CanonicalLogicalPath("/views")
            ) { path in
                guard path == "views/all.md" else { return nil }
                return (path, noWhereMarkdown, CanonicalLogicalPath("/views"))
            }
        }
        let resolvedA = try resolveChild()
        let resolvedB = try resolveChild()
        XCTAssertEqual(resolvedA, resolvedB)

        // 4. Legacy date preset expansion in `where` produces deterministic IDs.
        let legacyDateMarkdown = """
        ---
        type: view
        ---

        # Next 7 Days

        ```spiti-view
        {
          "where": {
            "all": [
              ["due", "!=", "next7Days"],
              ["due", "!=", "overdue"]
            ]
          }
        }
        ```
        """
        let dateA = ViewDocument.parse(path: "views/dates.md", markdown: legacyDateMarkdown)
        let dateB = ViewDocument.parse(path: "views/dates.md", markdown: legacyDateMarkdown)
        XCTAssertNotNil(dateA)
        XCTAssertEqual(dateA, dateB)
    }

    // MARK: - Arbitrary Property Filter & Archived Filter List Tests

    func testWorkspaceIndexPropertyKeyAndValueSummaries() {
        let now = Date()
        let texts: [String: String] = [
            "a.md": "---\nstatus: planning\npriority: high\n---\n# A\n",
            "b.md": "---\nstatus: Planning\npriority: low\n---\n# B\n",
            "c.md": "---\nstatus: in-progress\n---\n# C\n",
            "views/board.md": "---\ntype: view\nstatus: ignored-on-view\n---\n# Board\n",
        ]
        let index = WorkspaceIndex.build(
            paths: Array(texts.keys).sorted(),
            textForPath: { texts[$0] ?? "" },
            modifiedAtForPath: { _ in now }
        )

        let keys = index.propertyKeySummaries()
        XCTAssertEqual(keys.first?.key.lowercased(), "status")
        XCTAssertEqual(keys.first?.count, 3)
        XCTAssertTrue(keys.contains { $0.key.lowercased() == "priority" && $0.count == 2 })

        let statusValues = index.propertyValueSummaries(forKey: "status")
        XCTAssertEqual(statusValues.count, 2)
        XCTAssertEqual(statusValues[0].value.lowercased(), "planning")
        XCTAssertEqual(statusValues[0].count, 2)
        XCTAssertEqual(statusValues[1].value, "in-progress")
        XCTAssertEqual(statusValues[1].count, 1)
    }

    func testPropertyFilterCriterionStateAndEnglishPhrases() {
        var state = FilterCriterionEditorState(existingRuleID: nil, field: .property("status"), initialRule: nil)
        XCTAssertNil(state.builtRule)

        // Single value -> equals / notEquals with .string
        state.selectedValues = ["planning"]
        let singleRule = try? XCTUnwrap(state.builtRule)
        XCTAssertEqual(singleRule?.op, .equals)
        XCTAssertEqual(singleRule?.value, .string("planning"))
        XCTAssertEqual(ViewRuleFormatter.englishPhrase(for: singleRule!, roster: nil), "status is planning")

        state.isNegated = true
        let singleNegated = try? XCTUnwrap(state.builtRule)
        XCTAssertEqual(singleNegated?.op, .notEquals)
        XCTAssertEqual(ViewRuleFormatter.englishPhrase(for: singleNegated!, roster: nil), "status is not planning")

        // Multiple values -> inList / notInList with .stringList
        state.isNegated = false
        state.selectedValues = ["planning", "in-progress"]
        let multiRule = try? XCTUnwrap(state.builtRule)
        XCTAssertEqual(multiRule?.op, .inList)
        XCTAssertEqual(multiRule?.value, .stringList(["in-progress", "planning"]))
        XCTAssertEqual(ViewRuleFormatter.englishPhrase(for: multiRule!, roster: nil), "status is in-progress or planning")

        // Round-trip initialization from multi-value rule
        let reloaded = FilterCriterionEditorState(existingRuleID: multiRule!.id, field: .property("status"), initialRule: multiRule)
        XCTAssertEqual(reloaded.selectedValues, Set(["in-progress", "planning"]))
        XCTAssertFalse(reloaded.isNegated)

        state.isNegated = true
        let multiNegated = try? XCTUnwrap(state.builtRule)
        XCTAssertEqual(multiNegated?.op, .notInList)
        XCTAssertEqual(ViewRuleFormatter.englishPhrase(for: multiNegated!, roster: nil), "status is not in-progress or planning")

        // Presence operators
        state.presenceOp = .exists
        let existsRule = try? XCTUnwrap(state.builtRule)
        XCTAssertEqual(existsRule?.op, .exists)
        XCTAssertEqual(ViewRuleFormatter.englishPhrase(for: existsRule!, roster: nil), "status is set")

        state.presenceOp = .isEmpty
        let emptyRule = try? XCTUnwrap(state.builtRule)
        XCTAssertEqual(emptyRule?.op, .isEmpty)
        XCTAssertEqual(ViewRuleFormatter.englishPhrase(for: emptyRule!, roster: nil), "status is empty")
    }

    func testPropertyInListCanonicalQueryAndEvaluation() throws {
        let now = Date()
        let texts: [String: String] = [
            "plan.md": "---\nstatus: planning\n---\n# Plan\n",
            "wip.md": "---\nstatus: in-progress\n---\n# WIP\n",
            "done.md": "---\nstatus: done\n---\n# Done\n",
        ]
        let index = WorkspaceIndex.build(
            paths: Array(texts.keys).sorted(),
            textForPath: { texts[$0] ?? "" },
            modifiedAtForPath: { _ in now }
        )

        let viewMarkdown = """
        ---
        type: view
        viewAs: notes
        ---

        # Active Work

        ```spiti-view
        {
          "where": {
            "all": [
              ["property:status", "in", ["planning", "in-progress"]]
            ]
          }
        }
        ```
        """
        let parsed = try XCTUnwrap(ViewDocument.parse(path: "views/active.md", markdown: viewMarkdown))
        let result = ViewEvaluator.evaluate(
            view: parsed,
            context: ViewEvaluator.Context(
                index: index.withResolvedProperties(index.fixtureObservations()),
                textForPath: { texts[$0] ?? "" },
                currentMemberID: nil,
                roster: nil,
                now: now
            )
        )
        XCTAssertEqual(result.matchingNotePaths, Set(["plan.md", "wip.md"]))
    }

    func testPropertyKeyAndValueFuzzyFiltering() {
        let keys = [
            WorkspacePropertyKeySummary(key: "status", count: 5),
            WorkspacePropertyKeySummary(key: "short-description", count: 3),
            WorkspacePropertyKeySummary(key: "priority", count: 2),
        ]
        XCTAssertEqual(PropertyKeyPickerView.filterPropertyKeys(keys, matching: "stat").map(\.key), ["status"])
        XCTAssertEqual(PropertyKeyPickerView.filterPropertyKeys(keys, matching: "sdesc").map(\.key), ["short-description"])
        XCTAssertTrue(PropertyKeyPickerView.filterPropertyKeys(keys, matching: "brand-new").isEmpty)

        let values = [
            WorkspacePropertyValueSummary(value: "needs-decision", count: 4),
            WorkspacePropertyValueSummary(value: "in-progress", count: 2),
        ]
        XCTAssertEqual(FilterCriterionEditorView.filterPropertyValues(values, matching: "dec").map(\.value), ["needs-decision"])
        XCTAssertTrue(FilterCriterionEditorView.filterPropertyValues(values, matching: "blocked").isEmpty)
    }

    @MainActor
    func testPropertyKeyAndValuePickersMountNativeUIKitControls() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try WorkspaceStore(rootDirectory: dir)
        store.edit("alpha.md", text: "---\nstatus: planning\npriority: high\n---\n# Alpha\n")
        store.edit("beta.md", text: "---\nstatus: in-progress\n---\n# Beta\n")
        XCTAssertEqual(store.index.propertyValueSummaries(forKey: "status").count, 2)

        func allDescendants(of root: UIView) -> [UIView] {
            var out: [UIView] = [root]
            for sub in root.subviews { out.append(contentsOf: allDescendants(of: sub)) }
            return out
        }

        // 1. PropertyKeyPickerView
        let keyHost = UIHostingController(rootView: NavigationStack { PropertyKeyPickerView(store: store) })
        let keyWindow = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        keyWindow.rootViewController = keyHost
        keyWindow.makeKeyAndVisible()
        keyHost.view.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        let keyViews = allDescendants(of: keyHost.view)
        XCTAssertTrue(keyViews.contains { $0 is UICollectionView || $0 is UITableView })
        XCTAssertTrue(keyViews.contains { $0 is UITextField })
        keyWindow.isHidden = true

        // 2. FilterCriterionEditorView for .property("status")
        var filter = FilterGroup()
        let valueHost = UIHostingController(rootView: NavigationStack {
            FilterCriterionEditorView(
                store: store,
                filter: Binding(get: { filter }, set: { filter = $0 }),
                existingRuleID: nil,
                field: .property("status"),
                initialRule: nil,
                isStandalone: true
            )
        })
        let valueWindow = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        valueWindow.rootViewController = valueHost
        valueWindow.makeKeyAndVisible()
        valueHost.view.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        let valueViews = allDescendants(of: valueHost.view)
        XCTAssertTrue(valueViews.contains { $0 is UICollectionView || $0 is UITableView })
        XCTAssertTrue(valueViews.contains { $0 is UITextField })
        let switches = valueViews.compactMap { $0 as? UISwitch }
        XCTAssertGreaterThanOrEqual(switches.count, 5, "Expected Exclude, 2 values (planning, in-progress), Any value, and No value switches")
        valueWindow.isHidden = true
    }

    // MARK: - Unified Date Expression & Values | Date Property Mode Tests

    func testSubDayRelativeDateAndPropertyDateQueryRoundTripAndEvaluation() throws {
        let now = try XCTUnwrap(NoteDocument.parseFlexibleDate("2026-12-16T15:00:00Z"))
        let recentCreated = try XCTUnwrap(NoteDocument.parseFlexibleDate("2026-12-16T12:00:00Z"))
        let olderCreated = try XCTUnwrap(NoteDocument.parseFlexibleDate("2026-12-16T05:00:00Z"))
        let texts: [String: String] = [
            "recent.md": "---\nmy-silly-date: 2026-12-15\n---\n# Recent\n",
            "older.md": "---\nmy-silly-date: 2026-12-01\n---\n# Older\n",
        ]
        let createdDates: [String: Date] = [
            "recent.md": recentCreated,
            "older.md": olderCreated,
        ]
        let index = WorkspaceIndex.build(
            paths: Array(texts.keys).sorted(),
            textForPath: { texts[$0] ?? "" },
            modifiedAtForPath: { _ in now },
            createdAtForPath: { createdDates[$0] }
        )

        // 1. created_at > [7, "hours", "ago"]
        let createdMarkdown = """
        ---
        type: view
        viewAs: notes
        ---

        # Last 7 Hours

        ```spiti-view
        {
          "where": {
            "all": [
              ["created_at", ">", [7, "hours", "ago"]]
            ]
          }
        }
        ```
        """
        let createdView = try XCTUnwrap(ViewDocument.parse(path: "views/recent.md", markdown: createdMarkdown))
        let createdRes = ViewEvaluator.evaluate(
            view: createdView,
            context: ViewEvaluator.Context(index: index.withResolvedProperties(index.fixtureObservations()), textForPath: { texts[$0] ?? "" }, currentMemberID: nil, roster: nil, now: now)
        )
        XCTAssertEqual(createdRes.matchingNotePaths, Set(["recent.md"]))
        if case .rule(let r) = createdView.filter.children.first {
            XCTAssertEqual(ViewRuleFormatter.englishPhrase(for: r, roster: nil), "Created after 7 hours ago")
        } else {
            XCTFail("Expected parsed created_at rule")
        }

        // 2. property:my-silly-date > [7, "days", "ago"]
        let propMarkdown = """
        ---
        type: view
        viewAs: notes
        ---

        # Silly Date

        ```spiti-view
        {
          "where": {
            "all": [
              ["property:my-silly-date", ">", [7, "days", "ago"]]
            ]
          }
        }
        ```
        """
        let propView = try XCTUnwrap(ViewDocument.parse(path: "views/silly.md", markdown: propMarkdown))
        let propRes = ViewEvaluator.evaluate(
            view: propView,
            context: ViewEvaluator.Context(index: index.withResolvedProperties(index.fixtureObservations()), textForPath: { texts[$0] ?? "" }, currentMemberID: nil, roster: nil, now: now)
        )
        XCTAssertEqual(propRes.matchingNotePaths, Set(["recent.md"]))
        if case .rule(let r) = propView.filter.children.first {
            XCTAssertEqual(ViewRuleFormatter.englishPhrase(for: r, roster: nil), "my-silly-date after 7 days ago")
        } else {
            XCTFail("Expected parsed property:my-silly-date rule")
        }

        // 3. Auto-detect property filter mode
        XCTAssertEqual(FilterCriterionEditorView.inferredPropertyMode(forKey: "my-silly-date", in: index), .date)
    }

    func testUnifiedDateFilterCriterionStateAndPropertyDateMode() throws {
        var createdState = FilterCriterionEditorState(existingRuleID: nil, field: .createdAt, initialRule: nil)
        XCTAssertFalse(createdState.showsExcludeSwitch)
        XCTAssertNil(createdState.builtRule)
        createdState.dateComparisonOp = .greaterThan
        createdState.relativeAmountText = "7"
        createdState.relativeUnit = .hours
        createdState.relativeDirection = .ago
        createdState.isDateExpressionActive = true
        let createdRule = try XCTUnwrap(createdState.builtRule)
        XCTAssertEqual(createdRule.op, .greaterThan)
        XCTAssertEqual(createdRule.value, .date(.relative(amount: 7, unit: .hours, direction: .ago)))

        let reloaded = FilterCriterionEditorState(existingRuleID: createdRule.id, field: .createdAt, initialRule: createdRule)
        XCTAssertEqual(reloaded.builtRule, createdRule)
        XCTAssertEqual(reloaded.relativeUnit, .hours)
        XCTAssertEqual(reloaded.relativeAmountText, "7")
        XCTAssertEqual(reloaded.relativeDirection, .ago)

        // Custom property switched to Date mode
        var propState = FilterCriterionEditorState(existingRuleID: nil, field: .property("my-silly-date"), initialRule: nil)
        XCTAssertEqual(propState.propertyMode, .values)
        XCTAssertTrue(propState.showsExcludeSwitch)
        propState.propertyMode = .date
        XCTAssertFalse(propState.showsExcludeSwitch)
        propState.dateComparisonOp = .lessThan
        propState.relativeAmountText = "0"
        propState.relativeUnit = .days
        propState.relativeDirection = .fromNow
        propState.isDateExpressionActive = true
        let propRule = try XCTUnwrap(propState.builtRule)
        XCTAssertEqual(propRule.field, .property("my-silly-date"))
        XCTAssertEqual(propRule.op, .lessThan)
        XCTAssertEqual(propRule.value, .date(.relativeDays(0)))
        XCTAssertEqual(ViewRuleFormatter.englishPhrase(for: propRule, roster: nil), "my-silly-date before today")
    }

    @MainActor
    func testUnifiedDateEditorMountsNativeControlsWithoutExcludeSwitch() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try WorkspaceStore(rootDirectory: dir)
        store.edit("a.md", text: "---\nmy-silly-date: 2026-12-15\n---\n# A\n")

        func allDescendants(of root: UIView) -> [UIView] {
            var out: [UIView] = [root]
            for sub in root.subviews { out.append(contentsOf: allDescendants(of: sub)) }
            return out
        }

        var filter = FilterGroup()
        let host = UIHostingController(rootView: NavigationStack {
            FilterCriterionEditorView(
                store: store,
                filter: Binding(get: { filter }, set: { filter = $0 }),
                existingRuleID: nil,
                field: .createdAt,
                initialRule: nil,
                isStandalone: true
            )
        })
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        let views = allDescendants(of: host.view)
        XCTAssertTrue(views.contains { $0 is UICollectionView || $0 is UITableView })
        XCTAssertTrue(views.contains { $0 is UISegmentedControl })
        XCTAssertTrue(views.contains { $0 is UITextField })
        XCTAssertTrue(views.contains { $0 is UIStepper || $0.accessibilityIdentifier == "criterion-date-amount-stepper" })
        XCTAssertTrue(views.compactMap { $0 as? UISwitch }.isEmpty, "Date filter should not mount an Exclude UISwitch")
        window.isHidden = true
    }

    private func rules(in group: FilterGroup) -> [FilterRule] {
        group.children.compactMap {
            if case .rule(let rule) = $0 { return rule }
            return nil
        }
    }

    @MainActor
    func testMakeNewViewDefaultsToCurrentPathScopeAndEvaluatesOnlyThatSubtree() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try WorkspaceStore(rootDirectory: dir)
        store.edit("projects/spiti/task-a.md", text: "---\nstatus: in-progress\n---\n# Task A\n")
        store.edit("projects/other/task-b.md", text: "---\nstatus: in-progress\n---\n# Task B\n")

        let view = WorkspaceView.makeNew(
            title: "Spiti Board",
            viewAs: .kanban,
            directory: "projects/spiti",
            scopeToDirectory: true
        )
        XCTAssertEqual(view.viewAs, .kanban)
        XCTAssertNotNil(view.kanbanConfig)
        let viewRules = rules(in: view.filter)
        XCTAssertEqual(viewRules.map(\.field), [.path])
        XCTAssertEqual(viewRules.first?.value, .stringList(["projects/spiti"]))

        let createdPath = try store.createViewNote(view, folder: "projects/spiti", pinForMe: false)
        XCTAssertEqual(createdPath, "projects/spiti/spiti-board.md")
        XCTAssertTrue(NoteDocument(store.text(for: createdPath)).isView)

        let resolved = try XCTUnwrap(store.resolveView(at: createdPath)?.resolvedView)
        let result = store.evaluateView(resolved)
        XCTAssertEqual(result.entries.map(\.path), ["projects/spiti/task-a.md"])
    }

    func testMakeNewViewRootOrUnscopedOmitsPathFilterAndSetsPresentationDefaults() {
        let rootTodos = WorkspaceView.makeNew(title: "All Todos", viewAs: .todos, directory: "", scopeToDirectory: true)
        XCTAssertEqual(rules(in: rootTodos.filter).map(\.field), [.type, .status])
        XCTAssertTrue(rootTodos.showMatchingCount)

        let unscopedContacts = WorkspaceView.makeNew(
            title: "Everyone",
            viewAs: .contacts,
            directory: "projects/spiti",
            scopeToDirectory: false
        )
        XCTAssertEqual(rules(in: unscopedContacts.filter).map(\.field), [.type])
        XCTAssertEqual(unscopedContacts.sort, .defaultTitle)

        let scopedCalendar = WorkspaceView.makeNew(
            title: "Project Dates",
            viewAs: .calendar,
            directory: "/projects/spiti/",
            scopeToDirectory: true
        )
        let calendarRules = rules(in: scopedCalendar.filter)
        XCTAssertEqual(calendarRules.map(\.field), [.type, .path])
        XCTAssertEqual(calendarRules.last?.value, .stringList(["projects/spiti"]))
        XCTAssertEqual(scopedCalendar.sort, .defaultRecent)
    }

    @MainActor
    func testCreateContactInCurrentDirectoryWritesFrontmatterTypeContact() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try WorkspaceStore(rootDirectory: dir)

        let createdPath = store.createContact(
            name: "Eleni",
            phone: "+30 6912345678",
            inDirectory: "projects/spiti"
        )
        XCTAssertEqual(createdPath, "projects/spiti/eleni.md")
        let doc = NoteDocument(store.text(for: createdPath))
        XCTAssertTrue(doc.isContact)
        XCTAssertTrue(store.index.isContact(path: createdPath))
    }

    func testViewResultsNotesListUsesLinkListDisplayCellsAndDimsNonMatching() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try WorkspaceStore(rootDirectory: dir)
        store.edit("projects/active-task.md", text: """
        ---
        status: needs-decision
        short-description: Waiting on review
        ---
        # Active Task
        """)
        store.edit("projects/sticky-done.md", text: """
        ---
        status: done
        short-description: Completed yesterday
        ---
        # Sticky Done Task
        """)

        let view = WorkspaceView(
            id: "needs-pablo",
            title: "Needs Pablo",
            filter: FilterGroup(),
            viewAs: .notes,
            notesLayout: .list
        )
        let evaluation = store.evaluateView(view)
        let matchingEntries = evaluation.entries.filter {
            $0.path == "projects/active-task.md" || $0.path == "projects/sticky-done.md"
        }
        XCTAssertEqual(matchingEntries.count, 2)

        let resolved = ViewStickyRetention.Resolved(
            entries: matchingEntries,
            nonMatchingEntryPaths: ["projects/sticky-done.md"],
            allowedTodoItemIDs: [],
            nonMatchingTodoItemIDs: [],
            todoGroups: [],
            nonMatchingTodoGroupPaths: [],
            calendarItems: [],
            nonMatchingCalendarItemIDs: []
        )

        var layout = CalendarViewLayout.agenda
        let rootView = ViewResultsView(
            store: store,
            sync: nil,
            activeView: view,
            evaluation: evaluation,
            resolved: resolved,
            hasActiveFilters: false,
            calendarLayout: Binding(get: { layout }, set: { layout = $0 }),
            noteRowAccessibilityIDPrefix: "view-note-",
            onOpenPage: { _ in }
        ) {
            EmptyView()
        }

        let host = UIHostingController(rootView: rootView)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 420, height: 800))
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.15))
        host.view.layoutIfNeeded()

        func allDescendants(of view: UIView) -> [UIView] {
            var result: [UIView] = [view]
            for sub in view.subviews {
                result.append(contentsOf: allDescendants(of: sub))
            }
            return result
        }

        let descendants = allDescendants(of: host.view)
        let collectionViews = descendants.compactMap { $0 as? SelfSizingLinkListCollectionView }
        XCTAssertFalse(collectionViews.isEmpty, "View as Notes (list) should render via SelfSizingLinkListCollectionView")

        collectionViews.forEach { $0.layoutIfNeeded() }
        let cells = descendants.compactMap { $0 as? LinkListDisplayCell }
        var byID: [String: LinkListDisplayCell] = [:]
        for cell in cells {
            if let id = cell.accessibilityIdentifier {
                byID[id] = cell
            }
        }

        let activeCell = try XCTUnwrap(byID["view-note-projects/active-task.md"])
        XCTAssertEqual(activeCell.contentView.alpha, 1.0, accuracy: 0.001)
        XCTAssertNil(activeCell.accessibilityValue)

        let dimmedCell = try XCTUnwrap(byID["view-note-projects/sticky-done.md"])
        XCTAssertEqual(dimmedCell.contentView.alpha, ViewStickyRetention.nonMatchingOpacity, accuracy: 0.001)
        XCTAssertEqual(dimmedCell.accessibilityValue, "No longer matches filter")
    }

    func testSingleValueTypeStatusNormalizationAndBuilderEntries() throws {
        // 1-value .type -> .equals/.notEquals + .string(v); 2+ values -> .inList/.notInList + .stringList(vs)
        var typeState = FilterCriterionEditorState(existingRuleID: nil, field: .type, initialRule: nil)
        typeState.selectedValues = ["template"]
        let singleType = try XCTUnwrap(typeState.builtRule)
        XCTAssertEqual(singleType.op, .equals)
        XCTAssertEqual(singleType.value, .string("template"))
        XCTAssertEqual(ViewRuleFormatter.englishPhrase(for: singleType, roster: nil), "Templates")

        typeState.isNegated = true
        let singleNegatedType = try XCTUnwrap(typeState.builtRule)
        XCTAssertEqual(singleNegatedType.op, .notEquals)
        XCTAssertEqual(singleNegatedType.value, .string("template"))
        XCTAssertEqual(ViewRuleFormatter.englishPhrase(for: singleNegatedType, roster: nil), "Not templates")

        typeState.isNegated = false
        typeState.selectedValues = ["note", "todo"]
        let multiType = try XCTUnwrap(typeState.builtRule)
        XCTAssertEqual(multiType.op, .inList)
        XCTAssertEqual(multiType.value, .stringList(["note", "todo"]))

        // 1-value .status -> .equals/.notEquals + .string(v)
        var statusState = FilterCriterionEditorState(existingRuleID: nil, field: .status, initialRule: nil)
        statusState.selectedValues = ["done"]
        statusState.isNegated = true
        let openStatus = try XCTUnwrap(statusState.builtRule)
        XCTAssertEqual(openStatus.op, .notEquals)
        XCTAssertEqual(openStatus.value, .string("done"))
        XCTAssertEqual(ViewRuleFormatter.englishPhrase(for: openStatus, roster: nil), "Open")

        let reloadedStatus = FilterCriterionEditorState(existingRuleID: openStatus.id, field: .status, initialRule: openStatus)
        XCTAssertEqual(reloadedStatus.selectedValues, ["done"])
        XCTAssertTrue(reloadedStatus.isNegated)

        // FilterBuilderEntry preserves exact category order and camelCase accessibility slugs.
        XCTAssertEqual(
            FilterBuilderEntry.allCases.map(\.accessibilitySlug),
            ["tags", "properties", "mentions", "status", "type", "path", "createdAt", "updatedAt", "presence", "lastPresence", "text"]
        )
    }
}
