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
    case parameter(String)

    var breadcrumbTitle: String? {
        switch self {
        case .root: return nil
        case .target: return "Target"
        case .parameter(let id): return id.capitalized
        }
    }
}

/// A single row rendered in the command options surface.
struct LauncherOptionRow: Identifiable, Equatable, Hashable, Sendable {
    enum Kind: Equatable, Hashable, Sendable {
        case execute
        case targetOption
        case parameterOption(PluginCommandParameter)
        case dispositionLeaf(OpenDisposition)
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
        switch disposition {
        case .currentPane:
            if case .navigable(_, let supported) = support, supported.contains(.externalApp) {
                return "In App"
            }
            return "Current Pane"
        case .split(.left): return "Split Left"
        case .split(.right): return "Split Right"
        case .split(.up): return "Split Above"
        case .split(.down): return "Split Below"
        case .newTab: return "New Tab"
        case .backgroundTab: return "Background Tab"
        case .newWindow: return "New Window"
        case .externalApp: return "Browser"
        }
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
            return LauncherOptionRow(
                id: rowID(for: disposition),
                title: label,
                subtitle: disposition == defaultDisposition ? "Default" : nil,
                systemImage: presentation.systemImage,
                valueBadge: nil,
                hasChildren: false,
                isSelectedValue: active == disposition,
                kind: .dispositionLeaf(disposition)
            )
        }
    }
}

/// Pure value-type state machine for Transient-style command option configuration and nested drill-down.
struct LauncherCommandOptionsSession: Equatable, Sendable {
    enum DrillInOutcome: Equatable, Sendable {
        case drilled
        case updatedValue
        case execute
        case noop
    }

    enum DrillOutOutcome: Equatable, Sendable {
        case poppedTier(restoredSelection: String?)
        case exitedSession(parentItemID: LauncherItem.ID?)
    }

    static let executeRowID = "option.execute"
    static let targetRowID = "option.target"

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
        createPath: String? = nil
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

    /// True if a command has anything configurable in the options surface (parameters or disposition).
    static func supportsOptions(
        parameters: [PluginCommandParameter],
        dispositionSupport: DispositionSupport
    ) -> Bool {
        !parameters.isEmpty || dispositionSupport != .none
    }

    /// Canonical `CommandTarget` reflecting all reusable bound arguments for pinning (`⌥P`) or hotkeying (`⇧⌘K`).
    var reusableTarget: CommandTarget {
        switch baseTarget {
        case .command(let id), .parameterizedCommand(let id, _):
            let reusableIDs = Set(parameters.filter { $0.reuse != .perInvocation }.map(\.id))
            let pinnableArgs = boundArguments.filter { reusableIDs.contains($0.key) && $0.value.isBoundValue }
            return CommandTarget.command(id: id, boundArguments: pinnableArgs)
        default:
            return baseTarget
        }
    }

    var pinnedDisposition: PinnedOpenDisposition? {
        guard let selectedDisposition,
              selectedDisposition != dispositionSupport.defaultDisposition else { return nil }
        return PinnedOpenDisposition(openDisposition: selectedDisposition)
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
            return list

        case .target:
            return LauncherDispositionOptionTree.targetRows(
                support: dispositionSupport,
                current: selectedDisposition,
                query: query
            )

        case .parameter(let paramID):
            guard let param = parameters.first(where: { $0.id == paramID }) else { return [] }
            if param.kind == .text {
                return []
            }
            var list: [LauncherOptionRow] = []
            if param.isOptional, boundArguments[paramID] != nil, q.isEmpty || "ask".contains(q) || "default".contains(q) || "clear".contains(q) {
                list.append(LauncherOptionRow(
                    id: "param.clear.\(paramID)",
                    title: "Ask on run (Clear)",
                    subtitle: "Prompt for \(param.placeholder) when triggered",
                    systemImage: "questionmark.circle",
                    valueBadge: nil,
                    hasChildren: false,
                    isSelectedValue: false,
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
        case .parameterOption(let param):
            selectionStack.append(row.id)
            tierStack.append(.parameter(param.id))
            selectedRowID = nil
            return .drilled
        case .dispositionLeaf(let disposition):
            selectedDisposition = disposition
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
        case .dispositionLeaf(let disposition):
            _ = drillIn(row: row, allowExecute: false)
            return (true, disposition)
        case .parameterCompletion, .clearParameter:
            _ = drillIn(row: row, allowExecute: false)
            return (true, selectedDisposition)
        case .execute:
            return (true, selectedDisposition)
        case .targetOption, .parameterOption:
            return (false, nil)
        }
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
