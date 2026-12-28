import Foundation
import SpitiPluginKit

/// One step inside the unified Omnibar `LauncherPipelineComposition`.
/// A single parameterized command is simply `steps.count == 1`.
struct LauncherCompositionStep: Equatable, Identifiable, Sendable {
    let id: UUID
    let canonicalCommandID: String
    let title: String
    let parameterSummary: String?
    let baseParameters: [CommandParameter]
    var pluginDynamicGroups: [DynamicParameterGroup]
    let outputFields: [PluginCommandOutputField]
    var boundArguments: [String: CommandStepArgument]
    var activeParameterIndex: Int
    let savedBindingIDs: Set<String>

    var resolvedSchema: ResolvedParameterSchema {
        ParameterTypeRegistry.shared.resolveSchema(
            base: baseParameters,
            boundArguments: literalArgumentValues,
            pluginDynamic: pluginDynamicGroups
        )
    }

    var allParameters: [CommandParameter] {
        resolvedSchema.parameters
    }

    var dynamicParameters: [CommandParameter] {
        resolvedSchema.parameters.filter { param in
            !baseParameters.contains(where: { $0.id == param.id })
        }
    }

    var activeParameter: CommandParameter? {
        let params = allParameters
        guard params.indices.contains(activeParameterIndex) else { return nil }
        return params[activeParameterIndex]
    }

    var firstUnboundParameterIndex: Int? {
        allParameters.firstIndex { parameter in
            switch boundArguments[parameter.id] {
            case .ask: return true
            case .literal(let value): return !parameter.isOptional && !value.isBoundValue
            case .output: return false
            case nil: return !parameter.isOptional && parameter.defaultValue == nil
            }
        }
    }

    var isFullyBound: Bool {
        firstUnboundParameterIndex == nil && !boundArguments.values.contains(.ask)
    }

    /// Flat `[String: CommandValue]` projection of literal bindings for completion/dynamic-param queries.
    var literalArgumentValues: [String: CommandValue] {
        CommandPipelineStep.literalArguments(in: boundArguments)
    }

    init(
        id: UUID = UUID(),
        canonicalCommandID: String,
        title: String,
        parameterSummary: String? = nil,
        baseParameters: [CommandParameter],
        pluginDynamicGroups: [DynamicParameterGroup] = [],
        outputFields: [PluginCommandOutputField] = [],
        boundArguments: [String: CommandStepArgument] = [:],
        activeParameterIndex: Int = 0,
        savedBindingIDs: Set<String> = []
    ) {
        self.id = id
        self.canonicalCommandID = canonicalCommandID
        self.title = title
        self.parameterSummary = parameterSummary
        self.baseParameters = baseParameters
        self.pluginDynamicGroups = pluginDynamicGroups
        self.outputFields = outputFields
        self.boundArguments = boundArguments
        self.activeParameterIndex = activeParameterIndex
        self.savedBindingIDs = savedBindingIDs
    }

    mutating func setArgument(_ value: CommandValue?, for parameterID: String) {
        let binding = value.map(CommandStepArgument.literal)
            ?? (savedBindingIDs.contains(parameterID) ? .ask : nil)
        setBinding(binding, for: parameterID)
    }

    mutating func setBinding(_ binding: CommandStepArgument?, for parameterID: String) {
        CommandPipelineStep.setBinding(
            binding,
            for: parameterID,
            in: &boundArguments,
            baseParameters: baseParameters,
            pluginDynamic: pluginDynamicGroups,
            keeping: savedBindingIDs
        )
    }

    mutating func updateDynamicGroups(_ groups: [DynamicParameterGroup]) {
        let resolvedNext = ParameterTypeRegistry.shared.resolveSchema(
            base: baseParameters,
            boundArguments: literalArgumentValues,
            pluginDynamic: groups
        )
        let known = Set(resolvedNext.parameters.map(\.id))
        let existingByID = Dictionary(allParameters.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let missingPrompts = boundArguments.keys.sorted().compactMap { id -> CommandParameter? in
            guard !known.contains(id), case .ask = boundArguments[id] else { return nil }
            return existingByID[id] ?? CommandParameter(id: id, placeholder: "Input", kind: .text)
        }
        if missingPrompts.isEmpty {
            pluginDynamicGroups = groups
        } else {
            pluginDynamicGroups = groups + [DynamicParameterGroup(parentParameterID: "_ask", parameters: missingPrompts)]
        }
    }

    var reusableParameterIDs: Set<String> {
        Set(allParameters.filter { $0.reuse != .perInvocation }.map(\.id))
    }

    func toPipelineStep() -> CommandPipelineStep {
        CommandPipelineStep(id: id, commandID: canonicalCommandID, arguments: boundArguments)
    }

    func toSavedPipelineStep() -> CommandPipelineStep {
        var step = toPipelineStep()
        let reusableIDs = reusableParameterIDs
        for parameter in allParameters where !reusableIDs.contains(parameter.id) {
            if case .literal = step.arguments[parameter.id] {
                step.arguments[parameter.id] = .ask
            }
        }
        return step
    }
}

/// Unified Omnibar composition state covering both single-command parameter filling
/// (`steps.count == 1`), ad-hoc `|` piping (`steps.count > 1`), and up-front `.ask`
/// prompting for saved `CommandPipeline`s before Step 0 runs.
struct LauncherPipelineComposition: Equatable, Sendable {
    var steps: [LauncherCompositionStep]
    var activeStepIndex: Int
    var isPickingNextPipeCommand: Bool
    var savedPipelineID: UUID?
    var savedPipelineTitle: String?
    /// Snapshotted once before launcher focus shift; `nil` means capture live context at execution time.
    let snapshot: CommandPipelineRunner.SnapshotContext?

    var contextLogicalPath: String? { snapshot?.logicalPath }

    init(
        steps: [LauncherCompositionStep],
        activeStepIndex: Int = 0,
        isPickingNextPipeCommand: Bool = false,
        savedPipelineID: UUID? = nil,
        savedPipelineTitle: String? = nil,
        snapshot: CommandPipelineRunner.SnapshotContext? = nil
    ) {
        self.steps = steps
        self.activeStepIndex = min(max(0, activeStepIndex), max(0, steps.count - 1))
        self.isPickingNextPipeCommand = isPickingNextPipeCommand
        self.savedPipelineID = savedPipelineID
        self.savedPipelineTitle = savedPipelineTitle
        self.snapshot = snapshot
    }

    /// Convenience single-step initializer.
    init(
        canonicalCommandID: String,
        title: String,
        parameterSummary: String? = nil,
        baseParameters: [CommandParameter],
        pluginDynamicGroups: [DynamicParameterGroup] = [],
        outputFields: [PluginCommandOutputField] = [],
        boundArguments: [String: CommandValue] = [:],
        activeParameterIndex: Int = 0,
        snapshot: CommandPipelineRunner.SnapshotContext? = nil
    ) {
        let stepArgs = boundArguments.mapValues { CommandStepArgument.literal($0) }
        self.init(
            steps: [
                LauncherCompositionStep(
                    canonicalCommandID: canonicalCommandID,
                    title: title,
                    parameterSummary: parameterSummary,
                    baseParameters: baseParameters,
                    pluginDynamicGroups: pluginDynamicGroups,
                    outputFields: outputFields,
                    boundArguments: stepArgs,
                    activeParameterIndex: activeParameterIndex
                )
            ],
            activeStepIndex: 0,
            isPickingNextPipeCommand: false,
            snapshot: snapshot
        )
    }

    var activeStep: LauncherCompositionStep {
        get { steps[activeStepIndex] }
        set { steps[activeStepIndex] = newValue }
    }

    var canonicalCommandID: String { activeStep.canonicalCommandID }
    var title: String { activeStep.title }
    var parameterSummary: String? { activeStep.parameterSummary }
    var baseParameters: [CommandParameter] { activeStep.baseParameters }
    var dynamicParameters: [CommandParameter] { activeStep.dynamicParameters }
    var allParameters: [CommandParameter] { activeStep.allParameters }
    var activeParameterIndex: Int {
        get { activeStep.activeParameterIndex }
        set { steps[activeStepIndex].activeParameterIndex = newValue }
    }
    var activeParameter: CommandParameter? {
        isPickingNextPipeCommand ? nil : activeStep.activeParameter
    }

    var boundArguments: [String: CommandValue] { activeStep.literalArgumentValues }

    var isMultiStep: Bool { steps.count > 1 || isPickingNextPipeCommand }

    var isFullyBound: Bool {
        !isPickingNextPipeCommand && steps.allSatisfy(\.isFullyBound)
    }

    /// Advance across the complete draft so every required input is collected before running.
    mutating func selectNextUnboundParameter() {
        for index in steps.indices {
            if let parameter = steps[index].firstUnboundParameterIndex {
                activeStepIndex = index
                activeParameterIndex = parameter
                return
            }
        }
        activeParameterIndex = allParameters.count
    }

    func updatingActiveDynamicGroups(_ groups: [DynamicParameterGroup], advance: Bool) -> Self {
        var updated = self
        updated.activeStep.updateDynamicGroups(groups)
        if advance { updated.selectNextUnboundParameter() }
        return updated
    }

    func canPipeNextStep(eligibleCommandIDs: Set<String>) -> Bool {
        !isPickingNextPipeCommand && activeParameter == nil && activeStep.isFullyBound
            && steps.allSatisfy { eligibleCommandIDs.contains($0.canonicalCommandID) }
    }

    static func startingPipe(
        from options: LauncherCommandOptionsSession,
        descriptor: ExecutableCommandDescriptor,
        snapshot: CommandPipelineRunner.SnapshotContext?
    ) -> LauncherPipelineComposition? {
        guard options.currentTier == .root, options.createPath == nil else { return nil }
        var stepArgs: [String: CommandStepArgument] = [:]
        for param in options.parameters {
            if let value = options.boundArguments[param.id], value.isBoundValue {
                stepArgs[param.id] = .literal(value)
            } else if options.askParameters.contains(param.id) {
                stepArgs[param.id] = .ask
            }
        }
        let step = LauncherCompositionStep(
            canonicalCommandID: descriptor.id,
            title: descriptor.title,
            parameterSummary: descriptor.parameterSummary,
            baseParameters: descriptor.parameters,
            pluginDynamicGroups: options.pluginDynamicGroups,
            outputFields: descriptor.outputFields,
            boundArguments: stepArgs,
            activeParameterIndex: options.parameters.count
        )
        guard step.isFullyBound else { return nil }
        return LauncherPipelineComposition(
            steps: [step],
            activeStepIndex: 0,
            isPickingNextPipeCommand: true,
            snapshot: snapshot
        )
    }

    static func startingPipe(
        from descriptor: ExecutableCommandDescriptor,
        literalArguments: [String: CommandValue],
        snapshot: CommandPipelineRunner.SnapshotContext?
    ) -> LauncherPipelineComposition? {
        let step = LauncherCompositionStep(
            canonicalCommandID: descriptor.id,
            title: descriptor.title,
            parameterSummary: descriptor.parameterSummary,
            baseParameters: descriptor.parameters,
            outputFields: descriptor.outputFields,
            boundArguments: literalArguments.mapValues(CommandStepArgument.literal),
            activeParameterIndex: descriptor.parameters.count
        )
        guard step.isFullyBound else { return nil }
        return LauncherPipelineComposition(
            steps: [step],
            activeStepIndex: 0,
            isPickingNextPipeCommand: true,
            snapshot: snapshot
        )
    }

    static func startingPipe(
        fromTarget target: CommandTarget,
        catalog: [ExecutableCommandDescriptor],
        snapshot: CommandPipelineRunner.SnapshotContext?
    ) -> LauncherPipelineComposition? {
        let (commandID, boundArgs): (String, [String: CommandValue])
        switch target {
        case .command(let id): (commandID, boundArgs) = (CommandID.normalize(id), [:])
        case .parameterizedCommand(let id, let args): (commandID, boundArgs) = (CommandID.normalize(id), args)
        default: return nil
        }
        guard let desc = catalog.first(where: { $0.id == commandID }) else { return nil }
        return startingPipe(from: desc, literalArguments: boundArgs, snapshot: snapshot)
    }

    /// All upstream output fields emitted by steps strictly before `stepIndex`.
    func upstreamFields(before stepIndex: Int) -> [PipelineUpstreamField] {
        PipelineUpstreamField.preceding(stepIndex, stepCount: steps.count) { index in
            (steps[index].title, steps[index].outputFields)
        }
    }

    /// Steps back one pipe picker, parameter slot, or pipeline step.
    /// Returns `false` when already at Step 0 parameter 0 (caller should exit composition).
    mutating func stepBack() -> Bool {
        if isPickingNextPipeCommand {
            isPickingNextPipeCommand = false
            return true
        }
        if activeParameterIndex > 0 {
            let prevIndex = activeParameterIndex - 1
            let prevParam = allParameters[prevIndex]
            activeStep.setArgument(nil, for: prevParam.id)
            activeParameterIndex = prevIndex
            return true
        }
        if activeStepIndex > 0 {
            if savedPipelineID == nil && activeStepIndex == steps.count - 1 && activeParameterIndex == 0 {
                steps.removeLast()
                activeStepIndex = steps.count - 1
                return true
            }
            activeStepIndex -= 1
            let params = activeStep.allParameters
            let targetIdx = params.lastIndex(where: { activeStep.boundArguments[$0.id] != nil })
                ?? params.lastIndex(where: { !$0.isOptional })
                ?? max(0, params.count - 1)
            if params.indices.contains(targetIdx) {
                activeStep.setArgument(nil, for: params[targetIdx].id)
            }
            activeParameterIndex = targetIdx
            return true
        }
        return false
    }

    /// Appends a downstream command after `|` with automatic semantic-type bindings for non-`.string` types.
    mutating func appendPipedCommand(_ descriptor: ExecutableCommandDescriptor) {
        let upstream = upstreamFields(before: steps.count)
        let autoBindings = descriptor.matchingAutoBindings(from: upstream)
        let firstUnbound = descriptor.parameters.firstIndex { param in
            !param.isOptional && autoBindings[param.id] == nil && param.defaultValue == nil
        } ?? descriptor.parameters.count
        let newStep = LauncherCompositionStep(
            canonicalCommandID: descriptor.id,
            title: descriptor.title,
            parameterSummary: descriptor.parameterSummary,
            baseParameters: descriptor.parameters,
            outputFields: descriptor.outputFields,
            boundArguments: autoBindings,
            activeParameterIndex: firstUnbound
        )
        steps.append(newStep)
        activeStepIndex = steps.count - 1
        isPickingNextPipeCommand = false
    }

    /// Canonical `CommandTarget` for pinning (`⌥P`) or hotkeying (`⇧⌘K`) — only saved commands.
    var reusableTarget: CommandTarget? {
        savedPipelineID.map { .pipeline(id: $0) }
    }

    func toPipelineSteps() -> [CommandPipelineStep] {
        steps.map { $0.toPipelineStep() }
    }

    func makeSavedPipeline(title: String? = nil) -> CommandPipeline {
        let defaultTitle = steps.map(\.title).joined(separator: " → ")
        let resolvedTitle = title?.trimmingCharacters(in: .whitespacesAndNewlines)
        let savedTitle = resolvedTitle.flatMap { $0.isEmpty ? nil : $0 } ?? defaultTitle
        return CommandPipeline(title: savedTitle, steps: steps.map { $0.toSavedPipelineStep() })
    }
}
