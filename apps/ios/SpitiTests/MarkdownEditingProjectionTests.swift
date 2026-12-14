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

    func testDeletingFinalBoldLetterKeepsSpaceOutsideBold() {
        let source = "See **a b**."
        let projection = boldProjection(source)
        let displayedLetter = (projection.displayText as NSString).range(of: "b")
        let edit = projection.edit(in: displayedLetter, replacement: "")
        XCTAssertEqual(apply(edit, to: source), "See **a** .")
        XCTAssertEqual(edit.selection.location, ("See **a** " as NSString).length)
    }

    func testDeletingFirstBoldLetterKeepsSpaceOutsideBold() {
        let source = "See **a b**."
        let projection = boldProjection(source)
        let displayedLetter = (projection.displayText as NSString).range(of: "a")
        let edit = projection.edit(in: displayedLetter, replacement: "")
        XCTAssertEqual(apply(edit, to: source), "See  **b**.")
        XCTAssertEqual(edit.selection.location, ("See " as NSString).length)
    }

    func testReplacingBoldWithPaddedTextMovesBothSpacesOutsideFormat() {
        let source = "See **a b**."
        let projection = boldProjection(source)
        let displayedWords = (projection.displayText as NSString).range(of: "a b")
        let edit = projection.edit(in: displayedWords, replacement: " z ")
        XCTAssertEqual(apply(edit, to: source), "See  **z** .")
        XCTAssertEqual(edit.selection.location, ("See  **z** " as NSString).length)
    }

    func testTrimmingWhitespaceAcrossNestedDelimitersPreservesBothStyles() {
        let source = "See **_a b_**."
        let projection = styledProjection(source, markers: ["**", "_"])
        let first = projection.edit(in: (projection.displayText as NSString).range(of: "a"), replacement: "")
        XCTAssertEqual(apply(first, to: source), "See  **_b_**.")
        XCTAssertEqual(first.selection.location, ("See " as NSString).length)
        let last = projection.edit(in: (projection.displayText as NSString).range(of: "b"), replacement: "")
        XCTAssertEqual(apply(last, to: source), "See **_a_** .")
        XCTAssertEqual(last.selection.location, ("See **_a_** " as NSString).length)
    }

    func testInlineCodeRetainsLiteralWhitespace() {
        let source = "Use `a b`."
        let projection = styledProjection(source, markers: ["`"])
        let edit = projection.edit(in: (projection.displayText as NSString).range(of: "b"), replacement: "")
        XCTAssertEqual(apply(edit, to: source), "Use `a `.")
        XCTAssertTrue(projection.inlineDelimiters.isEmpty)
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
        styledProjection(source, markers: ["**"])
    }

    private func styledProjection(_ source: String, markers: [String]) -> MarkdownEditingProjection {
        let literal = source as NSString
        let delimiters = markers.map { marker in
            MarkdownEditingProjection.Delimiters(
                opening: literal.range(of: marker), closing: literal.range(of: marker, options: .backwards)
            )
        }
        let replacements = delimiters.flatMap { pair in
            [pair.opening, pair.closing].map { MarkdownEditingProjection.Replacement(range: $0, text: "") }
        }
        return MarkdownEditingProjection(source: source, replacements: replacements, delimiters: delimiters)
    }

    private func apply(_ edit: MarkdownEdit, to source: String) -> String {
        (source as NSString).replacingCharacters(in: edit.range, with: edit.replacement)
    }
}
