import SpitiPluginKit
import SwiftUI
import UIKit
import XCTest
@testable import Spiti

@MainActor
final class CommandPipelineNativeUITests: XCTestCase {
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
                    canPipe: true,
                    onFocusSlot: { _, _ in },
                    onBindOutput: { _, _, _ in },
                    onBeginPipe: {}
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
            spec: LauncherPresetSpec(tab: .commands, pathScope: nil, query: "Open"),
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
        let command = BuiltInExecutableCommands.layoutSwitch
        let composition = LauncherPipelineComposition(
            canonicalCommandID: command.id,
            title: command.title,
            parameterSummary: command.parameterSummary,
            baseParameters: command.parameters,
            outputFields: command.outputFields,
            boundArguments: [:],
            activeParameterIndex: 0
        )
        let presentation = LauncherPresentationState(
            spec: LauncherPresetSpec(tab: .commands, pathScope: nil, query: ""),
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
            globalCommandsProvider: { [] },
            scopedCommandsProvider: { _ in [] },
            resolveCommandForTarget: { _ in nil },
            onDispatch: { _ in .dismissed },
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
            placement: PanePlacement(disposition: .splitRight),
            rootContainerWidth: 900,
            availableSize: window.bounds.size
        ))
        let indicator = try XCTUnwrap(renderIndicator())
        XCTAssertTrue(indicator.isAnimating)

        let selection = WorkspaceSidebarSelection.note(path: "destination.md")
        let resolved = controller.openOrReuseTargetPane(
            selection: selection, explicitTargetName: target, placement: PanePlacement(disposition: .currentPane),
            rootContainerWidth: 900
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

    func testSpec066NativeUIContractMountedHierarchies() throws {
        let store = try makeCommandPipelineTestStore()
        store.edit("projects/spiti/README.md", text: "# Spiti+\n")
        try store.reload()

        // 1. LauncherView + QuickOpenTextField + native bordered capsule override pill ("New Tab")
        let launcherState = LauncherPresentationState(
            spec: LauncherPresetSpec(tab: .paths, pathScope: nil, query: ""),
            defaultParameterOverrides: [.disposition: .string(OpenDisposition.newTab.wireValue)]
        )
        withMountedViews(makeLauncher(store: store, presentation: launcherState)) { views in
            XCTAssertTrue(views.contains { $0 is UICollectionView || $0 is UITableView },
                          "LauncherView must mount a native UICollectionView/UITableView")
            XCTAssertTrue(views.contains { $0 is UITextField },
                          "QuickOpenTextField must mount a native UITextField")
        }
        let emptyPillsHost = UIHostingController(rootView: LauncherDefaultParameterOverridePills(
            overrides: [:],
            onClear: { _ in }
        ))
        let populatedPillsHost = UIHostingController(rootView: LauncherDefaultParameterOverridePills(
            overrides: [.disposition: .string(OpenDisposition.newTab.wireValue)],
            onClear: { _ in }
        ))
        let emptySize = emptyPillsHost.sizeThatFits(in: CGSize(width: 400, height: 100))
        let populatedSize = populatedPillsHost.sizeThatFits(in: CGSize(width: 400, height: 100))
        XCTAssertEqual(emptySize.width, 0, accuracy: 0.5, "Empty override pills must occupy zero width")
        XCTAssertGreaterThan(populatedSize.width, 40, "Populated native bordered capsule pill must measure non-zero width")
        XCTAssertGreaterThan(populatedSize.height, 12, "Populated native bordered capsule pill must measure non-zero height")
        XCTAssertEqual(
            ParameterTypeRegistry.shared.displayTitle(for: .disposition, value: .string(OpenDisposition.newTab.wireValue)),
            "New Tab"
        )

        // 2. LauncherCommandOptionsListView 3-tier generic options (Target -> Split Right reveals Width -> New Tab prunes Width)
        var optionsSession = LauncherCommandOptionsSession(
            commandID: CommandID.newNote,
            title: "New Note",
            systemImage: "square.and.pencil",
            footerVerb: "create",
            baseTarget: .command(id: CommandID.newNote),
            parameters: BuiltInExecutableCommands.newNote.parameters,
            boundArguments: [:]
        )
        let beforeSplit = optionsSession.resolvedSchema
        var tentativeSplit = optionsSession.boundArguments
        tentativeSplit[CommandParameterID.disposition] = .string(OpenDisposition.splitRight.wireValue)
        let afterSplit = ParameterTypeRegistry.shared.resolveSchema(
            base: optionsSession.baseParameters,
            boundArguments: tentativeSplit,
            pluginDynamic: optionsSession.pluginDynamicGroups
        )
        optionsSession.boundArguments = ParameterTypeRegistry.shared.mutateBinding(
            bindings: optionsSession.boundArguments,
            set: .string(OpenDisposition.splitRight.wireValue),
            for: CommandParameterID.disposition,
            previousSchema: beforeSplit,
            nextSchema: afterSplit
        )
        XCTAssertTrue(
            optionsSession.resolvedSchema.parameters.contains(where: { $0.id == CommandParameterID.splitSize }),
            "Selecting Split Right must reveal dynamic split-size parameter"
        )
        let beforeTab = optionsSession.resolvedSchema
        var tentativeTab = optionsSession.boundArguments
        tentativeTab[CommandParameterID.disposition] = .string(OpenDisposition.newTab.wireValue)
        let afterTab = ParameterTypeRegistry.shared.resolveSchema(
            base: optionsSession.baseParameters,
            boundArguments: tentativeTab,
            pluginDynamic: optionsSession.pluginDynamicGroups
        )
        optionsSession.boundArguments = ParameterTypeRegistry.shared.mutateBinding(
            bindings: optionsSession.boundArguments,
            set: .string(OpenDisposition.newTab.wireValue),
            for: CommandParameterID.disposition,
            previousSchema: beforeTab,
            nextSchema: afterTab
        )
        XCTAssertFalse(
            optionsSession.resolvedSchema.parameters.contains(where: { $0.id == CommandParameterID.splitSize }),
            "Switching Target to New Tab must prune split-size parameter"
        )
        let optionRows = optionsSession.rows(query: "", catalog: store.commandCatalog, completions: [])
        withMountedViews(LauncherCommandOptionsListView(
            session: optionsSession,
            rows: optionRows,
            selectedRowID: optionRows.first?.id,
            isLoadingCompletions: false,
            onSelectRow: { _ in }
        )) { views in
            XCTAssertTrue(views.contains { $0 is UICollectionView || $0 is UITableView },
                          "LauncherCommandOptionsListView must mount a native UICollectionView/UITableView")
        }

        // 3. KanbanColumnsEditorSheet native Form + Picker (openTarget detail + compact) + KanbanBoardConfig filtering
        XCTAssertFalse(KanbanBoardConfig.openTargetCapabilities.supports(.externalApp))
        XCTAssertFalse(KanbanBoardConfig.openTargetCapabilities.supports(.splitLeft))
        XCTAssertFalse(KanbanBoardConfig.openTargetCapabilities.supports(.splitUp))
        XCTAssertTrue(KanbanBoardConfig.openTargetCapabilities.supports(.splitRight))
        withMountedViews(
            KanbanColumnsEditorSheet(store: store, config: .fizzyDefaults, initialSelection: .openTarget) { _ in },
            height: 840
        ) { views in
            XCTAssertTrue(views.contains { $0 is UICollectionView },
                          "KanbanColumnsEditorSheet must mount a native UICollectionView")
            XCTAssertTrue(views.contains { $0 is UICollectionViewListCell },
                          "KanbanColumnsEditorSheet must mount native UICollectionViewListCell rows")
        }

        // 4. PathPinnedCommandsSettingsView + PathPinnedCommandEditorSheet native Form + canonical persistence
        let sync = WorkspaceSyncCoordinator(store: store, sharingEnabled: false)
        withMountedViews(NavigationStack {
            PathPinnedCommandsSettingsView(
                store: store,
                sync: sync,
                target: SettingsPathTarget(scopePath: "/projects/spiti", isDirectory: true, displayTitle: "Spiti+")
            )
        }, height: 840) { views in
            XCTAssertTrue(views.contains { $0 is UICollectionView || $0 is UITableView },
                          "PathPinnedCommandsSettingsView must mount a native UICollectionView/UITableView")
        }
        let pin = PathPinnedCommand(
            id: UUID().uuidString,
            commandID: CommandID.openURI,
            arguments: [
                "uri": "/projects/spiti",
                CommandParameterID.disposition: OpenDisposition.splitRight.wireValue,
                CommandParameterID.splitSize: "33%",
            ],
            label: "Open Split",
            icon: nil,
            order: 0
        )
        withMountedViews(
            PathPinnedCommandEditorSheet(store: store, existingPin: pin, onSave: { _ in }, onDelete: nil),
            height: 840
        ) { views in
            XCTAssertTrue(views.contains { $0 is UICollectionView },
                          "PathPinnedCommandEditorSheet must mount a native UICollectionView backing Form")
            XCTAssertTrue(views.contains { $0 is UICollectionViewListCell },
                          "PathPinnedCommandEditorSheet must mount native UICollectionViewListCell rows")
            XCTAssertTrue(views.contains { $0 is UITextField },
                          "PathPinnedCommandEditorSheet must mount native UITextField controls")
        }
        let encoded = try JSONEncoder().encode(pin)
        let decoded = try JSONDecoder().decode(PathPinnedCommand.self, from: encoded)
        XCTAssertEqual(decoded.arguments[CommandParameterID.disposition], "split-right")
        XCTAssertEqual(decoded.arguments[CommandParameterID.splitSize], "33%")
    }
}
