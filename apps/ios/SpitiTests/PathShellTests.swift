import SpitiPluginKit
import SwiftUI
import XCTest
@testable import Spiti

@MainActor
final class PathShellTests: XCTestCase {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("spiti-path-shell-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: dir)
        }
        return dir
    }

    private func writeViewNote(
        store: WorkspaceStore,
        sync: WorkspaceSyncCoordinator,
        path: String,
        title: String,
        viewAs: ViewPresentation
    ) throws {
        let view = WorkspaceView(
            id: path,
            title: title,
            filter: FilterGroup(id: "where"),
            viewAs: viewAs
        )
        try store.saveViewNote(view, at: path)
    }

    func testCapabilityMatrixAcrossPathKinds() throws {
        let dir = try makeTempDir()
        let store = try WorkspaceStore(rootDirectory: dir)
        let sync = WorkspaceSyncCoordinator(store: store, sharingEnabled: false)

        store.edit("notes/regular.md", text: "# Regular\nBody")
        try writeViewNote(store: store, sync: sync, path: "views/board.md", title: "Board", viewAs: .kanban)
        try writeViewNote(store: store, sync: sync, path: "views/schedule.md", title: "Schedule", viewAs: .calendar)

        let rootCaps = PathActionPolicy.capabilities(
            for: PathActionPolicy.target(for: WorkspacePath.rootStoragePath, in: store),
            in: store
        )
        XCTAssertEqual(rootCaps, [.inspectProperties, .pin, .settings])
        XCTAssertFalse(rootCaps.contains(.archive))
        XCTAssertFalse(rootCaps.contains(.hide))
        XCTAssertFalse(rootCaps.contains(.delete))

        let noteCaps = PathActionPolicy.capabilities(
            for: PathActionPolicy.target(for: "notes/regular.md", in: store),
            in: store
        )
        XCTAssertEqual(noteCaps, [.inspectProperties, .pin, .archive, .hide, .delete, .settings])

        let kanbanTarget = PathActionPolicy.target(for: "views/board.md", in: store)
        if case .view(let resolvedPath, let hasSaved) = kanbanTarget {
            XCTAssertEqual(resolvedPath, "views/board.md")
            XCTAssertTrue(hasSaved)
        } else {
            XCTFail("Expected .view target for Kanban view note")
        }
        let kanbanCaps = PathActionPolicy.capabilities(for: kanbanTarget, in: store)
        XCTAssertEqual(kanbanCaps, noteCaps, "Kanban view must share the exact same host path capabilities as a regular note")

        let calendarCaps = PathActionPolicy.capabilities(
            for: PathActionPolicy.target(for: "views/schedule.md", in: store),
            in: store
        )
        XCTAssertEqual(calendarCaps, noteCaps, "Calendar view must share the exact same host path capabilities as a regular note")

        let pluginCaps = PathActionPolicy.capabilities(
            for: .virtualPlugin(logicalPath: "/mosaico/general", resourceKind: "mosaico.channel", available: true),
            in: store
        )
        XCTAssertEqual(pluginCaps, [.settings, .hide])
        XCTAssertFalse(pluginCaps.contains(.pin))
        XCTAssertFalse(pluginCaps.contains(.archive))
        XCTAssertFalse(pluginCaps.contains(.delete))
        XCTAssertFalse(pluginCaps.contains(.inspectProperties))

        let draftCaps = PathActionPolicy.capabilities(for: .draft, in: store)
        XCTAssertEqual(draftCaps, [.inspectProperties])
    }

    func testKanbanArchiveAndCalendarHidePersistOnIntendedPaths() throws {
        let dir = try makeTempDir()
        let store = try WorkspaceStore(rootDirectory: dir)
        let sync = WorkspaceSyncCoordinator(store: store, sharingEnabled: false)

        try writeViewNote(store: store, sync: sync, path: "views/board.md", title: "Board", viewAs: .kanban)
        try writeViewNote(store: store, sync: sync, path: "views/schedule.md", title: "Schedule", viewAs: .calendar)

        // Archive Kanban view and verify persistence + non-interference with Calendar view.
        let kanbanTarget = PathActionPolicy.target(for: "views/board.md", in: store)
        XCTAssertTrue(PathActionPolicy.authorize(.archive, for: kanbanTarget, in: store))
        try store.setArchived(true, path: "views/board.md")
        XCTAssertTrue(store.isDirectlyArchived(path: "views/board.md"))
        XCTAssertFalse(store.isDirectlyArchived(path: "views/schedule.md"))

        try store.setArchived(false, path: "views/board.md")
        XCTAssertFalse(store.isDirectlyArchived(path: "views/board.md"))

        // Hide Calendar view via Advanced > Hide Path and verify persistence + inheritance.
        let calendarTarget = PathActionPolicy.target(for: "views/schedule.md", in: store)
        XCTAssertTrue(PathActionPolicy.authorize(.hide, for: calendarTarget, in: store))
        let settingsTarget = LayeredSettingsResolver.target(
            forNotePath: "views/schedule.md",
            title: "Schedule",
            in: store.pathCatalog
        )
        try sync.setSharedPathHidden(true, for: settingsTarget)
        XCTAssertTrue(store.isHidden(scopePath: settingsTarget.scopePath))
        XCTAssertFalse(store.isHidden(scopePath: "views/board"))
    }

    func testDeniedActionsDoNotMutateUnauthorizedTargets() throws {
        let dir = try makeTempDir()
        let store = try WorkspaceStore(rootDirectory: dir)
        let sync = WorkspaceSyncCoordinator(store: store, sharingEnabled: false)

        let rootTarget = PathActionPolicy.target(for: WorkspacePath.rootStoragePath, in: store)
        XCTAssertFalse(PathActionPolicy.authorize(.delete, for: rootTarget, in: store))
        XCTAssertFalse(PathActionPolicy.authorize(.archive, for: rootTarget, in: store))
        XCTAssertFalse(PathActionPolicy.authorize(.hide, for: rootTarget, in: store))

        let virtualTarget = PathShellTarget.virtualPlugin(
            logicalPath: "/synthetic/panel",
            resourceKind: "synthetic.panel",
            available: true
        )
        XCTAssertFalse(PathActionPolicy.authorize(.delete, for: virtualTarget, in: store))
        XCTAssertFalse(PathActionPolicy.authorize(.archive, for: virtualTarget, in: store))
        XCTAssertFalse(PathActionPolicy.authorize(.pin, for: virtualTarget, in: store))

        // Verify root cannot be archived.
        XCTAssertThrowsError(try store.setArchived(true, path: WorkspacePath.rootStoragePath)) { error in
            XCTAssertEqual(error as? WorkspaceWriteError, .cannotArchiveRoot)
        }
        XCTAssertFalse(store.isArchived(path: WorkspacePath.rootStoragePath))
    }

    func testSyntheticPluginContributesOverflowActionsAndSettingsSections() throws {
        let dir = try makeTempDir()
        let store = try WorkspaceStore(rootDirectory: dir)
        var actionFired = false

        final class SyntheticPlugin:
            SpitiUIPlugin,
            PluginPathOverflowActionProviding,
            PluginPathSettingsSectionProviding
        {
            let pluginID = "synthetic"
            let displayName = "Synthetic"
            let onFire: @MainActor () -> Void

            init(onFire: @escaping @MainActor () -> Void) {
                self.onFire = onFire
            }

            func pathOverflowActions(
                for resourceKind: String,
                logicalPath: String,
                context: any PluginHostContext
            ) -> [PluginPathOverflowAction] {
                guard resourceKind == "synthetic.board" else { return [] }
                return [
                    PluginPathOverflowAction(
                        id: "toggle-compact",
                        title: "Compact Rows",
                        systemImage: "list.bullet",
                        isSelected: true,
                        perform: onFire
                    )
                ]
            }

            func pathSettingsSections(
                for resourceKind: String,
                logicalPath: String,
                context: any PluginHostContext
            ) -> [PluginPathSettingsSection] {
                guard resourceKind == "synthetic.board" else { return [] }
                return [
                    PluginPathSettingsSection(
                        id: "sync-options",
                        title: "Synthetic Sync",
                        systemImage: "arrow.triangle.2.circlepath",
                        badgeText: "Live",
                        content: AnyView(Text("Sync Options"))
                    )
                ]
            }
        }

        let plugin = SyntheticPlugin { actionFired = true }
        let host = SpitiPluginHost(store: store, uiPlugins: [plugin])
        try host.setPluginEnabled("synthetic", enabled: true)

        let actions = host.pathOverflowActions(for: "synthetic.board", logicalPath: "/synthetic/board")
        XCTAssertEqual(actions.map(\.id), ["toggle-compact"])
        actions.first?.perform()
        XCTAssertTrue(actionFired)

        let sections = host.pathSettingsSections(for: "synthetic.board", logicalPath: "/synthetic/board")
        XCTAssertEqual(sections.map(\.id), ["sync-options"])
        let wrapped = sections.map { PathSettingsSectionItem(pluginSection: $0) }
        XCTAssertEqual(wrapped.first?.id, "plugin:sync-options")
        XCTAssertEqual(wrapped.first?.accessibilityIdentifier, "path-settings-plugin-sync-options-row")

        // Host capability policy still restricts virtual plugin paths.
        let caps = PathActionPolicy.capabilities(
            for: .virtualPlugin(logicalPath: "/synthetic/board", resourceKind: "synthetic.board", available: true),
            in: store
        )
        XCTAssertEqual(caps, [.settings, .hide])
    }

    func testStandaloneViewSectionsPreservesExtendedViewInheritanceOnEdit() throws {
        let dir = try makeTempDir()
        let store = try WorkspaceStore(rootDirectory: dir)
        let sync = WorkspaceSyncCoordinator(store: store, sharingEnabled: false)

        let baseFilter = FilterGroup(
            id: "where",
            children: [.rule(FilterRule(field: .tags, op: .inList, value: .stringList(["work"])))]
        )
        let baseView = WorkspaceView(id: "views/base.md", title: "Base", filter: baseFilter, viewAs: .kanban)
        try store.saveViewNote(baseView, at: "views/base.md")

        let derivedFilter = FilterGroup(
            id: "where",
            children: [.rule(FilterRule(field: .property("status"), op: .equals, value: .string("in-progress")))]
        )
        let derivedView = WorkspaceView(
            id: "views/derived.md",
            title: "Derived",
            extendsPath: "views/base.md",
            filter: derivedFilter,
            viewAs: .kanban,
            showMatchingCount: true
        )
        try store.saveViewNote(derivedView, at: "views/derived.md")

        let sections = PathSettingsSectionItem.standaloneViewSections(
            for: "views/derived.md",
            store: store,
            sync: sync
        )
        XCTAssertEqual(sections.map(\.id), ["view-display", "view-filters", "kanban-columns"])

        // Simulate editing raw view settings via standaloneViewSections:
        // raw view must never bake in the base view's filter or duplicate inherited rules.
        var rawCopy = try XCTUnwrap(store.view(at: "views/derived.md"))
        rawCopy.showMatchingCount = false
        try store.saveViewNote(rawCopy, at: "views/derived.md")

        let savedRaw = try XCTUnwrap(store.view(at: "views/derived.md"))
        XCTAssertEqual(savedRaw.extendsPath, "views/base.md")
        XCTAssertEqual(savedRaw.showMatchingCount, false)
        XCTAssertEqual(savedRaw.filter.children.count, 1)

        let resolved = try XCTUnwrap(store.resolveView(at: "views/derived.md")?.resolvedView)
        XCTAssertEqual(resolved.filter.children.count, 2)
    }

    func testHidingVirtualPluginPathHidesMountInSidebarTree() throws {
        let dir = try makeTempDir()
        let store = try WorkspaceStore(rootDirectory: dir)
        let sync = WorkspaceSyncCoordinator(store: store, sharingEnabled: false)

        let mount = PluginMountPoint(
            mountID: "m1",
            logicalPath: "/projects/spiti/mosaico",
            parentLogicalPath: "/projects/spiti",
            title: "mosaico",
            pluginID: "mosaico",
            available: true
        )
        let settingsTarget = SettingsPathTarget(
            scopePath: "/projects/spiti/mosaico",
            isDirectory: true,
            displayTitle: "mosaico"
        )
        try sync.setSharedPathHidden(true, for: settingsTarget)
        XCTAssertTrue(store.isHidden(scopePath: "/projects/spiti/mosaico"))

        let hiddenExcluded = WorkspaceSidebarTree.insertingPluginMounts(
            [mount],
            includeHidden: false,
            isHiddenPath: { store.isHidden(scopePath: $0) },
            into: []
        )
        XCTAssertTrue(hiddenExcluded.isEmpty, "Hidden virtual plugin mount must be omitted when includeHidden is false")

        let hiddenIncluded = WorkspaceSidebarTree.insertingPluginMounts(
            [mount],
            includeHidden: true,
            isHiddenPath: { store.isHidden(scopePath: $0) },
            into: []
        )
        XCTAssertEqual(hiddenIncluded.count, 1)
        XCTAssertTrue(hiddenIncluded[0].isHidden, "Hidden virtual plugin mount must be flagged isHidden when includeHidden is true")
    }

    func testVirtualPluginTargetResolutionIsCaseInsensitive() throws {
        let dir = try makeTempDir()
        let store = try WorkspaceStore(rootDirectory: dir)
        store.pluginHost.attach(store: store)
        try store.pluginHost.setPluginEnabled("mosaico", enabled: true)
        try store.pluginHost.upsertMount(
            PluginMountBinding(
                id: "m1",
                pluginID: "mosaico",
                mountPath: "/projects/spiti/mosaico",
                optionsJSON: "{}"
            )
        )

        let mixedCaseTarget = PathActionPolicy.target(
            for: "/Projects/Spiti/Mosaico/channels/general",
            in: store
        )
        XCTAssertTrue(mixedCaseTarget.isVirtualPlugin)
        XCTAssertFalse(PathActionPolicy.authorize(.pin, for: mixedCaseTarget, in: store))
        XCTAssertFalse(PathActionPolicy.authorize(.inspectProperties, for: mixedCaseTarget, in: store))
    }

    func testPathSettingsSheetFiltersHasSingleCloseActionAndValueNavigation() throws {
        let dir = try makeTempDir()
        let store = try WorkspaceStore(rootDirectory: dir)
        let sync = WorkspaceSyncCoordinator(store: store, sharingEnabled: false)
        try writeViewNote(store: store, sync: sync, path: "views/board.md", title: "Board", viewAs: .kanban)

        let target = LayeredSettingsResolver.target(forNotePath: "views/board.md", title: "Board", in: store.pathCatalog)
        let sections = PathSettingsSectionItem.standaloneViewSections(
            for: "views/board.md",
            store: store,
            sync: sync
        )

        // Mount split PathSettingsSheet starting on Filters and verify no duplicate "filter-builder-done" button.
        let filtersOnly = sections.filter { $0.id == "view-filters" }
        let splitSheet = PathSettingsSheet(
            store: store,
            sync: sync,
            target: target,
            notePath: "views/board.md",
            noteTitle: "Board",
            contributedSections: filtersOnly
        )
        .environment(\.horizontalSizeClass, .regular)

        let window = UIWindow(frame: CGRect(origin: .zero, size: CGSize(width: 900, height: 700)))
        let host = UIHostingController(rootView: splitSheet)
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.layoutIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.15))
        defer { window.isHidden = true }

        func collectAccessibilityIDs(in view: UIView) -> [String] {
            var ids: [String] = []
            if let id = view.accessibilityIdentifier, !id.isEmpty {
                ids.append(id)
            }
            for subview in view.subviews {
                ids.append(contentsOf: collectAccessibilityIDs(in: subview))
            }
            return ids
        }

        let ids = collectAccessibilityIDs(in: host.view)
        XCTAssertFalse(ids.contains("filter-builder-done"), "Embedded ViewFiltersSettingsContentView must not render a duplicate Done button")
    }

    func testFolderSidebarSortSectionOnlyAppearsForFoldersAndPreservesSidebarSort() throws {
        let dir = try makeTempDir()
        let store = try WorkspaceStore(rootDirectory: dir)
        let sync = WorkspaceSyncCoordinator(store: store, sharingEnabled: false)
        store.edit("projects/spiti/README.md", text: "# Spiti+\n")
        store.edit("projects/spiti/alpha.md", text: "# Alpha\n")
        store.edit("projects/spiti/zeta.md", text: "# Zeta\n")

        // 1. Leaf note: `folderSidebarSortSection` must return nil and PathSettingsSheet must NOT show the Sort row.
        let leafTarget = LayeredSettingsResolver.target(
            forNotePath: "projects/spiti/alpha.md",
            title: "Alpha",
            in: store.pathCatalog
        )
        XCTAssertFalse(leafTarget.isDirectory)
        XCTAssertNil(
            PathSettingsSectionItem.folderSidebarSortSection(store: store, sync: sync, target: leafTarget),
            "Leaf notes must not show the folder sidebar Sort section in Path Settings"
        )

        func mountedTexts(for target: SettingsPathTarget, notePath: String) -> Set<String> {
            let sheet = PathSettingsSheet(
                store: store,
                sync: sync,
                target: target,
                notePath: notePath,
                noteTitle: target.displayTitle,
                contributedSections: [
                    PathSettingsSectionItem.folderSidebarSortSection(store: store, sync: sync, target: target)
                ].compactMap { $0 }
            )
            .environment(\.horizontalSizeClass, .regular)

            let window = UIWindow(frame: CGRect(origin: .zero, size: CGSize(width: 900, height: 700)))
            let host = UIHostingController(rootView: sheet)
            window.rootViewController = host
            window.makeKeyAndVisible()
            host.view.layoutIfNeeded()
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
            defer { window.isHidden = true }

            var texts = Set<String>()
            func collect(in view: UIView) {
                if let label = view as? UILabel, let text = label.text, !text.isEmpty {
                    texts.insert(text)
                }
                for subview in view.subviews {
                    collect(in: subview)
                }
            }
            collect(in: host.view)
            return texts
        }

        let leafTexts = mountedTexts(for: leafTarget, notePath: "projects/spiti/alpha.md")
        XCTAssertFalse(leafTexts.contains("Sort"), "Leaf note PathSettingsSheet must omit the Sort section")
        XCTAssertFalse(leafTexts.contains("Collapse Inactive"), "Leaf note PathSettingsSheet must not mount PathSortContentView")

        // 2. Folder: `folderSidebarSortSection` returns Sort, PathSettingsSheet mounts it, and sidebar sort remains independent.
        let folderTarget = LayeredSettingsResolver.target(
            forNotePath: "projects/spiti/README.md",
            title: "Spiti+",
            in: store.pathCatalog
        )
        XCTAssertTrue(folderTarget.isDirectory)
        let folderSection = PathSettingsSectionItem.folderSidebarSortSection(store: store, sync: sync, target: folderTarget)
        XCTAssertEqual(folderSection?.id, "sort")
        let folderTexts = mountedTexts(for: folderTarget, notePath: "projects/spiti/README.md")
        XCTAssertTrue(
            folderTexts.contains("Sort") || folderTexts.contains("Collapse Inactive") || folderTexts.contains("Show Archived"),
            "Folder PathSettingsSheet must render sidebar sort controls (found: \(folderTexts.sorted()))"
        )

        // Verify independent sidebar sort still reorders children under /projects/spiti.
        try store.setPersonalPathFolderSort(SortSpec(key: .title, direction: .descending), forScopePath: folderTarget.scopePath)
        func findNode(named name: String, in nodes: [WorkspaceSidebarNode]) -> WorkspaceSidebarNode? {
            for node in nodes {
                if node.title == name { return node }
                if let children = node.children, let found = findNode(named: name, in: children) { return found }
            }
            return nil
        }
        let spitiNode = try XCTUnwrap(findNode(named: "Spiti+", in: store.sidebarTree))
        XCTAssertEqual((spitiNode.children ?? []).map(\.title), ["Zeta", "Alpha"])
    }
}
