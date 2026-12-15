import SwiftUI
import UIKit
import XCTest
@testable import Spiti

@MainActor
final class WorkspaceSplitHierarchyTests: XCTestCase {
    private func hostView<V: View>(_ view: V, size: CGSize = CGSize(width: 1000, height: 700)) -> (UIWindow, UIHostingController<V>) {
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

    private func collectSubviews<T: UIView>(of type: T.Type, in root: UIView) -> [T] {
        var result: [T] = []
        if let typed = root as? T {
            result.append(typed)
        }
        for child in root.subviews {
            result.append(contentsOf: collectSubviews(of: type, in: child))
        }
        return result
    }

    func testSinglePaneHasOneNavigationBarAndZeroTabStripCollectionViews() {
        let pane = WorkspacePaneState(selection: .home)
        let view = WorkspaceSplitTreeView(
            node: .leaf(pane),
            activePaneID: pane.id,
            showsFocusIndicator: false,
            onFocusPane: { _ in },
            onUpdateRatio: { _, _ in },
            leafContent: { item, _ in
                NavigationStack {
                    Text(item.id.uuidString)
                        .navigationTitle("Home")
                        .navigationBarTitleDisplayMode(.inline)
                }
            }
        )

        let (window, _) = hostView(view)
        let navBars = collectSubviews(of: UINavigationBar.self, in: window)
        let collectionViews = collectSubviews(of: UICollectionView.self, in: window)
        let dividers = collectSubviews(of: SplitDividerUIView.self, in: window)

        XCTAssertEqual(navBars.count, 1)
        XCTAssertEqual(collectionViews.count, 0)
        XCTAssertEqual(dividers.count, 0)
    }

    func testMultiPaneSplitTreeMountsRealNavigationBarsAndNativeDividerHandle() {
        let controller = WorkspaceLayoutController(initialSelection: .home)
        XCTAssertTrue(controller.splitActivePane(axis: .vertical, opening: .note(path: "a.md")))
        XCTAssertTrue(controller.splitActivePane(axis: .horizontal, opening: .note(path: "b.md")))

        let view = WorkspaceSplitTreeView(
            node: controller.activeTab.root,
            activePaneID: controller.activePaneID,
            showsFocusIndicator: true,
            onFocusPane: { controller.focusPane(id: $0) },
            onUpdateRatio: { controller.updateSplitRatio(splitID: $0, ratio: $1) },
            leafContent: { pane, _ in
                NavigationStack {
                    Text(pane.id.uuidString)
                        .navigationTitle("Pane")
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .topBarTrailing) {
                                Button("Close") {}
                            }
                        }
                }
                .id(pane.id)
            }
        )

        let (window, _) = hostView(view, size: CGSize(width: 1100, height: 800))
        let navBars = collectSubviews(of: UINavigationBar.self, in: window)
        let dividers = collectSubviews(of: SplitDividerUIView.self, in: window)

        XCTAssertGreaterThanOrEqual(navBars.count, 3, "Each leaf pane must mount a real UINavigationBar")
        XCTAssertEqual(dividers.count, 2, "3-pane tree must mount 2 native SplitDividerUIView handles")

        for divider in dividers {
            let hasPan = divider.gestureRecognizers?.contains(where: { $0 is UIPanGestureRecognizer }) ?? false
            let hasPointer = divider.interactions.contains(where: { $0 is UIPointerInteraction })
            XCTAssertTrue(hasPan, "SplitDividerUIView must attach a real UIPanGestureRecognizer")
            XCTAssertTrue(hasPointer, "SplitDividerUIView must attach a real UIPointerInteraction")
        }
    }

    func testWorkspaceTabStripMountsRealCollectionViewAndNativeCloseButtons() {
        let items = [
            WorkspaceTabStripItem(id: UUID(), title: "Home", isActive: true),
            WorkspaceTabStripItem(id: UUID(), title: "Kitchen (2)", isActive: false),
        ]
        let view = WorkspaceTabStripView(
            items: items,
            onSelectTab: { _ in },
            onCloseTab: { _ in },
            onCloseOtherTabs: { _ in }
        )

        let (window, _) = hostView(view, size: CGSize(width: 800, height: 60))
        let collectionViews = collectSubviews(of: UICollectionView.self, in: window)
        XCTAssertEqual(collectionViews.count, 1, "Tab strip must be backed by a real UICollectionView")

        let collectionView = collectionViews[0]
        collectionView.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))

        XCTAssertEqual(collectionView.numberOfItems(inSection: 0), 2)
        let tabCells = collectSubviews(of: WorkspaceTabCollectionViewCell.self, in: collectionView)
        XCTAssertEqual(tabCells.count, 2, "Tab strip must render real WorkspaceTabCollectionViewCell items")

        for cell in tabCells {
            let closeButtons = collectSubviews(of: UIButton.self, in: cell)
            XCTAssertFalse(closeButtons.isEmpty, "Each tab cell must contain a native UIButton close control")
        }
    }

    func testSiblingPanePreservesStructuralIdentityWhenActivePaneUpdates() {
        let controller = WorkspaceLayoutController(initialSelection: .home)
        let firstPaneID = controller.activePaneID
        XCTAssertTrue(controller.splitActivePane(axis: .vertical, opening: .note(path: "b.md")))
        let secondPaneID = controller.activePaneID
        XCTAssertNotEqual(firstPaneID, secondPaneID)

        func makeTree() -> some View {
            WorkspaceSplitTreeView(
                node: controller.activeTab.root,
                activePaneID: controller.activePaneID,
                showsFocusIndicator: true,
                onFocusPane: { controller.focusPane(id: $0) },
                onUpdateRatio: { controller.updateSplitRatio(splitID: $0, ratio: $1) },
                leafContent: { pane, _ in
                    NavigationStack {
                        Text(pane.selection.activeNotePath ?? "home")
                            .navigationTitle(pane.id.uuidString)
                            .navigationBarTitleDisplayMode(.inline)
                    }
                    .id(pane.id)
                }
            )
        }

        let (window, host) = hostView(makeTree(), size: CGSize(width: 1000, height: 700))
        let navBarsBefore = collectSubviews(of: UINavigationBar.self, in: window)
        XCTAssertEqual(navBarsBefore.count, 2)
        let beforeIDs = Set(navBarsBefore.map { ObjectIdentifier($0) })

        // Update Pane 1 selection while Pane 2 stays unchanged.
        controller.focusPane(id: firstPaneID)
        controller.navigatePane(id: firstPaneID, to: .note(path: "a.md"))
        host.rootView = makeTree()
        host.view.setNeedsLayout()
        host.view.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))

        let navBarsAfter = collectSubviews(of: UINavigationBar.self, in: window)
        XCTAssertEqual(navBarsAfter.count, 2)
        let afterIDs = Set(navBarsAfter.map { ObjectIdentifier($0) })
        XCTAssertEqual(beforeIDs, afterIDs, "Updating one split pane must preserve sibling UINavigationBar instances")
    }
}
