#if targetEnvironment(macCatalyst)
import Foundation
import SpitiPluginKit

extension WorkspacePool {
    /// Registers app-scoped commands owned by `WorkspacePool` (`app.add-device`) into
    /// `WorkspaceCommandRouter` so CLI, hooks, and UI share one authoritative handler.
    func registerPoolAppCommands() {
        WorkspaceCommandRouter.shared.registerAppCommand(
            AppCommandRegistration(
                id: CommandID.addDevice,
                executionMode: "headless",
                scalarOutput: PluginCommandOutputField(
                    id: "uri", label: "Pairing URI", semanticType: .uri, mayBeMissing: true
                ),
                isAvailable: { true },
                unavailableReason: { nil },
                perform: { [weak self] input, sceneID in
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
                    return .executed(nil)
                }
            )
        )
    }

    func handleRunCommand(_ command: MacAppRunCommand) async -> MacAppCommandResponse {
        let router = commandRouter
        let target = CommandTarget.command(id: command.id)
        var input = CommandInvocationInput.programmatic(
            logicalPath: command.path,
            arguments: command.arguments,
            invocationContext: command.invocationContext,
            disposition: command.disposition
        )

        input.workspaceGroupID = command.workspaceGroupID
        let destination = router.dispatchDestination(
            for: target, allowUnmanagedWindow: command.workspaceGroupID == nil
        )
        guard case .workspace = destination else {
            return finishCommand(await router.dispatch(target, input: input), activate: command.activate)
        }
        if let groupID = command.workspaceGroupID {
            if router.sceneID(forWorkspaceGroup: groupID) == nil,
               command.activate, let location = groupRegistry.entry(forGroupID: groupID)?.location,
               router.openWorkspaceWindowIfAvailable(location) {
                _ = await router.waitForWorkspaceGroup(groupID)
            }
            guard let sceneID = router.sceneID(forWorkspaceGroup: groupID) else {
                return .unavailable("No command window for the requested workspace.")
            }
            let result = await router.dispatch(target, input: input, sceneID: sceneID)
            return finishCommand(result, activate: command.activate)
        }

        // Foreground window-scoped commands open one workspace window if none is open and wait for readiness.
        if !router.hasActiveDispatcher {
            if !command.activate {
                return .unavailable("No active workspace window")
            }
            guard router.openNewWindowIfAvailable() else {
                return .failure("Failed to open workspace window")
            }
            let registered = await router.waitForActiveDispatcher(timeout: .seconds(5))
            guard registered else {
                return .failure("Timed out waiting for workspace window to become ready")
            }
        }

        let result = await router.dispatch(target, input: input)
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

    func sceneCommandURIOpener(
        receivingWindowID: UUID
    ) -> (WorkspaceOwnedURI, OpenDisposition?, Bool) async -> CommandDispatchResult {
        { route, disposition, activate in
            await self.openOwnedURI(
                route, disposition: disposition, activate: activate,
                receivingWindowID: receivingWindowID, existingNoteOnly: false
            )
        }
    }

    private func openOwnedURI(
        _ route: WorkspaceOwnedURI, disposition: OpenDisposition?, activate: Bool,
        receivingWindowID: UUID? = nil, existingNoteOnly: Bool = false
    ) async -> CommandDispatchResult {
        switch route {
        case .folder(let folderLink):
            return await openLocalFolderWindow(
                folderURL: URL(fileURLWithPath: folderLink.folderPath, isDirectory: true),
                relativePath: folderLink.relativePath,
                disposition: disposition ?? folderLink.disposition,
                activate: activate,
                createIfMissing: folderLink.createIfMissing
            )
        case .note(let noteLink):
            return await routeNoteDeepLink(
                noteLink.withDisposition(disposition ?? noteLink.disposition),
                activate: activate,
                receivingWindowID: receivingWindowID,
                existingNoteOnly: existingNoteOnly
            )
        case .invitation(let url):
            switch await ensurePrimaryWindow(activate: activate) {
            case .ready(let id):
                pendingIncomingURL = PendingIncomingURL(windowID: id, url: url, activate: activate)
                if activate {
                    MacMenuBarBridge.shared.activateApp()
                }
                return .executed(nil)
            case .failed(let reason):
                return .failed(reason: reason)
            }
        }
    }

    func handleOpenURICommand(_ command: MacAppOpenURICommand) async -> MacAppCommandResponse {
        finishCommand(await openExternalURI(
            WorkspaceURIAddress(command.uri), disposition: command.disposition, activate: command.activate
        ))
    }

    func openExternalURI(
        _ address: WorkspaceURIAddress, disposition: OpenDisposition?, activate: Bool,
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
            guard let sceneID = await waitForCommandScene(windowID: windowID) else {
                return .unavailable(reason: "Requested workspace window is unavailable")
            }
            var input = CommandInvocationInput.programmatic(
                arguments: [OpenURIArguments.Parameter.uri.rawValue: .string(address.rawValue)],
                disposition: disposition ?? address.defaultExternalDisposition
            )
            input.dismissNavigationOverlays = true
            let result = await commandRouter.dispatch(
                .command(id: CommandID.openURI), input: input, sceneID: sceneID
            )
            if activate, OpenURIArguments.placedPane(result) {
                MacMenuBarBridge.shared.activateApp()
            }
            return result
        }
    }
}
#endif
