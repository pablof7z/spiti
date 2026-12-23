import Foundation
import SpitiPluginKit
import SwiftUI

/// Distinguishes interactive UI triggers (`⌘P`, hotkeys, menus) from headless/programmatic
/// callers (`spiti run`, hooks, pipeline steps).
enum CommandInvocationMode: Equatable, Sendable {
    case interactive
    case programmatic
}

/// Unified input envelope passed into `WorkspaceCommandRouter.shared.dispatch(_:input:)`.
struct CommandInvocationInput: Equatable, Sendable {
    var mode: CommandInvocationMode
    var logicalPath: String?
    var arguments: [String: CommandValue]
    var invocationContext: CommandValue?
    var disposition: OpenDisposition?

    init(
        mode: CommandInvocationMode = .interactive,
        logicalPath: String? = nil,
        arguments: [String: CommandValue] = [:],
        invocationContext: CommandValue? = nil,
        disposition: OpenDisposition? = nil
    ) {
        self.mode = mode
        self.logicalPath = logicalPath
        self.arguments = arguments
        self.invocationContext = invocationContext
        self.disposition = disposition
    }

    static func interactive(
        logicalPath: String? = nil,
        arguments: [String: CommandValue] = [:],
        disposition: OpenDisposition? = nil
    ) -> CommandInvocationInput {
        CommandInvocationInput(
            mode: .interactive,
            logicalPath: logicalPath,
            arguments: arguments,
            invocationContext: nil,
            disposition: disposition
        )
    }

    static func programmatic(
        logicalPath: String? = nil,
        arguments: [String: CommandValue] = [:],
        invocationContext: CommandValue? = nil,
        disposition: OpenDisposition? = nil
    ) -> CommandInvocationInput {
        CommandInvocationInput(
            mode: .programmatic,
            logicalPath: logicalPath,
            arguments: arguments,
            invocationContext: invocationContext,
            disposition: disposition
        )
    }

    func stringArgument(_ key: String) -> String? {
        guard let raw = arguments[key]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else {
            return nil
        }
        return raw
    }
}

/// Result of dispatching a `CommandTarget` through `WorkspaceCommandRouter`.
enum CommandDispatchResult: Equatable, Sendable {
    case executed(CommandValue? = nil)
    case unavailable(reason: String)
    case failed(reason: String)
    case staleTarget(label: String)

    var isExecuted: Bool {
        if case .executed = self { return true }
        return false
    }

    var returnedValue: CommandValue? {
        if case .executed(let value) = self { return value }
        return nil
    }
}

/// Equatable snapshot of active-scene menu capabilities so SwiftUI `SpitiCommands`
/// only rebuilds the menu bar when a capability or `isLauncherOpen` actually changes.
struct CommandMenuCapabilities: Equatable, Sendable {
    var hasActiveWorkspace: Bool = false
    var canGoBack: Bool = false
    var canGoForward: Bool = false
    var hasNewContact: Bool = false
    var hasNewView: Bool = false
    var hasNewTab: Bool = false
    var hasReopenClosedTab: Bool = false
    var hasNewBrowserTab: Bool = false
    var hasSplitVertically: Bool = false
    var hasSplitHorizontally: Bool = false
    var hasClosePaneOrTab: Bool = false
    var hasFocusPane: Bool = false
    var hasPreviousTab: Bool = false
    var hasNextTab: Bool = false
    var hasSelectTabAtIndex: Bool = false
    var hasToggleSidebar: Bool = false
    var hasToggleProperties: Bool = false
    var hasToggleHiddenPaths: Bool = false
    var isShowingHiddenPaths: Bool = false
    var isLauncherOpen: Bool = false
    var hasFocusLocationBar: Bool = false
    var canEditActiveNote: Bool = false
    var canFormatProse: Bool = false
    var canTakePhoto: Bool = false
    var isEditorToolbarVisible: Bool = false
}

/// Resolved live display metadata for a `CommandTarget`, used by Settings (even in Mac's separate
/// Settings window) to render live titles, icons, and stale-target indicators.
struct ResolvedCommandTargetInfo: Equatable, Sendable {
    let title: String
    let subtitle: String?
    let systemImage: String
    let isStale: Bool
}

/// Wire-compatible command descriptor shared by Mac app `list-commands` IPC and daemon discovery.
struct AppCommandDescriptor: Codable, Equatable, Sendable {
    let id: String
    let title: String
    let description: String
    let scope: String
    let executionMode: String
    let inputSchema: [String: CommandValue]
    let producesOutput: Bool
    let available: Bool
    let unavailableReason: String?
    let source: String

    private enum CodingKeys: String, CodingKey {
        case id
        case title
        case description
        case scope
        case executionMode = "execution_mode"
        case inputSchema = "input_schema"
        case producesOutput = "produces_output"
        case available
        case unavailableReason = "unavailable_reason"
        case source
    }

    init(
        id: String,
        title: String,
        description: String,
        scope: String,
        executionMode: String,
        inputSchema: [String: CommandValue] = [:],
        producesOutput: Bool = false,
        available: Bool = true,
        unavailableReason: String? = nil,
        source: String = "mac_app"
    ) {
        self.id = id
        self.title = title
        self.description = description
        self.scope = scope
        self.executionMode = executionMode
        self.inputSchema = inputSchema
        self.producesOutput = producesOutput
        self.available = available
        self.unavailableReason = unavailableReason
        self.source = source
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
        description = try c.decodeIfPresent(String.self, forKey: .description) ?? ""
        scope = try c.decodeIfPresent(String.self, forKey: .scope) ?? "path"
        executionMode = try c.decodeIfPresent(String.self, forKey: .executionMode) ?? "headless"
        inputSchema = try c.decodeIfPresent([String: CommandValue].self, forKey: .inputSchema) ?? [:]
        producesOutput = try c.decodeIfPresent(Bool.self, forKey: .producesOutput) ?? false
        available = try c.decodeIfPresent(Bool.self, forKey: .available) ?? true
        unavailableReason = try c.decodeIfPresent(String.self, forKey: .unavailableReason)
        source = try c.decodeIfPresent(String.self, forKey: .source) ?? "daemon"
    }
}

@MainActor
protocol CommandTargetCatalog: AnyObject {
    func resolveInfo(for target: CommandTarget) -> ResolvedCommandTargetInfo
    func activePluginCommandDescriptors() -> [AppCommandDescriptor]
}

extension CommandTargetCatalog {
    func activePluginCommandDescriptors() -> [AppCommandDescriptor] { [] }
}

@MainActor
protocol WorkspaceCommandDispatcher: AnyObject {
    func dispatch(_ target: CommandTarget, input: CommandInvocationInput) async -> CommandDispatchResult
    func dismissLauncherIfOpen()
}

extension WorkspaceCommandDispatcher {
    func dismissLauncherIfOpen() {}
}

/// Imperative SwiftUI window/picker plumbing kept separate from app-command registrations.
@MainActor
struct AppWindowOpener {
    var openNewWindow: () -> Void
    var openWorkspaceWindow: ((WorkspaceLocation) -> Void)? = nil
    var openFolderPicker: (() -> Void)? = nil
}

/// Single authoritative registration for an app-scoped command owned by `SpitiApp` or `WorkspacePool`.
@MainActor
struct AppCommandRegistration {
    let id: String
    let title: String
    let description: String
    let executionMode: String
    let producesOutput: Bool
    let isAvailable: @MainActor () -> Bool
    let unavailableReason: @MainActor () -> String?
    let perform: @MainActor (_ input: CommandInvocationInput) async -> CommandDispatchResult
}

/// Platform-agnostic command router (Mac Catalyst and iPadOS) that keeps active workspace
/// dispatch reachable from `SpitiCommands`, `SpitiMacAppDelegate`, CLI, and hooks.
@MainActor
final class WorkspaceCommandRouter: ObservableObject {
    static let shared = WorkspaceCommandRouter()

    private struct SceneEntry {
        weak var dispatcher: (any WorkspaceCommandDispatcher)?
        weak var catalog: (any CommandTargetCatalog)?
        var capabilities: CommandMenuCapabilities
    }

    private let sceneRegistry = SceneRegistry<SceneEntry>(tracker: .shared)
    private var windowOpener: AppWindowOpener?
    private var appCommands: [String: AppCommandRegistration] = [:]
    private var dispatcherWaiters: [UUID: CheckedContinuation<Bool, Never>] = [:]
    private var activeSceneObserverID: Int?

    @Published private(set) var menuCapabilities = CommandMenuCapabilities()

    init() {
        activeSceneObserverID = ActiveSceneTracker.shared.addObserver { [weak self] in
            self?.syncActiveCapabilities()
        }
    }

    var activeCatalog: (any CommandTargetCatalog)? {
        activeSceneEntry?.catalog
    }

    var hasActiveDispatcher: Bool {
        activeSceneEntry?.dispatcher != nil
    }

    func setWindowOpener(_ opener: AppWindowOpener) {
        self.windowOpener = opener
    }

    func configureAppCommands(
        opener: AppWindowOpener,
        canOpenSettings: @escaping @MainActor () -> Bool,
        openSettings: @escaping @MainActor () -> Void
    ) {
        setWindowOpener(opener)
        registerAppCommand(AppCommandRegistration(
            id: CommandID.newWindow,
            title: "New Window",
            description: "Open a new workspace window",
            executionMode: "ui",
            producesOutput: false,
            isAvailable: { true },
            unavailableReason: { nil },
            perform: { _ in
                opener.openNewWindow()
                return .executed(nil)
            }
        ))
        #if targetEnvironment(macCatalyst)
        registerAppCommand(AppCommandRegistration(
            id: CommandID.settings,
            title: "Settings",
            description: "Open Spiti+ Settings",
            executionMode: "ui",
            producesOutput: false,
            isAvailable: canOpenSettings,
            unavailableReason: { "Settings unavailable" },
            perform: { _ in
                openSettings()
                return .executed(nil)
            }
        ))
        if let openFolder = opener.openFolderPicker {
            registerAppCommand(AppCommandRegistration(
                id: CommandID.openFolder,
                title: "Open Folder",
                description: "Open a local folder workspace",
                executionMode: "ui",
                producesOutput: false,
                isAvailable: { true },
                unavailableReason: { nil },
                perform: { _ in
                    openFolder()
                    return .executed(nil)
                }
            ))
        }
        #endif
    }

    func registerAppCommand(_ registration: AppCommandRegistration) {
        appCommands[CommandID.normalize(registration.id)] = registration
    }

    @discardableResult
    func openNewWindowIfAvailable() -> Bool {
        guard let windowOpener else { return false }
        windowOpener.openNewWindow()
        return true
    }

    @discardableResult
    func openWorkspaceWindowIfAvailable(_ location: WorkspaceLocation) -> Bool {
        guard let openWorkspace = windowOpener?.openWorkspaceWindow else { return false }
        openWorkspace(location)
        return true
    }

    @discardableResult
    func openFolderPickerIfAvailable() -> Bool {
        guard let openFolder = windowOpener?.openFolderPicker else { return false }
        openFolder()
        return true
    }

    func waitForActiveDispatcher(timeout: Duration = .seconds(5)) async -> Bool {
        if hasActiveDispatcher { return true }
        let token = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if self.hasActiveDispatcher {
                    continuation.resume(returning: true)
                    return
                }
                self.dispatcherWaiters[token] = continuation
                Task { @MainActor [weak self] in
                    try? await Task.sleep(for: timeout)
                    guard let self, let pending = self.dispatcherWaiters.removeValue(forKey: token) else {
                        return
                    }
                    pending.resume(returning: self.hasActiveDispatcher)
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                guard let self, let pending = self.dispatcherWaiters.removeValue(forKey: token) else {
                    return
                }
                pending.resume(returning: false)
            }
        }
    }

    private func notifyDispatcherWaiters() {
        guard hasActiveDispatcher, !dispatcherWaiters.isEmpty else { return }
        let waiters = dispatcherWaiters
        dispatcherWaiters.removeAll()
        for (_, continuation) in waiters {
            continuation.resume(returning: true)
        }
    }

    @discardableResult
    func register(
        sceneID: String,
        dispatcher: any WorkspaceCommandDispatcher,
        capabilities: CommandMenuCapabilities,
        catalog: any CommandTargetCatalog,
        token: UUID = UUID()
    ) -> UUID {
        let assigned = sceneRegistry.register(
            sceneID: sceneID,
            entry: SceneEntry(
                dispatcher: dispatcher,
                catalog: catalog,
                capabilities: capabilities
            ),
            token: token
        )
        syncActiveCapabilities()
        notifyDispatcherWaiters()
        return assigned
    }

    func update(
        sceneID: String,
        capabilities: CommandMenuCapabilities,
        token: UUID
    ) {
        sceneRegistry.update(sceneID: sceneID, token: token) { entry in
            entry.capabilities = capabilities
        }
        syncActiveCapabilities()
    }

    func markActive(sceneID: String) {
        ActiveSceneTracker.shared.markActive(sceneID: sceneID)
    }

    func unregister(sceneID: String, token: UUID? = nil) {
        sceneRegistry.unregister(sceneID: sceneID, token: token)
        syncActiveCapabilities()
    }

    /// Synchronous convenience wrapper for SwiftUI `Button` and `@objc` menu callers.
    func dispatchInteractive(
        _ target: CommandTarget,
        input: CommandInvocationInput = .interactive()
    ) {
        Task { @MainActor [weak self] in
            _ = await self?.dispatch(target, input: input)
        }
    }

    @discardableResult
    func dispatch(
        _ target: CommandTarget,
        input: CommandInvocationInput = .interactive()
    ) async -> CommandDispatchResult {
        let (normalizedTarget, mergedArgs) = target.normalizedForDispatch(merging: input.arguments)
        var effectiveInput = input
        effectiveInput.arguments = mergedArgs

        #if targetEnvironment(macCatalyst)
        if case .command(let id) = normalizedTarget,
           id == CommandID.close,
           let keySceneID = ActiveSceneTracker.shared.currentKeySceneID(),
           sceneRegistry.entry(for: keySceneID) == nil {
            SpitiCommands.closeActiveMacWindow()
            return .executed(nil)
        }
        #endif

        // App-scoped commands registered in `appCommands` run via their single owner even with zero windows open.
        if case .command(let id) = normalizedTarget,
           let registration = appCommands[CommandID.normalize(id)] {
            if effectiveInput.mode == .interactive {
                activeSceneEntry?.dispatcher?.dismissLauncherIfOpen()
            }
            if !registration.isAvailable() {
                return .unavailable(reason: registration.unavailableReason() ?? "Command unavailable")
            }
            return await registration.perform(effectiveInput)
        }

        if let dispatcher = activeSceneEntry?.dispatcher {
            return await dispatcher.dispatch(normalizedTarget, input: effectiveInput)
        }

        #if targetEnvironment(macCatalyst)
        if case .command(let id) = normalizedTarget, id == CommandID.close {
            SpitiCommands.closeActiveMacWindow()
            return .executed(nil)
        }
        #endif

        return .unavailable(reason: "No active workspace window")
    }

    /// Returns live command descriptors for all Mac app commands (app commands, built-in parameterized
    /// commands, window built-ins, and active Swift UI plugins).
    func listCommandDescriptors() -> [AppCommandDescriptor] {
        let hasWindow = activeSceneEntry?.dispatcher != nil
        let caps = activeSceneEntry?.capabilities ?? CommandMenuCapabilities()
        let noWindowReason = "No active workspace window"

        var byID: [String: AppCommandDescriptor] = [:]

        // 1. Registered app-scoped commands (single owner: SpitiApp / WorkspacePool)
        for reg in appCommands.values {
            let avail = reg.isAvailable()
            byID[reg.id] = AppCommandDescriptor(
                id: reg.id,
                title: reg.title,
                description: reg.description,
                scope: "app",
                executionMode: reg.executionMode,
                inputSchema: [:],
                producesOutput: reg.producesOutput,
                available: avail,
                unavailableReason: avail ? nil : reg.unavailableReason(),
                source: "mac_app"
            )
        }

        // 2. Built-in parameterized commands (single source of truth: BuiltInExecutableCommands)
        for exec in BuiltInExecutableCommands.all {
            byID[exec.id] = AppCommandDescriptor(
                id: exec.id,
                title: exec.title,
                description: exec.subtitle ?? "",
                scope: exec.scope,
                executionMode: exec.executionMode,
                inputSchema: exec.inputSchema,
                producesOutput: exec.producesOutput,
                available: hasWindow,
                unavailableReason: hasWindow ? nil : noWindowReason,
                source: exec.source
            )
        }

        // 3. Window/path built-in commands from `CommandRegistry`
        for spec in builtInWindowCommandSpecs(hasWindow: hasWindow, caps: caps, noWindowReason: noWindowReason) {
            if byID[spec.id] == nil {
                byID[spec.id] = spec
            }
        }

        // 4. Active Swift UI plugin commands
        if let pluginDescs = activeSceneEntry?.catalog?.activePluginCommandDescriptors() {
            for desc in pluginDescs where byID[desc.id] == nil {
                byID[desc.id] = desc
            }
        }

        return byID.values.sorted { $0.id < $1.id }
    }

    private func builtInWindowCommandSpecs(
        hasWindow: Bool,
        caps: CommandMenuCapabilities,
        noWindowReason: String
    ) -> [AppCommandDescriptor] {
        let pairs: [(id: String, title: String, desc: String, scope: String, avail: Bool, reason: String?)] = [
            (CommandID.newNote, "New Note", "Create a new note in the active workspace", "window", caps.hasActiveWorkspace, caps.hasActiveWorkspace ? nil : noWindowReason),
            (CommandID.newNoteRoot, "New Note at Root", "Create a new note at the workspace root", "window", caps.hasActiveWorkspace, caps.hasActiveWorkspace ? nil : noWindowReason),
            (CommandID.newContact, "New Contact", "Create a new contact note", "window", caps.hasNewContact, caps.hasNewContact ? nil : noWindowReason),
            (CommandID.newView, "New View", "Create a new dynamic View", "window", caps.hasNewView, caps.hasNewView ? nil : noWindowReason),
            (CommandID.saveNote, "Save Note", "Flush and save the active note", "path", caps.canEditActiveNote, caps.canEditActiveNote ? nil : "No editable note active"),
            (CommandID.close, "Close", "Close the active pane, tab, or window", "window", true, nil),
            (CommandID.launcher, "Open Command Palette", "Open the unified Cmd+P launcher", "window", hasWindow, hasWindow ? nil : noWindowReason),
            (CommandID.searchWorkspace, "Search Workspace", "Open workspace search", "window", hasWindow, hasWindow ? nil : noWindowReason),
            (CommandID.back, "Back", "Navigate back in pane history", "window", caps.canGoBack, caps.canGoBack ? nil : "No back history"),
            (CommandID.forward, "Forward", "Navigate forward in pane history", "window", caps.canGoForward, caps.canGoForward ? nil : "No forward history"),
            (CommandID.toggleSidebar, "Toggle Sidebar", "Show or hide the workspace sidebar", "window", caps.hasToggleSidebar, caps.hasToggleSidebar ? nil : noWindowReason),
            (CommandID.toggleProperties, "Toggle Properties", "Show or hide note properties", "path", caps.hasToggleProperties, caps.hasToggleProperties ? nil : "No active note"),
            (CommandID.newTab, "New Tab", "Open a new workspace tab", "window", caps.hasNewTab, caps.hasNewTab ? nil : noWindowReason),
            (CommandID.newBrowserTab, "New Browser Tab", "Open a new in-app browser tab", "window", caps.hasNewBrowserTab, caps.hasNewBrowserTab ? nil : noWindowReason),
            (CommandID.splitVertically, "Split Right", "Split the active pane vertically", "window", caps.hasSplitVertically, caps.hasSplitVertically ? nil : noWindowReason),
            (CommandID.splitHorizontally, "Split Below", "Split the active pane horizontally", "window", caps.hasSplitHorizontally, caps.hasSplitHorizontally ? nil : noWindowReason),
            (CommandID.focusPaneLeft, "Focus Pane Left", "Move focus to the pane on the left", "window", caps.hasFocusPane, caps.hasFocusPane ? nil : noWindowReason),
            (CommandID.focusPaneRight, "Focus Pane Right", "Move focus to the pane on the right", "window", caps.hasFocusPane, caps.hasFocusPane ? nil : noWindowReason),
            (CommandID.focusPaneUp, "Focus Pane Up", "Move focus to the pane above", "window", caps.hasFocusPane, caps.hasFocusPane ? nil : noWindowReason),
            (CommandID.focusPaneDown, "Focus Pane Down", "Move focus to the pane below", "window", caps.hasFocusPane, caps.hasFocusPane ? nil : noWindowReason),
            (CommandID.previousTab, "Previous Tab", "Switch to the previous tab", "window", caps.hasPreviousTab, caps.hasPreviousTab ? nil : noWindowReason),
            (CommandID.nextTab, "Next Tab", "Switch to the next tab", "window", caps.hasNextTab, caps.hasNextTab ? nil : noWindowReason),
            (CommandID.goHome, "Go Home", "Navigate to workspace home", "window", hasWindow, hasWindow ? nil : noWindowReason),
            (CommandID.calendarToday, "Calendar Today", "Jump calendar view to today", "window", hasWindow, hasWindow ? nil : noWindowReason),
            (CommandID.editorToggleBold, "Toggle Bold", "Toggle bold formatting in editor", "path", caps.canFormatProse, caps.canFormatProse ? nil : "No editable prose active"),
            (CommandID.editorToggleBullet, "Toggle Bullet List", "Toggle bullet list in editor", "path", caps.canFormatProse, caps.canFormatProse ? nil : "No editable prose active"),
            (CommandID.editorToggleChecklist, "Toggle Checklist", "Toggle checklist in editor", "path", caps.canFormatProse, caps.canFormatProse ? nil : "No editable prose active"),
        ]
        return pairs.map { p in
            AppCommandDescriptor(
                id: p.id,
                title: p.title,
                description: p.desc,
                scope: p.scope,
                executionMode: "ui",
                inputSchema: [:],
                producesOutput: false,
                available: p.avail,
                unavailableReason: p.reason,
                source: "mac_app"
            )
        }
    }

    private var activeSceneEntry: SceneEntry? {
        if let active = sceneRegistry.activeEntry, active.dispatcher != nil {
            return active
        }
        return sceneRegistry.allEntries.first(where: { $0.dispatcher != nil })
    }

    private func syncActiveCapabilities() {
        let next = activeSceneEntry?.capabilities ?? CommandMenuCapabilities()
        let launcherChanged = menuCapabilities.isLauncherOpen != next.isLauncherOpen
        guard menuCapabilities != next || launcherChanged else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let latest = self.activeSceneEntry?.capabilities ?? CommandMenuCapabilities()
            let didLauncherChange = self.menuCapabilities.isLauncherOpen != latest.isLauncherOpen
            if self.menuCapabilities != latest {
                self.menuCapabilities = latest
            }
            if didLauncherChange {
                KeymapStore.shared.notifyMenuSystemChanged()
            }
        }
    }
}
