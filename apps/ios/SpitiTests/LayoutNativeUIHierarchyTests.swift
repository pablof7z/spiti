import SwiftUI
import UIKit
import XCTest
@testable import Spiti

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

    func testSwitcherMountsDropdownTriggerWithDirectLayoutTitleAndOmitsDefaultFromCustomLayouts() {
        let mosaicoID = WorkspaceLayoutID(rawValue: "mosaico")
        let layouts: [WorkspaceLayoutDefinition] = [
            .makeDefault(),
            WorkspaceLayoutDefinition(id: mosaicoID, order: 1, name: "Mosaico", icon: "🧩", rootPaths: ["/projects/mosaico"], pinnedPaths: []),
        ]
        XCTAssertEqual(
            SidebarSwitcherLayoutPresentation.customLayouts(from: layouts).map(\.id),
            [mosaicoID],
            "Switcher customLayouts must exclude the implicit Default layout (clicking the group selects Default)"
        )
        XCTAssertEqual(
            SidebarSwitcherLayoutPresentation.headerTitle(
                groupTitle: "Personal",
                layouts: layouts,
                activeLayoutID: mosaicoID
            ),
            "Mosaico"
        )
        XCTAssertEqual(
            SidebarSwitcherLayoutPresentation.headerIcon(
                layouts: layouts,
                activeLayoutID: mosaicoID
            ),
            "🧩"
        )

        // Single-root layout with nil icon inherits emoji or image icon from its root path.
        let projectsID = WorkspaceLayoutID(rawValue: "projects")
        let inheritedLayouts: [WorkspaceLayoutDefinition] = [
            .makeDefault(),
            WorkspaceLayoutDefinition(id: projectsID, order: 1, name: "Projects", icon: nil, rootPaths: ["/projects"], pinnedPaths: []),
        ]
        let projectsTree = [
            WorkspaceSidebarNode(
                id: "projects/README.md",
                title: "Projects",
                notePath: "projects/README.md",
                logicalPath: "/projects",
                childDirectory: "projects",
                isDirectory: true,
                iconKind: .folder,
                icon: "🛠️",
                children: nil
            )
        ]
        XCTAssertEqual(
            SidebarSwitcherLayoutPresentation.headerIcon(
                layouts: inheritedLayouts,
                activeLayoutID: projectsID,
                sidebarTree: projectsTree
            ),
            "🛠️"
        )
        XCTAssertEqual(
            SidebarSwitcherLayoutPresentation.displayLabel(
                for: inheritedLayouts[1],
                sidebarTree: projectsTree
            ),
            "🛠️ Projects"
        )
        // Explicit frontmatter emoji takes precedence over companion folder icon.png (matches sidebar tree).
        let sampleImage = UIImage(systemName: "star.fill")!
        XCTAssertEqual(
            SidebarSwitcherLayoutPresentation.resolvedHeaderIcon(
                layouts: inheritedLayouts,
                activeLayoutID: projectsID,
                sidebarTree: projectsTree,
                folderIconImage: { $0 == "projects" ? sampleImage : nil }
            ),
            .emoji("🛠️")
        )

        // When frontmatter icon is nil, companion folder icon.png is inherited.
        let imageOnlyTree = [
            WorkspaceSidebarNode(
                id: "projects/README.md",
                title: "Projects",
                notePath: "projects/README.md",
                logicalPath: "/projects",
                childDirectory: "projects",
                isDirectory: true,
                iconKind: .folder,
                icon: nil,
                children: nil
            )
        ]
        XCTAssertEqual(
            SidebarSwitcherLayoutPresentation.resolvedHeaderIcon(
                layouts: inheritedLayouts,
                activeLayoutID: projectsID,
                sidebarTree: imageOnlyTree,
                folderIconImage: { $0 == "projects" ? sampleImage : nil }
            ),
            .image(sampleImage)
        )
        let view = SidebarGroupSwitcherView(
            groupTitle: "Personal",
            joinedGroups: [],
            activeGroupLocation: .localFolder("/tmp/personal"),
            style: .macHeader,
            accessibilityID: "test-switcher",
            layouts: layouts,
            activeLayoutID: mosaicoID,
            onSelectLayout: { _ in },
            onSwitchGroup: { _ in },
            onOpenSettings: {}
        )
        let (window, host) = mountInWindow(view)
        defer { window.isHidden = true }

        XCTAssertGreaterThan(host.view.bounds.width, 0)
    }

    func testLayoutEditorSheetMountsNativeGroupedFormAndTextFields() {
        let view = LayoutEditorSheet(
            existingLayout: nil,
            sidebarTree: [],
            onSave: { _ in }
        )
        let (window, host) = mountInWindow(view)
        defer { window.isHidden = true }

        let collections = collectSubviews(ofType: UICollectionView.self, in: host.view)
        let textFields = collectSubviews(ofType: UITextField.self, in: host.view)
        XCTAssertFalse(collections.isEmpty, "LayoutEditorSheet must mount the native inline folder picker (UICollectionView)")
        XCTAssertFalse(textFields.isEmpty, "LayoutEditorSheet must mount a native UITextField for the layout name")
    }

    func testMultiRootSidebarMountsNativeCollectionViewListCells() {
        let rootA = WorkspaceSidebarNode(
            id: "projects/mosaico/README.md",
            title: "Mosaico",
            notePath: "projects/mosaico/README.md",
            logicalPath: "/projects/mosaico",
            childDirectory: "projects/mosaico",
            isDirectory: true,
            iconKind: .folder,
            icon: nil,
            children: nil
        )
        let rootB = WorkspaceSidebarNode(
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
        let view = WorkspaceSidebarOutlineView(
            tree: [rootA, rootB],
            pinnedItems: [],
            selection: .constant(nil),
            expandedNodeIDs: .constant([]),
            projectionKind: .multiRoot,
            onSelect: { _ in },
            onOpenPinned: { _ in },
            onSetPinned: { _, _ in },
            onCreateNote: { _ in },
            onDeleteNotes: { _ in },
            onMoveNode: { _, _, _ in }
        )
        let (window, host) = mountInWindow(view)
        defer { window.isHidden = true }

        let collections = collectSubviews(ofType: UICollectionView.self, in: host.view)
        let cells = collectSubviews(ofType: UICollectionViewListCell.self, in: host.view)
        XCTAssertFalse(collections.isEmpty, "Multi-root sidebar must mount a real UICollectionView")
        XCTAssertGreaterThanOrEqual(cells.count, 2, "Multi-root sidebar must render native UICollectionViewListCell rows for projected roots")
    }

    private func collectViewControllers(in root: UIViewController) -> [UIViewController] {
        var result: [UIViewController] = [root]
        for child in root.children {
            result.append(contentsOf: collectViewControllers(in: child))
        }
        return result
    }

    private func collectAccessibilityIdentifiers(in element: Any, visited: inout Set<ObjectIdentifier>) -> Set<String> {
        var ids = Set<String>()
        if let obj = element as? NSObject {
            let oid = ObjectIdentifier(obj)
            guard visited.insert(oid).inserted else { return ids }
            if let identifiable = obj as? UIAccessibilityIdentification,
               let identifier = identifiable.accessibilityIdentifier,
               !identifier.isEmpty {
                ids.insert(identifier)
            }
            let count = obj.accessibilityElementCount()
            if count != NSNotFound && count > 0 {
                for idx in 0..<count {
                    if let el = obj.accessibilityElement(at: idx) {
                        ids.formUnion(collectAccessibilityIdentifiers(in: el, visited: &visited))
                    }
                }
            }
            if let children = obj.accessibilityElements {
                for child in children {
                    ids.formUnion(collectAccessibilityIdentifiers(in: child, visited: &visited))
                }
            }
        }
        if let view = element as? UIView {
            for sub in view.subviews {
                ids.formUnion(collectAccessibilityIdentifiers(in: sub, visited: &visited))
            }
        }
        return ids
    }

    func testAllRootsDeletedShowsNativeContentUnavailableConfiguration() {
        let view = WorkspaceSidebarOutlineView(
            tree: [],
            pinnedItems: [],
            selection: .constant(nil),
            expandedNodeIDs: .constant([]),
            projectionKind: .missingRoots,
            emptyRootsLayoutName: "Mosaico",
            onAddRootsForEmptyLayout: {},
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
            "All-roots-deleted sidebar must configure native UIViewController.contentUnavailableConfiguration"
        )
    }

    func testOutlineControllerUpdatesContentUnavailableWhenTransitioningFromEmptyVaultToMissingRoots() {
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
            projectionKind: .vaultRoot(hoistRootPath: nil),
            emptyRootsLayoutName: nil
        )
        XCTAssertNil(controller.contentUnavailableConfiguration)

        controller.update(
            tree: [],
            pinnedItems: [],
            selection: nil,
            expandedNodeIDs: [],
            projectionKind: .missingRoots,
            emptyRootsLayoutName: "Projects"
        )
        XCTAssertNotNil(
            controller.contentUnavailableConfiguration,
            "Transitioning to .missingRoots with unchanged empty tree must still configure contentUnavailableConfiguration"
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
            "README.md",
            "books/atomic-habits.md",
            "books/deep-work.md",
        ])
        let tree: [WorkspaceSidebarNode] = [
            WorkspaceSidebarNode(
                id: "dir:books",
                title: "Books",
                notePath: "books/README.md",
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
            rootPaths: ["/books"],
            hoistState: WorkspaceSidebarHoistState()
        )
        let firstNote = WorkspaceSidebarTree.firstExistingNotePath(in: projected.nodes, catalog: catalog)
        XCTAssertEqual(firstNote, "books/atomic-habits.md")
    }

    func testUnhoistedSidebarRendersFlatDepthOneNotesWithoutDisclosureCarets() throws {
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
            hoistRootPath: nil,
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
            ["home.md", "books.md"],
            "Unhoisted forest sidebar must render strictly depth-1 top-level pages with no nested children"
        )
        let disclosureButtons = collectSubviews(ofType: UIButton.self, in: host.view).filter {
            $0.accessibilityIdentifier?.hasPrefix("sidebar-disclosure-") == true
        }
        XCTAssertTrue(
            disclosureButtons.isEmpty,
            "Flat depth-1 sidebar at rest must not render disclosure triangles"
        )
    }

    func testHoistedSidebarRendersNativeBreadcrumbHeaderAndChildTree() throws {
        let subChild = WorkspaceSidebarNode(
            id: "books/reading/tools.md",
            title: "Tools for conviviality",
            notePath: "books/reading/tools.md",
            logicalPath: "/books/reading/tools",
            childDirectory: "books/reading/tools",
            isDirectory: false,
            iconKind: .document,
            icon: nil,
            children: nil
        )
        let readingFolder = WorkspaceSidebarNode(
            id: "books/reading.md",
            title: "Reading",
            notePath: "books/reading.md",
            logicalPath: "/books/reading",
            childDirectory: "books/reading",
            isDirectory: true,
            iconKind: .folder,
            icon: nil,
            children: [subChild]
        )
        let journal = WorkspaceSidebarNode(
            id: "books/journal.md",
            title: "Journal",
            notePath: "books/journal.md",
            logicalPath: "/books/journal",
            childDirectory: "books/journal",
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
                icon: "📚",
                children: [journal, readingFolder]
            ),
        ]

        var deHoistTargets: [String?] = []
        var selectedTargets: [WorkspaceSidebarSelection] = []
        let view = WorkspaceSidebarOutlineView(
            groupTitle: "Personal",
            tree: tree,
            pinnedItems: [],
            selection: .constant(.note(path: "books/reading/tools.md")),
            expandedNodeIDs: .constant(["books/reading.md"]),
            hoistRootPath: "books.md",
            onSelectHoistRoot: { deHoistTargets.append($0) },
            onSelect: { selectedTargets.append($0) },
            onOpenPinned: { _ in },
            onSetPinned: { _, _ in },
            onCreateNote: { _ in },
            onDeleteNotes: { _ in },
            onMoveNode: { _, _, _ in }
        )
        let (window, host) = mountInWindow(view, size: CGSize(width: 280, height: 520))
        defer { window.isHidden = true }

        let controller = try XCTUnwrap(
            collectViewControllers(in: host).compactMap { $0 as? WorkspaceSidebarOutlineController }.first
        )
        XCTAssertEqual(
            controller.visibleNoteRowPathsForTesting,
            ["books/journal.md", "books/reading.md", "books/reading/tools.md"],
            "Hoisted sidebar must render container children at depth 0 without a redundant Books row"
        )

        let headerCell = try XCTUnwrap(controller.notesSectionHeaderCellForTesting)
        let headerButtons = collectSubviews(ofType: UIButton.self, in: headerCell)
        let groupButton = try XCTUnwrap(
            headerButtons.first(where: { $0.accessibilityIdentifier == "sidebar-hoist-breadcrumb-root" }),
            "Hoisted header must contain a native UIButton for the group breadcrumb"
        )
        XCTAssertEqual(groupButton.accessibilityLabel, "Personal")

        let containerButton = try XCTUnwrap(
            headerButtons.first(where: { $0.accessibilityIdentifier == "sidebar-hoist-root-books.md" }),
            "Hoisted header must contain a native UIButton for the hoisted container"
        )
        XCTAssertEqual(containerButton.accessibilityLabel, "Books")

        groupButton.sendActions(for: .touchUpInside)
        XCTAssertEqual(deHoistTargets, [nil], "Tapping group breadcrumb must trigger de-hoist")

        containerButton.sendActions(for: .touchUpInside)
        XCTAssertEqual(selectedTargets, [.note(path: "books.md")], "Tapping container breadcrumb must open container note")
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
    #endif
}
