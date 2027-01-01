import NotesPeer
@testable import SpitiPlatform
@testable import SpitiMarkdown
@testable import SpitiDesignSystem
import Foundation
import UIKit
import XCTest
@testable import Spiti
@testable import SpitiCore

final class Spec010FeatureTests: XCTestCase {
    func testNoteDocumentDueDateParsingAndEditing() throws {
        // Unquoted YAML ISO date
        let unquoted = "---\ndue: 2026-12-10\n---\nPay electric bill"
        let doc1 = NoteDocument(unquoted)
        XCTAssertEqual(doc1.propertyValue(forKey: "due"), "2026-12-10")
        XCTAssertNotNil(NoteDocument.parseISODate(doc1.propertyValue(forKey: "due") ?? ""))
        XCTAssertFalse(doc1.hasUnsupportedProperties)
        XCTAssertEqual(doc1.userProperties.count, 1)

        // Quoted ISO date
        let quoted = "---\ndue: \"2026-12-11\"\n---\nCall plumber"
        let doc2 = NoteDocument(quoted)
        XCTAssertEqual(doc2.propertyValue(forKey: "due"), "2026-12-11")

        // Set and clear date property cleanly
        let added = try NoteDocument("Grocery run").settingProperty(key: "due", value: "2026-12-12", propertyType: .date)
        XCTAssertTrue(added.contains("due: 2026-12-12"))
        XCTAssertEqual(NoteDocument(added).propertyValue(forKey: "due"), "2026-12-12")
        let cleared = try NoteDocument(added).settingProperty(key: "due", value: nil, propertyType: .date)
        XCTAssertNil(NoteDocument(cleared).propertyValue(forKey: "due"))
        XCTAssertEqual(cleared, "Grocery run")

        // Reject invalid dates
        XCTAssertFalse(NoteDocument.isValidISODate("2026-02-30"))
        XCTAssertFalse(NoteDocument.isValidISODate("12-10-2026"))
    }

    func testHashtagExtractionSkipsHeadingsURLsAndCodeSpans() {
        let body = """
        # Heading Should Not Match
        ## Subheading
        Call plumber #plumber #Home-Repair and check `#not-a-tag`.
        Link [anchor](https://example.com#section) and https://foo.bar/#frag
        Another tag (#urgent) at end #plumber
        """
        let tags = WorkspaceHashtags.extract(from: body)
        XCTAssertEqual(tags, ["plumber", "home-repair", "urgent"])
    }

    func testHashtagsKeepTheFullNonWhitespaceSuffix() {
        let body = "#status/plan #status/needs-decision\t#status/PLAN\n#status/review.v2"
        let spans = WorkspaceHashtags.spans(in: body)
        XCTAssertEqual(spans.map { (body as NSString).substring(with: $0.range) },
                       ["#status/plan", "#status/needs-decision", "#status/PLAN", "#status/review.v2"])
        XCTAssertEqual(WorkspaceHashtags.extract(from: body),
                       ["status/plan", "status/needs-decision", "status/review.v2"])
    }

    func testChecklistAutoSortMovesCheckedToBottomAndPreservesChildren() {
        let body = """
        Shopping
        - [ ] Milk
        - [ ] Bread
          - [ ] Sourdough
        - [ ] Eggs
        """
        let ns = body as NSString
        let breadLoc = ns.range(of: "- [ ] Bread").location
        let result = MarkdownBlocks.toggleAndSortChecklist(in: body, atLineLocation: breadLoc)
        XCTAssertNotNil(result)
        XCTAssertTrue(result?.didReorder == true)
        XCTAssertEqual(result?.body, """
        Shopping
        - [ ] Milk
        - [ ] Eggs
        - [x] Bread
          - [ ] Sourdough
        """)

        // Unchecking Bread moves it cleanly back up into the unchecked section above checked items
        let checkedBody = """
        - [ ] Milk
        - [x] Eggs
        - [x] Bread
        """
        let checkedBreadLoc = (checkedBody as NSString).range(of: "- [x] Bread").location
        let uncheckedResult = MarkdownBlocks.toggleAndSortChecklist(in: checkedBody, atLineLocation: checkedBreadLoc)
        XCTAssertEqual(uncheckedResult?.body, """
        - [ ] Milk
        - [ ] Bread
        - [x] Eggs
        """)
    }

    func testWorkspaceMediaResizesLargeImageWithinBounds() throws {
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 3200, height: 2400))
        let large = renderer.image { ctx in
            UIColor.systemBlue.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 3200, height: 2400))
        }
        let jpeg = try XCTUnwrap(WorkspaceMedia.prepareJPEGData(from: large))
        XCTAssertLessThanOrEqual(jpeg.count, WorkspaceMedia.maxBytes)
        let decoded = try XCTUnwrap(UIImage(data: jpeg))
        XCTAssertLessThanOrEqual(max(decoded.size.width, decoded.size.height), WorkspaceMedia.maxDimension)
    }

    func testAgentPlaybackShowsCursorBeforeTextAndKeepsIdentityAfterLocalEdit() throws {
        func change(handle: String?) -> PeerNoteChange {
            PeerNoteChange(id: "123:42", timestampMs: 0, authorId: nil, authorName: nil,
                agentSessionId: "codex-123", agentSessionTitle: nil,
                actorSystem: nil, actorId: nil, actorHandle: handle, isLocalDevice: false,
                isFolderSync: false, isRestore: false, markdown: "", previousMarkdown: nil,
                addedLines: 0, removedLines: 0)
        }
        let actor = try XCTUnwrap(LiveEditActor(change: change(handle: "@sable")))
        XCTAssertEqual(actor.id, LiveEditActor(change: change(handle: nil))?.id)
        let text = String(repeating: "🏡 café ", count: 15)
        var edits = LiveEditHighlights()
        edits.apply(splice: TextSplice(start: 0, removed: 0, inserted: text.utf16.count),
                    author: actor.name, actor: actor)
        let edit = try XCTUnwrap(edits.ranges.first)
        let start = try XCTUnwrap(edit.started)
        XCTAssertEqual(edit.visibleEnd(at: start, in: text, reduceMotion: false), 0)
        let word = edit.mapped(to: 0..<5)
        XCTAssertEqual(word.visibleEnd(at: start + .milliseconds(350), in: "green", reduceMotion: false), 2)
        XCTAssertEqual(word.visibleEnd(at: start + .seconds(1), in: "green", reduceMotion: false), 5)
        let cursor = edit.visibleEnd(at: start + .seconds(2), in: text, reduceMotion: false)
        XCTAssertGreaterThan(cursor, 0)
        XCTAssertLessThan(cursor, text.utf16.count)
        XCTAssertEqual(cursor, LiveCursor.boundary(atOrBefore: cursor, in: text))
        XCTAssertEqual(edit.visibleEnd(at: start, in: text, reduceMotion: true), text.utf16.count)
        XCTAssertEqual(edit.visibleEnd(at: start + .seconds(10), in: text, reduceMotion: false), text.utf16.count)
        edits.apply(splice: TextSplice(start: 3, removed: 0, inserted: 2), author: nil)
        XCTAssertEqual(edits.ranges.map(\.actor), [actor, actor])
        XCTAssertEqual(edits.ranges.map(\.showsActor), [false, true])
    }

    func testOnlyLatestEditShowsEachActorAfterOrderedAndSingleSpliceEdits() throws {
        func actor(_ id: String) throws -> LiveEditActor {
            let change = PeerNoteChange(id: id, timestampMs: 0, authorId: nil, authorName: nil,
                agentSessionId: id, agentSessionTitle: nil, actorSystem: "test", actorId: id,
                actorHandle: "@\(id)", isLocalDevice: false, isFolderSync: false, isRestore: false,
                markdown: "", previousMarkdown: nil, addedLines: 0, removedLines: 0)
            return try XCTUnwrap(LiveEditActor(change: change))
        }
        let first = try actor("first")
        let second = try actor("second")
        var edits = LiveEditHighlights()
        let targets = [EditTarget(start: 4, end: 7, inserted: 5)]
        XCTAssertTrue(edits.apply(targets: targets, from: "red sky", to: "red cloud", batch: "batch", actor: first))

        edits.apply(splice: TextSplice(start: 0, removed: 3, inserted: 4), author: first.name, actor: first)
        edits.apply(splice: TextSplice(start: 4, removed: 0, inserted: 1), author: second.name, actor: second)
        edits.finishPlayback()
        XCTAssertEqual(edits.ranges.map(\.actor), [first, second, first])
        XCTAssertEqual(edits.ranges.map(\.showsActor), [true, true, false])

        edits.apply(splice: TextSplice(start: 10, removed: 1, inserted: 0), author: first.name, actor: first)
        XCTAssertEqual(edits.ranges.map(\.actor), [first, second, first, first])
        XCTAssertEqual(edits.ranges.map(\.showsActor), [false, true, false, true])
        XCTAssertTrue(edits.ranges.last?.range.isEmpty == true)
    }

    func testOrderedAgentEditsKeepSeparateRangesAndPlayInCommandOrder() throws {
        let change = PeerNoteChange(id: "batch", timestampMs: 0, authorId: nil, authorName: nil,
            agentSessionId: "session", agentSessionTitle: nil, actorSystem: "test", actorId: "agent",
            actorHandle: "@actor", isLocalDevice: false, isFolderSync: false, isRestore: false,
            markdown: "", previousMarkdown: nil, addedLines: 0, removedLines: 0)
        let actor = try XCTUnwrap(LiveEditActor(change: change))
        let targets = [EditTarget(start: 11, end: 15, inserted: 5), EditTarget(start: 3, end: 6, inserted: 1)]
        var highlights = LiveEditHighlights()
        let old = "🏠 red and blue"
        let new = "🏠 X and green"
        XCTAssertTrue(highlights.apply(targets: targets, from: old, to: new, batch: change.id, actor: actor))
        XCTAssertEqual(highlights.ranges.map(\.range), [3..<4, 9..<14])
        XCTAssertEqual(highlights.ranges.compactMap { $0.step?.index }, [1, 0])
        let first = try XCTUnwrap(highlights.ranges.last?.step)
        XCTAssertLessThan(first.arrives, try XCTUnwrap(highlights.ranges.first?.started))
        let saved = highlights
        XCTAssertFalse(highlights.apply(targets: targets, from: old, to: "🏠 X and extra green", batch: "other", actor: actor))
        XCTAssertEqual(highlights, saved)
        highlights.finishPlayback()
        XCTAssertEqual(highlights.ranges.map(\.showsActor), [true, false])
        XCTAssertEqual(highlights.ranges.compactMap(\.actor), [actor, actor])
    }

    @MainActor
    func testLaterDeletionStaysReadableDuringPlaybackAndLocalInputShowsCommittedText() {
        let now = ContinuousClock.now
        let editor = MarkdownInputTextView()
        editor.frame = CGRect(x: 0, y: 0, width: 350, height: 280)
        editor.text = "Green.\nDone."
        let overlay = CollaboratorMarkerOverlay(textView: editor)
        overlay.frame = editor.bounds
        editor.addSubview(overlay)
        let step = EditPlaybackStep(batch: "test", index: 1, arrives: now + .seconds(2),
                                    departs: nil, previousText: "A paragraph awaiting deletion.\n", committedBody: editor.text)
        let mark = AuthoredRange(author: "@editor", range: 7..<7, started: now + .seconds(3), step: step)
        overlay.update(markers: [], highlights: [mark])
        let preview = editor.subviews.compactMap { $0 as? UITextView }.first
        XCTAssertEqual(preview?.text, "Green.\nA paragraph awaiting deletion.\nDone.")
        XCTAssertEqual(editor.text, "Green.\nDone.")
        overlay.localInputBegan()
        XCTAssertNil(preview?.superview)
        XCTAssertEqual(editor.text, "Green.\nDone.")
    }

    func testBatchRelocatesBothSelectionEndpointsAcrossUnchangedText() {
        let now = ContinuousClock.now
        func mark(_ range: Range<Int>, _ index: Int, _ old: String) -> AuthoredRange {
            AuthoredRange(author: "@editor", range: range,
                          step: EditPlaybackStep(batch: "b", index: index, arrives: now, departs: nil, previousText: old, committedBody: ""))
        }
        let marks = [mark(0..<3, 0, "red"), mark(11..<15, 1, "blue")]
        for selection in [NSRange(location: 7, length: 0), NSRange(location: 5, length: 4)] {
            XCTAssertEqual(LiveCursor.relocate(selection, from: "red middle blue", to: "tan middle gold", using: marks), selection)
        }
        let longer = [mark(0..<6, 0, "red"), mark(14..<18, 1, "blue")]
        XCTAssertEqual(LiveCursor.relocate(NSRange(location: 5, length: 4), from: "red middle blue",
                                           to: "orange middle gold", using: longer), NSRange(location: 8, length: 4))
    }

    @MainActor
    func testMarksArrivingBeforeCommittedTextWaitForTheCorrectParagraphs() throws {
        let now = ContinuousClock.now
        let old = "The red boat crossed the harbor in the rain.\n\nThe ferry left at dawn."
        let committed = "The green boat crossed the harbor in the sunshine.\n\nThe ferry left at noon."
        let actor = try XCTUnwrap(LiveEditActor(change: PeerNoteChange(
            id: "batch", timestampMs: 0, authorId: nil, authorName: nil, agentSessionId: "session",
            agentSessionTitle: nil, actorSystem: nil, actorId: nil, actorHandle: "@actor",
            isLocalDevice: false, isFolderSync: false, isRestore: false,
            markdown: committed, previousMarkdown: old, addedLines: 0, removedLines: 0
        )))
        let targets = [("red", "green"), ("rain", "sunshine"), ("dawn", "noon")].map { from, to in
            let range = (old as NSString).range(of: from)
            return EditTarget(start: UInt32(range.location), end: UInt32(NSMaxRange(range)), inserted: UInt32(to.utf16.count))
        }
        var highlights = LiveEditHighlights()
        XCTAssertTrue(highlights.apply(targets: targets, from: old, to: committed, batch: "b", actor: actor, now: now))
        let editor = MarkdownInputTextView()
        editor.frame = CGRect(x: 0, y: 0, width: 400, height: 240)
        editor.text = old
        let overlay = CollaboratorMarkerOverlay(textView: editor)
        overlay.frame = editor.bounds
        editor.addSubview(overlay)
        overlay.update(markers: [], highlights: highlights.ranges, expectedDisplayText: committed)
        XCTAssertNil(editor.subviews.compactMap { $0 as? UITextView }.first)
        editor.text = committed
        overlay.update(markers: [], highlights: highlights.ranges, expectedDisplayText: committed)
        let preview = try XCTUnwrap(editor.subviews.compactMap { $0 as? UITextView }.first)
        XCTAssertEqual(preview.text, "The green boat crossed the harbor in the rain.\n\nThe ferry left at dawn.")
        overlay.localInputBegan()
    }

    @MainActor
    func testShortDeletionRowKeepsOtherWordTyping() throws {
        let now = ContinuousClock.now
        let editor = MarkdownInputTextView()
        editor.text = "Green. Done."
        let width: CGFloat = 240
        let height = editor.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
        editor.frame = CGRect(x: 0, y: 0, width: width, height: height)
        let overlay = CollaboratorMarkerOverlay(textView: editor)
        overlay.frame = editor.bounds
        editor.addSubview(overlay)
        let first = EditPlaybackStep(batch: "b", index: 0, arrives: now, departs: now + .seconds(2), previousText: "Red", committedBody: editor.text)
        let second = EditPlaybackStep(batch: "b", index: 1, arrives: now + .seconds(2), departs: nil,
                                      previousText: String(repeating: "A deleted paragraph.\n", count: 8), committedBody: editor.text)
        overlay.update(markers: [], highlights: [
            AuthoredRange(author: "@agent", range: 0..<5, started: now, step: first),
            AuthoredRange(author: "@agent", range: 7..<7, started: now + .seconds(3), step: second),
        ])
        let layout = try XCTUnwrap(editor.layoutManager as? SegmentedPillLayoutManager)
        XCTAssertFalse(layout.concealedCharacters.isEmpty)
        XCTAssertNil(editor.subviews.compactMap { $0 as? UITextView }.first)
        overlay.localInputBegan()
        XCTAssertTrue(layout.concealedCharacters.isEmpty)
    }

    @MainActor
    func testFirstProseLineUsesDocumentViewportForPreviewAndRestingBadge() throws {
        let viewport = UIScrollView(frame: CGRect(x: 0, y: 0, width: 350, height: 450))
        let editor = MarkdownInputTextView()
        editor.frame = CGRect(x: 12, y: 160, width: 320, height: 44)
        editor.text = "green"
        viewport.addSubview(editor)
        editor.layoutIfNeeded()
        editor.layoutManager.ensureLayout(for: editor.textContainer)
        let overlay = CollaboratorMarkerOverlay(textView: editor)
        overlay.frame = editor.bounds
        editor.addSubview(overlay)
        let change = PeerNoteChange(id: "batch", timestampMs: 0, authorId: nil, authorName: nil,
            agentSessionId: "session", agentSessionTitle: nil, actorSystem: "test", actorId: "agent",
            actorHandle: "@actor", isLocalDevice: false, isFolderSync: false, isRestore: false,
            markdown: "", previousMarkdown: nil, addedLines: 0, removedLines: 0)
        let actor = try XCTUnwrap(LiveEditActor(change: change))
        func assertBadgeAboveFirstLine() throws {
            func label(in root: UIView) -> UILabel? {
                if let label = root as? UILabel, label.text == "✦ @actor" { return label }
                return root.subviews.lazy.compactMap { label(in: $0) }.first
            }
            let badge = try XCTUnwrap(label(in: viewport))
            let frame = badge.convert(badge.bounds, to: viewport)
            XCTAssertLessThan(frame.minY, editor.frame.minY)
            let top = editor.textInputView.convert(editor.caretRect(for: editor.beginningOfDocument), to: viewport).minY
            XCTAssertLessThanOrEqual(frame.maxY, top)
            XCTAssertTrue(viewport.bounds.contains(frame))
            let bubble = try XCTUnwrap(badge.superview)
            XCTAssertFalse(viewport.hitTest(CGPoint(x: frame.midX, y: frame.midY), with: nil)?.isDescendant(of: bubble) == true)
        }
        overlay.update(markers: [LiveCollaboratorMarker(endpoint: "agent", name: "@actor", editing: true,
                        range: 0..<5, showNameUntil: .now + .seconds(2), actorID: actor.id)], highlights: [])
        try assertBadgeAboveFirstLine()
        overlay.update(markers: [], highlights: [AuthoredRange(author: actor.name, range: 0..<5, actor: actor)])
        try assertBadgeAboveFirstLine()
    }

    func testLiveEditHighlightsDiffAndCursorProjection() {
        var highlights = LiveEditHighlights()
        let old = "Hello world"
        let new = "Hello Marina world"
        let splice = TextSplice.diff(from: old, to: new)!
        highlights.apply(splice: splice, author: "Marina")
        XCTAssertEqual(highlights.ranges, [AuthoredRange(author: "Marina", range: 6..<13)])

        let projected = LiveCursor.project(11..<11, from: old, to: new)
        XCTAssertEqual(projected, 18..<18)

        // Pure deletion records a zero-width deletion cue attributed to the editing agent,
        // and shifts cleanly when earlier text is inserted.
        let afterDelete = "Hello world"
        let deleteSplice = TextSplice.diff(from: new, to: afterDelete)!
        highlights.apply(splice: deleteSplice, author: "@yonder-468-agy")
        XCTAssertEqual(highlights.ranges, [AuthoredRange(author: "@yonder-468-agy", range: 6..<6)])

        let prefixInsert = TextSplice(start: 0, removed: 0, inserted: 3)
        highlights.apply(splice: prefixInsert, author: "Pablo")
        XCTAssertEqual(
            highlights.ranges,
            [
                AuthoredRange(author: "Pablo", range: 0..<3),
                AuthoredRange(author: "@yonder-468-agy", range: 9..<9),
            ]
        )
    }

    @MainActor
    func testWorkspaceIndexHomeFeedContactsDirectoryCardsAndAssets() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try WorkspaceStore(rootDirectory: dir)
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        let inTwoDays = NoteDocument.formatISODate(calendar.date(byAdding: .day, value: 2, to: today)!)
        let inTwentyDays = NoteDocument.formatISODate(calendar.date(byAdding: .day, value: 20, to: today)!)

        store.edit("home.md", text: "Household Home\nOverview #home")
        store.edit("taxes.md", text: "---\ndue: \(inTwoDays)\n---\nFile taxes\nSend PDF to accountant #finance")
        store.edit("far-future.md", text: "---\ndue: \(inTwentyDays)\n---\nFar future\nNot due this week")
        let contactPath = store.createContact(
            name: "Maria Garcia",
            phone: "+1-555-0142",
            email: "maria@example.com",
            role: "Plumber",
            notes: "Great work #plumber #home"
        )
        XCTAssertEqual(contactPath, "contacts/maria-garcia.md")
        XCTAssertTrue(NoteDocument(store.text(for: contactPath)).isContact)

        // Contact outside /contacts/ and non-contact inside /crm/ both follow frontmatter type: contact strictly
        store.edit("projects/dr-patel.md", text: "---\ntype: contact\n\"role\": \"Pediatrician\"\n---\n# Dr. Patel\n#doctor")
        store.edit("crm/not-a-contact.md", text: "# CRM Notes\nRegular note stored under crm/")

        let index = store.index
        XCTAssertEqual(Set(index.calendar.items.map(\.pagePath)), Set(["taxes.md", "far-future.md"]))

        XCTAssertEqual(Set(index.contacts.map(\.path)), Set(["contacts/maria-garcia.md", "projects/dr-patel.md"]))
        XCTAssertEqual(index.contacts.first(where: { $0.path == "contacts/maria-garcia.md" })?.contactPhoneValue, "+1-555-0142")
        XCTAssertFalse(index.isContact(path: "crm/not-a-contact.md"))
        XCTAssertTrue(index.isContact(path: "projects/dr-patel.md"))

        // Workspace-wide hashtag search finds both home.md and contacts/maria-garcia.md for #home
        let homeTagged = index.search(query: "", selectedTag: "home") { store.text(for: $0) }
        XCTAssertEqual(Set(homeTagged.map(\.path)), Set(["home.md", "contacts/maria-garcia.md"]))

        // Directory cards at workspace root ("") exclude contacts (and contact-only dirs like projects/),
        // while surfacing regular root notes and implicit directories that contain visible regular notes (like crm/).
        let cards = index.directoryCards(forDocumentPath: "")
        XCTAssertEqual(Set(cards.map(\.path)), Set(["home.md", "taxes.md", "far-future.md", "crm.md"]))

        // Companion directory cards under a leaf note like something.md list files inside /something/
        store.edit("something.md", text: "Something\nParent note")
        store.edit("something/child.md", text: "Child Note\nInside something")
        store.edit("something/nested.md", text: "Nested Folder\nInside something/nested")
        let updatedIndex = store.index
        let rootCards = updatedIndex.directoryCards(forDocumentPath: "")
        XCTAssertEqual(Set(rootCards.map(\.path)), Set(["home.md", "taxes.md", "far-future.md", "crm.md", "something.md"]))
        let somethingCards = updatedIndex.directoryCards(forDocumentPath: "something.md")
        XCTAssertEqual(Set(somethingCards.map(\.path)), Set(["something/child.md", "something/nested.md"]))
        let somethingFiltered = updatedIndex.directoryCards(
            forDocumentPath: "something.md",
            excludingLinkedInBody: "# Something\n\n* [Child Note](something/child.md)\n"
        )
        XCTAssertEqual(Set(somethingFiltered.map(\.path)), Set(["something/nested.md"]))
        XCTAssertTrue(updatedIndex.directoryCards(forDocumentPath: "contacts/maria-garcia.md").isEmpty)
        XCTAssertTrue(updatedIndex.directoryCards(forDocumentPath: "projects/dr-patel.md").isEmpty)

        // Binary asset round-trip through WorkspaceStore
        let sampleBytes = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x01, 0x02, 0xFF, 0xD9])
        let tmpAsset = dir.appendingPathComponent("test-photo.jpg")
        try sampleBytes.write(to: tmpAsset)
        _ = try store.importAsset(fromFileURL: tmpAsset, atAssetPath: "test-photo.jpg")
        let localURL = try XCTUnwrap(store.localAssetURL(for: "test-photo.jpg"))
        XCTAssertEqual(try Data(contentsOf: localURL), sampleBytes)
    }

    @MainActor
    func testImplicitDirectoriesInDirectoryCardsAndSynthesizedBody() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try WorkspaceStore(rootDirectory: dir)
        store.edit("home.md", text: "# Home\n")
        store.edit("projects/spiti.md", text: "# Spiti+\n")
        store.edit("projects/spiti/Product/Docs/CLI.md", text: "# CLI\nUser manual and command reference for the spiti CLI")
        // Sibling prefix with shared string prefix must not bleed into projects/spiti
        store.edit("projects/spiti-extra/notes.md", text: "# Extra\n")
        // Mixed-case duplicate folder segment must collapse into a single implicit directory
        store.edit("projects/spiti/product/Specs/API.md", text: "# API\n")
        // Contact-only implicit directory must not surface
        store.edit("projects/spiti/People/alice.md", text: "---\ntype: contact\n---\n# Alice\n")
        // Coexisting leaf note with companion directory must never emit a phantom home.md
        store.edit("projects/spiti/Roadmap.md", text: "# Roadmap\n")
        store.edit("projects/spiti/Roadmap/Q1.md", text: "# Q1\n")

        let index = store.index

        // Spiti+ lists both materialized Roadmap.md and implicit Product.md (once), excluding People/ and spiti-extra/
        let spitiCards = index.directoryCards(forDocumentPath: "projects/spiti.md")
        XCTAssertEqual(Set(spitiCards.map(\.path)), Set(["projects/spiti/Product.md", "projects/spiti/Roadmap.md"]))
        XCTAssertEqual(spitiCards.first(where: { $0.path.lowercased() == "projects/spiti/product.md" })?.title, "Product")

        // Product (no backing file) lists implicit Docs.md and Specs.md
        let productCards = index.directoryCards(forDocumentPath: "projects/spiti/Product.md")
        XCTAssertEqual(Set(productCards.map(\.path)), Set([
            "projects/spiti/Product/Docs.md",
            "projects/spiti/Product/Specs.md",
        ]))
        let synthesizedProduct = NoteMarkdown.synthesizedDirectoryBody(
            forDocumentPath: "projects/spiti/Product.md",
            descendants: productCards
        )
        XCTAssertTrue(synthesizedProduct.hasPrefix("# Product\n\n"))
        XCTAssertTrue(synthesizedProduct.contains("[Docs](Product/Docs.md)"))
        XCTAssertTrue(synthesizedProduct.contains("[Specs](Product/Specs.md)"))

        // Docs lists CLI.md directly
        let docsCards = index.directoryCards(forDocumentPath: "projects/spiti/Product/Docs.md")
        XCTAssertEqual(docsCards.map(\.path), ["projects/spiti/Product/Docs/CLI.md"])

        // Deduplication suppresses implicit Product across storage, extensionless, and wikilink forms
        for body in [
            "- [Product](spiti/Product.md)\n",
            "- [Product](spiti/Product)\n",
            "- [[spiti/Product]]\n",
            "- [[spiti/Product|Product Hub]]\n",
        ] {
            let unlinked = index.directoryCards(forDocumentPath: "projects/spiti.md", excludingLinkedInBody: body)
            XCTAssertFalse(
                unlinked.contains(where: { $0.path.lowercased() == "projects/spiti/product.md" }),
                "Expected Product to be deduplicated for body: \(body)"
            )
        }

        // Linking Roadmap.md must not cause Roadmap/Q1.md to synthesize a phantom Roadmap.md
        let unlinkedAfterRoadmap = index.directoryCards(
            forDocumentPath: "projects/spiti.md",
            excludingLinkedInBody: "- [Roadmap](spiti/Roadmap.md)\n- [Product](spiti/Product.md)\n"
        )
        XCTAssertTrue(unlinkedAfterRoadmap.isEmpty, "Unexpected phantom cards: \(unlinkedAfterRoadmap.map(\.path))")
    }

    @MainActor
    func testRecentItemsExcludesContactsWhenRequested() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try WorkspaceStore(rootDirectory: dir)
        store.edit("home.md", text: "# Household Home\nOverview")
        store.edit("notes/roof.md", text: "# Roof repair\nCheck gutters")
        store.edit("crm.md", text: "# CRM Folder\nDirectory notes without contact type")
        store.edit("root-contact.md", text: "---\ntype: contact\n---\n# Root Contact\nLives at workspace root")
        _ = store.createContact(
            name: "Maria Garcia",
            phone: "+1-555-0142",
            email: "maria@example.com",
            role: "Plumber",
            notes: "Great work"
        )

        let index = store.index
        let recentWithoutContacts = index.recentItems(limit: 25, excludingPinned: true, excludingContacts: true)
        XCTAssertEqual(Set(recentWithoutContacts.map(\.path)), Set(["home.md", "notes/roof.md", "crm.md"]))
        XCTAssertFalse(recentWithoutContacts.contains(where: \.isContact))

        let allRecent = index.recentItems(limit: 25, excludingPinned: true)
        XCTAssertTrue(allRecent.contains(where: { $0.path == "contacts/maria-garcia.md" }))
        XCTAssertTrue(allRecent.contains(where: { $0.path == "root-contact.md" }))
    }

    @MainActor
    func testMultiTagFilteringAndBatchSoftDelete() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try WorkspaceStore(rootDirectory: dir)
        store.edit("a.md", text: "# Alpha\n- [ ] Task A #alpha")
        store.edit("b.md", text: "# Beta\n- [ ] Task B #beta")
        store.edit("c.md", text: "# Gamma\n- [ ] Task C #gamma")

        let index = store.index
        let multiSearch = index.search(query: "", selectedTags: ["alpha", "gamma"]) { store.text(for: $0) }
        XCTAssertEqual(Set(multiSearch.map(\.path)), Set(["a.md", "c.md"]))

        try store.softDelete(["a.md", "b.md", "a.md"])
        XCTAssertFalse(store.exists("a.md"))
        XCTAssertFalse(store.exists("b.md"))
        XCTAssertTrue(store.exists("c.md"))
    }

    func testContactMessagingURLsAndLeadingInlinePropertyPromotion() {
        XCTAssertEqual(ContactMessagingURL.call(phone: "+30 697 688-7165")?.absoluteString, "tel:+306976887165")
        XCTAssertEqual(ContactMessagingURL.whatsApp(phone: "+30 697 688-7165")?.absoluteString, "https://wa.me/306976887165")
        XCTAssertEqual(ContactMessagingURL.viber(phone: "+30 697 688-7165")?.absoluteString, "viber://chat?number=%2B306976887165")
        XCTAssertEqual(ContactMessagingURL.sms(phone: "(555) 564-8583")?.absoluteString, "sms:5555648583")
        XCTAssertEqual(ContactMessagingURL.email("kate@example.com")?.absoluteString, "mailto:kate@example.com")
        XCTAssertEqual(ContactMessagingURL.maps(address: "Mama Caffé, Pothia")?.absoluteString, "https://maps.apple.com/?q=Mama%20Caff%C3%A9,%20Pothia")
        XCTAssertNil(ContactMessagingURL.maps(address: "   "))

        let initialSource = "---\n\"phone\": \"+306976887165\"\n---\n# Κατίνα Katina Γιαννούλη\n"
        let doc = NoteDocument(initialSource)

        // Mid-line typing before pressing Return should not promote yet.
        let midLineBody = "# Κατίνα Katina Γιαννούλη\nRole: civil engineer"
        XCTAssertNil(doc.promotingLeadingInlineProperty(in: midLineBody, previousBody: doc.body, isContact: true))

        // Pressing Return after `Role: civil engineer` promotes it cleanly into frontmatter and strips the body line.
        let completedBody = "# Κατίνα Katina Γιαννούλη\nRole: civil engineer\n"
        let promoted = doc.promotingLeadingInlineProperty(in: completedBody, previousBody: midLineBody, isContact: true)
        XCTAssertNotNil(promoted)
        XCTAssertEqual(promoted?.key.lowercased(), "role")
        let updatedDoc = NoteDocument(promoted?.source ?? "")
        XCTAssertEqual(updatedDoc.propertyValue(forKey: "role"), "civil engineer")
        XCTAssertEqual(updatedDoc.propertyValue(forKey: "phone"), "+306976887165")
        XCTAssertEqual(updatedDoc.body, "# Κατίνα Katina Γιαννούλη\n")

        // Prose lines like `Note: call her tomorrow` are NOT promoted.
        let proseBody = "# Κατίνα Katina Γιαννούλη\nNote: call her tomorrow\n"
        XCTAssertNil(doc.promotingLeadingInlineProperty(in: proseBody, previousBody: doc.body, isContact: true))

        // Valid ISO due date promotes as frontmatter due date on regular notes too.
        let noteDoc = NoteDocument("# Kitchen\n")
        let dueBody = "# Kitchen\nDue: 2026-12-20\n"
        let promotedDue = noteDoc.promotingLeadingInlineProperty(in: dueBody, previousBody: noteDoc.body, isContact: false)
        XCTAssertEqual(NoteDocument(promotedDue?.source ?? "").propertyValue(forKey: "due"), "2026-12-20")
        XCTAssertEqual(NoteDocument(promotedDue?.source ?? "").body, "# Kitchen\n")

        // Plain-title new notes (without `# `) promote arbitrary `key: value` lines sequentially on newline.
        let plainDoc = NoteDocument("Property editor UI looks weird\n")
        let typedType = "Property editor UI looks weird\ntype: bug\n"
        let promotedType = plainDoc.promotingLeadingInlineProperty(
            in: typedType,
            previousBody: "Property editor UI looks weird\ntype: bug",
            isContact: false
        )
        XCTAssertNotNil(promotedType)
        let afterType = NoteDocument(promotedType?.source ?? "")
        XCTAssertEqual(afterType.propertyValue(forKey: "type"), "bug")
        XCTAssertEqual(afterType.body, "Property editor UI looks weird\n")

        // DD/MM/YYYY dates right under a plain title promote into frontmatter (ISO when registered as date).
        let typedDue = "Property editor UI looks weird\nDue: 15/07/2027\n"
        let promotedSlashDue = afterType.promotingLeadingInlineProperty(
            in: typedDue,
            previousBody: "Property editor UI looks weird\nDue: 15/07/2027",
            isContact: false,
            registry: PropertyRegistry(wireMap: ["due": "date"])
        )
        XCTAssertEqual(NoteDocument(promotedSlashDue?.source ?? "").propertyValue(forKey: "due"), "2027-07-15")
        XCTAssertEqual(NoteDocument(promotedSlashDue?.source ?? "").propertyValue(forKey: "type"), "bug")
        XCTAssertEqual(NoteDocument(promotedSlashDue?.source ?? "").body, "Property editor UI looks weird\n")
    }
}
