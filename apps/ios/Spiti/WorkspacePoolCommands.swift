#if targetEnvironment(macCatalyst)
import Foundation
import NotesPeer
import SpitiPluginKit
import UIKit

extension WorkspacePool {
    struct OpenedFolderWindow: Sendable {
        let windowID: UUID
        let sceneID: String?
        let folderURL: URL
    }

    struct OpenedFolderWindowError: LocalizedError, Sendable {
        let detail: String
        var errorDescription: String? { detail }
    }

    func openLocalFolderWindow(
        folderURL: URL,
        relativePath: String?,
        disposition: Disposition,
        activate: Bool,
        createIfMissing: Bool
    ) async -> Result<OpenedFolderWindow, OpenedFolderWindowError> {
        let opened: (location: WorkspaceLocation, session: WorkspaceSession, resolvedRelativePath: String?)
        do {
            opened = try await openLocalFolder(at: folderURL, relativePath: relativePath)
        } catch {
            return .failure(OpenedFolderWindowError(detail: error.localizedDescription))
        }

        let targetLocation = opened.location
        let normalizedLogicalPath: String? = {
            guard let raw = opened.resolvedRelativePath?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !raw.isEmpty else { return nil }
            return CanonicalLogicalPath(raw).authoredPath
        }()

        let existingWindowID = windowRegistry.primaryWindowID(for: targetLocation)
        let targetWindowID: UUID

        if let existingWindowID, disposition != .newWindow {
            targetWindowID = existingWindowID
        } else {
            if activate {
                SpitiMacAppDelegate.allowWindowCreation()
                MacMenuBarBridge.shared.activateApp()
            }
            if !commandRouter.openWorkspaceWindowIfAvailable(targetLocation) {
                let request = NewWindowOpenRequest()
                if !commandRouter.openNewWindowIfAvailable(request: request) {
                    UIApplication.shared.requestSceneSessionActivation(nil, userActivity: nil, options: nil, errorHandler: nil)
                }
            }
            if let readyWindowID = await windowRegistry.waitForWindow(at: targetLocation, timeout: .seconds(4)) {
                targetWindowID = readyWindowID
            } else if let fallback = primaryFallbackWindowID() {
                if let entry = groupRegistry.entry(forLocation: targetLocation) {
                    _ = try? await switchGroup(to: entry, in: fallback)
                    pendingWindowSwitch = PendingWindowSwitch(windowID: fallback, location: targetLocation)
                }
                targetWindowID = fallback
            } else {
                return .failure(OpenedFolderWindowError(detail: "Timed out opening a Spiti+ window for \(folderURL.lastPathComponent)."))
            }
        }

        let resolvedSceneID = await waitForCommandScene(windowID: targetWindowID)
        if let normalizedLogicalPath,
           let resolvedSceneID,
           let dispatcher = commandRouter.dispatcher(forSceneID: resolvedSceneID) {
            let folderDeepLink = SpitiFolderDeepLink(
                folderPath: folderURL.standardizedFileURL.path,
                relativePath: normalizedLogicalPath,
                createIfMissing: createIfMissing,
                disposition: disposition == .newWindow ? .currentPane : disposition
            )
            _ = await dispatcher.openResolvedFolder(folderDeepLink, dismissNavigationOverlays: activate)
        }

        if activate { MacMenuBarBridge.shared.activateApp() }
        return .success(OpenedFolderWindow(windowID: targetWindowID, sceneID: resolvedSceneID, folderURL: folderURL.standardizedFileURL))
    }

    /// Registers app-scoped commands owned solely by `WorkspacePool` on Mac:
    /// `app.add-device`, `workspace.open-folder`, and `workspace.open-uri`.
    func registerPoolAppCommands(openFolderPicker: (@MainActor () async -> CommandDispatchResult)? = nil) {
        commandRouter.registerAppCommand(
            AppCommandRegistration(
                id: CommandID.addDevice,
                executionMode: "headless",
                isAvailable: { true },
                unavailableReason: { nil },
                perform: { [weak self] input, sceneID, _ in
                    guard let self else {
                        return .unavailable(reason: "Workspace pool unavailable")
                    }
                    if input.mode == .programmatic || input.pipelineExecution?.isMultiStep == true {
                        return await self.startHeadlessDevicePairingOffer(
                            sceneID: sceneID, workspaceGroupID: input.workspaceGroupID
                        )
                    }
                    guard let windowID = self.focusedWindowID ?? self.primaryFallbackWindowID() else {
                        return .unavailable(reason: "No active workspace window")
                    }
                    self.pendingAddDeviceWindowID = windowID
                    return .executed(CommandOutputSchemas.pairingURIValue(uri: nil))
                }
            )
        )

        commandRouter.registerAppCommand(
            AppCommandRegistration(
                id: CommandID.openFolder,
                executionMode: "ui",
                isAvailable: { true },
                unavailableReason: { nil },
                perform: { [weak self] input, _, activate in
                    guard let self else {
                        return .unavailable(reason: "Workspace pool unavailable")
                    }
                    if let folderPath = input.stringArgument("folder") ?? input.stringArgument("path") {
                        let disposition = BuiltInExecutableCommands.openURI.parameters.resolveDisposition(from: input.arguments)
                            ?? .currentPane
                        switch await self.openLocalFolderWindow(
                            folderURL: URL(fileURLWithPath: folderPath, isDirectory: true),
                            relativePath: input.stringArgument("file"),
                            disposition: disposition,
                            activate: activate || input.mode == .interactive,
                            createIfMissing: input.arguments["create_if_missing"] == .bool(true)
                        ) {
                        case .success(let opened):
                            return .executed(CommandOutputSchemas.folderWindowValue(
                                window: ActiveSceneTracker.shared.windowHandle(for: opened.sceneID),
                                uri: opened.folderURL.absoluteString,
                                folder: opened.folderURL.path
                            ))
                        case .failure(let error):
                            return .failed(reason: error.localizedDescription)
                        }
                    }
                    if let openFolderPicker {
                        return await openFolderPicker()
                    }
                    return .unavailable(reason: "Folder picker unavailable")
                }
            )
        )

        commandRouter.registerAppCommand(
            AppCommandRegistration(
                id: CommandID.openURI,
                executionMode: "ui",
                isAvailable: { true },
                unavailableReason: { nil },
                perform: { [weak self] input, sceneID, activate in
                    guard let self else {
                        return .unavailable(reason: "Workspace pool unavailable")
                    }
                    return await self.dispatchMacOpenURI(input: input, sceneID: sceneID, activate: activate)
                }
            )
        )
    }

    private func dispatchMacOpenURI(
        input: CommandInvocationInput,
        sceneID: String?,
        activate: Bool
    ) async -> CommandDispatchResult {
        if let sceneID, let dispatcher = commandRouter.dispatcher(forSceneID: sceneID) {
            let result = await dispatcher.dispatch(.command(id: CommandID.openURI), input: input)
            if activate, OpenURIArguments.placedPane(result) {
                MacMenuBarBridge.shared.activateApp()
            }
            return result
        }
        let parsed: OpenURIArguments
        do {
            parsed = try OpenURIArguments(input.arguments)
        } catch {
            return .failed(reason: error.localizedDescription)
        }
        let address = WorkspaceURIAddress(parsed.uri)
        let receivingWindowID = sceneID.flatMap { windowRegistry.windowID(for: $0) }
        return await openExternalURI(
            address,
            disposition: parsed.explicitDisposition,
            activate: activate || input.mode == .interactive,
            receivingWindowID: receivingWindowID
        )
    }

    func handleCommandFile(_ request: MacCommandFileRequest) async -> MacAppCommandResponse {
        if request.operation == .copy {
            return await copyLocalCommandFile(request)
        }
        let location = WorkspaceLocation.localFolder(request.workspace)
        guard let entry = groupRegistry.entry(forLocation: location), entry.isLocalOnly else {
            return .unavailable("The requested local command workspace is unavailable.")
        }
        do {
            let session = try await openSession(for: location, priority: .utility)
            guard groupRegistry.entry(forLocation: location)?.isLocalOnly == true else {
                return .unavailable("The requested local command workspace is unavailable.")
            }
            let notes = session.store.notes
            let result = try await Task.detached(priority: .utility) {
                try Self.applyCommandFileRequest(request, to: notes)
            }.value
            switch request.operation {
            case .replace, .delete:
                if let path = request.path {
                    session.store.settings.commandFileDidChange(at: path)
                }
            case .create:
                session.store.pinnedCommandsRevisionTick += 1
            default:
                break
            }
            return .success(result: result)
        } catch {
            return .failure(String(describing: error))
        }
    }

    private func copyLocalCommandFile(_ request: MacCommandFileRequest) async -> MacAppCommandResponse {
        guard let destination = request.destination, let path = request.path,
              let revision = request.revision, let operationID = request.operationID else {
            return .failure("A destination, command path, read revision, and operation ID are required.")
        }
        let target = WorkspaceLocation.localFolder(destination)
        let origin = WorkspaceLocation.localFolder(request.workspace)
        guard groupRegistry.entry(forLocation: target)?.isLocalOnly == true else {
            return .unavailable("The requested destination workspace is unavailable.")
        }
        guard groupRegistry.entry(forLocation: origin)?.isLocalOnly == true else {
            return .unavailable("The requested local command workspace is unavailable.")
        }

        do {
            let destinationSession = try await openSession(for: target, priority: .utility)
            let sourceSession = try await openSession(for: origin, priority: .utility)
            guard groupRegistry.entry(forLocation: target)?.isLocalOnly == true,
                  groupRegistry.entry(forLocation: origin)?.isLocalOnly == true else {
                return .unavailable("The requested local command workspace is unavailable.")
            }
            let sourceNotes = sourceSession.store.notes
            let destinationNotes = destinationSession.store.notes
            let supportedLeaves = destinationSession.store.commandCatalog.allCommands().map(\.id)
            let copyID = try await Task.detached(priority: .utility) {
                try sourceNotes.copyLocalCommandFile(
                    path: path,
                    sourceRevision: revision,
                    destination: destinationNotes,
                    operation: operationID.uuidString,
                    supportedLeaves: supportedLeaves,
                    reviewedNotePaths: request.reviewedNotePaths ?? [:]
                )
            }.value
            destinationSession.store.pinnedCommandsRevisionTick += 1
            return .success(result: .object(["path": .string(copyID)]))
        } catch {
            return .failure(String(describing: error))
        }
    }

    private nonisolated static func applyCommandFileRequest(
        _ request: MacCommandFileRequest, to notes: LocalNotes
    ) throws -> CommandValue {
        let file: CommandFile
        switch request.operation {
        case .list:
            return .array(try notes.listCommandFiles().map(CommandValue.string))
        case .read:
            guard let path = request.path else {
                throw MacAppCommandError.invalidParameter("A command file path is required.")
            }
            file = try notes.readCommandFile(path: path)
        case .create:
            guard let operationID = request.operationID, let document = request.document else {
                throw MacAppCommandError.invalidParameter("An operation ID and command body are required.")
            }
            file = try notes.createCommandFile(operation: operationID.uuidString, body: document)
        case .replace:
            guard let path = request.path, let revision = request.revision, let document = request.document else {
                throw MacAppCommandError.invalidParameter("A command path, read revision, and document are required.")
            }
            file = try notes.replaceCommandFile(path: path, revision: revision, document: document)
        case .copy:
            throw MacAppCommandError.invalidParameter("Copy requires the destination workspace.")
        case .delete:
            guard let path = request.path, let revision = request.revision else {
                throw MacAppCommandError.invalidParameter("A command path and read revision are required.")
            }
            try notes.deleteCommandFile(path: path, revision: revision)
            return .object(["path": .string(path), "deleted": .bool(true)])
        }
        return .object([
            "path": .string(file.path),
            "revision": .string(file.revision),
            "document": .string(file.document),
        ])
    }

    func handleRunCommand(_ command: MacAppRunCommand) async -> MacAppCommandResponse {
        let router = commandRouter
        let target = CommandTarget.command(id: command.id)
        if let reason = router.preflightProgrammaticAdmission(for: target) {
            return .unavailable(reason)
        }
        var input = CommandInvocationInput.programmatic(
            logicalPath: command.path,
            arguments: command.arguments,
            invocationContext: command.invocationContext
        )

        let targetGroupID = command.workspaceGroupID
        if let targetGroupID, groupRegistry.entry(forGroupID: targetGroupID) == nil {
            return .unavailable("The requested workspace is not linked on this device.")
        }
        input.workspaceGroupID = targetGroupID
        input.allowPrompt = command.allowPrompt && command.activate

        if let localWorkspaceID = command.localWorkspaceID {
            guard targetGroupID == nil, WorkspaceCommandFileBridge.contains(command.id) else {
                return .failure("A local workspace requires a saved command ID and no linked workspace.")
            }
            return await runLocalSavedCommand(
                target, in: .localFolder(localWorkspaceID), input: input, activate: command.activate
            )
        }

        let destination = router.dispatchDestination(
            for: target, allowUnmanagedWindow: targetGroupID == nil
        )
        guard case .workspace = destination else {
            return finishCommand(
                await router.dispatch(target, input: input, activate: command.activate),
                activate: command.activate
            )
        }
        if let groupID = targetGroupID {
            if router.sceneID(forWorkspaceGroup: groupID) == nil,
               command.activate,
               let location = groupRegistry.entry(forGroupID: groupID)?.location,
               router.openWorkspaceWindowIfAvailable(location) {
                _ = await router.waitForWorkspaceGroup(groupID)
            }
            guard let sceneID = router.sceneID(forWorkspaceGroup: groupID) else {
                return .unavailable("No command window for the requested workspace.")
            }
            let result = await router.dispatch(target, input: input, sceneID: sceneID, activate: command.activate)
            return finishCommand(result, activate: command.activate)
        }

        // Foreground window-scoped commands bootstrap a correlated window if none is open.
        if !router.hasActiveDispatcher {
            if !command.activate {
                return .unavailable("No active workspace window")
            }
            let request = NewWindowOpenRequest()
            guard router.openNewWindowIfAvailable(request: request) else {
                return .failure("Failed to open workspace window")
            }
            let newSceneID = await router.waitForNewWindowRequest(request.requestID, timeout: .seconds(5))
            guard let newSceneID else {
                return .failure("Timed out waiting for workspace window to become ready")
            }
            let result = await router.dispatch(target, input: input, sceneID: newSceneID, activate: command.activate)
            return finishCommand(result, activate: command.activate)
        }

        let result = await router.dispatch(target, input: input, activate: command.activate)
        return finishCommand(result, activate: command.activate)
    }

    private func runLocalSavedCommand(
        _ target: CommandTarget, in location: WorkspaceLocation, input: CommandInvocationInput, activate: Bool
    ) async -> MacAppCommandResponse {
        guard groupRegistry.entry(forLocation: location)?.isLocalOnly == true else {
            return .unavailable("The requested local command workspace is unavailable.")
        }
        let windowID: UUID?
        if let existingWindowID = windowRegistry.primaryWindowID(for: location) {
            windowID = existingWindowID
        } else if activate, commandRouter.openWorkspaceWindowIfAvailable(location) {
            windowID = await windowRegistry.waitForWindow(at: location)
        } else {
            windowID = nil
        }
        guard let windowID, let sceneID = await waitForCommandScene(windowID: windowID),
              windowRegistry.location(for: windowID) == location,
              windowRegistry.sceneID(for: windowID) == sceneID,
              groupRegistry.entry(forLocation: location)?.isLocalOnly == true,
              let dispatcher = commandRouter.dispatcher(forSceneID: sceneID) else {
            return .unavailable("No command window for the requested local workspace.")
        }
        if input.allowPrompt,
           let session = UIApplication.shared.openSessions.first(where: { $0.persistentIdentifier == sceneID }) {
            UIApplication.shared.requestSceneSessionActivation(session, userActivity: nil, options: nil, errorHandler: nil)
        }
        return finishCommand(await dispatcher.dispatch(target, input: input), activate: activate)
    }

    func finishCommand(_ result: CommandDispatchResult, activate: Bool = false) -> MacAppCommandResponse {
        switch result {
        case .executed(let value):
            if activate {
                MacAppCommandServer.activateApplication()
            }
            return .success(result: value)
        case .unavailable(let reason):
            return .unavailable(reason)
        case .failed(let reason):
            return .failure(reason)
        case .staleTarget(let label):
            return .unavailable("Stale command target: \(label)")
        }
    }

    func openOwnedURI(
        _ route: WorkspaceOwnedURI,
        disposition: Disposition?,
        activate: Bool,
        receivingWindowID: UUID? = nil,
        existingNoteOnly: Bool = false
    ) async -> CommandDispatchResult {
        switch route {
        case .folder(let folderLink):
            switch await openLocalFolderWindow(
                folderURL: URL(fileURLWithPath: folderLink.folderPath, isDirectory: true),
                relativePath: folderLink.relativePath,
                disposition: disposition ?? folderLink.disposition ?? .currentPane,
                activate: activate,
                createIfMissing: folderLink.createIfMissing
            ) {
            case .success(let opened):
                return .executed(CommandOutputSchemas.workspaceObjectValue(
                    path: folderLink.relativePath,
                    uri: opened.folderURL.absoluteString,
                    pane: nil
                ))
            case .failure(let error):
                return .failed(reason: error.localizedDescription)
            }
        case .note(let noteLink):
            return await routeNoteDeepLink(
                noteLink.withDisposition(disposition ?? noteLink.disposition),
                activate: activate,
                receivingWindowID: receivingWindowID,
                existingNoteOnly: existingNoteOnly
            )
        case .groupInvite(let invite):
            switch await ensurePrimaryWindow(activate: activate) {
            case .ready(let id):
                pendingIncomingURL = PendingIncomingURL(windowID: id, url: invite.link, activate: activate)
                if activate {
                    MacMenuBarBridge.shared.activateApp()
                }
                return .executed(nil)
            case .failed(let reason):
                return .failed(reason: reason)
            }
        case .devicePairing(let pairing):
            switch await ensurePrimaryWindow(activate: activate) {
            case .ready(let id):
                pendingIncomingURL = PendingIncomingURL(windowID: id, url: pairing.link, activate: activate)
                if activate {
                    MacMenuBarBridge.shared.activateApp()
                }
                return .executed(nil)
            case .failed(let reason):
                return .failed(reason: reason)
            }
        }
    }

    func openExternalURI(
        _ address: WorkspaceURIAddress,
        disposition: Disposition?,
        activate: Bool,
        receivingWindowID: UUID? = nil
    ) async -> CommandDispatchResult {
        let destination = await WorkspaceNavigator.macAppURIDestination(
            address,
            hasWindow: receivingWindowID != nil || primaryFallbackWindowID() != nil,
            windowlessPluginHost: {
                let location = lastActiveLocation
                if let session = cachedSession(for: location) { return session.store.pluginHost }
                return try? await openSession(for: location, priority: .userInitiated).store.pluginHost
            }
        )
        switch destination {
        case .owned(let route):
            let outcome = await openOwnedURI(
                route, disposition: disposition, activate: activate, receivingWindowID: receivingWindowID
            )
            return OpenURIArguments.workspaceResult(uri: address.rawValue, outcome: outcome)
        case .system(let target):
            let outcome = await WorkspaceNavigator.openSystemTarget(
                target, disposition: disposition, using: openSystemURL
            )
            return OpenURIArguments.systemResult(outcome)
        case .invalid:
            if let receivingWindowID,
               let sceneID = await waitForCommandScene(windowID: receivingWindowID),
               let dispatcher = commandRouter.dispatcher(forSceneID: sceneID) {
                return await dispatcher.openResolvedURI(
                    address.rawValue,
                    disposition: disposition ?? .currentPane,
                    dismissNavigationOverlays: activate
                )
            }
            return .failed(reason: "Invalid URI: \(address.rawValue)")
        case .workspace:
            let windowID: UUID
            if let receivingWindowID {
                windowID = receivingWindowID
            } else {
                switch await ensurePrimaryWindow(activate: activate) {
                case .ready(let id): windowID = id
                case .failed(let reason): return .failed(reason: reason)
                }
            }
            guard let sceneID = await waitForCommandScene(windowID: windowID),
                  let dispatcher = commandRouter.dispatcher(forSceneID: sceneID) else {
                return .unavailable(reason: "Requested workspace window is unavailable")
            }
            let effectiveDisposition = disposition
                ?? address.defaultExternalDisposition?.defaultDisposition
                ?? .currentPane
            let result = await dispatcher.openResolvedURI(
                address.rawValue,
                disposition: effectiveDisposition,
                dismissNavigationOverlays: true
            )
            if activate, OpenURIArguments.placedPane(result) {
                MacMenuBarBridge.shared.activateApp()
            }
            return result
        }
    }
}
#endif
