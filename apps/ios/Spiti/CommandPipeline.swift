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
    let commandID: String
    var title: String
    var steps: [CommandPipelineStep]

    init(
        id: UUID = UUID(),
        title: String,
        steps: [CommandPipelineStep],
        commandID: String = "pipeline.\(UUID().uuidString.lowercased())"
    ) {
        self.id = id
        self.commandID = commandID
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

    var promptParameters: [PluginCommandParameter] {
        askSlots().map { slot in
            PluginCommandParameter(
                id: CommandPipelineRunner.runtimeInputKey(stepIndex: slot.stepIndex, parameterID: slot.parameterID),
                placeholder: "Step \(slot.stepIndex + 1): \(slot.parameterID)",
                kind: .text
            )
        }
    }

    /// Returns runtime prompts in execution order.
    func askSlots() -> [(stepIndex: Int, parameterID: String)] {
        Self.askSlots(in: steps)
    }

    static func askSlots(in steps: [CommandPipelineStep]) -> [(stepIndex: Int, parameterID: String)] {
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

    static func preceding(
        _ index: Int, stepCount: Int,
        outputAt: (Int) -> (title: String, fields: [PluginCommandOutputField])?
    ) -> [PipelineUpstreamField] {
        (0..<max(0, min(index, stepCount))).flatMap { stepIndex -> [PipelineUpstreamField] in
            guard let output = outputAt(stepIndex) else { return [] }
            return output.fields.map {
                PipelineUpstreamField(stepIndex: stepIndex, commandTitle: output.title, field: $0)
            }
        }
    }

    var displayLabel: String {
        "Step \(stepIndex + 1) → \(field.label)"
    }
}
