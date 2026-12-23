import Foundation
import SpitiPluginKit

/// One step inside the unified Omnibar `LauncherPipelineComposition`.
/// A single parameterized command is simply `steps.count == 1`.
struct LauncherCompositionStep: Equatable, Identifiable, Sendable {
    let id: UUID
    let canonicalCommandID: String
    let title: String
    let parameterSummary: String?
    let baseParameters: [PluginCommandParameter]
    var dynamicParameters: [PluginCommandParameter]
    let outputFields: [PluginCommandOutputField]
    var boundArguments: [String: CommandStepArgument]
    var activeParameterIndex: Int

    var allParameters: [PluginCommandParameter] {
        baseParameters + dynamicParameters
    }

    var activeParameter: PluginCommandParameter? {
        guard allParameters.indices.contains(activeParameterIndex) else { return nil }
        return allParameters[activeParameterIndex]
    }

    var firstUnboundParameterIndex: Int? {
        allParameters.firstIndex { parameter in
            switch boundArguments[parameter.id] {
            case .ask: return true
            case .literal(let value): return !parameter.isOptional && !value.isBoundValue
            case .output: return false
            case nil: return !parameter.isOptional
            }
        }
    }

    var isFullyBound: Bool {
        firstUnboundParameterIndex == nil && !boundArguments.values.contains(.ask)
    }

    /// Flat `[String: CommandValue]` projection of literal bindings for completion/dynamic-param queries.
    var literalArgumentValues: [String: CommandValue] {
        var result: [String: CommandValue] = [:]
        for (k, binding) in boundArguments {
            if case .literal(let v) = binding, v.isBoundValue {
                result[k] = v
            }
        }
        return result
    }

    init(
        id: UUID = UUID(),
        canonicalCommandID: String,
        title: String,
        parameterSummary: String? = nil,
        baseParameters: [PluginCommandParameter],
        dynamicParameters: [PluginCommandParameter] = [],
        outputFields: [PluginCommandOutputField] = [],
        boundArguments: [String: CommandStepArgument] = [:],
        activeParameterIndex: Int = 0
    ) {
        self.id = id
        self.canonicalCommandID = canonicalCommandID
        self.title = title
        self.parameterSummary = parameterSummary
        self.baseParameters = baseParameters
        self.dynamicParameters = dynamicParameters
        self.outputFields = outputFields
        self.boundArguments = boundArguments
        self.activeParameterIndex = activeParameterIndex
    }

    func toPipelineStep() -> CommandPipelineStep {
        CommandPipelineStep(
            id: id,
            commandID: canonicalCommandID,
            arguments: boundArguments
        )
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
    /// Snapshotted once before launcher focus shift; never frozen when pinning/hotkeying.
    let contextLogicalPath: String?
    let contextSelection: PluginEditorSelection?

    init(
        steps: [LauncherCompositionStep],
        activeStepIndex: Int = 0,
        isPickingNextPipeCommand: Bool = false,
        savedPipelineID: UUID? = nil,
        savedPipelineTitle: String? = nil,
        contextLogicalPath: String? = nil,
        contextSelection: PluginEditorSelection? = nil
    ) {
        self.steps = steps
        self.activeStepIndex = min(max(0, activeStepIndex), max(0, steps.count - 1))
        self.isPickingNextPipeCommand = isPickingNextPipeCommand
        self.savedPipelineID = savedPipelineID
        self.savedPipelineTitle = savedPipelineTitle
        self.contextLogicalPath = contextLogicalPath
        self.contextSelection = contextSelection
    }

    /// Convenience single-step initializer matching existing call sites.
    init(
        canonicalCommandID: String,
        title: String,
        parameterSummary: String? = nil,
        baseParameters: [PluginCommandParameter],
        dynamicParameters: [PluginCommandParameter] = [],
        outputFields: [PluginCommandOutputField] = [],
        boundArguments: [String: CommandValue] = [:],
        activeParameterIndex: Int = 0,
        contextLogicalPath: String? = nil,
        contextSelection: PluginEditorSelection? = nil
    ) {
        let stepArgs = boundArguments.mapValues { CommandStepArgument.literal($0) }
        self.init(
            steps: [
                LauncherCompositionStep(
                    canonicalCommandID: canonicalCommandID,
                    title: title,
                    parameterSummary: parameterSummary,
                    baseParameters: baseParameters,
                    dynamicParameters: dynamicParameters,
                    outputFields: outputFields,
                    boundArguments: stepArgs,
                    activeParameterIndex: activeParameterIndex
                )
            ],
            activeStepIndex: 0,
            isPickingNextPipeCommand: false,
            contextLogicalPath: contextLogicalPath,
            contextSelection: contextSelection
        )
    }

    var activeStep: LauncherCompositionStep {
        get { steps[activeStepIndex] }
        set { steps[activeStepIndex] = newValue }
    }

    var canonicalCommandID: String { activeStep.canonicalCommandID }
    var title: String { activeStep.title }
    var parameterSummary: String? { activeStep.parameterSummary }
    var baseParameters: [PluginCommandParameter] { activeStep.baseParameters }
    var dynamicParameters: [PluginCommandParameter] {
        get { activeStep.dynamicParameters }
        set { steps[activeStepIndex].dynamicParameters = newValue }
    }
    var allParameters: [PluginCommandParameter] { activeStep.allParameters }
    var activeParameterIndex: Int {
        get { activeStep.activeParameterIndex }
        set { steps[activeStepIndex].activeParameterIndex = newValue }
    }
    var activeParameter: PluginCommandParameter? {
        isPickingNextPipeCommand ? nil : activeStep.activeParameter
    }

    var boundArguments: [String: CommandValue] {
        get { activeStep.literalArgumentValues }
        set {
            var next = activeStep.boundArguments
            for (k, v) in newValue {
                next[k] = .literal(v)
            }
            steps[activeStepIndex].boundArguments = next
        }
    }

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

    var canPipeNextStep: Bool {
        !isPickingNextPipeCommand && activeStep.isFullyBound
    }

    /// All upstream output fields emitted by steps strictly before `stepIndex`.
    func upstreamFields(before stepIndex: Int) -> [PipelineUpstreamField] {
        var result: [PipelineUpstreamField] = []
        for idx in 0..<min(stepIndex, steps.count) {
            let step = steps[idx]
            for field in step.outputFields {
                result.append(PipelineUpstreamField(stepIndex: idx, commandTitle: step.title, field: field))
            }
        }
        return result
    }

    /// Appends a downstream command after `|` with automatic semantic-type bindings for non-`.string` types.
    mutating func appendPipedCommand(_ descriptor: ExecutableCommandDescriptor) {
        let upstream = upstreamFields(before: steps.count)
        let autoBindings = descriptor.matchingAutoBindings(from: upstream)
        let firstUnbound = descriptor.parameters.firstIndex { param in
            !param.isOptional && autoBindings[param.id] == nil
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

    /// Canonical `CommandTarget` for pinning (`⌥P`) or hotkeying (`⇧⌘K`) single-step compositions.
    var reusableTarget: CommandTarget {
        if let savedPipelineID {
            return .pipeline(id: savedPipelineID)
        }
        let nonTextIDs = Set(activeStep.allParameters.filter { $0.kind != .text }.map(\.id))
        let pinnableArgs = activeStep.literalArgumentValues.filter { nonTextIDs.contains($0.key) }
        return CommandTarget.command(id: activeStep.canonicalCommandID, boundArguments: pinnableArgs)
    }

    func toPipelineSteps() -> [CommandPipelineStep] {
        steps.map { $0.toPipelineStep() }
    }

    func makeSavedPipeline(title: String? = nil) -> CommandPipeline {
        let defaultTitle = steps.map(\.title).joined(separator: " → ")
        let resolvedTitle = title?.trimmingCharacters(in: .whitespacesAndNewlines)
        let savedTitle = resolvedTitle.flatMap { $0.isEmpty ? nil : $0 } ?? defaultTitle
        return CommandPipeline(
            id: savedPipelineID ?? UUID(),
            title: savedTitle,
            steps: toPipelineSteps()
        )
    }
}
