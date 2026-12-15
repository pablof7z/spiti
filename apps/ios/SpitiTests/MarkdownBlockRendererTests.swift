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
}
