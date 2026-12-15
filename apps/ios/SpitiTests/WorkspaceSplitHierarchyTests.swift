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

    private func collectAccessibilityIdentifiers(in root: UIView) -> Set<String> {
        var result = Set<String>()
        if let id = root.accessibilityIdentifier, !id.isEmpty {
            result.insert(id)
        }
        if let navBar = root as? UINavigationBar {
            let items = (navBar.topItem?.leftBarButtonItems ?? []) + (navBar.topItem?.rightBarButtonItems ?? [])
            for item in items {
                if let id = item.accessibilityIdentifier, !id.isEmpty {
                    result.insert(id)
                }
            }
        }
        for child in root.subviews {
            result.formUnion(collectAccessibilityIdentifiers(in: child))
        }
        return result
    }

    private func savedViewTitleFieldValue(in root: UIView) -> String? {
        if root.accessibilityIdentifier == "saved-view-title-field" {
            if let field = root as? UITextField { return field.text }
            if let tv = root as? UITextView { return tv.text }
            if let value = root.accessibilityValue, !value.isEmpty { return value }
        }
        for child in root.subviews {
            if let found = savedViewTitleFieldValue(in: child) {
                return found
            }
        }
        return nil
    }

    func testWorkspaceDocumentScreenNavigatesOutOfSavedViewBackToNoteAndToAnotherSavedView() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("spiti-nav-regression-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try WorkspaceStore(rootDirectory: dir)
        let sync = WorkspaceSyncCoordinator(store: store, sharingEnabled: false)
        store.edit(WorkspacePath.rootReadme, text: "# Home Landing Note\n\nWelcome home.")
        let workBoard = SavedView(id: "views/work-board.md", title: "Work Board", viewAs: .kanban)
        try store.saveViewNote(workBoard, at: workBoard.id)
        let needsPablo = SavedView(id: "views/needs-pablo.md", title: "Needs Pablo", viewAs: .notes)
        try store.saveViewNote(needsPablo, at: needsPablo.id)

        func makeScreen(path: String) -> some View {
            NavigationStack {
                WorkspaceDocumentScreen(
                    path: path,
                    isRoot: path == WorkspacePath.rootReadme,
                    autoFocus: false,
                    showsBackButton: false,
                    store: store,
                    sync: sync,
                    onNavigate: { _ in },
                    onNavigateBack: {},
                    onJumpToHierarchy: { _ in },
                    onOpenTagSearch: { _ in }
                )
            }
        }

        let (window, host) = hostView(
            makeScreen(path: WorkspacePath.rootReadme),
            size: CGSize(width: 900, height: 700)
        )
        defer { window.isHidden = true }

        func navigate(to path: String) {
            host.rootView = makeScreen(path: path)
            for _ in 0..<3 {
                host.view.setNeedsLayout()
                host.view.layoutIfNeeded()
                RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            }
        }

        let initialIDs = collectAccessibilityIdentifiers(in: window)
        XCTAssertTrue(initialIDs.contains("note-actions"), "Expected regular note screen initially, got IDs: \(initialIDs)")
        XCTAssertFalse(initialIDs.contains("saved-view-filter-button"))

        // Navigate Home -> Work Board (SavedView)
        navigate(to: workBoard.id)
        let workBoardIDs = collectAccessibilityIdentifiers(in: window)
        XCTAssertTrue(workBoardIDs.contains("saved-view-filter-button"), "Expected SavedViewDetailView after switching to Work Board, got IDs: \(workBoardIDs)")
        XCTAssertFalse(workBoardIDs.contains("note-actions"))
        if let titleValue = savedViewTitleFieldValue(in: window) {
            XCTAssertEqual(titleValue, "Work Board")
        }

        // Navigate Work Board -> Home (regression: previously stuck on Work Board!)
        navigate(to: WorkspacePath.rootReadme)
        let backHomeIDs = collectAccessibilityIdentifiers(in: window)
        XCTAssertTrue(backHomeIDs.contains("note-actions"), "Expected regular Home note after switching back from Work Board, got IDs: \(backHomeIDs)")
        XCTAssertFalse(backHomeIDs.contains("saved-view-filter-button"), "SavedViewDetailView must not remain mounted after navigating back to Home")

        // Navigate Home -> Work Board -> Needs Pablo (SavedView -> different SavedView)
        navigate(to: workBoard.id)
        navigate(to: needsPablo.id)
        let needsPabloIDs = collectAccessibilityIdentifiers(in: window)
        XCTAssertTrue(needsPabloIDs.contains("saved-view-filter-button"), "Expected SavedViewDetailView for Needs Pablo, got IDs: \(needsPabloIDs)")
        if let titleValue = savedViewTitleFieldValue(in: window) {
            XCTAssertEqual(titleValue, "Needs Pablo")
        }
    }

    #if targetEnvironment(macCatalyst)
    func testMacHostNoteViewSwitcherMenuShowsActiveViewLabelAndIcon() {
        let boardSpec = AttachedViewSpec.viewNote(path: "views/Work Board.md")

        func inspectToolbarButton(selectedID: String?) -> UIButton? {
            let switcher = HostNoteViewSwitcher(
                views: [boardSpec],
                selectedID: selectedID,
                onSelect: { _ in }
            )
            let view = NavigationStack {
                Color.clear
                    .navigationTitle("Project")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItemGroup(placement: .topBarTrailing) {
                            HostNoteViewSwitcherMenu(switcher: switcher)
                        }
                    }
            }
            let (window, _) = hostView(view, size: CGSize(width: 900, height: 600))
            defer { window.isHidden = true }

            guard let navBar = collectSubviews(of: UINavigationBar.self, in: window).first else {
                return nil
            }
            let groups = navBar.topItem?.trailingItemGroups ?? []
            let items = groups.flatMap(\.barButtonItems) + (navBar.topItem?.rightBarButtonItems ?? [])
            guard let customView = items.first?.customView else { return nil }
            return collectSubviews(of: UIButton.self, in: customView).first
        }

        let boardButton = inspectToolbarButton(selectedID: boardSpec.id)
        XCTAssertNotNil(boardButton, "Expected Mac toolbar view switcher to host a UIButton customView")
        XCTAssertEqual(boardButton?.configuration?.title, "Work Board")
        XCTAssertNotNil(boardButton?.configuration?.image)
        XCTAssertEqual(boardButton?.showsMenuAsPrimaryAction, true)
        XCTAssertNotNil(boardButton?.menu)

        let noteButton = inspectToolbarButton(selectedID: nil)
        XCTAssertNotNil(noteButton, "Expected Mac toolbar view switcher to host a UIButton customView for Note")
        XCTAssertEqual(noteButton?.configuration?.title, "Note")
        XCTAssertNotNil(noteButton?.configuration?.image)
        XCTAssertEqual(noteButton?.showsMenuAsPrimaryAction, true)
        XCTAssertNotNil(noteButton?.menu)
    }
    #endif
}
