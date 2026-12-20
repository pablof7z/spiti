import XCTest
@testable import Spiti

final class WorkspacePathTests: XCTestCase {
    func testCatalogIdentityRoundTripsWhenCaseFoldingExpandsAPath() throws {
        let path = String(repeating: "İ", count: 100) + ".md"
        let catalog = LogicalPathCatalog(storagePaths: [path])
        let identity = catalog.canonicalLogicalPath(forStorage: path)
        let encoded = try JSONEncoder().encode(identity)
        let decoded = try JSONDecoder().decode(CanonicalLogicalPath.self, from: encoded)
        XCTAssertEqual(decoded, identity)
        XCTAssertEqual(catalog.resolveStoragePath(for: decoded), path)
    }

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
        let catalog = LogicalPathCatalog(storagePaths: [
            "README.md",
            "trips/README.md",
            "project1.md",
            "projects/workout.md.md",
        ])
        XCTAssertEqual(catalog.companionDirectory(forStorage: "README.md"), "")
        XCTAssertEqual(catalog.companionDirectory(forStorage: "trips/README.md"), "trips")
        XCTAssertEqual(catalog.companionDirectory(forStorage: "project1.md"), "project1")
        XCTAssertEqual(catalog.companionDirectory(forStorage: "projects/workout.md.md"), "projects/workout.md")
        // Cache-miss fallback uses Rust LogicalPathResolver rather than naive `.md` stripping.
        XCTAssertEqual(LogicalPathCatalog.empty.companionDirectory(forStorage: "projects/workout.md.md"), "projects/workout.md")

        // From root README -> flat sibling
        let p1 = WorkspacePath.proposeChildPath(for: "Project 1", from: "README.md", existingPaths: [], in: catalog)
        XCTAssertEqual(p1, "project-1.md")

        // Collision avoidance
        let p1Dup = WorkspacePath.proposeChildPath(for: "Project 1", from: "README.md", existingPaths: ["project-1.md"], in: catalog)
        XCTAssertEqual(p1Dup, "project-1-2.md")

        // From leaf project1.md -> project1/budget.md without moving project1.md!
        let child = WorkspacePath.proposeChildPath(for: "Budget", from: "project1.md", existingPaths: ["project1.md"], in: catalog)
        XCTAssertEqual(child, "project1/budget.md")

        // Exact flow: /README.md `* item1` -> /item1.md -> `* item 1 a` -> /item1/item-1-a.md
        let item1 = WorkspacePath.proposeChildPath(for: "item1", from: "README.md", existingPaths: [], in: catalog)
        XCTAssertEqual(item1, "item1.md")
        let item1a = WorkspacePath.proposeChildPath(for: "item 1 a", from: item1, existingPaths: [item1], in: catalog)
        XCTAssertEqual(item1a, "item1/item-1-a.md")
    }

    func testNavigationChromePathHelpers() {
        let catalog = LogicalPathCatalog(storagePaths: [
            "path1/a/b/c/file.md",
            "item1/item-1-a.md",
            "item1.md",
            "projects/workout.md.md",
        ])
        XCTAssertEqual(WorkspacePath.fileStem(for: "path1/a/b/c/file.md", in: catalog), "file")
        XCTAssertEqual(WorkspacePath.fileStem(for: "item1/item-1-a.md", in: catalog), "item-1-a")
        XCTAssertEqual(WorkspacePath.fileStem(for: "item1.md", in: catalog), "item1")
        XCTAssertEqual(WorkspacePath.fileStem(for: "projects/workout.md.md", in: catalog), "workout.md")
    }

    func testResolvesAndComputesRelativeLinksSafely() {
        let catalog = LogicalPathCatalog(storagePaths: [
            "README.md",
            "project1.md",
            "project1/budget.md",
            "projects/workout.md.md",
        ])
        XCTAssertEqual(catalog.resolveNoteLink("project1.md", from: "README.md"), "project1.md")
        XCTAssertEqual(catalog.resolveNoteLink("project1/budget.md", from: "project1.md"), "project1/budget.md")
        XCTAssertEqual(catalog.resolveNoteLink("../README.md", from: "project1/budget.md"), "README.md")
        XCTAssertEqual(catalog.resolveNoteLink("/projects/workout.md", from: "README.md"), "projects/workout.md.md")
        XCTAssertNil(catalog.resolveNoteLink("../../etc/passwd.md", from: "project1/budget.md"))
        XCTAssertNil(catalog.resolveNoteLink("https://example.com", from: "README.md"))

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
