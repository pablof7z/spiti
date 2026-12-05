import XCTest
@testable import HouseholdNotes

final class LiveSessionTests: XCTestCase {
    @MainActor
    func testExpiredPeerClearsAndReconnectRepublishesSelection() async throws {
        let reconnect = expectation(description: "reconnected")
        let marker = expectation(description: "marker received")
        let expired = expectation(description: "marker expired")
        let republish = expectation(description: "selection republished")
        let local = UUID()
        let remote = UUID()
        let range = LiveRange(revision: 1, start: 0, end: 0)
        var sockets: [AsyncThrowingStream<Data, Error>.Continuation] = []
        let session = LiveNoteSession { request in
            XCTAssertEqual(request.url?.absoluteString, "wss://notes-staging.f7z.io/v1/live")
            let (events, continuation) = AsyncThrowingStream<Data, Error>.makeStream()
            var iterator = events.makeAsyncIterator()
            let number = sockets.count
            sockets.append(continuation)
            return LiveSocket(send: { bytes in
                let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
                if payload["type"] as? String == "join" {
                    continuation.yield(Data(#"{"type":"joined","revision":1,"peerID":"\#(local)"}"#.utf8))
                    if number == 0 {
                        continuation.yield(Data(#"{"type":"changed","revision":2,"splices":[{"start":0,"removed":0,"inserted":3}],"author":"Marina"}"#.utf8))
                        continuation.yield(Data(#"{"type":"changed","revision":3,"splices":[{"start":3,"removed":0,"inserted":1}],"author":"Marina"}"#.utf8))
                        continuation.yield(Data(#"{"type":"peer","peerID":"\#(remote)","name":"Marina","editing":true,"range":null,"leaseMS":500}"#.utf8))
                    } else { reconnect.fulfill() }
                } else if number == 1, payload["range"] is [String: Any] {
                    republish.fulfill()
                }
            }, receive: {
                guard let frame = try await iterator.next() else { throw SyncFailure.unavailable }
                return frame
            }, close: { continuation.finish() })
        }
        let monitor = Task { @MainActor in
            var hasPeer = false
            for await peers in session.$peers.values {
                if !peers.isEmpty && !hasPeer {
                    XCTAssertEqual(session.highlights(at: 2)?.ranges, [AuthoredRange(author: "Marina", range: 0..<3)])
                    XCTAssertEqual(session.highlights(at: 3)?.ranges, [AuthoredRange(author: "Marina", range: 0..<4)])
                    hasPeer = true
                    marker.fulfill()
                } else if peers.isEmpty && hasPeer {
                    expired.fulfill()
                    break
                }
            }
        }
        session.update(LivePresence(editing: true, range: range))
        let connection = Task { @MainActor in
            await session.run(origin: NotesInvite.stagingOrigin, noteID: UUID(), name: "Alex", token: "fixture") { _, _ in }
        }
        defer {
            connection.cancel()
            monitor.cancel()
        }
        await fulfillment(of: [marker, expired], timeout: 2)
        sockets.first?.finish()
        await fulfillment(of: [reconnect, republish], timeout: 4)
    }
}
