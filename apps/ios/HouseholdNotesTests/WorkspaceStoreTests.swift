import Loro
import XCTest
@testable import HouseholdNotes

@MainActor
final class WorkspaceStoreTests: XCTestCase {
    func testUnlinkedAppendixShowsOrphanedFilesAndHidesLinkedOnes() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try WorkspaceStore(rootDirectory: dir)
        store.edit("path1/README.md", text: "Read this!\n* [item1.md]\n* [item2.md]\nThank you!")
        store.edit("path1/item1.md", text: "Item 1")
        store.edit("path1/item2.md", text: "Item 2")
        store.edit("path1/3.md", text: "Third note\nUnlinked body")

        let unlinked = store.unlinkedEntries(for: "path1/README.md")
        XCTAssertEqual(unlinked.map(\.path), ["path1/3.md"])
        XCTAssertEqual(unlinked.first?.title, "Third note")

        // Once 3.md is linked inside README.md, it disappears from the unlinked appendix
        store.edit("path1/README.md", text: "Read this!\n* [item1.md]\n* [item2.md]\n* [Third note](3.md)\nThank you!")
        XCTAssertTrue(store.unlinkedEntries(for: "path1/README.md").isEmpty)
    }

    func testLazySubNotePromotionAndOptionAChildren() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try WorkspaceStore(rootDirectory: dir)
        store.edit("README.md", text: "Home\n* project1")

        let blocks = MarkdownBlocks.parse(store.text(for: "README.md"))
        store.promotePendingSubNote(
            parentPath: "README.md",
            block: blocks[1],
            targetPath: "project1.md",
            initialText: "Project 1\n* budget"
        )

        XCTAssertTrue(store.exists("project1.md"))
        XCTAssertEqual(store.text(for: "README.md"), "Home\n* [project1](project1.md)")

        // Now drill into * budget inside project1.md -> creates project1/budget.md without moving project1.md!
        let childBlocks = MarkdownBlocks.parse(store.text(for: "project1.md"))
        store.promotePendingSubNote(
            parentPath: "project1.md",
            block: childBlocks[1],
            targetPath: "project1/budget.md",
            initialText: "Budget\n$500"
        )
        XCTAssertTrue(store.exists("project1.md"))
        XCTAssertTrue(store.exists("project1/budget.md"))
        XCTAssertEqual(store.text(for: "project1.md"), "Project 1\n* [budget](project1/budget.md)")

        // Unlinked file inside project1/ appears under project1.md
        store.edit("project1/extra.md", text: "Extra note")
        XCTAssertEqual(store.unlinkedEntries(for: "project1.md").map(\.path), ["project1/extra.md"])
    }

    func testLoroOfflineEditsMergeWithoutConflict() throws {
        let dirA = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let dirB = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer {
            try? FileManager.default.removeItem(at: dirA)
            try? FileManager.default.removeItem(at: dirB)
        }

        let storeA = try WorkspaceStore(rootDirectory: dirA)
        let storeB = try WorkspaceStore(rootDirectory: dirB)

        storeA.edit("README.md", text: "List\n- [ ] Shampoo\n- [ ] Flight ticket")
        let initialPayload = storeA.prepareSyncPayload()
        let initialBytes = Data(base64Encoded: initialPayload[0].update!)!
        storeB.applyLiveDelta(path: "README.md", bytes: initialBytes)
        XCTAssertEqual(storeB.text(for: "README.md"), "List\n- [ ] Shampoo\n- [ ] Flight ticket")

        // Both edit independently offline
        var deltaA = Data()
        storeA.onLocalDelta = { _, bytes in deltaA = bytes }
        storeA.edit("README.md", text: "List\n- [x] Shampoo\n- [ ] Flight ticket")

        var deltaB = Data()
        storeB.onLocalDelta = { _, bytes in deltaB = bytes }
        storeB.edit("README.md", text: "List\n- [ ] Shampoo\n- [ ] Flight ticket\n* project1")

        // Exchange Loro deltas
        storeA.applyLiveDelta(path: "README.md", bytes: deltaB)
        storeB.applyLiveDelta(path: "README.md", bytes: deltaA)

        XCTAssertEqual(storeA.text(for: "README.md"), storeB.text(for: "README.md"))
        XCTAssertTrue(storeA.text(for: "README.md").contains("- [x] Shampoo"))
        XCTAssertTrue(storeA.text(for: "README.md").contains("* project1"))
    }
}
