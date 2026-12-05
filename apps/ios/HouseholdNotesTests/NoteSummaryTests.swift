import XCTest
@testable import HouseholdNotes

final class NoteSummaryTests: XCTestCase {
    func testDerivesTrimmedTitleAndPreview() {
        let summary = NoteSummary(
            text: "   \n  Weekend groceries  \n\n  Oats and oranges  \nThird line",
            pending: false,
            blocked: false,
            showsApproval: true
        )
        XCTAssertEqual(summary.title, "Weekend groceries")
        XCTAssertEqual(summary.preview, "Oats and oranges")
        XCTAssertEqual(summary.syncIndicator, .none)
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
}
