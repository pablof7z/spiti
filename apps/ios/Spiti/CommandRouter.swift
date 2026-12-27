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
    var dismissNavigationOverlays = false
    var sourcePaneID: UUID?
    var workspaceGroupID: UUID?
    var pipelineExecution: CommandPipelineExecution?
    var pipelineStepIndex: Int?
    var resolvedDynamicParameters: [PluginCommandParameter]?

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

    var allowsAmbientEditorContext: Bool {
        mode == .interactive && invocationContext == nil
    }

    func stringArgument(_ key: String) -> String? {
        arguments[key]?.nonEmptyTrimmedString
    }

    func implicitArguments(for parameters: [PluginCommandParameter]) -> [String: CommandValue] {
        guard mode == .programmatic,
              let path = logicalPath?.trimmingCharacters(in: .whitespacesAndNewlines),
              !path.isEmpty else { return [:] }
        return parameters.reduce(into: [:]) { arguments, parameter in
            if parameter.implicitInput == .invocationPath {
                arguments[parameter.id] = .string(path)
            }
        }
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
    var canEditPersistedNote: Bool = false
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
    let outputFields: [PluginCommandOutputField]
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
        case outputFields = "output_fields"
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
        outputFields: [PluginCommandOutputField] = [],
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
        self.outputFields = outputFields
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
        outputFields = try c.decodeIfPresent([PluginCommandOutputField].self, forKey: .outputFields) ?? []
        available = try c.decodeIfPresent(Bool.self, forKey: .available) ?? true
        unavailableReason = try c.decodeIfPresent(String.self, forKey: .unavailableReason)
        source = try c.decodeIfPresent(String.self, forKey: .source) ?? "daemon"
    }
}

@MainActor
protocol CommandTargetCatalog: AnyObject {
    func resolveInfo(for target: CommandTarget) -> ResolvedCommandTargetInfo
    var commandPluginHost: SpitiPluginHost? { get }
}

extension CommandTargetCatalog {
    var commandPluginHost: SpitiPluginHost? { nil }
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
    var openFolderPicker: (() async -> CommandDispatchResult)? = nil
}

/// Single authoritative registration for an app-scoped command owned by `SpitiApp` or `WorkspacePool`.
@MainActor
struct AppCommandRegistration {
    let id: String
    let executionMode: String
    let isAvailable: @MainActor () -> Bool
    let unavailableReason: @MainActor () -> String?
    let perform: @MainActor (_ input: CommandInvocationInput, _ sceneID: String?) async -> CommandDispatchResult

    var title: String { CommandRegistry.builtInsByID[id]?.title ?? id }
    var description: String { CommandRegistry.builtInsByID[id]?.subtitle ?? title }

    var descriptor: ExecutableCommandDescriptor {
        if let builtIn = CommandRegistry.builtInsByID[id] {
            return builtIn.executableDescriptor(scope: "app", executionMode: executionMode)
        }
        return ExecutableCommandDescriptor(
            id: id,
            title: title,
            subtitle: description,
            systemImage: "command",
            parameterSummary: nil,
            parameters: [],
            outputFields: [],
            dispositionSupport: nil,
            scope: "app",
            executionMode: executionMode,
            source: "mac_app"
        )
    }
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
        let workspaceGroupID: () -> UUID?
    }

    private let sceneRegistry = SceneRegistry<SceneEntry>(tracker: .shared)
    private var windowOpener: AppWindowOpener?
    private var appCommands: [String: AppCommandRegistration] = [:]
    private var dispatcherWaiters: [UUID: (ready: () -> Bool, continuation: CheckedContinuation<Bool, Never>)] = [:]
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

    func registerAppCommand(_ registration: AppCommandRegistration) {
        guard DevicePlatform.isMac || CommandRegistry.builtInsByID[registration.id]?.isMacOnly != true else { return }
        appCommands[CommandID.normalize(registration.id)] = registration
    }

    enum DispatchDestination {
        case app(AppCommandRegistration)
        #if targetEnvironment(macCatalyst)
        case unmanagedWindow(BuiltInCommandDefinition.UnmanagedWindowAction, sceneID: String)
        #endif
        case workspace
    }

    func dispatchDestination(for target: CommandTarget, allowUnmanagedWindow: Bool) -> DispatchDestination {
        guard case .command(let rawID) = target else { return .workspace }
        let id = CommandID.normalize(rawID)
        #if targetEnvironment(macCatalyst)
        if allowUnmanagedWindow,
           let action = CommandRegistry.builtInsByID[id]?.unmanagedWindowAction,
           let keySceneID = ActiveSceneTracker.shared.currentKeySceneID(),
           sceneRegistry.entry(for: keySceneID) == nil {
            return .unmanagedWindow(action, sceneID: keySceneID)
        }
        #endif
        if let registration = appCommands[id] { return .app(registration) }
        return .workspace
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

    func sceneID(forWorkspaceGroup groupID: UUID) -> String? {
        sceneRegistry.sceneID { $0.workspaceGroupID() == groupID && $0.dispatcher != nil }
    }

    func waitForActiveDispatcher(sceneID: String? = nil, timeout: Duration = .seconds(5)) async -> Bool {
        await waitForDispatcher(timeout: timeout) { [weak self] in
            guard let self else { return false }
            if let sceneID { return self.sceneRegistry.entry(for: sceneID)?.dispatcher != nil }
            return self.hasActiveDispatcher
        }
    }

    func waitForWorkspaceGroup(_ id: UUID, timeout: Duration = .seconds(5)) async -> Bool {
        await waitForDispatcher(timeout: timeout) { [weak self] in self?.sceneID(forWorkspaceGroup: id) != nil }
    }

    func waitForWindowDispatcher(
        sceneID: @escaping () -> String?, timeout: Duration = .seconds(5)
    ) async -> String? {
        let ready = await waitForDispatcher(timeout: timeout) { [weak self] in
            guard let self, let id = sceneID() else { return false }
            return self.sceneRegistry.entry(for: id)?.dispatcher != nil
        }
        guard ready, let id = sceneID(), sceneRegistry.entry(for: id)?.dispatcher != nil else { return nil }
        return id
    }

    private func waitForDispatcher(timeout: Duration, ready: @escaping () -> Bool) async -> Bool {
        if ready() { return true }
        let token = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if ready() {
                    continuation.resume(returning: true)
                    return
                }
                dispatcherWaiters[token] = (ready, continuation)
                Task { @MainActor [weak self] in
                    try? await Task.sleep(for: timeout)
                    guard let pending = self?.dispatcherWaiters.removeValue(forKey: token) else { return }
                    pending.continuation.resume(returning: pending.ready())
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                guard let pending = self?.dispatcherWaiters.removeValue(forKey: token) else { return }
                pending.continuation.resume(returning: false)
            }
        }
    }

    func notifyDispatcherWaiters() {
        let ready = dispatcherWaiters.filter { $0.value.ready() }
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
        workspaceGroupID: @escaping () -> UUID? = { nil },
        token: UUID = UUID()
    ) -> UUID {
        let assigned = sceneRegistry.register(
            sceneID: sceneID,
            entry: SceneEntry(
                dispatcher: dispatcher,
                catalog: catalog,
                capabilities: capabilities,
                workspaceGroupID: workspaceGroupID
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


    func preflightProgrammaticAdmission(for target: CommandTarget) -> String? {
        CommandAdmission.modeUnavailableReason(
            for: target,
            mode: .programmatic,
            pluginHost: activeCatalog?.commandPluginHost
        )
    }

    func activeSceneIDsSnapshot() -> Set<String> {
        Set(ActiveSceneTracker.shared.recentSceneIDs)
    }

    func waitForNewRegisteredScene(excluding existing: Set<String>, timeout: Duration = .seconds(5)) async -> String? {
        let ready = await waitForDispatcher(timeout: timeout) { [weak self] in
            guard let self else { return false }
            return self.firstNewRegisteredSceneID(excluding: existing) != nil
        }
        guard ready else { return nil }
        return firstNewRegisteredSceneID(excluding: existing)
    }

    private func firstNewRegisteredSceneID(excluding existing: Set<String>) -> String? {
        for id in ActiveSceneTracker.shared.recentSceneIDs where ActiveSceneTracker.isRealSceneID(id) && !existing.contains(id) {
            if sceneRegistry.entry(for: id)?.dispatcher != nil {
                return id
            }
        }
        for id in sceneRegistry.registeredSceneIDs where ActiveSceneTracker.isRealSceneID(id) && !existing.contains(id) {
            if sceneRegistry.entry(for: id)?.dispatcher != nil {
                return id
            }
        }
        if let activeID = sceneRegistry.activeSceneID,
           ActiveSceneTracker.isRealSceneID(activeID),
           !existing.contains(activeID),
           sceneRegistry.entry(for: activeID)?.dispatcher != nil {
            return activeID
        }
        return nil
    }

    func registeredSceneIDs() -> Set<String> {
        var ids = Set(ActiveSceneTracker.shared.recentSceneIDs.filter(ActiveSceneTracker.isRealSceneID))
        for id in sceneRegistry.registeredSceneIDs where ActiveSceneTracker.isRealSceneID(id) {
            ids.insert(id)
        }
        if let active = sceneRegistry.activeSceneID, ActiveSceneTracker.isRealSceneID(active) {
            ids.insert(active)
        }
        return ids
    }

    @discardableResult
    func dispatch(
        _ target: CommandTarget,
        input: CommandInvocationInput = .interactive(),
        sceneID: String? = nil
    ) async -> CommandDispatchResult {
        if let execution = input.pipelineExecution, let token = execution.workspaceToken {
            guard let sceneID, let entry = sceneRegistry.entry(for: sceneID),
                  sceneRegistry.token(for: sceneID) == token,
                  entry.workspaceGroupID() == execution.workspaceGroupID else {
                return .unavailable(reason: "The workspace changed while the saved command was running.")
            }
        }
        var (normalizedTarget, mergedArgs) = target.normalizedForDispatch(merging: input.arguments)
        if case .command(let id) = normalizedTarget,
           let pipeline = CompositeCommandRegistry.shared.pipeline(commandID: id) {
            normalizedTarget = .pipeline(id: pipeline.id)
        }
        var effectiveInput = input
        effectiveInput.arguments = mergedArgs

        let admissionHost = sceneID.flatMap { sceneRegistry.entry(for: $0)?.catalog?.commandPluginHost }
            ?? activeCatalog?.commandPluginHost
        if let reason = CommandAdmission.modeUnavailableReason(
            for: normalizedTarget,
            mode: effectiveInput.mode,
            pluginHost: admissionHost
        ) {
            return .unavailable(reason: reason)
        }

        switch dispatchDestination(
            for: normalizedTarget, allowUnmanagedWindow: sceneID == nil && effectiveInput.workspaceGroupID == nil
        ) {
        #if targetEnvironment(macCatalyst)
        case .unmanagedWindow(let action, let sceneID):
            return action.perform(sceneID: sceneID)
                ? .executed(nil) : .unavailable(reason: "The active window changed before dispatch.")
        #endif
        case .app(let registration):
            if let groupID = effectiveInput.workspaceGroupID, let sceneID,
               sceneRegistry.entry(for: sceneID)?.workspaceGroupID() != groupID {
                return .unavailable(reason: "The requested workspace changed before dispatch.")
            }
            if effectiveInput.mode == .interactive, effectiveInput.pipelineExecution == nil {
                activeSceneEntry?.dispatcher?.dismissLauncherIfOpen()
            }
            if !registration.isAvailable() {
                return .unavailable(reason: registration.unavailableReason() ?? "Command unavailable")
            }
            return await registration.perform(effectiveInput, sceneID)
        case .workspace:
            break
        }

        if let groupID = effectiveInput.workspaceGroupID {
            guard let sceneID, sceneRegistry.entry(for: sceneID)?.workspaceGroupID() == groupID else {
                return .unavailable(reason: "The requested workspace changed before dispatch.")
            }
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

        return .unavailable(reason: "No active workspace window")
    }

    func commandPipelineCatalog(pluginHost: SpitiPluginHost) -> [ExecutableCommandDescriptor] {
        CommandDiscovery.composable(appCommands: appCommands, plugins: pluginHost.pluginExecutableCommandDescriptors())
    }

    func listCommandDescriptors(
        excluding daemonCommandIDs: Set<String> = [], includeDynamicParameters: Bool = true
    ) async -> [AppCommandDescriptor] {
        let scene = activeSceneEntry
        let host = scene?.catalog?.commandPluginHost
        let registeredCommands = appCommands
        let hasWindow = scene?.dispatcher != nil
        let capabilities = scene?.capabilities ?? CommandMenuCapabilities()
        let plugins = host?.pluginExecutableCommandDescriptors() ?? []
        let pipelines = CompositeCommandRegistry.shared.all
        let schemas: [UUID: [PluginCommandParameter]]
        if includeDynamicParameters, let host, hasWindow {
            let commands = CommandDiscovery.composable(appCommands: registeredCommands, plugins: plugins)
            let byID = Dictionary(commands.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            let steps = pipelines.filter { !CommandPipeline.askSlots(in: $0.steps).isEmpty }.flatMap(\.steps)
            schemas = await ParameterizedCommandCatalog.resolvedPipelineStepSchemas(
                for: steps, pluginHost: host, descriptor: { byID[$0] }
            )
        } else {
            schemas = [:]
        }
        return CommandDiscovery.live(
            appCommands: registeredCommands, windowAvailable: hasWindow, capabilities: capabilities,
            plugins: plugins, pipelines: pipelines, pipelineSchemas: schemas,
            excluding: daemonCommandIDs
        )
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
