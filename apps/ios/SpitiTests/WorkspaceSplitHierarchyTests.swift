import SwiftUI
@testable import SpitiPlatform
@testable import SpitiMarkdown
@testable import SpitiDesignSystem
import UIKit
import XCTest
@testable import Spiti
@testable import SpitiCore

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
        let pane = WorkspacePaneState(selection: .note(path: "home.md"))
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
        let controller = WorkspaceLayoutController(initialSelection: .note(path: "home.md"))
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
        let controller = WorkspaceLayoutController(initialSelection: .note(path: "home.md"))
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

    private func viewTitleFieldValue(in root: UIView) -> String? {
        if root.accessibilityIdentifier == "view-title-field" {
            if let field = root as? UITextField { return field.text }
            if let tv = root as? UITextView { return tv.text }
            if let value = root.accessibilityValue, !value.isEmpty { return value }
        }
        for child in root.subviews {
            if let found = viewTitleFieldValue(in: child) {
                return found
            }
        }
        return nil
    }

    func testWorkspaceDocumentScreenNavigatesOutOfViewBackToNoteAndToAnotherView() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("spiti-nav-regression-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try WorkspaceStore(rootDirectory: dir)
        let sync = WorkspaceSyncCoordinator(store: store, sharingEnabled: false)
        store.edit("home.md", text: "# Home Landing Note\n\nWelcome home.")
        let workBoard = WorkspaceView(id: "views/work-board.md", title: "Work Board", viewAs: .kanban)
        try store.saveViewNote(workBoard, at: workBoard.id)
        let needsPablo = WorkspaceView(id: "views/needs-pablo.md", title: "Needs Pablo", viewAs: .notes)
        try store.saveViewNote(needsPablo, at: needsPablo.id)

        func makeScreen(path: String) -> some View {
            NavigationStack {
                WorkspaceDocumentScreen(
                    path: path,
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
            makeScreen(path: "home.md"),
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
        XCTAssertFalse(initialIDs.contains("open-search-button"), "Toolbar must not mount a Search navigation button")
        XCTAssertTrue(initialIDs.contains("note-actions"), "Home must offer Path Actions")
        XCTAssertFalse(initialIDs.contains("view-filter-button"))

        // Navigate Home -> Work Board (WorkspaceView)
        navigate(to: workBoard.id)
        let workBoardIDs = collectAccessibilityIdentifiers(in: window)
        XCTAssertTrue(workBoardIDs.contains("view-filter-button"), "Expected ViewDetailView after switching to Work Board, got IDs: \(workBoardIDs)")
        XCTAssertTrue(workBoardIDs.contains("note-actions"), "Work Board must offer Path Actions")
        if let titleValue = viewTitleFieldValue(in: window) {
            XCTAssertEqual(titleValue, "Work Board")
        }

        // Navigate Work Board -> Home (regression: previously stuck on Work Board!)
        navigate(to: "home.md")
        let backHomeIDs = collectAccessibilityIdentifiers(in: window)
        XCTAssertTrue(backHomeIDs.contains("note-actions"), "Home must offer Path Actions after navigating back")
        XCTAssertFalse(backHomeIDs.contains("view-filter-button"), "ViewDetailView must not remain mounted after navigating back to Home")

        // Navigate Home -> Work Board -> Needs Pablo (WorkspaceView -> different WorkspaceView)
        navigate(to: workBoard.id)
        navigate(to: needsPablo.id)
        let needsPabloIDs = collectAccessibilityIdentifiers(in: window)
        XCTAssertTrue(needsPabloIDs.contains("view-filter-button"), "Expected ViewDetailView for Needs Pablo, got IDs: \(needsPabloIDs)")
        XCTAssertTrue(needsPabloIDs.contains("note-actions"), "Needs Pablo must offer Path Actions")
        if let titleValue = viewTitleFieldValue(in: window) {
            XCTAssertEqual(titleValue, "Needs Pablo")
        }
    }

    #if targetEnvironment(macCatalyst)
    func testSplitPanesContributeOnlyActivePaneToolbarItems() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("spiti-split-toolbar-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try WorkspaceStore(rootDirectory: dir)
        let sync = WorkspaceSyncCoordinator(store: store, sharingEnabled: false)
        store.edit("left.md", text: "# Left Note\n\nLeft body.")
        let rightView = WorkspaceView(id: "views/board.md", title: "Work Board", viewAs: .kanban)
        try store.saveViewNote(rightView, at: rightView.id)

        final class ActiveDriver: ObservableObject {
            @Published var leftIsActive: Bool = true
        }
        struct SplitToolbarHarness: View {
            @ObservedObject var driver: ActiveDriver
            let store: WorkspaceStore
            let sync: WorkspaceSyncCoordinator
            let rightPath: String

            var body: some View {
                HStack(spacing: 0) {
                    NavigationStack {
                        WorkspaceDocumentScreen(
                            path: "left.md",
                            autoFocus: false,
                            showsBackButton: false,
                            store: store,
                            sync: sync,
                            onNavigate: { _ in },
                            onNavigateBack: {},
                            onJumpToHierarchy: { _ in },
                            onOpenTagSearch: { _ in },
                            isActivePane: driver.leftIsActive
                        )
                    }
                    .environment(\.isActiveWorkspacePane, driver.leftIsActive)

                    NavigationStack {
                        WorkspaceDocumentScreen(
                            path: rightPath,
                            autoFocus: false,
                            showsBackButton: false,
                            store: store,
                            sync: sync,
                            onNavigate: { _ in },
                            onNavigateBack: {},
                            onJumpToHierarchy: { _ in },
                            onOpenTagSearch: { _ in },
                            isActivePane: !driver.leftIsActive
                        )
                    }
                    .environment(\.isActiveWorkspacePane, !driver.leftIsActive)
                }
            }
        }

        let driver = ActiveDriver()
        let (window, _) = hostView(
            SplitToolbarHarness(driver: driver, store: store, sync: sync, rightPath: rightView.id),
            size: CGSize(width: 1100, height: 700)
        )
        defer { window.isHidden = true }

        func toolbarBarButtonItems(in root: UIView) -> [UIBarButtonItem] {
            collectSubviews(of: UINavigationBar.self, in: root).flatMap { navBar in
                let top = navBar.topItem
                let grouped = (top?.leadingItemGroups ?? [])
                    + (top?.centerItemGroups ?? [])
                    + (top?.trailingItemGroups ?? [])
                    + (top?.pinnedTrailingGroup.map { [$0] } ?? [])
                return grouped.flatMap(\.barButtonItems)
                    + (top?.leftBarButtonItems ?? [])
                    + (top?.rightBarButtonItems ?? [])
            }
        }

        let noteActive = collectAccessibilityIdentifiers(in: window)
        XCTAssertTrue(noteActive.contains("note-actions"), "Active note pane must offer Path Actions")
        XCTAssertFalse(noteActive.contains("open-search-button"), "Toolbar must not mount a Search navigation button")
        XCTAssertFalse(noteActive.contains("view-filter-button"), "Inactive View pane must hide Filters")

        let leftActiveBoldItems = toolbarBarButtonItems(in: window).filter { $0.accessibilityLabel == SegmentedEditorToolbarSpec.boldAccessibilityLabel }
        XCTAssertLessThanOrEqual(leftActiveBoldItems.count, 1, "Editor formatting toolbar must never duplicate across panes")

        // Switch focus to the View so its toolbar replaces the note's controls.
        driver.leftIsActive = false
        for _ in 0..<3 {
            window.setNeedsLayout()
            window.layoutIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }

        let viewActive = collectAccessibilityIdentifiers(in: window)
        XCTAssertTrue(viewActive.contains("note-actions"), "Active View pane must offer Path Actions")
        XCTAssertTrue(viewActive.contains("view-filter-button"), "Active View pane must offer Filters")
        let rightActiveBoldItems = toolbarBarButtonItems(in: window).filter { $0.accessibilityLabel == SegmentedEditorToolbarSpec.boldAccessibilityLabel }
        XCTAssertEqual(rightActiveBoldItems.count, 0, "Inactive note pane must not contribute editor formatting items to toolbar")
    }
    #endif

    func testSiblingSplitPaneLinkListsStayIsolatedDuringEditsInAnotherPane() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("spiti-split-linklist-isolation-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try WorkspaceStore(rootDirectory: dir)
        let sync = WorkspaceSyncCoordinator(store: store, sharingEnabled: false)
        store.edit("alpha.md", text: "---\nshort-description: Alpha summary\n---\n# Alpha\n")
        store.edit("beta.md", text: "---\nshort-description: Beta summary\n---\n# Beta\n")
        store.edit("gamma.md", text: "---\nshort-description: Gamma summary\n---\n# Gamma\n")
        store.edit("delta.md", text: "---\nshort-description: Delta summary\n---\n# Delta\n")

        let leftInitial = """
        # Left Hub

        Left prose line.

        - [[alpha|Alpha]]
        - [[beta|Beta]]
        """
        let rightInitial = """
        # Right Hub

        Right prose line.

        - [[gamma|Gamma]]
        - [[delta|Delta]]
        """
        store.edit("left.md", text: leftInitial)
        store.edit("right.md", text: rightInitial)

        let controller = WorkspaceLayoutController(initialSelection: .note(path: "left.md"))
        let leftPaneID = controller.activePaneID
        XCTAssertTrue(controller.splitActivePane(axis: .vertical, opening: .note(path: "right.md")))
        controller.focusPane(id: leftPaneID)

        struct SplitLinkListHarness: View {
            @ObservedObject var controller: WorkspaceLayoutController
            let store: WorkspaceStore
            let sync: WorkspaceSyncCoordinator

            var body: some View {
                WorkspaceSplitTreeView(
                    node: controller.activeTab.root,
                    activePaneID: controller.activePaneID,
                    showsFocusIndicator: true,
                    onFocusPane: { controller.focusPane(id: $0) },
                    onUpdateRatio: { controller.updateSplitRatio(splitID: $0, ratio: $1) },
                    leafContent: { pane, isActive in
                        NavigationStack {
                            WorkspaceDocumentScreen(
                                path: pane.selection.activeNotePath,
                                    autoFocus: false,
                                showsBackButton: false,
                                store: store,
                                sync: sync,
                                onNavigate: { _ in },
                                onNavigateBack: {},
                                onJumpToHierarchy: { _ in },
                                onOpenTagSearch: { _ in },
                                isActivePane: isActive,
                                onRequestFocusPane: {
                                    controller.focusPane(id: pane.id)
                                }
                            )
                        }
                        .id(pane.id)
                        .environment(\.isActiveWorkspacePane, isActive)
                    }
                )
            }
        }

        func pump(_ host: UIViewController, iterations: Int = 6, step: TimeInterval = 0.05) {
            for _ in 0..<iterations {
                RunLoop.main.run(until: Date().addingTimeInterval(step))
                host.view.setNeedsLayout()
                host.view.layoutIfNeeded()
            }
        }

        let (window, host) = hostView(
            SplitLinkListHarness(controller: controller, store: store, sync: sync),
            size: CGSize(width: 1200, height: 800)
        )
        pump(host)
        defer { window.isHidden = true }

        let collectionViews = collectSubviews(of: SelfSizingLinkListCollectionView.self, in: window)
            .sorted { $0.convert($0.bounds, to: window).minX < $1.convert($1.bounds, to: window).minX }
        XCTAssertEqual(collectionViews.count, 2, "Expected one SelfSizingLinkListCollectionView per split pane")
        let leftCV = collectionViews[0]
        let rightCV = collectionViews[1]
        XCTAssertNotEqual(ObjectIdentifier(leftCV), ObjectIdentifier(rightCV))
        let leftInitialTitles = Set([0, 1].compactMap {
            (leftCV.cellForItem(at: IndexPath(item: $0, section: 0))?.contentConfiguration as? UIListContentConfiguration)?.text
        })
        let rightInitialTitles = Set([0, 1].compactMap {
            (rightCV.cellForItem(at: IndexPath(item: $0, section: 0))?.contentConfiguration as? UIListContentConfiguration)?.text
        })
        XCTAssertEqual(leftInitialTitles, ["Alpha", "Beta"])
        XCTAssertEqual(rightInitialTitles, ["Gamma", "Delta"])

        let textViews = collectSubviews(of: MarkdownInputTextView.self, in: window)
            .sorted { $0.convert($0.bounds, to: window).minX < $1.convert($1.bounds, to: window).minX }
        XCTAssertEqual(textViews.count, 2)
        let leftTV = textViews[0]

        let leftCVID = ObjectIdentifier(leftCV)
        let rightCVID = ObjectIdentifier(rightCV)
        let makeBefore = SelfSizingLinkListCollectionView.makeUIViewCount
        let dismantleBefore = SelfSizingLinkListCollectionView.dismantleUIViewCount

        // 1. Type prose in left pane and let debounced persist() commit to store.
        XCTAssertTrue(leftTV.becomeFirstResponder())
        pump(host, iterations: 2, step: 0.02)
        let endLoc = (leftTV.text as NSString).length
        leftTV.selectedRange = NSRange(location: endLoc, length: 0)
        for ch in " edited" {
            let s = String(ch)
            if leftTV.delegate?.textView?(leftTV, shouldChangeTextIn: leftTV.selectedRange, replacementText: s) ?? true {
                leftTV.insertText(s)
            }
        }
        RunLoop.main.run(until: Date().addingTimeInterval(0.45))
        pump(host, iterations: 4)
        XCTAssertTrue(store.text(for: "left.md").contains("edited"))

        // 2. Enter inline edit on left pane's link list; sibling right pane must stay untouched.
        leftCV.delegate?.collectionView?(leftCV, didSelectItemAt: IndexPath(item: 0, section: 0))
        pump(host, iterations: 6)

        let leftEditField = collectSubviews(of: UITextField.self, in: leftCV).first {
            $0.accessibilityIdentifier == "link-list-edit-title"
        }
        XCTAssertNotNil(leftEditField, "Expected inline-edit LinkListUITextField in left pane")
        XCTAssertTrue(leftEditField?.isFirstResponder == true)

        XCTAssertEqual(SelfSizingLinkListCollectionView.makeUIViewCount - makeBefore, 0)
        XCTAssertEqual(SelfSizingLinkListCollectionView.dismantleUIViewCount - dismantleBefore, 0)

        let currentCVs = collectSubviews(of: SelfSizingLinkListCollectionView.self, in: window)
            .sorted { $0.convert($0.bounds, to: window).minX < $1.convert($1.bounds, to: window).minX }
        XCTAssertEqual(currentCVs.count, 2)
        XCTAssertEqual(ObjectIdentifier(currentCVs[0]), leftCVID)
        XCTAssertEqual(ObjectIdentifier(currentCVs[1]), rightCVID)

        // Right pane link list stays in display mode with zero leaked edit fields or add controls.
        let rightEditFields = collectSubviews(of: UITextField.self, in: rightCV)
        XCTAssertTrue(rightEditFields.isEmpty, "Edits in left pane must never leak inline-edit fields into sibling right pane")
        XCTAssertFalse(collectAccessibilityIdentifiers(in: rightCV).contains("link-list-add-button"))
        XCTAssertTrue(rightCV.cellForItem(at: IndexPath(item: 0, section: 0)) is LinkListDisplayCell)
        XCTAssertTrue(rightCV.cellForItem(at: IndexPath(item: 1, section: 0)) is LinkListDisplayCell)
        let rightAfterTitles = Set([0, 1].compactMap {
            (rightCV.cellForItem(at: IndexPath(item: $0, section: 0))?.contentConfiguration as? UIListContentConfiguration)?.text
        })
        XCTAssertEqual(rightAfterTitles, ["Gamma", "Delta"])
        XCTAssertEqual(store.text(for: "right.md"), rightInitial)
    }

    func testSplitDividerHitTestingCoversVerticalAndHorizontalSplits() throws {
        let controller = WorkspaceLayoutController(initialSelection: .note(path: "home.md"))
        XCTAssertTrue(controller.splitActivePane(axis: .vertical, opening: .note(path: "right.md")))
        XCTAssertTrue(controller.splitActivePane(axis: .horizontal, opening: .note(path: "bottom.md")))

        let view = WorkspaceSplitTreeView(
            node: controller.activeTab.root,
            activePaneID: controller.activePaneID,
            showsFocusIndicator: true,
            onFocusPane: { controller.focusPane(id: $0) },
            onUpdateRatio: { controller.updateSplitRatio(splitID: $0, ratio: $1) },
            leafContent: { pane, _ in
                NavigationStack {
                    ScrollView {
                        Text(pane.id.uuidString)
                            .frame(maxWidth: .infinity, minHeight: 400)
                    }
                    .navigationTitle("Pane")
                    .navigationBarTitleDisplayMode(.inline)
                }
                .id(pane.id)
            }
        )

        let (window, _) = hostView(view, size: CGSize(width: 1100, height: 800))
        defer { window.isHidden = true }

        let dividers = collectSubviews(of: SplitDividerUIView.self, in: window)
        XCTAssertEqual(dividers.count, 2, "Expected vertical and horizontal split dividers")

        let verticalDivider = try XCTUnwrap(dividers.first(where: { $0.axis == .vertical }))
        let horizontalDivider = try XCTUnwrap(dividers.first(where: { $0.axis == .horizontal }))

        let vRect = verticalDivider.convert(verticalDivider.bounds, to: window)
        let hRect = horizontalDivider.convert(horizontalDivider.bounds, to: window)

        // 1100pt wide vertical split at 0.5 => divider at x ≈ 550, thickness 11
        XCTAssertEqual(vRect.midX, 550, accuracy: 2.0, "Vertical divider rect=\(vRect)")
        XCTAssertEqual(vRect.width, 11, accuracy: 1.0, "Vertical divider width=\(vRect)")
        XCTAssertEqual(vRect.height, 800, accuracy: 2.0, "Vertical divider height=\(vRect)")

        // Right half (x=550..1100) split horizontally at 0.5 => divider at y ≈ 400, thickness 11
        XCTAssertEqual(hRect.midY, 400, accuracy: 2.0, "Horizontal divider rect=\(hRect)")
        XCTAssertEqual(hRect.height, 11, accuracy: 1.0, "Horizontal divider height=\(hRect)")
        XCTAssertEqual(hRect.midX, 825, accuracy: 2.0, "Horizontal divider midX=\(hRect)")

        for (label, point, expected) in [
            ("vertical-center", CGPoint(x: 550, y: 400), verticalDivider),
            ("vertical-left-edge", CGPoint(x: 546, y: 200), verticalDivider),
            ("vertical-right-edge", CGPoint(x: 554, y: 600), verticalDivider),
            ("horizontal-center", CGPoint(x: 825, y: 400), horizontalDivider),
            ("horizontal-top-edge", CGPoint(x: 700, y: 396), horizontalDivider),
            ("horizontal-bottom-edge", CGPoint(x: 950, y: 404), horizontalDivider),
        ] {
            let hit = window.hitTest(point, with: nil)
            XCTAssertTrue(
                hit === expected,
                "Expected hitTest(\(label) \(point)) to hit SplitDividerUIView(\(expected.axis)), got \(String(describing: hit)) rect=\(String(describing: hit.map { $0.convert($0.bounds, to: window) }))"
            )
        }

        // Verify hover and double-tap recognizers are attached for Mac Catalyst cursor & reset UX.
        for divider in dividers {
            let recognizers = divider.gestureRecognizers ?? []
            XCTAssertTrue(recognizers.contains(where: { $0 is UIHoverGestureRecognizer }), "SplitDividerUIView must attach UIHoverGestureRecognizer")
            XCTAssertTrue(
                recognizers.contains(where: { ($0 as? UITapGestureRecognizer)?.numberOfTapsRequired == 2 }),
                "SplitDividerUIView must attach a double-tap recognizer to equalize split ratio"
            )
        }
    }

    func testSplitDividerDragAndDoubleTapResetUpdatePaneFrames() throws {
        let controller = WorkspaceLayoutController(initialSelection: .note(path: "left.md"))
        XCTAssertTrue(controller.splitActivePane(axis: .vertical, opening: .note(path: "right.md")))
        XCTAssertTrue(controller.splitActivePane(axis: .horizontal, opening: .note(path: "bottom.md")))

        struct Harness: View {
            @ObservedObject var controller: WorkspaceLayoutController

            var body: some View {
                WorkspaceSplitTreeView(
                    node: controller.activeTab.root,
                    activePaneID: controller.activePaneID,
                    showsFocusIndicator: true,
                    onFocusPane: { controller.focusPane(id: $0) },
                    onUpdateRatio: { controller.updateSplitRatio(splitID: $0, ratio: $1) },
                    leafContent: { pane, _ in
                        NavigationStack {
                            Text(pane.id.uuidString)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                        .id(pane.id)
                    }
                )
            }
        }

        let (window, host) = hostView(Harness(controller: controller), size: CGSize(width: 1100, height: 800))
        defer { window.isHidden = true }

        func pump() {
            for _ in 0..<3 {
                RunLoop.main.run(until: Date().addingTimeInterval(0.02))
                host.view.setNeedsLayout()
                host.view.layoutIfNeeded()
            }
        }

        let dividers = collectSubviews(of: SplitDividerUIView.self, in: window)
        let verticalDivider = try XCTUnwrap(dividers.first(where: { $0.axis == .vertical }))
        let horizontalDivider = try XCTUnwrap(dividers.first(where: { $0.axis == .horizontal }))

        // Drag vertical divider +110pt right => ratio ~0.6, divider moves from ~550 to ~660.
        verticalDivider.onDragDelta(110)
        verticalDivider.onDragEnded()
        pump()

        let movedVRect = verticalDivider.convert(verticalDivider.bounds, to: window)
        XCTAssertEqual(movedVRect.midX, 660, accuracy: 3.0, "Vertical divider should follow dragged ratio")
        XCTAssertTrue(window.hitTest(CGPoint(x: 660, y: 400), with: nil) === verticalDivider)

        // Drag horizontal divider -80pt up => ratio ~0.4, divider moves from ~400 to ~320.
        horizontalDivider.onDragDelta(-80)
        horizontalDivider.onDragEnded()
        pump()

        let movedHRect = horizontalDivider.convert(horizontalDivider.bounds, to: window)
        XCTAssertEqual(movedHRect.midY, 320, accuracy: 3.0, "Horizontal divider should follow dragged ratio")
        XCTAssertTrue(window.hitTest(CGPoint(x: movedHRect.midX, y: 320), with: nil) === horizontalDivider)

        // Double-tap reset returns both splits to 50/50.
        verticalDivider.onResetRatio?()
        horizontalDivider.onResetRatio?()
        pump()

        XCTAssertEqual(verticalDivider.convert(verticalDivider.bounds, to: window).midX, 550, accuracy: 2.0)
        XCTAssertEqual(horizontalDivider.convert(horizontalDivider.bounds, to: window).midY, 400, accuracy: 2.0)
    }
}
