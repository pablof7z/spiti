import SwiftUI
import XCTest
@testable import Spiti

@MainActor
final class WorkspaceLayoutTests: XCTestCase {
    private func makeTempDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SpitiLayoutTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    func testRecursiveSplitsAndMinimumSizeClamping() {
        let controller = WorkspaceLayoutController(initialSelection: .home)
        XCTAssertTrue(controller.isSingleTabSinglePane)
        XCTAssertEqual(controller.activeTab.paneCount, 1)

        // Split vertically into 2 panes (900x700 has room for 2x280)
        XCTAssertTrue(
            controller.splitActivePane(
                axis: .vertical,
                opening: .note(path: "notes/a.md"),
                availableSize: CGSize(width: 900, height: 700)
            )
        )
        XCTAssertFalse(controller.isSingleTabSinglePane)
        XCTAssertEqual(controller.activeTab.paneCount, 2)
        XCTAssertEqual(controller.activeSelection, .note(path: "notes/a.md"))

        // Split right pane horizontally into 3 panes (700 height has room for 2x200)
        XCTAssertTrue(
            controller.splitActivePane(
                axis: .horizontal,
                opening: .note(path: "views/todos.md"),
                availableSize: CGSize(width: 900, height: 700)
            )
        )
        XCTAssertEqual(controller.activeTab.paneCount, 3)
        XCTAssertEqual(controller.activeSelection, .note(path: "views/todos.md"))

        // Reject split when pane width is too small for 2x280
        XCTAssertFalse(
            controller.splitActivePane(
                axis: .vertical,
                opening: .search,
                availableSize: CGSize(width: 600, height: 700)
            )
        )
        XCTAssertEqual(controller.activeTab.paneCount, 3)

        // Ratio clamping
        guard case .split(let rootSplitID, _, _, _, _) = controller.activeTab.root else {
            return XCTFail("Expected root split")
        }
        controller.updateSplitRatio(splitID: rootSplitID, ratio: 0.99)
        if case .split(_, _, let ratio, _, _) = controller.activeTab.root {
            XCTAssertEqual(ratio, SplitNode.maxRatio, accuracy: 0.0001)
        }
        controller.updateSplitRatio(splitID: rootSplitID, ratio: 0.01)
        if case .split(_, _, let ratio, _, _) = controller.activeTab.root {
            XCTAssertEqual(ratio, SplitNode.minRatio, accuracy: 0.0001)
        }
    }

    func testClosePaneCollapsesSiblingAndRestoresSinglePane() {
        let controller = WorkspaceLayoutController(initialSelection: .home)
        let firstPaneID = controller.activePaneID

        XCTAssertTrue(controller.splitActivePane(axis: .vertical, opening: .note(path: "a.md")))
        let secondPaneID = controller.activePaneID
        XCTAssertTrue(controller.splitActivePane(axis: .horizontal, opening: .note(path: "b.md")))
        let thirdPaneID = controller.activePaneID
        XCTAssertEqual(controller.activeTab.paneCount, 3)

        // Close third pane -> focus falls back to second pane
        XCTAssertTrue(controller.closeActivePaneOrTab())
        XCTAssertEqual(controller.activeTab.paneCount, 2)
        XCTAssertEqual(controller.activePaneID, secondPaneID)
        XCTAssertNotEqual(controller.activePaneID, thirdPaneID)

        // Close second pane -> back to single pane (firstPaneID)
        XCTAssertTrue(controller.closeActivePaneOrTab())
        XCTAssertEqual(controller.activeTab.paneCount, 1)
        XCTAssertEqual(controller.activePaneID, firstPaneID)
        XCTAssertTrue(controller.isSingleTabSinglePane)

        // At 1 tab x 1 pane, closeActivePaneOrTab returns false (defer to window close)
        XCTAssertFalse(controller.closeActivePaneOrTab())
    }

    func testSpatialFocusNavigationInLShapedThreePaneLayout() {
        let controller = WorkspaceLayoutController(initialSelection: .home)
        let leftID = controller.activePaneID
        XCTAssertTrue(controller.splitActivePane(axis: .vertical, opening: .note(path: "top-right.md")))
        let topRightID = controller.activePaneID
        XCTAssertTrue(controller.splitActivePane(axis: .horizontal, opening: .note(path: "bottom-right.md")))
        let bottomRightID = controller.activePaneID

        let frames = controller.activeTab.root.layoutFrames(in: CGRect(x: 0, y: 0, width: 1000, height: 800))
        XCTAssertEqual(frames.count, 3)

        // Currently focused: bottomRight -> up goes to topRight
        XCTAssertTrue(controller.focusPane(in: .up, rects: frames))
        XCTAssertEqual(controller.activePaneID, topRightID)

        // topRight -> left goes to left
        XCTAssertTrue(controller.focusPane(in: .left, rects: frames))
        XCTAssertEqual(controller.activePaneID, leftID)

        // left -> left has no neighbor
        XCTAssertFalse(controller.focusPane(in: .left, rects: frames))
        XCTAssertEqual(controller.activePaneID, leftID)

        // left -> right goes to topRight or bottomRight; from topRight -> down goes to bottomRight
        XCTAssertTrue(controller.focusPane(in: .right, rects: frames))
        XCTAssertTrue([topRightID, bottomRightID].contains(controller.activePaneID))
        controller.focusPane(id: topRightID)
        XCTAssertTrue(controller.focusPane(in: .down, rects: frames))
        XCTAssertEqual(controller.activePaneID, bottomRightID)
    }

    func testIndependentPerPaneBackForwardHistory() {
        let controller = WorkspaceLayoutController(initialSelection: .home)
        let leftID = controller.activePaneID
        controller.navigateActivePane(to: .note(path: "left-1.md"))

        XCTAssertTrue(controller.splitActivePane(axis: .vertical, opening: .note(path: "right-1.md")))
        let rightID = controller.activePaneID
        controller.navigateActivePane(to: .note(path: "right-2.md"))

        XCTAssertEqual(controller.activeSelection, .note(path: "right-2.md"))
        XCTAssertTrue(controller.goBackInActivePane())
        XCTAssertEqual(controller.activeSelection, .note(path: "right-1.md"))
        // Left pane is untouched
        XCTAssertEqual(controller.activeTab.root.pane(id: leftID)?.selection, .note(path: "left-1.md"))

        XCTAssertTrue(controller.goForwardInActivePane())
        XCTAssertEqual(controller.activeSelection, .note(path: "right-2.md"))

        // Switch focus to left and step back independently
        controller.focusPane(id: leftID)
        XCTAssertTrue(controller.goBackInActivePane())
        XCTAssertEqual(controller.activeSelection, .home)
        XCTAssertEqual(controller.activeTab.root.pane(id: rightID)?.selection, .note(path: "right-2.md"))
    }

    func testWorkspaceTabsLifecycleAndIndependentTrees() {
        let controller = WorkspaceLayoutController(initialSelection: .home)
        let tab1ID = controller.activeTabID
        XCTAssertTrue(controller.splitActivePane(axis: .vertical, opening: .note(path: "tab1-right.md")))
        XCTAssertEqual(controller.activeTab.paneCount, 2)

        let tab2ID = controller.createTab(opening: .note(path: "views/calendar.md"))
        XCTAssertTrue(controller.hasMultipleTabs)
        XCTAssertEqual(controller.tabs.count, 2)
        XCTAssertEqual(controller.activeTabID, tab2ID)
        XCTAssertEqual(controller.activeTab.paneCount, 1)
        XCTAssertEqual(controller.activeSelection, .note(path: "views/calendar.md"))

        // Cycle back to tab 1
        controller.selectAdjacentTab(delta: -1)
        XCTAssertEqual(controller.activeTabID, tab1ID)
        XCTAssertEqual(controller.activeTab.paneCount, 2)

        // Cycle forward to tab 2, then close tab 2 via Cmd+W
        controller.selectAdjacentTab(delta: 1)
        XCTAssertEqual(controller.activeTabID, tab2ID)
        XCTAssertTrue(controller.closeActivePaneOrTab())
        XCTAssertEqual(controller.tabs.count, 1)
        XCTAssertEqual(controller.activeTabID, tab1ID)
        XCTAssertFalse(controller.hasMultipleTabs)

        // Create two more tabs and test selectTab(at:) and closeOtherTabs
        let tab2bID = controller.createTab(opening: .search)
        let tab3ID = controller.createTab(opening: .note(path: "c.md"))
        XCTAssertEqual(controller.tabs.count, 3)
        controller.selectTab(at: 0)
        XCTAssertEqual(controller.activeTabID, tab1ID)
        controller.selectTab(at: 1)
        XCTAssertEqual(controller.activeTabID, tab2bID)
        controller.selectTab(at: 2)
        XCTAssertEqual(controller.activeTabID, tab3ID)
        controller.selectTab(at: 8) // out of bounds safely no-ops
        XCTAssertEqual(controller.activeTabID, tab3ID)
        controller.closeOtherTabs(keeping: tab3ID)
        XCTAssertEqual(controller.tabs.count, 1)
        XCTAssertEqual(controller.activeTabID, tab3ID)
    }

    func testFlushHandlersInvokedOnFocusChangeCloseAndTabSwitch() {
        let controller = WorkspaceLayoutController(initialSelection: .note(path: "a.md"))
        let pane1 = controller.activePaneID
        var flushed: [UUID] = []
        controller.registerFlushHandler(for: pane1) { flushed.append(pane1) }

        XCTAssertTrue(controller.splitActivePane(axis: .vertical, opening: .note(path: "a.md")))
        XCTAssertEqual(flushed, [pane1])

        let pane2 = controller.activePaneID
        controller.registerFlushHandler(for: pane2) { flushed.append(pane2) }

        controller.focusPane(id: pane1)
        XCTAssertEqual(flushed, [pane1, pane2])

        _ = controller.createTab(opening: .home)
        XCTAssertEqual(flushed, [pane1, pane2, pane1])
    }

    func testSameNoteLiveSyncBetweenTwoEditorSessions() throws {
        let dir = try makeTempDirectory()
        let store = try WorkspaceStore(rootDirectory: dir)
        store.edit("shared.md", text: "# Shared\n\nInitial line\n- [ ] Milk\n")

        let sessionA = SegmentedEditorSession()
        sessionA.persistDebounceNanoseconds = 0
        sessionA.store = store
        sessionA.path = "shared.md"
        sessionA.onEdit = { _, updated in
            store.edit("shared.md", text: updated)
            return true
        }
        sessionA.loadFromBody(store.text(for: "shared.md"))

        let sessionB = SegmentedEditorSession()
        sessionB.persistDebounceNanoseconds = 0
        sessionB.store = store
        sessionB.path = "shared.md"
        sessionB.loadFromBody(store.text(for: "shared.md"))

        // Edit in pane A
        sessionA.updateTitle("Shared Updated")
        let latest = store.text(for: "shared.md")
        XCTAssertEqual(sessionA.persistedBody, latest)
        XCTAssertNotEqual(sessionB.persistedBody, latest)

        // Pane B observes new bodyText and reloads cleanly
        sessionB.loadFromBody(latest)
        XCTAssertEqual(sessionB.parsed.title, "Shared Updated")
        XCTAssertEqual(sessionB.persistedBody, latest)
    }

    func testPersistenceRoundTripCorruptFallbackAndStoreReconciliation() throws {
        let dir = try makeTempDirectory()
        let store = try WorkspaceStore(rootDirectory: dir)
        store.edit("keep.md", text: "# Keep\n")
        store.edit("delete-me.md", text: "# Delete Me\n")
        store.edit("move-me.md", text: "# Move Me\n")

        let layoutStore = WorkspaceLayoutStore(rootDirectory: dir)
        let controller = WorkspaceLayoutController(layoutStore: layoutStore, initialSelection: .note(path: "keep.md"))
        controller.ratioSaveDebounceNanoseconds = 0
        XCTAssertTrue(controller.splitActivePane(axis: .vertical, opening: .note(path: "delete-me.md")))
        _ = controller.createTab(opening: .note(path: "move-me.md"))
        XCTAssertTrue(controller.splitActivePane(axis: .horizontal, opening: .search))

        // Restore into a fresh controller
        let restored = WorkspaceLayoutController(layoutStore: layoutStore)
        XCTAssertEqual(restored.tabs.count, 2)
        XCTAssertEqual(restored.tabs[0].paneCount, 2)
        XCTAssertEqual(restored.tabs[1].paneCount, 2)

        // Move/rename remaps across all tabs
        restored.remapMovedPaths(["move-me.md": "archive/moved.md"])
        XCTAssertTrue(restored.tabs[1].root.allLeaves.contains { $0.selection == .note(path: "archive/moved.md") })

        // Delete falls back cleanly to Home
        restored.handleDeletedNotes(["delete-me.md"])
        XCTAssertTrue(restored.tabs[0].root.allLeaves.contains { $0.selection == .home })

        // Sanitize against store removes non-existent notes
        restored.sanitizeAgainstStore(store)
        XCTAssertFalse(restored.tabs[1].root.allLeaves.contains { $0.selection == .note(path: "archive/moved.md") })

        // Corrupt JSON recovers safely to single-tab Home
        try Data("not valid json".utf8).write(to: layoutStore.fileURL)
        let recovered = WorkspaceLayoutController(layoutStore: layoutStore)
        XCTAssertTrue(recovered.isSingleTabSinglePane)
        XCTAssertEqual(recovered.activeSelection, .home)
    }

    func testSidebarSplitMenuActionsRouteToController() {
        let sidebarController = WorkspaceSidebarOutlineController()
        let layoutController = WorkspaceLayoutController(initialSelection: .home)
        var detachedTargets: [WorkspaceSidebarSelection] = []

        sidebarController.onOpenInSplit = { target, axis in
            layoutController.splitActivePane(axis: axis, opening: target)
        }
        sidebarController.onOpenInNewTab = { target in
            layoutController.createTab(opening: target)
        }
        sidebarController.onOpenInNewWindow = { target in
            detachedTargets.append(target)
        }

        let actions = sidebarController.splitMenuActions(for: .note(path: "kitchen.md"))
        XCTAssertEqual(
            actions.map(\.title),
            ["Open in Split Right", "Open in Split Below", "Open in New Tab", "Open in New Window"]
        )
        XCTAssertTrue(detachedTargets.isEmpty)
    }

    func testDetachedWindowTargetCodableRoundTripAndIsolatedController() throws {
        let groupID = UUID()
        let location = WorkspaceLocation.workspace(groupID)

        // Note target
        let noteTarget = DetachedWindowTarget(
            location: location,
            sidebarSelection: .note(path: "projects/spiti/README.md"),
            autoFocus: true
        )
        let encodedNote = try JSONEncoder().encode(noteTarget)
        let decodedNote = try JSONDecoder().decode(DetachedWindowTarget.self, from: encodedNote)
        XCTAssertEqual(decodedNote, noteTarget)
        XCTAssertEqual(decodedNote.resolvedSidebarSelection, .note(path: "projects/spiti/README.md"))
        XCTAssertTrue(decodedNote.autoFocus)

        // Web target preserves URL and title
        let webTarget = DetachedWindowTarget(
            location: location,
            sidebarSelection: .web(url: "https://example.com/docs"),
            webTitle: "Docs"
        )
        let decodedWeb = try JSONDecoder().decode(
            DetachedWindowTarget.self,
            from: try JSONEncoder().encode(webTarget)
        )
        XCTAssertEqual(decodedWeb, webTarget)
        XCTAssertEqual(decodedWeb.resolvedSidebarSelection, .web(url: "https://example.com/docs"))
        XCTAssertEqual(decodedWeb.webTitle, "Docs")

        // New draft target preserves draft and sets autoFocus
        let draft = NewNoteDraft(directory: "projects/spiti", displayTitle: "Quick Idea")
        let draftTarget = DetachedWindowTarget(location: location, sidebarSelection: .newDraft(draft))
        let decodedDraft = try JSONDecoder().decode(
            DetachedWindowTarget.self,
            from: try JSONEncoder().encode(draftTarget)
        )
        XCTAssertEqual(decodedDraft, draftTarget)
        XCTAssertEqual(decodedDraft.resolvedSidebarSelection, .newDraft(draft))
        XCTAssertTrue(decodedDraft.autoFocus)

        // Ephemeral detached controller preserves initial state without touching workspace-layout.json
        let dir = try makeTempDirectory()
        let layoutStore = WorkspaceLayoutStore(rootDirectory: dir)
        let detachedController = WorkspaceLayoutController(
            layoutStore: nil,
            initialSelection: decodedNote.resolvedSidebarSelection,
            initialWebTitle: decodedNote.webTitle,
            initialAutoFocus: decodedNote.autoFocus
        )
        XCTAssertEqual(detachedController.activeSelection, .note(path: "projects/spiti/README.md"))
        XCTAssertEqual(detachedController.activePane.pendingAutoFocusPath, "projects/spiti/README.md")
        detachedController.navigateActivePane(to: .note(path: "projects/spiti/other.md"))
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: layoutStore.fileURL.path),
            "Detached controller must never write to workspace-layout.json"
        )
    }

    func testWorkspacePoolDetachedWindowKeepsSyncActiveWithoutHijackingGroupSwitch() async throws {
        let dir = try makeTempDirectory()
        let pool = WorkspacePool(storageDirectory: dir, sharingEnabled: false)
        let mainWindowID = UUID()
        let detachedWindowID = UUID()
        let groupA = WorkspaceLocation.workspace(UUID())
        let groupB = WorkspaceLocation.workspace(UUID())

        pool.registerWindow(mainWindowID, location: groupA, isActive: false, isDetached: false)
        pool.registerWindow(detachedWindowID, location: groupA, isActive: true, isDetached: true)
        XCTAssertTrue(pool.hasActiveWindow)
        XCTAssertEqual(pool.focusedWindowID, detachedWindowID)
        XCTAssertEqual(pool.focusedLocation, groupA)

        // Create group B directory and warm session so requestSwitchInFocusedWindow can target mainWindowID.
        let groupBDir = groupB.directory(in: dir)
        try FileManager.default.createDirectory(at: groupBDir, withIntermediateDirectories: true)
        let storeB = try WorkspaceStore(rootDirectory: groupBDir)
        let sessionB = pool.makeSession(from: storeB, location: groupB)
        pool.installSession(sessionB)
        let entryB = JoinedGroupEntry(
            location: groupB,
            groupID: UUID(),
            name: "Group B",
            memberCount: 1,
            lastActiveAt: Date()
        )
        try await pool.requestSwitchInFocusedWindow(to: entryB)
        XCTAssertEqual(
            pool.pendingWindowSwitch?.windowID,
            mainWindowID,
            "Switching groups from Settings must target the primary workspace window, not a detached window"
        )

        pool.unregisterWindow(mainWindowID)
        XCTAssertTrue(pool.hasActiveWindow, "Detached window alone must keep sync active")
        pool.unregisterWindow(detachedWindowID)
        XCTAssertFalse(pool.hasActiveWindow)
    }

    func testSplitSpecificUnfocusedPaneAndTokenGuardedFlushUnregister() {
        let controller = WorkspaceLayoutController(initialSelection: .note(path: "recipes/dinner.md"))
        let paneA = controller.activePaneID
        XCTAssertTrue(controller.splitActivePane(axis: .vertical, opening: .home))
        let paneB = controller.activePaneID
        XCTAssertEqual(controller.activePaneID, paneB)

        // Token-guarded flush registration: stale token cannot unregister newer handler
        let oldToken = UUID()
        let newToken = UUID()
        var calls: [String] = []
        controller.registerFlushHandler(for: paneA, token: oldToken) { calls.append("old") }
        controller.registerFlushHandler(for: paneA, token: newToken) { calls.append("new") }
        controller.unregisterFlushHandler(for: paneA, token: oldToken)
        controller.flushPane(id: paneA)
        XCTAssertEqual(calls, ["new"])

        // Splitting specifically paneA (unfocused) splits paneA even while paneB is focused
        XCTAssertTrue(
            controller.splitPane(
                id: paneA,
                axis: .horizontal,
                opening: .note(path: "recipes/sauce.md"),
                availableSize: CGSize(width: 1000, height: 800)
            )
        )
        XCTAssertEqual(controller.activeTab.paneCount, 3)
        XCTAssertEqual(controller.activeSelection, .note(path: "recipes/sauce.md"))
    }

    func testDeleteNotePrunesHistoryReconcilesInactiveTabsAndPreservesSiblingPane() throws {
        let dir = try makeTempDirectory()
        let store = try WorkspaceStore(rootDirectory: dir)
        store.edit("a.md", text: "# A\n")
        store.edit("b.md", text: "# B\n")

        let controller = WorkspaceLayoutController(initialSelection: .note(path: "a.md"))
        controller.navigateActivePane(to: .note(path: "b.md"))
        _ = controller.createTab(opening: .search)
        XCTAssertTrue(controller.splitActivePane(axis: .vertical, opening: .note(path: "a.md")))

        // Sanitize keeps .search pane intact
        controller.sanitizeAgainstStore(store)
        XCTAssertTrue(controller.tabs[1].root.allLeaves.contains { $0.selection == .search })

        // Delete a.md directly in store (simulating in-note or remote delete) and reconcile
        try store.softDelete("a.md")
        controller.reconcileDeletedNotes(against: store)

        // Inactive Tab 1 history no longer contains deleted a.md
        let tab1Pane = controller.tabs[0].activePane
        XCTAssertFalse(tab1Pane.history.contains(where: { $0.selection == .note(path: "a.md") }))
        // Active Tab 2 leaf showing a.md fell back to .home while keeping .search sibling
        XCTAssertTrue(controller.tabs[1].root.allLeaves.contains { $0.selection == .home })
        XCTAssertTrue(controller.tabs[1].root.allLeaves.contains { $0.selection == .search })
    }

    func testSwapPanesReordersLeavesAndPreservesState() {
        let controller = WorkspaceLayoutController(initialSelection: .note(path: "left.md"))
        let leftID = controller.activePaneID
        XCTAssertTrue(controller.splitActivePane(axis: .vertical, opening: .note(path: "right.md")))
        let rightID = controller.activePaneID

        XCTAssertEqual(controller.activeTab.root.allLeaves.map(\.id), [leftID, rightID])
        XCTAssertTrue(controller.swapPanes(leftID, rightID))
        XCTAssertEqual(controller.activeTab.root.allLeaves.map(\.id), [rightID, leftID])
        XCTAssertEqual(controller.activeTab.root.pane(id: leftID)?.selection, .note(path: "left.md"))
        XCTAssertEqual(controller.activeTab.root.pane(id: rightID)?.selection, .note(path: "right.md"))
        XCTAssertEqual(controller.activePaneID, leftID)
    }

    func testCreateBackgroundTabInsertsNextToActiveWithoutSwitching() {
        let controller = WorkspaceLayoutController(initialSelection: .home)
        let tab1ID = controller.activeTabID
        let tab3ID = controller.createTab(opening: .note(path: "third.md"))
        controller.selectTab(id: tab1ID)
        XCTAssertEqual(controller.activeTabID, tab1ID)

        let bgTabID = controller.createBackgroundTab(opening: .note(path: "bg.md"))
        XCTAssertEqual(controller.activeTabID, tab1ID, "Background tab must not steal active focus")
        XCTAssertEqual(controller.tabs.map(\.id), [tab1ID, bgTabID, tab3ID])
        XCTAssertEqual(controller.tabs[1].activePane.selection, .note(path: "bg.md"))
    }

    func testWebPanePersistenceRoundTripAndInvalidURLFallback() throws {
        let dir = try makeTempDirectory()
        let layoutStore = WorkspaceLayoutStore(rootDirectory: dir)

        let controller = WorkspaceLayoutController(layoutStore: layoutStore, initialSelection: .home)
        controller.ratioSaveDebounceNanoseconds = 0
        let firstTabID = controller.activeTabID

        // Split with a web pane and update its live URL + title
        XCTAssertTrue(controller.splitActivePane(axis: .vertical, opening: .web(url: "https://example.com/start")))
        let webPaneID = controller.activePaneID
        controller.updateWebPane(
            id: webPaneID,
            url: URL(string: "https://example.com/final")!,
            title: "Final Article"
        )

        // Add a background web tab
        let bgTabID = controller.createBackgroundTab(opening: .web(url: "https://www.apple.com/macos"))
        XCTAssertEqual(controller.activeTabID, firstTabID)

        // Reload into a fresh controller
        let restored = WorkspaceLayoutController(layoutStore: layoutStore, initialSelection: .home)
        XCTAssertEqual(restored.tabs.count, 2)
        XCTAssertEqual(restored.activeTabID, firstTabID)
        XCTAssertEqual(restored.tabs[1].id, bgTabID)

        let restoredWebPane = restored.tabs[0].root.pane(id: webPaneID)
        XCTAssertEqual(restoredWebPane?.selection, WorkspaceSidebarSelection.web(url: "https://example.com/final"))
        XCTAssertEqual(restoredWebPane?.webTitle, "Final Article")
        XCTAssertEqual(restored.tabs[1].activePane.selection, WorkspaceSidebarSelection.web(url: "https://www.apple.com/macos"))
        XCTAssertNil(restored.tabs[1].activePane.webTitle)

        // Verify corrupted non-HTTP persisted web selection falls back cleanly to .home
        let invalidJSON = """
        {
          "kind": "web",
          "url": "file:///etc/passwd",
          "title": "Secret"
        }
        """.data(using: .utf8)!
        let decoded = try JSONDecoder().decode(WorkspaceSidebarSelection.self, from: invalidJSON)
        XCTAssertEqual(decoded, .home)

        // Verify legacy/unknown kind strings ("savedView", "futurePlugin") degrade to .home without throwing
        let legacySavedViewJSON = """
        { "kind": "savedView", "id": "legacy-id" }
        """.data(using: .utf8)!
        XCTAssertEqual(try JSONDecoder().decode(WorkspaceSidebarSelection.self, from: legacySavedViewJSON), .home)

        let unknownKindJSON = """
        { "kind": "futurePlugin", "path": "/virtual/foo" }
        """.data(using: .utf8)!
        XCTAssertEqual(try JSONDecoder().decode(WorkspaceSidebarSelection.self, from: unknownKindJSON), .home)
    }

    func testLegacyAttachedViewIDIgnoredOnDecodeAndSplitAutoFocus() throws {
        let dir = try makeTempDirectory()
        let layoutStore = WorkspaceLayoutStore(rootDirectory: dir)
        let tabID = UUID()
        let paneID = UUID()
        let legacyJSON = """
        {
          "version": 1,
          "activeTabID": "\(tabID.uuidString)",
          "tabs": [
            {
              "id": "\(tabID.uuidString)",
              "activePaneID": "\(paneID.uuidString)",
              "root": {
                "kind": "leaf",
                "id": "\(paneID.uuidString)",
                "attachedViewID": "board",
                "selection": {
                  "kind": "note",
                  "path": "projects/spiti/README.md"
                }
              }
            }
          ]
        }
        """
        try Data(legacyJSON.utf8).write(to: layoutStore.fileURL)

        let controller = WorkspaceLayoutController(layoutStore: layoutStore)
        XCTAssertEqual(controller.activeSelection, .note(path: "projects/spiti/README.md"))

        // Re-encoding must never write attachedViewID back out
        let reencoded = try JSONEncoder().encode(WorkspaceLayoutSnapshot(
            activeTabID: controller.activeTabID,
            tabs: controller.tabs.map { PersistedWorkspaceTab(from: $0) }
        ))
        let reencodedString = try XCTUnwrap(String(data: reencoded, encoding: .utf8))
        XCTAssertFalse(reencodedString.contains("attachedViewID"))

        // Opening a newly created card in a vertical split pane with autoFocus sets pendingAutoFocusPath
        XCTAssertTrue(
            controller.splitPane(
                id: paneID,
                axis: .vertical,
                opening: .note(path: "projects/spiti/new-card.md"),
                autoFocus: true
            )
        )
        XCTAssertEqual(controller.activeSelection, .note(path: "projects/spiti/new-card.md"))
        XCTAssertEqual(controller.activePane.pendingAutoFocusPath, "projects/spiti/new-card.md")
    }

    func testCreateKanbanCardIncludesTitleDescriptionAndColumnProperties() throws {
        let dir = try makeTempDirectory()
        let store = try WorkspaceStore(rootDirectory: dir)
        let column = KanbanColumn(
            id: "in-progress",
            title: "In Progress",
            color: .blue,
            filter: FilterGroup(children: [.rule(FilterRule(field: .property("status"), op: .equals, value: .string("in-progress")))])
        )
        let view = WorkspaceView(
            id: "views/board.md",
            title: "Board",
            icon: nil,
            filter: FilterGroup(),
            sort: .defaultRecent,
            viewAs: .kanban,
            kanbanConfig: KanbanBoardConfig(columns: [column])
        )

        let path = try store.createKanbanCard(
            in: view,
            column: column,
            title: "Ship inline composer",
            description: "Allow typing title and description directly inside the column."
        )
        let saved = store.text(for: path)
        let doc = NoteDocument(saved)
        XCTAssertEqual(doc.propertyValue(forKey: "status"), "in-progress")
        XCTAssertTrue(doc.body.contains("# Ship inline composer"))
        XCTAssertTrue(doc.body.contains("Allow typing title and description directly inside the column."))
    }

    #if targetEnvironment(macCatalyst)
    func testDetachedSplitViewOmitsSidebarAndMountsNavigationChrome() throws {
        let dir = try makeTempDirectory()
        let store = try WorkspaceStore(rootDirectory: dir)
        store.edit("README.md", text: "# Home\n")
        store.edit("projects/spiti/README.md", text: "# Spiti+\n\nDetached body\n")
        let sync = WorkspaceSyncCoordinator(store: store, sharingEnabled: false)
        let controller = WorkspaceLayoutController(
            layoutStore: nil,
            initialSelection: .note(path: "projects/spiti/README.md")
        )

        let view = WorkspaceSplitView(
            store: store,
            sync: sync,
            joinedGroups: [],
            activeGroupLocation: .legacyRoot,
            onSwitchGroup: { _ in },
            selection: .constant(.note(path: "projects/spiti/README.md")),
            detailNavPath: .constant([]),
            pendingAutoFocusPath: .constant(nil),
            searchQuery: .constant(""),
            searchSelectedTags: .constant([]),
            pendingSearchFocus: .constant(false),
            onShowSettings: {},
            onShowSearch: { _, _ in },
            onOpenEntry: { _ in },
            onCreateNote: { _ in },
            onSelectHistoryTarget: { _ in },
            canGoBack: false,
            canGoForward: false,
            onGoBack: {},
            onGoForward: {},
            layoutController: controller,
            showsSidebar: false
        )

        let host = UIHostingController(rootView: view)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 820, height: 720))
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))

        func findControllers<T: UIViewController>(in root: UIViewController, as type: T.Type) -> [T] {
            var matches: [T] = []
            if let match = root as? T { matches.append(match) }
            for child in root.children {
                matches.append(contentsOf: findControllers(in: child, as: type))
            }
            return matches
        }

        XCTAssertTrue(
            findControllers(in: host, as: UISplitViewController.self).isEmpty,
            "Detached window must not mount a UISplitViewController sidebar"
        )
        XCTAssertFalse(
            findControllers(in: host, as: UINavigationController.self).isEmpty,
            "Detached window must mount a UINavigationController for its own toolbar and breadcrumbs"
        )
        window.isHidden = true
    }

    func testMacBreadcrumbMeasuredWidthFitsEmojiTrailWithoutTruncation() {
        let crumbs = [
            WorkspaceSplitView.MacBreadcrumb(title: "Home", icon: "🧭", systemImage: "house", hidesTitle: true) {},
            WorkspaceSplitView.MacBreadcrumb(title: "Spiti+", icon: "🏠") {},
            WorkspaceSplitView.MacBreadcrumb(title: "Work", icon: "🛠️") {},
            WorkspaceSplitView.MacBreadcrumb(title: "Plans", icon: "🗺️") {}
        ]
        let measured = WorkspaceSplitView.measuredBreadcrumbWidth(crumbs, maxWidth: 840)
        let host = UIHostingController(rootView: WorkspaceSplitView.macBreadcrumbRow(crumbs))
        let rendered = host.sizeThatFits(in: CGSize(width: 2000, height: 32))

        XCTAssertGreaterThanOrEqual(
            measured,
            ceil(rendered.width),
            "Measured breadcrumb width (\(measured)) must fit rendered icon+emoji trail (\(rendered.width)) without truncating ancestors"
        )
        XCTAssertLessThan(measured, 840)
    }

    func testHoistAdjustedParentsElidesAncestorsOnlyForHoistedSubtree() {
        let projects = WorkspaceHierarchyItem(
            target: .note(path: "projects/README.md"),
            title: "Projects",
            systemImage: "folder",
            icon: "🛠️",
            isCurrent: false
        )
        let spiti = WorkspaceHierarchyItem(
            target: .note(path: "projects/spiti/README.md"),
            title: "Spiti+",
            systemImage: "folder",
            icon: "🏠",
            isCurrent: false
        )
        let work = WorkspaceHierarchyItem(
            target: .note(path: "projects/spiti/work/README.md"),
            title: "Work",
            systemImage: "folder",
            icon: "🛠️",
            isCurrent: false
        )
        let spitiArchive = WorkspaceHierarchyItem(
            target: .note(path: "projects/spiti-archive/README.md"),
            title: "Spiti Archive",
            systemImage: "folder",
            icon: "📦",
            isCurrent: false
        )

        // 1. Descendant inside hoisted pin: elide Projects, keep [Spiti+, Work].
        let descendant = WorkspaceSplitView.hoistAdjustedParents(
            parents: [projects, spiti, work],
            currentPath: "projects/spiti/work/toolbar.md",
            hoistRootPath: "projects/spiti/README.md"
        )
        XCTAssertTrue(descendant.isHoistedMatch)
        XCTAssertEqual(descendant.parents.map(\.title), ["Spiti+", "Work"])

        // 2. Hoisted pin's own note: elide Projects so pin appears only once as current crumb.
        let ownNote = WorkspaceSplitView.hoistAdjustedParents(
            parents: [projects],
            currentPath: "projects/spiti/README.md",
            hoistRootPath: "projects/spiti/README.md"
        )
        XCTAssertTrue(ownNote.isHoistedMatch)
        XCTAssertTrue(ownNote.parents.isEmpty)

        // 3. Same-family guard: sibling prefix "projects/spiti-archive" must NOT be elided.
        let siblingPrefix = WorkspaceSplitView.hoistAdjustedParents(
            parents: [projects, spitiArchive],
            currentPath: "projects/spiti-archive/note.md",
            hoistRootPath: "projects/spiti/README.md"
        )
        XCTAssertFalse(siblingPrefix.isHoistedMatch)
        XCTAssertEqual(siblingPrefix.parents.map(\.title), ["Projects", "Spiti Archive"])

        // 4. Unhoisted: ordinary trail preserved.
        let unhoisted = WorkspaceSplitView.hoistAdjustedParents(
            parents: [projects, spiti, work],
            currentPath: "projects/spiti/work/toolbar.md",
            hoistRootPath: nil
        )
        XCTAssertFalse(unhoisted.isHoistedMatch)
        XCTAssertEqual(unhoisted.parents.map(\.title), ["Projects", "Spiti+", "Work"])
    }

    func testInterrogateMultiTabBreadcrumbTargetsActiveTabAfterTabSwitchToSameNote() throws {
        let dir = try makeTempDirectory()
        let store = try WorkspaceStore(rootDirectory: dir)
        store.edit("README.md", text: "# Home\n")
        store.edit("projects/README.md", text: "# Projects\n")
        store.edit("projects/alpha.md", text: "# Alpha\n")
        let sync = WorkspaceSyncCoordinator(store: store, sharingEnabled: false)

        let controller = WorkspaceLayoutController(
            layoutStore: nil,
            initialSelection: .note(path: "projects/alpha.md")
        )
        let tab1ID = controller.activeTabID
        let pane1ID = controller.activePaneID
        controller.createTab(opening: .note(path: "projects/alpha.md"))
        let tab2ID = controller.activeTabID
        let pane2ID = controller.activePaneID
        XCTAssertNotEqual(tab1ID, tab2ID)
        XCTAssertNotEqual(pane1ID, pane2ID)

        controller.selectTab(id: tab1ID)

        let view = WorkspaceSplitView(
            store: store,
            sync: sync,
            joinedGroups: [],
            activeGroupLocation: .legacyRoot,
            onSwitchGroup: { _ in },
            selection: .constant(.note(path: "projects/alpha.md")),
            detailNavPath: .constant([]),
            pendingAutoFocusPath: .constant(nil),
            searchQuery: .constant(""),
            searchSelectedTags: .constant([]),
            pendingSearchFocus: .constant(false),
            onShowSettings: {},
            onShowSearch: { _, _ in },
            onOpenEntry: { _ in },
            onCreateNote: { _ in },
            onSelectHistoryTarget: { _ in },
            canGoBack: false,
            canGoForward: false,
            onGoBack: {},
            onGoForward: {},
            layoutController: controller,
            showsSidebar: true
        )

        let host = UIHostingController(rootView: view)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 1200, height: 800))
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true }

        func pump(_ count: Int = 5) {
            for _ in 0..<count {
                host.view.setNeedsLayout()
                host.view.layoutIfNeeded()
                RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            }
        }

        pump()

        // Switch to Tab 2 (also open to projects/alpha.md)
        controller.selectTab(id: tab2ID)
        pump()

        func collectAccessibility(in object: Any, visited: inout Set<ObjectIdentifier>) -> [NSObject] {
            guard let nsObj = object as? NSObject else { return [] }
            let id = ObjectIdentifier(nsObj)
            guard visited.insert(id).inserted else { return [] }
            var results: [NSObject] = [nsObj]
            if let elements = nsObj.accessibilityElements {
                for el in elements {
                    results.append(contentsOf: collectAccessibility(in: el, visited: &visited))
                }
            }
            if let view = object as? UIView {
                for sub in view.subviews {
                    results.append(contentsOf: collectAccessibility(in: sub, visited: &visited))
                }
            }
            return results
        }

        var visited = Set<ObjectIdentifier>()
        let allA11y = collectAccessibility(in: window, visited: &visited)
        let breadcrumbButton = allA11y.first {
            $0.accessibilityLabel == "Projects" && $0.accessibilityTraits.contains(.button)
        }
        let targetButton = try XCTUnwrap(
            breadcrumbButton,
            "Expected Projects breadcrumb button in toolbar, found labels: \(allA11y.compactMap(\.accessibilityLabel))"
        )
        XCTAssertTrue(targetButton.accessibilityActivate())
        pump()

        continueAfterFailure = true
        XCTAssertEqual(
            controller.tabs.first(where: { $0.id == tab1ID })?.activePane.selection.activeNotePath,
            "projects/alpha.md",
            "Expected inactive Tab 1 to remain on projects/alpha.md"
        )
        XCTAssertEqual(
            controller.tabs.first(where: { $0.id == tab2ID })?.activePane.selection.activeNotePath,
            "projects/README.md",
            "Expected active Tab 2 to navigate to parent projects/README.md"
        )
    }

    @MainActor
    func testInterrogateSplitPaneBreadcrumbTargetsActivePaneAfterFocusSwitchToSameNote() throws {
        let dir = try makeTempDirectory()
        let store = try WorkspaceStore(rootDirectory: dir)
        store.edit("projects/README.md", text: "# Projects\n")
        store.edit("projects/alpha.md", text: "# Alpha\n")

        let sync = WorkspaceSyncCoordinator(store: store, sharingEnabled: false)
        let controller = WorkspaceLayoutController(initialSelection: .note(path: "projects/alpha.md"))
        let pane1ID = controller.activePaneID
        XCTAssertTrue(
            controller.splitActivePane(
                axis: .vertical,
                opening: .note(path: "projects/alpha.md"),
                availableSize: CGSize(width: 1200, height: 800)
            )
        )
        let pane2ID = controller.activePaneID
        XCTAssertNotEqual(pane1ID, pane2ID)

        controller.focusPane(id: pane1ID)

        let view = WorkspaceSplitView(
            store: store,
            sync: sync,
            joinedGroups: [],
            activeGroupLocation: .legacyRoot,
            onSwitchGroup: { _ in },
            selection: .constant(.note(path: "projects/alpha.md")),
            detailNavPath: .constant([]),
            pendingAutoFocusPath: .constant(nil),
            searchQuery: .constant(""),
            searchSelectedTags: .constant([]),
            pendingSearchFocus: .constant(false),
            onShowSettings: {},
            onShowSearch: { _, _ in },
            onOpenEntry: { _ in },
            onCreateNote: { _ in },
            onSelectHistoryTarget: { _ in },
            canGoBack: false,
            canGoForward: false,
            onGoBack: {},
            onGoForward: {},
            layoutController: controller,
            showsSidebar: true
        )

        let host = UIHostingController(rootView: view)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 1200, height: 800))
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true }

        func pump(_ count: Int = 5) {
            for _ in 0..<count {
                host.view.setNeedsLayout()
                host.view.layoutIfNeeded()
                RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            }
        }

        pump()

        // Switch focus to pane 2 (also showing projects/alpha.md)
        controller.focusPane(id: pane2ID)
        XCTAssertEqual(controller.activePaneID, pane2ID)
        pump()

        func collectAccessibility(in object: Any, visited: inout Set<ObjectIdentifier>) -> [NSObject] {
            guard let nsObj = object as? NSObject else { return [] }
            let id = ObjectIdentifier(nsObj)
            guard visited.insert(id).inserted else { return [] }
            var results: [NSObject] = [nsObj]
            if let elements = nsObj.accessibilityElements {
                for el in elements {
                    results.append(contentsOf: collectAccessibility(in: el, visited: &visited))
                }
            }
            if let view = object as? UIView {
                for sub in view.subviews {
                    results.append(contentsOf: collectAccessibility(in: sub, visited: &visited))
                }
            }
            return results
        }

        func findNavigationBars(in view: UIView) -> [UINavigationBar] {
            var bars: [UINavigationBar] = []
            if let bar = view as? UINavigationBar {
                bars.append(bar)
            }
            for sub in view.subviews {
                bars.append(contentsOf: findNavigationBars(in: sub))
            }
            return bars
        }

        var visited = Set<ObjectIdentifier>()
        let navBarA11y = findNavigationBars(in: window).flatMap {
            collectAccessibility(in: $0, visited: &visited)
        }
        let targetButton = try XCTUnwrap(
            navBarA11y.first { $0.accessibilityLabel == "Projects" && $0.accessibilityTraits.contains(.button) },
            "Expected Projects breadcrumb button in toolbar UINavigationBar"
        )
        XCTAssertTrue(targetButton.accessibilityActivate())
        pump()

        continueAfterFailure = true
        XCTAssertEqual(
            controller.activeTab.root.pane(id: pane1ID)?.selection.activeNotePath,
            "projects/alpha.md",
            "Expected unfocused Pane 1 to remain on projects/alpha.md"
        )
        XCTAssertEqual(
            controller.activeTab.root.pane(id: pane2ID)?.selection.activeNotePath,
            "projects/README.md",
            "Expected focused Pane 2 to navigate to parent projects/README.md"
        )
    }
    #endif
}
