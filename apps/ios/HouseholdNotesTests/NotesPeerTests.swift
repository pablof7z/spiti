import Foundation
import NotesPeer
import XCTest

final class NotesPeerTests: XCTestCase {
    func testNativePeerStoreRecoversSavedMarkdownAndIdentity() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let database = directory.appendingPathComponent("notes.sqlite").path

        func writeNote() throws -> String {
            let notes = try LocalNotes.open(path: database)
            try notes.saveNote(path: "Kitchen/Groceries.md", markdown: "- [ ] Oats")
            try notes.saveNote(path: "Kitchen/Groceries.md", markdown: "- [x] Oats")
            return notes.endpointId()
        }

        let endpoint = try writeNote()
        let reopened = try LocalNotes.open(path: database)
        let note = try XCTUnwrap(reopened.notes().first)
        XCTAssertEqual(note.path, "Kitchen/Groceries.md")
        XCTAssertEqual(note.markdown, "- [x] Oats")
        XCTAssertTrue(note.pending)
        XCTAssertEqual(reopened.endpointId(), endpoint)
    }
}
