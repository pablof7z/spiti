import XCTest
@testable import Spiti

final class MarkdownEditingProjectionTests: XCTestCase {
    func testTypingAfterLinkPreservesDestinationAndHeading() {
        let source = "## Plans\n🥳 [Sam](contacts/sam.md) confirmed."
        let link = (source as NSString).range(of: "[Sam](contacts/sam.md)")
        let projection = MarkdownEditingProjection(source: source, replacements: [
            .init(range: NSRange(location: 0, length: 3), text: "", startsHeading: true),
            .init(range: link, text: "Sam")
        ])
        XCTAssertEqual(projection.displayText, "Plans\n🥳 Sam confirmed.")

        let displayedWord = (projection.displayText as NSString).range(of: "confirmed")
        let edit = projection.edit(in: displayedWord, replacement: "checked")
        XCTAssertEqual(apply(edit, to: source), "## Plans\n🥳 [Sam](contacts/sam.md) checked.")
        XCTAssertEqual(edit.range, (source as NSString).range(of: "confirmed"))
        XCTAssertEqual(projection.displayRange(forSourceRange: edit.range), displayedWord)
    }

    func testPartialSelectionOfLinkDeletesTheCompleteSourceLink() {
        let source = "Call [Sam](contacts/sam.md) today."
        let projection = MarkdownEditingProjection(source: source, replacements: [
            .init(range: (source as NSString).range(of: "[Sam](contacts/sam.md)"), text: "Sam")
        ])
        let label = (projection.displayText as NSString).range(of: "Sam")
        let displayedLetter = NSRange(location: label.location + 1, length: 1)
        let edit = projection.edit(in: displayedLetter, replacement: "")
        XCTAssertEqual(apply(edit, to: source), "Call  today.")
    }

    func testTypingAtTheStartOfHeadingPreservesItsHiddenPrefix() {
        let source = "## Plans\n~~~\nraw\n~~~"
        let projection = MarkdownEditingProjection(source: source, replacements: [
            .init(range: NSRange(location: 0, length: 3), text: "", startsHeading: true)
        ])
        let edit = projection.edit(in: NSRange(location: 0, length: 0), replacement: "New ")
        XCTAssertEqual(apply(edit, to: source), "## New Plans\n~~~\nraw\n~~~")
        XCTAssertEqual(edit.selection.location, 7)
    }

    func testTypingAtTheEndOfAHeadingPrecedesHiddenClosingMarker() {
        let source = "Heading\n======"
        let suffix = (source as NSString).range(of: "\n======")
        let projection = MarkdownEditingProjection(source: source, replacements: [
            .init(range: suffix, text: "")
        ], delimiters: [.init(opening: NSRange(location: 0, length: 0), closing: suffix)])

        let edit = projection.edit(in: NSRange(location: 7, length: 0), replacement: " words")
        XCTAssertEqual(apply(edit, to: source), "Heading words\n======")
    }

    func testDeletingAcrossBoldBoundaryKeepsRemainingBoldText() {
        let source = "before **bold** after"
        let projection = boldProjection(source)
        let displayedSelection = (projection.displayText as NSString).range(of: "ld af")
        let edit = projection.edit(in: displayedSelection, replacement: "")
        XCTAssertEqual(apply(edit, to: source), "before **bo**ter")
        XCTAssertEqual(edit.selection.location, ("before **bo" as NSString).length)
    }

    func testDeletingWholeBoldRunRemovesBothDelimiters() {
        let source = "before **bold** after"
        let projection = boldProjection(source)
        let displayedWord = (projection.displayText as NSString).range(of: "bold")
        let edit = projection.edit(in: displayedWord, replacement: "")
        XCTAssertEqual(apply(edit, to: source), "before  after")
    }

    func testReplacingEntireBoldWordWithSpaceLeavesNoDelimiters() {
        let source = "before **bold** after"
        let projection = boldProjection(source)
        let displayedWord = (projection.displayText as NSString).range(of: "bold")
        let edit = projection.edit(in: displayedWord, replacement: " ")
        XCTAssertEqual(apply(edit, to: source), "before   after")
    }

    func testReplacingEntireBoldWordRetainsItsFormat() {
        let source = "before **bold** after"
        let projection = boldProjection(source)
        let displayedWord = (projection.displayText as NSString).range(of: "bold")
        let edit = projection.edit(in: displayedWord, replacement: "new")
        XCTAssertEqual(apply(edit, to: source), "before **new** after")
    }

    func testDeletingNewlineThatPrecedesAHeadingJoinsItsTextWithoutMarkers() {
        let source = "Before\n## Heading\nAfter"
        let projection = MarkdownEditingProjection(source: source, replacements: [
            .init(range: (source as NSString).range(of: "## "), text: "", startsHeading: true)
        ])
        let selection = (projection.displayText as NSString).range(of: "\n")
        let edit = projection.edit(in: selection, replacement: "")
        XCTAssertEqual(apply(edit, to: source), "BeforeHeading\nAfter")
    }

    private func boldProjection(_ source: String) -> MarkdownEditingProjection {
        let opening = (source as NSString).range(of: "**")
        let closing = (source as NSString).range(of: "**", options: .backwards)
        return MarkdownEditingProjection(source: source, replacements: [
            .init(range: opening, text: ""), .init(range: closing, text: "")
        ], delimiters: [.init(opening: opening, closing: closing)])
    }

    private func apply(_ edit: MarkdownEdit, to source: String) -> String {
        (source as NSString).replacingCharacters(in: edit.range, with: edit.replacement)
    }
}
