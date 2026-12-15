import SwiftUI
import UIKit
import XCTest
@testable import Spiti

final class MarkdownBlockRendererTests: XCTestCase {
    func testCardsBlockParsesLinksAndCyclesColors() throws {
        let code = """
        - [Ideas](ideas/README.md)
        - [Decisions](decisions/README.md)
        - [test3](test3.md)

        - colors:
          - hsl(210, 70%, 50%)
          - hsl(340, 70%, 50%)
        """

        let resolved = MarkdownBlockRendererRegistry.resolve(language: "cards", code: code)
        guard case .cards(let spec) = resolved else {
            return XCTFail("Expected .cards resolved block")
        }

        XCTAssertEqual(spec.items.count, 3)
        XCTAssertEqual(spec.items[0].label, "Ideas")
        XCTAssertEqual(spec.items[0].target, "ideas/README.md")
        XCTAssertEqual(spec.items[1].label, "Decisions")
        XCTAssertEqual(spec.items[1].target, "decisions/README.md")
        XCTAssertEqual(spec.items[2].label, "test3")
        XCTAssertEqual(spec.items[2].target, "test3.md")

        XCTAssertEqual(spec.colors.count, 2)
        // Ideas (0) and test3 (2) both get hsl1; Decisions (1) gets hsl2.
        XCTAssertEqual(spec.color(at: 0), spec.colors[0])
        XCTAssertEqual(spec.color(at: 1), spec.colors[1])
        XCTAssertEqual(spec.color(at: 2), spec.colors[0])
        XCTAssertNotEqual(spec.color(at: 0), spec.color(at: 1))
    }

    func testCardsBlockSupportsUnbulletedColorsAndWikilinks() throws {
        let code = """
        - [[projects/spiti/README|Spiti+]]
        - [[projects/pod0/README]] — Podcast player

        colors:
          - #3b82f6
          - orange
        """

        let resolved = MarkdownBlockRendererRegistry.resolve(language: "CARDS ", code: code)
        guard case .cards(let spec) = resolved else {
            return XCTFail("Expected .cards resolved block")
        }

        XCTAssertEqual(spec.items.count, 2)
        XCTAssertTrue(spec.items[0].usesWikilink)
        XCTAssertEqual(spec.items[0].target, "projects/spiti/README")
        XCTAssertEqual(spec.items[0].alias, "Spiti+")
        XCTAssertEqual(spec.items[1].target, "projects/pod0/README")
        XCTAssertEqual(spec.items[1].explicitSubtitle, "Podcast player")
        XCTAssertEqual(spec.colors.count, 2)
        XCTAssertNotNil(spec.color(at: 0))
        XCTAssertNotNil(spec.color(at: 1))
    }

    func testCardsBlockSupportsInlineColorsAndSpaceSeparatedHSL() throws {
        let code = """
        - [One](one.md)
        - [Two](two.md)
        colors: [hsl(120 60% 45%), hsla(0, 100%, 50%, 0.5)]
        """

        let resolved = MarkdownBlockRendererRegistry.resolve(language: "cards", code: code)
        guard case .cards(let spec) = resolved else {
            return XCTFail("Expected .cards resolved block")
        }

        XCTAssertEqual(spec.colors.count, 2)
        let first = try XCTUnwrap(spec.color(at: 0))
        XCTAssertGreaterThan(first.green, first.red)
        XCTAssertGreaterThan(first.green, first.blue)

        let second = try XCTUnwrap(spec.color(at: 1))
        XCTAssertEqual(second.red, 1.0, accuracy: 0.01)
        XCTAssertEqual(second.green, 0.0, accuracy: 0.01)
        XCTAssertEqual(second.blue, 0.0, accuracy: 0.01)
        XCTAssertEqual(second.alpha, 0.5, accuracy: 0.01)
    }

    func testCardsBlockWithoutColorsReturnsNilColor() throws {
        let code = """
        - [Ideas](ideas/README.md)
        - [Plans](plans/README.md)
        """

        let resolved = MarkdownBlockRendererRegistry.resolve(language: "cards", code: code)
        guard case .cards(let spec) = resolved else {
            return XCTFail("Expected .cards resolved block")
        }

        XCTAssertEqual(spec.items.count, 2)
        XCTAssertTrue(spec.colors.isEmpty)
        XCTAssertNil(spec.color(at: 0))
    }

    func testRegistryFallsBackToNilForUnknownLanguageOrEmptyCards() {
        XCTAssertNil(MarkdownBlockRendererRegistry.resolve(language: "swift", code: "let x = 1"))
        XCTAssertNil(MarkdownBlockRendererRegistry.resolve(language: nil, code: "- [Ideas](ideas/README.md)"))
        XCTAssertNil(MarkdownBlockRendererRegistry.resolve(language: "cards", code: "just plain text"))
    }

    func testCardColorSpecParsesHexAndHSLAccurately() throws {
        let redHSL = try XCTUnwrap(CardColorSpec.parse("hsl(0, 100%, 50%)"))
        XCTAssertEqual(redHSL.red, 1.0, accuracy: 0.001)
        XCTAssertEqual(redHSL.green, 0.0, accuracy: 0.001)
        XCTAssertEqual(redHSL.blue, 0.0, accuracy: 0.001)

        let shortHex = try XCTUnwrap(CardColorSpec.parse("#0f0"))
        XCTAssertEqual(shortHex.red, 0.0, accuracy: 0.001)
        XCTAssertEqual(shortHex.green, 1.0, accuracy: 0.001)
        XCTAssertEqual(shortHex.blue, 0.0, accuracy: 0.001)

        XCTAssertNil(CardColorSpec.parse("not-a-color"))
    }

    @MainActor
    func testMarkdownReadViewRendersCardsBlockWithNonZeroHeight() {
        let markdown = """
        ## Areas

        ```cards
        - [Ideas](ideas/README.md)
        - [Decisions](decisions/README.md)
        - [Plans](plans/README.md)

        - colors:
          - hsl(210, 70%, 50%)
          - hsl(340, 70%, 50%)
        ```
        """

        let now = Date()
        let entries: [String: WorkspaceEntrySummary] = [
            "ideas/README.md": WorkspaceEntrySummary(
                path: "ideas/README.md",
                title: "Ideas",
                preview: nil,
                updatedAt: now,
                dueDateString: nil,
                dueDate: nil,
                tags: [],
                isContact: false,
                phone: nil,
                email: nil,
                role: nil,
                directoryLabel: nil,
                icon: "💡",
                isPinned: false,
                shortDescription: "Exploratory features and ideas to consider"
            ),
            "decisions/README.md": WorkspaceEntrySummary(
                path: "decisions/README.md",
                title: "Decisions",
                preview: nil,
                updatedAt: now,
                dueDateString: nil,
                dueDate: nil,
                tags: [],
                isContact: false,
                phone: nil,
                email: nil,
                role: nil,
                directoryLabel: nil,
                icon: "⚖️",
                isPinned: false,
                shortDescription: "Product and architecture decisions"
            ),
        ]

        let view = MarkdownReadView(
            markdown: markdown,
            accentColor: .orange,
            workspaceRevisionTick: 1,
            liveMarkers: [],
            liveHighlights: [],
            resolveLinkedEntry: { entries[$0] },
            onOpenLink: { _ in },
            onOpenTag: { _ in }
        )

        let host = UIHostingController(rootView: view)
        host.view.frame = CGRect(x: 0, y: 0, width: 640, height: 800)
        host.view.setNeedsLayout()
        host.view.layoutIfNeeded()

        let fitted = host.sizeThatFits(in: CGSize(width: 640, height: UIView.layoutFittingExpandedSize.height))
        XCTAssertGreaterThan(fitted.height, 120, "Rendered cards grid should occupy card height")
    }

    func testParseInlineCodeColorSupportsExplicitFormatsAndRejectsBareWords() throws {
        let hex6 = try XCTUnwrap(CardColorSpec.parseInlineCodeColor("#7e4325"))
        XCTAssertEqual(hex6.red, Double(0x7e) / 255.0, accuracy: 0.001)
        XCTAssertEqual(hex6.green, Double(0x43) / 255.0, accuracy: 0.001)
        XCTAssertEqual(hex6.blue, Double(0x25) / 255.0, accuracy: 0.001)
        XCTAssertEqual(hex6.alpha, 1.0, accuracy: 0.001)

        let hex3 = try XCTUnwrap(CardColorSpec.parseInlineCodeColor("#0f0"))
        XCTAssertEqual(hex3.green, 1.0, accuracy: 0.001)

        let hex8 = try XCTUnwrap(CardColorSpec.parseInlineCodeColor("#254c7e80"))
        XCTAssertEqual(hex8.alpha, Double(0x80) / 255.0, accuracy: 0.005)

        let rgb = try XCTUnwrap(CardColorSpec.parseInlineCodeColor("rgb(126, 67, 37)"))
        XCTAssertEqual(rgb.red, 126.0 / 255.0, accuracy: 0.001)
        XCTAssertEqual(rgb.green, 67.0 / 255.0, accuracy: 0.001)
        XCTAssertEqual(rgb.blue, 37.0 / 255.0, accuracy: 0.001)

        let rgba = try XCTUnwrap(CardColorSpec.parseInlineCodeColor("rgba(255, 0, 128, 0.5)"))
        XCTAssertEqual(rgba.red, 1.0, accuracy: 0.001)
        XCTAssertEqual(rgba.alpha, 0.5, accuracy: 0.001)

        let hsl = try XCTUnwrap(CardColorSpec.parseInlineCodeColor("hsl(214, 55%, 32%)"))
        XCTAssertGreaterThan(hsl.blue, hsl.red)

        // Bare words and trailing tokens must not be treated as inline color swatches.
        XCTAssertNil(CardColorSpec.parseInlineCodeColor("red"))
        XCTAssertNil(CardColorSpec.parseInlineCodeColor("blue"))
        XCTAssertNil(CardColorSpec.parseInlineCodeColor("#7e4325 foo"))
        XCTAssertNil(CardColorSpec.parseInlineCodeColor("rgb(1, 2, 3).alpha"))
        XCTAssertNil(CardColorSpec.parseInlineCodeColor("hsl(20, 50%, 50%) + 1"))
        XCTAssertNil(CardColorSpec.parseInlineCodeColor("#-12345"))
        XCTAssertNil(CardColorSpec.parseInlineCodeColor("rgb(999, 0, 0)"))
    }

    func testContrastingTextUIColorAdaptsToLuminanceAndAlpha() throws {
        let darkBrown = try XCTUnwrap(CardColorSpec.parseInlineCodeColor("#7e4325"))
        XCTAssertEqual(darkBrown.contrastingTextUIColor, .white)

        let darkBlue = try XCTUnwrap(CardColorSpec.parseInlineCodeColor("#25317e"))
        XCTAssertEqual(darkBlue.contrastingTextUIColor, .white)

        let lightYellow = try XCTUnwrap(CardColorSpec.parseInlineCodeColor("#f5e6a3"))
        XCTAssertEqual(lightYellow.contrastingTextUIColor, .black)

        let translucent = try XCTUnwrap(CardColorSpec.parseInlineCodeColor("rgba(0, 0, 0, 0.1)"))
        let onLight = translucent.contrastingTextUIColor.resolvedColor(with: UITraitCollection(userInterfaceStyle: .light))
        let onDark = translucent.contrastingTextUIColor.resolvedColor(with: UITraitCollection(userInterfaceStyle: .dark))
        XCTAssertEqual(onLight, .black)
        XCTAssertEqual(onDark, .white)
    }

    func testReadAndEditModesRenderInlineCodeColors() throws {
        let readView = MarkdownReadView(
            markdown: "Colors: `#7e4325` and `red`",
            accentColor: .orange,
            workspaceRevisionTick: 1,
            liveMarkers: [],
            liveHighlights: [],
            resolveLinkedEntry: { _ in nil },
            onOpenLink: { _ in },
            onOpenTag: { _ in }
        )

        let font = UIFont.preferredFont(forTextStyle: .body)
        let hexAttr = readView.buildNSAttributedString([.code("#7e4325")], baseFont: font, baseColor: .label, lineSpacing: 0)
        let hexBg = try XCTUnwrap(hexAttr.attribute(.backgroundColor, at: 0, effectiveRange: nil) as? UIColor)
        let hexFg = try XCTUnwrap(hexAttr.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? UIColor)
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        hexBg.getRed(&r, green: &g, blue: &b, alpha: &a)
        XCTAssertEqual(Double(r), Double(0x7e) / 255.0, accuracy: 0.01)
        XCTAssertEqual(Double(g), Double(0x43) / 255.0, accuracy: 0.01)
        XCTAssertEqual(Double(b), Double(0x25) / 255.0, accuracy: 0.01)
        XCTAssertEqual(hexFg, .white)

        let wordAttr = readView.buildNSAttributedString([.code("red")], baseFont: font, baseColor: .label, lineSpacing: 0)
        let wordBg = try XCTUnwrap(wordAttr.attribute(.backgroundColor, at: 0, effectiveRange: nil) as? UIColor)
        XCTAssertEqual(wordBg, .secondarySystemFill)

        let editStyled = MarkdownProseStyler.style(markdown: "`#7e4325` `red`", accentColor: .systemOrange)
        let renderedNS = editStyled.attributedText.string as NSString
        let hexRange = renderedNS.range(of: "#7e4325")
        XCTAssertNotEqual(hexRange.location, NSNotFound)
        let editHexBg = try XCTUnwrap(editStyled.attributedText.attribute(.backgroundColor, at: hexRange.location, effectiveRange: nil) as? UIColor)
        let editHexFg = try XCTUnwrap(editStyled.attributedText.attribute(.foregroundColor, at: hexRange.location, effectiveRange: nil) as? UIColor)
        editHexBg.getRed(&r, green: &g, blue: &b, alpha: &a)
        XCTAssertEqual(Double(r), Double(0x7e) / 255.0, accuracy: 0.01)
        XCTAssertEqual(editHexFg, UIColor.white)

        let redRange = renderedNS.range(of: "red")
        XCTAssertNotEqual(redRange.location, NSNotFound)
        let editWordBg = try XCTUnwrap(editStyled.attributedText.attribute(.backgroundColor, at: redRange.location, effectiveRange: nil) as? UIColor)
        XCTAssertEqual(editWordBg, UIColor.secondarySystemFill)
    }

    func testCardsBlockParsesSameIndentAndTabIndentedColorsLists() throws {
        let unindentedYAML = """
        - [Ideas](ideas/README.md)
        - [Plans](plans/README.md)

        colors:
        - hsl(210, 70%, 50%)
        - hsl(340, 70%, 50%)
        """
        let spec1 = try XCTUnwrap(CardsBlockParser.parse(unindentedYAML))
        XCTAssertEqual(spec1.colors.count, 2)

        let sameIndentBulleted = """
        - [Ideas](ideas/README.md)
        - colors:
        - hsl(210, 70%, 50%)
        - hsl(340, 70%, 50%)
        - [Plans](plans/README.md)
        """
        let spec2 = try XCTUnwrap(CardsBlockParser.parse(sameIndentBulleted))
        XCTAssertEqual(spec2.colors.count, 2)
        XCTAssertEqual(spec2.items.count, 2)

        let tabUnderSpaces = """
        - [Ideas](ideas/README.md)
          - colors:
        \t- hsl(210, 70%, 50%)
        \t- hsl(340, 70%, 50%)
        """
        let spec3 = try XCTUnwrap(CardsBlockParser.parse(tabUnderSpaces))
        XCTAssertEqual(spec3.colors.count, 2)
    }

    func testCardsBlockParsesMarkdownLinkTitlesAndAngleBracketParenDestinations() throws {
        let code = """
        - [Ideas](ideas/README.md "Exploratory ideas")
        - [Notes](<notes/a)b.md> 'Title with single quotes')
        """
        let spec = try XCTUnwrap(CardsBlockParser.parse(code))
        XCTAssertEqual(spec.items.count, 2)
        XCTAssertEqual(spec.items[0].target, "ideas/README.md")
        XCTAssertEqual(WorkspacePath.resolveLink(spec.items[0].target, from: "README.md"), "ideas/README.md")
        XCTAssertEqual(spec.items[1].target, "notes/a)b.md")
    }

    func testCardsBlockRejectsChecklistPrefixesLinkedImagesAndBracketPrefixedLines() {
        let code = """
        - [ ] [Ideas](ideas/README.md)
        - [x] [Plans](plans/README.md)
        - [![Logo](logo.png)](target.md)
        - [Tag] [Tagged](tagged.md)
        """
        XCTAssertNil(CardsBlockParser.parse(code))
    }

    func testCardColorSpecRejectsNaNInfinityTrailingGarbageAndSignedHex() {
        XCTAssertNil(CardColorSpec.parse("hsl(nan, 50%, 50%)"))
        XCTAssertNil(CardColorSpec.parse("hsl(0, nan, 50%)"))
        XCTAssertNil(CardColorSpec.parse("hsla(0, 100%, 50%, nan)"))
        XCTAssertNil(CardColorSpec.parse("hsl(inf, 50%, 50%)"))
        XCTAssertNil(CardColorSpec.parse("hsl(120, 50%, 50%) garbage"))
        XCTAssertNil(CardColorSpec.parse("rgb(nan, 0, 0)"))
        XCTAssertNil(CardColorSpec.parse("rgb(10, 20, 30) trailing"))
        XCTAssertNil(CardColorSpec.parse("#+00ff0"))
        XCTAssertNil(CardColorSpec.parse("#-12345"))
    }

    func testUnresolvedWikilinkUsesDisplayNameAndExternalSchemesClassifyCorrectly() throws {
        let code = """
        - [[ideas/new-idea]]
        - [Call](tel:+15551234567)
        - [Text](sms:+15551234567)
        - [Deep](spiti://open/note)
        """
        let spec = try XCTUnwrap(CardsBlockParser.parse(code))
        XCTAssertEqual(spec.items[0].label, WorkspacePath.displayName(for: "ideas/new-idea"))
        XCTAssertTrue(WorkspacePath.isExternalURL(spec.items[1].target))
        XCTAssertTrue(WorkspacePath.isExternalURL(spec.items[2].target))
        XCTAssertTrue(WorkspacePath.isExternalURL(spec.items[3].target))
    }
}
