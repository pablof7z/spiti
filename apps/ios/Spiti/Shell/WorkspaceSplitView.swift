import SpitiExtensionPoints
import SwiftUI
import SpitiCore

struct WorkspaceSplitView: View {
    let store: WorkspaceStore
    let sync: WorkspaceSyncCoordinator
    let joinedGroups: [JoinedGroupEntry]
    let activeGroupLocation: WorkspaceLocation
    @Binding var selection: WorkspaceSidebarSelection?
    @Binding var detailNavPath: [WorkspaceDestination]
    @Binding var pendingAutoFocusPath: String?
    @Binding var searchQuery: String
    @Binding var searchSelectedTags: Set<String>
    @Binding var pendingSearchFocus: Bool
    let onShowSettings: () -> Void
    let onShowSearch: (String?, Bool) -> Void
    var onOpenLauncher: (() -> Void)? = nil
    let onOpenEntry: (String) -> Void
    let onCreateNote: (String) -> Void
    var onCreateContact: ((String) -> Void)? = nil
    var onCreateView: ((String) -> Void)? = nil
    var onRunPinnedCommand: ((ResolvedPinnedCommand, String?, UUID?) -> Void)? = nil
    let onSelectHistoryTarget: (WorkspaceSidebarSelection) -> Void
    let canGoBack: Bool
    let canGoForward: Bool
    let onGoBack: () -> Void
    let onGoForward: () -> Void
    var layoutController: WorkspaceLayoutController? = nil
    var onPaneFramesChange: (([UUID: CGRect]) -> Void)? = nil
    var onSplitContainerSizeChange: ((CGSize) -> Void)? = nil
    var showsSidebar: Bool = true
    var windowSceneID: String? = nil
    var iosPluginPaneID: UUID = UUID()
    var onOpenInNewWindow: ((WorkspaceSidebarSelection, Bool) -> Void)? = nil
    var activeLayoutID: WorkspaceLayoutID = .default
    var onSelectLayout: ((WorkspaceLayoutID) -> Void)? = nil
    var onDeleteLayout: ((WorkspaceLayoutID) -> Void)? = nil
    var onOpenFolderInNewLayout: ((String) -> Void)? = nil

    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.openURL) private var openURL
    @State private var columnVisibility: NavigationSplitViewVisibility = .all
    @State private var propertiesInspector = WorkspacePropertiesInspectorController()
    @State private var hoverPreviewController = NavigationHoverPreviewController()
    @State private var expandedNodeIDs: Set<String> = []
    @State private var hoistState = WorkspaceSidebarHoistState()
    @State private var pendingSidebarNavigationTarget: WorkspaceSidebarSelection?
    @State private var toolbarActions = WorkspaceSplitToolbarActionsBox()
    #if targetEnvironment(macCatalyst)
    @State private var macSplitContainerSize: CGSize = .zero
    @State private var macPaneFramesByTab: [UUID: [UUID: CGRect]] = [:]
    #endif

    private var resolvedActiveLayoutID: WorkspaceLayoutID {
        layoutController?.activeLayoutID ?? activeLayoutID
    }

    private var activeLayoutDefinition: WorkspaceLayoutDefinition {
        store.layout(id: resolvedActiveLayoutID)
    }

    private var activeLayoutScope: WorkspaceLayoutScope {
        activeLayoutDefinition.scope
    }

    var body: some View {
        let _ = store.revisionTick
        let tree = store.sidebarTree
        let _ = {
            toolbarActions.onShowSettings = onShowSettings
            toolbarActions.onGoBack = onGoBack
            toolbarActions.onGoForward = onGoForward
            toolbarActions.onToggleSidebar = {
                withAnimation(.easeInOut(duration: 0.2)) {
                    columnVisibility = (columnVisibility == .detailOnly) ? .all : .detailOnly
                }
            }
        }()

        Group {
            if showsSidebar {
                NavigationSplitView(columnVisibility: $columnVisibility) {
                    WorkspaceSplitSidebarColumn(
                        store: store,
                        sync: sync,
                        tree: tree,
                        resolvedGroupTitle: resolvedGroupTitle,
                        resolvedActiveLayoutID: resolvedActiveLayoutID,
                        activeLayoutDefinition: activeLayoutDefinition,
                        selection: $selection,
                        expandedNodeIDs: $expandedNodeIDs,
                        hoistState: $hoistState,
                        pendingSidebarNavigationTarget: $pendingSidebarNavigationTarget,
                        toolbarActions: toolbarActions,
                        layoutController: layoutController,
                        onOpenEntry: onOpenEntry,
                        onCreateNote: onCreateNote,
                        onCreateContact: onCreateContact,
                        onCreateView: onCreateView,
                        onRunPinnedCommand: onRunPinnedCommand,
                        onSelectHistoryTarget: onSelectHistoryTarget,
                        onSelectLayout: onSelectLayout,
                        onDeleteLayout: onDeleteLayout,
                        onOpenFolderInNewLayout: onOpenFolderInNewLayout,
                        onExpandAncestors: expandAncestorsIfNeeded,
                        onOpenWithDisposition: {
                            #if targetEnvironment(macCatalyst)
                            guard let controller = layoutController else { return nil }
                            return { target, disposition in
                                MacSplitPaneNavigation.openSelection(
                                    target,
                                    disposition: disposition,
                                    sourcePaneID: nil,
                                    controller: controller,
                                    containerSize: macSplitContainerSize,
                                    openURL: openURL,
                                    onOpenInNewWindow: onOpenInNewWindow
                                )
                            }
                            #else
                            return nil
                            #endif
                        }()
                    )
                    .navigationSplitViewColumnWidth(
                        min: typeSize.isAccessibilitySize ? 280 : 220,
                        ideal: typeSize.isAccessibilitySize ? 320 : 260,
                        max: 400
                    )
                } detail: {
                    splitDetailContent
                        #if targetEnvironment(macCatalyst)
                        .navigationHoverPreviewHost(controller: hoverPreviewController, containerSize: macSplitContainerSize)
                        #endif
                        .inspector(isPresented: inspectorPresentedBinding()) {
                            propertiesInspectorContent
                        }
                }
                .navigationSplitViewStyle(.balanced)
            } else {
                splitDetailContent
                    #if targetEnvironment(macCatalyst)
                    .navigationHoverPreviewHost(controller: hoverPreviewController, containerSize: macSplitContainerSize)
                    #endif
            }
        }
        .environment(propertiesInspector)
        .environment(\.navigationHoverPreview, hoverPreviewController)
        .onChange(of: selection) { _, newValue in
            #if targetEnvironment(macCatalyst)
            hoverPreviewController.clear()
            #endif
            detailNavPath = []
            if showsSidebar {
                let handledBySidebar = pendingSidebarNavigationTarget == newValue
                pendingSidebarNavigationTarget = nil
                if !handledBySidebar && activeLayoutScope.isFullVault {
                    hoistState.applyNavigation(
                        selection: newValue,
                        origin: .detailNavigation,
                        tree: tree
                    )
                }
                expandAncestorsIfNeeded(for: newValue, in: tree)
            }
        }
        .onChange(of: store.revisionTick) { _, _ in
            if showsSidebar {
                hoistState.reconcile(
                    tree: tree,
                    currentSelectionNotePath: selection?.activeNotePath
                )
                expandAncestorsIfNeeded(for: selection, in: tree)
            }
        }
        .onAppear {
            if showsSidebar {
                hoistState.applyNavigation(
                    selection: selection,
                    origin: .sidebar,
                    tree: tree
                )
                expandAncestorsIfNeeded(for: selection, in: tree)
            }
        }
        #if targetEnvironment(macCatalyst)
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
            hoverPreviewController.clear()
        }
        .onChange(of: layoutController?.activeTabID) { _, newTabID in
            hoverPreviewController.clear()
            if let controller = layoutController {
                let validIDs = Set(controller.tabs.map(\.id))
                macPaneFramesByTab = macPaneFramesByTab.filter { validIDs.contains($0.key) }
                if let newTabID {
                    onPaneFramesChange?(macPaneFramesByTab[newTabID] ?? [:])
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .spitiToggleSidebar)) { notification in
            guard showsSidebar else { return }
            if let targetSceneID = notification.object as? String,
               let windowSceneID,
               targetSceneID != windowSceneID {
                return
            }
            toggleMacSidebar()
        }
        #endif
        .onChange(of: store.groupID) { _, _ in
            hoistState.reset()
            if showsSidebar {
                hoistState.applyNavigation(
                    selection: selection,
                    origin: .sidebar,
                    tree: store.sidebarTree
                )
            }
        }
        .onChange(of: expandedNodeIDs) { _, updated in
            for id in updated {
                if let virtualPath = WorkspaceSidebarNode.pluginVirtualPath(forNodeID: id) {
                    store.pluginHost.loadVirtualChildrenIfNeeded(for: virtualPath)
                }
            }
        }
    }

    private func inspectorPresentedBinding(isActive: Bool = true) -> Binding<Bool> {
        Binding<Bool>(
            get: { isActive && propertiesInspector.canPresent && propertiesInspector.isPresented },
            set: { newValue in
                guard isActive else { return }
                propertiesInspector.setPresented(newValue)
            }
        )
    }

    @ViewBuilder
    private var propertiesInspectorContent: some View {
        if let target = propertiesInspector.activeTarget {
            let logicalPath = store.pathCatalog.logicalPath(forStorage: target.path)
            InspectorTabHostView(
                store: store,
                logicalPath: logicalPath,
                storagePath: target.path,
                source: target.source,
                isContact: target.isContact,
                allowsArchiving: target.allowsArchiving,
                pageIcon: target.pageIcon,
                pageIconImage: target.pageIconImage,
                isSheetPresentation: false,
                selectedTabID: Binding(
                    get: { propertiesInspector.selectedTabID },
                    set: { propertiesInspector.selectedTabID = $0 }
                ),
                onSaveIcon: target.onSaveIcon,
                onChange: target.onChange,
                onDismiss: {
                    propertiesInspector.setPresented(false)
                }
            )
            .inspectorColumnWidth(
                min: typeSize.isAccessibilitySize ? 280 : 250,
                ideal: typeSize.isAccessibilitySize ? 330 : 300,
                max: 420
            )
        }
    }

    @ViewBuilder
    private var splitDetailContent: some View {
        #if targetEnvironment(macCatalyst)
        if let layoutController {
            MacWorkspaceDetailObserver(controller: layoutController) { observedController in
                MacSplitDetailContainerView(
                    controller: observedController,
                    store: store,
                    sync: sync,
                    showsSidebar: showsSidebar,
                    columnVisibility: columnVisibility,
                    hoistState: hoistState,
                    resolvedGroupTitle: resolvedGroupTitle,
                    activeLayoutScope: activeLayoutScope,
                    activeLayoutDefinition: activeLayoutDefinition,
                    contactsViewPath: contactsViewPath,
                    selection: $selection,
                    pendingAutoFocusPath: $pendingAutoFocusPath,
                    searchQuery: $searchQuery,
                    searchSelectedTags: $searchSelectedTags,
                    pendingSearchFocus: $pendingSearchFocus,
                    macSplitContainerSize: $macSplitContainerSize,
                    macPaneFramesByTab: $macPaneFramesByTab,
                    macPaneNavBoxes: macPaneNavBoxes,
                    toolbarActions: toolbarActions,
                    canGoBack: canGoBack,
                    canGoForward: canGoForward,
                    onShowSettings: onShowSettings,
                    onShowSearch: onShowSearch,
                    onRunPinnedCommand: onRunPinnedCommand,
                    onPaneFramesChange: onPaneFramesChange,
                    onSplitContainerSizeChange: onSplitContainerSizeChange,
                    onOpenInNewWindow: onOpenInNewWindow,
                    singlePaneContent: { leadingToolbar in
                        detailPane(leadingToolbar: leadingToolbar)
                    }
                )
            }
        } else {
            detailPane(leadingToolbar: macBreadcrumbView(for: rootBreadcrumbDestination))
        }
        #else
        detailPane
        #endif
    }

    private var resolvedGroupTitle: String {
        let trimmed = store.groupName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !trimmed.isEmpty { return trimmed }
        if let active = joinedGroups.first(where: { $0.location == activeGroupLocation }) {
            let name = active.name.trimmingCharacters(in: .whitespacesAndNewlines)
            if !name.isEmpty { return name }
        }
        if let folderName = store.folder?.url.lastPathComponent, !folderName.isEmpty {
            return folderName
        }
        return "Spiti+"
    }

    #if targetEnvironment(macCatalyst)
    private var macMaxBreadcrumbWidth: CGFloat {
        let containerWidth = macSplitContainerSize.width > 0 ? macSplitContainerSize.width : (showsSidebar ? 900 : 760)
        return max(showsSidebar ? 240 : 160, containerWidth - (showsSidebar ? 260 : 280))
    }

    private var rootBreadcrumbDestination: WorkspaceDestination? {
        MacBreadcrumbBar.destination(for: selection ?? (store.defaultSelection))
    }

    private func macBreadcrumbView(for destination: WorkspaceDestination?) -> EquatableToolbarContent? {
        guard let destination,
              let crumbs = MacBreadcrumbBar.build(
                  for: destination,
                  store: store,
                  showsSidebar: showsSidebar,
                  hoistState: hoistState,
                  layoutScope: activeLayoutScope,
                  resolvedGroupTitle: resolvedGroupTitle,
                  contactsViewPath: contactsViewPath,
                  onOpenParent: { target, disposition in
                      if disposition != .currentPane, let layoutController {
                          switch target {
                          case .note(let parentPath):
                              MacSplitPaneNavigation.openResolvedNote(
                                  WorkspaceResolvedNoteTarget(path: parentPath),
                                  disposition: disposition,
                                  sourcePaneID: nil,
                                  controller: layoutController,
                                  containerSize: macSplitContainerSize,
                                  openURL: openURL,
                                  onOpenInNewWindow: onOpenInNewWindow
                              )
                              return
                          case .contactsRoot:
                              if let contactsViewPath {
                                  MacSplitPaneNavigation.openResolvedNote(
                                      WorkspaceResolvedNoteTarget(path: contactsViewPath),
                                      disposition: disposition,
                                      sourcePaneID: nil,
                                      controller: layoutController,
                                      containerSize: macSplitContainerSize,
                                      openURL: openURL,
                                      onOpenInNewWindow: onOpenInNewWindow
                                  )
                                  return
                              }
                          }
                      }
                      detailNavPath = []
                      handleJumpToHierarchy(target)
                  },
                  onOpenPath: { path, disposition in
                      if disposition != .currentPane, let layoutController {
                          MacSplitPaneNavigation.openResolvedNote(
                              WorkspaceResolvedNoteTarget(path: path),
                              disposition: disposition,
                              sourcePaneID: nil,
                              controller: layoutController,
                              containerSize: macSplitContainerSize,
                              openURL: openURL,
                              onOpenInNewWindow: onOpenInNewWindow
                          )
                          return
                      }
                      onOpenEntry(path)
                  }
              )
        else {
            return nil
        }
        return MacBreadcrumbBar.toolbarContent(
            crumbs,
            paneID: nil,
            targetIdentity: MacBreadcrumbBar.targetIdentity(for: destination, showsSidebar: showsSidebar, hoistState: hoistState, layoutScope: activeLayoutScope),
            maxWidth: macMaxBreadcrumbWidth,
            assetRevisionTick: store.assetRevisionTick
        )
    }
    #endif

    #if targetEnvironment(macCatalyst)
    @ViewBuilder
    private func detailPane(leadingToolbar: EquatableToolbarContent? = nil) -> some View {
        detailPaneNavigationStack {
            detailRootContent
                .modifier(
                    MacDetailLeadingToolbarModifier(
                        showsSidebarToggle: showsSidebar && columnVisibility == .detailOnly,
                        canGoBack: canGoBack,
                        canGoForward: canGoForward,
                        showsLeadingSpacer: canGoBack || canGoForward,
                        leadingToolbar: leadingToolbar,
                        actions: toolbarActions
                    )
                )
        }
    }
    #else
    @ViewBuilder
    private var detailPane: some View {
        detailPaneNavigationStack {
            detailRootContent
        }
    }
    #endif

    @State private var detailPaneNavBox = PluginNavigationBox()
    #if targetEnvironment(macCatalyst)
    @State private var macPaneNavBoxes = PluginNavigationPaneBoxRegistry()
    #endif

    private func configuredDetailPaneNavigationBox() -> PluginNavigationBox {
        #if targetEnvironment(macCatalyst)
        if let controller = layoutController {
            return MacSplitPaneNavigation.configuredNavigationBox(
                for: controller.activePaneID,
                controller: controller,
                registry: macPaneNavBoxes,
                store: store,
                containerSize: macSplitContainerSize,
                openURL: openURL,
                onOpenInNewWindow: onOpenInNewWindow,
                onSelectionSync: { selection = $0 }
            )
        }
        #endif
        detailPaneNavBox.onOpenPath = { logicalPath, _ in
            switch store.resolveTarget(forLogicalPath: logicalPath) {
            case .root:
                if let startPath = store.resolvedStartPageStoragePath {
                    onSelectHistoryTarget(.note(path: startPath))
                }
            case .virtualPlugin(let path):
                onSelectHistoryTarget(.note(path: path))
            case .note(let storagePath, _):
                onSelectHistoryTarget(.note(path: storagePath))
            case .folder, .missing, .storageCollision, .invalidPath:
                break
            }
        }
        detailPaneNavBox.onOpenURL = { url in
            WorkspaceNavigator.openExternalURL(
                url,
                surface: .note,
                pluginHost: store.pluginHost,
                pluginNavigation: detailPaneNavBox,
                openURL: openURL
            )
        }
        detailPaneNavBox.onOpenPluginTarget = { target, _, _ in
            onSelectHistoryTarget(.pluginPane(target.descriptor))
            return nil
        }
        return detailPaneNavBox
    }

    @ViewBuilder
    private func detailPaneNavigationStack<Root: View>(
        @ViewBuilder root: () -> Root
    ) -> some View {
        let paneNavBox = configuredDetailPaneNavigationBox()
        NavigationStack(path: $detailNavPath) {
            if showsSidebar {
                root()
                    .navigationDestination(for: WorkspaceDestination.self) { destination in
                        detailDestinationRouter(for: destination)
                    }
            } else {
                root()
                    .inspector(isPresented: inspectorPresentedBinding(isActive: detailNavPath.isEmpty)) {
                        propertiesInspectorContent
                    }
                    .navigationDestination(for: WorkspaceDestination.self) { destination in
                        detailDestinationRouter(for: destination)
                            .inspector(isPresented: inspectorPresentedBinding(isActive: detailNavPath.last == destination)) {
                                propertiesInspectorContent
                            }
                    }
            }
        }
        .environment(\.extensionNavigation, paneNavBox)
        .environment(\.workspaceRunPinnedCommand, onRunPinnedCommand.map { handler in
            { resolved, notePath in handler(resolved, notePath, nil) }
        })
        .environment(\.workspaceConsumeAutoFocus, { path in
            if pendingAutoFocusPath?.caseInsensitiveCompare(path) == .orderedSame {
                pendingAutoFocusPath = nil
            }
            if let controller = layoutController,
               controller.activePane.pendingAutoFocusPath?.caseInsensitiveCompare(path) == .orderedSame {
                controller.updatePane(id: controller.activePaneID) { $0.pendingAutoFocusPath = nil }
            }
        })
    }

    @ViewBuilder
    private var detailRootContent: some View {
        let effectiveSelection = selection ?? (store.defaultSelection)
        WorkspaceSelectionContentView(
            surface: .singleDetailPane,
            selection: effectiveSelection,
            store: store,
            sync: sync,
            searchQuery: $searchQuery,
            searchSelectedTags: $searchSelectedTags,
            pendingSearchFocus: $pendingSearchFocus,
            layoutScope: activeLayoutScope,
            layoutName: activeLayoutDefinition.name,
            autoFocusPath: pendingAutoFocusPath,
            iosPluginPaneID: iosPluginPaneID,
            canGoBackPaneHistory: canGoBack,
            canGoForwardPaneHistory: canGoForward,
            onGoBackPaneHistory: onGoBack,
            onGoForwardPaneHistory: onGoForward,
            macPluginPaneView: {
                #if targetEnvironment(macCatalyst)
                guard let controller = layoutController else { return nil }
                let hover = hoverPreviewController
                return { descriptor in
                    AnyView(
                        MacSplitPaneNavigation.pluginPaneContent(
                            store: store,
                            pane: controller.activePane,
                            descriptor: descriptor,
                            isMultiPane: false,
                            isActive: true,
                            controller: controller,
                            hoverPreview: hover
                        )
                    )
                }
                #else
                return nil
                #endif
            }(),
            onNavigate: handleDocumentNavigate,
            onNavigateBack: onGoBack,
            onJumpToHierarchy: handleJumpToHierarchy,
            onOpenTagSearch: { tag in onShowSearch(tag, false) },
            onDraftCommitted: { createdPath in
                pendingAutoFocusPath = createdPath
                onSelectHistoryTarget(.note(path: createdPath))
            },
            onOpenPluginSettings: onShowSettings,
            onSelectSearchPath: handleEntryOpen,
            onViewCreated: { created in
                onSelectHistoryTarget(.note(path: created.id))
            },
            onRegisterFlush: layoutController.map { controller in
                let paneID = controller.activePaneID
                return { token, handler in
                    controller.registerFlushHandler(for: paneID, token: token, handler: handler)
                }
            },
            onUnregisterFlush: layoutController.map { controller in
                let paneID = controller.activePaneID
                return { token in
                    controller.unregisterFlushHandler(for: paneID, token: token)
                }
            },
            shouldKeepPresenceOpen: layoutController.map { controller in
                { path in
                    controller.activeSelection.activeNotePath?.caseInsensitiveCompare(path) == .orderedSame
                }
            },
            onOpenInSplit: layoutController.map { controller in
                { targetPath, autoFocus in
                    let target: WorkspaceSidebarSelection = .note(path: targetPath)
                    #if targetEnvironment(macCatalyst)
                    WorkspaceNavigator.execute(
                        selection: target,
                        autoFocus: autoFocus,
                        disposition: .splitRight,
                        sourcePaneID: controller.activePaneID,
                        controller: controller,
                        availableSize: macSplitContainerSize,
                        openExternalURL: { openURL($0) },
                        openInNewWindow: onOpenInNewWindow
                    )
                    #else
                    let paneID = controller.activePaneID
                    if !controller.splitPane(
                        id: paneID,
                        axis: .vertical,
                        opening: target,
                        autoFocus: autoFocus,
                        availableSize: nil
                    ) {
                        controller.updatePane(id: paneID) {
                            $0.pendingAutoFocusPath = autoFocus ? targetPath : nil
                        }
                        controller.navigatePane(id: paneID, to: target)
                    }
                    #endif
                }
            },
            onRunPinnedCommand: onRunPinnedCommand.map { handler in
                { resolved, notePath in handler(resolved, notePath, nil) }
            }
        )
    }

    @ViewBuilder
    private func detailDestinationRouter(for destination: WorkspaceDestination) -> some View {
        #if targetEnvironment(macCatalyst)
        let showsDestinationBackButton = false
        let popActions: WorkspaceSplitToolbarActionsBox = {
            let box = WorkspaceSplitToolbarActionsBox()
            box.onShowSettings = onShowSettings
            box.onGoBack = {
                if !detailNavPath.isEmpty { detailNavPath.removeLast() }
            }
            box.onToggleSidebar = toolbarActions.onToggleSidebar
            return box
        }()
        #else
        let showsDestinationBackButton = true
        #endif
        WorkspaceDestinationRouter(
            destination: destination,
            store: store,
            sync: sync,
            onNavigate: handleDocumentNavigate,
            onNavigateBack: {
                if !detailNavPath.isEmpty { detailNavPath.removeLast() }
            },
            onJumpToHierarchy: handleJumpToHierarchy,
            onOpenTagSearch: { tag in onShowSearch(tag, false) },
            onOpenPluginSettings: onShowSettings,
            showsBackButton: showsDestinationBackButton
        )
        #if targetEnvironment(macCatalyst)
        .modifier(
            MacDetailLeadingToolbarModifier(
                showsSidebarToggle: showsSidebar && columnVisibility == .detailOnly,
                canGoBack: true,
                canGoForward: false,
                showsLeadingSpacer: true,
                leadingToolbar: macBreadcrumbView(for: destination),
                actions: popActions
            )
        )
        #endif
    }

    private var contactsViewPath: String? {
        store.allViews.first(where: { $0.viewAs == .contacts })?.id
    }

    private func handleJumpToHierarchy(_ target: WorkspaceHierarchyTarget) {
        switch target {
        case .note(let path):
            onOpenEntry(path)
        case .contactsRoot:
            if let contactsViewPath {
                onSelectHistoryTarget(.note(path: contactsViewPath))
            }
        }
    }

    private func handleDocumentNavigate(_ destination: WorkspaceDestination) {
        switch destination {
        case .file(let path, _, .some(let draft)):
            pendingAutoFocusPath = path
            onSelectHistoryTarget(.pendingSubNote(path: path, draft: draft))
        case .file(let path, let autoFocus, nil):
            pendingAutoFocusPath = autoFocus ? path : nil
            onSelectHistoryTarget(.note(path: path))
        case .newDraft(let draft):
            onSelectHistoryTarget(.newDraft(draft))
        case .search:
            onShowSearch(nil, true)
        case .pluginPane(_, let descriptor):
            onSelectHistoryTarget(.pluginPane(descriptor))
        }
    }

    private func expandAncestorsIfNeeded(for current: WorkspaceSidebarSelection?, in tree: [WorkspaceSidebarNode]) {
        guard case .note(let path) = current else { return }
        let ancestors = WorkspaceSidebarTree.ancestorIDs(forNotePath: path, in: tree)
        if !ancestors.isSubset(of: expandedNodeIDs) {
            expandedNodeIDs.formUnion(ancestors)
        }
    }

    private func handleEntryOpen(_ path: String) {
        onOpenEntry(path)
    }

    #if targetEnvironment(macCatalyst)
    private func toggleMacSidebar() {
        let shouldShow = columnVisibility == .detailOnly
        withAnimation {
            columnVisibility = shouldShow ? .all : .detailOnly
        }
        if let splitVC = Self.findActiveSplitViewController() {
            if shouldShow {
                splitVC.show(.primary)
            } else {
                splitVC.hide(.primary)
            }
        }
    }

    private static func findActiveSplitViewController() -> UISplitViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let activeScene = scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first
        let keyWindow = activeScene?.windows.first(where: \.isKeyWindow) ?? activeScene?.windows.first
        guard let root = keyWindow?.rootViewController else { return nil }
        return findSplitViewController(in: root)
    }

    private static func findSplitViewController(in controller: UIViewController) -> UISplitViewController? {
        if let split = controller as? UISplitViewController {
            return split
        }
        for child in controller.children {
            if let found = findSplitViewController(in: child) {
                return found
            }
        }
        if let presented = controller.presentedViewController,
           let found = findSplitViewController(in: presented) {
            return found
        }
        return nil
    }
    #endif
}
