import Foundation
import SpitiPluginKit
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// Distinguishes interactive UI triggers (`⌘P`, hotkeys, menus) from headless/programmatic
/// callers (`spiti run`, hooks, pipeline steps).
enum CommandInvocationMode: Equatable, Sendable {
    case interactive
    case programmatic
}

/// Correlation token passed through `AppWindowOpener.openNewWindow` so concurrent
/// `New Window` and foreground `run` bootstrap requests correlate deterministically
/// without race-prone scene-set diffing.
struct NewWindowOpenRequest: Codable, Hashable, Sendable {
    let requestID: UUID

    init(requestID: UUID = UUID()) {
        self.requestID = requestID
    }
}

/// Unified input envelope passed into `WorkspaceCommandRouter.shared.dispatch(_:input:)`.
struct CommandInvocationInput: Equatable, Sendable {
    var mode: CommandInvocationMode
    var logicalPath: String?
    var arguments: [String: CommandValue]
    var invocationContext: CommandValue?
    var dismissNavigationOverlays = false
    var sourcePaneID: UUID?
    var workspaceGroupID: UUID?
    var pipelineExecution: CommandPipelineExecution?
    var pipelineStepIndex: Int?
    var resolvedDynamicParameters: [CommandParameter]?

    init(
        mode: CommandInvocationMode = .interactive,
        logicalPath: String? = nil,
        arguments: [String: CommandValue] = [:],
        invocationContext: CommandValue? = nil
    ) {
        self.mode = mode
        self.logicalPath = logicalPath
        self.arguments = arguments
        self.invocationContext = invocationContext
    }

    static func interactive(
        logicalPath: String? = nil,
        arguments: [String: CommandValue] = [:]
    ) -> CommandInvocationInput {
        CommandInvocationInput(
            mode: .interactive,
            logicalPath: logicalPath,
            arguments: arguments,
            invocationContext: nil
        )
    }

    static func programmatic(
        logicalPath: String? = nil,
        arguments: [String: CommandValue] = [:],
        invocationContext: CommandValue? = nil
    ) -> CommandInvocationInput {
        CommandInvocationInput(
            mode: .programmatic,
            logicalPath: logicalPath,
            arguments: arguments,
            invocationContext: invocationContext
        )
    }

    var allowsAmbientEditorContext: Bool {
        mode == .interactive && invocationContext == nil
    }

    func stringArgument(_ key: String) -> String? {
        arguments[key]?.nonEmptyTrimmedString
    }

    func implicitArguments(for parameters: [CommandParameter]) -> [String: CommandValue] {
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
    func openResolvedURI(
        _ uri: String,
        disposition: Disposition,
        dismissNavigationOverlays: Bool
    ) async -> CommandDispatchResult
    func openResolvedFolder(
        _ deepLink: SpitiFolderDeepLink,
        dismissNavigationOverlays: Bool
    ) async -> CommandDispatchResult
}

extension WorkspaceCommandDispatcher {
    func dismissLauncherIfOpen() {}

    func openResolvedURI(
        _ uri: String,
        disposition: Disposition,
        dismissNavigationOverlays: Bool
    ) async -> CommandDispatchResult {
        let args: [String: CommandValue] = [
            "uri": .string(uri),
            CommandParameterID.disposition: .string(disposition.wireValue),
        ]
        var input = CommandInvocationInput.programmatic(arguments: args)
        input.dismissNavigationOverlays = dismissNavigationOverlays
        return await dispatch(.command(id: CommandID.openURI), input: input)
    }

    func openResolvedFolder(
        _ deepLink: SpitiFolderDeepLink,
        dismissNavigationOverlays: Bool
    ) async -> CommandDispatchResult {
        guard let file = deepLink.relativePath, !file.isEmpty else {
            return .executed(nil)
        }
        return await openResolvedURI(
            file,
            disposition: deepLink.disposition ?? .currentPane,
            dismissNavigationOverlays: dismissNavigationOverlays
        )
    }
}

/// Imperative SwiftUI window/picker plumbing kept separate from app-command registrations.
@MainActor
struct AppWindowOpener {
    var openNewWindow: (NewWindowOpenRequest?) -> Void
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
    let perform: @MainActor (_ input: CommandInvocationInput, _ sceneID: String?, _ activate: Bool) async -> CommandDispatchResult

    init(
        id: String,
        executionMode: String,
        isAvailable: @MainActor @escaping () -> Bool,
        unavailableReason: @MainActor @escaping () -> String?,
        perform: @MainActor @escaping (_ input: CommandInvocationInput, _ sceneID: String?, _ activate: Bool) async -> CommandDispatchResult
    ) {
        self.id = id
        self.executionMode = executionMode
        self.isAvailable = isAvailable
        self.unavailableReason = unavailableReason
        self.perform = perform
    }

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
            scope: "app",
            executionMode: executionMode,
            source: "mac_app"
        )
    }
}

/// Keyed readiness tokens for `WorkspaceCommandRouter`.
enum SceneReadinessKey: Hashable {
    case anyActiveDispatcher
    case scene(String)
    case workspaceGroup(UUID)
    case newWindowRequest(UUID)
}

/// Platform-agnostic command router (Mac Catalyst and iPadOS) that keeps active workspace
/// dispatch reachable from `SpitiCommands`, `SpitiMacAppDelegate`, CLI, and hooks.
///
/// Maintains command-routing O(1) projections (`eligibleForegroundScenes`, `eligibleRecencyScenes`,
/// `eligibleScenesByGroup`, `scenesBySession`) on top of policy-free `SceneRegistry` + `ActiveSceneTracker`,
/// and uses keyed `ReadinessWaiter<SceneReadinessKey, String>` for zero-polling wakeups.
@MainActor
final class WorkspaceCommandRouter: ObservableObject {
    static let shared = WorkspaceCommandRouter()

    private struct SceneEntry {
        weak var dispatcher: (any WorkspaceCommandDispatcher)?
        weak var catalog: (any CommandTargetCatalog)?
        var capabilities: CommandMenuCapabilities
        var sessionID: UUID?
        var groupID: UUID?
    }

    private let tracker: ActiveSceneTracker
    private let sceneRegistry: SceneRegistry<SceneEntry>
    private let keySceneIDProvider: @MainActor () -> String?
    private var windowOpener: AppWindowOpener?
    private var appCommands: [String: AppCommandRegistration] = [:]
    private let readinessWaiter = ReadinessWaiter<SceneReadinessKey, String>()
    private var activeSceneLifecycleObserverID: Int?

    // O(1) command-routing projections over dispatcher-bearing scenes.
    private var eligibleForegroundScenes = OrderedRecencyIndex<String>()
    private var eligibleRecencyScenes = OrderedRecencyIndex<String>()
    private var eligibleScenesByGroup: [UUID: OrderedRecencyIndex<String>] = [:]
    private var scenesBySession: [UUID: Set<String>] = [:]
    private var completedNewWindowRequests: [UUID: String] = [:]

    /// O(1) reverse-join callback invoked after a scene registers a dispatcher.
    var onSceneDispatcherRegistered: ((String) -> Void)?

    @Published private(set) var menuCapabilities = CommandMenuCapabilities()

    init(
        tracker: ActiveSceneTracker = .shared,
        keySceneIDProvider: (@MainActor () -> String?)? = nil
    ) {
        self.tracker = tracker
        self.sceneRegistry = SceneRegistry<SceneEntry>(tracker: tracker)
        self.keySceneIDProvider = keySceneIDProvider ?? Self.defaultKeySceneID
        self.activeSceneLifecycleObserverID = tracker.addLifecycleObserver { [weak self] event in
            self?.handleSceneFocusLifecycle(event)
        }
    }

    private static func defaultKeySceneID() -> String? {
        #if targetEnvironment(macCatalyst)
        for scene in UIApplication.shared.connectedScenes {
            guard let windowScene = scene as? UIWindowScene else { continue }
            if windowScene.keyWindow?.isKeyWindow == true {
                return windowScene.session.persistentIdentifier
            }
        }
        #endif
        return nil
    }

    deinit {
        if let id = activeSceneLifecycleObserverID {
            let tracker = self.tracker
            Task { @MainActor in tracker.removeObserver(id) }
        }
    }

    var activeCatalog: (any CommandTargetCatalog)? {
        activeSceneEntry?.catalog
    }

    var hasActiveDispatcher: Bool {
        activeSceneEntry?.dispatcher != nil
    }

    func hasDispatcher(forSceneID sceneID: String) -> Bool {
        sceneRegistry.entry(for: sceneID)?.dispatcher != nil
    }

    func dispatcher(forSceneID sceneID: String) -> (any WorkspaceCommandDispatcher)? {
        sceneRegistry.entry(for: sceneID)?.dispatcher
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
           let keySceneID = keySceneIDProvider(),
           sceneRegistry.entry(for: keySceneID) == nil {
            return .unmanagedWindow(action, sceneID: keySceneID)
        }
        #endif
        if let registration = appCommands[id] { return .app(registration) }
        return .workspace
    }

    @discardableResult
    func openNewWindowIfAvailable(request: NewWindowOpenRequest? = nil) -> Bool {
        guard let windowOpener else { return false }
        windowOpener.openNewWindow(request)
        return true
    }

    @discardableResult
    func openWorkspaceWindowIfAvailable(_ location: WorkspaceLocation) -> Bool {
        guard let openWorkspace = windowOpener?.openWorkspaceWindow else { return false }
        openWorkspace(location)
        return true
    }

    /// O(1) lookup of an eligible scene registered for `groupID`.
    func sceneID(forWorkspaceGroup groupID: UUID) -> String? {
        while let candidate = eligibleScenesByGroup[groupID]?.first {
            if let entry = sceneRegistry.entry(for: candidate),
               entry.dispatcher != nil,
               entry.groupID == groupID {
                return candidate
            }
            pruneIneligibleScene(candidate)
        }
        return nil
    }

    func waitForActiveDispatcher(sceneID: String? = nil, timeout: Duration = .seconds(5)) async -> Bool {
        if let sceneID {
            let resolved = await readinessWaiter.wait(for: .scene(sceneID), timeout: timeout) {
                self.hasDispatcher(forSceneID: sceneID) ? sceneID : nil
            }
            return resolved != nil
        }
        let resolved = await readinessWaiter.wait(for: .anyActiveDispatcher, timeout: timeout) {
            self.activeEligibleSceneID()
        }
        return resolved != nil
    }

    func waitForWorkspaceGroup(_ id: UUID, timeout: Duration = .seconds(5)) async -> Bool {
        let resolved = await readinessWaiter.wait(for: .workspaceGroup(id), timeout: timeout) {
            self.sceneID(forWorkspaceGroup: id)
        }
        return resolved != nil
    }

    func waitForNewWindowRequest(_ requestID: UUID, timeout: Duration = .seconds(5)) async -> String? {
        let sceneID = await readinessWaiter.wait(for: .newWindowRequest(requestID), timeout: timeout) {
            if let existing = self.completedNewWindowRequests[requestID], self.hasDispatcher(forSceneID: existing) {
                return existing
            }
            return nil
        }
        completedNewWindowRequests.removeValue(forKey: requestID)
        return sceneID
    }

    @discardableResult
    func register(
        sceneID: String,
        dispatcher: any WorkspaceCommandDispatcher,
        capabilities: CommandMenuCapabilities,
        catalog: any CommandTargetCatalog,
        sessionID: UUID? = nil,
        workspaceGroupID: @escaping () -> UUID? = { nil },
        newWindowRequestID: UUID? = nil,
        token: UUID = UUID()
    ) -> UUID {
        let resolvedGroupID = workspaceGroupID()
        if let existing = sceneRegistry.entry(for: sceneID) {
            detachSceneProjections(sceneID: sceneID, sessionID: existing.sessionID, groupID: existing.groupID)
        }
        let assigned = sceneRegistry.register(
            sceneID: sceneID,
            entry: SceneEntry(
                dispatcher: dispatcher,
                catalog: catalog,
                capabilities: capabilities,
                sessionID: sessionID,
                groupID: resolvedGroupID
            ),
            token: token
        )
        attachEligibleSceneProjections(sceneID: sceneID, sessionID: sessionID, groupID: resolvedGroupID)
        if let newWindowRequestID {
            completedNewWindowRequests[newWindowRequestID] = sceneID
        }
        syncActiveCapabilities()

        // Signal readiness waiters only after all routing state is committed.
        readinessWaiter.signal(key: .scene(sceneID), value: sceneID)
        readinessWaiter.signal(key: .anyActiveDispatcher, value: sceneID)
        if let resolvedGroupID {
            readinessWaiter.signal(key: .workspaceGroup(resolvedGroupID), value: sceneID)
        }
        if let newWindowRequestID {
            readinessWaiter.signal(key: .newWindowRequest(newWindowRequestID), value: sceneID)
        }
        onSceneDispatcherRegistered?(sceneID)
        return assigned
    }

    /// Rekeys `eligibleScenesByGroup` in O(1) per attached scene when a workspace session switches group.
    func updateWorkspaceGroup(forSession sessionID: UUID, to newGroupID: UUID?) {
        guard let attachedScenes = scenesBySession[sessionID] else { return }
        for sceneID in attachedScenes {
            guard let token = sceneRegistry.token(for: sceneID),
                  let existing = sceneRegistry.entry(for: sceneID) else { continue }
            let oldGroupID = existing.groupID
            guard oldGroupID != newGroupID else { continue }
            if let oldGroupID {
                removeScene(sceneID, fromGroup: oldGroupID)
            }
            sceneRegistry.update(sceneID: sceneID, token: token) { entry in
                entry.groupID = newGroupID
            }
            if existing.dispatcher != nil, let newGroupID {
                var groupIndex = eligibleScenesByGroup[newGroupID] ?? OrderedRecencyIndex<String>()
                groupIndex.moveToFront(sceneID)
                eligibleScenesByGroup[newGroupID] = groupIndex
                readinessWaiter.signal(key: .workspaceGroup(newGroupID), value: sceneID)
            }
        }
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
        tracker.markActive(sceneID: sceneID)
    }

    func unregister(sceneID: String, token: UUID? = nil) {
        if let token, let existingToken = sceneRegistry.token(for: sceneID), existingToken != token {
            return
        }
        if let existing = sceneRegistry.entry(for: sceneID) {
            detachSceneProjections(sceneID: sceneID, sessionID: existing.sessionID, groupID: existing.groupID)
        }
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

    func registeredSceneIDs() -> Set<String> {
        var ids = Set(tracker.recentSceneIDs.filter(ActiveSceneTracker.isRealSceneID))
        for id in sceneRegistry.registeredSceneIDs where ActiveSceneTracker.isRealSceneID(id) {
            ids.insert(id)
        }
        if let active = sceneRegistry.activeSceneID, ActiveSceneTracker.isRealSceneID(active) {
            ids.insert(active)
        }
        return ids
    }

    private func pipelineScene(preferred: String?, input: CommandInvocationInput) -> String? {
        guard let execution = input.pipelineExecution, let session = execution.workspaceSession else {
            return preferred
        }
        @MainActor func belongsToSession(_ id: String) -> Bool {
            guard let entry = sceneRegistry.entry(for: id), entry.groupID == execution.workspaceGroupID,
                  let host = entry.catalog?.commandPluginHost else { return false }
            return ObjectIdentifier(host) == session
        }
        if let preferred, belongsToSession(preferred) { return preferred }
        guard (input.pipelineStepIndex ?? 0) > 0 else { return nil }
        for id in sceneRegistry.registeredSceneIDs where belongsToSession(id) {
            return id
        }
        return nil
    }

    @discardableResult
    func dispatch(
        _ target: CommandTarget,
        input: CommandInvocationInput = .interactive(),
        sceneID invokingSceneID: String? = nil,
        activate: Bool = false
    ) async -> CommandDispatchResult {
        let sceneID = pipelineScene(preferred: invokingSceneID, input: input)
        if sceneID == nil, invokingSceneID != nil, input.pipelineExecution?.workspaceSession != nil,
           (input.pipelineStepIndex ?? 0) == 0 {
            return .unavailable(reason: "The workspace changed while the saved command was running.")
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
            for: normalizedTarget, allowUnmanagedWindow: sceneID == nil && effectiveInput.workspaceGroupID == nil && input.pipelineExecution == nil
        ) {
        #if targetEnvironment(macCatalyst)
        case .unmanagedWindow(let action, let sceneID):
            return action.perform(sceneID: sceneID)
                ? .executed(nil) : .unavailable(reason: "The active window changed before dispatch.")
        #endif
        case .app(let registration):
            if let groupID = effectiveInput.workspaceGroupID, let sceneID,
               sceneRegistry.entry(for: sceneID)?.groupID != groupID {
                return .unavailable(reason: "The requested workspace changed before dispatch.")
            }
            if !registration.isAvailable() {
                return .unavailable(reason: registration.unavailableReason() ?? "Command unavailable")
            }
            // Prompting-aware dismissal: only dismiss the launcher if the app command is not
            // going to prompt for missing required parameters.
            if effectiveInput.mode == .interactive,
               effectiveInput.pipelineExecution == nil,
               !willAppCommandPrompt(registration: registration, input: effectiveInput) {
                activeSceneEntry?.dispatcher?.dismissLauncherIfOpen()
            }
            return await registration.perform(effectiveInput, sceneID, activate)
        case .workspace:
            break
        }

        if let groupID = effectiveInput.workspaceGroupID {
            guard let sceneID, sceneRegistry.entry(for: sceneID)?.groupID == groupID else {
                return .unavailable(reason: "The requested workspace changed before dispatch.")
            }
        }
        if let sceneID {
            guard let dispatcher = sceneRegistry.entry(for: sceneID)?.dispatcher else {
                return .unavailable(reason: "Requested workspace window is unavailable")
            }
            return await dispatcher.dispatch(normalizedTarget, input: effectiveInput)
        }
        if input.pipelineExecution?.workspaceSession == nil, let dispatcher = activeSceneEntry?.dispatcher {
            return await dispatcher.dispatch(normalizedTarget, input: effectiveInput)
        }

        return .unavailable(reason: "No active workspace window")
    }

    func commandPipelineCatalog(pluginHost: SpitiPluginHost) -> [ExecutableCommandDescriptor] {
        CommandDiscovery.composable(appCommands: appCommands, plugins: pluginHost.pluginExecutableCommandDescriptors())
    }

    func saveableCommandCatalog(pluginHost: SpitiPluginHost) -> [ExecutableCommandDescriptor] {
        CommandDiscovery.saveable(appCommands: appCommands, plugins: pluginHost.pluginExecutableCommandDescriptors())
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
        let schemas: [UUID: [CommandParameter]]
        if includeDynamicParameters, let host, hasWindow {
            let commands = CommandDiscovery.saveable(appCommands: registeredCommands, plugins: plugins)
            let byID = Dictionary(commands.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            let steps = pipelines.flatMap(\.steps)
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

    // MARK: - O(1) Scene Projections

    private var activeSceneEntry: SceneEntry? {
        guard let id = activeEligibleSceneID() else { return nil }
        return sceneRegistry.entry(for: id)
    }

    private func activeEligibleSceneID() -> String? {
        #if targetEnvironment(macCatalyst)
        if let keySceneID = keySceneIDProvider(),
           sceneRegistry.entry(for: keySceneID)?.dispatcher != nil {
            return keySceneID
        }
        #endif
        while let id = eligibleForegroundScenes.first {
            if sceneRegistry.entry(for: id)?.dispatcher != nil {
                return id
            }
            pruneIneligibleScene(id)
        }
        while let id = eligibleRecencyScenes.first {
            if sceneRegistry.entry(for: id)?.dispatcher != nil {
                return id
            }
            pruneIneligibleScene(id)
        }
        return nil
    }

    private func attachEligibleSceneProjections(sceneID: String, sessionID: UUID?, groupID: UUID?) {
        eligibleRecencyScenes.moveToFront(sceneID)
        if tracker.isForeground(sceneID: sceneID) {
            eligibleForegroundScenes.moveToFront(sceneID)
        }
        if let groupID {
            var groupIndex = eligibleScenesByGroup[groupID] ?? OrderedRecencyIndex<String>()
            groupIndex.moveToFront(sceneID)
            eligibleScenesByGroup[groupID] = groupIndex
        }
        if let sessionID {
            scenesBySession[sessionID, default: []].insert(sceneID)
        }
    }

    private func detachSceneProjections(sceneID: String, sessionID: UUID?, groupID: UUID?) {
        eligibleForegroundScenes.remove(sceneID)
        eligibleRecencyScenes.remove(sceneID)
        if let groupID {
            removeScene(sceneID, fromGroup: groupID)
        }
        if let sessionID {
            if var set = scenesBySession[sessionID] {
                set.remove(sceneID)
                if set.isEmpty {
                    scenesBySession.removeValue(forKey: sessionID)
                } else {
                    scenesBySession[sessionID] = set
                }
            }
        }
    }

    private func pruneIneligibleScene(_ sceneID: String) {
        let entry = sceneRegistry.entry(for: sceneID)
        detachSceneProjections(sceneID: sceneID, sessionID: entry?.sessionID, groupID: entry?.groupID)
    }

    private func removeScene(_ sceneID: String, fromGroup groupID: UUID) {
        guard var groupIndex = eligibleScenesByGroup[groupID] else { return }
        groupIndex.remove(sceneID)
        if groupIndex.isEmpty {
            eligibleScenesByGroup.removeValue(forKey: groupID)
        } else {
            eligibleScenesByGroup[groupID] = groupIndex
        }
    }

    private func handleSceneFocusLifecycle(_ event: SceneFocusLifecycleEvent) {
        switch event {
        case .focused(let sceneID):
            if let entry = sceneRegistry.entry(for: sceneID), entry.dispatcher != nil {
                eligibleRecencyScenes.moveToFront(sceneID)
                eligibleForegroundScenes.moveToFront(sceneID)
                if let groupID = entry.groupID, var groupIndex = eligibleScenesByGroup[groupID] {
                    groupIndex.moveToFront(sceneID)
                    eligibleScenesByGroup[groupID] = groupIndex
                }
            }
        case .foregroundChanged(let sceneID, let isForeground):
            if isForeground {
                if sceneRegistry.entry(for: sceneID)?.dispatcher != nil {
                    eligibleForegroundScenes.moveToFront(sceneID)
                }
            } else {
                eligibleForegroundScenes.remove(sceneID)
            }
        case .removed(let sceneID):
            pruneIneligibleScene(sceneID)
        }
        syncActiveCapabilities()
    }

    private func willAppCommandPrompt(registration: AppCommandRegistration, input: CommandInvocationInput) -> Bool {
        registration.descriptor.parameters.contains { param in
            !param.isOptional && input.arguments[param.id] == nil && param.defaultValue == nil
        }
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
