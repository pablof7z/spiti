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
}
