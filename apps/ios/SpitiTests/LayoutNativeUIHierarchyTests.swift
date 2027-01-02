import SwiftUI
@testable import SpitiPlatform
@testable import SpitiMarkdown
@testable import SpitiDesignSystem
import UIKit
import XCTest
@testable import Spiti
@testable import SpitiCore

@MainActor
final class LayoutNativeUIHierarchyTests: XCTestCase {
    private func mountInWindow<V: View>(_ view: V, size: CGSize = CGSize(width: 420, height: 700)) -> (UIWindow, UIHostingController<V>) {
        let host = UIHostingController(rootView: view)
        let window = UIWindow(frame: CGRect(origin: .zero, size: size))
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.frame = window.bounds
        host.view.setNeedsLayout()
        host.view.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        return (window, host)
    }

    private func collectSubviews<T: UIView>(ofType type: T.Type, in root: UIView) -> [T] {
        var result: [T] = []
        if let match = root as? T {
            result.append(match)
        }
        for child in root.subviews {
            result.append(contentsOf: collectSubviews(ofType: type, in: child))
        }
        return result
    }

    func testSidebarLayoutHeaderRendersActiveLayoutRowAndFlatSwitcherButton() throws {
        let projectsID = WorkspaceLayoutID(rawValue: "projects")
        let projectsLayout = WorkspaceLayoutDefinition(
            id: projectsID,
            order: 1,
            name: "Projects",
            icon: nil,
            rootPath: "/projects",
            pinnedPaths: []
        )
        let projectsTree = [
            WorkspaceSidebarNode(
                id: "projects.md",
                title: "Projects",
                notePath: "projects.md",
                logicalPath: "/projects",
                childDirectory: "projects",
                isDirectory: true,
                iconKind: .folder,
                icon: "🛠️",
                children: nil
            )
        ]
        XCTAssertEqual(
            SidebarSwitcherLayoutPresentation.displayLabel(for: projectsLayout, sidebarTree: projectsTree),
            "🛠️ Projects"
        )
        let sampleImage = UIImage(systemName: "star.fill")!
        XCTAssertEqual(
            SidebarSwitcherLayoutPresentation.resolvedIcon(
                for: projectsLayout,
                sidebarTree: projectsTree,
                folderIconImage: { $0 == "projects" ? sampleImage : nil }
            ),
            .emoji("🛠️")
        )
        let imageOnlyTree = [
            WorkspaceSidebarNode(
                id: "projects.md",
                title: "Projects",
                notePath: "projects.md",
                logicalPath: "/projects",
                childDirectory: "projects",
                isDirectory: true,
                iconKind: .folder,
                icon: nil,
                children: nil
            )
        ]
        XCTAssertEqual(
            SidebarSwitcherLayoutPresentation.resolvedIcon(
                for: projectsLayout,
                sidebarTree: imageOnlyTree,
                folderIconImage: { $0 == "projects" ? sampleImage : nil }
            ),
            .image(sampleImage)
        )

        let headerState = SidebarLayoutHeaderState(
            groupTitle: "Personal",
            activeLayout: projectsLayout,
            allLayouts: [.makeDefault(), projectsLayout],
            activeIcon: .emoji("🛠️")
        )
        let view = WorkspaceSidebarOutlineView(
            tree: [],
            pinnedItems: [],
            selection: .constant(nil),
            expandedNodeIDs: .constant([]),
            projectionKind: .singleRoot(directory: "projects", rootNodeID: "projects.md", rootNotePath: "projects.md"),
            layoutHeaderState: headerState,
            fullTreeForLayoutIcons: projectsTree,
            onSelectLayout: { _ in },
            onSelect: { _ in },
            onOpenPinned: { _ in },
            onSetPinned: { _, _ in },
            onCreateNote: { _ in },
            onDeleteNotes: { _ in },
            onMoveNode: { _, _, _ in }
        )
        let (window, host) = mountInWindow(view)
        defer { window.isHidden = true }

        let root = try XCTUnwrap(host.view)
        let headerCell = collectSubviews(ofType: UICollectionViewListCell.self, in: root).first {
            $0.accessibilityIdentifier == "sidebar-layout-header"
        }
        XCTAssertNotNil(headerCell, "Active layout must render as a native list cell inside the sidebar")
        let switcherButton = collectSubviews(ofType: UIButton.self, in: root).first {
            $0.accessibilityIdentifier == "sidebar-layout-switcher-button"
        }
        XCTAssertNotNil(switcherButton, "Active layout row must show a flat trailing layout switcher button")
        XCTAssertEqual(switcherButton?.showsMenuAsPrimaryAction, false, "Switcher button presents the custom non-liquid-glass dropdown instead of a native UIMenu")
        XCTAssertEqual(switcherButton?.configuration?.indicator, UIButton.Configuration.Indicator.none, "Switcher button must disable automatic pull-down indicator to avoid double carets")

        // Tapping the switcher button presents the non-liquid-glass dropdown with Settings as the last item.
        switcherButton?.sendActions(for: .touchUpInside)
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertTrue(SidebarLayoutDropdownPresenter.shared.isPresented)
        SidebarLayoutDropdownPresenter.shared.dismissImmediate()
    }

    private func collectViewControllers(in root: UIViewController) -> [UIViewController] {
        var result: [UIViewController] = [root]
        for child in root.children {
            result.append(contentsOf: collectViewControllers(in: child))
        }
        return result
    }

    func testMissingRootShowsNativeContentUnavailableConfiguration() {
        let view = WorkspaceSidebarOutlineView(
            tree: [],
            pinnedItems: [],
            selection: .constant(nil),
            expandedNodeIDs: .constant([]),
            projectionKind: .missingRoot,
            emptyRootsLayoutName: "Mosaico",
            onSwitchToDefaultLayout: {},
            onSelect: { _ in },
            onOpenPinned: { _ in },
            onSetPinned: { _, _ in },
            onCreateNote: { _ in },
            onDeleteNotes: { _ in },
            onMoveNode: { _, _, _ in }
        )
        let (window, host) = mountInWindow(view)
        defer { window.isHidden = true }

        let controllers = collectViewControllers(in: host)
        XCTAssertTrue(
            controllers.contains(where: { $0.contentUnavailableConfiguration != nil }),
            "Missing-root sidebar must configure native UIViewController.contentUnavailableConfiguration"
        )
    }

    func testOutlineControllerUpdatesContentUnavailableWhenTransitioningFromEmptyVaultToMissingRoot() {
        let controller = WorkspaceSidebarOutlineController()
        let window = UIWindow(frame: CGRect(origin: .zero, size: CGSize(width: 280, height: 600)))
        window.rootViewController = controller
        window.makeKeyAndVisible()
        controller.view.frame = window.bounds
        controller.view.layoutIfNeeded()
        defer { window.isHidden = true }

        controller.update(
            tree: [],
            pinnedItems: [],
            selection: nil,
            expandedNodeIDs: [],
            projectionKind: .vaultRoot,
            emptyRootsLayoutName: nil
        )
        XCTAssertNil(controller.contentUnavailableConfiguration)

        controller.update(
            tree: [],
            pinnedItems: [],
            selection: nil,
            expandedNodeIDs: [],
            projectionKind: .missingRoot,
            emptyRootsLayoutName: "Projects"
        )
        XCTAssertNotNil(
            controller.contentUnavailableConfiguration,
            "Transitioning to .missingRoot with unchanged empty tree must still configure contentUnavailableConfiguration"
        )
    }

    func testSidebarAndDrawerOmitSearchNavigationItems() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("spiti-sidebar-no-search-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try WorkspaceStore(rootDirectory: dir)
        store.edit("home.md", text: "# Home\n")
        store.edit("projects/mosaico/spec.md", text: "# Spec\n")

        let sidebar = WorkspaceSidebarOutlineView(
            tree: store.sidebarTree,
            pinnedItems: [],
            selection: .constant(.note(path: "home.md")),
            expandedNodeIDs: .constant([]),
            onSelect: { _ in },
            onOpenPinned: { _ in },
            onSetPinned: { _, _ in },
            onCreateNote: { _ in },
            onDeleteNotes: { _ in },
            onMoveNode: { _, _, _ in }
        )
        let (window, host) = mountInWindow(sidebar, size: CGSize(width: 280, height: 600))
        defer { window.isHidden = true }

        let allIDs = Set(collectSubviews(ofType: UIView.self, in: host.view).compactMap(\.accessibilityIdentifier))
        XCTAssertTrue(allIDs.contains("sidebar-note-home.md"), "Full sidebar must render top-level Home note in the forest")
        XCTAssertFalse(allIDs.contains("sidebar-home"), "Full sidebar must not render legacy synthetic Home row")
        XCTAssertFalse(allIDs.contains("sidebar-search"), "Full sidebar must not render a Search navigation row")
    }

    func testFirstExistingNotePathDescendsIntoPureFolderRoot() {
        let catalog = LogicalPathCatalog(storagePaths: [
            "home.md",
            "books/atomic-habits.md",
            "books/deep-work.md",
        ])
        let tree: [WorkspaceSidebarNode] = [
            WorkspaceSidebarNode(
                id: "dir:books",
                title: "Books",
                notePath: "books.md",
                logicalPath: "/books",
                childDirectory: "books",
                isDirectory: true,
                iconKind: .folder,
                icon: nil,
                children: [
                    WorkspaceSidebarNode(
                        id: "books/atomic-habits.md",
                        title: "Atomic Habits",
                        notePath: "books/atomic-habits.md",
                        logicalPath: "/books/atomic-habits",
                        childDirectory: "",
                        isDirectory: false,
                        iconKind: .document,
                        icon: nil,
                        children: nil
                    ),
                ]
            ),
        ]
        let projected = WorkspaceSidebarTree.project(
            tree: tree,
            rootPath: "/books"
        )
        let firstNote = WorkspaceSidebarTree.firstExistingNotePath(in: projected.nodes, catalog: catalog)
        XCTAssertEqual(firstNote, "books/atomic-habits.md")
    }

    func testDefaultSidebarRendersExpandableTreeWithDisclosureCarets() throws {
        let booksChild = WorkspaceSidebarNode(
            id: "books/tools.md",
            title: "Tools for conviviality",
            notePath: "books/tools.md",
            logicalPath: "/books/tools",
            childDirectory: "books/tools",
            isDirectory: false,
            iconKind: .document,
            icon: nil,
            children: nil
        )
        let tree: [WorkspaceSidebarNode] = [
            WorkspaceSidebarNode(
                id: "home.md",
                title: "Home",
                notePath: "home.md",
                logicalPath: "/home",
                childDirectory: "home",
                isDirectory: false,
                iconKind: .document,
                icon: nil,
                children: nil
            ),
            WorkspaceSidebarNode(
                id: "books.md",
                title: "Books",
                notePath: "books.md",
                logicalPath: "/books",
                childDirectory: "books",
                isDirectory: true,
                iconKind: .folder,
                icon: nil,
                children: [booksChild]
            ),
        ]

        let view = WorkspaceSidebarOutlineView(
            groupTitle: "Personal",
            tree: tree,
            pinnedItems: [],
            selection: .constant(.note(path: "home.md")),
            expandedNodeIDs: .constant(["books.md"]),
            onSelect: { _ in },
            onOpenPinned: { _ in },
            onSetPinned: { _, _ in },
            onCreateNote: { _ in },
            onDeleteNotes: { _ in },
            onMoveNode: { _, _, _ in }
        )
        let (window, host) = mountInWindow(view, size: CGSize(width: 280, height: 520))
        defer { window.isHidden = true }

        let collections = collectSubviews(ofType: UICollectionView.self, in: host.view)
        let cells = collectSubviews(ofType: UICollectionViewListCell.self, in: host.view)
        XCTAssertFalse(collections.isEmpty, "Sidebar must mount a real UICollectionView")
        XCTAssertFalse(cells.isEmpty, "Sidebar must render native UICollectionViewListCell rows")

        let controller = try XCTUnwrap(
            collectViewControllers(in: host).compactMap { $0 as? WorkspaceSidebarOutlineController }.first
        )
        XCTAssertEqual(
            controller.visibleNoteRowPathsForTesting,
            ["home.md", "books.md", "books/tools.md"],
            "Default sidebar must render the full expandable tree without hoisting"
        )
        let disclosureButtons = collectSubviews(ofType: UIButton.self, in: host.view).filter {
            $0.accessibilityIdentifier == "sidebar-disclosure-books.md"
        }
        XCTAssertEqual(
            disclosureButtons.count,
            1,
            "Container nodes must render a disclosure caret in the default sidebar"
        )
    }

    func testLayoutHeaderRowTapOpensSwitcherDropdownWithGroups() throws {
        defer { SidebarLayoutDropdownPresenter.shared.dismissImmediate() }
        let personalID = UUID()
        let householdID = UUID()
        let personalGroup = JoinedGroupEntry(
            location: .workspace(personalID),
            groupID: personalID,
            name: "Personal"
        )
        let householdGroup = JoinedGroupEntry(
            location: .workspace(householdID),
            groupID: householdID,
            name: "Household"
        )
        let defaultLayout = WorkspaceLayoutDefinition.makeDefault()
        let projectsLayout = WorkspaceLayoutDefinition(
            id: WorkspaceLayoutID(rawValue: "projects"),
            order: 1,
            name: "Projects",
            icon: nil,
            rootPath: "/projects",
            pinnedPaths: []
        )
        let headerState = SidebarLayoutHeaderState(
            groupTitle: "Personal",
            activeLayout: defaultLayout,
            allLayouts: [defaultLayout, projectsLayout],
            joinedGroups: [personalGroup, householdGroup],
            activeGroupLocation: personalGroup.location,
            defaultIcon: nil,
            activeIcon: nil
        )
        let tree: [WorkspaceSidebarNode] = [
            WorkspaceSidebarNode(
                id: "home.md",
                title: "Home",
                notePath: "home.md",
                logicalPath: "/home",
                childDirectory: "home",
                isDirectory: false,
                iconKind: .document,
                icon: nil,
                children: nil
            ),
        ]

        let view = WorkspaceSidebarOutlineView(
            groupTitle: "Personal",
            tree: tree,
            pinnedItems: [],
            selection: .constant(.note(path: "home.md")),
            expandedNodeIDs: .constant([]),
            layoutHeaderState: headerState,
            fullTreeForLayoutIcons: tree,
            onSelectLayout: { _ in },
            onSelectGroup: { _ in },
            onOpenSettings: {},
            onSelect: { _ in },
            onOpenPinned: { _ in },
            onSetPinned: { _, _ in },
            onCreateNote: { _ in },
            onDeleteNotes: { _ in },
            onMoveNode: { _, _, _ in }
        )
        let (window, host) = mountInWindow(view, size: CGSize(width: 280, height: 520))
        defer { window.isHidden = true }

        let root = try XCTUnwrap(host.view)
        let controller = try XCTUnwrap(
            collectViewControllers(in: host).compactMap { $0 as? WorkspaceSidebarOutlineController }.first
        )
        let collectionView = try XCTUnwrap(collectSubviews(ofType: UICollectionView.self, in: root).first)
        let headerIndexPath = try XCTUnwrap(controller.dataSource.indexPath(for: .layoutHeader))
        XCTAssertFalse(SidebarLayoutDropdownPresenter.shared.isPresented)

        controller.collectionView(collectionView, didSelectItemAt: headerIndexPath)
        XCTAssertTrue(
            SidebarLayoutDropdownPresenter.shared.isPresented,
            "Tapping the top layout/group header row must open the layout & group switcher dropdown"
        )
    }

    #if targetEnvironment(macCatalyst)
    func testMacBreadcrumbBarMeasuresMaxOfTitleAndAncestorsWidth() {
        let titleOnly = [MacBreadcrumb(title: "Mac Editor Toolbar")]
        let withAncestors = [
            MacBreadcrumb(title: "Projects", open: { _ in }),
            MacBreadcrumb(title: "Spiti+", open: { _ in }),
            MacBreadcrumb(title: "Mac Editor Toolbar"),
        ]
        let singleWidth = MacBreadcrumbBar.measuredWidth(titleOnly, maxWidth: 600)
        let stackedWidth = MacBreadcrumbBar.measuredWidth(withAncestors, maxWidth: 600)
        XCTAssertLessThan(
            stackedWidth,
            singleWidth + 80,
            "Stacked breadcrumbs below title should measure max(titleRow, ancestorsRow), not sum both horizontally"
        )

        let shortTitleLongAncestors = [
            MacBreadcrumb(title: "Workspace Projects", open: { _ in }),
            MacBreadcrumb(title: "Editor Architecture", open: { _ in }),
            MacBreadcrumb(title: "Notes"),
        ]
        let shortTitleOnly = [MacBreadcrumb(title: "Notes")]
        XCTAssertGreaterThan(
            MacBreadcrumbBar.measuredWidth(shortTitleLongAncestors, maxWidth: 600),
            MacBreadcrumbBar.measuredWidth(shortTitleOnly, maxWidth: 600),
            "Longer ancestor row below a short title must still expand measuredWidth to fit the ancestors"
        )
    }

    func testMacBreadcrumbBarRendersAncestorsBelowCurrentTitle() throws {
        var opened: [String] = []
        let crumbs = [
            MacBreadcrumb(title: "Projects", open: { _ in opened.append("Projects") }),
            MacBreadcrumb(title: "Spiti+", open: { _ in opened.append("Spiti+") }),
            MacBreadcrumb(title: "Mac Editor Toolbar"),
        ]
        let view = MacBreadcrumbBar.titleView(crumbs, maxWidth: 400)
        let (_, host) = mountInWindow(view, size: CGSize(width: 400, height: 60))

        var visited = Set<ObjectIdentifier>()
        func collectAccessibilityElements(in obj: Any) -> [NSObject] {
            guard let nsObj = obj as? NSObject else { return [] }
            let id = ObjectIdentifier(nsObj)
            guard visited.insert(id).inserted else { return [] }
            var results: [NSObject] = [nsObj]
            if let elements = nsObj.accessibilityElements {
                for element in elements {
                    results.append(contentsOf: collectAccessibilityElements(in: element))
                }
            }
            let count = nsObj.accessibilityElementCount()
            if count != NSNotFound && count > 0 {
                for index in 0..<count {
                    if let child = nsObj.accessibilityElement(at: index) {
                        results.append(contentsOf: collectAccessibilityElements(in: child))
                    }
                }
            }
            if let view = nsObj as? UIView {
                for subview in view.subviews {
                    results.append(contentsOf: collectAccessibilityElements(in: subview))
                }
            }
            return results
        }

        let elements = collectAccessibilityElements(in: host.view)
        let titleElement = try XCTUnwrap(
            elements.first(where: {
                ($0 as? UIAccessibilityIdentification)?.accessibilityIdentifier == "mac-breadcrumb-current-title"
                    || $0.accessibilityLabel == "Mac Editor Toolbar"
            }),
            "Current path title element must be rendered"
        )
        let projectsElement = try XCTUnwrap(
            elements.first(where: { $0.accessibilityLabel == "Projects" }),
            "Ancestor breadcrumb 'Projects' must be rendered"
        )
        let spitiElement = try XCTUnwrap(
            elements.first(where: { $0.accessibilityLabel == "Spiti+" }),
            "Ancestor breadcrumb 'Spiti+' must be rendered"
        )

        let titleFrame = titleElement.accessibilityFrame
        let projectsFrame = projectsElement.accessibilityFrame
        let spitiFrame = spitiElement.accessibilityFrame

        XCTAssertFalse(titleFrame.isEmpty, "Title frame should be non-empty")
        XCTAssertFalse(projectsFrame.isEmpty, "Projects ancestor frame should be non-empty")
        XCTAssertLessThan(
            titleFrame.midY,
            projectsFrame.midY,
            "Current path title must render above ancestor breadcrumbs (title=\(titleFrame), projects=\(projectsFrame))"
        )
        XCTAssertLessThan(
            projectsFrame.maxX,
            spitiFrame.minX,
            "Ancestor breadcrumbs must flow left-to-right below the title (projects=\(projectsFrame), spiti=\(spitiFrame))"
        )
        XCTAssertEqual(opened.count, 0)
    }

    func testMacBreadcrumbBarElidesAncestorsAboveActiveLayoutRoot() {
        let catalog = LogicalPathCatalog(storagePaths: [
            "projects.md",
            "projects/spiti.md",
            "projects/spiti/work.md",
            "projects/spiti/work/ui.md",
            "recipes.md",
            "recipes/pasta.md",
        ])
        let parents = [
            WorkspaceHierarchyItem(target: .note(path: "projects.md"), title: "Projects", systemImage: "folder", icon: nil, isCurrent: false),
            WorkspaceHierarchyItem(target: .note(path: "projects/spiti.md"), title: "Spiti+", systemImage: "folder", icon: nil, isCurrent: false),
            WorkspaceHierarchyItem(target: .note(path: "projects/spiti/work.md"), title: "Work", systemImage: "folder", icon: nil, isCurrent: false),
        ]

        let spitiScope = WorkspaceLayoutScope(layoutID: WorkspaceLayoutID(rawValue: "spiti"), rootPath: "/projects/spiti")
        let inLayoutDescendant = MacBreadcrumbBar.layoutAdjustedParents(
            parents: parents,
            currentPath: "projects/spiti/work/ui.md",
            layoutScope: spitiScope,
            pathCatalog: catalog
        )
        XCTAssertEqual(inLayoutDescendant.map(\.title), ["Work"])

        let onLayoutRoot = MacBreadcrumbBar.layoutAdjustedParents(
            parents: [parents[0]],
            currentPath: "projects/spiti.md",
            layoutScope: spitiScope,
            pathCatalog: catalog
        )
        XCTAssertEqual(onLayoutRoot.map(\.title), [])

        let outOfScope = MacBreadcrumbBar.layoutAdjustedParents(
            parents: [
                WorkspaceHierarchyItem(target: .note(path: "recipes.md"), title: "Recipes", systemImage: "folder", icon: nil, isCurrent: false),
            ],
            currentPath: "recipes/pasta.md",
            layoutScope: spitiScope,
            pathCatalog: catalog
        )
        XCTAssertEqual(outOfScope.map(\.title), ["Recipes"])

        let destination = WorkspaceDestination.file(path: "projects/spiti/work/ui.md", autoFocus: false)
        let defaultID = MacBreadcrumbBar.targetIdentity(
            for: destination,
            showsSidebar: true,
            layoutScope: .fullVault
        )
        let spitiID = MacBreadcrumbBar.targetIdentity(
            for: destination,
            showsSidebar: true,
            layoutScope: spitiScope
        )
        XCTAssertNotEqual(defaultID, spitiID)
    }
    #endif
}
