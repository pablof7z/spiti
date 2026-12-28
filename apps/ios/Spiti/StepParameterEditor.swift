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
    func schedule<Result: Sendable>(
        key: WorkKey,
        workspaceID: String,
        pluginID: String,
        timeout: Duration = .seconds(5),
        operation: @escaping @MainActor (CancellationFlag) async -> Result,
        onResult: @escaping @MainActor (Result) -> Void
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
            guard !flag.isCancelled, !Task.isCancelled,
                  self.activeWork[key]?.ownerToken == ownerToken else { return }
            onResult(result)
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
            deadlineTask: deadlineTask
        )
    }

    func cancel(key: WorkKey) {
        guard let existing = activeWork.removeValue(forKey: key) else { return }
        existing.flag.cancel()
        existing.deadlineTask.cancel()
        existing.task.cancel()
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

    private func finishIfCurrent(key: WorkKey, ownerToken: UUID) {
        guard activeWork[key]?.ownerToken == ownerToken else { return }
        if let entry = activeWork.removeValue(forKey: key) {
            entry.deadlineTask.cancel()
        }
    }
}

/// Unified parameter editor shared across Omnibar options (`→`), pipeline composition,
/// and `PathPinnedCommandsSettingsView`.
///
/// Guarantees:
/// - Type-owned parameters (`.disposition`, `.splitSize`) resolve and mutate synchronously
///   via `ParameterTypeRegistry` with zero plugin provider calls.
/// - Plugin dynamic parameters refresh only when a plugin selector changes, routed through
///   `ParameterRefreshCoalescer` with provenance-scoped pruning so sibling parameters are preserved.
/// - Completions project strictly to `parameter.completionDependencyIDs`.
@MainActor
@Observable
final class StepParameterEditor {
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

    let editorSessionID: UUID
    let stepID: UUID
    let commandID: String
    let workspaceID: String
    let pluginID: String
    let baseParameters: [CommandParameter]

    private(set) var bindings: [String: CommandStepArgument]
    private(set) var pluginDynamicGroups: [String: DynamicParameterGroup] = [:]
    private(set) var resolvedSchema: ResolvedParameterSchema
    private(set) var completionsByParameterID: [String: [PluginCommandCompletion]] = [:]
    private(set) var loadingSelectors: Set<String> = []
    private(set) var loadingCompletions: Set<String> = []

    private let coalescer: ParameterRefreshCoalescer
    private let registry: ParameterTypeRegistry
    private let dynamicSchemaProvider: DynamicSchemaProvider?
    private let completionProvider: CompletionProvider?

    init(
        editorSessionID: UUID = UUID(),
        stepID: UUID = UUID(),
        commandID: String,
        workspaceID: String = "default",
        baseParameters: [CommandParameter],
        initialBindings: [String: CommandStepArgument] = [:],
        coalescer: ParameterRefreshCoalescer = .shared,
        registry: ParameterTypeRegistry = .shared,
        dynamicSchemaProvider: DynamicSchemaProvider? = nil,
        completionProvider: CompletionProvider? = nil
    ) {
        self.editorSessionID = editorSessionID
        self.stepID = stepID
        self.commandID = CommandID.normalize(commandID)
        self.workspaceID = workspaceID
        self.pluginID = CommandID.pluginID(for: commandID)
        self.baseParameters = baseParameters
        self.bindings = initialBindings
        self.coalescer = coalescer
        self.registry = registry
        self.dynamicSchemaProvider = dynamicSchemaProvider
        self.completionProvider = completionProvider
        self.resolvedSchema = registry.resolveSchema(
            base: baseParameters,
            boundArguments: CommandPipelineStep.literalArguments(in: initialBindings),
            pluginDynamic: []
        )
    }

    var literalArguments: [String: CommandValue] {
        CommandPipelineStep.literalArguments(in: bindings)
    }

    var parameters: [CommandParameter] {
        resolvedSchema.parameters
    }

    var isLoadingSchema: Bool {
        !loadingSelectors.isEmpty
    }

    func setBinding(_ newValue: CommandStepArgument?, for parameterID: String) {
        let previousSchema = resolvedSchema
        let previousValue = bindings[parameterID]

        var tentativeLiterals = literalArguments
        if let newValue, let literal = Self.extractLiteral(newValue) {
            tentativeLiterals[parameterID] = literal
        } else {
            tentativeLiterals.removeValue(forKey: parameterID)
        }
        let nextSchema = registry.resolveSchema(
            base: baseParameters,
            boundArguments: tentativeLiterals,
            pluginDynamic: orderedPluginDynamicGroups()
        )
        let nextBindings = registry.mutateBinding(
            bindings: bindings,
            set: newValue,
            for: parameterID,
            previousSchema: previousSchema,
            nextSchema: nextSchema
        )
        bindings = nextBindings
        rebuildResolvedSchema()

        // If the edited parameter is a plugin dynamic selector (and NOT type-owned),
        // refresh only that selector's DynamicParameterGroup via the coalescer.
        let baseParamByID = Dictionary(baseParameters.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        if previousValue != newValue,
           let baseParam = baseParamByID[parameterID],
           baseParam.definesDynamicParameters == true,
           registry.provider(for: baseParam.semanticType) == nil {
            refreshDynamicGroup(forSelectorID: parameterID)
        }

        // Invalidate cached completions only for parameters depending on `parameterID`.
        if previousValue != newValue {
            for param in resolvedSchema.parameters {
                if Set(param.completionDependencyIDs).contains(parameterID) {
                    completionsByParameterID.removeValue(forKey: param.id)
                }
            }
        }
    }

    func setLiteral(_ value: CommandValue?, for parameterID: String) {
        setBinding(value.map { .literal($0) }, for: parameterID)
    }

    /// Refreshes all bound plugin-dynamic selectors (for initial open of an already-bound command).
    func refreshAllPluginDynamicSchemas() {
        for param in baseParameters where param.definesDynamicParameters == true && registry.provider(for: param.semanticType) == nil {
            refreshDynamicGroup(forSelectorID: param.id)
        }
    }

    /// Loads completions for `parameterID`. Type-owned parameters resolve synchronously with zero plugin calls.
    func loadCompletions(for parameterID: String, query: String) {
        guard let param = resolvedSchema.parameter(id: parameterID) else {
            completionsByParameterID[parameterID] = []
            return
        }
        let literals = literalArguments

        // Type-owned completions resolve synchronously without touching any plugin or async coalescer.
        if let typeCompletions = registry.completions(for: param, query: query) {
            completionsByParameterID[parameterID] = typeCompletions
            loadingCompletions.remove(parameterID)
            return
        }

        guard let completionProvider else {
            completionsByParameterID[parameterID] = []
            return
        }

        var dependencyValues: [String: CommandValue] = [:]
        for depID in param.completionDependencyIDs {
            if let value = literals[depID] {
                dependencyValues[depID] = value
            }
        }

        loadingCompletions.insert(parameterID)
        let key = ParameterRefreshCoalescer.WorkKey(
            editorSessionID: editorSessionID,
            stepID: stepID,
            outputKey: .completions(parameterID: parameterID)
        )
        let cmdID = commandID
        coalescer.schedule(
            key: key,
            workspaceID: workspaceID,
            pluginID: pluginID,
            operation: { flag in
                await completionProvider(cmdID, param, query, dependencyValues, flag)
            },
            onResult: { [weak self] results in
                guard let self else { return }
                self.loadingCompletions.remove(parameterID)
                self.completionsByParameterID[parameterID] = results
            }
        )
    }

    func displayTitle(
        for parameterID: String,
        value: CommandValue,
        fallback: ((String, CommandValue) -> String?)? = nil
    ) -> String {
        if let param = resolvedSchema.parameter(id: parameterID),
           let typeTitle = registry.displayTitle(for: param.semanticType, value: value, parameter: param) {
            return typeTitle
        }
        return fallback?(parameterID, value) ?? value.displayText
    }

    func retire() {
        coalescer.retire(editorSessionID: editorSessionID, stepID: stepID)
        loadingSelectors.removeAll()
        loadingCompletions.removeAll()
    }

    private func refreshDynamicGroup(forSelectorID selectorID: String) {
        let key = ParameterRefreshCoalescer.WorkKey(
            editorSessionID: editorSessionID,
            stepID: stepID,
            outputKey: .dynamicSchema(selectorParameterID: selectorID)
        )
        guard case .literal(let selectorValue) = bindings[selectorID],
              selectorValue.isBoundValue,
              let dynamicSchemaProvider else {
            coalescer.cancel(key: key)
            loadingSelectors.remove(selectorID)
            let previousSchema = resolvedSchema
            pluginDynamicGroups.removeValue(forKey: selectorID)
            rebuildResolvedSchemaAndPrune(from: previousSchema, mutatedSelectorID: selectorID)
            return
        }

        loadingSelectors.insert(selectorID)
        let cmdID = commandID
        coalescer.schedule(
            key: key,
            workspaceID: workspaceID,
            pluginID: pluginID,
            operation: { flag in
                await dynamicSchemaProvider(cmdID, selectorID, selectorValue, flag)
            },
            onResult: { [weak self] group in
                guard let self else { return }
                self.loadingSelectors.remove(selectorID)
                let previousSchema = self.resolvedSchema
                if group.parameters.isEmpty {
                    self.pluginDynamicGroups.removeValue(forKey: selectorID)
                } else {
                    self.pluginDynamicGroups[selectorID] = group
                }
                self.rebuildResolvedSchemaAndPrune(from: previousSchema, mutatedSelectorID: selectorID)
            }
        )
    }

    private func rebuildResolvedSchema() {
        resolvedSchema = registry.resolveSchema(
            base: baseParameters,
            boundArguments: literalArguments,
            pluginDynamic: orderedPluginDynamicGroups()
        )
    }

    private func rebuildResolvedSchemaAndPrune(
        from previousSchema: ResolvedParameterSchema,
        mutatedSelectorID: String
    ) {
        let nextSchema = registry.resolveSchema(
            base: baseParameters,
            boundArguments: literalArguments,
            pluginDynamic: orderedPluginDynamicGroups()
        )
        let pruned = registry.prunedParameterIDs(
            afterMutating: mutatedSelectorID,
            previousSchema: previousSchema,
            nextSchema: nextSchema
        )
        for id in pruned {
            bindings.removeValue(forKey: id)
            completionsByParameterID.removeValue(forKey: id)
        }
        resolvedSchema = registry.resolveSchema(
            base: baseParameters,
            boundArguments: literalArguments,
            pluginDynamic: orderedPluginDynamicGroups()
        )
    }

    private func orderedPluginDynamicGroups() -> [DynamicParameterGroup] {
        pluginDynamicGroups.keys.sorted().compactMap { pluginDynamicGroups[$0] }
    }

    private static func extractLiteral(_ arg: CommandStepArgument) -> CommandValue? {
        guard case .literal(let value) = arg, value.isBoundValue else { return nil }
        return value
    }
}
