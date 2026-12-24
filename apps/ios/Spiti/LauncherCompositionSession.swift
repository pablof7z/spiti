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
        guard let completionResult, completionResult.request == request else { return [] }
        return completionResult.items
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
        if !items.contains(where: { $0.id == selectedCompletionID }) {
            selectedCompletionID = items.first?.id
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
        _ draft: LauncherPipelineComposition,
        commands: [ExecutableCommandDescriptor],
        catalog: ParameterizedCommandCatalog,
        registry: CompositeCommandRegistry,
        isCurrent: @escaping () -> Bool,
        onSaved: @escaping () -> Void
    ) {
        let saved = draft.makeSavedPipeline()
        let inputs = zip(saved.steps, draft.steps).map { step, source in step.schemaInput(for: source.baseParameters) }
        perform(isCurrent: isCurrent) {
            await catalog.resolveStepSchemas(inputs, snapshot: draft.snapshot)
        } onReady: { schemas in
            if registry.save(saved, descriptor: { id in commands.first { $0.id == id } }, schemas: schemas) {
                onSaved()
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
