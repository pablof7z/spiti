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
        try sync.saveViewNote(view, at: path)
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
        try sync.setArchived(true, path: "views/board.md")
        XCTAssertTrue(store.isDirectlyArchived(path: "views/board.md"))
        XCTAssertFalse(store.isDirectlyArchived(path: "views/schedule.md"))

        try sync.setArchived(false, path: "views/board.md")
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

        // Verify root remains intact.
        try sync.setArchived(true, path: WorkspacePath.rootStoragePath)
        XCTAssertFalse(store.isArchived(path: WorkspacePath.rootStoragePath))
    }

    func testSyntheticPluginContributesOverflowActionsAndSettingsSections() throws {
        let dir = try makeTempDir()
        let store = try WorkspaceStore(rootDirectory: dir)
        var actionFired = false

        final class SyntheticPlugin: SpitiUIPlugin {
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
}
