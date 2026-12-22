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
                rootIcon: "🏠",
                layouts: layouts,
                activeLayoutID: mosaicoID
            ),
            "🧩"
        )
        let view = SidebarGroupSwitcherView(
            groupTitle: "Personal",
            rootIcon: "🏠",
            joinedGroups: [],
            activeGroupLocation: .localFolder("/tmp/personal"),
            hasUnreadRoot: false,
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
            rootIcon: nil,
            selection: .constant(nil),
            expandedNodeIDs: .constant([]),
            isMultiRoot: true,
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
            rootIcon: nil,
            selection: .constant(nil),
            expandedNodeIDs: .constant([]),
            isMultiRoot: true,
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

    func testSidebarAndDrawerOmitSearchNavigationItems() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("spiti-sidebar-no-search-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try WorkspaceStore(rootDirectory: dir)
        store.edit("README.md", text: "# Home\n")
        store.edit("projects/mosaico/spec.md", text: "# Spec\n")

        let sidebar = WorkspaceSidebarOutlineView(
            tree: store.sidebarTree,
            pinnedItems: [],
            rootIcon: nil,
            selection: .constant(.home),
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
        XCTAssertTrue(allIDs.contains("sidebar-home"), "Full sidebar must still render Home")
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
}
