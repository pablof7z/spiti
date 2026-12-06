import Foundation
import NotesPeer
import XCTest

final class NotesPeerTests: XCTestCase {
    func testNativePeerStoreRecoversSavedMarkdown() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let database = directory.appendingPathComponent("notes.sqlite").path

        func writeNote() throws -> NoteEntry {
            let notes = try LocalNotes.open(path: database)
            let note = try notes.createNote(parent: "Kitchen.md", label: "Groceries", markdown: "- [ ] Oats")
            try notes.saveNote(documentId: note.id, markdown: "- [x] Oats")
            return note
        }

        let note = try writeNote()
        let reopened = try LocalNotes.open(path: database)
        XCTAssertEqual(try reopened.notes().map(\.id), [note.id])
        XCTAssertTrue(note.path.hasPrefix("Kitchen/"))
        XCTAssertEqual(try reopened.loadNote(documentId: note.id), "- [x] Oats")
    }
}
