import SpitiPluginKit
import SwiftUI

extension WorkspaceRootView {
    var usesSidebarNavigation: Bool {
        #if targetEnvironment(macCatalyst)
        true
        #else
        horizontalSizeClass == .regular
        #endif
    }

    var canGoBack: Bool {
        let _ = webViewPool.navigationRevision
        #if targetEnvironment(macCatalyst)
        if layoutController.activeSelection.isWeb,
           webViewPool.existingSession(for: layoutController.activePaneID)?.canGoBack == true {
            return true
        }
        return layoutController.canGoBackInActivePane
        #else
        if let activeID = activeIOSWebPaneID,
           webViewPool.existingSession(for: activeID)?.canGoBack == true {
            return true
        }
        return usesSidebarNavigation && sidebarHistoryIndex > 0
        #endif
    }

    var canGoForward: Bool {
        let _ = webViewPool.navigationRevision
        #if targetEnvironment(macCatalyst)
        if layoutController.activeSelection.isWeb,
           webViewPool.existingSession(for: layoutController.activePaneID)?.canGoForward == true {
            return true
        }
        return layoutController.canGoForwardInActivePane
        #else
        if let activeID = activeIOSWebPaneID,
           webViewPool.existingSession(for: activeID)?.canGoForward == true {
            return true
        }
        return usesSidebarNavigation && sidebarHistoryIndex < sidebarHistory.count - 1
        #endif
    }

    #if !targetEnvironment(macCatalyst)
    var activeIOSWebPaneID: UUID? {
        if !usesSidebarNavigation, case .web(let id, _) = compactNavPath.last {
            return id
        }
        if usesSidebarNavigation, case .web(let id, _) = splitDetailNavPath.last {
            return id
        }
        if sidebarSelection?.isWeb == true {
            return iosRootWebPaneID
        }
        return nil
    }
    #endif

    var isAtCompactRoot: Bool {
        compactNavPath.isEmpty
    }

    var compactDrawerSelection: WorkspaceSidebarSelection {
        if let focusPath = compactSidebarFocusPath {
            return .note(path: focusPath)
        }
        if let last = compactNavPath.last {
            switch last {
            case .file(let path, _, _):
                return .note(path: path)
            case .newDraft(let draft):
                return .newDraft(draft)
            case .search:
                return .search
            case .web(_, let url):
                return .web(url: url)
            }
        }
        return sidebarSelection ?? (store.defaultSelection)
    }

    var activeLayoutDefinition: WorkspaceLayoutDefinition {
        store.layout(id: layoutController.activeLayoutID)
    }

    var activeLayoutScope: WorkspaceLayoutScope {
        let def = activeLayoutDefinition
        return WorkspaceLayoutScope(layoutID: def.id, rootPaths: def.rootPaths)
    }

    var defaultScopedNewNoteDirectory: String {
        let layout = store.layout(id: layoutController.activeLayoutID)
        let uniqueRoots = WorkspaceSidebarTree.deduplicatedRootScopes(from: layout.rootPaths)
        guard uniqueRoots.count == 1 else { return "" }
        return CanonicalLogicalPath(uniqueRoots[0]).relativeDirectoryPath
    }

    var activeNewNoteDirectory: String {
        if !usesSidebarNavigation, let last = compactNavPath.last {
            switch last {
            case .file(let path, _, _):
                return store.pathCatalog.companionDirectory(forStorage: path)
            case .newDraft(let draft):
                return draft.directory
            case .search, .web:
                return defaultScopedNewNoteDirectory
            }
        }
        switch sidebarSelection ?? (store.defaultSelection) {
        case .note(let path):
            return store.pathCatalog.companionDirectory(forStorage: path)
        case .newDraft(let draft):
            return draft.directory
        case .empty, .search, .web, .pluginPane, .pendingURI, .whatsNew, .pendingUpdates:
            return defaultScopedNewNoteDirectory
        }
    }

    func commandCreationDirectory(for logicalPath: String?, useActiveDirectory: Bool = true) -> String? {
        guard let logicalPath else { return useActiveDirectory ? activeNewNoteDirectory : defaultScopedNewNoteDirectory }
        switch store.resolveTarget(forLogicalPath: logicalPath) {
        case .root:
            return ""
        case .note(let storagePath, let isArchived) where !isArchived:
            return store.pathCatalog.resolveScope(forStorageOwner: storagePath).directory
        case .folder:
            return store.pathCatalog.resolveScope(CanonicalLogicalPath(logicalPath))?.directory
        default:
            return nil
        }
    }

    func dismissLauncherBeforeCommand() async {
        guard !usesSidebarNavigation, launcherSession.isOpen else {
            launcherSession.dismiss()
            return
        }
        await withCheckedContinuation { continuation in
            pendingLauncherAction = { continuation.resume() }
            launcherSession.dismiss()
        }
    }

    func prepareURICommandNavigation() async {
        closeSettingsForNavigation?()
        showingTreeSheet = false
        await dismissLauncherBeforeCommand()
    }

    #if !targetEnvironment(macCatalyst)
    func openURISelection(
        _ selection: WorkspaceSidebarSelection, pluginTarget: PluginNavigationTarget?, disposition: OpenDisposition
    ) -> Bool {
        switch selection {
        case .note, .empty, .search:
            openDeepLinkSelection(selection, disposition: disposition)
        case .newDraft(let draft):
            return openNewDraft(draft, disposition: disposition).didOpen
        case .web(let address):
            guard let url = URL(string: address) else { return false }
            openInAppBrowser(url: url, disposition: disposition)
        case .pluginPane:
            guard let pluginTarget else { return false }
            openPluginTarget(pluginTarget, disposition: disposition.pluginOpenDisposition, revealIfOpen: false)
        default:
            return false
        }
        return true
    }
    #endif

    func syncSceneRegistrations(sceneID: String, capabilities: CommandMenuCapabilities) {
        if let previous = commandBridge.registeredSceneID, previous != sceneID {
            WorkspaceCommandRouter.shared.unregister(sceneID: previous, token: commandBridge.commandToken)
            store.pluginHost.unregisterScene(sceneID: previous, token: commandBridge.pluginToken)
        }
        commandBridge.registeredSceneID = sceneID
        WorkspaceCommandRouter.shared.register(
            sceneID: sceneID,
            dispatcher: commandBridge,
            capabilities: capabilities,
            catalog: commandBridge,
            workspaceGroupID: { [weak store] in store?.groupID },
            token: commandBridge.commandToken
        )
        store.pluginHost.registerScene(
            sceneID: sceneID,
            router: commandBridge.makeScenePluginRouter(),
            token: commandBridge.pluginToken
        )
    }

    func currentSelectedLogicalPath() -> String? {
        #if targetEnvironment(macCatalyst)
        let activeSelection = layoutController.activeSelection
        #else
        let presentedPath = usesSidebarNavigation ? splitDetailNavPath : compactNavPath
        if let latest = presentedPath.last {
            guard case .file(let pushedPath, _, _) = latest else { return nil }
            return store.pluginHost.isKnownVirtualOrUnavailablePath(pushedPath)
                ? pushedPath
                : store.pathCatalog.logicalPath(forStorage: pushedPath)
        }
        let activeSelection = sidebarSelection ?? (store.defaultSelection)
        #endif
        switch activeSelection {
        case .note(let path):
            if store.pluginHost.isKnownVirtualOrUnavailablePath(path) {
                return path
            }
            return store.pathCatalog.logicalPath(forStorage: path)
        case .empty, .newDraft, .search, .web, .pluginPane, .pendingURI, .whatsNew, .pendingUpdates:
            return nil
        }
    }

    func openPluginLogicalPath(_ logicalPath: String, placement: PanePlacement?) {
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
        #if targetEnvironment(macCatalyst)
        let modifiers = placement == nil ? MacKeyModifiers.consumeCurrent() : []
        let resolvedPlacement = WorkspaceNavigationPolicy.resolve(
            selection: target,
            surface: .note,
            modifiers: modifiers,
            modifierMap: KeymapStore.shared.navigationModifiers,
            explicitPlacement: placement
        )
        WorkspaceNavigator.execute(
            selection: target,
            placement: resolvedPlacement,
            sourcePaneID: layoutController.activePaneID,
            controller: layoutController,
            availableSize: macSplitContainerSize.width > 0 ? macSplitContainerSize : nil,
            openExternalURL: { openURL($0) },
            openInNewWindow: { sel, autoFocus in
                openTargetInDetachedWindow(sel, autoFocus: autoFocus, webTitle: nil)
            }
        )
        sidebarSelection = layoutController.activeSelection
        #else
        compactNavPath = []
        splitDetailNavPath = []
        navigateSidebar(to: target)
        #endif
    }

    func openPluginExternalURL(_ url: URL) {
        #if targetEnvironment(macCatalyst)
        WorkspaceNavigator.openExternalURL(
            url,
            surface: .note,
            pluginHost: store.pluginHost,
            pluginNavigation: sceneNavigationBox,
            openURL: openURL,
            openWebLink: { webURL, placement in
                WorkspaceNavigator.execute(
                    selection: .web(url: webURL.absoluteString),
                    placement: placement,
                    sourcePaneID: layoutController.activePaneID,
                    controller: layoutController,
                    availableSize: macSplitContainerSize.width > 0 ? macSplitContainerSize : nil,
                    openExternalURL: { openURL($0) },
                    openInNewWindow: { sel, autoFocus in
                        openTargetInDetachedWindow(sel, autoFocus: autoFocus, webTitle: nil)
                    }
                )
                sidebarSelection = layoutController.activeSelection
            }
        )
        #else
        WorkspaceNavigator.openExternalURL(
            url,
            surface: .note,
            pluginHost: store.pluginHost,
            pluginNavigation: sceneNavigationBox,
            openURL: openURL
        )
        #endif
    }

    @discardableResult
    func openPluginTarget(
        _ target: PluginNavigationTarget,
        placement: PanePlacement?,
        revealIfOpen: Bool
    ) -> String? {
        #if targetEnvironment(macCatalyst)
        let navPlacement = WorkspaceNavigator.openPluginTarget(
            target,
            placement: placement,
            revealIfOpen: revealIfOpen,
            surface: .note,
            sourcePaneID: layoutController.activePaneID,
            controller: layoutController,
            availableSize: macSplitContainerSize.width > 0 ? macSplitContainerSize : nil,
            openExternalURL: { openURL($0) },
            openInNewWindow: { sel, autoFocus in
                openTargetInDetachedWindow(sel, autoFocus: autoFocus, webTitle: nil)
            }
        )
        sidebarSelection = layoutController.activeSelection
        return navPlacement.paneID.flatMap { layoutController.paneHandle(for: $0) }
        #else
        let selection = WorkspaceSidebarSelection.pluginPane(target.descriptor)
        compactNavPath = []
        splitDetailNavPath = []
        navigateSidebar(to: selection)
        return nil
        #endif
    }

    #if targetEnvironment(macCatalyst)
    func openPendingWhatsNewTabIfNeeded() {
        guard showsSidebar else { return }
        guard let markdown = MacRestartCoordinator.shared.takePendingWhatsNew() else { return }
        layoutController.createTab(opening: .whatsNew(markdown: markdown))
        sidebarSelection = layoutController.activeSelection
    }

    func publishDetachedTitleIfNeeded() {
        guard !showsSidebar else { return }
        onDetachedTitleChange?(layoutController.activePane.displayTitle(using: store))
    }

    func openTargetInDetachedWindow(
        _ selection: WorkspaceSidebarSelection,
        autoFocus: Bool = false,
        webTitle: String? = nil
    ) {
        layoutController.flushPane(id: layoutController.activePaneID)
        let request = DetachedWindowTarget(
            location: activeGroupLocation,
            sidebarSelection: selection,
            webTitle: webTitle,
            autoFocus: autoFocus
        )
        openWindow(id: "detached", value: request)
    }

    var macOpenInNewWindowHandler: ((WorkspaceSidebarSelection, Bool, String?) -> Void)? {
        { selection, autoFocus, webTitle in
            openTargetInDetachedWindow(selection, autoFocus: autoFocus, webTitle: webTitle)
        }
    }
    #else
    var macOpenInNewWindowHandler: ((WorkspaceSidebarSelection, Bool, String?) -> Void)? {
        nil
    }
    #endif

    func openSearch(tag: String?, focusField: Bool) {
        if let tag {
            searchSelectedTags = [tag]
            searchQuery = ""
        }
        if focusField {
            pendingSearchFocus = true
        }
        if usesSidebarNavigation {
            splitDetailNavPath = []
            navigateSidebar(to: .search)
        } else {
            if compactNavPath.last != .search {
                compactNavPath.append(.search)
            }
        }
    }

    var activeQuickOpenFolder: String? {
        guard let path = (sidebarSelection ?? (store.defaultSelection)).activeNotePath else { return nil }
        let dir = WorkspacePath.parentDirectory(of: path)
        return dir.isEmpty ? nil : dir
    }

    func consumePendingDeepLink() {
        guard let deepLink = pendingDeepLink else { return }
        if !deepLink.matches(groupID: store.groupID) {
            // Wait until the target group's WorkspaceRootView mounts.
            return
        }
        pendingDeepLink = nil
        if !navigateToDeepLink(deepLink) { onDeepLinkNoteMissing?() }
    }

    @discardableResult
    func navigateToDeepLink(
        _ link: SpitiNoteDeepLink, existingOnly: Bool = false, sourcePaneID: UUID? = nil
    ) -> Bool {
        guard let target = store.resolveSelection(forDeepLinkPath: link.path, existingOnly: existingOnly) else {
            return false
        }
        showingTreeSheet = false
        launcherSession.dismiss()
        return openDeepLinkSelection(target, placement: link.placement, sourcePaneID: sourcePaneID).didOpen
    }

    @discardableResult
    func openDeepLinkSelection(
        _ target: WorkspaceSidebarSelection, placement: PanePlacement?, sourcePaneID: UUID? = nil
    ) -> NavigationPlacement {
        let isDraft: Bool
        if case .newDraft = target {
            isDraft = true
        } else {
            isDraft = false
        }
        #if targetEnvironment(macCatalyst)
        if usesSidebarNavigation {
            if let placement {
                let result = WorkspaceNavigator.execute(
                    selection: target,
                    autoFocus: isDraft,
                    placement: placement,
                    sourcePaneID: sourcePaneID,
                    controller: layoutController,
                    availableSize: macSplitContainerSize,
                    openExternalURL: { openURL($0) },
                    openInNewWindow: { sel, focus in openTargetInDetachedWindow(sel, autoFocus: focus) }
                )
                sidebarSelection = layoutController.activeSelection
                return result
            }
            if layoutController.revealSelectionIfOpen(target) {
                sidebarSelection = layoutController.activeSelection
                return .placed(paneID: layoutController.activePaneID)
            }
        }
        #endif
        pendingAutoFocusPath = isDraft ? target.activeNotePath : nil
        splitDetailNavPath = []
        compactNavPath = []
        if case .newDraft(let draft) = target, !usesSidebarNavigation {
            compactNavPath.append(.newDraft(draft))
        } else {
            navigateSidebar(to: target)
        }
        #if targetEnvironment(macCatalyst)
        return .placed(paneID: layoutController.activePaneID)
        #else
        return .openedWithoutPane
        #endif
    }

    func presentNewLayoutSheet(initialRootPath: String?) {
        layoutEditorPresentation = LayoutEditorPresentation(
            existingLayout: nil,
            initialRootPath: initialRootPath
        )
    }

    func selectLayout(_ targetLayoutID: WorkspaceLayoutID) {
        let resolvedTarget = store.layouts.contains(where: { $0.id == targetLayoutID })
            ? targetLayoutID
            : .default
        if resolvedTarget != layoutController.activeLayoutID,
           tryFocusOtherWindowOwningLayout?(resolvedTarget) == true {
            return
        }
        let fallbackSelection: WorkspaceSidebarSelection = {
            let def = store.layout(id: resolvedTarget)
            guard !def.rootPaths.isEmpty else { return store.defaultSelection }
            let projected = WorkspaceSidebarTree.project(
                tree: store.sidebarTree,
                rootPaths: def.rootPaths,
                hoistState: WorkspaceSidebarHoistState()
            )
            if let firstNote = WorkspaceSidebarTree.firstExistingNotePath(
                in: projected.nodes,
                catalog: store.pathCatalog
            ) {
                return .note(path: firstNote)
            }
            if let firstRoot = def.rootPaths.first,
               let storagePath = store.pathCatalog.resolveStoragePath(forLogical: firstRoot) {
                return .note(path: storagePath)
            }
            return store.defaultSelection
        }()
        layoutController.switchLayout(to: resolvedTarget, fallbackSelection: fallbackSelection)
        onActiveLayoutChanged?(layoutController.activeLayoutID)
        sidebarSelection = layoutController.activeSelection
    }

    func saveLayoutDefinition(_ definition: WorkspaceLayoutDefinition, switchAfterCreate: Bool) {
        do {
            try store.upsertLayout(definition)
            KeymapStore.shared.syncDynamicLayoutCommands(store.layouts)
            if switchAfterCreate {
                selectLayout(definition.id)
            }
        } catch {
            commandPaletteAlertMessage = "Couldn’t save layout: \(error.localizedDescription)"
        }
    }

    func performDeleteLayout(id layoutID: WorkspaceLayoutID) {
        guard !layoutID.isDefault else { return }
        _ = layoutController.deleteLayout(id: layoutID)
        onActiveLayoutChanged?(layoutController.activeLayoutID)
        try? store.deleteLayout(id: layoutID)
        KeymapStore.shared.syncDynamicLayoutCommands(store.layouts)
        sidebarSelection = layoutController.activeSelection
    }

    @discardableResult
    func openEntry(
        _ selectedPath: String, autoFocus: Bool = false,
        disposition: OpenDisposition? = nil, sourcePaneID: UUID? = nil
    ) -> NavigationPlacement {
        let target: WorkspaceSidebarSelection = .note(path: selectedPath)
        #if targetEnvironment(macCatalyst)
        if usesSidebarNavigation {
            let resolvedPlacement: PanePlacement
            if let disposition {
                resolvedPlacement = PanePlacement(disposition: disposition)
            } else {
                let modifiers = MacKeyModifiers.consumeCurrent()
                resolvedPlacement = WorkspaceNavigationPolicy.resolve(
                    selection: target,
                    surface: .launcher,
                    modifiers: modifiers,
                    modifierMap: KeymapStore.shared.navigationModifiers
                )
            }
            if resolvedPlacement.disposition != .currentPane || sourcePaneID != nil {
                let placement = WorkspaceNavigator.execute(
                    selection: target,
                    autoFocus: autoFocus,
                    placement: resolvedPlacement,
                    sourcePaneID: sourcePaneID,
                    controller: layoutController,
                    availableSize: macSplitContainerSize,
                    openExternalURL: { openURL($0) },
                    openInNewWindow: { sel, focus in openTargetInDetachedWindow(sel, autoFocus: focus) }
                )
                sidebarSelection = layoutController.activeSelection
                return placement
            }
        }
        #endif
        pendingAutoFocusPath = autoFocus ? selectedPath : nil
        splitDetailNavPath = []
        compactNavPath = []
        navigateSidebar(to: target)
        #if targetEnvironment(macCatalyst)
        return .placed(paneID: layoutController.activePaneID)
        #else
        return .openedWithoutPane
        #endif
    }

    func handleJumpToHierarchy(_ target: WorkspaceHierarchyTarget) {
        switch target {
        case .note(let path):
            openEntry(path)
        case .contactsRoot:
            if let contactsViewPath = store.allViews.first(where: { $0.viewAs == .contacts })?.id {
                splitDetailNavPath = []
                compactNavPath = []
                navigateSidebar(to: .note(path: contactsViewPath))
            }
        }
    }

    func createNewNote(
        inDirectory directory: String,
        disposition: OpenDisposition? = nil,
        sourcePaneID: UUID? = nil
    ) {
        openNewDraft(.blank(inDirectory: directory), disposition: disposition, sourcePaneID: sourcePaneID)
    }

    @discardableResult
    func createNewTemplate(in scope: CanonicalLogicalPath? = nil, directory: String? = nil) -> CommandDispatchResult {
        do {
            openNewDraft(try store.prepareNewTemplateDraft(scope: scope, inDirectory: directory ?? activeNewNoteDirectory))
            return .executed(nil)
        } catch {
            showCommandPaletteToast(error.localizedDescription)
            return .failed(reason: error.localizedDescription)
        }
    }

    func presentNewContactAndAwait(
        inDirectory directory: String,
        initialTitle: String = "",
        disposition: OpenDisposition? = nil,
        sourcePaneID: UUID? = nil
    ) async -> CreatedNoteResult? {
        newContactTarget?.onComplete?(nil)
        let action = SingleShotAction<CreatedNoteResult>()
        newContactTarget = CreationDirectoryTarget(
            directory: directory,
            initialTitle: initialTitle,
            disposition: disposition,
            sourcePaneID: sourcePaneID,
            onComplete: { result in action.finish(result) }
        )
        return await action.wait()
    }

    func presentNewViewAndAwait(
        inDirectory directory: String,
        initialTitle: String = "",
        disposition: OpenDisposition? = nil,
        sourcePaneID: UUID? = nil
    ) async -> CreatedNoteResult? {
        newViewTarget?.onComplete?(nil)
        let action = SingleShotAction<CreatedNoteResult>()
        newViewTarget = CreationDirectoryTarget(
            directory: directory,
            initialTitle: initialTitle,
            disposition: disposition,
            sourcePaneID: sourcePaneID,
            onComplete: { result in action.finish(result) }
        )
        return await action.wait()
    }

    func presentLayoutEditorAndAwait(
        existingLayout: WorkspaceLayoutDefinition?,
        initialRootPath: String?
    ) async -> WorkspaceLayoutDefinition? {
        let prior = pendingLayoutEditorCompletion
        pendingLayoutEditorCompletion = nil
        prior?(nil)
        let action = SingleShotAction<WorkspaceLayoutDefinition>()
        let presentation = LayoutEditorPresentation(
            existingLayout: existingLayout,
            initialRootPath: initialRootPath,
            onComplete: { saved in action.finish(saved) }
        )
        pendingLayoutEditorCompletion = presentation.onComplete
        layoutEditorPresentation = presentation
        return await action.wait()
    }

    func presentNewContact(inDirectory directory: String) {
        newContactTarget = CreationDirectoryTarget(directory: directory)
    }

    func presentNewView(inDirectory directory: String) {
        newViewTarget = CreationDirectoryTarget(directory: directory)
    }

    @discardableResult
    func openNewDraft(
        _ draft: NewNoteDraft,
        disposition: OpenDisposition? = nil,
        sourcePaneID: UUID? = nil
    ) -> NavigationPlacement {
        let target = WorkspaceSidebarSelection.newDraft(draft)
        if usesSidebarNavigation {
            splitDetailNavPath = []
            compactNavPath = []
            #if targetEnvironment(macCatalyst)
            if disposition != nil || sourcePaneID != nil {
                let placement = WorkspaceNavigator.execute(
                    selection: target,
                    autoFocus: true,
                    placement: PanePlacement(disposition: disposition ?? .currentPane),
                    sourcePaneID: sourcePaneID,
                    controller: layoutController,
                    availableSize: macSplitContainerSize,
                    openExternalURL: { openURL($0) },
                    openInNewWindow: { selection, focus in openTargetInDetachedWindow(selection, autoFocus: focus) }
                )
                sidebarSelection = layoutController.activeSelection
                return placement
            }
            #endif
            navigateSidebar(to: target)
            #if targetEnvironment(macCatalyst)
            return .placed(paneID: layoutController.activePaneID)
            #else
            return .openedWithoutPane
            #endif
        } else {
            compactNavPath.append(.newDraft(draft))
            return .openedWithoutPane
        }
    }

    var macLayoutController: WorkspaceLayoutController? {
        #if targetEnvironment(macCatalyst)
        layoutController
        #else
        nil
        #endif
    }

    var macSyncedSelectionBinding: Binding<WorkspaceSidebarSelection?> {
        #if targetEnvironment(macCatalyst)
        Binding(
            get: { layoutController.activeSelection },
            set: { newValue in
                guard let newValue else { return }
                navigateSidebar(to: newValue)
            }
        )
        #else
        $sidebarSelection
        #endif
    }

    var macNewTabAction: (() -> Void)? {
        #if targetEnvironment(macCatalyst)
        {
            launcherSession.open(LauncherPresentationState(
                spec: LauncherPresetSpec(tab: .paths, pathScope: nil, query: ""),
                defaultParameterOverrides: [.disposition: .string(OpenDisposition.newTab.wireValue)]
            ))
        }
        #else
        nil
        #endif
    }

    var macReopenClosedTabAction: (() -> Bool)? {
        #if targetEnvironment(macCatalyst)
        layoutController.canReopenClosedTab ? {
            guard layoutController.reopenClosedTab() else { return false }
            sidebarSelection = layoutController.activeSelection
            return true
        } : nil
        #else
        nil
        #endif
    }

    func openInAppBrowser(url: URL, placement: PanePlacement? = nil) {
        let selection: WorkspaceSidebarSelection = .web(url: url.absoluteString)
        #if targetEnvironment(macCatalyst)
        let effectivePlacement = placement ?? PanePlacement(disposition: WorkspaceNavigator.browserDefaultDisposition)
        if usesSidebarNavigation {
            WorkspaceNavigator.execute(
                selection: selection,
                placement: effectivePlacement,
                sourcePaneID: nil,
                controller: layoutController,
                availableSize: macSplitContainerSize,
                openExternalURL: { openURL($0) },
                openInNewWindow: { sel, focus in openTargetInDetachedWindow(sel, autoFocus: focus) }
            )
            sidebarSelection = layoutController.activeSelection
            return
        }
        layoutController.createTab(opening: selection)
        sidebarSelection = layoutController.activeSelection
        #else
        if usesSidebarNavigation {
            let previousRootID = iosRootWebPaneID
            iosRootWebPaneID = UUID()
            webViewPool.evict(paneIDs: [previousRootID])
            splitDetailNavPath = []
            navigateSidebar(to: selection)
        } else {
            compactNavPath.append(.web(id: UUID(), url: url.absoluteString))
        }
        #endif
    }

    var macSplitVerticallyAction: (() -> Bool)? {
        #if targetEnvironment(macCatalyst)
        layoutController.activeSelection != .empty ? {
            let size = macSplitContainerSize.width > 0 ? macSplitContainerSize : nil
            guard layoutController.splitActivePane(axis: .vertical, availableSize: size) else { return false }
            sidebarSelection = layoutController.activeSelection
            return true
        } : nil
        #else
        nil
        #endif
    }

    var macSplitHorizontallyAction: (() -> Bool)? {
        #if targetEnvironment(macCatalyst)
        layoutController.activeSelection != .empty ? {
            let size = macSplitContainerSize.height > 0 ? macSplitContainerSize : nil
            guard layoutController.splitActivePane(axis: .horizontal, availableSize: size) else { return false }
            sidebarSelection = layoutController.activeSelection
            return true
        } : nil
        #else
        nil
        #endif
    }

    var macClosePaneOrTabAction: (() -> Void)? {
        #if targetEnvironment(macCatalyst)
        let canClose = showsSidebar ? layoutController.canClosePaneOrTab : !layoutController.isSingleTabSinglePane
        return canClose ? {
            if layoutController.closeActivePaneOrTab() {
                sidebarSelection = layoutController.activeSelection
            }
        } : nil
        #else
        nil
        #endif
    }

    var macFocusPaneAction: ((SplitDirection) -> Bool)? {
        #if targetEnvironment(macCatalyst)
        layoutController.hasMultiplePanesInActiveTab ? { direction in
            guard layoutController.focusPane(in: direction, rects: macPaneFrames) else { return false }
            sidebarSelection = layoutController.activeSelection
            return true
        } : nil
        #else
        nil
        #endif
    }

    var macPreviousTabAction: (() -> Bool)? {
        #if targetEnvironment(macCatalyst)
        layoutController.hasMultipleTabs ? {
            guard layoutController.selectAdjacentTab(delta: -1) else { return false }
            sidebarSelection = layoutController.activeSelection
            return true
        } : nil
        #else
        nil
        #endif
    }

    var macNextTabAction: (() -> Bool)? {
        #if targetEnvironment(macCatalyst)
        layoutController.hasMultipleTabs ? {
            guard layoutController.selectAdjacentTab(delta: 1) else { return false }
            sidebarSelection = layoutController.activeSelection
            return true
        } : nil
        #else
        nil
        #endif
    }

    var macSelectTabAtIndexAction: ((Int) -> Bool)? {
        #if targetEnvironment(macCatalyst)
        layoutController.hasMultipleTabs ? { index in
            guard layoutController.selectTab(at: index) else { return false }
            sidebarSelection = layoutController.activeSelection
            return true
        } : nil
        #else
        nil
        #endif
    }

    var macToggleSidebarAction: (() -> Void)? {
        #if targetEnvironment(macCatalyst)
        showsSidebar ? {
            NotificationCenter.default.post(name: .spitiToggleSidebar, object: windowSceneID)
        } : nil
        #else
        nil
        #endif
    }

    var macTogglePropertiesAction: (() -> Void)? {
        #if targetEnvironment(macCatalyst)
        {
            NotificationCenter.default.post(name: .spitiToggleProperties, object: windowSceneID)
        }
        #else
        nil
        #endif
    }

    var focusLocationBarAction: (() -> Void)? {
        #if targetEnvironment(macCatalyst)
        guard layoutController.activeSelection.isWeb,
              let session = webViewPool.existingSession(for: layoutController.activePaneID) else {
            return nil
        }
        return {
            session.requestFocusLocationBar()
        }
        #else
        guard let activeID = activeIOSWebPaneID,
              let session = webViewPool.existingSession(for: activeID) else {
            return nil
        }
        return {
            session.requestFocusLocationBar()
        }
        #endif
    }

    func navigateSidebar(to target: WorkspaceSidebarSelection) {
        if target.activeNotePath != pendingAutoFocusPath {
            pendingAutoFocusPath = nil
        }
        #if targetEnvironment(macCatalyst)
        layoutController.navigateActivePane(to: target)
        sidebarSelection = layoutController.activeSelection
        #else
        sidebarSelection = target
        #endif
    }

    func recordSidebarHistoryIfNeeded(_ target: WorkspaceSidebarSelection) {
        guard !isNavigatingSidebarHistory else { return }
        if case .newDraft = target { return }
        let entry = WorkspaceHistoryEntry(selection: target)
        if sidebarHistoryIndex < sidebarHistory.count, sidebarHistory[sidebarHistoryIndex] == entry {
            return
        }
        if sidebarHistoryIndex < sidebarHistory.count - 1 {
            sidebarHistory.removeSubrange((sidebarHistoryIndex + 1)...)
        }
        sidebarHistory.append(entry)
        sidebarHistoryIndex = sidebarHistory.count - 1
    }

    @discardableResult
    func goBackInSidebar() -> Bool {
        pendingAutoFocusPath = nil
        #if targetEnvironment(macCatalyst)
        if layoutController.activeSelection.isWeb,
           webViewPool.existingSession(for: layoutController.activePaneID)?.goBack() == true {
            return true
        }
        guard layoutController.goBackInActivePane() else { return false }
        sidebarSelection = layoutController.activeSelection
        return true
        #else
        if let activeID = activeIOSWebPaneID,
           webViewPool.existingSession(for: activeID)?.goBack() == true {
            return true
        }
        if sidebarHistoryIndex > 0 {
            isNavigatingSidebarHistory = true
            sidebarHistoryIndex -= 1
            let entry = sidebarHistory[sidebarHistoryIndex]
            sidebarSelection = entry.selection
            isNavigatingSidebarHistory = false
            return true
        } else if sidebarSelection != (store.defaultSelection) {
            let fallback = store.defaultSelection
            isNavigatingSidebarHistory = true
            sidebarHistory = [WorkspaceHistoryEntry(selection: fallback)]
            sidebarHistoryIndex = 0
            sidebarSelection = fallback
            isNavigatingSidebarHistory = false
            return true
        }
        return false
        #endif
    }

    @discardableResult
    func goForwardInSidebar() -> Bool {
        #if targetEnvironment(macCatalyst)
        pendingAutoFocusPath = nil
        if layoutController.activeSelection.isWeb,
           webViewPool.existingSession(for: layoutController.activePaneID)?.goForward() == true {
            return true
        }
        guard layoutController.goForwardInActivePane() else { return false }
        sidebarSelection = layoutController.activeSelection
        return true
        #else
        if let activeID = activeIOSWebPaneID,
           webViewPool.existingSession(for: activeID)?.goForward() == true {
            return true
        }
        guard sidebarHistoryIndex < sidebarHistory.count - 1 else { return false }
        pendingAutoFocusPath = nil
        isNavigatingSidebarHistory = true
        sidebarHistoryIndex += 1
        let entry = sidebarHistory[sidebarHistoryIndex]
        sidebarSelection = entry.selection
        isNavigatingSidebarHistory = false
        return true
        #endif
    }

    func saveActiveNote() {
        if let activePath = activeNotePathForCommands {
            NotificationCenter.default.post(
                name: .spitiSaveActiveNote,
                object: store,
                userInfo: ["path": activePath]
            )
            showCommandPaletteToast("Saved")
        } else if isShowingNewDraftForCommands {
            NotificationCenter.default.post(
                name: .spitiSaveActiveNote,
                object: store
            )
            if activeNotePathForCommands != nil {
                showCommandPaletteToast("Saved")
            }
        }
    }

    func showCommandPaletteToast(_ message: String) {
        commandPaletteToastTask?.cancel()
        UIAccessibility.post(notification: .announcement, argument: message)
        if reduceMotion {
            commandPaletteToast = message
        } else {
            withAnimation(.easeOut(duration: 0.2)) {
                commandPaletteToast = message
            }
        }
        commandPaletteToastTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(1800))
            guard !Task.isCancelled else { return }
            if reduceMotion {
                commandPaletteToast = nil
            } else {
                withAnimation(.easeIn(duration: 0.2)) {
                    commandPaletteToast = nil
                }
            }
        }
    }

    func startTemplateLaunch(
        _ request: TemplateLaunchRequest,
        disposition: OpenDisposition = .currentPane,
        sourcePaneID: UUID? = nil
    ) -> NavigationPlacement {
        let launch = PendingTemplateLaunch(request: request, disposition: disposition, sourcePaneID: sourcePaneID)
        if request.variables.isEmpty { return finishTemplateLaunch(launch, variableValues: [:]) }
        pendingTemplateLaunch = launch
        return .openedWithoutPane
    }

    @discardableResult
    func finishTemplateLaunch(_ launch: PendingTemplateLaunch, variableValues: [String: String]) -> NavigationPlacement {
        guard let draft = store.prepareDraft(for: launch.request, variableValues: variableValues) else { return .failed }
        return openNewDraft(draft, disposition: launch.disposition, sourcePaneID: launch.sourcePaneID)
    }
}
