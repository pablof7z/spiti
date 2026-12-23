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

    /// Returns all `(stepIndex, parameterID)` pairs marked `.ask` in execution order
    /// so interactive callers can collect every runtime prompt up-front before Step 0 mutates state.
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
