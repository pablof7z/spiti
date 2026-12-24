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
    var sourcePaneID: UUID?
    var pipelineExecution: CommandPipelineExecution?
    var resolvedURI: ResolvedWorkspaceURL?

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
        arguments[key]?.nonEmptyTrimmedString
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
    func activePluginCommandDescriptors() -> [ExecutableCommandDescriptor]
}

extension CommandTargetCatalog {
    func activePluginCommandDescriptors() -> [ExecutableCommandDescriptor] { [] }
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
    let executionMode: String
    let producesOutput: Bool
    let isAvailable: @MainActor () -> Bool
    let unavailableReason: @MainActor () -> String?
    let perform: @MainActor (_ input: CommandInvocationInput) async -> CommandDispatchResult

    var title: String { CommandRegistry.builtInsByID[id]?.title ?? id }
    var description: String { CommandRegistry.builtInsByID[id]?.subtitle ?? title }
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
    private var dispatcherWaiters: [UUID: (sceneID: String?, continuation: CheckedContinuation<Bool, Never>)] = [:]
    var openOwnedURI: ((WorkspaceOwnedURI, OpenDisposition?, Bool) async -> CommandDispatchResult)?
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
            executionMode: "ui",
            producesOutput: false,
            isAvailable: canOpenSettings,
            unavailableReason: { "Settings unavailable" },
            perform: { _ in
                openSettings()
                return .executed(nil)
            }
        ))
        if let command = CommandRegistry.builtInsByID[CommandID.editorToggleToolbar] {
            registerAppCommand(AppCommandRegistration(
                id: command.id,
                executionMode: "ui",
                producesOutput: false,
                isAvailable: { true },
                unavailableReason: { nil },
                perform: { _ in
                    EditorPreferencesStore.shared.toggleToolbar()
                    return .executed(nil)
                }
            ))
        }
        if let openFolder = opener.openFolderPicker {
            registerAppCommand(AppCommandRegistration(
                id: CommandID.openFolder,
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

    func isAppScopedCommand(_ id: String) -> Bool {
        appCommands[CommandID.normalize(id)] != nil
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

    private func dispatcherReady(in sceneID: String?) -> Bool {
        if let sceneID { return sceneRegistry.entry(for: sceneID)?.dispatcher != nil }
        return hasActiveDispatcher
    }

    func waitForActiveDispatcher(sceneID: String? = nil, timeout: Duration = .seconds(5)) async -> Bool {
        if dispatcherReady(in: sceneID) { return true }
        let token = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if self.dispatcherReady(in: sceneID) {
                    continuation.resume(returning: true)
                    return
                }
                self.dispatcherWaiters[token] = (sceneID, continuation)
                Task { @MainActor [weak self] in
                    try? await Task.sleep(for: timeout)
                    guard let self, let pending = self.dispatcherWaiters.removeValue(forKey: token) else {
                        return
                    }
                    pending.continuation.resume(returning: self.dispatcherReady(in: pending.sceneID))
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                guard let self, let pending = self.dispatcherWaiters.removeValue(forKey: token) else {
                    return
                }
                pending.continuation.resume(returning: false)
            }
        }
    }

    private func notifyDispatcherWaiters() {
        let ready = dispatcherWaiters.filter { dispatcherReady(in: $0.value.sceneID) }
        for (token, waiter) in ready {
            dispatcherWaiters.removeValue(forKey: token)
            waiter.continuation.resume(returning: true)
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
        input: CommandInvocationInput = .interactive(),
        sceneID: String? = nil
    ) async -> CommandDispatchResult {
        var (normalizedTarget, mergedArgs) = target.normalizedForDispatch(merging: input.arguments)
        if case .command(let id) = normalizedTarget,
           let pipeline = KeymapStore.shared.pipelines.first(where: { $0.commandID == id }) {
            normalizedTarget = .pipeline(id: pipeline.id)
        }
        var effectiveInput = input
        effectiveInput.arguments = mergedArgs
        effectiveInput.disposition = input.disposition ?? KeymapStore.shared.overrides[target]?.disposition?.openDisposition

        #if targetEnvironment(macCatalyst)
        if sceneID == nil,
           case .command(let id) = normalizedTarget,
           id == CommandID.close,
           let keySceneID = ActiveSceneTracker.shared.currentKeySceneID(),
           sceneRegistry.entry(for: keySceneID) == nil,
           ActiveSceneTracker.shared.closeWindow(sceneID: keySceneID) {
            return .executed(nil)
        }
        #endif

        // App-scoped commands registered in `appCommands` run via their single owner even with zero windows open.
        if case .command(let id) = normalizedTarget,
           let registration = appCommands[CommandID.normalize(id)] {
            if effectiveInput.mode == .interactive, effectiveInput.pipelineExecution == nil {
                activeSceneEntry?.dispatcher?.dismissLauncherIfOpen()
            }
            if !registration.isAvailable() {
                return .unavailable(reason: registration.unavailableReason() ?? "Command unavailable")
            }
            return await registration.perform(effectiveInput)
        }

        if let sceneID {
            guard let dispatcher = sceneRegistry.entry(for: sceneID)?.dispatcher else {
                return .unavailable(reason: "Requested workspace window is unavailable")
            }
            return await dispatcher.dispatch(normalizedTarget, input: effectiveInput)
        }
        if let dispatcher = activeSceneEntry?.dispatcher {
            return await dispatcher.dispatch(normalizedTarget, input: effectiveInput)
        }

        #if targetEnvironment(macCatalyst)
        if case .command(let id) = normalizedTarget, id == CommandID.close,
           ActiveSceneTracker.shared.closeWindow() {
            return .executed(nil)
        }
        #endif

        return .unavailable(reason: "No active workspace window")
    }

    /// Daemon-only commands stay in CLI and hook discovery unless a UI plugin supplies a composer.
    func commandPipelineCatalog(pluginHost: SpitiPluginHost) -> [ExecutableCommandDescriptor] {
        let app = appCommands.values.map { command in
            ExecutableCommandDescriptor.unparameterized(
                id: command.id, title: command.title, subtitle: command.description,
                scope: "app", executionMode: command.executionMode
            )
        }
        let window = CommandRegistry.builtIns.compactMap { command -> ExecutableCommandDescriptor? in
            guard let discovery = command.discovery, appCommands[command.id] == nil,
                  BuiltInExecutableCommands.descriptor(for: command.id) == nil,
                  DevicePlatform.isMac || !command.isMacOnly else { return nil }
            return .unparameterized(
                id: command.id, title: command.title, subtitle: discovery.description,
                scope: discovery.scope.rawValue, executionMode: "ui"
            )
        }
        return BuiltInExecutableCommands.all + pluginHost.pluginExecutableCommandDescriptors()
            + (app + window).sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
    }

    func parameterizedDescriptor(id: String, pluginHost: SpitiPluginHost?) -> ExecutableCommandDescriptor? {
        let id = CommandID.normalize(id)
        return BuiltInExecutableCommands.descriptor(for: id)
            ?? pluginHost?.pluginExecutableCommandDescriptors().first { $0.id == id }
    }

    func isParameterizedCommand(_ target: CommandTarget, pluginHost: SpitiPluginHost) -> Bool {
        switch target {
        case .command(let id), .parameterizedCommand(let id, _):
            if let definition = BuiltInExecutableCommands.definition(for: id) {
                return definition.composesInLauncher
            }
            return parameterizedDescriptor(id: id, pluginHost: pluginHost)?.parameters.isEmpty == false
        default:
            return false
        }
    }

    func completeArgument(
        pluginHost: SpitiPluginHost,
        canonicalCommandID: String,
        parameterID: String,
        query: String,
        boundArguments: [String: CommandValue]
    ) async -> [PluginCommandCompletion] {
        if BuiltInExecutableCommands.descriptor(for: canonicalCommandID) != nil {
            return BuiltInExecutableCommands.completeArgument(
                commandID: canonicalCommandID, parameterID: parameterID, query: query
            )
        }
        return await pluginHost.completeLauncherArgument(
            canonicalCommandID: canonicalCommandID, parameterID: parameterID, query: query,
            boundArguments: boundArguments
        )
    }

    func displayArgument(
        pluginHost: SpitiPluginHost,
        for commandID: String,
        parameterID: String,
        value: CommandValue
    ) -> String {
        BuiltInExecutableCommands.displayTitle(commandID: commandID, parameterID: parameterID, value: value)
            ?? pluginHost.displayTitle(for: commandID, parameterID: parameterID, value: value)
            ?? value.displayText
    }

    /// Single shared formatter for parameterized command labels across Launcher pills, pins, recents, and keymaps.
    func formattedParameterizedTitle(
        pluginHost: SpitiPluginHost,
        canonicalCommandID: String,
        fallbackTitle: String,
        parameterSummary: String?,
        parameters: [PluginCommandParameter],
        boundArguments: [String: CommandValue],
        includePluginPrefix: Bool
    ) -> String {
        guard let summary = parameterSummary, !summary.isEmpty else { return fallbackTitle }
        var rendered = summary
        for param in parameters {
            let token = "{\(param.id)}"
            if let value = boundArguments[param.id], value.isBoundValue {
                let label = displayArgument(
                    pluginHost: pluginHost,
                    for: canonicalCommandID,
                    parameterID: param.id,
                    value: value
                )
                rendered = rendered.replacingOccurrences(of: token, with: label)
            }
        }
        if parameters.contains(where: { rendered.contains("{\($0.id)}") }) {
            let firstValue = parameters.compactMap { parameter -> String? in
                guard let value = boundArguments[parameter.id], value.isBoundValue else { return nil }
                return displayArgument(pluginHost: pluginHost, for: canonicalCommandID, parameterID: parameter.id, value: value)
            }.first
            rendered = firstValue.map { "\(fallbackTitle): \($0)" } ?? fallbackTitle
        }
        if includePluginPrefix,
           CommandID.isPluginCommand(canonicalCommandID),
           let hostCmd = pluginHost.launcherCommands().first(where: { $0.canonicalCommandID == canonicalCommandID }) {
            let prefix = "\(hostCmd.pluginDisplayName): "
            return rendered.hasPrefix(prefix) ? rendered : "\(prefix)\(rendered)"
        }
        return rendered
    }

    func commandParameters(id: String, pluginHost: SpitiPluginHost?) -> [PluginCommandParameter] {
        let id = CommandID.normalize(id)
        if let pipeline = KeymapStore.shared.pipelines.first(where: { $0.commandID == id }) {
            return pipeline.promptParameters
        }
        return parameterizedDescriptor(id: id, pluginHost: pluginHost)?.parameters ?? []
    }

    /// Returns live command descriptors for all Mac app commands (app commands, built-in parameterized
    /// commands, window built-ins, and active Swift UI plugins).
    func listCommandDescriptors(excluding daemonCommandIDs: Set<String> = []) -> [AppCommandDescriptor] {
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
            byID[exec.id] = exec.appCommandDescriptor(
                available: hasWindow,
                unavailableReason: hasWindow ? nil : noWindowReason
            )
        }

        // 3. Window/path built-in commands from `CommandRegistry`
        for command in CommandRegistry.builtIns where byID[command.id] == nil {
            if let discovery = command.discovery {
                byID[command.id] = discovery.descriptor(
                    id: command.id, title: command.title, hasWindow: hasWindow, caps: caps
                )
            }
        }

        let plugins = activeSceneEntry?.catalog?.activePluginCommandDescriptors() ?? []
        for descriptor in plugins where !daemonCommandIDs.contains(descriptor.id) && byID[descriptor.id] == nil {
            byID[descriptor.id] = descriptor.appCommandDescriptor(available: true)
        }

        for pipeline in KeymapStore.shared.pipelines {
            let inputSchema = Dictionary(uniqueKeysWithValues: pipeline.promptParameters.map {
                ($0.id, CommandValue.string("value"))
            })
            let lastID = pipeline.steps.last?.commandID
            let producesOutput = lastID.flatMap { byID[$0]?.producesOutput }
                ?? plugins.first(where: { $0.id == lastID })?.producesOutput
                ?? false
            byID[pipeline.commandID] = AppCommandDescriptor(
                id: pipeline.commandID,
                title: pipeline.title,
                description: "Run the saved command steps",
                scope: "window",
                executionMode: "ui",
                inputSchema: inputSchema,
                producesOutput: producesOutput,
                available: hasWindow,
                unavailableReason: hasWindow ? nil : noWindowReason,
                source: "mac_app"
            )
        }

        return byID.values.sorted { $0.id < $1.id }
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
