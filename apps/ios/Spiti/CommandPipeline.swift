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

    var literalArguments: [String: CommandValue] {
        Self.literalArguments(in: arguments)
    }

    struct SchemaInput: Hashable {
        let stepID: UUID
        let commandID: String
        let arguments: [String: CommandValue]
        let isDeferred: Bool
    }

    func schemaInput(
        for parameters: [PluginCommandParameter], implicitArguments: [String: CommandValue] = [:]
    ) -> SchemaInput {
        let selectors = parameters.filter { $0.definesDynamicParameters == true }
        let available = implicitArguments.merging(literalArguments) { _, literal in literal }
        let values = Dictionary(uniqueKeysWithValues: selectors.compactMap { parameter in
            available[parameter.id].map { (parameter.id, $0) }
        })
        let isDeferred = selectors.contains { selector in
            switch arguments[selector.id] {
            case .ask, .output:
                return true
            case .literal, nil:
                return !selector.isOptional && values[selector.id] == nil
            }
        }
        return SchemaInput(stepID: id, commandID: commandID, arguments: values, isDeferred: isDeferred)
    }

    static func literalArguments(in arguments: [String: CommandStepArgument]) -> [String: CommandValue] {
        arguments.compactMapValues { argument in
            guard case .literal(let value) = argument, value.isBoundValue else { return nil }
            return value
        }
    }

    static func setBinding(
        _ binding: CommandStepArgument?, for parameterID: String,
        in arguments: inout [String: CommandStepArgument],
        baseParameters: [PluginCommandParameter], keeping savedBindings: Set<String> = []
    ) {
        let baseIDs = Set(baseParameters.map(\.id))
        let changesSchema = baseParameters.contains { $0.id == parameterID && $0.definesDynamicParameters == true }
        if changesSchema, arguments[parameterID] != binding {
            arguments = arguments.filter { id, argument in
                if case .literal = argument { return baseIDs.contains(id) || savedBindings.contains(id) }
                return true
            }
        }
        arguments[parameterID] = binding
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

    static func unavailableStepReason(
        in steps: [CommandPipelineStep],
        descriptor: (String) -> ExecutableCommandDescriptor?
    ) -> String? {
        guard let index = steps.firstIndex(where: { descriptor($0.commandID) == nil }) else { return nil }
        return "Step \(index + 1) uses a command that is unavailable for composition."
    }

    func authoringError(
        descriptor: (String) -> ExecutableCommandDescriptor?,
        dynamicParameters: [UUID: [PluginCommandParameter]]
    ) -> String? {
        guard !steps.isEmpty else { return "Add at least one command step." }
        return Self.unavailableStepReason(in: steps, descriptor: descriptor)
            ?? Self.validateBindings(in: steps, descriptor: descriptor, dynamicParameters: dynamicParameters)
    }

    static func validateBindings(
        in steps: [CommandPipelineStep],
        descriptor: (String) -> ExecutableCommandDescriptor? = { _ in nil },
        dynamicParameters: [UUID: [PluginCommandParameter]] = [:],
        implicitInputs: (ExecutableCommandDescriptor) -> Set<String> = { _ in [] }
    ) -> String? {
        for (index, step) in steps.enumerated() {
            if let command = descriptor(step.commandID) {
                let implicit = implicitInputs(command)
                let parameters = command.parameters + (dynamicParameters[step.id] ?? [])
                for parameter in parameters where !parameter.isOptional && !implicit.contains(parameter.id) {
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
                    return "Step \(index + 1) must bind outputs from an earlier step."
                }
                if let upstream = descriptor(steps[source].commandID), !upstream.outputFields.contains(where: { $0.id == field }) {
                    return "Step \(source + 1) does not return the selected output."
                }
            }
        }
        return nil
    }

    func promptParameters(
        descriptor: (String) -> ExecutableCommandDescriptor?,
        dynamicParameters: [UUID: [PluginCommandParameter]] = [:]
    ) -> [PluginCommandParameter] {
        promptSlots(descriptor: descriptor, dynamicParameters: dynamicParameters).map { slot in
            PluginCommandParameter(
                id: slot.key, placeholder: "Step \(slot.stepIndex + 1): \(slot.parameter?.placeholder ?? "Input")",
                kind: .text, semanticType: slot.parameter?.semanticType ?? .string
            )
        }
    }

    func promptInputSchema(
        descriptor: (String) -> ExecutableCommandDescriptor?,
        dynamicParameters: [UUID: [PluginCommandParameter]] = [:]
    ) -> [String: CommandValue] {
        Dictionary(uniqueKeysWithValues: promptSlots(descriptor: descriptor, dynamicParameters: dynamicParameters).map { slot in
            (slot.key, .string(slot.parameter?.semanticType.rawValue ?? "value"))
        })
    }

    private func promptSlots(
        descriptor: (String) -> ExecutableCommandDescriptor?,
        dynamicParameters: [UUID: [PluginCommandParameter]]
    ) -> [(stepIndex: Int, key: String, parameter: PluginCommandParameter?)] {
        Self.askSlots(in: steps).map { slot in
            let step = steps[slot.stepIndex]
            let parameters = (descriptor(step.commandID)?.parameters ?? []) + (dynamicParameters[step.id] ?? [])
            let key = CommandPipelineRunner.runtimeInputKey(stepIndex: slot.stepIndex, parameterID: slot.parameterID)
            return (slot.stepIndex, key, parameters.first { $0.id == slot.parameterID })
        }
    }

    /// Returns runtime prompts in execution order.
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
