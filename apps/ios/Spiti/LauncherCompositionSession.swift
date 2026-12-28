import Foundation
import Observation
import SpitiPluginKit

@MainActor
@Observable
final class LauncherCompositionSession {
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

    private let editorSessionID = UUID()
    private let coalescer: ParameterRefreshCoalescer
    private var completionResult: (request: CompletionRequest, items: [PluginCommandCompletion])?
    private var saveTask: Task<Void, Never>?
    private var saveCancellationFlag: CancellationFlag?
    private var mutation: UInt64 = 0
    private(set) var isRefreshing = false
    var selectedCompletionID: String?

    init(coalescer: ParameterRefreshCoalescer = .shared) {
        self.coalescer = coalescer
    }

    func reset() {
        mutation &+= 1
        coalescer.retire(editorSessionID: editorSessionID)
        saveCancellationFlag?.cancel()
        saveCancellationFlag = nil
        saveTask?.cancel()
        saveTask = nil
        isRefreshing = false
        completionResult = nil
        selectedCompletionID = nil
    }

    func completions(for request: CompletionRequest?) -> [PluginCommandCompletion] {
        guard let request, let completionResult, completionResult.request == request else { return [] }
        return Self.augmentedCompletions(completionResult.items, for: request)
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
            systemImage: "folder.badge.plus"
        )
        return items + [freeform]
    }

    func isLoading(_ request: CompletionRequest?) -> Bool {
        guard let request else { return false }
        if ParameterTypeRegistry.shared.provider(for: request.parameter.semanticType) != nil {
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
            completionResult = nil
            selectedCompletionID = nil
            return
        }
        // Type-owned parameters resolve synchronously with zero plugin provider calls.
        if let typeCompletions = ParameterTypeRegistry.shared.completions(
            for: request.parameter,
            query: request.query
        ) {
            completionResult = (request, typeCompletions)
            if !typeCompletions.contains(where: { $0.id == selectedCompletionID }) {
                selectedCompletionID = typeCompletions.first?.id
            }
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
        let augmented = Self.augmentedCompletions(items, for: request)
        if !augmented.contains(where: { $0.id == selectedCompletionID }) {
            selectedCompletionID = augmented.first?.id
        }
    }

    /// Refreshes plugin dynamic parameters for `draft.activeStep` via `ParameterRefreshCoalescer`.
    /// Type-owned selectors (`.disposition`, `.splitSize`) require zero plugin calls and resolve synchronously.
    func refresh(
        _ draft: LauncherPipelineComposition,
        advance: Bool,
        catalog: ParameterizedCommandCatalog,
        workspaceID: String = "default",
        isCurrent: @escaping () -> Bool,
        onReady: @escaping (LauncherPipelineComposition) -> Void
    ) {
        let step = draft.activeStep
        let hasPluginSelectors = step.baseParameters.contains {
            $0.definesDynamicParameters == true && ParameterTypeRegistry.shared.provider(for: $0.semanticType) == nil
        }
        guard hasPluginSelectors else {
            let updated = draft.updatingActiveDynamicGroups([], advance: advance)
            onReady(updated)
            return
        }

        let input = step.toPipelineStep().schemaInput(for: step.baseParameters)
        let key = ParameterRefreshCoalescer.WorkKey(
            editorSessionID: editorSessionID,
            stepID: step.id,
            outputKey: .dynamicSchema(selectorParameterID: "_step")
        )
        let pluginID = CommandID.pluginID(for: step.canonicalCommandID)
        isRefreshing = true
        coalescer.schedule(
            key: key,
            workspaceID: workspaceID,
            pluginID: pluginID,
            operation: { flag in
                guard !flag.isCancelled else { return [DynamicParameterGroup]() }
                let schemas = await catalog.resolveStepSchemas([input], snapshot: draft.snapshot)
                return schemas[input]?.groups ?? []
            },
            onResult: { [weak self] groups in
                guard let self else { return }
                self.isRefreshing = false
                guard isCurrent() else { return }
                onReady(draft.updatingActiveDynamicGroups(groups, advance: advance))
            }
        )
    }

    /// Saves a `CommandPipeline` using a tracked, cancellable `Task` + `CancellationFlag`
    /// that is cancelled cleanly on `reset()` or dismissal.
    func save(
        _ pipeline: CommandPipeline,
        commands: [ExecutableCommandDescriptor],
        catalog: ParameterizedCommandCatalog,
        registry: CompositeCommandRegistry,
        snapshot: CommandPipelineRunner.SnapshotContext? = nil,
        isCurrent: @escaping () -> Bool,
        onSaved: @escaping (CommandPipeline) -> Void
    ) {
        saveCancellationFlag?.cancel()
        saveTask?.cancel()

        mutation &+= 1
        let token = mutation
        let flag = CancellationFlag()
        saveCancellationFlag = flag
        isRefreshing = true

        let descriptorLookup: (String) -> ExecutableCommandDescriptor? = { id in
            commands.first { $0.id == id }
        }
        let inputs = pipeline.steps.map { step in
            step.schemaInput(for: descriptorLookup(step.commandID)?.parameters ?? [])
        }

        saveTask = Task { @MainActor [weak self] in
            defer {
                if let self, self.mutation == token {
                    self.isRefreshing = false
                    self.saveTask = nil
                    self.saveCancellationFlag = nil
                }
            }
            guard !flag.isCancelled, !Task.isCancelled else { return }
            let schemas = await catalog.resolveStepSchemas(inputs, snapshot: snapshot)
            guard !flag.isCancelled, !Task.isCancelled,
                  let self, self.mutation == token, isCurrent() else { return }
            let prepared = pipeline.fillingMissingRequiredArgumentsWithAsk(
                descriptor: descriptorLookup,
                schemas: schemas
            )
            if registry.save(prepared, descriptor: descriptorLookup, schemas: schemas) {
                onSaved(registry.pipeline(id: prepared.id) ?? prepared)
            }
        }
    }
}
