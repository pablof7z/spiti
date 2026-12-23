import Foundation
import SpitiPluginKit

/// How one parameter slot of a step inside a `CommandPipeline` receives its value.
enum CommandStepArgument: Codable, Hashable, Sendable {
    /// Fixed compile-time / saved value (partial application).
    case literal(CommandValue)
    /// Prompt the user interactively in the Omnibar before Step 0 executes.
    case ask
    /// Bind dynamically to a named output field from an earlier step (`0 <= stepIndex < currentStepIndex`).
    case output(stepIndex: Int, field: String)

    var displaySummary: String {
        switch self {
        case .literal(let value):
            return value.displayText
        case .ask:
            return "Ask when run"
        case .output(let stepIndex, let field):
            return "Step \(stepIndex + 1) → \(field)"
        }
    }
}

/// One step in a saved or ad-hoc `CommandPipeline`.
struct CommandPipelineStep: Codable, Hashable, Identifiable, Sendable {
    let id: UUID
    var commandID: String
    var arguments: [String: CommandStepArgument]

    init(
        id: UUID = UUID(),
        commandID: String,
        arguments: [String: CommandStepArgument] = [:]
    ) {
        self.id = id
        self.commandID = CommandID.normalize(commandID)
        self.arguments = arguments
    }
}

/// Saved multi-step composite command (first-class `CommandTarget.pipeline(id:)`).
struct CommandPipeline: Codable, Hashable, Identifiable, Sendable {
    let id: UUID
    var title: String
    var steps: [CommandPipelineStep]

    init(
        id: UUID = UUID(),
        title: String,
        steps: [CommandPipelineStep]
    ) {
        self.id = id
        self.title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        self.steps = steps
    }

    mutating func removeStep(at index: Int) {
        steps.remove(at: index)
        for stepIndex in steps.indices {
            steps[stepIndex].arguments = steps[stepIndex].arguments.compactMapValues { argument in
                guard case .output(let sourceIndex, let field) = argument else { return argument }
                if sourceIndex == index { return nil }
                return .output(stepIndex: sourceIndex > index ? sourceIndex - 1 : sourceIndex, field: field)
            }
        }
    }

    var commandID: String { "pipeline:\(id.uuidString.lowercased())" }

    static func id(forCommandID commandID: String) -> UUID? {
        guard let value = commandID.split(separator: ":", maxSplits: 1).last,
              commandID.hasPrefix("pipeline:") else { return nil }
        return UUID(uuidString: String(value))
    }

    /// Returns runtime prompts in execution order.
    func askSlots() -> [(stepIndex: Int, parameterID: String)] {
        var result: [(Int, String)] = []
        for (idx, step) in steps.enumerated() {
            for key in step.arguments.keys.sorted() {
                if case .ask = step.arguments[key] {
                    result.append((idx, key))
                }
            }
        }
        return result
    }
}

/// Upstream output field reference offered in Settings and Omnibar piping.
struct PipelineUpstreamField: Identifiable, Hashable, Sendable {
    var id: String { "\(stepIndex).\(field.id)" }
    let stepIndex: Int
    let commandTitle: String
    let field: PluginCommandOutputField

    var displayLabel: String {
        "Step \(stepIndex + 1) → \(field.label)"
    }
}
