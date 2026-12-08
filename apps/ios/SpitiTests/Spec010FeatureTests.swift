import Foundation
import UIKit
import XCTest
@testable import Spiti

final class Spec010FeatureTests: XCTestCase {
    func testNoteDocumentDueDateParsingAndEditing() throws {
        // Unquoted YAML ISO date
        let unquoted = "---\ndue: 2026-12-10\n---\nPay electric bill"
        let doc1 = NoteDocument(unquoted)
        XCTAssertEqual(doc1.dueDateString, "2026-12-10")
        XCTAssertNotNil(doc1.dueDate)
        XCTAssertFalse(doc1.hasUnsupportedProperties)
        XCTAssertTrue(doc1.customProperties.isEmpty)

        // Quoted ISO date
        let quoted = "---\ndue: \"2026-12-11\"\n---\nCall plumber"
        let doc2 = NoteDocument(quoted)
        XCTAssertEqual(doc2.dueDateString, "2026-12-11")

        // Set and clear due date cleanly
        let added = try NoteDocument("Grocery run").settingDueDate("2026-12-12")
        XCTAssertTrue(added.contains("due: 2026-12-12"))
        XCTAssertEqual(NoteDocument(added).dueDateString, "2026-12-12")
        let cleared = try NoteDocument(added).settingDueDate(nil)
        XCTAssertNil(NoteDocument(cleared).dueDateString)
        XCTAssertEqual(cleared, "Grocery run")

        // Reject invalid dates
        XCTAssertFalse(NoteDocument.isValidISODate("2026-02-30"))
        XCTAssertFalse(NoteDocument.isValidISODate("12-10-2026"))
        XCTAssertThrowsError(try NoteDocument("Note").settingDueDate("2026-99-99"))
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

    func testLiveEditHighlightsDiffAndCursorProjection() {
        var highlights = LiveEditHighlights()
        let old = "Hello world"
        let new = "Hello Marina world"
        let splice = TextSplice.diff(from: old, to: new)!
        highlights.apply(splice: splice, author: "Marina")
        XCTAssertEqual(highlights.ranges, [AuthoredRange(author: "Marina", range: 6..<13)])

        let projected = LiveCursor.project(11..<11, from: old, to: new)
        XCTAssertEqual(projected, 18..<18)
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

        store.edit("README.md", text: "Household Home\nOverview #home")
        store.edit("taxes.md", text: "---\ndue: \(inTwoDays)\n---\nFile taxes\nSend PDF to accountant #finance")
        store.edit("far-future.md", text: "---\ndue: \(inTwentyDays)\n---\nFar future\nNot due this week")
        let contactPath = store.createContact(
            name: "Maria Garcia",
            phone: "+1-555-0142",
            email: "maria@example.com",
            role: "Plumber",
            notes: "Great work #plumber #home"
        )
        XCTAssertEqual(contactPath, "crm/maria-garcia.md")

        let index = store.index
        let upcoming = index.upcomingDueItems(withinDays: 7, now: today, calendar: calendar)
        XCTAssertEqual(upcoming.map(\.path), ["taxes.md"])

        XCTAssertEqual(index.contacts.map(\.path), ["crm/maria-garcia.md"])
        XCTAssertEqual(index.contacts.first?.phone, "+1-555-0142")

        // Workspace-wide hashtag search finds both README.md and crm/maria-garcia.md for #home
        let homeTagged = index.search(query: "", selectedTag: "home") { store.text(for: $0) }
        XCTAssertEqual(Set(homeTagged.map(\.path)), Set(["README.md", "crm/maria-garcia.md"]))

        // Directory cards under README.md exclude README.md itself and /crm/ contacts
        let cards = index.directoryCards(forReadmePath: "README.md")
        XCTAssertEqual(Set(cards.map(\.path)), Set(["taxes.md", "far-future.md"]))

        // Companion directory cards under a leaf note like something.md list files inside /something/
        store.edit("something.md", text: "Something\nParent note")
        store.edit("something/child.md", text: "Child Note\nInside something")
        store.edit("something/nested/README.md", text: "Nested Folder\nInside something/nested")
        let updatedIndex = store.index
        let rootCards = updatedIndex.directoryCards(forDocumentPath: "README.md")
        XCTAssertEqual(Set(rootCards.map(\.path)), Set(["taxes.md", "far-future.md", "something.md"]))
        let somethingCards = updatedIndex.directoryCards(forDocumentPath: "something.md")
        XCTAssertEqual(Set(somethingCards.map(\.path)), Set(["something/child.md", "something/nested/README.md"]))
        let somethingFiltered = updatedIndex.directoryCards(
            forDocumentPath: "something.md",
            excludingLinkedInBody: "# Something\n\n* [Child Note](something/child.md)\n"
        )
        XCTAssertEqual(Set(somethingFiltered.map(\.path)), Set(["something/nested/README.md"]))
        XCTAssertTrue(updatedIndex.directoryCards(forDocumentPath: "crm/maria-garcia.md").isEmpty)

        // Binary asset round-trip through WorkspaceStore
        let sampleBytes = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x01, 0x02, 0xFF, 0xD9])
        try store.saveAsset(path: "assets/test-photo.jpg", data: sampleBytes)
        XCTAssertEqual(store.assetData(for: "assets/test-photo.jpg"), sampleBytes)
    }

    @MainActor
    func testRecentItemsExcludesCRMEntriesWhenRequested() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try WorkspaceStore(rootDirectory: dir)
        store.edit("README.md", text: "# Household Home\nOverview")
        store.edit("notes/roof.md", text: "# Roof repair\nCheck gutters")
        store.edit("crm/README.md", text: "# Contacts\nDirectory notes")
        _ = store.createContact(
            name: "Maria Garcia",
            phone: "+1-555-0142",
            email: "maria@example.com",
            role: "Plumber",
            notes: "Great work"
        )

        let index = store.index
        let recentWithoutCRM = index.recentItems(limit: 25, excludingPinned: true, excludingCRM: true)
        XCTAssertEqual(Set(recentWithoutCRM.map(\.path)), Set(["README.md", "notes/roof.md"]))
        XCTAssertFalse(recentWithoutCRM.contains(where: { $0.path.lowercased().hasPrefix("crm/") }))

        let allRecent = index.recentItems(limit: 25, excludingPinned: true)
        XCTAssertTrue(allRecent.contains(where: { $0.path == "crm/maria-garcia.md" }))
    }
}
