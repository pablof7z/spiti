import Foundation
import SpitiPluginKit

/// How one parameter slot of a step inside a `CommandPipeline` receives its value.
/// An unbound parameter is simply omitted (`nil`) from `CommandPipelineStep.arguments`.
enum CommandStepArgument: Codable, Hashable, Sendable {
    /// Fixed compile-time / saved value (partial application).
    case literal(CommandValue)
    /// Bind dynamically to a named output field from an earlier step (`0 <= stepIndex < currentStepIndex`).
    case output(stepIndex: Int, field: String)
}

/// One step in a saved or ad-hoc `CommandPipeline`.
struct CommandPipelineStep: Codable, Hashable, Identifiable, Sendable {
    let id: UUID
    var commandID: String
    var arguments: [String: CommandStepArgument]
    fileprivate var inputNumber: Int?

    init(
        id: UUID = UUID(),
        commandID: String,
        arguments: [String: CommandStepArgument] = [:]
    ) {
        self.id = id
        self.commandID = CommandID.normalize(commandID)
        self.arguments = arguments
    }

    private enum CodingKeys: String, CodingKey {
        case id, commandID, arguments, inputNumber
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        commandID = CommandID.normalize(try container.decode(String.self, forKey: .commandID))
        let rawArguments = try container.decodeIfPresent([String: LossyElement<CommandStepArgument>].self, forKey: .arguments) ?? [:]
        arguments = rawArguments.compactMapValues(\.value)
        inputNumber = try container.decodeIfPresent(Int.self, forKey: .inputNumber)
    }

    var literalArguments: [String: CommandValue] {
        Self.literalArguments(in: arguments)
    }

    func runtimeInputPrefix(stepIndex: Int) -> String {
        "\(inputNumber ?? stepIndex)."
    }

    func runtimeInputKey(parameterID: String, stepIndex: Int) -> String {
        "\(runtimeInputPrefix(stepIndex: stepIndex))\(parameterID)"
    }

    struct SchemaInput: Hashable {
        let stepID: UUID
        let commandID: String
        let arguments: [String: CommandValue]
        let isDeferred: Bool
    }

    func schemaInput(
        for parameters: [CommandParameter], implicitArguments: [String: CommandValue] = [:]
    ) -> SchemaInput {
        let selectors = parameters.filter { $0.definesDynamicParameters == true }
        let available = implicitArguments.merging(literalArguments) { _, literal in literal }
        let values = Dictionary(uniqueKeysWithValues: selectors.compactMap { parameter in
            available[parameter.id].map { (parameter.id, $0) }
        })
        let isDeferred = selectors.contains { selector in
            switch arguments[selector.id] {
            case .output:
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
        _ binding: CommandStepArgument?,
        for parameterID: String,
        in arguments: inout [String: CommandStepArgument],
        baseParameters: [CommandParameter],
        pluginDynamic: [DynamicParameterGroup] = []
    ) {
        let currentSchema = ParameterTypeRegistry.shared.resolveSchema(
            base: baseParameters,
            pluginDynamic: pluginDynamic
        )
        arguments = ParameterTypeRegistry.shared.mutateBinding(
            bindings: arguments,
            set: binding,
            for: parameterID,
            previousSchema: currentSchema,
            nextSchema: currentSchema
        )
    }
}

/// Saved user command (single-step partial application or multi-step pipeline; first-class `CommandTarget.pipeline(id:)`).
struct CommandPipeline: Codable, Hashable, Identifiable, Sendable {
    struct UnboundRequiredSlot: Equatable, Hashable, Sendable {
        let stepIndex: Int
        let stepID: UUID
        let parameter: CommandParameter
        let runtimeInputKey: String
    }

    let id: UUID
    private(set) var commandID: String
    var title: String
    var icon: String? = nil
    private(set) var steps: [CommandPipelineStep]
    private var nextInputNumber: Int?

    init(
        id: UUID = UUID(),
        title: String,
        icon: String? = nil,
        steps: [CommandPipelineStep],
        commandID: String = "pipeline.\(UUID().uuidString.lowercased())"
    ) {
        self.id = id
        self.commandID = commandID
        self.title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        self.icon = Self.normalizedIcon(icon)
        self.steps = steps
    }

    static func normalizedIcon(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    var emojiIcon: String? {
        Self.normalizedIcon(icon).flatMap { NoteDocument.isEmoji($0) ? $0 : nil }
    }

    var systemIcon: String? {
        guard let normalized = Self.normalizedIcon(icon), !NoteDocument.isEmoji(normalized) else {
            return nil
        }
        return normalized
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

    func preparedForSaving(previous: Self?) -> Self {
        var saved = self
        saved.commandID = previous?.commandID ?? commandID
        saved.title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        saved.icon = Self.normalizedIcon(icon)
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
        for (index, step) in steps.enumerated() {
            guard let desc = descriptor(step.commandID) else {
                return "Step \(index + 1) uses a command that is unavailable for composition."
            }
            if steps.count > 1 && !desc.supportsPipelineExecution {
                return "Step \(index + 1) uses a command that is unavailable for composition."
            }
            if steps.count == 1 && !desc.supportsPipelineExecution && desc.parameters.isEmpty {
                return "Step \(index + 1) uses a command that is unavailable for composition."
            }
        }
        return nil
    }

    func authoringError(
        descriptor: (String) -> ExecutableCommandDescriptor?,
        dynamicParameters: [UUID: [CommandParameter]] = [:]
    ) -> String? {
        guard !steps.isEmpty else { return "Add at least one command step." }
        return Self.unavailableStepReason(in: steps, descriptor: descriptor)
            ?? Self.validateBindings(in: steps, descriptor: descriptor)
    }

    func authoringValidation(
        descriptor: (String) -> ExecutableCommandDescriptor?,
        schemas: PipelineSchemaSnapshot?
    ) -> (canSave: Bool, bindingError: String?) {
        var knownParameters: [UUID: [CommandParameter]] = [:]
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

    /// Validates structural output references (`.output(stepIndex, field)`).
    /// Unbound required parameters (`nil` in `step.arguments`) are valid on save and resolved
    /// via `unboundRequiredSlots(...)` at runtime.
    static func validateBindings(
        in steps: [CommandPipelineStep],
        descriptor: (String) -> ExecutableCommandDescriptor? = { _ in nil }
    ) -> String? {
        for (index, step) in steps.enumerated() {
            let selectors = (descriptor(step.commandID)?.parameters ?? []).reduce(into: [String: String]()) { result, parameter in
                if parameter.definesDynamicParameters == true {
                    result[parameter.id] = parameter.placeholder
                }
            }
            for parameterID in step.arguments.keys.sorted() {
                guard case .output(let source, let field) = step.arguments[parameterID] else { continue }
                if let title = selectors[parameterID] {
                    return "Step \(index + 1) requires an explicit value for '\(title)' to determine its inputs."
                }
                guard steps.indices.contains(source), source < index else {
                    return "Step \(index + 1) must bind outputs from an earlier step."
                }
                if let upstream = descriptor(steps[source].commandID),
                   !upstream.outputFields.contains(where: { $0.id == field }) {
                    return "Step \(source + 1) does not return the selected output."
                }
            }
        }
        return nil
    }

    static func unrecognizedBindingKey(
        in steps: [CommandPipelineStep],
        descriptor: (String) -> ExecutableCommandDescriptor?,
        schemas: PipelineSchemaSnapshot,
        implicitArguments: (ExecutableCommandDescriptor) -> [String: CommandValue]
    ) -> String? {
        for (index, step) in steps.enumerated() {
            guard let command = descriptor(step.commandID) else { continue }
            let input = step.schemaInput(for: command.parameters, implicitArguments: implicitArguments(command))
            guard let groups = schemas[input]?.groups else { continue }
            let schema = ParameterTypeRegistry.shared.resolveSchema(base: command.parameters, pluginDynamic: groups)
            let parameterIDs = Set(schema.parameters.map(\.id))
            if let unknown = Set(step.arguments.keys).subtracting(parameterIDs).min() {
                return step.runtimeInputKey(parameterID: unknown, stepIndex: index)
            }
        }
        return nil
    }

    /// Single schema-driven helper returning every unbound required parameter across `steps`
    /// in execution order (resolving base + Layer-2 plugin dynamic schemas).
    static func unboundRequiredSlots(
        in steps: [CommandPipelineStep],
        descriptor: (String) -> ExecutableCommandDescriptor?,
        dynamicParameters: [UUID: [CommandParameter]] = [:],
        implicitInputs: (ExecutableCommandDescriptor) -> Set<String> = { _ in [] }
    ) -> [UnboundRequiredSlot] {
        var result: [UnboundRequiredSlot] = []
        for (index, step) in steps.enumerated() {
            guard let command = descriptor(step.commandID) else { continue }
            let implicit = implicitInputs(command)
            let dynamic = dynamicParameters[step.id] ?? []
            let pluginGroups = dynamic.isEmpty
                ? []
                : [DynamicParameterGroup(parentParameterID: "_dynamic", parameters: dynamic)]
            let resolved = ParameterTypeRegistry.shared.resolveSchema(
                base: command.parameters,
                pluginDynamic: pluginGroups
            )
            for parameter in resolved.parameters where !parameter.isOptional && parameter.defaultValue == nil && !implicit.contains(parameter.id) {
                let isBound: Bool
                switch step.arguments[parameter.id] {
                case .output:
                    isBound = true
                case .literal(let value):
                    isBound = value.isBoundValue
                case nil:
                    isBound = false
                }
                if !isBound {
                    result.append(
                        UnboundRequiredSlot(
                            stepIndex: index,
                            stepID: step.id,
                            parameter: parameter,
                            runtimeInputKey: step.runtimeInputKey(parameterID: parameter.id, stepIndex: index)
                        )
                    )
                }
            }
        }
        return result
    }

    func promptParameters(
        descriptor: (String) -> ExecutableCommandDescriptor?,
        dynamicParameters: [UUID: [CommandParameter]] = [:]
    ) -> [CommandParameter] {
        Self.unboundRequiredSlots(
            in: steps,
            descriptor: descriptor,
            dynamicParameters: dynamicParameters
        ).map { slot in
            CommandParameter(
                id: slot.runtimeInputKey,
                placeholder: "Step \(slot.stepIndex + 1): \(slot.parameter.placeholder)",
                kind: slot.parameter.kind,
                semanticType: slot.parameter.semanticType,
                defaultValue: slot.parameter.defaultValue,
                allowedValues: slot.parameter.allowedValues
            )
        }
    }

    func promptInputSchema(
        descriptor: (String) -> ExecutableCommandDescriptor?,
        dynamicParameters: [UUID: [CommandParameter]] = [:]
    ) -> [String: CommandValue] {
        Dictionary(
            uniqueKeysWithValues: Self.unboundRequiredSlots(
                in: steps,
                descriptor: descriptor,
                dynamicParameters: dynamicParameters
            ).map { slot in
                (slot.runtimeInputKey, .string(slot.parameter.semanticType.rawValue))
            }
        )
    }
}

/// Upstream output field reference offered during Omnibar piping.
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
