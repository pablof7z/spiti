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

    func testMacHostNoteViewSwitcherDoesNotRebuildMenuOnUnrelatedUpdates() {
        final class Driver: ObservableObject {
            @Published var tick = 0
            @Published var selectedID: String? = nil
            @Published var views: [AttachedViewSpec] = [
                .viewNote(path: "views/Work Board.md")
            ]
        }

        struct HarnessView: View {
            @ObservedObject var driver: Driver
            let onSelect: (Int, String?) -> Void

            var body: some View {
                let currentTick = driver.tick
                NavigationStack {
                    Text("Tick \(currentTick)")
                        .navigationTitle("Project")
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .topBarTrailing) {
                                HostNoteViewSwitcherMenu(
                                    switcher: HostNoteViewSwitcher(
                                        views: driver.views,
                                        selectedID: driver.selectedID,
                                        onSelect: { id in onSelect(currentTick, id) }
                                    )
                                )
                            }
                            .sharedBackgroundVisibility(.hidden)
                        }
                }
            }
        }

        let driver = Driver()
        var recordedSelections: [(Int, String?)] = []
        let (window, _) = hostView(
            HarnessView(driver: driver) { tick, id in
                recordedSelections.append((tick, id))
            },
            size: CGSize(width: 900, height: 600)
        )
        defer { window.isHidden = true }

        func findSwitcherButton() -> UIButton? {
            guard let navBar = collectSubviews(of: UINavigationBar.self, in: window).first else {
                return nil
            }
            let groups = navBar.topItem?.trailingItemGroups ?? []
            let items = groups.flatMap(\.barButtonItems) + (navBar.topItem?.rightBarButtonItems ?? [])
            for item in items {
                if let customView = item.customView,
                   let button = collectSubviews(of: UIButton.self, in: customView).first {
                    return button
                }
            }
            return nil
        }

        guard let button = findSwitcherButton(), let initialMenu = button.menu else {
            XCTFail("Expected Mac toolbar view switcher button with menu")
            return
        }
        let initialMenuID = ObjectIdentifier(initialMenu)

        // Pump run loop and force layout passes — menu must not churn (regression for 100% CPU hang).
        for _ in 0..<5 {
            window.setNeedsLayout()
            window.layoutIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
        XCTAssertEqual(button.menu.map(ObjectIdentifier.init), initialMenuID, "Menu must not rebuild across layout passes when state is unchanged")

        // Trigger an unrelated SwiftUI re-render that produces a fresh onSelect closure.
        driver.tick = 1
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertEqual(button.menu.map(ObjectIdentifier.init), initialMenuID, "Menu must not rebuild on unrelated parent updates")

        // Verify the existing menu action still invokes the latest onSelect closure.
        let viewSection = button.menu?.children.last as? UIMenu
        let boardAction = viewSection?.children.first as? UIAction
        XCTAssertNotNil(boardAction)
        boardAction?.performWithSender(nil, target: nil)
        XCTAssertEqual(recordedSelections.count, 1)
        XCTAssertEqual(recordedSelections.first?.0, 1, "Menu action must invoke latest onSelect closure")
        XCTAssertEqual(recordedSelections.first?.1, driver.views[0].id)

        // Real selection change must update button title and rebuild menu with updated checkmark.
        driver.selectedID = driver.views[0].id
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertEqual(button.configuration?.title, "Work Board")
        XCTAssertNotEqual(button.menu.map(ObjectIdentifier.init), initialMenuID, "Menu must rebuild when selectedID changes")

        // Stale selectedID must fall back to "Note" title, "doc.text" icon, and checkmark on Note menu item.
        driver.selectedID = "note:views/deleted.md"
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertEqual(button.configuration?.title, "Note")
        XCTAssertEqual(button.configuration?.image, UIImage(systemName: "doc.text"))
        let fallbackNoteSection = button.menu?.children.first as? UIMenu
        let fallbackNoteAction = fallbackNoteSection?.children.first as? UIAction
        XCTAssertEqual(fallbackNoteAction?.image, UIImage(systemName: "checkmark"))
    }

    func testMacHostNoteViewSwitcherTruncatesInNarrowSplitHeader() {
        let longSpec = AttachedViewSpec.viewNote(
            path: "views/" + String(repeating: "VeryLongAttachedViewTitle", count: 3) + ".md"
        )
        let switcher = HostNoteViewSwitcher(
            views: [longSpec],
            selectedID: longSpec.id,
            onSelect: { _ in }
        )
        let header = HStack(spacing: 8) {
            Text("Project")
                .lineLimit(1)
            Spacer(minLength: 8)
            HostNoteViewSwitcherMenu(switcher: switcher)
            Button("Close") {}
                .accessibilityIdentifier("narrow-header-close")
        }
        .padding(.horizontal, 12)
        .frame(width: 340, height: 40)

        let (window, _) = hostView(header, size: CGSize(width: 340, height: 80))
        defer { window.isHidden = true }

        let buttons = collectSubviews(of: UIButton.self, in: window)
        guard let switcherButton = buttons.first(where: { $0.accessibilityIdentifier == "host-note-view-switcher-menu" }) else {
            XCTFail("Expected switcher button in narrow split header")
            return
        }
        let switcherRect = switcherButton.convert(switcherButton.bounds, to: window)
        XCTAssertGreaterThanOrEqual(switcherRect.minX, 0, "Switcher overflowed left edge: \(switcherRect)")
        XCTAssertLessThanOrEqual(switcherRect.maxX, 340, "Switcher overflowed right edge: \(switcherRect)")
    }

    func testMacHostNoteViewSwitcherDoesNotClipShortTitlesInSplitHeaderWithSpacer() {
        for (title, path, headerWidth) in [
            ("Work Board", "views/Work Board.md", CGFloat(340)),
            ("Household Tasks", "views/Household Tasks.md", CGFloat(420)),
        ] {
            let spec = AttachedViewSpec.viewNote(path: path)
            let switcher = HostNoteViewSwitcher(
                views: [spec],
                selectedID: spec.id,
                onSelect: { _ in }
            )
            let header = HStack(spacing: 8) {
                Text("Project")
                    .lineLimit(1)
                Spacer(minLength: 8)
                HostNoteViewSwitcherMenu(switcher: switcher)
                Button("Close") {}
            }
            .padding(.horizontal, 12)
            .frame(width: headerWidth, height: 40)

            let (window, _) = hostView(header, size: CGSize(width: headerWidth, height: 80))
            defer { window.isHidden = true }

            let buttons = collectSubviews(of: UIButton.self, in: window)
            guard let switcherButton = buttons.first(where: { $0.accessibilityIdentifier == "host-note-view-switcher-menu" }) else {
                XCTFail("Expected switcher button in \(headerWidth)pt split header for \(title)")
                continue
            }
            let intrinsicWidth = switcherButton.intrinsicContentSize.width
            let renderedWidth = switcherButton.convert(switcherButton.bounds, to: window).width
            XCTAssertGreaterThanOrEqual(
                renderedWidth + 0.5,
                intrinsicWidth,
                "Expected '\(title)' switcher to render full intrinsic width (\(intrinsicWidth)pt) when Spacer has slack, got \(renderedWidth)pt"
            )
        }
    }

    func testSplitPanesContributeOnlyActivePaneToolbarItems() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("spiti-split-toolbar-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try WorkspaceStore(rootDirectory: dir)
        let sync = WorkspaceSyncCoordinator(store: store, sharingEnabled: false)
        store.edit("left.md", text: "# Left Note\n\nLeft body.")
        let rightView = SavedView(id: "views/board.md", title: "Work Board", viewAs: .kanban)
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
                            isRoot: false,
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
                            isRoot: false,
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

        // Left note is active: note-actions present once, saved-view-filter-button absent.
        let leftActiveIDs = collectAccessibilityIdentifiers(in: window)
        XCTAssertTrue(leftActiveIDs.contains("note-actions"), "Active note pane must populate note-actions in toolbar")
        XCTAssertFalse(leftActiveIDs.contains("saved-view-filter-button"), "Inactive saved-view pane must not populate filter button in toolbar")

        let leftActiveBoldItems = toolbarBarButtonItems(in: window).filter { $0.accessibilityLabel == SegmentedEditorToolbarSpec.boldAccessibilityLabel }
        XCTAssertLessThanOrEqual(leftActiveBoldItems.count, 1, "Editor formatting toolbar must never duplicate across panes")

        // Switch focus to right Saved View pane: saved-view-filter-button appears, note-actions and editor formatting disappear.
        driver.leftIsActive = false
        for _ in 0..<3 {
            window.setNeedsLayout()
            window.layoutIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }

        let rightActiveIDs = collectAccessibilityIdentifiers(in: window)
        XCTAssertTrue(rightActiveIDs.contains("saved-view-filter-button"), "Newly active saved-view pane must populate filter button in toolbar")
        XCTAssertFalse(rightActiveIDs.contains("note-actions"), "Inactive note pane must not populate note-actions in toolbar")
        let rightActiveBoldItems = toolbarBarButtonItems(in: window).filter { $0.accessibilityLabel == SegmentedEditorToolbarSpec.boldAccessibilityLabel }
        XCTAssertEqual(rightActiveBoldItems.count, 0, "Inactive note pane must not contribute editor formatting items to toolbar")
    }
    #endif
}
