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
        let target = CommandTarget.command(id: command.id, boundArguments: command.arguments)
        let input = CommandInvocationInput.programmatic(
            logicalPath: command.path,
            arguments: command.arguments,
            invocationContext: command.invocationContext,
            disposition: OpenDisposition(wireValue: command.arguments["disposition"]?.stringValue)
        )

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
        switch result {
        case .executed(let value):
            if command.activate {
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
        guard let parsed = OpenableWorkspaceAddress.parse(command.uri) else {
            return .failure("Invalid URI: \(command.uri)")
        }
        let url: URL
        switch parsed {
        case .web(let web):
            url = web.url
        case .external(let externalURL):
            url = externalURL
        }

        if let route = WorkspaceOwnedURI(url: url) {
            return await openOwnedURI(route, disposition: command.disposition, activate: command.activate)
        }

        let targetLocation = focusedLocation ?? lastActiveLocation
        let session: WorkspaceSession?
        if let warm = cachedSession(for: targetLocation) {
            session = warm
        } else {
            session = try? await openSession(for: targetLocation, priority: .userInitiated)
        }

        guard let resolved = resolveWorkspaceURL(url.absoluteString, session?.store.pluginHost) else {
            return .failure("Invalid URI: \(command.uri)")
        }

        switch resolved.destination {
        case .system:
            if let scheme = resolved.url.scheme, OpenableWorkspaceAddress.isRegisteredAppScheme(scheme) {
                return .failure("Unsupported \(scheme):// URI: \(command.uri)")
            }
            let opened = await WorkspaceNavigator.openInSystem(resolved, using: openSystemURL)
            return opened ? .success : .failure("No handler available for URI: \(command.uri)")

        case .browser, .plugin:
            let windowID: UUID
            switch await ensurePrimaryWindow(activate: command.activate) {
            case .ready(let id):
                windowID = id
            case .failed(let message):
                return .failure(message)
            }
            let router = commandRouter
            var args: [String: CommandValue] = ["uri": .string(resolved.url.absoluteString)]
            if let disposition = command.disposition?.wireValue {
                args["disposition"] = .string(disposition)
            }
            let target = CommandTarget.command(id: CommandID.openURI, boundArguments: args)
            var runInput = CommandInvocationInput.programmatic(
                arguments: args,
                disposition: command.disposition
            )
            runInput.resolvedURI = resolved
            let clock = ContinuousClock()
            let deadline = clock.now.advanced(by: .seconds(5))
            while windowSceneIDs[windowID] == nil, clock.now < deadline, !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(50))
            }
            guard let sceneID = windowSceneIDs[windowID],
                  await router.waitForActiveDispatcher(sceneID: sceneID, timeout: .seconds(5)) else {
                return .unavailable("Requested workspace window is unavailable")
            }
            let dispatchResult = await router.dispatch(target, input: runInput, sceneID: sceneID)
            switch dispatchResult {
            case .executed(let value):
                if command.activate {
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
    }
}
#endif
