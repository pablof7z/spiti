import XCTest
import NotesPeer
@testable import Spiti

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
                isLocalDevice: true, isFolderSync: false, isRestore: false, isCurrent: true,
                markdown: "A", previousMarkdown: "B", addedLines: 1, removedLines: 1
            ),
            NoteChangeEntry(
                id: "2", timestamp: yesterday, authorID: nil, authorName: "Casey",
                isLocalDevice: false, isFolderSync: false, isRestore: false, isCurrent: false,
                markdown: "B", previousMarkdown: "C", addedLines: 1, removedLines: 1
            ),
            NoteChangeEntry(
                id: "3", timestamp: nil, authorID: nil, authorName: "Folder sync",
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
        try store.notes?.createGroup(name: "Household", displayName: "Alex", localFixture: true)
        try store.reload()

        store.edit("README.md", text: "# Home\nOriginal line")
        let initialChanges = store.noteChanges(for: "README.md")
        XCTAssertEqual(initialChanges.count, 1)
        XCTAssertEqual(initialChanges[0].authorName, "Alex")
        XCTAssertTrue(initialChanges[0].isCurrent)
        XCTAssertTrue(initialChanges[0].isInitialCreation)

        // Restore with different content to ensure restore creates a separate non-coalesced entry.
        try store.restoreVersion(of: "README.md", markdown: "# Home\nRestored line")
        let afterRestore = store.noteChanges(for: "README.md")
        XCTAssertEqual(afterRestore.count, 2)
        XCTAssertTrue(afterRestore[0].isCurrent)
        XCTAssertTrue(afterRestore[0].isRestore)
        XCTAssertEqual(afterRestore[0].authorName, "Alex")
        XCTAssertEqual(afterRestore[0].markdown, "# Home\nRestored line")
        XCTAssertEqual(afterRestore[0].previousMarkdown, "# Home\nOriginal line")
        XCTAssertEqual(afterRestore[0].addedLines, 1)
        XCTAssertEqual(afterRestore[0].removedLines, 1)
        XCTAssertEqual(store.text(for: "README.md"), "# Home\nRestored line")
    }
}
