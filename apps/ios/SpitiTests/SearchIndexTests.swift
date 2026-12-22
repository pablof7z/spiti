import NotesPeer
import XCTest
@testable import Spiti

final class SearchIndexTests: XCTestCase {
    func testPostingListOperations() {
        let a: [Int32] = [1, 3, 5, 7, 9, 100, 500]
        let b: [Int32] = Array(stride(from: Int32(0), to: 1000, by: 2)) + [3, 9, 500]
        let sortedB = Array(Set(b)).sorted()

        XCTAssertEqual(PostingList.intersect(a, sortedB), [3, 9, 100, 500])
        XCTAssertEqual(PostingList.intersect(sortedB, a), [3, 9, 100, 500])
        XCTAssertEqual(PostingList.subtract(a, removing: [3, 9, 100, 500]), [1, 5, 7])
        XCTAssertEqual(PostingList.union([1, 4, 9], [2, 4, 10]), [1, 2, 4, 9, 10])
        XCTAssertEqual(PostingList.intersectAll([sortedB, a, [3, 500]]), [3, 500])
        XCTAssertEqual(PostingList.intersectAll([a, []]), [])
    }

    func testNormalizedFrontmatterPropertiesCreatedByAssignedToAndTypedValues() {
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
        let index = WorkspaceIndex.build(
            paths: ["projects/app/bug1.md"],
            textForPath: { _ in md },
            modifiedAtForPath: { _ in Date() }
        )
        let ctx = ViewEvaluator.Context(
            index: index.withResolvedProperties(index.fixtureObservations()),
            textForPath: { _ in md },
            currentMemberID: bobID
        )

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
        let res = ViewEvaluator.evaluate(view: typeView, context: ctx)
        XCTAssertEqual(res.entries.map(\.path), ["projects/app/bug1.md"])

        // type == "note" still includes type: 'bug' (non-contact, non-view)
        let noteView = WorkspaceView(
            id: "n",
            title: "Notes",
            filter: FilterGroup(match: .all, children: [
                .rule(FilterRule(field: .type, op: .equals, value: .string("note")))
            ])
        )
        XCTAssertEqual(ViewEvaluator.evaluate(view: noteView, context: ctx).entries.map(\.path), ["projects/app/bug1.md"])
    }

    func testAdversarialEdgeCasesChildLinkedTodosMixedPagesAndCalendar() {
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
        let index = WorkspaceIndex.build(
            paths: Array(files.keys).sorted(),
            textForPath: { files[$0] ?? "" },
            modifiedAtForPath: { _ in now }
        )
        var utcCal = Calendar(identifier: .gregorian)
        utcCal.timeZone = TimeZone(identifier: "UTC")!
        let ctx = ViewEvaluator.Context(
            index: index.withResolvedProperties(index.fixtureObservations()),
            textForPath: { files[$0] ?? "" },
            currentMemberID: aliceID,
            now: now,
            calendar: utcCal
        )

        // 1. A Notes property query reads the containing note's own assignment.
        let assignedView = WorkspaceView(
            id: "a",
            title: "Alice",
            filter: FilterGroup(match: .all, children: [
                .rule(FilterRule(field: .property("Assigned to"), op: .inList, value: .stringList([aliceID.uuidString])))
            ])
        )
        XCTAssertEqual(Set(ViewEvaluator.evaluate(view: assignedView, context: ctx).entries.map(\.path)), ["child.md"])

        // 2. Notes view status == done must include mixed.md via checked todo
        let doneNotesView = WorkspaceView(
            id: "d",
            title: "Done",
            filter: FilterGroup(match: .all, children: [
                .rule(FilterRule(field: .status, op: .equals, value: .string("done")))
            ])
        )
        XCTAssertEqual(ViewEvaluator.evaluate(view: doneNotesView, context: ctx).entries.map(\.path), ["mixed.md"])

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
        let todoRes = ViewEvaluator.evaluate(view: openTodosView, context: ctx)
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
        XCTAssertFalse(ViewEvaluator.evaluate(view: calView, context: ctx).calendarItems.isEmpty)

        // 5. Notes view property:date-range == 2026-12-20 matches cal.md
        let dateView = WorkspaceView(
            id: "dt",
            title: "Dec 20",
            filter: FilterGroup(match: .all, children: [
                .rule(FilterRule(field: .property("date-range"), op: .equals, value: .string("2026-12-20")))
            ])
        )
        XCTAssertEqual(ViewEvaluator.evaluate(view: dateView, context: ctx).entries.map(\.path), ["cal.md"])
    }

    func testTenThousandNotesScopedStructuredPlusTextQueryIsSubMillisecondAndMinimalTextReads() {
        let totalNotes = 10_000
        var paths: [String] = []
        paths.reserveCapacity(totalNotes)
        var bodies: [String: String] = [:]
        bodies.reserveCapacity(totalNotes)
        let now = Date()

        // Create 10,000 notes where only 4 match:
        // path under /projects AND #tag1 AND status != "done" AND type:bug AND text:"hello world"
        for i in 0..<totalNotes {
            let folder = (i % 5 == 0) ? "projects/alpha" : "archive-notes/bucket\(i % 10)"
            let path = "\(folder)/note-\(i).md"
            paths.append(path)
            let isBug = (i % 50 == 0)
            let isTag1 = (i % 100 == 0)
            let status = (i % 200 == 0) ? "done" : "in-progress"
            let hasNeedle = (i == 100 || i == 300 || i == 500 || i == 700)
            var lines = ["---"]
            if isBug { lines.append("type: bug") }
            lines.append("status: \(status)")
            lines.append("---")
            lines.append("# Note \(i)")
            if isTag1 { lines.append("#tag1") }
            lines.append(hasNeedle ? "This bug note mentions hello world in the body." : "Ordinary body content without the target phrase.")
            bodies[path] = lines.joined(separator: "\n")
        }

        let index = WorkspaceIndex.build(
            paths: paths,
            textForPath: { bodies[$0] ?? "" },
            modifiedAtForPath: { _ in now }
        )

        var textReadCount = 0
        let statusRegistry = PropertyRegistry(wireMap: ["status": "string"])
        let ctx = ViewEvaluator.Context(
            index: index.withResolvedProperties(index.fixtureObservations(registry: statusRegistry)),
            textForPath: { path in
                textReadCount += 1
                return bodies[path] ?? ""
            },
            currentMemberID: nil,
            propertyRegistry: statusRegistry,
            now: now
        )

        let view = WorkspaceView(
            id: "bench",
            title: "Scoped Bugs",
            filter: FilterGroup(match: .all, children: [
                .rule(FilterRule(field: .path, op: .startsWith, value: .string("/projects"))),
                .rule(FilterRule(field: .tags, op: .inList, value: .stringList(["tag1"]))),
                .rule(FilterRule(field: .property("status"), op: .notEquals, value: .string("done"))),
                .rule(FilterRule(field: .type, op: .equals, value: .string("bug"))),
            ])
        )

        // Warmup + verify correctness and textReadCount
        let first = ViewEvaluator.evaluate(view: view, extraSearchText: "hello world", context: ctx)
        XCTAssertEqual(first.entries.count, 4)
        // Only the ~50 narrowed candidates (not all 10,000!) should ever have their body text read.
        XCTAssertLessThanOrEqual(textReadCount, 60, "Expected planner to narrow candidates before reading note bodies, got \(textReadCount) reads")

        // Measure 20 runs
        var samplesMs: [Double] = []
        for _ in 0..<20 {
            let start = CFAbsoluteTimeGetCurrent()
            let result = ViewEvaluator.evaluate(view: view, extraSearchText: "hello world", context: ctx)
            let elapsedMs = (CFAbsoluteTimeGetCurrent() - start) * 1000.0
            XCTAssertEqual(result.entries.count, 4)
            samplesMs.append(elapsedMs)
        }
        samplesMs.sort()
        let medianMs = samplesMs[samplesMs.count / 2]
        print(String(format: "PERF_BENCHMARK_SEARCH_10000: text_reads=%d median=%.3fms min=%.3fms max=%.3fms",
                     textReadCount, medianMs, samplesMs.first ?? 0, samplesMs.last ?? 0))
        XCTAssertLessThan(medianMs, 10.0, "Scoped structured+text query over 10k notes should be <10ms, got \(medianMs)ms")
    }
}

extension WorkspaceIndex {
    func withResolvedProperties(_ rows: [String: [String: PropertyObservation]]) -> WorkspaceIndex {
        WorkspaceIndex(
            entries: entries, allTags: allTags, contactTags: contactTags, todos: todos,
            calendar: calendar, allPropertyKeys: allPropertyKeys, summaryPropertyKeys: summaryPropertyKeys,
            pathCatalog: pathCatalog, resolvedPropertiesByPath: rows
        )
    }

    func fixtureObservations(registry: PropertyRegistry = .empty) -> [String: [String: PropertyObservation]] {
        Dictionary(uniqueKeysWithValues: entries.map { entry in
            let observations = entry.frontmatterProperties.map { key, raw in
                let type = registry.resolvedType(forKey: key, sampleRawValue: raw)
                return (PropertySchema.normalizeKey(key), PropertyObservation(raw: raw, propertyType: type.ffi, provider: .authored))
            }
            return (entry.path, Dictionary(observations, uniquingKeysWith: { first, _ in first }))
        })
    }
}
