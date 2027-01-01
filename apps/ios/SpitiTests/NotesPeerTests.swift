import Combine
@testable import SpitiPlatform
@testable import SpitiMarkdown
@testable import SpitiDesignSystem
import Foundation
import NotesPeer
import Observation
import XCTest
@testable import Spiti
@testable import SpitiCore

@MainActor
private func waitForObserved<T>(
    timeout: Duration = .seconds(5),
    read: @escaping @MainActor () -> T,
    until predicate: @escaping @MainActor (T) -> Bool,
    onValue: (@MainActor (T) -> Void)? = nil
) async -> Bool {
    let deadline = ContinuousClock.now + timeout
    while true {
        var matched = false
        var continuation: CheckedContinuation<Void, Never>?
        var didChangeSynchronously = false
        let current = withObservationTracking {
            read()
        } onChange: {
            Task { @MainActor in
                if let c = continuation {
                    continuation = nil
                    c.resume()
                } else {
                    didChangeSynchronously = true
                }
            }
        }
        onValue?(current)
        if predicate(current) {
            matched = true
        }
        if matched { return true }
        let remaining = ContinuousClock.now.duration(to: deadline)
        if remaining <= .zero { return false }
        if !didChangeSynchronously {
            await withTaskGroup(of: Void.self) { group in
                group.addTask { @MainActor in
                    await withCheckedContinuation { c in
                        if didChangeSynchronously {
                            c.resume()
                        } else {
                            continuation = c
                        }
                    }
                }
                group.addTask {
                    try? await Task.sleep(for: min(remaining, .milliseconds(50)))
                }
                _ = await group.next()
                group.cancelAll()
                await MainActor.run {
                    if let c = continuation {
                        continuation = nil
                        c.resume()
                    }
                }
            }
        }
    }
}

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
        XCTAssertEqual(reopened.endpointId(), endpoint)
    }

    @MainActor
    func testCoordinatorStaysIdleWithoutPollingWhenNothingChanges() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try WorkspaceStore(rootDirectory: directory)
        let notes = store.notes
        try notes.createGroup(name: "Sync status review", displayName: "Alex", localFixture: true)
        try store.reload()
        let sync = WorkspaceSyncCoordinator(store: store, sharingEnabled: true)

        var reloadCount = 0
        store.didUpdateGroupMetadata = { _, _, _ in reloadCount += 1 }
        var statuses: [WorkspaceSyncCoordinator.Status] = []
        sync.setActive(true)
        let reachedSynced = await waitForObserved(
            timeout: .seconds(5),
            read: { sync.status },
            until: { $0 == .synced },
            onValue: { next in
                if statuses.last != next { statuses.append(next) }
            }
        )
        XCTAssertTrue(reachedSynced, "Coordinator reaches synced state")
        let reloadsAtSync = reloadCount
        try await Task.sleep(for: .milliseconds(600))
        await sync.stopSharing()

        XCTAssertEqual(statuses, [.waiting, .synced])
        XCTAssertEqual(reloadCount, reloadsAtSync, "Idle sync must not poll or reload the workspace")
        XCTAssertNil(sync.download.status)
    }

    @MainActor
    func testCoordinatorPushesEditsOverPersistentSyncWithoutDownloadBanner() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let a = try WorkspaceStore(rootDirectory: directory.appendingPathComponent("a"))
        let b = try WorkspaceStore(rootDirectory: directory.appendingPathComponent("b"))
        let aNotes = try XCTUnwrap(a.notes)
        let bNotes = try XCTUnwrap(b.notes)
        let aSync = WorkspaceSyncCoordinator(store: a, sharingEnabled: true)
        let bSync = WorkspaceSyncCoordinator(store: b, sharingEnabled: true)

        try aNotes.createGroup(name: "Persistent edits", displayName: "Alex", localFixture: true)
        try aNotes.saveNote(path: "home.md", markdown: "Initial")
        try await aNotes.startSync()
        try await bNotes.enroll(token: aNotes.issueInvite(name: "Casey"), localFixture: true)
        try a.reload()
        try b.reload()
        aSync.setActive(true)
        bSync.setActive(true)
        defer {
            aSync.setActive(false)
            bSync.setActive(false)
        }

        let bSynced = await waitForObserved(
            timeout: .seconds(8),
            read: { bSync.status },
            until: { $0 == .synced }
        )
        XCTAssertTrue(bSynced, "Casey catches up over persistent sync")
        XCTAssertEqual(try bNotes.notes().first(where: { $0.path == "home.md" })?.markdown, "Initial")

        // Watch for any spurious download banner during a routine edit.
        var sawDownloadBanner = false
        let dlSub = bSync.download.$status.dropFirst().sink { status in
            if status != nil { sawDownloadBanner = true }
        }
        defer { dlSub.cancel() }

        let receivedEdit = expectation(description: "Alex receives Casey's edit without polling")
        a.didReloadFromRemote = { _, updated, _ in
            if updated["home.md"] == "Pushed live" {
                receivedEdit.fulfill()
            }
        }
        try bNotes.saveNote(path: "home.md", markdown: "Pushed live")
        await fulfillment(of: [receivedEdit], timeout: 5)

        XCTAssertFalse(sawDownloadBanner, "Routine edits must never flash Syncing group")
        await aSync.stopSharing()
        await bSync.stopSharing()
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
        let path = "home.md"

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

        aSync.showNote(path, editing: false)
        bSync.showNote(path, editing: false)
        let joined = await waitForObserved(
            timeout: .seconds(3),
            read: { aSync.collaborators },
            until: { $0.first?.name == "Casey" }
        )
        XCTAssertTrue(joined, "Alex observes Casey viewing")

        let clock = ContinuousClock()
        var samples: [Duration] = []
        for cursor in 1...40 {
            let start = clock.now
            if cursor == 1 {
                bSync.showNote(path, editing: true, selection: cursor..<cursor)
            } else {
                bSync.updateLocalSelection(cursor..<cursor, for: path)
            }
            let arrived = await waitForObserved(
                timeout: .seconds(3),
                read: { aSync.liveMarkers },
                until: { $0.first?.editing == true && $0.first?.range == cursor..<cursor }
            )
            XCTAssertTrue(arrived, "Alex observes cursor at \(cursor)")
            if arrived {
                samples.append(start.duration(to: clock.now))
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(samples.count, 40)
        let ordered = samples.sorted()
        if ordered.count == 40 {
            print("Loopback cursor to coordinator, n=40: p50=\(ordered[19]) p95=\(ordered[37]), max=\(ordered[39])")
            XCTAssertLessThan(ordered[37], .milliseconds(200))
        }

        bSync.hideNote(path)
        let departed = await waitForObserved(
            timeout: .seconds(3),
            read: { aSync.collaborators },
            until: { $0.isEmpty }
        )
        XCTAssertTrue(departed, "Alex observes Casey leaving")
        XCTAssertTrue(aSync.liveMarkers.isEmpty)
        bSync.setActive(false)
        bSync.setActive(true)
        bSync.showNote(path, editing: true, selection: 10..<10)
        let resumed = await waitForObserved(
            timeout: .seconds(3),
            read: { aSync.liveMarkers },
            until: { $0.first?.range == 10..<10 }
        )
        XCTAssertTrue(resumed, "Alex observes Casey after a quick resume")
        await bSync.stopSharing()
        await aSync.stopSharing()
    }
}
