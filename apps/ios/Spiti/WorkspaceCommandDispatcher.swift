import Foundation
import NotesPeer
import SpitiPluginKit
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

@MainActor
struct WorkspaceCommandEnvironment {
    let store: WorkspaceStore
    let layoutController: WorkspaceLayoutController
    let launcherSession: LauncherSessionController
    let activeEditorTarget: ActiveEditorTarget
    let commandBridge: WorkspaceSceneCommandBridge
    let windowSceneID: String?
    let showsSidebar: Bool
    let commandMenuCapabilities: () -> CommandMenuCapabilities
    let joinedGroups: [JoinedGroupEntry]
    let activeGroupLocation: WorkspaceLocation
    let openAddDevice: (() -> Void)?
    let openGroupInNewWindow: ((JoinedGroupEntry) -> Void)?
    let openLayoutInNewWindow: ((WorkspaceLayoutID) -> Void)?
    let switchGroup: (JoinedGroupEntry) async throws -> Void
    let evictWebViews: () -> Void
    let currentSelectedLogicalPath: () -> String?
    let activeNotePathForCommands: () -> String?
    let activeNewNoteDirectory: () -> String
    let defaultScopedNewNoteDirectory: () -> String
    let commandCreationDirectory: (String?, Bool) -> String?
    let canInsertDocumentBlockInScene: () -> Bool
    let openEntry: (String, Bool, Disposition?, UUID?) -> NavigationPlacement
    let openNewDraft: (NewNoteDraft, Disposition?, UUID?) -> NavigationPlacement
    let openSearch: (String?, Bool) -> Void
    let openSettings: () -> Void
    let goBackInSidebar: () -> Bool
    let goForwardInSidebar: () -> Bool
    let saveActiveNote: () -> Void
    let showToast: (String) -> Void
    let presentNewContactAsync: (String, String, Disposition?, UUID?) async -> CreatedNoteResult?
    let presentNewViewAsync: (String, String, Disposition?, UUID?) async -> CreatedNoteResult?
    let startTemplateLaunch: (TemplateLaunchRequest, Disposition, UUID?) -> NavigationPlacement
    let presentNewLayoutAsync: (String?) async -> WorkspaceLayoutDefinition?
    let presentEditCurrentLayoutAsync: () async -> WorkspaceLayoutDefinition?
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
    let macReopenClosedTabAction: (() -> Bool)?
    let macPreviousTabAction: (() -> Bool)?
    let macNextTabAction: (() -> Bool)?
    let macSplitVerticallyAction: (() -> Bool)?
    let macSplitHorizontallyAction: (() -> Bool)?
    let macClosePaneOrTabAction: (() -> Void)?
    let macFocusPaneAction: ((SplitDirection) -> Bool)?
    let macSelectTabAtIndexAction: ((Int) -> Bool)?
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
            sceneID: commandBridge.registeredSceneID ?? ActiveSceneTracker.registrationID(for: windowSceneID)
        )
    }

    func executePinnedCommand(
        _ resolved: ResolvedPinnedCommand,
        contextNotePath: String? = nil,
        sourcePaneID: UUID? = nil,
        dispositionOverride: Disposition? = nil
    ) {
        let path = contextNotePath.map { store.pathCatalog.canonicalLogicalPath(forStorage: $0).authoredPath }
        var args: [String: CommandValue] = [:]
        if let dispositionOverride {
            args[CommandParameterID.disposition] = .string(dispositionOverride.wireValue)
        }
        Task { @MainActor in
            var input = CommandInvocationInput.interactive(logicalPath: path, arguments: args)
            input.sourcePaneID = sourcePaneID
            _ = await routeWorkspaceCommand(resolved.target, input: input)
        }
    }

    func executeComposedCommand(_ session: LauncherCommandSession) {
        let steps = session.toPipelineSteps()
        let validatePipeline = session.savedPipelineID != nil || steps.count > 1
        let snapshot = session.snapshot ?? environment.capturePipelineContext(.interactive())
        Task { @MainActor in
            _ = await environment.executePipelineSteps(steps, snapshot, validatePipeline)
        }
    }

    func workspaceObjectOutput(forStoragePath storagePath: String, placement: NavigationPlacement) -> CommandValue {
        let resolved = CommandOutputSchemas.noteLogicalPathAndURI(forStoragePath: storagePath, store: store)
        let pane = placement.paneID.flatMap { layoutController.paneHandle(for: $0) }
        return CommandOutputSchemas.workspaceObjectValue(path: resolved.path, uri: resolved.uri, pane: pane)
    }

    func activeSelectionOutput() -> CommandValue {
        #if targetEnvironment(macCatalyst)
        let paneID = layoutController.activePaneID
        let selection = layoutController.activeSelection
        let pane = layoutController.paneHandle(for: paneID)
        #else
        let selection = environment.currentSelectedLogicalPath().flatMap { store.pathCatalog.resolveStoragePath(forLogical: $0) }.map { WorkspaceSidebarSelection.note(path: $0) } ?? .empty
        let pane: String? = nil
        #endif
        let target = CommandOutputSchemas.selectionTarget(for: selection, store: store)
        return CommandOutputSchemas.workspaceObjectValue(path: target.path, uri: target.uri, pane: pane)
    }

    func activePaneOutput() -> CommandValue? {
        #if targetEnvironment(macCatalyst)
        guard let pane = layoutController.paneHandle(for: layoutController.activePaneID) else { return nil }
        let target = CommandOutputSchemas.selectionTarget(for: layoutController.activeSelection, store: store)
        return CommandOutputSchemas.paneValue(pane: pane, path: target.path, uri: target.uri)
        #else
        return nil
        #endif
    }

    func activeTabOutput() -> CommandValue {
        #if targetEnvironment(macCatalyst)
        let tab = layoutController.tabHandle(for: layoutController.activeTabID)
        let pane = layoutController.paneHandle(for: layoutController.activePaneID)
        let target = CommandOutputSchemas.selectionTarget(for: layoutController.activeSelection, store: store)
        return CommandOutputSchemas.tabValue(tab: tab, pane: pane, path: target.path, uri: target.uri)
        #else
        return CommandOutputSchemas.tabValue(tab: nil, pane: nil, path: nil, uri: nil)
        #endif
    }

    private func resolveDisposition(for commandID: String, arguments: [String: CommandValue]) -> Disposition? {
        CommandRegistry.builtInsByID[commandID]?.parameters.resolveDisposition(from: arguments)
    }

    private func creationFallbackDirectory(for input: CommandInvocationInput) -> (anchorScope: CanonicalLogicalPath?, fallbackDirectory: String?) {
        let contextScope = input.logicalPath.map { CanonicalLogicalPath($0) }
        let fallbackDirectory: String?
        if let execution = input.pipelineExecution {
            fallbackDirectory = execution.snapshot.creationDirectory
        } else if let logicalPath = input.logicalPath {
            switch store.resolveTarget(forLogicalPath: logicalPath) {
            case .root:
                fallbackDirectory = ""
            case .note(let storagePath, let isArchived) where !isArchived:
                fallbackDirectory = store.pathCatalog.resolveScope(forStorageOwner: storagePath).directory
            case .folder:
                fallbackDirectory = store.pathCatalog.resolveScope(CanonicalLogicalPath(logicalPath))?.directory
            default:
                fallbackDirectory = nil
            }
        } else {
            fallbackDirectory = input.allowsAmbientEditorContext
                ? environment.activeNewNoteDirectory()
                : environment.defaultScopedNewNoteDirectory()
        }
        let anchorScope = contextScope ?? fallbackDirectory.map { store.pathCatalog.scope(forStorageDirectory: $0) }
        return (anchorScope, fallbackDirectory)
    }

    private func openOrPublishDraft(
        _ draft: NewNoteDraft,
        disposition: Disposition?,
        input: CommandInvocationInput
    ) -> CommandDispatchResult {
        let shouldPublish = input.mode == .programmatic || input.pipelineExecution?.isMultiStep == true
        if shouldPublish {
            do {
                let draftPath = try store.createDraft(draft, initialMarkdown: draft.initialMarkdown)
                let publishedPath = try store.publishDraft(at: draftPath, preferredSlug: draft.fallbackSlug)
                input.pipelineExecution?.onFailure { [weak store] in
                    try? store?.softDelete(publishedPath)
                }
                let navPlacement = environment.openEntry(publishedPath, true, disposition, input.sourcePaneID)
                guard navPlacement.didOpen else {
                    try? store.softDelete(publishedPath)
                    return .unavailable(reason: "Could not open the created note in the requested pane.")
                }
                return .executed(workspaceObjectOutput(forStoragePath: publishedPath, placement: navPlacement))
            } catch {
                if input.mode == .interactive { environment.showToast(error.localizedDescription) }
                return .failed(reason: error.localizedDescription)
            }
        }
        let navPlacement = environment.openNewDraft(draft, disposition, input.sourcePaneID)
        guard navPlacement.didOpen else {
            return .unavailable(reason: "Could not open the note draft in the requested pane.")
        }
        let pane = navPlacement.paneID.flatMap { layoutController.paneHandle(for: $0) }
        return .executed(CommandOutputSchemas.workspaceObjectValue(path: nil, uri: nil, pane: pane))
    }

    func dispatchNewContactCommand(_ input: CommandInvocationInput) async -> CommandDispatchResult {
        let (anchorScope, fallbackDirectory) = creationFallbackDirectory(for: input)
        let directory: String
        switch store.commandCatalog.resolveCreationDirectory(
            boundArguments: input.arguments,
            anchorScope: anchorScope,
            fallbackDirectory: fallbackDirectory
        ) {
        case .directory(let dir): directory = dir
        case .unavailable(let reason): return .unavailable(reason: reason)
        }
        let initialTitle = input.stringArgument(NewNoteCommandArgs.title) ?? ""
        let disposition = resolveDisposition(for: CommandID.newContact, arguments: input.arguments)
        await environment.dismissLauncherBeforeCommand()
        guard let created = await environment.presentNewContactAsync(directory, initialTitle, disposition, input.sourcePaneID) else {
            return .unavailable(reason: "Cancelled")
        }
        return .executed(workspaceObjectOutput(forStoragePath: created.storagePath, placement: created.placement))
    }

    func dispatchNewViewCommand(_ input: CommandInvocationInput) async -> CommandDispatchResult {
        let (anchorScope, fallbackDirectory) = creationFallbackDirectory(for: input)
        let directory: String
        switch store.commandCatalog.resolveCreationDirectory(
            boundArguments: input.arguments,
            anchorScope: anchorScope,
            fallbackDirectory: fallbackDirectory
        ) {
        case .directory(let dir): directory = dir
        case .unavailable(let reason): return .unavailable(reason: reason)
        }
        let initialTitle = input.stringArgument(NewNoteCommandArgs.title) ?? ""
        let disposition = resolveDisposition(for: CommandID.newView, arguments: input.arguments)
        await environment.dismissLauncherBeforeCommand()
        guard let created = await environment.presentNewViewAsync(directory, initialTitle, disposition, input.sourcePaneID) else {
            return .unavailable(reason: "Cancelled")
        }
        return .executed(workspaceObjectOutput(forStoragePath: created.storagePath, placement: created.placement))
    }

    func dispatchNewTemplateCommand(_ input: CommandInvocationInput) -> CommandDispatchResult {
        let (anchorScope, fallbackDirectory) = creationFallbackDirectory(for: input)
        let directory: String
        switch store.commandCatalog.resolveCreationDirectory(
            boundArguments: input.arguments,
            anchorScope: anchorScope,
            fallbackDirectory: fallbackDirectory
        ) {
        case .directory(let dir): directory = dir
        case .unavailable(let reason): return .unavailable(reason: reason)
        }
        let disposition = resolveDisposition(for: CommandID.newTemplate, arguments: input.arguments)
        do {
            var draft = try store.prepareNewTemplateDraft(scope: nil, inDirectory: directory)
            if let title = input.stringArgument(NewNoteCommandArgs.title) {
                let updatedMarkdown = setLeadingMarkdownH1(markdown: draft.initialMarkdown, title: title, replaceExisting: true)
                draft = NewNoteDraft(
                    directory: draft.directory,
                    explicitPath: draft.explicitPath,
                    fallbackSlug: WorkspacePath.slugify(title),
                    initialMarkdown: updatedMarkdown,
                    displayTitle: title
                )
            }
            launcherSession.dismiss()
            return openOrPublishDraft(draft, disposition: disposition, input: input)
        } catch {
            if input.mode == .interactive { environment.showToast(error.localizedDescription) }
            return .failed(reason: error.localizedDescription)
        }
    }

    func dispatchNewNoteCommand(_ input: CommandInvocationInput) -> CommandDispatchResult {
        let (anchorScope, fallbackDirectory) = creationFallbackDirectory(for: input)
        let resolution = store.commandCatalog.resolveNewNote(
            boundArguments: input.arguments,
            anchorScope: anchorScope,
            fallbackDirectory: fallbackDirectory
        )
        let disposition = resolveDisposition(for: CommandID.newNote, arguments: input.arguments)
        switch resolution {
        case .unavailable(let reason):
            if input.mode == .interactive { environment.showToast(reason) }
            return .unavailable(reason: reason)
        case .template(let request):
            if !request.variables.isEmpty, input.mode == .programmatic || input.pipelineExecution?.isMultiStep == true {
                return .unavailable(reason: "This template requires values in the New Note dialog.")
            }
            launcherSession.dismiss()
            if request.variables.isEmpty,
               let draft = store.prepareDraft(for: request, variableValues: [:]) {
                return openOrPublishDraft(draft, disposition: disposition, input: input)
            }
            let navPlacement = environment.startTemplateLaunch(
                request,
                disposition ?? .currentPane,
                input.sourcePaneID
            )
            guard navPlacement.didOpen else {
                return .unavailable(reason: "Could not open the note draft in the requested pane.")
            }
            let pane = navPlacement.paneID.flatMap { layoutController.paneHandle(for: $0) }
            return .executed(CommandOutputSchemas.workspaceObjectValue(path: nil, uri: nil, pane: pane))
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
            return openOrPublishDraft(draft, disposition: disposition, input: input)
        }
    }

    func dispatchPathActionCommand(id: String, input: CommandInvocationInput) async -> CommandDispatchResult {
        let rawPath = input.stringArgument(PathActionCommandArgs.path)
            ?? input.logicalPath
            ?? environment.activeNotePathForCommands().map { store.pathCatalog.canonicalLogicalPath(forStorage: $0).authoredPath }
        guard let rawPath,
              let storagePath = store.pathCatalog.resolveStoragePath(forLogical: rawPath),
              store.exists(storagePath) else {
            return .unavailable(reason: "No target note available.")
        }
        launcherSession.dismiss()
        let currentLayoutID = layoutController.activeLayoutID
        switch id {
        case CommandID.togglePinNote:
            let pinned = store.isPinned(path: storagePath, in: currentLayoutID)
            do {
                try store.setPinned(!pinned, path: storagePath, in: currentLayoutID)
                environment.showToast(pinned ? "Note unpinned" : "Note pinned")
                return .executed(nil)
            } catch {
                environment.presentAlert(error.localizedDescription)
                return .failed(reason: error.localizedDescription)
            }
        case CommandID.pageSettings:
            environment.presentPageSettings(storagePath)
            return .executed(nil)
        case CommandID.copyURI:
            guard let uri = CommandOutputSchemas.workspaceURI(
                forLogicalPath: store.pathCatalog.canonicalLogicalPath(forStorage: storagePath).authoredPath,
                store: store
            ) else {
                return .failed(reason: "Could not format canonical URI for note.")
            }
            #if canImport(UIKit)
            UIPasteboard.general.string = uri
            #endif
            environment.showToast("Copied URI")
            return .executed(.string(uri))
        case CommandID.copyFullPath:
            let fullPath = store.markdownFolderURL.appendingPathComponent(storagePath).path
            #if canImport(UIKit)
            UIPasteboard.general.string = fullPath
            #endif
            environment.showToast("Copied absolute path")
            return .executed(.string(fullPath))
        case CommandID.copyMarkdown:
            let content = store.text(for: storagePath)
            #if canImport(UIKit)
            UIPasteboard.general.string = content
            #endif
            environment.showToast("Copied Markdown content")
            return .executed(.string(content))
        case CommandID.archiveNote:
            guard store.canArchive(path: storagePath) else {
                return .unavailable(reason: "Note cannot be archived.")
            }
            let isArchived = store.isDirectlyArchived(path: storagePath)
            do {
                try store.setArchived(!isArchived, path: storagePath)
                environment.showToast(isArchived ? "Note unarchived" : "Note archived")
                return .executed(nil)
            } catch {
                environment.presentAlert(error.localizedDescription)
                return .failed(reason: error.localizedDescription)
            }
        case CommandID.deleteNote:
            environment.confirmDeleteNote(storagePath)
            return .executed(nil)
        default:
            return .unavailable(reason: "Unknown path action: \(id)")
        }
    }

    func dispatchLauncherOpenCommand(_ input: CommandInvocationInput) -> CommandDispatchResult {
        let tabArg = input.stringArgument(LauncherCommandArgs.tab)
        let scopeArg = input.stringArgument(LauncherCommandArgs.scope)
        let queryArg = input.stringArgument(LauncherCommandArgs.query)
        let hasExplicitArguments = (tabArg != nil) || (scopeArg != nil) || (queryArg != nil)

        if !hasExplicitArguments {
            if launcherSession.isOpen {
                launcherSession.dismiss()
            } else {
                launcherSession.open()
            }
            return .executed(nil)
        }

        let resolvedTab: LauncherTab
        if let tabArg {
            guard let parsed = LauncherTab(wireValue: tabArg) else {
                return .failed(reason: "Unknown launcher tab: \(tabArg)")
            }
            resolvedTab = parsed
        } else {
            resolvedTab = scopeArg != nil ? .paths : .recent
        }

        let resolvedScope: CanonicalLogicalPath?
        if let scopeArg {
            let canonical = CanonicalLogicalPath(scopeArg)
            resolvedScope = canonical.isRoot ? nil : canonical
        } else {
            resolvedScope = nil
        }

        launcherSession.open(LauncherPresentationState(
            tab: resolvedTab,
            pathScope: resolvedScope,
            query: queryArg ?? "",
            querySelection: .end,
            selectionToken: UUID()
        ))
        return .executed(nil)
    }

    func dispatchBuiltInCommand(
        id: String,
        target: CommandTarget,
        invocation: CommandInvocationInput,
        capturedContext: CommandPipelineRunner.SnapshotContext?
    ) -> CommandDispatchResult {
        if let capturedContext,
           (invocation.pipelineStepIndex ?? 0) == 0,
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
            capabilities: environment.commandMenuCapabilities()
        ) {
            return .unavailable(reason: reason)
        }
        if launcherSession.isOpen {
            launcherSession.dismiss()
        }

        switch id {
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
            let disposition = resolveDisposition(for: CommandID.goHome, arguments: invocation.arguments)
            if let startPath = store.resolvedStartPageStoragePath {
                let navPlacement = environment.openEntry(startPath, false, disposition, invocation.sourcePaneID)
                return .executed(workspaceObjectOutput(forStoragePath: startPath, placement: navPlacement))
            }
            return .executed(CommandOutputSchemas.workspaceObjectValue(path: nil, uri: nil, pane: nil))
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
            return .executed(CommandOutputSchemas.pairingURIValue(uri: nil))
        #endif
        case CommandID.back:
            guard environment.goBackInSidebar() else { return .unavailable(reason: "No back history") }
            return .executed(activeSelectionOutput())
        case CommandID.forward:
            guard environment.goForwardInSidebar() else { return .unavailable(reason: "No forward history") }
            return .executed(activeSelectionOutput())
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
            if invocation.mode == .programmatic || invocation.pipelineExecution?.isMultiStep == true {
                #if targetEnvironment(macCatalyst)
                let tabID = layoutController.createTab(opening: .empty)
                invocation.pipelineExecution?.onFailure { [weak layoutController] in
                    layoutController?.closePendingTab(id: tabID)
                }
                let tab = layoutController.tabHandle(for: tabID)
                let pane = layoutController.paneHandle(for: layoutController.activePaneID)
                return .executed(CommandOutputSchemas.newTabValue(tab: tab, pane: pane))
                #else
                return .unavailable(reason: "Tabs unavailable")
                #endif
            }
            action()
            return .executed(CommandOutputSchemas.newTabValue(tab: nil, pane: nil))
        case CommandID.reopenClosedTab:
            guard let action = environment.macReopenClosedTabAction, action() else {
                return .unavailable(reason: "No recently closed tab")
            }
            return .executed(activeTabOutput())
        case CommandID.previousTab:
            guard let action = environment.macPreviousTabAction, action() else {
                return .unavailable(reason: "Tabs unavailable")
            }
            return .executed(activeTabOutput())
        case CommandID.nextTab:
            guard let action = environment.macNextTabAction, action() else {
                return .unavailable(reason: "Tabs unavailable")
            }
            return .executed(activeTabOutput())
        case CommandID.splitVertically:
            guard let action = environment.macSplitVerticallyAction, action(), let output = activePaneOutput() else {
                return .unavailable(reason: "Split unavailable")
            }
            return .executed(output)
        case CommandID.splitHorizontally:
            guard let action = environment.macSplitHorizontallyAction, action(), let output = activePaneOutput() else {
                return .unavailable(reason: "Split unavailable")
            }
            return .executed(output)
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
            guard let action = environment.macFocusPaneAction, action(.left), let output = activePaneOutput() else {
                return .unavailable(reason: "No pane to the left")
            }
            return .executed(output)
        case CommandID.focusPaneRight:
            guard let action = environment.macFocusPaneAction, action(.right), let output = activePaneOutput() else {
                return .unavailable(reason: "No pane to the right")
            }
            return .executed(output)
        case CommandID.focusPaneUp:
            guard let action = environment.macFocusPaneAction, action(.up), let output = activePaneOutput() else {
                return .unavailable(reason: "No pane above")
            }
            return .executed(output)
        case CommandID.focusPaneDown:
            guard let action = environment.macFocusPaneAction, action(.down), let output = activePaneOutput() else {
                return .unavailable(reason: "No pane below")
            }
            return .executed(output)
        case CommandID.layoutDeleteCurrent:
            guard !layoutController.activeLayoutID.isDefault else {
                return .unavailable(reason: "Default layout cannot be deleted")
            }
            launcherSession.dismiss()
            environment.confirmDeleteCurrentLayout()
            return .executed(nil)
        default:
            if let editorAction = CommandID.editorAction(for: id) {
                if environment.activeEditorTarget.perform(editorAction) {
                    return .executed(nil)
                }
                return .unavailable(reason: "Open an editable note to run editor commands")
            }
            if let tabIdx = CommandID.tabIndex(for: id) {
                guard let action = environment.macSelectTabAtIndexAction, action(tabIdx) else {
                    return .unavailable(reason: "Tab \(tabIdx + 1) is unavailable")
                }
                return .executed(activeTabOutput())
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
            canEditPersistedNote: activeEditorTarget.canEdit && activeNotePathForCommands != nil,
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
            case .empty, .newDraft, .search, .web, .pluginPane, .pendingURI:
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
        case .empty, .newDraft, .search, .web, .pluginPane, .pendingURI:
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
            commandMenuCapabilities: { commandMenuCapabilities },
            joinedGroups: joinedGroups,
            activeGroupLocation: activeGroupLocation,
            openAddDevice: openAddDevice,
            openGroupInNewWindow: openGroupInNewWindow,
            openLayoutInNewWindow: openLayoutInNewWindow,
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
            goBackInSidebar: { goBackInSidebar() },
            goForwardInSidebar: { goForwardInSidebar() },
            saveActiveNote: { saveActiveNote() },
            showToast: { showCommandPaletteToast($0) },
            presentNewContactAsync: { dir, title, disposition, sourcePaneID in
                await presentNewContactAndAwait(inDirectory: dir, initialTitle: title, disposition: disposition, sourcePaneID: sourcePaneID)
            },
            presentNewViewAsync: { dir, title, disposition, sourcePaneID in
                await presentNewViewAndAwait(inDirectory: dir, initialTitle: title, disposition: disposition, sourcePaneID: sourcePaneID)
            },
            startTemplateLaunch: { request, disposition, sourcePaneID in
                startTemplateLaunch(request, disposition: disposition, sourcePaneID: sourcePaneID)
            },
            presentNewLayoutAsync: { initialRootPath in
                await presentLayoutEditorAndAwait(existingLayout: nil, initialRootPath: initialRootPath)
            },
            presentEditCurrentLayoutAsync: {
                await presentLayoutEditorAndAwait(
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
            executePipelineSteps: { steps, snapshot, validatePipeline in
                await executePipelineSteps(steps, snapshot: snapshot, validatePipeline: validatePipeline)
            },
            capturePipelineContext: { capturePipelineContext($0) },
            focusLocationBarAction: focusLocationBarAction,
            macToggleSidebarAction: macToggleSidebarAction,
            macTogglePropertiesAction: macTogglePropertiesAction,
            macNewTabAction: macNewTabAction,
            macReopenClosedTabAction: macReopenClosedTabAction,
            macPreviousTabAction: macPreviousTabAction,
            macNextTabAction: macNextTabAction,
            macSplitVerticallyAction: macSplitVerticallyAction,
            macSplitHorizontallyAction: macSplitHorizontallyAction,
            macClosePaneOrTabAction: macClosePaneOrTabAction,
            macFocusPaneAction: macFocusPaneAction,
            macSelectTabAtIndexAction: macSelectTabAtIndexAction
        )
        return WorkspaceSceneCommandDispatcher(environment: environment)
    }
}
