import Foundation
import SpitiPluginKit

enum LauncherDrillMode: Equatable, Sendable {
    case tab
    case rightArrow
}

/// Caret-boundary arbitration for `→` and `←` inside the omnibar search field.
/// Preserves normal mid-query text cursor movement while enabling spatial drill-down at boundaries.
enum LauncherCaretBoundary {
    static func canDrillIn(textLength: Int, selectionStart: Int, selectionEnd: Int) -> Bool {
        textLength == 0 || (selectionStart == selectionEnd && selectionEnd == textLength)
    }

    static func canDrillOut(textLength: Int, selectionStart: Int, selectionEnd: Int) -> Bool {
        textLength == 0
    }
}

/// A single row rendered in the Omnibar command parameter surface.
struct LauncherOptionRow: Identifiable, Equatable, Hashable, Sendable {
    enum Kind: Equatable, Hashable, Sendable {
        case execute
        case parameterOption(stepIndex: Int, parameter: CommandParameter)
        case saveAsCommand
        case parameterCompletion(parameterID: String, value: String)
        case clearParameter(parameterID: String)
    }

    let id: String
    let title: String
    let subtitle: String?
    let systemImage: String
    let valueBadge: String?
    let hasChildren: Bool
    let isSelectedValue: Bool
    let kind: Kind
}

/// Unified Omnibar command-binding state machine covering single-command options (`→`),
/// saved command editing (`→` on `.pipeline(id:)`), missing-required-parameter prompting,
/// and ad-hoc `|` piping over `[CommandBindingStep]`.
struct LauncherCommandSession: Equatable, Sendable {
    enum Mode: Equatable, Hashable, Sendable {
        /// Viewing the command's parameter list (`Run`, parameter rows, `Save as Command…`).
        case parameterList
        /// Editing or picking a value for one parameter on `activeStepIndex`.
        /// When `executeWhenReady` is true, committing a value executes immediately once all
        /// required parameters are satisfied; pressing Left Arrow unwinds to `.parameterList`.
        case parameterValue(parameterID: String, executeWhenReady: Bool)
        /// Choosing the next downstream command after pressing `|`.
        case pipeCommandPicker
        /// Naming the command to save via `Save as Command…`.
        case saveTitle

        var breadcrumbTitle: String? {
            switch self {
            case .parameterList, .pipeCommandPicker: return nil
            case .parameterValue(let id, _): return id.capitalized
            case .saveTitle: return "Save as Command"
            }
        }
    }

    enum DrillInOutcome: Equatable, Sendable {
        case drilled
        case updatedValue(refreshSelectorID: String?)
        case execute(refreshSelectorID: String?)
        case savePipeline(title: String)
        case noop
    }

    enum DrillOutOutcome: Equatable, Sendable {
        case stayedInSession(restoredSelection: String?)
        case exitedSession(parentItemID: LauncherItem.ID?)
    }

    static let executeRowID = "option.execute"
    static let saveAsCommandRowID = "option.save-as-command"

    var steps: [CommandBindingStep]
    var activeStepIndex: Int
    var mode: Mode
    var selectedRowID: String?
    let baseTarget: CommandTarget
    let parentLauncherItemID: LauncherItem.ID?
    var savedPipelineID: UUID?
    var savedPipelineTitle: String?
    let canSaveAsCommand: Bool
    let snapshot: CommandPipelineRunner.SnapshotContext?

    init(
        steps: [CommandBindingStep],
        activeStepIndex: Int = 0,
        mode: Mode = .parameterList,
        selectedRowID: String? = nil,
        baseTarget: CommandTarget? = nil,
        parentLauncherItemID: LauncherItem.ID? = nil,
        savedPipelineID: UUID? = nil,
        savedPipelineTitle: String? = nil,
        canSaveAsCommand: Bool = false,
        snapshot: CommandPipelineRunner.SnapshotContext? = nil
    ) {
        self.steps = steps
        let clamped = min(max(0, activeStepIndex), max(0, steps.count - 1))
        self.activeStepIndex = clamped
        self.mode = mode
        if let selectedRowID {
            self.selectedRowID = selectedRowID
        } else {
            self.selectedRowID = mode == .parameterList ? Self.executeRowID : nil
        }
        if let baseTarget {
            self.baseTarget = baseTarget
        } else if let savedPipelineID {
            self.baseTarget = .pipeline(id: savedPipelineID)
        } else if let first = steps.first {
            self.baseTarget = .command(id: first.commandID, boundArguments: first.literalArguments)
        } else {
            self.baseTarget = .command(id: "")
        }
        self.parentLauncherItemID = parentLauncherItemID
        self.savedPipelineID = savedPipelineID
        self.savedPipelineTitle = savedPipelineTitle
        self.canSaveAsCommand = canSaveAsCommand
        self.snapshot = snapshot
    }

    /// Single-step convenience initializer.
    init(
        commandID: String,
        title: String,
        systemImage: String = "command",
        footerVerb: String = "run",
        parameterSummary: String? = nil,
        baseTarget: CommandTarget? = nil,
        parameters: [CommandParameter],
        pluginDynamicGroups: [DynamicParameterGroup] = [],
        outputFields: [PluginCommandOutputField] = [],
        boundArguments: [String: CommandValue] = [:],
        mode: Mode = .parameterList,
        parentLauncherItemID: LauncherItem.ID? = nil,
        canSaveAsCommand: Bool = false,
        snapshot: CommandPipelineRunner.SnapshotContext? = nil
    ) {
        let step = CommandBindingStep(
            commandID: commandID,
            title: title,
            systemImage: systemImage,
            footerVerb: footerVerb,
            parameterSummary: parameterSummary,
            baseParameters: parameters,
            pluginDynamicGroups: pluginDynamicGroups,
            outputFields: outputFields,
            arguments: boundArguments.mapValues(CommandStepArgument.literal)
        )
        self.init(
            steps: [step],
            activeStepIndex: 0,
            mode: mode,
            baseTarget: baseTarget ?? .command(id: commandID, boundArguments: boundArguments),
            parentLauncherItemID: parentLauncherItemID,
            canSaveAsCommand: canSaveAsCommand,
            snapshot: snapshot
        )
    }

    /// Opens a session following the interactive runtime prompting contract:
    /// - 0 missing required parameters -> returns `nil` (caller executes immediately)
    /// - 1 missing required parameter -> jumps straight to `.parameterValue(..., executeWhenReady: true)`
    /// - >1 missing required parameters -> opens `.parameterList` focused on the first missing parameter
    static func promptingForMissingRequired(
        steps: [CommandBindingStep],
        baseTarget: CommandTarget,
        savedPipelineID: UUID? = nil,
        savedPipelineTitle: String? = nil,
        canSaveAsCommand: Bool = false,
        snapshot: CommandPipelineRunner.SnapshotContext? = nil
    ) -> LauncherCommandSession? {
        var session = LauncherCommandSession(
            steps: steps,
            activeStepIndex: 0,
            mode: .parameterList,
            baseTarget: baseTarget,
            savedPipelineID: savedPipelineID,
            savedPipelineTitle: savedPipelineTitle,
            canSaveAsCommand: canSaveAsCommand,
            snapshot: snapshot
        )
        let missing = session.unboundRequiredSlots
        guard !missing.isEmpty else { return nil }
        if missing.count == 1 {
            session.activeStepIndex = missing[0].stepIndex
            session.mode = .parameterValue(parameterID: missing[0].parameter.id, executeWhenReady: true)
            session.selectedRowID = nil
        } else {
            session.activeStepIndex = missing[0].stepIndex
            session.mode = .parameterList
            session.selectedRowID = session.parameterRowID(stepIndex: missing[0].stepIndex, parameterID: missing[0].parameter.id)
        }
        return session
    }

    // MARK: - Active Step Accessors

    var activeStep: CommandBindingStep {
        get { steps[activeStepIndex] }
        set { steps[activeStepIndex] = newValue }
    }

    var commandID: String { activeStep.commandID }
    var title: String { savedPipelineTitle ?? activeStep.title }
    var systemImage: String { activeStep.systemImage }
    var footerVerb: String { activeStep.footerVerb }
    var baseParameters: [CommandParameter] { activeStep.baseParameters }
    var resolvedSchema: ResolvedParameterSchema { activeStep.resolvedSchema }
    var parameters: [CommandParameter] { activeStep.parameters }
    var boundArguments: [String: CommandValue] { activeStep.literalArguments }
    var contextLogicalPath: String? { snapshot?.logicalPath }
    var isMultiStep: Bool { steps.count > 1 || mode == .pipeCommandPicker }
    var isPickingNextPipeCommand: Bool { mode == .pipeCommandPicker }
    var isEditingSaveTitle: Bool { mode == .saveTitle }

    var activeParameter: CommandParameter? {
        guard case .parameterValue(let id, _) = mode else { return nil }
        return activeStep.resolvedSchema.parameter(id: id)
    }

    var isEditingTextParameter: Bool {
        guard let param = activeParameter else { return false }
        return param.kind == .text && param.semanticType != .disposition
    }

    var isEditingTextInput: Bool {
        isEditingTextParameter || isEditingSaveTitle
    }

    var unboundRequiredSlots: [(stepIndex: Int, parameter: CommandParameter)] {
        var result: [(Int, CommandParameter)] = []
        for (index, step) in steps.enumerated() {
            for param in step.unboundRequiredParameters {
                result.append((index, param))
            }
        }
        return result
    }

    var isFullyBound: Bool {
        !isPickingNextPipeCommand && unboundRequiredSlots.isEmpty
    }

    /// Canonical `CommandTarget` for pinning (`⌥P`) or hotkeying (`⇧⌘K`) — only saved commands.
    var reusableTarget: CommandTarget? {
        savedPipelineID.map { .pipeline(id: $0) }
    }

    static func supportsOptions(parameters: [CommandParameter]) -> Bool {
        !parameters.isEmpty
    }

    func parameterRowID(stepIndex: Int, parameterID: String) -> String {
        steps.count == 1 ? "option.param.\(parameterID)" : "option.param.\(stepIndex).\(parameterID)"
    }

    /// All upstream output fields emitted by steps strictly before `stepIndex`.
    func upstreamFields(before stepIndex: Int) -> [PipelineUpstreamField] {
        PipelineUpstreamField.preceding(stepIndex, stepCount: steps.count) { index in
            (steps[index].title, steps[index].outputFields)
        }
    }

    @MainActor
    func resolvedTitle(catalog: ParameterizedCommandCatalog) -> String {
        if let savedPipelineTitle, !savedPipelineTitle.isEmpty {
            return savedPipelineTitle
        }
        if steps.count > 1 {
            return steps.map(\.title).joined(separator: " | ")
        }
        guard !activeStep.baseParameters.isEmpty else { return activeStep.title }
        let formatted = catalog.formattedTitle(
            canonicalCommandID: activeStep.commandID,
            boundArguments: activeStep.literalArguments,
            includePluginPrefix: false
        )
        return formatted.isEmpty ? activeStep.title : formatted
    }

    // MARK: - Pipe Support

    func canPipeNextStep(eligibleCommandIDs: Set<String>) -> Bool {
        mode == .parameterList
            && isFullyBound
            && steps.allSatisfy { eligibleCommandIDs.contains($0.commandID) }
    }

    static func startingPipe(
        from session: LauncherCommandSession,
        eligibleCommandIDs: Set<String>
    ) -> LauncherCommandSession? {
        guard session.canPipeNextStep(eligibleCommandIDs: eligibleCommandIDs) else { return nil }
        var piped = session
        piped.mode = .pipeCommandPicker
        piped.selectedRowID = nil
        return piped
    }

    static func startingPipe(
        from descriptor: ExecutableCommandDescriptor,
        literalArguments: [String: CommandValue],
        snapshot: CommandPipelineRunner.SnapshotContext?
    ) -> LauncherCommandSession? {
        let step = CommandBindingStep(
            commandID: descriptor.id,
            title: descriptor.title,
            systemImage: descriptor.systemImage,
            parameterSummary: descriptor.parameterSummary,
            baseParameters: descriptor.parameters,
            outputFields: descriptor.outputFields,
            arguments: literalArguments.mapValues(CommandStepArgument.literal)
        )
        guard step.isFullyBound else { return nil }
        return LauncherCommandSession(
            steps: [step],
            activeStepIndex: 0,
            mode: .pipeCommandPicker,
            canSaveAsCommand: true,
            snapshot: snapshot
        )
    }

    static func startingPipe(
        fromTarget target: CommandTarget,
        catalog: [ExecutableCommandDescriptor],
        snapshot: CommandPipelineRunner.SnapshotContext?
    ) -> LauncherCommandSession? {
        let (commandID, boundArgs): (String, [String: CommandValue])
        switch target {
        case .command(let id): (commandID, boundArgs) = (CommandID.normalize(id), [:])
        case .parameterizedCommand(let id, let args): (commandID, boundArgs) = (CommandID.normalize(id), args)
        default: return nil
        }
        guard let desc = catalog.first(where: { $0.id == commandID }) else { return nil }
        return startingPipe(from: desc, literalArguments: boundArgs, snapshot: snapshot)
    }

    mutating func appendPipedCommand(_ descriptor: ExecutableCommandDescriptor) {
        let upstream = upstreamFields(before: steps.count)
        let autoBindings = descriptor.matchingAutoBindings(from: upstream)
        let newStep = CommandBindingStep(
            commandID: descriptor.id,
            title: descriptor.title,
            systemImage: descriptor.systemImage,
            parameterSummary: descriptor.parameterSummary,
            baseParameters: descriptor.parameters,
            outputFields: descriptor.outputFields,
            arguments: autoBindings
        )
        steps.append(newStep)
        activeStepIndex = steps.count - 1
        let missing = newStep.unboundRequiredParameters
        if missing.count == 1 {
            mode = .parameterValue(parameterID: missing[0].id, executeWhenReady: false)
            selectedRowID = nil
        } else {
            mode = .parameterList
            selectedRowID = missing.first.map { parameterRowID(stepIndex: activeStepIndex, parameterID: $0.id) }
                ?? Self.executeRowID
        }
    }

    // MARK: - Option Rows & Navigation

    @MainActor
    func rows(
        query: String,
        catalog: ParameterizedCommandCatalog,
        completions: [PluginCommandCompletion]
    ) -> [LauncherOptionRow] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let liveTitle = resolvedTitle(catalog: catalog)
        switch mode {
        case .parameterList:
            var list: [LauncherOptionRow] = []
            let summaryParts = configuredSummaryParts(catalog: catalog)
            let execSubtitle = summaryParts.isEmpty ? "Run with current defaults" : summaryParts.joined(separator: " · ")
            if q.isEmpty || liveTitle.lowercased().contains(q) || footerVerb.lowercased().contains(q) || "run".contains(q) {
                list.append(LauncherOptionRow(
                    id: Self.executeRowID,
                    title: liveTitle,
                    subtitle: execSubtitle,
                    systemImage: systemImage,
                    valueBadge: "↩",
                    hasChildren: false,
                    isSelectedValue: false,
                    kind: .execute
                ))
            }

            let stepIndices = steps.count == 1 ? [activeStepIndex] : Array(steps.indices)
            for stepIdx in stepIndices {
                let step = steps[stepIdx]
                let upstream = steps.count > 1 ? upstreamFields(before: stepIdx) : []
                for param in step.parameters {
                    let label = steps.count == 1
                        ? param.placeholder.capitalized
                        : "Step \(stepIdx + 1): \(param.placeholder.capitalized)"
                    let badge: String
                    let subtitle: String
                    if let binding = step.arguments[param.id] {
                        switch binding {
                        case .literal(let value) where value.isBoundValue:
                            badge = catalog.displayArgument(
                                for: step.commandID,
                                parameter: param,
                                parameterID: param.id,
                                value: value,
                                boundArguments: step.literalArguments
                            )
                            subtitle = param.isOptional ? "Optional" : "Required"
                        case .output(let srcIdx, let field):
                            badge = PipelineUpstreamField.bindingLabel(stepIndex: srcIdx, fieldID: field, in: upstream)
                            subtitle = "From Step \(srcIdx + 1)"
                        case .literal:
                            badge = param.isOptional ? "Default" : "Required"
                            subtitle = param.isOptional ? "Optional" : "Required"
                        }
                    } else if let defaultVal = param.defaultValue {
                        badge = catalog.displayArgument(
                            for: step.commandID,
                            parameter: param,
                            parameterID: param.id,
                            value: defaultVal,
                            boundArguments: step.literalArguments
                        )
                        subtitle = "Default"
                    } else {
                        badge = param.isOptional ? "Default" : "Required"
                        subtitle = param.isOptional ? "Optional" : "Required"
                    }

                    if q.isEmpty
                        || label.lowercased().contains(q)
                        || param.id.lowercased().contains(q)
                        || badge.lowercased().contains(q) {
                        list.append(LauncherOptionRow(
                            id: parameterRowID(stepIndex: stepIdx, parameterID: param.id),
                            title: label,
                            subtitle: subtitle,
                            systemImage: parameterIcon(for: param),
                            valueBadge: badge,
                            hasChildren: true,
                            isSelectedValue: false,
                            kind: .parameterOption(stepIndex: stepIdx, parameter: param)
                        ))
                    }
                }
            }

            if canSaveAsCommand,
               q.isEmpty || "save as command".contains(q) || "save".contains(q) || "pin".contains(q) || "hotkey".contains(q) {
                list.append(LauncherOptionRow(
                    id: Self.saveAsCommandRowID,
                    title: "Save as Command…",
                    subtitle: "Name and save so you can pin or bind a hotkey",
                    systemImage: "star.circle",
                    valueBadge: nil,
                    hasChildren: true,
                    isSelectedValue: false,
                    kind: .saveAsCommand
                ))
            }
            return list

        case .saveTitle, .pipeCommandPicker:
            return []

        case .parameterValue(let paramID, _):
            guard let param = activeStep.resolvedSchema.parameter(id: paramID) else { return [] }
            let isDisposition = param.semanticType == .disposition
            if param.kind == .text && !isDisposition {
                return []
            }
            var list: [LauncherOptionRow] = []
            let effectiveCompletions: [PluginCommandCompletion]
            if let typeCompletions = ParameterTypeRegistry.shared.completions(for: param, query: query) {
                effectiveCompletions = typeCompletions
            } else {
                effectiveCompletions = completions
            }

            let isBound = activeStep.arguments[paramID] != nil
            if isBound, q.isEmpty || "default".contains(q) || "clear".contains(q) {
                let isResetToDefault = param.defaultValue != nil || param.isOptional
                list.append(LauncherOptionRow(
                    id: "param.clear.\(paramID)",
                    title: isResetToDefault ? "Default" : "Clear",
                    subtitle: isResetToDefault
                        ? "Reset \(param.placeholder.lowercased()) to default"
                        : "Clear \(param.placeholder.lowercased())",
                    systemImage: isResetToDefault ? "arrow.counterclockwise" : "xmark.circle",
                    valueBadge: nil,
                    hasChildren: false,
                    isSelectedValue: false,
                    kind: .clearParameter(parameterID: paramID)
                ))
            }

            let currentRaw = activeStep.literalArguments[paramID]?.stringValue ?? param.defaultValue?.stringValue
            for item in effectiveCompletions {
                list.append(LauncherOptionRow(
                    id: "param.choice.\(paramID).\(item.id)",
                    title: item.title,
                    subtitle: item.subtitle,
                    systemImage: item.systemImage ?? parameterIcon(for: param),
                    valueBadge: nil,
                    hasChildren: false,
                    isSelectedValue: currentRaw == item.id,
                    kind: .parameterCompletion(parameterID: paramID, value: item.id)
                ))
            }
            return list
        }
    }

    mutating func drillIn(row: LauncherOptionRow, allowExecute: Bool) -> DrillInOutcome {
        switch row.kind {
        case .execute:
            return allowExecute ? .execute(refreshSelectorID: nil) : .noop

        case .parameterOption(let stepIndex, let param):
            activeStepIndex = stepIndex
            mode = .parameterValue(parameterID: param.id, executeWhenReady: false)
            selectedRowID = nil
            return .drilled

        case .saveAsCommand:
            mode = .saveTitle
            selectedRowID = nil
            return .drilled

        case .parameterCompletion(let parameterID, let value):
            let shouldAutoExec: Bool
            if case .parameterValue(_, let exec) = mode {
                shouldAutoExec = exec
            } else {
                shouldAutoExec = false
            }
            let effect = activeStep.setLiteral(.string(value), for: parameterID)
            return finishParameterMutation(
                refreshSelectorID: effect.refreshSelectorID,
                executeWhenReady: shouldAutoExec
            )

        case .clearParameter(let parameterID):
            let effect = activeStep.setBinding(nil, for: parameterID)
            mode = .parameterList
            selectedRowID = Self.executeRowID
            return .updatedValue(refreshSelectorID: effect.refreshSelectorID)
        }
    }

    /// Applies the highlighted picker row and immediately requests execution.
    mutating func applyAndExecute(row: LauncherOptionRow) -> (shouldExecute: Bool, refreshSelectorID: String?) {
        switch row.kind {
        case .parameterCompletion(let parameterID, let value):
            let effect = activeStep.setLiteral(.string(value), for: parameterID)
            mode = .parameterList
            selectedRowID = Self.executeRowID
            return (true, effect.refreshSelectorID)
        case .clearParameter(let parameterID):
            let effect = activeStep.setBinding(nil, for: parameterID)
            mode = .parameterList
            selectedRowID = Self.executeRowID
            return (true, effect.refreshSelectorID)
        case .execute:
            return (true, nil)
        case .parameterOption, .saveAsCommand:
            return (false, nil)
        }
    }

    mutating func commitSaveTitle(value: String, fallbackTitle: String) -> DrillInOutcome {
        guard mode == .saveTitle else { return .noop }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolved = trimmed.isEmpty ? fallbackTitle.trimmingCharacters(in: .whitespacesAndNewlines) : trimmed
        guard !resolved.isEmpty else { return .noop }
        return .savePipeline(title: resolved)
    }

    mutating func commitTextParameter(value: String, allowExecute: Bool = true) -> DrillInOutcome {
        guard case .parameterValue(let parameterID, let executeWhenReady) = mode else { return .noop }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            let isOptional = activeParameter?.isOptional ?? true
            if isOptional {
                let effect = activeStep.setBinding(nil, for: parameterID)
                mode = .parameterList
                selectedRowID = Self.executeRowID
                return .updatedValue(refreshSelectorID: effect.refreshSelectorID)
            }
            return .noop
        }
        let effect = activeStep.setLiteral(.string(trimmed), for: parameterID)
        return finishParameterMutation(
            refreshSelectorID: effect.refreshSelectorID,
            executeWhenReady: allowExecute && executeWhenReady
        )
    }

    /// Transitions after a parameter value is committed.
    /// When `refreshSelectorID != nil`, returns `.execute(refreshSelectorID:)` or `.updatedValue(refreshSelectorID:)`
    /// so the caller refreshes dynamic schemas before deciding final execution.
    private mutating func finishParameterMutation(
        refreshSelectorID: String?,
        executeWhenReady: Bool
    ) -> DrillInOutcome {
        if let refreshSelectorID {
            mode = .parameterList
            selectedRowID = Self.executeRowID
            return executeWhenReady
                ? .execute(refreshSelectorID: refreshSelectorID)
                : .updatedValue(refreshSelectorID: refreshSelectorID)
        }
        if executeWhenReady {
            let missing = unboundRequiredSlots
            if missing.isEmpty {
                mode = .parameterList
                selectedRowID = Self.executeRowID
                return .execute(refreshSelectorID: nil)
            }
            if missing.count == 1 {
                activeStepIndex = missing[0].stepIndex
                mode = .parameterValue(parameterID: missing[0].parameter.id, executeWhenReady: true)
                selectedRowID = nil
                return .drilled
            }
            activeStepIndex = missing[0].stepIndex
            mode = .parameterList
            selectedRowID = parameterRowID(stepIndex: missing[0].stepIndex, parameterID: missing[0].parameter.id)
            return .updatedValue(refreshSelectorID: nil)
        }
        mode = .parameterList
        selectedRowID = Self.executeRowID
        return .updatedValue(refreshSelectorID: nil)
    }

    /// Unwinds one level on Left Arrow / `⇧Tab` / Backspace-when-empty / Back button.
    /// Pressing Left Arrow from any `.parameterValue` prompt ALWAYS returns to `.parameterList`
    /// so optional parameters can also be edited before running.
    mutating func drillOut() -> DrillOutOutcome {
        switch mode {
        case .parameterValue(let parameterID, _):
            let rowID = parameterRowID(stepIndex: activeStepIndex, parameterID: parameterID)
            mode = .parameterList
            selectedRowID = rowID
            return .stayedInSession(restoredSelection: rowID)

        case .saveTitle:
            mode = .parameterList
            selectedRowID = Self.saveAsCommandRowID
            return .stayedInSession(restoredSelection: Self.saveAsCommandRowID)

        case .pipeCommandPicker:
            mode = .parameterList
            selectedRowID = Self.executeRowID
            return .stayedInSession(restoredSelection: Self.executeRowID)

        case .parameterList:
            if savedPipelineID == nil && steps.count > 1 && activeStepIndex == steps.count - 1 {
                steps.removeLast()
                activeStepIndex = steps.count - 1
                selectedRowID = Self.executeRowID
                return .stayedInSession(restoredSelection: Self.executeRowID)
            }
            if activeStepIndex > 0 {
                activeStepIndex -= 1
                selectedRowID = Self.executeRowID
                return .stayedInSession(restoredSelection: Self.executeRowID)
            }
            return .exitedSession(parentItemID: parentLauncherItemID)
        }
    }

    /// Attempts to run from `.parameterList`:
    /// - 0 missing required -> ready to execute (`nil`)
    /// - 1 missing required -> jumps straight into `.parameterValue(..., executeWhenReady: true)`
    /// - >1 missing required -> stays in `.parameterList` and selects the first missing parameter
    mutating func prepareForExecution() -> Bool {
        let missing = unboundRequiredSlots
        if missing.isEmpty {
            return true
        }
        if missing.count == 1 {
            activeStepIndex = missing[0].stepIndex
            mode = .parameterValue(parameterID: missing[0].parameter.id, executeWhenReady: true)
            selectedRowID = nil
            return false
        }
        activeStepIndex = missing[0].stepIndex
        mode = .parameterList
        selectedRowID = parameterRowID(stepIndex: missing[0].stepIndex, parameterID: missing[0].parameter.id)
        return false
    }

    // MARK: - Pipeline Conversion

    func toPipelineSteps() -> [CommandPipelineStep] {
        steps.map { $0.toPipelineStep() }
    }

    func makeSavedPipeline(title customTitle: String? = nil) -> CommandPipeline {
        let defaultTitle = steps.map(\.title).joined(separator: " → ")
        let trimmed = customTitle?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedTitle = (trimmed?.isEmpty == false ? trimmed : nil) ?? defaultTitle
        return CommandPipeline(title: resolvedTitle, steps: steps.map { $0.toSavedPipelineStep() })
    }

    // MARK: - Formatting Helpers

    @MainActor
    private func configuredSummaryParts(catalog: ParameterizedCommandCatalog) -> [String] {
        var parts: [String] = []
        for param in activeStep.parameters {
            if let value = activeStep.literalArguments[param.id], value.isBoundValue {
                let display = catalog.displayArgument(
                    for: activeStep.commandID,
                    parameter: param,
                    parameterID: param.id,
                    value: value,
                    boundArguments: activeStep.literalArguments
                )
                parts.append("\(param.placeholder.capitalized): \(display)")
            }
        }
        return parts
    }

    private func parameterIcon(for param: CommandParameter) -> String {
        if param.semanticType == .disposition {
            return "macwindow"
        }
        switch param.kind {
        case .path: return "folder"
        case .text: return "text.cursor"
        case .entity: return "list.bullet"
        }
    }
}
