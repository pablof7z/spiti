import XCTest
@testable import HouseholdNotes

@MainActor
final class WorkspaceStoreTests: XCTestCase {
    func testExistingFolderReadsAndWritesMarkdownInPlace() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let appStorage = root.appendingPathComponent("private")
        let folderURL = root.appendingPathComponent("Existing folder")
        let nested = folderURL.appendingPathComponent("Trips")
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        let readme = folderURL.appendingPathComponent("readme.MD")
        let trip = nested.appendingPathComponent("Athens.md")
        try Data("Home\n* packing".utf8).write(to: readme)
        try Data("First plan".utf8).write(to: trip)

        let privateStore = try WorkspaceStore(rootDirectory: appStorage)
        try privateStore.setDisplayName("Alex")
        privateStore.edit("private.md", text: "App storage note")
        let folder = try NotesFolder(url: folderURL, requiresSecurityAccess: false)
        let store = try WorkspaceStore(rootDirectory: appStorage, folder: folder)
        XCTAssertEqual(store.displayName, "Alex")
        XCTAssertEqual(store.text(for: "README.md"), "Home\n* packing")
        XCTAssertEqual(store.text(for: "trips/athens.md"), "First plan")
        XCTAssertFalse(store.exists("private.md"))

        let packing = MarkdownBlocks.parse(store.text(for: "README.md"))[1]
        store.promotePendingSubNote(parentPath: "README.md", block: packing,
                                    targetPath: "packing.md", initialText: "Pack bags")
        XCTAssertEqual(try String(contentsOf: readme, encoding: .utf8), "Home\n* [packing](packing.md)")
        XCTAssertEqual(try String(contentsOf: folderURL.appendingPathComponent("packing.md"), encoding: .utf8),
                       "Pack bags")
        XCTAssertFalse(store.hasPendingChanges)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folderURL.appendingPathComponent("workspace.sqlite").path))

        try Data("Updated elsewhere".utf8).write(to: trip, options: .atomic)
        store.refreshFolder()
        XCTAssertEqual(store.search("Updated elsewhere").map(\.path), ["Trips/Athens.md"])
        let reopened = try WorkspaceStore(rootDirectory: appStorage, folder: folder)
        XCTAssertEqual(reopened.text(for: "packing.md"), "Pack bags")
        XCTAssertEqual(try WorkspaceStore(rootDirectory: appStorage).text(for: "private.md"), "App storage note")
    }

    func testFolderConflictKeepsBothEditsAndSkipsSymlinks() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let folderURL = root.appendingPathComponent("notes")
        try FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: true)
        let note = folderURL.appendingPathComponent("README.md")
        try Data("Before".utf8).write(to: note)
        let link = folderURL.appendingPathComponent("outside")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: root)
        let folder = try NotesFolder(url: folderURL, requiresSecurityAccess: false)
        let store = try WorkspaceStore(rootDirectory: root.appendingPathComponent("private"), folder: folder)
        XCTAssertEqual(store.paths, ["README.md"])

        try Data("Outside edit".utf8).write(to: note, options: .atomic)
        store.edit("README.md", text: "My draft")
        XCTAssertTrue(store.hasFileConflict("README.md"))
        store.refreshFolder()
        store.retrySave("README.md")
        XCTAssertEqual(try String(contentsOf: note, encoding: .utf8), "Outside edit")
        XCTAssertEqual(store.text(for: "README.md"), "My draft")
        store.saveDraftCopy("README.md")
        XCTAssertFalse(store.hasUnsavedDrafts)
        XCTAssertEqual(store.text(for: "README.md"), "Outside edit")
        XCTAssertEqual(store.text(for: "readme-copy.md"), "My draft")
        store.edit("outside/escape.md", text: "Keep inside")
        XCTAssertTrue(store.didFailSave("outside/escape.md"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("escape.md").path))
    }

    func testReconcileDirectoryLinksAppendsUnlinkedFilesAndDeduplicates() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try WorkspaceStore(rootDirectory: dir)
        store.edit("path1/README.md", text: "Read this!\n* [item1.md]\n* [item2.md]\nThank you!")
        store.edit("path1/item1.md", text: "Item 1")
        store.edit("path1/item2.md", text: "Item 2")
        store.edit("path1/3.md", text: "Third note\nUnlinked body")

        XCTAssertTrue(store.reconcileDirectoryLinks(for: "path1/README.md"))
        XCTAssertEqual(
            store.text(for: "path1/README.md"),
            "Read this!\n* [item1.md]\n* [item2.md]\n- [Third note](3.md)\nThank you!"
        )
        // Second reconciliation is a no-op
        XCTAssertFalse(store.reconcileDirectoryLinks(for: "path1/README.md"))

        // Duplicate bullet from concurrent offline sync is deduplicated cleanly
        store.edit("path1/README.md", text: "Read this!\n* [item1.md]\n- [Third note](3.md)\n- [Third note](3.md)")
        XCTAssertTrue(store.reconcileDirectoryLinks(for: "path1/README.md"))
        XCTAssertEqual(
            store.text(for: "path1/README.md"),
            "Read this!\n* [item1.md]\n- [Third note](3.md)\n- [Item 2](item2.md)"
        )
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

        // Unlinked file inside project1/ auto-links into project1.md on reconciliation
        store.edit("project1/extra.md", text: "Extra note")
        XCTAssertTrue(store.reconcileDirectoryLinks(for: "project1.md"))
        XCTAssertEqual(
            store.text(for: "project1.md"),
            "Project 1\n* [budget](project1/budget.md)\n- [Extra note](project1/extra.md)"
        )
    }

    func testFailedSaveKeepsDraftAndRetryPersistsIt() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        var storageFull = true
        let store = try WorkspaceStore(rootDirectory: directory) { _ in
            if storageFull { throw CocoaError(.fileWriteOutOfSpace) }
        }
        store.edit("README.md", text: "Offline draft")
        XCTAssertTrue(store.didFailSave("README.md"))
        XCTAssertEqual(store.text(for: "README.md"), "Offline draft")
        XCTAssertFalse(try WorkspaceStore(rootDirectory: directory).exists("README.md"))
        storageFull = false
        store.retrySave("README.md")
        let reopened = try WorkspaceStore(rootDirectory: directory)
        XCTAssertEqual(reopened.text(for: "README.md"), "Offline draft")
        XCTAssertTrue(reopened.isPending("README.md"))
    }
}
