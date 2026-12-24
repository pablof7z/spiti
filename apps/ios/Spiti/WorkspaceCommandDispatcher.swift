import Foundation
import NotesPeer
import SpitiPluginKit
import SwiftUI

@MainActor
struct WorkspaceCommandEnvironment {
    let store: WorkspaceStore
    let layoutController: WorkspaceLayoutController
    let launcherSession: LauncherSessionController
    let activeEditorTarget: ActiveEditorTarget
    let commandBridge: WorkspaceSceneCommandBridge
    let windowSceneID: String?
    let showsSidebar: Bool
    let commandMenuCapabilities: CommandMenuCapabilities
    let joinedGroups: [JoinedGroupEntry]
    let activeGroupLocation: WorkspaceLocation
    let openAddDevice: (() -> Void)?
    let openGroupInNewWindow: ((JoinedGroupEntry) -> Void)?
    let switchGroup: (JoinedGroupEntry) async throws -> Void
    let evictWebViews: () -> Void
    let currentSelectedLogicalPath: () -> String?
    let activeNotePathForCommands: () -> String?
    let activeNewNoteDirectory: () -> String
    let defaultScopedNewNoteDirectory: () -> String
    let commandCreationDirectory: (String?, Bool) -> String?
    let canInsertDocumentBlockInScene: () -> Bool
    let openEntry: (String, Bool, OpenDisposition?, UUID?) -> Void
    let openNewDraft: (NewNoteDraft, OpenDisposition?, UUID?) -> Bool
    let openSearch: (String?, Bool) -> Void
    let openSettings: () -> Void
    let openInAppBrowser: (URL, OpenDisposition?) -> Void
    let goBackInSidebar: () -> Void
    let goForwardInSidebar: () -> Void
    let saveActiveNote: () -> Void
    let showToast: (String) -> Void
    let presentNewContact: (String, String) -> Void
    let presentNewView: (String, String) -> Void
    let createNewTemplate: (CanonicalLogicalPath?, String?) -> CommandDispatchResult
    let startTemplateLaunch: (TemplateLaunchRequest, OpenDisposition, UUID?) -> Bool
    let presentNewLayoutSheet: (String?) -> Void
    let presentEditCurrentLayout: () -> Void
    let confirmDeleteCurrentLayout: () -> Void
    let selectLayout: (WorkspaceLayoutID) -> Void
    let presentPageSettings: (String) -> Void
    let confirmDeleteNote: (String) -> Void
    let confirmResetAllHotkeys: () -> Void
    let presentAlert: (String) -> Void
    let sendDocumentBlockRequest: (DocumentBlockKind) -> Bool
    let dismissLauncherBeforeCommand: () async -> Void
    let prepareURICommandNavigation: () async -> Void
    let executeOpenURICommand: (CommandInvocationInput) async -> CommandDispatchResult
    let executePipelineSteps: ([CommandPipelineStep], CommandPipelineRunner.SnapshotContext, Bool) async -> CommandDispatchResult
    let capturePipelineContext: (CommandInvocationInput) -> CommandPipelineRunner.SnapshotContext
    let focusLocationBarAction: (() -> Void)?
    let macToggleSidebarAction: (() -> Void)?
    let macTogglePropertiesAction: (() -> Void)?
    let macNewTabAction: (() -> Void)?
    let macReopenClosedTabAction: (() -> Void)?
    let openBrowserTabAction: (() -> Void)?
    let macPreviousTabAction: (() -> Void)?
    let macNextTabAction: (() -> Void)?
    let macSplitVerticallyAction: (() -> Void)?
    let macSplitHorizontallyAction: (() -> Void)?
    let macClosePaneOrTabAction: (() -> Void)?
    let macFocusPaneAction: ((SplitDirection) -> Void)?
    let macSelectTabAtIndexAction: ((Int) -> Void)?
    let openTargetInDetachedWindow: ((WorkspaceSidebarSelection, Bool, String?) -> Void)?
}

@MainActor
struct WorkspaceSceneCommandDispatcher {
    let environment: WorkspaceCommandEnvironment

    var store: WorkspaceStore { environment.store }
    var layoutController: WorkspaceLayoutController { environment.layoutController }
    var launcherSession: LauncherSessionController { environment.launcherSession }
    var commandBridge: WorkspaceSceneCommandBridge { environment.commandBridge }
    var windowSceneID: String? { environment.windowSceneID }
    var catalog: WorkspaceCommandCatalog { WorkspaceCommandCatalog(dispatcher: self) }

    func routeWorkspaceCommand(_ target: CommandTarget, input: CommandInvocationInput) async -> CommandDispatchResult {
        await WorkspaceCommandRouter.shared.dispatch(
            target,
            input: input,
            sceneID: commandBridge.registeredSceneID ?? (windowSceneID ?? "default")
        )
    }

    func executePinnedCommand(
        _ resolved: ResolvedPinnedCommand,
        contextNotePath: String? = nil,
        sourcePaneID: UUID? = nil,
        explicitDisposition: OpenDisposition? = nil
    ) {
        let path = contextNotePath.map { store.pathCatalog.canonicalLogicalPath(forStorage: $0).authoredPath }
        let disposition = explicitDisposition ?? resolved.pin.disposition?.openDisposition
        Task { @MainActor in
            var input = CommandInvocationInput.interactive(logicalPath: path, disposition: disposition)
            input.sourcePaneID = sourcePaneID
            _ = await routeWorkspaceCommand(resolved.target, input: input)
        }
    }

    func executeComposedPluginCommand(
        _ composition: LauncherPipelineComposition,
        disposition: OpenDisposition?
    ) {
        let steps = composition.toPipelineSteps()
        let isComposite = composition.savedPipelineID != nil || steps.count > 1
        var snapshot = composition.snapshot
        snapshot.disposition = disposition ?? snapshot.disposition
        Task { @MainActor in
            _ = await environment.executePipelineSteps(steps, snapshot, isComposite)
        }
    }

    func dispatchNewContactCommand(_ input: CommandInvocationInput) -> CommandDispatchResult {
        presentCreationForm(input) { directory in
            environment.presentNewContact(directory, "")
        }
    }

    func dispatchNewViewCommand(_ input: CommandInvocationInput) -> CommandDispatchResult {
        presentCreationForm(input) { directory in
            environment.presentNewView(directory, "")
        }
    }

    private func presentCreationForm(
        _ input: CommandInvocationInput,
        present: (String) -> Void
    ) -> CommandDispatchResult {
        let directory = input.pipelineExecution.map { $0.snapshot.creationDirectory }
            ?? environment.commandCreationDirectory(input.logicalPath, input.allowsAmbientEditorContext)
        guard let directory else {
            return .unavailable(reason: "The original note location is unavailable.")
        }
        launcherSession.dismiss()
        present(directory)
        return .executed(nil)
    }

    func dispatchNewNoteCommand(_ input: CommandInvocationInput) -> CommandDispatchResult {
        let contextScope = input.logicalPath.map { CanonicalLogicalPath($0) }
        let fallbackDirectory: String
        if let execution = input.pipelineExecution {
            guard let directory = execution.snapshot.creationDirectory else {
                return .unavailable(reason: "The original note location is unavailable.")
            }
            fallbackDirectory = directory
        } else {
            fallbackDirectory = contextScope.flatMap { store.pathCatalog.storageDirectory(for: $0) }
                ?? (input.allowsAmbientEditorContext ? environment.activeNewNoteDirectory() : environment.defaultScopedNewNoteDirectory())
        }
        let anchorScope = contextScope ?? store.pathCatalog.scope(forStorageDirectory: fallbackDirectory)
        let resolution = store.commandCatalog.resolveNewNote(
            boundArguments: input.arguments,
            anchorScope: anchorScope,
            fallbackDirectory: fallbackDirectory
        )
        let opened: Bool
        switch resolution {
        case .unavailable(let reason):
            if input.mode == .interactive { environment.showToast(reason) }
            return .unavailable(reason: reason)
        case .template(let request):
            if !request.variables.isEmpty, input.mode == .programmatic || input.pipelineExecution?.isComposite == true {
                return .unavailable(reason: "This template requires values in the New Note dialog.")
            }
            launcherSession.dismiss()
            opened = environment.startTemplateLaunch(request, input.disposition ?? .currentPane, input.sourcePaneID)
        case .blank(let targetDirectory, let effectiveTitle):
            launcherSession.dismiss()
            let draft: NewNoteDraft
            if let effectiveTitle {
                let markdown = setLeadingMarkdownH1(markdown: "", title: effectiveTitle, replaceExisting: true)
                draft = NewNoteDraft(
                    directory: targetDirectory,
                    explicitPath: nil,
                    fallbackSlug: WorkspacePath.slugify(effectiveTitle),
                    initialMarkdown: markdown,
                    displayTitle: effectiveTitle
                )
            } else {
                draft = .blank(inDirectory: targetDirectory)
            }
            opened = environment.openNewDraft(draft, input.disposition, input.sourcePaneID)
        }
        return opened ? .executed() : .unavailable(reason: "Could not open the note draft in the requested pane.")
    }

    @discardableResult
    func dispatchCommandTargetSync(
        _ target: CommandTarget,
        invocation: CommandInvocationInput,
        disposition: OpenDisposition? = nil,
        sourcePaneID: UUID? = nil,
        capturedContext: CommandPipelineRunner.SnapshotContext? = nil
    ) -> CommandDispatchResult {
        switch target {
        case .command(let id):
            if let capturedContext,
               let requirement = CommandRegistry.definition(for: target)?.contextRequirement,
               requirement != .none {
                guard let originalPath = capturedContext.logicalPath,
                      environment.currentSelectedLogicalPath().map({ CanonicalLogicalPath($0) }) == CanonicalLogicalPath(originalPath) else {
                    return .unavailable(reason: "The note active when this command started is no longer selected.")
                }
                if requirement == .editorSelection,
                   capturedContext.selection == nil || store.pluginHost.liveEditorSelection != capturedContext.selection {
                    return .unavailable(reason: "The command has no matching editor selection.")
                }
            }
            if let reason = CommandRegistry.builtInsByID[id]?.availability?.unavailableReason(
                hasWindow: true,
                capabilities: environment.commandMenuCapabilities
            ) {
                return .unavailable(reason: reason)
            }
            if id == CommandID.launcher {
                if launcherSession.isOpen {
                    launcherSession.dismiss()
                } else {
                    launcherSession.open()
                }
                return .executed(nil)
            }
            // Dismiss any open Launcher before executing non-launcher commands.
            if launcherSession.isOpen {
                launcherSession.dismiss()
            }
            return dispatchBuiltInSyncCommand(
                id: id,
                target: target,
                disposition: disposition,
                sourcePaneID: sourcePaneID,
                capturedContext: capturedContext
            )

        case .parameterizedCommand, .pipeline:
            return .unavailable(reason: "This command requires asynchronous dispatch")

        case .path(let canonicalPath):
            switch store.resolveTarget(forLogicalPath: canonicalPath.rawValue) {
            case .note(let storagePath, let isArchived) where !isArchived:
                launcherSession.dismiss()
                environment.openEntry(storagePath, false, disposition, sourcePaneID)
                return .executed(nil)
            case .root:
                launcherSession.dismiss()
                if let startPath = store.resolvedStartPageStoragePath {
                    environment.openEntry(startPath, false, disposition, sourcePaneID)
                }
                return .executed(nil)
            case .virtualPlugin(let logicalPath):
                launcherSession.dismiss()
                environment.openEntry(logicalPath, false, disposition, nil)
                return .executed(nil)
            case .folder:
                launcherSession.open(LauncherPresentationState(
                    spec: LauncherPresetSpec(tab: .paths, pathScope: LauncherPathScope(path: canonicalPath), query: ""),
                    querySelection: .end,
                    selectionToken: UUID(),
                    composition: nil
                ))
                return .executed(nil)
            case .note, .missing, .storageCollision, .invalidPath:
                environment.showToast("Target not found: \(canonicalPath.rawValue)")
                return .staleTarget(label: canonicalPath.rawValue)
            }

        case .scopedCommand:
            if let cmd = catalog.resolveLauncherCommand(for: target) {
                launcherSession.dismiss()
                cmd.perform(invocation.stringArgument(NewNoteCommandArgs.title), disposition)
                return .executed(nil)
            }
            let label = KeymapStore.shared.title(for: target)
            environment.showToast("Target not found: \(label)")
            return .staleTarget(label: label)

        case .launcherPreset(let id):
            guard let preset = KeymapStore.shared.preset(id: id) else {
                let label = KeymapStore.shared.title(for: target)
                environment.showToast("Preset not found: \(label)")
                return .staleTarget(label: label)
            }
            launcherSession.open(LauncherPresentationState(
                spec: preset.spec,
                querySelection: .end,
                selectionToken: UUID(),
                composition: nil
            ))
            return .executed(nil)
        }
    }

    private func dispatchBuiltInSyncCommand(
        id: String,
        target: CommandTarget,
        disposition: OpenDisposition?,
        sourcePaneID: UUID?,
        capturedContext: CommandPipelineRunner.SnapshotContext?
    ) -> CommandDispatchResult {
        switch id {
        case CommandID.newTemplate:
            let directory = capturedContext == nil ? environment.activeNewNoteDirectory() : capturedContext?.creationDirectory
            guard let directory else { return .unavailable(reason: "The original note location is unavailable.") }
            return environment.createNewTemplate(nil, directory)
        case CommandID.saveNote:
            environment.saveActiveNote()
            return .executed(nil)
        case CommandID.insertInlineView, CommandID.insertKanbanColumn:
            let kind: DocumentBlockKind = id == CommandID.insertInlineView ? .inlineView : .kanbanColumn
            let accepted = environment.sendDocumentBlockRequest(kind)
            return accepted ? .executed(nil) : .unavailable(reason: "Open an editable note to insert a View")
        case CommandID.searchWorkspace:
            environment.openSearch(nil, true)
            return .executed(nil)
        case CommandID.goHome:
            if let startPath = store.resolvedStartPageStoragePath {
                environment.openEntry(startPath, false, disposition, sourcePaneID)
            }
            return .executed(nil)
        #if !targetEnvironment(macCatalyst)
        case CommandID.settings:
            environment.openSettings()
            return .executed(nil)
        #endif
        case CommandID.resetAllHotkeys:
            environment.confirmResetAllHotkeys()
            return .executed(nil)
        #if !targetEnvironment(macCatalyst)
        case CommandID.addDevice:
            guard let openAddDevice = environment.openAddDevice else { return .unavailable(reason: "Device pairing unavailable") }
            openAddDevice()
            return .executed(nil)
        #endif
        case CommandID.back:
            environment.goBackInSidebar()
            return .executed(nil)
        case CommandID.forward:
            environment.goForwardInSidebar()
            return .executed(nil)
        case CommandID.toggleHiddenPaths:
            store.toggleShowHiddenPaths()
            return .executed(nil)
        case CommandID.focusLocationBar:
            guard let action = environment.focusLocationBarAction else { return .unavailable(reason: "Location bar unavailable") }
            action()
            return .executed(nil)
        case CommandID.toggleSidebar:
            guard let action = environment.macToggleSidebarAction else { return .unavailable(reason: "Sidebar unavailable") }
            action()
            return .executed(nil)
        case CommandID.toggleProperties:
            guard let action = environment.macTogglePropertiesAction else { return .unavailable(reason: "Properties unavailable") }
            action()
            return .executed(nil)
        case CommandID.newTab:
            guard let action = environment.macNewTabAction else { return .unavailable(reason: "Tabs unavailable") }
            action()
            return .executed(nil)
        case CommandID.reopenClosedTab:
            guard let action = environment.macReopenClosedTabAction else { return .unavailable(reason: "No recently closed tab") }
            action()
            return .executed(nil)
        case CommandID.newBrowserTab:
            guard environment.openBrowserTabAction != nil else { return .unavailable(reason: "Browser tabs unavailable") }
            environment.openInAppBrowser(WorkspacePath.blankBrowserURL, disposition)
            return .executed(nil)
        case CommandID.previousTab:
            guard let action = environment.macPreviousTabAction else { return .unavailable(reason: "Tabs unavailable") }
            action()
            return .executed(nil)
        case CommandID.nextTab:
            guard let action = environment.macNextTabAction else { return .unavailable(reason: "Tabs unavailable") }
            action()
            return .executed(nil)
        case CommandID.splitVertically:
            guard let action = environment.macSplitVerticallyAction else { return .unavailable(reason: "Split unavailable") }
            action()
            return .executed(nil)
        case CommandID.splitHorizontally:
            guard let action = environment.macSplitHorizontallyAction else { return .unavailable(reason: "Split unavailable") }
            action()
            return .executed(nil)
        case CommandID.openInNewWindow:
            #if targetEnvironment(macCatalyst)
            let pane = layoutController.activePane
            environment.openTargetInDetachedWindow?(pane.selection, false, pane.webTitle)
            return .executed(nil)
            #else
            return .unavailable(reason: "Detached windows unavailable")
            #endif
        case CommandID.close:
            if let action = environment.macClosePaneOrTabAction {
                action()
                return .executed(nil)
            }
            #if targetEnvironment(macCatalyst)
            if !environment.showsSidebar,
               ActiveSceneTracker.shared.closeWindow(sceneID: commandBridge.registeredSceneID ?? windowSceneID) {
                return .executed(nil)
            }
            return .unavailable(reason: "Nothing open to close")
            #else
            return .unavailable(reason: "Close unavailable")
            #endif
        case CommandID.focusPaneLeft:
            guard let action = environment.macFocusPaneAction else { return .unavailable(reason: "Split panes unavailable") }
            action(.left)
            return .executed(nil)
        case CommandID.focusPaneRight:
            guard let action = environment.macFocusPaneAction else { return .unavailable(reason: "Split panes unavailable") }
            action(.right)
            return .executed(nil)
        case CommandID.focusPaneUp:
            guard let action = environment.macFocusPaneAction else { return .unavailable(reason: "Split panes unavailable") }
            action(.up)
            return .executed(nil)
        case CommandID.focusPaneDown:
            guard let action = environment.macFocusPaneAction else { return .unavailable(reason: "Split panes unavailable") }
            action(.down)
            return .executed(nil)
        case CommandID.layoutNew:
            launcherSession.dismiss()
            environment.presentNewLayoutSheet(nil)
            return .executed(nil)
        case CommandID.layoutEditCurrent:
            launcherSession.dismiss()
            environment.presentEditCurrentLayout()
            return .executed(nil)
        case CommandID.layoutDeleteCurrent:
            guard !layoutController.activeLayoutID.isDefault else {
                return .unavailable(reason: "Default layout cannot be deleted")
            }
            launcherSession.dismiss()
            environment.confirmDeleteCurrentLayout()
            return .executed(nil)
        default:
            if let targetLayoutID = CommandID.layoutID(forSwitchCommand: id) {
                launcherSession.dismiss()
                environment.selectLayout(targetLayoutID)
                return .executed(nil)
            }
            if let editorAction = CommandID.editorAction(for: id) {
                if environment.activeEditorTarget.perform(editorAction) {
                    return .executed(nil)
                }
                return .unavailable(reason: "Open an editable note to run editor commands")
            }
            if let tabIdx = CommandID.tabIndex(for: id) {
                guard let action = environment.macSelectTabAtIndexAction else { return .unavailable(reason: "Tabs unavailable") }
                action(tabIdx)
                return .executed(nil)
            }
            if capturedContext == nil,
               let cmd = catalog.globalCommand(for: target) {
                cmd.perform(nil, disposition)
                return .executed(nil)
            }
            let label = KeymapStore.shared.title(for: target)
            environment.showToast("Command unavailable: \(label)")
            return .unavailable(reason: label)
        }
    }
}

extension WorkspaceRootView {
    var commandMenuCapabilities: CommandMenuCapabilities {
        CommandMenuCapabilities(
            hasActiveWorkspace: true,
            canGoBack: canGoBack,
            canGoForward: canGoForward,
            hasNewContact: true,
            hasNewView: true,
            hasNewTab: macNewTabAction != nil,
            hasReopenClosedTab: macReopenClosedTabAction != nil,
            hasNewBrowserTab: openBrowserTabAction != nil,
            hasSplitVertically: macSplitVerticallyAction != nil,
            hasSplitHorizontally: macSplitHorizontallyAction != nil,
            hasClosePaneOrTab: macClosePaneOrTabAction != nil,
            hasFocusPane: macFocusPaneAction != nil,
            hasPreviousTab: macPreviousTabAction != nil,
            hasNextTab: macNextTabAction != nil,
            hasSelectTabAtIndex: macSelectTabAtIndexAction != nil,
            hasToggleSidebar: macToggleSidebarAction != nil,
            hasToggleProperties: macTogglePropertiesAction != nil,
            hasToggleHiddenPaths: true,
            isShowingHiddenPaths: store.showHiddenPaths,
            isLauncherOpen: isLauncherOpen,
            hasFocusLocationBar: focusLocationBarAction != nil,
            canEditActiveNote: activeEditorTarget.canEdit,
            canFormatProse: activeEditorTarget.canFormatProse,
            canTakePhoto: activeEditorTarget.canTakePhoto,
            isEditorToolbarVisible: EditorPreferencesStore.shared.toolbarPlacement.isVisible
        )
    }

    var activeNotePathForCommands: String? {
        if !usesSidebarNavigation {
            if let last = compactNavPath.last {
                switch last {
                case .file(let path, _, _):
                    return store.exists(path) ? path : nil
                case .newDraft, .search, .web:
                    return nil
                }
            }
            switch sidebarSelection ?? (store.defaultSelection) {
            case .note(let path):
                return store.exists(path) ? path : nil
            case .empty, .newDraft, .search, .web, .pluginPane, .pendingURI, .whatsNew, .pendingUpdates:
                return nil
            }
        }

        if let last = splitDetailNavPath.last {
            switch last {
            case .file(let path, _, _):
                return store.exists(path) ? path : nil
            case .newDraft, .search, .web:
                return nil
            }
        }

        let currentSelection: WorkspaceSidebarSelection
        #if targetEnvironment(macCatalyst)
        currentSelection = layoutController.activeSelection
        #else
        currentSelection = sidebarSelection ?? (store.defaultSelection)
        #endif

        switch currentSelection {
        case .note(let path):
            return store.exists(path) ? path : nil
        case .empty, .newDraft, .search, .web, .pluginPane, .pendingURI, .whatsNew, .pendingUpdates:
            return nil
        }
    }

    var isShowingNewDraftForCommands: Bool {
        if !usesSidebarNavigation {
            if let last = compactNavPath.last {
                if case .newDraft = last { return true }
                return false
            }
            if case .newDraft = (sidebarSelection ?? (store.defaultSelection)) { return true }
            return false
        }
        if let last = splitDetailNavPath.last {
            if case .newDraft = last { return true }
            return false
        }
        let currentSelection: WorkspaceSidebarSelection
        #if targetEnvironment(macCatalyst)
        currentSelection = layoutController.activeSelection
        #else
        currentSelection = sidebarSelection ?? (store.defaultSelection)
        #endif
        if case .newDraft = currentSelection { return true }
        return false
    }

    func makeCommandDispatcher() -> WorkspaceSceneCommandDispatcher {
        let environment = WorkspaceCommandEnvironment(
            store: store,
            layoutController: layoutController,
            launcherSession: launcherSession,
            activeEditorTarget: activeEditorTarget,
            commandBridge: commandBridge,
            windowSceneID: windowSceneID,
            showsSidebar: showsSidebar,
            commandMenuCapabilities: commandMenuCapabilities,
            joinedGroups: joinedGroups,
            activeGroupLocation: activeGroupLocation,
            openAddDevice: openAddDevice,
            openGroupInNewWindow: openGroupInNewWindow,
            switchGroup: switchGroup,
            evictWebViews: { webViewPool.evictAll() },
            currentSelectedLogicalPath: { currentSelectedLogicalPath() },
            activeNotePathForCommands: { activeNotePathForCommands },
            activeNewNoteDirectory: { activeNewNoteDirectory },
            defaultScopedNewNoteDirectory: { defaultScopedNewNoteDirectory },
            commandCreationDirectory: { path, useActive in commandCreationDirectory(for: path, useActiveDirectory: useActive) },
            canInsertDocumentBlockInScene: { canInsertDocumentBlockInScene },
            openEntry: { path, autoFocus, disposition, sourcePaneID in
                openEntry(path, autoFocus: autoFocus, disposition: disposition, sourcePaneID: sourcePaneID)
            },
            openNewDraft: { draft, disposition, sourcePaneID in
                openNewDraft(draft, disposition: disposition, sourcePaneID: sourcePaneID)
            },
            openSearch: { tag, focusField in openSearch(tag: tag, focusField: focusField) },
            openSettings: openSettings,
            openInAppBrowser: { url, disposition in openInAppBrowser(url: url, disposition: disposition) },
            goBackInSidebar: { goBackInSidebar() },
            goForwardInSidebar: { goForwardInSidebar() },
            saveActiveNote: { saveActiveNote() },
            showToast: { showCommandPaletteToast($0) },
            presentNewContact: { dir, title in
                newContactTarget = CreationDirectoryTarget(directory: dir, initialTitle: title)
            },
            presentNewView: { dir, title in
                newViewTarget = CreationDirectoryTarget(directory: dir, initialTitle: title)
            },
            createNewTemplate: { scope, dir in createNewTemplate(in: scope, directory: dir) },
            startTemplateLaunch: { request, disposition, sourcePaneID in
                startTemplateLaunch(request, disposition: disposition, sourcePaneID: sourcePaneID)
            },
            presentNewLayoutSheet: { presentNewLayoutSheet(initialRootPath: $0) },
            presentEditCurrentLayout: {
                layoutEditorPresentation = LayoutEditorPresentation(
                    existingLayout: store.layout(id: layoutController.activeLayoutID),
                    initialRootPath: nil
                )
            },
            confirmDeleteCurrentLayout: { pendingDeleteLayoutID = layoutController.activeLayoutID },
            selectLayout: { selectLayout($0) },
            presentPageSettings: { commandPalettePageSettingsPath = $0 },
            confirmDeleteNote: { commandPaletteDeletePath = $0 },
            confirmResetAllHotkeys: { confirmingResetAllHotkeys = true },
            presentAlert: { commandPaletteAlertMessage = $0 },
            sendDocumentBlockRequest: { kind in
                let request = DocumentBlockRequest(kind)
                documentBlockRequests.send(request)
                return request.accepted
            },
            dismissLauncherBeforeCommand: { await dismissLauncherBeforeCommand() },
            prepareURICommandNavigation: { await prepareURICommandNavigation() },
            executeOpenURICommand: { input in await executeOpenURICommand(input: input) },
            executePipelineSteps: { steps, snapshot, isComposite in
                await executePipelineSteps(steps, snapshot: snapshot, isComposite: isComposite)
            },
            capturePipelineContext: { capturePipelineContext($0) },
            focusLocationBarAction: focusLocationBarAction,
            macToggleSidebarAction: macToggleSidebarAction,
            macTogglePropertiesAction: macTogglePropertiesAction,
            macNewTabAction: macNewTabAction,
            macReopenClosedTabAction: macReopenClosedTabAction,
            openBrowserTabAction: openBrowserTabAction,
            macPreviousTabAction: macPreviousTabAction,
            macNextTabAction: macNextTabAction,
            macSplitVerticallyAction: macSplitVerticallyAction,
            macSplitHorizontallyAction: macSplitHorizontallyAction,
            macClosePaneOrTabAction: macClosePaneOrTabAction,
            macFocusPaneAction: macFocusPaneAction,
            macSelectTabAtIndexAction: macSelectTabAtIndexAction,
            openTargetInDetachedWindow: macOpenInNewWindowHandler
        )
        return WorkspaceSceneCommandDispatcher(environment: environment)
    }
}
