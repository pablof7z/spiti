import XCTest
@testable import HouseholdNotes

final class LiveCursorTests: XCTestCase {
    func testProjectsOnlyStableUTF16Ranges() {
        let shared = "a🙂cdef"
        XCTAssertNil(LiveCursor.project(2..<2, from: shared, to: shared))
        XCTAssertEqual(LiveCursor.project(1..<3, from: shared, to: shared), 1..<3)
        XCTAssertEqual(LiveCursor.project(5..<6, from: shared, to: "a🙂cXYZdef"), 8..<9)
        XCTAssertNil(LiveCursor.project(1..<6, from: shared, to: "a🙂cXYZdef"))
        XCTAssertNil(LiveCursor.project(3..<3, from: shared, to: "a🙂Xdef"))
    }

    func testPendingInsertionAndAmbiguousText() {
        XCTAssertEqual(LiveCursor.project(5..<5, from: "abcdXYZef", to: "abcdef",
                                          collapseInsertedCaret: true), 4..<4)
        XCTAssertNil(LiveCursor.project(2..<2, from: "aaaa", to: "aaaaa"))
        XCTAssertNil(LiveCursor.project(1..<2, from: "aé", to: "ae\u{301}"))
    }

    func testRangeWaitsForItsExactRevision() {
        let range = LiveRange(revision: 2, start: 1, end: 2)
        XCTAssertNil(LiveCursor.visibleRange(range, revision: 1, shared: "abc", displayed: "abc"))
        XCTAssertEqual(LiveCursor.visibleRange(range, revision: 2, shared: "abc", displayed: "abc"), 1..<2)
        XCTAssertNil(LiveCursor.visibleRange(range, revision: 3, shared: "abc", displayed: "abc"))
    }
    func testFrontmatterChangesKeepBodyCaretsAndHighlightsAligned() {
        let shared = NoteDocument("---\nPlace: Αθήνα 🌿\n---\na🙂b")
        let displayed = NoteDocument("---\nPlace: Garden\nNew: yes\n---\na🙂b")
        let offset = shared.bodyOffset
        XCTAssertGreaterThan(offset, 10)
        XCTAssertEqual(LiveCursor.sharedDocumentRange(0..<0, displayedBody: displayed.body, shared: shared),
                       offset..<offset)
        XCTAssertEqual(LiveCursor.sharedDocumentRange(1..<3, displayedBody: displayed.body, shared: shared),
                       (offset + 1)..<(offset + 3))
        XCTAssertEqual(LiveCursor.visibleBodyRange(LiveRange(revision: 7, start: offset + 1, end: offset + 3),
                                                  revision: 7, shared: shared, displayed: displayed), 1..<3)
        let prefix = AuthoredRange(author: "Alex", range: 3..<(offset - 1))
        let body = AuthoredRange(author: "Alex", range: (offset - 1)..<(offset + 1))
        XCTAssertEqual(LiveCursor.visibleBodyHighlights([prefix, body], shared: shared, displayed: displayed),
                       [AuthoredRange(author: "Alex", range: 0..<1)])
    }

    func testAuthoredTextMovesWithNewEditsAndKeepsItsAuthor() {
        var highlights = LiveEditHighlights()
        highlights.join(at: 1)
        highlights.apply(LiveEdit(revision: 2, splices: [
            LiveSplice(start: 3, removed: 0, inserted: 3),
        ], author: "Marina"))
        highlights.apply(LiveEdit(revision: 3, splices: [
            LiveSplice(start: 0, removed: 0, inserted: 2),
            LiveSplice(start: 4, removed: 1, inserted: 1),
        ], author: nil))
        XCTAssertEqual(highlights.ranges, [
            AuthoredRange(author: "Marina", range: 5..<6),
            AuthoredRange(author: "Marina", range: 7..<8),
        ])
        highlights.apply(LiveEdit(revision: 4, splices: [
            LiveSplice(start: 8, removed: 0, inserted: 2),
        ], author: "Marina"))
        XCTAssertEqual(highlights.ranges.last, AuthoredRange(author: "Marina", range: 7..<10))
        highlights.join(at: 4)
        XCTAssertEqual(highlights.ranges.count, 2)
        highlights.join(at: 6)
        XCTAssertTrue(highlights.ranges.isEmpty)
    }

    func testVisibleHighlightsSurviveTypingBeforeTheMatchingRevisionArrives() {
        let marker = AuthoredRange(author: "Marina", range: 0..<4)
        XCTAssertEqual(LiveCursor.projectHighlights([marker], from: "Oats and te", to: "Oats and tea"), [marker])
        XCTAssertEqual(LiveCursor.projectHighlights([marker], from: "Oats and tea", to: "Oats and teaa"), [marker])
        XCTAssertEqual(LiveCursor.projectHighlights([marker], from: "Oats and tea", to: "Oats, and tea"), [marker])
        XCTAssertEqual(LiveCursor.projectHighlights([marker], from: "Oats and tea", to: "Oxts and tea"), [
            AuthoredRange(author: "Marina", range: 0..<1),
            AuthoredRange(author: "Marina", range: 2..<4),
        ])
    }

}
