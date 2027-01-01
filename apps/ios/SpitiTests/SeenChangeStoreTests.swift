import XCTest
@testable import SpitiPlatform
@testable import SpitiMarkdown
@testable import SpitiDesignSystem
@testable import Spiti
@testable import SpitiCore

final class SeenChangeStoreTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SeenChangeStoreTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempDir)
    }

    func testDoesNotBootstrapBeforeInitialSyncCompletes() {
        let store = SeenChangeStore(rootDirectory: tempDir)
        let emptyUnseen = store.reconcile(notes: [], isInitialSyncComplete: false)
        XCTAssertTrue(emptyUnseen.isEmpty)
        XCTAssertFalse(store.snapshot.bootstrapped)

        // Partial download (still incomplete) must not lock in bootstrap.
        let partial = [
            SeenNoteFingerprint(noteID: "id-1", path: "home.md", remoteVersion: "2:1", contentHash: "h1")
        ]
        XCTAssertTrue(store.reconcile(notes: partial, isInitialSyncComplete: false).isEmpty)
        XCTAssertFalse(store.snapshot.bootstrapped)

        // Once initial sync completes, all pre-existing notes baseline as seen (zero false positives).
        let full = [
            SeenNoteFingerprint(noteID: "id-1", path: "home.md", remoteVersion: "2:1", contentHash: "h1"),
            SeenNoteFingerprint(noteID: "id-2", path: "path1/path2/path3.md", remoteVersion: "2:4", contentHash: "h2")
        ]
        XCTAssertTrue(store.reconcile(notes: full, isInitialSyncComplete: true).isEmpty)
        XCTAssertTrue(store.snapshot.bootstrapped)
    }

    func testRemoteChangeMarksUnseenPersistsAndClearsIdempotently() {
        let store = SeenChangeStore(rootDirectory: tempDir)
        let initial = [
            SeenNoteFingerprint(noteID: "id-1", path: "path1/path2/path3.md", remoteVersion: "2:1", contentHash: "h1")
        ]
        XCTAssertTrue(store.reconcile(notes: initial, isInitialSyncComplete: true).isEmpty)

        // Remote collaborator advances remoteVersion.
        let edited = [
            SeenNoteFingerprint(noteID: "id-1", path: "path1/path2/path3.md", remoteVersion: "2:2", contentHash: "h2")
        ]
        XCTAssertEqual(
            store.reconcile(notes: edited, isInitialSyncComplete: true),
            ["path1/path2/path3.md"]
        )

        // Reload from disk: unseen state must persist across restarts.
        let reloaded = SeenChangeStore(rootDirectory: tempDir)
        XCTAssertEqual(reloaded.unseenPaths(for: edited), ["path1/path2/path3.md"])

        // Marking seen clears it and second call is a no-op.
        XCTAssertTrue(reloaded.markSeen(edited))
        XCTAssertFalse(reloaded.markSeen(edited))
        XCTAssertTrue(reloaded.unseenPaths(for: edited).isEmpty)

        let reloadedAfterClear = SeenChangeStore(rootDirectory: tempDir)
        XCTAssertTrue(reloadedAfterClear.unseenPaths(for: edited).isEmpty)
    }

    func testRemoteMoveTransfersSeenStateWhenContentUnchanged() {
        let store = SeenChangeStore(rootDirectory: tempDir)
        let before = [
            SeenNoteFingerprint(noteID: "old-id", path: "path1/old.md", remoteVersion: "2:1", contentHash: "same-hash")
        ]
        XCTAssertTrue(store.reconcile(notes: before, isInitialSyncComplete: true).isEmpty)

        // Remote peer moves old.md -> renamed.md (new UUID, same content hash).
        let afterUnchangedMove = [
            SeenNoteFingerprint(noteID: "new-id", path: "path1/renamed.md", remoteVersion: "2:1", contentHash: "same-hash")
        ]
        XCTAssertTrue(store.reconcile(notes: afterUnchangedMove, isInitialSyncComplete: true).isEmpty)

        // Remote peer moves AND edits -> different content hash -> must appear unseen.
        let afterEditedMove = [
            SeenNoteFingerprint(noteID: "new-id-2", path: "path1/edited-move.md", remoteVersion: "2:5", contentHash: "different-hash")
        ]
        XCTAssertEqual(
            store.reconcile(notes: afterEditedMove, isInitialSyncComplete: true),
            ["path1/edited-move.md"]
        )
    }

    func testLocalMovePreservesUnseenAndSeenStates() {
        let store = SeenChangeStore(rootDirectory: tempDir)
        let baseline = [
            SeenNoteFingerprint(noteID: "seen-id", path: "seen.md", remoteVersion: "2:1", contentHash: "hs"),
            SeenNoteFingerprint(noteID: "unseen-id", path: "unseen.md", remoteVersion: "2:1", contentHash: "hu")
        ]
        XCTAssertTrue(store.reconcile(notes: baseline, isInitialSyncComplete: true).isEmpty)

        let afterRemoteEdit = [
            SeenNoteFingerprint(noteID: "seen-id", path: "seen.md", remoteVersion: "2:1", contentHash: "hs"),
            SeenNoteFingerprint(noteID: "unseen-id", path: "unseen.md", remoteVersion: "2:2", contentHash: "hu2")
        ]
        XCTAssertEqual(store.reconcile(notes: afterRemoteEdit, isInitialSyncComplete: true), ["unseen.md"])

        // Local move of unseen.md allocates a new UUID with empty remoteVersion on this device.
        let movedUnseen = SeenNoteFingerprint(noteID: "unseen-moved-id", path: "folder/unseen.md", remoteVersion: "", contentHash: "hu2")
        store.recordLocalMove(oldNoteID: "unseen-id", wasUnseen: true, newNote: movedUnseen)
        XCTAssertEqual(
            store.unseenPaths(for: [afterRemoteEdit[0], movedUnseen]),
            ["folder/unseen.md"]
        )

        // Opening clears the carried unseen indicator.
        XCTAssertTrue(store.markSeen([movedUnseen]))
        XCTAssertTrue(store.unseenPaths(for: [afterRemoteEdit[0], movedUnseen]).isEmpty)
    }

    func testCorruptFileFallsBackCleanlyToReBaseline() throws {
        let url = tempDir.appendingPathComponent("seen-versions.json")
        try Data("not-valid-json{{{".utf8).write(to: url)

        let store = SeenChangeStore(rootDirectory: tempDir)
        XCTAssertFalse(store.snapshot.bootstrapped)
        let notes = [
            SeenNoteFingerprint(noteID: "id-1", path: "a.md", remoteVersion: "2:9", contentHash: "ha")
        ]
        XCTAssertTrue(store.reconcile(notes: notes, isInitialSyncComplete: true).isEmpty)
        XCTAssertTrue(store.snapshot.bootstrapped)
    }

    func testDoesNotPruneSeenByNoteIDWhileDownloadingMissing() {
        let store = SeenChangeStore(rootDirectory: tempDir)
        let noteA = SeenNoteFingerprint(noteID: "id-a", path: "a.md", remoteVersion: "2:1", contentHash: "ha")
        let noteB = SeenNoteFingerprint(noteID: "id-b", path: "b.md", remoteVersion: "2:1", contentHash: "hb")

        XCTAssertTrue(store.reconcile(notes: [noteA, noteB], isInitialSyncComplete: true).isEmpty)
        XCTAssertEqual(Set(store.snapshot.seenByNoteID.keys), ["id-a", "id-b"])

        // While downloading missing notes, an incomplete catalog must NOT evict id-b.
        XCTAssertTrue(store.reconcile(notes: [noteA], isInitialSyncComplete: true, isDownloadingMissing: true).isEmpty)
        XCTAssertEqual(Set(store.snapshot.seenByNoteID.keys), ["id-a", "id-b"])

        // When id-b finishes downloading at the same remoteVersion, it remains seen (not spuriously unseen).
        XCTAssertTrue(store.reconcile(notes: [noteA, noteB], isInitialSyncComplete: true, isDownloadingMissing: false).isEmpty)

        // Once downloading completes and id-b is genuinely deleted, it IS pruned.
        XCTAssertTrue(store.reconcile(notes: [noteA], isInitialSyncComplete: true, isDownloadingMissing: false).isEmpty)
        XCTAssertEqual(Set(store.snapshot.seenByNoteID.keys), ["id-a"])
    }
}
