import SwiftUI
import UIKit
import XCTest
@testable import Spiti

final class HiddenPathsTests: XCTestCase {
    private let groupKey = "22222222-2222-2222-2222-222222222222"

    // MARK: - LayeredSettingsResolver Hidden Path Rules

    func testHiddenPathInheritancePrecedenceAndRootProtection() {
        var local = LocalSettingsDocument()
        var shared: [String: SettingsNode] = [:]

        // Root "/" can never be hidden even if present in raw JSON.
        var rootNode = SettingsNode()
        rootNode.isHidden = true
        shared["/"] = rootNode
        local.groupPaths[groupKey] = ["/": rootNode]

        XCTAssertFalse(
            LayeredSettingsResolver.resolveHidden(groupKey: groupKey, path: "/", local: local, shared: shared).value
        )
        XCTAssertFalse(
            LayeredSettingsResolver.resolveHidden(groupKey: groupKey, path: "/notes/a", local: local, shared: shared).value
        )
        XCTAssertNil(
            LayeredSettingsResolver.updatedSharedDirectoryNodeForHidden(
                true,
                target: SettingsPathTarget(scopePath: "/", isDirectory: true, displayTitle: "/"),
                shared: shared
            )
        )

        // Marking /views hidden via shared settings cascades to all descendants and spares /views-2.
        let viewsTarget = SettingsPathTarget(scopePath: "/views", isDirectory: true, displayTitle: "Views (/views)")
        let write = LayeredSettingsResolver.updatedSharedDirectoryNodeForHidden(true, target: viewsTarget, shared: [:])
        XCTAssertEqual(write?.directoryPath, "/views")
        XCTAssertEqual(write?.node?.isHidden, true)
        shared = ["/views": write!.node!]
        local = LocalSettingsDocument()

        let rViews = LayeredSettingsResolver.resolveHidden(groupKey: groupKey, path: "/views", local: local, shared: shared)
        XCTAssertTrue(rViews.value)
        XCTAssertEqual(rViews.explicitShared, true)
        XCTAssertEqual(rViews.source, .sharedPath("/views"))

        let rChild = LayeredSettingsResolver.resolveHidden(groupKey: groupKey, path: "/views/work-board/sub", local: local, shared: shared)
        XCTAssertTrue(rChild.value)
        XCTAssertNil(rChild.explicitShared)
        XCTAssertTrue(rChild.inheritedForShared)
        XCTAssertEqual(rChild.source, .sharedPath("/views"))

        XCTAssertFalse(
            LayeredSettingsResolver.resolveHidden(groupKey: groupKey, path: "/views-2/note", local: local, shared: shared).value
        )

        // Stale personal child override (hidden: false) is ignored; group-level shared ancestor hidden: true stays authoritative.
        LayeredSettingsResolver.setPersonalPathHidden(false, groupKey: groupKey, path: "/views/public", local: &local, shared: shared)
        let rPublic = LayeredSettingsResolver.resolveHidden(groupKey: groupKey, path: "/views/public/doc", local: local, shared: shared)
        XCTAssertTrue(rPublic.value)
        XCTAssertEqual(rPublic.source, .sharedPath("/views"))

        // Unhiding /views prunes the shared node (preserving unknown keys when present).
        var withExtra = shared["/views"]!
        withExtra.raw["custom_flag"] = .string("keep")
        shared["/views"] = withExtra
        let unhideWithExtra = LayeredSettingsResolver.updatedSharedDirectoryNodeForHidden(false, target: viewsTarget, shared: shared)
        XCTAssertNil(unhideWithExtra?.node?.isHidden)
        XCTAssertEqual(unhideWithExtra?.node?.raw["custom_flag"], .string("keep"))

        shared["/views"] = write!.node!
        let unhideEmpty = LayeredSettingsResolver.updatedSharedDirectoryNodeForHidden(false, target: viewsTarget, shared: shared)
        XCTAssertNil(unhideEmpty?.node, "Empty .settings.json node should prune to nil")
    }

    func testNamedNoteHiddenTargetsContainingDirectoryChildrenAndCascadesToCompanionSubtree() {
        var shared: [String: SettingsNode] = [:]
        let secretTarget = LayeredSettingsResolver.target(forNotePath: "projects/secret.md", title: "Secret", in: .empty)
        XCTAssertFalse(secretTarget.isDirectory)
        XCTAssertEqual(secretTarget.scopePath, "/projects/secret")

        let write = LayeredSettingsResolver.updatedSharedDirectoryNodeForHidden(true, target: secretTarget, shared: shared)
        XCTAssertEqual(write?.directoryPath, "/projects")
        XCTAssertEqual(write?.node?.child(named: "secret")?.isHidden, true)
        shared[write!.directoryPath] = write!.node

        let local = LocalSettingsDocument()
        XCTAssertTrue(
            LayeredSettingsResolver.resolveHidden(groupKey: groupKey, path: "/projects/secret", local: local, shared: shared).value
        )
        XCTAssertTrue(
            LayeredSettingsResolver.resolveHidden(groupKey: groupKey, path: "/projects/secret/nested", local: local, shared: shared).value
        )
        XCTAssertFalse(
            LayeredSettingsResolver.resolveHidden(groupKey: groupKey, path: "/projects/public", local: local, shared: shared).value
        )

        let overrides = LayeredSettingsResolver.explicitHiddenPathOverrides(groupKey: groupKey, local: local, shared: shared)
        XCTAssertEqual(overrides.map(\.scopePath), ["/projects/secret"])
        XCTAssertEqual(overrides.first?.isSharedHidden, true)
        XCTAssertEqual(overrides.first?.isPersonalHidden, false)
    }

    // MARK: - WorkspaceIndex, Sidebar, Quick Open, and ViewEvaluator

    func testHiddenPathExclusionsAndShowHiddenToggleAcrossAllListingSurfaces() {
        let todayISO = NoteDocument.formatISODate(Date())
        let files: [String: String] = [
            "home.md": "# Home\n",
            "projects/alpha.md": "---\ndue: \(todayISO)\ndate: \(todayISO)\n---\n# Alpha\n\n- [ ] Ship feature #active\n",
            "views/todos.md": "---\ntype: view\nview_as: todos\n---\n# Todos\n",
            "views/work-board.md": "---\ntype: view\nview_as: kanban\n---\n# Work Board\n",
            "views/work-board/item.md": "---\ndue: \(todayISO)\ndate: \(todayISO)\n---\n# Hidden Item\n\n- [ ] Hidden task #views-only\n",
            "views/contact.md": "---\ntype: contact\n---\n# Hidden Contact\n\n#hidden-tag\n"
        ]

        var viewsNode = SettingsNode()
        viewsNode.isHidden = true
        let shared: [String: SettingsNode] = ["/views": viewsNode]
        let local = LocalSettingsDocument()
        let isHiddenScope: (String) -> Bool = { scopePath in
            LayeredSettingsResolver.resolveHidden(groupKey: self.groupKey, path: scopePath, local: local, shared: shared).value
        }

        let now = Date(timeIntervalSince1970: 1_765_000_000)
        let index = WorkspaceIndex.build(
            paths: files.keys.sorted(),
            textForPath: { files[$0] ?? "" },
            modifiedAtForPath: { _ in now },
            isHiddenScope: isHiddenScope
        )

        // Entry flags
        XCTAssertFalse(index.entry(forPath: "home.md")!.isHidden)
        XCTAssertFalse(index.entry(forPath: "projects/alpha.md")!.isHidden)
        XCTAssertTrue(index.entry(forPath: "views/todos.md")!.isHidden)
        XCTAssertTrue(index.entry(forPath: "views/work-board.md")!.isHidden)
        XCTAssertTrue(index.entry(forPath: "views/work-board/item.md")!.isHidden)
        XCTAssertTrue(index.entry(forPath: "views/contact.md")!.isHidden)

        // Sidebar tree omits /views (including folder without home.md) by default, reveals when includeHidden == true
        let defaultTree = WorkspaceSidebarTree.build(
            from: index.entries,
            textForPath: { files[$0] ?? "" },
            includeHidden: false,
            isHiddenDirectory: { isHiddenScope("/\($0)") }
        )
        XCTAssertFalse(defaultTree.contains(where: { $0.childDirectory.lowercased() == "views" }))
        XCTAssertTrue(defaultTree.contains(where: { $0.childDirectory.lowercased() == "projects" }))

        let revealedTree = WorkspaceSidebarTree.build(
            from: index.entries,
            textForPath: { files[$0] ?? "" },
            includeHidden: true,
            isHiddenDirectory: { isHiddenScope("/\($0)") }
        )
        let viewsFolder = revealedTree.first(where: { $0.childDirectory.lowercased() == "views" })
        XCTAssertNotNil(viewsFolder)
        XCTAssertEqual(viewsFolder?.isHidden, true)
        XCTAssertEqual(viewsFolder?.children?.first?.isHidden, true)

        // Launcher omits hidden notes and folders by default, avoids false Create on exact hidden path,
        // and includes hidden items when includeHidden == true.
        let emptyHiddenOff = LauncherRanker.rank(
            tab: .paths,
            input: LauncherRanker.resolveInput(""),
            entries: index.entries,
            includeHidden: false,
            isHiddenFolder: { isHiddenScope("/\($0)") }
        )
        XCTAssertFalse(emptyHiddenOff.contains(where: { $0.notePath?.hasPrefix("views/") == true }))

        let typedHiddenOff = LauncherRanker.rank(
            tab: .paths,
            input: LauncherRanker.resolveInput("views/todos"),
            entries: index.entries,
            includeHidden: false,
            isHiddenFolder: { isHiddenScope("/\($0)") }
        )
        XCTAssertFalse(typedHiddenOff.contains(where: { $0.notePath == "views/todos.md" }))
        XCTAssertFalse(
            typedHiddenOff.contains(where: { $0.target?.openLogicalPath != nil }),
            "Typing an existing hidden note path must not offer to create a duplicate"
        )

        let typedHiddenOn = LauncherRanker.rank(
            tab: .paths,
            input: LauncherRanker.resolveInput("views/todos"),
            entries: index.entries,
            includeHidden: true,
            isHiddenFolder: { isHiddenScope("/\($0)") }
        )
        let matchedView = typedHiddenOn.first(where: { $0.notePath == "views/todos.md" })
        XCTAssertNotNil(matchedView)
        XCTAssertEqual(matchedView?.isHidden, true)

        // WorkspaceIndex default collections exclude hidden notes
        XCTAssertEqual(index.recentItems().map(\.path).contains("views/work-board/item.md"), false)
        XCTAssertTrue(index.contacts.isEmpty)
        XCTAssertEqual(index.contacts(in: .home, includeHidden: true).map(\.path), ["views/contact.md"])
        XCTAssertFalse(index.allTags.contains(where: { $0.tag == "views-only" }))
        // Default root directory cards include home.md and non-hidden implicit directory projects/, while excluding hidden views/
        XCTAssertEqual(Set(index.directoryCards(forDocumentPath: "").map(\.path)), Set(["home.md", "projects.md"]))
        let revealedRootCards = index.directoryCards(forDocumentPath: "", includeHidden: true)
        XCTAssertEqual(Set(revealedRootCards.map(\.path)), Set(["home.md", "projects.md", "views.md"]))
        XCTAssertEqual(revealedRootCards.first(where: { $0.path == "views.md" })?.isHidden, true)
        XCTAssertEqual(revealedRootCards.first(where: { $0.path == "projects.md" })?.isHidden, false)

        // ViewEvaluator excludes hidden entries by default, includes them when includeHidden == true,
        // and includes them when a view explicitly targets the hidden path.
        let defaultContext = ViewEvaluator.Context(
            index: index,
            textForPath: { files[$0] ?? "" },
            currentMemberID: nil,
            includeHidden: false,
            isScopeHidden: isHiddenScope
        )
        let allNotesView = WorkspaceView(title: "All", filter: FilterGroup(), viewAs: .notes)
        let defaultNotesResult = ViewEvaluator.evaluate(view: allNotesView, context: defaultContext)
        XCTAssertFalse(defaultNotesResult.entries.contains(where: { $0.path == "views/work-board/item.md" }))
        XCTAssertTrue(defaultNotesResult.entries.contains(where: { $0.path == "projects/alpha.md" }))

        let allTodosView = WorkspaceView(title: "Todos", filter: FilterGroup(), viewAs: .todos)
        let defaultTodosResult = ViewEvaluator.evaluate(view: allTodosView, context: defaultContext)
        XCTAssertEqual(defaultTodosResult.todoGroups.map(\.pagePath), ["projects/alpha.md"])

        let allCalendarView = WorkspaceView(title: "Calendar", filter: FilterGroup(), viewAs: .calendar)
        // The Calendar index retains candidates for both hidden-path settings.
        let calendarPaths: Set<String> = ["projects/alpha.md", "views/work-board/item.md"]
        XCTAssertEqual(Set(index.calendar.items.map(\.pagePath)), calendarPaths)
        let defaultCalendarResult = ViewEvaluator.evaluate(view: allCalendarView, context: defaultContext)
        XCTAssertEqual(Set(defaultCalendarResult.calendarItems.map(\.pagePath)), ["projects/alpha.md"])

        // Explicit path filter targeting /views still returns items under /views even when showHiddenPaths is false
        let explicitViewsFilter = FilterGroup(
            match: .all,
            children: [.rule(FilterRule(field: .path, op: .startsWith, value: .string("/views")))]
        )
        let explicitViewsView = WorkspaceView(title: "Views Notes", filter: explicitViewsFilter, viewAs: .notes)
        let explicitViewsResult = ViewEvaluator.evaluate(view: explicitViewsView, context: defaultContext)
        XCTAssertTrue(explicitViewsResult.entries.contains(where: { $0.path == "views/work-board/item.md" }))

        // With includeHidden == true, default search includes hidden notes
        let revealedContext = ViewEvaluator.Context(
            index: index,
            textForPath: { files[$0] ?? "" },
            currentMemberID: nil,
            includeHidden: true,
            isScopeHidden: isHiddenScope
        )
        let revealedNotesResult = ViewEvaluator.evaluate(view: allNotesView, context: revealedContext)
        XCTAssertTrue(revealedNotesResult.entries.contains(where: { $0.path == "views/work-board/item.md" }))
        let revealedCalendarResult = ViewEvaluator.evaluate(view: allCalendarView, context: revealedContext)
        XCTAssertEqual(Set(revealedCalendarResult.calendarItems.map(\.pagePath)), calendarPaths)
    }

    // MARK: - Live WorkspaceStore & Pinned Views Preservation

    @MainActor
    func testStoreHidingViewsPreservesPinnedViewsAndLiveUpdatesSidebar() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("HiddenPathsStore-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try WorkspaceStore(rootDirectory: dir)
        let sync = WorkspaceSyncCoordinator(store: store, sharingEnabled: false)
        store.edit("home.md", text: "# Home\n")
        store.edit("projects/spiti.md", text: "# Spiti\n")
        store.edit("views/todos.md", text: "---\ntype: view\nview_as: todos\n---\n# Todos\n")
        store.edit("views/work-board.md", text: "---\ntype: view\nview_as: kanban\n---\n# Work Board\n")
        try store.setPinned(true, path: "views/todos.md", in: .default)

        XCTAssertTrue(store.sidebarTree.contains(where: { $0.childDirectory.lowercased() == "views" }))
        XCTAssertTrue(store.pinnedEntries(for: .default).contains(where: { $0.path == "views/todos.md" }))
        XCTAssertFalse(store.hasAnyHiddenPaths)

        // Hide /views (shared .settings.json)
        let target = LayeredSettingsResolver.target(forNotePath: "views.md", title: "Views", in: store.pathCatalog)
        XCTAssertEqual(target.scopePath, "/views")
        XCTAssertTrue(target.isDirectory)
        try sync.setSharedPathHidden(true, for: target)

        XCTAssertTrue(store.hasAnyHiddenPaths)
        XCTAssertTrue(store.isHidden(scopePath: "/views"))
        XCTAssertTrue(store.isHidden(notePath: "views/todos.md"))
        XCTAssertFalse(
            store.sidebarTree.contains(where: { $0.childDirectory.lowercased() == "views" }),
            "/views should disappear from Notes tree when hidden"
        )
        XCTAssertTrue(
            store.pinnedEntries(for: .default).contains(where: { $0.path == "views/todos.md" }),
            "Pinned views inside /views must remain visible in Pinned"
        )
        XCTAssertTrue(
            store.allViews.contains(where: { $0.id == "views/todos.md" }),
            "Views engine must continue resolving views inside hidden /views"
        )

        // Toggle Show Hidden Paths ON
        store.toggleShowHiddenPaths()
        XCTAssertTrue(store.showHiddenPaths)
        let revealedViews = store.sidebarTree.first(where: { $0.childDirectory.lowercased() == "views" })
        XCTAssertNotNil(revealedViews)
        XCTAssertEqual(revealedViews?.isHidden, true)

        // Unhide /views
        try sync.setSharedPathHidden(false, for: target)
        XCTAssertFalse(store.hasAnyHiddenPaths)
        store.showHiddenPaths = false
        XCTAssertTrue(store.sidebarTree.contains(where: { $0.childDirectory.lowercased() == "views" }))
    }

    // MARK: - Native UIKit Hierarchy Verification

    @MainActor
    func testPathAdvancedAndGroupHiddenPathsRenderNativeControls() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("HiddenPathsUI-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try WorkspaceStore(rootDirectory: dir)
        let sync = WorkspaceSyncCoordinator(store: store, sharingEnabled: false)
        store.edit("views/todos.md", text: "---\ntype: view\nview_as: todos\n---\n# Todos\n")

        let target = LayeredSettingsResolver.target(forNotePath: "views.md", title: "Views", in: .empty)
        let advancedVC = UIHostingController(
            rootView: NavigationStack {
                PathAdvancedContentView(store: store, sync: sync, target: target)
            }
        )
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = advancedVC
        window.makeKeyAndVisible()
        advancedVC.view.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))

        let switches = collectSubviews(ofType: UISwitch.self, in: advancedVC.view)
        XCTAssertFalse(switches.isEmpty, "PathAdvancedContentView should render a native UISwitch for Hide Path")

        // Verify GroupHiddenPathsSettingsView renders native switch
        try sync.setSharedPathHidden(true, for: target)
        let groupHiddenVC = UIHostingController(
            rootView: NavigationStack {
                GroupHiddenPathsSettingsView(store: store, sync: sync)
            }
        )
        window.rootViewController = groupHiddenVC
        groupHiddenVC.view.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))

        let groupSwitches = collectSubviews(ofType: UISwitch.self, in: groupHiddenVC.view)
        XCTAssertFalse(groupSwitches.isEmpty, "GroupHiddenPathsSettingsView should render a native UISwitch for Show Hidden Paths")

        window.isHidden = true
    }

    private func collectSubviews<T: UIView>(ofType type: T.Type, in root: UIView) -> [T] {
        var found: [T] = []
        if let match = root as? T {
            found.append(match)
        }
        for child in root.subviews {
            found.append(contentsOf: collectSubviews(ofType: type, in: child))
        }
        return found
    }
}
