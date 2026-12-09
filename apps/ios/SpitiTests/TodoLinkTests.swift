import XCTest
@testable import Spiti

final class TodoLinkTests: XCTestCase {
    func testParsesUnfilteredAndLabeledTodoLinks() {
        let body = "Quick jump: [[todo:|Open TODO view]] and bare [[todo:]]."
        let spans = TodoLinkParser.spans(in: body)
        XCTAssertEqual(spans.count, 2)

        XCTAssertEqual(spans[0].displayLabel, "Open TODO view")
        XCTAssertEqual(spans[0].launch.resolvedTitle, "Open TODO view")
        XCTAssertFalse(spans[0].launch.initialFilter.hasAnyFilter)
        XCTAssertNotNil(spans[0].labelRange)

        XCTAssertEqual(spans[1].displayLabel, "Todos")
        XCTAssertEqual(spans[1].launch.resolvedTitle, "Todos")
        XCTAssertFalse(spans[1].launch.initialFilter.hasAnyFilter)
        XCTAssertNil(spans[1].labelRange)
    }

    func testParsesParameterizedPathAndFrontmatterPropertyLink() {
        let body = "See [[todo:path=^/projects/project1,status=blocked|Blocked TODO items]] for details."
        let spans = TodoLinkParser.spans(in: body)
        XCTAssertEqual(spans.count, 1)

        let launch = spans[0].launch
        XCTAssertEqual(launch.resolvedTitle, "Blocked TODO items")
        XCTAssertEqual(launch.initialFilter.pathPattern?.rawPattern, "^/projects/project1")
        XCTAssertEqual(launch.initialFilter.propertyFilters.count, 1)
        XCTAssertEqual(launch.initialFilter.propertyFilters[0].normalizedKey, "status")
        XCTAssertEqual(launch.initialFilter.propertyFilters[0].value, "blocked")
        XCTAssertEqual(launch.initialFilter.activeFacetCount, 2)
    }

    func testParsesAllStandardFiltersAndSort() {
        let body = "[[todo:tag=#Urgent,due=week,person=mine,scope=notes,q=permit,sort=due|Urgent Permits]]"
        let spans = TodoLinkParser.spans(in: body)
        XCTAssertEqual(spans.count, 1)

        let launch = spans[0].launch
        XCTAssertEqual(launch.initialFilter.selectedTag, "urgent")
        XCTAssertEqual(launch.initialFilter.due, .dueThisWeek)
        XCTAssertEqual(launch.pendingPersonQuery, "mine")
        XCTAssertEqual(launch.initialFilter.scope, .notesOnly)
        XCTAssertEqual(launch.initialFilter.searchQuery, "permit")
        XCTAssertEqual(launch.initialSort, .dueDate)

        XCTAssertEqual(
            TodoLinkParser.parseLaunch(rawQuery: "scope=contacts", label: nil).initialFilter.scope,
            .contactsOnly
        )
        XCTAssertEqual(
            TodoLinkParser.parseLaunch(rawQuery: "scope=crm", label: nil).initialFilter.scope,
            .folder("crm")
        )
    }

    func testURLRoundTripPreservesQueryAndLabel() throws {
        let url = try XCTUnwrap(TodoLinkParser.makeURL(
            rawQuery: "path=^/projects/project1,status=blocked",
            label: "Blocked TODO items"
        ))
        let launch = try XCTUnwrap(TodoLinkParser.parseURL(url))
        XCTAssertEqual(launch.resolvedTitle, "Blocked TODO items")
        XCTAssertEqual(launch.initialFilter.pathPattern?.rawPattern, "^/projects/project1")
        XCTAssertEqual(launch.initialFilter.propertyFilters.first?.normalizedKey, "status")
        XCTAssertEqual(launch.initialFilter.propertyFilters.first?.value, "blocked")
    }

    func testPathPatternMatchesWithOrWithoutLeadingSlashAndHandlesInvalidRegex() throws {
        let anchored = try XCTUnwrap(TodoPathPatternFilter("^/projects/project1"))
        XCTAssertFalse(anchored.usesFallbackPrefix)
        XCTAssertTrue(anchored.matches("projects/project1.md"))
        XCTAssertTrue(anchored.matches("projects/project1/sub.md"))
        XCTAssertFalse(anchored.matches("archive/projects/project1.md"))
        XCTAssertFalse(anchored.matches("projects/project2.md"))

        let invalid = try XCTUnwrap(TodoPathPatternFilter("[unclosed"))
        XCTAssertTrue(invalid.usesFallbackPrefix)
        XCTAssertFalse(invalid.matches("projects/project1.md"))
    }

    func testExcludesCodeSpansWhenExcludedRangesProvided() {
        let body = "Example `[[todo:|Literal]]` and real [[todo:|Real]]."
        let doc = NoteMarkdown(body)
        let spans = TodoLinkParser.spans(in: body, excluding: doc.codeSpans.map(\.range))
        XCTAssertEqual(spans.count, 1)
        XCTAssertEqual(spans[0].displayLabel, "Real")
    }

    func testTodosSnapshotFiltersByPathPatternAndFrontmatterProperty() {
        let texts: [String: String] = [
            "projects/project1.md": "---\nstatus: \"blocked\"\n---\n# Project 1\n- [ ] Waiting on permit",
            "projects/project1/sub.md": "---\nstatus: \"active\"\n---\n# Sub\n- [ ] Order tiles",
            "projects/project2.md": "---\nstatus: \"blocked\"\n---\n# Project 2\n- [ ] Waiting on quote",
        ]
        let index = WorkspaceIndex.build(
            paths: Array(texts.keys),
            textForPath: { texts[$0] ?? "" },
            modifiedAtForPath: { _ in Date() }
        )

        let launch = TodoLinkParser.parseLaunch(
            rawQuery: "path=^/projects/project1,status=blocked",
            label: "Blocked TODO items"
        )
        let groups = index.todos.filteredAndSorted(filter: launch.initialFilter, sort: .mostRecent)
        XCTAssertEqual(groups.map(\.pagePath), ["projects/project1.md"])
        XCTAssertEqual(groups.first?.items.map(\.displayText), ["Waiting on permit"])
    }
}
