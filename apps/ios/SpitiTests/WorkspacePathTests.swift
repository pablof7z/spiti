import XCTest
@testable import Spiti

final class WorkspacePathTests: XCTestCase {
    func testNormalizesAndRejectsUnsafePaths() {
        XCTAssertEqual(WorkspacePath.normalize("README.md"), "README.md")
        XCTAssertEqual(WorkspacePath.normalize("/project1/budget.md"), "project1/budget.md")
        XCTAssertNil(WorkspacePath.normalize("../escape.md"))
        XCTAssertNil(WorkspacePath.normalize("a/../b.md"))
        XCTAssertNil(WorkspacePath.normalize(".hidden.md"))
        XCTAssertNil(WorkspacePath.normalize("notes.txt"))
        XCTAssertNil(WorkspacePath.normalize("bad\\path.md"))
    }

    func testOptionACompanionDirectoryAndChildPathProposal() {
        XCTAssertEqual(WorkspacePath.companionDirectory(for: "README.md"), "")
        XCTAssertEqual(WorkspacePath.companionDirectory(for: "trips/README.md"), "trips")
        XCTAssertEqual(WorkspacePath.companionDirectory(for: "project1.md"), "project1")

        // From root README -> flat sibling
        let p1 = WorkspacePath.proposeChildPath(for: "Project 1", from: "README.md", existingPaths: [])
        XCTAssertEqual(p1, "project-1.md")

        // Collision avoidance
        let p1Dup = WorkspacePath.proposeChildPath(for: "Project 1", from: "README.md", existingPaths: ["project-1.md"])
        XCTAssertEqual(p1Dup, "project-1-2.md")

        // From leaf project1.md -> project1/budget.md without moving project1.md!
        let child = WorkspacePath.proposeChildPath(for: "Budget", from: "project1.md", existingPaths: ["project1.md"])
        XCTAssertEqual(child, "project1/budget.md")

        // Exact flow: /README.md `* item1` -> /item1.md -> `* item 1 a` -> /item1/item-1-a.md
        let item1 = WorkspacePath.proposeChildPath(for: "item1", from: "README.md", existingPaths: [])
        XCTAssertEqual(item1, "item1.md")
        let item1a = WorkspacePath.proposeChildPath(for: "item 1 a", from: item1, existingPaths: [item1])
        XCTAssertEqual(item1a, "item1/item-1-a.md")
    }

    func testNavigationChromePathHelpers() {
        XCTAssertEqual(WorkspacePath.fileStem(for: "path1/a/b/c/file.md"), "file")
        XCTAssertEqual(WorkspacePath.parentDirectoryName(for: "path1/a/b/c/file.md"), "c")
        XCTAssertEqual(WorkspacePath.firstPathSegment(for: "path1/a/b/c/file.md"), "path1")

        XCTAssertEqual(WorkspacePath.fileStem(for: "item1/item-1-a.md"), "item-1-a")
        XCTAssertEqual(WorkspacePath.parentDirectoryName(for: "item1/item-1-a.md"), "item1")
        XCTAssertEqual(WorkspacePath.firstPathSegment(for: "item1/item-1-a.md"), "item1")

        XCTAssertEqual(WorkspacePath.fileStem(for: "item1.md"), "item1")
        XCTAssertNil(WorkspacePath.parentDirectoryName(for: "item1.md"))
        XCTAssertNil(WorkspacePath.firstPathSegment(for: "item1.md"))
    }

    func testNavigationTrailFromRoot() {
        let existing: Set<String> = [
            "README.md",
            "something.md",
            "something/child.md",
            "trips/README.md",
            "trips/athens.md",
            "trips/athens/hotels.md",
            "orphan/child.md",
        ]

        XCTAssertEqual(WorkspacePath.navigationTrail(to: "README.md", existingPaths: existing), [])
        XCTAssertEqual(WorkspacePath.navigationTrail(to: "something.md", existingPaths: existing), ["something.md"])
        XCTAssertEqual(
            WorkspacePath.navigationTrail(to: "something/child.md", existingPaths: existing),
            ["something.md", "something/child.md"]
        )
        XCTAssertEqual(
            WorkspacePath.navigationTrail(to: "trips/README.md", existingPaths: existing),
            ["trips/README.md"]
        )
        XCTAssertEqual(
            WorkspacePath.navigationTrail(to: "trips/athens/hotels.md", existingPaths: existing),
            ["trips/README.md", "trips/athens.md", "trips/athens/hotels.md"]
        )
        XCTAssertEqual(
            WorkspacePath.navigationTrail(to: "orphan/child.md", existingPaths: existing),
            ["orphan/child.md"]
        )
    }

    func testResolvesAndComputesRelativeLinksSafely() {
        XCTAssertEqual(WorkspacePath.resolveLink("project1.md", from: "README.md"), "project1.md")
        XCTAssertEqual(WorkspacePath.resolveLink("project1/budget.md", from: "project1.md"), "project1/budget.md")
        XCTAssertEqual(WorkspacePath.resolveLink("../README.md", from: "project1/budget.md"), "README.md")
        XCTAssertNil(WorkspacePath.resolveLink("../../etc/passwd.md", from: "project1/budget.md"))
        XCTAssertNil(WorkspacePath.resolveLink("https://example.com", from: "README.md"))

        XCTAssertEqual(WorkspacePath.relativeLink(from: "README.md", to: "project1.md"), "project1.md")
        XCTAssertEqual(WorkspacePath.relativeLink(from: "project1.md", to: "project1/budget.md"), "project1/budget.md")
        XCTAssertEqual(WorkspacePath.relativeLink(from: "path1/README.md", to: "path1/child.md"), "child.md")
        XCTAssertEqual(WorkspacePath.relativeLink(from: "path1/README.md", to: "path1/subdir/README.md"), "subdir/README.md")
    }

    func testDisplayNamePreservesISODateStems() {
        XCTAssertEqual(WorkspacePath.displayName(for: "Archive/Journal/2026-12-09.md"), "2026-12-09")
        XCTAssertEqual(WorkspacePath.displayName(for: "2026-12.md"), "2026-12")
        XCTAssertEqual(WorkspacePath.displayName(for: "2026-12-09-call-notes.md"), "2026-12-09 call notes")
        XCTAssertEqual(WorkspacePath.displayName(for: "house-construction.md"), "House construction")
    }
}
