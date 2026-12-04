import Foundation
import XCTest
@testable import HouseholdNotes

@MainActor
final class ReviewTests: XCTestCase {
    func testReviewSurvivesReopenAndResolutionPreservesNewTyping() throws {
        let disk = TestDisk()
        let store = try disk.open()
        let id = UUID()
        let review = Review(reviewID: UUID(), baseText: "milk", headText: "bread", submittedText: "oats")
        try store.apply(Exchange(receipt: nil,
                          notes: [SharedNote(noteID: id, revision: 3, body: "bread", reviews: [review])]), confirming: nil)
        let reopened = try disk.open()
        XCTAssertEqual(reopened.note(id)?.reviews, [review])
        XCTAssertTrue(try reopened.queueResolution(review, on: id))
        let sent = try XCTUnwrap(reopened.prepareMutation())
        XCTAssertEqual(sent.expectedRevision, 3)
        reopened.edit(id, text: "bread and oats")
        try reopened.apply(ack(sent, revision: 4, body: "bread"), confirming: sent)
        XCTAssertEqual(reopened.text(for: id), "bread and oats")
        XCTAssertEqual(try reopened.prepareMutation()?.base, .revision(3))
        XCTAssertEqual(reopened.note(id)?.reviews, [])
    }

    func testStaleResolutionRequiresAnotherExplicitAction() throws {
        let disk = TestDisk()
        let store = try disk.open()
        let id = UUID()
        let review = Review(reviewID: UUID(), baseText: "milk", headText: "bread", submittedText: "oats")
        try store.apply(Exchange(receipt: nil,
                                notes: [SharedNote(noteID: id, revision: 3, body: "bread", reviews: [review])]), confirming: nil)
        XCTAssertTrue(try store.queueResolution(review, on: id))
        let sent = try XCTUnwrap(store.prepareMutation())
        try store.discardRejectedMutation(sent, requiresEdit: false)
        XCTAssertNil(try store.prepareMutation())
        XCTAssertEqual(store.note(id)?.reviews, [review])
    }
}
