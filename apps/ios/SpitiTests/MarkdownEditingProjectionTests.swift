import UIKit
@testable import SpitiPlatform
@testable import SpitiMarkdown
@testable import SpitiDesignSystem
import XCTest
@testable import Spiti
@testable import SpitiCore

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

    func testStylePerformanceOnRich8400CharDocWithWikilinks() {
        let doc = Self.makeRich8400CharDocument()
        XCTAssertGreaterThanOrEqual(doc.utf16.count, 8000)

        // Warmup
        let warmed = MarkdownProseStyler.style(markdown: doc, accentColor: .systemBlue)
        XCTAssertFalse(warmed.links.isEmpty)
        XCTAssertFalse(warmed.hashtags.isEmpty)

        let iterations = 25
        var samplesMs: [Double] = []
        samplesMs.reserveCapacity(iterations)
        for _ in 0..<iterations {
            let start = CFAbsoluteTimeGetCurrent()
            let styled = MarkdownProseStyler.style(markdown: doc, accentColor: .systemBlue)
            let elapsedMs = (CFAbsoluteTimeGetCurrent() - start) * 1000.0
            XCTAssertEqual(styled.links.count, warmed.links.count)
            samplesMs.append(elapsedMs)
        }
        samplesMs.sort()
        let medianMs = samplesMs[iterations / 2]
        let meanMs = samplesMs.reduce(0, +) / Double(iterations)
        print(String(format: "PERF_BENCHMARK_STYLE_8400: chars=%d links=%d hashtags=%d median=%.3fms mean=%.3fms min=%.3fms max=%.3fms",
                     doc.utf16.count, warmed.links.count, warmed.hashtags.count, medianMs, meanMs, samplesMs.first ?? 0, samplesMs.last ?? 0))
    }

    func testProjectionBinarySearchMatchesExactOffsetsAcrossManySpans() {
        var source = ""
        var replacements: [MarkdownEditingProjection.Replacement] = []
        var delimiters: [MarkdownEditingProjection.Delimiters] = []

        for idx in 0..<120 {
            let headingStart = (source as NSString).length
            source += "## Heading \(idx)\n"
            replacements.append(.init(range: NSRange(location: headingStart, length: 3), text: "", startsHeading: true))

            let lineStart = (source as NSString).length
            source += "🥳 **bold\(idx)** and [Label\(idx)](folder/item \(idx).md) end\n"
            let boldOpen = NSRange(location: lineStart + 3, length: 2)
            let boldClose = NSRange(location: boldOpen.location + 2 + "bold\(idx)".utf16.count, length: 2)
            replacements.append(.init(range: boldOpen, text: ""))
            replacements.append(.init(range: boldClose, text: ""))
            delimiters.append(.init(opening: boldOpen, closing: boldClose))

            let linkText = "[Label\(idx)](folder/item \(idx).md)"
            let linkRange = (source as NSString).range(of: linkText, options: .backwards)
            replacements.append(.init(range: linkRange, text: "Label\(idx)"))
        }

        // Also include a setext heading suffix at the end.
        let setextStart = (source as NSString).length
        source += "Setext\n======"
        let suffix = NSRange(location: setextStart + 6, length: 7)
        replacements.append(.init(range: suffix, text: ""))
        delimiters.append(.init(opening: NSRange(location: 0, length: 0), closing: suffix))

        let projection = MarkdownEditingProjection(source: source, replacements: replacements, delimiters: delimiters)
        let displayNS = projection.displayText as NSString
        let sourceNS = source as NSString

        // Verify round-trip for every bold word and link label across the entire projection.
        for idx in [0, 1, 59, 60, 118, 119] {
            let boldDisplay = displayNS.range(of: "bold\(idx)")
            XCTAssertNotEqual(boldDisplay.location, NSNotFound)
            let boldSource = projection.sourceRange(forDisplayRange: boldDisplay)
            XCTAssertEqual(sourceNS.substring(with: boldSource), "bold\(idx)")
            XCTAssertEqual(projection.displayRange(forSourceRange: boldSource), boldDisplay)

            let labelDisplay = displayNS.range(of: "Label\(idx)")
            XCTAssertNotEqual(labelDisplay.location, NSNotFound)
            let linkSource = projection.sourceRange(forDisplayRange: labelDisplay)
            XCTAssertEqual(sourceNS.substring(with: linkSource), "[Label\(idx)](folder/item \(idx).md)")
            XCTAssertEqual(projection.displayRange(forSourceRange: linkSource), labelDisplay)
        }

        // Caret at end of Setext heading must land before the hidden `\n======` suffix.
        let setextEndDisplay = NSRange(location: displayNS.length, length: 0)
        let setextEdit = projection.edit(in: setextEndDisplay, replacement: "!")
        XCTAssertTrue(apply(setextEdit, to: source).hasSuffix("Setext!\n======"))
    }

    func testSinglePassCodeScannerPreservesCommonMarkWikilinkAndSpacedLinkSemantics() {
        let md = """
        Escaped \\`[[escaped-backtick-real.md|EscapedReal]]\\` and unclosed ` [[unclosed-real.md|UnclosedReal]]

        Double ticks `` `[[inside-double-ticks.md]]` [spaced](inside ticks.md) `` then [[after-double.md|AfterDouble]].

        Multi-line `code span
        [[inside-multiline-code.md]]` followed by [[after-multiline.md|AfterMultiline]].

        <!-- [[inside-html-comment.md]] [spaced](inside comment.md) -->

        > ```
        > [[inside-bq-fence.md]]
        > ```
        > [[after-bq-fence.md|AfterBQFence]]

        ````markdown
        ```
        [[inside-4-tick-fence.md]]
        ```
        ````

        ~~~
        [[inside-tilde-fence.md]]
        ~~~

            [[inside-indented-code.md]]

        - List item

            [[inside-list-continuation.md|ListContinuation]]

        Literal token SPITIWIKILINK0END next to [[collision-safe.md|CollisionSafe]] and [Spaced](my folder/file name.md).
        """

        let styled = MarkdownProseStyler.style(markdown: md, accentColor: .systemBlue)
        let targets = Set(styled.links.map(\.target))

        // Links outside literal code/comments must be parsed.
        XCTAssertTrue(targets.contains("escaped-backtick-real.md"))
        XCTAssertTrue(targets.contains("unclosed-real.md"))
        XCTAssertTrue(targets.contains("after-double.md"))
        XCTAssertTrue(targets.contains("after-multiline.md"))
        XCTAssertTrue(targets.contains("after-bq-fence.md"))
        XCTAssertTrue(targets.contains("inside-list-continuation.md"))
        XCTAssertTrue(targets.contains("collision-safe.md"))
        XCTAssertTrue(targets.contains("my folder/file name.md"))

        // Links inside code spans, fences, indented code, and HTML comments must NOT be parsed.
        XCTAssertFalse(targets.contains("inside-double-ticks.md"))
        XCTAssertFalse(targets.contains("inside ticks.md"))
        XCTAssertFalse(targets.contains("inside-multiline-code.md"))
        XCTAssertFalse(targets.contains("inside-html-comment.md"))
        XCTAssertFalse(targets.contains("inside comment.md"))
        XCTAssertFalse(targets.contains("inside-bq-fence.md"))
        XCTAssertFalse(targets.contains("inside-4-tick-fence.md"))
        XCTAssertFalse(targets.contains("inside-tilde-fence.md"))
        XCTAssertFalse(targets.contains("inside-indented-code.md"))

        // Literal SPITIWIKILINK0END text must survive untouched in display output.
        XCTAssertTrue(styled.attributedText.string.contains("SPITIWIKILINK0END"))
    }

    func testMergedASTWalkExcludesHashtagsInCodeLinksImagesHTMLAndTables() {
        let md = """
        Visible #alpha and **bold #beta text**

        Code `#in-inline-code` and ![img #in-image](pic.png) and <span title="#in-html">ok</span>

        [Link #in-link](https://example.com) and [[notes/doc.md|Alias #in-wiki]]

        ```
        #in-code-block
        ```

        | Col |
        | --- |
        | #in-table |

        Trailing #gamma
        """
        let styled = MarkdownProseStyler.style(markdown: md, accentColor: .systemBlue)
        let tags = styled.hashtags.map(\.tag)
        XCTAssertEqual(tags, ["alpha", "beta", "gamma"])
    }

    func testUTF8ToUTF16MapperMatchesASCIIFastPathAndMultibyteLines() {
        let ascii = "line1\nline2\r\nline3\rline4"
        let asciiMapper = UTF8ToUTF16SourceMapper(source: ascii)
        XCTAssertEqual(asciiMapper.totalUTF16Length, ascii.utf16.count)

        let mixed = "ASCII line\n🥳 café 日本語 [[target.md|Link]] #tag\nPlain ASCII #second"
        let styled = MarkdownProseStyler.style(markdown: mixed, accentColor: .systemBlue)
        XCTAssertEqual(styled.links.map(\.target), ["target.md"])
        XCTAssertEqual(styled.hashtags.map(\.tag), ["tag", "second"])
        let displayNS = styled.attributedText.string as NSString
        XCTAssertEqual(displayNS.substring(with: styled.links[0].range), "Link")
        XCTAssertEqual(displayNS.substring(with: styled.hashtags[0].range), "#tag")
        XCTAssertEqual(displayNS.substring(with: styled.hashtags[1].range), "#second")
    }

    func testFontPaletteCachesVariantsAcrossAppearancesAndPreservesTraits() {
        let md = "# Heading *italic*\n\n**bold** and *italic* and ***both***\n\n> quoted **bold**"
        let defaultStyled = MarkdownProseStyler.style(markdown: md, accentColor: .systemBlue, appearance: .default)
        let serifAppearance = AppearanceSettings(bodyFont: .serif, headingFont: .sameAsBody, fontSize: .large)
        let serifStyled = MarkdownProseStyler.style(markdown: md, accentColor: .systemBlue, appearance: serifAppearance)

        let defaultDisplay = defaultStyled.attributedText.string as NSString
        let serifDisplay = serifStyled.attributedText.string as NSString
        XCTAssertEqual(defaultDisplay, serifDisplay)

        let bothRange = defaultDisplay.range(of: "both")
        let defaultBothFont = defaultStyled.attributedText.attribute(.font, at: bothRange.location, effectiveRange: nil) as? UIFont
        let serifBothFont = serifStyled.attributedText.attribute(.font, at: bothRange.location, effectiveRange: nil) as? UIFont
        XCTAssertTrue(defaultBothFont?.fontDescriptor.symbolicTraits.contains([.traitBold, .traitItalic]) == true)
        XCTAssertTrue(serifBothFont?.fontDescriptor.symbolicTraits.contains([.traitBold, .traitItalic]) == true)
        XCTAssertGreaterThan(serifBothFont?.pointSize ?? 0, defaultBothFont?.pointSize ?? 0)
    }

    static func makeRich8400CharDocument() -> String {
        let section = """
        ## Weekly Household Notes #planning

        Remember to coordinate with [[contacts/pantelis.md|Pantelis]] and [[contacts/maria.md]] before Friday. Check [This week](notes/this week.md) and **bold *nested* text** alongside ~~completed items~~ and `inline [[not-a-link]] #notatag` snippets.

        - Buy **olive oil** and *sourdough* from [[places/bakery.md|Corner Bakery]] #groceries
        - Review [Electric bill](bills/electric bill.md) with [[contacts/alex.md|Alex]] #finance
        - Confirm `code_flag = true` and `[[ignored]]` inside inline code #chores

        > Quoted note referencing [[projects/kitchen.md|Kitchen Reno]] with **emphasis** and *italics* #renovation

        ```swift
        // Fenced code block: [[must-not-link]] [spaced](not a link.md) #notatag
        let status = "ok"
        ```

        """
        // ~680 chars per section * 12 = ~8,160+ chars + header/footer => ~8.4k chars
        var doc = "# Master Household Plan\n\n"
        for idx in 1...12 {
            doc += section.replacingOccurrences(of: "Weekly Household Notes", with: "Section \(idx) Household Notes")
        }
        return doc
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
