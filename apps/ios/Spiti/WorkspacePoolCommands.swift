#if targetEnvironment(macCatalyst)
import Foundation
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
        placement: PanePlacement,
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

        if let existingWindowID, placement.disposition != .newWindow {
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
                placement: placement.disposition == .newWindow ? PanePlacement(disposition: .currentPane) : placement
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
                        let placement = BuiltInExecutableCommands.openURI.parameters.resolvePlacement(from: input.arguments)
                            ?? PanePlacement(disposition: .currentPane)
                        switch await self.openLocalFolderWindow(
                            folderURL: URL(fileURLWithPath: folderPath, isDirectory: true),
                            relativePath: input.stringArgument("file"),
                            placement: placement,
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
            placement: parsed.explicitPlacement,
            activate: activate || input.mode == .interactive,
            receivingWindowID: receivingWindowID
        )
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

        // Resolve opaque `workspace_address` strictly at the GroupRegistry boundary.
        let targetGroupID: UUID?
        if let rawAddress = command.workspaceAddress {
            guard let address = SpitiWorkspaceAddress(wireHost: rawAddress),
                  let entry = groupRegistry.entry(forWorkspaceAddress: address) else {
                return .unavailable("Workspace '\(rawAddress)' is not linked on this device.")
            }
            targetGroupID = entry.groupID
        } else {
            targetGroupID = nil
        }
        input.workspaceGroupID = targetGroupID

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
        placement: PanePlacement?,
        activate: Bool,
        receivingWindowID: UUID? = nil,
        existingNoteOnly: Bool = false
    ) async -> CommandDispatchResult {
        switch route {
        case .folder(let folderLink):
            switch await openLocalFolderWindow(
                folderURL: URL(fileURLWithPath: folderLink.folderPath, isDirectory: true),
                relativePath: folderLink.relativePath,
                placement: placement ?? folderLink.placement ?? PanePlacement(disposition: .currentPane),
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
                noteLink.withPlacement(placement ?? noteLink.placement),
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
        placement: PanePlacement?,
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
                route, placement: placement, activate: activate, receivingWindowID: receivingWindowID
            )
            return OpenURIArguments.workspaceResult(uri: address.rawValue, outcome: outcome)
        case .system(let target):
            let outcome = await WorkspaceNavigator.openSystemTarget(
                target, placement: placement, using: openSystemURL
            )
            return OpenURIArguments.systemResult(outcome)
        case .invalid:
            if let receivingWindowID,
               let sceneID = await waitForCommandScene(windowID: receivingWindowID),
               let dispatcher = commandRouter.dispatcher(forSceneID: sceneID) {
                return await dispatcher.openResolvedURI(
                    address.rawValue,
                    placement: placement ?? PanePlacement(disposition: .currentPane),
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
            let effectivePlacement = placement
                ?? address.defaultExternalDisposition.map { PanePlacement(disposition: $0) }
                ?? PanePlacement(disposition: .currentPane)
            let result = await dispatcher.openResolvedURI(
                address.rawValue,
                placement: effectivePlacement,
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
