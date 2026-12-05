import Foundation
import XCTest
@testable import HouseholdNotes

final class NoteMarkdownTests: XCTestCase {
    func testBoldPreservesUTF16PositionsAndCanBeRemoved() throws {
        let start = "🥭 ".utf16.count
        let text = "🥭 bring rope"
        let selection = NSRange(location: start, length: 5)
        let bold = try XCTUnwrap(NoteMarkdown(text).boldEdit(at: selection))
        let formatted = applying(bold, to: text)
        XCTAssertEqual(formatted, "🥭 **bring** rope")
        XCTAssertEqual(bold.selection, NSRange(location: start + 2, length: 5))
        let unbold = try XCTUnwrap(NoteMarkdown(formatted).boldEdit(at: bold.selection))
        XCTAssertEqual(applying(unbold, to: formatted), text)
    }

    func testChecklistFormatsAndTogglesOnlyItsState() throws {
        let note = "🥭\nrope"
        let position = "🥭\n".utf16.count
        let checklist = try XCTUnwrap(NoteMarkdown(note).listEdit(.checklist(false), at: NSRange(location: position, length: 0)))
        let text = applying(checklist, to: note)
        XCTAssertEqual(text, "🥭\n- [ ] rope")
        let parsed = NoteMarkdown(text)
        XCTAssertEqual(parsed.listItems.map(\.label), ["rope"])
        let toggle = try XCTUnwrap(parsed.checklistEdit(marker: position, selection: checklist.selection))
        XCTAssertEqual(applying(toggle, to: text), "🥭\n- [x] rope")
        XCTAssertEqual(toggle.selection, checklist.selection)
    }

    func testChecklistCanStartOnBlankLineAndSwitchToBullet() throws {
        let text = "Packing\n"
        let blank = NSRange(location: text.utf16.count, length: 0)
        let add = try XCTUnwrap(NoteMarkdown(text).listEdit(.checklist(false), at: blank))
        let checklist = applying(add, to: text)
        XCTAssertEqual(checklist, "Packing\n- [ ] ")
        let bullet = try XCTUnwrap(NoteMarkdown(checklist).listEdit(.bullet, at: add.selection))
        let bulleted = applying(bullet, to: checklist)
        XCTAssertEqual(bulleted, "Packing\n- ")
        let plain = try XCTUnwrap(NoteMarkdown(bulleted).listEdit(.bullet, at: bullet.selection))
        XCTAssertEqual(applying(plain, to: bulleted), text)
    }

    func testMentionQueryLeavesEmailAndStoredReferenceAlone() throws {
        let source = "🥭 ask @Al"
        let query = try XCTUnwrap(NoteMarkdown(source).mentionQuery(at: NSRange(location: source.utf16.count, length: 0)))
        XCTAssertEqual(query.text, "Al")
        XCTAssertEqual((source as NSString).substring(with: query.range), "@Al")
        let email = "name@example"
        XCTAssertNil(NoteMarkdown(email).mentionQuery(at: NSRange(location: email.utf16.count, length: 0)))
        let stored = "[@Al](household-member:24de3d5d-8019-4cca-9e7a-863f99e6d758)"
        let parsed = NoteMarkdown(stored)
        XCTAssertEqual(parsed.mentionSpans.count, 1)
        XCTAssertNil(parsed.mentionQuery(at: NSRange(location: 4, length: 0)))
    }

    func testDoesNotRenderFormattingInsideLiteralCode() {
        let text = "```md\n- [x] literal\n```\n`**literal**` and **bold**"
        let markdown = NoteMarkdown(text)
        XCTAssertTrue(markdown.listItems.isEmpty)
        XCTAssertEqual(markdown.boldSpans.map { markdown.source.substring(with: $0.range(at: 1)) }, ["bold"])
    }

    private func applying(_ edit: MarkdownEdit, to text: String) -> String {
        (text as NSString).replacingCharacters(in: edit.range, with: edit.replacement)
    }
}
