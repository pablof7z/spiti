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
            "contacts/alice.md": "---\ntype: contact\nphone: \"555-0100\"\npinned: true\n---\n# Alice\nPlumber",
            "people/bob.md": "---\ntype: contact\nphone: \"555-0101\"\n---\n# Bob\nElectrician",
            "crm/not-contact.md": "# CRM Folder Note\nNo contact type",
        ]
        let dates: [String: Date] = [
            "README.md": now,
            "people/bob.md": now.addingTimeInterval(-10),
            "projects/project1/sub.md": now.addingTimeInterval(-20),
            "groceries.md": now.addingTimeInterval(-30),
            "projects/project1.md": now.addingTimeInterval(-40),
            "contacts/alice.md": now.addingTimeInterval(-50),
            "crm/not-contact.md": now.addingTimeInterval(-60),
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
        XCTAssertEqual(pinnedEntries.map(\.path), ["contacts/alice.md", "groceries.md"])

        // Recent excludes hosting page (README.md), excludes contacts by default (while keeping non-contact notes under crm/),
        // and excludes pinned because pinned widget is on same page
        let recentEntries = EmbeddedWidgetEvaluator.entries(
            for: blocks[1],
            in: index,
            hostingPath: "README.md",
            documentHasPinnedWidget: true,
            now: now
        )
        XCTAssertEqual(recentEntries.map(\.path), ["projects/project1/sub.md", "projects/project1.md", "crm/not-contact.md"])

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

    func testRecentWidgetSupportsCheckboxesPathFilterAndGroupingByPageOrPerson() throws {
        let now = Date()
        let alexID = UUID(uuidString: "11111111-1111-1111-1111-111111111111")!
        let marinaID = UUID(uuidString: "22222222-2222-2222-2222-222222222222")!
        let alex = HouseholdMember(id: alexID, name: "Alex", detail: nil, active: true)
        let marina = HouseholdMember(id: marinaID, name: "Marina", detail: nil, active: true)
        let roster = HouseholdRoster(currentMemberID: alexID, members: [alex, marina])

        let files: [String: String] = [
            "projects/kitchen.md": """
            ---
            "Assigned to": "\(alex.reference(in: roster))"
            ---
            # Kitchen
            - [ ] Order tiles #home
            - [ ] Confirm grout #errands
            """,
            "projects/garden.md": """
            ---
            "Assigned to": "\(marina.reference(in: roster))"
            ---
            # Garden
            - [ ] Plant basil #garden
            """,
            "other.md": """
            # Other
            - [ ] Ignore outside path
            """,
        ]
        let times: [String: Date] = [
            "projects/kitchen.md": now.addingTimeInterval(-60),
            "projects/garden.md": now.addingTimeInterval(-120),
            "other.md": now.addingTimeInterval(-10),
        ]
        let index = WorkspaceIndex.build(
            paths: Array(files.keys),
            textForPath: { files[$0] ?? "" },
            modifiedAtForPath: { times[$0] ?? .distantPast }
        )

        // 1. Checkboxes scoped to ^/projects grouped by person
        let byPersonBlock = EmbeddedWidgetParser.parse("""
        ```recent
        type: checkboxes
        path: ^/projects
        groupBy: person
        limit: 10
        ```
        """)[0]
        XCTAssertEqual(byPersonBlock.config.resolvedItemType, .todos)
        XCTAssertEqual(byPersonBlock.config.resolvedGroupBy, .person)

        let byPersonContent = EmbeddedWidgetEvaluator.content(
            for: byPersonBlock,
            in: index,
            roster: roster,
            hostingPath: "README.md",
            documentHasPinnedWidget: false,
            now: now
        )
        guard case .groupedTodos(let personGroups) = byPersonContent else {
            return XCTFail("Expected groupedTodos")
        }
        XCTAssertEqual(personGroups.map(\.title), ["Alex", "Marina"])
        XCTAssertEqual(personGroups[0].items.map(\.item.displayText), ["Order tiles #home", "Confirm grout #errands"])
        XCTAssertEqual(personGroups[1].items.map(\.item.displayText), ["Plant basil #garden"])

        // 2. Checkboxes grouped by page filtered by tag
        let byPageBlock = EmbeddedWidgetParser.parse("""
        ```recent
        type: todos
        path: ^/projects
        tags: errands
        groupBy: page
        ```
        """)[0]
        let byPageContent = EmbeddedWidgetEvaluator.content(
            for: byPageBlock,
            in: index,
            roster: roster,
            hostingPath: "README.md",
            documentHasPinnedWidget: false,
            now: now
        )
        guard case .groupedTodos(let pageGroups) = byPageContent else {
            return XCTFail("Expected groupedTodos")
        }
        XCTAssertEqual(pageGroups.map(\.title), ["Kitchen"])
        XCTAssertEqual(pageGroups[0].items.count, 1)

        // 3. Serialization round-trip preserves config cleanly
        let serialized = byPersonBlock.config.serializedMarkdown(kind: .recent)
        let reparsed = EmbeddedWidgetParser.parse(serialized)
        XCTAssertEqual(reparsed.count, 1)
        XCTAssertEqual(reparsed[0].config.resolvedItemType, .todos)
        XCTAssertEqual(reparsed[0].config.resolvedGroupBy, .person)
        XCTAssertEqual(reparsed[0].config.pathPattern, "^/projects")
        XCTAssertEqual(reparsed[0].config.limit, 10)
    }
}
