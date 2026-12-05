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
}
