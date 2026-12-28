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

/// Active navigation tier inside a command's Transient-style options surface.
/// Uniform 3-tier model: `.disposition` and `.splitSize` are ordinary `.parameter(id)` tiers.
enum LauncherCommandOptionsTier: Equatable, Hashable, Sendable {
    case root
    case parameter(String)
    case saveTitle

    var breadcrumbTitle: String? {
        switch self {
        case .root: return nil
        case .parameter(let id): return id.capitalized
        case .saveTitle: return "Save as Command"
        }
    }
}

/// A single row rendered in the command options surface (5 generic row kinds).
struct LauncherOptionRow: Identifiable, Equatable, Hashable, Sendable {
    enum Kind: Equatable, Hashable, Sendable {
        case execute
        case parameterOption(CommandParameter)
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

/// Pure value-type state machine for Transient-style command option configuration and nested drill-down.
struct LauncherCommandOptionsSession: Equatable, Sendable {
    enum DrillInOutcome: Equatable, Sendable {
        case drilled
        case updatedValue
        case execute
        case savePipeline(title: String)
        case noop
    }

    enum DrillOutOutcome: Equatable, Sendable {
        case poppedTier(restoredSelection: String?)
        case exitedSession(parentItemID: LauncherItem.ID?)
    }

    static let executeRowID = "option.execute"
    static let saveAsCommandRowID = "option.save-as-command"

    let commandID: String
    let title: String
    let systemImage: String
    let footerVerb: String
    let baseTarget: CommandTarget
    let baseParameters: [CommandParameter]
    var pluginDynamicGroups: [DynamicParameterGroup]
    var boundArguments: [String: CommandValue]
    var askParameters: Set<String>
    var executeAfterNextPick: Bool
    var tierStack: [LauncherCommandOptionsTier]
    var selectionStack: [String]
    var selectedRowID: String?
    let parentLauncherItemID: LauncherItem.ID?
    let textParameterID: String?
    let createPath: String?
    let canSaveAsCommand: Bool

    init(
        commandID: String,
        title: String,
        systemImage: String,
        footerVerb: String,
        baseTarget: CommandTarget,
        parameters: [CommandParameter],
        pluginDynamicGroups: [DynamicParameterGroup] = [],
        boundArguments: [String: CommandValue] = [:],
        parentLauncherItemID: LauncherItem.ID? = nil,
        textParameterID: String? = nil,
        createPath: String? = nil,
        canSaveAsCommand: Bool = false
    ) {
        self.commandID = commandID
        self.title = title
        self.systemImage = systemImage
        self.footerVerb = footerVerb
        self.baseTarget = baseTarget
        self.baseParameters = parameters
        self.pluginDynamicGroups = pluginDynamicGroups
        self.boundArguments = boundArguments
        self.askParameters = []
        self.executeAfterNextPick = false
        self.tierStack = [.root]
        self.selectionStack = []
        self.selectedRowID = Self.executeRowID
        self.parentLauncherItemID = parentLauncherItemID
        self.textParameterID = textParameterID
        self.createPath = createPath
        self.canSaveAsCommand = canSaveAsCommand
    }

    var resolvedSchema: ResolvedParameterSchema {
        ParameterTypeRegistry.shared.resolveSchema(
            base: baseParameters,
            boundArguments: boundArguments,
            pluginDynamic: pluginDynamicGroups
        )
    }

    var parameters: [CommandParameter] {
        resolvedSchema.parameters
    }

    var currentTier: LauncherCommandOptionsTier {
        tierStack.last ?? .root
    }

    var activeParameter: CommandParameter? {
        guard case .parameter(let id) = currentTier else { return nil }
        return resolvedSchema.parameter(id: id)
    }

    var isEditingTextParameter: Bool {
        activeParameter?.kind == .text && activeParameter?.semanticType != .splitSize
    }

    var isEditingSaveTitle: Bool {
        currentTier == .saveTitle
    }

    var isEditingTextInput: Bool {
        isEditingTextParameter || isEditingSaveTitle
    }

    /// True if a command has any parameters configurable in the options surface.
    static func supportsOptions(parameters: [CommandParameter]) -> Bool {
        !parameters.isEmpty
    }

    /// Builds a uniform `CommandPipeline` preserving all bound arguments (including `disposition` and `split-size`)
    /// and explicit `.ask` / unbound required parameters.
    func makeSavedPipeline(title customTitle: String) -> CommandPipeline {
        var stepArgs: [String: CommandStepArgument] = [:]
        for param in parameters {
            if let value = boundArguments[param.id], value.isBoundValue {
                stepArgs[param.id] = .literal(value)
            } else if askParameters.contains(param.id) || !param.isOptional {
                stepArgs[param.id] = .ask
            }
        }
        let step = CommandPipelineStep(
            commandID: commandID,
            arguments: stepArgs
        )
        return CommandPipeline(title: customTitle, steps: [step])
    }

    var firstAskParameterID: String? {
        parameters.first(where: { askParameters.contains($0.id) })?.id
    }

    @MainActor
    func resolvedTitle(catalog: ParameterizedCommandCatalog) -> String {
        guard !baseParameters.isEmpty else { return title }
        let formatted = catalog.formattedTitle(
            canonicalCommandID: commandID,
            boundArguments: boundArguments,
            includePluginPrefix: false
        )
        return formatted.isEmpty ? title : formatted
    }

    var typedTitleArgument: String? {
        guard let textParameterID else { return nil }
        return boundArguments[textParameterID]?.nonEmptyTrimmedString
    }

    @MainActor
    func rows(
        query: String,
        catalog: ParameterizedCommandCatalog,
        completions: [PluginCommandCompletion]
    ) -> [LauncherOptionRow] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let liveTitle = resolvedTitle(catalog: catalog)
        switch currentTier {
        case .root:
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
            for param in parameters {
                let label = param.placeholder.capitalized
                let badge: String
                let subtitle: String
                if let value = boundArguments[param.id], value.isBoundValue {
                    badge = catalog.displayArgument(
                        for: commandID,
                        parameter: param,
                        parameterID: param.id,
                        value: value,
                        boundArguments: boundArguments
                    )
                    subtitle = param.isOptional ? "Optional" : "Required"
                } else if askParameters.contains(param.id) {
                    badge = "Ask on run"
                    subtitle = "Will prompt when triggered"
                } else if let defaultVal = param.defaultValue {
                    badge = catalog.displayArgument(
                        for: commandID,
                        parameter: param,
                        parameterID: param.id,
                        value: defaultVal,
                        boundArguments: boundArguments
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
                        id: "option.param.\(param.id)",
                        title: label,
                        subtitle: subtitle,
                        systemImage: parameterIcon(for: param),
                        valueBadge: badge,
                        hasChildren: true,
                        isSelectedValue: false,
                        kind: .parameterOption(param)
                    ))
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

        case .saveTitle:
            return []

        case .parameter(let paramID):
            guard let param = resolvedSchema.parameter(id: paramID) else { return [] }
            let isTypeOwned = ParameterTypeRegistry.shared.provider(for: param.semanticType) != nil
            if param.kind == .text && !isTypeOwned {
                return []
            }
            var list: [LauncherOptionRow] = []
            let effectiveCompletions: [PluginCommandCompletion]
            if let typeCompletions = ParameterTypeRegistry.shared.completions(
                for: param,
                query: query
            ) {
                effectiveCompletions = typeCompletions
            } else {
                effectiveCompletions = completions
            }

            let isBound = boundArguments[paramID] != nil
            if !isTypeOwned,
               (isBound || !askParameters.contains(paramID)),
               q.isEmpty || "ask".contains(q) || "default".contains(q) || "clear".contains(q) {
                list.append(LauncherOptionRow(
                    id: "param.clear.\(paramID)",
                    title: isBound ? "Ask on run (Clear)" : "Ask on run",
                    subtitle: "Prompt for \(param.placeholder) when triggered",
                    systemImage: "questionmark.circle",
                    valueBadge: nil,
                    hasChildren: false,
                    isSelectedValue: askParameters.contains(paramID),
                    kind: .clearParameter(parameterID: paramID)
                ))
            } else if isTypeOwned && isBound && param.isOptional,
                      q.isEmpty || "default".contains(q) || "clear".contains(q) {
                list.append(LauncherOptionRow(
                    id: "param.clear.\(paramID)",
                    title: "Default",
                    subtitle: "Reset \(param.placeholder.lowercased()) to default",
                    systemImage: "arrow.counterclockwise",
                    valueBadge: nil,
                    hasChildren: false,
                    isSelectedValue: false,
                    kind: .clearParameter(parameterID: paramID)
                ))
            }

            let currentRaw = boundArguments[paramID]?.stringValue ?? param.defaultValue?.stringValue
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
            return allowExecute ? .execute : .noop
        case .parameterOption(let param):
            selectionStack.append(row.id)
            tierStack.append(.parameter(param.id))
            selectedRowID = nil
            return .drilled
        case .saveAsCommand:
            selectionStack.append(row.id)
            tierStack.append(.saveTitle)
            selectedRowID = nil
            return .drilled
        case .parameterCompletion(let parameterID, let value):
            mutateBinding(parameterID: parameterID, value: .string(value))
            askParameters.remove(parameterID)
            let shouldAutoExec = executeAfterNextPick
            if shouldAutoExec, let nextAsk = firstAskParameterID {
                tierStack = [.root, .parameter(nextAsk)]
                selectionStack = ["option.param.\(nextAsk)"]
                selectedRowID = nil
                return .drilled
            }
            executeAfterNextPick = false
            tierStack = [.root]
            selectionStack.removeAll()
            selectedRowID = Self.executeRowID
            return shouldAutoExec ? .execute : .updatedValue
        case .clearParameter(let parameterID):
            mutateBinding(parameterID: parameterID, value: nil)
            if let param = resolvedSchema.parameter(id: parameterID),
               ParameterTypeRegistry.shared.provider(for: param.semanticType) == nil {
                askParameters.insert(parameterID)
            } else {
                askParameters.remove(parameterID)
            }
            executeAfterNextPick = false
            tierStack = [.root]
            selectionStack.removeAll()
            selectedRowID = Self.executeRowID
            return .updatedValue
        }
    }

    /// Applies the highlighted picker row and immediately requests execution.
    mutating func applyAndExecute(row: LauncherOptionRow) -> Bool {
        switch row.kind {
        case .parameterCompletion, .clearParameter:
            _ = drillIn(row: row, allowExecute: false)
            return true
        case .execute:
            return true
        case .parameterOption, .saveAsCommand:
            return false
        }
    }

    mutating func commitSaveTitle(value: String, fallbackTitle: String) -> DrillInOutcome {
        guard currentTier == .saveTitle else { return .noop }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolved = trimmed.isEmpty ? fallbackTitle.trimmingCharacters(in: .whitespacesAndNewlines) : trimmed
        guard !resolved.isEmpty else { return .noop }
        return .savePipeline(title: resolved)
    }

    mutating func commitTextParameter(value: String) -> DrillInOutcome {
        guard case .parameter(let parameterID) = currentTier else { return .noop }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            mutateBinding(parameterID: parameterID, value: nil)
            askParameters.insert(parameterID)
            executeAfterNextPick = false
            tierStack = [.root]
            selectionStack.removeAll()
            selectedRowID = Self.executeRowID
            return .updatedValue
        }
        mutateBinding(parameterID: parameterID, value: .string(trimmed))
        askParameters.remove(parameterID)
        let shouldAutoExec = executeAfterNextPick
        if shouldAutoExec, let nextAsk = firstAskParameterID {
            tierStack = [.root, .parameter(nextAsk)]
            selectionStack = ["option.param.\(nextAsk)"]
            selectedRowID = nil
            return .drilled
        }
        executeAfterNextPick = false
        tierStack = [.root]
        selectionStack.removeAll()
        selectedRowID = Self.executeRowID
        return shouldAutoExec ? .execute : .updatedValue
    }

    mutating func drillOut() -> DrillOutOutcome {
        executeAfterNextPick = false
        guard tierStack.count > 1 else {
            return .exitedSession(parentItemID: parentLauncherItemID)
        }
        tierStack.removeLast()
        let restored = selectionStack.popLast()
        selectedRowID = restored
        return .poppedTier(restoredSelection: restored)
    }

    private mutating func mutateBinding(parameterID: String, value: CommandValue?) {
        let previousSchema = resolvedSchema
        var tentative = boundArguments
        if let value, value.isBoundValue {
            tentative[parameterID] = value
        } else {
            tentative.removeValue(forKey: parameterID)
        }
        let nextSchema = ParameterTypeRegistry.shared.resolveSchema(
            base: baseParameters,
            boundArguments: tentative,
            pluginDynamic: pluginDynamicGroups
        )
        boundArguments = ParameterTypeRegistry.shared.mutateBinding(
            bindings: boundArguments,
            set: (value?.isBoundValue == true) ? value : nil,
            for: parameterID,
            previousSchema: previousSchema,
            nextSchema: nextSchema
        )
    }

    @MainActor
    private func configuredSummaryParts(catalog: ParameterizedCommandCatalog) -> [String] {
        var parts: [String] = []
        for param in parameters {
            if let value = boundArguments[param.id], value.isBoundValue {
                let display = catalog.displayArgument(
                    for: commandID,
                    parameter: param,
                    parameterID: param.id,
                    value: value,
                    boundArguments: boundArguments
                )
                parts.append("\(param.placeholder.capitalized): \(display)")
            }
        }
        return parts
    }

    private func parameterIcon(for param: CommandParameter) -> String {
        switch param.semanticType {
        case .disposition: return "macwindow"
        case .splitSize: return "arrow.left.and.right"
        default: break
        }
        switch param.kind {
        case .path: return "folder"
        case .text: return "text.cursor"
        case .entity: return "list.bullet"
        }
    }
}
