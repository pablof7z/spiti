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

    mutating func replaceCommand(at index: Int, with command: ExecutableCommandDescriptor, autoBindings: [String: CommandStepArgument]) {
        steps[index].commandID = command.id
        steps[index].arguments = autoBindings
        let availableFields = Set(command.outputFields.map(\.id))
        for next in steps.indices where next > index {
            steps[next].arguments = steps[next].arguments.filter { _, argument in
                guard case .output(let sourceIndex, let field) = argument, sourceIndex == index else { return true }
                return availableFields.contains(field)
            }
        }
    }

    /// Ranks downstream commands for `|` piping: commands with a parameter matching an upstream
    /// non-`.string` output field rank first, while keeping all other commands reachable (never filtered out).
    static func rankPipeCandidates(
        _ candidates: [ExecutableCommandDescriptor],
        upstreamFields: [PipelineUpstreamField],
        query: String
    ) -> [(descriptor: ExecutableCommandDescriptor, autoMatchCount: Int)] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let filtered = candidates.filter { desc in
            q.isEmpty
                || desc.title.lowercased().contains(q)
                || desc.id.lowercased().contains(q)
                || (desc.subtitle?.lowercased().contains(q) ?? false)
        }
        return filtered
            .map { desc in
                (descriptor: desc, autoMatchCount: desc.matchingAutoBindings(from: upstreamFields).count)
            }
            .sorted { lhs, rhs in
                if lhs.autoMatchCount != rhs.autoMatchCount {
                    return lhs.autoMatchCount > rhs.autoMatchCount
                }
                return lhs.descriptor.title.localizedCaseInsensitiveCompare(rhs.descriptor.title) == .orderedAscending
            }
    }

    static func validateBindings(
        in steps: [CommandPipelineStep],
        descriptor: (String) -> ExecutableCommandDescriptor? = { _ in nil },
        implicitInputs: (ExecutableCommandDescriptor) -> Set<String> = { _ in [] }
    ) -> String? {
        for (index, step) in steps.enumerated() {
            if let command = descriptor(step.commandID) {
                let implicit = implicitInputs(command)
                for parameter in command.parameters where !parameter.isOptional && !implicit.contains(parameter.id) {
                    if let binding = step.arguments[parameter.id] {
                        if case .literal(let value) = binding, !value.isBoundValue {
                            return "Step \(index + 1) requires a value for '\(parameter.placeholder)'."
                        }
                    } else {
                        return "Step \(index + 1) requires a value for '\(parameter.placeholder)'."
                    }
                }
            }
            for argument in step.arguments.values {
                guard case .output(let source, let field) = argument else { continue }
                guard steps.indices.contains(source), source < index else {
                    return "Step \(index + 1) must bind '\(field)' to an earlier step."
                }
                if let upstream = descriptor(steps[source].commandID), !upstream.outputFields.contains(where: { $0.id == field }) {
                    return "Step \(source + 1) does not return '\(field)'."
                }
            }
        }
        return nil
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

    static func bindingLabel(stepIndex: Int, fieldID: String, in fields: [PipelineUpstreamField]) -> String {
        fields.first { $0.stepIndex == stepIndex && $0.field.id == fieldID }?.displayLabel ?? "Unavailable output"
    }
}
