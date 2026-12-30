import NotesPeer
import Observation
import SwiftUI
import UIKit
import XCTest
@testable import Spiti

@MainActor
final class WorkspaceStoreTests: XCTestCase {
    func testDefaultWorkspaceWritesRealMarkdownFilesOutsideStateDB() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }

        let store = try WorkspaceStore(rootDirectory: root)
        store.edit("home.md", text: "# Home\nHello world")
        store.edit("projects/kitchen.md", text: "# Kitchen\n- [ ] Order tiles")

        let notesDir = root.appendingPathComponent("notes", isDirectory: true)
        XCTAssertEqual(store.markdownFolderURL.standardizedFileURL, notesDir.standardizedFileURL)
        XCTAssertEqual(
            try String(contentsOf: notesDir.appendingPathComponent("home.md"), encoding: .utf8),
            "# Home\nHello world"
        )
        XCTAssertEqual(
            try String(contentsOf: notesDir.appendingPathComponent("projects/kitchen.md"), encoding: .utf8),
            "# Kitchen\n- [ ] Order tiles"
        )
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("workspace.sqlite").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: notesDir.appendingPathComponent("workspace.sqlite").path))
    }

    func testFolderSoftDeleteRemovesMarkdownFileAndLeavesChildNotes() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let folderURL = root.appendingPathComponent("Notes")
        try FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = NotesFolder(url: folderURL)
        let store = try WorkspaceStore(rootDirectory: root.appendingPathComponent("State"), folder: folder)
        store.edit("parent.md", text: "# Parent")
        store.edit("parent/child.md", text: "# Child")

        try store.softDelete("parent.md")
        try store.reload()
        XCTAssertEqual(store.paths, ["parent/child.md"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: folderURL.appendingPathComponent("parent.md").path))
        XCTAssertEqual(
            try String(contentsOf: folderURL.appendingPathComponent("parent/child.md"), encoding: .utf8),
            "# Child"
        )
        XCTAssertFalse(FileManager.default.fileExists(atPath: folderURL.appendingPathComponent("workspace.sqlite").path))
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
        let home = "home.md"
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

    func testSummaryPropertyKeysIncludeUsedBuiltInsAndDeduplicateCustomKeys() {
        let files = [
            "event.md": """
            ---
            date: 2026-12-10
            date-range: 2026-12-10 to 2026-12-12
            icon: "📅"
            Status: Planned
            ---
            # Event
            """,
            "task.md": """
            ---
            Assigned to: Casey
            due: 2026-12-12
            status: Open
            ---
            # Task
            """,
        ]
        var cache = WorkspaceIndex.PageCache()
        let index = cache.build(
            paths: files.keys.sorted(),
            textForPath: { files[$0, default: ""] },
            modifiedAtForPath: { _ in .distantPast }
        )
        XCTAssertEqual(index.summaryPropertyKeys, ["Assigned to", "date", "date-range", "due", "Status"])
        XCTAssertEqual(index.allPropertyKeys, ["Assigned to", "date", "date-range", "due", "Status"])

        let afterRemoval = cache.build(
            paths: ["event.md"],
            textForPath: { files[$0, default: ""] },
            modifiedAtForPath: { _ in .distantPast }
        )
        XCTAssertEqual(afterRemoval.summaryPropertyKeys, ["date", "date-range", "Status"])
    }

    func testExistingFolderReadsAndWritesMarkdownInPlaceWithSyncSupport() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let appStorage = root.appendingPathComponent("private")
        let customState = root.appendingPathComponent("custom-state")
        let folderURL = root.appendingPathComponent("Existing folder")
        let nested = folderURL.appendingPathComponent("Trips")
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        let readme = folderURL.appendingPathComponent("home.md")
        let trip = nested.appendingPathComponent("Athens.md")
        try Data("Home\n* packing".utf8).write(to: readme)
        try Data("First plan".utf8).write(to: trip)

        let privateStore = try WorkspaceStore(rootDirectory: appStorage)
        try privateStore.setDisplayName("Alex")
        privateStore.edit("private.md", text: "App storage note")

        let folder = NotesFolder(url: folderURL)
        let store = try WorkspaceStore(
            rootDirectory: customState,
            folder: folder,
            profileStore: privateStore.profileStore
        )
        XCTAssertEqual(store.displayName, "Alex")
        XCTAssertEqual(store.text(for: "home.md"), "Home\n* packing")
        XCTAssertEqual(store.text(for: "trips/athens.md"), "First plan")
        XCTAssertFalse(store.exists("private.md"))

        // Custom folders retain full LocalNotes group & sync capability without polluting the folder.
        try store.notes.createGroup(name: "Custom Group", displayName: "Alex", localFixture: true)
        try store.reload()
        XCTAssertEqual(store.groupName, "Custom Group")
        XCTAssertTrue(store.supportsChangeHistory)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folderURL.appendingPathComponent("workspace.sqlite").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: customState.appendingPathComponent("workspace.sqlite").path))

        let homeURL = folderURL.appendingPathComponent("home.md")
        let packing = MarkdownBlocks.parse(store.text(for: "home.md"))[1]
        store.promotePendingSubNote(parentPath: "home.md", block: packing,
                                    targetPath: "packing.md", initialText: "Pack bags")
        XCTAssertEqual(try String(contentsOf: homeURL, encoding: .utf8), "Home\n* [packing](packing.md)")
        let packingOnDisk = try String(contentsOf: folderURL.appendingPathComponent("packing.md"), encoding: .utf8)
        XCTAssertEqual(NoteDocument(packingOnDisk).body, "Pack bags")
        XCTAssertFalse(packingOnDisk.contains("Created by"))
        XCTAssertFalse(packingOnDisk.contains("created_at"))

        try Data("Updated elsewhere".utf8).write(to: trip, options: .atomic)
        await store.reconcileFolderAsync()
        XCTAssertEqual(store.index.search(query: "Updated elsewhere", textForPath: { store.text(for: $0) }).map(\.path), ["Trips/Athens.md"])
        let reopened = try WorkspaceStore(
            rootDirectory: customState,
            folder: folder,
            profileStore: privateStore.profileStore
        )
        XCTAssertEqual(NoteDocument(reopened.text(for: "packing.md")).body, "Pack bags")
        XCTAssertEqual(try WorkspaceStore(rootDirectory: appStorage).text(for: "private.md"), "App storage note")
    }

    func testLiveExternalEditsTriggerFolderWatcherAutomatically() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let folderURL = root.appendingPathComponent("watched-notes")
        try FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: true)
        let homeFile = folderURL.appendingPathComponent("home.md")
        try Data("# Initial\nLine 1\n".utf8).write(to: homeFile)

        let folder = NotesFolder(url: folderURL)
        let store = try WorkspaceStore(rootDirectory: root.appendingPathComponent("state"), folder: folder)
        XCTAssertEqual(store.text(for: "home.md"), "# Initial\nLine 1\n")

        var reconcileCount = 0
        store.didReconcileExternalEdit = {
            reconcileCount += 1
        }

        // Allow initial FolderWatcher setup to register descriptors.
        try await Task.sleep(for: .milliseconds(100))

        // 1. Atomic external edit (as performed by vim/VS Code/macOS editors)
        try Data("# Initial\nEdited externally\n".utf8).write(to: homeFile, options: .atomic)

        let deadline1 = Date().addingTimeInterval(3.0)
        while store.text(for: "home.md") != "# Initial\nEdited externally\n", Date() < deadline1 {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertEqual(store.text(for: "home.md"), "# Initial\nEdited externally\n")
        XCTAssertGreaterThanOrEqual(reconcileCount, 1)

        // 2. Newly created subdirectory + nested .md file
        let nestedDir = folderURL.appendingPathComponent("projects", isDirectory: true)
        try FileManager.default.createDirectory(at: nestedDir, withIntermediateDirectories: true)
        let nestedFile = nestedDir.appendingPathComponent("kitchen.md")
        try Data("# Kitchen\n- [ ] Order tiles\n".utf8).write(to: nestedFile, options: .atomic)

        let deadline2 = Date().addingTimeInterval(3.0)
        while store.text(for: "projects/kitchen.md") != "# Kitchen\n- [ ] Order tiles\n", Date() < deadline2 {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertEqual(store.text(for: "projects/kitchen.md"), "# Kitchen\n- [ ] Order tiles\n")
    }

    func testConcurrentExternalAndInAppEditsMergeViaCRDTAndSkipSymlinks() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let folderURL = root.appendingPathComponent("notes")
        try FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: true)
        let note = folderURL.appendingPathComponent("home.md")
        try Data("Title\n\nBody\n".utf8).write(to: note)
        let link = folderURL.appendingPathComponent("outside")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: root)

        let folder = NotesFolder(url: folderURL)
        let store = try WorkspaceStore(rootDirectory: root.appendingPathComponent("private"), folder: folder)
        XCTAssertEqual(store.paths, ["home.md"])

        // Concurrent external edit + in-app edit merges via CRDT instead of failing.
        try Data("Title\n\nBody\nFrom external editor\n".utf8).write(to: note, options: .atomic)
        store.edit("home.md", text: "Title (app)\n\nBody\n")
        XCTAssertFalse(store.didFailSave("home.md"))
        let merged = store.text(for: "home.md")
        XCTAssertTrue(merged.contains("Title (app)"), "Merged text should retain in-app edit: \(merged)")
        XCTAssertTrue(merged.contains("From external editor"), "Merged text should retain external edit: \(merged)")
        XCTAssertEqual(try String(contentsOf: note, encoding: .utf8), merged)

        // Symlink outside the folder cannot be written through.
        store.edit("outside/escape.md", text: "Keep inside")
        XCTAssertTrue(store.didFailSave("outside/escape.md"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("escape.md").path))
    }

    func testLazySubNotePromotionAndOptionAChildren() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try WorkspaceStore(rootDirectory: dir)
        store.edit("home.md", text: "Home\n* project1")

        let blocks = MarkdownBlocks.parse(store.text(for: "home.md"))
        let draft = PendingSubNote(parentPath: "home.md", block: blocks[1])
        let target = store.proposedSubNotePath(for: draft)
        XCTAssertEqual(target, "home/project1.md")
        XCTAssertEqual(store.text(for: "home.md"), "Home\n* project1")
        XCTAssertFalse(store.exists(target))

        store.promotePendingSubNote(
            parentPath: draft.parentPath,
            block: draft.block,
            targetPath: target,
            initialText: "Project 1\n* budget"
        )

        XCTAssertTrue(store.exists("home/project1.md"))
        XCTAssertEqual(store.text(for: "home.md"), "Home\n* [project1](home/project1.md)")

        // Now drill into * budget inside home/project1.md -> creates home/project1/budget.md without moving home/project1.md!
        let childBlocks = MarkdownBlocks.parse(store.text(for: "home/project1.md"))
        store.promotePendingSubNote(
            parentPath: "home/project1.md",
            block: childBlocks[1],
            targetPath: "home/project1/budget.md",
            initialText: "Budget\n$500"
        )
        XCTAssertTrue(store.exists("home/project1.md"))
        XCTAssertTrue(store.exists("home/project1/budget.md"))
        XCTAssertEqual(store.text(for: "home/project1.md"), "Project 1\n* [budget](project1/budget.md)")
    }

    func testFailedSaveKeepsDraftAndRetryPersistsIt() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        var storageFull = true
        let store = try WorkspaceStore(rootDirectory: directory) { _ in
            if storageFull { throw CocoaError(.fileWriteOutOfSpace) }
        }
        store.edit("home.md", text: "Offline draft")
        XCTAssertTrue(store.didFailSave("home.md"))
        XCTAssertEqual(store.text(for: "home.md"), "Offline draft")
        XCTAssertFalse(try WorkspaceStore(rootDirectory: directory).exists("home.md"))
        storageFull = false
        store.retrySave("home.md")
        let reopened = try WorkspaceStore(rootDirectory: directory)
        XCTAssertEqual(reopened.text(for: "home.md"), "Offline draft")
    }

    private func writeInPlace(_ content: String, to url: URL) throws {
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.truncate(atOffset: 0)
        try handle.write(contentsOf: Data(content.utf8))
    }

    private func waitForIncrement(
        of count: () -> Int,
        above baseline: Int,
        timeout: TimeInterval = 2.0
    ) async throws -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while count() <= baseline, Date() < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        return count() > baseline
    }

    func testFolderWatcherDetectsAllSixtyInPlaceMarkdownEdits() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        var files: [URL] = []
        for i in 0..<60 {
            let fileURL = root.appendingPathComponent(String(format: "note-%02d.md", i))
            try Data("initial \(i)\n".utf8).write(to: fileURL)
            files.append(fileURL)
        }

        var changes = 0
        let watcher = FolderWatcher(rootURL: root, debounceInterval: 0.02, pollInterval: 0.04) {
            changes += 1
        }
        watcher.start()
        defer { watcher.stop() }

        // Confirm initial snapshot does not fire spurious callbacks on an idle folder.
        try await Task.sleep(for: .milliseconds(160))
        XCTAssertEqual(changes, 0, "Idle FolderWatcher should not fire spurious callbacks")

        var missed: [String] = []
        for (i, fileURL) in files.enumerated() {
            let before = changes
            try writeInPlace("edited in place \(i) payload\n", to: fileURL)
            if try await !waitForIncrement(of: { changes }, above: before) {
                missed.append(fileURL.lastPathComponent)
            }
        }
        XCTAssertTrue(missed.isEmpty, "Missed in-place edits on: \(missed)")
    }

    func testFolderWatcherDetectsInPlaceMarkdownEditsAlongsideThirtyImages() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        for i in 0..<30 {
            let jpgURL = root.appendingPathComponent(String(format: "photo-%02d.jpg", i))
            try Data([0xFF, 0xD8, 0xFF, UInt8(i)]).write(to: jpgURL)
        }
        var markdownFiles: [URL] = []
        for i in 0..<25 {
            let mdURL = root.appendingPathComponent(String(format: "note-%02d.md", i))
            try Data("initial \(i)\n".utf8).write(to: mdURL)
            markdownFiles.append(mdURL)
        }

        var changes = 0
        let watcher = FolderWatcher(rootURL: root, debounceInterval: 0.02, pollInterval: 0.04) {
            changes += 1
        }
        watcher.start()
        defer { watcher.stop() }

        try await Task.sleep(for: .milliseconds(160))
        XCTAssertEqual(changes, 0)

        var missed: [String] = []
        for (i, fileURL) in markdownFiles.enumerated() {
            let before = changes
            try writeInPlace("updated markdown \(i) with images present\n", to: fileURL)
            if try await !waitForIncrement(of: { changes }, above: before) {
                missed.append(fileURL.lastPathComponent)
            }
        }
        XCTAssertTrue(missed.isEmpty, "Missed in-place markdown edits: \(missed)")
    }

    func testFolderWatcherDetectsAtomicCreationsAcrossFiftySubdirectories() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        var subdirs: [URL] = []
        for i in 0..<50 {
            let dir = root.appendingPathComponent(String(format: "dir-%02d", i), isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            subdirs.append(dir)
        }

        var changes = 0
        let watcher = FolderWatcher(rootURL: root, debounceInterval: 0.02, pollInterval: 0.04) {
            changes += 1
        }
        watcher.start()
        defer { watcher.stop() }

        try await Task.sleep(for: .milliseconds(160))
        XCTAssertEqual(changes, 0)

        var missed: [String] = []
        for (i, dir) in subdirs.enumerated() {
            let before = changes
            let created = dir.appendingPathComponent("created.md")
            try Data("# Created \(i)\n".utf8).write(to: created, options: .atomic)
            if try await !waitForIncrement(of: { changes }, above: before) {
                missed.append(dir.lastPathComponent)
            }
        }
        XCTAssertTrue(missed.isEmpty, "Missed atomic creations in subdirs: \(missed)")
    }

    func testFolderWatcherIgnoresTransientStagingDotfiles() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        try Data("# Hello\n".utf8).write(to: root.appendingPathComponent("home.md"))

        var changes = 0
        let watcher = FolderWatcher(rootURL: root, debounceInterval: 0.02, pollInterval: 0.05) {
            changes += 1
        }
        watcher.start()
        defer { watcher.stop() }

        try await Task.sleep(for: .milliseconds(160))
        XCTAssertEqual(changes, 0)

        let staged = root.appendingPathComponent(".household-write-\(UUID().uuidString)")
        try Data("staged".utf8).write(to: staged)
        try FileManager.default.removeItem(at: staged)

        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(changes, 0, "Transient dotfile staging must not trigger FolderWatcher")
    }

    func testConcurrentExternalEditDuringScheduledReconcileIsNotDropped() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }

        let stateDir = root.appendingPathComponent("state", isDirectory: true)
        let folderURL = root.appendingPathComponent("notes", isDirectory: true)
        try FileManager.default.createDirectory(at: stateDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: true)

        try Data("# Initial A\n".utf8).write(to: folderURL.appendingPathComponent("a.md"))
        try Data("# Initial B\n".utf8).write(to: folderURL.appendingPathComponent("b.md"))

        let folder = NotesFolder(url: folderURL)
        let store = try WorkspaceStore(
            rootDirectory: stateDir,
            folder: folder,
            cacheNamespace: "concurrent-reconcile-\(UUID().uuidString)"
        )
        // Allow initial FolderWatcher setup to register descriptors before writing edits.
        try await Task.sleep(for: .milliseconds(200))

        // Trigger a background reconcile from one edit, then immediately write a second edit while it is in flight.
        try Data("# Updated A\n".utf8).write(to: folderURL.appendingPathComponent("a.md"), options: .atomic)
        store.scheduleReconcileFolder()
        try Data("# Updated B\n".utf8).write(to: folderURL.appendingPathComponent("b.md"), options: .atomic)

        let deadline = Date().addingTimeInterval(4.0)
        while Date() < deadline {
            if store.text(for: "a.md") == "# Updated A\n" && store.text(for: "b.md") == "# Updated B\n" {
                break
            }
            try await Task.sleep(for: .milliseconds(50))
        }

        XCTAssertEqual(store.text(for: "a.md"), "# Updated A\n")
        XCTAssertEqual(store.text(for: "b.md"), "# Updated B\n", "Concurrent external edit must not be dropped")
    }

    func testSwitchingWorkspaceStoreToNewEmptyFolderPreservesNotesAndAssets() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }

        let stateDir = root.appendingPathComponent("state", isDirectory: true)
        let folderAURL = root.appendingPathComponent("folder-a", isDirectory: true)
        let folderBURL = root.appendingPathComponent("folder-b", isDirectory: true)
        try FileManager.default.createDirectory(at: folderAURL, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: folderBURL, withIntermediateDirectories: true)

        let assetBytes = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x01, 0x02, 0x03, 0x04])
        do {
            let folderA = NotesFolder(url: folderAURL)
            let storeA = try WorkspaceStore(rootDirectory: stateDir, folder: folderA)
            storeA.edit("home.md", text: "# Home\nPreserved across folder switch\n")
            storeA.edit("projects/kitchen.md", text: "# Kitchen\n- [ ] Tiles\n")
            let tmpPhoto = stateDir.appendingPathComponent("seed-photo.jpg")
            try assetBytes.write(to: tmpPhoto)
            _ = try storeA.importAsset(fromFileURL: tmpPhoto, atAssetPath: "assets/photo.jpg")
            XCTAssertEqual(
                try String(contentsOf: folderAURL.appendingPathComponent("home.md"), encoding: .utf8),
                "# Home\nPreserved across folder switch\n"
            )
            XCTAssertEqual(
                try Data(contentsOf: folderAURL.appendingPathComponent("assets/photo.jpg")),
                assetBytes
            )
        }

        // Switch the same workspace state to a brand-new empty custom folder.
        let folderB = NotesFolder(url: folderBURL)
        let storeB = try WorkspaceStore(rootDirectory: stateDir, folder: folderB)
        XCTAssertEqual(storeB.text(for: "home.md"), "# Home\nPreserved across folder switch\n")
        XCTAssertEqual(storeB.text(for: "projects/kitchen.md"), "# Kitchen\n- [ ] Tiles\n")
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(storeB.localAssetURL(for: "assets/photo.jpg"))), assetBytes)
        XCTAssertEqual(
            try String(contentsOf: folderBURL.appendingPathComponent("home.md"), encoding: .utf8),
            "# Home\nPreserved across folder switch\n"
        )
        XCTAssertEqual(
            try String(contentsOf: folderBURL.appendingPathComponent("projects/kitchen.md"), encoding: .utf8),
            "# Kitchen\n- [ ] Tiles\n"
        )
        XCTAssertEqual(
            try Data(contentsOf: folderBURL.appendingPathComponent("assets/photo.jpg")),
            assetBytes
        )

        // Switch back to default app storage (folder: nil -> stateDir/notes) and verify projection too.
        let appStore = try WorkspaceStore(rootDirectory: stateDir, folder: nil)
        let appNotesURL = stateDir.appendingPathComponent("notes", isDirectory: true)
        XCTAssertEqual(appStore.text(for: "home.md"), "# Home\nPreserved across folder switch\n")
        XCTAssertEqual(appStore.text(for: "projects/kitchen.md"), "# Kitchen\n- [ ] Tiles\n")
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(appStore.localAssetURL(for: "assets/photo.jpg"))), assetBytes)
        XCTAssertEqual(
            try String(contentsOf: appNotesURL.appendingPathComponent("home.md"), encoding: .utf8),
            "# Home\nPreserved across folder switch\n"
        )
        XCTAssertEqual(
            try Data(contentsOf: appNotesURL.appendingPathComponent("assets/photo.jpg")),
            assetBytes
        )
    }

    func testSidebarSignatureCacheTracksEditsReloadAndDelete() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }

        let store = try WorkspaceStore(rootDirectory: root)
        store.edit("notes/plan.md", text: "# Plan\nFirst paragraph.\n")
        let afterCreateSidebarTick = store.sidebarRevisionTick

        // Body-only edit must not bump sidebarRevisionTick (hits cached signature).
        store.edit("notes/plan.md", text: "# Plan\nFirst paragraph.\nSecond paragraph.\n")
        XCTAssertEqual(store.sidebarRevisionTick, afterCreateSidebarTick)

        // Second body-only edit continues to hit cached signature.
        store.edit("notes/plan.md", text: "# Plan\nUpdated body text.\n")
        XCTAssertEqual(store.sidebarRevisionTick, afterCreateSidebarTick)

        // Title change must bump sidebarRevisionTick.
        store.edit("notes/plan.md", text: "# Renamed Plan\nUpdated body text.\n")
        XCTAssertGreaterThan(store.sidebarRevisionTick, afterCreateSidebarTick)
        let afterRenameSidebarTick = store.sidebarRevisionTick

        // Deleting and re-creating the same path with a different title bumps sidebarRevisionTick.
        try store.softDelete("notes/plan.md")
        XCTAssertGreaterThan(store.sidebarRevisionTick, afterRenameSidebarTick)
        let afterDeleteSidebarTick = store.sidebarRevisionTick
        store.edit("notes/plan.md", text: "# Recreated\nBody.\n")
        XCTAssertGreaterThan(store.sidebarRevisionTick, afterDeleteSidebarTick)
    }

    func testUpdatedAtSortedFolderSkipsSidebarRebuildWhenEditedNoteAlreadyFirst() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }

        let store = try WorkspaceStore(rootDirectory: root)
        store.edit("work/older.md", text: "# Older\nBody.\n")
        Thread.sleep(forTimeInterval: 0.01)
        store.edit("work/active.md", text: "# Active\nBody.\n")

        try WorkspaceSyncCoordinator(store: store, sharingEnabled: false).setSharedPathFolderSort(
            SortSpec(clauses: [SortClause(key: .updatedAt, direction: .descending)]),
            for: SettingsPathTarget(scopePath: "/work", isDirectory: true, displayTitle: "Work")
        )
        // Warm cachedSidebarTree so `work/active.md` is at index 0.
        let initialTree = store.sidebarTree
        let workNode = try XCTUnwrap(initialTree.first(where: { $0.logicalPath == "/work" }))
        XCTAssertEqual(workNode.children?.first?.notePath, "work/active.md")

        let tickAfterWarm = store.sidebarRevisionTick
        // Repeated plain-prose edits to the already-first note must NOT rebuild the sidebar.
        store.edit("work/active.md", text: "# Active\nBody line 2.\n")
        XCTAssertEqual(store.sidebarRevisionTick, tickAfterWarm)
        store.edit("work/active.md", text: "# Active\nBody line 3.\n")
        XCTAssertEqual(store.sidebarRevisionTick, tickAfterWarm)

        // Editing the older sibling DOES change order, so it MUST bump sidebarRevisionTick.
        Thread.sleep(forTimeInterval: 0.01)
        store.edit("work/older.md", text: "# Older\nUpdated body.\n")
        XCTAssertGreaterThan(store.sidebarRevisionTick, tickAfterWarm)

        // After rebuilding, `work/older.md` is now first and further body edits stay cheap.
        let updatedWorkNode = try XCTUnwrap(store.sidebarTree.first(where: { $0.logicalPath == "/work" }))
        XCTAssertEqual(updatedWorkNode.children?.first?.notePath, "work/older.md")
        let tickAfterReorder = store.sidebarRevisionTick
        store.edit("work/older.md", text: "# Older\nUpdated body 2.\n")
        XCTAssertEqual(store.sidebarRevisionTick, tickAfterReorder)
    }

    func testCustomPropertySortedFolderSkipsSidebarRebuildOnBodyOnlyEdit() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }

        let store = try WorkspaceStore(rootDirectory: root)
        store.edit("work/a.md", text: "---\npriority: 1\n---\n# A\nBody.\n")
        store.edit("work/b.md", text: "---\npriority: 2\n---\n# B\nBody.\n")
        try WorkspaceSyncCoordinator(store: store, sharingEnabled: false).setSharedPathFolderSort(
            SortSpec(clauses: [SortClause(key: .property("priority"), direction: .ascending)]),
            for: SettingsPathTarget(scopePath: "/work", isDirectory: true, displayTitle: "Work")
        )
        _ = store.sidebarTree
        let tickBefore = store.sidebarRevisionTick

        // Body-only edit cannot change custom frontmatter properties.
        store.edit("work/a.md", text: "---\npriority: 1\n---\n# A\nMore prose.\n")
        XCTAssertEqual(store.sidebarRevisionTick, tickBefore)

        // Frontmatter property edit MUST bump sidebarRevisionTick.
        store.edit("work/a.md", text: "---\npriority: 5\n---\n# A\nMore prose.\n")
        XCTAssertGreaterThan(store.sidebarRevisionTick, tickBefore)
    }

    func testPlainProseEditDoesNotTriggerPluginComputedMetadataOrIndexRebuild() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }

        let store = try WorkspaceStore(rootDirectory: root)
        store.edit("notes/agent.md", text: "---\nmosaico-agent: alpha\n---\n# Agent\nInitial.\n")
        _ = store.index
        let indexBuildsBefore = store.indexBuildCount

        var callbackCount = 0
        store.onWorkspaceIndexDidChange = {
            callbackCount += 1
            _ = store.pluginHost.workspace.noteBindings(propertyKey: "mosaico-agent")
        }

        // Plain-prose edit must NOT fire onWorkspaceIndexDidChange or rebuild store.index.
        store.edit("notes/agent.md", text: "---\nmosaico-agent: alpha\n---\n# Agent\nTyping prose.\n")
        XCTAssertEqual(callbackCount, 0)
        XCTAssertEqual(store.indexBuildCount, indexBuildsBefore)

        // Frontmatter change MUST fire onWorkspaceIndexDidChange AFTER revisionTick increments,
        // so store.index and noteProperties see the committed edit, and noteBindings avoids store.index.
        let revBeforeFrontmatter = store.revisionTick
        var revSeenInCallback = -1
        store.onWorkspaceIndexDidChange = {
            callbackCount += 1
            revSeenInCallback = store.revisionTick
            _ = store.pluginHost.workspace.noteBindings(propertyKey: "mosaico-agent")
        }
        store.edit("notes/agent.md", text: "---\nmosaico-agent: beta\n---\n# Agent\nTyping prose.\n")
        XCTAssertEqual(callbackCount, 1)
        XCTAssertGreaterThan(revSeenInCallback, revBeforeFrontmatter)
        XCTAssertEqual(store.indexBuildCount, indexBuildsBefore)
    }

    func testPlainProseEditDoesNotEmitObjectWillChangeOrInvalidatePropertyFilteredNotesView() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }

        let store = try WorkspaceStore(rootDirectory: root)
        store.edit("work/active.md", text: "---\nstatus: in-progress\n---\n# Active\nLine 1.\n")
        _ = store.sidebarTree
        _ = store.index
        let indexBuildsBefore = store.indexBuildCount

        let view = WorkspaceView(
            title: "In Progress",
            filter: FilterGroup(
                match: .all,
                children: [.rule(FilterRule(field: .property("status"), op: .equals, value: .string("in-progress")))]
            ),
            sort: SortSpec(clauses: [SortClause(key: .title, direction: .ascending)]),
            viewAs: .notes
        )
        let keyBefore = store.viewEvaluationKey(for: view)

        var observationInvalidated = false
        withObservationTracking {
            _ = store.paths
            _ = store.revisionTick
            _ = store.assetRevisionTick
            _ = store.unseenPaths
        } onChange: {
            observationInvalidated = true
        }

        for i in 2...6 {
            store.edit("work/active.md", text: "---\nstatus: in-progress\n---\n# Active\nLine \(i).\n")
            XCTAssertEqual(store.viewEvaluationKey(for: view), keyBefore)
        }
        XCTAssertFalse(observationInvalidated)
        XCTAssertEqual(store.indexBuildCount, indexBuildsBefore)
    }

    func testGroupPresenceUpdatePublishesOneAtomicWorkspaceChange() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let store = try WorkspaceStore(rootDirectory: root)
        var observationInvalidated = false
        withObservationTracking {
            _ = store.paths
            _ = store.revisionTick
            _ = store.unseenPaths
        } onChange: {
            observationInvalidated = true
        }

        let presence = NotePresenceInfo(activeCount: 1, lastSeenAt: Date())
        let peer = PeerPresence(
            endpoint: "alice-mac",
            presentity: .member,
            name: "Alice",
            editing: true,
            activity: .editing,
            selectionStart: 0,
            selectionEnd: 0
        )
        let activePresence = ["work/note.md": [peer]]
        store.updateGroupPresence(
            infoByPath: ["work/note.md": presence],
            activeByPath: activePresence
        )

        XCTAssertFalse(observationInvalidated)
        XCTAssertEqual(store.presenceByPath, ["work/note.md": presence])
        XCTAssertEqual(store.activePresenceByPath, activePresence)
        XCTAssertEqual(store.groupPresenceTick, 1)

        store.updateGroupPresence(
            infoByPath: ["work/note.md": presence],
            activeByPath: activePresence
        )
        XCTAssertFalse(observationInvalidated)
        XCTAssertEqual(store.groupPresenceTick, 1)
    }

    func testUpdatedAtSortedAncestorSkipsRebuildForReadmeCompanionHiddenAndContactNotes() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }

        let store = try WorkspaceStore(rootDirectory: root)
        store.edit("work/sub.md", text: "# Sub\nFolder readme.\n")
        store.edit("work/sub/child.md", text: "# Child\nBody.\n")
        Thread.sleep(forTimeInterval: 0.01)
        store.edit("work/newest.md", text: "# Newest\nBody.\n")
        store.edit("alice.md", text: "---\ntype: contact\n---\n# Alice\nNotes.\n")

        let localSync = WorkspaceSyncCoordinator(store: store, sharingEnabled: false)
        try localSync.setSharedPathFolderSort(
            SortSpec(clauses: [SortClause(key: .updatedAt, direction: .descending)]),
            for: SettingsPathTarget(scopePath: "/work", isDirectory: true, displayTitle: "Work")
        )
        try localSync.setSharedPathFolderSort(
            SortSpec(clauses: [SortClause(key: .updatedAt, direction: .descending)]),
            for: SettingsPathTarget(scopePath: "/", isDirectory: true, displayTitle: "/")
        )
        _ = store.sidebarTree

        let sidebarBefore = store.sidebarRevisionTick
        let linkBefore = store.linkMetadataTick
        for i in 1...3 {
            store.edit("work/sub/child.md", text: "# Child\nBody edit \(i).\n")
            store.edit("alice.md", text: "---\ntype: contact\n---\n# Alice\nNotes \(i).\n")
        }
        XCTAssertEqual(store.sidebarRevisionTick, sidebarBefore)
        XCTAssertEqual(store.linkMetadataTick, linkBefore)
    }

    #if DEBUG && (targetEnvironment(simulator) || targetEnvironment(macCatalyst))
    func testSkippingSidebarRebuildOnIndexZeroEditPatchesCachedNodeUpdatedAt() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }

        let store = try WorkspaceStore(rootDirectory: root)
        store.edit("work/active.md", text: "# Active\nBody.\n")
        for i in 1...6 {
            store.edit("work/n\(i).md", text: "# N\(i)\nBody.\n")
        }
        try WorkspaceSyncCoordinator(store: store, sharingEnabled: false).setSharedPathFolderSort(
            SortSpec(clauses: [SortClause(key: .updatedAt, direction: .descending)]),
            for: SettingsPathTarget(scopePath: "/work", isDirectory: true, displayTitle: "Work")
        )
        let twoHoursAgo = Date().addingTimeInterval(-7200)
        for path in ["work/active.md", "work/n1.md", "work/n2.md", "work/n3.md", "work/n4.md", "work/n5.md", "work/n6.md"] {
            store.setReviewModifiedAt(twoHoursAgo.addingTimeInterval(path == "work/active.md" ? 60 : 0), for: path)
        }
        let initialWork = try XCTUnwrap(store.sidebarTree.first(where: { $0.logicalPath == "/work" }))
        XCTAssertEqual(initialWork.children?.first?.notePath, "work/active.md")

        let tickBefore = store.sidebarRevisionTick
        store.edit("work/active.md", text: "# Active\nFreshly edited body.\n")
        XCTAssertEqual(store.sidebarRevisionTick, tickBefore)

        let updatedWork = try XCTUnwrap(store.sidebarTree.first(where: { $0.logicalPath == "/work" }))
        let partition = WorkspaceSidebarTree.partitionSiblingsForDisplay(
            updatedWork.children ?? [],
            isExpanded: false,
            activeNotePaths: [],
            unseenPaths: [],
            liveUpdatedAtForPath: { store.modifiedAt(for: $0) }
        )
        XCTAssertTrue(partition.visibleNodes.contains(where: { $0.notePath == "work/active.md" }))
    }

    #endif

    func testSidebarSignatureInvalidatesOnPathCatalogChangeAndContactLinkSwap() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }

        let store = try WorkspaceStore(rootDirectory: root)
        store.edit("alice.md", text: "---\ntype: contact\n---\n# Alice\n")
        store.edit("bob.md", text: "# Bob\n")
        store.edit("other.md", text: "# Other\n")
        store.edit("hub.md", text: "# Hub\n[Alice](alice.md)\n[Other](other.md)\n")

        let beforeIcon = store.sidebarTree.first(where: { $0.notePath == "hub.md" })?.iconKind
        XCTAssertEqual(beforeIcon, .document)

        // Swapping contact link for non-contact link must invalidate signature and switch icon to .folder.
        store.edit("hub.md", text: "# Hub\n[Bob](bob.md)\n[Other](other.md)\n")
        let afterIcon = store.sidebarTree.first(where: { $0.notePath == "hub.md" })?.iconKind
        XCTAssertEqual(afterIcon, .folder)
    }

    func testNoteSummaryCacheInvalidatesOnRevisionTick() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }

        let store = try WorkspaceStore(rootDirectory: root)
        store.edit("home.md", text: "# Home\nInitial preview\n")

        let first = store.noteSummary(for: "home.md")
        let second = store.noteSummary(for: "home.md")
        XCTAssertEqual(first, second)
        XCTAssertEqual(first.title, "Home")
        XCTAssertEqual(first.preview, "Initial preview")

        store.edit("home.md", text: "# Updated Home\nNew preview\n")
        let third = store.noteSummary(for: "home.md")
        XCTAssertEqual(third.title, "Updated Home")
        XCTAssertEqual(third.preview, "New preview")
    }

    func testTodosRevisionTickAndLinkMetadataTickScope() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }

        let store = try WorkspaceStore(rootDirectory: root)
        store.edit("notes/prose.md", text: "# Prose\nFirst line.\n")
        store.edit("notes/tasks.md", text: "# Tasks\n- [ ] Walk dog\n")

        let baseRev = store.revisionTick
        let baseTodos = store.todosRevisionTick
        let baseLink = store.linkMetadataTick

        // Plain prose edit must bump revisionTick, but NOT todosRevisionTick or linkMetadataTick.
        store.edit("notes/prose.md", text: "# Prose\nFirst line.\nSecond paragraph.\n")
        XCTAssertGreaterThan(store.revisionTick, baseRev)
        XCTAssertEqual(store.todosRevisionTick, baseTodos)
        XCTAssertEqual(store.linkMetadataTick, baseLink)

        // Title edit on a plain prose note bumps linkMetadataTick, but NOT todosRevisionTick.
        store.edit("notes/prose.md", text: "# Renamed Prose\nFirst line.\nSecond paragraph.\n")
        XCTAssertEqual(store.todosRevisionTick, baseTodos)
        XCTAssertGreaterThan(store.linkMetadataTick, baseLink)
        let afterTitleLink = store.linkMetadataTick

        // Frontmatter edit bumps linkMetadataTick (and todosRevisionTick since any frontmatter property may be typed).
        store.edit("notes/prose.md", text: "---\nicon: 📝\n---\n# Renamed Prose\nFirst line.\n")
        XCTAssertGreaterThan(store.linkMetadataTick, afterTitleLink)
        let afterIconTodos = store.todosRevisionTick
        let afterIconLink = store.linkMetadataTick

        // Plain prose edit on a note WITH frontmatter still must NOT bump todosRevisionTick or linkMetadataTick.
        store.edit("notes/prose.md", text: "---\nicon: 📝\n---\n# Renamed Prose\nUpdated body text.\n")
        XCTAssertEqual(store.todosRevisionTick, afterIconTodos)
        XCTAssertEqual(store.linkMetadataTick, afterIconLink)

        // Frontmatter todo metadata (due) change bumps todosRevisionTick.
        store.edit("notes/prose.md", text: "---\nicon: 📝\ndue: 2026-12-30\n---\n# Renamed Prose\nUpdated body text.\n")
        XCTAssertGreaterThan(store.todosRevisionTick, baseTodos)
        let afterDueTodos = store.todosRevisionTick

        // Adding a checklist line bumps todosRevisionTick (and linkMetadataTick since hasChecklistItems changed).
        store.edit("notes/prose.md", text: "---\nicon: 📝\ndue: 2026-12-30\n---\n# Renamed Prose\n- [ ] Buy milk\n")
        XCTAssertGreaterThan(store.todosRevisionTick, afterDueTodos)
        XCTAssertGreaterThan(store.linkMetadataTick, afterIconLink)
        let afterAddChecklistTodos = store.todosRevisionTick
        let afterAddChecklistLink = store.linkMetadataTick

        // Toggling a checklist line bumps todosRevisionTick, NOT linkMetadataTick.
        store.edit("notes/prose.md", text: "---\nicon: 📝\ndue: 2026-12-30\n---\n# Renamed Prose\n- [x] Buy milk\n")
        XCTAssertGreaterThan(store.todosRevisionTick, afterAddChecklistTodos)
        XCTAssertEqual(store.linkMetadataTick, afterAddChecklistLink)
        let afterToggleTodos = store.todosRevisionTick

        // Removing the last checklist line bumps todosRevisionTick (note previously had checklists).
        store.edit("notes/prose.md", text: "---\nicon: 📝\ndue: 2026-12-30\n---\n# Renamed Prose\nAll done.\n")
        XCTAssertGreaterThan(store.todosRevisionTick, afterToggleTodos)
        let afterRemoveChecklistTodos = store.todosRevisionTick
        let afterRemoveChecklistLink = store.linkMetadataTick

        // Moving a node bumps both todosRevisionTick and linkMetadataTick.
        let tasksNode = store.sidebarTree
            .flatMap { [$0] + ($0.children ?? []) }
            .first { $0.notePath == "notes/tasks.md" }
        XCTAssertNotNil(tasksNode)
        if let tasksNode {
            XCTAssertNotNil(store.moveNode(tasksNode, toDirectory: "archive"))
        }
        XCTAssertGreaterThan(store.todosRevisionTick, afterRemoveChecklistTodos)
        XCTAssertGreaterThan(store.linkMetadataTick, afterRemoveChecklistLink)
        let afterMoveTodos = store.todosRevisionTick
        let afterMoveLink = store.linkMetadataTick

        // Soft delete bumps both todosRevisionTick and linkMetadataTick.
        try store.softDelete("notes/prose.md")
        XCTAssertGreaterThan(store.todosRevisionTick, afterMoveTodos)
        XCTAssertGreaterThan(store.linkMetadataTick, afterMoveLink)
        let afterDeleteTodos = store.todosRevisionTick
        let afterDeleteLink = store.linkMetadataTick

        // External save + reload bumps both todosRevisionTick and linkMetadataTick.
        try store.notes.saveNote(path: "notes/external.md", markdown: "# External\nFrom sync.\n")
        try store.reload()
        XCTAssertGreaterThan(store.todosRevisionTick, afterDeleteTodos)
        XCTAssertGreaterThan(store.linkMetadataTick, afterDeleteLink)
    }

    func testPlainProseEditInChecklistNoteDoesNotBumpTodosRevisionTick() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try WorkspaceStore(rootDirectory: dir)
        store.edit("notes/mixed.md", text: "# Mixed\n- [ ] Keep this task\n\nInitial prose.\n")
        let baseTodos = store.todosRevisionTick

        // Editing prose below an unchanged checklist must NOT bump todosRevisionTick.
        store.edit("notes/mixed.md", text: "# Mixed\n- [ ] Keep this task\n\nUpdated prose paragraph.\n")
        XCTAssertEqual(store.todosRevisionTick, baseTodos)

        // Modifying the checklist line itself MUST bump todosRevisionTick.
        store.edit("notes/mixed.md", text: "# Mixed\n- [x] Keep this task\n\nUpdated prose paragraph.\n")
        XCTAssertGreaterThan(store.todosRevisionTick, baseTodos)
    }

    func testFolderWatcherRecordLocalWriteSuppressesSelfTriggeredCallback() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let fileURL = root.appendingPathComponent("note.md")
        try Data("# Initial\n".utf8).write(to: fileURL)

        var changes = 0
        let watcher = FolderWatcher(rootURL: root, debounceInterval: 0.04, pollInterval: 0.1) {
            changes += 1
        }
        watcher.start()
        defer { watcher.stop() }

        try await Task.sleep(for: .milliseconds(120))
        XCTAssertEqual(changes, 0)

        // Simulate Spiti's own atomic write followed immediately by recordLocalWrite.
        try Data("# Written by Spiti\n".utf8).write(to: fileURL, options: .atomic)
        watcher.recordLocalWrite(relativePath: "note.md")
        try await Task.sleep(for: .milliseconds(220))
        XCTAssertEqual(changes, 0, "Self-originated write recorded via recordLocalWrite must not trigger FolderWatcher")

        // A real external write without recordLocalWrite must still be detected.
        try Data("# External edit\n".utf8).write(to: fileURL, options: .atomic)
        let detected = try await waitForIncrement(of: { changes }, above: 0, timeout: 1.5)
        XCTAssertTrue(detected, "Real external edit must still trigger FolderWatcher")
    }

    func testSidebarPinnedViewSummariesDefersBodyOnlyEditsUntilDebounceSettles() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try WorkspaceStore(rootDirectory: dir)
        store.pinnedViewSummariesDebounceMilliseconds = 150
        store.edit("notes/inbox.md", text: "# Inbox\nNothing here yet.\n")

        let viewPath = "views/groceries.md"
        let textView = WorkspaceView(
            id: viewPath,
            title: "Groceries",
            filter: FilterGroup(match: .all, children: [
                .rule(FilterRule(field: .text, op: .contains, value: .string("groceries")))
            ]),
            viewAs: .notes
        )
        try store.saveViewNote(textView, at: viewPath)
        try store.setPinned(true, path: viewPath, in: .default)

        // Prime sidebar summary cache and full index.
        XCTAssertEqual(store.sidebarPinnedViewSummariesByPath[viewPath.lowercased()]?.matchingCount, 0)
        _ = store.index
        let indexBuildsBefore = store.indexBuildCount

        var syncObservationInvalidated = false
        withObservationTracking {
            _ = store.paths
            _ = store.revisionTick
            _ = store.unseenPaths
        } onChange: {
            syncObservationInvalidated = true
        }
        var debouncedSummaryEvents = 0
        let summaryCancellable = store.pinnedViewSummariesSubject.sink { _ in
            debouncedSummaryEvents += 1
        }
        defer { summaryCancellable.cancel() }

        // Plain body edit matching the text filter defers the sidebar badge update while typing
        // and must NOT trigger synchronous observation invalidation or rebuild store.index.
        store.edit("notes/inbox.md", text: "# Inbox\nBuy groceries tonight.\n")
        XCTAssertFalse(
            syncObservationInvalidated,
            "Plain body edit with a pinned body-dependent View must not trigger synchronous observation invalidation"
        )
        XCTAssertEqual(
            WorkspacePaneState(selection: .note(path: "notes/inbox.md")).displayTitle(using: store),
            "Inbox"
        )
        XCTAssertEqual(
            store.indexBuildCount,
            indexBuildsBefore,
            "Tab displayTitle lookup must not trigger a full WorkspaceIndex rebuild after plain-prose edits"
        )
        XCTAssertEqual(
            store.sidebarPinnedViewSummariesByPath[viewPath.lowercased()]?.matchingCount,
            0,
            "Sidebar summary should stay cached during active body typing"
        )

        // After debounce settles, sidebar summary reflects the new count and publishes on pinnedViewSummariesSubject.
        try await Task.sleep(for: .milliseconds(260))
        XCTAssertEqual(store.sidebarPinnedViewSummariesByPath[viewPath.lowercased()]?.matchingCount, 1)
        XCTAssertGreaterThanOrEqual(debouncedSummaryEvents, 1)
    }

    func testAllLogicalPathsCacheUpdatesOnlyOnTopologyChanges() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try WorkspaceStore(rootDirectory: dir)
        store.edit("notes/alpha.md", text: "# Alpha\nInitial.\n")
        let initial = store.allLogicalPaths
        XCTAssertTrue(initial.contains("/notes/alpha"))

        // Plain prose edit preserves cached logical paths without recomputing.
        store.edit("notes/alpha.md", text: "# Alpha\nUpdated prose.\n")
        XCTAssertEqual(store.allLogicalPaths, initial)

        // Creating a new note bumps topology and updates cached logical paths.
        store.edit("notes/beta.md", text: "# Beta\nNew.\n")
        XCTAssertTrue(store.allLogicalPaths.contains("/notes/beta"))
    }

    func testUnifiedLogicalPathsCoexistingReadmeAndLiteralMd() throws {
        let storagePaths = [
            "home.md",
            "solo.md",
            "both.md",
            "both/overview.md",
            "both/overview/nested.md",
            "both/child.md",
            "projects/workout.md.md",
        ]
        let catalog = LogicalPathCatalog(storagePaths: storagePaths)

        XCTAssertEqual(catalog.logicalPath(forStorage: "home.md"), "/home")
        XCTAssertEqual(catalog.logicalPath(forStorage: "solo.md"), "/solo")
        XCTAssertEqual(catalog.logicalPath(forStorage: "both.md"), "/both")
        XCTAssertEqual(catalog.logicalPath(forStorage: "both/overview.md"), "/both/overview")
        XCTAssertEqual(catalog.logicalPath(forStorage: "both/overview/nested.md"), "/both/overview/nested")
        XCTAssertEqual(catalog.logicalPath(forStorage: "projects/workout.md.md"), "/projects/workout.md")

        XCTAssertEqual(catalog.companionDirectory(forStorage: "both/overview.md"), "both/overview")

        // LayeredSettings marks notes with companion children as directory targets, and leaf notes as non-directory targets.
        let target = LayeredSettingsResolver.target(forNotePath: "both/overview.md", title: "Overview", in: catalog)
        XCTAssertEqual(target.scopePath, "/both/overview")
        XCTAssertTrue(target.isDirectory)
        let leafTarget = LayeredSettingsResolver.target(forNotePath: "both/child.md", title: "Child", in: catalog)
        XCTAssertEqual(leafTarget.scopePath, "/both/child")
        XCTAssertFalse(leafTarget.isDirectory)

        // ViewEvaluator treats `.md` literally (never strips `.md` from prefix).
        XCTAssertTrue(ViewEvaluator.matchesPathPrefix("projects/workout.md.md", prefix: "/projects/workout.md", catalog: catalog))
        XCTAssertFalse(ViewEvaluator.matchesPathPrefix("both.md", prefix: "/both.md", catalog: catalog))
        XCTAssertTrue(ViewEvaluator.matchesPathPrefix("solo.md", prefix: "/solo", catalog: catalog))

        // Link resolution handles both storage `.md` links and logical `/path` links.
        XCTAssertEqual(catalog.resolveNoteLink("/solo", from: "home.md"), "solo.md")
        XCTAssertEqual(catalog.resolveNoteLink("both/overview.md", from: "home.md"), "both/overview.md")
        XCTAssertEqual(catalog.resolveNoteLink("/projects/workout.md", from: "home.md"), "projects/workout.md.md")

        // Sidebar tree nests `both/overview/nested.md` under `both/overview.md` beneath `both.md`,
        // and preserves literal `.md` logical paths on nodes (`projects/workout.md.md` -> `/projects/workout.md`).
        let files: [String: String] = [
            "both.md": "# Both",
            "both/overview.md": "# Overview Child",
            "both/overview/nested.md": "# Nested Under Overview",
            "projects/workout.md.md": "# Workout.md",
            "projects/workout.md/log.md": "# Workout Log",
        ]
        let index = WorkspaceIndex.build(
            paths: Array(files.keys),
            textForPath: { files[$0, default: ""] },
            modifiedAtForPath: { _ in Date() }
        )
        let tree = WorkspaceSidebarTree.build(from: index.entries, pathCatalog: index.pathCatalog) { files[$0, default: ""] }
        let bothNode = try XCTUnwrap(tree.first(where: { $0.notePath == "both.md" }))
        let overviewChild = try XCTUnwrap(bothNode.children?.first(where: { $0.notePath == "both/overview.md" }))
        XCTAssertEqual(overviewChild.logicalPath, "/both/overview")
        XCTAssertEqual(overviewChild.childDirectory, "both/overview")
        XCTAssertEqual(overviewChild.children?.map(\.notePath), ["both/overview/nested.md"])

        let projectsNode = try XCTUnwrap(tree.first(where: { $0.childDirectory == "projects" }))
        let workoutNode = try XCTUnwrap(projectsNode.children?.first(where: { $0.notePath == "projects/workout.md.md" }))
        XCTAssertEqual(workoutNode.logicalPath, "/projects/workout.md")
        XCTAssertEqual(workoutNode.childDirectory, "projects/workout.md")
        XCTAssertEqual(workoutNode.children?.map(\.notePath), ["projects/workout.md/log.md"])
        XCTAssertEqual(
            WorkspaceScope.home.relativeBreadcrumb(for: "projects/workout.md/log.md", in: index),
            "Projects › Workout.md"
        )
        // Unbacked literal `.md` directory segment still preserves `.md` in breadcrumbs.
        let unbackedIndex = WorkspaceIndex.build(
            paths: ["projects/workout.md/log.md"],
            textForPath: { _ in "# Workout Log" },
            modifiedAtForPath: { _ in Date() }
        )
        XCTAssertEqual(
            WorkspaceScope.home.relativeBreadcrumb(for: "projects/workout.md/log.md", in: unbackedIndex),
            "Projects › Workout.md"
        )
        // Bare `.md` checklist link in companion directory still hides leaf child in sidebar.
        let checklistFiles: [String: String] = [
            "project1.md": "# Project 1\n- [ ] [Budget](budget.md)\n",
            "project1/budget.md": "# Budget\nNotes only\n",
        ]
        let checklistIndex = WorkspaceIndex.build(
            paths: Array(checklistFiles.keys),
            textForPath: { checklistFiles[$0, default: ""] },
            modifiedAtForPath: { _ in Date() }
        )
        let checklistTree = WorkspaceSidebarTree.build(
            from: checklistIndex.entries,
            pathCatalog: checklistIndex.pathCatalog,
            textForPath: { checklistFiles[$0, default: ""] }
        )
        let project1Node = try XCTUnwrap(checklistTree.first(where: { $0.notePath == "project1.md" }))
        XCTAssertNil(project1Node.children)
        XCTAssertEqual(
            CommandPalettePathFormatter.uri(for: "projects/workout.md.md", in: index.pathCatalog, workspaceName: "Personal"),
            "spiti://personal/projects/workout.md"
        )
    }

    func testLogicalPathCatalogResolvesLinksInO1AcrossLargeWorkspace() {
        var storagePaths: [String] = ["home.md", "projects/spiti.md"]
        for i in 0..<500 {
            storagePaths.append("projects/spiti/work/note-\(i).md")
        }
        let catalog = LogicalPathCatalog(storagePaths: storagePaths)

        let start = CFAbsoluteTimeGetCurrent()
        for round in 0..<4 {
            for i in 0..<500 {
                let target = round.isMultiple(of: 2) ? "spiti/work/note-\(i).md" : "/projects/spiti/work/note-\(i)"
                let resolved = catalog.resolveNoteLink(target, from: "projects/spiti.md")
                XCTAssertEqual(resolved, "projects/spiti/work/note-\(i).md")
            }
        }
        let elapsed = CFAbsoluteTimeGetCurrent() - start
        XCTAssertLessThan(elapsed, 0.5, "2,000 link lookups across 500 notes should stay O(1) (took \(elapsed)s)")

        // Non-Markdown / invalid storage paths must also stay O(1) (no fallback to O(N) stateless FFI).
        let invalidStart = CFAbsoluteTimeGetCurrent()
        for _ in 0..<500 {
            XCTAssertEqual(catalog.logicalPath(forStorage: "assets/photo.png"), "/assets/photo.png")
        }
        let invalidElapsed = CFAbsoluteTimeGetCurrent() - invalidStart
        XCTAssertLessThan(invalidElapsed, 0.1, "500 non-Markdown logicalPath lookups should stay O(1) (took \(invalidElapsed)s)")
    }

    @MainActor
    func testNoteIconMapResolvesFrontmatterImageTextFolderFallbackAndLiveOverride() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("spiti-icon-map-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try WorkspaceStore(rootDirectory: dir)
        store.edit("home.md", text: "# Home\n")
        store.edit("projects/alpha.md", text: "# Alpha\n")
        store.edit("projects/beta.md", text: "---\nicon: 🔥\n---\n# Beta\n")
        store.edit("projects/gamma.md", text: "---\nicon: gamma/assets/custom.png\n---\n# Gamma\n")
        store.edit("projects/plain.md", text: "# Plain\n")

        // Create a tiny valid 1x1 PNG asset
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 2, height: 2))
        let pngData = renderer.pngData { ctx in
            UIColor.red.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 2, height: 2))
        }
        let pngFile = dir.appendingPathComponent("seed-icon.png")
        try pngData.write(to: pngFile)
        _ = try store.importAsset(fromFileURL: pngFile, atAssetPath: "projects/alpha/icon.png")
        _ = try store.importAsset(fromFileURL: pngFile, atAssetPath: "projects/gamma/assets/custom.png")

        // Folder icon.png fallback for folder README
        XCTAssertTrue(store.hasNoteIcon(forPath: "projects/alpha.md", frontmatterIcon: nil))
        XCTAssertNotNil(store.noteIconImage(forPath: "projects/alpha.md", frontmatterIcon: nil))

        // Frontmatter text/emoji icon
        XCTAssertTrue(store.hasNoteIcon(forPath: "projects/beta.md", frontmatterIcon: "🔥"))
        XCTAssertNil(store.noteIconImage(forPath: "projects/beta.md", frontmatterIcon: "🔥"))

        // Frontmatter image asset icon
        XCTAssertTrue(store.hasNoteIcon(forPath: "projects/gamma.md", frontmatterIcon: "gamma/assets/custom.png"))
        XCTAssertNotNil(store.noteIconImage(forPath: "projects/gamma.md", frontmatterIcon: "gamma/assets/custom.png"))
        XCTAssertEqual(
            store.linkMetadata.entriesByLowerPath["projects/gamma.md"]?.icon,
            "gamma/assets/custom.png"
        )

        // Companion note with frontmatter image asset icon and companion icon.png fallback
        store.edit("projects/cauce.md", text: "---\nicon: cauce/cauce-d-flow-iris.png\n---\n# Cauce\n")
        store.edit("projects/delta.md", text: "# Delta\n")
        _ = try store.importAsset(fromFileURL: pngFile, atAssetPath: "projects/cauce/cauce-d-flow-iris.png")
        _ = try store.importAsset(fromFileURL: pngFile, atAssetPath: "projects/delta/icon.png")

        let cauceEntry = store.linkMetadata.entriesByLowerPath["projects/cauce.md"]
        XCTAssertEqual(cauceEntry?.icon, "cauce/cauce-d-flow-iris.png")
        XCTAssertNotNil(store.noteIconImage(forPath: "projects/cauce.md", frontmatterIcon: cauceEntry?.icon))
        XCTAssertNotNil(store.noteIconImage(forPath: "projects/delta.md", frontmatterIcon: nil))

        // Plain note with no icon
        XCTAssertFalse(store.hasNoteIcon(forPath: "projects/plain.md", frontmatterIcon: nil))
        XCTAssertNil(store.noteIconImage(forPath: "projects/plain.md", frontmatterIcon: nil))

        // Live-edited override before index changes
        XCTAssertTrue(store.hasNoteIcon(forPath: "projects/plain.md", frontmatterIcon: "⭐️"))
        XCTAssertNil(store.noteIconImage(forPath: "projects/plain.md", frontmatterIcon: "⭐️"))

        // Unresolvable or whitespace-padded image paths must never be misclassified as text icons
        for unresolvableImageIcon in [
            "https://example.com/logo.png",
            "../../../outside.png",
            ".hidden.png",
        ] {
            XCTAssertNil(store.resolvedNoteIcon(forPath: "projects/plain.md", frontmatterIcon: unresolvableImageIcon))
            XCTAssertFalse(store.hasNoteIcon(forPath: "projects/plain.md", frontmatterIcon: unresolvableImageIcon))
            XCTAssertNil(store.noteIconImage(forPath: "projects/plain.md", frontmatterIcon: unresolvableImageIcon))
        }
        XCTAssertEqual(
            store.resolvedNoteIcon(forPath: "projects/plain.md", frontmatterIcon: "  assets/missing.png  "),
            .imageAsset("projects/assets/missing.png")
        )
        XCTAssertFalse(store.hasNoteIcon(forPath: "projects/plain.md", frontmatterIcon: "  assets/missing.png  "))
        XCTAssertNil(store.noteIconImage(forPath: "projects/plain.md", frontmatterIcon: "  assets/missing.png  "))
    }

    func testDirectoryCardsReordersWhenPropertyTypeChanges() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }

        let store = try WorkspaceStore(rootDirectory: root)
        store.edit("projects.md", text: "# Projects\n")
        store.edit("projects/flag.md", text: "---\nlabel: true\n---\n# Flag\n")
        store.edit("projects/alpha.md", text: "---\nlabel: alpha\n---\n# Alpha\n")
        let sort = SortSpec(key: .property("label"), direction: .ascending)

        XCTAssertEqual(
            store.directoryCards(forDocumentPath: "projects.md", sort: sort).map(\.path),
            ["projects/flag.md", "projects/alpha.md"]
        )

        try store.setPropertyType(.string, forKey: "label")

        XCTAssertEqual(
            store.directoryCards(forDocumentPath: "projects.md", sort: sort).map(\.path),
            ["projects/alpha.md", "projects/flag.md"]
        )
    }

    #if DEBUG && (targetEnvironment(simulator) || targetEnvironment(macCatalyst))
    func testDirectoryCardsReordersWhenMemberNamesChange() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }

        let store = try WorkspaceStore(rootDirectory: root)
        let first = UUID()
        let second = UUID()
        func setRoster(firstName: String, secondName: String, firstAvatar: Data? = nil) {
            store.setReviewRoster(HouseholdRoster(
                currentMemberID: first,
                members: [
                    HouseholdMember(
                        id: first, name: firstName, detail: nil, active: true, avatarData: firstAvatar
                    ),
                    HouseholdMember(id: second, name: secondName, detail: nil, active: true),
                ]
            ))
        }

        setRoster(firstName: "Amy", secondName: "Zoe")
        try store.setPropertyType(.entityMember, forKey: "reviewer")
        store.edit("projects.md", text: "# Projects\n")
        store.edit("projects/first.md", text: "---\nreviewer: \"[@Zoe](household-member:\(first.uuidString))\"\n---\n# First\n")
        store.edit("projects/second.md", text: "---\nreviewer: \"[@Amy](household-member:\(second.uuidString))\"\n---\n# Second\n")
        let sort = SortSpec(key: .property("reviewer"), direction: .ascending)

        XCTAssertEqual(
            store.directoryCards(forDocumentPath: "projects.md", sort: sort).map(\.path),
            ["projects/first.md", "projects/second.md"]
        )

        let cachedSortRevisions = [store.sidebarRevisionTick, store.todosRevisionTick, store.linkMetadataTick]
        setRoster(firstName: "Amy", secondName: "Zoe", firstAvatar: Data([1]))
        XCTAssertEqual(
            [store.sidebarRevisionTick, store.todosRevisionTick, store.linkMetadataTick],
            cachedSortRevisions
        )

        setRoster(firstName: "Zoe", secondName: "Amy")

        XCTAssertEqual(
            store.directoryCards(forDocumentPath: "projects.md", sort: sort).map(\.path),
            ["projects/second.md", "projects/first.md"]
        )
    }
    #endif

    func testDirectoryTopologyRevisionAndLinkMetadataProseTypingHotPathIsolation() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("spiti-topology-rev-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let store = try WorkspaceStore(rootDirectory: root)
        store.edit("home.md", text: "# Home\nIntro prose.\n")
        store.edit("projects/spiti.md", text: "---\nicon: 🏠\n---\n# Spiti\nNotes body.\n")
        store.edit("projects/spiti/alpha.md", text: "# Alpha\n")
        store.edit("projects/spiti/beta.md", text: "# Beta\n")

        let baseTopology = store.directoryTopologyRevision
        let baseLinkMeta = store.linkMetadataTick
        let baseRev = store.revisionTick
        let baseIndexBuilds = store.indexBuildCount
        let basePageBuilds = store.indexPageBuildCount

        // Link, directory, icon, archive, hidden, and property-key queries must stay off `store.index`.
        _ = store.noteIconImage(forPath: "projects/spiti.md", frontmatterIcon: "🏠")
        _ = store.hasNoteIcon(forPath: "projects/spiti.md", frontmatterIcon: "🏠")
        XCTAssertFalse(store.isHidden(notePath: "projects/spiti/alpha.md"))
        XCTAssertFalse(store.isViewNote("projects/spiti.md"))
        _ = store.allViews
        XCTAssertFalse(store.isArchived(path: "projects/spiti/alpha.md"))
        XCTAssertNil(store.archivedAncestorPath(for: "projects/spiti/alpha.md"))
        XCTAssertEqual(store.linkedNoteSummary("spiti/alpha.md", from: "projects/spiti.md")?.path, "projects/spiti/alpha.md")
        XCTAssertEqual(
            store.directoryCards(forDocumentPath: "projects/spiti.md").map(\.path),
            ["projects/spiti/beta.md", "projects/spiti/alpha.md"]
        )
        XCTAssertEqual(store.matchingLinkCandidates(query: "Alpha", excludingPath: "home.md").map(\.path), ["projects/spiti/alpha.md"])
        _ = store.linkMetadataAllPropertyKeys

        XCTAssertEqual(store.indexBuildCount, baseIndexBuilds)
        XCTAssertEqual(store.indexPageBuildCount, basePageBuilds)

        // Plain-prose edits bump revisionTick ONLY — never directoryTopologyRevision, linkMetadataTick, or store.index.
        store.edit("projects/spiti.md", text: "---\nicon: 🏠\n---\n# Spiti\nTyping word one.\n")
        store.edit("projects/spiti.md", text: "---\nicon: 🏠\n---\n# Spiti\nTyping word one and word two.\n")
        XCTAssertGreaterThan(store.revisionTick, baseRev)
        XCTAssertEqual(store.directoryTopologyRevision, baseTopology)
        XCTAssertEqual(store.linkMetadataTick, baseLinkMeta)

        // Repeating link/directory/icon lookups after debounced prose edits triggers 0 index rebuilds.
        XCTAssertEqual(store.linkedNoteSummary("spiti/alpha.md", from: "projects/spiti.md")?.path, "projects/spiti/alpha.md")
        XCTAssertEqual(store.directoryCards(forDocumentPath: "projects/spiti.md").count, 2)
        XCTAssertEqual(store.indexBuildCount, baseIndexBuilds)
        XCTAssertEqual(store.indexPageBuildCount, basePageBuilds)

        // Editing title or icon updates linkMetadataTick (and resolved metadata) WITHOUT bumping directoryTopologyRevision.
        store.edit("projects/spiti/alpha.md", text: "---\nicon: ✨\n---\n# Alpha Renamed\n")
        XCTAssertGreaterThan(store.linkMetadataTick, baseLinkMeta)
        XCTAssertEqual(store.directoryTopologyRevision, baseTopology)
        XCTAssertEqual(store.linkedNoteSummary("spiti/alpha.md", from: "projects/spiti.md")?.title, "Alpha Renamed")
        XCTAssertEqual(store.linkedNoteSummary("spiti/alpha.md", from: "projects/spiti.md")?.icon, "✨")
        XCTAssertEqual(store.indexBuildCount, baseIndexBuilds)
        XCTAssertEqual(store.indexPageBuildCount, basePageBuilds)

        // Path addition bumps directoryTopologyRevision.
        var lastTopology = store.directoryTopologyRevision
        store.edit("projects/spiti/gamma.md", text: "# Gamma\n")
        XCTAssertGreaterThan(store.directoryTopologyRevision, lastTopology)
        lastTopology = store.directoryTopologyRevision

        // isContact change bumps directoryTopologyRevision.
        store.edit("projects/spiti/gamma.md", text: "---\ntype: contact\n---\n# Gamma\n")
        XCTAssertGreaterThan(store.directoryTopologyRevision, lastTopology)
        lastTopology = store.directoryTopologyRevision

        // Archive / unarchive change bumps directoryTopologyRevision.
        store.edit("projects/spiti/gamma.md", text: "---\ntype: contact\narchived: true\n---\n# Gamma\n")
        XCTAssertGreaterThan(store.directoryTopologyRevision, lastTopology)
        lastTopology = store.directoryTopologyRevision
        store.edit("projects/spiti/gamma.md", text: "---\ntype: contact\n---\n# Gamma\n")
        XCTAssertGreaterThan(store.directoryTopologyRevision, lastTopology)
        lastTopology = store.directoryTopologyRevision

        // showHiddenPaths, per-path hidden, folder sort, folder collapse window all bump directoryTopologyRevision.
        store.toggleShowHiddenPaths()
        XCTAssertGreaterThan(store.directoryTopologyRevision, lastTopology)
        lastTopology = store.directoryTopologyRevision

        let localSync = WorkspaceSyncCoordinator(store: store, sharingEnabled: false)
        try localSync.setSharedPathHidden(true, for: SettingsPathTarget(scopePath: "/projects/spiti/beta", isDirectory: false, displayTitle: "Beta"))
        XCTAssertGreaterThan(store.directoryTopologyRevision, lastTopology)
        lastTopology = store.directoryTopologyRevision

        try localSync.setSharedPathFolderSort(
            SortSpec(key: .createdAt, direction: .ascending),
            for: SettingsPathTarget(scopePath: "/projects/spiti", isDirectory: true, displayTitle: "Spiti")
        )
        XCTAssertGreaterThan(store.directoryTopologyRevision, lastTopology)
        lastTopology = store.directoryTopologyRevision

        try localSync.setSharedPathFolderCollapseWindow(.oneWeek, for: SettingsPathTarget(scopePath: "/projects/spiti", isDirectory: true, displayTitle: "Spiti"))
        XCTAssertGreaterThan(store.directoryTopologyRevision, lastTopology)
        lastTopology = store.directoryTopologyRevision

        // Move (regular note in sidebarTree) and softDelete bump directoryTopologyRevision.
        store.edit("projects/spiti/movable.md", text: "# Movable\n")
        lastTopology = store.directoryTopologyRevision
        if let movableNode = WorkspaceSidebarTree.node(forNotePath: "projects/spiti/movable.md", in: store.sidebarTree) {
            XCTAssertNotNil(store.moveNode(movableNode, toDirectory: "archive"))
            XCTAssertGreaterThan(store.directoryTopologyRevision, lastTopology)
            lastTopology = store.directoryTopologyRevision
        } else {
            XCTFail("Expected movable node in sidebarTree")
        }

        try store.softDelete("projects/spiti/alpha.md")
        XCTAssertGreaterThan(store.directoryTopologyRevision, lastTopology)

        XCTAssertEqual(store.indexBuildCount, baseIndexBuilds)
        XCTAssertEqual(store.indexPageBuildCount, basePageBuilds)
    }

    func testHiddenSettingsSignatureFastCheckMatchesResolver() {
        var rootNode = SettingsNode()
        rootNode.isHidden = false
        var secretNode = SettingsNode()
        secretNode.isHidden = true
        var visibleChild = SettingsNode()
        visibleChild.isHidden = false
        secretNode.setChild(visibleChild, named: "public")
        let shared: [String: SettingsNode] = [
            "/": rootNode,
            "/secret": secretNode,
        ]
        let sig = LayeredSettingsResolver.HiddenSettingsSignature(
            shared: shared
        )
        for path in ["/", "/normal", "/secret", "/Secret/", "/secret/nested/doc", "/secret/public", "/secret/public/child"] {
            let expected = LayeredSettingsResolver.resolveHidden(
                path: path,
                shared: shared
            ).value
            XCTAssertEqual(sig.isHidden(scopePath: path), expected, "Mismatch for \(path)")
        }
    }

    @MainActor
    func testStoredViewRejectsInvalidRuleInsteadOfReturningEveryNote() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("spiti-invalid-view-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try WorkspaceStore(rootDirectory: dir)
        store.edit("note.md", text: "# Ordinary note\n")
        store.edit("views/broken.md", text: "---\ntype: view\n---\n# Broken\n\n```spiti-view\n{\"where\":[\"text\",\"contains\"]}\n```\n")

        guard case .invalidDefinition = store.resolveView(at: "views/broken.md") else {
            return XCTFail("Expected the stored View to reject a rule with no operand")
        }
        XCTAssertNotNil(store.view(at: "views/broken.md"))
    }

    @MainActor
    func testArchiveStatusCacheUpdatesAcrossBodyEditsAndArchiveToggle() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("spiti-archive-cache-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try WorkspaceStore(rootDirectory: dir)
        store.edit("projects/alpha.md", text: "# Alpha\n\nBody\n")
        store.edit("projects/alpha/child.md", text: "# Child\n\nText\n")

        XCTAssertFalse(store.isArchived(path: "projects/alpha.md"))
        XCTAssertFalse(store.isArchived(path: "projects/alpha/child.md"))

        // Plain body edit preserves non-archived state
        store.edit("projects/alpha/child.md", text: "# Child\n\nText updated\n")
        XCTAssertFalse(store.isArchived(path: "projects/alpha/child.md"))

        // Archiving parent propagates to child via cache invalidation
        try store.setArchived(true, path: "projects/alpha.md")
        XCTAssertTrue(store.isDirectlyArchived(path: "projects/alpha.md"))
        XCTAssertTrue(store.isArchived(path: "projects/alpha/child.md"))
        XCTAssertEqual(store.archivedAncestorPath(for: "projects/alpha/child.md"), "projects/alpha.md")

        // Unarchiving parent clears child archived state
        try store.setArchived(false, path: "projects/alpha.md")
        XCTAssertFalse(store.isDirectlyArchived(path: "projects/alpha.md"))
        XCTAssertFalse(store.isArchived(path: "projects/alpha/child.md"))
        XCTAssertNil(store.archivedAncestorPath(for: "projects/alpha/child.md"))
    }

    @MainActor
    func testInterrogateHiddenSettingsSignatureMatchesResolverAndLinkMetadataOnParentChildOverride() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("spiti-hidden-override-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try WorkspaceStore(rootDirectory: dir)
        // Ensure hasAnyHiddenPaths is true regardless of dictionary order.
        var alwaysHidden = SettingsNode()
        alwaysHidden.isHidden = true
        try PathSettingsBridge.save(path: "/always-hidden", node: alwaysHidden, to: store.notes)

        for i in 0..<20 {
            let parent = "p\(i)"
            store.edit("\(parent)/secret.md", text: "# Secret \(i)\n")
            var parentNode = SettingsNode()
            var childHidden = SettingsNode()
            childHidden.isHidden = true
            parentNode.setChild(childHidden, named: "secret")
            try PathSettingsBridge.save(path: "/\(parent)", node: parentNode, to: store.notes)

            var dirVisible = SettingsNode()
            dirVisible.isHidden = false
            try PathSettingsBridge.save(path: "/\(parent)/secret", node: dirVisible, to: store.notes)
        }
        try store.reload()

        for i in 0..<20 {
            let parent = "p\(i)"
            let notePath = "\(parent)/secret.md"
            let expected = store.isHidden(scopePath: "/\(parent)/secret")
            XCTAssertFalse(expected)
            XCTAssertEqual(store.linkMetadataEntry(forPath: notePath)?.isHidden, expected)
            XCTAssertEqual(
                store.index.entry(forPath: notePath)?.isHidden,
                expected,
                "store.index disagreed with resolveHidden/linkMetadata for \(notePath)"
            )
        }
    }

    func testInterrogateHiddenSettingsSignatureHandlesUnnormalizedScopePaths() {
        var secretNode = SettingsNode()
        secretNode.isHidden = true
        let shared: [String: SettingsNode] = ["/secret": secretNode]
        let sig = LayeredSettingsResolver.HiddenSettingsSignature(
            shared: shared
        )
        for path in ["secret", " /secret ", "/secret//nested"] {
            let expected = LayeredSettingsResolver.resolveHidden(
                path: path,
                shared: shared
            ).value
            XCTAssertEqual(sig.isHidden(scopePath: path), expected, "Mismatch for \(path)")
        }
    }

    @MainActor
    func testStartPageDefaultsToHomePersistsCustomStartPageAndFallsBackWhenMissing() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("spiti-start-page-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try WorkspaceStore(rootDirectory: dir)
        try store.notes.createGroup(name: "Personal", displayName: "Pablo", localFixture: true)
        store.seedStarterHomeIfEmpty(groupName: "Personal")
        try store.reload()

        XCTAssertEqual(store.startPageLogicalPath, "/home")
        XCTAssertEqual(store.resolvedStartPageStoragePath, "home.md")

        try store.persistNote(atStoragePath: "dashboard.md", markdown: "# Dashboard\n")
        try store.setStartPage(logicalPath: "/dashboard")
        XCTAssertEqual(store.startPageLogicalPath, "/dashboard")
        XCTAssertEqual(store.resolvedStartPageStoragePath, "dashboard.md")

        // Deleting the configured start page falls back cleanly to /home.
        try store.softDelete(["dashboard.md"])
        XCTAssertEqual(store.resolvedStartPageStoragePath, "home.md")

        // Deleting /home falls back cleanly to the first remaining top-level page.
        try store.persistNote(atStoragePath: "books.md", markdown: "# Books\n")
        try store.softDelete(["home.md"])
        XCTAssertEqual(store.resolvedStartPageStoragePath, "books.md")
    }

    @MainActor
    func testGroupPresenceHeartbeatDoesNotFireSynchronousObjectWillChange() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("spiti-presence-perf-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try WorkspaceStore(rootDirectory: dir)
        try store.notes.createGroup(name: "Personal", displayName: "Pablo", localFixture: true)
        try store.persistNote(atStoragePath: "home.md", markdown: "# Home\n\nHello\n")

        var observationInvalidated = false
        withObservationTracking {
            _ = store.paths
            _ = store.revisionTick
            _ = store.unseenPaths
        } onChange: {
            observationInvalidated = true
        }

        store.updateGroupPresence(
            infoByPath: ["home.md": NotePresenceInfo(activeCount: 1, lastSeenAt: Date())],
            activeByPath: [:]
        )
        XCTAssertFalse(
            observationInvalidated,
            "Presence heartbeats must not synchronously invalidate WorkspaceStore catalog observation and rebuild WorkspaceSplitView/toolbar"
        )
        XCTAssertEqual(store.presenceByPath["home.md"]?.activeCount, 1)
    }

    @MainActor
    func testApplyEditorEditAsyncRunsOffMainActorInFIFOOrderAndConverges() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try WorkspaceStore(rootDirectory: root)

        let path = "async-edits.md"
        let initial = "# Async\n\nInitial\n"
        store.edit(path, text: initial)
        let initialSnapshot = try XCTUnwrap(
            store.editorSnapshot(for: path, displaying: NoteDocument(initial).body)
        )
        let commitSeqBefore = store.lastObservedCommitSeq

        let edits = [
            "# Async\n\nStep 1\n",
            "# Async\n\nStep 1 -> Step 2\n",
            "# Async\n\nStep 1 -> Step 2 -> Step 3\n",
            "# Async\n\nStep 1 -> Step 2 -> Step 3 -> Step 4\n",
            "# Async\n\nFinal converged edit\n",
        ]
        for markdown in edits {
            store.applyEditorEditAsync(path, from: initialSnapshot, markdown: markdown)
        }

        // Optimistic read reflects the latest queued edit immediately on MainActor.
        XCTAssertEqual(store.text(for: path), edits.last)

        await store.flushNoteWrites(path: path)

        XCTAssertNil(store.inFlightAsyncEdits[path])
        XCTAssertEqual(store.text(for: path), edits.last)
        let finalSnapshot = try XCTUnwrap(store.editorSnapshots[path])
        XCTAssertEqual(finalSnapshot.markdown, edits.last)
        XCTAssertFalse(finalSnapshot.base === initialSnapshot.base)
        XCTAssertGreaterThan(store.lastObservedCommitSeq, commitSeqBefore)

        let persisted = try store.notes.noteEditSnapshot(path: path)
        XCTAssertEqual(persisted.markdown, edits.last)
    }

    @MainActor
    func testNoteWriteActorSerializesPerPathCoalescesAndRunsOffMainThread() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try WorkspaceStore(rootDirectory: root)

        let path = "coalesce.md"
        let initial = "# Coalesce\n\nStart\n"
        store.edit(path, text: initial)
        let initialSnapshot = try store.notes.noteEditSnapshot(path: path)

        final class Probe: @unchecked Sendable {
            let lock = NSLock()
            let firstWriteStarted = DispatchSemaphore(value: 0)
            let releaseFirstWrite = DispatchSemaphore(value: 0)
            var activeCount = 0
            var maxConcurrent = 0
            var sawMainThread = false
            var recordedMarkdowns: [String] = []
            var recordedBaseIDs: [ObjectIdentifier] = []
            var firstSavedBaseID: ObjectIdentifier?
        }

        let probe = Probe()
        let actor = NoteWriteActor { notes, targetPath, snapshot, markdown in
            probe.lock.lock()
            let callIndex = probe.recordedMarkdowns.count
            probe.activeCount += 1
            probe.maxConcurrent = max(probe.maxConcurrent, probe.activeCount)
            if Thread.isMainThread { probe.sawMainThread = true }
            probe.recordedMarkdowns.append(markdown)
            probe.recordedBaseIDs.append(ObjectIdentifier(snapshot.base))
            probe.lock.unlock()

            if callIndex == 0 {
                probe.firstWriteStarted.signal()
                probe.releaseFirstWrite.wait()
            }

            let result = try notes.applyNoteEdit(path: targetPath, snapshot: snapshot, markdown: markdown)

            probe.lock.lock()
            if callIndex == 0 {
                probe.firstSavedBaseID = ObjectIdentifier(result.snapshot.base)
            }
            probe.activeCount -= 1
            probe.lock.unlock()
            return result
        }

        let notes = store.notes
        let t1 = Task {
            try await actor.enqueue(path: path, snapshot: initialSnapshot, markdown: "# Coalesce\n\nEdit 1\n", notes: notes)
        }
        await Task.detached { probe.firstWriteStarted.wait() }.value

        // Queue Edit 2 and Edit 3 in order while Edit 1 is blocked in flight.
        let t2 = Task {
            try await actor.enqueue(path: path, snapshot: initialSnapshot, markdown: "# Coalesce\n\nEdit 2\n", notes: notes)
        }
        try await Task.sleep(for: .milliseconds(10))
        let t3 = Task {
            try await actor.enqueue(path: path, snapshot: initialSnapshot, markdown: "# Coalesce\n\nEdit 3\n", notes: notes)
        }
        try await Task.sleep(for: .milliseconds(10))
        probe.releaseFirstWrite.signal()

        let r1 = try await t1.value
        let r2 = try await t2.value
        let r3 = try await t3.value
        await actor.flush(path: path)

        XCTAssertFalse(probe.sawMainThread, "NoteWriteActor must run applyNoteEdit off the main thread")
        XCTAssertEqual(probe.maxConcurrent, 1, "NoteWriteActor must never run overlapping writes for the same path")
        XCTAssertEqual(
            probe.recordedMarkdowns,
            ["# Coalesce\n\nEdit 1\n", "# Coalesce\n\nEdit 3\n"],
            "Intermediate edit while write #1 is in flight must coalesce with the latest edit"
        )
        XCTAssertEqual(probe.recordedBaseIDs[1], probe.firstSavedBaseID)
        XCTAssertEqual(r1.snapshot.markdown, "# Coalesce\n\nEdit 1\n")
        XCTAssertEqual(r2.snapshot.markdown, "# Coalesce\n\nEdit 3\n")
        XCTAssertEqual(r3.snapshot.markdown, "# Coalesce\n\nEdit 3\n")
        let persisted = try store.notes.noteEditSnapshot(path: path)
        XCTAssertEqual(persisted.markdown, "# Coalesce\n\nEdit 3\n")
    }
}

@MainActor
final class ObservableReactivityRegressionTests: XCTestCase {
    private func makeTempStore() throws -> (WorkspaceStore, URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let store = try WorkspaceStore(rootDirectory: root)
        return (store, root)
    }

    private func mountInWindow<V: View>(
        _ view: V,
        size: CGSize = CGSize(width: 900, height: 700)
    ) -> (UIWindow, UIHostingController<V>) {
        let host = UIHostingController(rootView: view)
        let window = UIWindow(frame: CGRect(origin: .zero, size: size))
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.frame = window.bounds
        host.view.setNeedsLayout()
        host.view.layoutIfNeeded()
        pump(host, seconds: 0.1)
        return (window, host)
    }

    private func pump(_ vc: UIViewController, seconds: TimeInterval = 0.15) {
        vc.view.setNeedsLayout()
        vc.view.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
        vc.view.setNeedsLayout()
        vc.view.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
    }

    private func allViewControllers(from root: UIViewController) -> [UIViewController] {
        var result: [UIViewController] = [root]
        for child in root.children {
            result.append(contentsOf: allViewControllers(from: child))
        }
        if let presented = root.presentedViewController {
            result.append(contentsOf: allViewControllers(from: presented))
        }
        return result
    }

    private func allViews(in root: UIView) -> [UIView] {
        var result: [UIView] = [root]
        for sub in root.subviews {
            result.append(contentsOf: allViews(in: sub))
        }
        return result
    }

    func testWorkspaceSettingsStoreWarmCachePreservesObservationTracking() throws {
        let (store, root) = try makeTempStore()
        defer { try? FileManager.default.removeItem(at: root) }
        let sync = WorkspaceSyncCoordinator(store: store, sharingEnabled: false)
        store.edit("work/doc.md", text: "# Doc\nBody\n")

        XCTAssertTrue(store.resolvedPinnedCommands(forNotePath: "work/doc.md").isEmpty)
        var pinnedInvalidated = false
        withObservationTracking {
            _ = store.resolvedPinnedCommands(forNotePath: "work/doc.md")
        } onChange: {
            pinnedInvalidated = true
        }

        let target = SettingsPathTarget(scopePath: "/work", isDirectory: true, displayTitle: "work")
        try store.setSharedPathPinnedCommands([CommandID.newNote], for: target)
        XCTAssertEqual(store.resolvedPinnedCommands(forNotePath: "work/doc.md").count, 1)
        XCTAssertTrue(pinnedInvalidated)

        XCTAssertFalse(store.hasAnyHiddenPaths)
        XCTAssertFalse(store.isHidden(scopePath: "/work"))
        var hiddenInvalidated = false
        withObservationTracking {
            _ = store.hasAnyHiddenPaths
            _ = store.isHidden(scopePath: "/work")
        } onChange: {
            hiddenInvalidated = true
        }

        try sync.setSharedPathHidden(true, for: target)
        XCTAssertTrue(store.hasAnyHiddenPaths)
        XCTAssertTrue(store.isHidden(scopePath: "/work"))
        XCTAssertTrue(hiddenInvalidated)
    }

    func testPathSettingsPinnedCommandsInheritOrderAndClear() throws {
        let (store, root) = try makeTempStore()
        defer { try? FileManager.default.removeItem(at: root) }
        let rootTarget = SettingsPathTarget(scopePath: "/", isDirectory: true, displayTitle: "Workspace Root")
        let projectsTarget = SettingsPathTarget(scopePath: "/Projects", isDirectory: true, displayTitle: "Projects")
        let tripTarget = SettingsPathTarget(scopePath: "/Projects/Trip", isDirectory: false, displayTitle: "Trip")

        try store.setSharedPathPinnedCommands([CommandID.goHome], for: rootTarget)
        try store.setSharedPathPinnedCommands([CommandID.layoutSwitch, CommandID.goHome], for: projectsTarget)
        let scope = CanonicalLogicalPath(tripTarget.scopePath)
        XCTAssertEqual(store.resolvedPinnedCommands(in: scope).map(\.target), [
            .command(id: CommandID.layoutSwitch), .command(id: CommandID.goHome),
        ])

        try store.setSharedPathPinnedCommands([CommandID.newNote], for: tripTarget)
        XCTAssertEqual(store.resolvedPinnedCommands(in: scope).map(\.target), [
            .command(id: CommandID.newNote), .command(id: CommandID.layoutSwitch), .command(id: CommandID.goHome),
        ])

        try store.setSharedPathPinnedCommands(nil, for: tripTarget)
        XCTAssertNil(store.explicitPinnedCommandIDs(for: tripTarget))
        XCTAssertEqual(store.resolvedPinnedCommands(in: scope).map(\.target), [
            .command(id: CommandID.layoutSwitch), .command(id: CommandID.goHome),
        ])
    }

    @Observable
    fileprivate final class SplitSelectionDriver {
        var selection: WorkspaceSidebarSelection? = .note(path: "alpha.md")
    }

    private struct SplitHostWrapper: View {
        let store: WorkspaceStore
        let sync: WorkspaceSyncCoordinator
        let driver: SplitSelectionDriver
        @State private var detailNavPath: [WorkspaceDestination] = []
        @State private var pendingAutoFocusPath: String? = nil
        @State private var searchQuery = ""
        @State private var searchSelectedTags: Set<String> = []
        @State private var pendingSearchFocus = false

        var body: some View {
            WorkspaceSplitView(
                store: store,
                sync: sync,
                joinedGroups: [],
                activeGroupLocation: .workspace(UUID()),
                selection: Binding(
                    get: { driver.selection },
                    set: { driver.selection = $0 }
                ),
                detailNavPath: $detailNavPath,
                pendingAutoFocusPath: $pendingAutoFocusPath,
                searchQuery: $searchQuery,
                searchSelectedTags: $searchSelectedTags,
                pendingSearchFocus: $pendingSearchFocus,
                onShowSettings: {},
                onShowSearch: { _, _ in },
                onOpenEntry: { _ in },
                onCreateNote: { _ in },
                onSelectHistoryTarget: { _ in },
                canGoBack: false,
                canGoForward: false,
                onGoBack: {},
                onGoForward: {}
            )
        }
    }

    func testWorkspaceSplitViewSidebarUpdatesWhenFolderSortChanges() throws {
        let (store, root) = try makeTempStore()
        defer { try? FileManager.default.removeItem(at: root) }
        let sync = WorkspaceSyncCoordinator(store: store, sharingEnabled: false)
        store.edit("alpha.md", text: "# Alpha\n")
        store.edit("zeta.md", text: "# Zeta\n")

        let driver = SplitSelectionDriver()
        let (window, host) = mountInWindow(
            SplitHostWrapper(store: store, sync: sync, driver: driver),
            size: CGSize(width: 1100, height: 800)
        )
        defer { window.isHidden = true }

        let outlineVC = try XCTUnwrap(
            allViewControllers(from: host).compactMap { $0 as? WorkspaceSidebarOutlineController }.first
        )
        XCTAssertEqual(outlineVC.visibleNoteRowPathsForTesting, ["alpha.md", "zeta.md"])

        driver.selection = .note(path: "zeta.md")
        pump(host, seconds: 0.15)

        try WorkspaceSyncCoordinator(store: store, sharingEnabled: false).setSharedPathFolderSort(
            SortSpec(key: .title, direction: .descending),
            for: SettingsPathTarget(scopePath: "/", isDirectory: true, displayTitle: "/")
        )
        XCTAssertEqual(store.sidebarTree.map(\.notePath), ["zeta.md", "alpha.md"])

        pump(host, seconds: 0.25)
        XCTAssertEqual(outlineVC.visibleNoteRowPathsForTesting, ["zeta.md", "alpha.md"])
    }

    func testFilterPathCriterionViewUpdatesWhenNoteCreatedOnWarmSidebarTree() throws {
        let (store, root) = try makeTempStore()
        defer { try? FileManager.default.removeItem(at: root) }
        store.edit("alpha.md", text: "# Alpha\n")
        XCTAssertEqual(store.sidebarTree.map(\.notePath), ["alpha.md"])

        struct PickerHost: View {
            let store: WorkspaceStore
            @State private var state = FilterCriterionEditorState(
                existingRuleID: nil,
                field: .path,
                initialRule: nil
            )
            @State private var searchText = ""

            var body: some View {
                FilterPathCriterionView(
                    store: store,
                    state: $state,
                    searchText: $searchText,
                    englishPreview: nil
                )
            }
        }

        let (window, host) = mountInWindow(PickerHost(store: store), size: CGSize(width: 420, height: 640))
        defer { window.isHidden = true }

        let outlineVC = try XCTUnwrap(
            allViewControllers(from: host).compactMap { $0 as? WorkspaceSidebarOutlineController }.first
        )
        XCTAssertEqual(outlineVC.visibleNoteRowPathsForTesting, ["alpha.md"])

        store.edit("beta.md", text: "# Beta\n")
        pump(host, seconds: 0.25)
        XCTAssertEqual(outlineVC.visibleNoteRowPathsForTesting, ["alpha.md", "beta.md"])
    }

    func testSyncOpenPathTracksLivePresenceForInactiveSplitPane() throws {
        let (store, root) = try makeTempStore()
        defer { try? FileManager.default.removeItem(at: root) }
        let sync = WorkspaceSyncCoordinator(store: store, sharingEnabled: false)
        store.edit("a.md", text: "# A\nBody A\n")
        store.edit("b.md", text: "# B\nBody B\n")
        sync.showNote("a.md", editing: false)

        var openPathInvalidated = false
        withObservationTracking {
            let markers = ("b.md" == sync.openPath) ? sync.liveMarkers : []
            let highlights = ("b.md" == sync.openPath) ? sync.liveHighlights : []
            _ = (markers, highlights)
        } onChange: {
            openPathInvalidated = true
        }

        let screen = WorkspaceDocumentScreen(
            path: "b.md",
            autoFocus: false,
            showsBackButton: false,
            store: store,
            sync: sync,
            onNavigate: { _ in },
            onNavigateBack: {},
            onJumpToHierarchy: { _ in },
            onOpenTagSearch: { _ in },
            isActivePane: false
        )
        let (window, host) = mountInWindow(screen, size: CGSize(width: 600, height: 700))
        defer { window.isHidden = true }

        let marker = LiveCollaboratorMarker(
            endpoint: "peer-1",
            name: "Alice",
            editing: true,
            range: 0..<4,
            showNameUntil: ContinuousClock.now + .seconds(10)
        )
        let highlight = AuthoredRange(author: "Alice", range: 0..<4)
        sync.showNote("b.md", editing: false)
        sync.setReviewLivePresence(path: "b.md", markers: [marker], highlights: [highlight])
        pump(host, seconds: 0.25)

        XCTAssertTrue(openPathInvalidated)
        let overlays = allViews(in: host.view).compactMap { $0 as? CollaboratorMarkerOverlay }
        let anyOverlayHasMarkers = overlays.contains { overlay in
            let mirror = Mirror(reflecting: overlay)
            if let markers = mirror.children.first(where: { $0.label == "markers" })?.value as? [LiveCollaboratorMarker],
               !markers.isEmpty {
                return true
            }
            return false
        }
        XCTAssertTrue(anyOverlayHasMarkers)
    }

    func testFolderIconImagePathCatalogDraftPublishAndAllLogicalPathsPreserveObservation() throws {
        let (store, root) = try makeTempStore()
        defer { try? FileManager.default.removeItem(at: root) }
        store.edit("projects/overview.md", text: "# Projects\n")

        var folderIconInvalidated = false
        withObservationTracking {
            _ = store.folderIconImage(forDirectory: "projects")
        } onChange: {
            folderIconInvalidated = true
        }
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 2, height: 2))
        let pngData = renderer.pngData { ctx in
            UIColor.red.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 2, height: 2))
        }
        let tempPNG = root.appendingPathComponent("icon.png")
        try pngData.write(to: tempPNG)
        _ = try store.importAsset(fromFileURL: tempPNG, atAssetPath: "projects/icon.png")
        XCTAssertNotNil(store.folderIconImage(forDirectory: "projects"))
        XCTAssertTrue(folderIconInvalidated)

        let draft = NewNoteDraft(
            directory: "projects",
            explicitPath: "projects/spec.md",
            fallbackSlug: "spec",
            initialMarkdown: "# Spec\nHello\n"
        )
        _ = try store.createDraft(draft, initialMarkdown: "# Spec\nHello\n")
        XCTAssertNil(store.pathCatalog.resolveStoragePath(forLogical: "/projects/spec"))
        var pathCatalogInvalidated = false
        withObservationTracking {
            _ = store.pathCatalog.resolveStoragePath(forLogical: "/projects/spec")
        } onChange: {
            pathCatalogInvalidated = true
        }
        _ = try store.publishDraft(at: "projects/spec.md")
        XCTAssertEqual(store.pathCatalog.resolveStoragePath(forLogical: "/projects/spec"), "projects/spec.md")
        XCTAssertTrue(pathCatalogInvalidated)

        _ = store.allLogicalPaths
        var allPathsInvalidated = false
        withObservationTracking {
            _ = store.allLogicalPaths
        } onChange: {
            allPathsInvalidated = true
        }
        store.edit("projects/added.md", text: "# Added\n")
        XCTAssertTrue(store.allLogicalPaths.contains("/projects/added"))
        XCTAssertTrue(allPathsInvalidated)
    }

    func testNoteIDLifecycleAcrossEditDraftPublishReloadAndDelete() throws {
        let (store, root) = try makeTempStore()
        defer { try? FileManager.default.removeItem(at: root) }

        store.edit("alpha.md", text: "# Alpha\nBody\n")
        let alphaID = try XCTUnwrap(store.noteID(for: "alpha.md"))
        XCTAssertNotNil(UUID(uuidString: alphaID))
        XCTAssertEqual(store.noteID(for: "ALPHA.MD"), alphaID)

        try store.reload()
        XCTAssertEqual(store.noteID(for: "alpha.md"), alphaID)

        let draft = NewNoteDraft(
            directory: "",
            explicitPath: "draft-note.md",
            fallbackSlug: "draft-note",
            initialMarkdown: "# Draft\n"
        )
        let draftPath = try store.createDraft(draft, initialMarkdown: "# Draft\n")
        let draftID = try XCTUnwrap(store.noteID(for: draftPath))
        XCTAssertNotNil(UUID(uuidString: draftID))

        let publishedPath = try store.publishDraft(at: draftPath)
        XCTAssertEqual(store.noteID(for: publishedPath), draftID)

        let sync = WorkspaceSyncCoordinator(store: store, sharingEnabled: false)
        sync.setActive(true)
        sync.showNote("alpha.md", editing: true, selection: 0..<5)
        sync.hideNote("alpha.md")

        try store.softDelete("alpha.md")
        XCTAssertNil(store.noteID(for: "alpha.md"))
    }

    func testIsViewNoteResolvesSingleNoteWithoutWarmingFullLinkMetadataIndex() throws {
        let (store, root) = try makeTempStore()
        defer { try? FileManager.default.removeItem(at: root) }

        store.edit("regular.md", text: "# Regular\nBody\n")
        store.edit(
            "views/board.md",
            text: "---\ntype: view\n---\n# Board\n```spiti-view\n{\"display\":\"list\"}\n```\n"
        )
        try store.reload()

        XCTAssertFalse(store.isLinkMetadataCacheWarm)
        XCTAssertTrue(store.isViewNote("views/board.md"))
        XCTAssertTrue(store.isViewNote("views/board"))
        XCTAssertFalse(store.isViewNote("regular.md"))
        XCTAssertFalse(store.isViewNote("missing.md"))
        XCTAssertFalse(
            store.isLinkMetadataCacheWarm,
            "isViewNote must not force a full-workspace linkMetadata build on a cold cache"
        )
    }

    func testExternalLocalNotesCommitWakesWorkspaceStoreWithoutSyncCoordinator() async throws {
        let (store, root) = try makeTempStore()
        defer { try? FileManager.default.removeItem(at: root) }

        store.edit("external.md", text: "# External\nInitial\n")
        XCTAssertEqual(store.text(for: "external.md"), "# External\nInitial\n")

        let updatedMarkdown = "# External\nUpdated directly in LocalNotes\n"
        _ = try store.notes.saveNote(path: "external.md", markdown: updatedMarkdown)

        let deadline = ContinuousClock.now + .seconds(3)
        while store.text(for: "external.md") != updatedMarkdown && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(25))
        }

        XCTAssertEqual(
            store.text(for: "external.md"),
            updatedMarkdown,
            "WorkspaceStore must observe LocalNotes commit revisions directly without a WorkspaceSyncCoordinator"
        )
    }
}
