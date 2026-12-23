import XCTest
@testable import Spiti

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
                "selection": { "kind": "note", "path": "projects/mosaico/README.md" }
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
        controller.switchLayout(to: mosaicoID, fallbackSelection: .note(path: "projects/mosaico/README.md"))
        XCTAssertEqual(controller.activeLayoutID, mosaicoID)
        XCTAssertTrue(closedEvents.isEmpty, "Switching layouts must NOT fire onPanesClosed")

        controller.splitActivePane(axis: .vertical, opening: .note(path: "projects/fava/README.md"))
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
            id: "projects/mosaico/README.md",
            title: "Mosaico",
            notePath: "projects/mosaico/README.md",
            logicalPath: "/projects/mosaico",
            childDirectory: "projects/mosaico",
            isDirectory: true,
            iconKind: .folder,
            icon: nil,
            children: [mosaicoChild]
        )
        let favaNode = WorkspaceSidebarNode(
            id: "projects/fava/README.md",
            title: "Fava",
            notePath: "projects/fava/README.md",
            logicalPath: "/projects/fava",
            childDirectory: "projects/fava",
            isDirectory: true,
            iconKind: .folder,
            icon: nil,
            children: nil
        )
        let spitiNode = WorkspaceSidebarNode(
            id: "projects/spiti/README.md",
            title: "Spiti",
            notePath: "projects/spiti/README.md",
            logicalPath: "/projects/spiti",
            childDirectory: "projects/spiti",
            isDirectory: true,
            iconKind: .folder,
            icon: nil,
            children: nil
        )
        let projectsNode = WorkspaceSidebarNode(
            id: "projects/README.md",
            title: "Projects",
            notePath: "projects/README.md",
            logicalPath: "/projects",
            childDirectory: "projects",
            isDirectory: true,
            iconKind: .folder,
            icon: nil,
            children: [mosaicoNode, favaNode, spitiNode]
        )

        let singleRootProjection = WorkspaceSidebarTree.project(
            tree: [projectsNode],
            rootPaths: ["/projects", "/projects/"],
            hoistState: WorkspaceSidebarHoistState(hoistRootPath: "projects/README.md")
        )
        XCTAssertTrue(singleRootProjection.isCustomScoped)
        XCTAssertFalse(singleRootProjection.isMissingAllConfiguredRoots)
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

        let emptySingleRootProjection = WorkspaceSidebarTree.project(
            tree: [projectsNode],
            rootPaths: ["/projects/fava"],
            hoistState: WorkspaceSidebarHoistState()
        )
        XCTAssertTrue(emptySingleRootProjection.isCustomScoped)
        XCTAssertFalse(emptySingleRootProjection.isMissingAllConfiguredRoots)
        XCTAssertEqual(
            emptySingleRootProjection.kind,
            .singleRoot(directory: "projects/fava", rootNodeID: favaNode.id, rootNotePath: favaNode.notePath)
        )
        XCTAssertTrue(
            emptySingleRootProjection.nodes.isEmpty,
            "Empty single-root folder must not render a redundant root row underneath the layout header"
        )

        let projection = WorkspaceSidebarTree.project(
            tree: [projectsNode],
            rootPaths: ["/projects/mosaico", "/projects/fava"],
            hoistState: WorkspaceSidebarHoistState(hoistRootPath: "projects/spiti/README.md")
        )
        XCTAssertEqual(projection.kind, .multiRoot)
        XCTAssertTrue(projection.isCustomScoped)
        XCTAssertFalse(projection.isMissingAllConfiguredRoots)
        XCTAssertNil(projection.hoistRootPath)
        XCTAssertNil(projection.scopedRootDirectory)
        XCTAssertEqual(projection.nodes.map(\.id), [mosaicoNode.id, favaNode.id])

        let missingProjection = WorkspaceSidebarTree.project(
            tree: [projectsNode],
            rootPaths: ["/projects/deleted"],
            hoistState: WorkspaceSidebarHoistState()
        )
        XCTAssertEqual(missingProjection.kind, .missingRoots)
        XCTAssertTrue(missingProjection.isCustomScoped)
        XCTAssertTrue(missingProjection.isMissingAllConfiguredRoots)
        XCTAssertTrue(missingProjection.nodes.isEmpty)

        let catalog = LogicalPathCatalog(storagePaths: [
            "projects/mosaico/spec.md",
            "projects/fava/README.md",
            "projects/spiti/README.md",
        ])
        let scope = WorkspaceLayoutScope(
            layoutID: WorkspaceLayoutID(rawValue: "mosaico"),
            rootPaths: ["/projects/mosaico", "/projects/fava"]
        )
        XCTAssertTrue(scope.contains(path: "projects/mosaico/spec.md", in: catalog))
        XCTAssertTrue(scope.contains(path: "projects/fava/README.md", in: catalog))
        XCTAssertFalse(scope.contains(path: "projects/spiti/README.md", in: catalog))

        let input = ["projects/spiti/README.md", "projects/fava/README.md", "projects/mosaico/spec.md"]
        let boosted = scope.applySearchOrdering(input, pathOf: { $0 }, in: catalog, strictOnly: false)
        XCTAssertEqual(boosted, ["projects/fava/README.md", "projects/mosaico/spec.md", "projects/spiti/README.md"])

        let strict = scope.applySearchOrdering(input, pathOf: { $0 }, in: catalog, strictOnly: true)
        XCTAssertEqual(strict, ["projects/fava/README.md", "projects/mosaico/spec.md"])
    }

    func testKeymapDynamicLayoutCommandsSurviveRenameAndPruneOnDelete() {
        let suite = UserDefaults(suiteName: "spiti-layout-keymap-\(UUID().uuidString)")!
        let keymap = KeymapStore(defaults: suite, isMac: true)
        let mosaicoID = WorkspaceLayoutID(rawValue: "mosaico")
        let target = CommandTarget.command(id: CommandID.switchLayout(id: mosaicoID))

        keymap.syncDynamicLayoutCommands([
            .makeDefault(),
            WorkspaceLayoutDefinition(id: mosaicoID, order: 1, name: "Mosaico", icon: "🧩", rootPaths: ["/projects/mosaico"], pinnedPaths: []),
        ])
        XCTAssertEqual(keymap.dynamicLayoutCommands.count, 2)
        XCTAssertEqual(keymap.title(for: target), "Layout: Switch to Mosaico")

        let binding = HotkeyBinding(key: .character("m"), modifiers: [.command, .control])
        keymap.setBinding(binding, for: target, title: "Layout: Switch to Mosaico")
        XCTAssertEqual(keymap.binding(for: target), binding)

        // Rename Mosaico -> Fabric: hotkey binding stays attached to stable layout ID and title updates.
        keymap.syncDynamicLayoutCommands([
            .makeDefault(),
            WorkspaceLayoutDefinition(id: mosaicoID, order: 1, name: "Fabric", icon: "🧩", rootPaths: ["/projects/mosaico"], pinnedPaths: []),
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
        store.edit("projects/mosaico/README.md", text: "# Mosaico\n")
        store.edit("projects/spiti/README.md", text: "# Spiti\n")

        try store.setPinned(true, path: "projects/spiti/README.md", in: .default)
        let mosaicoID = WorkspaceLayoutID(rawValue: "mosaico")
        let mosaico = WorkspaceLayoutDefinition(
            id: mosaicoID,
            order: 1,
            name: "Mosaico",
            icon: "🧩",
            rootPaths: ["/projects/mosaico"],
            pinnedPaths: []
        )
        try store.upsertLayout(mosaico)
        try store.setPinned(true, path: "projects/mosaico/README.md", in: mosaicoID)

        XCTAssertEqual(store.pinnedPaths(for: .default), ["projects/spiti/README.md"])
        XCTAssertEqual(store.pinnedPaths(for: mosaicoID), ["projects/mosaico/README.md"])
        XCTAssertTrue(store.isPinned(path: "projects/mosaico/README.md", in: mosaicoID))
        XCTAssertFalse(store.isPinned(path: "projects/mosaico/README.md", in: .default))
    }

    func testClosingLastTabClearsToEmptyAndReusesEmptySlotOnNextOpen() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let layoutStore = WorkspaceLayoutStore(rootDirectory: dir)
        let controller = WorkspaceLayoutController(
            layoutStore: layoutStore,
            initialSelection: .note(path: "projects/spiti/README.md")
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
}
