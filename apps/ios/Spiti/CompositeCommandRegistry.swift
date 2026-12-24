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

    @discardableResult
    func save(
        _ pipeline: CommandPipeline,
        descriptor: (String) -> ExecutableCommandDescriptor?,
        schemas: PipelineSchemaSnapshot
    ) -> Bool {
        var dynamicParameters: [UUID: [PluginCommandParameter]] = [:]
        for step in pipeline.steps {
            guard let command = descriptor(step.commandID),
                  let schema = schemas[step.schemaInput(for: command.parameters)] else { return false }
            dynamicParameters[step.id] = schema.parameters
        }
        guard !pipeline.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              pipeline.authoringError(descriptor: descriptor, dynamicParameters: dynamicParameters) == nil else {
            return false
        }
        let index = all.firstIndex { $0.id == pipeline.id }
        let saved = CommandPipeline(
            id: pipeline.id, title: pipeline.title, steps: pipeline.steps,
            commandID: index.map { all[$0].commandID } ?? pipeline.commandID
        )
        if let index {
            all[index] = saved
        } else {
            all.insert(saved, at: 0)
        }
        didChange?(.saved(saved))
        return true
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
