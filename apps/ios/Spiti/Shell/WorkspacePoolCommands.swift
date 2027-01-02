import Foundation
import NotesPeer
import SpitiExtensionPoints
import UIKit
import SpitiCore
#if targetEnvironment(macCatalyst)
import SpitiMacHost
#endif

@MainActor
private enum WorkspacePoolCommandRouterRegistry {
    private struct Entry {
        weak var pool: WorkspacePool?
        var router: WorkspaceCommandRouter
    }

    private static var entries: [ObjectIdentifier: Entry] = [:]

    static func router(for pool: WorkspacePool) -> WorkspaceCommandRouter {
        let key = ObjectIdentifier(pool)
        if let existing = entries[key], existing.pool === pool {
            return existing.router
        }
        return .shared
    }

    static func setRouter(_ router: WorkspaceCommandRouter, for pool: WorkspacePool) {
        entries = entries.filter { $0.value.pool != nil }
        entries[ObjectIdentifier(pool)] = Entry(pool: pool, router: router)
        bind(router: router, to: pool)
    }

    static func bind(router: WorkspaceCommandRouter, to pool: WorkspacePool) {
        let key = ObjectIdentifier(pool)
        pool.hasSceneDispatcher = { [weak router] id in
            router?.hasDispatcher(forSceneID: id) ?? false
        }
        router.addSceneDispatcherRegisteredObserver(key: key) { [weak pool, weak router] sceneID in
            guard let pool else {
                router?.removeSceneDispatcherRegisteredObserver(key: key)
                return
            }
            pool.windowRegistry.handleSceneDispatcherRegistered(sceneID: sceneID)
        }
    }
}

extension WorkspacePool {
    /// Installs default command-router and keymap wiring on every `WorkspacePool`
    /// without `Spiti/Store` depending on `Spiti/Commands`.
    static func installDefaultCommandWiring() {
        WorkspacePool.defaultConfigurator = { pool in
            WorkspacePoolCommandRouterRegistry.bind(router: pool.commandRouter, to: pool)
            pool.onSessionChangeEvent = { [weak pool] (store: WorkspaceStore, event: WorkspaceStore.WorkspaceChangeEvent) in
                switch event {
                case .contentChanged:
                    break
                case .pathsMoved(_, let logicalMapping):
                    KeymapStore.shared.rekeyPathOverrides(
                        mapping: logicalMapping,
                        pathParameterIDs: { store.commandCatalog.pathParameterIDs(for: $0) }
                    )
                case .logicalPathsRemoved(let paths):
                    let pruned: [CanonicalLogicalPath]
                    if let pool {
                        pruned = paths.filter { path in
                            !pool.hasOtherSessionWithLiveLogicalPath(path, excluding: store)
                        }
                    } else {
                        pruned = paths
                    }
                    KeymapStore.shared.prunePathOverrides(
                        for: pruned,
                        pathParameterIDs: { store.commandCatalog.pathParameterIDs(for: $0) }
                    )
                case .layoutDeleted(let layoutID):
                    KeymapStore.shared.pruneOverride(for: .switchLayoutTarget(id: layoutID))
                }
            }
        }
    }

    var commandRouter: WorkspaceCommandRouter {
        get {
            WorkspacePoolCommandRouterRegistry.router(for: self)
        }
        set {
            WorkspacePoolCommandRouterRegistry.setRouter(newValue, for: self)
        }
    }
}

#if targetEnvironment(macCatalyst)

extension WorkspacePool {
    func handleCommand(_ command: MacAppCommand) async -> MacAppCommandResponse {
        switch command {
        case .ping:
            return .success
        case .listCommands:
            do {
                let daemonCommands = try await MacControlHostBridge.shared.listCommands()
                let commands = commandRouter.listCommandDescriptors(excluding: Set(daemonCommands.map(\.id)))
                return .success(commands: commands)
            } catch {
                return .failure(error.localizedDescription)
            }
        case .run(let run):
            return await handleRunCommand(run)
        }
    }

    func startHeadlessDevicePairingOffer(sceneID: String?, workspaceGroupID: UUID?) async -> CommandDispatchResult {
        let targetLocation: WorkspaceLocation
        if let sceneID {
            guard let window = windowSceneIDs.first(where: { $0.value == sceneID }),
                  let location = windowLocations[window.key] else {
                return .unavailable(reason: "The workspace that requested pairing is unavailable.")
            }
            targetLocation = location
        } else if let workspaceGroupID {
            guard let entry = groupRegistry.entry(forGroupID: workspaceGroupID) else {
                return .unavailable(reason: "The workspace that requested pairing is unavailable.")
            }
            targetLocation = entry.location
        } else {
            targetLocation = focusedLocation ?? lastActiveLocation
        }
        let session: WorkspaceSession
        if let warm = cachedSession(for: targetLocation) {
            session = warm
        } else {
            do {
                session = try await openSession(for: targetLocation, priority: .userInitiated)
            } catch {
                return .failed(reason: "Failed to open active workspace: \(error.localizedDescription)")
            }
        }

        activeCliPairingTask?.cancel()
        activeCliPairingHost?.cancel()
        activeCliPairingTask = nil
        activeCliPairingHost = nil

        do {
            let started = try await pairingCoordinator.startPairingHost(
                activeSync: session.coordinator,
                activeLocation: targetLocation,
                joinedGroups: groupRegistry.sortedGroups,
                displayName: session.store.displayName,
                avatarData: session.store.avatarData,
                localFixture: false
            )
            let link = try DevicePairingLink(token: started.pairingToken())
            activeCliPairingHost = started
            activeCliPairingTask = Task { @MainActor [weak self, weak session] in
                defer {
                    if let self, self.activeCliPairingHost === started {
                        self.activeCliPairingHost = nil
                        self.activeCliPairingTask = nil
                    }
                }
                do {
                    _ = try await withTaskCancellationHandler {
                        try await started.waitForPairing()
                    } onCancel: {
                        started.cancel()
                    }
                    try? session?.coordinator.store.reload()
                } catch {
                    // Offer timed out, failed, or was cancelled by a subsequent offer.
                }
            }
            return .executed(CommandOutputSchemas.pairingURIValue(uri: link.link.absoluteString))
        } catch {
            return .failed(reason: "Failed to create device pairing offer: \(error.localizedDescription)")
        }
    }

    enum PrimaryWindowResolution {
        case ready(UUID)
        case failed(String)
    }

    func ensurePrimaryWindow(activate: Bool) async -> PrimaryWindowResolution {
        if let existingID = primaryFallbackWindowID() {
            return .ready(existingID)
        }
        guard activate else {
            return .failed("No open Spiti+ workspace window is available.")
        }
        onAllowWindowCreation?()
        onActivateApp?()
        let request = NewWindowOpenRequest()
        if !commandRouter.openNewWindowIfAvailable(request: request) {
            UIApplication.shared.requestSceneSessionActivation(
                nil,
                userActivity: nil,
                options: nil,
                errorHandler: nil
            )
        }
        if let readyID = await windowRegistry.waitForPrimaryWindow(timeout: .seconds(3)) {
            return .ready(readyID)
        }
        return .failed("Timed out opening a Spiti+ workspace window.")
    }

    func routeNoteDeepLink(
        _ deepLink: SpitiNoteDeepLink,
        activate: Bool,
        receivingWindowID: UUID? = nil,
        existingNoteOnly: Bool = false
    ) async -> CommandDispatchResult {
        let targetEntry = groupRegistry.entry(forWorkspaceAddress: deepLink.workspaceAddress)
        let targetLocation: WorkspaceLocation
        if let targetEntry {
            targetLocation = targetEntry.location
        } else if deepLink.workspaceAddress == .defaultLocal {
            targetLocation = lastActiveLocation
        } else {
            return .failed(reason: "Workspace is not linked on this device.")
        }

        if existingNoteOnly, !(await existingNoteIsAvailable(deepLink, in: targetLocation)) {
            return .unavailable(reason: "That note is unavailable.")
        }

        if deepLink.disposition == .newWindow {
            if activate {
                onAllowWindowCreation?()
                onActivateApp?()
            }
            if !commandRouter.openWorkspaceWindowIfAvailable(targetLocation) {
                let request = NewWindowOpenRequest()
                _ = commandRouter.openNewWindowIfAvailable(request: request)
                _ = await commandRouter.waitForNewWindowRequest(request.requestID, timeout: .seconds(5))
            }
            if let windowID = await windowRegistry.waitForWindow(at: targetLocation, timeout: .seconds(4)),
               let sceneID = await waitForCommandScene(windowID: windowID),
               let dispatcher = commandRouter.dispatcher(forSceneID: sceneID) {
                return await dispatcher.openResolvedURI(
                    deepLink.path,
                    disposition: .currentPane,
                    dismissNavigationOverlays: activate
                )
            }
            return .failed(reason: "Timed out opening a new workspace window.")
        }

        let fallbackPrimaryID: UUID
        switch await ensurePrimaryWindow(activate: activate) {
        case .ready(let id):
            fallbackPrimaryID = id
        case .failed(let message):
            return .failed(reason: message)
        }

        let targetWindowID = preferredWindowID(for: targetLocation, fallback: fallbackPrimaryID)
        if windowLocations[targetWindowID] != targetLocation, let targetEntry {
            do {
                _ = try await switchGroup(to: targetEntry, in: targetWindowID)
                pendingWindowSwitch = PendingWindowSwitch(windowID: targetWindowID, location: targetLocation)
            } catch {
                return .failed(reason: error.localizedDescription)
            }
        }
        if let sceneID = await waitForCommandScene(windowID: targetWindowID),
           let dispatcher = commandRouter.dispatcher(forSceneID: sceneID) {
            if activate { onActivateApp?() }
            return await dispatcher.openResolvedURI(
                deepLink.path,
                disposition: deepLink.disposition ?? .currentPane,
                dismissNavigationOverlays: activate
            )
        }
        routeDeepLink(deepLink, toWindowID: targetWindowID, activate: activate)
        if activate {
            onActivateApp?()
        }
        return .executed(nil)
    }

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
                onAllowWindowCreation?()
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
