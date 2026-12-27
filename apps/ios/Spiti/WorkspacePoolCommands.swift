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
        folderURL: URL, relativePath: String?, disposition: OpenDisposition?,
        activate: Bool, createIfMissing: Bool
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
            if raw.hasPrefix("/") { return SpitiNoteDeepLink.normalizePath(raw) }
            if let normalizedStorage = WorkspacePath.normalize(raw) {
                let logical = opened.session.store.pathCatalog.logicalPath(forStorage: normalizedStorage)
                return SpitiNoteDeepLink.normalizePath(logical)
            }
            return SpitiNoteDeepLink.normalizePath("/\(raw)")
        }()

        let existingWindowID = primaryWindowID(for: targetLocation)

        if disposition == .newWindow, let normalizedLogicalPath, let hostWindowID = existingWindowID ?? primaryFallbackWindowID() {
            guard let selection = opened.session.store.resolveSelection(forDeepLinkPath: normalizedLogicalPath) else {
                return .failure(OpenedFolderWindowError(detail: "Could not resolve path: \(normalizedLogicalPath)"))
            }
            let isDraft: Bool
            if case .newDraft = selection { isDraft = true } else { isDraft = false }
            pendingDetachedOpen = PendingDetachedOpen(
                windowID: hostWindowID,
                target: DetachedWindowTarget(location: targetLocation, sidebarSelection: selection, autoFocus: isDraft || createIfMissing),
                activate: activate
            )
            if activate { MacMenuBarBridge.shared.activateApp() }
            let resolvedSceneID: String?
            if let existing = windowSceneIDs[hostWindowID] {
                resolvedSceneID = existing
            } else {
                resolvedSceneID = await waitForCommandScene(windowID: hostWindowID)
            }
            return .success(OpenedFolderWindow(windowID: hostWindowID, sceneID: resolvedSceneID, folderURL: folderURL.standardizedFileURL))
        }

        let targetWindowID: UUID
        if let existingWindowID {
            targetWindowID = existingWindowID
        } else {
            if activate {
                SpitiMacAppDelegate.allowWindowCreation()
                MacMenuBarBridge.shared.activateApp()
            }
            if !WorkspaceCommandRouter.shared.openWorkspaceWindowIfAvailable(targetLocation) {
                if !WorkspaceCommandRouter.shared.openNewWindowIfAvailable() {
                    UIApplication.shared.requestSceneSessionActivation(nil, userActivity: nil, options: nil, errorHandler: nil)
                }
            }
            var resolvedID: UUID? = nil
            let deadline = Date().addingTimeInterval(4.0)
            while Date() < deadline {
                if let match = primaryWindowID(for: targetLocation) {
                    resolvedID = match
                    break
                }
                try? await Task.sleep(for: .milliseconds(50))
            }
            if let resolvedID {
                targetWindowID = resolvedID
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

        if let normalizedLogicalPath,
           let deepLink = SpitiNoteDeepLink(
               groupID: opened.session.store.groupID,
               path: normalizedLogicalPath,
               disposition: disposition == .newWindow ? nil : disposition
           ) {
            routeDeepLink(deepLink, toWindowID: targetWindowID, activate: activate)
        }

        if activate { MacMenuBarBridge.shared.activateApp() }
        let resolvedSceneID: String?
        if let existing = windowSceneIDs[targetWindowID] {
            resolvedSceneID = existing
        } else {
            resolvedSceneID = await waitForCommandScene(windowID: targetWindowID)
        }
        return .success(OpenedFolderWindow(windowID: targetWindowID, sceneID: resolvedSceneID, folderURL: folderURL.standardizedFileURL))
    }

    private func primaryWindowID(for location: WorkspaceLocation) -> UUID? {
        windowLocations.first { $0.value == location && !detachedWindowIDs.contains($0.key) }?.key
    }
    /// Registers app-scoped commands owned by `WorkspacePool` (`app.add-device`) into
    /// `WorkspaceCommandRouter` so CLI, hooks, and UI share one authoritative handler.
    func registerPoolAppCommands() {
        WorkspaceCommandRouter.shared.registerAppCommand(
            AppCommandRegistration(
                id: CommandID.addDevice,
                executionMode: "headless",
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
                    return .executed(CommandOutputSchemas.pairingURIValue(uri: nil))
                }
            )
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
            switch await openLocalFolderWindow(
                folderURL: URL(fileURLWithPath: folderLink.folderPath, isDirectory: true),
                relativePath: folderLink.relativePath,
                disposition: disposition ?? folderLink.disposition,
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
