import SwiftUI
import UIKit
import XCTest
@testable import Spiti

@MainActor
final class MarkdownReadParserTests: XCTestCase {

    func testParsesGFMTableWithAlignmentsAndWikilinkAliasWithoutSplittingColumns() {
        let md = """
        | Item | Qty | Notes |
        | :--- | :---: | ---: |
        | [[items/milk.md|Organic Milk]] | **2** | Buy today |
        """
        let blocks = MarkdownProseParser.parseReadBlocks(md)
        XCTAssertEqual(blocks.count, 1)
        guard case .table(_, let alignments, let header, let rows) = blocks[0] else {
            return XCTFail("Expected table block")
        }
        XCTAssertEqual(alignments, [.left, .center, .right])
        XCTAssertEqual(header.count, 3)
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows[0].count, 3, "Wikilink pipe must not split table cell or drop trailing column")
        XCTAssertEqual(
            rows[0][0].inlines,
            [.link(target: "items/milk.md", label: "Organic Milk", explicitAlias: "Organic Milk", usesWikilink: true, traits: [])]
        )
        XCTAssertEqual(rows[0][1].inlines, [.text("2", traits: [.bold])])
        XCTAssertEqual(rows[0][2].inlines, [.text("Buy today", traits: [])])
    }

    func testDisableSmartOptsPreservesWikilinkApostrophesHyphensAndASCIIPunctuation() {
        let md = #"See [[Trader Joe's.md]] and [[2026--plan.md]] and "hello"... don't use --flag"#
        let blocks = MarkdownProseParser.parseReadBlocks(md)
        guard case .paragraph(_, let inlines) = blocks.first else {
            return XCTFail("Expected paragraph")
        }
        XCTAssertTrue(inlines.contains {
            if case .link(let target, _, nil, true, _) = $0 { return target == "Trader Joe's.md" }
            return false
        })
        XCTAssertTrue(inlines.contains {
            if case .link(let target, _, nil, true, _) = $0 { return target == "2026--plan.md" }
            return false
        })
        let allText = inlines.compactMap { inline -> String? in
            if case .text(let s, _) = inline { return s }
            return nil
        }.joined()
        XCTAssertTrue(allText.contains(#""hello"... don't use --flag"#))
    }

    func testParsesFencedCodeBlockAndIgnoresWikilinksAndHashtagsInsideCode() {
        let md = """
        Inline `[[not-a-link]] #notatag *notitalic*` here.

        ```swift
        let x = "[[also-not-a-link]] #notatag"
        ```
        """
        let blocks = MarkdownProseParser.parseReadBlocks(md)
        XCTAssertEqual(blocks.count, 2)
        guard case .paragraph(_, let inlines) = blocks[0] else {
            return XCTFail("Expected paragraph")
        }
        XCTAssertTrue(inlines.contains(.code("[[not-a-link]] #notatag *notitalic*")))
        XCTAssertFalse(inlines.contains {
            if case .hashtag = $0 { return true }
            if case .link = $0 { return true }
            return false
        })

        guard case .codeBlock(_, let lang, let code) = blocks[1] else {
            return XCTFail("Expected codeBlock")
        }
        XCTAssertEqual(lang, "swift")
        XCTAssertEqual(code, #"let x = "[[also-not-a-link]] #notatag""#)
    }

    func testParsesHeadingsH1ToH6BlockquoteRuleAndNestedInlineTraits() {
        let md = """
        # H1
        #### H4
        ###### H6

        > Quoted **bold** and ***bold italic*** with _underscore_ and __strong__ and ~~strike~~

        ---
        """
        let blocks = MarkdownProseParser.parseReadBlocks(md)
        XCTAssertEqual(blocks.count, 5)
        if case .heading(_, let l1, _) = blocks[0] { XCTAssertEqual(l1, 1) } else { XCTFail("Expected H1") }
        if case .heading(_, let l4, _) = blocks[1] { XCTAssertEqual(l4, 4) } else { XCTFail("Expected H4") }
        if case .heading(_, let l6, _) = blocks[2] { XCTAssertEqual(l6, 6) } else { XCTFail("Expected H6") }
        guard case .blockquote(_, let children) = blocks[3],
              case .paragraph(_, let inlines) = children.first else {
            return XCTFail("Expected blockquote paragraph")
        }
        XCTAssertTrue(inlines.contains(.text("bold italic", traits: [.bold, .italic])))
        XCTAssertTrue(inlines.contains(.text("underscore", traits: [.italic])))
        XCTAssertTrue(inlines.contains(.text("strong", traits: [.bold])))
        XCTAssertTrue(inlines.contains(.text("strike", traits: [.strikethrough])))
        if case .thematicBreak = blocks[4] {} else { XCTFail("Expected thematicBreak") }
    }

    func testBareURLAutolinksAreDetectedInReadMode() {
        let md = "Visit https://example.com for details"
        let blocks = MarkdownProseParser.parseReadBlocks(md)
        guard case .paragraph(_, let inlines) = blocks.first else {
            return XCTFail("Expected paragraph")
        }
        XCTAssertTrue(inlines.contains {
            if case .link(let target, let label, _, false, _) = $0 {
                return target == "https://example.com" && label == "https://example.com"
            }
            return false
        })
    }

    func testHashtagsMatchWholeDocumentSemanticsWithoutLeafBoundaryFalsePositives() {
        let md = "See `code`#notatag and **bold**#notatag and [My #project](https://example.com) and #real"
        let blocks = MarkdownProseParser.parseReadBlocks(md)
        guard case .paragraph(_, let inlines) = blocks.first else {
            return XCTFail("Expected paragraph")
        }
        let foundTags = inlines.compactMap { inline -> String? in
            if case .hashtag(let tag, _, _) = inline { return tag }
            return nil
        }
        XCTAssertEqual(foundTags, ["real"])
    }

    func testTableSpansSkipZeroColspanAndRowspanPhantomCells() {
        let md = """
        | A | B | C |
        | --- | --- | --- |
        | 1 || 3 |
        | ^ | 2 | 3 |
        """
        let blocks = MarkdownProseParser.parseReadBlocks(md)
        guard case .table(_, _, _, let rows) = blocks.first else {
            return XCTFail("Expected table")
        }
        XCTAssertEqual(rows.count, 2)
        XCTAssertEqual(rows[0].count, 2)
        XCTAssertEqual(rows[0][0].colspan, 2)
        XCTAssertEqual(rows[1].count, 2)
    }

    func testEditProjectionDisplaysHeadingAndBoldWithoutFormattingMarkers() {
        let md = "# Kitchen 🫖\n\n**café** and `tea`"
        let styled = MarkdownProseStyler.style(markdown: md, accentColor: .systemBlue)
        let visible = styled.attributedText.string as NSString
        XCTAssertEqual(visible as String, "Kitchen 🫖\n\ncafé and tea")
        XCTAssertEqual(styled.projection.displayText, visible as String)
        XCTAssertEqual(styled.projection.source, md)
        let cafeRange = visible.range(of: "café")
        guard cafeRange.location != NSNotFound else { return XCTFail("Missing café text") }
        let bold = styled.attributedText.attribute(.font, at: cafeRange.location, effectiveRange: nil) as? UIFont
        let heading = styled.attributedText.attribute(.font, at: 0, effectiveRange: nil) as? UIFont
        XCTAssertTrue(bold?.fontDescriptor.symbolicTraits.contains(.traitBold) == true)
        XCTAssertGreaterThan(heading?.pointSize ?? 0, bold?.pointSize ?? 0)
        XCTAssertEqual((md as NSString).substring(with: styled.projection.sourceRange(forDisplayRange: cafeRange)), "café")
    }

    func testEditProjectionKeepsNestedStylesAndHandlesBothHeadingSpellings() {
        let md = "## Header ###\r\n\r\nSaved heading\n-------------\n\n***bold italic*** and **bold *inner***"
        let styled = MarkdownProseStyler.style(markdown: md, accentColor: .systemBlue)
        let visible = styled.attributedText.string as NSString
        XCTAssertEqual(visible as String, "Header\r\n\r\nSaved heading\n\nbold italic and bold inner")
        XCTAssertEqual(styled.projection.displayText, visible as String)
        let headings = styled.headingSourceRanges
        XCTAssertEqual(headings.map(\.level), [2, 2])
        XCTAssertEqual(headings.map { (md as NSString).substring(with: $0.range) }, [
            "## Header ###", "Saved heading\n-------------"
        ])
        for word in ["bold italic", "inner"] {
            let range = visible.range(of: word)
            guard range.location != NSNotFound else { return XCTFail("Missing \(word)") }
            let font = styled.attributedText.attribute(.font, at: range.location, effectiveRange: nil) as? UIFont
            XCTAssertTrue(font?.fontDescriptor.symbolicTraits.contains([.traitBold, .traitItalic]) == true)
        }
    }

    func testEditProjectionRendersLinksAndTranslatesLegacyTargetsBackToOriginalSource() {
        let md = "🍎 [[plan.md|Plan]]\r- [Spaced](this week.md)\r\n- [Last](folder/last.md)\n\nSee #status/ready"
        let styled = MarkdownProseStyler.style(markdown: md, accentColor: .systemBlue)
        let visible = styled.attributedText.string as NSString
        XCTAssertEqual(visible as String, "🍎 Plan\r• Spaced\r\n• Last\n\nSee #status/ready")
        XCTAssertEqual(styled.projection.displayText, visible as String)
        XCTAssertEqual(styled.links.map(\.target), ["plan.md", "this week.md", "folder/last.md"])
        XCTAssertEqual(styled.links.map { visible.substring(with: $0.range) }, ["Plan", "Spaced", "Last"])
        XCTAssertEqual(styled.links.map { (md as NSString).substring(with: $0.sourceRange) }, [
            "[[plan.md|Plan]]", "[Spaced](this week.md)", "[Last](folder/last.md)"
        ])
        XCTAssertEqual(styled.hashtags.map { visible.substring(with: $0.range) }, ["#status/ready"])
        let last = visible.range(of: "Last")
        guard last.location != NSNotFound else { return XCTFail("Missing rendered link") }
        let edit = styled.projection.edit(in: last, replacement: "")
        XCTAssertEqual((md as NSString).replacingCharacters(in: edit.range, with: edit.replacement),
                       "🍎 [[plan.md|Plan]]\r- [Spaced](this week.md)\r\n- \n\nSee #status/ready")
    }

    func testEditProjectionKeepsCodeAndTablesLiteral() {
        let md = """
        ```markdown
        **literal** [[don't link]] #code
        ```

        | Name | State |
        | --- | --- |
        | [Note](note.md) | **ready** |
        """
        let styled = MarkdownProseStyler.style(markdown: md, accentColor: .systemBlue)
        XCTAssertTrue(styled.attributedText.string.contains("**literal** [[don't link]] #code"))
        XCTAssertTrue(styled.attributedText.string.contains("| [Note](note.md) | **ready** |"))
        XCTAssertEqual(styled.projection.source, md)
        XCTAssertTrue(styled.links.isEmpty)
        XCTAssertTrue(styled.hashtags.isEmpty)

        // When cursor is active inside the code block, raw fences reveal verbatim too.
        let activeStyled = MarkdownProseStyler.style(
            markdown: md,
            accentColor: .systemBlue,
            activeSourceSelection: NSRange(location: 15, length: 0)
        )
        XCTAssertEqual(activeStyled.attributedText.string, md)
        XCTAssertEqual(activeStyled.projection.source, md)
    }

    func testEditProjectionMapsEscapedPunctuationWithoutCreatingALink() {
        let md = #"Send \[draft](private.md) on Friday."#
        let styled = MarkdownProseStyler.style(markdown: md, accentColor: .systemBlue)
        let visible = styled.attributedText.string as NSString
        XCTAssertEqual(visible as String, "Send [draft](private.md) on Friday.")
        XCTAssertTrue(styled.links.isEmpty)
        let bracket = visible.range(of: "[")
        guard bracket.location != NSNotFound else { return XCTFail("Missing literal bracket") }
        let edit = styled.projection.edit(in: bracket, replacement: "")
        XCTAssertEqual((md as NSString).replacingCharacters(in: edit.range, with: edit.replacement),
                       "Send draft](private.md) on Friday.")
    }

    func testCodecHardeningProtectsLeadingTablesUnclosedFencesAndIndentedCode() {
        // 1. Leading table is not treated as lead-note text
        let tableNote = "# Budget\n\n| Item | Cost |\n| --- | --- |\n| Rent | 1000 |\n"
        XCTAssertEqual(SegmentedDocumentCodec.extractLeadNoteText(from: tableNote), "")

        // 2. Unclosed fence does not swallow subsequent checklist
        let unclosed = "# Notes\n\n```swift\nlet x = 1\n\n- [ ] Buy milk\n"
        let parsedUnclosed = SegmentedDocumentCodec.parse(unclosed)
        XCTAssertTrue(parsedUnclosed.blocks.contains {
            if case .checklist(_, let items) = $0 { return items.first?.title == "Buy milk" }
            return false
        })

        // 3. 4-space indented code is not stolen as H1 title or checklist
        let indented = "    # Python comment\n    - [ ] Not a checklist\n"
        let parsedIndented = SegmentedDocumentCodec.parse(indented)
        XCTAssertFalse(parsedIndented.hasLeadingTitle)
        XCTAssertEqual(parsedIndented.blocks.count, 1)
        if case .prose = parsedIndented.blocks[0] {} else {
            XCTFail("Expected indented code to stay prose")
        }
    }


    func testSpacedMarkdownLinkDestinationsParseAsLinksOutsideCode() {
        let md = """
        - [This week](this week.md)
        - `[This week](this week.md)`
        - [Apple](https://apple.com "Apple")
        """
        let blocks = MarkdownProseParser.parseReadBlocks(md)
        guard case .unorderedList(_, let items) = blocks.first, items.count == 3 else {
            return XCTFail("Expected 3-item unorderedList")
        }
        guard case .paragraph(_, let firstInlines) = items[0].blocks.first else {
            return XCTFail("Expected paragraph")
        }
        XCTAssertEqual(
            firstInlines,
            [.link(target: "this week.md", label: "This week", explicitAlias: nil, usesWikilink: false, traits: [])]
        )

        guard case .paragraph(_, let secondInlines) = items[1].blocks.first else {
            return XCTFail("Expected paragraph")
        }
        XCTAssertEqual(secondInlines, [.code("[This week](this week.md)")])

        guard case .paragraph(_, let thirdInlines) = items[2].blocks.first else {
            return XCTFail("Expected paragraph")
        }
        XCTAssertEqual(
            thirdInlines,
            [.link(target: "https://apple.com", label: "Apple", explicitAlias: nil, usesWikilink: false, traits: [])]
        )
    }


    func testPreservesExtraBlankLinesBetweenBlocks() {
        let singleBlank = """
        - [[Workout.md]]

        ## Recently active tools
        """
        let singleBlocks = MarkdownProseParser.parseReadBlocks(singleBlank)
        XCTAssertEqual(singleBlocks.count, 2)
        if case .unorderedList = singleBlocks[0] {} else { XCTFail("Expected unorderedList") }
        if case .heading = singleBlocks[1] {} else { XCTFail("Expected heading") }

        let fiveBlanks = """
        - [[Workout.md]]





        ## Recently active tools
        """
        let fiveBlocks = MarkdownProseParser.parseReadBlocks(fiveBlanks)
        XCTAssertEqual(fiveBlocks.count, 3)
        if case .unorderedList = fiveBlocks[0] {} else { XCTFail("Expected unorderedList") }
        if case .blankLines(_, let count) = fiveBlocks[1] {
            XCTAssertEqual(count, 4, "5 blank lines between blocks = 1 standard separator + 4 extra blank lines")
        } else {
            XCTFail("Expected .blankLines block between list and heading")
        }
        if case .heading = fiveBlocks[2] {} else { XCTFail("Expected heading") }
    }

    func testPreservesExtraBlankLinesBetweenParagraphsAndInsideBlockquotes() {
        let md = """
        First paragraph


        Second paragraph

        > Quote one
        >
        >
        >
        > Quote two
        """
        let blocks = MarkdownProseParser.parseReadBlocks(md)
        XCTAssertEqual(blocks.count, 4)
        if case .paragraph = blocks[0] {} else { XCTFail("Expected first paragraph") }
        if case .blankLines(_, let count) = blocks[1] {
            XCTAssertEqual(count, 1)
        } else {
            XCTFail("Expected 1 extra blank line between paragraphs")
        }
        if case .paragraph = blocks[2] {} else { XCTFail("Expected second paragraph") }
        guard case .blockquote(_, let children) = blocks[3] else {
            return XCTFail("Expected blockquote")
        }
        XCTAssertEqual(children.count, 3)
        if case .blankLines(_, let quoteCount) = children[1] {
            XCTAssertEqual(quoteCount, 2)
        } else {
            XCTFail("Expected 2 extra blank lines inside blockquote")
        }
    }


    func testPrepareHandlesWikilinksAndSpacedLinksOutsideAndInsideCode() {
        let md = "See [[notes/home|Home]] and `[[literal]] [raw](a b.md)` then [This week](this week.md)."
        let blocks = MarkdownProseParser.parseReadBlocks(md)
        guard case .paragraph(_, let inlines) = blocks.first else {
            return XCTFail("Expected single paragraph, got \(blocks)")
        }

        let links = inlines.compactMap { inline -> (target: String, label: String)? in
            if case .link(let target, let label, _, _, _) = inline {
                return (target, label)
            }
            return nil
        }
        XCTAssertEqual(links.count, 2)
        XCTAssertEqual(links.first?.target, "notes/home")
        XCTAssertEqual(links.first?.label, "Home")
        XCTAssertEqual(links.last?.target, "this week.md")
        XCTAssertEqual(links.last?.label, "This week")

        let codeSpans = inlines.compactMap { inline -> String? in
            if case .code(let text) = inline { return text }
            return nil
        }
        XCTAssertEqual(codeSpans, ["[[literal]] [raw](a b.md)"])
    }

}
