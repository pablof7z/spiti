import Foundation
import SpitiPluginKit

extension DispositionSupport {
    var defaultDisposition: OpenDisposition? {
        if case .navigable(let defaultValue, _) = self { return defaultValue }
        return nil
    }
}

/// Caret-boundary arbitration for `→` and `←` inside the omnibar search field.
/// Preserves normal mid-query text cursor movement while enabling spatial drill-down at boundaries.
enum LauncherCaretBoundary {
    static func canDrillIn(textLength: Int, selectionStart: Int, selectionEnd: Int) -> Bool {
        textLength == 0 || (selectionStart == selectionEnd && selectionEnd == textLength)
    }

    static func canDrillOut(textLength: Int, selectionStart: Int, selectionEnd: Int) -> Bool {
        textLength == 0 || (selectionStart == selectionEnd && selectionStart == 0)
    }
}

/// Active navigation tier inside a command's Transient-style options surface.
enum LauncherCommandOptionsTier: Equatable, Hashable, Sendable {
    case root
    case target
    case splitDirection
    case parameter(String)

    var breadcrumbTitle: String? {
        switch self {
        case .root: return nil
        case .target: return "Target"
        case .splitDirection: return "Split Current Pane"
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
        case splitDirectionBranch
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

/// Pure discriminated-union option tree for `OpenDisposition`.
enum LauncherDispositionOptionTree {
    static let splitBranchRowID = "disposition.split-branch"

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

    static func splitDirectionLabel(_ direction: SplitDirection) -> String {
        switch direction {
        case .left: return "Left"
        case .right: return "Right"
        case .up: return "Above"
        case .down: return "Below"
        }
    }

    static func splitDirectionIcon(_ direction: SplitDirection) -> String {
        switch direction {
        case .left, .right: return "rectangle.split.2x1"
        case .up, .down: return "rectangle.split.1x2"
        }
    }

    static func targetRows(
        support: DispositionSupport,
        current: OpenDisposition?,
        query: String
    ) -> [LauncherOptionRow] {
        guard case .navigable(let defaultDisposition, let supported) = support else { return [] }
        let active = current ?? defaultDisposition
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        var rows: [LauncherOptionRow] = []

        func appendLeaf(_ disposition: OpenDisposition, id: String) {
            guard supported.contains(disposition) else { return }
            let label = shortLabel(for: disposition, support: support)
            let presentation = disposition.presentation(surface: .launcher, support: support)
            if !q.isEmpty,
               !label.lowercased().contains(q),
               !presentation.actionTitle.lowercased().contains(q) {
                return
            }
            rows.append(LauncherOptionRow(
                id: id,
                title: label,
                subtitle: disposition == defaultDisposition ? "Default" : nil,
                systemImage: presentation.systemImage,
                valueBadge: nil,
                hasChildren: false,
                isSelectedValue: active == disposition,
                kind: .dispositionLeaf(disposition)
            ))
        }

        appendLeaf(.currentPane, id: "disposition.current")
        appendLeaf(.newTab, id: "disposition.new-tab")
        appendLeaf(.backgroundTab, id: "disposition.background-tab")

        let supportedSplits = splitDirections(in: supported)
        if !supportedSplits.isEmpty {
            let activeSplitDir: SplitDirection? = {
                if case .split(let dir) = active { return dir }
                return nil
            }()
            let splitBadge = activeSplitDir.map(splitDirectionLabel)
            let matchesQuery = q.isEmpty
                || "split current pane".contains(q)
                || supportedSplits.contains(where: { splitDirectionLabel($0).lowercased().contains(q) })
            if matchesQuery {
                rows.append(LauncherOptionRow(
                    id: splitBranchRowID,
                    title: "Split Current Pane",
                    subtitle: "Left, Right, Above, or Below",
                    systemImage: "rectangle.split.2x1",
                    valueBadge: splitBadge,
                    hasChildren: true,
                    isSelectedValue: activeSplitDir != nil,
                    kind: .splitDirectionBranch
                ))
            }
        }

        appendLeaf(.newWindow, id: "disposition.new-window")
        appendLeaf(.externalApp, id: "disposition.external")
        return rows
    }

    static func splitDirectionRows(
        support: DispositionSupport,
        current: OpenDisposition?,
        query: String
    ) -> [LauncherOptionRow] {
        guard case .navigable(_, let supported) = support else { return [] }
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return splitDirections(in: supported).compactMap { direction -> LauncherOptionRow? in
            let label = splitDirectionLabel(direction)
            if !q.isEmpty, !label.lowercased().contains(q), !"split \(label.lowercased())".contains(q) {
                return nil
            }
            let disposition = OpenDisposition.split(direction)
            return LauncherOptionRow(
                id: "disposition.\(disposition.wireValue ?? label.lowercased())",
                title: label,
                subtitle: disposition.presentation(surface: .launcher, support: support).actionTitle,
                systemImage: splitDirectionIcon(direction),
                valueBadge: nil,
                hasChildren: false,
                isSelectedValue: current == disposition,
                kind: .dispositionLeaf(disposition)
            )
        }
    }

    private static func splitDirections(in supported: Set<OpenDisposition>) -> [SplitDirection] {
        let ordered: [SplitDirection] = [.left, .right, .up, .down]
        return ordered.filter { supported.contains(.split($0)) }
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
    let dispositionSupport: DispositionSupport
    var selectedDisposition: OpenDisposition?
    var tierStack: [LauncherCommandOptionsTier]
    var selectionStack: [String]
    var selectedRowID: String?
    let parentLauncherItemID: LauncherItem.ID?
    let textParameterID: String?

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
        textParameterID: String? = nil
    ) {
        self.commandID = commandID
        self.title = title
        self.systemImage = systemImage
        self.footerVerb = footerVerb
        self.baseTarget = baseTarget
        self.parameters = parameters
        self.boundArguments = boundArguments
        self.dispositionSupport = dispositionSupport
        self.selectedDisposition = initialDisposition ?? dispositionSupport.defaultDisposition
        self.tierStack = [.root]
        self.selectionStack = []
        self.selectedRowID = Self.executeRowID
        self.parentLauncherItemID = parentLauncherItemID
        self.textParameterID = textParameterID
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
        switch currentTier {
        case .root:
            var list: [LauncherOptionRow] = []
            let summaryParts = configuredSummaryParts(catalog: catalog)
            let execSubtitle = summaryParts.isEmpty ? "Run with current defaults" : summaryParts.joined(separator: " · ")
            if q.isEmpty || title.lowercased().contains(q) || footerVerb.lowercased().contains(q) || "run".contains(q) {
                list.append(LauncherOptionRow(
                    id: Self.executeRowID,
                    title: title,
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
                if let value = boundArguments[param.id], value.isBoundValue {
                    badge = catalog.displayArgument(for: commandID, parameterID: param.id, value: value)
                } else {
                    badge = param.isOptional ? "Default" : "Required"
                }
                if q.isEmpty || label.lowercased().contains(q) || param.id.lowercased().contains(q) || badge.lowercased().contains(q) {
                    list.append(LauncherOptionRow(
                        id: "option.param.\(param.id)",
                        title: label,
                        subtitle: param.isOptional ? "Optional" : "Required",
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

        case .splitDirection:
            return LauncherDispositionOptionTree.splitDirectionRows(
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
            if param.isOptional, boundArguments[paramID] != nil, q.isEmpty || "default".contains(q) || "clear".contains(q) {
                list.append(LauncherOptionRow(
                    id: "param.clear.\(paramID)",
                    title: "Default (Clear)",
                    subtitle: "Reset \(param.placeholder) to default",
                    systemImage: "arrow.uturn.backward",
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
        case .splitDirectionBranch:
            selectionStack.append(row.id)
            tierStack.append(.splitDirection)
            selectedRowID = nil
            return .drilled
        case .dispositionLeaf(let disposition):
            selectedDisposition = disposition
            // Return directly to the root options list with Target re-highlighted.
            tierStack = [.root]
            selectionStack.removeAll()
            selectedRowID = Self.targetRowID
            return .updatedValue
        case .parameterCompletion(let parameterID, let value):
            boundArguments[parameterID] = .string(value)
            tierStack = [.root]
            selectionStack.removeAll()
            selectedRowID = "option.param.\(parameterID)"
            return .updatedValue
        case .clearParameter(let parameterID):
            boundArguments.removeValue(forKey: parameterID)
            tierStack = [.root]
            selectionStack.removeAll()
            selectedRowID = "option.param.\(parameterID)"
            return .updatedValue
        }
    }

    mutating func commitTextParameter(value: String) -> Bool {
        guard case .parameter(let parameterID) = currentTier else { return false }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            boundArguments.removeValue(forKey: parameterID)
        } else {
            boundArguments[parameterID] = .string(trimmed)
        }
        tierStack = [.root]
        selectionStack.removeAll()
        selectedRowID = "option.param.\(parameterID)"
        return true
    }

    mutating func drillOut() -> DrillOutOutcome {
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
