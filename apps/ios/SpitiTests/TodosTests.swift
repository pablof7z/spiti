import Foundation
import XCTest
@testable import Spiti

final class TodosTests: XCTestCase {
    private let calendar: Calendar = {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        return cal
    }()

    private func makeDate(_ year: Int, _ month: Int, _ day: Int, hour: Int = 12) -> Date {
        var comps = DateComponents(year: year, month: month, day: day, hour: hour)
        comps.calendar = calendar
        return calendar.date(from: comps)!
    }

    @MainActor
    private func makeTempStore(beforeSave: ((String) throws -> Void)? = nil) throws -> WorkspaceStore {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SpitiTodosTests-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return try WorkspaceStore(rootDirectory: dir, beforeSave: beforeSave)
    }

    func testExtractionHandlesUncheckedCheckedCodeFencesBlankAndFormatting() {
        let alexID = UUID(uuidString: "11111111-1111-1111-1111-111111111111")!
        let files: [String: String] = [
            "README.md": """
            ---
            icon: "🏡"
            ---
            # Household Home
            Welcome #home
            - [ ] Buy **milk** and `bread` #groceries
            - [x] Already done
            - [X] Also done uppercase
            - [ ]   
              * [ ] Nested [@Alex](household-member:\(alexID.uuidString.lowercased())) [check ferry](https://example.com)
            + [ ] Plus marker task
            ```markdown
            - [ ] Ignore checkbox inside code block
            ```
            ~~~
            - [ ] Ignore tilde fence checkbox
            ~~~
            """,
            "contacts/maria-garcia.md": """
            ---
            type: contact
            "role": "Plumber"
            ---
            # Maria Garcia
            - [ ] Confirm invoice #plumber
            """,
            "done-only.md": """
            # Done Page
            - [x] Everything finished
            """,
        ]

        let now = makeDate(2026, 12, 7)
        let index = WorkspaceIndex.build(
            paths: files.keys.sorted(),
            textForPath: { files[$0] ?? "" },
            modifiedAtForPath: { _ in now }
        )

        XCTAssertEqual(index.todos.totalOpenCount, 4)
        XCTAssertEqual(index.todos.groups.count, 2)
        XCTAssertFalse(index.todos.groups.contains(where: { $0.pagePath == "done-only.md" }))

        let homeGroup = try! XCTUnwrap(index.todos.groups.first(where: { $0.pagePath == "README.md" }))
        XCTAssertEqual(homeGroup.icon, "🏡")
        XCTAssertEqual(homeGroup.items.count, 3)

        XCTAssertEqual(homeGroup.items[0].displayText, "Buy milk and bread #groceries")
        XCTAssertEqual(homeGroup.items[0].indentLevel, 0)
        XCTAssertEqual(homeGroup.items[0].occurrenceIndex, 0)
        XCTAssertEqual(homeGroup.items[0].itemTags, ["groceries"])
        XCTAssertEqual(homeGroup.items[0].effectiveTags, Set(["home", "groceries"]))

        XCTAssertEqual(homeGroup.items[1].displayText, "Nested @Alex check ferry")
        XCTAssertEqual(homeGroup.items[1].indentLevel, 1)
        XCTAssertEqual(homeGroup.items[1].mentionedMemberIDs, [alexID])
        XCTAssertEqual(homeGroup.items[1].effectiveMemberIDs, Set([alexID]))

        XCTAssertEqual(homeGroup.items[2].displayText, "Plus marker task")
        XCTAssertEqual(homeGroup.items[2].occurrenceIndex, 2)

        let contactGroup = try! XCTUnwrap(index.todos.groups.first(where: { $0.pagePath == "contacts/maria-garcia.md" }))
        XCTAssertTrue(contactGroup.isContact)
        XCTAssertEqual(contactGroup.items.map(\.displayText), ["Confirm invoice #plumber"])
    }

    func testAllFiveSortModesOrderPageGroupsDeterministically() {
        let now = makeDate(2026, 12, 7)
        let files: [String: String] = [
            "alpha.md": """
            ---
            due: 2026-12-10
            ---
            # Alpha
            - [ ] Task A1
            """,
            "beta.md": """
            ---
            due: 2026-12-06
            ---
            # Beta
            - [ ] Task B1
            - [ ] Task B2
            - [ ] Task B3
            """,
            "gamma.md": """
            # Gamma
            - [ ] Task G1
            - [ ] Task G2
            """,
        ]
        let dates: [String: Date] = [
            "alpha.md": makeDate(2026, 12, 5), // oldest
            "beta.md": makeDate(2026, 12, 6),  // middle
            "gamma.md": makeDate(2026, 12, 7), // newest
        ]

        let index = WorkspaceIndex.build(
            paths: files.keys.sorted(),
            textForPath: { files[$0] ?? "" },
            modifiedAtForPath: { dates[$0] ?? now }
        )

        let mostRecent = index.todos.filteredAndSorted(filter: TodoFilterState(), sort: .mostRecent, now: now, calendar: calendar)
        XCTAssertEqual(mostRecent.map(\.pagePath), ["gamma.md", "beta.md", "alpha.md"])

        let oldest = index.todos.filteredAndSorted(filter: TodoFilterState(), sort: .oldestFirst, now: now, calendar: calendar)
        XCTAssertEqual(oldest.map(\.pagePath), ["alpha.md", "beta.md", "gamma.md"])

        let dueDate = index.todos.filteredAndSorted(filter: TodoFilterState(), sort: .dueDate, now: now, calendar: calendar)
        XCTAssertEqual(dueDate.map(\.pagePath), ["beta.md", "alpha.md", "gamma.md"])

        let pageName = index.todos.filteredAndSorted(filter: TodoFilterState(), sort: .pageName, now: now, calendar: calendar)
        XCTAssertEqual(pageName.map(\.pagePath), ["alpha.md", "beta.md", "gamma.md"])

        let mostTodos = index.todos.filteredAndSorted(filter: TodoFilterState(), sort: .mostTodos, now: now, calendar: calendar)
        XCTAssertEqual(mostTodos.map(\.pagePath), ["beta.md", "gamma.md", "alpha.md"])
    }

    func testCombinableFiltersSearchDueTagPersonAndScope() {
        let now = makeDate(2026, 12, 7)
        let alexID = UUID(uuidString: "11111111-1111-1111-1111-111111111111")!
        let caseyID = UUID(uuidString: "22222222-2222-2222-2222-222222222222")!
        let alexRef = "[@Alex](household-member:\(alexID.uuidString.lowercased()))"
        let caseyRef = "[@Casey](household-member:\(caseyID.uuidString.lowercased()))"

        let files: [String: String] = [
            "projects/kitchen.md": """
            ---
            due: 2026-12-06
            "Assigned to": "\(alexRef)"
            ---
            # Kitchen Remodel
            #home
            - [ ] Order ceramic tiles #shopping
            - [ ] Pick up grout
            """,
            "trips/ferry.md": """
            ---
            due: 2026-12-10
            ---
            # Summer Ferry
            - [ ] Book cabin for \(caseyRef) #travel
            - [ ] Pack passports
            """,
            "contacts/maria.md": """
            ---
            type: contact
            "role": "Plumber"
            ---
            # Maria Garcia
            - [ ] Send sink photo #home
            """,
        ]

        let index = WorkspaceIndex.build(
            paths: files.keys.sorted(),
            textForPath: { files[$0] ?? "" },
            modifiedAtForPath: { _ in now }
        )

        // 1. Typo-tolerant search ("cermaic" -> "ceramic")
        var f = TodoFilterState()
        f.searchQuery = "cermaic"
        let searchRes = index.todos.filteredAndSorted(filter: f, sort: .pageName, now: now, calendar: calendar)
        XCTAssertEqual(searchRes.map(\.pagePath), ["projects/kitchen.md"])
        XCTAssertEqual(searchRes.first?.items.map(\.displayText), ["Order ceramic tiles #shopping"])

        // 2. Due filters
        f = TodoFilterState()
        f.due = .overdue
        XCTAssertEqual(
            index.todos.filteredAndSorted(filter: f, sort: .pageName, now: now, calendar: calendar).map(\.pagePath),
            ["projects/kitchen.md"]
        )
        f.due = .dueThisWeek
        XCTAssertEqual(
            index.todos.filteredAndSorted(filter: f, sort: .pageName, now: now, calendar: calendar).map(\.pagePath),
            ["projects/kitchen.md", "trips/ferry.md"]
        )
        f.due = .hasDueDate
        XCTAssertEqual(
            index.todos.filteredAndSorted(filter: f, sort: .pageName, now: now, calendar: calendar).map(\.pagePath),
            ["projects/kitchen.md", "trips/ferry.md"]
        )

        // 3. Tag filter (matches both inherited page tag #home and item tag #home)
        f = TodoFilterState()
        f.selectedTag = "home"
        XCTAssertEqual(
            index.todos.filteredAndSorted(filter: f, sort: .pageName, now: now, calendar: calendar).map(\.pagePath),
            ["projects/kitchen.md", "contacts/maria.md"]
        )

        // 4. Person filter (Assigned to, inline mention, and Unassigned)
        f = TodoFilterState()
        f.person = .member(alexID)
        XCTAssertEqual(
            index.todos.filteredAndSorted(filter: f, sort: .pageName, now: now, calendar: calendar).map(\.pagePath),
            ["projects/kitchen.md"]
        )
        f.person = .member(caseyID)
        let caseyRes = index.todos.filteredAndSorted(filter: f, sort: .pageName, now: now, calendar: calendar)
        XCTAssertEqual(caseyRes.map(\.pagePath), ["trips/ferry.md"])
        XCTAssertEqual(caseyRes.first?.items.count, 1)

        f.person = .unassigned
        let unassignedRes = index.todos.filteredAndSorted(filter: f, sort: .pageName, now: now, calendar: calendar)
        XCTAssertEqual(unassignedRes.map(\.pagePath), ["contacts/maria.md", "trips/ferry.md"])
        XCTAssertEqual(unassignedRes.last?.items.map(\.displayText), ["Pack passports"])

        // 5. Scope filters (Notes, Contacts, Folder, Page)
        f = TodoFilterState()
        f.scope = .contactsOnly
        XCTAssertEqual(
            index.todos.filteredAndSorted(filter: f, sort: .pageName, now: now, calendar: calendar).map(\.pagePath),
            ["contacts/maria.md"]
        )
        f.scope = .folder("projects")
        XCTAssertEqual(
            index.todos.filteredAndSorted(filter: f, sort: .pageName, now: now, calendar: calendar).map(\.pagePath),
            ["projects/kitchen.md"]
        )
        f.scope = .page("trips/ferry.md")
        XCTAssertEqual(
            index.todos.filteredAndSorted(filter: f, sort: .pageName, now: now, calendar: calendar).map(\.pagePath),
            ["trips/ferry.md"]
        )

        // 6. Combined AND filter + reset
        f = TodoFilterState(searchQuery: "", due: .dueThisWeek, selectedTag: "shopping", person: .member(alexID), scope: .notesOnly)
        XCTAssertEqual(f.activeFacetCount, 4)
        let combined = index.todos.filteredAndSorted(filter: f, sort: .pageName, now: now, calendar: calendar)
        XCTAssertEqual(combined.flatMap(\.items).map(\.displayText), ["Order ceramic tiles #shopping"])
        f.reset()
        XCTAssertFalse(f.hasAnyFilter)
        XCTAssertEqual(index.todos.filteredAndSorted(filter: f, sort: .pageName, now: now, calendar: calendar).count, 3)
    }

    func testHierarchyKeepsCheckedLinkedParentAndCountsOnce() throws {
        let files = [
            "projects.md": "# Projects\n- [x] [Research](projects/research.md)\n- [ ] Other",
            "projects/research.md": "# Research\n**Compare options** first.\n- [ ] Thing 1.2\n  - [ ] Detail",
            "other.md": "# Other\n- [x] Done here",
        ]
        let index = WorkspaceIndex.build(
            paths: files.keys.sorted(),
            textForPath: { files[$0] ?? "" },
            modifiedAtForPath: { _ in .distantPast }
        )
        let outline = index.todoOutline(filter: .init(), sort: .pageName)
        XCTAssertEqual(outline.completedCount, 2)
        XCTAssertEqual(outline.sections.map(\.page.pagePath), ["projects.md"])
        XCTAssertEqual(outline.sections.first?.completedCount, 1)
        let rows = try XCTUnwrap(outline.sections.first?.rows)
        XCTAssertEqual(rows.map(\.item.displayText), ["Research", "Thing 1.2", "Detail", "Other"])
        XCTAssertEqual(rows.map(\.depth), [0, 1, 2, 0])
        XCTAssertTrue(rows[0].item.isChecked)
        XCTAssertEqual(rows[1].parentTitle, "Research")
        let linked = index.checklistLinkedNote("projects/research.md", from: "projects.md")
        XCTAssertEqual(WorkspaceIndex.checklistPreview(for: linked, itemTitle: "Research"), "Compare options first.")

        let filtered = index.todoOutline(filter: .init(searchQuery: "Thing 1.2"), sort: .pageName)
        XCTAssertEqual(filtered.completedCount, 0)
        XCTAssertEqual(filtered.openCount, 1)
        XCTAssertEqual(filtered.sections.first?.rows.map(\.item.displayText), ["Research", "Thing 1.2"])
    }

    @MainActor
    func testStructuralEditPreservesBranchAndUndoRejectsNewerSource() throws {
        let store = try makeTempStore()
        let path = "list.md"
        let source = "# List\n- [ ] First\n  Additional prose\n  - [ ] Child\n- [ ] Second"
        store.edit(path, text: source)
        let items = try XCTUnwrap(store.index.todos.groups.first?.items)
        XCTAssertNil(store.editTodoBranch(items[0], action: .move(to: items[1]), expectedSource: source))
        let moved = try XCTUnwrap(store.editTodoBranch(items[0], action: .move(to: items[2]), expectedSource: source))
        XCTAssertEqual(store.text(for: path), "# List\n- [ ] Second\n- [ ] First\n  Additional prose\n  - [ ] Child")
        XCTAssertTrue(store.undoTodoBranch(moved))
        XCTAssertEqual(store.text(for: path), source)
        let removed = try XCTUnwrap(store.editTodoBranch(items[0], expectedSource: source))
        XCTAssertEqual(store.text(for: path), "# List\n- [ ] Second")
        store.edit(path, text: "# List\n- [ ] Changed")
        XCTAssertFalse(store.undoTodoBranch(removed))
        XCTAssertEqual(store.text(for: path), "# List\n- [ ] Changed")
        XCTAssertNil(store.editTodoBranch(items[0], expectedSource: source))
    }

    @MainActor
    func testLockedTodoBranchAndSwipeRemovalLeaveLinkedNoteIntact() throws {
        let store = try makeTempStore()
        let locked = "---\nlock: true\n---\n# List\n- [ ] [Child](child.md)"
        let unlocked = "# List\n- [ ] [Child](child.md)"
        store.edit("child.md", text: "# Child\nKeep this text.")
        store.edit("list.md", text: locked)
        let lockedItem = try XCTUnwrap(store.index.todos.groups.first?.items.first)
        XCTAssertNil(store.editTodoBranch(lockedItem, expectedSource: locked))
        store.edit("list.md", text: unlocked)
        let item = try XCTUnwrap(store.index.todos.groups.first?.items.first)
        XCTAssertNotNil(store.editTodoBranch(item, expectedSource: unlocked))
        XCTAssertEqual(store.text(for: "child.md"), "# Child\nKeep this text.")
    }

    @MainActor
    func testFailedTodoRetryRejectsNewerSavedMarkdown() throws {
        var shouldFail = false
        let store = try makeTempStore { _ in
            if shouldFail { throw CocoaError(.fileWriteOutOfSpace) }
        }
        let path = "todo.md"
        let initial = "# List\n- [ ] First\n- [ ] Second"
        store.edit(path, text: initial)
        let item = try XCTUnwrap(store.index.todos.groups.first?.items.first)
        shouldFail = true
        let edit = try XCTUnwrap(store.editTodoBranch(item, expectedSource: initial))
        XCTAssertTrue(store.didFailSave(path))

        let notes = try XCTUnwrap(store.notes)
        let newer = initial + "\n- [ ] Peer update"
        try notes.saveNote(path: path, markdown: newer)
        try store.reload()
        shouldFail = false
        XCTAssertFalse(store.retryTodoBranch(edit))
        XCTAssertEqual(try notes.notes().first?.markdown, newer)
    }

    @MainActor
    func testDirectToggleDuplicateLineSafetyRelocationAndUndoPreserveFrontmatter() throws {
        let store = try makeTempStore()
        store.edit("list.md", text: """
        ---
        due: 2026-12-10
        ---
        # Errands
        - [ ] Call back
        - [ ] Buy stamps
        - [ ] Call back
        """)

        let group = try XCTUnwrap(store.index.todos.groups.first(where: { $0.pagePath == "list.md" }))
        XCTAssertEqual(group.items.count, 3)
        XCTAssertNotEqual(group.items[0].id, group.items[2].id)

        // Complete the second "Call back" (index 2) — first one stays unchecked
        let target = group.items[2]
        let undo = try XCTUnwrap(store.setTodoChecked(
            pagePath: target.pagePath,
            lineLocation: target.lineLocation,
            expectedRawLine: target.rawLineText,
            displayText: target.displayText,
            checked: true
        ))

        let afterComplete = store.text(for: "list.md")
        XCTAssertTrue(afterComplete.hasPrefix("---\ndue: 2026-12-10\n---\n"))
        XCTAssertEqual(store.index.todos.totalOpenCount, 2)
        XCTAssertTrue(afterComplete.contains("- [x] Call back"))

        // Undo restores the unchecked line
        _ = store.setTodoChecked(
            pagePath: undo.pagePath,
            lineLocation: undo.movedLineLocation,
            expectedRawLine: undo.checkedRawLine,
            displayText: undo.displayText,
            checked: false
        )
        XCTAssertEqual(store.index.todos.totalOpenCount, 3)
        XCTAssertFalse(store.text(for: "list.md").contains("- [x]"))

        // Simulate a remote edit inserting a line above "Buy stamps" (shifting lineLocation)
        let stamps = try XCTUnwrap(store.index.todos.groups.first?.items.first(where: { $0.displayText == "Buy stamps" }))
        let shifted = store.text(for: "list.md").replacingOccurrences(of: "# Errands\n", with: "# Errands\nAdded by collaborator\n")
        store.edit("list.md", text: shifted)

        let relocatedUndo = store.setTodoChecked(
            pagePath: stamps.pagePath,
            lineLocation: stamps.lineLocation, // stale offset!
            expectedRawLine: stamps.rawLineText,
            displayText: stamps.displayText,
            checked: true
        )
        XCTAssertNotNil(relocatedUndo)
        XCTAssertTrue(store.text(for: "list.md").contains("- [x] Buy stamps"))
        XCTAssertEqual(store.index.todos.totalOpenCount, 2)
    }

    func testScopedOutlineSessionCompletedAndHiddenCompleted() throws {
        let files: [String: String] = [
            "projects.md": """
            # Projects
            - [x] [Research](projects/research.md)
            - [ ] Order tiles
            - [x] Pick paint
            """,
            "projects/research.md": """
            # Research
            - [ ] Compare roofs
            - [x] Check permit
            """,
            "other.md": """
            # Other
            - [x] Old done task
            """,
        ]
        let index = WorkspaceIndex.build(
            paths: files.keys.sorted(),
            textForPath: { files[$0] ?? "" },
            modifiedAtForPath: { _ in .distantPast }
        )

        let pickPaintID = try XCTUnwrap(
            index.todos.sourceGroups
                .first(where: { $0.pagePath == "projects.md" })?
                .completedItems.first(where: { $0.displayText == "Pick paint" })?.id
        )
        let oldDoneID = try XCTUnwrap(
            index.todos.sourceGroups
                .first(where: { $0.pagePath == "other.md" })?
                .completedItems.first(where: { $0.displayText == "Old done task" })?.id
        )

        // Under Home with pickPaint completed this session:
        // - Research stays in rows as checked ancestor of Compare roofs
        // - Pick paint moves into projects.md recentlyCompletedRows
        // - Check permit and Old done task are hiddenCompleted (2)
        let homeOutline = index.todoOutline(
            filter: .init(),
            sort: .pageName,
            scope: .home,
            sessionCompletedIDs: [pickPaintID],
            includeHiddenCompleted: false
        )
        XCTAssertEqual(homeOutline.sections.map(\.page.pagePath), ["projects.md"])
        let projectsSection = try XCTUnwrap(homeOutline.sections.first)
        XCTAssertEqual(projectsSection.rows.map(\.item.displayText), ["Research", "Compare roofs", "Order tiles"])
        XCTAssertEqual(projectsSection.recentlyCompletedRows.map(\.item.displayText), ["Pick paint"])
        XCTAssertEqual(homeOutline.hiddenCompletedCount, 2)
        XCTAssertTrue(homeOutline.hiddenCompletedRows.isEmpty)

        // Including hidden completed materializes the 2 older completed rows
        let expandedOutline = index.todoOutline(
            filter: .init(),
            sort: .pageName,
            scope: .home,
            sessionCompletedIDs: [pickPaintID],
            includeHiddenCompleted: true
        )
        XCTAssertEqual(expandedOutline.hiddenCompletedCount, 2)
        XCTAssertEqual(Set(expandedOutline.hiddenCompletedRows.map(\.item.displayText)), Set(["Check permit", "Old done task"]))

        // Section with 0 open items stays visible if one of its items is in sessionCompletedIDs
        let recentOnlySectionOutline = index.todoOutline(
            filter: .init(),
            sort: .pageName,
            scope: .home,
            sessionCompletedIDs: [oldDoneID]
        )
        XCTAssertEqual(recentOnlySectionOutline.sections.map(\.page.pagePath), ["other.md", "projects.md"])
        let otherSection = try XCTUnwrap(recentOnlySectionOutline.sections.first(where: { $0.page.pagePath == "other.md" }))
        XCTAssertTrue(otherSection.rows.isEmpty)
        XCTAssertEqual(otherSection.recentlyCompletedRows.map(\.item.displayText), ["Old done task"])

        // Scoping directly to the linked child file shows it as its own section
        let childScope = WorkspaceScope(rootPath: "projects/research.md")
        let childOutline = index.todoOutline(
            filter: .init(),
            sort: .pageName,
            scope: childScope,
            includeHiddenCompleted: true
        )
        XCTAssertEqual(childOutline.sections.map(\.page.pagePath), ["projects/research.md"])
        XCTAssertEqual(childOutline.sections.first?.rows.map(\.item.displayText), ["Compare roofs"])
        XCTAssertEqual(childOutline.hiddenCompletedCount, 1)
        XCTAssertEqual(childOutline.hiddenCompletedRows.map(\.item.displayText), ["Check permit"])
    }
}
