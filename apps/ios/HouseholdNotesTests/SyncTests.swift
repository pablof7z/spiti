import Foundation
import XCTest
@testable import HouseholdNotes

@MainActor
final class SyncTests: XCTestCase {
    func testLostResponseReplaysFrozenMutationAndKeepsLaterText() throws {
        let disk = TestDisk()
        let store = try disk.open()
        let id = try XCTUnwrap(store.createNote())
        store.edit(id, text: "First")
        let first = try XCTUnwrap(store.prepareMutation())
        store.edit(id, text: "First\nLater")
        let reopened = try disk.open()
        XCTAssertEqual(try reopened.prepareMutation(), first)
        try reopened.apply(ack(first, body: "Peer\nFirst"), confirming: first)
        XCTAssertEqual(reopened.text(for: id), "First\nLater")
        let followup = try XCTUnwrap(reopened.prepareMutation())
        XCTAssertEqual(followup.base, .submission(first.mutationID))
        try reopened.apply(ack(followup, revision: 2, body: "Peer\nFirst\nLater"), confirming: followup)
        XCTAssertEqual(reopened.text(for: id), "Peer\nFirst\nLater")
        XCTAssertFalse(reopened.isPending(id))
    }

    func testFailedCheckpointAndWrongReceiptKeepOriginalMutation() throws {
        let disk = TestDisk()
        let store = try disk.open()
        let id = try XCTUnwrap(store.createNote())
        let sent = try XCTUnwrap(store.prepareMutation())
        XCTAssertThrowsError(try store.apply(ack(Mutation(write: id, base: nil, body: ""), body: ""), confirming: sent))
        disk.shouldFail = true
        XCTAssertThrowsError(try store.apply(ack(sent, body: ""), confirming: sent))
        XCTAssertEqual(try store.prepareMutation(), sent)
        XCTAssertEqual(try disk.open().prepareMutation(), sent)
    }

    func testActivationPollsThroughInjectedTransport() async throws {
        let store = try TestDisk().open()
        let id = UUID()
        let arrived = expectation(description: "Catch-up pulled from foreground")
        let coordinator = SyncCoordinator(store: store) { mutation in
            XCTAssertNil(mutation)
            arrived.fulfill()
            return Exchange(receipt: nil, notes: [SharedNote(noteID: id, revision: 1, body: "Peer", reviews: [])])
        }
        coordinator.setActive(true)
        await fulfillment(of: [arrived], timeout: 2)
        XCTAssertEqual(store.text(for: id), "Peer")
        coordinator.setActive(false)
    }
}

func ack(_ mutation: Mutation, revision: Int = 1, body: String, reviews: [Review] = []) -> Exchange {
    Exchange(receipt: Receipt(mutationID: mutation.mutationID, noteID: mutation.noteID,
                              revision: revision, reviewIDs: reviews.map(\.reviewID)),
             notes: [SharedNote(noteID: mutation.noteID, revision: revision, body: body, reviews: reviews)])
}
