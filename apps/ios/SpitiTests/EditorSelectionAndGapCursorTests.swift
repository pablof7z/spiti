import XCTest
@testable import Spiti

@MainActor
final class EditorSelectionAndGapCursorTests: XCTestCase {
    private let projectsSpitiLikeBody = """
    # Spiti+

    ## Active
    - [Plugins](work/plugins.md)
    - [Templates](work/editor/templates.md)
    - [CLI Reference](product/docs/cli.md)

    ```spiti-view
    {"title":"Recent items","viewAs":"notes","notesLayout":"list"}
    ```

    ```spiti-view
    {"title":"Categories","viewAs":"notes","notesLayout":"list"}
    ```
    """

    func testArrowNavigationStepsIntoGapCursorBetweenAdjacentInlineViewsWithoutDirtyingMarkdown() {
        let session = SegmentedEditorSession()
        session.allowsEditing = true
        session.persistDebounceNanoseconds = 0
        var editCount = 0
        session.onEdit = { _, _ in
            editCount += 1
            return true
        }
        session.loadFromBody(projectsSpitiLikeBody, preserveBlockIDs: false)
        XCTAssertEqual(session.parsed.blocks.count, 4)

        let linkListID = session.parsed.blocks[1].id
        let topViewID = session.parsed.blocks[2].id
        let bottomViewID = session.parsed.blocks[3].id

        // Start selected on bottom view.
        session.selectAtomicBlock(bottomViewID)
        XCTAssertEqual(session.selection, .atomicBlock(blockID: bottomViewID))

        // Up lands on GapCursor between topView and bottomView.
        XCTAssertTrue(session.handleResponderMove(direction: .up, extendingSelection: false))
        XCTAssertEqual(session.selection, .gapCursor(.before(blockID: bottomViewID)))

        // Up again selects topView.
        XCTAssertTrue(session.handleResponderMove(direction: .up, extendingSelection: false))
        XCTAssertEqual(session.selection, .atomicBlock(blockID: topViewID))

        // Up again lands on GapCursor between linkList and topView.
        XCTAssertTrue(session.handleResponderMove(direction: .up, extendingSelection: false))
        XCTAssertEqual(session.selection, .gapCursor(.before(blockID: topViewID)))

        // Up again enters linkList.
        XCTAssertTrue(session.handleResponderMove(direction: .up, extendingSelection: false))
        XCTAssertEqual(session.selection, .linkListEdit(blockID: linkListID))

        // Down from bottomView lands on trailing GapCursor without mutating blocks or Markdown.
        session.selectAtomicBlock(bottomViewID)
        XCTAssertTrue(session.handleResponderMove(direction: .down, extendingSelection: false))
        XCTAssertEqual(session.selection, .gapCursor(.trailing))
        XCTAssertEqual(session.parsed.blocks.count, 4)
        XCTAssertEqual(editCount, 0, "Pure GapCursor navigation must never dirty Markdown")
    }

    func testTypingAtGapCursorMaterializesProseForwardsRapidKeystrokesAndUndoesInOneStep() {
        let session = SegmentedEditorSession()
        session.allowsEditing = true
        session.persistDebounceNanoseconds = 0
        var saved = projectsSpitiLikeBody
        session.onEdit = { _, updated in
            saved = updated
            return true
        }
        session.loadFromBody(projectsSpitiLikeBody, preserveBlockIDs: false)
        let bottomViewID = session.parsed.blocks[3].id

        session.selectGapCursor(.before(blockID: bottomViewID))
        XCTAssertTrue(session.handleResponderInsertText("#"))
        // Rapid subsequent keystrokes before UITextView takes first responder are forwarded cleanly.
        XCTAssertTrue(session.handleResponderInsertText("#"))
        XCTAssertTrue(session.handleResponderInsertText(" "))
        XCTAssertTrue(session.handleResponderInsertText("Categories"))

        XCTAssertEqual(session.parsed.blocks.count, 5)
        if case .prose(_, let inserted) = session.parsed.blocks[3] {
            XCTAssertEqual(inserted, "## Categories")
        } else {
            XCTFail("Expected materialized prose at index 3, got \(session.parsed.blocks)")
        }

        let headingPos = saved.range(of: "## Categories")?.lowerBound
        let secondViewPos = saved.range(of: "\"Categories\"")?.lowerBound
        XCTAssertNotNil(headingPos)
        XCTAssertNotNil(secondViewPos)
        if let headingPos, let secondViewPos {
            XCTAssertLessThan(headingPos, secondViewPos)
        }

        // Single Undo reverts the entire typed heading back to the original Markdown.
        XCTAssertTrue(session.undoManager.canUndo)
        session.undo()
        XCTAssertEqual(saved, projectsSpitiLikeBody)
    }

    func testWhitespaceAndEmptyMaterializationAtGapCursorStayUnpersistedAndUuidAnchorDoesNotDriftOnPrune() {
        let body = """
        # Spiti+

        ```spiti-view
        {"title":"Top","viewAs":"notes"}
        ```

        ```spiti-view
        {"title":"Bottom","viewAs":"todos"}
        ```
        """
        let session = SegmentedEditorSession()
        session.allowsEditing = true
        session.persistDebounceNanoseconds = 0
        var editCount = 0
        var saved = body
        session.onEdit = { _, updated in
            editCount += 1
            saved = updated
            return true
        }
        session.loadFromBody(body, preserveBlockIDs: false)
        let topID = session.parsed.blocks[0].id
        let bottomID = session.parsed.blocks[1].id

        // Materialize unpersisted whitespace at leading gap (before topID).
        session.selectGapCursor(.before(blockID: topID))
        XCTAssertTrue(session.handleResponderInsertText(" "))
        XCTAssertEqual(editCount, 0, "Whitespace-only materialization must not persist or desync persistedDocument")
        XCTAssertEqual(session.parsed.blocks.count, 3)

        // Now tap the gap between topID and bottomID: synchronous prune removes the empty leading prose,
        // and UUID-anchored GapAnchor(.before(blockID: bottomID)) still lands cleanly between Top and Bottom.
        session.selectGapCursor(.before(blockID: bottomID))
        XCTAssertEqual(session.parsed.blocks.count, 2)
        XCTAssertEqual(session.selection, .gapCursor(.before(blockID: bottomID)))

        XCTAssertTrue(session.handleResponderInsertText("Between"))
        let betweenOffset = saved.range(of: "Between")?.lowerBound
        let bottomOffset = saved.range(of: "\"Bottom\"")?.lowerBound
        XCTAssertNotNil(betweenOffset)
        XCTAssertNotNil(bottomOffset)
        if let betweenOffset, let bottomOffset {
            XCTAssertLessThan(betweenOffset, bottomOffset)
        }
    }

    func testFormattingCommandsHonorGapCursorAndCommandPaletteBlur() {
        let body = """
        # Spiti+

        ```spiti-view
        {"title":"Top","viewAs":"notes"}
        ```

        ```spiti-view
        {"title":"Bottom","viewAs":"todos"}
        ```
        """
        let session = SegmentedEditorSession()
        session.allowsEditing = true
        session.persistDebounceNanoseconds = 0
        session.onEdit = { _, _ in true }
        session.loadFromBody(body, preserveBlockIDs: false)
        let bottomID = session.parsed.blocks[1].id

        // Direct Heading 2 at GapCursor inserts at index 1 between the two views.
        session.selectGapCursor(.before(blockID: bottomID))
        XCTAssertTrue(session.performEditorCommand(.heading(.h2)))
        XCTAssertEqual(session.parsed.blocks.count, 3)
        if case .prose(_, let text) = session.parsed.blocks[1] {
            XCTAssertEqual(text, "## ")
        } else {
            XCTFail("Expected Heading 2 prose at index 1, got \(session.parsed.blocks)")
        }

        // Materialize empty prose via Return, then blur (Command Palette), then run Heading 3: still inserts at index 1.
        session.loadFromBody(body, preserveBlockIDs: false)
        let bottomID2 = session.parsed.blocks[1].id
        session.selectGapCursor(.before(blockID: bottomID2))
        XCTAssertTrue(session.handleResponderReturn())
        session.setSelection(nil) // simulates Command Palette stealing focus (prunes empty prose & preserves GapAnchor)
        XCTAssertEqual(session.parsed.blocks.count, 2)
        XCTAssertTrue(session.performEditorCommand(.heading(.h3)))
        XCTAssertEqual(session.parsed.blocks.count, 3)
        if case .prose(_, let text) = session.parsed.blocks[1] {
            XCTAssertEqual(text, "### ")
        } else {
            XCTFail("Expected Heading 3 prose at index 1 after blur, got \(session.parsed.blocks)")
        }
    }

    func testLinkListMultiRowSelectionBatchDeleteAndUndoRestoration() {
        let session = SegmentedEditorSession()
        session.allowsEditing = true
        session.persistDebounceNanoseconds = 0
        var saved = projectsSpitiLikeBody
        session.onEdit = { _, updated in
            saved = updated
            return true
        }
        session.loadFromBody(projectsSpitiLikeBody, preserveBlockIDs: false)
        guard case .linkList(let listID, let items) = session.parsed.blocks[1] else {
            return XCTFail("Expected linkList at index 1")
        }
        XCTAssertEqual(items.count, 3)

        // Select row 0, Shift+Down extends to row 1, Cmd+A selects all 3 rows.
        session.selectLinkRow(blockID: listID, itemID: items[0].id)
        XCTAssertEqual(session.selectedLinkListRowIDs(for: listID), [items[0].id])

        XCTAssertTrue(session.handleResponderMove(direction: .down, extendingSelection: true))
        XCTAssertEqual(session.selectedLinkListRowIDs(for: listID), [items[0].id, items[1].id])

        XCTAssertTrue(session.handleResponderSelectAll())
        XCTAssertEqual(session.selectedLinkListRowIDs(for: listID), Set(items.map(\.id)))

        // Single Backspace deletes all 3 rows and removes the empty linkList block in one undoable step.
        XCTAssertTrue(session.handleResponderDeleteBackward())
        XCTAssertFalse(saved.contains("work/plugins.md"))
        XCTAssertFalse(saved.contains("work/editor/templates.md"))
        XCTAssertFalse(saved.contains("product/docs/cli.md"))
        XCTAssertEqual(session.parsed.blocks.count, 3)

        // Single Undo restores all 3 rows AND restores multi-row selection on them.
        XCTAssertTrue(session.undoManager.canUndo)
        session.undo()
        XCTAssertTrue(saved.contains("work/plugins.md"))
        XCTAssertTrue(saved.contains("work/editor/templates.md"))
        XCTAssertTrue(saved.contains("product/docs/cli.md"))
        guard case .linkList(let restoredListID, let restoredItems) = session.parsed.blocks[1] else {
            return XCTFail("Expected restored linkList at index 1")
        }
        XCTAssertEqual(session.selectedLinkListRowIDs(for: restoredListID), Set(restoredItems.map(\.id)))
    }

    func testRemoteDeleteDoesNotStealLinkUUIDAndArchivingPrunesSelectedHiddenRows() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("spiti-gap-archive-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let store = try WorkspaceStore(rootDirectory: tmp)
        store.edit("work/a.md", text: "# A\n")
        store.edit("work/b.md", text: "# B\n")
        store.edit("work/c.md", text: "# C\n")

        let session = SegmentedEditorSession()
        session.store = store
        session.path = "README.md"
        session.allowsEditing = true
        session.persistDebounceNanoseconds = 0
        var saved = "# Hub\n\n- [[work/a|A]]\n- [[work/b|B]]\n"
        session.onEdit = { _, updated in
            saved = updated
            return true
        }
        session.loadFromBody(saved, preserveBlockIDs: false)
        guard case .linkList(let listID, let items) = session.parsed.blocks.first else {
            return XCTFail("Expected linkList")
        }
        let oldAID = items[0].id
        session.selectLinkRow(blockID: listID, itemID: oldAID)

        // 1. Remote sync removes work/a and adds unrelated work/c: work/c must NOT inherit oldAID.
        let remoteReplaced = "# Hub\n\n- [[work/b|B]]\n- [[work/c|C]]\n"
        saved = remoteReplaced
        session.loadFromBody(remoteReplaced, preserveBlockIDs: true)
        guard case .linkList(_, let afterRemoteItems) = session.parsed.blocks.first else {
            return XCTFail("Expected linkList after remote sync")
        }
        XCTAssertFalse(afterRemoteItems.contains(where: { $0.id == oldAID }))
        XCTAssertTrue(session.selectedLinkListRowIDs(for: listID).isEmpty)

        // 2. Archiving a selected row + reconcileSelection drops it so batch delete cannot remove the hidden link.
        let selectedBID = afterRemoteItems[0].id
        session.selectLinkRow(blockID: listID, itemID: selectedBID)
        store.edit("work/b.md", text: "---\narchived: true\n---\n\n# B\n")
        session.reconcileSelection()
        XCTAssertTrue(session.selectedLinkListRowIDs(for: listID).isEmpty)
        session.removeLinkListItems(blockID: listID, itemIDs: [selectedBID])
        XCTAssertTrue(saved.contains("work/b"), "Hidden archived link must never be deleted by batch remove")
    }

    func testAllArchivedLinkListDoesNotEmitPhantomDoubleGapAndTitleDownEntersLeadingGap() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("spiti-gap-invisible-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let store = try WorkspaceStore(rootDirectory: tmp)
        store.edit("work/archived.md", text: "---\narchived: true\n---\n\n# Archived\n")

        let body = """
        # Spiti+

        ```spiti-view
        {"title":"Top","viewAs":"notes"}
        ```

        - [[work/archived|Archived]]

        ```spiti-view
        {"title":"Bottom","viewAs":"todos"}
        ```
        """
        let session = SegmentedEditorSession()
        session.store = store
        session.path = "README.md"
        session.allowsEditing = true
        session.loadFromBody(body, preserveBlockIDs: false)
        XCTAssertEqual(session.parsed.blocks.count, 3)

        // Invisible 0-displayed-row linkList at index 2 (after `# Title` prose block at 0 and table at 1)
        // must NOT emit a gap around the invisible linkList.
        let nonTitleCount = session.parsed.blocks.count
        XCTAssertGreaterThanOrEqual(nonTitleCount, 3)
        if case .prose(let firstID, _) = session.parsed.blocks[0] {
            session.setSelection(.prose(blockID: firstID))
            XCTAssertTrue(session.moveFocusAcrossBlocks(fromProseID: firstID, delta: 1))
            XCTAssertEqual(session.selection, .gapCursor(.before(blockID: session.parsed.blocks[1].id)))
        } else {
            XCTFail("Expected leading prose block containing title")
        }
    }
}
