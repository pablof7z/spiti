import XCTest
@testable import HouseholdNotes

final class MarkdownBlocksTests: XCTestCase {
    func testParsesMixedBlocksAndExtractsLinks() {
        let body = """
        Need to buy:
        - [ ] Shampoo
        - [x] [Flight ticket](flight-ticket.md)
        * [project1](project1.md)
        * project2
        """
        let blocks = MarkdownBlocks.parse(body)
        XCTAssertEqual(blocks.count, 5)
        XCTAssertEqual(blocks[0].displayText, "Need to buy:")
        XCTAssertTrue(blocks[1].isChecklist)
        XCTAssertFalse(blocks[1].isChecked)
        XCTAssertNil(blocks[1].linkTarget)

        XCTAssertTrue(blocks[2].isChecklist)
        XCTAssertTrue(blocks[2].isChecked)
        XCTAssertEqual(blocks[2].displayText, "Flight ticket")
        XCTAssertEqual(blocks[2].linkTarget, "flight-ticket.md")

        XCTAssertEqual(blocks[3].displayText, "project1")
        XCTAssertEqual(blocks[3].linkTarget, "project1.md")
        XCTAssertEqual(blocks[4].displayText, "project2")
        XCTAssertNil(blocks[4].linkTarget)

        let linked = MarkdownBlocks.extractLinkedWorkspacePaths(from: body, sourcePath: "README.md")
        XCTAssertEqual(linked, Set(["flight-ticket.md", "project1.md"]))
    }

    func testRecognizesBareMarkdownLinks() {
        let body = "Read this!\n* [item1.md]\n* [item2.md]\nThank you!"
        let linked = MarkdownBlocks.extractLinkedWorkspacePaths(from: body, sourcePath: "path1/README.md")
        XCTAssertEqual(linked, Set(["path1/item1.md", "path1/item2.md"]))
    }

    func testPromoteToggleReturnAndBackspaceEdits() {
        let body = "* project1\n- [ ] Shampoo"
        let blocks = MarkdownBlocks.parse(body)

        let promoted = MarkdownBlocks.promoteItemToLink(in: body, block: blocks[0], relativeLink: "project1.md")
        XCTAssertEqual(promoted, "* [project1](project1.md)\n- [ ] Shampoo")

        let toggled = MarkdownBlocks.toggleChecklist(in: body, block: blocks[1])
        XCTAssertEqual(toggled, "* project1\n- [x] Shampoo")

        let (afterReturn, nextIdx) = MarkdownBlocks.handleReturn(in: body, blockIndex: 1, splitOffsetInContent: 7)
        XCTAssertEqual(afterReturn, "* project1\n- [ ] Shampoo\n- [ ] ")
        XCTAssertEqual(nextIdx, 2)

        // Pressing Return on empty checklist item exits cleanly
        let (exited, exitIdx) = MarkdownBlocks.handleReturn(in: afterReturn, blockIndex: 2, splitOffsetInContent: 0)
        XCTAssertEqual(exited, "* project1\n- [ ] Shampoo\n")
        XCTAssertEqual(exitIdx, 2)
    }

    func testIndentOutdentAndSubtreeReordering() {
        let initial = """
        - alpha
          - alpha-1
          - alpha-2
        - beta
        - gamma
        """
        let blocks = MarkdownBlocks.parse(initial)
        XCTAssertEqual(MarkdownBlocks.subtreeRange(at: 0, in: blocks), 0..<3)

        // Dropping inside own subtree is rejected
        XCTAssertNil(MarkdownBlocks.moveSubtree(from: 0, to: 1, in: initial))

        // Dragging alpha (with its 2 nested children) down past beta moves entire subtree intact
        let movedDown = MarkdownBlocks.moveSubtree(from: 0, to: 3, in: initial)
        XCTAssertEqual(movedDown, """
        - beta
        - alpha
          - alpha-1
          - alpha-2
        - gamma
        """)

        // Moving gamma up via step jumps cleanly above alpha's subtree
        let steppedUp = MarkdownBlocks.moveSubtreeByStep(at: 4, delta: -1, in: movedDown!)
        XCTAssertEqual(steppedUp?.body, """
        - beta
        - gamma
        - alpha
          - alpha-1
          - alpha-2
        """)
        XCTAssertEqual(steppedUp?.newIndex, 1)

        // Indent and outdent plain list item
        let indented = MarkdownBlocks.indentBlock(outdent: false, in: "- one\n- two", blockIndex: 1)
        XCTAssertEqual(indented, "- one\n  - two")
        let outdented = MarkdownBlocks.indentBlock(outdent: true, in: indented, blockIndex: 1)
        XCTAssertEqual(outdented, "- one\n- two")
    }

    func testReconcileLinksAppendsToBulletListAndDeduplicates() {
        // Appends into existing bullet list
        let withBullets = "# Home\n- [First](first.md)\n\nFooter"
        let appended = MarkdownBlocks.reconcileLinks(
            in: withBullets,
            sourcePath: "README.md",
            missingTargets: [
                (title: "First", targetPath: "first.md"),
                (title: "Loose note", targetPath: "3.md"),
            ]
        )
        XCTAssertEqual(appended, "# Home\n- [First](first.md)\n- [Loose note](3.md)\n\nFooter")
        // Idempotent on second call
        XCTAssertEqual(
            MarkdownBlocks.reconcileLinks(in: appended, sourcePath: "README.md", missingTargets: [(title: "Loose note", targetPath: "3.md")]),
            appended
        )

        // Appends a new bullet list when none exists
        let proseOnly = "# Home\nJust text."
        let withNewList = MarkdownBlocks.reconcileLinks(
            in: proseOnly,
            sourcePath: "README.md",
            missingTargets: [(title: "Note", targetPath: "note.md")]
        )
        XCTAssertEqual(withNewList, "# Home\nJust text.\n\n- [Note](note.md)")

        // Creates bullet list when README is empty
        let fromEmpty = MarkdownBlocks.reconcileLinks(
            in: "",
            sourcePath: "README.md",
            missingTargets: [(title: "Note", targetPath: "note.md")]
        )
        XCTAssertEqual(fromEmpty, "- [Note](note.md)")

        // Deduplicates concurrent offline peer duplicate links
        let duplicated = "# Home\n- [Loose note](3.md)\n- [Loose note](3.md)\n- [Other](other.md)"
        let deduped = MarkdownBlocks.reconcileLinks(
            in: duplicated,
            sourcePath: "README.md",
            missingTargets: [(title: "Loose note", targetPath: "3.md"), (title: "Other", targetPath: "other.md")]
        )
        XCTAssertEqual(deduped, "# Home\n- [Loose note](3.md)\n- [Other](other.md)")
    }
}
