import Foundation
import SpitiPluginKit

extension DispositionSupport {
    var defaultDisposition: OpenDisposition? {
        if case .navigable(let defaultValue, _) = self { return defaultValue }
        return nil
    }
}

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
enum LauncherCommandOptionsTier: Equatable, Hashable, Sendable {
    case root
    case target
    case splitSize(SplitAxis)
    case parameter(String)
    case saveTitle

    var breadcrumbTitle: String? {
        switch self {
        case .root: return nil
        case .target: return "Target"
        case .splitSize(let axis): return axis.splitSizeTitle
        case .parameter(let id): return id.capitalized
        case .saveTitle: return "Save as Command"
        }
    }
}

/// A single row rendered in the command options surface.
struct LauncherOptionRow: Identifiable, Equatable, Hashable, Sendable {
    enum Kind: Equatable, Hashable, Sendable {
        case execute
        case targetOption
        case splitSizeOption(SplitAxis)
        case parameterOption(PluginCommandParameter)
        case saveAsCommand
        case dispositionLeaf(OpenDisposition)
        case splitSizeLeaf(SplitPaneSize?)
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

/// Pure flat option projection for `OpenDisposition`.
enum LauncherDispositionOptionTree {
    static func shortLabel(for disposition: OpenDisposition, support: DispositionSupport) -> String {
        disposition.shortLabel(support: support)
    }

    static func rowID(for disposition: OpenDisposition) -> String {
        "disposition.\(disposition.stableID)"
    }

    static func targetRows(
        support: DispositionSupport,
        current: OpenDisposition?,
        query: String
    ) -> [LauncherOptionRow] {
        guard case .navigable(let defaultDisposition, let supported) = support else { return [] }
        let active = current ?? defaultDisposition
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        return OpenDisposition.pickerOrder.compactMap { disposition -> LauncherOptionRow? in
            guard supported.contains(disposition) else { return nil }
            let label = shortLabel(for: disposition, support: support)
            let presentation = disposition.presentation(surface: .launcher, support: support)
            if !q.isEmpty,
               !label.lowercased().contains(q),
               !presentation.actionTitle.lowercased().contains(q) {
                return nil
            }
            let isActive = active.baseDisposition == disposition
            return LauncherOptionRow(
                id: rowID(for: disposition),
                title: label,
                subtitle: disposition == defaultDisposition.baseDisposition ? "Default" : nil,
                systemImage: presentation.systemImage,
                valueBadge: isActive ? active.splitSize?.shortLabel : nil,
                hasChildren: false,
                isSelectedValue: isActive,
                kind: .dispositionLeaf(disposition)
            )
        }
    }

    static func splitSizeRows(
        axis: SplitAxis,
        current: SplitPaneSize?,
        query: String
    ) -> [LauncherOptionRow] {
        let dimension = axis == .vertical ? "Width" : "Height"
        let icon = axis == .vertical ? "arrow.left.and.right" : "arrow.up.and.down"
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var rows: [LauncherOptionRow] = []

        if !q.isEmpty, let custom = SplitPaneSize.parse(q) {
            rows.append(LauncherOptionRow(
                id: "split-size.custom.\(custom.wireValue)",
                title: "Set \(dimension) to \(custom.shortLabel)",
                subtitle: "Custom \(dimension.lowercased())",
                systemImage: icon,
                valueBadge: custom.shortLabel,
                hasChildren: false,
                isSelectedValue: current == custom,
                kind: .splitSizeLeaf(custom)
            ))
        }

        if q.isEmpty || "default".contains(q) || "50%".contains(q) || "clear".contains(q) {
            rows.append(LauncherOptionRow(
                id: "split-size.default",
                title: "Default (50%)",
                subtitle: "Equal split",
                systemImage: icon,
                valueBadge: nil,
                hasChildren: false,
                isSelectedValue: current == nil,
                kind: .splitSizeLeaf(nil)
            ))
        }

        for preset in SplitPaneSize.presets {
            if !q.isEmpty,
               !preset.label.lowercased().contains(q),
               !preset.size.shortLabel.lowercased().contains(q) {
                continue
            }
            rows.append(LauncherOptionRow(
                id: "split-size.\(preset.size.wireValue)",
                title: preset.label,
                subtitle: nil,
                systemImage: icon,
                valueBadge: nil,
                hasChildren: false,
                isSelectedValue: current == preset.size,
                kind: .splitSizeLeaf(preset.size)
            ))
        }

        return rows
    }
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
    static let targetRowID = "option.target"
    static let splitSizeRowID = "option.split-size"
    static let saveAsCommandRowID = "option.save-as-command"

    let commandID: String
    let title: String
    let systemImage: String
    let footerVerb: String
    let baseTarget: CommandTarget
    let parameters: [PluginCommandParameter]
    var boundArguments: [String: CommandValue]
    var askParameters: Set<String>
    var executeAfterNextPick: Bool
    let dispositionSupport: DispositionSupport
    var selectedDisposition: OpenDisposition?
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
        parameters: [PluginCommandParameter],
        boundArguments: [String: CommandValue] = [:],
        dispositionSupport: DispositionSupport,
        initialDisposition: OpenDisposition? = nil,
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
        self.parameters = parameters
        self.boundArguments = boundArguments
        self.askParameters = []
        self.executeAfterNextPick = false
        self.dispositionSupport = dispositionSupport
        self.selectedDisposition = initialDisposition ?? dispositionSupport.defaultDisposition
        self.tierStack = [.root]
        self.selectionStack = []
        self.selectedRowID = Self.executeRowID
        self.parentLauncherItemID = parentLauncherItemID
        self.textParameterID = textParameterID
        self.createPath = createPath
        self.canSaveAsCommand = canSaveAsCommand
    }

    var currentTier: LauncherCommandOptionsTier {
        tierStack.last ?? .root
    }

    var activeParameter: PluginCommandParameter? {
        guard case .parameter(let id) = currentTier else { return nil }
        return parameters.first { $0.id == id }
    }

    var isEditingTextParameter: Bool {
        activeParameter?.kind == .text
    }

    var isEditingSaveTitle: Bool {
        currentTier == .saveTitle
    }

    var isEditingTextInput: Bool {
        isEditingTextParameter || isEditingSaveTitle
    }

    /// True if a command has anything configurable in the options surface (parameters or disposition).
    static func supportsOptions(
        parameters: [PluginCommandParameter],
        dispositionSupport: DispositionSupport
    ) -> Bool {
        !parameters.isEmpty || dispositionSupport != .none
    }

    /// Builds a `CommandPipeline` preserving bound arguments, explicit `.ask` / unbound required parameters,
    /// and the configured `OpenDisposition` (including split size).
    func makeSavedPipeline(title customTitle: String) -> CommandPipeline {
        var stepArgs: [String: CommandStepArgument] = [:]
        for param in parameters {
            if let value = boundArguments[param.id], value.isBoundValue {
                stepArgs[param.id] = .literal(value)
            } else if askParameters.contains(param.id) || !param.isOptional {
                stepArgs[param.id] = .ask
            }
        }
        let savedDisposition: OpenDisposition?
        if let selectedDisposition, dispositionSupport.supports(selectedDisposition) {
            savedDisposition = selectedDisposition
        } else {
            savedDisposition = nil
        }
        let step = CommandPipelineStep(
            commandID: commandID,
            arguments: stepArgs,
            disposition: savedDisposition
        )
        return CommandPipeline(title: customTitle, steps: [step])
    }

    var firstAskParameterID: String? {
        parameters.first(where: { askParameters.contains($0.id) })?.id
    }

    @MainActor
    func resolvedTitle(catalog: ParameterizedCommandCatalog) -> String {
        guard !parameters.isEmpty else { return title }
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
            if dispositionSupport != .none {
                let effective = selectedDisposition ?? dispositionSupport.defaultDisposition ?? .currentPane
                let badge = LauncherDispositionOptionTree.shortLabel(for: effective, support: dispositionSupport)
                if q.isEmpty || "target".contains(q) || badge.lowercased().contains(q) || "open".contains(q) || "split".contains(q) {
                    list.append(LauncherOptionRow(
                        id: Self.targetRowID,
                        title: "Target",
                        subtitle: "Where to open",
                        systemImage: effective.presentation(surface: .launcher, support: dispositionSupport).systemImage,
                        valueBadge: badge,
                        hasChildren: true,
                        isSelectedValue: false,
                        kind: .targetOption
                    ))
                }
                if let direction = effective.splitDirection {
                    let axis = direction.splitAxis
                    let sizeTitle = axis.splitSizeTitle
                    let sizeSubtitle = axis.splitSizeSubtitle
                    let sizeBadge = effective.splitSize?.shortLabel ?? "50% (Default)"
                    if q.isEmpty || sizeTitle.lowercased().contains(q) || "size".contains(q) || sizeBadge.lowercased().contains(q) {
                        list.append(LauncherOptionRow(
                            id: Self.splitSizeRowID,
                            title: sizeTitle,
                            subtitle: sizeSubtitle,
                            systemImage: axis == .vertical ? "arrow.left.and.right" : "arrow.up.and.down",
                            valueBadge: sizeBadge,
                            hasChildren: true,
                            isSelectedValue: false,
                            kind: .splitSizeOption(axis)
                        ))
                    }
                }
            }
            for param in parameters {
                let label = param.placeholder.capitalized
                let badge: String
                let subtitle: String
                if let value = boundArguments[param.id], value.isBoundValue {
                    badge = catalog.displayArgument(for: commandID, parameterID: param.id, value: value)
                    subtitle = param.isOptional ? "Optional" : "Required"
                } else if askParameters.contains(param.id) {
                    badge = "Ask on run"
                    subtitle = "Will prompt when triggered"
                } else {
                    badge = param.isOptional ? "Default" : "Required"
                    subtitle = param.isOptional ? "Optional" : "Required"
                }
                if q.isEmpty || label.lowercased().contains(q) || param.id.lowercased().contains(q) || badge.lowercased().contains(q) {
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

        case .target:
            return LauncherDispositionOptionTree.targetRows(
                support: dispositionSupport,
                current: selectedDisposition,
                query: query
            )

        case .splitSize(let axis):
            let effective = selectedDisposition ?? dispositionSupport.defaultDisposition ?? .currentPane
            return LauncherDispositionOptionTree.splitSizeRows(
                axis: axis,
                current: effective.splitSize,
                query: query
            )

        case .parameter(let paramID):
            guard let param = parameters.first(where: { $0.id == paramID }) else { return [] }
            if param.kind == .text {
                return []
            }
            var list: [LauncherOptionRow] = []
            let isBound = boundArguments[paramID] != nil
            if (isBound || !askParameters.contains(paramID)),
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
            }
            let currentRaw = boundArguments[paramID]?.stringValue
            for item in completions {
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
        case .targetOption:
            selectionStack.append(row.id)
            tierStack.append(.target)
            selectedRowID = nil
            return .drilled
        case .splitSizeOption(let axis):
            selectionStack.append(row.id)
            tierStack.append(.splitSize(axis))
            selectedRowID = nil
            return .drilled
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
        case .dispositionLeaf(let disposition):
            if let existingDir = selectedDisposition?.splitDirection,
               let newDir = disposition.splitDirection,
               existingDir.splitAxis == newDir.splitAxis {
                selectedDisposition = disposition.withSplitSize(selectedDisposition?.splitSize)
            } else {
                selectedDisposition = disposition
            }
            tierStack = [.root]
            selectionStack.removeAll()
            selectedRowID = Self.executeRowID
            return .updatedValue
        case .splitSizeLeaf(let size):
            let effective = selectedDisposition ?? dispositionSupport.defaultDisposition ?? .currentPane
            selectedDisposition = effective.withSplitSize(size)
            tierStack = [.root]
            selectionStack.removeAll()
            selectedRowID = Self.executeRowID
            return .updatedValue
        case .parameterCompletion(let parameterID, let value):
            boundArguments[parameterID] = .string(value)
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
            boundArguments.removeValue(forKey: parameterID)
            askParameters.insert(parameterID)
            executeAfterNextPick = false
            tierStack = [.root]
            selectionStack.removeAll()
            selectedRowID = Self.executeRowID
            return .updatedValue
        }
    }

    /// Applies the highlighted picker row and immediately requests execution, preserving
    /// the configured Target disposition without letting the `⌘↩` submit chord clobber it.
    mutating func applyAndExecute(
        row: LauncherOptionRow
    ) -> (shouldExecute: Bool, resolvedDisposition: OpenDisposition?) {
        switch row.kind {
        case .dispositionLeaf:
            _ = drillIn(row: row, allowExecute: false)
            return (true, selectedDisposition)
        case .splitSizeLeaf:
            _ = drillIn(row: row, allowExecute: false)
            return (true, selectedDisposition)
        case .parameterCompletion, .clearParameter:
            _ = drillIn(row: row, allowExecute: false)
            return (true, selectedDisposition)
        case .execute:
            return (true, selectedDisposition)
        case .targetOption, .splitSizeOption, .parameterOption, .saveAsCommand:
            return (false, nil)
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
            boundArguments.removeValue(forKey: parameterID)
            askParameters.insert(parameterID)
            executeAfterNextPick = false
            tierStack = [.root]
            selectionStack.removeAll()
            selectedRowID = Self.executeRowID
            return .updatedValue
        }
        boundArguments[parameterID] = .string(trimmed)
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

    @MainActor
    private func configuredSummaryParts(catalog: ParameterizedCommandCatalog) -> [String] {
        var parts: [String] = []
        if let selectedDisposition, dispositionSupport != .none {
            parts.append(LauncherDispositionOptionTree.shortLabel(for: selectedDisposition, support: dispositionSupport))
        }
        for param in parameters {
            if let value = boundArguments[param.id], value.isBoundValue {
                let display = catalog.displayArgument(for: commandID, parameterID: param.id, value: value)
                parts.append("\(param.placeholder.capitalized): \(display)")
            }
        }
        return parts
    }

    private func parameterIcon(for param: PluginCommandParameter) -> String {
        switch param.kind {
        case .path: return "folder"
        case .text: return "text.cursor"
        case .entity: return "list.bullet"
        }
    }
}
