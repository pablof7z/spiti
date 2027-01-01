import NotesPeer
@testable import SpitiPlatform
@testable import SpitiMarkdown
@testable import SpitiDesignSystem
import XCTest
@testable import Spiti
@testable import SpitiCore

final class SearchIndexTests: XCTestCase {
    func testNormalizedFrontmatterPropertiesCreatedByAssignedToAndTypedValues() throws {
        let aliceID = UUID()
        let bobID = UUID()
        let md = """
        ---
        type: 'bug'
        priority: 1
        Created by: "[@Alice](household-member:\(aliceID.uuidString))"
        Assigned to: "[@Bob](household-member:\(bobID.uuidString))"
        created_at: 2026-12-10T10:00:00Z
        status: open
        ---
        # Crash on launch
        #tag1
        hello world
        """
        let opts = ViewEngineBridge.EvalOptions(currentMemberIDOverride: bobID)

        try ViewEngineTestHelper.withNotes(files: ["projects/app/bug1.md": md]) { notes in
            // Single-quoted type: 'bug' matches both .type and .property("type")
            let typeView = WorkspaceView(
                id: "t",
                title: "Bugs",
                filter: FilterGroup(match: .all, children: [
                    .rule(FilterRule(field: .type, op: .equals, value: .string("bug"))),
                    .rule(FilterRule(field: .property("priority"), op: .equals, value: .string("1"))),
                    .rule(FilterRule(field: .property("Assigned to"), op: .inList, value: .stringList([bobID.uuidString]))),
                    .rule(FilterRule(field: .property("status"), op: .equals, value: .string("open"))),
                ])
            )
            let res = ViewEngineBridge.evaluateView(notes: notes, view: typeView, options: opts)
            XCTAssertEqual(res.entries.map(\.path), ["projects/app/bug1.md"])

            // type == "note" still includes type: 'bug' (non-contact, non-view)
            let noteView = WorkspaceView(
                id: "n",
                title: "Notes",
                filter: FilterGroup(match: .all, children: [
                    .rule(FilterRule(field: .type, op: .equals, value: .string("note")))
                ])
            )
            XCTAssertEqual(ViewEngineBridge.evaluateView(notes: notes, view: noteView, options: opts).entries.map(\.path), ["projects/app/bug1.md"])
        }
    }

    func testAdversarialEdgeCasesChildLinkedTodosMixedPagesAndCalendar() throws {
        let aliceID = UUID()
        let files: [String: String] = [
            "child.md": """
            ---
            Assigned to: "[@Alice](household-member:\(aliceID.uuidString))"
            ---
            # Child Task
            """,
            "parent.md": """
            # Parent
            - [ ] [Child Task](child.md)
            """,
            "mixed.md": """
            # Mixed Todos
            - [ ] Open item #work
            - [x] Done item #work
            """,
            "cal.md": """
            ---
            due: 2026-12-20
            date-range: 2026-12-20 to 2026-12-22
            ---
            # Trip
            - [ ] Pack bags
            """,
        ]
        let now = ISO8601DateFormatter().date(from: "2026-12-16T12:00:00Z")!
        let opts = ViewEngineBridge.EvalOptions(
            currentMemberIDOverride: aliceID,
            timeZone: TimeZone(identifier: "UTC"),
            now: now
        )

        try ViewEngineTestHelper.withNotes(files: files) { notes in
            // 1. A Notes property query reads the containing note's own assignment.
            let assignedView = WorkspaceView(
                id: "a",
                title: "Alice",
                filter: FilterGroup(match: .all, children: [
                    .rule(FilterRule(field: .property("Assigned to"), op: .inList, value: .stringList([aliceID.uuidString])))
                ])
            )
            XCTAssertEqual(Set(ViewEngineBridge.evaluateView(notes: notes, view: assignedView, options: opts).entries.map(\.path)), ["child.md"])

            // 2. Notes view status == done must include mixed.md via checked todo
            let doneNotesView = WorkspaceView(
                id: "d",
                title: "Done",
                filter: FilterGroup(match: .all, children: [
                    .rule(FilterRule(field: .status, op: .equals, value: .string("done")))
                ])
            )
            XCTAssertEqual(ViewEngineBridge.evaluateView(notes: notes, view: doneNotesView, options: opts).entries.map(\.path), ["mixed.md"])

            // 3. Default Todos view (type == todo AND status != done) must keep mixed.md's open item
            let openTodosView = WorkspaceView(
                id: "t",
                title: "Open Todos",
                filter: FilterGroup(match: .all, children: [
                    .rule(FilterRule(field: .type, op: .equals, value: .string("todo"))),
                    .rule(FilterRule(field: .status, op: .notEquals, value: .string("done"))),
                ]),
                viewAs: .todos
            )
            let todoRes = ViewEngineBridge.evaluateView(notes: notes, view: openTodosView, options: opts)
            XCTAssertTrue(todoRes.todoGroups.contains(where: { $0.pagePath == "mixed.md" && $0.items.count == 1 && $0.items[0].displayText.contains("Open item") }))

            // 4. Calendar view status isEmpty && type != todo must match cal.md
            let calView = WorkspaceView(
                id: "c",
                title: "Cal",
                filter: FilterGroup(match: .all, children: [
                    .rule(FilterRule(field: .status, op: .isEmpty, value: .none)),
                    .rule(FilterRule(field: .type, op: .notEquals, value: .string("todo"))),
                ]),
                viewAs: .calendar
            )
            XCTAssertFalse(ViewEngineBridge.evaluateView(notes: notes, view: calView, options: opts).calendarItems.isEmpty)

            // 5. Notes view property:date-range == 2026-12-20 matches cal.md
            let dateView = WorkspaceView(
                id: "dt",
                title: "Dec 20",
                filter: FilterGroup(match: .all, children: [
                    .rule(FilterRule(field: .property("date-range"), op: .equals, value: .string("2026-12-20")))
                ])
            )
            XCTAssertEqual(ViewEngineBridge.evaluateView(notes: notes, view: dateView, options: opts).entries.map(\.path), ["cal.md"])
        }
    }
}
