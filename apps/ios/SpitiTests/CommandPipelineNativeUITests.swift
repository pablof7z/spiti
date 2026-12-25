import SpitiPluginKit
import SwiftUI
import UIKit
import XCTest
@testable import Spiti

@MainActor
final class CommandPipelineNativeUITests: XCTestCase {
    func testCommandPipelineSettingsViewMountsNativeUIKitList() async throws {
        let store = try makeCommandPipelineTestStore()
        let suite = "CommandPipelineTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let keymap = KeymapStore(defaults: defaults)
        let saved = try await saveBuiltInPipelineFixture(CommandPipeline(title: "Open reference", steps: [
            CommandPipelineStep(commandID: CommandID.openURI)
        ]), to: keymap.compositeCommands)
        XCTAssertTrue(saved)

        withMountedViews(NavigationStack {
            CommandPipelineSettingsView(store: store, keymap: keymap)
        }) { views in
            XCTAssertTrue(views.contains { $0 is UICollectionView })
            XCTAssertFalse(views.compactMap { $0 as? UICollectionViewListCell }.isEmpty)
            #if !targetEnvironment(macCatalyst)
            XCTAssertTrue(views.contains { $0 is UINavigationBar })
            #endif
        }
    }

    #if !targetEnvironment(macCatalyst)
    func testEmptyCompactWorkspaceMountsItsNativeSidebarToolbar() {
        withMountedViews(NavigationStack {
            EmptyCompactWorkspaceView(openSidebar: {})
        }) { views in
            XCTAssertTrue(views.contains { $0 is UIContentUnavailableView })
            XCTAssertTrue(views.contains { $0 is UINavigationBar })
        }
    }
    #endif

    func testSettingsMountsNativeNavigationLists() throws {
        let store = try makeCommandPipelineTestStore()
        let settings = SettingsView(
            store: store,
            sync: WorkspaceSyncCoordinator(store: store, sharingEnabled: false),
            joinedGroups: [],
            activeGroupLocation: nil,
            changeFolder: { _ in },
            switchGroup: { _ in },
            createGroup: { _, _ in },
            joinGroup: { _ in },
            leaveGroup: { _ in },
            pairingCoordinator: DevicePairingCoordinator(storageDirectory: store.markdownFolderURL),
            acceptPairingLink: { _ in 0 }
        )
        #if targetEnvironment(macCatalyst)
        let sizes: [UserInterfaceSizeClass] = [.regular]
        #else
        let sizes: [UserInterfaceSizeClass] = [.compact, .regular]
        #endif
        for size in sizes {
            withMountedViews(settings.environment(\.horizontalSizeClass, size), height: 900) { views in
                XCTAssertTrue(views.compactMap { $0 as? UICollectionView }.contains { list in
                    list.visibleCells.contains { $0 is UICollectionViewListCell }
                })
            }
        }
    }

    func testOpeningCompositeCommandPresentsNativeEditorSheet() throws {
        let store = try makeCommandPipelineTestStore()
        let pipeline = CommandPipeline(title: "Open reference", steps: [
            CommandPipelineStep(commandID: CommandID.openURI)
        ])
        let host = UIHostingController(rootView: NavigationStack {
            CommandPipelineSettingsView(store: store, editing: pipeline)
        })
        let frame = CGRect(x: 0, y: 0, width: 680, height: 900)
        let window: UIWindow
        if let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first {
            window = UIWindow(windowScene: scene)
            window.frame = frame
        } else {
            window = UIWindow(frame: frame)
        }
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        host.view.frame = window.bounds
        host.view.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.25))

        let editor = try XCTUnwrap(host.presentedViewController)
        XCTAssertTrue(editor.presentationController?.presentedViewController === editor)
        #if targetEnvironment(macCatalyst)
        if editor.view.bounds.isEmpty { editor.view.frame = window.bounds }
        #endif
        editor.view.setNeedsLayout()
        editor.view.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.25))
        let views = descendants(of: editor.view)
        XCTAssertTrue(views.contains { $0 is UICollectionView })
        #if !targetEnvironment(macCatalyst)
        XCTAssertNotNil(editor.sheetPresentationController)
        XCTAssertTrue(views.contains { $0 is UINavigationBar })
        #endif
    }

    func testEmptyCompositeCommandsUsesNativeUnavailableView() throws {
        let store = try makeCommandPipelineTestStore()
        let suite = "CommandPipelineTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        withMountedViews(NavigationStack {
            CommandPipelineSettingsView(store: store, keymap: KeymapStore(defaults: defaults))
        }) { views in
            XCTAssertTrue(views.contains { $0 is UIContentUnavailableView })
        }
    }

    func testPipelineEditorMountsNativeFormWithSeparateParameterRows() throws {
        let store = try makeCommandPipelineTestStore()
        let command = BuiltInExecutableCommands.openURI
        let pipeline = CommandPipeline(title: "Open reference", steps: [
            CommandPipelineStep(commandID: command.id),
            CommandPipelineStep(commandID: command.id)
        ])
        withMountedViews(NavigationStack {
            CommandPipelineEditorSheet(
                initialPipeline: pipeline,
                isNew: false,
                commands: [command],
                commandCatalog: store.commandCatalog,
                onSave: { _, _ in },
                onDelete: {},
                onCancel: {}
            )
        }, height: 900) { views in
            XCTAssertTrue(views.contains { $0 is UICollectionView })
            XCTAssertGreaterThanOrEqual(views.filter { $0 is UICollectionViewListCell }.count, 4)
            let fields = views.compactMap { $0 as? UITextField }
            XCTAssertTrue(fields.contains { containsAccessibilityIdentifier("pipeline-step-0-value-uri", in: $0) || $0.placeholder == "uri" })
            XCTAssertTrue(fields.contains { containsAccessibilityIdentifier("pipeline-name-field", in: $0) || $0.placeholder == "Name" })
            guard let form = views.compactMap({ $0 as? UICollectionView }).first,
                  form.numberOfSections >= 2 else {
                return XCTFail("Expected a native form containing the editor actions")
            }
            for section in (form.numberOfSections - 2)..<form.numberOfSections {
                XCTAssertEqual(form.numberOfItems(inSection: section), 1)
                guard form.numberOfItems(inSection: section) > 0 else { continue }
                let index = IndexPath(item: 0, section: section)
                form.scrollToItem(at: index, at: .bottom, animated: false)
                RunLoop.main.run(until: Date().addingTimeInterval(0.25))
                XCTAssertTrue(form.cellForItem(at: index) is UICollectionViewListCell)
            }
            XCTAssertTrue(hasNativeMenuAction("Open URI", views: views))
            #if targetEnvironment(macCatalyst)
            let dispositionAction = "Open in New Tab"
            #else
            let dispositionAction = "Open"
            #endif
            XCTAssertTrue(hasNativeMenuAction(dispositionAction, views: views))
            let source = views.compactMap { $0 as? UIButton }.first {
                $0.accessibilityIdentifier == "pipeline-step-0-source-uri" && $0.menu != nil
            }
            if let source {
                XCTAssertTrue(hasNativeMenuAction("Fixed value", views: [source]))
                XCTAssertTrue(hasNativeMenuAction("Ask when run", views: [source]))
                XCTAssertTrue(hasNativeMenuAction("Unset", views: [source]))
            }
        }
    }

    func testPipelineOmnibarMountsNativePickerListAndScrollableHeader() throws {
        let store = try makeCommandPipelineTestStore()
        let command = BuiltInExecutableCommands.openURI
        var composition = LauncherPipelineComposition(
            canonicalCommandID: command.id,
            title: command.title,
            parameterSummary: command.parameterSummary,
            baseParameters: command.parameters,
            outputFields: command.outputFields,
            boundArguments: ["uri": .string("https://example.com")],
            activeParameterIndex: command.parameters.count
        )
        composition.appendPipedCommand(command)
        withMountedViews(VStack {
            LauncherContextHeaderBar(
                showsBackButton: true,
                scrollAnchorTrigger: 0,
                onTapBack: {},
                onClear: {}
            ) {
                LauncherPipelineHeaderView(
                    composition: composition,
                    commandCatalog: store.commandCatalog,
                    onFocusSlot: { _, _ in },
                    onBindOutput: { _, _, _ in }
                )
            }
            PipeSelectionExample(command: command)
        }) { views in
            XCTAssertTrue(views.contains { $0 is UICollectionView })
            XCTAssertFalse(views.compactMap { $0 as? UICollectionViewListCell }.isEmpty)
            XCTAssertTrue(views.contains { $0 is UIScrollView && !($0 is UICollectionView) })
            XCTAssertTrue(hasSingleSelectedNativeListRow(views))
            let backingButton = views.compactMap { $0 as? UIButton }.first {
                $0.accessibilityIdentifier == "launcher-composition-options-1" && $0.menu != nil
            }
            if let backingButton {
                XCTAssertTrue(hasNativeMenuAction("Step 1 → URI", views: [backingButton]))
                XCTAssertTrue(hasNativeMenuAction("Enter Value", views: [backingButton]))
            }
        }

        composition.isPickingNextPipeCommand = true
        let presentation = LauncherPresentationState(
            spec: LauncherPresetSpec(tab: .commands, pathScope: nil, query: "Open URI"),
            composition: composition
        )
        withMountedViews(makeLauncher(store: store, presentation: presentation)) { views in
            XCTAssertTrue(views.compactMap { $0 as? UITextField }.contains {
                $0.accessibilityIdentifier == "launcher-input" && $0.placeholder == "Choose next command…"
            })
            XCTAssertTrue(views.contains { $0 is UICollectionView })
            XCTAssertTrue(views.contains { $0 is UICollectionViewListCell })
        }
    }

    func testEntityCompletionUsesNativeListSelection() throws {
        let store = try makeCommandPipelineTestStore()
        let command = BuiltInExecutableCommands.openURI
        let composition = LauncherPipelineComposition(
            canonicalCommandID: command.id,
            title: command.title,
            parameterSummary: command.parameterSummary,
            baseParameters: command.parameters,
            outputFields: command.outputFields,
            boundArguments: ["uri": .string("https://example.com")],
            activeParameterIndex: 1
        )
        let presentation = LauncherPresentationState(
            spec: LauncherPresetSpec(tab: .commands, pathScope: nil, query: "current"),
            composition: composition
        )
        withMountedViews(makeLauncher(store: store, presentation: presentation)) { views in
            XCTAssertTrue(hasSingleSelectedNativeListRow(views))
        }
    }

    func testReadyPipelineMountsNativeListRows() throws {
        let store = try makeCommandPipelineTestStore()
        let command = BuiltInExecutableCommands.openURI
        let steps = (0..<2).map { _ in
            LauncherCompositionStep(
                canonicalCommandID: command.id,
                title: command.title,
                baseParameters: command.parameters,
                boundArguments: ["uri": .literal(.string("https://example.com"))],
                activeParameterIndex: command.parameters.count
            )
        }
        let presentation = LauncherPresentationState(
            spec: LauncherPresetSpec(tab: .commands, pathScope: nil, query: ""),
            composition: LauncherPipelineComposition(steps: steps)
        )
        withMountedViews(makeLauncher(store: store, presentation: presentation)) { views in
            XCTAssertGreaterThanOrEqual(views.filter { $0 is UICollectionViewListCell }.count, 2)
        }
    }

    func testTextPromptMountsNativeTextView() throws {
        let store = try makeCommandPipelineTestStore()
        let command = BuiltInExecutableCommands.openURI
        let presentation = LauncherPresentationState(
            spec: LauncherPresetSpec(tab: .commands, pathScope: nil, query: "/reference"),
            composition: LauncherPipelineComposition(
                canonicalCommandID: command.id, title: command.title, baseParameters: command.parameters
            )
        )
        withMountedViews(makeLauncher(store: store, presentation: presentation)) { views in
            XCTAssertTrue(views.compactMap { $0 as? UITextView }.contains {
                $0.accessibilityIdentifier == "launcher-composition-text-input"
            })
        }
    }

    private func makeLauncher(store: WorkspaceStore, presentation: LauncherPresentationState) -> LauncherView {
        LauncherView(
            store: store,
            pinStore: store.launcherPins,
            historyStore: store.launcherHistory,
            activeFolder: nil,
            presentation: .constant(presentation),
            onOpenNote: { _, _ in },
            onCreateNote: { _, _ in },
            onOpenURLAction: { _, _, _ in },
            globalCommandsProvider: { [] },
            scopedCommandsProvider: { _ in [] },
            resolveCommandForTarget: { _ in nil },
            onRunCommand: { _, _, _ in },
            onRunComposedCommand: { _, _ in },
            onDismiss: {}
        )
    }

    func testPendingCommandViewMountsANativeActivityIndicator() {
        withMountedViews(PendingCommandPane(title: "Running command")) { views in
            XCTAssertTrue(views.contains { ($0 as? UIActivityIndicatorView)?.isAnimating == true })
        }
    }

    #if targetEnvironment(macCatalyst)
    func testWorkspaceMountsNativeProgressUntilPendingCommandPaneResolves() throws {
        let store = try makeCommandPipelineTestStore()
        store.edit("destination.md", text: "# Command destination\n\nResolved command output.")
        let controller = WorkspaceLayoutController(initialSelection: .empty)
        func workspace() -> WorkspaceSplitView {
            WorkspaceSplitView(
                store: store,
                sync: WorkspaceSyncCoordinator(store: store, sharingEnabled: false),
                joinedGroups: [],
                activeGroupLocation: .legacyRoot,
                onSwitchGroup: { _ in },
                selection: Binding(
                    get: { controller.activeSelection },
                    set: { if let selection = $0 { controller.navigateActivePane(to: selection) } }
                ),
                detailNavPath: .constant([]),
                pendingAutoFocusPath: .constant(nil),
                searchQuery: .constant(""),
                searchSelectedTags: .constant([]),
                pendingSearchFocus: .constant(false),
                onShowSettings: {},
                onShowSearch: { _, _ in },
                onOpenEntry: { _ in },
                onCreateNote: { _ in },
                onSelectHistoryTarget: { _ in },
                canGoBack: false,
                canGoForward: false,
                onGoBack: {},
                onGoForward: {},
                layoutController: controller,
                showsSidebar: false
            )
        }
        let host = UIHostingController(rootView: workspace())
        let frame = CGRect(x: 0, y: 0, width: 900, height: 640)
        let window: UIWindow
        if let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first {
            window = UIWindow(windowScene: scene)
            window.frame = frame
        } else {
            window = UIWindow(frame: frame)
        }
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        host.view.frame = window.bounds

        func renderIndicator() -> UIActivityIndicatorView? {
            host.rootView = workspace()
            host.view.setNeedsLayout()
            host.view.layoutIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.25))
            return descendants(of: window).compactMap { $0 as? UIActivityIndicatorView }.first {
                $0.accessibilityIdentifier == "pending-command-activity-indicator"
            }
        }

        XCTAssertNil(renderIndicator())
        let target = try XCTUnwrap(controller.openOrReuseTargetPane(
            selection: .pendingURI(title: "Waiting for command"),
            explicitTargetName: nil,
            disposition: .split(.right),
            widthSpec: nil,
            rootContainerWidth: 900,
            availableSize: window.bounds.size
        ))
        let indicator = try XCTUnwrap(renderIndicator())
        XCTAssertTrue(indicator.isAnimating)

        let selection = WorkspaceSidebarSelection.note(path: "destination.md")
        let resolved = controller.openOrReuseTargetPane(
            selection: selection, explicitTargetName: target, disposition: .currentPane,
            widthSpec: nil, rootContainerWidth: 900
        )
        XCTAssertEqual(resolved, target)
        XCTAssertEqual(controller.activePane.selection, selection)
        XCTAssertFalse(controller.activePane.canGoBack)
        XCTAssertNil(renderIndicator())
        XCTAssertFalse(indicator.isAnimating)
    }
    #endif

    private func withMountedViews<Content: View>(_ content: Content, height: CGFloat = 640, inspect: ([UIView]) -> Void) {
        let host = UIHostingController(rootView: content)
        let frame = CGRect(x: 0, y: 0, width: 760, height: height)
        let window: UIWindow
        if let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first {
            window = UIWindow(windowScene: scene)
            window.frame = frame
        } else {
            window = UIWindow(frame: frame)
        }
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        host.view.frame = window.bounds
        host.view.setNeedsLayout()
        host.view.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.25))

        inspect(descendants(of: window))
    }

    private func descendants(of view: UIView) -> [UIView] {
        [view] + view.subviews.flatMap(descendants)
    }

    private func containsAccessibilityIdentifier(_ identifier: String, in root: NSObject) -> Bool {
        var visited = Set<ObjectIdentifier>()
        func contains(_ object: NSObject) -> Bool {
            guard visited.insert(ObjectIdentifier(object)).inserted else { return false }
            if (object as? UIAccessibilityIdentification)?.accessibilityIdentifier == identifier {
                return true
            }
            let count = object.accessibilityElementCount()
            if count != NSNotFound, count > 0 {
                for index in 0..<count {
                    if let element = object.accessibilityElement(at: index) as? NSObject, contains(element) {
                        return true
                    }
                }
            }
            return (object.accessibilityElements ?? []).compactMap { $0 as? NSObject }.contains(where: contains)
                || ((object as? UIView)?.subviews.contains(where: contains) ?? false)
        }
        return contains(root)
    }

    private func hasSingleSelectedNativeListRow(_ views: [UIView]) -> Bool {
        let first = IndexPath(item: 0, section: 0)
        return views.compactMap { $0 as? UICollectionView }.contains { collection in
            collection.numberOfSections == 1 && collection.numberOfItems(inSection: 0) == 1
                && collection.indexPathsForSelectedItems == [first]
                && collection.cellForItem(at: first) is UICollectionViewListCell
        }
    }

    private struct PipeSelectionExample: View {
        let command: ExecutableCommandDescriptor
        @State private var selection: String?

        var body: some View {
            LauncherPipePickerListView(
                ranked: [(command, 0)],
                selection: $selection,
                onSelectCommand: { _ in }
            )
            .task { selection = command.id }
        }
    }

    private func hasNativeMenuAction(_ title: String, views: [UIView]) -> Bool {
        func containsAction(_ menu: UIMenu) -> Bool {
            menu.children.contains { element in
                element.title == title || (element as? UIMenu).map(containsAction) == true
            }
        }
        return views.compactMap { ($0 as? UIButton)?.menu }.contains(where: containsAction)
    }
}
