import XCTest
@testable import Spiti

final class EmbeddedWidgetTests: XCTestCase {
    func testParsesClosedPinnedRecentAndDueWidgets() {
        let body = """
        # Home

        ```pinned
        limit: 5
        ```

        Some notes in between.

        ```recent
        limit: 8
        path: ^/projects/project1
        excludePinned: false
        includeContacts: true
        ```

        ~~~due
        days: 14
        limit: 4
        ~~~
        """

        let blocks = EmbeddedWidgetParser.parse(body)
        XCTAssertEqual(blocks.count, 3)

        XCTAssertEqual(blocks[0].kind, .pinned)
        XCTAssertEqual(blocks[0].config.limit, 5)
        XCTAssertNil(blocks[0].config.pathPattern)

        XCTAssertEqual(blocks[1].kind, .recent)
        XCTAssertEqual(blocks[1].config.limit, 8)
        XCTAssertEqual(blocks[1].config.pathPattern, "^/projects/project1")
        XCTAssertEqual(blocks[1].config.excludePinned, false)
        XCTAssertEqual(blocks[1].config.includeContacts, true)
        XCTAssertFalse(blocks[1].config.hasInvalidPattern)

        XCTAssertEqual(blocks[2].kind, .due)
        XCTAssertEqual(blocks[2].config.days, 14)
        XCTAssertEqual(blocks[2].config.limit, 4)
    }

    func testIgnoresUnclosedAndOrdinaryCodeBlocks() {
        let body = """
        ```swift
        let x = 1
        ```

        ```pinned
        limit: 3
        """

        let blocks = EmbeddedWidgetParser.parse(body)
        XCTAssertTrue(blocks.isEmpty)
        XCTAssertFalse(EmbeddedWidgetParser.containsRecentWidget(in: body))
    }

    func testInvalidRegexFallsBackSafelyWithoutCrashing() {
        let body = """
        ```recent
        path: [unclosed
        ```
        """

        let blocks = EmbeddedWidgetParser.parse(body)
        XCTAssertEqual(blocks.count, 1)
        XCTAssertTrue(blocks[0].config.hasInvalidPattern)
    }

    func testEvaluatorAppliesDefaultsSelfExclusionAndScoping() {
        let now = Date(timeIntervalSince1970: 1_765_100_000)
        let texts: [String: String] = [
            "README.md": "# Home\n\n```pinned\n```\n\n```recent\n```\n",
            "groceries.md": "---\npinned: true\n---\n# Groceries\n- [ ] Milk",
            "projects/project1.md": "# Project 1\nNotes here",
            "projects/project1/sub.md": "---\ndue: 2026-12-09\n---\n# Subtask\nBody",
            "crm/alice.md": "---\nphone: \"555-0100\"\npinned: true\n---\n# Alice\nPlumber",
            "crm/bob.md": "---\nphone: \"555-0101\"\n---\n# Bob\nElectrician",
        ]
        let dates: [String: Date] = [
            "README.md": now,
            "crm/bob.md": now.addingTimeInterval(-10),
            "projects/project1/sub.md": now.addingTimeInterval(-20),
            "groceries.md": now.addingTimeInterval(-30),
            "projects/project1.md": now.addingTimeInterval(-40),
            "crm/alice.md": now.addingTimeInterval(-50),
        ]

        let index = WorkspaceIndex.build(
            paths: Array(texts.keys),
            textForPath: { texts[$0] ?? "" },
            modifiedAtForPath: { dates[$0] ?? .distantPast }
        )

        let blocks = EmbeddedWidgetParser.parse(texts["README.md"]!)
        XCTAssertEqual(blocks.count, 2)

        // Pinned includes pinned contacts by default, sorted alphabetically
        let pinnedEntries = EmbeddedWidgetEvaluator.entries(
            for: blocks[0],
            in: index,
            hostingPath: "README.md",
            documentHasPinnedWidget: true,
            now: now
        )
        XCTAssertEqual(pinnedEntries.map(\.path), ["crm/alice.md", "groceries.md"])

        // Recent excludes hosting page (README.md), excludes CRM by default, and excludes pinned because pinned widget is on same page
        let recentEntries = EmbeddedWidgetEvaluator.entries(
            for: blocks[1],
            in: index,
            hostingPath: "README.md",
            documentHasPinnedWidget: true,
            now: now
        )
        XCTAssertEqual(recentEntries.map(\.path), ["projects/project1/sub.md", "projects/project1.md"])

        // Scoped recent widget with path regex
        let scopedBody = """
        ```recent
        path: ^/projects/project1/
        limit: 1
        ```
        """
        let scopedBlock = EmbeddedWidgetParser.parse(scopedBody)[0]
        let scopedEntries = EmbeddedWidgetEvaluator.entries(
            for: scopedBlock,
            in: index,
            hostingPath: "README.md",
            documentHasPinnedWidget: false,
            now: now
        )
        XCTAssertEqual(scopedEntries.map(\.path), ["projects/project1/sub.md"])
    }
}
