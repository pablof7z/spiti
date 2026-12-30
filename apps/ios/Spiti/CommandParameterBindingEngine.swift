import Foundation
import Observation
import SpitiPluginKit

/// Thread-safe cooperative cancellation flag shared between `ParameterRefreshCoalescer`
/// and long-running provider work so timed-out or retired tasks release pool permits immediately.
final class CancellationFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    func cancel() {
        lock.lock()
        cancelled = true
        lock.unlock()
    }
}

/// Bounded per-`(workspaceID, pluginID)` concurrency pool ensuring a slow plugin provider
/// cannot starve other workspaces/plugins or leak permits on cancellation/timeout.
@MainActor
final class PluginProviderConcurrencyPool {
    struct PoolKey: Hashable, Sendable {
        let workspaceID: String
        let pluginID: String
    }

    private struct Waiter {
        let token: UUID
        let continuation: CheckedContinuation<Bool, Never>
    }

    private let maxConcurrentPerKey: Int
    private var activeCounts: [PoolKey: Int] = [:]
    private var queues: [PoolKey: [Waiter]] = [:]

    init(maxConcurrentPerKey: Int = 2) {
        self.maxConcurrentPerKey = max(1, maxConcurrentPerKey)
    }

    func activeCount(for key: PoolKey) -> Int {
        activeCounts[key] ?? 0
    }

    func acquire(key: PoolKey, flag: CancellationFlag) async -> Bool {
        if flag.isCancelled || Task.isCancelled { return false }
        let current = activeCounts[key] ?? 0
        if current < maxConcurrentPerKey {
            activeCounts[key] = current + 1
            return true
        }
        let token = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if flag.isCancelled || Task.isCancelled {
                    continuation.resume(returning: false)
                    return
                }
                let latest = activeCounts[key] ?? 0
                if latest < maxConcurrentPerKey {
                    activeCounts[key] = latest + 1
                    continuation.resume(returning: true)
                    return
                }
                queues[key, default: []].append(Waiter(token: token, continuation: continuation))
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.cancelWaiter(key: key, token: token)
            }
        }
    }

    func release(key: PoolKey) {
        if var queue = queues[key], !queue.isEmpty {
            let next = queue.removeFirst()
            if queue.isEmpty {
                queues.removeValue(forKey: key)
            } else {
                queues[key] = queue
            }
            next.continuation.resume(returning: true)
            return
        }
        let current = activeCounts[key] ?? 0
        if current <= 1 {
            activeCounts.removeValue(forKey: key)
        } else {
            activeCounts[key] = current - 1
        }
    }

    private func cancelWaiter(key: PoolKey, token: UUID) {
        guard var queue = queues[key],
              let index = queue.firstIndex(where: { $0.token == token }) else { return }
        let waiter = queue.remove(at: index)
        if queue.isEmpty {
            queues.removeValue(forKey: key)
        } else {
            queues[key] = queue
        }
        waiter.continuation.resume(returning: false)
    }
}

/// Coalesces async plugin dynamic-parameter and completion refreshes by
/// `(editorSessionID, stepID, outputKey)` with explicit `ownerToken`, per-`(workspaceID, pluginID)`
/// concurrency pool, `CancellationFlag` + deadline, and explicit retirement on dismissal/reset/teardown.
@MainActor
final class ParameterRefreshCoalescer {
    enum OutputKey: Hashable, Sendable {
        case dynamicSchema(selectorParameterID: String)
        case completions(parameterID: String)
    }

    struct WorkKey: Hashable, Sendable {
        let editorSessionID: UUID
        let stepID: UUID
        let outputKey: OutputKey
    }

    private struct ActiveWork {
        let ownerToken: UUID
        let flag: CancellationFlag
        let task: Task<Void, Never>
        let deadlineTask: Task<Void, Never>
        let onFinish: (@MainActor () -> Void)?
    }

    static let shared = ParameterRefreshCoalescer()

    let pool: PluginProviderConcurrencyPool
    private var activeWork: [WorkKey: ActiveWork] = [:]

    init(pool: PluginProviderConcurrencyPool? = nil) {
        self.pool = pool ?? PluginProviderConcurrencyPool()
    }

    var pendingWorkCount: Int {
        activeWork.count
    }

    /// Schedules coalesced async work for `key`, cancelling any prior in-flight work for the same key.
    /// `onFinish` is guaranteed to run at most once on `@MainActor` across normal completion,
    /// pool-acquire failure, timeout, explicit cancel, supersede, and session retirement.
    func schedule<Result: Sendable>(
        key: WorkKey,
        workspaceID: String,
        pluginID: String,
        timeout: Duration = .seconds(5),
        operation: @escaping @MainActor (CancellationFlag) async -> Result,
        onResult: @escaping @MainActor (Result) -> Void,
        onFinish: (@MainActor () -> Void)? = nil
    ) {
        cancel(key: key)
        let ownerToken = UUID()
        let flag = CancellationFlag()
        let poolKey = PluginProviderConcurrencyPool.PoolKey(workspaceID: workspaceID, pluginID: pluginID)

        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            let acquired = await self.pool.acquire(key: poolKey, flag: flag)
            guard acquired else {
                self.finishIfCurrent(key: key, ownerToken: ownerToken)
                return
            }
            defer {
                self.pool.release(key: poolKey)
                self.finishIfCurrent(key: key, ownerToken: ownerToken)
            }
            guard !flag.isCancelled, !Task.isCancelled else { return }
            let result = await operation(flag)
            if !flag.isCancelled, !Task.isCancelled,
               let entry = self.takeIfCurrent(key: key, ownerToken: ownerToken) {
                entry.onFinish?()
                onResult(result)
            } else {
                self.finishIfCurrent(key: key, ownerToken: ownerToken)
            }
        }

        let deadlineTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: timeout)
            } catch {
                return
            }
            guard let self, self.activeWork[key]?.ownerToken == ownerToken else { return }
            flag.cancel()
            task.cancel()
            self.finishIfCurrent(key: key, ownerToken: ownerToken)
        }

        activeWork[key] = ActiveWork(
            ownerToken: ownerToken,
            flag: flag,
            task: task,
            deadlineTask: deadlineTask,
            onFinish: onFinish
        )
    }

    func cancel(key: WorkKey) {
        guard let existing = activeWork.removeValue(forKey: key) else { return }
        existing.flag.cancel()
        existing.deadlineTask.cancel()
        existing.task.cancel()
        existing.onFinish?()
    }

    /// Retires all pending work belonging to an editor session (on dismissal, `reset()`, workspace switch, or teardown).
    func retire(editorSessionID: UUID) {
        let keys = activeWork.keys.filter { $0.editorSessionID == editorSessionID }
        for key in keys {
            cancel(key: key)
        }
    }

    /// Retires all pending work belonging to a single step.
    func retire(editorSessionID: UUID, stepID: UUID) {
        let keys = activeWork.keys.filter { $0.editorSessionID == editorSessionID && $0.stepID == stepID }
        for key in keys {
            cancel(key: key)
        }
    }

    func cancelAll() {
        let keys = Array(activeWork.keys)
        for key in keys {
            cancel(key: key)
        }
    }

    private func takeIfCurrent(key: WorkKey, ownerToken: UUID) -> ActiveWork? {
        guard activeWork[key]?.ownerToken == ownerToken else { return nil }
        guard let entry = activeWork.removeValue(forKey: key) else { return nil }
        entry.deadlineTask.cancel()
        return entry
    }

    private func finishIfCurrent(key: WorkKey, ownerToken: UUID) {
        takeIfCurrent(key: key, ownerToken: ownerToken)?.onFinish?()
    }
}

/// Pure value-type parameter-binding model for a single command step.
/// Shared across Omnibar options, missing-parameter prompting, `|` piping, and Settings.
struct CommandBindingStep: Equatable, Identifiable, Sendable {
    struct MutationEffect: Equatable, Sendable {
        let didChange: Bool
        let refreshSelectorID: String?
        let invalidatedCompletionIDs: Set<String>
    }

    let id: UUID
    let commandID: String
    let title: String
    let systemImage: String
    let footerVerb: String
    let parameterSummary: String?
    var baseParameters: [CommandParameter]
    /// Layer-2 plugin dynamic parameter groups keyed by selector parameter ID.
    var pluginDynamicGroupsBySelector: [String: DynamicParameterGroup]
    let outputFields: [PluginCommandOutputField]
    var arguments: [String: CommandStepArgument]

    init(
        id: UUID = UUID(),
        commandID: String,
        title: String,
        systemImage: String = "command",
        footerVerb: String? = nil,
        parameterSummary: String? = nil,
        baseParameters: [CommandParameter],
        pluginDynamicGroups: [DynamicParameterGroup] = [],
        outputFields: [PluginCommandOutputField] = [],
        arguments: [String: CommandStepArgument] = [:]
    ) {
        let normalizedID = CommandID.normalize(commandID)
        self.id = id
        self.commandID = normalizedID
        self.title = title
        self.systemImage = systemImage
        self.footerVerb = footerVerb
            ?? BuiltInExecutableCommands.definition(for: normalizedID)?.launcherFooterVerb
            ?? "run"
        self.parameterSummary = parameterSummary
        self.baseParameters = baseParameters
        var groupsMap: [String: DynamicParameterGroup] = [:]
        for group in pluginDynamicGroups where !group.parameters.isEmpty {
            groupsMap[group.parentParameterID] = group
        }
        self.pluginDynamicGroupsBySelector = groupsMap
        self.outputFields = outputFields
        self.arguments = arguments
    }

    var pluginDynamicGroups: [DynamicParameterGroup] {
        pluginDynamicGroupsBySelector.keys.sorted().compactMap { pluginDynamicGroupsBySelector[$0] }
    }

    var resolvedSchema: ResolvedParameterSchema {
        ParameterTypeRegistry.shared.resolveSchema(
            base: baseParameters,
            pluginDynamic: pluginDynamicGroups
        )
    }

    var parameters: [CommandParameter] {
        resolvedSchema.parameters
    }

    var dynamicParameters: [CommandParameter] {
        let baseIDs = Set(baseParameters.map(\.id))
        return parameters.filter { !baseIDs.contains($0.id) }
    }

    var literalArguments: [String: CommandValue] {
        CommandPipelineStep.literalArguments(in: arguments)
    }

    var pluginDynamicSelectorIDs: [String] {
        baseParameters
            .filter { $0.definesDynamicParameters == true && $0.semanticType != .disposition }
            .map(\.id)
    }

    var unboundRequiredParameters: [CommandParameter] {
        parameters.filter { param in
            guard !param.isOptional, param.defaultValue == nil else { return false }
            switch arguments[param.id] {
            case .output:
                return false
            case .literal(let value):
                return !value.isBoundValue
            case nil:
                return true
            }
        }
    }

    var isFullyBound: Bool {
        unboundRequiredParameters.isEmpty
    }

    @discardableResult
    mutating func setBinding(_ binding: CommandStepArgument?, for parameterID: String) -> MutationEffect {
        let previousSchema = resolvedSchema
        let previousValue = arguments[parameterID]
        let cleaned: CommandStepArgument?
        if case .literal(let value) = binding, !value.isBoundValue {
            cleaned = nil
        } else {
            cleaned = binding
        }
        arguments = ParameterTypeRegistry.shared.mutateBinding(
            bindings: arguments,
            set: cleaned,
            for: parameterID,
            previousSchema: previousSchema,
            nextSchema: previousSchema
        )
        let didChange = previousValue != arguments[parameterID]
        var refreshSelector: String?
        let baseByID = Dictionary(baseParameters.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        if didChange,
           let baseParam = baseByID[parameterID],
           baseParam.definesDynamicParameters == true,
           baseParam.semanticType != .disposition {
            if case .literal(let value) = arguments[parameterID], value.isBoundValue {
                refreshSelector = parameterID
            } else {
                applyDynamicGroup(nil, forSelectorID: parameterID)
            }
        }
        var invalidated = Set<String>()
        if didChange {
            for param in parameters where Set(param.completionDependencyIDs).contains(parameterID) {
                invalidated.insert(param.id)
            }
        }
        return MutationEffect(
            didChange: didChange,
            refreshSelectorID: refreshSelector,
            invalidatedCompletionIDs: invalidated
        )
    }

    @discardableResult
    mutating func setLiteral(_ value: CommandValue?, for parameterID: String) -> MutationEffect {
        setBinding(value.map(CommandStepArgument.literal), for: parameterID)
    }

    /// Replaces the dynamic parameter group for `selectorID` and prunes disappeared bindings.
    @discardableResult
    mutating func applyDynamicGroup(
        _ group: DynamicParameterGroup?,
        forSelectorID selectorID: String
    ) -> Set<String> {
        let previousSchema = resolvedSchema
        if let group, !group.parameters.isEmpty {
            pluginDynamicGroupsBySelector[selectorID] = group
        } else {
            pluginDynamicGroupsBySelector.removeValue(forKey: selectorID)
        }
        let nextSchema = resolvedSchema
        let pruned = ParameterTypeRegistry.shared.prunedParameterIDs(
            afterMutating: selectorID,
            previousSchema: previousSchema,
            nextSchema: nextSchema
        )
        for id in pruned {
            arguments.removeValue(forKey: id)
        }
        return pruned
    }

    func toPipelineStep() -> CommandPipelineStep {
        CommandPipelineStep(id: id, commandID: commandID, arguments: arguments)
    }

    /// Strips `reuse == .perInvocation` literal bindings and ephemeral session-local
    /// `LiveTargetHandle` (`pane:<uuid>` / `tab:<uuid>`) literals from saved pipeline steps.
    func toSavedPipelineStep() -> CommandPipelineStep {
        var step = toPipelineStep()
        for param in parameters {
            if param.reuse == .perInvocation, case .literal = step.arguments[param.id] {
                step.arguments.removeValue(forKey: param.id)
            } else if param.semanticType == .disposition,
                      case .literal(let value) = step.arguments[param.id],
                      LiveTargetHandle(value.stringValue) != nil {
                step.arguments.removeValue(forKey: param.id)
            }
        }
        if case .literal(let value) = step.arguments[CommandParameterID.disposition],
           LiveTargetHandle(value.stringValue) != nil {
            step.arguments.removeValue(forKey: CommandParameterID.disposition)
        }
        return step
    }
}

/// Unified parameter-binding, coalesced dynamic-schema, and completion engine shared across
/// Omnibar command options/prompting/`|` piping and `PathPinnedCommandsSettingsView`.
///
/// Guarantees:
/// - Built-in `.disposition` parameters resolve and mutate synchronously via `ParameterTypeRegistry`
///   with zero plugin provider calls.
/// - Plugin dynamic parameters refresh per selector through `ParameterRefreshCoalescer` with
///   provenance-scoped pruning so sibling parameters are preserved.
/// - Completions project strictly to `parameter.completionDependencyIDs`.
@MainActor
@Observable
final class CommandParameterBindingEngine {
    typealias DynamicSchemaProvider = @MainActor (
        _ commandID: String,
        _ selectorParameterID: String,
        _ selectorValue: CommandValue,
        _ flag: CancellationFlag
    ) async -> DynamicParameterGroup

    typealias CompletionProvider = @MainActor (
        _ commandID: String,
        _ parameter: CommandParameter,
        _ query: String,
        _ dependencyValues: [String: CommandValue],
        _ flag: CancellationFlag
    ) async -> [PluginCommandCompletion]

    struct CompletionRequest: Equatable {
        let sessionID: UUID
        let stepID: UUID
        let commandID: String
        let parameter: CommandParameter
        let allowsFreeformPath: Bool
        let scopePath: CanonicalLogicalPath?
        let query: String
        let arguments: [String: CommandValue]

        var parameterID: String { parameter.id }
        var parameterKind: CommandParameter.Kind { parameter.kind }
    }

    let editorSessionID: UUID
    let workspaceID: String
    private let coalescer: ParameterRefreshCoalescer
    private let registry: ParameterTypeRegistry
    private let refreshTimeout: Duration
    private let dynamicSchemaProvider: DynamicSchemaProvider?
    private let completionProvider: CompletionProvider?

    // Single-step standalone mode state (used by PathPinnedCommandsSettingsView and tests).
    private(set) var step: CommandBindingStep?
    private(set) var completionsByParameterID: [String: [PluginCommandCompletion]] = [:]
    private(set) var loadingSelectors: Set<String> = []
    private(set) var loadingCompletions: Set<String> = []
    private var loadingSelectorTokens: [String: UUID] = [:]
    private var loadingCompletionTokens: [String: UUID] = [:]

    // Request-scoped completion + save state (used by LauncherView).
    private var completionResult: (request: CompletionRequest, items: [PluginCommandCompletion])?
    private var saveTask: Task<Void, Never>?
    private var saveCancellationFlag: CancellationFlag?
    private var mutation: UInt64 = 0
    private(set) var isSaving = false

    /// Single-step initializer for standalone editors such as `PathPinnedCommandsSettingsView`.
    init(
        editorSessionID: UUID = UUID(),
        step: CommandBindingStep,
        workspaceID: String = "default",
        coalescer: ParameterRefreshCoalescer = .shared,
        registry: ParameterTypeRegistry = .shared,
        refreshTimeout: Duration = .seconds(5),
        dynamicSchemaProvider: DynamicSchemaProvider? = nil,
        completionProvider: CompletionProvider? = nil
    ) {
        self.editorSessionID = editorSessionID
        self.workspaceID = workspaceID
        self.coalescer = coalescer
        self.registry = registry
        self.refreshTimeout = refreshTimeout
        self.dynamicSchemaProvider = dynamicSchemaProvider
        self.completionProvider = completionProvider
        self.step = step
    }

    /// Multi-step / Omnibar initializer driving `LauncherCommandSession` dynamic schemas,
    /// completions, and cancellable pipeline saves.
    init(
        editorSessionID: UUID = UUID(),
        workspaceID: String = "default",
        coalescer: ParameterRefreshCoalescer = .shared,
        registry: ParameterTypeRegistry = .shared,
        refreshTimeout: Duration = .seconds(5)
    ) {
        self.editorSessionID = editorSessionID
        self.workspaceID = workspaceID
        self.coalescer = coalescer
        self.registry = registry
        self.refreshTimeout = refreshTimeout
        self.dynamicSchemaProvider = nil
        self.completionProvider = nil
        self.step = nil
    }

    // MARK: - Single-Step Editor Surface

    var bindings: [String: CommandStepArgument] { step?.arguments ?? [:] }
    var literalArguments: [String: CommandValue] { step?.literalArguments ?? [:] }
    var parameters: [CommandParameter] { step?.parameters ?? [] }
    var resolvedSchema: ResolvedParameterSchema {
        step?.resolvedSchema ?? ResolvedParameterSchema(entries: [])
    }
    var isRefreshing: Bool { !loadingSelectors.isEmpty || isSaving }

    func setBinding(_ newValue: CommandStepArgument?, for parameterID: String) {
        guard var current = step else { return }
        let effect = current.setBinding(newValue, for: parameterID)
        step = current
        for depID in effect.invalidatedCompletionIDs {
            completionsByParameterID.removeValue(forKey: depID)
        }
        if let selectorID = effect.refreshSelectorID {
            refreshStandaloneDynamicGroup(forSelectorID: selectorID)
        } else if effect.didChange, current.pluginDynamicSelectorIDs.contains(parameterID) {
            let key = ParameterRefreshCoalescer.WorkKey(
                editorSessionID: editorSessionID,
                stepID: current.id,
                outputKey: .dynamicSchema(selectorParameterID: parameterID)
            )
            let loadKey = selectorIDKey(stepID: current.id, selectorID: parameterID)
            loadingSelectorTokens.removeValue(forKey: loadKey)
            loadingSelectors.remove(loadKey)
            coalescer.cancel(key: key)
        }
    }

    func setLiteral(_ value: CommandValue?, for parameterID: String) {
        setBinding(value.map(CommandStepArgument.literal), for: parameterID)
    }

    func refreshAllPluginDynamicSchemas() {
        guard let current = step else { return }
        for selectorID in current.pluginDynamicSelectorIDs {
            refreshStandaloneDynamicGroup(forSelectorID: selectorID)
        }
    }

    func loadCompletions(for parameterID: String, query: String) {
        guard let current = step, let param = current.resolvedSchema.parameter(id: parameterID) else {
            completionsByParameterID[parameterID] = []
            return
        }
        if let typeCompletions = registry.completions(for: param, query: query) {
            completionsByParameterID[parameterID] = typeCompletions
            loadingCompletionTokens.removeValue(forKey: parameterID)
            loadingCompletions.remove(parameterID)
            return
        }
        guard let completionProvider else {
            completionsByParameterID[parameterID] = []
            return
        }
        let literals = current.literalArguments
        var dependencyValues: [String: CommandValue] = [:]
        for depID in param.completionDependencyIDs {
            if let value = literals[depID] {
                dependencyValues[depID] = value
            }
        }
        let token = UUID()
        loadingCompletionTokens[parameterID] = token
        loadingCompletions.insert(parameterID)
        let key = ParameterRefreshCoalescer.WorkKey(
            editorSessionID: editorSessionID,
            stepID: current.id,
            outputKey: .completions(parameterID: parameterID)
        )
        let cmdID = current.commandID
        let pluginID = CommandID.pluginID(for: cmdID)
        coalescer.schedule(
            key: key,
            workspaceID: workspaceID,
            pluginID: pluginID,
            timeout: refreshTimeout,
            operation: { flag in
                await completionProvider(cmdID, param, query, dependencyValues, flag)
            },
            onResult: { [weak self] results in
                guard let self else { return }
                self.completionsByParameterID[parameterID] = results
            },
            onFinish: { [weak self] in
                guard let self, self.loadingCompletionTokens[parameterID] == token else { return }
                self.loadingCompletionTokens.removeValue(forKey: parameterID)
                self.loadingCompletions.remove(parameterID)
            }
        )
    }

    private func refreshStandaloneDynamicGroup(forSelectorID selectorID: String) {
        guard let current = step else { return }
        let loadKey = selectorIDKey(stepID: current.id, selectorID: selectorID)
        let key = ParameterRefreshCoalescer.WorkKey(
            editorSessionID: editorSessionID,
            stepID: current.id,
            outputKey: .dynamicSchema(selectorParameterID: selectorID)
        )
        guard case .literal(let selectorValue) = current.arguments[selectorID],
              selectorValue.isBoundValue,
              let dynamicSchemaProvider else {
            loadingSelectorTokens.removeValue(forKey: loadKey)
            loadingSelectors.remove(loadKey)
            coalescer.cancel(key: key)
            if var updated = step {
                let pruned = updated.applyDynamicGroup(nil, forSelectorID: selectorID)
                step = updated
                for id in pruned { completionsByParameterID.removeValue(forKey: id) }
            }
            return
        }

        let token = UUID()
        loadingSelectorTokens[loadKey] = token
        loadingSelectors.insert(loadKey)
        let cmdID = current.commandID
        let pluginID = CommandID.pluginID(for: cmdID)
        coalescer.schedule(
            key: key,
            workspaceID: workspaceID,
            pluginID: pluginID,
            timeout: refreshTimeout,
            operation: { flag in
                await dynamicSchemaProvider(cmdID, selectorID, selectorValue, flag)
            },
            onResult: { [weak self] group in
                guard let self, var updated = self.step else { return }
                let pruned = updated.applyDynamicGroup(group, forSelectorID: selectorID)
                self.step = updated
                for id in pruned {
                    self.completionsByParameterID.removeValue(forKey: id)
                }
            },
            onFinish: { [weak self] in
                guard let self, self.loadingSelectorTokens[loadKey] == token else { return }
                self.loadingSelectorTokens.removeValue(forKey: loadKey)
                self.loadingSelectors.remove(loadKey)
            }
        )
    }

    // MARK: - Multi-Step / Omnibar Surface

    func reset() {
        mutation &+= 1
        loadingSelectorTokens.removeAll()
        loadingCompletionTokens.removeAll()
        loadingSelectors.removeAll()
        loadingCompletions.removeAll()
        coalescer.retire(editorSessionID: editorSessionID)
        saveCancellationFlag?.cancel()
        saveCancellationFlag = nil
        saveTask?.cancel()
        saveTask = nil
        isSaving = false
        completionResult = nil
    }

    func retire() {
        loadingSelectorTokens.removeAll()
        loadingCompletionTokens.removeAll()
        loadingSelectors.removeAll()
        loadingCompletions.removeAll()
        if let stepID = step?.id {
            coalescer.retire(editorSessionID: editorSessionID, stepID: stepID)
        } else {
            coalescer.retire(editorSessionID: editorSessionID)
        }
    }

    func completions(for request: CompletionRequest?) -> [PluginCommandCompletion] {
        guard let request, let completionResult, completionResult.request == request else { return [] }
        return Self.augmentedCompletions(completionResult.items, for: request)
    }

    func isLoading(_ request: CompletionRequest?) -> Bool {
        guard let request else { return false }
        if request.parameter.semanticType == .disposition {
            return false
        }
        return completionResult?.request != request
    }

    func loadCompletions(
        _ request: CompletionRequest?,
        catalog: ParameterizedCommandCatalog,
        current: () -> CompletionRequest?
    ) async {
        guard let request else {
            if completionResult != nil {
                completionResult = nil
            }
            return
        }
        if let typeCompletions = registry.completions(for: request.parameter, query: request.query) {
            completionResult = (request, typeCompletions)
            return
        }

        let items = await catalog.completeArgument(
            canonicalCommandID: request.commandID,
            parameter: request.parameter,
            query: request.query,
            boundArguments: request.arguments
        )
        guard !Task.isCancelled, request == current() else { return }
        completionResult = (request, items)
    }

    /// Refreshes plugin dynamic parameter groups for bound selectors of `step` via `ParameterRefreshCoalescer`.
    /// Calls `onReady` synchronously if there are no plugin selectors to fetch, or once every scheduled
    /// selector for this call resolves.
    func refreshDynamicSchemas(
        for step: CommandBindingStep,
        selectorIDs: [String]? = nil,
        catalog: ParameterizedCommandCatalog,
        snapshot: CommandPipelineRunner.SnapshotContext?,
        isCurrent: @escaping () -> Bool,
        onGroup: @escaping (_ selectorID: String, _ group: DynamicParameterGroup?) -> Void,
        onAllSettled: (() -> Void)? = nil
    ) {
        let targets = selectorIDs ?? step.pluginDynamicSelectorIDs
        var scheduled: [(selectorID: String, value: CommandValue)] = []
        for selectorID in targets {
            let loadKey = selectorIDKey(stepID: step.id, selectorID: selectorID)
            let key = ParameterRefreshCoalescer.WorkKey(
                editorSessionID: editorSessionID,
                stepID: step.id,
                outputKey: .dynamicSchema(selectorParameterID: selectorID)
            )
            if case .literal(let value) = step.arguments[selectorID], value.isBoundValue {
                scheduled.append((selectorID, value))
            } else {
                loadingSelectorTokens.removeValue(forKey: loadKey)
                loadingSelectors.remove(loadKey)
                coalescer.cancel(key: key)
                onGroup(selectorID, nil)
            }
        }
        guard !scheduled.isEmpty else {
            onAllSettled?()
            return
        }

        var remaining = scheduled.count
        let pluginID = CommandID.pluginID(for: step.commandID)
        for item in scheduled {
            let loadKey = selectorIDKey(stepID: step.id, selectorID: item.selectorID)
            let key = ParameterRefreshCoalescer.WorkKey(
                editorSessionID: editorSessionID,
                stepID: step.id,
                outputKey: .dynamicSchema(selectorParameterID: item.selectorID)
            )
            let token = UUID()
            loadingSelectorTokens[loadKey] = token
            loadingSelectors.insert(loadKey)
            coalescer.schedule(
                key: key,
                workspaceID: workspaceID,
                pluginID: pluginID,
                timeout: refreshTimeout,
                operation: { flag in
                    guard !flag.isCancelled else {
                        return DynamicParameterGroup(parentParameterID: item.selectorID, parameters: [])
                    }
                    return await catalog.dynamicParameterGroup(
                        for: step.commandID,
                        selectorParameterID: item.selectorID,
                        selectorValue: item.value,
                        snapshot: snapshot
                    )
                },
                onResult: { [weak self] group in
                    guard self != nil, isCurrent() else { return }
                    onGroup(item.selectorID, group.parameters.isEmpty ? nil : group)
                    remaining -= 1
                    if remaining == 0 {
                        onAllSettled?()
                    }
                },
                onFinish: { [weak self] in
                    guard let self, self.loadingSelectorTokens[loadKey] == token else { return }
                    self.loadingSelectorTokens.removeValue(forKey: loadKey)
                    self.loadingSelectors.remove(loadKey)
                }
            )
        }
    }

    /// Saves a `CommandPipeline` using a tracked, cancellable `Task` + `CancellationFlag`.
    func save(
        _ pipeline: CommandPipeline,
        commands: [ExecutableCommandDescriptor],
        catalog: ParameterizedCommandCatalog,
        snapshot: CommandPipelineRunner.SnapshotContext? = nil,
        isCurrent: @escaping () -> Bool,
        persist: @escaping (CommandPipeline, (String) -> ExecutableCommandDescriptor?, PipelineSchemaSnapshot) throws -> CommandTarget?,
        onSaved: @escaping (CommandTarget) -> Void,
        onFailure: @escaping (String) -> Void
    ) {
        saveCancellationFlag?.cancel()
        saveTask?.cancel()

        mutation &+= 1
        let token = mutation
        let flag = CancellationFlag()
        saveCancellationFlag = flag
        isSaving = true

        let byID = Dictionary(commands.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let descriptorLookup: (String) -> ExecutableCommandDescriptor? = { byID[$0] }
        let inputs = pipeline.steps.map { step in
            step.schemaInput(for: descriptorLookup(step.commandID)?.parameters ?? [])
        }

        saveTask = Task { @MainActor [weak self] in
            defer {
                if let self, self.mutation == token {
                    self.isSaving = false
                    self.saveTask = nil
                    self.saveCancellationFlag = nil
                }
            }
            guard !flag.isCancelled, !Task.isCancelled else { return }
            let schemas = await catalog.resolveStepSchemas(inputs, snapshot: snapshot)
            guard !flag.isCancelled, !Task.isCancelled,
                  let self, self.mutation == token, isCurrent() else { return }
            let validation = pipeline.authoringValidation(descriptor: descriptorLookup, schemas: schemas)
            guard validation.canSave else {
                onFailure(validation.bindingError ?? "Could not save this command.")
                return
            }
            do {
                if let target = try persist(pipeline, descriptorLookup, schemas) { onSaved(target) }
            } catch {
                onFailure(error.localizedDescription)
            }
        }
    }

    private func selectorIDKey(stepID: UUID, selectorID: String) -> String {
        "\(stepID.uuidString)::\(selectorID)"
    }

    private static func augmentedCompletions(
        _ items: [PluginCommandCompletion],
        for request: CompletionRequest
    ) -> [PluginCommandCompletion] {
        guard request.allowsFreeformPath else { return items }
        let trimmed = request.query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty || items.isEmpty else { return items }
        guard let resolved = CanonicalLogicalPath.resolvedPromptPath(
            scopePath: request.scopePath,
            input: trimmed
        ) else {
            return items
        }
        let target = resolved.authoredPath
        if items.contains(where: { $0.id.caseInsensitiveCompare(target) == .orderedSame }) {
            return items
        }
        let freeform = PluginCommandCompletion(
            id: target,
            title: "Use \"\(target)\"",
            subtitle: "New or custom path",
            systemImage: "doc.badge.plus"
        )
        return items + [freeform]
    }
}
