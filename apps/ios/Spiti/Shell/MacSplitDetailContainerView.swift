#if targetEnvironment(macCatalyst)
import SpitiExtensionPoints
import SwiftUI
import SpitiCore

@MainActor
enum MacSplitPaneNavigation {
    static func openWebLink(
        url: URL,
        disposition: Disposition,
        sourcePaneID: UUID?,
        store: WorkspaceStore,
        layoutController: WorkspaceLayoutController?,
        containerSize: CGSize,
        openURL: OpenURLAction,
        onOpenInNewWindow: ((WorkspaceSidebarSelection, Bool) -> Void)?
    ) {
        guard let validURL = WorkspacePath.webURL(from: url.absoluteString) else { return }
        guard let layoutController,
              disposition != .externalApp,
              case .pane(let descriptor, _, _, _, _) = store.pluginHost.resolvePluginURL(validURL) else {
            openURL(validURL)
            return
        }
        WorkspaceNavigator.execute(
            selection: .pluginPane(descriptor),
            disposition: disposition,
            sourcePaneID: sourcePaneID,
            controller: layoutController,
            availableSize: containerSize,
            openExternalURL: { openURL($0) },
            openInNewWindow: onOpenInNewWindow
        )
    }

    static func openSelection(
        _ selection: WorkspaceSidebarSelection,
        disposition: Disposition,
        sourcePaneID: UUID?,
        controller: WorkspaceLayoutController,
        containerSize: CGSize,
        openURL: OpenURLAction,
        onOpenInNewWindow: ((WorkspaceSidebarSelection, Bool) -> Void)?
    ) {
        WorkspaceNavigator.execute(
            selection: selection,
            disposition: disposition,
            sourcePaneID: sourcePaneID,
            controller: controller,
            availableSize: containerSize,
            openExternalURL: { openURL($0) },
            openInNewWindow: onOpenInNewWindow
        )
    }

    static func openResolvedNote(
        _ target: WorkspaceResolvedNoteTarget,
        disposition: Disposition,
        sourcePaneID: UUID?,
        controller: WorkspaceLayoutController,
        containerSize: CGSize,
        openURL: OpenURLAction,
        onOpenInNewWindow: ((WorkspaceSidebarSelection, Bool) -> Void)?
    ) {
        openSelection(
            target.selection,
            disposition: disposition,
            sourcePaneID: sourcePaneID,
            controller: controller,
            containerSize: containerSize,
            openURL: openURL,
            onOpenInNewWindow: onOpenInNewWindow
        )
    }

    static func configuredNavigationBox(
        for paneID: UUID,
        controller: WorkspaceLayoutController,
        registry: PluginNavigationPaneBoxRegistry,
        store: WorkspaceStore,
        containerSize: CGSize,
        openURL: OpenURLAction,
        onOpenInNewWindow: ((WorkspaceSidebarSelection, Bool) -> Void)?,
        onSelectionSync: @escaping (WorkspaceSidebarSelection) -> Void
    ) -> PluginNavigationBox {
        let activePaneIDs = Set(controller.tabs.flatMap { $0.root.allLeaves.map(\.id) })
        registry.prune(keeping: activePaneIDs.union([paneID]))
        let box = registry.box(for: paneID)
        box.onOpenPath = { logicalPath, disposition in
            let target: WorkspaceSidebarSelection
            switch store.resolveTarget(forLogicalPath: logicalPath) {
            case .root:
                target = store.defaultSelection
            case .virtualPlugin(let path):
                target = .note(path: path)
            case .note(let storagePath, _):
                target = .note(path: storagePath)
            case .folder, .missing, .storageCollision, .invalidPath:
                return
            }
            let modifiers = disposition == nil ? MacKeyModifiers.consumeCurrent() : []
            let resolvedDisposition = WorkspaceNavigationPolicy.resolve(
                selection: target,
                surface: .note,
                modifiers: modifiers,
                modifierMap: KeymapStore.shared.navigationModifiers,
                explicitDisposition: disposition
            )
            WorkspaceNavigator.execute(
                selection: target,
                disposition: resolvedDisposition,
                sourcePaneID: paneID,
                controller: controller,
                availableSize: containerSize.width > 0 ? containerSize : nil,
                openExternalURL: { openURL($0) },
                openInNewWindow: onOpenInNewWindow
            )
            onSelectionSync(controller.activeSelection)
        }
        box.onOpenURL = { url in
            WorkspaceNavigator.openExternalURL(
                url,
                surface: .note,
                pluginHost: store.pluginHost,
                pluginNavigation: box,
                openURL: openURL
            )
        }
        box.onOpenSystemURL = { url in
            openURL(url)
        }
        box.onOpenPluginTarget = { target, disposition, revealIfOpen in
            let result = WorkspaceNavigator.openPluginTarget(
                target,
                disposition: disposition,
                revealIfOpen: revealIfOpen,
                surface: .note,
                sourcePaneID: paneID,
                controller: controller,
                availableSize: containerSize.width > 0 ? containerSize : nil,
                openExternalURL: { openURL($0) },
                openInNewWindow: onOpenInNewWindow
            )
            onSelectionSync(controller.activeSelection)
            return result.paneID.flatMap { controller.paneHandle(for: $0) }
        }
        return box
    }

    static func openLink(
        target: String,
        disposition: Disposition,
        fromPath: String,
        sourcePaneID: UUID?,
        controller: WorkspaceLayoutController,
        registry: PluginNavigationPaneBoxRegistry,
        store: WorkspaceStore,
        containerSize: CGSize,
        openURL: OpenURLAction,
        onOpenInNewWindow: ((WorkspaceSidebarSelection, Bool) -> Void)?,
        onSelectionSync: @escaping (WorkspaceSidebarSelection) -> Void
    ) {
        let navBox = configuredNavigationBox(
            for: sourcePaneID ?? controller.activePaneID,
            controller: controller,
            registry: registry,
            store: store,
            containerSize: containerSize,
            openURL: openURL,
            onOpenInNewWindow: onOpenInNewWindow,
            onSelectionSync: onSelectionSync
        )
        WorkspaceNavigator.openWorkspaceLink(
            target,
            from: fromPath,
            store: store,
            surface: .note,
            disposition: disposition,
            pluginNavigation: navBox,
            openURL: openURL,
            onOpenNote: { resolved, resolvedDisposition in
                openResolvedNote(
                    WorkspaceResolvedNoteTarget(path: resolved),
                    disposition: resolvedDisposition,
                    sourcePaneID: sourcePaneID,
                    controller: controller,
                    containerSize: containerSize,
                    openURL: openURL,
                    onOpenInNewWindow: onOpenInNewWindow
                )
            }
        )
    }

    @ViewBuilder
    static func pluginPaneContent(
        store: WorkspaceStore,
        pane: WorkspacePaneState,
        descriptor: PaneDescriptor,
        isMultiPane: Bool,
        isActive: Bool,
        controller: WorkspaceLayoutController,
        hoverPreview: NavigationHoverPreviewController?
    ) -> some View {
        let hoverID = "pane-hover-\(pane.id.uuidString)"
        if let view = store.pluginHost.makePaneView(
            paneID: pane.id,
            descriptor: descriptor,
            isActive: isActive,
            isMultiPane: isMultiPane,
            canGoBack: pane.canGoBack,
            canGoForward: pane.canGoForward,
            goBack: { _ = controller.goBack(inPane: pane.id) },
            goForward: { _ = controller.goForward(inPane: pane.id) },
            focus: { controller.focusPane(id: pane.id) },
            onHoverURL: { rawURL in
                guard let rawURL, let url = URL(string: rawURL) else {
                    hoverPreview?.endHover(id: hoverID)
                    return
                }
                if WorkspacePath.webURL(from: rawURL) != nil {
                    hoverPreview?.beginHover(
                        .webURL(id: hoverID, url: url, surface: .webPane, visibility: .always)
                    )
                } else {
                    hoverPreview?.beginHover(
                        .externalURL(id: hoverID, url: url, surface: .webPane, visibility: .always)
                    )
                }
            }
        ) {
            view
        } else {
            UnavailablePluginView(
                pluginID: descriptor.kind,
                logicalPath: descriptor.title
            )
        }
    }
}

struct MacSplitDetailContainerView<SinglePaneContent: View>: View {
    @ObservedObject var controller: WorkspaceLayoutController
    let store: WorkspaceStore
    let sync: WorkspaceSyncCoordinator
    let showsSidebar: Bool
    let columnVisibility: NavigationSplitViewVisibility
    let hoistState: WorkspaceSidebarHoistState
    let resolvedGroupTitle: String
    let activeLayoutScope: WorkspaceLayoutScope
    let activeLayoutDefinition: WorkspaceLayoutDefinition
    let contactsViewPath: String?
    @Binding var selection: WorkspaceSidebarSelection?
    @Binding var pendingAutoFocusPath: String?
    @Binding var searchQuery: String
    @Binding var searchSelectedTags: Set<String>
    @Binding var pendingSearchFocus: Bool
    @Binding var macSplitContainerSize: CGSize
    @Binding var macPaneFramesByTab: [UUID: [UUID: CGRect]]
    let macPaneNavBoxes: PluginNavigationPaneBoxRegistry
    let toolbarActions: WorkspaceSplitToolbarActionsBox
    let canGoBack: Bool
    let canGoForward: Bool
    let onShowSettings: () -> Void
    let onShowSearch: (String?, Bool) -> Void
    let onRunPinnedCommand: ((ResolvedPinnedCommand, String?, UUID?) -> Void)?
    let onPaneFramesChange: (([UUID: CGRect]) -> Void)?
    let onSplitContainerSizeChange: ((CGSize) -> Void)?
    let onOpenInNewWindow: ((WorkspaceSidebarSelection, Bool) -> Void)?
    let singlePaneContent: (EquatableToolbarContent?) -> SinglePaneContent

    @Environment(\.openURL) private var openURL
    @Environment(\.navigationHoverPreview) private var hoverPreview

    private var maxBreadcrumbWidth: CGFloat {
        let containerWidth = macSplitContainerSize.width > 0 ? macSplitContainerSize.width : (showsSidebar ? 900 : 760)
        return max(showsSidebar ? 240 : 160, containerWidth - (showsSidebar ? 260 : 280))
    }

    var body: some View {
        let activePane = controller.activePane
        let activeLeadingToolbar = macLeadingToolbarView(for: activePane, maxWidth: maxBreadcrumbWidth)

        Group {
            if controller.isSingleTabSinglePane {
                singlePaneContent(activeLeadingToolbar)
                    .environment(\.workspaceOpenLinkInSplit) { target, disposition in
                        let fromPath = selection?.activeNotePath ?? (store.resolvedStartPageStoragePath ?? "")
                        openLink(target: target, disposition: disposition, fromPath: fromPath, sourcePaneID: controller.activePaneID)
                    }
                    .environment(\.workspaceOpenResolvedNote) { target, disposition in
                        openResolvedNote(target, disposition: disposition, sourcePaneID: controller.activePaneID)
                    }
                    .environment(\.workspaceOpenWebLink) { url, disposition in
                        openWebLink(url: url, disposition: disposition, sourcePaneID: controller.activePaneID)
                    }
                    .environment(\.workspaceOpenInNewWindow, onOpenInNewWindow.map { handler in
                        { targetSelection in
                            handler(targetSelection, false)
                        }
                    })
            } else {
                // Row 1 (NSToolbar): always strictly the current view's controls —
                // [Sidebar Toggle] [Back/Forward] [Active Breadcrumbs] ... [View Actions].
                // Row 2 (.safeAreaBar(edge: .top)): tab strip + [+] only when 2+ tabs exist.
                let outerNavPathBinding = Binding<[WorkspaceDestination]>(
                    get: {
                        controller.hasMultiplePanesInActiveTab ? [] : (controller.activeTab.root.pane(id: activePane.id)?.detailNavPath ?? [])
                    },
                    set: { newPath in
                        guard !controller.hasMultiplePanesInActiveTab else { return }
                        controller.updatePane(id: activePane.id) { $0.detailNavPath = newPath }
                    }
                )
                NavigationStack(path: outerNavPathBinding) {
                    ZStack {
                        ForEach(controller.mountedTabs) { tab in
                            let isActiveTab = tab.id == controller.activeTabID
                            let isMultiPane = tab.paneCount > 1
                            Group {
                                if isMultiPane {
                                    WorkspaceSplitTreeView(
                                        node: tab.root,
                                        activePaneID: tab.activePaneID,
                                        showsFocusIndicator: true,
                                        isTabActive: isActiveTab,
                                        onFocusPane: { paneID in
                                            controller.focusPane(id: paneID)
                                        },
                                        onUpdateRatio: { splitID, ratio in
                                            controller.updateSplitRatio(splitID: splitID, ratio: ratio)
                                        },
                                        onSwapPanes: { firstID, secondID in
                                            controller.swapPanes(firstID, secondID)
                                        },
                                        leafContent: { pane, isPaneActive in
                                            macSplitLeafView(
                                                pane: pane,
                                                tabID: tab.id,
                                                isMultiPane: true,
                                                isActive: isActiveTab && isPaneActive
                                            )
                                        }
                                    )
                                    .coordinateSpace(name: "workspace-split-tree")
                                    .onPreferenceChange(WorkspacePaneFramesPreferenceKey.self) { frames in
                                        macPaneFramesByTab[tab.id] = frames
                                        if isActiveTab {
                                            onPaneFramesChange?(frames)
                                        }
                                    }
                                } else {
                                    macSinglePaneInMultiTabContent(
                                        pane: tab.activePane,
                                        isActive: isActiveTab
                                    )
                                }
                            }
                            .background(MacTabFirstResponderResigner(isActive: isActiveTab))
                            .opacity(isActiveTab ? 1 : 0)
                            .allowsHitTesting(isActiveTab)
                            .accessibilityHidden(!isActiveTab)
                            .zIndex(isActiveTab ? 1 : 0)
                        }
                    }
                    .navigationDestination(for: WorkspaceDestination.self) { destination in
                        let targetPane = controller.activePane
                        let paneNavBox = configuredNavigationBox(for: targetPane.id)
                        let popActions: WorkspaceSplitToolbarActionsBox = {
                            let box = WorkspaceSplitToolbarActionsBox()
                            box.onShowSettings = onShowSettings
                            box.onGoBack = {
                                controller.updatePane(id: targetPane.id) {
                                    if !$0.detailNavPath.isEmpty { $0.detailNavPath.removeLast() }
                                }
                            }
                            box.onToggleSidebar = toolbarActions.onToggleSidebar
                            return box
                        }()
                        WorkspaceDestinationRouter(
                            destination: destination,
                            store: store,
                            sync: sync,
                            onNavigate: { next in
                                navigatePane(id: targetPane.id, to: next)
                            },
                            onNavigateBack: {
                                controller.updatePane(id: targetPane.id) {
                                    if !$0.detailNavPath.isEmpty { $0.detailNavPath.removeLast() }
                                }
                            },
                            onJumpToHierarchy: { target in
                                jumpToHierarchy(target, inPane: targetPane.id)
                            },
                            onOpenTagSearch: { tag in
                                onShowSearch(tag, false)
                            },
                            onOpenPluginSettings: onShowSettings,
                            showsBackButton: false
                        )
                        .environment(\.extensionNavigation, paneNavBox)
                        .modifier(
                            MacDetailLeadingToolbarModifier(
                                showsSidebarToggle: showsSidebar && columnVisibility == .detailOnly,
                                canGoBack: true,
                                canGoForward: false,
                                showsLeadingSpacer: true,
                                leadingToolbar: macBreadcrumbs(for: destination, inPane: targetPane.id).map { crumbs in
                                    MacBreadcrumbBar.toolbarContent(
                                        crumbs,
                                        paneID: targetPane.id,
                                        targetIdentity: MacBreadcrumbBar.targetIdentity(for: destination, showsSidebar: showsSidebar, hoistState: hoistState, layoutScope: activeLayoutScope),
                                        maxWidth: maxBreadcrumbWidth,
                                        assetRevisionTick: store.assetRevisionTick
                                    )
                                },
                                actions: popActions
                            )
                        )
                    }
                    .safeAreaBar(edge: .top, spacing: 0) {
                        if controller.hasMultipleTabs {
                            MacWorkspaceTabStripBar(
                                controller: controller,
                                store: store,
                                onOpenInNewWindow: onOpenInNewWindow
                            )
                        }
                    }
                    .modifier(
                        MacDetailLeadingToolbarModifier(
                            showsSidebarToggle: showsSidebar && columnVisibility == .detailOnly,
                            canGoBack: canGoBack,
                            canGoForward: canGoForward,
                            showsLeadingSpacer: canGoBack || canGoForward,
                            leadingToolbar: activeLeadingToolbar,
                            actions: toolbarActions
                        )
                    )
                }
            }
        }
        .onGeometryChange(for: CGSize.self) { $0.size } action: { size in
            macSplitContainerSize = size
            onSplitContainerSizeChange?(size)
        }
    }

    @ViewBuilder
    private func macSinglePaneInMultiTabContent(
        pane: WorkspacePaneState,
        isActive: Bool
    ) -> some View {
        let perPaneLinkHandler: (String, Disposition) -> Void = { target, disposition in
            let fromPath = pane.selection.activeNotePath ?? (store.resolvedStartPageStoragePath ?? "")
            openLink(target: target, disposition: disposition, fromPath: fromPath, sourcePaneID: pane.id)
        }
        let perPaneWebLinkHandler: (URL, Disposition) -> Void = { url, disposition in
            openWebLink(url: url, disposition: disposition, sourcePaneID: pane.id)
        }

        let paneNavBox = configuredNavigationBox(for: pane.id)
        macSplitLeafRootContent(pane: pane, isMultiPane: false, isActive: isActive)
            .environment(\.isActiveWorkspacePane, isActive)
            .environment(\.workspacePaneID, pane.id)
            .environment(\.extensionNavigation, paneNavBox)
            .environment(\.workspaceOpenLinkInSplit, perPaneLinkHandler)
            .environment(\.workspaceOpenResolvedNote) { target, disposition in
                openResolvedNote(target, disposition: disposition, sourcePaneID: pane.id)
            }
            .environment(\.workspaceOpenWebLink, perPaneWebLinkHandler)
            .environment(\.workspaceOpenInNewWindow, onOpenInNewWindow.map { handler in
                { targetSelection in
                    handler(targetSelection, false)
                }
            })
            .id(pane.id)
    }

    @ViewBuilder
    private func macSplitLeafView(
        pane: WorkspacePaneState,
        tabID: UUID,
        isMultiPane: Bool,
        isActive: Bool
    ) -> some View {
        let navPathBinding = Binding<[WorkspaceDestination]>(
            get: { controller.pane(id: pane.id, inTab: tabID)?.detailNavPath ?? [] },
            set: { updated in
                controller.updatePane(id: pane.id, inTab: tabID) { $0.detailNavPath = updated }
            }
        )
        let paneTitle = pane.displayTitle(using: store)
        let perPaneLinkHandler: (String, Disposition) -> Void = { target, disposition in
            let fromPath = pane.selection.activeNotePath ?? (store.resolvedStartPageStoragePath ?? "")
            openLink(target: target, disposition: disposition, fromPath: fromPath, sourcePaneID: pane.id)
        }
        let perPaneWebLinkHandler: (URL, Disposition) -> Void = { url, disposition in
            openWebLink(url: url, disposition: disposition, sourcePaneID: pane.id)
        }

        let showsGenericPaneHeader = isMultiPane && !(pane.selection.pluginPaneDescriptor.map { store.pluginHost.paneHasLeadingToolbar(kind: $0.kind) } ?? false)
        NavigationStack(path: navPathBinding) {
            macSplitLeafRootContent(pane: pane, isMultiPane: isMultiPane, isActive: isActive)
                .navigationTitle(paneTitle)
                .navigationBarTitleDisplayMode(.inline)
                .safeAreaBar(edge: .top, spacing: 0) {
                    if showsGenericPaneHeader {
                        macGenericPaneHeaderBar(pane: pane, isMultiPane: isMultiPane, isActive: isActive)
                    }
                }
                .navigationDestination(for: WorkspaceDestination.self) { destination in
                    WorkspaceDestinationRouter(
                        destination: destination,
                        store: store,
                        sync: sync,
                        onNavigate: { next in
                            controller.focusPane(id: pane.id)
                            controller.updatePane(id: pane.id, inTab: tabID) { $0.detailNavPath.append(next) }
                        },
                        onNavigateBack: {
                            controller.updatePane(id: pane.id, inTab: tabID) {
                                if !$0.detailNavPath.isEmpty { $0.detailNavPath.removeLast() }
                            }
                        },
                        onJumpToHierarchy: { target in
                            jumpToHierarchy(target, inPane: pane.id)
                        },
                        onOpenTagSearch: { tag in
                            controller.focusPane(id: pane.id)
                            onShowSearch(tag, false)
                        },
                        onOpenPluginSettings: onShowSettings
                    )
                }
        }
        .environment(\.isActiveWorkspacePane, isActive)
        .environment(\.workspacePaneID, pane.id)
        .environment(\.extensionNavigation, configuredNavigationBox(for: pane.id))
        .environment(\.workspaceOpenLinkInSplit, perPaneLinkHandler)
        .environment(\.workspaceOpenResolvedNote) { target, disposition in
            openResolvedNote(target, disposition: disposition, sourcePaneID: pane.id)
        }
        .environment(\.workspaceOpenWebLink, perPaneWebLinkHandler)
        .environment(\.workspaceOpenInNewWindow, onOpenInNewWindow.map { handler in
            { targetSelection in
                handler(targetSelection, false)
            }
        })
        .id(pane.id)
    }

    @ViewBuilder
    private func macSplitLeafRootContent(
        pane: WorkspacePaneState,
        isMultiPane: Bool,
        isActive: Bool
    ) -> some View {
        WorkspaceSelectionContentView(
            surface: .macSplitLeaf,
            selection: pane.selection,
            store: store,
            sync: sync,
            searchQuery: $searchQuery,
            searchSelectedTags: $searchSelectedTags,
            pendingSearchFocus: $pendingSearchFocus,
            layoutScope: activeLayoutScope,
            layoutName: activeLayoutDefinition.name,
            autoFocusPath: pane.pendingAutoFocusPath,
            isActivePane: isActive,
            macPluginPaneView: { descriptor in
                AnyView(
                    MacSplitPaneNavigation.pluginPaneContent(
                        store: store,
                        pane: pane,
                        descriptor: descriptor,
                        isMultiPane: isMultiPane,
                        isActive: isActive,
                        controller: controller,
                        hoverPreview: hoverPreview
                    )
                )
            },
            onNavigate: { destination in
                navigatePane(id: pane.id, to: destination)
            },
            onNavigateBack: { _ = controller.goBack(inPane: pane.id) },
            onJumpToHierarchy: { target in
                jumpToHierarchy(target, inPane: pane.id)
            },
            onOpenTagSearch: { tag in
                controller.focusPane(id: pane.id)
                onShowSearch(tag, false)
            },
            onDraftCommitted: { createdPath in
                controller.updatePane(id: pane.id) { $0.pendingAutoFocusPath = createdPath }
                controller.navigatePane(id: pane.id, to: .note(path: createdPath))
            },
            onOpenPluginSettings: onShowSettings,
            onSelectSearchPath: { path in
                controller.navigatePane(id: pane.id, to: .note(path: path))
            },
            onViewCreated: { created in
                controller.navigatePane(id: pane.id, to: .note(path: created.id))
            },
            onRegisterFlush: { token, handler in
                controller.registerFlushHandler(for: pane.id, token: token, handler: handler)
            },
            onUnregisterFlush: { token in
                controller.unregisterFlushHandler(for: pane.id, token: token)
            },
            shouldKeepPresenceOpen: { path in
                controller.activeSelection.activeNotePath?.caseInsensitiveCompare(path) == .orderedSame
            },
            onRequestFocusPane: {
                controller.focusPane(id: pane.id)
            },
            onOpenInSplit: { targetPath, autoFocus in
                let target: WorkspaceSidebarSelection = .note(path: targetPath)
                WorkspaceNavigator.execute(
                    selection: target,
                    autoFocus: autoFocus,
                    disposition: .splitRight,
                    sourcePaneID: pane.id,
                    controller: controller,
                    availableSize: macSplitContainerSize,
                    openExternalURL: { openURL($0) },
                    openInNewWindow: onOpenInNewWindow
                )
            },
            onRunPinnedCommand: onRunPinnedCommand.map { handler in
                { resolved, notePath in handler(resolved, notePath, pane.id) }
            },
            onConsumeAutoFocus: { path in
                if pendingAutoFocusPath?.caseInsensitiveCompare(path) == .orderedSame {
                    pendingAutoFocusPath = nil
                }
                if pane.pendingAutoFocusPath?.caseInsensitiveCompare(path) == .orderedSame {
                    controller.updatePane(id: pane.id) { $0.pendingAutoFocusPath = nil }
                }
            }
        )
    }

    @ViewBuilder
    private func macPaneHeaderLeading(pane: WorkspacePaneState) -> some View {
        HStack(spacing: 6) {
            if pane.canGoBack || pane.canGoForward {
                MacHistoryNavigationButtons(
                    canGoBack: pane.canGoBack,
                    canGoForward: pane.canGoForward,
                    onBack: { _ = controller.goBack(inPane: pane.id) },
                    onForward: { _ = controller.goForward(inPane: pane.id) }
                )
            }
            if let destination = MacBreadcrumbBar.destination(for: pane.selection),
               let crumbs = macBreadcrumbs(for: destination, inPane: pane.id) {
                MacBreadcrumbBar.titleView(crumbs)
                    .font(.footnote)
            } else if let descriptor = pane.selection.pluginPaneDescriptor {
                let presentation = store.pluginHost.panePresentation(paneID: pane.id, descriptor: descriptor)
                MacPaneTitleRow(
                    title: descriptor.title,
                    subtitle: presentation.subtitle,
                    icon: presentation.icon
                )
            } else {
                Text(pane.displayTitle(using: store))
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
            }
        }
    }

    @ViewBuilder
    private func macGenericPaneHeaderBar(
        pane: WorkspacePaneState,
        isMultiPane: Bool,
        isActive: Bool
    ) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                macPaneHeaderLeading(pane: pane)
                Spacer(minLength: 8)
                if isMultiPane {
                    Button {
                        controller.closePane(id: pane.id)
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 24, height: 24)
                    }
                    .buttonStyle(.plain)
                    .help("Close Pane")
                    .accessibilityLabel("Close Pane")
                    .accessibilityIdentifier("pane-close-\(pane.id.uuidString)")
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(isActive ? Color(.secondarySystemBackground) : Color(.systemBackground))
            .draggable(pane.id.uuidString)
            Divider()
        }
    }

    private func macBreadcrumbs(
        for destination: WorkspaceDestination,
        inPane paneID: UUID
    ) -> [MacBreadcrumb]? {
        MacBreadcrumbBar.build(
            for: destination,
            store: store,
            showsSidebar: showsSidebar,
            hoistState: hoistState,
            layoutScope: activeLayoutScope,
            resolvedGroupTitle: resolvedGroupTitle,
            contactsViewPath: contactsViewPath,
            onOpenParent: { target, disposition in
                switch target {
                case .note(let parentPath):
                    if disposition != .currentPane {
                        openResolvedNote(WorkspaceResolvedNoteTarget(path: parentPath), disposition: disposition, sourcePaneID: paneID)
                        return
                    }
                    controller.navigatePane(id: paneID, to: .note(path: parentPath))
                case .contactsRoot:
                    if let contactsViewPath {
                        if disposition != .currentPane {
                            openResolvedNote(WorkspaceResolvedNoteTarget(path: contactsViewPath), disposition: disposition, sourcePaneID: paneID)
                            return
                        }
                        controller.navigatePane(id: paneID, to: .note(path: contactsViewPath))
                    }
                }
            },
            onOpenPath: { path, disposition in
                if disposition != .currentPane {
                    openResolvedNote(WorkspaceResolvedNoteTarget(path: path), disposition: disposition, sourcePaneID: paneID)
                    return
                }
                controller.navigatePane(id: paneID, to: .note(path: path))
            }
        )
    }

    private func macLeadingToolbarView(
        for pane: WorkspacePaneState,
        maxWidth: CGFloat
    ) -> EquatableToolbarContent? {
        if let descriptor = pane.selection.pluginPaneDescriptor {
            if let customToolbar = store.pluginHost.makePaneLeadingToolbarView(
                paneID: pane.id,
                descriptor: descriptor,
                maxWidth: maxWidth,
                focus: { controller.focusPane(id: pane.id) }
            ) {
                let identity = "pluginToolbar|\(pane.id.uuidString)|\(descriptor.kind)|\(descriptor.payloadJSON)|w=\(Int(maxWidth))"
                return EquatableToolbarContent(identity: identity, view: customToolbar)
            }
            let _ = store.pluginHost.panePresentationInvalidator.revision
            let presentation = store.pluginHost.panePresentation(paneID: pane.id, descriptor: descriptor)
            let subtitleKey = presentation.subtitle ?? ""
            let identity = "pluginPane|\(pane.id.uuidString)|\(descriptor.kind)|\(descriptor.title)|\(subtitleKey)|\(presentation.icon.cacheKey)|w=\(Int(maxWidth))"
            return EquatableToolbarContent(
                identity: identity,
                view: AnyView(
                    MacPaneTitleRow(
                        title: descriptor.title,
                        subtitle: presentation.subtitle,
                        icon: presentation.icon,
                        maxWidth: maxWidth
                    )
                )
            )
        }
        if let destination = MacBreadcrumbBar.destination(for: pane.selection),
           let crumbs = macBreadcrumbs(for: destination, inPane: pane.id)
        {
            return MacBreadcrumbBar.toolbarContent(
                crumbs,
                paneID: pane.id,
                targetIdentity: MacBreadcrumbBar.targetIdentity(for: destination, showsSidebar: showsSidebar, hoistState: hoistState, layoutScope: activeLayoutScope),
                maxWidth: maxWidth,
                assetRevisionTick: store.assetRevisionTick
            )
        }
        guard !showsSidebar else { return nil }
        let title = pane.displayTitle(using: store)
        return MacBreadcrumbBar.toolbarContent(
            [MacBreadcrumb(title: title, open: nil)],
            paneID: pane.id,
            targetIdentity: "detached-title",
            maxWidth: maxWidth,
            assetRevisionTick: store.assetRevisionTick
        )
    }

    private func navigatePane(id paneID: UUID, to destination: WorkspaceDestination) {
        controller.focusPane(id: paneID)
        switch destination {
        case .file(let path, _, .some(let draft)):
            controller.updatePane(id: paneID) { $0.pendingAutoFocusPath = path }
            controller.navigatePane(id: paneID, to: .pendingSubNote(path: path, draft: draft))
        case .file(let path, let autoFocus, nil):
            controller.updatePane(id: paneID) { $0.pendingAutoFocusPath = autoFocus ? path : nil }
            controller.navigatePane(id: paneID, to: .note(path: path))
        case .newDraft(let draft):
            controller.navigatePane(id: paneID, to: .newDraft(draft))
        case .search:
            controller.navigatePane(id: paneID, to: .search)
        case .pluginPane(_, let descriptor):
            controller.navigatePane(id: paneID, to: .pluginPane(descriptor))
        }
    }

    private func jumpToHierarchy(_ target: WorkspaceHierarchyTarget, inPane paneID: UUID) {
        switch target {
        case .note(let path):
            controller.navigatePane(id: paneID, to: .note(path: path))
        case .contactsRoot:
            if let contactsViewPath {
                controller.navigatePane(id: paneID, to: .note(path: contactsViewPath))
            }
        }
    }

    private func configuredNavigationBox(for paneID: UUID) -> PluginNavigationBox {
        MacSplitPaneNavigation.configuredNavigationBox(
            for: paneID,
            controller: controller,
            registry: macPaneNavBoxes,
            store: store,
            containerSize: macSplitContainerSize,
            openURL: openURL,
            onOpenInNewWindow: onOpenInNewWindow,
            onSelectionSync: { selection = $0 }
        )
    }

    private func openWebLink(url: URL, disposition: Disposition, sourcePaneID: UUID?) {
        MacSplitPaneNavigation.openWebLink(
            url: url,
            disposition: disposition,
            sourcePaneID: sourcePaneID,
            store: store,
            layoutController: controller,
            containerSize: macSplitContainerSize,
            openURL: openURL,
            onOpenInNewWindow: onOpenInNewWindow
        )
    }

    private func openSelection(_ selection: WorkspaceSidebarSelection, disposition: Disposition, sourcePaneID: UUID?) {
        MacSplitPaneNavigation.openSelection(
            selection,
            disposition: disposition,
            sourcePaneID: sourcePaneID,
            controller: controller,
            containerSize: macSplitContainerSize,
            openURL: openURL,
            onOpenInNewWindow: onOpenInNewWindow
        )
    }

    private func openResolvedNote(_ target: WorkspaceResolvedNoteTarget, disposition: Disposition, sourcePaneID: UUID?) {
        MacSplitPaneNavigation.openResolvedNote(
            target,
            disposition: disposition,
            sourcePaneID: sourcePaneID,
            controller: controller,
            containerSize: macSplitContainerSize,
            openURL: openURL,
            onOpenInNewWindow: onOpenInNewWindow
        )
    }

    private func openLink(target: String, disposition: Disposition, fromPath: String, sourcePaneID: UUID?) {
        MacSplitPaneNavigation.openLink(
            target: target,
            disposition: disposition,
            fromPath: fromPath,
            sourcePaneID: sourcePaneID,
            controller: controller,
            registry: macPaneNavBoxes,
            store: store,
            containerSize: macSplitContainerSize,
            openURL: openURL,
            onOpenInNewWindow: onOpenInNewWindow,
            onSelectionSync: { selection = $0 }
        )
    }
}

#endif
