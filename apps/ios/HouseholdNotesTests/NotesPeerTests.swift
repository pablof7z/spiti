import Combine
import Foundation
import NotesPeer
import XCTest
@testable import HouseholdNotes

final class NotesPeerTests: XCTestCase {
    func testNativePeerStoreRecoversSavedMarkdownAndIdentity() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let database = directory.appendingPathComponent("notes.sqlite").path

        func writeNote() throws -> String {
            let notes = try LocalNotes.open(path: database)
            try notes.saveNote(path: "Kitchen/Groceries.md", markdown: "- [ ] Oats")
            try notes.saveNote(path: "Kitchen/Groceries.md", markdown: "- [x] Oats")
            return notes.endpointId()
        }

        let endpoint = try writeNote()
        let reopened = try LocalNotes.open(path: database)
        let note = try XCTUnwrap(reopened.notes().first)
        XCTAssertEqual(note.path, "Kitchen/Groceries.md")
        XCTAssertEqual(note.markdown, "- [x] Oats")
        XCTAssertTrue(note.pending)
        XCTAssertEqual(reopened.endpointId(), endpoint)
    }

    @MainActor
    func testCoordinatorPublishesPresenceOnReceipt() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let a = try WorkspaceStore(rootDirectory: directory.appendingPathComponent("a"))
        let b = try WorkspaceStore(rootDirectory: directory.appendingPathComponent("b"))
        let aNotes = try XCTUnwrap(a.notes)
        let bNotes = try XCTUnwrap(b.notes)
        let aSync = WorkspaceSyncCoordinator(store: a, sharingEnabled: true)
        let bSync = WorkspaceSyncCoordinator(store: b, sharingEnabled: true)
        let path = "README.md"

        try a.setDisplayName("Alex")
        try aNotes.createGroup(name: "Presence experiment", displayName: "Alex", localFixture: true)
        try aNotes.saveNote(path: path, markdown: String(repeating: "Synthetic text. ", count: 15))
        try await aNotes.startPresence()
        try await bNotes.enroll(token: aNotes.issueInvite(name: "Casey"), localFixture: true)
        try await bNotes.synchronize()
        try b.setDisplayName("Casey")
        try a.reload()
        try b.reload()
        aSync.setActive(true)
        bSync.setActive(true)
        defer {
            aSync.setActive(false)
            bSync.setActive(false)
        }

        let joined = expectation(description: "Alex observes Casey viewing")
        let joinSubscription = aSync.$collaborators.first(where: { $0.first?.name == "Casey" })
            .sink { _ in joined.fulfill() }
        aSync.showNote(path, editing: false)
        bSync.showNote(path, editing: false)
        await fulfillment(of: [joined], timeout: 3)
        joinSubscription.cancel()

        let clock = ContinuousClock()
        var samples: [Duration] = []
        for cursor in 1...40 {
            let arrived = expectation(description: "Alex observes cursor at \(cursor)")
            let start = clock.now
            let subscription = aSync.$liveMarkers.first(where: {
                $0.first?.editing == true && $0.first?.range == cursor..<cursor
            }).sink { _ in
                samples.append(start.duration(to: clock.now))
                arrived.fulfill()
            }
            if cursor == 1 {
                bSync.showNote(path, editing: true, selection: cursor..<cursor)
            } else {
                bSync.updateLocalSelection(cursor..<cursor, for: path)
            }
            await fulfillment(of: [arrived], timeout: 3)
            subscription.cancel()
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(samples.count, 40)
        let ordered = samples.sorted()
        if ordered.count == 40 {
            print("Loopback cursor to coordinator, n=40: p50=\(ordered[19]) p95=\(ordered[37]), max=\(ordered[39])")
            XCTAssertLessThan(ordered[37], .milliseconds(200))
        }

        let departed = expectation(description: "Alex observes Casey leaving")
        let leaveSubscription = aSync.$collaborators.first(where: { $0.isEmpty })
            .sink { _ in departed.fulfill() }
        bSync.hideNote(path)
        await fulfillment(of: [departed], timeout: 3)
        leaveSubscription.cancel()
        XCTAssertTrue(aSync.liveMarkers.isEmpty)
        let resumed = expectation(description: "Alex observes Casey after a quick resume")
        let resumeSubscription = aSync.$liveMarkers.first(where: { $0.first?.range == 10..<10 })
            .sink { _ in resumed.fulfill() }
        bSync.setActive(false)
        bSync.setActive(true)
        bSync.showNote(path, editing: true, selection: 10..<10)
        await fulfillment(of: [resumed], timeout: 3)
        resumeSubscription.cancel()
        await bSync.stopSharing()
        await aSync.stopSharing()
    }
}
