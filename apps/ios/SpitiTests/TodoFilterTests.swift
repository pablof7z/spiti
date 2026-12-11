import XCTest
@testable import Spiti

final class TodoFilterTests: XCTestCase {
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

    func testTodosSnapshotFiltersByPathPatternAndFrontmatterProperty() throws {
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

        let filter = WorkspaceFilterState(
            pathPattern: TodoPathPatternFilter("^/projects/project1"),
            propertyFilters: [try XCTUnwrap(TodoPropertyFilter(key: "status", value: "blocked"))]
        )
        let groups = index.todos.filteredAndSorted(filter: filter, sort: .mostRecent)
        XCTAssertEqual(groups.map(\.pagePath), ["projects/project1.md"])
        XCTAssertEqual(groups.first?.items.map(\.displayText), ["Waiting on permit"])
    }
}
