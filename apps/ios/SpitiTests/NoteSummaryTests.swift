import XCTest
@testable import Spiti

final class NoteSummaryTests: XCTestCase {
    func testDerivesTrimmedTitleAndPreviewFromExplicitH1() {
        let summary = NoteSummary(
            text: "   \n#   Weekend groceries  \n\n  Oats and oranges  \nThird line",
            pending: false,
            blocked: false,
            showsApproval: true
        )
        XCTAssertFalse(summary.isUntitled)
        XCTAssertEqual(summary.title, "Weekend groceries")
        XCTAssertEqual(summary.preview, "Oats and oranges")
        XCTAssertEqual(summary.syncIndicator, .none)
    }

    func testPlainFirstLineWithoutH1IsUntitledAndBecomesPreview() {
        let plain = NoteSummary(
            text: "Last night I had my call with Stephen.\n\nNot sure how productive it was.",
            pending: false,
            blocked: false,
            showsApproval: false
        )
        XCTAssertTrue(plain.isUntitled)
        XCTAssertEqual(plain.title, "Untitled")
        XCTAssertEqual(plain.preview, "Last night I had my call with Stephen.")

        let h2Only = NoteSummary(
            text: "## Notes\nBody line",
            pending: false,
            blocked: false,
            showsApproval: false
        )
        XCTAssertTrue(h2Only.isUntitled)
        XCTAssertEqual(h2Only.title, "Untitled")
        XCTAssertEqual(h2Only.preview, "Notes")
    }

    func testBlankOrWhitespaceFallsBackToUntitledWithoutPreview() {
        let empty = NoteSummary(text: "", pending: false, blocked: false, showsApproval: false)
        XCTAssertEqual(empty.title, "Untitled")
        XCTAssertNil(empty.preview)

        let whitespace = NoteSummary(text: "   \n\t  ", pending: true, blocked: false, showsApproval: false)
        XCTAssertEqual(whitespace.title, "Untitled")
        XCTAssertNil(whitespace.preview)
        XCTAssertEqual(whitespace.syncIndicator, .none)
    }

    func testDistinguishesWaitingFromBlockedSyncStatus() {
        let waiting = NoteSummary(text: "List", pending: true, blocked: false, showsApproval: true)
        XCTAssertEqual(waiting.syncIndicator, .waiting)
        XCTAssertEqual(waiting.syncIndicator.label, "Waiting to sync")

        let blocked = NoteSummary(text: "List", pending: true, blocked: true, showsApproval: true)
        XCTAssertEqual(blocked.syncIndicator, .needsAttention)
        XCTAssertEqual(blocked.syncIndicator.label, "Needs attention")
    }

    func testStripsMarkdownAndResolvesMentionsForTitleAndPreview() {
        let summary = NoteSummary(
            text: "# **Weekend** plan\n- [ ] Ask [@Alex](household-member:24de3d5d-8019-4cca-9e7a-863f99e6d758) for *oats*",
            pending: false,
            blocked: false,
            showsApproval: false
        )
        XCTAssertFalse(summary.isUntitled)
        XCTAssertEqual(summary.title, "Weekend plan")
        XCTAssertEqual(summary.preview, "Ask @Alex for oats")

        let empty = NoteSummary(text: "   ", pending: false, blocked: false, showsApproval: false)
        XCTAssertTrue(empty.isUntitled)
    }

    func testUnwrapsMarkdownLinksWikilinksBareFilesAndAutolinks() {
        XCTAssertEqual(
            NoteSummary.plainLine(from: "- [Buy a white dress for the play.](family/buy-a-white-dress.md)"),
            "Buy a white dress for the play."
        )
        XCTAssertEqual(
            NoteSummary.plainLine(from: "[Pantelis](crm/pantelis.md) mentioned he might be able to help"),
            "Pantelis mentioned he might be able to help"
        )
        XCTAssertEqual(
            NoteSummary.plainLine(from: "[Platy Gialos](https://en.wikipedia.org/wiki/Platy_Gialos_(Sifnos)) ferry"),
            "Platy Gialos ferry"
        )
        XCTAssertEqual(
            NoteSummary.plainLine(from: #"[Check \[draft\] notes](notes/draft.md) and [**Urgent** doc](urgent.md)"#),
            "Check [draft] notes and Urgent doc"
        )
        XCTAssertEqual(
            NoteSummary.plainLine(from: "See [crm/pantelis.md] and [deliveries-and-errands.md]"),
            "See Pantelis and Deliveries and errands"
        )
        XCTAssertEqual(
            NoteSummary.plainLine(from: "Compare [[Projects/Kitchen|Kitchen Remodel]] with [[crm/maria-garcia.md]]"),
            "Compare Kitchen Remodel with Maria garcia"
        )
        XCTAssertEqual(
            NoteSummary.plainLine(from: #"- [ ] \[\[2026-12-08/need-to-book-tickets-for-nosara|Need to book tickets for Nosara\]\]"#),
            "Need to book tickets for Nosara"
        )
        let parsedWiki = MarkdownBlocks.parseItemLink(#"\[\[2026-12-08/need-to-book-tickets-for-nosara|Need to book tickets for Nosara\]\]"#)
        XCTAssertEqual(parsedWiki.label, "Need to book tickets for Nosara")
        XCTAssertEqual(parsedWiki.target, "2026-12-08/need-to-book-tickets-for-nosara.md")
        XCTAssertFalse(parsedWiki.isExternal)
        XCTAssertEqual(
            NoteSummary.plainLine(from: "Reference [Ferry schedule][ferry] and <https://example.com> or <mailto:alex@example.com>"),
            "Reference Ferry schedule and https://example.com or alex@example.com"
        )
    }

    func testStripsImagesFencesRulesTablesNestedBlocksAndEmphasisVariants() {
        XCTAssertEqual(NoteSummary.plainLine(from: "![Kitchen](assets/kitchen.jpg)"), "")
        XCTAssertEqual(NoteSummary.plainLine(from: "- ![Kitchen](assets/kitchen.jpg)"), "")
        XCTAssertEqual(NoteSummary.plainLine(from: "[![Badge](assets/badge.png)](https://example.com)"), "")
        XCTAssertEqual(NoteSummary.plainLine(from: "Check ![Kitchen](assets/kitchen.jpg) tomorrow"), "Check tomorrow")

        XCTAssertEqual(NoteSummary.plainLine(from: "```swift"), "")
        XCTAssertEqual(NoteSummary.plainLine(from: "~~~"), "")
        XCTAssertEqual(NoteSummary.plainLine(from: "---"), "")
        XCTAssertEqual(NoteSummary.plainLine(from: "***"), "")
        XCTAssertEqual(NoteSummary.plainLine(from: "==="), "")
        XCTAssertEqual(NoteSummary.plainLine(from: "| --- | :---: |"), "")
        XCTAssertEqual(NoteSummary.plainLine(from: "[ferry]: https://example.com"), "")

        XCTAssertEqual(NoteSummary.plainLine(from: "> - [ ] ***Urgent*** __check__ _soon_ ~~later~~"), "Urgent check soon later")
        XCTAssertEqual(NoteSummary.plainLine(from: "## Heading ##"), "Heading")
        XCTAssertEqual(NoteSummary.plainLine(from: "| Paint | €40 |"), "Paint · €40")

        // Preserve identifiers with underscores, arithmetic, and literal markdown inside inline code
        XCTAssertEqual(NoteSummary.plainLine(from: "Keep snake_case_name and 2 * 3 * 4"), "Keep snake_case_name and 2 * 3 * 4")
        XCTAssertEqual(
            NoteSummary.plainLine(from: "Use `foo_bar` and ``[raw](link.md)`` with `a*b*c`"),
            "Use foo_bar and [raw](link.md) with a*b*c"
        )
    }

    func testTwoLinePreviewRendersCleanCardTextWithoutRawMarkdown() {
        let familyBody = """
        # Family
        #family
        Alana
        - [Buy a white dress for the play.](family/buy-a-white-dress.md)
        """
        XCTAssertEqual(
            WorkspaceIndex.twoLinePreview(from: familyBody, omittingTitle: "Family"),
            "Alana\nBuy a white dress for the play."
        )

        let moveBody = """
        # Move to Platy Gialos
        Move date: January 15, 2027. #move
        [Pantelis](crm/pantelis.md) mentioned he might be able to help with the van.
        """
        XCTAssertEqual(
            WorkspaceIndex.twoLinePreview(from: moveBody, omittingTitle: "Move to Platy Gialos"),
            "Move date: January 15, 2027. #move\nPantelis mentioned he might be able to help with the van."
        )

        let fencedBody = """
        # Wi-Fi
        ```yaml
        network: PlatyGialos
        pass: sunny-day
        ```
        """
        XCTAssertEqual(
            WorkspaceIndex.twoLinePreview(from: fencedBody, omittingTitle: "Wi-Fi"),
            "network: PlatyGialos\npass: sunny-day"
        )
    }

    func testPlainLinesLimitStopsEarlyAndMatchesPrefix() {
        let markdown = """
        ---
        # Heading
        ```swift
        let x = 1
        ```
        Second line
        Third line
        Fourth line
        """
        let full = NoteSummary.plainLines(from: markdown)
        XCTAssertEqual(full, ["Heading", "let x = 1", "Second line", "Third line", "Fourth line"])
        XCTAssertEqual(NoteSummary.plainLines(from: markdown, limit: 0), [])
        XCTAssertEqual(NoteSummary.plainLines(from: markdown, limit: 1), Array(full.prefix(1)))
        XCTAssertEqual(NoteSummary.plainLines(from: markdown, limit: 2), Array(full.prefix(2)))
        XCTAssertEqual(NoteSummary.plainLines(from: markdown, limit: 3), Array(full.prefix(3)))
    }

    func testTwoLinePreviewHandlesManyLeadingTagLines() {
        let manyTags = (1...10).map { "#tag\($0)" }.joined(separator: "\n")
        let body = "# Title\n\(manyTags)\nFirst real line\nSecond real line\nThird real line"
        XCTAssertEqual(
            WorkspaceIndex.twoLinePreview(from: body, omittingTitle: "Title"),
            "First real line\nSecond real line"
        )
    }

    func testSidebarSignatureCapturesTitleIconChecklistAndLinks() {
        let md = """
        ---
        icon: 🏠
        ---
        # Home Tasks
        - [ ] [Kitchen](home/kitchen.md)
        - [ ] [[plumber]]
        """
        let catalog = LogicalPathCatalog(storagePaths: ["home.md", "home/kitchen.md", "home/plumber.md"])
        let sig = WorkspaceSidebarTree.sidebarSignature(forPath: "home.md", markdown: md, pathCatalog: catalog)
        XCTAssertEqual(sig.title, "Home Tasks")
        XCTAssertEqual(sig.icon, "🏠")
        XCTAssertEqual(sig.documentKind, .note)
        XCTAssertTrue(sig.hasChecklistItems)
        XCTAssertEqual(sig.leafIconKind, .checklist)
        XCTAssertEqual(sig.containerIconKind, .checklist)
        XCTAssertTrue(sig.checklistLinkedTargets.contains("home/kitchen.md"))
        XCTAssertTrue(sig.checklistLinkedTargets.contains("home/plumber.md"))

        let untitled = WorkspaceSidebarTree.sidebarSignature(forPath: "notes/shopping-list.md", markdown: "Milk\nEggs\n")
        XCTAssertEqual(untitled.title, "Shopping list")
        XCTAssertFalse(untitled.hasChecklistItems)
        XCTAssertEqual(untitled.leafIconKind, .document)
        XCTAssertEqual(untitled.containerIconKind, .document)
    }
}
