import Combine
import Foundation
import NotesPeer
#if targetEnvironment(macCatalyst)
import SpitiHost
#endif
import SpitiPluginKit
import UIKit

@MainActor
final class WorkspaceSession: Identifiable {
    let id = UUID()
    let location: WorkspaceLocation
    let coordinator: WorkspaceSyncCoordinator
    let calendarMirror: AppleCalendarMirrorController

    var store: WorkspaceStore { coordinator.store }
    var isLinked: Bool { coordinator.isLinked }

    init(
        location: WorkspaceLocation,
        coordinator: WorkspaceSyncCoordinator,
        calendarMirror: AppleCalendarMirrorController
    ) {
        self.location = location
        self.coordinator = coordinator
        self.calendarMirror = calendarMirror
    }
}

/// Manages warm `WorkspaceSession` instances across all joined groups and open windows.
///
/// Keeping joined groups warm in memory makes group switching effectively instantaneous
/// (no Iroh endpoint teardown, no SQLite reopen, no blocking folder reconcile) and lets
/// multiple windows display different groups simultaneously while sharing a single
/// `WorkspaceStore` + `WorkspaceSyncCoordinator` per group.
@MainActor
final class WorkspacePool: ObservableObject {
    @Published private(set) var groupRegistry: GroupRegistry
    @Published private(set) var lastActiveLocation: WorkspaceLocation
    @Published private(set) var focusedWindowID: UUID?
    @Published private(set) var focusedLocation: WorkspaceLocation?
    @Published private(set) var sessionRevision: Int = 0

    /// Maps a removed group's location to the fallback location that open windows should
    /// transition to automatically.
    @Published private(set) var redirectedLocations: [WorkspaceLocation: WorkspaceLocation] = [:]

    /// Pending switch request originating from outside a specific window (e.g. the macOS
    /// Settings window), consumed by the target window.
    struct PendingWindowSwitch: Equatable {
        let token = UUID()
        let windowID: UUID
        let location: WorkspaceLocation
    }
    @Published private(set) var pendingWindowSwitch: PendingWindowSwitch?

    /// Pending deep-link handoff routed to a specific open workspace window.
    struct PendingDeepLinkDelivery: Equatable {
        let token = UUID()
        let windowID: UUID
        let deepLink: SpitiNoteDeepLink
        let activate: Bool

        init(windowID: UUID, deepLink: SpitiNoteDeepLink, activate: Bool = true) {
            self.windowID = windowID
            self.deepLink = deepLink
            self.activate = activate
        }
    }
    @Published private(set) var pendingDeepLinkDelivery: PendingDeepLinkDelivery?

    /// Pending URI handoff (in-app web, plugin pane, or incoming invite/pair URL) routed to a specific window.
    struct PendingURIDelivery: Equatable {
        enum Target: Equatable {
            case web(URL, OpenDisposition?)
            case plugin(PluginNavigationTarget, OpenDisposition?)
            case incomingURL(URL)
        }

        let token = UUID()
        let windowID: UUID
        let target: Target
        let activate: Bool
    }
    @Published private(set) var pendingURIDelivery: PendingURIDelivery?

    /// System URL opener used for OS-handled URIs (`mailto:`, `tel:`, etc.); injectable for tests.
    var openSystemURL: @MainActor (URL) async -> Bool = { url in
        await UIApplication.shared.open(url)
    }

    /// URL resolver bridging `OpenableWorkspaceAddress` + `SpitiPluginHost`; injectable for tests.
    var resolveWorkspaceURL: @MainActor (String, SpitiPluginHost?) -> ResolvedWorkspaceURL? = { address, pluginHost in
        if let pluginHost {
            return WorkspaceNavigator.resolveURL(address, pluginHost: pluginHost)
        }
        return WorkspaceNavigator.resolveURL(address)
    }

    #if targetEnvironment(macCatalyst)
    /// Pending detached-window open request originating from the local IPC command server.
    struct PendingDetachedOpen: Equatable {
        let token = UUID()
        let windowID: UUID
        let target: DetachedWindowTarget
        let activate: Bool
    }
    @Published private(set) var pendingDetachedOpen: PendingDetachedOpen?
    private var activeCliPairingHost: DevicePairingHost?
    private var activeCliPairingTask: Task<Void, Never>?
    #endif

    let storageDirectory: URL
    let pairingCoordinator: DevicePairingCoordinator
    let sharingEnabled: Bool
    let maxWarmGroups: Int

    private let preferences: UserDefaults
    private let legacyBookmarkKey = "notes-folder-bookmark"
    private var sessions: [WorkspaceLocation: WorkspaceSession] = [:]
    private var inFlightLoads: [WorkspaceLocation: Task<WorkspaceSession, Error>] = [:]
    private var windowLocations: [UUID: WorkspaceLocation] = [:]
    private var windowActiveStates: [UUID: Bool] = [:]
    private var windowSceneIDs: [UUID: String] = [:]
    private var activeLayoutByWindow: [UUID: WorkspaceLayoutID] = [:]
    private var detachedWindowIDs: Set<UUID> = []
    private var prewarmTask: Task<Void, Never>?
    private var memoryWarningObserver: NSObjectProtocol?
    private var wasAnyWindowActive = false

    /// Optional custom review fixture hook invoked when a new session is activated.
    var onSessionCreated: ((WorkspaceSession) -> Void)?

    init(
        storageDirectory: URL,
        preferences: UserDefaults = .standard,
        sharingEnabled: Bool = true,
        maxWarmGroups: Int = 6
    ) {
        self.storageDirectory = storageDirectory
        self.preferences = preferences
        self.sharingEnabled = sharingEnabled
        self.maxWarmGroups = max(1, maxWarmGroups)
        self.pairingCoordinator = DevicePairingCoordinator(storageDirectory: storageDirectory)
        self.groupRegistry = (try? GroupRegistryStore(storageDirectory: storageDirectory).load()) ?? GroupRegistry()
        self.lastActiveLocation = Self.loadSelectedLocation(in: storageDirectory)

        self.memoryWarningObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.evictUnusedSessions()
            }
        }
    }

    deinit {
        prewarmTask?.cancel()
        if let memoryWarningObserver {
            NotificationCenter.default.removeObserver(memoryWarningObserver)
        }
    }

    var registryStore: GroupRegistryStore {
        GroupRegistryStore(storageDirectory: storageDirectory)
    }

    var profileStore: UserProfileStore {
        UserProfileStore(storageDirectory: storageDirectory)
    }

    var selectionFile: URL {
        storageDirectory.appendingPathComponent("active-workspace")
    }

    var hasActiveWindow: Bool {
        windowActiveStates.values.contains(true)
    }

    var loadedLocations: Set<WorkspaceLocation> {
        Set(sessions.keys)
    }

    /// Returns the currently open session for `location` synchronously if it is already warm.
    func cachedSession(for location: WorkspaceLocation) -> WorkspaceSession? {
        sessions[location]
    }

    /// Returns the currently focused window's session, falling back to `lastActiveLocation`.
    var focusedSession: WorkspaceSession? {
        if let focusedLocation, let session = sessions[focusedLocation] {
            return session
        }
        return sessions[lastActiveLocation] ?? sessions.values.first
    }

    var resolvedFocusedLocation: WorkspaceLocation {
        focusedLocation ?? lastActiveLocation
    }

    func reloadRegistryFromDisk() {
        groupRegistry = (try? registryStore.load()) ?? GroupRegistry()
        lastActiveLocation = Self.loadSelectedLocation(in: storageDirectory)
    }

    // MARK: - Folder Bookmarks

    private func bookmarkKey(for location: WorkspaceLocation) -> String {
        "notes-folder-bookmark.\(location.storageIdentifier)"
    }

    func bookmarkData(for location: WorkspaceLocation) -> Data? {
        let scopedKey = bookmarkKey(for: location)
        if let scoped = preferences.data(forKey: scopedKey) {
            return scoped
        }
        if location == .legacyRoot, let legacy = preferences.data(forKey: legacyBookmarkKey) {
            preferences.set(legacy, forKey: scopedKey)
            preferences.removeObject(forKey: legacyBookmarkKey)
            return legacy
        }
        return nil
    }

    func setBookmark(_ data: Data?, for location: WorkspaceLocation) {
        let scopedKey = bookmarkKey(for: location)
        if let data {
            preferences.set(data, forKey: scopedKey)
        } else {
            preferences.removeObject(forKey: scopedKey)
        }
        if location == .legacyRoot {
            preferences.removeObject(forKey: legacyBookmarkKey)
        }
    }

    func resolveFolder(for location: WorkspaceLocation) throws -> NotesFolder? {
        if let localPath = groupRegistry.entry(forLocation: location)?.localFolderPath,
           !localPath.isEmpty {
            let folderURL = URL(fileURLWithPath: localPath, isDirectory: true)
            let folder = try NotesFolder(url: folderURL, requiresSecurityAccess: false)
            try folder.validateAccessible()
            return folder
        }
        guard let data = bookmarkData(for: location) else { return nil }
        do {
            var stale = false
            let url = try URL(
                resolvingBookmarkData: data,
                options: [.withoutUI],
                relativeTo: nil,
                bookmarkDataIsStale: &stale
            )
            #if targetEnvironment(macCatalyst)
            let folder = try NotesFolder(url: url, requiresSecurityAccess: false)
            #else
            let folder = try NotesFolder(url: url)
            #endif
            try folder.validateAccessible()
            if stale, let updated = try? folder.bookmark() {
                setBookmark(updated, for: location)
            }
            return folder
        } catch {
            throw NotesFolderError.unavailable
        }
    }

    // MARK: - Selection & Registry Persistence

    private static let localSelectionPrefix = "local:"

    private static func parseLocationSelection(_ raw: String) -> WorkspaceLocation? {
        if raw.hasPrefix(localSelectionPrefix) {
            let shortID = String(raw.dropFirst(localSelectionPrefix.count))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return shortID.isEmpty ? nil : .localFolder(shortID)
        }
        if let id = UUID(uuidString: raw) {
            return .workspace(id)
        }
        return nil
    }

    private static func loadSelectedLocation(in storageDirectory: URL) -> WorkspaceLocation {
        let file = storageDirectory.appendingPathComponent("active-workspace")
        guard let raw = try? String(contentsOf: file, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines),
              let location = parseLocationSelection(raw) else {
            return .legacyRoot
        }
        return location
    }

    func selectedLocation() throws -> WorkspaceLocation {
        do {
            let selection = try String(contentsOf: selectionFile, encoding: .utf8)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard let location = Self.parseLocationSelection(selection) else {
                throw CocoaError(.fileReadCorruptFile)
            }
            return location
        } catch CocoaError.fileReadNoSuchFile {
            return .legacyRoot
        }
    }

    func writeSelectedLocation(_ location: WorkspaceLocation) throws {
        try FileManager.default.createDirectory(
            at: storageDirectory,
            withIntermediateDirectories: true,
            attributes: [.protectionKey: FileProtectionType.complete]
        )
        switch location {
        case .workspace(let id):
            try Data(id.uuidString.utf8).write(to: selectionFile, options: [.atomic, .completeFileProtection])
        case .localFolder(let shortID):
            let encoded = "\(Self.localSelectionPrefix)\(shortID)"
            try Data(encoded.utf8).write(to: selectionFile, options: [.atomic, .completeFileProtection])
        case .legacyRoot:
            if FileManager.default.fileExists(atPath: selectionFile.path) {
                try FileManager.default.removeItem(at: selectionFile)
            }
        }
        lastActiveLocation = location
    }

    func persistRegistry(_ next: GroupRegistry) throws {
        try registryStore.save(next)
        groupRegistry = next
    }

    func syncRegistryMetadata(
        location: WorkspaceLocation,
        groupID: UUID?,
        name: String,
        memberCount: Int,
        localFolderPath: String? = nil,
        activatedAt: Date? = nil
    ) {
        var next = groupRegistry
        if next.upsert(
            location: location,
            groupID: groupID,
            name: name,
            memberCount: memberCount,
            localFolderPath: localFolderPath,
            activatedAt: activatedAt
        ) {
            try? persistRegistry(next)
        }
    }

    // MARK: - Window Registration & Sync Activity

    func registerWindow(
        _ windowID: UUID,
        location: WorkspaceLocation,
        isActive: Bool,
        isDetached: Bool = false,
        windowSceneID: String? = nil
    ) {
        windowLocations[windowID] = location
        windowActiveStates[windowID] = isActive
        if let windowSceneID, !windowSceneID.isEmpty {
            windowSceneIDs[windowID] = windowSceneID
        }
        if isDetached {
            detachedWindowIDs.insert(windowID)
            activeLayoutByWindow.removeValue(forKey: windowID)
        } else {
            detachedWindowIDs.remove(windowID)
        }
        if isActive || focusedWindowID == nil {
            focusedWindowID = windowID
            focusedLocation = location
        }
        reconcileSyncActivity()
    }

    func setWindowActiveLayout(_ layoutID: WorkspaceLayoutID, for windowID: UUID) {
        guard !detachedWindowIDs.contains(windowID) else { return }
        activeLayoutByWindow[windowID] = layoutID
    }

    func windowOwning(
        layoutID: WorkspaceLayoutID,
        in location: WorkspaceLocation,
        excluding windowID: UUID
    ) -> UUID? {
        for (otherWindowID, otherLayoutID) in activeLayoutByWindow
        where otherWindowID != windowID
            && !detachedWindowIDs.contains(otherWindowID)
            && otherLayoutID == layoutID
            && windowLocations[otherWindowID] == location {
            return otherWindowID
        }
        return nil
    }

    @discardableResult
    func focusWindow(_ windowID: UUID) -> Bool {
        #if targetEnvironment(macCatalyst)
        guard let targetSceneID = windowSceneIDs[windowID] else { return false }
        for scene in UIApplication.shared.connectedScenes {
            guard let windowScene = scene as? UIWindowScene,
                  windowScene.session.persistentIdentifier == targetSceneID else {
                continue
            }
            UIApplication.shared.requestSceneSessionActivation(
                windowScene.session,
                userActivity: nil,
                options: nil,
                errorHandler: nil
            )
            return true
        }
        #endif
        return false
    }

    func setWindowActive(_ windowID: UUID, isActive: Bool) {
        let previouslyActive = hasActiveWindow
        windowActiveStates[windowID] = isActive
        if isActive {
            focusedWindowID = windowID
            if let location = windowLocations[windowID] {
                focusedLocation = location
            }
        }
        reconcileSyncActivity()
        if !previouslyActive && hasActiveWindow {
            for session in sessions.values {
                session.store.scheduleReconcileFolder()
            }
        }
    }

    func unregisterWindow(_ windowID: UUID) {
        windowLocations.removeValue(forKey: windowID)
        windowActiveStates.removeValue(forKey: windowID)
        windowSceneIDs.removeValue(forKey: windowID)
        activeLayoutByWindow.removeValue(forKey: windowID)
        detachedWindowIDs.remove(windowID)
        if focusedWindowID == windowID {
            if let nextActive = windowActiveStates.first(where: { $0.value })?.key ?? windowLocations.keys.first {
                focusedWindowID = nextActive
                focusedLocation = windowLocations[nextActive]
            } else {
                focusedWindowID = nil
                focusedLocation = nil
            }
        }
        reconcileSyncActivity()
    }

    var hasOpenWindow: Bool {
        !windowLocations.isEmpty
    }

    #if targetEnvironment(macCatalyst)
    /// Prewarms all synced workspace sessions on macOS so P2P sync and the embedded
    /// `ControlRequest` socket host serve every joined group before binding the socket.
    func prewarmAllJoinedGroupsForControlHost() async {
        if groupRegistry.entry(forLocation: lastActiveLocation)?.isSynced ?? !lastActiveLocation.isLocalFolder {
            _ = try? await openSession(for: lastActiveLocation, priority: .utility)
        }
        for entry in groupRegistry.sortedGroups.filter(\.isSynced) {
            if entry.location != lastActiveLocation {
                _ = try? await openSession(for: entry.location, priority: .utility)
            }
        }
        reconcileSyncActivity()
        await registerAllSessionsWithControlHost()
    }
    #endif

    func reconcileSyncActivity() {
        #if targetEnvironment(macCatalyst)
        // On Mac Catalyst, Spiti+ stays resident in the menu bar as the machine's Spiti node
        // even when all windows are closed, so P2P sync remains active while switching the
        // Dock activation policy between `.regular` (windows open) and `.accessory` (menu bar).
        let shouldBeActive = !ProcessInfo.isBenchmarkIsolated
        MacMenuBarBridge.shared.setWindowVisible(!windowLocations.isEmpty)
        #else
        let shouldBeActive = hasActiveWindow
        #endif
        wasAnyWindowActive = shouldBeActive
        for session in sessions.values {
            session.coordinator.setActive(shouldBeActive)
        }
    }

    func consumePendingSwitch(_ token: UUID) {
        if pendingWindowSwitch?.token == token {
            pendingWindowSwitch = nil
        }
    }

    func primaryFallbackWindowID() -> UUID? {
        if let focusedWindowID, !detachedWindowIDs.contains(focusedWindowID), windowLocations[focusedWindowID] != nil {
            return focusedWindowID
        }
        if let activePrimary = windowActiveStates.first(where: { $0.value && !detachedWindowIDs.contains($0.key) })?.key {
            return activePrimary
        }
        return windowLocations.keys.first(where: { !detachedWindowIDs.contains($0) })
    }

    func preferredWindowID(for location: WorkspaceLocation, fallback: UUID) -> UUID {
        let matchingPrimary = windowLocations.compactMap { id, loc -> UUID? in
            guard loc == location, !detachedWindowIDs.contains(id) else { return nil }
            return id
        }
        if let focusedWindowID, matchingPrimary.contains(focusedWindowID) {
            return focusedWindowID
        }
        if let activeMatch = matchingPrimary.first(where: { windowActiveStates[$0] == true }) {
            return activeMatch
        }
        return matchingPrimary.first ?? fallback
    }

    func routeDeepLink(_ deepLink: SpitiNoteDeepLink, toWindowID windowID: UUID, activate: Bool = true) {
        pendingDeepLinkDelivery = PendingDeepLinkDelivery(
            windowID: windowID,
            deepLink: deepLink,
            activate: activate
        )
    }

    func consumePendingDeepLinkDelivery(_ token: UUID) {
        if pendingDeepLinkDelivery?.token == token {
            pendingDeepLinkDelivery = nil
        }
    }

    func consumePendingURIDelivery(_ token: UUID) {
        if pendingURIDelivery?.token == token {
            pendingURIDelivery = nil
        }
    }

    #if targetEnvironment(macCatalyst)
    func consumePendingDetachedOpen(_ token: UUID) {
        if pendingDetachedOpen?.token == token {
            pendingDetachedOpen = nil
        }
    }

    func handleCommand(_ command: MacAppCommand) async -> MacAppCommandResponse {
        switch command {
        case .ping:
            return .success
        case .listCommands:
            return .success(commands: WorkspaceCommandRouter.shared.listCommandDescriptors())
        case .navigate(let navigate):
            return await handleNavigateCommand(navigate)
        case .openFolder(let openFolder):
            return await handleOpenFolderCommand(openFolder)
        case .openURI(let openURI):
            return await handleOpenURICommand(openURI)
        case .run(let run):
            return await handleRunCommand(run)
        }
    }

    private func handleOpenFolderCommand(_ command: MacAppOpenFolderCommand) async -> MacAppCommandResponse {
        let folderURL = URL(fileURLWithPath: command.folder, isDirectory: true)
        let opened: (location: WorkspaceLocation, session: WorkspaceSession, resolvedRelativePath: String?)
        do {
            opened = try await openLocalFolder(
                at: folderURL,
                relativePath: command.path
            )
        } catch {
            return .failure(error.localizedDescription)
        }

        let targetLocation = opened.location
        let normalizedLogicalPath: String? = {
            guard let raw = opened.resolvedRelativePath?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !raw.isEmpty
            else {
                return nil
            }
            if raw.hasPrefix("/") {
                return SpitiNoteDeepLink.normalizePath(raw)
            }
            if let normalizedStorage = WorkspacePath.normalize(raw) {
                let logical = opened.session.store.pathCatalog.logicalPath(forStorage: normalizedStorage)
                return SpitiNoteDeepLink.normalizePath(logical)
            }
            return SpitiNoteDeepLink.normalizePath("/\(raw)")
        }()

        // If a primary window for this workspace is already open, reuse/focus it unless `--new-window`
        // specifically asked for a detached window on a specific path.
        let existingWindowID = windowLocations.first(where: { $0.value == targetLocation && !detachedWindowIDs.contains($0.key) })?.key

        if command.disposition == .newWindow, let normalizedLogicalPath, let hostWindowID = existingWindowID ?? primaryFallbackWindowID() {
            guard let selection = opened.session.store.resolveSelection(forDeepLinkPath: normalizedLogicalPath) else {
                return .failure("Could not resolve path: \(normalizedLogicalPath)")
            }
            let isDraft: Bool
            if case .newDraft = selection { isDraft = true } else { isDraft = false }
            let target = DetachedWindowTarget(
                location: targetLocation,
                sidebarSelection: selection,
                autoFocus: isDraft || command.createIfMissing
            )
            pendingDetachedOpen = PendingDetachedOpen(
                windowID: hostWindowID,
                target: target,
                activate: command.activate
            )
            if command.activate {
                MacAppCommandServer.activateApplication()
            }
            return .success
        }

        let targetWindowID: UUID
        if let existingWindowID {
            targetWindowID = existingWindowID
        } else {
            if command.activate {
                SpitiMacAppDelegate.allowWindowCreation()
                MacMenuBarBridge.shared.activateApp()
            }
            // Open a new workspace window specifically for this local folder workspace!
            if !WorkspaceCommandRouter.shared.openWorkspaceWindowIfAvailable(targetLocation) {
                if !WorkspaceCommandRouter.shared.openNewWindowIfAvailable() {
                    UIApplication.shared.requestSceneSessionActivation(
                        nil,
                        userActivity: nil,
                        options: nil,
                        errorHandler: nil
                    )
                }
            }
            var resolvedID: UUID? = nil
            let deadline = Date().addingTimeInterval(4.0)
            while Date() < deadline {
                if let match = windowLocations.first(where: { $0.value == targetLocation && !detachedWindowIDs.contains($0.key) })?.key {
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
                return .failure("Timed out opening a Spiti+ window for \(folderURL.lastPathComponent).")
            }
        }

        if let normalizedLogicalPath,
           let deepLink = SpitiNoteDeepLink(
               groupID: opened.session.store.groupID,
               path: normalizedLogicalPath,
               disposition: command.disposition == .newWindow ? nil : command.disposition
           ) {
            routeDeepLink(deepLink, toWindowID: targetWindowID, activate: command.activate)
        }

        if command.activate {
            MacAppCommandServer.activateApplication()
        }
        return .success
    }

    private func handleRunCommand(_ command: MacAppRunCommand) async -> MacAppCommandResponse {
        if command.id == CommandID.addDevice {
            return await startHeadlessDevicePairingOffer(activate: command.activate)
        }

        let router = WorkspaceCommandRouter.shared
        let target: CommandTarget = command.arguments.isEmpty
            ? CommandTarget.globalCommand(command.id)
            : .parameterizedCommand(id: command.id, boundArguments: command.arguments)
        let input = command.path ?? command.payload

        // Zero-window policy:
        // - App-scoped commands (`window.new`, `app.settings`, `app.add-device`) execute directly.
        // - Background (`activate == false`) window-scoped commands fail fast with `unavailable`
        //   and never open a window or steal focus.
        // - Foreground (`activate == true`) window-scoped commands open one workspace window,
        //   wait for its dispatcher to register (with cancellation safety), and execute once.
        if !router.hasActiveDispatcher && !WorkspaceCommandRouter.isAppScopedCommand(command.id) {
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

        let result = router.dispatch(target, input: input)
        switch result {
        case .executed:
            if command.activate {
                MacAppCommandServer.activateApplication()
            }
            return .success
        case .unavailable(let reason):
            return .unavailable(reason)
        case .staleTarget(let label):
            return .unavailable("Stale command target: \(label)")
        }
    }

    private func startHeadlessDevicePairingOffer(activate: Bool) async -> MacAppCommandResponse {
        let targetLocation = focusedLocation ?? lastActiveLocation
        let session: WorkspaceSession
        if let warm = cachedSession(for: targetLocation) {
            session = warm
        } else {
            do {
                session = try await openSession(for: targetLocation, priority: .userInitiated)
            } catch {
                return .failure("Failed to open active workspace: \(error.localizedDescription)")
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
            if activate {
                MacAppCommandServer.activateApplication()
            }
            return .success(result: link.link.absoluteString)
        } catch {
            return .failure("Failed to create device pairing offer: \(error.localizedDescription)")
        }
    }

    private enum PrimaryWindowResolution {
        case ready(UUID)
        case failed(String)
    }

    private func ensurePrimaryWindow(activate: Bool) async -> PrimaryWindowResolution {
        if let existingID = primaryFallbackWindowID() {
            return .ready(existingID)
        }
        guard activate else {
            return .failed("No open Spiti+ workspace window is available.")
        }
        SpitiMacAppDelegate.allowWindowCreation()
        MacMenuBarBridge.shared.activateApp()
        if !WorkspaceCommandRouter.shared.openNewWindowIfAvailable() {
            UIApplication.shared.requestSceneSessionActivation(
                nil,
                userActivity: nil,
                options: nil,
                errorHandler: nil
            )
        }
        let deadline = Date().addingTimeInterval(3.0)
        while Date() < deadline {
            if let id = primaryFallbackWindowID() {
                return .ready(id)
            }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return .failed("Timed out opening a Spiti+ workspace window.")
    }

    private func routeNoteDeepLink(
        _ deepLink: SpitiNoteDeepLink,
        activate: Bool
    ) async -> MacAppCommandResponse {
        let targetGroupID: UUID?
        let targetLocation: WorkspaceLocation
        let targetEntry: JoinedGroupEntry?
        if deepLink.groupID != nil || deepLink.groupName != nil {
            guard let entry = groupRegistry.entry(matching: deepLink) else {
                return .failure("Workspace is not linked on this device.")
            }
            targetGroupID = entry.groupID
            targetLocation = entry.location
            targetEntry = entry
        } else {
            targetLocation = focusedLocation ?? lastActiveLocation
            targetEntry = groupRegistry.entry(forLocation: targetLocation)
            targetGroupID = targetEntry?.groupID
        }

        let fallbackPrimaryID: UUID
        switch await ensurePrimaryWindow(activate: activate) {
        case .ready(let id):
            fallbackPrimaryID = id
        case .failed(let message):
            return .failure(message)
        }

        if deepLink.disposition == .newWindow {
            let session: WorkspaceSession
            if let warm = cachedSession(for: targetLocation) {
                session = warm
            } else {
                do {
                    session = try await openSession(for: targetLocation, priority: .userInitiated)
                } catch {
                    return .failure("Failed to open group workspace: \(error.localizedDescription)")
                }
            }
            guard let selection = session.store.resolveSelection(forDeepLinkPath: deepLink.path) else {
                return .failure("Could not resolve path: \(deepLink.path)")
            }
            let isDraft: Bool
            if case .newDraft = selection { isDraft = true } else { isDraft = false }
            let target = DetachedWindowTarget(
                location: targetLocation,
                sidebarSelection: selection,
                autoFocus: isDraft
            )
            pendingDetachedOpen = PendingDetachedOpen(
                windowID: fallbackPrimaryID,
                target: target,
                activate: activate
            )
            if activate {
                MacAppCommandServer.activateApplication()
            }
            return .success
        }

        guard let resolvedDeepLink = SpitiNoteDeepLink(
            groupID: targetGroupID,
            path: deepLink.path,
            itemID: deepLink.itemID,
            disposition: deepLink.disposition
        ) else {
            return .failure("Could not construct navigation target for path: \(deepLink.path)")
        }

        let targetWindowID = preferredWindowID(for: targetLocation, fallback: fallbackPrimaryID)
        if let targetEntry, windowLocations[targetWindowID] != targetLocation {
            do {
                _ = try await switchGroup(to: targetEntry, in: targetWindowID)
                pendingWindowSwitch = PendingWindowSwitch(windowID: targetWindowID, location: targetLocation)
            } catch {
                return .failure(error.localizedDescription)
            }
        }
        routeDeepLink(resolvedDeepLink, toWindowID: targetWindowID, activate: activate)
        if activate {
            MacAppCommandServer.activateApplication()
        }
        return .success
    }

    private func handleNavigateCommand(_ command: MacAppNavigateCommand) async -> MacAppCommandResponse {
        guard let deepLink = SpitiNoteDeepLink(
            groupID: command.groupID,
            path: command.path,
            disposition: command.disposition
        ) else {
            return .failure("Missing or invalid 'path' parameter.")
        }
        return await routeNoteDeepLink(deepLink, activate: command.activate)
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
            pendingURIDelivery = PendingURIDelivery(
                windowID: windowID,
                target: .incomingURL(url),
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
        case .browser:
            let windowID: UUID
            switch await ensurePrimaryWindow(activate: command.activate) {
            case .ready(let id):
                windowID = id
            case .failed(let message):
                return .failure(message)
            }
            if command.disposition == .newWindow {
                pendingDetachedOpen = PendingDetachedOpen(
                    windowID: windowID,
                    target: DetachedWindowTarget(
                        location: targetLocation,
                        sidebarSelection: .web(url: resolved.url.absoluteString),
                        autoFocus: false
                    ),
                    activate: command.activate
                )
            } else {
                pendingURIDelivery = PendingURIDelivery(
                    windowID: windowID,
                    target: .web(resolved.url, command.disposition),
                    activate: command.activate
                )
            }
            if command.activate {
                MacAppCommandServer.activateApplication()
            }
            return .success
        case .plugin(let pane):
            let windowID: UUID
            switch await ensurePrimaryWindow(activate: command.activate) {
            case .ready(let id):
                windowID = id
            case .failed(let message):
                return .failure(message)
            }
            if command.disposition == .newWindow {
                pendingDetachedOpen = PendingDetachedOpen(
                    windowID: windowID,
                    target: DetachedWindowTarget(
                        location: targetLocation,
                        sidebarSelection: .pluginPane(pane.descriptor),
                        autoFocus: false
                    ),
                    activate: command.activate
                )
            } else {
                pendingURIDelivery = PendingURIDelivery(
                    windowID: windowID,
                    target: .plugin(pane.navigationTarget, command.disposition),
                    activate: command.activate
                )
            }
            if command.activate {
                MacAppCommandServer.activateApplication()
            }
            return .success
        case .system:
            if let scheme = resolved.url.scheme, OpenableWorkspaceAddress.isRegisteredAppScheme(scheme) {
                return .failure("Unsupported \(scheme):// URI: \(command.uri)")
            }
            let opened = await openSystemURL(resolved.url)
            return opened ? .success : .failure("No handler available for URI: \(command.uri)")
        }
    }
    #endif

    func requestSwitchInFocusedWindow(to entry: JoinedGroupEntry) async throws {
        let primaryFocusedWindowID: UUID? = {
            if let focusedWindowID, !detachedWindowIDs.contains(focusedWindowID) {
                return focusedWindowID
            }
            if let activePrimary = windowActiveStates.first(where: { $0.value && !detachedWindowIDs.contains($0.key) })?.key {
                return activePrimary
            }
            return windowLocations.keys.first(where: { !detachedWindowIDs.contains($0) })
        }()
        guard let targetWindowID = primaryFocusedWindowID else {
            _ = try await openSession(for: entry.location)
            try writeSelectedLocation(entry.location)
            return
        }
        _ = try await switchGroup(to: entry, in: targetWindowID)
        pendingWindowSwitch = PendingWindowSwitch(windowID: targetWindowID, location: entry.location)
    }

    // MARK: - Session Loading & Prewarming

    private func attachMetadataObserver(to store: WorkspaceStore, location: WorkspaceLocation) {
        store.didUpdateGroupMetadata = { [weak self] groupID, name, memberCount in
            self?.syncRegistryMetadata(
                location: location,
                groupID: groupID,
                name: name,
                memberCount: memberCount
            )
        }
    }

    private func makeCoordinator(store: WorkspaceStore, location: WorkspaceLocation) -> WorkspaceSyncCoordinator {
        let coordinator = WorkspaceSyncCoordinator(store: store, sharingEnabled: sharingEnabled)
        coordinator.didUpdateProfile = { [weak self] profile in
            self?.propagateProfile(profile, excluding: location)
        }
        return coordinator
    }

    func makeSession(from store: WorkspaceStore, location: WorkspaceLocation) -> WorkspaceSession {
        store.reconcileProfileWithGroupRoster()
        attachMetadataObserver(to: store, location: location)
        store.addChangeObserver { [weak self, weak store] event in
            switch event {
            case .contentChanged:
                break
            case .pathsMoved(_, let logicalMapping):
                KeymapStore.shared.rekeyPathOverrides(mapping: logicalMapping, pathParameterIDs: { store?.commandCatalog.pathParameterIDs(for: $0) ?? [] })
            case .logicalPathsRemoved(let paths):
                let pruned: [CanonicalLogicalPath]
                if let self {
                    pruned = paths.filter { path in
                        !self.sessions.values.contains { session in
                            session.store !== store && session.store.hasLiveLogicalPath(path)
                        }
                    }
                } else {
                    pruned = paths
                }
                KeymapStore.shared.prunePathOverrides(for: pruned, pathParameterIDs: { store?.commandCatalog.pathParameterIDs(for: $0) ?? [] })
            case .layoutDeleted(let layoutID):
                KeymapStore.shared.pruneOverride(for: .command(id: CommandID.switchLayout(id: layoutID)))
            }
        }
        let coordinator = makeCoordinator(store: store, location: location)
        coordinator.stampDeviceMetadata(pairingCoordinator.localIdentity)
        let calendarMirror = AppleCalendarMirrorController(
            store: store,
            rootDirectory: location.directory(in: storageDirectory)
        )
        let session = WorkspaceSession(
            location: location,
            coordinator: coordinator,
            calendarMirror: calendarMirror
        )
        onSessionCreated?(session)
        return session
    }

    func installSession(_ session: WorkspaceSession, activateIfForeground: Bool = true) {
        sessions[session.location] = session
        if let groupID = session.store.groupID, let groupName = session.store.groupName {
            let existingEntry = groupRegistry.entry(forLocation: session.location)
            syncRegistryMetadata(
                location: session.location,
                groupID: groupID,
                name: groupName,
                memberCount: session.store.roster?.choices.count ?? 0,
                localFolderPath: existingEntry?.localFolderPath,
                activatedAt: existingEntry?.lastActiveAt ?? Date()
            )
        } else if session.location.isLocalFolder, let folder = session.store.folder {
            let existingEntry = groupRegistry.entry(forLocation: session.location)
            syncRegistryMetadata(
                location: session.location,
                groupID: nil,
                name: existingEntry?.name ?? folder.url.lastPathComponent,
                memberCount: 0,
                localFolderPath: existingEntry?.localFolderPath ?? folder.url.standardizedFileURL.path,
                activatedAt: existingEntry?.lastActiveAt ?? Date()
            )
        }
        if activateIfForeground && hasActiveWindow {
            session.coordinator.setActive(true)
        }
        #if targetEnvironment(macCatalyst)
        registerSessionWithControlHost(session)
        #endif
        sessionRevision += 1
    }

    #if targetEnvironment(macCatalyst)
    func registerAllSessionsWithControlHost() async {
        guard !ProcessInfo.isBenchmarkIsolated,
              ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil
        else {
            return
        }
        let entries: [(UUID, String, String)] = sessions.values.compactMap { session in
            guard let groupID = session.store.groupID else { return nil }
            let statePath = session.location
                .directory(in: storageDirectory)
                .appendingPathComponent("workspace.sqlite")
                .path
            return (groupID, statePath, session.store.markdownFolderURL.path)
        }
        await Task.detached(priority: .utility) {
            for (groupID, statePath, markdownDir) in entries {
                MacControlHostBridge.shared.registerGroup(
                    groupID: groupID,
                    statePath: statePath,
                    markdownDir: markdownDir
                )
            }
        }.value
    }

    private func registerSessionWithControlHost(_ session: WorkspaceSession) {
        guard !ProcessInfo.isBenchmarkIsolated,
              ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil,
              let groupID = session.store.groupID
        else {
            return
        }
        let statePath = session.location
            .directory(in: storageDirectory)
            .appendingPathComponent("workspace.sqlite")
            .path
        let markdownDir = session.store.markdownFolderURL.path
        Task.detached(priority: .utility) {
            MacControlHostBridge.shared.registerGroup(
                groupID: groupID,
                statePath: statePath,
                markdownDir: markdownDir
            )
        }
    }
    #endif

    /// Returns a warm `WorkspaceSession` for `location`, opening it off the main thread
    /// if not already cached. Concurrent requests for the same location share one load.
    func openSession(
        for location: WorkspaceLocation,
        priority: TaskPriority = .userInitiated,
        storeFactory: ((WorkspaceLocation, NotesFolder?) async throws -> WorkspaceStore)? = nil
    ) async throws -> WorkspaceSession {
        if let existing = sessions[location] {
            return existing
        }
        if let inFlight = inFlightLoads[location] {
            return try await inFlight.value
        }

        let directory = location.directory(in: storageDirectory)
        let folder = try resolveFolder(for: location)
        let isLocalDir = location.isLocalFolder
        let namespace = folder == nil ? location.storageIdentifier : nil
        let profile = profileStore

        let task = Task<WorkspaceSession, Error> { @MainActor in
            let store: WorkspaceStore
            if let storeFactory {
                store = try await storeFactory(location, folder)
            } else {
                store = try await WorkspaceStore.openAsync(
                    rootDirectory: directory,
                    folder: folder,
                    localDirectoryMode: isLocalDir,
                    cacheNamespace: namespace,
                    profileStore: profile,
                    priority: priority
                )
            }
            if let alreadyLoaded = self.sessions[location] {
                return alreadyLoaded
            }
            let session = self.makeSession(from: store, location: location)
            self.installSession(session)
            return session
        }

        inFlightLoads[location] = task
        defer { inFlightLoads.removeValue(forKey: location) }
        return try await task.value
    }

    /// Lazily prewarms joined synced groups in the background after startup so switching groups
    /// is immediate and background groups stay synced while the app is active.
    func prewarmJoinedGroups(excluding primaryLocation: WorkspaceLocation) {
        prewarmTask?.cancel()
        let candidates = groupRegistry.groups
            .filter { $0.location != primaryLocation && $0.isSynced }
            .sorted { $0.lastActiveAt > $1.lastActiveAt }
            .prefix(max(0, maxWarmGroups - 1))
            .map(\.location)
        guard !candidates.isEmpty else { return }

        prewarmTask = Task(priority: .utility) { @MainActor [weak self] in
            // Give the initial window's first render a brief head start.
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled, let self else { return }

            for location in candidates {
                guard !Task.isCancelled else { return }
                if self.sessions[location] != nil { continue }
                let directory = location.directory(in: self.storageDirectory)
                guard FileManager.default.fileExists(atPath: directory.path) else { continue }
                if let session = try? await self.openSession(for: location, priority: .utility) {
                    guard !Task.isCancelled else { return }
                    session.store.prewarmDerivedCaches()
                }
                await Task.yield()
            }
        }
    }

    private func teardownSession(_ session: WorkspaceSession) {
        session.store.pluginHost.shutdown()
    }

    /// Evicts warm sessions that are not displayed in any open window (e.g. on memory warning).
    func evictUnusedSessions() {
        #if targetEnvironment(macCatalyst)
        // On macOS, joined sessions stay warm so the embedded control host keeps serving CLI callers.
        return
        #else
        let visibleLocations = Set(windowLocations.values)
        let toEvict = sessions.keys.filter { !visibleLocations.contains($0) }
        for location in toEvict {
            guard let removed = sessions.removeValue(forKey: location) else { continue }
            teardownSession(removed)
            Task { await removed.coordinator.stopSharing() }
        }
        #endif
    }

    // MARK: - Profile Propagation

    func propagateProfile(_ profile: UserProfile, excluding activeLocation: WorkspaceLocation) {
        var unloadedPaths: [String] = []
        for entry in groupRegistry.groups where entry.location != activeLocation {
            if let live = sessions[entry.location] {
                if !profile.displayName.isEmpty {
                    try? live.store.notes.setDisplayName(name: profile.displayName)
                }
                try? live.store.notes.setAvatar(bytes: profile.avatarData)
                try? live.store.setProfile(displayName: profile.displayName, avatarData: profile.avatarData)
                if live.isLinked {
                    try? live.store.reload()
                    live.store.notes.nudgeSync()
                }
            } else {
                unloadedPaths.append(
                    entry.location
                        .directory(in: storageDirectory)
                        .appendingPathComponent("workspace.sqlite")
                        .path
                )
            }
        }
        guard !unloadedPaths.isEmpty else { return }
        let displayName = profile.displayName
        let avatarData = profile.avatarData
        Task.detached(priority: .utility) {
            for path in unloadedPaths {
                guard FileManager.default.fileExists(atPath: path),
                      let notes = try? LocalNotes.open(path: path) else {
                    continue
                }
                if !displayName.isEmpty {
                    try? notes.setDisplayName(name: displayName)
                }
                try? notes.setAvatar(bytes: avatarData)
            }
        }
    }

    // MARK: - Group Lifecycle Operations

    /// Switches `windowID` to `entry` without tearing down the previous group's session.
    /// When `entry.location` is already warm, this returns immediately without disk or network I/O.
    func switchGroup(to entry: JoinedGroupEntry, in windowID: UUID) async throws -> WorkspaceSession {
        let currentLocation = windowLocations[windowID]
        if let currentLocation {
            if let currentSession = sessions[currentLocation], currentSession.store.hasUnsavedDrafts {
                throw GroupSwitchError.unsavedDraft
            }
            if entry.location == currentLocation, let existing = sessions[currentLocation] {
                return existing
            }
        }

        let directory = entry.location.directory(in: storageDirectory)
        guard FileManager.default.fileExists(atPath: directory.path) else {
            throw GroupSwitchError.workspaceUnavailable
        }

        let session: WorkspaceSession
        if let warm = sessions[entry.location] {
            session = warm
        } else {
            session = try await openSession(for: entry.location, priority: .userInitiated)
            session.store.prewarmDerivedCaches()
        }

        var next = groupRegistry
        next.upsert(
            location: entry.location,
            groupID: session.store.groupID ?? entry.groupID,
            name: session.store.groupName ?? entry.name,
            memberCount: session.store.roster?.choices.count ?? entry.memberCount,
            localFolderPath: entry.localFolderPath,
            activatedAt: Date()
        )
        try persistRegistry(next)
        try writeSelectedLocation(entry.location)

        windowLocations[windowID] = entry.location
        if focusedWindowID == windowID || windowActiveStates[windowID] == true {
            focusedLocation = entry.location
        }
        if hasActiveWindow {
            session.coordinator.setActive(true)
        }
        return session
    }

    /// Canonicalizes `url` via `realpath`, resolving symlinks so symlink aliases share one workspace identity.
    private static func canonicalizeDirectoryPath(_ url: URL) -> String {
        if let resolved = realpath(url.path, nil) {
            defer { free(resolved) }
            return String(cString: resolved)
        }
        return url.standardizedFileURL.path
    }

    private var localWorkspaceRegistryBaseDirOverride: String? {
        let env = ProcessInfo.processInfo.environment
        if env["XCTestConfigurationFilePath"] != nil || env["SPITI_BENCHMARK_ISOLATED"] == "1" {
            return storageDirectory.path
        }
        return nil
    }

    /// Opens an arbitrary local directory as a local-only Spiti+ workspace (no sync endpoint,
    /// no `.household.json`, no blob copying). Reuses an existing registered workspace when
    /// `folderURL` matches or falls inside a known workspace root (via canonical component matching).
    func openLocalFolder(
        at folderURL: URL,
        relativePath: String? = nil
    ) async throws -> (location: WorkspaceLocation, session: WorkspaceSession, resolvedRelativePath: String?) {
        let canonicalPath = Self.canonicalizeDirectoryPath(folderURL)
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: canonicalPath, isDirectory: &isDir),
              isDir.boolValue,
              FileManager.default.isReadableFile(atPath: canonicalPath)
        else {
            throw NotesFolderError.unavailable
        }

        // Check if an existing registered workspace already encloses this canonical path.
        if let (existingEntry, prefixRelative) = groupRegistry.matchEnclosingLocalFolder(for: canonicalPath) {
            let combinedRelative: String? = {
                switch (prefixRelative, relativePath) {
                case (let pre?, let rel?) where !rel.isEmpty:
                    return "\(pre)/\(rel)"
                case (let pre?, _):
                    return pre
                case (nil, let rel?) where !rel.isEmpty:
                    return rel
                default:
                    return nil
                }
            }()
            let session = try await openSession(for: existingEntry.location, priority: .userInitiated)
            var next = groupRegistry
            next.upsert(
                location: existingEntry.location,
                groupID: session.store.groupID ?? existingEntry.groupID,
                name: session.store.groupName ?? existingEntry.name,
                memberCount: session.store.roster?.choices.count ?? existingEntry.memberCount,
                localFolderPath: existingEntry.localFolderPath,
                activatedAt: Date()
            )
            try persistRegistry(next)
            try writeSelectedLocation(existingEntry.location)
            return (existingEntry.location, session, combinedRelative)
        }

        // Register or resolve in the shared ~/.spiti/workspaces.json registry.
        let shortID: String
        let rootPath: String
        let workspaceName: String
        let prefixRelative: String?
        let existingGroupID: UUID?
        #if targetEnvironment(macCatalyst)
        let matched = try localWorkspaceRegisterOrResolve(
            folderPath: canonicalPath,
            baseDirOverride: localWorkspaceRegistryBaseDirOverride
        )
        shortID = matched.record.id
        rootPath = matched.record.rootPath
        workspaceName = matched.record.name
        prefixRelative = matched.relativePath
        existingGroupID = matched.record.groupId.flatMap(UUID.init(uuidString:))
        #else
        shortID = String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(8)).lowercased()
        rootPath = canonicalPath
        workspaceName = URL(fileURLWithPath: canonicalPath).lastPathComponent
        prefixRelative = nil
        existingGroupID = nil
        #endif

        let location = WorkspaceLocation.localFolder(shortID)
        var next = groupRegistry
        next.upsert(
            location: location,
            groupID: existingGroupID,
            name: workspaceName,
            memberCount: 0,
            localFolderPath: rootPath,
            activatedAt: Date()
        )
        try persistRegistry(next)

        let session = try await openSession(for: location, priority: .userInitiated)
        try writeSelectedLocation(location)

        let combinedRelative: String? = {
            switch (prefixRelative, relativePath) {
            case (let pre?, let rel?) where !rel.isEmpty:
                return "\(pre)/\(rel)"
            case (let pre?, _):
                return pre
            case (nil, let rel?) where !rel.isEmpty:
                return rel
            default:
                return nil
            }
        }()
        return (location, session, combinedRelative)
    }

    /// Promotes an unlinked local folder workspace in place to a synced workspace.
    /// Idempotent: retrying after an interrupted promotion preserves existing edits and group
    /// identity without creating duplicate workspace registrations.
    func promoteLocalWorkspaceToSync(
        location: WorkspaceLocation,
        name: String,
        displayName: String
    ) async throws -> WorkspaceSession {
        let session = try await openSession(for: location, priority: .userInitiated)
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedName = trimmedName.isEmpty
            ? (groupRegistry.entry(forLocation: location)?.name ?? session.store.folder?.url.lastPathComponent ?? "Workspace")
            : trimmedName
        let resolvedDisplayName = displayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? profileStore.load().displayName
            : displayName

        if session.store.groupID == nil {
            try session.coordinator.createGroup(name: resolvedName, displayName: resolvedDisplayName)
        }
        // Reconcile now that PEOPLE_ROOM exists so non-ignored local assets are ingested while
        // ~/.spiti/ignore, .gitignore, and out-of-root symlinks remain excluded.
        await session.store.reconcileFolderAsync(forceReload: true, notifyExternalEdit: false)

        guard let groupID = session.store.groupID else {
            throw GroupSwitchError.workspaceUnavailable
        }
        let finalName = session.store.groupName ?? resolvedName
        let existingPath = groupRegistry.entry(forLocation: location)?.localFolderPath
            ?? session.store.folder?.url.standardizedFileURL.path

        var next = groupRegistry
        next.upsert(
            location: location,
            groupID: groupID,
            name: finalName,
            memberCount: session.store.roster?.choices.count ?? 1,
            localFolderPath: existingPath,
            activatedAt: Date()
        )
        try persistRegistry(next)

        #if targetEnvironment(macCatalyst)
        if let shortID = location.localFolderShortID {
            _ = try? localWorkspaceUpdateGroup(
                id: shortID,
                groupId: groupID.uuidString.lowercased(),
                name: finalName,
                baseDirOverride: localWorkspaceRegistryBaseDirOverride
            )
        }
        registerSessionWithControlHost(session)
        #endif

        session.coordinator.setActive(true)
        sessionRevision += 1
        return session
    }

    func createGroup(
        name: String,
        displayName: String,
        in windowID: UUID
    ) async throws -> WorkspaceSession {
        if let currentLocation = windowLocations[windowID],
           let currentSession = sessions[currentLocation],
           currentSession.store.hasUnsavedDrafts {
            throw GroupSwitchError.unsavedDraft
        }

        let id = UUID()
        let location = WorkspaceLocation.workspace(id)
        let directory = location.directory(in: storageDirectory)
        let store: WorkspaceStore
        let session: WorkspaceSession
        do {
            store = try await WorkspaceStore.openAsync(
                rootDirectory: directory,
                cacheNamespace: location.storageIdentifier,
                profileStore: profileStore,
                priority: .userInitiated
            )
            session = makeSession(from: store, location: location)
            let resolvedDisplayName = displayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? profileStore.load().displayName
                : displayName
            try session.coordinator.createGroup(name: name, displayName: resolvedDisplayName)
            store.seedStarterHomeIfEmpty(groupName: name)
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }

        do {
            if let groupID = store.groupID, let groupName = store.groupName {
                var next = groupRegistry
                next.upsert(
                    location: location,
                    groupID: groupID,
                    name: groupName,
                    memberCount: store.roster?.choices.count ?? 1,
                    activatedAt: Date()
                )
                try persistRegistry(next)
            }
            try writeSelectedLocation(location)
            installSession(session)
            windowLocations[windowID] = location
            focusedLocation = location
            return session
        } catch {
            if let removed = sessions.removeValue(forKey: location) {
                teardownSession(removed)
            }
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
    }

    func join(
        _ invite: NotesInvite,
        from current: WorkspaceSyncCoordinator,
        in windowID: UUID
    ) async throws -> WorkspaceSession {
        if current.store.hasUnsavedDrafts {
            throw GroupSwitchError.unsavedDraft
        }
        let currentLocation = windowLocations[windowID] ?? lastActiveLocation
        if let info = inspectInvite(token: invite.token),
           let groupID = UUID(uuidString: info.groupId),
           let existing = groupRegistry.entry(forGroupID: groupID) {
            if existing.location == currentLocation {
                throw GroupSwitchError.alreadyInGroup(existing.name)
            }
            return try await switchGroup(to: existing, in: windowID)
        }

        let id = UUID()
        let location = WorkspaceLocation.workspace(id)
        let directory = location.directory(in: storageDirectory)
        let store: WorkspaceStore
        let session: WorkspaceSession
        do {
            store = try await WorkspaceStore.openAsync(
                rootDirectory: directory,
                cacheNamespace: location.storageIdentifier,
                profileStore: profileStore,
                priority: .userInitiated
            )
            session = makeSession(from: store, location: location)
            try await session.coordinator.enroll(invite)
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }

        do {
            if let groupID = store.groupID, let groupName = store.groupName {
                var next = groupRegistry
                next.upsert(
                    location: location,
                    groupID: groupID,
                    name: groupName,
                    memberCount: store.roster?.choices.count ?? 1,
                    activatedAt: Date()
                )
                try persistRegistry(next)
            }
            try writeSelectedLocation(location)
            installSession(session)
            windowLocations[windowID] = location
            focusedLocation = location
            return session
        } catch {
            if let removed = sessions.removeValue(forKey: location) {
                teardownSession(removed)
            }
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
    }

    func acceptPairing(
        _ link: DevicePairingLink,
        from current: WorkspaceSyncCoordinator,
        in windowID: UUID
    ) async throws -> (count: Int, target: WorkspaceSession?) {
        if current.store.hasUnsavedDrafts {
            throw GroupSwitchError.unsavedDraft
        }
        let localFixture: Bool = {
            #if DEBUG && (targetEnvironment(simulator) || targetEnvironment(macCatalyst))
            return ProcessInfo.processInfo.environment["SPITI_PEER_REVIEW"] == "1"
            #else
            return false
            #endif
        }()
        let existingIDs = groupRegistry.groups.compactMap(\.groupID)
        let transfer = try await pairingCoordinator.pairWithHost(
            link: link,
            existingGroupIDs: existingIDs,
            localFixture: localFixture
        )
        guard !transfer.groups.isEmpty else {
            return (0, nil)
        }

        var stagedDirectories: [URL] = []
        struct StagedGroup {
            let location: WorkspaceLocation
            let session: WorkspaceSession
            let groupID: UUID
            let groupName: String
            let isActive: Bool
        }
        var staged: [StagedGroup] = []

        do {
            let identity = pairingCoordinator.localIdentity
            for bundle in transfer.groups {
                guard let groupID = UUID(uuidString: bundle.groupId) else {
                    throw WorkspaceError.InvalidInvite
                }
                let location = WorkspaceLocation.workspace(UUID())
                let directory = location.directory(in: storageDirectory)
                stagedDirectories.append(directory)
                let store = try await WorkspaceStore.openAsync(
                    rootDirectory: directory,
                    cacheNamespace: location.storageIdentifier,
                    profileStore: profileStore,
                    priority: .userInitiated
                )
                try store.notes.enrollPaired(
                    secretKey: bundle.secretKey,
                    peopleSnapshot: bundle.peopleSnapshot,
                    deviceId: identity.deviceID.uuidString.lowercased(),
                    deviceName: identity.deviceName,
                    deviceClass: identity.deviceClass,
                    localFixture: localFixture
                )
                try store.reload()
                let session = makeSession(from: store, location: location)
                staged.append(StagedGroup(
                    location: location,
                    session: session,
                    groupID: groupID,
                    groupName: store.groupName ?? bundle.groupName,
                    isActive: bundle.isActive
                ))
            }

            let trimmedName = transfer.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedName.isEmpty {
                try? profileStore.saveDisplayName(trimmedName)
            }
            if let avatar = transfer.avatar {
                try? profileStore.saveAvatarData(avatar)
            }

            var nextRegistry = groupRegistry
            for item in staged {
                nextRegistry.upsert(
                    location: item.location,
                    groupID: item.groupID,
                    name: item.groupName,
                    memberCount: item.session.store.roster?.choices.count ?? 1,
                    activatedAt: Date()
                )
                installSession(item.session)
            }
            try persistRegistry(nextRegistry)

            let target = staged.first(where: \.isActive) ?? staged.first
            if let target {
                try writeSelectedLocation(target.location)
                windowLocations[windowID] = target.location
                focusedLocation = target.location
            }
            return (staged.count, target?.session)
        } catch {
            for item in staged {
                if let removed = sessions.removeValue(forKey: item.location) {
                    teardownSession(removed)
                }
            }
            for dir in stagedDirectories {
                try? FileManager.default.removeItem(at: dir)
            }
            throw error
        }
    }

    func changeFolderSync(_ url: URL?, for location: WorkspaceLocation) throws -> WorkspaceSession {
        if let existing = sessions[location], existing.store.hasUnsavedDrafts {
            throw NotesFolderError.unsavedDraft
        }
        let folder = try url.map { try NotesFolder(url: $0) }
        let bookmark = try folder?.bookmark()
        if let old = sessions.removeValue(forKey: location) {
            teardownSession(old)
            Task { await old.coordinator.stopSharing() }
        }
        let directory = location.directory(in: storageDirectory)
        let namespace = folder == nil ? location.storageIdentifier : nil
        let store = try WorkspaceStore(
            rootDirectory: directory,
            folder: folder,
            cacheNamespace: namespace,
            profileStore: profileStore
        )
        setBookmark(bookmark, for: location)
        WorkspaceMedia.clearAllCache()
        let session = makeSession(from: store, location: location)
        installSession(session)
        return session
    }

    func changeFolder(_ url: URL?, for location: WorkspaceLocation) async throws -> WorkspaceSession {
        if let existing = sessions[location], existing.store.hasUnsavedDrafts {
            throw NotesFolderError.unsavedDraft
        }
        let folder = try url.map { try NotesFolder(url: $0) }
        let bookmark = try folder?.bookmark()
        if let old = sessions.removeValue(forKey: location) {
            teardownSession(old)
            await old.coordinator.stopSharing()
        }
        let directory = location.directory(in: storageDirectory)
        let namespace = folder == nil ? location.storageIdentifier : nil
        let store = try await WorkspaceStore.openAsync(
            rootDirectory: directory,
            folder: folder,
            cacheNamespace: namespace,
            profileStore: profileStore,
            priority: .userInitiated
        )
        setBookmark(bookmark, for: location)
        WorkspaceMedia.clearAllCache()
        let session = makeSession(from: store, location: location)
        installSession(session)
        return session
    }

    private func cleanupRemovedGroup(groupID: UUID?, location: WorkspaceLocation, store: WorkspaceStore) {
        if let groupID {
            store.prunePersonalSettings(forGroupID: groupID)
        }
        if case .workspace = location {
            let dir = location.directory(in: storageDirectory)
            let mirror = AppleCalendarMirrorCoordinator(rootDirectory: dir)
            mirror.disableAll(removeCalendars: true)
            try? FileManager.default.removeItem(at: dir)
        } else if case .localFolder(let shortID) = location {
            // Remove only Spiti+ metadata under ~/.spiti/workspaces/<short-id>/ — never touch user files!
            let dir = location.directory(in: storageDirectory)
            let mirror = AppleCalendarMirrorCoordinator(rootDirectory: dir)
            mirror.disableAll(removeCalendars: true)
            try? FileManager.default.removeItem(at: dir)
            #if targetEnvironment(macCatalyst)
            _ = try? localWorkspaceRemove(
                id: shortID,
                baseDirOverride: localWorkspaceRegistryBaseDirOverride
            )
            #endif
        }
    }

    /// Leaves `entry`, evicting its warm session if loaded. Returns the replacement session
    /// (and whether a fallback group existed) if `entry.location` was currently shown.
    func leaveGroup(
        _ entry: JoinedGroupEntry,
        current: WorkspaceSyncCoordinator,
        activeLocation: WorkspaceLocation
    ) async throws -> (replacement: WorkspaceSession?, hadFallback: Bool) {
        if let loaded = sessions.removeValue(forKey: entry.location) {
            teardownSession(loaded)
            #if targetEnvironment(macCatalyst)
            if let removedID = entry.groupID {
                Task.detached(priority: .utility) {
                    MacControlHostBridge.shared.unregisterGroup(groupID: removedID)
                }
            }
            #endif
            loaded.calendarMirror.disableAll(removeCalendars: true)
            await loaded.coordinator.stopSharing()
        }

        if entry.location == activeLocation {
            let hadFallback = groupRegistry.fallbackEntry(excluding: activeLocation) != nil
            var nextRegistry = groupRegistry
            nextRegistry.remove(location: activeLocation)
            if let unlinkingGroupID = current.store.groupID ?? entry.groupID {
                current.store.prunePersonalSettings(forGroupID: unlinkingGroupID)
            }

            let replacement: WorkspaceSession
            if let fallback = nextRegistry.fallbackEntry(excluding: activeLocation) {
                replacement = try await openSession(for: fallback.location, priority: .userInitiated)
                nextRegistry.upsert(
                    location: fallback.location,
                    groupID: replacement.store.groupID ?? fallback.groupID,
                    name: replacement.store.groupName ?? fallback.name,
                    memberCount: replacement.store.roster?.choices.count ?? fallback.memberCount,
                    localFolderPath: fallback.localFolderPath,
                    activatedAt: Date()
                )
                try persistRegistry(nextRegistry)
                try writeSelectedLocation(fallback.location)
            } else {
                let backupID = UUID()
                let backupLocation = WorkspaceLocation.workspace(backupID)
                let backupStore = try await WorkspaceStore.openAsync(
                    rootDirectory: backupLocation.directory(in: storageDirectory),
                    cacheNamespace: backupLocation.storageIdentifier,
                    profileStore: profileStore,
                    priority: .userInitiated
                )
                if !entry.location.isLocalFolder {
                    try current.store.copyNotesForOfflineUse(to: backupStore)
                }
                try persistRegistry(nextRegistry)
                try writeSelectedLocation(backupLocation)
                replacement = makeSession(from: backupStore, location: backupLocation)
                installSession(replacement)
            }

            setBookmark(nil, for: entry.location)
            cleanupRemovedGroup(groupID: entry.groupID, location: entry.location, store: current.store)
            redirectedLocations[entry.location] = replacement.location
            sessionRevision += 1
            return (replacement, hadFallback)
        } else {
            var nextRegistry = groupRegistry
            nextRegistry.remove(location: entry.location)
            try persistRegistry(nextRegistry)
            setBookmark(nil, for: entry.location)
            cleanupRemovedGroup(groupID: entry.groupID, location: entry.location, store: current.store)
            if let fallback = nextRegistry.fallbackEntry(excluding: entry.location) {
                redirectedLocations[entry.location] = fallback.location
            }
            sessionRevision += 1
            return (nil, true)
        }
    }
}
