import Foundation
import XCTest
@testable import HouseholdNotes

@MainActor
final class OfflineNotesTests: XCTestCase {
    func testCreatesAndReopensOfflineNote() throws {
        let checkpoint = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: checkpoint) }
        let store = try NoteStore(checkpointURL: checkpoint)
        let id = try XCTUnwrap(store.createNote())
        store.edit(id, text: "Shopping\nMilk")
        let reopened = try NoteStore(checkpointURL: checkpoint)
        XCTAssertEqual(reopened.text(for: id), "Shopping\nMilk")
        XCTAssertTrue(reopened.isPending(id))
    }

    func testFailedSavePreservesOpenDraftAndLastCheckpoint() throws {
        let disk = TestDisk()
        let store = try disk.open()
        let id = try XCTUnwrap(store.createNote())
        store.edit(id, text: "Saved")
        disk.shouldFail = true
        store.edit(id, text: "Retry me")
        XCTAssertEqual(store.text(for: id), "Retry me")
        XCTAssertTrue(store.didFailSave(id))
        XCTAssertEqual(try disk.open().text(for: id), "Saved")
        disk.shouldFail = false
        store.retrySave(id)
        XCTAssertEqual(try disk.open().text(for: id), "Retry me")
        XCTAssertFalse(store.didFailSave(id))
    }
}

@MainActor
final class TestDisk {
    var data: Data?
    var shouldFail = false

    func open() throws -> NoteStore {
        try NoteStore(read: { self.data }, write: { data in
            if self.shouldFail { throw CocoaError(.fileWriteOutOfSpace) }
            self.data = data
        })
    }
}
