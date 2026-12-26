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
        let parameterID: String
        let parameterKind: PluginCommandParameter.Kind
        let allowsFreeformPath: Bool
        let scopePath: CanonicalLogicalPath?
        let query: String
        let arguments: [String: CommandValue]
    }

    private var completionResult: (request: CompletionRequest, items: [PluginCommandCompletion])?
    private var mutation: UInt64 = 0
    private(set) var isRefreshing = false
    var selectedCompletionID: String?

    func reset() {
        mutation &+= 1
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
        let items = await catalog.completeArgument(
            canonicalCommandID: request.commandID, parameterID: request.parameterID,
            query: request.query, boundArguments: request.arguments
        )
        guard !Task.isCancelled, request == current() else { return }
        completionResult = (request, items)
        let augmented = Self.augmentedCompletions(items, for: request)
        if !augmented.contains(where: { $0.id == selectedCompletionID }) {
            selectedCompletionID = augmented.first?.id
        }
    }

    func refresh(
        _ draft: LauncherPipelineComposition,
        advance: Bool,
        catalog: ParameterizedCommandCatalog,
        isCurrent: @escaping () -> Bool,
        onReady: @escaping (LauncherPipelineComposition) -> Void
    ) {
        let step = draft.activeStep
        let input = step.toPipelineStep().schemaInput(for: step.baseParameters)
        perform(isCurrent: isCurrent, work: {
            let schemas = await catalog.resolveStepSchemas([input], snapshot: draft.snapshot)
            return draft.updatingActiveParameters(schemas[input]?.parameters ?? [], advance: advance)
        }, onReady: onReady)
    }

    func save(
        _ pipeline: CommandPipeline,
        commands: [ExecutableCommandDescriptor],
        catalog: ParameterizedCommandCatalog,
        registry: CompositeCommandRegistry,
        snapshot: CommandPipelineRunner.SnapshotContext? = nil,
        isCurrent: @escaping () -> Bool,
        onSaved: @escaping (CommandPipeline) -> Void
    ) {
        let descriptorLookup: (String) -> ExecutableCommandDescriptor? = { id in
            commands.first { $0.id == id }
        }
        let inputs = pipeline.steps.map { step in
            step.schemaInput(for: descriptorLookup(step.commandID)?.parameters ?? [])
        }
        perform(isCurrent: isCurrent) {
            await catalog.resolveStepSchemas(inputs, snapshot: snapshot)
        } onReady: { schemas in
            let prepared = pipeline.fillingMissingRequiredArgumentsWithAsk(
                descriptor: descriptorLookup,
                schemas: schemas
            )
            if registry.save(prepared, descriptor: descriptorLookup, schemas: schemas) {
                onSaved(registry.pipeline(id: prepared.id) ?? prepared)
            }
        }
    }

    private func perform<Result>(
        isCurrent: @escaping () -> Bool,
        work: @escaping () async -> Result,
        onReady: @escaping (Result) -> Void
    ) {
        mutation &+= 1
        let token = mutation
        isRefreshing = true
        Task { @MainActor in
            defer { if mutation == token { isRefreshing = false } }
            let result = await work()
            guard !Task.isCancelled, mutation == token, isCurrent() else { return }
            isRefreshing = false
            onReady(result)
        }
    }
}
