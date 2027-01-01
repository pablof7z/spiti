import Foundation
@testable import SpitiPlatform
@testable import SpitiMarkdown
@testable import SpitiDesignSystem
import NotesPeer
import Observation
import XCTest
@testable import Spiti
@testable import SpitiCore

@MainActor
final class ObservedQueryTests: XCTestCase {
    private func makeTempLocalNotes() throws -> (LocalNotes, URL) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ObservedQueryTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let dbPath = root.appendingPathComponent("workspace.sqlite").path
        let notes = try LocalNotes.open(path: dbPath)
        return (notes, root)
    }

    private nonisolated static func markdown(for path: String, in notes: LocalNotes) -> String? {
        (try? notes.notes())?.first(where: { $0.path == path })?.markdown
    }

    private func waitUntil(
        timeout: Duration = .seconds(3),
        condition: @MainActor () -> Bool
    ) async throws -> Bool {
        let deadline = ContinuousClock.now + timeout
        while !condition() && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        return condition()
    }

    func testInitialValueLoadsSynchronouslyOnInit() throws {
        let (notes, root) = try makeTempLocalNotes()
        defer { try? FileManager.default.removeItem(at: root) }

        _ = try notes.saveNote(path: "note-a.md", markdown: "# Note A\nInitial\n")
        _ = try notes.saveNote(path: "note-b.md", markdown: "# Note B\nInitial\n")

        let noteQuery = ObservedQuery(notes: notes) { localNotes in
            Self.markdown(for: "note-a.md", in: localNotes)
        }
        let catalogQuery = ObservedQuery(notes: notes) { localNotes in
            ((try? localNotes.notes()) ?? []).map(\.path).sorted()
        }

        XCTAssertEqual(noteQuery.value, "# Note A\nInitial\n")
        XCTAssertEqual(catalogQuery.value, ["note-a.md", "note-b.md"])
    }

    func testExternalCommitUpdatesValueWithoutWorkspaceStoreOrSyncCoordinator() async throws {
        let (notes, root) = try makeTempLocalNotes()
        defer { try? FileManager.default.removeItem(at: root) }

        _ = try notes.saveNote(path: "note-a.md", markdown: "# Note A\nInitial\n")
        let observed = ObservedQuery(notes: notes) { localNotes in
            Self.markdown(for: "note-a.md", in: localNotes)
        }
        XCTAssertEqual(observed.value, "# Note A\nInitial\n")

        // Give the detached subscription setup a moment to attach to the Rust watch channel.
        try await Task.sleep(for: .milliseconds(50))

        let updated = "# Note A\nUpdated by agent\n"
        _ = try notes.saveNoteWithAgentSession(
            path: "note-a.md",
            markdown: updated,
            sessionId: "observed-query-test-session",
            sessionTitle: nil
        )

        let didUpdate = try await waitUntil { observed.value == updated }
        XCTAssertTrue(didUpdate, "ObservedQuery must reflect external LocalNotes commits automatically")
        XCTAssertEqual(observed.value, updated)
    }

    func testEquatableDeduplicationSkipsInvalidationForUnrelatedCommit() async throws {
        let (notes, root) = try makeTempLocalNotes()
        defer { try? FileManager.default.removeItem(at: root) }

        _ = try notes.saveNote(path: "note-a.md", markdown: "# Note A\nV1\n")
        _ = try notes.saveNote(path: "note-b.md", markdown: "# Note B\nV1\n")

        let queryA = ObservedQuery(notes: notes) { localNotes in
            Self.markdown(for: "note-a.md", in: localNotes)
        }
        let queryB = ObservedQuery(notes: notes) { localNotes in
            Self.markdown(for: "note-b.md", in: localNotes)
        }

        // Wait for both subscriptions to be live by observing an initial external commit.
        try await Task.sleep(for: .milliseconds(50))
        _ = try notes.saveNoteWithAgentSession(
            path: "note-a.md",
            markdown: "# Note A\nV2\n",
            sessionId: "observed-query-dedup-warmup",
            sessionTitle: nil
        )
        let warmedUp = try await waitUntil { queryA.value == "# Note A\nV2\n" }
        XCTAssertTrue(warmedUp)

        let invalidatedA = LockIsolatedBool()
        withObservationTracking {
            _ = queryA.value
        } onChange: {
            invalidatedA.setTrue()
        }

        // External commit to unrelated note-b.md must update queryB but NOT invalidate queryA.
        _ = try notes.saveNoteWithAgentSession(
            path: "note-b.md",
            markdown: "# Note B\nV2\n",
            sessionId: "observed-query-dedup-unrelated",
            sessionTitle: nil
        )
        let updatedB = try await waitUntil { queryB.value == "# Note B\nV2\n" }
        XCTAssertTrue(updatedB)
        try await Task.sleep(for: .milliseconds(50))

        XCTAssertFalse(
            invalidatedA.value,
            "Commit to unrelated note-b.md must not invalidate observation of note-a.md"
        )

        // Confirm observation DOES fire when note-a.md actually changes.
        _ = try notes.saveNoteWithAgentSession(
            path: "note-a.md",
            markdown: "# Note A\nV3\n",
            sessionId: "observed-query-dedup-related",
            sessionTitle: nil
        )
        let didInvalidateA = try await waitUntil { invalidatedA.value && queryA.value == "# Note A\nV3\n" }
        XCTAssertTrue(didInvalidateA, "Commit to note-a.md must invalidate observation of note-a.md")
    }

    func testRefreshUpdatesSynchronouslyAndDeinitCancelsWithoutRetainCycle() async throws {
        let (notes, root) = try makeTempLocalNotes()
        defer { try? FileManager.default.removeItem(at: root) }

        _ = try notes.saveNote(path: "note-a.md", markdown: "# Note A\nV1\n")

        weak var weakObserved: ObservedQuery<String?>?
        do {
            let observed = ObservedQuery(notes: notes) { localNotes in
                Self.markdown(for: "note-a.md", in: localNotes)
            }
            weakObserved = observed

            // Self-origin saveNote is filtered by subscribeCommitRevisions; refresh() picks it up synchronously.
            _ = try notes.saveNote(path: "note-a.md", markdown: "# Note A\nLocal Edit\n")
            observed.refresh()
            XCTAssertEqual(observed.value, "# Note A\nLocal Edit\n")

            // Exercise the live observation stream before releasing.
            try await Task.sleep(for: .milliseconds(50))
            _ = try notes.saveNoteWithAgentSession(
                path: "note-a.md",
                markdown: "# Note A\nExternal Edit\n",
                sessionId: "observed-query-deinit-session",
                sessionTitle: nil
            )
            let updated = try await waitUntil { observed.value == "# Note A\nExternal Edit\n" }
            XCTAssertTrue(updated)
        }

        XCTAssertNil(weakObserved, "ObservedQuery must deallocate cleanly with zero retain cycle")
    }

    func testReadNoteMarkdownInsideObservedQueryTracksPublishedAndExternalEdits() async throws {
        let (notes, root) = try makeTempLocalNotes()
        defer { try? FileManager.default.removeItem(at: root) }

        _ = try notes.saveNote(path: "guide.md", markdown: "# Guide\nV1\n")
        _ = try notes.createDraft(
            directory: "",
            explicitPath: "scratch.md",
            fallbackSlug: "scratch",
            initialMarkdown: "# Scratch\nDraft body\n"
        )

        let observedPublished = ObservedQuery(notes: notes) { localNotes in
            try? localNotes.readNoteMarkdown(rawPath: "/guide")
        }
        let observedDraft = ObservedQuery(notes: notes) { localNotes in
            try? localNotes.readNoteMarkdown(rawPath: "scratch.md")
        }
        let observedMissing = ObservedQuery(notes: notes) { localNotes in
            try? localNotes.readNoteMarkdown(rawPath: "/does-not-exist")
        }

        XCTAssertEqual(observedPublished.value, "# Guide\nV1\n")
        XCTAssertEqual(observedDraft.value, "# Scratch\nDraft body\n")
        XCTAssertNil(observedMissing.value)

        try await Task.sleep(for: .milliseconds(50))

        let updated = "# Guide\nV2 from external commit\n"
        _ = try notes.saveNoteWithAgentSession(
            path: "guide.md",
            markdown: updated,
            sessionId: "observed-query-read-markdown-session",
            sessionTitle: nil
        )

        let didUpdate = try await waitUntil { observedPublished.value == updated }
        XCTAssertTrue(didUpdate, "ObservedQuery using readNoteMarkdown must update on external commits")
        XCTAssertEqual(observedPublished.value, updated)
    }
}

private final class LockIsolatedBool: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false

    var value: Bool {
        lock.lock()
        defer { lock.unlock() }
        return flag
    }

    func setTrue() {
        lock.lock()
        flag = true
        lock.unlock()
    }
}
