#if targetEnvironment(macCatalyst)
import Foundation
import SpitiPluginKit

extension WorkspacePool {
    /// Registers app-scoped commands owned by `WorkspacePool` (`app.add-device`) into
    /// `WorkspaceCommandRouter` so CLI, hooks, and UI share one authoritative handler.
    func registerPoolAppCommands() {
        WorkspaceCommandRouter.shared.openOwnedURI = { [weak self] route, disposition, activate in
            guard let self else { return .unavailable(reason: "Workspace unavailable") }
            let response = await self.openOwnedURI(route, disposition: disposition, activate: activate)
            if response.ok { return .executed(response.result) }
            let reason = response.error ?? "Could not open the workspace link"
            return response.unavailable ? .unavailable(reason: reason) : .failed(reason: reason)
        }
        WorkspaceCommandRouter.shared.registerAppCommand(
            AppCommandRegistration(
                id: CommandID.addDevice,
                executionMode: "headless",
                producesOutput: true,
                isAvailable: { true },
                unavailableReason: { nil },
                perform: { [weak self] input in
                    guard let self else {
                        return .unavailable(reason: "Workspace pool unavailable")
                    }
                    if input.mode == .programmatic {
                        let resp = await self.startHeadlessDevicePairingOffer(activate: false)
                        if resp.ok {
                            return .executed(resp.result)
                        }
                        return resp.unavailable
                            ? .unavailable(reason: resp.error ?? "Unavailable")
                            : .failed(reason: resp.error ?? "Failed to start device pairing")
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
            invocationContext: command.invocationContext
        )

        if let groupID = command.workspaceGroupID, !router.isAppScopedCommand(command.id) {
            if router.sceneID(forWorkspaceGroup: groupID) == nil,
               command.activate, let location = groupRegistry.entry(forGroupID: groupID)?.location,
               router.openWorkspaceWindowIfAvailable(location) {
                _ = await router.waitForWorkspaceGroup(groupID)
            }
            guard let sceneID = router.sceneID(forWorkspaceGroup: groupID) else {
                return .unavailable("No command window for the requested workspace.")
            }
            input.workspaceGroupID = groupID
            let result = await router.dispatch(target, input: input, sceneID: sceneID)
            return finishCommand(result, activate: command.activate)
        }

        // Foreground window-scoped commands open one workspace window if none is open and wait for readiness.
        if !router.hasActiveDispatcher && !router.isAppScopedCommand(command.id) {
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

    private func finishCommand(_ result: CommandDispatchResult, activate: Bool = false) -> MacAppCommandResponse {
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
        _ route: WorkspaceOwnedURI, disposition: OpenDisposition?, activate: Bool
    ) async -> MacAppCommandResponse {
        switch route {
        case .folder(let folderLink):
            return await handleOpenFolderCommand(MacAppOpenFolderCommand(
                folder: folderLink.folderPath,
                path: folderLink.relativePath,
                createIfMissing: folderLink.createIfMissing,
                disposition: disposition ?? folderLink.disposition,
                activate: activate
            ))
        case .note(let noteLink):
            return await routeNoteDeepLink(
                noteLink.withDisposition(disposition ?? noteLink.disposition),
                activate: activate
            )
        case .invitation(let url):
            switch await ensurePrimaryWindow(activate: activate) {
            case .ready(let id):
                pendingIncomingURL = PendingIncomingURL(windowID: id, url: url, activate: activate)
                if activate {
                    MacAppCommandServer.activateApplication()
                }
                return .success
            case .failed(let reason):
                return .failure(reason)
            }
        }
    }

    func handleOpenURICommand(_ command: MacAppOpenURICommand) async -> MacAppCommandResponse {
        if let url = URL(string: command.uri), let route = WorkspaceOwnedURI(url: url) {
            return await openOwnedURI(route, disposition: command.disposition, activate: command.activate)
        }

        if primaryFallbackWindowID() == nil {
            let location = lastActiveLocation
            var session = cachedSession(for: location)
            if session == nil {
                session = try? await openSession(for: location, priority: .userInitiated)
            }
            let resolved = if let host = session?.store.pluginHost {
                WorkspaceNavigator.resolveURL(command.uri, pluginHost: host)
            } else {
                WorkspaceNavigator.resolveURL(command.uri)
            }
            guard let resolved else {
                return .failure("Invalid URI: \(command.uri)")
            }
            if resolved.destination == .system {
                let result = await WorkspaceNavigator.executeSystemURICommand(
                    resolved, disposition: command.disposition, using: openSystemURL
                )
                return finishCommand(result)
            }
        }

        let windowID: UUID
        switch await ensurePrimaryWindow(activate: command.activate) {
        case .ready(let id):
            windowID = id
        case .failed(let reason):
            return .failure(reason)
        }
        guard let sceneID = await waitForCommandScene(windowID: windowID) else {
            return .unavailable("Requested workspace window is unavailable")
        }
        var input = CommandInvocationInput.programmatic(
            arguments: ["uri": .string(command.uri)],
            disposition: command.disposition
        )
        input.defaultBrowserDisposition = WorkspaceNavigator.browserDefaultDisposition
        let result = await commandRouter.dispatch(.command(id: CommandID.openURI), input: input, sceneID: sceneID)
        let openedPane = result.returnedValue?.field("pane")?.stringValue != nil
        return finishCommand(result, activate: command.activate && openedPane)
    }
}
#endif
