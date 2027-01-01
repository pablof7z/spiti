import SpitiExtensionPoints
@testable import SpitiPlatform
@testable import SpitiMarkdown
@testable import SpitiDesignSystem
import SwiftUI
import UIKit
import XCTest
@testable import Spiti
@testable import SpitiCore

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
            XCTAssertEqual(text, "# \n\nBody paragraph")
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
        guard case .prose(let titleID, let titleText) = original.blocks.first else { return XCTFail("Missing leading title prose") }
        renamed.blocks[0] = .prose(id: titleID, text: titleText.replacingOccurrences(of: "# Kitchen", with: "# Dining room"))
        XCTAssertEqual(
            SegmentedDocumentCodec.applyingChanges(from: original, to: renamed, in: body),
            body.replacingOccurrences(of: "# Kitchen", with: "# Dining room")
        )
        var toggled = original
        guard case .checklist(let id, var items) = original.blocks[1] else { return XCTFail("Missing checklist") }
        items[0].isChecked = false
        toggled.blocks[1] = .checklist(id: id, items: items)
        XCTAssertEqual(
            SegmentedDocumentCodec.applyingChanges(from: original, to: toggled, in: body),
            body.replacingOccurrences(of: "* [X]", with: "* [ ]")
        )
    }

    func testRemovingRenderedBulletPreservesSurroundingMarkdown() throws {
        let body = "# Plan\n\n- [[🧰 kit.md|Tool kit]]\n  - Extra parts\n- Keep this\n\n* [X] Done"
        let document = SegmentedDocumentCodec.parse(body)
        guard case .prose(_, let text) = document.blocks.first else {
            return XCTFail("Missing rendered bullets")
        }
        let lines = 2..<4
        let range = try XCTUnwrap(document.blockRanges.first)
        XCTAssertEqual(
            SegmentedDocumentCodec.removingProseLines(from: body, blockRange: range, expectedSource: text, lines: lines),
            "# Plan\n\n- Keep this\n\n* [X] Done"
        )
        XCTAssertNil(SegmentedDocumentCodec.removingProseLines(
            from: body, blockRange: range, expectedSource: text + " changed", lines: lines
        ))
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
        isEditable: Bool = true,
        resolveLinkPresentation: @escaping (String) -> LinkPresentation? = { _ in nil },
        onOpenLink: @escaping (String) -> Void = { _ in },
        onOpenTag: @escaping (String) -> Void = { _ in },
        onSpawnChecklist: @escaping (String, String, String) -> Void = { _, _, _ in }
    ) -> (UITextView, SegmentedProseTextView.Coordinator, () -> String) {
        var md = initialMarkdown
        var action: SegmentedProseAction = .none
        let view = SegmentedProseTextView(
            markdown: Binding(get: { md }, set: { md = $0 }),
            actionTrigger: Binding(get: { action }, set: { action = $0 }),
            isEditable: isEditable,
            accentUIColor: .systemBlue,
            requestFocusToken: 0,
            workspaceRevisionTick: 0,
            resolveLinkPresentation: resolveLinkPresentation,
            onFocusChanged: { _ in },
            onActiveStateChanged: { _ in },
            onOpenLink: onOpenLink,
            onOpenTag: onOpenTag,
            onPromoteLine: { _ in nil },
            onSpawnChecklist: onSpawnChecklist,
            onAttach: { _ in },
            onInsertAttachments: { _, _, _ in },
            onBackspaceAtStart: { false }
        )
        let coord = view.makeCoordinator()
        let tv = MarkdownInputTextView()
        tv.isEditable = isEditable
        tv.linkTextAttributes = [:]
        tv.delegate = coord
        coord.textView = tv
        coord.lastIsEditable = isEditable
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

        XCTAssertEqual(tv.text, "IntroHeading\n• Bullet item")
        XCTAssertEqual(getMD(), "IntroHeading\n- Bullet item")
    }

    private func applyProseEdit(
        _ text: String,
        in range: NSRange,
        textView: UITextView,
        coordinator: SegmentedProseTextView.Coordinator
    ) {
        if coordinator.textView(textView, shouldChangeTextIn: range, replacementText: text) {
            textView.textStorage.replaceCharacters(in: range, with: text)
            textView.selectedRange = NSRange(location: range.location + text.utf16.count, length: 0)
            coordinator.textViewDidChange(textView)
        }
    }

    func testReturnBeforeBulletDoesNotCorruptBulletPrefix() {
        let (tv, coord, getMD) = makeProseHarness(initialMarkdown: "Alpha\n- Beta")
        let endOfAlpha = ("Alpha" as NSString).length
        applyProseEdit("\n", in: NSRange(location: endOfAlpha, length: 0), textView: tv, coordinator: coord)
        XCTAssertEqual(getMD(), "Alpha\n\n- Beta")
        XCTAssertEqual(tv.attributedText.string, "Alpha\n\n• Beta")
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
        let (tv1, _, heading) = makeProseHarness(initialMarkdown: "# ")
        XCTAssertEqual(tv1.attributedText.string, "")
        XCTAssertEqual(heading(), "# ")

        let (tv2, _, bullet) = makeProseHarness(initialMarkdown: "Some prose\n\n- ")
        XCTAssertEqual(tv2.attributedText.string, "Some prose\n\n• ")
        XCTAssertEqual(bullet(), "Some prose\n\n- ")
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

    func testReadOnlyLinksAndHashtagsRenderAsPillsAndRoundTrip() {
        var openedTags: [String] = []
        var openedLinks: [String] = []
        let original = "- [[plans/spec.md|Spec 019]] #status/plan #status/needs-decision"
        let (tv, coord, getMD) = makeProseHarness(
            initialMarkdown: original,
            isEditable: false,
            onOpenLink: { openedLinks.append($0) },
            onOpenTag: { openedTags.append($0) }
        )
        let attr = tv.attributedText!
        var pillTexts: [String] = []
        attr.enumerateAttribute(.segmentedPillColor, in: NSRange(location: 0, length: attr.length), options: []) { value, range, _ in
            if value is UIColor {
                pillTexts.append((attr.string as NSString).substring(with: range))
            }
        }
        XCTAssertEqual(pillTexts, ["Spec 019", "#status/plan", "#status/needs-decision"])

        // Round-trip serialization preserves both link and hashtags verbatim
        coord.textViewDidChange(tv)
        XCTAssertEqual(getMD(), original)
        XCTAssertTrue(openedLinks.isEmpty)
        XCTAssertTrue(openedTags.isEmpty)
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
        guard case .checklist(_, let items) = doc.blocks.first(where: { if case .checklist = $0 { return true }; return false }), let firstID = items.first?.id else {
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
        let attr = tv.attributedText!
        let ns = attr.string as NSString
        XCTAssertEqual(attr.string, "Check italic, code, and old\n> Quoted thought\n1. First step\n2. Second step")
        let italicFont = attr.attribute(.font, at: ns.range(of: "italic").location, effectiveRange: nil) as? UIFont
        XCTAssertTrue(italicFont?.fontDescriptor.symbolicTraits.contains(.traitItalic) == true)
        let codeBg = attr.attribute(.backgroundColor, at: ns.range(of: "code").location, effectiveRange: nil) as? UIColor
        XCTAssertNotNil(codeBg)
        let strike = attr.attribute(.strikethroughStyle, at: ns.range(of: "old").location, effectiveRange: nil) as? Int
        XCTAssertEqual(strike, NSUnderlineStyle.single.rawValue)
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
        withExtendedLifetime(tv) {
            coord.perform(action: .toggleBold)
        }
        XCTAssertEqual(getMD(), "Hello world")
    }

    func testReturnWithBoldTextSelectedDoesNotLeaveEmptyMarkdownMarkers() {
        let (tv, coordinator, getMarkdown) = makeProseHarness(initialMarkdown: "**word**")
        let selection = NSRange(location: 0, length: 4)
        applyProseEdit("\n", in: selection, textView: tv, coordinator: coordinator)
        XCTAssertEqual(tv.text, "\n")
        XCTAssertEqual(getMarkdown(), "\n")
    }

    func testReturnFromInsideBoldHeadingRetainsFormattingOnBothLines() {
        let (tv, coordinator, getMarkdown) = makeProseHarness(initialMarkdown: "## **word**")
        let caret = NSRange(location: 2, length: 0)
        applyProseEdit("\n", in: caret, textView: tv, coordinator: coordinator)
        XCTAssertEqual(tv.text, "wo\nrd")
        XCTAssertEqual(getMarkdown(), "## **wo**\n**rd**")
    }

    func testDeletingSpaceBetweenLiteralBracketsAndParenthesesKeepsThemVisible() {
        let (tv, coordinator, getMarkdown) = makeProseHarness(initialMarkdown: "Send [draft] (private.md) on Friday.")
        let space = (tv.text as NSString).range(of: " (").location
        applyProseEdit("", in: NSRange(location: space, length: 1), textView: tv, coordinator: coordinator)
        XCTAssertEqual(tv.text, "Send [draft](private.md) on Friday.")
        XCTAssertEqual(getMarkdown(), #"Send \[draft](private.md) on Friday."#)
    }

    func testDeletingAcrossUnderscoreBoldKeepsTheSurvivingBoldText() {
        let (tv, coordinator, getMarkdown) = makeProseHarness(initialMarkdown: "before __bold__ after")
        let crossing = (tv.text as NSString).range(of: "ld af")
        applyProseEdit("", in: crossing, textView: tv, coordinator: coordinator)
        XCTAssertEqual(tv.text, "before boter")
        XCTAssertEqual(getMarkdown(), "before **bo**ter")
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

    func testBulletLinkRendersFrontmatterDescriptionsOnlyWithoutLeakingIntoSavedMarkdown() throws {
        let files: [String: String] = [
            "projects/spiti.md": """
            ---
            short-description: Household notes
            description: |
              Local-first workspace
              with Nostr sync
            ---
            # Spiti

            Body line should not appear under a bullet link
            """,
            "journal/2026-10.md": "# 2026-10\n\n- [[2026-10-29]]\n- [[2026-10-28]]\n"
        ]
        let index = WorkspaceIndex.build(
            paths: Array(files.keys),
            textForPath: { files[$0] ?? "" },
            modifiedAtForPath: { _ in .distantPast }
        )
        let linked = try XCTUnwrap(index.entry(forPath: "projects/spiti.md"))
        let original = "- [[projects/spiti.md]]"
        let descriptions = WorkspaceEntrySummary.bulletLinkDescriptions(for: linked)
        XCTAssertEqual(descriptions.short, "Household notes")
        XCTAssertEqual(
            descriptions.long,
            "Local-first workspace\u{2028}with Nostr sync"
        )
        XCTAssertEqual(
            WorkspaceEntrySummary.bulletLinkDescriptions(for: index.entry(forPath: "journal/2026-10.md")).long,
            nil
        )
        let (tv, coord, getMD) = makeProseHarness(
            initialMarkdown: original,
            resolveLinkPresentation: { target in
                index.entry(forPath: target).map { LinkPresentation(title: $0.title) }
            }
        )
        XCTAssertEqual(tv.attributedText.string, "• " + WorkspacePath.displayName(for: "projects/spiti.md"))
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

    func testAutocompleteDismissalInvalidatesRowsAndToleratesLateCellRequests() throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let textView = UITextView(frame: window.bounds)
        window.addSubview(textView)
        let popover = SegmentedAutocompletePopover()
        let table = try XCTUnwrap(popover.subviews.compactMap { $0 as? UITableView }.first)
        let item = SegmentedAutocompleteItem(
            id: "tag:planning", displayText: "#planning", subtitle: nil, emoji: nil,
            systemImage: nil, textColor: nil, kind: .tag("planning")
        )
        let row = IndexPath(row: 0, section: 0)
        let caret = CGRect(x: 20, y: 20, width: 1, height: 20)
        popover.update(items: [item], anchoredTo: caret, in: textView)
        XCTAssertEqual(table.numberOfRows(inSection: 0), 1)

        popover.dismiss()
        XCTAssertFalse(popover.isVisible)
        XCTAssertEqual(table.numberOfRows(inSection: 0), 0)
        let staleCell = popover.tableView(table, cellForRowAt: row)
        XCTAssertNil(staleCell.contentConfiguration)

        popover.update(items: [item], anchoredTo: caret, in: textView)
        var accepted: SegmentedAutocompleteItem?
        popover.onSelect = { accepted = $0 }
        XCTAssertTrue(popover.acceptCurrentSelection())
        XCTAssertEqual(accepted, item)
    }

    // MARK: - Read-Only Mode

    func testReadOnlyModeBlocksAllChecklistAndDocumentMutations() throws {
        let initialBody = "# Read-Only List\n\n- [ ] Task A\n- [ ] Task B\n"
        let session = SegmentedEditorSession()
        var currentBody = initialBody
        var editCount = 0

        session.allowsEditing = false
        session.onEdit = { _, updated in
            currentBody = updated
            editCount += 1
            return true
        }
        session.loadFromBody(initialBody)

        let checklistIdx = 1
        guard case .checklist(_, let items) = session.parsed.blocks[checklistIdx] else { return XCTFail("Missing checklist") }
        let firstID = items[0].id
        let secondID = items[1].id

        if case .prose(let titleID, _) = session.parsed.blocks.first {
            session.updateProse(blockID: titleID, text: "# New")
        }
        session.toggleItem(blockIndex: checklistIdx, itemID: firstID)
        session.updateItemTitle(blockIndex: checklistIdx, itemID: firstID, newTitle: "Changed")
        session.handleChecklistReturn(blockIndex: checklistIdx, itemID: firstID)
        session.appendNewItem(blockIndex: checklistIdx)
        session.indentItem(blockIndex: checklistIdx, itemID: firstID, delta: 1)
        session.reorderItem(blockIndex: checklistIdx, draggedID: firstID, targetID: secondID)
        session.deleteItem(blockIndex: checklistIdx, itemID: firstID)
        session.handleChecklistBackspaceWhenEmpty(blockIndex: checklistIdx, itemID: firstID)
        session.handleBottomCanvasTap()

        XCTAssertEqual(editCount, 0)
        XCTAssertEqual(currentBody, initialBody)
    }

    func testChecklistSelectionDetectionDistinguishesChecklistAndBulletLists() {
        let checklistAppend = NoteMarkdown.appendItems([""], toLastListIn: "# List\n\n- [ ] One", defaultKind: .bullet)
        XCTAssertTrue(SegmentedDocumentCodec.isChecklistSelection(checklistAppend.selection, in: checklistAppend.markdown))

        let bulletAppend = NoteMarkdown.appendItems([""], toLastListIn: "# Notes\n\n- Bullet", defaultKind: .bullet)
        XCTAssertFalse(SegmentedDocumentCodec.isChecklistSelection(bulletAppend.selection, in: bulletAppend.markdown))

        let plainAppend = NoteMarkdown.appendItems([""], toLastListIn: "# Notes\n\nPlain text", defaultKind: .bullet)
        XCTAssertFalse(SegmentedDocumentCodec.isChecklistSelection(plainAppend.selection, in: plainAppend.markdown))
    }

    func testBulletLinkDescriptionsUseFrontmatterOnlyWhileChecklistKeepsBodyPreview() {
        let files: [String: String] = [
            "journal/2026-10.md": "# 2026-10\n\n- [[2026-10-29]]\n- [[2026-10-28]]\n",
            "projects/kitchen.md": """
            ---
            short-description: Tile options
            description: |
              Compare porcelain samples
              and confirm grout color.
            ---
            # Kitchen

            Body line that should not replace description.
            """
        ]
        let index = WorkspaceIndex.build(
            paths: Array(files.keys),
            textForPath: { files[$0] ?? "" },
            modifiedAtForPath: { _ in Date(timeIntervalSince1970: 0) }
        )

        let monthEntry = index.entry(forPath: "journal/2026-10.md")
        let monthBulletDescriptions = WorkspaceEntrySummary.bulletLinkDescriptions(for: monthEntry)
        XCTAssertNil(monthBulletDescriptions.short)
        XCTAssertNil(monthBulletDescriptions.long)
        // Checklist items keep their body preview fallback unchanged.
        XCTAssertNotNil(WorkspaceIndex.checklistPreview(for: monthEntry, itemTitle: "2026-10"))

        let kitchenEntry = index.entry(forPath: "projects/kitchen.md")
        let kitchenBulletDescriptions = WorkspaceEntrySummary.bulletLinkDescriptions(for: kitchenEntry)
        XCTAssertEqual(kitchenBulletDescriptions.short, "Tile options")
        XCTAssertEqual(
            kitchenBulletDescriptions.long,
            "Compare porcelain samples\u{2028}and confirm grout color."
        )
    }

    @MainActor
    func testSessionCoalescesRapidProseEditsAndFlushesDeterministically() async throws {
        let session = SegmentedEditorSession()
        session.persistDebounceNanoseconds = 60_000_000
        var savedEdits: [(String, String)] = []
        session.onEdit = { original, updated in
            savedEdits.append((original, updated))
            return true
        }
        session.loadFromBody("# Notes\n\nHello")
        guard case .prose(let proseID, _) = session.parsed.blocks.first else {
            return XCTFail("Expected leading prose block")
        }

        // Rapid keystrokes coalesce without invoking onEdit synchronously.
        session.updateProse(blockID: proseID, text: "# Notes\n\nHello w")
        session.updateProse(blockID: proseID, text: "# Notes\n\nHello wo")
        session.updateProse(blockID: proseID, text: "# Notes\n\nHello world")
        XCTAssertTrue(session.hasPendingPersist)
        XCTAssertEqual(savedEdits.count, 0)

        // Explicit flush persists immediately as a single edit.
        session.flushPendingPersist()
        XCTAssertFalse(session.hasPendingPersist)
        XCTAssertEqual(savedEdits.count, 1)
        XCTAssertEqual(savedEdits.first?.1, "# Notes\n\nHello world")

        // A second burst flushes automatically after the debounce interval.
        session.updateProse(blockID: proseID, text: "# Notes\n\nHello world!")
        XCTAssertEqual(savedEdits.count, 1)
        try await Task.sleep(nanoseconds: 120_000_000)
        XCTAssertEqual(savedEdits.count, 2)
        XCTAssertEqual(savedEdits.last?.1, "# Notes\n\nHello world!")
        XCTAssertFalse(session.hasPendingPersist)
    }

    @MainActor
    func testToolbarStateTracksOnlyMeaningfulChanges() {
        let session = SegmentedEditorSession()
        let proseID = UUID()
        let itemID = UUID()
        XCTAssertEqual(session.toolbarState.heading, .body)
        XCTAssertFalse(session.toolbarState.canFormatProse)

        session.setSelection(.prose(ProseSliceID(blockID: proseID)))
        XCTAssertTrue(session.toolbarState.canFormatProse)
        XCTAssertFalse(session.toolbarState.isInChecklist)

        session.updateProseActiveState(SegmentedProseActiveState(heading: .h2, isBullet: true, hasSelection: false))
        XCTAssertEqual(session.toolbarState.heading, .h2)
        XCTAssertTrue(session.toolbarState.isBullet)

        session.setSelection(.checklistItem(blockID: UUID(), itemID: itemID))
        XCTAssertTrue(session.toolbarState.isInChecklist)
        XCTAssertFalse(session.toolbarState.isBullet)
        XCTAssertFalse(session.toolbarState.canFormatProse)
    }

    #if !targetEnvironment(macCatalyst)
    @MainActor
    func testSharedKeyboardToolbarReflectsStateAndConsistentLabels() {
        let noop = SegmentedEditorToolbarActions(
            onHeading: { _ in },
            onToggleBold: {},
            onToggleChecklist: {},
            onToggleBullet: {},
            onCreatePage: {},
            onAttach: { _ in },
            canTakePhoto: false
        )
        let proseState = SegmentedToolbarState(
            allowsDocumentEditing: true,
            heading: .h2,
            isInChecklist: false,
            isBullet: true,
            canFormatProse: true
        )
        let bar = ScrollingKeyboardToolbar.makeEditorToolbar(state: proseState, actions: noop)
        let buttons = bar.toolbarItems.prefix(6)
        XCTAssertEqual(buttons.count, 6)
        XCTAssertEqual(buttons[0].accessibilityLabel, SegmentedEditorToolbarSpec.textStyleAccessibilityLabel)
        XCTAssertTrue(buttons[0].isSelected)
        XCTAssertEqual(buttons[1].accessibilityLabel, SegmentedEditorToolbarSpec.boldAccessibilityLabel)
        XCTAssertTrue(buttons[1].isEnabled)
        XCTAssertEqual(buttons[2].accessibilityLabel, "Turn on checklist")
        XCTAssertFalse(buttons[2].isSelected)
        XCTAssertEqual(buttons[3].accessibilityLabel, SegmentedEditorToolbarSpec.bulletAccessibilityLabel)
        XCTAssertTrue(buttons[3].isSelected)
        XCTAssertEqual(buttons[4].accessibilityLabel, SegmentedEditorToolbarSpec.createPageAccessibilityLabel)
        XCTAssertEqual(buttons[5].accessibilityLabel, SegmentedEditorToolbarSpec.attachAccessibilityLabel)

        let checklistState = SegmentedToolbarState(
            allowsDocumentEditing: true,
            heading: .body,
            isInChecklist: true,
            isBullet: false,
            canFormatProse: false
        )
        bar.update(state: checklistState)
        XCTAssertFalse(buttons[0].isSelected)
        XCTAssertFalse(buttons[1].isEnabled)
        XCTAssertEqual(buttons[2].accessibilityLabel, "Turn off checklist")
        XCTAssertTrue(buttons[2].isSelected)
        XCTAssertFalse(buttons[3].isSelected)
    }
    #endif

    @MainActor
    func testSidebarRevisionTickSkipsPlainBodyEditsAndBumpsOnStructuralChanges() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = try WorkspaceStore(rootDirectory: tempDir)
        store.edit("projects/kitchen.md", text: "# Kitchen\n\nInitial note.")
        let initialSidebarTick = store.sidebarRevisionTick
        let initialTree = store.sidebarTree

        // Plain body prose edit should NOT bump sidebarRevisionTick.
        store.edit("projects/kitchen.md", text: "# Kitchen\n\nInitial note with more prose typed.")
        XCTAssertEqual(store.sidebarRevisionTick, initialSidebarTick)
        XCTAssertEqual(store.sidebarTree, initialTree)

        // Changing the title MUST bump sidebarRevisionTick and update the sidebar tree.
        store.edit("projects/kitchen.md", text: "# Kitchen Remodel\n\nInitial note with more prose typed.")
        XCTAssertGreaterThan(store.sidebarRevisionTick, initialSidebarTick)
        XCTAssertEqual(WorkspaceSidebarTree.node(forNotePath: "projects/kitchen.md", in: store.sidebarTree)?.title, "Kitchen Remodel")

        // Changing the frontmatter icon MUST bump sidebarRevisionTick.
        let afterTitleTick = store.sidebarRevisionTick
        store.edit("projects/kitchen.md", text: "---\nicon: 🍳\n---\n# Kitchen Remodel\n\nInitial note with more prose typed.")
        XCTAssertGreaterThan(store.sidebarRevisionTick, afterTitleTick)
        XCTAssertEqual(WorkspaceSidebarTree.node(forNotePath: "projects/kitchen.md", in: store.sidebarTree)?.icon, "🍳")
    }

    @MainActor
    func testRemoteReloadCommitsPendingProseAgainstDisplayedVersion() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try WorkspaceStore(rootDirectory: directory)
        let path = "concurrent.md"
        let initial = "# Test\n\nAlpha old-span Omega\n\nSecond paragraph."
        let remote = "# Test\n\nAlpha old-span Omega [burst]\n\nSecond paragraph."
        let edited = "# Test\n\nAlpha Omega\n\nSecond paragraph."
        let expected = "# Test\n\nAlpha Omega [burst]\n\nSecond paragraph."
        store.edit(path, text: initial)

        let session = SegmentedEditorSession()
        session.store = store
        session.path = path
        session.onEdit = { [weak session] _, updated in
            guard let base = session?.snapshotForEdit() else { return false }
            store.applyEditorEdit(path, from: base, markdown: updated)
            return true
        }
        session.loadFromBody(initial)
        let block = try XCTUnwrap(session.parsed.blocks.first)
        session.updateProse(blockID: block.id, text: edited)
        XCTAssertTrue(session.hasPendingPersist)

        try store.notes.saveNote(path: path, markdown: remote)
        try store.reload()
        session.receiveExternalBody(remote)

        XCTAssertFalse(session.hasPendingPersist)
        XCTAssertEqual(store.text(for: path), expected)
        XCTAssertEqual(session.persistedBody, expected)
        XCTAssertEqual(session.parsed.blocks.first?.id, block.id)
    }

    func testRebindsDisplayedSourceAfterDraftPromotionAndRetry() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        var failsSave = false
        let store = try WorkspaceStore(rootDirectory: directory, beforeSave: { _ in
            if failsSave { throw CocoaError(.fileWriteUnknown) }
        })
        let initial = "# Test\n\nFirst paragraph."
        let draft = initial + " Unsaved text."
        let path = "promoted.md"

        let session = SegmentedEditorSession()
        session.store = store
        session.path = ""
        session.loadFromBody(initial)
        XCTAssertNil(session.snapshotForEdit())

        store.edit(path, text: initial)
        session.path = path
        let original = try XCTUnwrap(session.snapshotForEdit())
        XCTAssertEqual(original.markdown, initial)

        failsSave = true
        store.applyEditorEdit(path, from: original, markdown: draft)
        session.loadFromBody(draft)
        XCTAssertTrue(session.snapshotForEdit()?.base === original.base)
        XCTAssertTrue(store.didFailSave(path))
        let reopened = SegmentedEditorSession()
        reopened.store = store
        reopened.path = path
        reopened.loadFromBody(store.text(for: path))
        XCTAssertTrue(reopened.snapshotForEdit()?.base === original.base)

        failsSave = false
        store.retrySave(path)
        let saved = try XCTUnwrap(session.snapshotForEdit())
        XCTAssertEqual(saved.markdown, draft)
        XCTAssertFalse(saved.base === original.base)
    }

    func testReentrantFlushDuringDraftAutoCommitDoesNotTriggerConflictAndCapturesSnapshot() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try WorkspaceStore(rootDirectory: directory)
        let draft = NewNoteDraft(directory: "", explicitPath: nil, fallbackSlug: "note", initialMarkdown: "", displayTitle: "New Note")

        let session = SegmentedEditorSession()
        session.store = store
        session.path = ""
        session.persistDebounceNanoseconds = 350_000_000
        session.loadFromBody("")

        var activePath: String? = nil
        var conflictCount = 0
        var onEditCallCount = 0

        session.onEdit = { [weak session] original, body in
            onEditCallCount += 1
            let snapshot = session?.snapshotForEdit()
            if let path = activePath, store.exists(path) {
                guard let snapshot,
                      let source = store.editorSource(for: path, snapshot: snapshot, displaying: original) else {
                    conflictCount += 1
                    return false
                }
                let updated = NoteDocument(source).replacingBody(with: body)
                store.applyEditorEdit(path, from: snapshot, markdown: updated)
                if store.isDraft(path: path),
                   NewNoteDraft.shouldAutoCommitWhileEditing(initialMarkdown: draft.initialMarkdown, currentMarkdown: updated) {
                    let published = try! store.publishDraft(at: path, preferredSlug: "my-ai-psychosis")
                    activePath = published
                    session?.promoteDraftPath(published)
                    // Mirror WorkspaceLayoutController.navigatePane -> flushPane re-entering flushPendingPersist.
                    _ = session?.flushPendingPersist()
                }
                return true
            }
            let updatedSource = NoteDocument(draft.initialMarkdown).replacingBody(with: body)
            guard let created = try? store.createDraft(draft, initialMarkdown: updatedSource) else {
                XCTFail("Expected Loro draft creation to succeed")
                return false
            }
            activePath = created
            session?.promoteDraftPath(created)
            // Mirror WorkspaceLayoutController.navigatePane -> flushPane re-entering flushPendingPersist.
            _ = session?.flushPendingPersist()
            return true
        }

        // First edit creates a real Loro draft (hidden from discovery, real PeerNoteEditSnapshot).
        guard case .prose(let proseID, _) = session.parsed.blocks.first else {
            return XCTFail("Expected opening prose block")
        }
        session.updateProse(blockID: proseID, text: "# My AI psychosis")
        XCTAssertTrue(session.flushPendingPersist())
        let draftPath = try XCTUnwrap(activePath)
        XCTAssertTrue(store.isDraft(path: draftPath))
        XCTAssertFalse(store.index.activeEntries.contains(where: { $0.path == draftPath }))
        XCTAssertEqual(session.snapshotForEdit()?.markdown, "# My AI psychosis\n")

        // Writing into the body auto-publishes with the title slug and preserves snapshot continuity.
        session.updateProse(blockID: proseID, text: "# My AI psychosis\n\nWe all take")
        XCTAssertTrue(session.flushPendingPersist())

        let publishedPath = try XCTUnwrap(activePath)
        XCTAssertEqual(conflictCount, 0, "Re-entrant flush during draft publish must not raise a conflict")
        XCTAssertEqual(onEditCallCount, 2, "Re-entrant flush must be a no-op while the outer commit is in flight")
        XCTAssertFalse(store.isDraft(path: publishedPath))
        XCTAssertTrue(store.index.activeEntries.contains(where: { $0.path == publishedPath }))
        XCTAssertEqual(session.path, publishedPath)
        XCTAssertEqual(session.snapshotForEdit()?.markdown, "# My AI psychosis\n\nWe all take\n")

        // Immediately type another character before SwiftUI re-renders SegmentedNoteEditor.
        session.updateProse(blockID: proseID, text: "# My AI psychosis\n\nWe all take t")
        XCTAssertTrue(session.flushPendingPersist())
        XCTAssertEqual(conflictCount, 0)
        XCTAssertEqual(store.text(for: publishedPath), "# My AI psychosis\n\nWe all take t\n")
    }

    func testFlushPendingPersistPreservesFastDebouncedEditsBeforeLeavingEditMode() {
        let session = SegmentedEditorSession()
        var saved = "# Title\n\nInitial prose\n"
        session.allowsEditing = true
        session.onEdit = { _, updated in
            saved = updated
            return true
        }
        session.loadFromBody(saved)

        guard case .prose(let proseID, _) = session.parsed.blocks.first else {
            return XCTFail("Expected initial prose block")
        }
        session.updateProse(blockID: proseID, text: "Initial prose updated quickly")
        // Flush before locking (simulating Lock within debounce window)
        session.flushPendingPersist()
        session.allowsEditing = false

        XCTAssertTrue(saved.contains("Initial prose updated quickly"), "Expected fast prose edit to persist, got: \(saved)")
    }

    func testAutocompleteTriggerHandlesEmojiOnEarlierLineUTF16() {
        let text = "🏡 House note\nCheck with @al"
        let ns = text as NSString
        let trigger = SegmentedAutocompleteTrigger.detect(in: text, caretLocation: ns.length)
        guard case .mention(let query, let range) = trigger else {
            return XCTFail("Expected @mention trigger, got \(String(describing: trigger))")
        }
        XCTAssertEqual(query, "al")
        XCTAssertEqual(ns.substring(with: range), "@al")
    }

    func testStyledLinkRangeDistinguishesWikilinksFromMarkdownLinks() {
        let styled = MarkdownProseStyler.style(
            markdown: "See [[groceries|Groceries]] and [Example](https://example.com).",
            accentColor: .systemBlue
        )
        XCTAssertEqual(styled.links.count, 2)
        let wiki = styled.links.first { $0.target == "groceries" }
        let md = styled.links.first { $0.target == "https://example.com" }
        XCTAssertEqual(wiki?.usesWikilink, true)
        XCTAssertEqual(md?.usesWikilink, false)
    }

    func testBareFileLinkRoundTripsWithoutDuplicatingTitle() {
        let original = "# Groceries\n\n- [ ] Buy milk\n- [x] [groceries/buy-olive-oil.md]\n"
        let doc = SegmentedDocumentCodec.parse(original)
        guard case .checklist(_, let items) = doc.blocks.first(where: { if case .checklist = $0 { return true }; return false }) else {
            return XCTFail("Expected checklist block")
        }
        XCTAssertEqual(items.count, 2)
        XCTAssertEqual(items[1].isChecked, true)
        XCTAssertEqual(items[1].linkTarget, "groceries/buy-olive-oil.md")
        XCTAssertEqual(items[1].usesBareFileLink, true)
        XCTAssertEqual(SegmentedDocumentCodec.serialize(doc), original)
    }

    // MARK: - Code Block Surface, Fence Collapse, Prose Isolation & Runtime Hierarchy Tests

    func testCollapsedCodeBlockEndCaretMapsInsideBodyAndCrossBoundaryEditsStayClean() {
        let source = "Intro\n```json\n{\"a\": 1}\n```\nOutro"
        // Unfocused / cursor outside -> fences collapse
        let collapsed = MarkdownProseStyler.style(
            markdown: source,
            accentColor: .systemBlue,
            activeSourceSelection: NSRange(location: 0, length: 0)
        )
        XCTAssertEqual(collapsed.projection.displayText, "Intro\n{\"a\": 1}\nOutro")
        let surface = collapsed.attributedText.attribute(.codeBlockSurface, at: 6, effectiveRange: nil) as? CodeBlockSurfaceInfo
        XCTAssertEqual(surface?.language, "json")
        XCTAssertEqual(surface?.showsBadge, true)
        XCTAssertNil(collapsed.attributedText.attribute(.backgroundColor, at: 6, effectiveRange: nil))

        // End of last visible code line maps inside bodyRange (offset 22), NOT past closing ``` (offset 26)
        let endOfCode = (collapsed.projection.displayText as NSString).range(of: "{\"a\": 1}")
        let endCaretDisplay = NSRange(location: NSMaxRange(endOfCode), length: 0)
        let mapped = collapsed.projection.sourceRange(forDisplayRange: endCaretDisplay)
        XCTAssertEqual(mapped.location, 22)

        // Cross-opening selection does not strand ```json mid-line
        let crossOpen = (collapsed.projection.displayText as NSString).range(of: "ro\n{\"a\"")
        let openEdit = collapsed.projection.edit(in: crossOpen, replacement: "X")
        let afterOpen = (source as NSString).replacingCharacters(in: openEdit.range, with: openEdit.replacement)
        XCTAssertFalse(afterOpen.contains("IntX```json"))

        // Cross-closing selection does not strand ``` onto Outro
        let crossClose = (collapsed.projection.displayText as NSString).range(of: "1}\nOu")
        let closeEdit = collapsed.projection.edit(in: crossClose, replacement: "X")
        let afterClose = (source as NSString).replacingCharacters(in: closeEdit.range, with: closeEdit.replacement)
        XCTAssertFalse(afterClose.contains("```tro"))

        // Cursor inside block reveals fences in tertiaryLabel and hides badge
        let revealed = MarkdownProseStyler.style(
            markdown: source,
            accentColor: .systemBlue,
            activeSourceSelection: NSRange(location: 16, length: 0)
        )
        XCTAssertEqual(revealed.projection.displayText, source)
        let revealedSurface = revealed.attributedText.attribute(.codeBlockSurface, at: 16, effectiveRange: nil) as? CodeBlockSurfaceInfo
        XCTAssertEqual(revealedSurface?.showsBadge, false)
    }

    func testShebangIncludeAndBoldDoNotCorruptInsideFencedCode() {
        let (tv1, coord1, getMD1) = makeProseHarness(initialMarkdown: "```bash\n#\n```")
        let hashEnd = (tv1.text as NSString).range(of: "#").location + 1
        tv1.selectedRange = NSRange(location: hashEnd, length: 0)
        applyProseEdit("!", in: NSRange(location: hashEnd, length: 0), textView: tv1, coordinator: coord1)
        XCTAssertEqual(getMD1(), "```bash\n#!\n```")

        let (tv2, coord2, getMD2) = makeProseHarness(initialMarkdown: "```c\n#\n```")
        let hashEnd2 = (tv2.text as NSString).range(of: "#").location + 1
        tv2.selectedRange = NSRange(location: hashEnd2, length: 0)
        applyProseEdit("i", in: NSRange(location: hashEnd2, length: 0), textView: tv2, coordinator: coord2)
        XCTAssertEqual(getMD2(), "```c\n#i\n```")
    }

    func testFencedCodeDescriptorDisjointRangesAndFourSpaceIndentedNotFenced() {
        let emptyBlock = "```json\n```"
        let blocks = MarkdownBlocks.fencedCodeBlocks(in: emptyBlock)
        XCTAssertEqual(blocks.count, 1)
        XCTAssertEqual(NSIntersectionRange(blocks[0].openingFenceRange, blocks[0].closingFenceRange!).length, 0)
        XCTAssertFalse(blocks[0].canCollapseFences)

        let indented = "    ```json\n    {\"a\": 1}\n    ```"
        XCTAssertTrue(MarkdownBlocks.fencedCodeBlocks(in: indented).isEmpty)
    }

    @MainActor
    func testNativeUIKitHierarchyForCodeBlockEditorAndReadCard() {
        // 1. Edit-mode SegmentedProseTextView mounted in UIHostingController
        var markdown = "```json\n{\"a\": 1}\n```"
        var action: SegmentedProseAction = .none
        let editorView = SegmentedProseTextView(
            markdown: Binding(get: { markdown }, set: { markdown = $0 }),
            actionTrigger: Binding(get: { action }, set: { action = $0 }),
            isEditable: true,
            accentUIColor: .systemBlue,
            requestFocusToken: 0,
            workspaceRevisionTick: 0,
            resolveLinkPresentation: { _ in nil },
            onFocusChanged: { _ in },
            onActiveStateChanged: { _ in },
            onOpenLink: { _ in },
            onOpenTag: { _ in },
            onPromoteLine: { _ in nil },
            onSpawnChecklist: { _, _, _ in },
            onAttach: { _ in },
            onInsertAttachments: { _, _, _ in },
            onBackspaceAtStart: { false }
        )
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 600))
        let host = UIHostingController(rootView: editorView)
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.setNeedsLayout()
        host.view.layoutIfNeeded()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))

        func findSubview<T: UIView>(of type: T.Type, in root: UIView) -> T? {
            if let match = root as? T { return match }
            for child in root.subviews {
                if let match = findSubview(of: type, in: child) { return match }
            }
            return nil
        }

        let textView = findSubview(of: MarkdownInputTextView.self, in: host.view)
        XCTAssertNotNil(textView, "Expected real native UITextView (MarkdownInputTextView) in live view tree")
        if let tv = textView {
            tv.becomeFirstResponder()
            tv.selectedRange = NSRange(location: 1, length: 0)
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02))
            let cmds = tv.keyCommands ?? []
            XCTAssertTrue(cmds.contains { $0.input == "\t" && $0.modifierFlags.isEmpty }, "Expected Tab UIKeyCommand inside code block")
            XCTAssertTrue(cmds.contains { $0.input == "\t" && $0.modifierFlags == .shift }, "Expected Shift-Tab UIKeyCommand inside code block")
            XCTAssertEqual(tv.smartQuotesType, .no)
            XCTAssertEqual(tv.autocorrectionType, .no)
            XCTAssertEqual(tv.autocapitalizationType, .none)
        }

        // 2. Read-only SegmentedProseTextView with fenced JSON code block mounted in UIHostingController
        let readView = SegmentedProseTextView(
            readOnlyMarkdown: "```json\n{\"hello\": \"world\"}\n```",
            accentUIColor: .systemBlue
        )
        let readHost = UIHostingController(rootView: readView)
        window.rootViewController = readHost
        readHost.view.setNeedsLayout()
        readHost.view.layoutIfNeeded()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        let readTextView = findSubview(of: UITextView.self, in: readHost.view)
        XCTAssertNotNil(readTextView, "Expected real UITextView for read-only prose code block")
        XCTAssertEqual(readTextView?.isEditable, false)
        window.isHidden = true
    }

    func testAdversarialRegressionsProjectionHTMLCommentsAndCRLF() {
        // 1. Multi-char deletion adjacent to collapsed opening/closing fence never fuses prose onto fence
        let src = "Hello\n```swift\nlet x = 1\n```\nOutro"
        let styled = MarkdownProseStyler.style(markdown: src, accentColor: .systemBlue, activeSourceSelection: NSRange(location: 0, length: 0))
        let delBefore = styled.projection.edit(in: NSRange(location: 4, length: 2), replacement: "") // "o\n"
        let afterBefore = (src as NSString).replacingCharacters(in: delBefore.range, with: delBefore.replacement)
        XCTAssertFalse(afterBefore.contains("Hell```swift"))

        let delAfter = styled.projection.edit(in: NSRange(location: 15, length: 2), replacement: "") // "\nO"
        let afterAfter = (src as NSString).replacingCharacters(in: delAfter.range, with: delAfter.replacement)
        XCTAssertFalse(afterAfter.contains("```utro"))

        // 2. Cross-boundary selection removes BOTH fences so no orphan fence remains
        let crossClose = (styled.projection.displayText as NSString).range(of: "1\nOu")
        let closeEdit = styled.projection.edit(in: crossClose, replacement: "X")
        let afterCross = (src as NSString).replacingCharacters(in: closeEdit.range, with: closeEdit.replacement)
        XCTAssertFalse(afterCross.contains("```"))

        // 3. HTML comment containing fences is NOT collapsed or styled as code block
        let html = "<!--\n```swift\nlet x = 1\n```\n-->"
        let htmlStyled = MarkdownProseStyler.style(markdown: html, accentColor: .systemBlue)
        XCTAssertEqual(htmlStyled.projection.displayText, html)

        // 4. CRLF fenced code block has no stray \r in collapsed display text
        let crlf = "```swift\r\nlet x = 1\r\n```"
        let crlfStyled = MarkdownProseStyler.style(markdown: crlf, accentColor: .systemBlue)
        XCTAssertEqual(crlfStyled.projection.displayText, "let x = 1")
    }

    func testMemberMentionsStyledAndNonTappableInEditAndReadModes() {
        let pabloID = UUID(uuidString: "11111111-1111-1111-1111-111111111111")!
        let roster = HouseholdRoster(
            currentMemberID: pabloID,
            members: [HouseholdMember(id: pabloID, name: "Pablo", detail: nil, active: true)]
        )
        let md = "hello, @Pablo and [@Pablo](household-member:\(pabloID.uuidString.lowercased())) see [Questions Import](questions.md)"

        // 1. Edit mode: both plain and structured @Pablo have pill color and zero entries in `links`; page link remains tappable.
        let styled = MarkdownProseStyler.style(markdown: md, accentColor: .systemBlue, roster: roster)
        XCTAssertEqual(styled.links.count, 1)
        XCTAssertEqual(styled.links.first?.target, "questions.md")

        let displayNS = styled.attributedText.string as NSString
        let firstRange = displayNS.range(of: "@Pablo")
        XCTAssertNotEqual(firstRange.location, NSNotFound)
        XCTAssertNotNil(styled.attributedText.attribute(.segmentedPillColor, at: firstRange.location, effectiveRange: nil))

        let secondSearch = NSRange(location: NSMaxRange(firstRange), length: displayNS.length - NSMaxRange(firstRange))
        let secondRange = displayNS.range(of: "@Pablo", options: [], range: secondSearch)
        XCTAssertNotEqual(secondRange.location, NSNotFound)
        XCTAssertNotNil(styled.attributedText.attribute(.segmentedPillColor, at: secondRange.location, effectiveRange: nil))

        // 2. Inline-node parser: both @Pablo mentions parse as `.mention`.
        let inlines = MarkdownProseParser.parseInlineNodes(md, roster: roster)
        let mentionInlines = inlines.filter {
            if case .mention = $0 { return true }
            return false
        }
        XCTAssertEqual(mentionInlines.count, 2)
    }

    func testInlineNodesBackslashEscapePreservesPlainMentionSlicing() {
        let pabloID = UUID(uuidString: "11111111-1111-1111-1111-111111111111")!
        let roster = HouseholdRoster(
            currentMemberID: pabloID,
            members: [HouseholdMember(id: pabloID, name: "Pablo", detail: nil, active: true)]
        )

        for md in [#"hello \*world\* @Pablo and friends"#, #"hello \*world\* @Pablo"#] {
            let inlines = MarkdownProseParser.parseInlineNodes(md, roster: roster)
            let mentions = inlines.compactMap { inline -> String? in
                if case .mention(let display, _) = inline { return display }
                return nil
            }
            XCTAssertEqual(mentions, ["@Pablo"], "Failed for: \(md)")
        }
    }

    @MainActor
    func testTrailingEmptyProseBackspaceFocusesPreviousChecklistItem() throws {
        let session = SegmentedEditorSession()
        session.allowsEditing = true
        session.persistDebounceNanoseconds = 0
        var requestedFields: [SegmentedNoteEditor.ActiveField?] = []
        session.onEdit = { _, _ in true }
        session.onRequestActiveField = { requestedFields.append($0) }

        let body = """
        # Kitchen

        - [ ] Food tongs (pinzas comida)
        """
        session.loadFromBody(body)
        session.handleBottomCanvasTap()

        XCTAssertEqual(session.parsed.blocks.count, 3)
        guard case .checklist(_, let items) = session.parsed.blocks[1],
              let lastItem = items.last,
              case .prose(_, let trailingText) = session.parsed.blocks[2] else {
            return XCTFail("Expected checklist followed by trailing prose block")
        }
        XCTAssertEqual(trailingText, "")

        XCTAssertTrue(session.handleProseBackspaceAtStart(blockIndex: 2))
        XCTAssertEqual(session.parsed.blocks.count, 2)
        XCTAssertEqual(session.focusedItemID, lastItem.id)
        XCTAssertNil(session.focusedProseID)
        XCTAssertEqual(session.itemFocusTokens[lastItem.id], 1)
        XCTAssertEqual(requestedFields.last, .checklistItem(lastItem.id))
    }

    @MainActor
    func testLinkListWidgetParsesMutatesAndRoundTripsLosslessly() throws {
        let session = SegmentedEditorSession()
        session.allowsEditing = true
        session.persistDebounceNanoseconds = 0
        var saved = ""
        session.onEdit = { _, updated in
            saved = updated
            return true
        }

        let body = """
        # Projects

        Intro paragraph.

        - [[alpha|Project Alpha]]
        * [Apple](https://apple.com)

        Footer text.
        """
        session.loadFromBody(body)

        XCTAssertEqual(session.parsed.blocks.count, 3)
        guard case .linkList(let listID, let items) = session.parsed.blocks[1] else {
            return XCTFail("Expected .linkList as second block, got \(session.parsed.blocks)")
        }
        XCTAssertEqual(items.count, 2)
        XCTAssertEqual(items[0].target, "alpha")
        XCTAssertEqual(items[0].alias, "Project Alpha")
        XCTAssertTrue(items[0].usesWikilink)
        XCTAssertEqual(items[1].target, "https://apple.com")
        XCTAssertEqual(items[1].label, "Apple")
        XCTAssertFalse(items[1].usesWikilink)

        // Adding an item preserves untouched lines verbatim (including `*` marker on item 1)
        session.addLinkListItem(
            blockID: listID,
            item: SegmentedLinkListItem(target: "beta", label: "beta", alias: nil, usesWikilink: true)
        )
        XCTAssertTrue(saved.contains("- [[alpha|Project Alpha]]\n* [Apple](https://apple.com)\n- [[beta]]"))
        XCTAssertTrue(saved.contains("Intro paragraph."))
        XCTAssertTrue(saved.contains("Footer text."))

        // Reordering swaps items cleanly
        guard case .linkList(_, let afterAdd) = session.parsed.blocks[1] else {
            return XCTFail("Expected .linkList")
        }
        session.moveLinkListItem(blockID: listID, itemID: afterAdd[2].id, delta: -1)
        XCTAssertTrue(saved.contains("- [[alpha|Project Alpha]]\n- [[beta]]\n* [Apple](https://apple.com)"))
    }

    @MainActor
    func testTableWidgetParsesEditsAndRoundTrips() throws {
        let session = SegmentedEditorSession()
        session.allowsEditing = true
        session.persistDebounceNanoseconds = 0
        var saved = ""
        session.onEdit = { _, updated in
            saved = updated
            return true
        }

        let body = """
        # Budget

        | Item | Cost | Notes |
        | --- | ---: | :---: |
        | Milk | $4 | Organic |
        | Bread | $5 | Sourdough |
        """
        session.loadFromBody(body)

        XCTAssertEqual(session.parsed.blocks.count, 2)
        guard case .table(let tableID, var table) = session.parsed.blocks[1] else {
            return XCTFail("Expected .table block, got \(session.parsed.blocks)")
        }
        XCTAssertEqual(table.header, ["Item", "Cost", "Notes"])
        XCTAssertEqual(table.alignments, [.left, .right, .center])
        XCTAssertEqual(table.rows.count, 2)

        table.rows[0][1] = "$4.50"
        session.updateTable(blockID: tableID, table: table, debounced: false)
        XCTAssertTrue(saved.contains("| Milk | $4.50 | Organic |"))
        XCTAssertTrue(saved.contains("| --- | ---: | :---: |"))
    }

    @MainActor
    func testCardsWidgetParsesAndUpdatesRawCode() throws {
        let session = SegmentedEditorSession()
        session.allowsEditing = true
        session.persistDebounceNanoseconds = 0
        var saved = ""
        session.onEdit = { _, updated in
            saved = updated
            return true
        }

        let body = """
        # Home

        ```cards
        colors:
          - blue
          - green
        - [[notes/alpha|Alpha]]
        - [[notes/beta|Beta]]
        ```
        """
        session.loadFromBody(body)

        XCTAssertEqual(session.parsed.blocks.count, 2)
        guard case .cards(let cardsID, let rawCode, _) = session.parsed.blocks[1] else {
            return XCTFail("Expected .cards block, got \(session.parsed.blocks)")
        }
        XCTAssertNotNil(CardsBlockParser.parse(rawCode))

        session.updateCardsBlock(blockID: cardsID, rawCode: "colors:\n  - purple\n- [[notes/alpha|Alpha]]")
        XCTAssertTrue(saved.contains("```cards\ncolors:\n  - purple\n- [[notes/alpha|Alpha]]\n```"))
    }

    @MainActor
    func testInterrogateCodecAndSessionRegressions() throws {
        // 1. Multi-link & trailing parenthetical lines must stay .prose (not corrupt .linkList)
        let multiLink = "# Links\n\n- [Alpha](alpha.md) and [Beta](beta.md)\n- [Gamma](gamma.md) (draft)"
        let multiDoc = SegmentedDocumentCodec.parse(multiLink)
        XCTAssertEqual(multiDoc.blocks.count, 1)
        if case .prose = multiDoc.blocks[0] {} else { XCTFail("Expected .prose for multi-link lines") }

        // 2. Table backslashes & escaped pipes round-trip losslessly
        let pathDoc = SegmentedDocumentCodec.parse("# Paths\n\n| Path | Value |\n| --- | --- |\n| C:\\Users\\Pablo | 100 |")
        guard case .table(_, let pathTable) = pathDoc.blocks[1] else { return XCTFail("Expected .table") }
        XCTAssertEqual(pathTable.rows[0][0], "C:\\Users\\Pablo")

        let pipeTable = SegmentedTable(alignments: [.left, .left], header: ["A", "B"], rows: [["foo\\|", "bar"]])
        let reparsedPipe = SegmentedDocumentCodec.parse("# T\n\n\(pipeTable.toMarkdown())")
        guard case .table(_, let rtPipe) = reparsedPipe.blocks[1] else { return XCTFail("Expected .table") }
        XCTAssertEqual(rtPipe.rows[0], ["foo\\|", "bar"])

        // 3. Windows CRLF line endings parse .table and .linkList cleanly
        let crlf = "# Win\r\n\r\n| A | B |\r\n| --- | --- |\r\n| 1 | 2 |\r\n\r\n- [[alpha|Alpha]]\r\n- [Beta](beta.md)\r\n"
        let crlfDoc = SegmentedDocumentCodec.parse(crlf)
        XCTAssertEqual(crlfDoc.blocks.count, 3)
        if case .table = crlfDoc.blocks[1] {} else { XCTFail("Expected .table on CRLF") }
        if case .linkList = crlfDoc.blocks[2] {} else { XCTFail("Expected .linkList on CRLF") }

        // 4. Setext H2 (`Option A |\n---`) stays .prose and tables don't swallow following blocks
        let setextDoc = SegmentedDocumentCodec.parse("# Notes\n\nOption A |\n---")
        if case .prose = setextDoc.blocks.first {} else { XCTFail("Setext heading misparsed as table") }

        let following = "# Notes\n\n| A | B |\n| --- | --- |\n| 1 | 2 |\n- [[notes/alpha|Alpha]]\n- [ ] [[notes/beta|Beta]]\n## Section A | B"
        let followingDoc = SegmentedDocumentCodec.parse(following)
        guard case .table(_, let fTable) = followingDoc.blocks[1] else { return XCTFail("Expected .table") }
        XCTAssertEqual(fTable.rows.count, 1)

        // 5. Nested indented link bullets stay inside parent prose list
        let nestedDoc = SegmentedDocumentCodec.parse("# Outline\n\n- Parent bullet\n  - [[child|Child]]\n- [[sibling|Sibling]]")
        XCTAssertEqual(nestedDoc.blocks.count, 1)
        if case .prose = nestedDoc.blocks[0] {} else { XCTFail("Nested link bullet ripped out of parent list") }

        // 6. Deleting a widget between prose blocks preserves blank-line separator (`\n\n`)
        let session = SegmentedEditorSession()
        session.allowsEditing = true
        session.persistDebounceNanoseconds = 0
        var saved = ""
        session.onEdit = { _, updated in saved = updated; return true }
        session.loadFromBody("# Notes\n\nFirst paragraph.\n\n| A | B |\n| --- | --- |\n| 1 | 2 |\n\n---")
        guard case .table(let tableID, _) = session.parsed.blocks[1] else { return XCTFail("Expected .table") }
        session.deleteTable(blockID: tableID)
        XCTAssertTrue(saved.contains("First paragraph.\n\n---"), "Got: \(saved)")

        // 7. Failed persist does not wipe unsaved edits on blur
        session.onEdit = { _, _ in false }
        session.loadFromBody("# Notes\n\nHello\n")
        let pID = session.parsed.blocks[0].id
        session.updateProse(blockID: pID, text: "| A | B |\n| --- | --- |\n| 1 | 2 |")
        session.resegmentAfterProseBlur(blockID: pID)
        if case .prose(_, let kept) = session.parsed.blocks[0] {
            XCTAssertEqual(kept, "| A | B |\n| --- | --- |\n| 1 | 2 |")
        } else {
            XCTFail("Unsaved edit was overwritten on failed persist")
        }

        // 9. Cards fence widens when rawCode contains backtick runs, and removing all items deletes ghost block
        session.onEdit = { _, updated in saved = updated; return true }
        session.loadFromBody("# Home\n\n```cards\ncolors:\n  - blue\n- [[notes/alpha|Alpha]]\n```")
        guard case .cards(let cID, _, _) = session.parsed.blocks[1] else { return XCTFail("Expected .cards") }
        session.updateCardsBlock(blockID: cID, rawCode: "colors:\n  - blue\n```\n- [[notes/alpha|Alpha]]")
        XCTAssertTrue(saved.contains("````cards"), "Expected widened 4-backtick fence, got: \(saved)")
        session.updateCardsBlock(blockID: cID, rawCode: "colors:\n  - blue")
        XCTAssertFalse(
            session.parsed.blocks.contains { if case .cards = $0 { return true }; return false },
            "Unparseable ghost .cards block should be removed"
        )

        // 10. Cross-block arrow navigation enters linkList and exits downward into trailing prose
        session.loadFromBody("# Nav\n\nIntro\n\n- [[notes/a|A]]\n- [[notes/b|B]]")
        guard case .prose(let introID, _) = session.parsed.blocks[0],
              case .linkList(let listID, let listItems) = session.parsed.blocks[1] else {
            return XCTFail("Expected .prose followed by .linkList")
        }
        XCTAssertTrue(session.moveFocusAcrossBlocks(fromProseID: introID, delta: 1))
        XCTAssertEqual(session.selection, .linkListEdit(blockID: listID))
        XCTAssertEqual(session.linkListFocusRequest?.blockID, listID)
        XCTAssertEqual(session.linkListFocusRequest?.target, .item(listItems[0].id))

        // Exiting downward from a trailing linkList lands on an ephemeral trailing GapCursor (without dirtying Markdown).
        XCTAssertTrue(session.moveFocusOutOfLinkList(blockID: listID, delta: 1))
        XCTAssertEqual(session.parsed.blocks.count, 2)
        XCTAssertEqual(session.selection, .gapCursor(.trailing))

        // Pressing Return at the trailing GapCursor materializes an unpersisted trailing prose block.
        XCTAssertTrue(session.handleResponderReturn())
        XCTAssertEqual(session.parsed.blocks.count, 3)
        guard case .prose(let trailingID, _) = session.parsed.blocks[2] else {
            return XCTFail("Expected trailing prose block")
        }
        XCTAssertEqual(session.focusedProseID, trailingID)

        // Pressing Up from empty trailing prose prunes it and re-enters the last item of the linkList.
        XCTAssertTrue(session.moveFocusAcrossBlocks(fromProseID: trailingID, delta: -1))
        XCTAssertEqual(session.selection, .linkListEdit(blockID: listID))
        XCTAssertEqual(session.linkListFocusRequest?.target, .item(listItems[1].id))

        // Exiting upward from linkList returns focus to Intro prose
        XCTAssertTrue(session.moveFocusOutOfLinkList(blockID: listID, delta: -1))
        XCTAssertEqual(session.focusedProseID, introID)
    }

    @MainActor
    func testLinkListControllerKeyboardNavigationAndFocusVisibility() throws {
        let item1 = SegmentedLinkListItem(target: "decisions/a.md", label: "First", alias: nil, usesWikilink: false)
        let item2 = SegmentedLinkListItem(target: "decisions/b.md", label: "Second", alias: nil, usesWikilink: false)
        let controller = SegmentedLinkListController()
        controller.items = [item1, item2]
        controller.visibleItems = [item1, item2]
        controller.allowsEditing = true

        var exitedDeltas: [Int] = []
        var updatedItems: [SegmentedLinkListItem] = []
        controller.onMoveFocusOut = { exitedDeltas.append($0) }
        controller.onUpdateItem = { updatedItems.append($0) }

        // Initially not focused -> '+' add row is hidden
        XCTAssertFalse(controller.isListFocused)

        // Enter edit on first item
        controller.beginInlineEdit(for: item1, currentTitle: "First", tapPoint: nil)
        XCTAssertTrue(controller.isListFocused)
        XCTAssertEqual(controller.editingItemID, item1.id)
        XCTAssertEqual(controller.activeField, .editTitle(item1.id))

        // Pressing Down or Return on first item advances to second item
        controller.editTitleDraft = "First Edited"
        controller.handleEditItemMoveDownOrReturn(itemID: item1.id)
        XCTAssertEqual(updatedItems.last?.label, "First Edited")
        XCTAssertEqual(controller.editingItemID, item2.id)
        XCTAssertEqual(controller.activeField, .editTitle(item2.id))

        // Pressing Down or Return on last item opens the inline new-row item
        controller.handleEditItemMoveDownOrReturn(itemID: item2.id)
        XCTAssertNil(controller.editingItemID)
        XCTAssertTrue(controller.isComposingNew)
        XCTAssertEqual(controller.activeField, .newItem)

        // Pressing Up on empty new-row item returns to last item
        controller.handleNewItemMoveUp()
        XCTAssertFalse(controller.isComposingNew)
        XCTAssertEqual(controller.editingItemID, item2.id)

        // Pressing Down to new-row, then Down again exits downward
        controller.handleEditItemMoveDownOrReturn(itemID: item2.id)
        controller.handleNewItemMoveDown()
        XCTAssertFalse(controller.isComposingNew)
        XCTAssertFalse(controller.isListFocused)
        XCTAssertEqual(exitedDeltas, [1])

        // Pressing Up on first item exits upward
        controller.beginInlineEdit(for: item1, currentTitle: "First", tapPoint: nil)
        controller.handleEditItemMoveUp(itemID: item1.id)
        XCTAssertFalse(controller.isListFocused)
        XCTAssertEqual(exitedDeltas, [1, -1])
    }

    @MainActor
    func testEmptyProseBetweenTitleAndLinkListDeletesViaBackspaceForwardDeleteAndBlur() throws {
        let body = """
        # Spitimas

        - [Family](family.md)
        - [Home](home.md)
        """
        let session = SegmentedEditorSession()
        session.allowsEditing = true
        session.persistDebounceNanoseconds = 0
        var saved = body
        var requestedFields: [SegmentedNoteEditor.ActiveField?] = []
        session.onEdit = { _, updated in
            saved = updated
            return true
        }
        session.onRequestActiveField = { requestedFields.append($0) }

        // 1. Backspace at start of an empty prose block between title and link list removes it
        session.loadFromBody(body)
        XCTAssertEqual(session.parsed.blocks.count, 2)
        let emptyID1 = UUID()
        session.parsed.blocks.insert(.prose(id: emptyID1, text: ""), at: 1)
        XCTAssertEqual(session.parsed.blocks.count, 3)
        XCTAssertTrue(session.handleProseBackspaceAtStart(blockID: emptyID1))
        XCTAssertEqual(session.parsed.blocks.count, 2)
        if case .linkList = session.parsed.blocks[1] {} else { XCTFail("Expected linkList to remain at index 1") }
        XCTAssertEqual(saved, body)

        // 2. Forward Delete removes empty prose between title and link list
        let emptyID2 = UUID()
        session.parsed.blocks.insert(.prose(id: emptyID2, text: ""), at: 1)
        XCTAssertEqual(session.parsed.blocks.count, 3)
        XCTAssertTrue(session.handleProseForwardDeleteWhenEmpty(blockID: emptyID2))
        XCTAssertEqual(session.parsed.blocks.count, 2)
        if case .linkList = session.parsed.blocks[1] {} else { XCTFail("Expected linkList to remain at index 1") }

        // 3. Blurring empty prose prunes it automatically
        let emptyID3 = UUID()
        session.parsed.blocks.insert(.prose(id: emptyID3, text: ""), at: 1)
        XCTAssertEqual(session.parsed.blocks.count, 3)
        session.resegmentAfterProseBlur(blockID: emptyID3)
        XCTAssertEqual(session.parsed.blocks.count, 2)
        if case .linkList = session.parsed.blocks[1] {} else { XCTFail("Expected linkList after blur pruning") }

        // 4. Dismissing editing prunes empty prose blocks
        let emptyID4 = UUID()
        session.parsed.blocks.insert(.prose(id: emptyID4, text: ""), at: 1)
        XCTAssertEqual(session.parsed.blocks.count, 3)
        session.dismissEditing()
        XCTAssertEqual(session.parsed.blocks.count, 2)
        if case .linkList = session.parsed.blocks[1] {} else { XCTFail("Expected linkList after dismissEditing") }

        // 5. Real MarkdownInputTextView exposes priority UIKeyCommands for Backspace & Forward Delete when empty
        let tv = MarkdownInputTextView()
        tv.isEditable = true
        tv.text = ""
        tv.selectedRange = NSRange(location: 0, length: 0)
        var backspaceCount = 0
        var forwardDeleteCount = 0
        tv.onDeleteAtStart = { backspaceCount += 1; return true }
        tv.onForwardDeleteWhenEmpty = { forwardDeleteCount += 1; return true }

        let emptyCommands = tv.keyCommands ?? []
        let backspaceCmd = try XCTUnwrap(emptyCommands.first(where: { $0.input == UIKeyCommand.inputDelete && $0.modifierFlags.isEmpty }))
        let forwardDeleteCmd = try XCTUnwrap(emptyCommands.first(where: { $0.input == "\u{7f}" && $0.modifierFlags.isEmpty }))
        XCTAssertTrue(backspaceCmd.wantsPriorityOverSystemBehavior)
        XCTAssertTrue(forwardDeleteCmd.wantsPriorityOverSystemBehavior)
        XCTAssertTrue(tv.canPerformAction(backspaceCmd.action!, withSender: nil))
        XCTAssertTrue(tv.canPerformAction(forwardDeleteCmd.action!, withSender: nil))

        tv.perform(backspaceCmd.action!)
        XCTAssertEqual(backspaceCount, 1)
        tv.perform(forwardDeleteCmd.action!)
        XCTAssertEqual(forwardDeleteCount, 1)

        // When caret is not at start of non-empty text, those commands are not claimed
        tv.text = "Hello"
        tv.selectedRange = NSRange(location: 5, length: 0)
        let midTextCommands = tv.keyCommands ?? []
        XCTAssertNil(midTextCommands.first(where: { $0.input == UIKeyCommand.inputDelete && $0.modifierFlags.isEmpty }))
        XCTAssertNil(midTextCommands.first(where: { $0.input == "\u{7f}" && $0.modifierFlags.isEmpty }))
        XCTAssertFalse(tv.canPerformAction(backspaceCmd.action!, withSender: nil))
        XCTAssertFalse(tv.canPerformAction(forwardDeleteCmd.action!, withSender: nil))
    }

    @MainActor
    func testSegmentedLinkListInLazyVStackSizesWithoutReEntrantLayoutCrash() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("spiti-link-list-layout-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let store = try WorkspaceStore(rootDirectory: tmp)
        let items = (1...8).map { idx in
            SegmentedLinkListItem(
                target: "projects/item-\(idx)/home.md",
                label: "Project \(idx) with a descriptive title that may wrap across lines",
                alias: nil,
                usesWikilink: false
            )
        }

        let section = ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                SegmentedLinkListSection(
                    items: items,
                    projection: LinkListProjection(displayed: items, collapsedCount: 0, appliesFolderOrdering: false),
                    store: store,
                    parentPath: "projects.md",
                    appearance: .default,
                    allowsEditing: true,
                    onOpenLink: { _, _ in },
                    onAddItem: { _ in },
                    onCreateNoteForTitle: { _ in nil },
                    onUpdateItem: { _ in },
                    onRemoveItems: { _ in },
                    onReorder: { _, _ in },
                    onMoveItem: { _, _ in },
                    blockID: UUID()
                )
            }
        }

        let host = UIHostingController(rootView: section)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 640, height: 800))
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.frame = window.bounds
        host.view.setNeedsLayout()
        host.view.layoutIfNeeded()

        // Pump the run loop so UIKit's layoutSubviews() and async intrinsic-size invalidation settle.
        for _ in 0..<5 {
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            host.view.setNeedsLayout()
            host.view.layoutIfNeeded()
        }

        func findCollectionView(in root: UIView) -> SelfSizingLinkListCollectionView? {
            if let cv = root as? SelfSizingLinkListCollectionView { return cv }
            for subview in root.subviews {
                if let found = findCollectionView(in: subview) { return found }
            }
            return nil
        }

        let collectionView = try XCTUnwrap(
            findCollectionView(in: host.view),
            "Expected SelfSizingLinkListCollectionView in SegmentedLinkListSection hierarchy"
        )
        let contentHeight = ceil(collectionView.collectionViewLayout.collectionViewContentSize.height)
        XCTAssertGreaterThan(contentHeight, 200, "Expected non-trivial measured height for 8 link rows")
        XCTAssertEqual(collectionView.bounds.height, contentHeight, accuracy: 2.0)

        // Resize narrower to force row wrapping and confirm height settles without crashing.
        window.frame = CGRect(x: 0, y: 0, width: 320, height: 800)
        host.view.frame = window.bounds
        for _ in 0..<5 {
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            host.view.setNeedsLayout()
            host.view.layoutIfNeeded()
        }
        let wrappedContentHeight = ceil(collectionView.collectionViewLayout.collectionViewContentSize.height)
        XCTAssertGreaterThanOrEqual(wrappedContentHeight, contentHeight)
        XCTAssertEqual(collectionView.bounds.height, wrappedContentHeight, accuracy: 2.0)
    }

    @MainActor
    func testSegmentedLinkListUsesSharedUIKitDisplayCellAndSwitchesTapBehaviorByNoteFocus() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("spiti-link-list-shared-cell-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let store = try WorkspaceStore(rootDirectory: tmp)
        let firstItem = SegmentedLinkListItem(
            target: "projects/alpha.md",
            label: "Alpha Project",
            alias: nil,
            usesWikilink: false
        )
        let secondItem = SegmentedLinkListItem(
            target: "https://example.com/docs",
            label: "External Docs",
            alias: nil,
            usesWikilink: false
        )
        let items = [firstItem, secondItem]
        let blockID = UUID()

        var openedTargets: [String] = []
        var focusEvents: [Bool] = []

        func makeSection(isNoteActivelyEditing: Bool) -> some View {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    SegmentedLinkListSection(
                        items: items,
                        projection: LinkListProjection(displayed: items, collapsedCount: 0, appliesFolderOrdering: false),
                        store: store,
                        parentPath: "projects.md",
                        appearance: .default,
                        allowsEditing: true,
                        isNoteActivelyEditing: isNoteActivelyEditing,
                        onOpenLink: { target, _ in openedTargets.append(target) },
                        onAddItem: { _ in },
                        onCreateNoteForTitle: { _ in nil },
                        onUpdateItem: { _ in },
                        onRemoveItems: { _ in },
                        onReorder: { _, _ in },
                        onMoveItem: { _, _ in },
                        onFocusChange: { focusEvents.append($0) },
                        blockID: blockID
                    )
                }
            }
        }

        func findCollectionView(in root: UIView) -> SelfSizingLinkListCollectionView? {
            if let cv = root as? SelfSizingLinkListCollectionView { return cv }
            for subview in root.subviews {
                if let found = findCollectionView(in: subview) { return found }
            }
            return nil
        }

        func findView(in root: UIView, accessibilityIdentifier: String) -> UIView? {
            if root.accessibilityIdentifier == accessibilityIdentifier { return root }
            for subview in root.subviews {
                if let found = findView(in: subview, accessibilityIdentifier: accessibilityIdentifier) {
                    return found
                }
            }
            return nil
        }

        func pump(_ host: UIViewController) {
            for _ in 0..<5 {
                RunLoop.main.run(until: Date().addingTimeInterval(0.05))
                host.view.setNeedsLayout()
                host.view.layoutIfNeeded()
            }
        }

        // 1. Browsing state (isNoteActivelyEditing == false):
        //    Normal rows use pure-UIKit LinkListDisplayCell, and tapping opens the link.
        let browseHost = UIHostingController(rootView: makeSection(isNoteActivelyEditing: false))
        let browseWindow = UIWindow(frame: CGRect(x: 0, y: 0, width: 640, height: 600))
        browseWindow.rootViewController = browseHost
        browseWindow.makeKeyAndVisible()
        browseHost.view.frame = browseWindow.bounds
        pump(browseHost)

        let browseCV = try XCTUnwrap(findCollectionView(in: browseHost.view))
        let row0Browse = try XCTUnwrap(browseCV.cellForItem(at: IndexPath(item: 0, section: 0)))
        let row1Browse = try XCTUnwrap(browseCV.cellForItem(at: IndexPath(item: 1, section: 0)))
        XCTAssertTrue(row0Browse is LinkListDisplayCell, "Expected shared pure-UIKit LinkListDisplayCell for normal row 0")
        XCTAssertTrue(row1Browse is LinkListDisplayCell, "Expected shared pure-UIKit LinkListDisplayCell for normal row 1")
        XCTAssertEqual(row0Browse.accessibilityIdentifier, "link-list-row-\(firstItem.id.uuidString)")
        XCTAssertEqual(row1Browse.accessibilityIdentifier, "link-list-row-\(secondItem.id.uuidString)")

        browseCV.delegate?.collectionView?(browseCV, didSelectItemAt: IndexPath(item: 0, section: 0))
        pump(browseHost)
        XCTAssertEqual(openedTargets, [firstItem.target], "Tapping a row while browsing should open the link")
        XCTAssertNil(findView(in: browseCV, accessibilityIdentifier: "link-list-edit-title"), "Browsing tap must not enter inline edit")
        browseWindow.isHidden = true

        // 2. Actively editing state (isNoteActivelyEditing == true):
        //    Tapping a row enters inline edit (UIHostingConfiguration only on that row); sibling stays LinkListDisplayCell.
        openedTargets.removeAll()
        focusEvents.removeAll()

        let editHost = UIHostingController(rootView: makeSection(isNoteActivelyEditing: true))
        let editWindow = UIWindow(frame: CGRect(x: 0, y: 0, width: 640, height: 600))
        editWindow.rootViewController = editHost
        editWindow.makeKeyAndVisible()
        editHost.view.frame = editWindow.bounds
        pump(editHost)

        let editCV = try XCTUnwrap(findCollectionView(in: editHost.view))
        XCTAssertTrue(editCV.cellForItem(at: IndexPath(item: 0, section: 0)) is LinkListDisplayCell)
        XCTAssertTrue(editCV.cellForItem(at: IndexPath(item: 1, section: 0)) is LinkListDisplayCell)

        editCV.delegate?.collectionView?(editCV, didSelectItemAt: IndexPath(item: 0, section: 0))
        pump(editHost)

        XCTAssertTrue(openedTargets.isEmpty, "Tapping a row while actively editing should not open the link")
        XCTAssertEqual(focusEvents.last, true, "Entering inline edit should report link-list focus")
        let row0Editing = try XCTUnwrap(editCV.cellForItem(at: IndexPath(item: 0, section: 0)))
        let row1StillDisplay = try XCTUnwrap(editCV.cellForItem(at: IndexPath(item: 1, section: 0)))
        XCTAssertFalse(row0Editing is LinkListDisplayCell, "Actively-edited row should switch to the hosted inline-edit cell")
        XCTAssertTrue(row1StillDisplay is LinkListDisplayCell, "Non-editing sibling row must remain pure-UIKit LinkListDisplayCell")
        XCTAssertNotNil(findView(in: row0Editing, accessibilityIdentifier: "link-list-edit-title"))
        XCTAssertNotNil(findView(in: row0Editing, accessibilityIdentifier: "link-list-edit-target"))
        editWindow.isHidden = true
    }

    @MainActor
    func testSegmentedLinkListReconfiguresSurvivingRowsWhenCountChangesAndFreshIDsOnPathSwitch() throws {
        // 1. Verify loadFromBody(preserveBlockIDs: false) produces fresh block and item UUIDs across note switches.
        let session = SegmentedEditorSession()
        session.loadFromBody("# TTS29\n\n- [Features](features.md)\n- [Decisions](decisions.md)\n")
        guard case .linkList(let firstBlockID, let firstItems) = session.parsed.blocks[1] else {
            return XCTFail("Expected initial linkList block")
        }
        session.loadFromBody(
            "# Projects\n\n- [Spiti+](spiti.md)\n- [Mosaico](mosaico.md)\n- [Fava2](fava.md)\n",
            preserveBlockIDs: false
        )
        guard case .linkList(let secondBlockID, let secondItems) = session.parsed.blocks[1] else {
            return XCTFail("Expected second linkList block")
        }
        XCTAssertNotEqual(firstBlockID, secondBlockID, "Switching notes must not reuse previous note's block UUID")
        XCTAssertTrue(
            Set(firstItems.map(\.id)).isDisjoint(with: Set(secondItems.map(\.id))),
            "Switching notes must not reuse previous note's link-list item UUIDs"
        )

        // 2. Verify NativeEditableLinkListCollectionView reconfigures surviving IDs even when oldIDs != newIDs
        //    (e.g. list grows/shrinks while surviving rows change content or parentPath).
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("spiti-linklist-reconfig-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let store = try WorkspaceStore(rootDirectory: tempRoot)
        let sharedBlockID = UUID()
        let id0 = UUID()
        let id1 = UUID()
        let id2 = UUID()

        let initialItems = [
            SegmentedLinkListItem(id: id0, target: "features.md", label: "Features", alias: nil, usesWikilink: false),
            SegmentedLinkListItem(id: id1, target: "decisions.md", label: "Decisions", alias: nil, usesWikilink: false),
        ]
        let updatedItems = [
            SegmentedLinkListItem(id: id0, target: "spiti.md", label: "Spiti+", alias: nil, usesWikilink: false),
            SegmentedLinkListItem(id: id1, target: "mosaico.md", label: "Mosaico", alias: nil, usesWikilink: false),
            SegmentedLinkListItem(id: id2, target: "fava.md", label: "Fava2", alias: nil, usesWikilink: false),
        ]

        func makeHostView(items: [SegmentedLinkListItem], parentPath: String) -> some View {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    SegmentedLinkListSection(
                        items: items,
                        projection: LinkListProjection(displayed: items, collapsedCount: 0, appliesFolderOrdering: false),
                        store: store,
                        parentPath: parentPath,
                        appearance: .default,
                        allowsEditing: true,
                        isNoteActivelyEditing: false,
                        onOpenLink: { _, _ in },
                        onAddItem: { _ in },
                        onCreateNoteForTitle: { _ in nil },
                        onUpdateItem: { _ in },
                        onRemoveItems: { _ in },
                        onReorder: { _, _ in },
                        onMoveItem: { _, _ in },
                        blockID: sharedBlockID
                    )
                }
            }
        }

        func findCollectionView(in root: UIView) -> SelfSizingLinkListCollectionView? {
            if let cv = root as? SelfSizingLinkListCollectionView { return cv }
            for subview in root.subviews {
                if let found = findCollectionView(in: subview) { return found }
            }
            return nil
        }

        func pump(_ host: UIViewController) {
            for _ in 0..<5 {
                RunLoop.main.run(until: Date().addingTimeInterval(0.05))
                host.view.setNeedsLayout()
                host.view.layoutIfNeeded()
            }
        }

        let host = UIHostingController(rootView: makeHostView(items: initialItems, parentPath: "projects/tts29-29er.md"))
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 640, height: 600))
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.frame = window.bounds
        pump(host)

        let cv = try XCTUnwrap(findCollectionView(in: host.view))
        XCTAssertEqual(
            (cv.cellForItem(at: IndexPath(item: 0, section: 0))?.contentConfiguration as? UIListContentConfiguration)?.text,
            "Features"
        )
        XCTAssertEqual(
            (cv.cellForItem(at: IndexPath(item: 1, section: 0))?.contentConfiguration as? UIListContentConfiguration)?.text,
            "Decisions"
        )

        host.rootView = makeHostView(items: updatedItems, parentPath: "projects.md")
        pump(host)

        XCTAssertEqual(cv.numberOfItems(inSection: 0), 3)
        XCTAssertEqual(
            (cv.cellForItem(at: IndexPath(item: 0, section: 0))?.contentConfiguration as? UIListContentConfiguration)?.text,
            "Spiti+",
            "Surviving row 0 must reconfigure when list count changes"
        )
        XCTAssertEqual(
            (cv.cellForItem(at: IndexPath(item: 1, section: 0))?.contentConfiguration as? UIListContentConfiguration)?.text,
            "Mosaico",
            "Surviving row 1 must reconfigure when list count changes"
        )
        XCTAssertEqual(
            (cv.cellForItem(at: IndexPath(item: 2, section: 0))?.contentConfiguration as? UIListContentConfiguration)?.text,
            "Fava2"
        )
        window.isHidden = true
    }

    @MainActor
    func testLinkListInlineEditPersistsLinkedShortDescriptionAndPreservesFrontmatter() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("spiti-link-list-short-desc-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let store = try WorkspaceStore(rootDirectory: tmp)
        let alphaOriginal = """
        ---
        status: in-progress
        short-description: Original summary
        owner: Pablo
        ---

        # Alpha

        Body text stays intact.
        """
        let betaOriginal = """
        ---
        description: Long fallback description
        ---

        # Beta
        """
        store.edit("projects.md", text: "# Projects\n\n- [Alpha](projects/alpha.md)\n- [Beta](projects/beta.md)\n")
        store.edit("projects/alpha.md", text: alphaOriginal)
        store.edit("projects/beta.md", text: betaOriginal)

        let alphaItem = SegmentedLinkListItem(target: "projects/alpha.md", label: "Alpha", alias: nil, usesWikilink: false)
        let betaItem = SegmentedLinkListItem(target: "projects/beta.md", label: "Beta", alias: nil, usesWikilink: false)
        let controller = SegmentedLinkListController()
        controller.store = store
        controller.parentPath = "projects.md"
        controller.items = [alphaItem, betaItem]
        controller.visibleItems = [alphaItem, betaItem]
        controller.allowsEditing = true

        var saveCallCount = 0
        store.didSave = { saveCallCount += 1 }

        // 1. Unchanged short-description is a no-op (does not rewrite linked note)
        controller.beginInlineEdit(for: alphaItem, currentTitle: "Alpha", tapPoint: nil)
        XCTAssertEqual(controller.editShortDescriptionTargetPath, "projects/alpha.md")
        XCTAssertEqual(controller.editShortDescriptionDraft, "Original summary")
        XCTAssertFalse(controller.isEditingTargetPath)
        XCTAssertEqual(controller.activeField, .editTitle(alphaItem.id))
        controller.commitInlineEditIfNeeded()
        XCTAssertEqual(saveCallCount, 0, "Unchanged short-description must not rewrite linked note")
        XCTAssertEqual(store.text(for: "projects/alpha.md"), alphaOriginal)

        // 2. Editing line 2 persists short-description, preserves other frontmatter & body, and bumps linkMetadataTick
        let tickBeforeEdit = store.linkMetadataTick
        controller.beginInlineEdit(for: alphaItem, currentTitle: "Alpha", tapPoint: nil)
        controller.editShortDescriptionDraft = "Updated summary"
        controller.commitInlineEditIfNeeded()
        XCTAssertEqual(saveCallCount, 1)
        XCTAssertGreaterThan(store.linkMetadataTick, tickBeforeEdit)
        let alphaAfterEdit = store.text(for: "projects/alpha.md")
        XCTAssertEqual(NoteDocument(alphaAfterEdit).linkedDescriptions.short, "Updated summary")
        XCTAssertTrue(alphaAfterEdit.contains("status: in-progress"))
        XCTAssertTrue(alphaAfterEdit.contains("owner: Pablo"))
        XCTAssertTrue(alphaAfterEdit.contains("Body text stays intact."))
        XCTAssertEqual(
            store.index.checklistLinkedNote("projects/alpha.md", from: "projects.md")?.shortDescription,
            "Updated summary"
        )

        // 3. Clearing line 2 removes short-description while preserving other keys and body
        controller.beginInlineEdit(for: alphaItem, currentTitle: "Alpha", tapPoint: nil)
        XCTAssertEqual(controller.editShortDescriptionDraft, "Updated summary")
        controller.editShortDescriptionDraft = "   "
        controller.commitInlineEditIfNeeded()
        XCTAssertEqual(saveCallCount, 2)
        let alphaAfterClear = store.text(for: "projects/alpha.md")
        XCTAssertFalse(alphaAfterClear.contains("short-description"))
        XCTAssertTrue(alphaAfterClear.contains("status: in-progress"))
        XCTAssertTrue(alphaAfterClear.contains("owner: Pablo"))
        XCTAssertTrue(alphaAfterClear.contains("Body text stays intact."))
        XCTAssertNil(store.index.checklistLinkedNote("projects/alpha.md", from: "projects.md")?.shortDescription)

        // 4. Seeded from `description` fallback: unchanged is a no-op; editing writes `short-description` without clobbering `description`
        controller.beginInlineEdit(for: betaItem, currentTitle: "Beta", tapPoint: nil)
        XCTAssertEqual(controller.editShortDescriptionDraft, "Long fallback description")
        controller.commitInlineEditIfNeeded()
        XCTAssertEqual(saveCallCount, 2, "Unchanged fallback description must not rewrite linked note")
        XCTAssertEqual(store.text(for: "projects/beta.md"), betaOriginal)

        controller.beginInlineEdit(for: betaItem, currentTitle: "Beta", tapPoint: nil)
        controller.editShortDescriptionDraft = "Concise beta"
        controller.commitInlineEditIfNeeded()
        XCTAssertEqual(saveCallCount, 3)
        let betaAfterEdit = store.text(for: "projects/beta.md")
        let betaDescriptions = NoteDocument(betaAfterEdit).linkedDescriptions
        XCTAssertEqual(betaDescriptions.short, "Concise beta")
        XCTAssertEqual(betaDescriptions.long, "Long fallback description")
        XCTAssertTrue(betaAfterEdit.contains("description: Long fallback description"))
        XCTAssertTrue(betaAfterEdit.contains("# Beta"))
    }

    @MainActor
    func testLinkListInlineEditExternalUnresolvedAndOnDemandTargetEditing() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("spiti-link-list-target-edit-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let store = try WorkspaceStore(rootDirectory: tmp)
        store.edit("projects.md", text: "# Projects\n")
        store.edit("projects/alpha.md", text: "---\nshort-description: Alpha note\n---\n\n# Alpha\n")
        store.edit("projects/beta.md", text: "---\nshort-description: Beta note\n---\n\n# Beta\n")

        let externalItem = SegmentedLinkListItem(target: "https://example.com", label: "Example", alias: nil, usesWikilink: false)
        let unresolvedItem = SegmentedLinkListItem(target: "missing/note.md", label: "Missing", alias: nil, usesWikilink: false)
        let resolvedItem = SegmentedLinkListItem(target: "projects/alpha.md", label: "Alpha", alias: nil, usesWikilink: false)

        let controller = SegmentedLinkListController()
        controller.store = store
        controller.parentPath = "projects.md"
        controller.items = [externalItem, unresolvedItem, resolvedItem]
        controller.visibleItems = controller.items
        controller.allowsEditing = true

        var updatedItems: [SegmentedLinkListItem] = []
        controller.onUpdateItem = { updatedItems.append($0) }

        // 1. External URL edits target directly
        controller.beginInlineEdit(for: externalItem, currentTitle: "Example", tapPoint: nil)
        XCTAssertNil(controller.editShortDescriptionTargetPath)
        XCTAssertTrue(controller.isEditingTargetPath)
        controller.editTargetDraft = "https://spiti.app"
        controller.commitInlineEditIfNeeded()
        XCTAssertEqual(updatedItems.last?.target, "https://spiti.app")

        // 2. Unresolved link edits target directly
        controller.beginInlineEdit(for: unresolvedItem, currentTitle: "Missing", tapPoint: nil)
        XCTAssertNil(controller.editShortDescriptionTargetPath)
        XCTAssertTrue(controller.isEditingTargetPath)
        controller.editTargetDraft = "projects/alpha.md"
        controller.commitInlineEditIfNeeded()
        XCTAssertEqual(updatedItems.last?.target, "projects/alpha.md")

        // 3. Resolved internal link toggles link target editing on demand
        controller.beginInlineEdit(for: resolvedItem, currentTitle: "Alpha", tapPoint: nil)
        XCTAssertEqual(controller.editShortDescriptionTargetPath, "projects/alpha.md")
        XCTAssertFalse(controller.isEditingTargetPath)
        XCTAssertEqual(controller.activeField, .editTitle(resolvedItem.id))

        controller.toggleEditTargetPath(for: resolvedItem.id)
        XCTAssertTrue(controller.isEditingTargetPath)
        XCTAssertEqual(controller.activeField, .editTarget(resolvedItem.id))

        let betaEntry = try XCTUnwrap(store.index.checklistLinkedNote("projects/beta.md", from: "projects.md"))
        controller.applyTargetSuggestion(betaEntry)
        XCTAssertEqual(controller.editTargetDraft, "projects/beta.md")
        XCTAssertEqual(controller.editShortDescriptionTargetPath, "projects/beta.md")
        XCTAssertEqual(controller.editShortDescriptionDraft, "Beta note")
        controller.commitInlineEditIfNeeded()
        XCTAssertEqual(updatedItems.last?.target, "projects/beta.md")
        XCTAssertEqual(
            store.index.checklistLinkedNote("projects/alpha.md", from: "projects.md")?.shortDescription,
            "Alpha note"
        )

        // 4. Context menu "Edit Link Target" entry point focuses target field immediately
        controller.beginInlineEdit(for: resolvedItem, currentTitle: "Alpha", tapPoint: nil, editingTargetPath: true)
        XCTAssertEqual(controller.editShortDescriptionTargetPath, "projects/alpha.md")
        XCTAssertTrue(controller.isEditingTargetPath)
        XCTAssertEqual(controller.activeField, .editTarget(resolvedItem.id))
        controller.commitInlineEditIfNeeded()
    }

    @MainActor
    func testSegmentedLinkListEditRowRendersShortDescriptionForResolvedAndTargetForExternal() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("spiti-link-list-edit-ui-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let store = try WorkspaceStore(rootDirectory: tmp)
        store.edit("projects.md", text: "# Projects\n")
        store.edit("projects/alpha.md", text: "---\nshort-description: Alpha summary\n---\n\n# Alpha\n")

        let resolvedItem = SegmentedLinkListItem(target: "projects/alpha.md", label: "Alpha", alias: nil, usesWikilink: false)
        let externalItem = SegmentedLinkListItem(target: "https://example.com", label: "Example", alias: nil, usesWikilink: false)
        let items = [resolvedItem, externalItem]
        let blockID = UUID()

        func makeView() -> some View {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    SegmentedLinkListSection(
                        items: items,
                        projection: LinkListProjection(displayed: items, collapsedCount: 0, appliesFolderOrdering: false),
                        store: store,
                        parentPath: "projects.md",
                        appearance: .default,
                        allowsEditing: true,
                        isNoteActivelyEditing: true,
                        onOpenLink: { _, _ in },
                        onAddItem: { _ in },
                        onCreateNoteForTitle: { _ in nil },
                        onUpdateItem: { _ in },
                        onRemoveItems: { _ in },
                        onReorder: { _, _ in },
                        onMoveItem: { _, _ in },
                        blockID: blockID
                    )
                }
            }
        }

        func findCollectionView(in root: UIView) -> SelfSizingLinkListCollectionView? {
            if let cv = root as? SelfSizingLinkListCollectionView { return cv }
            for subview in root.subviews {
                if let found = findCollectionView(in: subview) { return found }
            }
            return nil
        }

        func findView(withAccessibilityID id: String, in root: UIView) -> UIView? {
            if root.accessibilityIdentifier == id { return root }
            for subview in root.subviews {
                if let found = findView(withAccessibilityID: id, in: subview) { return found }
            }
            return nil
        }

        func pump(_ host: UIViewController) {
            for _ in 0..<5 {
                RunLoop.main.run(until: Date().addingTimeInterval(0.05))
                host.view.setNeedsLayout()
                host.view.layoutIfNeeded()
            }
        }

        let host = UIHostingController(rootView: makeView())
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 640, height: 600))
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.frame = window.bounds
        pump(host)

        let cv = try XCTUnwrap(findCollectionView(in: host.view))

        // Tap resolved row 0 -> shows title + short-description field (seeded), hides target field, keeps row 1 pure UIKit
        cv.delegate?.collectionView?(cv, didSelectItemAt: IndexPath(item: 0, section: 0))
        pump(host)

        let row0 = try XCTUnwrap(cv.cellForItem(at: IndexPath(item: 0, section: 0)))
        let row1 = try XCTUnwrap(cv.cellForItem(at: IndexPath(item: 1, section: 0)))
        XCTAssertFalse(row0 is LinkListDisplayCell)
        XCTAssertTrue(row1 is LinkListDisplayCell)

        let titleField = try XCTUnwrap(findView(withAccessibilityID: "link-list-edit-title", in: row0) as? UITextField)
        XCTAssertEqual(titleField.text, "Alpha")
        let shortDescField = try XCTUnwrap(findView(withAccessibilityID: "link-list-edit-short-description", in: row0) as? UITextField)
        XCTAssertEqual(shortDescField.text, "Alpha summary")
        XCTAssertNil(findView(withAccessibilityID: "link-list-edit-target", in: row0))

        // Tap external row 1 -> shows title + target field, no short-description field, row 0 returns to pure UIKit
        cv.delegate?.collectionView?(cv, didSelectItemAt: IndexPath(item: 1, section: 0))
        pump(host)

        let row0After = try XCTUnwrap(cv.cellForItem(at: IndexPath(item: 0, section: 0)))
        let row1After = try XCTUnwrap(cv.cellForItem(at: IndexPath(item: 1, section: 0)))
        XCTAssertTrue(row0After is LinkListDisplayCell)
        XCTAssertFalse(row1After is LinkListDisplayCell)

        let targetField = try XCTUnwrap(findView(withAccessibilityID: "link-list-edit-target", in: row1After) as? UITextField)
        XCTAssertEqual(targetField.text, "https://example.com")
        XCTAssertNil(findView(withAccessibilityID: "link-list-edit-short-description", in: row1After))

        window.isHidden = true
    }

    @MainActor
    func testNoteSwitchWithIdenticalBodyResetsIDsDoesNotLeakDraftAndDistinguishesDraftPromotion() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("spiti-switch-identical-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let store = try WorkspaceStore(rootDirectory: tmp)
        let sharedBody = "# Overview\n\n- [Decisions](decisions.md)\n"
        store.edit("projects/alpha/overview.md", text: sharedBody)
        store.edit("projects/alpha/decisions.md", text: "---\nshort-description: Alpha decisions\n---\n\n# Decisions\n")
        store.edit("projects/beta/overview.md", text: sharedBody)
        store.edit("projects/beta/decisions.md", text: "---\nshort-description: Beta decisions\n---\n\n# Decisions\n")

        var dismissCount = 0
        var edits: [(path: String?, updated: String)] = []

        func makeEditor(path: String?, body: String) -> some View {
            SegmentedNoteEditor(
                store: store,
                path: path,
                bodyText: body,
                allowsEditing: true,
                autoFocus: false,
                focusTitleTrigger: 0,
                focusEditorTrigger: 0,
                liveMarkers: [],
                liveHighlights: [],
                pendingInsertToken: 0,
                pendingInsertText: nil,
                showsProperties: false,
                canShowProperties: false,
                propertiesSource: "",
                workspacePropertyKeys: [],
                roster: nil,
                isContact: false,
                pageIcon: nil,
                showsDocumentTitle: true,
                onTapIcon: {},
                onShowProperties: {},
                onHideProperties: {},
                onPropertyChange: { _ in },
                imageProvider: { _ in nil },
                onEdit: { _, updated, _ in
                    edits.append((path, updated))
                    return true
                },
                onOpenLinkedTarget: { _, _ in },
                onOpenCreatedPage: { _ in },
                onOpenPendingSubNote: { _ in },
                onOpenTag: { _ in },
                onOpenLightbox: { _ in },
                onTapAttachmentFile: { _ in },
                onAttach: { _ in },
                onDismissKeyboard: { dismissCount += 1 },
                onFocusChange: { _ in },
                onSelectionChange: { _ in }
            )
        }

        func findCollectionView(in root: UIView) -> SelfSizingLinkListCollectionView? {
            if let cv = root as? SelfSizingLinkListCollectionView { return cv }
            for subview in root.subviews {
                if let found = findCollectionView(in: subview) { return found }
            }
            return nil
        }

        func pump(_ host: UIViewController) {
            for _ in 0..<5 {
                RunLoop.main.run(until: Date().addingTimeInterval(0.05))
                host.view.setNeedsLayout()
                host.view.layoutIfNeeded()
            }
        }

        // 1. Switch between two distinct notes with identical bodyText
        let host = UIHostingController(rootView: makeEditor(path: "projects/alpha/overview.md", body: sharedBody))
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 640, height: 600))
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.frame = window.bounds
        pump(host)

        let cvAlpha = try XCTUnwrap(findCollectionView(in: host.view))
        let row0Alpha = try XCTUnwrap(cvAlpha.cellForItem(at: IndexPath(item: 0, section: 0)))
        let idAlpha = try XCTUnwrap(row0Alpha.accessibilityIdentifier)
        XCTAssertEqual((row0Alpha.contentConfiguration as? UIListContentConfiguration)?.secondaryText, "Alpha decisions")

        host.rootView = makeEditor(path: "projects/beta/overview.md", body: sharedBody)
        pump(host)

        let cvBeta = try XCTUnwrap(findCollectionView(in: host.view))
        let row0Beta = try XCTUnwrap(cvBeta.cellForItem(at: IndexPath(item: 0, section: 0)))
        let idBeta = try XCTUnwrap(row0Beta.accessibilityIdentifier)
        XCTAssertNotEqual(idAlpha, idBeta, "Identical-body note switch must reset link-list item UUIDs")
        XCTAssertNotEqual(ObjectIdentifier(cvAlpha), ObjectIdentifier(cvBeta), "Identical-body note switch must recreate link-list UICollectionView")
        XCTAssertEqual((row0Beta.contentConfiguration as? UIListContentConfiguration)?.secondaryText, "Beta decisions")
        XCTAssertTrue(edits.isEmpty)

        // 2. Navigating from an untouched new-note draft (path: nil) to projects/beta/overview.md must dismiss editing
        host.rootView = makeEditor(path: nil, body: sharedBody)
        pump(host)
        let cvDraft = try XCTUnwrap(findCollectionView(in: host.view))
        let idDraft = try XCTUnwrap(cvDraft.cellForItem(at: IndexPath(item: 0, section: 0))?.accessibilityIdentifier)
        dismissCount = 0

        host.rootView = makeEditor(path: "projects/beta/overview.md", body: sharedBody)
        pump(host)
        let cvAfterDraft = try XCTUnwrap(findCollectionView(in: host.view))
        let idAfterDraft = try XCTUnwrap(cvAfterDraft.cellForItem(at: IndexPath(item: 0, section: 0))?.accessibilityIdentifier)
        XCTAssertGreaterThanOrEqual(dismissCount, 1, "Navigating from untouched draft to unrelated note must dismiss editing")
        XCTAssertNotEqual(idDraft, idAfterDraft, "Navigating from untouched draft to unrelated note must reset item UUIDs")

        window.isHidden = true
    }

    @MainActor
    func testLinkListAssetOverwriteHeightShrinkInlineIconAndMoveAcrossArchived() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("spiti-link-list-interrogate-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let store = try WorkspaceStore(rootDirectory: tmp)

        // 1. importAsset bumps linkMetadataTick so linked icon overwrites trigger link-list reconfigure
        let redImg = UIGraphicsImageRenderer(size: CGSize(width: 16, height: 16)).image { ctx in
            UIColor.red.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 16, height: 16))
        }
        let iconFile = tmp.appendingPathComponent("alpha-icon.png")
        try XCTUnwrap(redImg.pngData()).write(to: iconFile)
        let tickBeforeAsset = store.linkMetadataTick
        _ = try store.importAsset(fromFileURL: iconFile, atAssetPath: "projects/alpha/icon.png")
        XCTAssertGreaterThan(store.linkMetadataTick, tickBeforeAsset, "importAsset must bump linkMetadataTick")

        // 2. moveLinkListItem steps across hidden archived sibling
        store.edit("projects/alpha.md", text: "# Alpha\n")
        store.edit("projects/archived-mid.md", text: "---\narchived: true\n---\n\n# Archived Mid\n")
        store.edit("projects/beta.md", text: "# Beta\n")
        let session = SegmentedEditorSession()
        session.store = store
        session.path = "projects.md"
        session.allowsEditing = true
        session.loadFromBody("# Projects\n\n- [[projects/alpha|Alpha]]\n- [[projects/archived-mid|Archived Mid]]\n- [[projects/beta|Beta]]\n")
        guard case .linkList(let listID, _) = session.parsed.blocks[1] else {
            return XCTFail("Expected linkList block")
        }
        let visibleBefore = session.linkListProjection(for: listID).displayed
        XCTAssertEqual(visibleBefore.map(\.label), ["Alpha", "Beta"])
        session.moveLinkListItem(blockID: listID, itemID: visibleBefore[0].id, delta: 1)
        XCTAssertEqual(
            session.linkListProjection(for: listID).displayed.map(\.label),
            ["Beta", "Alpha"],
            "moveLinkListItem must step across hidden archived siblings"
        )

        // 3. CollectionView bounds height shrinks when surviving row labels shrink at the same IDs and count
        let blockID = UUID()
        let id0 = UUID()
        let id1 = UUID()
        let longTitle = String(repeating: "Long wrapping link title ", count: 8)
        let tallItems = [
            SegmentedLinkListItem(id: id0, target: "projects/alpha.md", label: longTitle, alias: nil, usesWikilink: false),
            SegmentedLinkListItem(id: id1, target: "projects/beta.md", label: longTitle, alias: nil, usesWikilink: false),
        ]
        let shortItems = [
            SegmentedLinkListItem(id: id0, target: "projects/alpha.md", label: "Alpha", alias: nil, usesWikilink: false),
            SegmentedLinkListItem(id: id1, target: "projects/beta.md", label: "Beta", alias: nil, usesWikilink: false),
        ]

        func makeSection(_ items: [SegmentedLinkListItem]) -> some View {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    SegmentedLinkListSection(
                        items: items,
                        projection: LinkListProjection(displayed: items, collapsedCount: 0, appliesFolderOrdering: false),
                        store: store,
                        parentPath: "projects.md",
                        appearance: .default,
                        allowsEditing: true,
                        isNoteActivelyEditing: false,
                        onOpenLink: { _, _ in },
                        onAddItem: { _ in },
                        onCreateNoteForTitle: { _ in nil },
                        onUpdateItem: { _ in },
                        onRemoveItems: { _ in },
                        onReorder: { _, _ in },
                        onMoveItem: { _, _ in },
                        blockID: blockID
                    )
                }
            }
        }

        func findCollectionView(in root: UIView) -> SelfSizingLinkListCollectionView? {
            if let cv = root as? SelfSizingLinkListCollectionView { return cv }
            for subview in root.subviews {
                if let found = findCollectionView(in: subview) { return found }
            }
            return nil
        }

        func pump(_ host: UIViewController) {
            for _ in 0..<6 {
                RunLoop.main.run(until: Date().addingTimeInterval(0.05))
                host.view.setNeedsLayout()
                host.view.layoutIfNeeded()
            }
        }

        let host = UIHostingController(rootView: makeSection(tallItems))
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 320, height: 600))
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.frame = window.bounds
        pump(host)

        let cv = try XCTUnwrap(findCollectionView(in: host.view))
        let tallHeight = cv.bounds.height
        XCTAssertGreaterThan(tallHeight, 100)

        host.rootView = makeSection(shortItems)
        pump(host)

        let expectedShortHeight = ceil(cv.collectionViewLayout.collectionViewContentSize.height)
        XCTAssertLessThan(expectedShortHeight, tallHeight)
        XCTAssertEqual(
            cv.bounds.height,
            expectedShortHeight,
            accuracy: 2.0,
            "CollectionView bounds height must shrink when surviving row labels shrink at same IDs/count"
        )
        window.isHidden = true
    }

    @MainActor
    func testNestedNoteImageResolvesFromRelativeMarkdownTarget() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("spiti-nested-image-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try WorkspaceStore(rootDirectory: dir)
        let notePath = "projects/spiti/restart-ux-thing-sucks.md"
        store.edit(notePath, text: "# Restart UX thing sucks\n\nThe restart thing idea is nice\n")

        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 40, height: 30))
        let sampleImage = renderer.image { ctx in
            UIColor.systemOrange.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 40, height: 30))
        }

        let imported = try XCTUnwrap(store.importPhoto(sampleImage, forNotePath: notePath))
        let markdown = imported.markdown
        XCTAssertEqual(
            imported.assetPath,
            "projects/spiti/restart-ux-thing-sucks/photo.jpg",
            "Nested note should save photo in its companion directory"
        )
        XCTAssertEqual(
            markdown,
            "![Photo](restart-ux-thing-sucks/photo.jpg)",
            "Nested note should emit relative companion-dir asset link, got: \(markdown)"
        )

        let parsed = SegmentedDocumentCodec.parse(markdown)
        guard case .attachment(_, let alt, let target) = parsed.blocks.first else {
            return XCTFail("Expected parsed .attachment block from \(markdown)")
        }
        XCTAssertEqual(alt, "Photo")
        XCTAssertEqual(target, "restart-ux-thing-sucks/photo.jpg")

        // Relative target resolves to normalized asset path and loads the UIImage.
        let resolvedAsset = store.resolveAssetPath(target, relativeTo: notePath)
        XCTAssertEqual(resolvedAsset, "projects/spiti/restart-ux-thing-sucks/photo.jpg")
        XCTAssertNotNil(
            store.image(for: target, relativeTo: notePath),
            "Relative image target in nested note must load the saved image"
        )
        // Direct normalized asset path and root-relative link both load the image.
        if let resolvedAsset {
            XCTAssertNotNil(store.image(for: resolvedAsset))
            XCTAssertNotNil(store.image(for: "/\(resolvedAsset)", relativeTo: notePath))
        }
    }

    func testSplitProseForBlockInsertionCoversBoundariesAndCodeBlocks() {
        let prose = "Line one\nLine two\nLine three"
        let ns = prose as NSString

        // Start of prose -> insert before all lines
        let atStart = SegmentedDocumentCodec.splitProseForBlockInsertion(prose, atUTF16Offset: 0)
        XCTAssertEqual(atStart.before, "")
        XCTAssertEqual(atStart.after, prose)

        // End of prose -> insert after all lines
        let atEnd = SegmentedDocumentCodec.splitProseForBlockInsertion(prose, atUTF16Offset: ns.length)
        XCTAssertEqual(atEnd.before, prose)
        XCTAssertEqual(atEnd.after, "")

        // Start of "Line two" -> insert between Line one and Line two
        let lineTwoStart = ns.range(of: "Line two").location
        let beforeLineTwo = SegmentedDocumentCodec.splitProseForBlockInsertion(prose, atUTF16Offset: lineTwoStart)
        XCTAssertEqual(beforeLineTwo.before, "Line one")
        XCTAssertEqual(beforeLineTwo.after, "Line two\nLine three")

        // Middle of "Line two" -> snaps cleanly after Line two without splitting the word
        let midLineTwo = SegmentedDocumentCodec.splitProseForBlockInsertion(prose, atUTF16Offset: lineTwoStart + 3)
        XCTAssertEqual(midLineTwo.before, "Line one\nLine two")
        XCTAssertEqual(midLineTwo.after, "Line three")

        // Inside a fenced code block -> never breaks the code block in half
        let withCode = "Intro\n```swift\nlet a = 1\nlet b = 2\n```\nOutro"
        let insideCode = (withCode as NSString).range(of: "let a").location + 2
        let splitCode = SegmentedDocumentCodec.splitProseForBlockInsertion(withCode, atUTF16Offset: insideCode)
        XCTAssertEqual(splitCode.before, "Intro\n```swift\nlet a = 1\nlet b = 2\n```")
        XCTAssertEqual(splitCode.after, "Outro")
    }

    @MainActor
    func testInsertImagesSplittingProseAndAtBlockIndexPersistsAtTargetPositions() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("spiti-insert-images-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try WorkspaceStore(rootDirectory: dir)
        let notePath = "projects/spiti/dnd-test.md"
        let initialBody = "# DnD Test\n\nFirst paragraph\nSecond paragraph\n"
        store.edit(notePath, text: initialBody)

        let session = SegmentedEditorSession()
        session.store = store
        session.path = notePath
        session.allowsEditing = true
        session.persistDebounceNanoseconds = 0
        var persisted = initialBody
        session.onEdit = { _, updated in
            persisted = updated
            store.edit(notePath, text: updated)
            return true
        }
        session.loadFromBody(initialBody)

        guard case .prose(let proseID, _) = session.parsed.blocks.first else {
            return XCTFail("Expected initial prose block")
        }

        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 24, height: 24))
        let img1 = renderer.image { ctx in
            UIColor.systemBlue.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 24, height: 24))
        }
        let img2 = renderer.image { ctx in
            UIColor.systemGreen.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 24, height: 24))
        }

        let img1File = dir.appendingPathComponent("img1.jpg")
        let img2File = dir.appendingPathComponent("img2.jpg")
        try XCTUnwrap(WorkspaceMedia.prepareJPEGData(from: img1)).write(to: img1File)
        try XCTUnwrap(WorkspaceMedia.prepareJPEGData(from: img2)).write(to: img2File)

        // 1. Insert by splitting prose between First and Second paragraph.
        session.insertAttachments(
            WorkspaceMedia.AttachmentExtractionResult(
                attachments: [WorkspaceMedia.StagedAttachment(fileURL: img1File, originalFilename: "img1.jpg", isTemporary: false)],
                rejectedMarkdownOrDirectory: false
            ),
            at: .splittingProse(blockID: proseID, before: "First paragraph", after: "Second paragraph")
        )
        XCTAssertEqual(session.parsed.blocks.count, 3)
        if case .prose(_, let firstText) = session.parsed.blocks[0],
           case .attachment(_, _, let midTarget) = session.parsed.blocks[1],
           case .prose(_, let secondText) = session.parsed.blocks[2] {
            XCTAssertEqual(firstText, "First paragraph")
            XCTAssertEqual(secondText, "Second paragraph")
            XCTAssertNotNil(store.image(for: midTarget, relativeTo: notePath))
        } else {
            XCTFail("Expected [prose, attachment, prose] after splitting prose, got: \(session.parsed.blocks)")
        }

        // 2. Insert at block index 0 (e.g. dropped at top of document).
        session.insertAttachments(
            WorkspaceMedia.AttachmentExtractionResult(
                attachments: [WorkspaceMedia.StagedAttachment(fileURL: img2File, originalFilename: "img2.jpg", isTemporary: false)],
                rejectedMarkdownOrDirectory: false
            ),
            at: .atBlockIndex(0)
        )
        XCTAssertEqual(session.parsed.blocks.count, 4)
        if case .attachment(_, _, let topTarget) = session.parsed.blocks[0] {
            XCTAssertNotNil(store.image(for: topTarget, relativeTo: notePath))
        } else {
            XCTFail("Expected attachment at block index 0")
        }
        XCTAssertTrue(persisted.contains("![Photo](dnd-test/img1.jpg)"))
        XCTAssertTrue(persisted.contains("![Photo](dnd-test/img2.jpg)"))
    }

    func testCanAcceptImageDropFiltersPlainText() {
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 10, height: 10))
        let image = renderer.image { ctx in
            UIColor.red.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 10, height: 10))
        }
        let imageProvider = NSItemProvider(object: image)
        let textProvider = NSItemProvider(object: "checklist-item-id" as NSString)

        XCTAssertTrue(WorkspaceMedia.canAcceptAttachmentDrop([imageProvider]))
        XCTAssertFalse(WorkspaceMedia.canAcceptAttachmentDrop([textProvider]))
    }

    @MainActor
    func testBackspaceAfterImageSelectsThenDeletesAndUndoRestoresImageAndSelection() throws {
        let session = SegmentedEditorSession()
        session.persistDebounceNanoseconds = 0
        var persisted = "# Xmas gifts\n\nBefore\n\n![Photo](assets/gift.jpg)\n\nAfter\n"
        session.onEdit = { _, updated in
            persisted = updated
            return true
        }
        session.loadFromBody(persisted, preserveBlockIDs: false)
        XCTAssertEqual(session.parsed.blocks.count, 3)

        let imageID = session.parsed.blocks[1].id
        let afterID = session.parsed.blocks[2].id
        session.focusProseBlock(afterID, at: 0)

        // First Backspace selects the image without deleting it.
        XCTAssertTrue(session.handleProseBackspaceAtStart(blockID: afterID))
        XCTAssertEqual(session.selectedBlockID, imageID)
        XCTAssertEqual(session.parsed.blocks.count, 3)
        XCTAssertTrue(persisted.contains("![Photo](assets/gift.jpg)"))

        // Second Backspace deletes the selected image.
        XCTAssertTrue(session.handleResponderDeleteBackward())
        XCTAssertNil(session.selectedBlockID)
        XCTAssertFalse(persisted.contains("![Photo](assets/gift.jpg)"))
        XCTAssertTrue(session.undoManager.canUndo)

        // Undo brings back the image AND restores selection on it.
        session.undo()
        XCTAssertTrue(persisted.contains("![Photo](assets/gift.jpg)"))
        XCTAssertEqual(session.parsed.blocks.count, 3)
        XCTAssertEqual(session.selectedBlockID, session.parsed.blocks[1].id)

        // Redo removes it again.
        XCTAssertTrue(session.undoManager.canRedo)
        session.redo()
        XCTAssertFalse(persisted.contains("![Photo](assets/gift.jpg)"))
    }

    @MainActor
    func testForwardDeleteAtEndOfProseBeforeImageSelectsThenDeletesAndUndoRestores() {
        let session = SegmentedEditorSession()
        session.persistDebounceNanoseconds = 0
        var persisted = "# Xmas gifts\n\nLa increible historia\n\n![Photo](assets/gift.jpg)\n"
        session.onEdit = { _, updated in
            persisted = updated
            return true
        }
        session.loadFromBody(persisted, preserveBlockIDs: false)
        XCTAssertEqual(session.parsed.blocks.count, 2)

        let beforeID = session.parsed.blocks[0].id
        let imageID = session.parsed.blocks[1].id
        session.focusProseBlock(beforeID, at: "La increible historia".utf16.count)

        // First Forward Delete selects the image.
        XCTAssertTrue(session.handleProseForwardDeleteAtEnd(blockID: beforeID))
        XCTAssertEqual(session.selectedBlockID, imageID)
        XCTAssertTrue(persisted.contains("![Photo](assets/gift.jpg)"))

        // Second Delete removes it.
        XCTAssertTrue(session.handleResponderDeleteForward())
        XCTAssertFalse(persisted.contains("![Photo](assets/gift.jpg)"))

        // Undo restores it.
        session.undo()
        XCTAssertTrue(persisted.contains("![Photo](assets/gift.jpg)"))
        XCTAssertEqual(session.parsed.blocks.count, 2)
        XCTAssertEqual(session.selectedBlockID, session.parsed.blocks[1].id)
    }

    @MainActor
    func testUndoAfterRemoteSyncEditPreservesRemoteTextWhileRestoringDeletedImage() {
        let session = SegmentedEditorSession()
        session.persistDebounceNanoseconds = 0
        var persisted = "# Gifts\n\nTop\n\n![Photo](assets/gift.jpg)\n\nBottom\n"
        session.onEdit = { _, updated in
            persisted = updated
            return true
        }
        session.loadFromBody(persisted, preserveBlockIDs: false)
        let imageID = session.parsed.blocks[1].id

        session.selectAtomicBlock(imageID)
        XCTAssertTrue(session.handleResponderDeleteBackward())
        XCTAssertFalse(persisted.contains("![Photo](assets/gift.jpg)"))

        // Simulate remote collaborator appending text at the bottom of the note.
        let remoteBody = persisted + "\nRemote collaborator note\n"
        persisted = remoteBody
        session.loadFromBody(remoteBody, preserveBlockIDs: true)

        // Undo must restore the deleted image WITHOUT wiping the remote collaborator's paragraph.
        XCTAssertTrue(session.undoManager.canUndo)
        session.undo()
        XCTAssertTrue(persisted.contains("![Photo](assets/gift.jpg)"))
        XCTAssertTrue(persisted.contains("Remote collaborator note"))
    }

    @MainActor
    func testConsecutiveImagesDeleteDoesNotArmAdjacentImageAndNoteSwitchClearsUndo() {
        let session = SegmentedEditorSession()
        session.persistDebounceNanoseconds = 0
        var persisted = "# Gallery\n\n![One](assets/1.jpg)\n\n![Two](assets/2.jpg)\n"
        session.onEdit = { _, updated in
            persisted = updated
            return true
        }
        session.loadFromBody(persisted, preserveBlockIDs: false)
        XCTAssertEqual(session.parsed.blocks.count, 3)

        let secondImageID = session.parsed.blocks[2].id
        session.selectAtomicBlock(secondImageID)
        XCTAssertTrue(session.handleResponderDeleteBackward())
        // Deleting the second image must NOT immediately select the first image.
        XCTAssertNil(session.selectedBlockID)
        XCTAssertTrue(session.undoManager.canUndo)

        // Switching to another note clears the undo stack so Cmd+Z cannot leak across notes.
        session.loadFromBody("# Another Note\n\nHello\n", preserveBlockIDs: false)
        XCTAssertFalse(session.undoManager.canUndo)
    }

    @MainActor
    func testEditingLinkedAndPlainProseDoesNotRebuildIndex() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("spiti-body-links-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try WorkspaceStore(rootDirectory: dir)
        store.edit("home.md", text: "# Home\n\nSee [Alpha](alpha.md).\n\n- [ ] Keep task\n\nTail prose.\n")
        store.edit("alpha.md", text: "# Alpha\n")
        store.edit("beta.md", text: "# Beta\n")
        store.edit("notes/gamma.md", text: "# Gamma\n")

        let session = SegmentedEditorSession()
        session.store = store
        session.path = "home.md"
        session.allowsEditing = true
        session.persistDebounceNanoseconds = 0
        session.onEdit = { _, updated in
            store.edit("home.md", text: updated)
            return true
        }
        session.loadFromBody(store.text(for: "home.md"), preserveBlockIDs: false)

        let baseIndexBuilds = store.indexBuildCount
        let basePageBuilds = store.indexPageBuildCount

        guard case .prose(let tailID, let tailText) = session.parsed.blocks.last else {
            return XCTFail("Expected tail prose block")
        }
        session.focusProseBlock(tailID)
        session.updateProse(blockID: tailID, text: tailText + " Added plain prose.")
        session.updateProse(blockID: tailID, text: tailText + " Added plain prose with #tag and @Alice.")
        XCTAssertEqual(store.indexBuildCount, baseIndexBuilds)
        XCTAssertEqual(store.indexPageBuildCount, basePageBuilds)

        guard case .prose(let topID, let topText) = session.parsed.blocks.first else {
            return XCTFail("Expected leading prose block")
        }
        session.focusProseBlock(topID)
        session.updateProse(blockID: topID, text: topText + " Added [Beta](beta.md) and [[notes/gamma]].")

        guard case .prose(let tailID2, let tailText2) = session.parsed.blocks.last else {
            return XCTFail("Expected tail prose block")
        }
        session.focusProseBlock(tailID2)
        session.updateProse(blockID: tailID2, text: tailText2 + " More trailing words without delimiters.")

        session.undo()

        session.undo()

        guard case .prose(let topID2, let topText2) = session.parsed.blocks.first else {
            return XCTFail("Expected leading prose block")
        }
        session.focusProseBlock(topID2)
        session.updateProse(blockID: topID2, text: topText2 + " [Fixed](missng)")
        session.updateProse(blockID: topID2, text: topText2 + " [Fixed](beta)")

        XCTAssertEqual(store.indexBuildCount, baseIndexBuilds)
        XCTAssertEqual(store.indexPageBuildCount, basePageBuilds)
    }

    @MainActor
    func testOpeningNoteWithUnlinkedChildrenDoesNotMutateMarkdownAndDoesNotRenderAutomaticRows() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("spiti-passive-footer-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try WorkspaceStore(rootDirectory: dir)
        let sync = WorkspaceSyncCoordinator(store: store, sharingEnabled: false)
        let originalReadme = "# Projects\n\nLinked: [Alpha](alpha.md).\n"
        store.edit("projects.md", text: originalReadme)
        store.edit("projects/alpha.md", text: "# Alpha\n")
        store.edit("projects/beta.md", text: "---\nshort-description: Unlinked active child\n---\n# Beta\n")
        store.edit("projects/archived.md", text: "---\narchived: true\n---\n# Old Child\n")
        store.edit("projects/secret.md", text: "# Secret\n")
        let secretTarget = LayeredSettingsResolver.target(forNotePath: "projects/secret.md", title: "Secret", in: store.pathCatalog)
        try sync.setSharedPathHidden(true, for: secretTarget)

        var saveCount = 0
        store.didSave = { saveCount += 1 }
        let baseIndexBuilds = store.indexBuildCount
        let basePageBuilds = store.indexPageBuildCount

        let screen = NavigationStack {
            WorkspaceDocumentScreen(
                path: "projects.md",
                autoFocus: false,
                store: store,
                sync: sync,
                onNavigate: { _ in },
                onNavigateBack: {},
                onJumpToHierarchy: { _ in },
                onOpenTagSearch: { _ in }
            )
        }

        func pump(_ host: UIViewController) {
            for _ in 0..<6 {
                RunLoop.main.run(until: Date().addingTimeInterval(0.05))
                host.view.setNeedsLayout()
                host.view.layoutIfNeeded()
            }
        }

        func collectCells(in root: UIView) -> [LinkListDisplayCell] {
            var result: [LinkListDisplayCell] = []
            if let cell = root as? LinkListDisplayCell {
                result.append(cell)
            }
            for child in root.subviews {
                result.append(contentsOf: collectCells(in: child))
            }
            return result
        }

        let host = UIHostingController(rootView: screen)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 640, height: 800))
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.frame = window.bounds
        pump(host)

        // 1. Opening projects.md must NEVER silently mutate Markdown or call store.edit/didSave.
        XCTAssertEqual(saveCount, 0)
        XCTAssertEqual(store.text(for: "projects.md"), originalReadme)
        XCTAssertFalse(store.text(for: "projects.md").contains("beta.md"))
        XCTAssertEqual(store.indexBuildCount, baseIndexBuilds)
        XCTAssertEqual(store.indexPageBuildCount, basePageBuilds)

        let rowIDs = collectCells(in: host.view).compactMap(\.accessibilityIdentifier)
        XCTAssertFalse(rowIDs.contains(where: { $0.hasPrefix("unlinked-child-row-") }))

        window.isHidden = true
    }

    // MARK: - Link-List Prose Typing & Persistence Stability Probes

    private func findFirstSubview<T: UIView>(of type: T.Type, in root: UIView) -> T? {
        if let match = root as? T { return match }
        for subview in root.subviews {
            if let found = findFirstSubview(of: type, in: subview) { return found }
        }
        return nil
    }

    private func findSubview(withAccessibilityID id: String, in root: UIView) -> UIView? {
        if root.accessibilityIdentifier == id { return root }
        for subview in root.subviews {
            if let found = findSubview(withAccessibilityID: id, in: subview) { return found }
        }
        return nil
    }

    private func pumpLayout(_ host: UIViewController, iterations: Int = 5, step: TimeInterval = 0.05) {
        for _ in 0..<iterations {
            RunLoop.main.run(until: Date().addingTimeInterval(step))
            host.view.setNeedsLayout()
            host.view.layoutIfNeeded()
        }
    }

    @MainActor
    func testProseTypingWithDebouncedSavesPreservesLinkListAndMeasuresIndexRebuilds() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("spiti-linklist-prose-probe-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try WorkspaceStore(rootDirectory: dir)
        let sync = WorkspaceSyncCoordinator(store: store, sharingEnabled: false)

        for idx in 0..<4 {
            store.edit("hub/linked-\(idx).md", text: """
            ---
            icon: "📌"
            status: in-progress
            short-description: Linked project \(idx) summary
            ---
            # Linked \(idx)
            """)
        }
        for idx in 0..<2 {
            store.edit("hub/unlinked-\(idx).md", text: """
            ---
            short-description: Unlinked child \(idx)
            ---
            # Unlinked \(idx)
            """)
        }
        store.edit("projects.md", text: "# Projects\n")
        for idx in 0..<60 {
            store.edit("projects/note-\(idx).md", text: "# Project Note \(idx)\n\nSynthetic note \(idx) in #projects.\n")
        }

        let trailingSections = (0..<45).map { idx in
            """
            ## Section \(idx)

            Notes for **item \(idx)** with [Ref \(idx)](projects/note-\(idx).md) and #tag\(idx % 5) in prose.
            """
        }.joined(separator: "\n\n")

        let initialHub = """
        # Hub

        Intro prose line for typing.

        - [[hub/linked-0.md|Linked 0]]
        - [[hub/linked-1.md|Linked 1]]
        - [[hub/linked-2.md|Linked 2]]
        - [[hub/linked-3.md|Linked 3]]
        - [Apple HIG](https://developer.apple.com/design/human-interface-guidelines/)

        \(trailingSections)
        """
        store.edit("hub.md", text: initialHub)

        let screen = NavigationStack {
            WorkspaceDocumentScreen(
                path: "hub.md",
                autoFocus: false,
                showsBackButton: false,
                store: store,
                sync: sync,
                onNavigate: { _ in },
                onNavigateBack: {},
                onJumpToHierarchy: { _ in },
                onOpenTagSearch: { _ in }
            )
        }

        let host = UIHostingController(rootView: screen)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 760, height: 1000))
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.frame = window.bounds
        pumpLayout(host, iterations: 6)
        defer { window.isHidden = true }

        // Warm index before typing burst so lazy initial access is excluded from burst count.
        _ = store.index

        let proseTV = try XCTUnwrap(findFirstSubview(of: MarkdownInputTextView.self, in: host.view))
        let cvBefore = try XCTUnwrap(findFirstSubview(of: SelfSizingLinkListCollectionView.self, in: host.view))
        XCTAssertGreaterThanOrEqual(cvBefore.numberOfItems(inSection: 0), 5)

        let cvID = ObjectIdentifier(cvBefore)
        let makeBefore = SelfSizingLinkListCollectionView.makeUIViewCount
        let dismantleBefore = SelfSizingLinkListCollectionView.dismantleUIViewCount
        let indexBuildsBefore = WorkspaceIndex.PageCache.buildCount

        XCTAssertTrue(proseTV.becomeFirstResponder())
        pumpLayout(host, iterations: 2, step: 0.02)

        let markerRange = (proseTV.text as NSString).range(of: "Intro prose line for typing.")
        XCTAssertNotEqual(markerRange.location, NSNotFound)
        proseTV.selectedRange = NSRange(location: NSMaxRange(markerRange), length: 0)

        let bursts = [" alpha01", " bravo02", " charlie"]
        var keySamplesMs: [Double] = []
        for burst in bursts {
            for ch in burst {
                let s = String(ch)
                let t0 = CFAbsoluteTimeGetCurrent()
                let allow = proseTV.delegate?.textView?(proseTV, shouldChangeTextIn: proseTV.selectedRange, replacementText: s) ?? true
                if allow {
                    proseTV.insertText(s)
                }
                keySamplesMs.append((CFAbsoluteTimeGetCurrent() - t0) * 1000.0)
            }
            // Wait past SegmentedEditorSession's 350ms persist debounce so each burst commits to WorkspaceStore.
            RunLoop.main.run(until: Date().addingTimeInterval(0.45))
            pumpLayout(host, iterations: 2, step: 0.03)
        }

        let persisted = store.text(for: "hub.md")
        XCTAssertTrue(persisted.contains("Intro prose line for typing. alpha01 bravo02 charlie"), "Expected persisted prose edits, got: \(persisted.prefix(300))")

        let cvAfter = try XCTUnwrap(findFirstSubview(of: SelfSizingLinkListCollectionView.self, in: host.view))
        let makeDelta = SelfSizingLinkListCollectionView.makeUIViewCount - makeBefore
        let dismantleDelta = SelfSizingLinkListCollectionView.dismantleUIViewCount - dismantleBefore
        let indexRebuildCount = WorkspaceIndex.PageCache.buildCount - indexBuildsBefore

        XCTAssertEqual(ObjectIdentifier(cvAfter), cvID, "Prose typing and debounced saves must not recreate SelfSizingLinkListCollectionView")
        XCTAssertEqual(makeDelta, 0, "Expected 0 SelfSizingLinkListCollectionView makeUIView calls during prose typing + debounced saves")
        XCTAssertEqual(dismantleDelta, 0, "Expected 0 SelfSizingLinkListCollectionView dismantleUIView calls during prose typing + debounced saves")

        let sortedKeys = keySamplesMs.sorted()
        let keyMedianMs = sortedKeys[sortedKeys.count / 2]
        print(String(
            format: "PERF_BENCHMARK_LINKLIST_PROSE_TYPING: keys=%d persists=%d cv_make_delta=%d cv_dismantle_delta=%d index_rebuilds=%d key_med=%.4fms",
            keySamplesMs.count,
            bursts.count,
            makeDelta,
            dismantleDelta,
            indexRebuildCount,
            keyMedianMs
        ))
    }

    @MainActor
    func testLinkListInlineEditFirstResponderSurvivesPersist() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("spiti-linklist-first-responder-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try WorkspaceStore(rootDirectory: dir)
        store.edit("alpha.md", text: "---\nshort-description: Alpha summary\n---\n# Alpha\n")
        store.edit("beta.md", text: "---\nshort-description: Beta summary\n---\n# Beta\n")
        let initialHub = """
        # Hub

        Intro paragraph.

        - [[alpha|Alpha]]
        - [[beta|Beta]]
        """
        store.edit("hub.md", text: initialHub)

        final class EditorDriver: ObservableObject {
            @Published var body: String
            @Published var insertToken: Int = 0
            @Published var insertText: String?

            init(body: String) {
                self.body = body
            }
        }

        struct EditorHostView: View {
            let store: WorkspaceStore
            @ObservedObject var driver: EditorDriver

            var body: some View {
                SegmentedNoteEditor(
                    store: store,
                    path: "hub.md",
                    bodyText: driver.body,
                    allowsEditing: true,
                    autoFocus: false,
                    focusTitleTrigger: 0,
                    focusEditorTrigger: 0,
                    liveMarkers: [],
                    liveHighlights: [],
                    pendingInsertToken: driver.insertToken,
                    pendingInsertText: driver.insertText,
                    showsProperties: false,
                    canShowProperties: false,
                    propertiesSource: "",
                    workspacePropertyKeys: [],
                    roster: nil,
                    isContact: false,
                    pageIcon: nil,
                    showsDocumentTitle: true,
                    onTapIcon: {},
                    onShowProperties: {},
                    onHideProperties: {},
                    onPropertyChange: { _ in },
                    imageProvider: { _ in nil },
                    onEdit: { _, updated, _ in
                        driver.body = updated
                        store.edit("hub.md", text: updated)
                        return true
                    },
                    onOpenLinkedTarget: { _, _ in },
                    onOpenCreatedPage: { _ in },
                    onOpenPendingSubNote: { _ in },
                    onOpenTag: { _ in },
                    onOpenLightbox: { _ in },
                    onTapAttachmentFile: { _ in },
                    onAttach: { _ in },
                    onDismissKeyboard: {},
                    onFocusChange: { _ in },
                    onSelectionChange: { _ in }
                )
            }
        }

        let driver = EditorDriver(body: initialHub)
        let host = UIHostingController(rootView: EditorHostView(store: store, driver: driver))
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 760, height: 800))
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.frame = window.bounds
        pumpLayout(host, iterations: 6)
        defer { window.isHidden = true }

        // Focus prose first so tapping a link-list row enters inline edit mode.
        let proseTV = try XCTUnwrap(findFirstSubview(of: MarkdownInputTextView.self, in: host.view))
        XCTAssertTrue(proseTV.becomeFirstResponder())
        pumpLayout(host, iterations: 3)

        let cv = try XCTUnwrap(findFirstSubview(of: SelfSizingLinkListCollectionView.self, in: host.view))
        cv.delegate?.collectionView?(cv, didSelectItemAt: IndexPath(item: 0, section: 0))
        pumpLayout(host, iterations: 6)

        let titleField = try XCTUnwrap(findSubview(withAccessibilityID: "link-list-edit-title", in: cv) as? UITextField)
        XCTAssertEqual(String(describing: type(of: titleField)), "LinkListUITextField")
        XCTAssertTrue(titleField.isFirstResponder, "Inline-edit LinkListUITextField must become first responder")

        titleField.text = "Alpha Edited"
        titleField.sendActions(for: .editingChanged)
        pumpLayout(host, iterations: 2)

        let cvID = ObjectIdentifier(cv)
        let tfID = ObjectIdentifier(titleField)
        let makeBefore = SelfSizingLinkListCollectionView.makeUIViewCount
        let dismantleBefore = SelfSizingLinkListCollectionView.dismantleUIViewCount

        // 1. Trigger document-level persist() while LinkListUITextField is first responder.
        driver.insertText = "Persisted trailing prose."
        driver.insertToken += 1
        pumpLayout(host, iterations: 5)

        // 2. Also mutate a sibling linked note to bump store.linkMetadataTick and store.revisionTick.
        store.edit("beta.md", text: "---\nshort-description: Beta updated\n---\n# Beta\n")
        pumpLayout(host, iterations: 5)

        XCTAssertTrue(store.text(for: "hub.md").contains("Persisted trailing prose."))
        XCTAssertEqual(SelfSizingLinkListCollectionView.makeUIViewCount - makeBefore, 0)
        XCTAssertEqual(SelfSizingLinkListCollectionView.dismantleUIViewCount - dismantleBefore, 0)
        let cvAfterPersist = try XCTUnwrap(findFirstSubview(of: SelfSizingLinkListCollectionView.self, in: host.view))
        XCTAssertEqual(ObjectIdentifier(cvAfterPersist), cvID)

        let titleFieldAfterPersist = try XCTUnwrap(findSubview(withAccessibilityID: "link-list-edit-title", in: cvAfterPersist) as? UITextField)
        XCTAssertEqual(ObjectIdentifier(titleFieldAfterPersist), tfID)
        XCTAssertTrue(titleFieldAfterPersist.isFirstResponder, "Inline-edit LinkListUITextField.isFirstResponder must survive persist()")
        XCTAssertEqual(titleFieldAfterPersist.text, "Alpha Edited")

        // 3. Advance through row 1 into inline-add LinkListUITextField and verify Return persist(keepComposing: true) keeps first responder.
        _ = titleFieldAfterPersist.delegate?.textFieldShouldReturn?(titleFieldAfterPersist)
        pumpLayout(host, iterations: 5)
        let row1TitleField = try XCTUnwrap(findSubview(withAccessibilityID: "link-list-edit-title", in: cvAfterPersist) as? UITextField)
        XCTAssertTrue(row1TitleField.isFirstResponder)

        _ = row1TitleField.delegate?.textFieldShouldReturn?(row1TitleField)
        pumpLayout(host, iterations: 5)
        let inlineInput = try XCTUnwrap(findSubview(withAccessibilityID: "link-list-inline-input", in: host.view) as? UITextField)
        XCTAssertEqual(String(describing: type(of: inlineInput)), "LinkListUITextField")
        XCTAssertTrue(inlineInput.isFirstResponder)

        inlineInput.text = "Gamma"
        inlineInput.sendActions(for: .editingChanged)
        pumpLayout(host, iterations: 2)
        _ = inlineInput.delegate?.textFieldShouldReturn?(inlineInput)
        pumpLayout(host, iterations: 5)

        XCTAssertTrue(store.text(for: "hub.md").contains("hub/gamma.md"), "Expected inline-add persist to save hub/gamma.md link, got: \(store.text(for: "hub.md"))")
        XCTAssertTrue(store.text(for: "hub/gamma.md").contains("# Gamma"), "Expected created child note for Gamma")
        XCTAssertEqual(SelfSizingLinkListCollectionView.makeUIViewCount - makeBefore, 0)
        XCTAssertEqual(SelfSizingLinkListCollectionView.dismantleUIViewCount - dismantleBefore, 0)
        let inlineInputAfterAdd = try XCTUnwrap(findSubview(withAccessibilityID: "link-list-inline-input", in: host.view) as? UITextField)
        XCTAssertTrue(inlineInputAfterAdd.isFirstResponder, "Inline-add LinkListUITextField.isFirstResponder must survive addLinkListItem persist()")
    }

    #if DEBUG && (targetEnvironment(simulator) || targetEnvironment(macCatalyst))
    @MainActor
    func testTypingPerfLinklistReviewFixtureSeedsProseLinkListAndUnlinkedChildren() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("spiti-typing-perf-linklist-fixture-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try await SpitiReviewFixtures.makeReviewStore(
            scenario: .typingPerfLinklist,
            folder: nil,
            location: .workspace(UUID()),
            storageDirectory: dir,
            profileStore: UserProfileStore(storageDirectory: dir)
        )
        XCTAssertEqual(UIReviewScenario(rawValue: "typing-perf-linklist"), .typingPerfLinklist)
        XCTAssertEqual(store.resolvedStartPageStoragePath, "home.md")
        XCTAssertGreaterThanOrEqual(store.paths.count, 219)

        let rootText = store.text(for: "home.md")
        let doc = NoteDocument(rootText)
        XCTAssertGreaterThanOrEqual(doc.body.utf16.count, 8000)

        let parsed = SegmentedDocumentCodec.parse(doc.body)
        XCTAssertEqual(parsed.blocks.count, 3)
        if case .linkList(_, let items) = parsed.blocks[1] {
            XCTAssertEqual(items.count, 12)
        } else {
            XCTFail("Expected populated .linkList block at index 1, got \(parsed.blocks)")
        }

        let unlinked = store.index.directoryCards(
            forDocumentPath: "home.md",
            excludingLinkedInBody: doc.body
        )
        XCTAssertEqual(unlinked.count, 8)
    }
    #endif

    @MainActor
    func testInterrogateTableSectionUpdatesCallbacksWhenParentStateChanges() throws {
        let table = SegmentedTable(
            alignments: [.left],
            header: ["Page"],
            rows: [["[[Alpha]]"]]
        )

        // Verify live UI updates: warm generation 1, evict MarkdownInlineCellCache (>512 entries),
        // then update parent generation to 2 without changing workspaceRevisionTick; callbacks must update.
        final class Driver: ObservableObject {
            @Published var activeGeneration = 1
            @Published var evictBatch = 0
            @Published var showCacheProbe = false
        }
        struct Host: View {
            @ObservedObject var driver: Driver
            let table: SegmentedTable
            let onResolve: (Int) -> Void

            var body: some View {
                let gen = driver.activeGeneration
                SegmentedTableSection(
                    table: table,
                    appearance: .default,
                    accentColor: .blue,
                    roster: nil,
                    workspaceRevisionTick: 0,
                    allowsEditing: true,
                    resolveLinkPresentation: { _ in
                        onResolve(gen)
                        return nil
                    },
                    onOpenLink: { _ in },
                    onOpenTag: { _ in },
                    onUpdate: { _, _ in },
                    onDelete: {},
                    onFocusChange: { _ in }
                )
            }
        }
        struct EvictWrapper: View {
            let batch: Int
            var body: some View {
                if batch > 0 {
                    let evictionTable = SegmentedTable(
                        alignments: [.left],
                        header: ["Evict"],
                        rows: (0..<520).map { ["[[Evict-\(batch)-\($0)]]"] }
                    )
                    SegmentedTableSection(
                        table: evictionTable,
                        appearance: .default,
                        accentColor: .blue,
                        roster: nil,
                        workspaceRevisionTick: 0,
                        allowsEditing: false,
                        resolveLinkPresentation: { _ in nil },
                        onOpenLink: { _ in },
                        onOpenTag: { _ in },
                        onUpdate: { _, _ in },
                        onDelete: {},
                        onFocusChange: { _ in }
                    )
                }
            }
        }
        struct Container: View {
            @ObservedObject var driver: Driver
            let table: SegmentedTable
            let onResolve: (Int) -> Void
            let onProbeResolve: () -> Void
            var body: some View {
                VStack {
                    Host(driver: driver, table: table, onResolve: onResolve)
                    EvictWrapper(batch: driver.evictBatch)
                    if driver.showCacheProbe {
                        SegmentedTableSection(
                            table: table,
                            appearance: .default,
                            accentColor: .blue,
                            roster: nil,
                            workspaceRevisionTick: 0,
                            allowsEditing: false,
                            resolveLinkPresentation: { _ in
                                onProbeResolve()
                                return nil
                            },
                            onOpenLink: { _ in },
                            onOpenTag: { _ in },
                            onUpdate: { _, _ in },
                            onDelete: {},
                            onFocusChange: { _ in }
                        )
                    }
                }
            }
        }

        let driver = Driver()
        var resolveGenerations: [Int] = []
        var probeHits = 0
        let host = UIHostingController(rootView: Container(
            driver: driver,
            table: table,
            onResolve: { gen in resolveGenerations.append(gen) },
            onProbeResolve: { probeHits += 1 }
        ))
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 600, height: 800))
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true }

        func pump(_ target: UIViewController, count: Int = 4) {
            for _ in 0..<count {
                target.view.setNeedsLayout()
                target.view.layoutIfNeeded()
                RunLoop.main.run(until: Date().addingTimeInterval(0.03))
            }
        }
        pump(host)

        // Evict MarkdownInlineCellCache inside the same window without touching activeGeneration.
        driver.evictBatch = 1
        pump(host)

        // Now bump parent callback generation without changing table/tick/appearance/allowsEditing/roster.
        driver.activeGeneration = 2
        pump(host)

        XCTAssertTrue(
            resolveGenerations.contains(2),
            "Expected SegmentedTableSection to update callbacks to generation 2 after parent state update (observed \(resolveGenerations))"
        )
    }

    func testChecklistInlineMarkdownRoundTripAndNonChildEditsAvoidDoubleWrapping() throws {
        let cases: [String] = [
            "- [ ] Plain task",
            "- [ ] [Title](/projects/mosaico/audit/foo) — P0",
            "- [ ] Check [Alpha](alpha.md) and [Beta](https://example.com) today",
            "- [x] [Docs](https://example.com)",
            "  - [ ] [[target|Custom Alias]]",
            "- [ ] [[target]]",
            "- [ ] [notes/item.md]"
        ]

        for line in cases {
            let parsed = try XCTUnwrap(SegmentedDocumentCodec.parseChecklistLine(line), "Failed to parse: \(line)")
            XCTAssertEqual(parsed.toMarkdownLine(), line)
            let expectedInline = line
                .trimmingCharacters(in: .whitespaces)
                .dropFirst(6)
            XCTAssertEqual(parsed.toInlineMarkdown(), String(expectedInline))
        }

        let initialBody = """
        # Checklist

        - [ ] [Docs](https://example.com)
        - [ ] [[missing|Old Alias]]
        - [ ] [notes/missing.md]
        """
        var currentBody = initialBody
        let session = SegmentedEditorSession()
        session.onEdit = { _, updated in
            currentBody = updated
            return true
        }
        session.loadFromBody(initialBody)

        let blockIndex = 1
        guard case .checklist(_, let initialItems) = session.parsed.blocks[blockIndex] else {
            return XCTFail("Expected checklist block")
        }
        let externalID = initialItems[0].id
        let wikilinkID = initialItems[1].id
        let bareID = initialItems[2].id

        session.updateItemTitle(blockIndex: blockIndex, itemID: externalID, newTitle: "[Docs](https://example.com) — P0")
        session.updateItemTitle(blockIndex: blockIndex, itemID: wikilinkID, newTitle: "[[missing|New Alias]]")
        session.updateItemTitle(blockIndex: blockIndex, itemID: bareID, newTitle: "[Updated](https://example.org)")
        session.flushPendingPersist()

        guard case .checklist(_, let updatedItems) = session.parsed.blocks[blockIndex] else {
            return XCTFail("Expected checklist block after edit")
        }
        XCTAssertEqual(updatedItems[0].linkTarget, nil)
        XCTAssertEqual(updatedItems[0].toInlineMarkdown(), "[Docs](https://example.com) — P0")
        XCTAssertEqual(updatedItems[1].linkTarget, "missing")
        XCTAssertEqual(updatedItems[1].wikilinkAlias, "New Alias")
        XCTAssertTrue(updatedItems[1].usesWikilink)
        XCTAssertEqual(updatedItems[2].linkTarget, "https://example.org")
        XCTAssertFalse(updatedItems[2].usesWikilink)
        XCTAssertFalse(updatedItems[2].usesBareFileLink)
        XCTAssertEqual(updatedItems[2].title, "Updated")
        XCTAssertTrue(currentBody.contains("- [ ] [Docs](https://example.com) — P0"))
        XCTAssertTrue(currentBody.contains("- [ ] [[missing|New Alias]]"))
        XCTAssertTrue(currentBody.contains("- [ ] [Updated](https://example.org)"))
        XCTAssertFalse(currentBody.contains("[[Docs]("))
    }

    @MainActor
    func testMarkdownInlineTextCacheKeyDistinguishesVisualAndRoutingAxes() {
        let storeA = NSObject()
        let storeB = NSObject()
        let base = MarkdownInlineTextCache.Key(
            markdown: "[Spec](spec.md) #urgent",
            textStyleRaw: UIFont.TextStyle.body.rawValue,
            weightRaw: UIFont.Weight.regular.rawValue,
            isStrikethrough: false,
            bodyFont: AppearanceSettings.default.bodyFont.rawValue,
            fontSize: AppearanceSettings.default.fontSize.rawValue,
            accentRGBA: 0x0000_00FF,
            rosterMembers: [],
            linkMetadataTick: 1,
            storeID: ObjectIdentifier(storeA),
            sourcePath: "projects/a.md",
            hasTagHandler: false
        )

        let differentStyle = MarkdownInlineTextCache.Key(
            markdown: base.markdown,
            textStyleRaw: UIFont.TextStyle.subheadline.rawValue,
            weightRaw: base.weightRaw,
            isStrikethrough: base.isStrikethrough,
            bodyFont: base.bodyFont,
            fontSize: base.fontSize,
            accentRGBA: base.accentRGBA,
            rosterMembers: base.rosterMembers,
            linkMetadataTick: base.linkMetadataTick,
            storeID: base.storeID,
            sourcePath: base.sourcePath,
            hasTagHandler: base.hasTagHandler
        )
        let differentWeight = MarkdownInlineTextCache.Key(
            markdown: base.markdown,
            textStyleRaw: base.textStyleRaw,
            weightRaw: UIFont.Weight.bold.rawValue,
            isStrikethrough: base.isStrikethrough,
            bodyFont: base.bodyFont,
            fontSize: base.fontSize,
            accentRGBA: base.accentRGBA,
            rosterMembers: base.rosterMembers,
            linkMetadataTick: base.linkMetadataTick,
            storeID: base.storeID,
            sourcePath: base.sourcePath,
            hasTagHandler: base.hasTagHandler
        )
        let differentStrike = MarkdownInlineTextCache.Key(
            markdown: base.markdown,
            textStyleRaw: base.textStyleRaw,
            weightRaw: base.weightRaw,
            isStrikethrough: true,
            bodyFont: base.bodyFont,
            fontSize: base.fontSize,
            accentRGBA: base.accentRGBA,
            rosterMembers: base.rosterMembers,
            linkMetadataTick: base.linkMetadataTick,
            storeID: base.storeID,
            sourcePath: base.sourcePath,
            hasTagHandler: base.hasTagHandler
        )
        let differentSource = MarkdownInlineTextCache.Key(
            markdown: base.markdown,
            textStyleRaw: base.textStyleRaw,
            weightRaw: base.weightRaw,
            isStrikethrough: base.isStrikethrough,
            bodyFont: base.bodyFont,
            fontSize: base.fontSize,
            accentRGBA: base.accentRGBA,
            rosterMembers: base.rosterMembers,
            linkMetadataTick: base.linkMetadataTick,
            storeID: base.storeID,
            sourcePath: "projects/b.md",
            hasTagHandler: base.hasTagHandler
        )
        let differentTagHandler = MarkdownInlineTextCache.Key(
            markdown: base.markdown,
            textStyleRaw: base.textStyleRaw,
            weightRaw: base.weightRaw,
            isStrikethrough: base.isStrikethrough,
            bodyFont: base.bodyFont,
            fontSize: base.fontSize,
            accentRGBA: base.accentRGBA,
            rosterMembers: base.rosterMembers,
            linkMetadataTick: base.linkMetadataTick,
            storeID: base.storeID,
            sourcePath: base.sourcePath,
            hasTagHandler: true
        )
        let differentStore = MarkdownInlineTextCache.Key(
            markdown: base.markdown,
            textStyleRaw: base.textStyleRaw,
            weightRaw: base.weightRaw,
            isStrikethrough: base.isStrikethrough,
            bodyFont: base.bodyFont,
            fontSize: base.fontSize,
            accentRGBA: base.accentRGBA,
            rosterMembers: base.rosterMembers,
            linkMetadataTick: base.linkMetadataTick,
            storeID: ObjectIdentifier(storeB),
            sourcePath: base.sourcePath,
            hasTagHandler: base.hasTagHandler
        )

        let keys: Set<MarkdownInlineTextCache.Key> = [
            base, differentStyle, differentWeight, differentStrike, differentSource, differentTagHandler, differentStore
        ]
        XCTAssertEqual(keys.count, 7)
    }

    @MainActor
    func testRawInlineChecklistEditsNeverOverwriteTargetH1OrDoubleWrap() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SpitiRawInlineEditTests-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let store = try WorkspaceStore(rootDirectory: dir)
        store.edit("audit.md", text: "# Audit Target\n")
        store.edit("spec.md", text: "# Spec Target\n")
        store.edit("wiki.md", text: "# Wiki Target\n")
        store.edit("child.md", text: "# Child Target\n")
        let initialTasks = """
        # Tasks

        - [ ] [Audit](audit.md) — P0
        - [ ] Plain
        - [ ] [Self](tasks.md)
        - [ ] [Child](child.md)
        """
        store.edit("tasks.md", text: initialTasks + "\n")

        let session = SegmentedEditorSession()
        session.store = store
        session.path = "tasks.md"
        session.allowsEditing = true
        session.persistDebounceNanoseconds = 0
        session.onEdit = { _, updated in
            store.edit("tasks.md", text: updated)
            return true
        }
        session.loadFromBody(store.text(for: "tasks.md"))

        guard case .checklist(_, let items) = session.parsed.blocks[1] else {
            return XCTFail("Expected checklist block")
        }
        let auditID = items[0].id
        let plainID = items[1].id
        let selfID = items[2].id
        let childID = items[3].id

        // Focused raw-inline row temporarily shrinking to an exact link must not overwrite target H1
        session.activateChecklistFocus(itemID: auditID)
        session.updateItemTitle(blockIndex: 1, itemID: auditID, newTitle: "[Audit](audit.md) ")
        session.updateItemTitle(blockIndex: 1, itemID: auditID, newTitle: "[Audit](audit.md) — P1")
        session.dismissEditing()
        XCTAssertEqual(store.text(for: "audit.md"), "# Audit Target\n")
        XCTAssertTrue(store.text(for: "tasks.md").contains("- [ ] [Audit](audit.md) — P1"))
        XCTAssertFalse(store.text(for: "tasks.md").contains("[[Audit]("))

        // Headless keystrokes without activateChecklistFocus must also stay in raw inline mode
        session.updateItemTitle(blockIndex: 1, itemID: plainID, newTitle: "[Spec](spec.md)")
        session.updateItemTitle(blockIndex: 1, itemID: plainID, newTitle: "[Spec](spec.md) v")
        XCTAssertEqual(store.text(for: "spec.md"), "# Spec Target\n")
        XCTAssertTrue(store.text(for: "tasks.md").contains("- [ ] [Spec](spec.md) v"))

        // Wikilink typed inside the same raw-inline edit must not overwrite wiki.md H1
        session.updateItemTitle(blockIndex: 1, itemID: plainID, newTitle: "[[wiki]]")
        session.updateItemTitle(blockIndex: 1, itemID: plainID, newTitle: "[[wiki]] extra")
        XCTAssertEqual(store.text(for: "wiki.md"), "# Wiki Target\n")
        XCTAssertTrue(store.text(for: "tasks.md").contains("- [ ] [[wiki]] extra"))
        session.dismissEditing()

        // Self-link is never treated as a child note and must not overwrite parent H1 or double-wrap
        XCTAssertNil(session.resolvedChildPath(for: items[2]))
        session.activateChecklistFocus(itemID: selfID)
        session.updateItemTitle(blockIndex: 1, itemID: selfID, newTitle: "[Self](tasks.md) — P0")
        session.dismissEditing()
        XCTAssertTrue(store.text(for: "tasks.md").hasPrefix("# Tasks\n"))
        XCTAssertTrue(store.text(for: "tasks.md").contains("- [ ] [Self](tasks.md) — P0"))
        XCTAssertFalse(store.text(for: "tasks.md").contains("[[Self]("))

        // Legitimate resolved child-note rename still updates the child note's H1
        session.activateChecklistFocus(itemID: childID)
        session.updateItemTitle(blockIndex: 1, itemID: childID, newTitle: "Child Renamed")
        session.dismissEditing()
        XCTAssertTrue(store.text(for: "child.md").contains("# Child Renamed"))
    }

    #if DEBUG && (targetEnvironment(simulator) || targetEnvironment(macCatalyst))
    @MainActor
    func testFocusingAndDismissingExternalLinkWithMentionPreservesURLAndCreatesNoChildNote() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SpitiExternalMentionTests-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let store = try WorkspaceStore(rootDirectory: dir)
        let pabloID = UUID(uuidString: "11111111-1111-1111-1111-111111111111")!
        store.setReviewRoster(HouseholdRoster(
            currentMemberID: pabloID,
            members: [HouseholdMember(id: pabloID, name: "Pablo", detail: nil, active: true)]
        ))
        let initialTasks = "# Tasks\n\n- [ ] [Ask @Pablo about deploy](https://example.com/deploy)\n"
        store.edit("tasks.md", text: initialTasks)
        let pathsBefore = Set(store.paths)

        let session = SegmentedEditorSession()
        session.store = store
        session.path = "tasks.md"
        session.allowsEditing = true
        session.persistDebounceNanoseconds = 0
        session.onEdit = { _, updated in
            store.edit("tasks.md", text: updated)
            return true
        }
        session.loadFromBody(store.text(for: "tasks.md"))

        guard case .checklist(_, let items) = session.parsed.blocks[1] else {
            return XCTFail("Expected checklist block")
        }
        session.activateChecklistFocus(itemID: items[0].id)
        session.dismissEditing()

        XCTAssertEqual(Set(store.paths), pathsBefore)
        XCTAssertTrue(store.text(for: "tasks.md").contains("- [ ] [Ask @Pablo about deploy](https://example.com/deploy)"))
    }
    #endif

    func testChecklistRowContentMayContainInlineLinksDetectsEmailsAndDomains() {
        XCTAssertTrue(ChecklistRowContent.inlineMarkdown("Email alice@example.com").mayContainInlineLinks)
        XCTAssertTrue(ChecklistRowContent.inlineMarkdown("Visit example.com").mayContainInlineLinks)
        XCTAssertFalse(ChecklistRowContent.linkedNoteTitle("Visit example.com").mayContainInlineLinks)
        XCTAssertFalse(ChecklistRowContent.inlineMarkdown("Buy milk").mayContainInlineLinks)
    }

    func testMarkdownProseParserParseInlineNodesHandlesBlockPrefixesAndBalancedParenLinks() {
        let orderedNodes = MarkdownProseParser.parseInlineNodes("1. Review [Spec](spec.md)")
        XCTAssertTrue(orderedNodes.contains {
            if case .link(let target, let label, _, _, _) = $0 {
                return target == "spec.md" && label == "Spec"
            }
            return false
        }, "Expected clickable link inside ordered-list-prefixed inline line: \(orderedNodes)")

        let balancedNodes = MarkdownProseParser.parseInlineNodes("Review [Spec](docs/spec (v2).md) — P0")
        XCTAssertTrue(balancedNodes.contains {
            if case .link(let target, let label, _, _, _) = $0 {
                return target == "docs/spec (v2).md" && label == "Spec"
            }
            return false
        }, "Expected clickable link with balanced parens in spaced destination: \(balancedNodes)")
    }

    @MainActor
    func testSessionUndoManagerSealingPendingFlushAndRoundTrip() {
        let session = SegmentedEditorSession()
        session.allowsEditing = true
        session.persistDebounceNanoseconds = 350_000_000
        var savedBody = "# Note\n\nHello"
        var allowSave = true
        session.onEdit = { _, updated in
            guard allowSave else { return false }
            savedBody = updated
            return true
        }
        session.loadFromBody(savedBody, preserveBlockIDs: false)
        guard case .prose(let proseID, _) = session.parsed.blocks[0] else {
            return XCTFail("Expected prose block")
        }

        // External UIKit calls must not pollute or wipe SessionUndoManager.
        let rogueTarget = NSObject()
        session.undoManager.beginUndoGrouping()
        session.undoManager.registerUndo(withTarget: rogueTarget) { _ in }
        session.undoManager.endUndoGrouping()
        XCTAssertEqual(session.undoManager.groupingLevel, 0)
        XCTAssertFalse(session.undoManager.canUndo)

        // Debounced edit immediately enables canUndo and disables canRedo.
        session.focusProseBlock(proseID, at: 13)
        session.updateProse(blockID: proseID, text: "# Note\n\nHello world")
        XCTAssertTrue(session.undoManager.canUndo)
        XCTAssertFalse(session.undoManager.canRedo)

        // Failed flush must abort undo without discarding unflushed parsed text.
        allowSave = false
        session.undoManager.undo()
        if case .prose(_, let currentText) = session.parsed.blocks[0] {
            XCTAssertEqual(currentText, "# Note\n\nHello world")
        } else {
            XCTFail("Expected prose block")
        }

        // Direct undoManager.undo() (as Mac Catalyst Edit -> Undo invokes) flushes and undoes.
        allowSave = true
        session.undoManager.undo()
        XCTAssertEqual(savedBody, "# Note\n\nHello")
        XCTAssertEqual(session.undoManager.groupingLevel, 0)
        XCTAssertFalse(session.undoManager.canUndo)
        XCTAssertTrue(session.undoManager.canRedo)

        // Redo and undo again confirm full round-trip under sealed registration.
        session.undoManager.redo()
        XCTAssertEqual(savedBody, "# Note\n\nHello world")
        XCTAssertTrue(session.undoManager.canUndo)
        XCTAssertFalse(session.undoManager.canRedo)

        // External removeAllActions() must be ignored.
        session.undoManager.removeAllActions()
        XCTAssertTrue(session.undoManager.canUndo)

        session.undoManager.undo()
        XCTAssertEqual(savedBody, "# Note\n\nHello")
    }

    @MainActor
    func testCoalescedTypingBackspaceToOriginalDiscardsGhostGroup() {
        let session = SegmentedEditorSession()
        session.allowsEditing = true
        session.persistDebounceNanoseconds = 0
        var savedBody = "# Note\n\nHi"
        session.onEdit = { _, updated in
            savedBody = updated
            return true
        }
        session.loadFromBody(savedBody, preserveBlockIDs: false)
        guard case .prose(let proseID, _) = session.parsed.blocks[0] else {
            return XCTFail("Expected prose block")
        }

        // First structural edit: Hi -> Hello
        session.parsed.blocks[0] = .prose(id: proseID, text: "# Note\n\nHello")
        XCTAssertTrue(session.persist(scope: .document, undoActionName: "Edit", isStructural: true))
        XCTAssertEqual(savedBody, "# Note\n\nHello")

        // Typing burst within 0.5s: Hello -> Hello! -> Hello
        session.focusProseBlock(proseID, at: 13)
        session.updateProse(blockID: proseID, text: "# Note\n\nHello!")
        session.updateProse(blockID: proseID, text: "# Note\n\nHello")
        XCTAssertEqual(savedBody, "# Note\n\nHello")

        // First Cmd+Z must undo "Hi -> Hello" immediately (not swallowed by a ghost group).
        session.undoManager.undo()
        XCTAssertEqual(savedBody, "# Note\n\nHi")
    }

    @MainActor
    func testMarkdownInputTextViewDelegatesUndoManagerToDocumentSession() {
        let session = SegmentedEditorSession()
        let tv = MarkdownInputTextView()
        XCTAssertFalse(tv.undoManager === session.undoManager)
        tv.documentUndoManager = session.undoManager
        XCTAssertTrue(tv.undoManager === session.undoManager)
        tv.documentUndoManager = nil
        XCTAssertFalse(tv.undoManager === session.undoManager)
    }

    @MainActor
    func testChecklistToggleAndLinkedChecklistToggleUndoThroughSessionUndoManager() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SpitiUndoChecklistTests-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let store = try WorkspaceStore(rootDirectory: dir)
        store.edit("child.md", text: "---\nchecked: false\n---\n# Child Task\n")
        store.edit("parent.md", text: "# Parent\n\n- [ ] Plain task\n- [ ] [[child]]\n")

        let session = SegmentedEditorSession()
        session.store = store
        session.path = "parent.md"
        session.allowsEditing = true
        session.persistDebounceNanoseconds = 0
        session.onEdit = { _, updated in
            store.edit("parent.md", text: updated)
            return true
        }
        session.loadFromBody(store.text(for: "parent.md"), preserveBlockIDs: false)
        guard case .checklist(_, let items) = session.parsed.blocks[1], items.count == 2 else {
            return XCTFail("Expected checklist block with 2 items")
        }

        // Plain checklist toggle (sorted path) is undoable via session.undoManager.
        session.toggleItem(blockIndex: 1, itemID: items[0].id)
        XCTAssertTrue(store.text(for: "parent.md").contains("- [x] Plain task"))
        XCTAssertTrue(session.undoManager.canUndo)
        session.undoManager.undo()
        XCTAssertTrue(store.text(for: "parent.md").contains("- [ ] Plain task"))

        // Linked checklist toggle mutates child.md and is undoable/redoable via session.undoManager.
        guard case .checklist(_, let afterItems) = session.parsed.blocks[1],
              let linked = afterItems.first(where: { $0.linkTarget == "child" }) else {
            return XCTFail("Expected linked checklist item")
        }
        session.toggleItem(blockIndex: 1, itemID: linked.id)
        XCTAssertTrue(store.text(for: "child.md").contains("checked: true"))
        XCTAssertTrue(session.undoManager.canUndo)
        session.undoManager.undo()
        XCTAssertTrue(store.text(for: "child.md").contains("checked: false"))
        session.undoManager.redo()
        XCTAssertTrue(store.text(for: "child.md").contains("checked: true"))
    }

    func testTableColumnLayoutFitsUnwrappedWhenTotalFitsAvailableWidth() {
        let result = TableColumnLayout.solve(maxWidths: [100, 180, 120], availableWidth: 500)
        XCTAssertEqual(result.columnWidths, [100, 180, 120])
        XCTAssertEqual(result.totalWidth, 400, accuracy: 0.01)
        XCTAssertFalse(result.requiresHorizontalScroll)
    }

    func testTableColumnLayoutWaterFillingGivesShortColumnFullWidthAndWrapsProse() {
        let result = TableColumnLayout.solve(maxWidths: [120, 800], availableWidth: 560)
        XCTAssertEqual(result.columnWidths.count, 2)
        XCTAssertEqual(result.columnWidths[0], 120, accuracy: 0.01)
        XCTAssertEqual(result.columnWidths[1], 440, accuracy: 0.01)
        XCTAssertEqual(result.totalWidth, 560, accuracy: 0.01)
        XCTAssertFalse(result.requiresHorizontalScroll)

        // A short column narrower than defaultMinColumnFloor keeps its natural width without bloating.
        let narrowLabel = TableColumnLayout.solve(maxWidths: [88, 800], availableWidth: 560)
        XCTAssertEqual(narrowLabel.columnWidths[0], 88, accuracy: 0.01)
        XCTAssertEqual(narrowLabel.columnWidths[1], 472, accuracy: 0.01)
        XCTAssertFalse(narrowLabel.requiresHorizontalScroll)
    }

    func testTableColumnLayoutDistributesMultiColumnSlackWithWaterFilling() {
        let result = TableColumnLayout.solve(maxWidths: [110, 296, 496], availableWidth: 600)
        XCTAssertEqual(result.columnWidths.count, 3)
        // Column 0 slack (14) <= equal share, so it locks at 110.
        XCTAssertEqual(result.columnWidths[0], 110, accuracy: 0.01)
        // Remaining surplus 298 splits equally across the remaining active columns above the 96 floor.
        XCTAssertEqual(result.columnWidths[1], 245, accuracy: 0.05)
        XCTAssertEqual(result.columnWidths[2], 245, accuracy: 0.05)
        XCTAssertEqual(result.columnWidths.reduce(0, +), 600, accuracy: 0.05)
        XCTAssertEqual(result.totalWidth, 600, accuracy: 0.01)
        XCTAssertFalse(result.requiresHorizontalScroll)
    }

    func testTableColumnLayoutIsContinuousAcrossResizeAndMonotonicInContentWidth() {
        let atBoundary = TableColumnLayout.solve(maxWidths: [250, 1096], availableWidth: 500)
        let pastBoundary = TableColumnLayout.solve(maxWidths: [251, 1096], availableWidth: 500)
        XCTAssertEqual(atBoundary.columnWidths[0], 250, accuracy: 0.01)
        XCTAssertEqual(atBoundary.columnWidths[1], 250, accuracy: 0.01)
        XCTAssertEqual(pastBoundary.columnWidths[0], 250, accuracy: 0.01)
        XCTAssertEqual(pastBoundary.columnWidths[1], 250, accuracy: 0.01)
        XCTAssertLessThanOrEqual(abs(pastBoundary.columnWidths[0] - atBoundary.columnWidths[0]), 1)

        // Monotonic in content width for column 0 across the lock boundary.
        var previousCol0: CGFloat = 0
        for naturalCol0 in stride(from: CGFloat(120), through: 400, by: 10) {
            let solved = TableColumnLayout.solve(maxWidths: [naturalCol0, 1096], availableWidth: 500)
            XCTAssertGreaterThanOrEqual(solved.columnWidths[0] + 0.001, previousCol0)
            previousCol0 = solved.columnWidths[0]
        }

        // Continuous across container resize.
        let wider = TableColumnLayout.solve(maxWidths: [251, 1096], availableWidth: 502)
        XCTAssertEqual(wider.columnWidths[0], 251, accuracy: 0.01)
        XCTAssertEqual(wider.columnWidths[1], 251, accuracy: 0.01)
        XCTAssertLessThanOrEqual(abs(wider.columnWidths[0] - pastBoundary.columnWidths[0]), 2)
        XCTAssertLessThanOrEqual(abs(wider.columnWidths[1] - pastBoundary.columnWidths[1]), 2)
    }

    func testTableColumnLayoutEditingWidthsExpandCompactTableAndFreezeFullWidthTable() {
        // Compact table expands monotonically as user types, then clamps and freezes at availableWidth.
        let initialCompact: [CGFloat] = [80, 80]
        let grown = TableColumnLayout.resolveEditingWidths(
            locked: initialCompact,
            freshMaxWidths: [140, 80],
            availableWidth: 560
        )
        XCTAssertEqual(grown, [140, 80])

        // Backspacing while still compact does not shrink or jitter columns.
        let afterBackspace = TableColumnLayout.resolveEditingWidths(
            locked: grown,
            freshMaxWidths: [110, 80],
            availableWidth: 560
        )
        XCTAssertEqual(afterBackspace, [140, 80])

        // Growing past availableWidth clamps cleanly to availableWidth.
        let clampedToFull = TableColumnLayout.resolveEditingWidths(
            locked: grown,
            freshMaxWidths: [600, 80],
            availableWidth: 560
        )
        XCTAssertEqual(clampedToFull[0], 480, accuracy: 0.01)
        XCTAssertEqual(clampedToFull[1], 80, accuracy: 0.01)

        // Once full-width, further edits stay completely frozen.
        let frozen = TableColumnLayout.resolveEditingWidths(
            locked: clampedToFull,
            freshMaxWidths: [900, 300],
            availableWidth: 560
        )
        XCTAssertEqual(frozen, clampedToFull)
    }

    func testTableColumnLayoutClampsEmptyAndSingleCharColumnsToMinColumnWidth() {
        XCTAssertEqual(TableColumnLayout.defaultMinColumnWidth, 80, accuracy: 0.01)
        let headerFont = AppearanceTypography.uiFont(
            for: AppearanceSettings.default.bodyFont,
            textStyle: .subheadline,
            weight: .bold,
            fontSize: AppearanceSettings.default.fontSize
        )
        let headerWidth = ceil(("Header" as NSString).size(withAttributes: [.font: headerFont]).width)
        XCTAssertGreaterThanOrEqual(
            TableColumnLayout.defaultMinColumnWidth - 24,
            headerWidth,
            "Inner editing width after 24pt horizontal cell padding must fit the Header placeholder"
        )

        let result = TableColumnLayout.solve(maxWidths: [0, 8, 500], availableWidth: 400)
        XCTAssertEqual(result.columnWidths.count, 3)
        XCTAssertEqual(result.columnWidths[0], 80, accuracy: 0.01)
        XCTAssertEqual(result.columnWidths[1], 80, accuracy: 0.01)
        XCTAssertEqual(result.columnWidths[2], 240, accuracy: 0.01)
        XCTAssertFalse(result.requiresHorizontalScroll)
    }

    func testTableColumnLayoutWideTableOverflowEnablesHorizontalScrollAndCapsColumns() {
        let maxWidths: [CGFloat] = [120, 400, 100, 350, 90, 500, 140, 220]
        let result = TableColumnLayout.solve(maxWidths: maxWidths, availableWidth: 350)
        XCTAssertEqual(result.columnWidths.count, 8)
        XCTAssertTrue(result.requiresHorizontalScroll)
        XCTAssertGreaterThan(result.totalWidth, 350)
        for width in result.columnWidths {
            XCTAssertLessThanOrEqual(width, TableColumnLayout.defaultOverflowColumnCap + 0.01)
            XCTAssertGreaterThanOrEqual(width, TableColumnLayout.defaultMinColumnWidth - 0.01)
        }
        // Columns exceeding defaultOverflowColumnCap are capped at 280.
        XCTAssertEqual(result.columnWidths[1], TableColumnLayout.defaultOverflowColumnCap, accuracy: 0.01)
        XCTAssertEqual(result.columnWidths[5], TableColumnLayout.defaultOverflowColumnCap, accuracy: 0.01)
    }

    func testTableColumnLayoutGuardsZeroNegativeAndNonFiniteInputs() {
        let empty = TableColumnLayout.solve(maxWidths: [], availableWidth: 500)
        XCTAssertEqual(empty, TableColumnLayoutResult(columnWidths: [], totalWidth: 0, requiresHorizontalScroll: false))

        let zeroWidth = TableColumnLayout.solve(maxWidths: [100, 200], availableWidth: 0)
        XCTAssertEqual(zeroWidth.columnWidths, [100, 200])
        XCTAssertEqual(zeroWidth.totalWidth, 300, accuracy: 0.01)
        XCTAssertFalse(zeroWidth.requiresHorizontalScroll)

        let negativeAvailable = TableColumnLayout.solve(maxWidths: [100, 200], availableWidth: -40)
        XCTAssertEqual(negativeAvailable.columnWidths, [100, 200])
        XCTAssertFalse(negativeAvailable.requiresHorizontalScroll)

        let nonFiniteAvailable = TableColumnLayout.solve(maxWidths: [100, 200], availableWidth: .nan)
        XCTAssertEqual(nonFiniteAvailable.columnWidths, [100, 200])
        XCTAssertFalse(nonFiniteAvailable.requiresHorizontalScroll)

        let nonFiniteCols = TableColumnLayout.solve(
            maxWidths: [.nan, .infinity, -.infinity, -10, 120],
            availableWidth: 400,
            minColumnWidth: .nan,
            minColumnFloor: .infinity,
            overflowColumnCap: -.infinity
        )
        XCTAssertEqual(nonFiniteCols.columnWidths.count, 5)
        XCTAssertTrue(nonFiniteCols.columnWidths.allSatisfy { $0.isFinite && $0 >= TableColumnLayout.defaultMinColumnWidth })
        XCTAssertTrue(nonFiniteCols.totalWidth.isFinite)

        XCTAssertFalse(TableColumnLayout.requiresHorizontalScroll(contentWidth: 560.4, availableWidth: 560))
        XCTAssertTrue(TableColumnLayout.requiresHorizontalScroll(contentWidth: 560.6, availableWidth: 560))
        XCTAssertFalse(TableColumnLayout.requiresHorizontalScroll(contentWidth: .nan, availableWidth: 560))
        XCTAssertFalse(TableColumnLayout.requiresHorizontalScroll(contentWidth: 600, availableWidth: 0))
    }

    @MainActor
    func testSegmentedTableSectionWrapsProseWithinHostAndScrollsWideTablesOnNarrowHost() throws {
        func findScrollView(in root: UIView) -> UIScrollView? {
            if let scroll = root as? UIScrollView { return scroll }
            for subview in root.subviews {
                if let found = findScrollView(in: subview) { return found }
            }
            return nil
        }

        func mountAndMeasure(table: SegmentedTable, hostWidth: CGFloat) throws -> (boundsWidth: CGFloat, contentSize: CGSize, isScrollEnabled: Bool) {
            let content = VStack(alignment: .leading, spacing: 0) {
                SegmentedTableSection(
                    table: table,
                    appearance: .default,
                    accentColor: Color.spitiAccent,
                    roster: nil,
                    workspaceRevisionTick: 0,
                    allowsEditing: true,
                    resolveLinkPresentation: { _ in nil },
                    onOpenLink: { _ in },
                    onOpenTag: { _ in },
                    onUpdate: { _, _ in },
                    onDelete: {},
                    onFocusChange: { _ in }
                )
                Spacer(minLength: 0)
            }
            let host = UIHostingController(rootView: content)
            let window = UIWindow(frame: CGRect(x: 0, y: 0, width: hostWidth, height: 800))
            window.rootViewController = host
            window.makeKeyAndVisible()
            defer { window.isHidden = true }

            for _ in 0..<8 {
                host.view.setNeedsLayout()
                host.view.layoutIfNeeded()
                RunLoop.main.run(until: Date().addingTimeInterval(0.03))
            }

            let scrollView = try XCTUnwrap(findScrollView(in: host.view), "Expected SegmentedTableSection to mount a UIScrollView")
            return (scrollView.bounds.width, scrollView.contentSize, scrollView.isScrollEnabled)
        }

        let shortTable = SegmentedTable(
            alignments: [.left, .left],
            header: ["Rule", "Enforced by"],
            rows: [["Short", "Compact"]]
        )
        let proseTable = SegmentedTable(
            alignments: [.left, .left],
            header: ["Rule", "Enforced by"],
            rows: [[
                "Guardrail",
                "This long prose description must wrap across multiple lines inside the note prose column instead of forcing the table to scroll horizontally off the right edge of the viewport."
            ]]
        )

        let shortMetrics = try mountAndMeasure(table: shortTable, hostWidth: 600)
        let proseMetrics = try mountAndMeasure(table: proseTable, hostWidth: 600)

        XCTAssertEqual(proseMetrics.boundsWidth, 560, accuracy: 2)
        XCTAssertLessThanOrEqual(
            proseMetrics.contentSize.width,
            560 + TableColumnLayout.overflowTolerance,
            "2-column prose table must fit within the 560pt column width inside a 600pt host"
        )
        XCTAssertGreaterThan(
            proseMetrics.contentSize.height,
            shortMetrics.contentSize.height + 12,
            "Wrapped prose table must grow vertically taller than a single-line table"
        )
        XCTAssertFalse(proseMetrics.isScrollEnabled, "Wrapped table that fits viewport should disable horizontal scrolling")

        let wideTable = SegmentedTable(
            alignments: Array(repeating: .left, count: 8),
            header: (1...8).map { "Column \($0)" },
            rows: [(1...8).map { "Value \($0) detail" }]
        )
        let wideMetrics = try mountAndMeasure(table: wideTable, hostWidth: 350)

        XCTAssertEqual(wideMetrics.boundsWidth, 310, accuracy: 2)
        XCTAssertGreaterThan(
            wideMetrics.contentSize.width,
            310 + TableColumnLayout.overflowTolerance,
            "Wide 8-column table in a 350pt host must exceed 310pt and trigger horizontal scrolling"
        )
        XCTAssertTrue(wideMetrics.isScrollEnabled, "Wide overflowing table should enable horizontal scrolling")
    }

    @MainActor
    func testTextKitWrappedHeightCacheHitDoesNotMutateTextContainerOrInvalidateLayout() {
        final class CountingLayoutManagerDelegate: NSObject, NSLayoutManagerDelegate {
            var completedLayouts = 0
            func layoutManager(
                _ layoutManager: NSLayoutManager,
                didCompleteLayoutFor textContainer: NSTextContainer?,
                atEnd layoutFinishedFlag: Bool
            ) {
                completedLayouts += 1
            }
        }

        let font = UIFont.preferredFont(forTextStyle: .subheadline)
        let tv = UITextView(frame: CGRect(x: 0, y: 0, width: 220, height: 60))
        tv.isScrollEnabled = false
        tv.textContainerInset = .zero
        tv.textContainer.lineFragmentPadding = 0
        tv.font = font
        let sample = "This wrapped paragraph measures height once and returns cached height without re-laying out."
        tv.text = sample

        let delegate = CountingLayoutManagerDelegate()
        tv.layoutManager.delegate = delegate

        var cache = TextKitWrappedHeightCache<UIFont>()
        let minHeight = ceil(font.lineHeight)
        let firstHeight = cache.height(for: tv, width: 220, text: sample, style: font, minHeight: minHeight)
        XCTAssertGreaterThan(firstHeight, minHeight)

        // Probe at a different width (e.g. 120pt) must restore the live textContainer width.
        let liveWidthBeforeProbe = tv.textContainer.size.width
        let narrowHeight = cache.height(for: tv, width: 120, text: sample, style: font, minHeight: minHeight)
        XCTAssertGreaterThan(narrowHeight, firstHeight)
        XCTAssertEqual(tv.textContainer.size.width, liveWidthBeforeProbe, accuracy: 0.01)

        // Cache hit must not touch textContainer.size or trigger layout invalidation.
        tv.textContainer.size = CGSize(width: 333, height: 999)
        let layoutsBeforeHit = delegate.completedLayouts
        let cachedHeight = cache.height(for: tv, width: 220, text: sample, style: font, minHeight: minHeight)
        XCTAssertEqual(cachedHeight, firstHeight, accuracy: 0.01)
        XCTAssertEqual(tv.textContainer.size.width, 333, accuracy: 0.01)
        XCTAssertEqual(tv.textContainer.size.height, 999, accuracy: 0.01)
        XCTAssertEqual(delegate.completedLayouts, layoutsBeforeHit)
    }

    @MainActor
    func testRightAlignedTableHeaderPlaceholderSpansFrameWidth() throws {
        func findTextView(in root: UIView) -> UITextView? {
            if let tv = root as? UITextView { return tv }
            for subview in root.subviews {
                if let found = findTextView(in: subview) { return found }
            }
            return nil
        }

        var text = ""
        var focused = false
        let cell = TableCellTextView(
            text: Binding(get: { text }, set: { text = $0 }),
            placeholder: "Header",
            font: UIFont.preferredFont(forTextStyle: .subheadline),
            textAlignment: .right,
            isFocused: Binding(get: { focused }, set: { focused = $0 }),
            onSubmit: {}
        )
        .frame(width: 240)

        let host = UIHostingController(rootView: cell)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 240, height: 80))
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true }

        for _ in 0..<5 {
            host.view.setNeedsLayout()
            host.view.layoutIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }

        let tv = try XCTUnwrap(findTextView(in: host.view))
        tv.layoutIfNeeded()
        let placeholderLabel = try XCTUnwrap(
            tv.subviews.compactMap { $0 as? UILabel }.first(where: { $0.text == "Header" })
        )
        XCTAssertEqual(tv.bounds.width, 240, accuracy: 1)
        XCTAssertEqual(placeholderLabel.textAlignment, .right)
        XCTAssertEqual(placeholderLabel.frame.width, tv.bounds.width, accuracy: 0.5)
        XCTAssertEqual(placeholderLabel.frame.maxX, tv.bounds.maxX, accuracy: 0.5)
    }

    @MainActor
    func testTableCellTextViewRejectsLiteralTabAndSanitizesPastedTabsAndNewlines() {
        var text = ""
        var focused = true
        var tabCount = 0
        var submitCount = 0

        let cell = TableCellTextView(
            text: Binding(get: { text }, set: { text = $0 }),
            placeholder: "Header",
            font: UIFont.preferredFont(forTextStyle: .subheadline),
            textAlignment: .natural,
            isFocused: Binding(get: { focused }, set: { focused = $0 }),
            onSubmit: { submitCount += 1 },
            onTab: { tabCount += 1 }
        )
        let coordinator = cell.makeCoordinator()
        let tv = UITextView()
        tv.delegate = coordinator
        tv.text = ""

        // Pressing Tab advances cell instead of inserting a literal tab.
        let allowTab = coordinator.textView(tv, shouldChangeTextIn: NSRange(location: 0, length: 0), replacementText: "\t")
        XCTAssertFalse(allowTab)
        XCTAssertEqual(tabCount, 1)
        XCTAssertEqual(submitCount, 0)
        XCTAssertEqual(tv.text, "")
        XCTAssertEqual(text, "")

        // Pasting text containing tabs and newlines sanitizes them into spaces.
        let allowPaste = coordinator.textView(tv, shouldChangeTextIn: NSRange(location: 0, length: 0), replacementText: "a\tb\nc")
        XCTAssertFalse(allowPaste)
        XCTAssertEqual(tv.text, "a b c")
        XCTAssertEqual(text, "a b c")
        XCTAssertEqual(tabCount, 1)

        // Pressing Return still invokes onSubmit.
        let allowReturn = coordinator.textView(tv, shouldChangeTextIn: NSRange(location: 5, length: 0), replacementText: "\n")
        XCTAssertFalse(allowReturn)
        XCTAssertEqual(submitCount, 1)
        XCTAssertEqual(text, "a b c")
    }

    func testEditorDisplayProjectionGroupsConsecutiveImagesAndSplitsOnNonImages() {
        let img1 = SegmentedBlock.attachment(id: UUID(), label: "One", target: "one.png")
        let img2 = SegmentedBlock.attachment(id: UUID(), label: "Two", target: "two.jpg")
        let img3 = SegmentedBlock.attachment(id: UUID(), label: "Three", target: "three.webp")
        let img4 = SegmentedBlock.attachment(id: UUID(), label: "Four", target: "four.heic")
        let img5 = SegmentedBlock.attachment(id: UUID(), label: "Five", target: "five.png")
        let audio = SegmentedBlock.attachment(id: UUID(), label: "Clip", target: "clip.m4a")
        let singleImg = SegmentedBlock.attachment(id: UUID(), label: "Solo", target: "solo.png")
        let resolvedOpaque = SegmentedBlock.attachment(id: UUID(), label: "Opaque", target: "blob-id")
        let unresolvableImg = SegmentedBlock.attachment(id: UUID(), label: "Downloading", target: "pending.png")

        // Single image remains a standalone .block.
        let singleLayout = EditorDisplayProjection.project(
            blocks: [singleImg],
            columnCount: 3,
            resolveAssetPath: { _ in nil }
        )
        XCTAssertEqual(singleLayout.items, [.block(index: 0, block: singleImg)])
        XCTAssertTrue(singleLayout.gridGroups.isEmpty)

        // Two consecutive images form a 2-column gallery even when columnCount is 3.
        let pairLayout = EditorDisplayProjection.project(
            blocks: [img1, img2],
            columnCount: 3,
            resolveAssetPath: { _ in nil }
        )
        XCTAssertEqual(pairLayout.items.count, 1)
        guard case .imageGallery(let pairID, let pairEntries) = pairLayout.items[0] else {
            return XCTFail("Expected image gallery for 2 consecutive images")
        }
        XCTAssertEqual(pairID, img1.id)
        XCTAssertEqual(pairEntries.map(\.blockID), [img1.id, img2.id])
        XCTAssertEqual(pairLayout.gridGroups, [GridNavigationGroup(blockIDs: [img1.id, img2.id], columns: 2)])

        // Five consecutive images clamp to 3 columns wide and 2 columns narrow.
        let wideFive = EditorDisplayProjection.project(
            blocks: [img1, img2, img3, img4, img5],
            columnCount: 3,
            resolveAssetPath: { _ in nil }
        )
        XCTAssertEqual(wideFive.gridGroups, [GridNavigationGroup(blockIDs: [img1.id, img2.id, img3.id, img4.id, img5.id], columns: 3)])

        let narrowFive = EditorDisplayProjection.project(
            blocks: [img1, img2, img3, img4, img5],
            columnCount: 2,
            resolveAssetPath: { _ in nil }
        )
        XCTAssertEqual(narrowFive.gridGroups, [GridNavigationGroup(blockIDs: [img1.id, img2.id, img3.id, img4.id, img5.id], columns: 2)])

        // Audio splits runs; resolved opaque image target and unresolvable image target still group consistently.
        let mixedBlocks = [img1, img2, audio, singleImg, audio, resolvedOpaque, unresolvableImg]
        let mixedLayout = EditorDisplayProjection.project(
            blocks: mixedBlocks,
            columnCount: 3,
            resolveAssetPath: { target in
                target == "blob-id" ? "assets/resolved.png" : nil
            }
        )
        XCTAssertEqual(mixedLayout.items.count, 5)
        XCTAssertEqual(mixedLayout.gridGroups, [
            GridNavigationGroup(blockIDs: [img1.id, img2.id], columns: 2),
            GridNavigationGroup(blockIDs: [resolvedOpaque.id, unresolvableImg.id], columns: 2),
        ])
        XCTAssertEqual(mixedLayout.items[2], .block(index: 3, block: singleImg))
    }

    func testSegmentedEditorNavigationSupports2DGalleryGridAndSuppressesInteriorGaps() {
        let topProse = SegmentedBlock.prose(id: UUID(), text: "Above")
        let imgs = (0..<5).map { idx in
            SegmentedBlock.attachment(id: UUID(), label: "Img \(idx)", target: "img\(idx).png")
        }
        let bottomProse = SegmentedBlock.prose(id: UUID(), text: "Below")
        let blocks = [topProse] + imgs + [bottomProse]
        let threeCol = EditorDisplayProjection.project(blocks: blocks, columnCount: 3, resolveAssetPath: { _ in nil })
        let twoCol = EditorDisplayProjection.project(blocks: blocks, columnCount: 2, resolveAssetPath: { _ in nil })

        // 3-column grid: row 0 = [0, 1, 2], row 1 = [3, 4]
        XCTAssertEqual(
            SegmentedEditorNavigation.step(
                from: .atomicBlock(blockID: imgs[0].id),
                direction: .right,
                blocks: blocks,
                gridGroups: threeCol.gridGroups,
                displayedLinkItemIDs: { _ in [] }
            ),
            .atomicBlock(blockID: imgs[1].id)
        )
        XCTAssertEqual(
            SegmentedEditorNavigation.step(
                from: .atomicBlock(blockID: imgs[1].id),
                direction: .left,
                blocks: blocks,
                gridGroups: threeCol.gridGroups,
                displayedLinkItemIDs: { _ in [] }
            ),
            .atomicBlock(blockID: imgs[0].id)
        )
        // Down from idx 2 clamps to last item idx 4 when the last row is incomplete.
        XCTAssertEqual(
            SegmentedEditorNavigation.step(
                from: .atomicBlock(blockID: imgs[2].id),
                direction: .down,
                blocks: blocks,
                gridGroups: threeCol.gridGroups,
                displayedLinkItemIDs: { _ in [] }
            ),
            .atomicBlock(blockID: imgs[4].id)
        )
        XCTAssertEqual(
            SegmentedEditorNavigation.step(
                from: .atomicBlock(blockID: imgs[4].id),
                direction: .up,
                blocks: blocks,
                gridGroups: threeCol.gridGroups,
                displayedLinkItemIDs: { _ in [] }
            ),
            .atomicBlock(blockID: imgs[1].id)
        )
        // Exiting top/left/bottom/right moves to surrounding prose.
        XCTAssertEqual(
            SegmentedEditorNavigation.step(
                from: .atomicBlock(blockID: imgs[0].id),
                direction: .left,
                blocks: blocks,
                gridGroups: threeCol.gridGroups,
                displayedLinkItemIDs: { _ in [] }
            ),
            .prose(ProseSliceID(blockID: topProse.id), atEnd: true)
        )
        XCTAssertEqual(
            SegmentedEditorNavigation.step(
                from: .atomicBlock(blockID: imgs[1].id),
                direction: .up,
                blocks: blocks,
                gridGroups: threeCol.gridGroups,
                displayedLinkItemIDs: { _ in [] }
            ),
            .prose(ProseSliceID(blockID: topProse.id), atEnd: true)
        )
        XCTAssertEqual(
            SegmentedEditorNavigation.step(
                from: .atomicBlock(blockID: imgs[3].id),
                direction: .down,
                blocks: blocks,
                gridGroups: threeCol.gridGroups,
                displayedLinkItemIDs: { _ in [] }
            ),
            .prose(ProseSliceID(blockID: bottomProse.id), atEnd: false)
        )
        XCTAssertEqual(
            SegmentedEditorNavigation.step(
                from: .atomicBlock(blockID: imgs[4].id),
                direction: .right,
                blocks: blocks,
                gridGroups: threeCol.gridGroups,
                displayedLinkItemIDs: { _ in [] }
            ),
            .prose(ProseSliceID(blockID: bottomProse.id), atEnd: false)
        )

        // 2-column grid: row 0 = [0, 1], row 1 = [2, 3], row 2 = [4]
        XCTAssertEqual(
            SegmentedEditorNavigation.step(
                from: .atomicBlock(blockID: imgs[0].id),
                direction: .down,
                blocks: blocks,
                gridGroups: twoCol.gridGroups,
                displayedLinkItemIDs: { _ in [] }
            ),
            .atomicBlock(blockID: imgs[2].id)
        )
        XCTAssertEqual(
            SegmentedEditorNavigation.step(
                from: .atomicBlock(blockID: imgs[3].id),
                direction: .down,
                blocks: blocks,
                gridGroups: twoCol.gridGroups,
                displayedLinkItemIDs: { _ in [] }
            ),
            .atomicBlock(blockID: imgs[4].id)
        )

        // Without surrounding prose, outer gallery boundaries remain gap boundaries while interior boundaries do not.
        let galleryOnly = Array(imgs.prefix(3))
        let galleryOnlyLayout = EditorDisplayProjection.project(
            blocks: galleryOnly,
            columnCount: 3,
            resolveAssetPath: { _ in nil }
        )
        let gapBoundaries = (0...galleryOnly.count).filter { idx in
            SegmentedEditorNavigation.isGapBoundary(
                at: idx,
                in: galleryOnly,
                gridGroups: galleryOnlyLayout.gridGroups,
                displayedLinkItemIDs: { _ in [] }
            )
        }
        XCTAssertEqual(gapBoundaries, [0, 3])
        XCTAssertEqual(
            SegmentedEditorNavigation.step(
                from: .atomicBlock(blockID: galleryOnly[0].id),
                direction: .up,
                blocks: galleryOnly,
                gridGroups: galleryOnlyLayout.gridGroups,
                displayedLinkItemIDs: { _ in [] }
            ),
            .gapCursor(.before(blockID: galleryOnly[0].id))
        )
        XCTAssertEqual(
            SegmentedEditorNavigation.step(
                from: .atomicBlock(blockID: galleryOnly[2].id),
                direction: .down,
                blocks: galleryOnly,
                gridGroups: galleryOnlyLayout.gridGroups,
                displayedLinkItemIDs: { _ in [] }
            ),
            .gapCursor(.trailing)
        )

        // LinkRowSelection.steppingFocus ignores horizontal directions.
        let rowA = UUID()
        let rowB = UUID()
        let rowSel = LinkRowSelection(single: rowA)
        XCTAssertEqual(rowSel.steppingFocus(direction: .left, in: [rowA, rowB]), rowSel)
        XCTAssertEqual(rowSel.steppingFocus(direction: .right, in: [rowA, rowB]), rowSel)
        XCTAssertEqual(rowSel.steppingFocus(direction: .down, in: [rowA, rowB])?.selectedIDs, [rowA, rowB])
    }

    func testSessionAtomicSelectionBumpsResponderTokenAndImageGalleryReflectsUnsavedBlocks() {
        let session = SegmentedEditorSession()
        session.allowsEditing = true
        session.loadFromBody(
            """
            # Photos

            ![First](one.png)

            ![Audio](note.m4a)

            ![Second](two.jpg)

            ![Third](three.webp)
            """,
            preserveBlockIDs: false
        )

        let attachments = session.parsed.blocks.compactMap { block -> UUID? in
            if case .attachment(let id, _, _) = block { return id }
            return nil
        }
        XCTAssertEqual(attachments.count, 4)

        let beforeToken = session.responderFocusToken
        session.setSelection(.atomicBlock(blockID: attachments[0]))
        XCTAssertEqual(session.responderFocusToken, beforeToken + 1)
        XCTAssertTrue(session.selectionRequiresCommandResponder)

        // Deleting an image unsaved (onEdit returns false) still updates imageGallerySession from parsed.blocks.
        session.onEdit = { _, _ in false }
        let galleryBefore = session.imageGallerySession(startingAt: attachments[2], resolveAssetPath: { _ in nil })
        XCTAssertEqual(galleryBefore?.items.map(\.assetPath), ["one.png", "two.jpg", "three.webp"])
        XCTAssertEqual(galleryBefore?.items.map(\.alt), ["First", "Second", "Third"])
        XCTAssertEqual(galleryBefore?.initialIndex, 1)

        XCTAssertTrue(session.deleteAtomicBlock(blockID: attachments[0]))
        let galleryAfter = session.imageGallerySession(startingAt: attachments[3], resolveAssetPath: { _ in nil })
        XCTAssertEqual(galleryAfter?.items.map(\.assetPath), ["two.jpg", "three.webp"])
        XCTAssertEqual(galleryAfter?.initialIndex, 1)

        // Horizontal movement is ignored when pluginBlockFocus is active.
        let pluginID = UUID()
        session.parsed.blocks.append(.pluginBlock(id: pluginID, language: "demo", rawCode: "x", fence: "```"))
        session.setSelection(.pluginBlockFocus(.fenced(pluginID)))
        XCTAssertFalse(session.handleResponderMove(direction: .left, extendingSelection: false))
        XCTAssertFalse(session.handleResponderMove(direction: .right, extendingSelection: false))

        // Unclaimed pluginBlockFocus keeps command responder active until the plugin claims focus.
        session.focusPluginBlock(target: .fenced(pluginID), edge: .start)
        XCTAssertTrue(session.selectionRequiresCommandResponder)
        session.claimPluginBlockFocus(target: .fenced(pluginID))
        XCTAssertFalse(session.selectionRequiresCommandResponder)
    }

    @MainActor
    func testDeletingInteriorGalleryImageKeepsAtomicSelectionAndRoundTripsUndoRedo() {
        let session = SegmentedEditorSession()
        session.allowsEditing = true
        session.persistDebounceNanoseconds = 0
        var savedBody = """
            ![First](one.png)

            ![Second](two.jpg)

            ![Third](three.webp)
            """
        session.onEdit = { _, updated in
            savedBody = updated
            return true
        }
        session.loadFromBody(savedBody, preserveBlockIDs: false)
        session.setGalleryColumnCount(3)

        let imgs = session.parsed.blocks.compactMap { block -> UUID? in
            if case .attachment(let id, _, _) = block { return id }
            return nil
        }
        XCTAssertEqual(imgs.count, 3)

        session.selectAtomicBlock(imgs[1])
        XCTAssertTrue(session.deleteAtomicBlock(blockID: imgs[1]))
        XCTAssertEqual(session.selection, .atomicBlock(blockID: imgs[2]))

        session.undoManager.undo()
        XCTAssertEqual(session.parsed.blocks.count, 3)
        guard case .attachment(let undoneID, _, let undoneTarget) = session.parsed.blocks[1] else {
            return XCTFail("Expected restored interior image attachment")
        }
        XCTAssertEqual(undoneTarget, "two.jpg")
        XCTAssertEqual(session.selection, .atomicBlock(blockID: undoneID))

        session.undoManager.redo()
        XCTAssertEqual(session.parsed.blocks.count, 2)
        guard case .attachment(let redoneID, _, let redoneTarget) = session.parsed.blocks[1] else {
            return XCTFail("Expected adjacent gallery image attachment after redo")
        }
        XCTAssertEqual(redoneTarget, "three.webp")
        XCTAssertEqual(session.selection, .atomicBlock(blockID: redoneID))
    }

    @MainActor
    func testInPlaceProseAndTitleTypingDoNotInvalidateParsedObservationAndKeepDebounceWithAgentMarkers() throws {
        let session = SegmentedEditorSession()
        session.allowsEditing = true
        session.persistDebounceNanoseconds = 350_000_000
        var saveCount = 0
        session.onEdit = { _, _ in
            saveCount += 1
            return true
        }
        session.loadFromBody("# Title\n\nInitial paragraph.\n")
        guard case .prose(let proseID, _) = session.parsed.blocks.first else {
            return XCTFail("Expected initial prose block")
        }

        // Attach an external agent live marker to prove debouncing is NOT bypassed per keystroke.
        session.liveMarkers = [
            LiveCollaboratorMarker(
                endpoint: "agent-1",
                name: "Agent",
                editing: true,
                range: 0..<5,
                showNameUntil: ContinuousClock.now + .seconds(30),
                actorID: "agent:test"
            )
        ]

        var invalidations = 0
        withObservationTracking {
            _ = session.parsed.blocks
            _ = session.parsed.title
        } onChange: {
            invalidations += 1
        }

        // Plain prose typing (including leading H1 title) must NOT invalidate @Observable `parsed`
        // and must NOT synchronously flush persistence on every keystroke.
        session.updateProse(blockID: proseID, text: "# Title updated\n\nInitial paragraph. A")
        session.updateProse(blockID: proseID, text: "# Title updated\n\nInitial paragraph. AB")
        XCTAssertEqual(invalidations, 0, "In-place prose/title typing must not invalidate SwiftUI observation of session.parsed")
        XCTAssertEqual(saveCount, 0, "Typing must remain debounced even when an agent liveMarker is present")

        // Flushing the debounced prose/title edit also must not invalidate `parsed` structure.
        XCTAssertTrue(session.flushPendingPersist())
        XCTAssertEqual(saveCount, 1)
        XCTAssertEqual(invalidations, 0, "Debounced prose/title flush must not invalidate SwiftUI observation of session.parsed")

        // Structural edits (e.g. loadFromBody) MUST still invalidate `parsed`.
        session.loadFromBody("# Title updated\n\n- [ ] Task\n")
        XCTAssertEqual(invalidations, 1, "Structural block changes must still notify SwiftUI observers of session.parsed")
    }

    func testInlinePillMetricsConcentricGeometryHeightCapAndScaling() {
        let smallFont = UIFont.systemFont(ofSize: 13)
        let bodyFont = UIFont.systemFont(ofSize: 17)
        let headingFont = UIFont.boldSystemFont(ofSize: 28)

        for font in [smallFont, bodyFont, headingFont] {
            let withIcon = InlinePillMetrics(font: font, hasLeadingIcon: true)
            let withoutIcon = InlinePillMetrics(font: font, hasLeadingIcon: false)

            XCTAssertEqual(
                withIcon.cornerRadius,
                withIcon.iconCornerRadius + withIcon.leadingPadding,
                accuracy: 0.001,
                "Icon pill corner radius must be concentric with iconCornerRadius + leadingPadding"
            )
            XCTAssertGreaterThanOrEqual(withIcon.leadingPadding, withoutIcon.leadingPadding)

            for lineSpacing in [CGFloat(2.0), CGFloat(3.5), CGFloat(5.0)] {
                let height = withIcon.pillHeight(lineSpacing: lineSpacing)
                XCTAssertLessThan(
                    height,
                    withIcon.lineHeight + lineSpacing,
                    "Pill height must stay strictly below lineHeight + lineSpacing so wrapped lines never touch"
                )
            }
        }

        let smallMetrics = InlinePillMetrics(font: smallFont, hasLeadingIcon: true)
        let headingMetrics = InlinePillMetrics(font: headingFont, hasLeadingIcon: true)
        XCTAssertLessThan(smallMetrics.trailingPadding, headingMetrics.trailingPadding)
        XCTAssertLessThan(smallMetrics.iconSide, headingMetrics.iconSide)
        XCTAssertLessThan(smallMetrics.cornerRadius, headingMetrics.cornerRadius)
    }

    func testInlineLinkIconAttachmentReservesLeadingAndTrailingSpaceAndAlignsToFontCapHeight() {
        let font = UIFont(name: "Georgia", size: 19) ?? UIFont.systemFont(ofSize: 19)
        let expectedMetrics = InlinePillMetrics(font: font, hasLeadingIcon: true)
        let attachment = InlineLinkIconAttachment(
            icon: .systemSymbol("doc.text"),
            font: font,
            tintColor: .systemBlue
        )

        let bounds = attachment.attachmentBounds(
            for: nil,
            proposedLineFragment: .zero,
            glyphPosition: .zero,
            characterIndex: 0
        )
        let expectedWidth = expectedMetrics.leadingPadding + expectedMetrics.iconSide + expectedMetrics.iconTrailingGap
        let expectedY = round((font.capHeight - expectedMetrics.iconSide) / 2)

        XCTAssertEqual(bounds.width, expectedWidth, accuracy: 0.001)
        XCTAssertEqual(bounds.height, expectedMetrics.iconSide, accuracy: 0.001)
        XCTAssertEqual(bounds.origin.y, expectedY, accuracy: 0.001)

        // Equality distinguishes different capHeights even at the same point size.
        let otherFont = UIFont.monospacedSystemFont(ofSize: 19, weight: .regular)
        if abs(font.capHeight - otherFont.capHeight) >= 0.01 {
            let otherAttachment = InlineLinkIconAttachment(
                icon: .systemSymbol("doc.text"),
                font: otherFont,
                tintColor: .systemBlue
            )
            XCTAssertNotEqual(attachment, otherAttachment)
        }
    }

    func testMarkdownProseStylerAppliesTrailingKernOnlyToPillLastComposedCharacterSequence() throws {
        let pabloID = UUID(uuidString: "11111111-1111-1111-1111-111111111111")!
        let roster = HouseholdRoster(
            currentMemberID: pabloID,
            members: [HouseholdMember(id: pabloID, name: "Pablo", detail: nil, active: true)]
        )
        let markdown = "See [Rocket 🚀](rocket.md), #focus, and @Pablo today."
        let styled = MarkdownProseStyler.style(
            markdown: markdown,
            accentColor: .systemBlue,
            roster: roster
        )
        let attr = styled.attributedText
        let displayNS = attr.string as NSString

        // Preceding non-pill prose ("See ") must have no .kern attribute.
        for idx in 0..<4 {
            XCTAssertNil(attr.attribute(.kern, at: idx, effectiveRange: nil))
        }

        // Link ending in surrogate-pair emoji ("Rocket 🚀"): kern applies to the full emoji sequence.
        let linkRange = try XCTUnwrap(styled.links.first?.range)
        let linkFont = try XCTUnwrap(attr.attribute(.font, at: linkRange.location, effectiveRange: nil) as? UIFont)
        let expectedLinkKern = InlinePillMetrics(font: linkFont, hasLeadingIcon: false).trailingPadding
        let emojiRange = displayNS.rangeOfComposedCharacterSequence(at: NSMaxRange(linkRange) - 1)
        XCTAssertEqual(emojiRange.length, 2, "🚀 should be a 2-code-unit surrogate pair")
        for idx in linkRange.location..<emojiRange.location {
            XCTAssertNil(attr.attribute(.kern, at: idx, effectiveRange: nil))
        }
        for idx in emojiRange.location..<NSMaxRange(emojiRange) {
            let kern = try XCTUnwrap(attr.attribute(.kern, at: idx, effectiveRange: nil) as? CGFloat)
            XCTAssertEqual(kern, expectedLinkKern, accuracy: 0.001)
        }

        // Comma immediately following link must not receive kern.
        XCTAssertNil(attr.attribute(.kern, at: NSMaxRange(linkRange), effectiveRange: nil))

        // Hashtag (#focus): kern on final character only.
        let tagRange = try XCTUnwrap(styled.hashtags.first?.range)
        let tagFont = try XCTUnwrap(attr.attribute(.font, at: tagRange.location, effectiveRange: nil) as? UIFont)
        let expectedTagKern = InlinePillMetrics(font: tagFont, hasLeadingIcon: false).trailingPadding
        let tagLastKern = try XCTUnwrap(attr.attribute(.kern, at: NSMaxRange(tagRange) - 1, effectiveRange: nil) as? CGFloat)
        XCTAssertEqual(tagLastKern, expectedTagKern, accuracy: 0.001)
        XCTAssertNil(attr.attribute(.kern, at: tagRange.location, effectiveRange: nil))

        // Mention (@Pablo): kern on final character only.
        let mentionRange = try XCTUnwrap(styled.mentions.first)
        let mentionFont = try XCTUnwrap(attr.attribute(.font, at: mentionRange.location, effectiveRange: nil) as? UIFont)
        let expectedMentionKern = InlinePillMetrics(font: mentionFont, hasLeadingIcon: false).trailingPadding
        let mentionLastKern = try XCTUnwrap(attr.attribute(.kern, at: NSMaxRange(mentionRange) - 1, effectiveRange: nil) as? CGFloat)
        XCTAssertEqual(mentionLastKern, expectedMentionKern, accuracy: 0.001)
        XCTAssertNil(attr.attribute(.kern, at: mentionRange.location, effectiveRange: nil))
    }

    func testMultiLineWrappedPillSlicesStrokePathsAndPreservesFullRunOnPartialLookup() throws {
        let storage = NSTextStorage()
        let layoutManager = SegmentedPillLayoutManager()
        storage.addLayoutManager(layoutManager)
        let container = NSTextContainer(size: CGSize(width: 140, height: 600))
        container.lineFragmentPadding = 0
        layoutManager.addTextContainer(container)

        let markdown = "Open [Very Long Wrapped Inline Link Title For Testing](target.md) now."
        let styled = MarkdownProseStyler.style(markdown: markdown, accentColor: .systemBlue)
        storage.setAttributedString(styled.attributedText)
        layoutManager.ensureLayout(for: container)

        let linkRange = try XCTUnwrap(styled.links.first?.range)
        // Looking up from the last character (as during a partial redraw of line 2+) must recover the full pill run.
        let recoveredFromTail = layoutManager.fullPillCharacterRange(containing: NSMaxRange(linkRange) - 1)
        XCTAssertEqual(recoveredFromTail, linkRange)

        let fragments = layoutManager.pillFragments(forFullCharacterRange: linkRange)
        XCTAssertGreaterThanOrEqual(fragments.count, 2, "Expected wrapped link to span at least 2 line fragments")
        XCTAssertTrue(fragments.first?.isFirstFragment == true)
        XCTAssertTrue(fragments.first?.isLastFragment == false)
        XCTAssertTrue(fragments.last?.isFirstFragment == false)
        XCTAssertTrue(fragments.last?.isLastFragment == true)

        func strokedPathContains(_ path: UIBezierPath, point: CGPoint) -> Bool {
            path.cgPath
                .copy(strokingWithWidth: 1.5, lineCap: .butt, lineJoin: .miter, miterLimit: 10)
                .contains(point)
        }

        let first = try XCTUnwrap(fragments.first)
        let last = try XCTUnwrap(fragments.last)
        let strokeWidth: CGFloat = 0.5
        let firstStroke = first.metrics.strokePath(
            in: first.rect,
            strokeWidth: strokeWidth,
            isFirstFragment: first.isFirstFragment,
            isLastFragment: first.isLastFragment
        )
        let lastStroke = last.metrics.strokePath(
            in: last.rect,
            strokeWidth: strokeWidth,
            isFirstFragment: last.isFirstFragment,
            isLastFragment: last.isLastFragment
        )
        let singleStroke = first.metrics.strokePath(
            in: first.rect,
            strokeWidth: strokeWidth,
            isFirstFragment: true,
            isLastFragment: true
        )

        let firstInset = first.rect.insetBy(dx: strokeWidth / 2, dy: strokeWidth / 2)
        let lastInset = last.rect.insetBy(dx: strokeWidth / 2, dy: strokeWidth / 2)

        // First fragment: left cap + top + bottom stroked, right sliced edge open.
        XCTAssertTrue(strokedPathContains(firstStroke, point: CGPoint(x: firstInset.minX, y: firstInset.midY)))
        XCTAssertTrue(strokedPathContains(firstStroke, point: CGPoint(x: firstInset.midX, y: firstInset.minY)))
        XCTAssertTrue(strokedPathContains(firstStroke, point: CGPoint(x: firstInset.midX, y: firstInset.maxY)))
        XCTAssertFalse(strokedPathContains(firstStroke, point: CGPoint(x: firstInset.maxX, y: firstInset.midY)))

        // Last fragment: right cap + top + bottom stroked, left sliced edge open.
        XCTAssertFalse(strokedPathContains(lastStroke, point: CGPoint(x: lastInset.minX, y: lastInset.midY)))
        XCTAssertTrue(strokedPathContains(lastStroke, point: CGPoint(x: lastInset.midX, y: lastInset.minY)))
        XCTAssertTrue(strokedPathContains(lastStroke, point: CGPoint(x: lastInset.midX, y: lastInset.maxY)))
        XCTAssertTrue(strokedPathContains(lastStroke, point: CGPoint(x: lastInset.maxX, y: lastInset.midY)))

        // Single-line pill: all four sides stroked.
        XCTAssertTrue(strokedPathContains(singleStroke, point: CGPoint(x: firstInset.minX, y: firstInset.midY)))
        XCTAssertTrue(strokedPathContains(singleStroke, point: CGPoint(x: firstInset.maxX, y: firstInset.midY)))
        XCTAssertNotEqual(firstStroke.cgPath.boundingBox, lastStroke.cgPath.boundingBox)
    }

    func testSegmentedPillLayoutManagerClearsHoveredPillRangeSafelyOnTextEdits() throws {
        let storage = NSTextStorage()
        let layoutManager = SegmentedPillLayoutManager()
        storage.addLayoutManager(layoutManager)
        let container = NSTextContainer(size: CGSize(width: 300, height: 400))
        layoutManager.addTextContainer(container)

        let styled = MarkdownProseStyler.style(markdown: "Visit [Home](home.md) today", accentColor: .systemBlue)
        storage.setAttributedString(styled.attributedText)
        layoutManager.ensureLayout(for: container)

        let linkRange = try XCTUnwrap(styled.links.first?.range)
        layoutManager.hoveredPillRange = linkRange
        XCTAssertEqual(layoutManager.hoveredPillRange, linkRange)

        // Replacing characters (including shrinking storage below the old hover range) clears hover cleanly.
        storage.beginEditing()
        storage.replaceCharacters(in: NSRange(location: 0, length: storage.length), with: "Hi")
        storage.endEditing()

        XCTAssertNil(layoutManager.hoveredPillRange)

        // Setting an out-of-bounds hover range clamps safely without crashing.
        layoutManager.hoveredPillRange = NSRange(location: 0, length: 50)
        layoutManager.hoveredPillRange = nil
        XCTAssertNil(layoutManager.hoveredPillRange)
    }

    @MainActor
    func testLinkListProjectionCollapsesOnlyAboveFiftyKeepingFirstFivePlusActive() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }

        let store = try WorkspaceStore(rootDirectory: root)
        let now = Date()
        let old = now.addingTimeInterval(-12 * 3600)
        let recent = now.addingTimeInterval(-10 * 60)

        var items: [SegmentedLinkListItem] = []
        for idx in 1...52 {
            let padded = String(format: "%02d", idx)
            let path = "work/item-\(padded).md"
            store.edit(path, text: "# Item \(padded)\nBody\n")
            store.setReviewModifiedAt(idx == 30 ? recent : old, for: path)
            items.append(SegmentedLinkListItem(
                id: UUID(),
                target: "work/item-\(padded).md",
                label: "Item \(padded)",
                alias: nil,
                usesWikilink: false
            ))
        }
        store.beginViewing(token: UUID(), path: "work/item-52.md")

        let options = LinkListDisplayOptions(
            folderSort: .defaultFolder,
            collapseWindow: .oneHour,
            appliesFolderOrdering: true
        )

        // 50 or fewer items never collapse by default.
        let atFifty = LinkListDisplayProjection.project(
            items: Array(items.prefix(50)),
            store: store,
            parentPath: "work.md",
            options: options,
            isExpanded: false,
            now: now
        )
        XCTAssertEqual(atFifty.displayed.count, 50)
        XCTAssertEqual(atFifty.collapsedCount, 0)

        // > 50 items collapse down to the first 5 plus recent (Item 30) and active (Item 52, last edited).
        let collapsed = LinkListDisplayProjection.project(
            items: items,
            store: store,
            parentPath: "work.md",
            options: options,
            isExpanded: false,
            now: now
        )
        XCTAssertEqual(
            collapsed.displayed.map(\.label),
            ["Item 01", "Item 02", "Item 03", "Item 04", "Item 05", "Item 30", "Item 52"]
        )
        XCTAssertEqual(collapsed.collapsedCount, 45)

        // Expanded reveals all items.
        let expanded = LinkListDisplayProjection.project(
            items: items,
            store: store,
            parentPath: "work.md",
            options: options,
            isExpanded: true,
            now: now
        )
        XCTAssertEqual(expanded.displayed.count, 52)
        XCTAssertEqual(expanded.collapsedCount, 0)
    }

    // MARK: - FastMacTextInputTokenizer

    func testFastMacTextInputTokenizerWordSentenceParagraphCharacterAndDocument() throws {
        let tv = MarkdownInputTextView()
        let text = "Hello, world! Next sentence?\nSecond 😀 line"
        tv.text = text
        let tokenizer = FastMacTextInputTokenizer(
            textInput: tv,
            fallback: UITextInputStringTokenizer(textInput: tv)
        )

        func pos(_ offset: Int) throws -> UITextPosition {
            try XCTUnwrap(tv.position(from: tv.beginningOfDocument, offset: offset))
        }
        func textIn(_ range: UITextRange?) -> String? {
            range.flatMap { tv.text(in: $0) }
        }
        func offsetOf(_ position: UITextPosition?) -> Int? {
            position.map { tv.offset(from: tv.beginningOfDocument, to: $0) }
        }

        // Document
        XCTAssertEqual(
            textIn(tokenizer.rangeEnclosingPosition(try pos(0), with: .document, inDirection: .storage(.forward))),
            text
        )
        XCTAssertEqual(
            offsetOf(tokenizer.position(from: try pos(5), toBoundary: .document, inDirection: .storage(.forward))),
            (text as NSString).length
        )
        XCTAssertEqual(
            offsetOf(tokenizer.position(from: try pos(5), toBoundary: .document, inDirection: .storage(.backward))),
            0
        )
        XCTAssertTrue(tokenizer.isPosition(try pos(0), atBoundary: .document, inDirection: .storage(.backward)))
        XCTAssertTrue(tokenizer.isPosition(try pos((text as NSString).length), atBoundary: .document, inDirection: .storage(.forward)))

        // Word (ASCII + punctuation)
        XCTAssertEqual(
            textIn(tokenizer.rangeEnclosingPosition(try pos(2), with: .word, inDirection: .storage(.forward))),
            "Hello"
        )
        XCTAssertEqual(
            textIn(tokenizer.rangeEnclosingPosition(try pos(5), with: .word, inDirection: .storage(.backward))),
            "Hello"
        )
        XCTAssertNil(tokenizer.rangeEnclosingPosition(try pos(5), with: .word, inDirection: .storage(.forward)))
        XCTAssertTrue(tokenizer.isPosition(try pos(5), atBoundary: .word, inDirection: .storage(.forward)))
        XCTAssertTrue(tokenizer.isPosition(try pos(7), atBoundary: .word, inDirection: .storage(.backward)))
        XCTAssertEqual(
            offsetOf(tokenizer.position(from: try pos(0), toBoundary: .word, inDirection: .storage(.forward))),
            5
        )
        XCTAssertEqual(
            offsetOf(tokenizer.position(from: try pos(5), toBoundary: .word, inDirection: .storage(.forward))),
            12
        )
        XCTAssertEqual(
            offsetOf(tokenizer.position(from: try pos(12), toBoundary: .word, inDirection: .storage(.backward))),
            7
        )

        // Sentence
        XCTAssertEqual(
            textIn(tokenizer.rangeEnclosingPosition(try pos(2), with: .sentence, inDirection: .storage(.forward))),
            "Hello, world!"
        )
        XCTAssertEqual(
            textIn(tokenizer.rangeEnclosingPosition(try pos(15), with: .sentence, inDirection: .storage(.forward))),
            "Next sentence?"
        )
        XCTAssertEqual(
            offsetOf(tokenizer.position(from: try pos(2), toBoundary: .sentence, inDirection: .storage(.forward))),
            13
        )
        XCTAssertEqual(
            offsetOf(tokenizer.position(from: try pos(13), toBoundary: .sentence, inDirection: .storage(.forward))),
            28
        )
        XCTAssertEqual(
            offsetOf(tokenizer.position(from: try pos(28), toBoundary: .sentence, inDirection: .storage(.backward))),
            14
        )
        XCTAssertTrue(tokenizer.isPosition(try pos(13), atBoundary: .sentence, inDirection: .storage(.forward)))
        XCTAssertTrue(tokenizer.isPosition(try pos(14), atBoundary: .sentence, inDirection: .storage(.backward)))

        // Paragraph
        XCTAssertEqual(
            textIn(tokenizer.rangeEnclosingPosition(try pos(2), with: .paragraph, inDirection: .storage(.forward))),
            "Hello, world! Next sentence?"
        )
        XCTAssertEqual(
            textIn(tokenizer.rangeEnclosingPosition(try pos(30), with: .paragraph, inDirection: .storage(.forward))),
            "Second 😀 line"
        )
        XCTAssertEqual(
            offsetOf(tokenizer.position(from: try pos(2), toBoundary: .paragraph, inDirection: .storage(.forward))),
            28
        )
        XCTAssertEqual(
            offsetOf(tokenizer.position(from: try pos(35), toBoundary: .paragraph, inDirection: .storage(.backward))),
            29
        )
        XCTAssertTrue(tokenizer.isPosition(try pos(29), atBoundary: .paragraph, inDirection: .storage(.backward)))
        XCTAssertTrue(tokenizer.isPosition(try pos(28), atBoundary: .paragraph, inDirection: .storage(.forward)))

        // Character (emoji surrogate pair at UTF-16 offset 36..38)
        let emojiStart = (text as NSString).range(of: "😀").location
        XCTAssertEqual(
            textIn(tokenizer.rangeEnclosingPosition(try pos(emojiStart), with: .character, inDirection: .storage(.forward))),
            "😀"
        )
        XCTAssertEqual(
            offsetOf(tokenizer.position(from: try pos(emojiStart), toBoundary: .character, inDirection: .storage(.forward))),
            emojiStart + 2
        )
        XCTAssertEqual(
            offsetOf(tokenizer.position(from: try pos(emojiStart + 2), toBoundary: .character, inDirection: .storage(.backward))),
            emojiStart
        )
        XCTAssertFalse(tokenizer.isPosition(try pos(emojiStart + 1), atBoundary: .character, inDirection: .storage(.forward)))

        #if targetEnvironment(macCatalyst)
        XCTAssertTrue(tv.tokenizer is FastMacTextInputTokenizer)
        #endif
    }

    func testFastMacTextInputTokenizerGraphemesNFDNonBMPAndCRLF() throws {
        let tv = MarkdownInputTextView()
        let tokenizer = FastMacTextInputTokenizer(
            textInput: tv,
            fallback: UITextInputStringTokenizer(textInput: tv)
        )

        func pos(_ offset: Int) throws -> UITextPosition {
            try XCTUnwrap(tv.position(from: tv.beginningOfDocument, offset: offset))
        }
        func textIn(_ range: UITextRange?) -> String? {
            range.flatMap { tv.text(in: $0) }
        }
        func offsetOf(_ position: UITextPosition?) -> Int? {
            position.map { tv.offset(from: tv.beginningOfDocument, to: $0) }
        }

        // 1. Multi-scalar emoji grapheme clusters (variation selector & ZWJ sequence)
        let emojiText = "A❤️B👨‍👩‍👧‍👦C"
        tv.text = emojiText
        let heartRange = (emojiText as NSString).range(of: "❤️")
        let familyRange = (emojiText as NSString).range(of: "👨‍👩‍👧‍👦")
        XCTAssertEqual(heartRange.length, 2)
        XCTAssertEqual(familyRange.length, 11)

        XCTAssertEqual(
            textIn(tokenizer.rangeEnclosingPosition(try pos(heartRange.location), with: .character, inDirection: .storage(.forward))),
            "❤️"
        )
        XCTAssertEqual(
            offsetOf(tokenizer.position(from: try pos(heartRange.location), toBoundary: .character, inDirection: .storage(.forward))),
            NSMaxRange(heartRange)
        )
        XCTAssertEqual(
            offsetOf(tokenizer.position(from: try pos(NSMaxRange(heartRange)), toBoundary: .character, inDirection: .storage(.backward))),
            heartRange.location
        )
        XCTAssertFalse(tokenizer.isPosition(try pos(heartRange.location + 1), atBoundary: .character, inDirection: .storage(.forward)))

        XCTAssertEqual(
            textIn(tokenizer.rangeEnclosingPosition(try pos(familyRange.location), with: .character, inDirection: .storage(.forward))),
            "👨‍👩‍👧‍👦"
        )
        XCTAssertEqual(
            offsetOf(tokenizer.position(from: try pos(familyRange.location), toBoundary: .character, inDirection: .storage(.forward))),
            NSMaxRange(familyRange)
        )
        XCTAssertEqual(
            offsetOf(tokenizer.position(from: try pos(NSMaxRange(familyRange)), toBoundary: .character, inDirection: .storage(.backward))),
            familyRange.location
        )
        XCTAssertFalse(tokenizer.isPosition(try pos(familyRange.location + 2), atBoundary: .character, inDirection: .storage(.forward)))

        // 2. NFD combining mark word ("cafe\u{0301}s") and non-BMP letters ("𝐀𝐁")
        let wordText = "cafe\u{0301}s 𝐀𝐁!"
        tv.text = wordText
        XCTAssertEqual(
            textIn(tokenizer.rangeEnclosingPosition(try pos(1), with: .word, inDirection: .storage(.forward))),
            "cafe\u{0301}s"
        )
        XCTAssertEqual(
            offsetOf(tokenizer.position(from: try pos(0), toBoundary: .word, inDirection: .storage(.forward))),
            6
        )
        XCTAssertEqual(
            offsetOf(tokenizer.position(from: try pos(6), toBoundary: .word, inDirection: .storage(.backward))),
            0
        )
        XCTAssertEqual(
            textIn(tokenizer.rangeEnclosingPosition(try pos(7), with: .word, inDirection: .storage(.forward))),
            "𝐀𝐁"
        )
        XCTAssertEqual(
            offsetOf(tokenizer.position(from: try pos(7), toBoundary: .word, inDirection: .storage(.forward))),
            11
        )
        XCTAssertEqual(
            offsetOf(tokenizer.position(from: try pos(11), toBoundary: .word, inDirection: .storage(.backward))),
            7
        )

        // 3. Sentence trailing horizontal spaces before newline ("Hello   \nWorld")
        tv.text = "Hello   \nWorld"
        XCTAssertEqual(
            offsetOf(tokenizer.position(from: try pos(5), toBoundary: .sentence, inDirection: .storage(.forward))),
            8
        )
        XCTAssertEqual(
            offsetOf(tokenizer.position(from: try pos(8), toBoundary: .sentence, inDirection: .storage(.forward))),
            14
        )

        // 4. CRLF sentence boundaries ("Hello.\r\nWorld.")
        tv.text = "Hello.\r\nWorld."
        XCTAssertEqual(
            textIn(tokenizer.rangeEnclosingPosition(try pos(2), with: .sentence, inDirection: .storage(.forward))),
            "Hello."
        )
        XCTAssertNil(tokenizer.rangeEnclosingPosition(try pos(6), with: .sentence, inDirection: .storage(.forward)))
        XCTAssertNil(tokenizer.rangeEnclosingPosition(try pos(7), with: .sentence, inDirection: .storage(.forward)))
        XCTAssertEqual(
            textIn(tokenizer.rangeEnclosingPosition(try pos(8), with: .sentence, inDirection: .storage(.forward))),
            "World."
        )
        XCTAssertEqual(
            offsetOf(tokenizer.position(from: try pos(6), toBoundary: .sentence, inDirection: .storage(.forward))),
            14
        )
    }
}
