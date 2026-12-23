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
                title: "Add Device",
                description: "Start a device pairing session and return the pairing link",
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
            disposition: BuiltInExecutableCommands.parseDisposition(command.arguments["disposition"]?.stringValue)
        )

        // Foreground window-scoped commands open one workspace window if none is open and wait for readiness.
        let isRegisteredAppCmd = command.id == CommandID.newWindow
            || command.id == CommandID.openFolder
            || command.id == CommandID.settings
            || command.id == CommandID.addDevice
        if !router.hasActiveDispatcher && !isRegisteredAppCmd {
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

        if let folderLink = SpitiFolderDeepLink(url: url) {
            return await handleOpenFolderCommand(MacAppOpenFolderCommand(
                folder: folderLink.folderPath,
                path: folderLink.relativePath,
                createIfMissing: folderLink.createIfMissing,
                disposition: command.disposition ?? folderLink.disposition,
                activate: command.activate
            ))
        }

        if let noteLink = SpitiNoteDeepLink(url: url) {
            let merged = noteLink.withDisposition(command.disposition ?? noteLink.disposition)
            return await routeNoteDeepLink(merged, activate: command.activate)
        }

        if NotesInvite(url: url) != nil || DevicePairingLink(url: url) != nil {
            let windowID: UUID
            switch await ensurePrimaryWindow(activate: command.activate) {
            case .ready(let id):
                windowID = id
            case .failed(let message):
                return .failure(message)
            }
            pendingIncomingURL = PendingIncomingURL(
                windowID: windowID,
                url: url,
                activate: command.activate
            )
            if command.activate {
                MacAppCommandServer.activateApplication()
            }
            return .success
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
            let opened = await openSystemURL(resolved.url)
            return opened ? .success : .failure("No handler available for URI: \(command.uri)")

        case .browser, .plugin:
            if command.disposition == .newWindow {
                let windowID: UUID
                switch await ensurePrimaryWindow(activate: command.activate) {
                case .ready(let id):
                    windowID = id
                case .failed(let message):
                    return .failure(message)
                }
                let selection: WorkspaceSidebarSelection
                if case .plugin(let pane) = resolved.destination {
                    selection = .pluginPane(pane.descriptor)
                } else {
                    selection = .web(url: resolved.url.absoluteString)
                }
                pendingDetachedOpen = PendingDetachedOpen(
                    windowID: windowID,
                    target: DetachedWindowTarget(
                        location: targetLocation,
                        sidebarSelection: selection,
                        autoFocus: false
                    ),
                    activate: command.activate
                )
                if command.activate {
                    MacAppCommandServer.activateApplication()
                }
                return .success
            }

            // Route scene pane placement through the single unified `workspace.open-uri` command.
            let windowID: UUID
            switch await ensurePrimaryWindow(activate: command.activate) {
            case .ready(let id):
                windowID = id
            case .failed(let message):
                return .failure(message)
            }
            let router = commandRouter
            if !router.hasActiveDispatcher {
                let ready = await router.waitForActiveDispatcher(timeout: .seconds(5))
                guard ready else {
                    return .failure("Timed out waiting for workspace window to become ready")
                }
            }
            var args: [String: CommandValue] = ["uri": .string(resolved.url.absoluteString)]
            if let disp = command.disposition {
                args["disposition"] = .string(Self.dispositionArgumentString(disp))
            }
            let target = CommandTarget.command(id: CommandID.openURI, boundArguments: args)
            let runInput = CommandInvocationInput.programmatic(
                arguments: args,
                disposition: command.disposition
            )
            let dispatchResult: CommandDispatchResult
            if let sceneID = windowSceneIDs[windowID], let host = session?.store.pluginHost {
                dispatchResult = await host.withActiveScene(sceneID) {
                    await router.dispatch(target, input: runInput)
                }
            } else {
                dispatchResult = await router.dispatch(target, input: runInput)
            }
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

    private static func dispositionArgumentString(_ disposition: OpenDisposition) -> String {
        switch disposition {
        case .currentPane, .externalApp: return "current-pane"
        case .split(.right), .split(.left): return "split-right"
        case .split(.down), .split(.up): return "split-below"
        case .newTab: return "new-tab"
        case .backgroundTab: return "background-tab"
        case .newWindow: return "new-window"
        }
    }
}
#endif
