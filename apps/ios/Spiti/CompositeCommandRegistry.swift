import Combine
import Foundation
import SpitiPluginKit

/// Owns saved composite definitions, their stable identifiers, and path references.
@MainActor
final class CompositeCommandRegistry: ObservableObject {
    static var shared: CompositeCommandRegistry { CommandPreferencesFile.shared.compositeCommands }

    enum Change {
        case saved(CommandPipeline)
        case deleted(UUID, removedDefinition: Bool)
        case relocated
    }

    @Published private(set) var all: [CommandPipeline]
    var didChange: ((Change) -> Void)?

    init(pipelines: [CommandPipeline]) {
        all = pipelines
    }

    func pipeline(id: UUID) -> CommandPipeline? {
        all.first { $0.id == id }
    }

    func pipeline(commandID: String) -> CommandPipeline? {
        all.first { $0.commandID == commandID }
    }

    func save(_ pipeline: CommandPipeline) {
        guard !pipeline.title.isEmpty, !pipeline.steps.isEmpty else { return }
        if let index = all.firstIndex(where: { $0.id == pipeline.id }) {
            all[index] = CommandPipeline(
                id: pipeline.id, title: pipeline.title, steps: pipeline.steps,
                commandID: all[index].commandID
            )
        } else {
            all.insert(pipeline, at: 0)
        }
        didChange?(.saved(pipeline))
    }

    func delete(id: UUID) {
        let index = all.firstIndex { $0.id == id }
        if let index { all.remove(at: index) }
        didChange?(.deleted(id, removedDefinition: index != nil))
    }

    @discardableResult
    func relocatePaths(
        parameterIDs: (String) -> Set<String>, rewrite: (CommandValue) -> CommandValue
    ) -> Bool {
        var next = all
        for pipelineIndex in next.indices {
            for stepIndex in next[pipelineIndex].steps.indices {
                var step = next[pipelineIndex].steps[stepIndex]
                for key in parameterIDs(step.commandID) {
                    if case .literal(let value) = step.arguments[key] {
                        step.arguments[key] = .literal(rewrite(value))
                    }
                }
                next[pipelineIndex].steps[stepIndex] = step
            }
        }
        guard next != all else { return false }
        all = next
        didChange?(.relocated)
        return true
    }
}
