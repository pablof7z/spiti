import SwiftUI
import UIKit
import XCTest
@testable import Spiti

@MainActor
final class SegmentedEditorTests: XCTestCase {

    // MARK: - SegmentedDocumentCodec Round-Trip & ID Reconciliation

    func testFencedCodeBlockContainingChecklistAndImageStaysIntact() {
        let input = """
        # Docs

        ```markdown
        - [ ] example task
        ![diagram](diagram.png)
        ```

        """
        let parsed = SegmentedDocumentCodec.parse(input)
        XCTAssertEqual(parsed.blocks.count, 1)
        XCTAssertEqual(SegmentedDocumentCodec.serialize(parsed), input)
    }

    func testChecklistWikilinkAliasPreservedOnRoundTrip() {
        let input = "# Groceries\n\n- [ ] [[items/milk.md|Organic Whole Milk]]\n"
        let parsed = SegmentedDocumentCodec.parse(input)
        XCTAssertEqual(SegmentedDocumentCodec.serialize(parsed), input)
    }

    func testChecklistDeepIndentationPreservedOnRoundTrip() {
        let input = """
        # Plan

        - [ ] Level 0
          - [ ] Level 1
            - [ ] Level 2
              - [ ] Level 3
                - [ ] Level 4

        """
        let parsed = SegmentedDocumentCodec.parse(input)
        XCTAssertEqual(SegmentedDocumentCodec.serialize(parsed), input)
    }

    func testEmptyLeadingTitleRoundTripsAsLeadingTitle() {
        let input = "# \n\nBody paragraph\n"
        let parsed = SegmentedDocumentCodec.parse(input)
        XCTAssertTrue(parsed.hasLeadingTitle)
        XCTAssertEqual(parsed.title, "")
        XCTAssertEqual(parsed.blocks.count, 1)
        if case .prose(_, let text) = parsed.blocks[0] {
            XCTAssertEqual(text, "Body paragraph")
        } else {
            XCTFail("Expected prose block")
        }
        XCTAssertEqual(SegmentedDocumentCodec.serialize(parsed), input)
    }

    func testReconcileIDsPreservesBlockIdentityAcrossRemoteEdits() {
        let initial = SegmentedDocumentCodec.parse("# Doc\n\nHello world\n\n- [ ] Milk\n")
        let updated = SegmentedDocumentCodec.parse(
            "# Doc\n\nRemote intro\n\nHello world\n\n- [ ] Milk\n- [ ] Eggs\n",
            preservingIDsFrom: initial.blocks
        )
        XCTAssertEqual(updated.blocks.count, 2)
        XCTAssertEqual(updated.blocks[0].id, initial.blocks[0].id)
        XCTAssertEqual(updated.blocks[1].id, initial.blocks[1].id)
    }

    func testLeadNoteTextDoesNotReadOrOverwriteFooterProseBelowChecklist() {
        let source = "# Groceries\n\n- [ ] Milk\n- [ ] Eggs\n\nRemember to bring reusable bags.\n"
        XCTAssertEqual(SegmentedDocumentCodec.extractLeadNoteText(from: source), "")

        let updated = SegmentedDocumentCodec.updatingLeadNoteText(
            in: source,
            titleFallback: "Groceries",
            noteText: "Shop at Trader Joe's"
        )
        XCTAssertEqual(
            updated,
            "# Groceries\n\nShop at Trader Joe's\n\n- [ ] Milk\n- [ ] Eggs\n\nRemember to bring reusable bags.\n"
        )
        XCTAssertEqual(SegmentedDocumentCodec.extractLeadNoteText(from: updated), "Shop at Trader Joe's")
    }

    func testTitleAndChecklistEditsPreserveUntouchedMarkdown() throws {
        let body = "# Kitchen\n\n* [X] [[paint.md|Paint walls]]\n      - [ ] Child\n\n```markdown\n- [X] Example\n```"
        let original = SegmentedDocumentCodec.parse(body)
        var renamed = original
        renamed.title = "Dining room"
        XCTAssertEqual(
            SegmentedDocumentCodec.applyingChanges(from: original, to: renamed, in: body),
            body.replacingOccurrences(of: "# Kitchen", with: "# Dining room")
        )
        var toggled = original
        guard case .checklist(let id, var items) = original.blocks.first else { return XCTFail("Missing checklist") }
        items[0].isChecked = false
        toggled.blocks[0] = .checklist(id: id, items: items)
        XCTAssertEqual(
            SegmentedDocumentCodec.applyingChanges(from: original, to: toggled, in: body),
            body.replacingOccurrences(of: "* [X]", with: "* [ ]")
        )
    }

    func testWidgetEditPreservesTitleAndRebasesAcrossAnIndependentEdit() throws {
        let fence = "```recent\nlimit: 5\n```"
        let original = "# Kitchen 🫖\n\n" + fence + "\n\nKeep this.\n"
        guard case .widget(_, let block, _) = SegmentedDocumentCodec.parse(original).blocks.first else {
            return XCTFail("Missing widget")
        }
        let target = try XCTUnwrap(EmbeddedWidgetEditTarget(block: block, body: original))
        let replacement = fence.replacingOccurrences(of: "5", with: "10")
        let current = original.replacingOccurrences(of: "Kitchen", with: "The kitchen")
        XCTAssertEqual(target.updating(current, replacement: replacement), current.replacingOccurrences(of: fence, with: replacement))
        XCTAssertNil(target.updating(current.replacingOccurrences(of: "5", with: "8"), replacement: replacement))
        XCTAssertNil(target.updating(current + fence, replacement: replacement))
    }

    func testQuickNoteBlurPreservesPeerEditAndOnlyChangesLeadText() {
        let current = "# Paint\n\nBlue\n\n* [X] [[brush.md|Big brush]]\n\nKeep this."
        XCTAssertEqual(SegmentedDocumentCodec.leadNoteEdit(
            in: current, baseline: "White", draft: "White", titleFallback: "Paint"
        ), .unchanged)
        XCTAssertEqual(SegmentedDocumentCodec.leadNoteEdit(
            in: current, baseline: "White", draft: "Green", titleFallback: "Paint"
        ), .conflicting)
        XCTAssertEqual(SegmentedDocumentCodec.leadNoteEdit(
            in: current, baseline: "Blue", draft: "Green", titleFallback: "Paint"
        ), .replace(current.replacingOccurrences(of: "Blue", with: "Green")))
    }

    // MARK: - SegmentedProseTextView Editing & Serialization

    private func makeProseHarness(
        initialMarkdown: String,
        resolveLinkedEntry: @escaping (String) -> WorkspaceEntrySummary? = { _ in nil },
        onOpenTag: @escaping (String) -> Void = { _ in },
        onSpawnChecklist: @escaping (String, String, String) -> Void = { _, _, _ in }
    ) -> (UITextView, SegmentedProseTextView.Coordinator, () -> String) {
        var md = initialMarkdown
        var action: SegmentedProseAction = .none
        let view = SegmentedProseTextView(
            markdown: Binding(get: { md }, set: { md = $0 }),
            actionTrigger: Binding(get: { action }, set: { action = $0 }),
            isEditable: true,
            accentUIColor: .systemBlue,
            requestFocusToken: 0,
            workspaceRevisionTick: 0,
            resolveLinkedEntry: resolveLinkedEntry,
            onFocusChanged: { _ in },
            onActiveStateChanged: { _ in },
            onOpenLink: { _ in },
            onOpenTag: onOpenTag,
            onPromoteLine: { _ in nil },
            onSpawnChecklist: onSpawnChecklist,
            onInsertPhoto: {},
            onPasteImage: { _ in },
            onDismissKeyboard: {},
            onBackspaceAtStart: { false }
        )
        let coord = view.makeCoordinator()
        let tv = UITextView()
        tv.delegate = coord
        coord.textView = tv
        coord.loadMarkdown(initialMarkdown)
        return (tv, coord, { md })
    }

    func testDeletingNewlineBeforeHeadingAndBulletPreservesBulletAndAvoidsFakeBold() {
        let (tv, coord, getMD) = makeProseHarness(initialMarkdown: "Intro\n# Heading\n- Bullet item")
        let newlineLoc = (tv.attributedText.string as NSString).range(of: "\n").location
        XCTAssertNotEqual(newlineLoc, NSNotFound)

        let mutable = NSMutableAttributedString(attributedString: tv.attributedText)
        mutable.deleteCharacters(in: NSRange(location: newlineLoc, length: 1))
        tv.attributedText = mutable
        tv.selectedRange = NSRange(location: newlineLoc, length: 0)
        coord.textViewDidChange(tv)

        XCTAssertEqual(getMD(), "IntroHeading\n- Bullet item")
    }

    func testReturnBeforeBulletDoesNotCorruptBulletPrefix() {
        let (tv, coord, getMD) = makeProseHarness(initialMarkdown: "Alpha\n- Beta")
        let endOfAlpha = ("Alpha" as NSString).length
        let handled = coord.textView(tv, shouldChangeTextIn: NSRange(location: endOfAlpha, length: 0), replacementText: "\n")
        XCTAssertFalse(handled)
        XCTAssertEqual(getMD(), "Alpha\n\n- Beta")
        XCTAssertEqual(tv.attributedText.string, "Alpha\n\n•  Beta")
    }

    func testMultilinePasteBeforeBulletPreservesBullet() {
        let (tv, coord, getMD) = makeProseHarness(initialMarkdown: "Alpha\n- Beta")
        let endOfAlpha = ("Alpha" as NSString).length
        let mutable = NSMutableAttributedString(attributedString: tv.attributedText)
        mutable.insert(
            NSAttributedString(string: " one\nLine two", attributes: [.font: UIFont.preferredFont(forTextStyle: .body)]),
            at: endOfAlpha
        )
        tv.attributedText = mutable
        tv.selectedRange = NSRange(location: endOfAlpha + 13, length: 0)
        coord.textViewDidChange(tv)

        XCTAssertEqual(getMD(), "Alpha one\nLine two\n- Beta")
    }

    func testProseRoundTripPreservesWikilinkAliasCustomLabelHeadingBoldAndNestedBullets() {
        let original = "See [[sub/note.md|Custom Label]] and [My Link](other.md)\n## Heading with **bold**\n- Parent bullet\n  - Child bullet"
        let (tv, coord, getMD) = makeProseHarness(initialMarkdown: original)
        coord.textViewDidChange(tv)
        XCTAssertEqual(getMD(), original)
    }

    func testProseMarkdownLinkWithBalancedParenthesesPreservesFullURL() {
        let original = "Read [Swift](https://en.wikipedia.org/wiki/Swift_(programming_language)) docs"
        let (tv, coord, getMD) = makeProseHarness(initialMarkdown: original)
        coord.textViewDidChange(tv)
        XCTAssertEqual(getMD(), original)
    }

    func testTypingMarkdownChecklistCharByCharSpawnsChecklist() {
        var spawnedTitle: String?
        let (tv, coord, _) = makeProseHarness(initialMarkdown: "") { _, title, _ in
            spawnedTitle = title
        }
        for ch in "- [ ] Buy milk" {
            let mutable = NSMutableAttributedString(attributedString: tv.attributedText)
            let loc = tv.selectedRange.location
            mutable.insert(
                NSAttributedString(string: String(ch), attributes: [.font: UIFont.preferredFont(forTextStyle: .body)]),
                at: loc
            )
            tv.attributedText = mutable
            tv.selectedRange = NSRange(location: loc + 1, length: 0)
            coord.textViewDidChange(tv)
            if spawnedTitle != nil { break }
        }
        XCTAssertNotNil(spawnedTitle)
    }

    func testEmptyHeadingAndEmptyBulletReloadCleanly() {
        let (tv1, _, _) = makeProseHarness(initialMarkdown: "# ")
        XCTAssertEqual(tv1.attributedText.string, "")

        let (tv2, _, _) = makeProseHarness(initialMarkdown: "Some prose\n- ")
        XCTAssertEqual(tv2.attributedText.string, "Some prose\n•  ")
    }

    func testConvertProseLineToChecklistPreservesLinkAndBold() {
        var spawnedTitle: String?
        let (textView, coord, _) = makeProseHarness(initialMarkdown: "Review [[specs/plan.md]] with **team**") { _, title, _ in
            spawnedTitle = title
        }
        withExtendedLifetime(textView) {
            coord.perform(action: .convertLineToChecklist)
        }
        XCTAssertEqual(spawnedTitle, "Review [[specs/plan.md]] with **team**")
    }

    func testEditingProseKeepsBulletMarkerAndLiteralFence() {
        let original = "Intro\n* Bullet\n\n```markdown\n- [x] Literal\n```"
        let (textView, coordinator, getMarkdown) = makeProseHarness(initialMarkdown: original)
        let changed = NSMutableAttributedString(attributedString: textView.attributedText)
        changed.replaceCharacters(in: NSRange(location: 0, length: 5), with: "Edited")
        textView.attributedText = changed
        textView.selectedRange = NSRange(location: 6, length: 0)
        coordinator.textViewDidChange(textView)
        XCTAssertEqual(getMarkdown(), original.replacingOccurrences(of: "Intro", with: "Edited"))
    }

    func testHierarchicalUnicodeAndParenthesizedTagsAreStyled() {
        let (tv, _, _) = makeProseHarness(initialMarkdown: "Check #status/plan (#urgent) and #café today")
        let attr = tv.attributedText!
        let ns = attr.string as NSString
        var coloredTags: [(String, UIColor)] = []
        attr.enumerateAttribute(.foregroundColor, in: NSRange(location: 0, length: attr.length), options: []) { value, range, _ in
            if let color = value as? UIColor, color != .label {
                coloredTags.append((ns.substring(with: range), color))
            }
        }
        XCTAssertEqual(coloredTags.map(\.0), ["#status/plan", "#urgent", "#café"])
        for (rawTag, color) in coloredTags {
            XCTAssertEqual(color, HashtagColor.foreground(for: rawTag), "Expected deterministic HashtagColor for \(rawTag)")
        }
    }

    // MARK: - Sidebar Tree Hides Leaf Todo Item Files

    func testSidebarTreeHidesLeafTodoItemsButShowsItemsWithSubItems() {
        let fixtures: [String: String] = [
            "path1/list.md": """
            # list
            - [ ] [[list/item1.md]]
            - [ ] [[list/item2.md]]
            """,
            "path1/list/item1.md": """
            ---
            due: 2026-12-20
            ---
            # item1

            Just a leaf todo note.
            """,
            "path1/list/item2.md": """
            # item2
            - [ ] [[item2/item2-1.md]]
            """,
            "path1/list/item2/item2-1.md": """
            # item2.1
            """,
        ]

        let index = WorkspaceIndex.build(
            paths: Array(fixtures.keys),
            textForPath: { fixtures[$0] ?? "" },
            modifiedAtForPath: { _ in .distantPast }
        )
        let tree = WorkspaceSidebarTree.build(from: index.entries, textForPath: { fixtures[$0] ?? "" })

        XCTAssertNotNil(WorkspaceSidebarTree.node(forNotePath: "path1/list.md", in: tree))
        XCTAssertNil(WorkspaceSidebarTree.node(forNotePath: "path1/list/item1.md", in: tree))
        let item2 = WorkspaceSidebarTree.node(forNotePath: "path1/list/item2.md", in: tree)
        XCTAssertNotNil(item2)
        XCTAssertNil(item2?.children)
        XCTAssertNil(WorkspaceSidebarTree.node(forNotePath: "path1/list/item2/item2-1.md", in: tree))
    }

    // MARK: - Auto-Sort, Inline Styles, Bold Action, Mentions, and Bullet Previews

    func testChecklistAutoSortMovesCheckedItemWithChildrenToBottom() throws {
        let body = """
        # Errands

        - [ ] First task
          - [ ] Subtask A
        - [ ] Second task
        """
        let doc = SegmentedDocumentCodec.parse(body)
        guard case .checklist(_, let items) = doc.blocks.first, let firstID = items.first?.id else {
            return XCTFail("Expected checklist block")
        }
        let sorted = try XCTUnwrap(
            SegmentedDocumentCodec.togglingAndSortingChecklist(in: body, persistedDocument: doc, itemID: firstID)
        )
        XCTAssertEqual(
            sorted,
            """
            # Errands

            - [ ] Second task
            - [x] First task
              - [ ] Subtask A
            """
        )
    }

    func testInlineItalicCodeStrikethroughBlockquoteAndOrderedListRoundTrip() {
        let original = "Check *italic*, `code`, and ~~old~~\n> Quoted thought\n1. First step\n2. Second step"
        let (tv, coord, getMD) = makeProseHarness(initialMarkdown: original)
        XCTAssertFalse(tv.attributedText.string.contains("*italic*"))
        XCTAssertFalse(tv.attributedText.string.contains("`code`"))
        XCTAssertFalse(tv.attributedText.string.contains("~~old~~"))
        XCTAssertFalse(tv.attributedText.string.contains("> "))
        coord.textViewDidChange(tv)
        XCTAssertEqual(getMD(), original)
    }

    func testBoldToolbarActionTogglesBoldOnSelection() {
        let (tv, coord, getMD) = makeProseHarness(initialMarkdown: "Hello world")
        tv.selectedRange = NSRange(location: 6, length: 5)
        withExtendedLifetime(tv) {
            coord.perform(action: .toggleBold)
        }
        XCTAssertEqual(getMD(), "Hello **world**")
        tv.selectedRange = NSRange(location: 6, length: 5)
        withExtendedLifetime(tv) {
            coord.perform(action: .toggleBold)
        }
        XCTAssertEqual(getMD(), "Hello world")
    }

    func testExtractingMemberMentionStripsMentionAndMatchesMember() throws {
        let member = HouseholdMember(id: UUID(), name: "user1", detail: nil, active: true)
        let roster = HouseholdRoster(currentMemberID: member.id, members: [member])
        let extracted = try XCTUnwrap(
            SegmentedDocumentCodec.extractingMemberMention(from: "Pick up #clothes @user1", roster: roster)
        )
        XCTAssertEqual(extracted.cleanedText, "Pick up #clothes")
        XCTAssertEqual(extracted.member.id, member.id)
    }

    func testBulletLinkRendersPreviewWithoutLeakingIntoSavedMarkdown() throws {
        let index = WorkspaceIndex.build(
            paths: ["projects/spiti.md"],
            textForPath: { _ in "# Spiti\n\nCollaborative household notes app\n" },
            modifiedAtForPath: { _ in .distantPast }
        )
        let linked = try XCTUnwrap(index.entries.first)
        let original = "- [[projects/spiti.md]]"
        let (tv, coord, getMD) = makeProseHarness(
            initialMarkdown: original,
            resolveLinkedEntry: { $0 == "projects/spiti.md" ? linked : nil }
        )
        XCTAssertTrue(tv.attributedText.string.contains("Collaborative household notes app"))
        coord.textViewDidChange(tv)
        XCTAssertEqual(getMD(), original)
    }

    func testNewlineSeparatorPreservesDynamicLabelColorForDarkMode() {
        let (tv, _, _) = makeProseHarness(initialMarkdown: "Line one\nLine two")
        let attr = tv.attributedText!
        let nlRange = (attr.string as NSString).range(of: "\n")
        XCTAssertNotEqual(nlRange.location, NSNotFound)
        let color = attr.attribute(.foregroundColor, at: nlRange.location, effectiveRange: nil) as? UIColor
        XCTAssertEqual(color, UIColor.label)
    }

    func testPruneEmptyChecklistItemsRemovesStackedBlankRows() {
        let session = SegmentedEditorSession()
        var saved = ""
        session.onEdit = { _, updated in
            saved = updated
            return true
        }
        session.loadFromBody("# List\n\n- [ ] Real task\n- [ ] \n- [ ] \n- [ ] \n")
        session.pruneEmptyChecklistItems(keeping: nil)
        XCTAssertEqual(saved, "# List\n\n- [ ] Real task\n")
    }

    func testAutocompleteTriggerDetectsMentionsAndHashtagsAndIgnoresHeadingsAndEmails() {
        XCTAssertEqual(
            SegmentedAutocompleteTrigger.detect(in: "Ask @pa", caretLocation: 7),
            .mention(query: "pa", range: NSRange(location: 4, length: 3))
        )
        XCTAssertEqual(
            SegmentedAutocompleteTrigger.detect(in: "@", caretLocation: 1),
            .mention(query: "", range: NSRange(location: 0, length: 1))
        )
        XCTAssertEqual(
            SegmentedAutocompleteTrigger.detect(in: "Check #res", caretLocation: 10),
            .hashtag(query: "res", range: NSRange(location: 6, length: 4))
        )
        XCTAssertEqual(
            SegmentedAutocompleteTrigger.detect(in: "#", caretLocation: 1),
            .hashtag(query: "", range: NSRange(location: 0, length: 1))
        )
        XCTAssertNil(SegmentedAutocompleteTrigger.detect(in: "##", caretLocation: 2))
        XCTAssertNil(SegmentedAutocompleteTrigger.detect(in: "test@example.com", caretLocation: 16))
    }
}
