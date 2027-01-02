import SpitiExtensionPoints
import SpitiDesignSystem
import SwiftUI
import SpitiCore

extension WorkspaceRootView {
    var usesSidebarNavigation: Bool {
        #if targetEnvironment(macCatalyst)
        true
        #else
        horizontalSizeClass == .regular
        #endif
    }

    var canGoBack: Bool {
        let _ = store.pluginHost.paneNavigationInvalidator.revision
        #if targetEnvironment(macCatalyst)
        if let descriptor = layoutController.activeSelection.pluginPaneDescriptor,
           store.pluginHost.paneCanGoBack(paneID: layoutController.activePaneID, kind: descriptor.kind) {
            return true
        }
        return layoutController.canGoBackInActivePane
        #else
        if let active = activeIOSPluginPane,
           store.pluginHost.paneCanGoBack(paneID: active.id, kind: active.kind) {
            return true
        }
        return usesSidebarNavigation && sidebarHistoryIndex > 0
        #endif
    }

    var canGoForward: Bool {
        let _ = store.pluginHost.paneNavigationInvalidator.revision
        #if targetEnvironment(macCatalyst)
        if let descriptor = layoutController.activeSelection.pluginPaneDescriptor,
           store.pluginHost.paneCanGoForward(paneID: layoutController.activePaneID, kind: descriptor.kind) {
            return true
        }
        return layoutController.canGoForwardInActivePane
        #else
        if let active = activeIOSPluginPane,
           store.pluginHost.paneCanGoForward(paneID: active.id, kind: active.kind) {
            return true
        }
        return usesSidebarNavigation && sidebarHistoryIndex < sidebarHistory.count - 1
        #endif
    }

    #if !targetEnvironment(macCatalyst)
    var activeIOSPluginPane: (id: UUID, kind: String)? {
        if !usesSidebarNavigation, case .pluginPane(let id, let descriptor) = compactNavPath.last {
            return (id, descriptor.kind)
        }
        if usesSidebarNavigation, case .pluginPane(let id, let descriptor) = splitDetailNavPath.last {
            return (id, descriptor.kind)
        }
        if let descriptor = sidebarSelection?.pluginPaneDescriptor {
            return (iosRootPluginPaneID, descriptor.kind)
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
            case .pluginPane(_, let descriptor):
                return .pluginPane(descriptor)
            }
        }
        return sidebarSelection ?? (store.defaultSelection)
    }

    var activeLayoutDefinition: WorkspaceLayoutDefinition {
        store.layout(id: layoutController.activeLayoutID)
    }

    var activeLayoutScope: WorkspaceLayoutScope {
        activeLayoutDefinition.scope
    }

    var defaultScopedNewNoteDirectory: String {
        let layout = store.layout(id: layoutController.activeLayoutID)
        guard let rootPath = layout.rootPath.flatMap(WorkspaceLayoutScope.rootScopePath(from:)) else { return "" }
        return CanonicalLogicalPath(rootPath).relativeDirectoryPath
    }

    var activeNewNoteDirectory: String {
        if !usesSidebarNavigation, let last = compactNavPath.last {
            switch last {
            case .file(let path, _, _):
                return store.pathCatalog.companionDirectory(forStorage: path)
            case .newDraft(let draft):
                return draft.directory
            case .search, .pluginPane:
                return defaultScopedNewNoteDirectory
            }
        }
        switch sidebarSelection ?? (store.defaultSelection) {
        case .note(let path):
            return store.pathCatalog.companionDirectory(forStorage: path)
        case .newDraft(let draft):
            return draft.directory
        case .pendingSubNote(let path, _):
            return store.pathCatalog.companionDirectory(forStorage: path)
        case .empty, .search, .pluginPane, .pendingURI:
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
        _ selection: WorkspaceSidebarSelection, pluginTarget: ExtensionNavigationTarget?, disposition: Disposition
    ) -> Bool {
        switch selection {
        case .note, .empty, .search:
            openDeepLinkSelection(selection, disposition: disposition)
        case .newDraft(let draft):
            return openNewDraft(draft, disposition: disposition).didOpen
        case .pluginPane:
            guard let pluginTarget else { return false }
            openPluginTarget(pluginTarget, disposition: disposition, revealIfOpen: false)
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
        commandBridge.commandPluginHost = store.pluginHost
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
        case .empty, .newDraft, .pendingSubNote, .search, .pluginPane, .pendingURI:
            return nil
        }
    }

    func openPluginLogicalPath(_ logicalPath: String, disposition: Disposition?) {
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
            sourcePaneID: layoutController.activePaneID,
            controller: layoutController,
            availableSize: macSplitContainerSize.width > 0 ? macSplitContainerSize : nil,
            openExternalURL: { openURL($0) },
            openInNewWindow: { sel, autoFocus in
                openTargetInDetachedWindow(sel, autoFocus: autoFocus)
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
        WorkspaceNavigator.openExternalURL(
            url,
            surface: .note,
            pluginHost: store.pluginHost,
            pluginNavigation: sceneNavigationBox,
            openURL: openURL
        )
    }

    @discardableResult
    func openPluginTarget(
        _ target: ExtensionNavigationTarget,
        disposition: Disposition?,
        revealIfOpen: Bool
    ) -> String? {
        #if targetEnvironment(macCatalyst)
        let navPlacement = WorkspaceNavigator.openPluginTarget(
            target,
            disposition: disposition,
            revealIfOpen: revealIfOpen,
            surface: .note,
            sourcePaneID: layoutController.activePaneID,
            controller: layoutController,
            availableSize: macSplitContainerSize.width > 0 ? macSplitContainerSize : nil,
            openExternalURL: { openURL($0) },
            openInNewWindow: { sel, autoFocus in
                openTargetInDetachedWindow(sel, autoFocus: autoFocus)
            }
        )
        sidebarSelection = layoutController.activeSelection
        return navPlacement.paneID.flatMap { layoutController.paneHandle(for: $0) }
        #else
        let selection = WorkspaceSidebarSelection.pluginPane(target.descriptor)
        if usesSidebarNavigation {
            let previousRootID = iosRootPluginPaneID
            iosRootPluginPaneID = UUID()
            store.pluginHost.notifyPanesClosed([previousRootID])
            splitDetailNavPath = []
            navigateSidebar(to: selection)
        } else {
            compactNavPath.append(.pluginPane(id: UUID(), descriptor: target.descriptor))
        }
        return nil
        #endif
    }

    #if targetEnvironment(macCatalyst)
    func publishDetachedTitleIfNeeded() {
        guard !showsSidebar else { return }
        onDetachedTitleChange?(layoutController.activePane.displayTitle(using: store))
    }

    func openTargetInDetachedWindow(
        _ selection: WorkspaceSidebarSelection,
        autoFocus: Bool = false
    ) {
        layoutController.flushPane(id: layoutController.activePaneID)
        let request = DetachedWindowTarget(
            location: activeGroupLocation,
            sidebarSelection: selection,
            autoFocus: autoFocus
        )
        openWindow(id: "detached", value: request)
    }

    var macOpenInNewWindowHandler: ((WorkspaceSidebarSelection, Bool) -> Void)? {
        { selection, autoFocus in
            openTargetInDetachedWindow(selection, autoFocus: autoFocus)
        }
    }
    #else
    var macOpenInNewWindowHandler: ((WorkspaceSidebarSelection, Bool) -> Void)? {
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
        if !deepLink.matches(workspaceName: store.groupName) {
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
        return openDeepLinkSelection(target, disposition: link.disposition, sourcePaneID: sourcePaneID).didOpen
    }

    @discardableResult
    func openDeepLinkSelection(
        _ target: WorkspaceSidebarSelection, disposition: Disposition?, sourcePaneID: UUID? = nil
    ) -> NavigationPlacement {
        let isDraft: Bool
        if case .newDraft = target {
            isDraft = true
        } else {
            isDraft = false
        }
        #if targetEnvironment(macCatalyst)
        if usesSidebarNavigation {
            if let disposition {
                let result = WorkspaceNavigator.execute(
                    selection: target,
                    autoFocus: isDraft,
                    disposition: disposition,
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

    func openFolderInLayout(_ rawRootPath: String) {
        guard let scope = WorkspaceLayoutScope.rootScopePath(from: rawRootPath) else { return }
        if let existing = store.layouts.first(where: {
            !$0.id.isDefault && $0.rootPath?.caseInsensitiveCompare(scope) == .orderedSame
        }) {
            selectLayout(existing.id)
            return
        }
        let rootNode = WorkspaceSidebarTree.node(forLogicalPath: scope, in: store.sidebarTree)
        let rawName = rootNode?.title
            ?? WorkspacePath.displayName(forDirectory: CanonicalLogicalPath(scope).relativeDirectoryPath)
        let name = String(rawName.trimmingCharacters(in: .whitespacesAndNewlines).prefix(64))
        let definition = WorkspaceLayoutDefinition(
            id: .generate(),
            order: max(1, store.nextCustomLayoutOrder),
            name: name.isEmpty ? "Layout" : name,
            icon: nil,
            rootPath: scope,
            pinnedPaths: []
        )
        saveLayoutDefinition(definition, switchAfterCreate: true)
    }

    static func fallbackSelection(for layoutID: WorkspaceLayoutID, in store: WorkspaceStore) -> WorkspaceSidebarSelection {
        let def = store.layout(id: layoutID)
        guard let rootPath = def.rootPath else { return store.defaultSelection }
        if let rootStoragePath = store.pathCatalog.resolveStoragePath(forLogical: rootPath) {
            return .note(path: rootStoragePath)
        }
        let projected = WorkspaceSidebarTree.project(
            tree: store.sidebarTree,
            rootPath: rootPath,
            hoistState: WorkspaceSidebarHoistState()
        )
        if let firstNote = WorkspaceSidebarTree.firstExistingNotePath(
            in: projected.nodes,
            catalog: store.pathCatalog
        ) {
            return .note(path: firstNote)
        }
        return store.defaultSelection
    }

    func selectLayout(_ targetLayoutID: WorkspaceLayoutID) {
        let resolvedTarget = store.layouts.contains(where: { $0.id == targetLayoutID })
            ? targetLayoutID
            : .default
        let fallbackSelection = Self.fallbackSelection(for: resolvedTarget, in: store)
        layoutController.switchLayout(to: resolvedTarget, fallbackSelection: fallbackSelection)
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
        try? store.deleteLayout(id: layoutID)
        KeymapStore.shared.syncDynamicLayoutCommands(store.layouts)
        sidebarSelection = layoutController.activeSelection
    }

    @discardableResult
    func openEntry(
        _ selectedPath: String, autoFocus: Bool = false,
        disposition: Disposition? = nil, sourcePaneID: UUID? = nil
    ) -> NavigationPlacement {
        let target: WorkspaceSidebarSelection = .note(path: selectedPath)
        #if targetEnvironment(macCatalyst)
        if usesSidebarNavigation {
            let resolvedDisposition: Disposition
            if let disposition {
                resolvedDisposition = disposition
            } else {
                let modifiers = MacKeyModifiers.consumeCurrent()
                resolvedDisposition = WorkspaceNavigationPolicy.resolve(
                    selection: target,
                    surface: .launcher,
                    modifiers: modifiers,
                    modifierMap: KeymapStore.shared.navigationModifiers
                )
            }
            if resolvedDisposition != .currentPane || sourcePaneID != nil {
                let placement = WorkspaceNavigator.execute(
                    selection: target,
                    autoFocus: autoFocus,
                    disposition: resolvedDisposition,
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
        disposition: Disposition? = nil,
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
        disposition: Disposition? = nil,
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
        disposition: Disposition? = nil,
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

    func presentNewContact(inDirectory directory: String) {
        newContactTarget = CreationDirectoryTarget(directory: directory)
    }

    func presentNewView(inDirectory directory: String) {
        newViewTarget = CreationDirectoryTarget(directory: directory)
    }

    @discardableResult
    func openNewDraft(
        _ draft: NewNoteDraft,
        disposition: Disposition? = nil,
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
                    disposition: disposition ?? .currentPane,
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
                tab: .paths,
                pathScope: nil,
                query: "",
                defaultTarget: .newTab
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
        guard let descriptor = layoutController.activeSelection.pluginPaneDescriptor,
              store.pluginHost.paneCanFocusLocationBar(paneID: layoutController.activePaneID, kind: descriptor.kind) else {
            return nil
        }
        let paneID = layoutController.activePaneID
        let kind = descriptor.kind
        return {
            _ = store.pluginHost.paneFocusLocationBar(paneID: paneID, kind: kind)
        }
        #else
        guard let active = activeIOSPluginPane,
              store.pluginHost.paneCanFocusLocationBar(paneID: active.id, kind: active.kind) else {
            return nil
        }
        return {
            _ = store.pluginHost.paneFocusLocationBar(paneID: active.id, kind: active.kind)
        }
        #endif
    }

    func navigateSidebar(to target: WorkspaceSidebarSelection) {
        if target.activeNotePath != pendingAutoFocusPath {
            pendingAutoFocusPath = nil
        }
        splitDetailNavPath = []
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
        if let descriptor = layoutController.activeSelection.pluginPaneDescriptor,
           store.pluginHost.paneGoBack(paneID: layoutController.activePaneID, kind: descriptor.kind) {
            return true
        }
        guard layoutController.goBackInActivePane() else { return false }
        sidebarSelection = layoutController.activeSelection
        return true
        #else
        if let active = activeIOSPluginPane,
           store.pluginHost.paneGoBack(paneID: active.id, kind: active.kind) {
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
        if let descriptor = layoutController.activeSelection.pluginPaneDescriptor,
           store.pluginHost.paneGoForward(paneID: layoutController.activePaneID, kind: descriptor.kind) {
            return true
        }
        guard layoutController.goForwardInActivePane() else { return false }
        sidebarSelection = layoutController.activeSelection
        return true
        #else
        if let active = activeIOSPluginPane,
           store.pluginHost.paneGoForward(paneID: active.id, kind: active.kind) {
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
        disposition: Disposition = .currentPane,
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
