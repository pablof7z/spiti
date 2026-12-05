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

    func testCachedRosterAndPropertiesSurviveOfflineReopenAndRetry() throws {
        let disk = TestDisk()
        let store = try disk.open()
        let creator = HouseholdMember(id: UUID(), name: "Alex", detail: "Kitchen", active: true)
        let other = HouseholdMember(id: UUID(), name: "Alex", detail: "Garden", active: true)
        let roster = HouseholdRoster(currentMemberID: creator.id, members: [creator, other])
        try store.apply(Exchange(receipt: nil, notes: [], roster: roster), confirming: nil)

        let offline = try disk.open()
        let noteID = try XCTUnwrap(offline.createNote())
        let document = NoteDocument(offline.text(for: noteID))
        XCTAssertEqual(document.createdBy, creator.reference)
        let withText = document.replacingBody(with: "Groceries\nOats and oranges")
        offline.edit(noteID, text: withText)

        let assignment = try NoteDocument(withText).settingPerson(.assignedTo, reference: other.reference)
        disk.shouldFail = true
        offline.edit(noteID, text: assignment)
        XCTAssertTrue(offline.didFailSave(noteID))
        XCTAssertEqual(offline.text(for: noteID), assignment)
        XCTAssertNil(NoteDocument(try disk.open().text(for: noteID)).assignedTo)
        disk.shouldFail = false
        offline.retrySave(noteID)

        let reopened = try disk.open()
        XCTAssertEqual(reopened.roster, roster)
        XCTAssertEqual(reopened.roster?.member(for: other.reference)?.id, other.id)
        XCTAssertEqual(creator.choiceLabel(in: roster), "Alex (Kitchen)")
        XCTAssertEqual(other.choiceLabel(in: roster), "Alex (Garden)")
        XCTAssertEqual(NoteDocument(reopened.text(for: noteID)).body, "Groceries\nOats and oranges")
        XCTAssertEqual(NoteDocument(reopened.text(for: noteID)).assignedTo, other.reference)
        XCTAssertTrue(reopened.isPending(noteID))
    }

    func testLegacyRosterResponseAndCredentialChange() throws {
        let disk = TestDisk()
        disk.data = Data(#"{"notes":[],"displayName":"Alex"}"#.utf8)
        let store = try disk.open()
        XCTAssertNil(store.roster)
        let member = HouseholdMember(id: UUID(), name: "Alex", detail: nil, active: true)
        let roster = HouseholdRoster(currentMemberID: member.id, members: [member])
        try store.apply(Exchange(receipt: nil, notes: [], roster: roster), confirming: nil)
        let legacy = try JSONDecoder().decode(Exchange.self, from: Data(#"{"receipt":null,"notes":[]}"#.utf8))
        try store.apply(legacy, confirming: nil)
        XCTAssertEqual(store.roster, roster)
        try store.setDisplayName("New account", replacingCredential: true)
        let reopened = try disk.open()
        XCTAssertNil(reopened.roster)
        let noteID = try XCTUnwrap(reopened.createNote())
        XCTAssertNil(NoteDocument(reopened.text(for: noteID)).createdBy)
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
