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

    func testLinkListExtractionMatchesAllLinkUnorderedListWithDescriptionsAndIcons() {
        let md = """
        - [[projects/spiti/README|Spiti+]]
        - [[projects/pod0/README]]
        - [Kalymnos](projects/kalymnos/README.md)
        - [Apple](https://apple.com)
        """
        let blocks = MarkdownProseParser.parseReadBlocks(md)
        guard case .unorderedList(_, let items) = blocks.first else {
            return XCTFail("Expected unorderedList")
        }

        let spitiImage = UIImage(systemName: "house.fill")!
        let spitiEntry = WorkspaceEntrySummary(
            path: "projects/spiti/README.md",
            title: "Spiti+",
            preview: nil,
            updatedAt: .distantPast,
            dueDateString: nil,
            dueDate: nil,
            tags: [],
            isContact: false,
            phone: nil,
            email: nil,
            role: nil,
            directoryLabel: nil,
            icon: "icon.png",
            isPinned: false,
            shortDescription: "Shared Markdown workspace",
            description: "Longer description"
        )
        let pod0Entry = WorkspaceEntrySummary(
            path: "projects/pod0/README.md",
            title: "Pod0",
            preview: nil,
            updatedAt: .distantPast,
            dueDateString: nil,
            dueDate: nil,
            tags: [],
            isContact: false,
            phone: nil,
            email: nil,
            role: nil,
            directoryLabel: nil,
            icon: "🎙️",
            isPinned: false,
            shortDescription: nil,
            description: "Podcast player with transcripts"
        )
        let kalymnosEntry = WorkspaceEntrySummary(
            path: "projects/kalymnos/README.md",
            title: "Kalymnos guidebook",
            preview: nil,
            updatedAt: .distantPast,
            dueDateString: nil,
            dueDate: nil,
            tags: [],
            isContact: false,
            phone: nil,
            email: nil,
            role: nil,
            directoryLabel: nil,
            icon: nil,
            isPinned: false,
            shortDescription: "Offline climbing guide",
            description: nil
        )

        let linkItems = MarkdownReadView.extractLinkListItems(
            from: items,
            resolveLinkedEntry: { target in
                switch target {
                case "projects/spiti/README": return spitiEntry
                case "projects/pod0/README": return pod0Entry
                case "projects/kalymnos/README.md": return kalymnosEntry
                default: return nil
                }
            },
            resolveEntryIconImage: { entry in
                entry.path == spitiEntry.path ? spitiImage : nil
            }
        )

        XCTAssertEqual(linkItems?.count, 4)
        XCTAssertEqual(linkItems?[0].title, "Spiti+")
        XCTAssertEqual(linkItems?[0].subtitle, "Shared Markdown workspace")
        XCTAssertTrue(linkItems?[0].iconImage === spitiImage)
        XCTAssertNil(linkItems?[0].emojiIcon)
        XCTAssertEqual(linkItems?[0].isExternal, false)

        XCTAssertEqual(linkItems?[1].title, "Pod0")
        XCTAssertEqual(linkItems?[1].subtitle, "Podcast player with transcripts")
        XCTAssertNil(linkItems?[1].iconImage)
        XCTAssertEqual(linkItems?[1].emojiIcon, "🎙️")
        XCTAssertEqual(linkItems?[1].isExternal, false)

        XCTAssertEqual(linkItems?[2].title, "Kalymnos")
        XCTAssertEqual(linkItems?[2].subtitle, "Offline climbing guide")
        XCTAssertNil(linkItems?[2].iconImage)
        XCTAssertNil(linkItems?[2].emojiIcon)
        XCTAssertEqual(linkItems?[2].isExternal, false)

        XCTAssertEqual(linkItems?[3].title, "Apple")
        XCTAssertNil(linkItems?[3].subtitle)
        XCTAssertEqual(linkItems?[3].isExternal, true)
    }

    func testLinkListExtractionRejectsMixedTrailingTextOrNestedBulletLists() {
        let mixed = """
        - [[projects/spiti/README|Spiti+]]
        - Just a regular bullet
        """
        if case .unorderedList(_, let items) = MarkdownProseParser.parseReadBlocks(mixed).first {
            XCTAssertNil(MarkdownReadView.extractLinkListItems(from: items, resolveLinkedEntry: { _ in nil }))
        } else {
            XCTFail("Expected unorderedList")
        }

        let withTrailingTag = """
        - [[projects/spiti/README|Spiti+]] #status/plan
        """
        if case .unorderedList(_, let items) = MarkdownProseParser.parseReadBlocks(withTrailingTag).first {
            XCTAssertNil(MarkdownReadView.extractLinkListItems(from: items, resolveLinkedEntry: { _ in nil }))
        } else {
            XCTFail("Expected unorderedList")
        }

        let nested = """
        - [[projects/spiti/README|Spiti+]]
          - [[projects/pod0/README|Pod0]]
        """
        if case .unorderedList(_, let items) = MarkdownProseParser.parseReadBlocks(nested).first {
            XCTAssertNil(MarkdownReadView.extractLinkListItems(from: items, resolveLinkedEntry: { _ in nil }))
        } else {
            XCTFail("Expected unorderedList")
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

    func testPartitionUnorderedListExtractsConsecutiveLinkRunsFromMixedLists() {
        let md = """
        - hello #status/fine
        -
        - [[household-plans|Household plans]]
        - [[relationships|Relationships]]
        - [This week](this week.md)
        - [[milestones|Milestones]]
        """
        let blocks = MarkdownProseParser.parseReadBlocks(md)
        guard case .unorderedList(_, let items) = blocks.first else {
            return XCTFail("Expected unorderedList")
        }
        let runs = MarkdownReadView.partitionUnorderedList(items, resolveLinkedEntry: { _ in nil })
        XCTAssertEqual(runs.count, 2)
        if case .bullets(let bullets) = runs[0] {
            XCTAssertEqual(bullets.count, 2)
        } else {
            XCTFail("Expected leading bullets run")
        }
        if case .linkList(let links) = runs[1] {
            XCTAssertEqual(links.map(\.title), ["Household plans", "Relationships", "This week", "Milestones"])
            XCTAssertEqual(links[2].target, "this week.md")
        } else {
            XCTFail("Expected trailing linkList run")
        }
    }

    func testLinkListRendersRealUICollectionViewWithListCells() {
        let md = """
        - [[projects/spiti/README|Spiti+]]
        - [This week](this week.md)
        """
        let view = MarkdownReadView(
            markdown: md,
            accentColor: .blue,
            workspaceRevisionTick: 0,
            liveMarkers: [],
            liveHighlights: [],
            resolveLinkedEntry: { _ in nil },
            onOpenLink: { _ in },
            onOpenTag: { _ in }
        )

        let host = UIHostingController(rootView: view)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 600))
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.frame = window.bounds
        host.view.setNeedsLayout()
        host.view.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))

        func findCollectionView(in root: UIView) -> UICollectionView? {
            if let cv = root as? UICollectionView { return cv }
            for subview in root.subviews {
                if let found = findCollectionView(in: subview) { return found }
            }
            return nil
        }

        guard let collectionView = findCollectionView(in: host.view) else {
            return XCTFail("Expected MarkdownReadView link list to be backed by a real UICollectionView")
        }
        collectionView.layoutIfNeeded()
        XCTAssertEqual(collectionView.numberOfItems(inSection: 0), 2)
        let listCells = collectionView.visibleCells.compactMap { $0 as? UICollectionViewListCell }
        XCTAssertEqual(listCells.count, 2, "Expected real UICollectionViewListCell instances")
    }

    func testLinkListMixedIconsAlignAllTitlesAndMatchRowHeights() {
        let iconImage = UIGraphicsImageRenderer(size: CGSize(width: 28, height: 28)).image { ctx in
            UIColor.systemOrange.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 28, height: 28))
        }
        let items = [
            MarkdownReadView.LinkListItem(
                id: 0, target: "a.md", title: "Household", subtitle: nil,
                emojiIcon: nil, iconImage: nil, isExternal: false
            ),
            MarkdownReadView.LinkListItem(
                id: 1, target: "b.md", title: "Spiti+", subtitle: nil,
                emojiIcon: nil, iconImage: iconImage, isExternal: false
            ),
            MarkdownReadView.LinkListItem(
                id: 2, target: "c.md", title: "Pod0", subtitle: nil,
                emojiIcon: "🎙️", iconImage: nil, isExternal: false
            ),
            MarkdownReadView.LinkListItem(
                id: 3, target: "d.md", title: "Cut Tracker", subtitle: "iPhone and Apple Watch weight tracker",
                emojiIcon: nil, iconImage: nil, isExternal: false
            ),
            MarkdownReadView.LinkListItem(
                id: 4, target: "e.md", title: "DigDig", subtitle: "Coding-agent session discovery",
                emojiIcon: nil, iconImage: iconImage, isExternal: false
            ),
        ]

        let collectionView = renderLinkListCollectionView(items: items)
        let cells = (0..<items.count).compactMap {
            collectionView.cellForItem(at: IndexPath(item: $0, section: 0)) as? UICollectionViewListCell
        }
        XCTAssertEqual(cells.count, items.count)

        let titleMinXs = cells.enumerated().compactMap { index, cell in
            titleLabelMinX(in: cell, matching: items[index].title, relativeTo: collectionView)
        }
        XCTAssertEqual(titleMinXs.count, items.count)
        let referenceX = titleMinXs[0]
        for (index, x) in titleMinXs.enumerated() {
            XCTAssertEqual(
                x, referenceX, accuracy: 0.5,
                "Row \(index) (\(items[index].title)) should align with icon rows"
            )
        }

        // Single-line rows without icons must match single-line rows with icons.
        XCTAssertGreaterThanOrEqual(cells[0].frame.height, 48)
        XCTAssertEqual(cells[0].frame.height, cells[1].frame.height, accuracy: 0.5)
        XCTAssertEqual(cells[0].frame.height, cells[2].frame.height, accuracy: 0.5)

        // Subtitle rows without icons must match subtitle rows with icons.
        XCTAssertEqual(cells[3].frame.height, cells[4].frame.height, accuracy: 0.5)
    }

    func testLinkListWithoutAnyIconsMaintainsConsistentHeightWithoutLeadingGutter() {
        let items = [
            MarkdownReadView.LinkListItem(
                id: 0, target: "household.md", title: "Household", subtitle: nil,
                emojiIcon: nil, iconImage: nil, isExternal: false
            ),
            MarkdownReadView.LinkListItem(
                id: 1, target: "inbox.md", title: "Inbox", subtitle: nil,
                emojiIcon: nil, iconImage: nil, isExternal: false
            ),
            MarkdownReadView.LinkListItem(
                id: 2, target: "projects.md", title: "Projects", subtitle: nil,
                emojiIcon: nil, iconImage: nil, isExternal: false
            ),
        ]

        let collectionView = renderLinkListCollectionView(items: items)
        let cells = (0..<items.count).compactMap {
            collectionView.cellForItem(at: IndexPath(item: $0, section: 0)) as? UICollectionViewListCell
        }
        XCTAssertEqual(cells.count, items.count)

        for (index, cell) in cells.enumerated() {
            XCTAssertGreaterThanOrEqual(
                cell.frame.height, 48,
                "Iconless row \(index) should still match the 48pt icon-row minimum height"
            )
            XCTAssertEqual(cell.frame.height, cells[0].frame.height, accuracy: 0.5)
            let titleFrame = titleLabelFrame(in: cell, matching: items[index].title, relativeTo: cell)
            XCTAssertNotNil(titleFrame)
            if let titleFrame {
                XCTAssertEqual(
                    titleFrame.midY, cell.bounds.midY, accuracy: 1.5,
                    "Iconless row \(index) title should remain vertically centered inside the \(cell.frame.height)pt row"
                )
            }
            let titleX = titleLabelMinX(in: cell, matching: items[index].title, relativeTo: collectionView)
            XCTAssertNotNil(titleX)
            XCTAssertLessThan(
                titleX ?? 999, 30,
                "Iconless list should keep titles flush with the leading margin rather than reserving an empty icon column"
            )
        }
    }

    private func renderLinkListCollectionView(items: [MarkdownReadView.LinkListItem]) -> UICollectionView {
        let container = MarkdownLinkListContainer(
            items: items,
            appearance: .default,
            onOpenLink: { _ in },
            onRemove: nil
        )
        .padding(.horizontal, 20)

        let host = UIHostingController(rootView: container)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 600))
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.frame = window.bounds
        host.view.setNeedsLayout()
        host.view.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))

        func findCollectionView(in root: UIView) -> UICollectionView? {
            if let cv = root as? UICollectionView { return cv }
            for subview in root.subviews {
                if let found = findCollectionView(in: subview) { return found }
            }
            return nil
        }

        let collectionView = findCollectionView(in: host.view)!
        collectionView.layoutIfNeeded()
        return collectionView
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

    func testPreservesExtraBlankLinesBetweenListItemsAndSplitsLinkListRuns() {
        let md = """
        - [[Mosaico]]
        - [[Pod0]]



        - [[Infrastructure]]
        - [[Maccy]]
        """
        let blocks = MarkdownProseParser.parseReadBlocks(md)
        guard case .unorderedList(_, let items) = blocks.first else {
            return XCTFail("Expected unorderedList")
        }
        XCTAssertEqual(items.count, 4)
        XCTAssertEqual(items[0].extraLeadingBlankLines, 0)
        XCTAssertEqual(items[1].extraLeadingBlankLines, 0)
        XCTAssertEqual(items[2].extraLeadingBlankLines, 2)
        XCTAssertEqual(items[3].extraLeadingBlankLines, 0)

        let runs = MarkdownReadView.partitionUnorderedList(items, resolveLinkedEntry: { _ in nil })
        XCTAssertEqual(runs.count, 3)
        if case .linkList(let firstGroup) = runs[0] {
            XCTAssertEqual(firstGroup.count, 2)
        } else {
            XCTFail("Expected first linkList run")
        }
        XCTAssertEqual(runs[1], .blankLines(2))
        if case .linkList(let secondGroup) = runs[2] {
            XCTAssertEqual(secondGroup.count, 2)
        } else {
            XCTFail("Expected second linkList run")
        }
    }

    func testReadViewRendersTallerWhenExtraBlankLinesArePresent() {
        let compactMarkdown = """
        - [[Workout.md]]

        ## Recently active tools

        - [[Infrastructure]]
        """
        let spacedMarkdown = """
        - [[Workout.md]]





        ## Recently active tools

        - [[Infrastructure]]
        """

        let compactHeight = measureReadViewHeight(markdown: compactMarkdown)
        let spacedHeight = measureReadViewHeight(markdown: spacedMarkdown)
        XCTAssertGreaterThan(
            spacedHeight - compactHeight, 60,
            "4 extra blank lines should visibly increase rendered height (compact=\(compactHeight), spaced=\(spacedHeight))"
        )
    }

    func testLinkListItemEqualityComparesIconImageByValueAndKey() {
        func makeSolidImage(_ color: UIColor) -> UIImage {
            UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8)).image { ctx in
                color.setFill()
                ctx.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
            }
        }

        let red1 = makeSolidImage(.red)
        let red2 = makeSolidImage(.red)
        let blue = makeSolidImage(.blue)
        XCTAssertFalse(red1 === red2)

        let itemA = MarkdownReadView.LinkListItem(
            id: 0, target: "a.md", title: "A", subtitle: nil,
            emojiIcon: nil, iconImage: red1, isExternal: false
        )
        let itemB = MarkdownReadView.LinkListItem(
            id: 0, target: "a.md", title: "A", subtitle: nil,
            emojiIcon: nil, iconImage: red2, isExternal: false
        )
        let itemC = MarkdownReadView.LinkListItem(
            id: 0, target: "a.md", title: "A", subtitle: nil,
            emojiIcon: nil, iconImage: blue, isExternal: false
        )
        XCTAssertEqual(itemA, itemB)
        XCTAssertNotEqual(itemA, itemC)

        let keyedA = MarkdownReadView.LinkListItem(
            id: 0, target: "a.md", title: "A", subtitle: nil,
            emojiIcon: nil, iconImage: red1, isExternal: false, iconImageKey: "assets/icon.png"
        )
        let keyedB = MarkdownReadView.LinkListItem(
            id: 0, target: "a.md", title: "A", subtitle: nil,
            emojiIcon: nil, iconImage: red2, isExternal: false, iconImageKey: "assets/icon.png"
        )
        let keyedOther = MarkdownReadView.LinkListItem(
            id: 0, target: "a.md", title: "A", subtitle: nil,
            emojiIcon: nil, iconImage: red2, isExternal: false, iconImageKey: "assets/other.png"
        )
        XCTAssertEqual(keyedA, keyedB)
        XCTAssertNotEqual(keyedA, keyedOther)
    }

    func testLinkListPullsFrontmatterStatusBadgeAndRendersTrailingAccessory() {
        let md = """
        - [Shared Color Recipe](shared-color-recipe.md)
        - [Plain Note](plain.md)
        """
        let blocks = MarkdownProseParser.parseReadBlocks(md)
        guard case .unorderedList(_, let items) = blocks.first else {
            return XCTFail("Expected unorderedList")
        }

        var withStatus = WorkspaceEntrySummary(
            path: "shared-color-recipe.md",
            title: "Shared Color Recipe",
            preview: nil,
            updatedAt: Date(),
            dueDateString: nil,
            dueDate: nil,
            tags: [],
            isContact: false,
            phone: nil,
            email: nil,
            role: nil,
            directoryLabel: nil,
            icon: nil,
            isPinned: false
        )
        withStatus.frontmatterProperties = ["status": "in-progress"]

        let plain = WorkspaceEntrySummary(
            path: "plain.md",
            title: "Plain Note",
            preview: nil,
            updatedAt: Date(),
            dueDateString: nil,
            dueDate: nil,
            tags: [],
            isContact: false,
            phone: nil,
            email: nil,
            role: nil,
            directoryLabel: nil,
            icon: nil,
            isPinned: false
        )

        let linkItems = MarkdownReadView.extractLinkListItems(
            from: items,
            resolveLinkedEntry: { target in
                target == "shared-color-recipe.md" ? withStatus : plain
            }
        )
        XCTAssertEqual(linkItems?.count, 2)
        XCTAssertEqual(linkItems?[0].statusBadge, "in-progress")
        XCTAssertNil(linkItems?[1].statusBadge)

        if let linkItems {
            let collectionView = renderLinkListCollectionView(items: linkItems)
            let statusCell = collectionView.cellForItem(at: IndexPath(item: 0, section: 0)) as? UICollectionViewListCell
            let plainCell = collectionView.cellForItem(at: IndexPath(item: 1, section: 0)) as? UICollectionViewListCell
            XCTAssertEqual(statusCell?.accessories.count, 2)
            XCTAssertEqual(statusCell?.accessibilityValue, "in-progress")
            XCTAssertEqual(plainCell?.accessories.count, 1)
            XCTAssertNil(plainCell?.accessibilityValue)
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

    func testMacCoalescingCombinesConsecutiveProseAndSplitsAroundInteractiveBlocks() {
        let proseOnly = """
        # Heading 1

        First paragraph with [[notes/home|Home]] and #family tag.

        ## Heading 2

        - Bullet one with **bold**
        - Bullet two with `code`
          - Nested sub-bullet
        - Bullet three

        1. Ordered one
        2. Ordered two

        Closing paragraph.
        """

        let view = MarkdownReadView(
            markdown: proseOnly,
            accentColor: .blue,
            appearance: .default,
            workspaceRevisionTick: 0,
            liveMarkers: [],
            liveHighlights: [],
            resolveLinkedEntry: { _ in nil },
            onOpenLink: { _ in },
            onOpenTag: { _ in }
        )
        let blocks = MarkdownProseParser.parseReadBlocks(proseOnly)
        XCTAssertGreaterThan(blocks.count, 5)

        let segments = view.buildMacSegments(from: blocks, spacing: 10)
        XCTAssertEqual(segments.count, 1, "All contiguous headings, paragraphs, bullets, and ordered items must coalesce into 1 segment")
        guard case .coalescedProse(_, let attributed, _) = segments[0] else {
            return XCTFail("Expected a single coalescedProse segment")
        }
        XCTAssertTrue(attributed.string.contains("Heading 1"))
        XCTAssertTrue(attributed.string.contains("Home"))
        XCTAssertTrue(attributed.string.contains("#family"))
        XCTAssertTrue(attributed.string.contains("Bullet one"))
        XCTAssertTrue(attributed.string.contains("Nested sub-bullet"))
        XCTAssertTrue(attributed.string.contains("Ordered one"))
        XCTAssertTrue(attributed.string.contains("Closing paragraph."))

        var linkURLs: [URL] = []
        attributed.enumerateAttribute(.link, in: NSRange(location: 0, length: attributed.length)) { value, _, _ in
            if let url = value as? URL {
                linkURLs.append(url)
            }
        }
        XCTAssertEqual(linkURLs.count, 2, "Wikilink and #tag must retain their .link URL attributes in the coalesced NSAttributedString")

        #if targetEnvironment(macCatalyst)
        let host = UIHostingController(rootView: view)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 640, height: 1200))
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        let textViews = collectSubviews(ofType: UITextView.self, in: host.view)
        XCTAssertEqual(textViews.count, 1, "Rich prose note on Mac Catalyst must instantiate exactly 1 UITextView")
        window.isHidden = true
        #endif

        // Interactive blocks (code block, link list, thematic break) split prose segments cleanly.
        let mixed = """
        # Intro

        Before code.

        ```swift
        let x = 1
        ```

        After code.

        - [[a.md|Page A]]
        - [[b.md|Page B]]

        Trailing note.
        """
        let mixedView = MarkdownReadView(
            markdown: mixed,
            accentColor: .blue,
            appearance: .default,
            workspaceRevisionTick: 0,
            liveMarkers: [],
            liveHighlights: [],
            resolveLinkedEntry: { _ in nil },
            onOpenLink: { _ in },
            onOpenTag: { _ in }
        )
        let mixedSegments = mixedView.buildMacSegments(from: MarkdownProseParser.parseReadBlocks(mixed), spacing: 10)
        XCTAssertEqual(mixedSegments.count, 5, "Expected [prose, codeBlock, prose, linkList, prose]")
        if case .coalescedProse = mixedSegments[0] {} else { XCTFail("Segment 0 should be coalescedProse") }
        if case .block(_, .codeBlock, _) = mixedSegments[1] {} else { XCTFail("Segment 1 should be codeBlock") }
        if case .coalescedProse = mixedSegments[2] {} else { XCTFail("Segment 2 should be coalescedProse") }
        if case .linkList(_, let items, _) = mixedSegments[3] {
            XCTAssertEqual(items.count, 2)
        } else {
            XCTFail("Segment 3 should be linkList")
        }
        if case .coalescedProse = mixedSegments[4] {} else { XCTFail("Segment 4 should be coalescedProse") }
    }

    private func collectSubviews<T: UIView>(ofType type: T.Type, in root: UIView) -> [T] {
        var result: [T] = []
        if let match = root as? T {
            result.append(match)
        }
        for subview in root.subviews {
            result.append(contentsOf: collectSubviews(ofType: type, in: subview))
        }
        return result
    }

    private func measureReadViewHeight(markdown: String) -> CGFloat {
        let view = MarkdownReadView(
            markdown: markdown,
            accentColor: .blue,
            appearance: .default,
            workspaceRevisionTick: 0,
            liveMarkers: [],
            liveHighlights: [],
            resolveLinkedEntry: { _ in nil },
            onOpenLink: { _ in },
            onOpenTag: { _ in }
        )
        let host = UIHostingController(rootView: view)
        let fitting = host.sizeThatFits(in: CGSize(width: 390, height: CGFloat.greatestFiniteMagnitude))
        return fitting.height
    }

    private func titleLabelMinX(
        in root: UIView,
        matching text: String,
        relativeTo coordinateSpace: UIView
    ) -> CGFloat? {
        titleLabelFrame(in: root, matching: text, relativeTo: coordinateSpace)?.minX
    }

    private func titleLabelFrame(
        in root: UIView,
        matching text: String,
        relativeTo coordinateSpace: UIView
    ) -> CGRect? {
        if let label = root as? UILabel, label.text == text {
            return label.convert(label.bounds, to: coordinateSpace)
        }
        for subview in root.subviews {
            if let frame = titleLabelFrame(in: subview, matching: text, relativeTo: coordinateSpace) {
                return frame
            }
        }
        return nil
    }
}
