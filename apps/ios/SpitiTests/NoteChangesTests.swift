import XCTest
@testable import SpitiPlatform
@testable import SpitiMarkdown
@testable import SpitiDesignSystem
import NotesPeer
@testable import Spiti
@testable import SpitiCore

final class NoteChangesTests: XCTestCase {
    func testLineDiffProducesContextHunksAndSkippedLineCounts() {
        let oldText = (1...12).map { "Line \($0)" }.joined(separator: "\n")
        var newLines = (1...12).map { "Line \($0)" }
        newLines[1] = "Line 2 updated"
        newLines[10] = "Line 11 updated"
        let newText = newLines.joined(separator: "\n")

        let hunks = NoteLineDiff.hunks(from: oldText, to: newText, contextLines: 1)
        XCTAssertEqual(hunks.count, 2)
        XCTAssertEqual(hunks[0].skippedBeforeCount, 0)
        XCTAssertTrue(hunks[0].lines.contains(where: { $0.kind == .removed && $0.text == "Line 2" }))
        XCTAssertTrue(hunks[0].lines.contains(where: { $0.kind == .added && $0.text == "Line 2 updated" }))

        XCTAssertGreaterThan(hunks[1].skippedBeforeCount, 0)
        XCTAssertTrue(hunks[1].lines.contains(where: { $0.kind == .removed && $0.text == "Line 11" }))
        XCTAssertTrue(hunks[1].lines.contains(where: { $0.kind == .added && $0.text == "Line 11 updated" }))
    }

    func testInitialVersionDiffMarksAllLinesAdded() {
        let hunks = NoteLineDiff.hunks(from: nil, to: "# Title\nFirst line", contextLines: 2)
        XCTAssertEqual(hunks.count, 1)
        XCTAssertEqual(hunks[0].lines.map(\.kind), [.added, .added])
        XCTAssertEqual(hunks[0].lines.map(\.text), ["# Title", "First line"])
    }

    func testDayGroupingSeparatesTodayYesterdayAndEarlier() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 8, hour: 14, minute: 0))!
        let yesterday = calendar.date(byAdding: .day, value: -1, to: now)!

        let entries = [
            NoteChangeEntry(
                id: "1", timestamp: now.addingTimeInterval(-600), authorID: nil, authorName: "Alex",
                agentSessionID: nil, agentSessionTitle: nil,
                isLocalDevice: true, isFolderSync: false, isRestore: false, isCurrent: true,
                markdown: "A", previousMarkdown: "B", addedLines: 1, removedLines: 1
            ),
            NoteChangeEntry(
                id: "2", timestamp: yesterday, authorID: nil, authorName: "Casey",
                agentSessionID: nil, agentSessionTitle: nil,
                isLocalDevice: false, isFolderSync: false, isRestore: false, isCurrent: false,
                markdown: "B", previousMarkdown: "C", addedLines: 1, removedLines: 1
            ),
            NoteChangeEntry(
                id: "3", timestamp: nil, authorID: nil, authorName: "Folder sync",
                agentSessionID: nil, agentSessionTitle: nil,
                isLocalDevice: false, isFolderSync: true, isRestore: false, isCurrent: false,
                markdown: "C", previousMarkdown: nil, addedLines: 1, removedLines: 0
            ),
        ]

        let groups = NoteChangeDayGroup.group(entries, now: now, calendar: calendar)
        XCTAssertEqual(groups.map(\.title), ["Today", "Yesterday", "Earlier"])
        XCTAssertEqual(groups.map { $0.changes.count }, [1, 1, 1])
    }

    @MainActor
    func testWorkspaceStoreLoadsChangesAndRestoresPreviousVersion() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("spiti-changes-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try WorkspaceStore(rootDirectory: dir)
        try store.setDisplayName("Alex")
        try store.notes.createGroup(name: "Household", displayName: "Alex", localFixture: true)
        try store.reload()

        store.edit("home.md", text: "# Home\nOriginal line")
        let initialChanges = store.noteChanges(for: "home.md")
        XCTAssertEqual(initialChanges.count, 1)
        XCTAssertEqual(initialChanges[0].authorName, "Alex")
        XCTAssertTrue(initialChanges[0].isCurrent)
        XCTAssertTrue(initialChanges[0].isInitialCreation)

        // Restore with different content to ensure restore creates a separate non-coalesced entry.
        try store.restoreVersion(of: "home.md", markdown: "# Home\nRestored line")
        let afterRestore = store.noteChanges(for: "home.md")
        XCTAssertEqual(afterRestore.count, 2)
        XCTAssertTrue(afterRestore[0].isCurrent)
        XCTAssertTrue(afterRestore[0].isRestore)
        XCTAssertEqual(afterRestore[0].authorName, "Alex")
        XCTAssertEqual(afterRestore[0].markdown, "# Home\nRestored line")
        XCTAssertEqual(afterRestore[0].previousMarkdown, "# Home\nOriginal line")
        XCTAssertEqual(afterRestore[0].addedLines, 1)
        XCTAssertEqual(afterRestore[0].removedLines, 1)
        XCTAssertEqual(store.text(for: "home.md"), "# Home\nRestored line")
    }

    @MainActor
    func testAgentSessionChangesPreserveDistinctSessionsAndFormatLabel() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("spiti-agent-changes-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try WorkspaceStore(rootDirectory: dir)
        try store.setDisplayName("Agent")
        try store.notes.createGroup(name: "Household", displayName: "Agent", localFixture: true)
        try store.reload()

        try store.notes.saveNoteWithAgentSession(
            path: "projects/kitchen.md",
            markdown: "# Kitchen\n- Porcelain tiles\n",
            sessionId: "sess-1",
            sessionTitle: "Kitchen tile research"
        )
        try store.notes.saveNoteWithAgentSession(
            path: "projects/kitchen.md",
            markdown: "# Kitchen\n- Porcelain tiles\n- Schedule plumber\n",
            sessionId: "sess-2",
            sessionTitle: "Plumber quotes"
        )

        let changes = store.noteChanges(for: "projects/kitchen.md")
        XCTAssertEqual(changes.count, 2)
        XCTAssertTrue(changes[0].isAgentEdit)
        XCTAssertEqual(changes[0].agentSessionID, "sess-2")
        XCTAssertEqual(changes[0].displayAuthorLabel, "Agent · Plumber quotes")
        XCTAssertEqual(changes[1].agentSessionID, "sess-1")
        XCTAssertEqual(changes[1].displayAuthorLabel, "Agent · Kitchen tile research")
    }

    func testNoteChangeEntryPrefersActorHandleOverSessionTitleWhilePreservingCommitter() {
        let entry = NoteChangeEntry(
            id: "1:1",
            timestamp: Date(),
            authorID: nil,
            authorName: "Pablo (Daemon)",
            agentSessionID: "agy-conv-1",
            agentSessionTitle: "Edit attribution",
            actorSystem: "mosaico",
            actorID: "pk-abc",
            actorHandle: "@yonder-468-agy",
            isLocalDevice: false,
            isFolderSync: false,
            isRestore: false,
            isCurrent: true,
            markdown: "# Note\n",
            previousMarkdown: nil,
            addedLines: 1,
            removedLines: 0
        )
        XCTAssertTrue(entry.isAgentEdit)
        XCTAssertEqual(entry.displayAuthorLabel, "@yonder-468-agy")
        XCTAssertEqual(entry.authorName, "Pablo (Daemon)")

        let fallback = NoteChangeEntry(
            id: "1:2",
            timestamp: Date(),
            authorID: nil,
            authorName: "Pablo (Daemon)",
            agentSessionID: "sess-legacy",
            agentSessionTitle: nil,
            isLocalDevice: false,
            isFolderSync: false,
            isRestore: false,
            isCurrent: false,
            markdown: "# Note\n",
            previousMarkdown: nil,
            addedLines: 1,
            removedLines: 0
        )
        XCTAssertTrue(fallback.isAgentEdit)
        XCTAssertEqual(fallback.displayAuthorLabel, "Agent")
    }
}
