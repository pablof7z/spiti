import XCTest
@testable import SpitiPlatform
@testable import SpitiMarkdown
@testable import SpitiDesignSystem
@testable import Spiti
@testable import SpitiCore

@MainActor
final class WorkspaceLayoutTests: XCTestCase {
    private func makeTempDir() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("spiti-layouts-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    func testLayoutIDValidationAndDefaultSemantics() {
        XCTAssertTrue(WorkspaceLayoutID.default.isDefault)
        XCTAssertEqual(WorkspaceLayoutID.default.rawValue, "default")
        XCTAssertEqual(WorkspaceLayoutID(validated: "Mosaico-1")?.rawValue, "mosaico-1")
        XCTAssertNil(WorkspaceLayoutID(validated: ""))
        XCTAssertNil(WorkspaceLayoutID(validated: "../escape"))
        XCTAssertNil(WorkspaceLayoutID(validated: "bad/slash"))
        XCTAssertNil(WorkspaceLayoutID(validated: "has.dot"))
    }

    func testLayoutStoreUpgradesSingleFileAndReadsV1AndV2Snapshots() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let paneID = UUID()
        let tabID = UUID()
        let v1JSON = """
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
                "selection": { "kind": "note", "path": "projects/mosaico.md" }
              }
            }
          ]
        }
        """
        let oldFile = dir.appendingPathComponent("workspace-layout.json")
        try Data(v1JSON.utf8).write(to: oldFile)

        let layoutStore = WorkspaceLayoutStore(rootDirectory: dir)
        let loaded = try XCTUnwrap(layoutStore.load(layoutID: .default))
        XCTAssertEqual(loaded.activeTabID, tabID)
        XCTAssertEqual(loaded.tabs.count, 1)
        XCTAssertEqual(loaded.expandedNodeIDs, [])
        XCTAssertFalse(FileManager.default.fileExists(atPath: oldFile.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: layoutStore.snapshotURL(for: .default).path))

        // Saving v2 persists expandedNodeIDs and active layout ID independently.
        let customID = WorkspaceLayoutID(rawValue: "mosaico")
        let v2Snapshot = WorkspaceLayoutSnapshot(
            activeTabID: tabID,
            tabs: loaded.tabs,
            expandedNodeIDs: ["projects/mosaico", "projects/fava"]
        )
        XCTAssertTrue(layoutStore.save(v2Snapshot, layoutID: customID))
        XCTAssertTrue(layoutStore.saveActiveLayoutID(customID))
        XCTAssertEqual(layoutStore.loadActiveLayoutID(), customID)

        let reloadedCustom = try XCTUnwrap(layoutStore.load(layoutID: customID))
        XCTAssertEqual(reloadedCustom.version, WorkspaceLayoutSnapshot.currentVersion)
        XCTAssertEqual(reloadedCustom.expandedNodeIDs, ["projects/mosaico", "projects/fava"])
    }

    func testLayoutStoreReconcilesMovedAndDeletedPathsAcrossInactiveSnapshots() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let layoutStore = WorkspaceLayoutStore(rootDirectory: dir)
        let mosaicoID = WorkspaceLayoutID(rawValue: "mosaico")
        let tab = WorkspaceTab(selection: .note(path: "projects/mosaico/spec.md"))
        let snap = WorkspaceLayoutSnapshot(activeTabID: tab.id, tabs: [PersistedWorkspaceTab(from: tab)])
        XCTAssertTrue(layoutStore.save(snap, layoutID: mosaicoID))

        layoutStore.remapMovedPaths(
            ["projects/mosaico/spec.md": "archive/mosaico/spec.md"],
            excludingLayoutID: .default
        )
        let afterMove = try XCTUnwrap(layoutStore.load(layoutID: mosaicoID))
        XCTAssertEqual(afterMove.tabs[0].toWorkspaceTab().activePane.selection, .note(path: "archive/mosaico/spec.md"))

        layoutStore.handleDeletedNotes(
            ["archive/mosaico/spec.md"],
            fallbackSelection: .note(path: "home.md"),
            excludingLayoutID: .default
        )
        let afterDelete = try XCTUnwrap(layoutStore.load(layoutID: mosaicoID))
        XCTAssertEqual(afterDelete.tabs[0].toWorkspaceTab().activePane.selection, .note(path: "home.md"))
    }

    func testControllerSwitchDetachesWithoutClosingPanesAndDeleteReapsActiveAndInactiveLeafIDs() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let layoutStore = WorkspaceLayoutStore(rootDirectory: dir)
        let controller = WorkspaceLayoutController(layoutStore: layoutStore)
        controller.ratioSaveDebounceNanoseconds = 0

        var closedEvents: [[UUID]] = []
        controller.onPanesClosed = { ids in
            closedEvents.append(ids)
        }

        let mosaicoID = WorkspaceLayoutID(rawValue: "mosaico")
        controller.switchLayout(to: mosaicoID, fallbackSelection: .note(path: "projects/mosaico.md"))
        XCTAssertEqual(controller.activeLayoutID, mosaicoID)
        XCTAssertTrue(closedEvents.isEmpty, "Switching layouts must NOT fire onPanesClosed")

        controller.splitActivePane(axis: .vertical, opening: .note(path: "projects/fava.md"))
        let mosaicoPaneIDs = Set(controller.tabs.flatMap { $0.root.allLeaves.map(\.id) })
        XCTAssertEqual(mosaicoPaneIDs.count, 2)
        controller.setExpandedNodeIDs(["dir:projects/mosaico"])

        // Switch back to Default — still zero onPanesClosed calls.
        controller.switchLayout(to: .default)
        XCTAssertEqual(controller.activeLayoutID, .default)
        XCTAssertTrue(closedEvents.isEmpty)

        // Delete inactive Mosaico layout — reaps its persisted leaf pane IDs on disk.
        XCTAssertTrue(controller.deleteLayout(id: mosaicoID))
        XCTAssertEqual(closedEvents.count, 1)
        XCTAssertEqual(Set(closedEvents[0]), mosaicoPaneIDs)
        XCTAssertNil(layoutStore.load(layoutID: mosaicoID))
        XCTAssertFalse(controller.deleteLayout(id: .default), "Default layout cannot be deleted")
    }

    func testMultiRootProjectionScopeContainmentAndSearchBoosting() {
        let mosaicoChild = WorkspaceSidebarNode(
            id: "projects/mosaico/spec.md",
            title: "Spec",
            notePath: "projects/mosaico/spec.md",
            logicalPath: "/projects/mosaico/spec",
            childDirectory: "",
            isDirectory: false,
            iconKind: .document,
            icon: nil,
            children: nil
        )
        let mosaicoNode = WorkspaceSidebarNode(
            id: "projects/mosaico.md",
            title: "Mosaico",
            notePath: "projects/mosaico.md",
            logicalPath: "/projects/mosaico",
            childDirectory: "projects/mosaico",
            isDirectory: true,
            iconKind: .folder,
            icon: nil,
            children: [mosaicoChild]
        )
        let favaNode = WorkspaceSidebarNode(
            id: "projects/fava.md",
            title: "Fava",
            notePath: "projects/fava.md",
            logicalPath: "/projects/fava",
            childDirectory: "projects/fava",
            isDirectory: true,
            iconKind: .folder,
            icon: nil,
            children: nil
        )
        let spitiNode = WorkspaceSidebarNode(
            id: "projects/spiti.md",
            title: "Spiti",
            notePath: "projects/spiti.md",
            logicalPath: "/projects/spiti",
            childDirectory: "projects/spiti",
            isDirectory: true,
            iconKind: .folder,
            icon: nil,
            children: nil
        )
        let projectsNode = WorkspaceSidebarNode(
            id: "projects.md",
            title: "Projects",
            notePath: "projects.md",
            logicalPath: "/projects",
            childDirectory: "projects",
            isDirectory: true,
            iconKind: .folder,
            icon: nil,
            children: [mosaicoNode, favaNode, spitiNode]
        )

        let singleRootProjection = WorkspaceSidebarTree.project(
            tree: [projectsNode],
            rootPath: "/projects/",
            hoistState: WorkspaceSidebarHoistState(hoistRootPath: "projects.md")
        )
        XCTAssertTrue(singleRootProjection.isCustomScoped)
        XCTAssertFalse(singleRootProjection.isMissingConfiguredRoot)
        XCTAssertNil(singleRootProjection.hoistRootPath)
        XCTAssertEqual(
            singleRootProjection.kind,
            .singleRoot(directory: "projects", rootNodeID: projectsNode.id, rootNotePath: projectsNode.notePath)
        )
        XCTAssertEqual(
            singleRootProjection.nodes.map(\.id),
            [mosaicoNode.id, favaNode.id, spitiNode.id],
            "Single-root custom layout must flatten the root's children to depth 0 instead of nesting them under the root"
        )
        XCTAssertEqual(singleRootProjection.scopedRootDirectory, "projects")
        XCTAssertEqual(singleRootProjection.scopedRootNodeID, projectsNode.id)
        XCTAssertEqual(singleRootProjection.scopedRootNotePath, projectsNode.notePath)

        let emptySingleRootProjection = WorkspaceSidebarTree.project(
            tree: [projectsNode],
            rootPath: "/projects/fava",
            hoistState: WorkspaceSidebarHoistState()
        )
        XCTAssertTrue(emptySingleRootProjection.isCustomScoped)
        XCTAssertFalse(emptySingleRootProjection.isMissingConfiguredRoot)
        XCTAssertEqual(
            emptySingleRootProjection.kind,
            .singleRoot(directory: "projects/fava", rootNodeID: favaNode.id, rootNotePath: favaNode.notePath)
        )
        XCTAssertTrue(
            emptySingleRootProjection.nodes.isEmpty,
            "Empty single-root folder must not render a redundant root row underneath the layout header"
        )

        let missingProjection = WorkspaceSidebarTree.project(
            tree: [projectsNode],
            rootPath: "/projects/deleted",
            hoistState: WorkspaceSidebarHoistState()
        )
        XCTAssertEqual(missingProjection.kind, .missingRoot)
        XCTAssertTrue(missingProjection.isCustomScoped)
        XCTAssertTrue(missingProjection.isMissingConfiguredRoot)
        XCTAssertTrue(missingProjection.nodes.isEmpty)

        let catalog = LogicalPathCatalog(storagePaths: [
            "projects/mosaico/spec.md",
            "projects/fava.md",
            "projects/spiti.md",
        ])
        let scope = WorkspaceLayoutScope(
            layoutID: WorkspaceLayoutID(rawValue: "mosaico"),
            rootPath: "/projects/mosaico"
        )
        XCTAssertTrue(scope.contains(path: "projects/mosaico/spec.md", in: catalog))
        XCTAssertFalse(scope.contains(path: "projects/fava.md", in: catalog))
        XCTAssertFalse(scope.contains(path: "projects/spiti.md", in: catalog))

        let input = ["projects/spiti.md", "projects/fava.md", "projects/mosaico/spec.md"]
        let boosted = scope.applySearchOrdering(input, pathOf: { $0 }, in: catalog, strictOnly: false)
        XCTAssertEqual(boosted, ["projects/mosaico/spec.md", "projects/spiti.md", "projects/fava.md"])

        let strict = scope.applySearchOrdering(input, pathOf: { $0 }, in: catalog, strictOnly: true)
        XCTAssertEqual(strict, ["projects/mosaico/spec.md"])

        // Unified relative display path projection skips the layout root itself.
        XCTAssertEqual(scope.relativeDirectoryLabel(for: "projects/mosaico"), nil)
        XCTAssertEqual(scope.relativeDirectoryLabel(for: "projects/mosaico/work/ui"), "work/ui")
        XCTAssertEqual(scope.relativeDirectoryLabel(for: "recipes/pasta"), "recipes/pasta")

        let quickCrumbs = [
            QuickOpenBreadcrumb(logicalPath: CanonicalLogicalPath("/projects"), directoryPath: "projects", title: "Projects", icon: nil),
            QuickOpenBreadcrumb(logicalPath: CanonicalLogicalPath("/projects/mosaico"), directoryPath: "projects/mosaico", title: "Mosaico", icon: nil),
            QuickOpenBreadcrumb(logicalPath: CanonicalLogicalPath("/projects/mosaico/work"), directoryPath: "projects/mosaico/work", title: "Work", icon: nil),
        ]
        XCTAssertEqual(scope.relativeBreadcrumbs(from: quickCrumbs).map(\.title), ["Work"])
    }

    func testKeymapDynamicLayoutCommandsSurviveRenameAndPruneOnDelete() {
        let suite = UserDefaults(suiteName: "spiti-layout-keymap-\(UUID().uuidString)")!
        let keymap = KeymapStore(defaults: suite, isMac: true)
        let mosaicoID = WorkspaceLayoutID(rawValue: "mosaico")
        let target = CommandTarget.switchLayoutTarget(id: mosaicoID)

        keymap.syncDynamicLayoutCommands([
            .makeDefault(),
            WorkspaceLayoutDefinition(id: mosaicoID, order: 1, name: "Mosaico", icon: "🧩", rootPath: "/projects/mosaico", pinnedPaths: []),
        ])
        XCTAssertEqual(keymap.dynamicLayoutCommands.count, 2)
        XCTAssertEqual(keymap.title(for: target), "Layout: Switch to Mosaico")

        let binding = HotkeyBinding(key: .character("m"), modifiers: [.command, .control])
        keymap.setBinding(binding, for: target, title: "Layout: Switch to Mosaico")
        XCTAssertEqual(keymap.binding(for: target), binding)

        // Rename Mosaico -> Fabric: hotkey binding stays attached to stable layout ID and title updates.
        keymap.syncDynamicLayoutCommands([
            .makeDefault(),
            WorkspaceLayoutDefinition(id: mosaicoID, order: 1, name: "Fabric", icon: "🧩", rootPath: "/projects/mosaico", pinnedPaths: []),
        ])
        XCTAssertEqual(keymap.binding(for: target), binding)
        XCTAssertEqual(keymap.title(for: target), "Layout: Switch to Fabric")

        // Delete layout: binding is cleanly pruned.
        keymap.pruneOverride(for: target)
        XCTAssertNil(keymap.binding(for: target))
    }

    func testWorkspaceStoreLayoutScopedPinsAreIsolatedFromDefault() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try WorkspaceStore(rootDirectory: dir)
        store.edit("projects/mosaico.md", text: "# Mosaico\n")
        store.edit("projects/spiti.md", text: "# Spiti\n")

        try store.setPinned(true, path: "projects/spiti.md", in: .default)
        let mosaicoID = WorkspaceLayoutID(rawValue: "mosaico")
        let mosaico = WorkspaceLayoutDefinition(
            id: mosaicoID,
            order: 1,
            name: "Mosaico",
            icon: "🧩",
            rootPath: "/projects/mosaico",
            pinnedPaths: []
        )
        try store.upsertLayout(mosaico)
        try store.setPinned(true, path: "projects/mosaico.md", in: mosaicoID)

        XCTAssertEqual(store.pinnedPaths(for: .default), ["projects/spiti.md"])
        XCTAssertEqual(store.pinnedPaths(for: mosaicoID), ["projects/mosaico.md"])
        XCTAssertTrue(store.isPinned(path: "projects/mosaico.md", in: mosaicoID))
        XCTAssertFalse(store.isPinned(path: "projects/mosaico.md", in: .default))
    }

    func testClosingLastTabClearsToEmptyAndReusesEmptySlotOnNextOpen() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let layoutStore = WorkspaceLayoutStore(rootDirectory: dir)
        let controller = WorkspaceLayoutController(
            layoutStore: layoutStore,
            initialSelection: .note(path: "projects/spiti.md")
        )
        let initialPaneID = controller.activePaneID
        var flushed = false
        var closedIDs: [UUID] = []
        controller.registerFlushHandler(for: initialPaneID) { flushed = true }
        controller.onPanesClosed = { closedIDs.append(contentsOf: $0) }

        XCTAssertTrue(controller.canClosePaneOrTab)
        XCTAssertTrue(controller.closeActivePaneOrTab())
        XCTAssertTrue(flushed)
        XCTAssertEqual(closedIDs, [initialPaneID])
        XCTAssertEqual(controller.tabs.count, 1)
        XCTAssertEqual(controller.activeSelection, .empty)
        XCTAssertNil(controller.activeSelection.activeNotePath)
        XCTAssertFalse(controller.canClosePaneOrTab)
        XCTAssertFalse(controller.closeActivePaneOrTab(), "Closing an already empty last tab is a no-op")
        XCTAssertFalse(controller.goBackInActivePane(), "Back on empty detail must not jump to Home")
        XCTAssertEqual(controller.activeSelection, .empty)
        XCTAssertFalse(controller.splitActivePane(axis: .vertical), "Splitting an empty pane without a target must fail")

        // Empty selection persists across reloads.
        let reloaded = WorkspaceLayoutController(layoutStore: layoutStore)
        XCTAssertEqual(reloaded.activeSelection, .empty)

        // Navigating from empty replaces the empty placeholder in history so Back does not return to empty.
        controller.navigateActivePane(to: .note(path: "notes/a.md"))
        XCTAssertEqual(controller.activeSelection, .note(path: "notes/a.md"))
        XCTAssertFalse(controller.canGoBackInActivePane)

        // Closing again returns to empty; createTab / createBackgroundTab / split(opening:) reuse the empty slot.
        XCTAssertTrue(controller.closeActivePaneOrTab())
        XCTAssertEqual(controller.activeSelection, .empty)
        controller.createTab(opening: .note(path: "home.md"))
        XCTAssertEqual(controller.tabs.count, 1, "Creating a tab from empty must reuse the empty slot")
        XCTAssertEqual(controller.activeSelection, .note(path: "home.md"))

        XCTAssertTrue(controller.closeActivePaneOrTab())
        XCTAssertEqual(controller.activeSelection, .empty)
        controller.createBackgroundTab(opening: .note(path: "notes/b.md"))
        XCTAssertEqual(controller.tabs.count, 1)
        XCTAssertEqual(controller.activeSelection, .note(path: "notes/b.md"))

        XCTAssertTrue(controller.closeActivePaneOrTab())
        XCTAssertEqual(controller.activeSelection, .empty)
        XCTAssertTrue(controller.splitActivePane(axis: .vertical, opening: .note(path: "notes/c.md")))
        XCTAssertEqual(controller.tabs.count, 1)
        XCTAssertEqual(controller.activeTab.paneCount, 1)
        XCTAssertEqual(controller.activeSelection, .note(path: "notes/c.md"))
    }

    func testReopenClosedTabRestoresIndexSplitGeometryAndNavigationHistory() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let layoutStore = WorkspaceLayoutStore(rootDirectory: dir)
        let controller = WorkspaceLayoutController(
            layoutStore: layoutStore,
            initialSelection: .note(path: "notes/a.md")
        )
        XCTAssertFalse(controller.canReopenClosedTab)
        XCTAssertFalse(controller.reopenClosedTab())

        // Tab 1: notes/b0.md -> notes/b1.md with a vertical split at 0.35 ratio
        let tabBID = controller.createTab(opening: .note(path: "notes/b0.md"))
        controller.navigateActivePane(to: .note(path: "notes/b1.md"))
        XCTAssertTrue(controller.splitActivePane(axis: .vertical, opening: .note(path: "notes/b2.md")))
        if case .split(let splitID, _, _, _, _) = controller.activeTab.root {
            controller.updateSplitRatio(splitID: splitID, ratio: 0.35)
        } else {
            XCTFail("Expected split root")
        }

        // Tab 2: notes/c.md
        _ = controller.createTab(opening: .note(path: "notes/c.md"))
        XCTAssertEqual(controller.tabs.count, 3)

        // Close middle tab B
        XCTAssertTrue(controller.closeTab(id: tabBID))
        XCTAssertEqual(controller.tabs.count, 2)
        XCTAssertTrue(controller.canReopenClosedTab)

        // Reopen B: returns at index 1 with split ratio 0.35 and navigation history intact
        XCTAssertTrue(controller.reopenClosedTab())
        XCTAssertEqual(controller.tabs.count, 3)
        XCTAssertEqual(controller.activeTabIndex, 1)
        XCTAssertEqual(controller.activeTab.paneCount, 2)
        if case .split(_, let axis, let ratio, let first, _) = controller.activeTab.root {
            XCTAssertEqual(axis, .vertical)
            XCTAssertEqual(ratio, 0.35, accuracy: 0.001)
            let firstPaneID = first.firstLeafID
            controller.focusPane(id: firstPaneID)
            XCTAssertEqual(controller.activeSelection, .note(path: "notes/b1.md"))
            XCTAssertTrue(controller.goBackInActivePane())
            XCTAssertEqual(controller.activeSelection, .note(path: "notes/b0.md"))
        } else {
            XCTFail("Expected restored split tree")
        }
        XCTAssertFalse(controller.canReopenClosedTab)

        // Single-tab last-pane reset to .empty is also undoable and replaces the empty slot
        let single = WorkspaceLayoutController(
            layoutStore: nil,
            initialSelection: .note(path: "notes/only.md")
        )
        XCTAssertTrue(single.closeActivePaneOrTab())
        XCTAssertEqual(single.activeSelection, .empty)
        XCTAssertTrue(single.canReopenClosedTab)
        XCTAssertTrue(single.reopenClosedTab())
        XCTAssertEqual(single.tabs.count, 1)
        XCTAssertEqual(single.activeSelection, .note(path: "notes/only.md"))
    }

    func testReopenClosedSplitPaneRestoresIntoParentAndFallsBackWhenParentGone() {
        let controller = WorkspaceLayoutController(initialSelection: .note(path: "notes/left.md"))
        XCTAssertTrue(controller.splitActivePane(axis: .vertical, opening: .note(path: "notes/right.md")))
        if case .split(let splitID, _, _, _, _) = controller.activeTab.root {
            controller.updateSplitRatio(splitID: splitID, ratio: 0.4)
        }
        let rightPaneID = controller.activePaneID
        XCTAssertEqual(controller.activeSelection, .note(path: "notes/right.md"))

        // Close right pane via closeActivePaneOrTab
        XCTAssertTrue(controller.closeActivePaneOrTab())
        XCTAssertEqual(controller.activeTab.paneCount, 1)
        XCTAssertEqual(controller.activeSelection, .note(path: "notes/left.md"))
        XCTAssertTrue(controller.canReopenClosedTab)

        // Reopen restores right pane into the same tab at 0.4 ratio
        XCTAssertTrue(controller.reopenClosedTab())
        XCTAssertEqual(controller.tabs.count, 1)
        XCTAssertEqual(controller.activeTab.paneCount, 2)
        XCTAssertEqual(controller.activeSelection, .note(path: "notes/right.md"))
        XCTAssertEqual(controller.activePaneID, rightPaneID)
        if case .split(_, let axis, let ratio, _, _) = controller.activeTab.root {
            XCTAssertEqual(axis, .vertical)
            XCTAssertEqual(ratio, 0.4, accuracy: 0.001)
        } else {
            XCTFail("Expected re-split root")
        }

        // Now close the pane, then open another tab and close the original tab,
        // then reopen twice: first reopens the original tab, second re-splits the pane back into it!
        let parentTabID = controller.activeTabID
        XCTAssertTrue(controller.closePane(id: rightPaneID))
        _ = controller.createTab(opening: .note(path: "notes/other.md"))
        XCTAssertTrue(controller.closeTab(id: parentTabID))

        // Reopen 1: restores parentTabID
        XCTAssertTrue(controller.reopenClosedTab())
        XCTAssertEqual(controller.activeTabID, parentTabID)
        XCTAssertEqual(controller.activeTab.paneCount, 1)

        // Reopen 2: parentTabID + sibling are back, so rightPane re-splits into parentTabID
        XCTAssertTrue(controller.reopenClosedTab())
        XCTAssertEqual(controller.activeTabID, parentTabID)
        XCTAssertEqual(controller.activeTab.paneCount, 2)
        XCTAssertEqual(controller.activeSelection, .note(path: "notes/right.md"))

        // Fallback when parent tab is no longer open
        let c3 = WorkspaceLayoutController(initialSelection: .note(path: "notes/p1.md"))
        XCTAssertTrue(c3.splitActivePane(axis: .vertical, opening: .note(path: "notes/p2.md")))
        XCTAssertTrue(c3.closePane(id: c3.activePaneID)) // pushes p2
        let keepTab = c3.createTab(opening: .note(path: "notes/keep.md"))
        c3.selectTab(at: 0)
        c3.navigateActivePane(to: .empty, recordHistory: false)
        XCTAssertTrue(c3.closeTab(id: c3.tabs[0].id)) // empty tab is suppressed, so p2 remains top of stack
        XCTAssertEqual(c3.tabs.count, 1)
        XCTAssertEqual(c3.activeTabID, keepTab)
        XCTAssertTrue(c3.reopenClosedTab()) // parent tab is gone -> opens p2 as a new tab
        XCTAssertEqual(c3.tabs.count, 2)
        XCTAssertEqual(c3.activeSelection, .note(path: "notes/p2.md"))
    }

    func testReopenSplitPaneAfterResettingLastPaneReSplitsParentTab() {
        let controller = WorkspaceLayoutController(initialSelection: .note(path: "notes/a.md"))
        XCTAssertTrue(controller.splitActivePane(axis: .vertical, opening: .note(path: "notes/b.md")))
        XCTAssertTrue(controller.closeActivePaneOrTab()) // closes pane b
        XCTAssertTrue(controller.closeActivePaneOrTab()) // resets last pane a to .empty
        XCTAssertTrue(controller.reopenClosedTab())      // restores a (replaces empty placeholder)
        XCTAssertTrue(controller.reopenClosedTab())      // re-splits b into restored tab
        XCTAssertEqual(controller.tabs.count, 1)
        XCTAssertEqual(controller.activeTab.paneCount, 2)
        XCTAssertEqual(controller.activeSelection, .note(path: "notes/b.md"))
    }

    func testReopenClosedOtherTabsRestoresBatchAtomically() {
        let controller = WorkspaceLayoutController(initialSelection: .note(path: "notes/0.md"))
        let tab1 = controller.createTab(opening: .note(path: "notes/1.md"))
        _ = controller.createTab(opening: .note(path: "notes/2.md"))
        _ = controller.createTab(opening: .note(path: "notes/3.md"))

        controller.closeOtherTabs(keeping: tab1)
        XCTAssertEqual(controller.tabs.count, 1)
        XCTAssertEqual(controller.activeSelection, .note(path: "notes/1.md"))
        XCTAssertTrue(controller.canReopenClosedTab)

        XCTAssertTrue(controller.reopenClosedTab())
        XCTAssertEqual(controller.tabs.map(\.activePane.selection), [
            .note(path: "notes/0.md"),
            .note(path: "notes/1.md"),
            .note(path: "notes/2.md"),
            .note(path: "notes/3.md"),
        ])
        XCTAssertFalse(controller.canReopenClosedTab)
    }

    func testReopenClosedTabSuppressesEmptyTransientAndCapsHistory() {
        let controller = WorkspaceLayoutController(initialSelection: .note(path: "notes/base.md"))
        let emptyTab = controller.createTab(opening: .empty)
        XCTAssertTrue(controller.closeTab(id: emptyTab))
        XCTAssertFalse(controller.canReopenClosedTab, "Empty tab must not be recorded")

        let pendingTab = controller.createTab(opening: .pendingURI(title: "Loading"))
        XCTAssertTrue(controller.closeTab(id: pendingTab))
        XCTAssertFalse(controller.canReopenClosedTab, "Transient tab must not be recorded")

        let total = WorkspaceLayoutController.maxClosedHistoryCount + 5
        for idx in 0..<total {
            let tabID = controller.createTab(opening: .note(path: "notes/item-\(idx).md"))
            XCTAssertTrue(controller.closeTab(id: tabID))
        }
        XCTAssertEqual(
            controller.closedHistoryByLayout[controller.activeLayoutID]?.count,
            WorkspaceLayoutController.maxClosedHistoryCount
        )

        var reopenedPaths: [String] = []
        while controller.reopenClosedTab() {
            if case .note(let path) = controller.activeSelection {
                reopenedPaths.append(path)
            }
        }
        XCTAssertEqual(reopenedPaths.count, WorkspaceLayoutController.maxClosedHistoryCount)
        XCTAssertEqual(reopenedPaths.first, "notes/item-\(total - 1).md")
        XCTAssertEqual(reopenedPaths.last, "notes/item-5.md")
    }

    func testClosedTabHistoryIsPerLayoutAndClearedOnDeleteLayout() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let layoutStore = WorkspaceLayoutStore(rootDirectory: dir)
        let controller = WorkspaceLayoutController(
            layoutStore: layoutStore,
            initialSelection: .note(path: "notes/default.md")
        )
        let workID = WorkspaceLayoutID(rawValue: "work")
        controller.switchLayout(to: workID, fallbackSelection: .note(path: "notes/work-home.md"))
        let closedInWork = controller.createTab(opening: .note(path: "notes/work-task.md"))
        XCTAssertTrue(controller.closeTab(id: closedInWork))
        XCTAssertTrue(controller.canReopenClosedTab)

        // Switching back to default isolates closed history
        controller.switchLayout(to: .default)
        XCTAssertFalse(controller.canReopenClosedTab)

        // Switching back to work still has its closed tab
        controller.switchLayout(to: workID)
        XCTAssertTrue(controller.canReopenClosedTab)

        // Deleting work clears its closed history
        XCTAssertTrue(controller.deleteLayout(id: workID))
        XCTAssertNil(controller.closedHistoryByLayout[workID])
    }

    func testClosedTabHistoryReconcilesMovedAndDeletedNotes() throws {
        let controller = WorkspaceLayoutController(initialSelection: .note(path: "notes/base.md"))

        let movedTab = controller.createTab(opening: .note(path: "notes/old-history.md"))
        controller.navigateActivePane(to: .note(path: "notes/old.md"))
        XCTAssertTrue(controller.closeTab(id: movedTab))

        let deletedTab = controller.createTab(opening: .note(path: "notes/doomed.md"))
        XCTAssertTrue(controller.closeTab(id: deletedTab))

        controller.remapMovedPaths([
            "notes/old.md": "notes/renamed.md",
            "notes/old-history.md": "notes/renamed-history.md",
        ])
        controller.handleDeletedNotes(["notes/doomed.md"])

        // Doomed tab was pruned; first reopen gets the renamed tab with remapped back history
        XCTAssertTrue(controller.reopenClosedTab())
        XCTAssertEqual(controller.activeSelection, .note(path: "notes/renamed.md"))
        XCTAssertTrue(controller.goBackInActivePane())
        XCTAssertEqual(controller.activeSelection, .note(path: "notes/renamed-history.md"))
        XCTAssertFalse(controller.canReopenClosedTab)

        // Verify reconcileDeletedNotes(against:) also prunes closed entries removed from WorkspaceStore
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try WorkspaceStore(rootDirectory: dir)
        store.edit("notes/keep.md", text: "# Keep\n")

        let syncController = WorkspaceLayoutController(initialSelection: .note(path: "notes/keep.md"))
        let goneTab = syncController.createTab(opening: .note(path: "notes/sync-deleted.md"))
        XCTAssertTrue(syncController.closeTab(id: goneTab))
        XCTAssertTrue(syncController.canReopenClosedTab)

        syncController.reconcileDeletedNotes(against: store)
        XCTAssertFalse(syncController.canReopenClosedTab)
    }

    func testMountedTabsMRUOrderBoundsEvictionAndCrossTabUpdates() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let layoutStore = WorkspaceLayoutStore(rootDirectory: dir)
        let controller = WorkspaceLayoutController(
            layoutStore: layoutStore,
            initialSelection: .note(path: "notes/0.md")
        )
        let firstTabID = controller.activeTabID
        let firstPaneID = controller.activePaneID
        XCTAssertEqual(controller.mountedTabIDs, [firstTabID])
        XCTAssertEqual(controller.mountedLeafPaneIDs, [firstPaneID])

        // Create more tabs than maxMountedTabs (8); mountedTabIDs stays bounded and preserves `tabs` order.
        var createdTabIDs: [UUID] = [firstTabID]
        for i in 1...10 {
            let id = controller.createTab(opening: .note(path: "notes/\(i).md"))
            createdTabIDs.append(id)
        }
        XCTAssertEqual(controller.tabs.count, 11)
        XCTAssertEqual(controller.mountedTabs.count, WorkspaceLayoutController.maxMountedTabs)
        XCTAssertEqual(
            controller.mountedTabIDs,
            Array(createdTabIDs.suffix(WorkspaceLayoutController.maxMountedTabs)),
            "Mounted tabs should keep the 8 most recently visited tabs in stable tab-strip order"
        )
        XCTAssertFalse(controller.mountedTabIDs.contains(firstTabID))

        // Selecting an evicted tab remounts it in its original strip slot and evicts the oldest mounted tab.
        controller.selectTab(id: firstTabID)
        XCTAssertEqual(controller.mountedTabs.count, WorkspaceLayoutController.maxMountedTabs)
        XCTAssertEqual(controller.mountedTabIDs.first, firstTabID)
        XCTAssertFalse(controller.mountedTabIDs.contains(createdTabIDs[3]))

        // Cross-tab pane update and navigation work on mounted inactive tabs without changing activeTabID.
        let secondTabID = createdTabIDs[10]
        let secondPaneID = try XCTUnwrap(controller.tabs.first(where: { $0.id == secondTabID })?.activePaneID)
        controller.updatePane(id: secondPaneID, inTab: secondTabID) { pane in
            pane.detailNavPath = [.file(path: "notes/pushed.md", autoFocus: false)]
        }
        XCTAssertEqual(
            controller.pane(id: secondPaneID, inTab: secondTabID)?.detailNavPath,
            [.file(path: "notes/pushed.md", autoFocus: false)]
        )
        XCTAssertEqual(controller.activeTabID, firstTabID)

        controller.navigatePane(id: secondPaneID, to: .note(path: "notes/updated-inactive.md"))
        XCTAssertEqual(
            controller.pane(id: secondPaneID, inTab: secondTabID)?.selection,
            .note(path: "notes/updated-inactive.md")
        )
        XCTAssertEqual(controller.activeTabID, firstTabID)

        // Closing a mounted tab prunes it immediately.
        XCTAssertTrue(controller.closeTab(id: secondTabID))
        XCTAssertFalse(controller.mountedTabIDs.contains(secondTabID))
        XCTAssertFalse(controller.mountedLeafPaneIDs.contains(secondPaneID))

        // Closing the active tab when an evicted tab sits at index 0 must not spuriously remount index 0.
        let t0 = createdTabIDs[0]
        let t3 = createdTabIDs[3]
        controller.selectTab(id: createdTabIDs[4])
        controller.selectTab(id: createdTabIDs[5])
        controller.selectTab(id: createdTabIDs[6])
        controller.selectTab(id: createdTabIDs[7])
        controller.selectTab(id: createdTabIDs[8])
        controller.selectTab(id: createdTabIDs[9])
        controller.selectTab(id: createdTabIDs[2])
        controller.selectTab(id: t3)
        XCTAssertFalse(controller.mountedTabIDs.contains(t0))
        let bg = controller.createBackgroundTab(opening: .note(path: "notes/bg.md"))
        XCTAssertTrue(controller.closeTab(id: t3))
        XCTAssertEqual(controller.activeTabID, bg)
        XCTAssertFalse(controller.mountedTabIDs.contains(t0), "Evicted tab 0 must not be spuriously remounted on active tab close")

        // Switching layouts must mount only the restored layout's active tab, not an unvisited tab 0.
        let altLayout = WorkspaceLayoutID(rawValue: "alt")
        let altController = WorkspaceLayoutController(
            layoutStore: layoutStore,
            initialLayoutID: altLayout,
            initialSelection: .note(path: "alt/0.md")
        )
        _ = altController.createTab(opening: .note(path: "alt/1.md"))
        let altActive = altController.createTab(opening: .note(path: "alt/2.md"))
        controller.switchLayout(to: altLayout)
        XCTAssertEqual(controller.mountedTabIDs, [altActive])
    }

    func testPendingSubNoteSelectionUsesPaneHistoryAndReplacesOnCommit() throws {
        let controller = WorkspaceLayoutController(
            layoutStore: nil,
            initialSelection: .note(path: "projects/move/before-moving.md")
        )
        let block = MarkdownBlock(
            id: "todo-1",
            kind: .checklist(checked: false, indentLevel: 0),
            rawRange: NSRange(location: 0, length: 24),
            lineRange: NSRange(location: 0, length: 24),
            prefixRange: NSRange(location: 0, length: 6),
            contentRange: NSRange(location: 6, length: 18),
            rawText: "- [ ] King mattress #buy",
            displayText: "King mattress #buy",
            linkTarget: nil,
            isExternalLink: false
        )
        let draft = PendingSubNote(parentPath: "projects/move/before-moving.md", block: block)
        let proposedPath = "projects/move/before-moving/king-mattress-buy.md"
        let pendingSelection = WorkspaceSidebarSelection.pendingSubNote(path: proposedPath, draft: draft)

        controller.navigateActivePane(to: pendingSelection)
        XCTAssertEqual(controller.activeSelection, pendingSelection)
        XCTAssertTrue(controller.activePane.detailNavPath.isEmpty)
        XCTAssertTrue(controller.canGoBackInActivePane)
        XCTAssertEqual(pendingSelection.persistedSelection, .empty)
        #if targetEnvironment(macCatalyst)
        XCTAssertEqual(
            MacBreadcrumbBar.destination(for: pendingSelection),
            .file(path: proposedPath, autoFocus: false, pendingSubNote: draft)
        )
        #endif

        // Promoting the pending sub-note to a real note replaces the current history entry in-place.
        controller.navigateActivePane(to: .note(path: proposedPath))
        XCTAssertEqual(controller.activeSelection, .note(path: proposedPath))
        XCTAssertEqual(controller.activePane.history.count, 2)
        XCTAssertEqual(controller.activePane.historyIndex, 1)

        // Back returns to the parent note; sidebar navigation to another note works cleanly.
        XCTAssertTrue(controller.goBackInActivePane())
        XCTAssertEqual(controller.activeSelection, .note(path: "projects/move/before-moving.md"))

        controller.navigateActivePane(to: .note(path: "family/health-and-doctors.md"))
        XCTAssertEqual(controller.activeSelection, .note(path: "family/health-and-doctors.md"))
        XCTAssertTrue(controller.activePane.detailNavPath.isEmpty)
    }
}
