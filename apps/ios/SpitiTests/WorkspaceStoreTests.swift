import XCTest
@testable import Spiti

@MainActor
final class WorkspaceStoreTests: XCTestCase {
    func testFolderSoftDeleteRetainsContentsAndLeavesChildNotes() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let folderURL = root.appendingPathComponent("Notes")
        try FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = try NotesFolder(url: folderURL, requiresSecurityAccess: false)
        let store = try WorkspaceStore(rootDirectory: root.appendingPathComponent("State"), folder: folder)
        store.edit("parent.md", text: "# Parent")
        store.edit("parent/child.md", text: "# Child")

        try store.softDelete("parent.md")
        try store.reload()
        XCTAssertEqual(store.paths, ["parent/child.md"])
        let recovery = folderURL.appendingPathComponent(".spiti-trash")
        let deletions = try FileManager.default.contentsOfDirectory(at: recovery, includingPropertiesForKeys: nil)
        let archived = try XCTUnwrap(deletions.first).appendingPathComponent("parent.md")
        XCTAssertEqual(try String(contentsOf: archived, encoding: .utf8), "# Parent")
    }

    func testWorkspaceSearchToleratesOneTypoAndRanksLiteralMatchesFirst() {
        let files = [
            "trips/family.md": "Family\nPacking list\nTrain times\n- [ ] Book **Olimpia** tickets #travel",
            "local.md": "Olympia",
            "people/travel-office.md": "---\ntype: contact\nrole: Travel agent\n---\nRail office\nOlimpia tickets #travel",
            "crm/plain-note.md": "---\nrole: Travel agent\n---\nPlain note under crm/ about Olimpia tickets",
            "other.md": "Other\nOlympics\nCab",
        ]
        let index = WorkspaceIndex.build(
            paths: files.keys.sorted(),
            textForPath: { files[$0, default: ""] },
            modifiedAtForPath: { $0 == "local.md" ? .distantPast : .distantFuture }
        )

        func search(_ query: String, tag: String? = nil, contactsOnly: Bool = false) -> [String] {
            index.search(query: query, selectedTag: tag, contactsOnly: contactsOnly) { files[$0, default: ""] }.map(\.path)
        }

        XCTAssertEqual(search("Olympia"), ["local.md", "trips/family.md", "crm/plain-note.md", "people/travel-office.md"])
        for query in ["Olmpia tickets", "Olimppia tickets", "Olipmia tickets", "Olympia tickets"] {
            XCTAssertEqual(search(query), ["trips/family.md", "crm/plain-note.md", "people/travel-office.md"], query)
        }
        XCTAssertEqual(search("Olympia tickets", contactsOnly: true), ["people/travel-office.md"])
        XCTAssertEqual(search("trvael agent", contactsOnly: true), ["people/travel-office.md"])
        XCTAssertEqual(search("Olympia", tag: "travel"), ["trips/family.md", "people/travel-office.md"])
        XCTAssertEqual(search("#trav"), ["trips/family.md", "people/travel-office.md"])
        XCTAssertTrue(search("#trvael").isEmpty)
        XCTAssertTrue(search("Olympia ticktes").isEmpty)
        XCTAssertTrue(search("Olyx").isEmpty)
        XCTAssertTrue(search("cba").isEmpty)
    }

    func testIncrementalIndexMatchesFreshIndexAfterWorkspaceChanges() {
        let home = "README.md"
        let trip = "trips/athens.md"
        let now = Date()
        var files = [home: "# Home\n- [ ] Pack #travel", trip: "---\ndate: 2026-12-10\n---\n# Athens"]
        var dates = [home: now, trip: now]
        var cache = WorkspaceIndex.PageCache()

        func checkIndex() {
            let paths = files.keys.sorted()
            let text: (String) -> String = { files[$0, default: ""] }
            let date: (String) -> Date = { dates[$0, default: .distantPast] }
            let fresh = WorkspaceIndex.build(paths: paths, textForPath: text, modifiedAtForPath: date)
            let incremental = cache.build(paths: paths, textForPath: text, modifiedAtForPath: date)
            XCTAssertEqual(incremental.entries, fresh.entries)
            XCTAssertEqual(incremental.allTags, fresh.allTags)
            XCTAssertEqual(incremental.contactTags, fresh.contactTags)
            XCTAssertEqual(incremental.iconsByPath, fresh.iconsByPath)
            XCTAssertEqual(incremental.todos, fresh.todos)
            XCTAssertEqual(incremental.calendar, fresh.calendar)
        }

        checkIndex()
        files[home] = "# Home\n- [x] Pack #done"
        checkIndex()
        dates[trip] = now.addingTimeInterval(10)
        checkIndex()
        files.removeValue(forKey: trip)
        files["contacts/alex.md"] = "---\ntype: contact\n---\n# Alex\n#travel"
        checkIndex()
        files[trip] = "---\ndue: 2026-12-12\n---\n# Athens"
        checkIndex()
    }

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

    func testLazySubNotePromotionAndOptionAChildren() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try WorkspaceStore(rootDirectory: dir)
        store.edit("README.md", text: "Home\n* project1")

        let blocks = MarkdownBlocks.parse(store.text(for: "README.md"))
        let draft = PendingSubNote(parentPath: "README.md", block: blocks[1])
        let target = store.proposedSubNotePath(for: draft)
        XCTAssertEqual(target, "project1.md")
        XCTAssertEqual(store.text(for: "README.md"), "Home\n* project1")
        XCTAssertFalse(store.exists(target))

        store.promotePendingSubNote(
            parentPath: draft.parentPath,
            block: draft.block,
            targetPath: target,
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
