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
    var disposition: OpenDisposition?
    fileprivate var inputNumber: Int?

    init(
        id: UUID = UUID(),
        commandID: String,
        arguments: [String: CommandStepArgument] = [:],
        disposition: OpenDisposition? = nil
    ) {
        self.id = id
        self.commandID = CommandID.normalize(commandID)
        self.arguments = arguments
        self.disposition = disposition
    }

    var literalArguments: [String: CommandValue] {
        Self.literalArguments(in: arguments)
    }

    func runtimeInputKey(parameterID: String, stepIndex: Int) -> String {
        "\(inputNumber ?? stepIndex).\(parameterID)"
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
    private(set) var commandID: String
    var title: String
    private(set) var steps: [CommandPipelineStep]
    private var nextInputNumber: Int?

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

    mutating func appendStep(_ step: CommandPipelineStep) {
        var appended = step
        appended.inputNumber = nil
        steps.append(appended)
    }

    mutating func setArgument(
        _ binding: CommandStepArgument?, parameterID: String, stepIndex: Int, parameters: [PluginCommandParameter]
    ) {
        CommandPipelineStep.setBinding(
            binding, for: parameterID, in: &steps[stepIndex].arguments, baseParameters: parameters
        )
    }

    mutating func setDisposition(_ disposition: OpenDisposition?, at index: Int) {
        guard steps.indices.contains(index) else { return }
        steps[index].disposition = disposition
    }

    mutating func rewritePathArguments(
        parameterIDs: (String) -> Set<String>, rewrite: (CommandValue) -> CommandValue
    ) {
        for index in steps.indices {
            for key in parameterIDs(steps[index].commandID) {
                if case .literal(let value) = steps[index].arguments[key] {
                    steps[index].arguments[key] = .literal(rewrite(value))
                }
            }
        }
    }

    mutating func replaceCommand(at index: Int, with command: ExecutableCommandDescriptor, autoBindings: [String: CommandStepArgument]) {
        if steps[index].commandID != command.id {
            steps[index].inputNumber = nil
        }
        steps[index].commandID = command.id
        steps[index].arguments = autoBindings
        if let existingDisposition = steps[index].disposition,
           command.dispositionSupport?.supports(existingDisposition) != true {
            steps[index].disposition = nil
        }
        let availableFields = Set(command.outputFields.map(\.id))
        for next in steps.indices where next > index {
            steps[next].arguments = steps[next].arguments.filter { _, argument in
                guard case .output(let sourceIndex, let field) = argument, sourceIndex == index else { return true }
                return availableFields.contains(field)
            }
        }
    }

    /// Marks any unbound required base or dynamic parameter as `.ask` on the existing step IDs.
    func fillingMissingRequiredArgumentsWithAsk(
        descriptor: (String) -> ExecutableCommandDescriptor?,
        schemas: PipelineSchemaSnapshot
    ) -> Self {
        var filled = self
        for index in filled.steps.indices {
            guard let command = descriptor(filled.steps[index].commandID) else { continue }
            let dynamic = schemas[filled.steps[index].schemaInput(for: command.parameters)]?.parameters ?? []
            for param in (command.parameters + dynamic) where !param.isOptional {
                if let existing = filled.steps[index].arguments[param.id] {
                    if case .literal(let value) = existing, !value.isBoundValue {
                        filled.steps[index].arguments[param.id] = .ask
                    }
                } else {
                    filled.steps[index].arguments[param.id] = .ask
                }
            }
        }
        return filled
    }

    func preparedForSaving(previous: Self?) -> Self {
        var saved = self
        saved.commandID = previous?.commandID ?? commandID
        saved.title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if var previous {
            previous.assignInputNumbers()
            saved.nextInputNumber = previous.nextInputNumber
            let existingSteps = Dictionary(previous.steps.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            for index in saved.steps.indices {
                let step = saved.steps[index]
                if let original = existingSteps[step.id], step.commandID == original.commandID {
                    saved.steps[index].inputNumber = original.inputNumber
                } else {
                    let number = saved.allocateInputNumber()
                    saved.steps[index].inputNumber = number
                }
            }
        } else {
            saved.assignInputNumbers()
        }
        return saved
    }

    /// Assign numbers before mutating step positions and keep removed numbers reserved.
    private mutating func assignInputNumbers() {
        for index in steps.indices where steps[index].inputNumber == nil {
            steps[index].inputNumber = index
        }
        let nextAvailable = (steps.compactMap(\.inputNumber).max() ?? -1) + 1
        nextInputNumber = max(nextAvailable, nextInputNumber ?? 0)
    }

    private mutating func allocateInputNumber() -> Int {
        let number = nextInputNumber ?? 0
        nextInputNumber = number + 1
        return number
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

    func authoringValidation(
        descriptor: (String) -> ExecutableCommandDescriptor?,
        schemas: PipelineSchemaSnapshot?
    ) -> (canSave: Bool, bindingError: String?) {
        var knownParameters: [UUID: [PluginCommandParameter]] = [:]
        for step in steps {
            if let command = descriptor(step.commandID),
               let schema = schemas?[step.schemaInput(for: command.parameters)] {
                knownParameters[step.id] = schema.parameters ?? []
            }
        }
        let bindingError = authoringError(descriptor: descriptor, dynamicParameters: knownParameters)
        let canSave = knownParameters.count == steps.count
            && bindingError == nil
            && !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return (canSave, bindingError)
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
            let key = step.runtimeInputKey(parameterID: slot.parameterID, stepIndex: slot.stepIndex)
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

enum PipelineCommandChooser {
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
}
