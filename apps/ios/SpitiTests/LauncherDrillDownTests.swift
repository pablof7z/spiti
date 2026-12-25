import SpitiPluginKit
import XCTest
@testable import Spiti

@MainActor
final class LauncherDrillDownTests: XCTestCase {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("spiti-drilldown-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    func testCaretBoundaryArbitration() {
        // Empty query always permits both drill-in and drill-out
        XCTAssertTrue(LauncherCaretBoundary.canDrillIn(textLength: 0, selectionStart: 0, selectionEnd: 0))
        XCTAssertTrue(LauncherCaretBoundary.canDrillOut(textLength: 0, selectionStart: 0, selectionEnd: 0))

        // Caret at start: drill-out allowed, drill-in blocked
        XCTAssertFalse(LauncherCaretBoundary.canDrillIn(textLength: 5, selectionStart: 0, selectionEnd: 0))
        XCTAssertTrue(LauncherCaretBoundary.canDrillOut(textLength: 5, selectionStart: 0, selectionEnd: 0))

        // Caret in middle: both blocked so text cursor moves normally
        XCTAssertFalse(LauncherCaretBoundary.canDrillIn(textLength: 5, selectionStart: 2, selectionEnd: 2))
        XCTAssertFalse(LauncherCaretBoundary.canDrillOut(textLength: 5, selectionStart: 2, selectionEnd: 2))

        // Caret at end: drill-in allowed, drill-out blocked
        XCTAssertTrue(LauncherCaretBoundary.canDrillIn(textLength: 5, selectionStart: 5, selectionEnd: 5))
        XCTAssertFalse(LauncherCaretBoundary.canDrillOut(textLength: 5, selectionStart: 5, selectionEnd: 5))

        // Non-collapsed text selection: neither drills
        XCTAssertFalse(LauncherCaretBoundary.canDrillIn(textLength: 5, selectionStart: 0, selectionEnd: 5))
        XCTAssertFalse(LauncherCaretBoundary.canDrillOut(textLength: 5, selectionStart: 0, selectionEnd: 5))
    }

    func testTargetDispositionNestedSplitDrillDownAndSelectionRestoration() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try WorkspaceStore(rootDirectory: dir)

        let parentID = LauncherItem.ID.command(.command(id: CommandID.newNote), typedTitle: nil)
        var session = LauncherCommandOptionsSession(
            commandID: CommandID.newNote,
            title: "New Note",
            systemImage: "square.and.pencil",
            footerVerb: "create",
            baseTarget: .command(id: CommandID.newNote, boundArguments: [NewNoteCommandArgs.directory: .string("/projects/spiti")]),
            parameters: BuiltInExecutableCommands.newNote.parameters,
            boundArguments: [NewNoteCommandArgs.directory: .string("/projects/spiti")],
            dispositionSupport: .allPaneTargets(default: .currentPane),
            parentLauncherItemID: parentID,
            textParameterID: NewNoteCommandArgs.title
        )

        // Root tier shows Execute, Target (with Current Pane badge), and New Note parameters
        let rootRows = session.rows(query: "", catalog: store.commandCatalog, completions: [])
        let targetRow = try XCTUnwrap(rootRows.first(where: { $0.id == LauncherCommandOptionsSession.targetRowID }))
        XCTAssertEqual(targetRow.valueBadge, "Current Pane")
        XCTAssertTrue(targetRow.hasChildren)

        // Drill into Target
        XCTAssertEqual(session.drillIn(row: targetRow, allowExecute: false), .drilled)
        XCTAssertEqual(session.currentTier, .target)

        let targetRows = session.rows(query: "", catalog: store.commandCatalog, completions: [])
        let splitBranch = try XCTUnwrap(targetRows.first(where: { $0.id == LauncherDispositionOptionTree.splitBranchRowID }))
        XCTAssertTrue(splitBranch.hasChildren)

        // Drill into Split Current Pane -> Left / Right / Above / Below
        XCTAssertEqual(session.drillIn(row: splitBranch, allowExecute: false), .drilled)
        XCTAssertEqual(session.currentTier, .splitDirection)

        let splitRows = session.rows(query: "", catalog: store.commandCatalog, completions: [])
        XCTAssertEqual(splitRows.map(\.title), ["Left", "Right", "Above", "Below"])

        // Back out with ← restores Split Current Pane selection in Target tier
        XCTAssertEqual(session.drillOut(), .poppedTier(restoredSelection: LauncherDispositionOptionTree.splitBranchRowID))
        XCTAssertEqual(session.currentTier, .target)
        XCTAssertEqual(session.selectedRowID, LauncherDispositionOptionTree.splitBranchRowID)

        // Drill back into Split and choose Below
        XCTAssertEqual(session.drillIn(row: splitBranch, allowExecute: false), .drilled)
        let belowRow = try XCTUnwrap(splitRows.first(where: { $0.title == "Below" }))
        XCTAssertEqual(session.drillIn(row: belowRow, allowExecute: false), .updatedValue)

        // Returns to root options list with Target re-highlighted and badge updated
        XCTAssertEqual(session.currentTier, .root)
        XCTAssertEqual(session.selectedRowID, LauncherCommandOptionsSession.targetRowID)
        XCTAssertEqual(session.selectedDisposition, .split(.down))
        XCTAssertEqual(session.pinnedDisposition, .splitBelow)

        let updatedRootRows = session.rows(query: "", catalog: store.commandCatalog, completions: [])
        XCTAssertEqual(updatedRootRows.first(where: { $0.id == LauncherCommandOptionsSession.targetRowID })?.valueBadge, "Split Below")

        // Reusable target preserves directory binding and omits per-invocation title
        session.boundArguments[NewNoteCommandArgs.title] = .string("hello world")
        XCTAssertEqual(
            session.reusableTarget,
            .parameterizedCommand(id: CommandID.newNote, boundArguments: [NewNoteCommandArgs.directory: .string("/projects/spiti")])
        )

        // Backing out from root exits session and restores parent launcher item
        XCTAssertEqual(session.drillOut(), .exitedSession(parentItemID: parentID))
    }

    func testCanonicalLayoutSwitchCommandCompletesAndFormats() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try WorkspaceStore(rootDirectory: dir)
        let workID = WorkspaceLayoutID(rawValue: "work")
        try store.upsertLayout(
            WorkspaceLayoutDefinition(id: workID, order: 1, name: "Work", icon: "💼", rootPaths: ["/projects"], pinnedPaths: [])
        )

        // Single canonical layout.switch command is parameterized with required layout argument
        let descriptor = try XCTUnwrap(store.commandCatalog.command(id: CommandID.layoutSwitch))
        XCTAssertEqual(descriptor.parameters.count, 1)
        XCTAssertEqual(descriptor.parameters[0].id, LayoutSwitchArgs.layout)
        XCTAssertFalse(descriptor.parameters[0].isOptional)
        XCTAssertTrue(store.commandCatalog.isParameterized(.command(id: CommandID.layoutSwitch)))

        // Completions list Default and Work
        let completions = await store.commandCatalog.completeArgument(
            canonicalCommandID: CommandID.layoutSwitch,
            parameterID: LayoutSwitchArgs.layout,
            query: "work",
            boundArguments: [:]
        )
        XCTAssertEqual(completions.map(\.id), ["work"])

        // Bound target formats cleanly for pinning/hotkeys
        let formatted = store.commandCatalog.formattedTitle(
            canonicalCommandID: CommandID.layoutSwitch,
            boundArguments: [LayoutSwitchArgs.layout: .string("work")]
        )
        XCTAssertEqual(formatted, "Layout: Switch to 💼 Work")
    }
}
