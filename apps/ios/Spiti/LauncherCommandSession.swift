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

extension CommandParameter {
    /// True when this parameter is edited in the multi-line inline text box rather than the picker list.
    var usesInlineTextEditor: Bool {
        kind == .text && semanticType != .disposition && semanticType != .uri
    }

    /// Sentence-cased display label preserving acronyms such as `URI` (`"path or URI"` -> `"Path or URI"`).
    var displayLabel: String {
        guard let first = placeholder.first else { return placeholder }
        return first.uppercased() + placeholder.dropFirst()
    }
}

/// A single row rendered in the Omnibar command parameter surface.
struct LauncherOptionRow: Identifiable, Equatable, Hashable, Sendable {
    enum Kind: Equatable, Hashable, Sendable {
        case parameterOption(stepIndex: Int, parameter: CommandParameter)
        case saveAsCommand
        case parameterCompletion(parameterID: String, value: String)
        case splitSizeChoice(parameterID: String, direction: SplitDirection, size: SplitPaneSize?)
    }

    let id: String
    let title: String
    let subtitle: String?
    let systemImage: String
    let valueBadge: String?
    let hasChildren: Bool
    let isSelectedValue: Bool
    let isMultiSelectChecked: Bool?
    let pathItem: LauncherItem?
    let kind: Kind

    init(
        id: String,
        title: String,
        subtitle: String?,
        systemImage: String,
        valueBadge: String?,
        hasChildren: Bool,
        isSelectedValue: Bool,
        isMultiSelectChecked: Bool? = nil,
        pathItem: LauncherItem? = nil,
        kind: Kind
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.systemImage = systemImage
        self.valueBadge = valueBadge
        self.hasChildren = hasChildren
        self.isSelectedValue = isSelectedValue
        self.isMultiSelectChecked = isMultiSelectChecked
        self.pathItem = pathItem
        self.kind = kind
    }
}

/// Unified Omnibar command-binding state machine covering single-command options (`→`),
/// saved command editing (`→` on `.pipeline(id:)`), missing-required-parameter prompting,
/// inline split-size drill-down inside `Target`, and ad-hoc `|` piping over `[CommandBindingStep]`.
struct LauncherCommandSession: Equatable, Sendable {
    enum Mode: Equatable, Hashable, Sendable {
        /// Viewing the command's parameter list (parameter rows and `Save as Command…`).
        case parameterList
        /// Editing or picking a value for one parameter on `activeStepIndex`.
        /// When `executeWhenReady` is true, committing a value executes immediately once all
        /// required parameters are satisfied; pressing Left Arrow unwinds to `.parameterList`.
        case parameterValue(parameterID: String, executeWhenReady: Bool)
        /// Drilling inline into width/height presets or custom size for a split variant inside `Target`.
        case dispositionSplitSize(parameterID: String, direction: SplitDirection, executeWhenReady: Bool)
        /// Choosing the next downstream command after pressing `|`.
        case pipeCommandPicker
        /// Naming the command to save via `Save as Command…`.
        case saveTitle

        var activeParameterID: String? {
            switch self {
            case .parameterValue(let id, _), .dispositionSplitSize(let id, _, _):
                return id
            case .parameterList, .pipeCommandPicker, .saveTitle:
                return nil
            }
        }
    }

    enum RowActivation: Equatable, Sendable {
        /// Return key: selects/commits picker choices (or toggled multi-select set) or opens parameter rows.
        case select
        /// Space key or tapping a row in an `allowsMultiple` picker: toggles inclusion without committing.
        case toggle
        /// Right Arrow, Tab, or clicking a trailing chevron: drills deeper into drillable rows (including split variants).
        case drillIn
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

    static let saveAsCommandRowID = "option.save-as-command"

    var steps: [CommandBindingStep]
    var activeStepIndex: Int
    var mode: Mode
    var selectedRowID: String?
    var stagedMultiSelection: [String] = []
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
        if case .parameterValue(let parameterID, _) = mode, steps.indices.contains(clamped) {
            self.stagedMultiSelection = Self.initialMultiSelection(parameterID: parameterID, in: steps[clamped])
        }
        if let selectedRowID {
            self.selectedRowID = selectedRowID
        } else {
            switch mode {
            case .parameterList:
                self.selectedRowID = Self.initialParameterListSelection(
                    steps: steps,
                    activeStepIndex: clamped,
                    canSaveAsCommand: canSaveAsCommand
                )
            case .parameterValue(let parameterID, _):
                self.selectedRowID = steps.indices.contains(clamped)
                    ? Self.initialSelectionForParameterValue(parameterID: parameterID, in: steps[clamped])
                    : nil
            case .dispositionSplitSize(let parameterID, let direction, _):
                self.selectedRowID = steps.indices.contains(clamped)
                    ? Self.initialSelectionForSplitSize(parameterID: parameterID, direction: direction, in: steps[clamped])
                    : nil
            case .pipeCommandPicker, .saveTitle:
                self.selectedRowID = nil
            }
        }
    }

    /// Single-step convenience initializer.
    init(
        commandID: String,
        title: String,
        systemImage: String = "command",
        footerVerb: String? = nil,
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
            session.enterParameterValue(parameterID: missing[0].parameter.id, executeWhenReady: true)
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
    var primaryActionTitle: String {
        let trimmed = footerVerb.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "Run" }
        return trimmed.prefix(1).uppercased() + trimmed.dropFirst()
    }
    var baseParameters: [CommandParameter] { activeStep.baseParameters }
    var resolvedSchema: ResolvedParameterSchema { activeStep.resolvedSchema }
    var parameters: [CommandParameter] { activeStep.parameters }
    var boundArguments: [String: CommandValue] { activeStep.literalArguments }
    var contextLogicalPath: String? { snapshot?.logicalPath }
    var isPickingNextPipeCommand: Bool { mode == .pipeCommandPicker }
    var isEditingSaveTitle: Bool { mode == .saveTitle }

    var activeParameter: CommandParameter? {
        guard let id = mode.activeParameterID else { return nil }
        return activeStep.resolvedSchema.parameter(id: id)
    }

    var isEditingTextParameter: Bool {
        guard case .parameterValue = mode, let param = activeParameter else { return false }
        return param.usesInlineTextEditor
    }

    var isEditingMultiSelectParameter: Bool {
        guard case .parameterValue = mode, let param = activeParameter else { return false }
        return param.supportsMultipleSelection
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

    static func parameterRowID(stepCount: Int, stepIndex: Int, parameterID: String) -> String {
        stepCount == 1 ? "option.param.\(parameterID)" : "option.param.\(stepIndex).\(parameterID)"
    }

    static func choiceRowID(parameterID: String, value: String) -> String {
        "param.choice.\(parameterID).\(value)"
    }

    func parameterRowID(stepIndex: Int, parameterID: String) -> String {
        Self.parameterRowID(stepCount: steps.count, stepIndex: stepIndex, parameterID: parameterID)
    }

    private static func initialParameterListSelection(
        steps: [CommandBindingStep],
        activeStepIndex: Int,
        canSaveAsCommand: Bool
    ) -> String? {
        for (index, step) in steps.enumerated() {
            if let missing = step.unboundRequiredParameters.first {
                return parameterRowID(stepCount: steps.count, stepIndex: index, parameterID: missing.id)
            }
        }
        if steps.indices.contains(activeStepIndex), let firstParam = steps[activeStepIndex].parameters.first {
            return parameterRowID(stepCount: steps.count, stepIndex: activeStepIndex, parameterID: firstParam.id)
        }
        for (index, step) in steps.enumerated() {
            if let firstParam = step.parameters.first {
                return parameterRowID(stepCount: steps.count, stepIndex: index, parameterID: firstParam.id)
            }
        }
        return canSaveAsCommand ? saveAsCommandRowID : nil
    }

    func defaultParameterListSelection() -> String? {
        Self.initialParameterListSelection(
            steps: steps,
            activeStepIndex: activeStepIndex,
            canSaveAsCommand: canSaveAsCommand
        )
    }

    static func initialSelectionForParameterValue(
        parameterID: String,
        in step: CommandBindingStep
    ) -> String? {
        guard let param = step.resolvedSchema.parameter(id: parameterID) else { return nil }
        let rawValue = step.literalArguments[parameterID]?.stringValue ?? param.defaultValue?.stringValue
        guard let rawValue, !rawValue.isEmpty else { return nil }
        if param.semanticType == .disposition,
           let disposition = Disposition(wireValue: rawValue) {
            return choiceRowID(parameterID: parameterID, value: disposition.kind.wireValue)
        }
        return choiceRowID(parameterID: parameterID, value: rawValue)
    }

    func initialSelectionForParameterValue(parameterID: String) -> String? {
        Self.initialSelectionForParameterValue(parameterID: parameterID, in: activeStep)
    }

    static func initialSelectionForSplitSize(
        parameterID: String,
        direction: SplitDirection,
        in step: CommandBindingStep
    ) -> String {
        let currentDisposition = Disposition(wireValue: step.literalArguments[parameterID]?.stringValue)
        if currentDisposition?.splitDirection == direction, let size = currentDisposition?.splitSize {
            return "param.splitsize.\(parameterID).\(direction.rawValue).\(size.wireValue)"
        }
        return "param.splitsize.\(parameterID).\(direction.rawValue).default"
    }

    func initialSelectionForSplitSize(parameterID: String, direction: SplitDirection) -> String {
        Self.initialSelectionForSplitSize(parameterID: parameterID, direction: direction, in: activeStep)
    }

    static func initialMultiSelection(parameterID: String, in step: CommandBindingStep) -> [String] {
        guard step.resolvedSchema.parameter(id: parameterID)?.supportsMultipleSelection == true else { return [] }
        return step.literalArguments[parameterID]?.stringArrayValues ?? []
    }

    private mutating func enterParameterValue(parameterID: String, executeWhenReady: Bool) {
        mode = .parameterValue(parameterID: parameterID, executeWhenReady: executeWhenReady)
        stagedMultiSelection = Self.initialMultiSelection(parameterID: parameterID, in: activeStep)
        selectedRowID = initialSelectionForParameterValue(parameterID: parameterID)
    }

    mutating func focusParameter(stepIndex: Int, parameterID: String) {
        activeStepIndex = min(max(0, stepIndex), max(0, steps.count - 1))
        enterParameterValue(parameterID: parameterID, executeWhenReady: false)
    }

    /// All upstream output fields emitted by steps strictly before `stepIndex`.
    func upstreamFields(before stepIndex: Int) -> [PipelineUpstreamField] {
        PipelineUpstreamField.preceding(stepIndex, stepCount: steps.count) { index in
            (steps[index].title, steps[index].outputFields)
        }
    }

    @MainActor
    func stepPreview(
        at stepIndex: Int,
        catalog: ParameterizedCommandCatalog,
        liveTargets: LauncherLiveTargetsSnapshot? = nil,
        includeUnboundRequiredPlaceholders: Bool = true
    ) -> CommandPreview {
        let step = steps[stepIndex]
        return catalog.commandPreview(
            canonicalCommandID: step.commandID,
            fallbackTitle: step.title,
            parameterSummary: step.parameterSummary,
            parameters: step.parameters,
            arguments: step.arguments,
            upstreamFields: steps.count > 1 ? upstreamFields(before: stepIndex) : [],
            includeUnboundRequiredPlaceholders: includeUnboundRequiredPlaceholders,
            includePluginPrefix: false,
            liveTargets: liveTargets
        )
    }

    @MainActor
    func resolvedTitle(
        catalog: ParameterizedCommandCatalog,
        liveTargets: LauncherLiveTargetsSnapshot? = nil
    ) -> String {
        if let savedPipelineTitle, !savedPipelineTitle.isEmpty {
            return savedPipelineTitle
        }
        if steps.count > 1 {
            return steps.indices.map { index in
                stepPreview(
                    at: index,
                    catalog: catalog,
                    liveTargets: liveTargets,
                    includeUnboundRequiredPlaceholders: false
                ).plainText
            }.joined(separator: " | ")
        }
        guard !activeStep.baseParameters.isEmpty else { return activeStep.title }
        let formatted = stepPreview(
            at: activeStepIndex,
            catalog: catalog,
            liveTargets: liveTargets,
            includeUnboundRequiredPlaceholders: false
        ).plainText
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
            enterParameterValue(parameterID: missing[0].id, executeWhenReady: false)
        } else {
            mode = .parameterList
            selectedRowID = missing.first.map { parameterRowID(stepIndex: activeStepIndex, parameterID: $0.id) }
                ?? defaultParameterListSelection()
        }
    }

    // MARK: - Option Rows & Navigation

    @MainActor
    func rows(
        query: String,
        catalog: ParameterizedCommandCatalog,
        completions: [PluginCommandCompletion],
        liveTargets: LauncherLiveTargetsSnapshot = .empty,
        scopePath: CanonicalLogicalPath? = nil,
        activeFolder: String? = nil
    ) -> [LauncherOptionRow] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch mode {
        case .parameterList:
            var list: [LauncherOptionRow] = []

            let stepIndices = steps.count == 1 ? [activeStepIndex] : Array(steps.indices)
            for stepIdx in stepIndices {
                let step = steps[stepIdx]
                let upstream = steps.count > 1 ? upstreamFields(before: stepIdx) : []
                for param in step.parameters {
                    let label = steps.count == 1
                        ? param.displayLabel
                        : "Step \(stepIdx + 1): \(param.displayLabel)"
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
                                boundArguments: step.literalArguments,
                                liveTargets: liveTargets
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
                            boundArguments: step.literalArguments,
                            liveTargets: liveTargets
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
            if param.usesInlineTextEditor {
                return []
            }
            let isDisposition = param.semanticType == .disposition
            let effectiveScope = contextLogicalPath.map { CanonicalLogicalPath($0) } ?? scopePath
            let resolvedOptions = catalog.pickerOptions(
                forCommandID: activeStep.commandID,
                parameter: param,
                query: query,
                scopePath: effectiveScope,
                activeFolder: activeFolder,
                liveTargets: liveTargets,
                asyncCompletions: completions
            )

            let isMultiSelect = param.supportsMultipleSelection
            let stagedSet = isMultiSelect ? Set(stagedMultiSelection) : []
            let currentRaw = activeStep.literalArguments[paramID]?.stringValue ?? param.defaultValue?.stringValue
            let currentDisposition = isDisposition ? Disposition(wireValue: currentRaw) : nil
            var list: [LauncherOptionRow] = []
            list.reserveCapacity(resolvedOptions.count)
            for option in resolvedOptions {
                let item = option.completion
                let splitDirection: SplitDirection? = isDisposition
                    ? DispositionKind(wireValue: item.id)?.splitDirection
                    : nil
                let matchesCurrentSplit = splitDirection != nil && currentDisposition?.splitDirection == splitDirection
                let isSelected = isMultiSelect ? stagedSet.contains(item.id) : (matchesCurrentSplit || currentRaw == item.id)
                let badge: String? = {
                    if matchesCurrentSplit, let size = currentDisposition?.splitSize {
                        return size.shortLabel
                    }
                    return item.badge
                }()
                list.append(LauncherOptionRow(
                    id: Self.choiceRowID(parameterID: paramID, value: item.id),
                    title: item.title,
                    subtitle: item.subtitle,
                    systemImage: item.systemImage ?? parameterIcon(for: param),
                    valueBadge: badge,
                    hasChildren: splitDirection != nil,
                    isSelectedValue: isSelected,
                    isMultiSelectChecked: isMultiSelect ? stagedSet.contains(item.id) : nil,
                    pathItem: option.pathItem,
                    kind: .parameterCompletion(parameterID: paramID, value: item.id)
                ))
            }
            return list

        case .dispositionSplitSize(let paramID, let direction, _):
            let currentDisposition = Disposition(wireValue: activeStep.literalArguments[paramID]?.stringValue)
            let isSameDirection = currentDisposition?.splitDirection == direction
            let currentSize = isSameDirection ? currentDisposition?.splitSize : nil
            let axisNoun = direction.splitAxis == .vertical ? "width" : "height"
            var list: [LauncherOptionRow] = []

            if q.isEmpty || "default".contains(q) {
                list.append(LauncherOptionRow(
                    id: "param.splitsize.\(paramID).\(direction.rawValue).default",
                    title: "Default",
                    subtitle: "Default \(axisNoun)",
                    systemImage: direction.dispositionKind.defaultSystemImage,
                    valueBadge: nil,
                    hasChildren: false,
                    isSelectedValue: isSameDirection && currentSize == nil,
                    kind: .splitSizeChoice(parameterID: paramID, direction: direction, size: nil)
                ))
            }

            let sizeItems = ParameterTypeRegistry.shared.splitSizeCompletions(query: query)
            for item in sizeItems {
                guard let parsed = SplitPaneSize.parse(item.id) else { continue }
                list.append(LauncherOptionRow(
                    id: "param.splitsize.\(paramID).\(direction.rawValue).\(item.id)",
                    title: item.title,
                    subtitle: item.subtitle,
                    systemImage: direction.dispositionKind.defaultSystemImage,
                    valueBadge: nil,
                    hasChildren: false,
                    isSelectedValue: currentSize == parsed,
                    kind: .splitSizeChoice(parameterID: paramID, direction: direction, size: parsed)
                ))
            }
            return list
        }
    }

    mutating func activate(row: LauncherOptionRow, via activation: RowActivation) -> DrillInOutcome {
        switch row.kind {
        case .parameterOption(let stepIndex, let param):
            activeStepIndex = stepIndex
            enterParameterValue(parameterID: param.id, executeWhenReady: false)
            return .drilled

        case .saveAsCommand:
            mode = .saveTitle
            stagedMultiSelection.removeAll()
            selectedRowID = nil
            return .drilled

        case .parameterCompletion(let parameterID, let value):
            let shouldAutoExec: Bool
            if case .parameterValue(_, let exec) = mode {
                shouldAutoExec = exec
            } else {
                shouldAutoExec = false
            }
            if activeStep.resolvedSchema.parameter(id: parameterID)?.supportsMultipleSelection == true {
                if activation == .toggle {
                    if let existingIndex = stagedMultiSelection.firstIndex(of: value) {
                        stagedMultiSelection.remove(at: existingIndex)
                    } else {
                        stagedMultiSelection.append(value)
                    }
                    selectedRowID = row.id
                    return .noop
                }
                let committed = stagedMultiSelection.isEmpty ? [value] : stagedMultiSelection
                let effect = activeStep.setLiteral(.array(committed.map(CommandValue.string)), for: parameterID)
                stagedMultiSelection.removeAll()
                return finishParameterMutation(
                    parameterID: parameterID,
                    refreshSelectorID: effect.refreshSelectorID,
                    executeWhenReady: shouldAutoExec
                )
            }
            if activation == .drillIn,
               activeStep.resolvedSchema.parameter(id: parameterID)?.semanticType == .disposition,
               let direction = DispositionKind(wireValue: value)?.splitDirection {
                mode = .dispositionSplitSize(
                    parameterID: parameterID,
                    direction: direction,
                    executeWhenReady: shouldAutoExec
                )
                selectedRowID = initialSelectionForSplitSize(parameterID: parameterID, direction: direction)
                return .drilled
            }
            let effect = activeStep.setLiteral(.string(value), for: parameterID)
            return finishParameterMutation(
                parameterID: parameterID,
                refreshSelectorID: effect.refreshSelectorID,
                executeWhenReady: shouldAutoExec
            )

        case .splitSizeChoice(let parameterID, let direction, let size):
            let shouldAutoExec: Bool
            if case .dispositionSplitSize(_, _, let exec) = mode {
                shouldAutoExec = exec
            } else {
                shouldAutoExec = false
            }
            let disposition = Disposition.split(direction, size)
            let effect = activeStep.setLiteral(.string(disposition.wireValue), for: parameterID)
            return finishParameterMutation(
                parameterID: parameterID,
                refreshSelectorID: effect.refreshSelectorID,
                executeWhenReady: shouldAutoExec
            )
        }
    }

    /// Commits `stagedMultiSelection` when inside an `allowsMultiple` picker (e.g. pressing Return
    /// when a filter matches 0 rows or clicking the submit button).
    mutating func commitStagedMultiSelection(forceExecute: Bool = false) -> DrillInOutcome {
        guard case .parameterValue(let parameterID, let executeWhenReady) = mode,
              activeStep.resolvedSchema.parameter(id: parameterID)?.supportsMultipleSelection == true,
              !stagedMultiSelection.isEmpty else {
            return .noop
        }
        let effect = activeStep.setLiteral(.array(stagedMultiSelection.map(CommandValue.string)), for: parameterID)
        stagedMultiSelection.removeAll()
        return finishParameterMutation(
            parameterID: parameterID,
            refreshSelectorID: effect.refreshSelectorID,
            executeWhenReady: forceExecute || executeWhenReady
        )
    }

    /// Applies the highlighted picker row and immediately requests execution (used by `⌘↩`).
    mutating func applyAndExecute(row: LauncherOptionRow) -> (shouldExecute: Bool, refreshSelectorID: String?) {
        switch row.kind {
        case .parameterCompletion(let parameterID, let value):
            let literal: CommandValue = activeStep.resolvedSchema.parameter(id: parameterID)?.supportsMultipleSelection == true
                ? .array((stagedMultiSelection.isEmpty ? [value] : stagedMultiSelection).map(CommandValue.string))
                : .string(value)
            let effect = activeStep.setLiteral(literal, for: parameterID)
            stagedMultiSelection.removeAll()
            mode = .parameterList
            selectedRowID = parameterRowID(stepIndex: activeStepIndex, parameterID: parameterID)
            return (true, effect.refreshSelectorID)
        case .splitSizeChoice(let parameterID, let direction, let size):
            let disposition = Disposition.split(direction, size)
            let effect = activeStep.setLiteral(.string(disposition.wireValue), for: parameterID)
            mode = .parameterList
            selectedRowID = parameterRowID(stepIndex: activeStepIndex, parameterID: parameterID)
            return (true, effect.refreshSelectorID)
        case .parameterOption, .saveAsCommand:
            return (true, nil)
        }
    }

    mutating func commitSaveTitle(value: String, fallbackTitle: String) -> DrillInOutcome {
        guard mode == .saveTitle else { return .noop }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolved = trimmed.isEmpty ? fallbackTitle.trimmingCharacters(in: .whitespacesAndNewlines) : trimmed
        guard !resolved.isEmpty else { return .noop }
        return .savePipeline(title: resolved)
    }

    mutating func commitTextParameter(
        value: String,
        allowExecute: Bool = true,
        forceExecute: Bool = false
    ) -> DrillInOutcome {
        guard case .parameterValue(let parameterID, let executeWhenReady) = mode else { return .noop }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            let isOptional = activeParameter?.isOptional ?? true
            if isOptional {
                let effect = activeStep.setBinding(nil, for: parameterID)
                return finishParameterMutation(
                    parameterID: parameterID,
                    refreshSelectorID: effect.refreshSelectorID,
                    executeWhenReady: forceExecute
                )
            }
            return .noop
        }
        let effect = activeStep.setLiteral(.string(trimmed), for: parameterID)
        return finishParameterMutation(
            parameterID: parameterID,
            refreshSelectorID: effect.refreshSelectorID,
            executeWhenReady: forceExecute || (allowExecute && executeWhenReady)
        )
    }

    /// Transitions after a parameter value is committed.
    /// When `refreshSelectorID != nil`, returns `.execute(refreshSelectorID:)` or `.updatedValue(refreshSelectorID:)`
    /// so the caller refreshes dynamic schemas before deciding final execution.
    private mutating func finishParameterMutation(
        parameterID: String,
        refreshSelectorID: String?,
        executeWhenReady: Bool
    ) -> DrillInOutcome {
        let nextSelection = unboundRequiredSlots.first.map {
            parameterRowID(stepIndex: $0.stepIndex, parameterID: $0.parameter.id)
        } ?? parameterRowID(stepIndex: activeStepIndex, parameterID: parameterID)

        if let refreshSelectorID {
            mode = .parameterList
            selectedRowID = nextSelection
            return executeWhenReady
                ? .execute(refreshSelectorID: refreshSelectorID)
                : .updatedValue(refreshSelectorID: refreshSelectorID)
        }
        if executeWhenReady {
            let missing = unboundRequiredSlots
            if missing.isEmpty {
                mode = .parameterList
                selectedRowID = nextSelection
                return .execute(refreshSelectorID: nil)
            }
            if missing.count == 1 {
                activeStepIndex = missing[0].stepIndex
                enterParameterValue(parameterID: missing[0].parameter.id, executeWhenReady: true)
                return .drilled
            }
            activeStepIndex = missing[0].stepIndex
            mode = .parameterList
            selectedRowID = parameterRowID(stepIndex: missing[0].stepIndex, parameterID: missing[0].parameter.id)
            return .updatedValue(refreshSelectorID: nil)
        }
        mode = .parameterList
        selectedRowID = nextSelection
        return .updatedValue(refreshSelectorID: nil)
    }

    /// Unwinds one level on Left Arrow / `⇧Tab` / Backspace-when-empty / Esc / Back button,
    /// restoring the exact parent row selection at every tier.
    mutating func drillOut() -> DrillOutOutcome {
        switch mode {
        case .dispositionSplitSize(let parameterID, let direction, let executeWhenReady):
            let restored = Self.choiceRowID(parameterID: parameterID, value: direction.dispositionKind.wireValue)
            mode = .parameterValue(parameterID: parameterID, executeWhenReady: executeWhenReady)
            selectedRowID = restored
            return .stayedInSession(restoredSelection: restored)

        case .parameterValue(let parameterID, _):
            let rowID = parameterRowID(stepIndex: activeStepIndex, parameterID: parameterID)
            stagedMultiSelection.removeAll()
            mode = .parameterList
            selectedRowID = rowID
            return .stayedInSession(restoredSelection: rowID)

        case .saveTitle:
            mode = .parameterList
            selectedRowID = Self.saveAsCommandRowID
            return .stayedInSession(restoredSelection: Self.saveAsCommandRowID)

        case .pipeCommandPicker:
            mode = .parameterList
            let restored = defaultParameterListSelection()
            selectedRowID = restored
            return .stayedInSession(restoredSelection: restored)

        case .parameterList:
            if savedPipelineID == nil && steps.count > 1 && activeStepIndex == steps.count - 1 {
                steps.removeLast()
                activeStepIndex = steps.count - 1
                let restored = defaultParameterListSelection()
                selectedRowID = restored
                return .stayedInSession(restoredSelection: restored)
            }
            if activeStepIndex > 0 {
                activeStepIndex -= 1
                let restored = defaultParameterListSelection()
                selectedRowID = restored
                return .stayedInSession(restoredSelection: restored)
            }
            return .exitedSession(parentItemID: parentLauncherItemID)
        }
    }

    /// Attempts to run from `.parameterList`:
    /// - 0 missing required -> ready to execute (`true`)
    /// - 1 missing required -> jumps straight into `.parameterValue(..., executeWhenReady: true)`
    /// - >1 missing required -> stays in `.parameterList` and selects the first missing parameter
    mutating func prepareForExecution() -> Bool {
        let missing = unboundRequiredSlots
        if missing.isEmpty {
            return true
        }
        if missing.count == 1 {
            activeStepIndex = missing[0].stepIndex
            enterParameterValue(parameterID: missing[0].parameter.id, executeWhenReady: true)
            return false
        }
        activeStepIndex = missing[0].stepIndex
        mode = .parameterList
        selectedRowID = parameterRowID(stepIndex: missing[0].stepIndex, parameterID: missing[0].parameter.id)
        return false
    }

    /// Updates `workspace.open-uri` base parameters after its URI changes and prunes any bound
    /// literal `disposition` rejected by the updated URI's capabilities.
    mutating func syncOpenURICapabilities(parameters updatedParameters: [CommandParameter]) {
        guard activeStep.commandID == CommandID.openURI else { return }
        activeStep.baseParameters = updatedParameters
        guard let capabilities = OpenTargetCapabilities(from: updatedParameters),
              case .literal(let value) = activeStep.arguments[CommandParameterID.disposition] else {
            return
        }
        let isSupported: Bool
        if let disposition = Disposition(wireValue: value.stringValue) {
            isSupported = capabilities.supports(disposition.kind)
        } else if LiveTargetHandle(value.stringValue) != nil {
            isSupported = capabilities.supports(.currentPane)
        } else {
            isSupported = false
        }
        if !isSupported {
            activeStep.setBinding(nil, for: CommandParameterID.disposition)
        }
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

    private func parameterIcon(for param: CommandParameter) -> String {
        if param.semanticType == .disposition {
            return "macwindow"
        }
        if param.semanticType == .uri {
            return "globe"
        }
        switch param.kind {
        case .path: return "doc.text"
        case .text: return "text.cursor"
        case .entity: return "list.bullet"
        }
    }
}
