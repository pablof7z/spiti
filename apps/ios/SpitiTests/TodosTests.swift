import Foundation
@testable import SpitiPlatform
@testable import SpitiMarkdown
@testable import SpitiDesignSystem
import SwiftUI
import UIKit
import XCTest
import NotesPeer
@testable import Spiti
@testable import SpitiCore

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
            "home.md": """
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

        let homeGroup = try! XCTUnwrap(index.todos.groups.first(where: { $0.pagePath == "home.md" }))
        XCTAssertEqual(homeGroup.icon, "🏡")
        XCTAssertEqual(homeGroup.items.count, 3)

        XCTAssertEqual(homeGroup.items[0].displayText, "Buy milk and bread #groceries")
        XCTAssertEqual(homeGroup.items[0].indentLevel, 0)
        XCTAssertEqual(homeGroup.items[0].occurrenceIndex, 0)

        XCTAssertEqual(homeGroup.items[1].displayText, "Nested @Alex check ferry")
        XCTAssertEqual(homeGroup.items[1].indentLevel, 1)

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

        let mostRecent = index.todos.sortGroups(index.todos.groups, by: .todoMostRecent)
        XCTAssertEqual(mostRecent.map(\.pagePath), ["gamma.md", "beta.md", "alpha.md"])

        let oldest = index.todos.sortGroups(index.todos.groups, by: .todoOldestFirst)
        XCTAssertEqual(oldest.map(\.pagePath), ["alpha.md", "beta.md", "gamma.md"])

        let dueObservations: [String: [String: PropertyObservation]] = [
            "alpha.md": ["due": PropertyObservation(raw: "2026-12-20", propertyType: .date, provider: .authored)],
            "beta.md": ["due": PropertyObservation(raw: "2026-12-10", propertyType: .date, provider: .authored)],
        ]
        let dueDate = index.todos.sortGroups(
            index.todos.groups,
            by: SortSpec(key: .property("due"), direction: .ascending),
            sortContext: ItemSortContext(roster: nil, resolvedPropertiesByPath: dueObservations)
        )
        XCTAssertEqual(dueDate.map(\.pagePath), ["beta.md", "alpha.md", "gamma.md"])

        let pageName = index.todos.sortGroups(index.todos.groups, by: .todoPageName)
        XCTAssertEqual(pageName.map(\.pagePath), ["alpha.md", "beta.md", "gamma.md"])

        let mostTodos = index.todos.sortGroups(index.todos.groups, by: .todoMostTodos)
        XCTAssertEqual(mostTodos.map(\.pagePath), ["beta.md", "gamma.md", "alpha.md"])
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
        let outline = index.todoOutline(sort: .todoPageName)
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

        let thingID = try XCTUnwrap(rows.first { $0.item.displayText == "Thing 1.2" }?.item.id)
        let filtered = index.todoOutline(sort: .todoPageName, allowedItemIDs: [thingID])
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
    func testTodoBranchAndSwipeRemovalLeaveLinkedNoteIntact() throws {
        let store = try makeTempStore()
        let source = "# List\n- [ ] [Child](child.md)"
        store.edit("child.md", text: "# Child\nKeep this text.")
        store.edit("list.md", text: source)
        let item = try XCTUnwrap(store.index.todos.groups.first?.items.first)
        XCTAssertNotNil(store.editTodoBranch(item, expectedSource: source))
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

        let notes = store.notes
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
        let toggleEdit = try XCTUnwrap(store.editTodoBranch(
            target,
            action: .toggle,
            expectedSource: store.text(for: "list.md")
        ))

        let afterComplete = store.text(for: "list.md")
        XCTAssertTrue(afterComplete.hasPrefix("---\ndue: 2026-12-10\n---\n"))
        XCTAssertEqual(store.index.todos.totalOpenCount, 2)
        XCTAssertTrue(afterComplete.contains("- [x] Call back"))

        // Undo restores the unchecked line
        XCTAssertTrue(store.undoTodoBranch(toggleEdit))
        XCTAssertEqual(store.index.todos.totalOpenCount, 3)
        XCTAssertFalse(store.text(for: "list.md").contains("- [x]"))

        // Stale expectedSource rejects toggle instead of mutating shifted lines
        let stamps = try XCTUnwrap(store.index.todos.groups.first?.items.first(where: { $0.displayText == "Buy stamps" }))
        let staleSource = store.text(for: "list.md")
        let shifted = staleSource.replacingOccurrences(of: "# Errands\n", with: "# Errands\nAdded by collaborator\n")
        store.edit("list.md", text: shifted)
        XCTAssertNil(store.editTodoBranch(stamps, action: .toggle, expectedSource: staleSource))

        let freshStamps = try XCTUnwrap(store.index.todos.groups.first?.items.first(where: { $0.displayText == "Buy stamps" }))
        XCTAssertNotNil(store.editTodoBranch(freshStamps, action: .toggle, expectedSource: store.text(for: "list.md")))
        XCTAssertTrue(store.text(for: "list.md").contains("- [x] Buy stamps"))
        XCTAssertEqual(store.index.todos.totalOpenCount, 2)
    }

    @MainActor
    func testLinkedChecklistCheckedSyncAcrossActiveAndArchivedReferrers() throws {
        let store = try makeTempStore()
        store.edit("hello.md", text: "# Hello\n")
        store.edit("path1.md", text: "# Path 1\n\n- [ ] [[/hello]]\n- [ ] Buy milk\n")
        store.edit("path2.md", text: "# Path 2\n\n- [ ] [[/hello]]\n")
        store.edit("archived-ref.md", text: "---\narchived: true\n---\n\n# Archived\n\n- [ ] [[/hello]]\n")

        let path1Group = try XCTUnwrap(store.index.todos.groups.first(where: { $0.pagePath == "path1.md" }))
        let helloItem = try XCTUnwrap(path1Group.items.first(where: {
            store.index.checklistLinkedNote($0.linkTarget, from: "path1.md")?.path == "hello.md"
        }))
        let toggleEdit = try XCTUnwrap(store.editTodoBranch(
            helloItem,
            action: .toggle,
            expectedSource: store.text(for: "path1.md")
        ))
        XCTAssertEqual(toggleEdit.path, "hello.md")
        XCTAssertEqual(readCheckedProperty(markdown: store.text(for: "hello.md")), true)
        XCTAssertTrue(store.text(for: "path1.md").contains("- [x] [[/hello]]"))
        XCTAssertTrue(store.text(for: "path1.md").contains("- [ ] Buy milk"))
        XCTAssertTrue(store.text(for: "path2.md").contains("- [x] [[/hello]]"))
        XCTAssertTrue(store.text(for: "archived-ref.md").contains("- [x] [[/hello]]"))

        // Reopen via direct undo on /hello -> fans out back to [ ] across all referrers.
        XCTAssertTrue(store.undoTodoBranch(toggleEdit))
        XCTAssertTrue(store.text(for: "path1.md").contains("- [ ] [[/hello]]"))
        XCTAssertTrue(store.text(for: "path2.md").contains("- [ ] [[/hello]]"))
        XCTAssertTrue(store.text(for: "archived-ref.md").contains("- [ ] [[/hello]]"))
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
            sort: .todoPageName,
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
            sort: .todoPageName,
            scope: .home,
            sessionCompletedIDs: [pickPaintID],
            includeHiddenCompleted: true
        )
        XCTAssertEqual(expandedOutline.hiddenCompletedCount, 2)
        XCTAssertEqual(Set(expandedOutline.hiddenCompletedRows.map(\.item.displayText)), Set(["Check permit", "Old done task"]))

        // Section with 0 open items stays visible if one of its items is in sessionCompletedIDs
        let recentOnlySectionOutline = index.todoOutline(
            sort: .todoPageName,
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
            sort: .todoPageName,
            scope: childScope,
            includeHiddenCompleted: true
        )
        XCTAssertEqual(childOutline.sections.map(\.page.pagePath), ["projects/research.md"])
        XCTAssertEqual(childOutline.sections.first?.rows.map(\.item.displayText), ["Compare roofs"])
        XCTAssertEqual(childOutline.hiddenCompletedCount, 1)
        XCTAssertEqual(childOutline.hiddenCompletedRows.map(\.item.displayText), ["Check permit"])
    }

    func testTitleLessRelativeLinkDisplaysChildH1TitleAndAvoidsDuplicateAutoAppend() throws {
        let parentMD = """
        # Groceries

        ## Things to buy
        - [ ] [groceries/olive-oil.md]
        """
        let childMD = """
        ---
        short-description: Bulk order from Greece
        ---

        # Extra Virgin Olive Oil

        Cold-pressed Kalamata oil.
        """
        let files = [
            "groceries.md": parentMD,
            "groceries/olive-oil.md": childMD,
        ]
        let index = WorkspaceIndex.build(
            paths: files.keys.sorted(),
            textForPath: { files[$0] ?? "" },
            modifiedAtForPath: { _ in .distantPast }
        )
        let outline = index.todoOutline(sort: .todoPageName, scope: .home)
        let row = try XCTUnwrap(outline.sections.first?.rows.first)
        XCTAssertEqual(row.linkedNote?.path, "groceries/olive-oil.md")
        XCTAssertEqual(row.displayTitle, "Extra Virgin Olive Oil")

        let linked = MarkdownBlocks.extractLinkedWorkspacePaths(from: parentMD, sourcePath: "groceries.md")
        XCTAssertTrue(linked.contains("groceries/olive-oil.md"))
    }

    @MainActor
    func testTodosViewSwitchPerformanceOn600NoteWorkspace() throws {
        let store = try makeTempStore()
        let sync = WorkspaceSyncCoordinator(store: store, sharingEnabled: false)
        let now = makeDate(2026, 12, 14)

        // Populate 600 notes: 250 with checklists (1,250 open + 500 completed) and 350 prose notes.
        var files: [String: String] = [:]
        var dates: [String: Date] = [:]
        for i in 0..<600 {
            let folder = "projects/area-\(i % 12)"
            let path = "\(folder)/note-\(String(format: "%03d", i)).md"
            dates[path] = now.addingTimeInterval(-Double(i) * 3600)
            if i < 250 {
                let hasFrontmatter = (i % 2 == 0)
                let fm = hasFrontmatter
                    ? "---\ndue: 2026-12-\(String(format: "%02d", (i % 20) + 10))\nicon: \"📌\"\n---\n"
                    : ""
                let tagSuffix = (i % 5 == 0) ? " #urgent" : ""
                files[path] = """
                \(fm)# Project Note \(i)

                Overview paragraph for note \(i).

                - [ ] Primary task 1 for note \(i)\(tagSuffix)
                  - [ ] Nested subtask 1a for note \(i)
                - [ ] Primary task 2 for note \(i)
                - [ ] Primary task 3 for note \(i)
                - [ ] Primary task 4 for note \(i)
                - [x] Completed task A for note \(i)
                - [x] Completed task B for note \(i)
                """
            } else {
                files[path] = """
                # Reference Note \(i)

                Some prose content without checklist items for note \(i).
                """
            }
        }
        for (path, text) in files {
            try store.notes.saveNote(path: path, markdown: text)
        }
        try store.reload()

        let todosViewDef = try XCTUnwrap(WorkspaceView.defaultHouseholdViews.first { $0.viewAs == .todos })
        let evalStart = CFAbsoluteTimeGetCurrent()
        let evaluation = store.evaluateView(todosViewDef)
        let evalMs = (CFAbsoluteTimeGetCurrent() - evalStart) * 1000
        let allowedIDs = Set(evaluation.todoGroups.flatMap { $0.allItems }.map { $0.id })

        let outlineStart = CFAbsoluteTimeGetCurrent()
        let outline = store.index.todoOutline(
            sort: .todoMostRecent,
            scope: .home,
            allowedItemIDs: allowedIDs
        )
        let outlineMs = (CFAbsoluteTimeGetCurrent() - outlineStart) * 1000

        XCTAssertEqual(outline.sections.count, 250)
        XCTAssertEqual(outline.openCount, 1250)

        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 900, height: 800))
        // Warm up UIWindow + SwiftUI List hosting once so we don't measure one-time framework/AX init.
        let warmupHost = UIHostingController(rootView: List { Text("Warmup") }.listStyle(.plain))
        window.rootViewController = warmupHost
        window.makeKeyAndVisible()
        warmupHost.view.frame = window.bounds
        warmupHost.view.setNeedsLayout()
        warmupHost.view.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))

        let view = TodosView(
            store: store,
            sync: sync,
            activeScope: .home,
            onOpenPage: { _ in },
            onJumpToNotes: {},
            customTitle: "Todos",
            allowedItemIDs: allowedIDs,
            initialSort: .todoMostRecent,
            todoLayout: .nested
        )
        let mountStart = CFAbsoluteTimeGetCurrent()
        let host = UIHostingController(rootView: view)
        window.rootViewController = host
        host.view.frame = window.bounds
        let layoutStart = CFAbsoluteTimeGetCurrent()
        host.view.setNeedsLayout()
        host.view.layoutIfNeeded()
        let layoutMs = (CFAbsoluteTimeGetCurrent() - layoutStart) * 1000
        let totalMountMs = (CFAbsoluteTimeGetCurrent() - mountStart) * 1000

        let runloopStart = CFAbsoluteTimeGetCurrent()
        RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        let runloopExtraMs = (CFAbsoluteTimeGetCurrent() - runloopStart) * 1000 - 10.0

        // Measure bare List floor with 1,500 rows for comparison.
        let floorStart = CFAbsoluteTimeGetCurrent()
        let floorHost = UIHostingController(rootView: List { ForEach(0..<1500, id: \.self) { Text("\($0)") } }.listStyle(.plain))
        window.rootViewController = floorHost
        floorHost.view.frame = window.bounds
        floorHost.view.setNeedsLayout()
        floorHost.view.layoutIfNeeded()
        let floorMs = (CFAbsoluteTimeGetCurrent() - floorStart) * 1000

        print(String(
            format: "[TodosPerf] evaluate=%.1fms outline=%.1fms mount=%.1fms layout=%.1fms runloopExtra=%.1fms listFloor1500=%.1fms sections=%d open=%d",
            evalMs, outlineMs, totalMountMs, layoutMs, runloopExtraMs, floorMs, outline.sections.count, outline.openCount
        ))
        // Guard against regressing to eager per-row evaluation across all 1,250 rows.
        XCTAssertLessThan(totalMountMs, 1000.0, "TodosView mount+layout should stay lazy and fast on a 600-note workspace")
        XCTAssertLessThan(runloopExtraMs, 250.0, "TodosView post-layout runloop work should not eagerly materialize off-screen rows")
        window.isHidden = true
        window.rootViewController = nil
    }

    @MainActor
    func testTodoRowContentAndRenamePreserveInlineMarkdownLinks() throws {
        let store = try makeTempStore()
        store.edit("child.md", text: "# Child Note\n")
        let source = """
        # Tasks

        - [ ] [Old](child.md)
        - [ ] [Audit](/projects/mosaico/audit/foo) — P0
        - [ ] [Docs](https://example.com)
        - [ ] [[missing|Missing Alias]]
        """
        store.edit("tasks.md", text: source)

        let outline = store.index.todoOutline(sort: .todoPageName)
        let rows = try XCTUnwrap(outline.sections.first { $0.page.pagePath == "tasks.md" }?.rows)
        XCTAssertEqual(rows.count, 4)

        XCTAssertEqual(rows[0].item.rawContent, "[Old](child.md)")
        XCTAssertEqual(rows[0].content, .linkedNoteTitle("Child Note"))

        XCTAssertEqual(rows[1].item.rawContent, "[Audit](/projects/mosaico/audit/foo) — P0")
        XCTAssertEqual(rows[1].content, .inlineMarkdown("[Audit](/projects/mosaico/audit/foo) — P0"))

        XCTAssertEqual(rows[2].item.rawContent, "[Docs](https://example.com)")
        XCTAssertEqual(rows[2].content, .inlineMarkdown("[Docs](https://example.com)"))

        XCTAssertEqual(rows[3].item.rawContent, "[[missing|Missing Alias]]")
        XCTAssertEqual(rows[3].content, .inlineMarkdown("[[missing|Missing Alias]]"))

        let renamedInline = store.editTodoBranch(
            rows[1].item,
            action: .rename("[Audit](/projects/mosaico/audit/foo) — P1"),
            expectedSource: store.text(for: "tasks.md")
        )
        XCTAssertNotNil(renamedInline)
        XCTAssertTrue(store.text(for: "tasks.md").contains("- [ ] [Audit](/projects/mosaico/audit/foo) — P1"))

        let currentDocs = try XCTUnwrap(
            store.index.todos.sourceGroups
                .first { $0.pagePath == "tasks.md" }?
                .items
                .first { $0.rawContent == "[Docs](https://example.com)" }
        )
        let renamedExternal = store.editTodoBranch(
            currentDocs,
            action: .rename("[New Docs](https://example.com) — check"),
            expectedSource: store.text(for: "tasks.md")
        )
        XCTAssertNotNil(renamedExternal)
        let updatedText = store.text(for: "tasks.md")
        XCTAssertTrue(updatedText.contains("- [ ] [New Docs](https://example.com) — check"))
        XCTAssertFalse(updatedText.contains("[[New Docs]("))
    }

    func testMarkdownBlocksAndChecklistCodecAgreeOnSingleLinks() throws {
        // Balanced parentheses in href are parsed identically by both layers
        let parenLine = "[Spec](docs/spec (v2).md)"
        let blockParen = MarkdownBlocks.parseItemLink(parenLine)
        let codecParen = try XCTUnwrap(SegmentedDocumentCodec.parseChecklistLine("- [ ] " + parenLine))
        XCTAssertEqual(blockParen.target, "docs/spec (v2).md")
        XCTAssertEqual(codecParen.linkTarget, "docs/spec (v2).md")

        // Multi-link prose is rejected as a single whole-item link by both layers
        let multiLine = "[A](a.md) and [B](b.md)"
        XCTAssertNil(MarkdownBlocks.parseItemLink(multiLine).target)
        XCTAssertNil(SegmentedDocumentCodec.parseChecklistLine("- [ ] " + multiLine)?.linkTarget)

        // Household member mentions are never treated as note link targets by either layer
        let memberLine = "[@Pablo](household-member:abc-123)"
        XCTAssertNil(MarkdownBlocks.parseItemLink(memberLine).target)
        XCTAssertNil(SegmentedDocumentCodec.parseChecklistLine("- [ ] " + memberLine)?.linkTarget)

        // Malformed or colon-bearing wikilinks are rejected by both layers and round-trip verbatim
        for invalid in ["[[   ]]", "[[foo:bar]]", "[[a]b]]", "[[https://example.com]]"] {
            XCTAssertNil(MarkdownBlocks.parseItemLink(invalid).target, "Expected nil for \(invalid)")
            let parsed = try XCTUnwrap(SegmentedDocumentCodec.parseChecklistLine("- [ ] " + invalid))
            XCTAssertNil(parsed.linkTarget, "Expected nil linkTarget for \(invalid)")
            XCTAssertEqual(parsed.toMarkdownLine(), "- [ ] " + invalid)
        }
    }
}
