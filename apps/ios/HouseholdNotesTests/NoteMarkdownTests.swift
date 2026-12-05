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

    func testReturnContinuesAndExitsBulletChecklistAndOrderedLists() throws {
        // Bullet continuation & split
        let bullet = "- Buy milk"
        let split = try XCTUnwrap(NoteMarkdown(bullet).returnEdit(at: NSRange(location: 6, length: 0)))
        XCTAssertEqual(applying(split, to: bullet), "- Buy \n- milk")

        // Checked checklist continues as unchecked
        let checked = "- [x] Done"
        let nextCheck = try XCTUnwrap(NoteMarkdown(checked).returnEdit(at: NSRange(location: checked.utf16.count, length: 0)))
        XCTAssertEqual(applying(nextCheck, to: checked), "- [x] Done\n- [ ] ")

        // Ordered list increments number
        let ordered = "1. First"
        let nextOrdered = try XCTUnwrap(NoteMarkdown(ordered).returnEdit(at: NSRange(location: ordered.utf16.count, length: 0)))
        XCTAssertEqual(applying(nextOrdered, to: ordered), "1. First\n2. ")

        // Empty list item exits list; nested empty item outdents first
        let emptyCheck = "- [ ] "
        let exitEdit = try XCTUnwrap(NoteMarkdown(emptyCheck).returnEdit(at: NSRange(location: emptyCheck.utf16.count, length: 0)))
        XCTAssertEqual(applying(exitEdit, to: emptyCheck), "")

        let nestedEmpty = "  - "
        let outdentEdit = try XCTUnwrap(NoteMarkdown(nestedEmpty).returnEdit(at: NSRange(location: nestedEmpty.utf16.count, length: 0)))
        XCTAssertEqual(applying(outdentEdit, to: nestedEmpty), "- ")
    }

    func testBackspaceAtomicallyRemovesListPrefixesAndMentions() throws {
        let checklist = "- [ ] Milk"
        let removePrefix = try XCTUnwrap(NoteMarkdown(checklist).backspaceEdit(at: NSRange(location: 6, length: 0)))
        XCTAssertEqual(applying(removePrefix, to: checklist), "Milk")

        let mention = "Hi [@Alex](household-member:24de3d5d-8019-4cca-9e7a-863f99e6d758)"
        let removeMention = try XCTUnwrap(NoteMarkdown(mention).backspaceEdit(at: NSRange(location: mention.utf16.count, length: 0)))
        XCTAssertEqual(applying(removeMention, to: mention), "Hi ")
    }

    func testNormalizesCaretOutOfHiddenPrefixesAndSelectsTitle() {
        let text = "Weekend plan\n- [ ] Oats"
        let md = NoteMarkdown(text)
        let prefixMiddle = "Weekend plan\n".utf16.count + 2
        XCTAssertEqual(md.normalizedSelection(NSRange(location: prefixMiddle, length: 0)).location,
                       "Weekend plan\n- [ ] ".utf16.count)
        XCTAssertEqual((text as NSString).substring(with: md.titleSelectionRange()), "Weekend plan")
    }

    private func applying(_ edit: MarkdownEdit, to text: String) -> String {
        (text as NSString).replacingCharacters(in: edit.range, with: edit.replacement)
    }
}
