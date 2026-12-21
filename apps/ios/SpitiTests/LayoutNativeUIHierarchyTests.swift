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

    func testOutOfScopeBannerMountsNativeButtons() {
        let view = OutOfScopeBannerView(
            layoutName: "Mosaico",
            suggestedRootTitle: "Spiti",
            onAddRoot: {},
            onSwitchToDefault: {}
        )
        let (window, host) = mountInWindow(view, size: CGSize(width: 600, height: 80))
        defer { window.isHidden = true }

        let buttons = collectSubviews(ofType: UIButton.self, in: host.view)
        let ids = Set(buttons.compactMap(\.accessibilityIdentifier))
        XCTAssertTrue(ids.contains("out-of-scope-add-root"), "OutOfScopeBannerView must mount native Add Root UIButton")
        XCTAssertTrue(ids.contains("out-of-scope-switch-default"), "OutOfScopeBannerView must mount native Switch to Default UIButton")
    }

    func testOutOfScopeBannerInSafeAreaInsetStaysCompactAndDoesNotCoverContent() {
        let view = Color.clear
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .safeAreaInset(edge: .top, spacing: 0) {
                OutOfScopeBannerView(
                    layoutName: "Health",
                    suggestedRootTitle: nil,
                    onAddRoot: {},
                    onSwitchToDefault: {}
                )
            }
        let (window, host) = mountInWindow(view, size: CGSize(width: 900, height: 800))
        defer { window.isHidden = true }

        let banners = collectSubviews(ofType: OutOfScopeBannerView.BannerContainerView.self, in: host.view)
        let banner = try? XCTUnwrap(banners.first)
        XCTAssertNotNil(banner, "OutOfScopeBannerView must mount inside safeAreaInset")
        if let banner {
            XCTAssertGreaterThanOrEqual(banner.bounds.height, 44, "Banner must be at least 44pt tall")
            XCTAssertLessThanOrEqual(
                banner.bounds.height,
                80,
                "Banner inside safeAreaInset must stay compact instead of expanding to fill the pane (got \(banner.bounds.height)pt)"
            )
            XCTAssertEqual(banner.bounds.width, 900, accuracy: 1, "Banner should span the pane width")
        }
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
