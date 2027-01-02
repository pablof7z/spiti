import Foundation
import SpitiDesignSystem
import SpitiExtensionPoints
import SpitiCore

/// Lightweight value-type snapshot of the active scene's open panes and tabs,
/// passed from `WorkspaceRootView` into `LauncherView` so `workspace.open-uri`'s `Target` picker
/// lists ephemeral live panes and tabs (`pane:<uuid>`, `tab:<uuid>`) without retaining `WorkspaceLayoutController`.
struct LauncherLiveTargetsSnapshot: Equatable, Hashable, Sendable {
    struct Entry: Identifiable, Equatable, Hashable, Sendable {
        enum Kind: Equatable, Hashable, Sendable {
            case pane
            case tab
        }

        let handle: String
        let kind: Kind
        let title: String
        let subtitle: String?
        let systemImage: String
        let isActive: Bool

        var id: String { handle }

        var displayLabel: String {
            switch kind {
            case .pane: return "Pane: \(title)"
            case .tab: return "Tab: \(title)"
            }
        }
    }

    let entries: [Entry]
    private let entriesByHandle: [String: Entry]

    init(entries: [Entry]) {
        self.entries = entries
        self.entriesByHandle = Dictionary(entries.map { ($0.handle, $0) }, uniquingKeysWith: { first, _ in first })
    }

    static let empty = LauncherLiveTargetsSnapshot(entries: [])

    var isEmpty: Bool { entries.isEmpty }

    func displayLabel(for handle: LiveTargetHandle) -> String? {
        entriesByHandle[handle.wireValue]?.displayLabel
    }

    func systemImage(for handle: LiveTargetHandle) -> String? {
        entriesByHandle[handle.wireValue]?.systemImage
    }

    func completions(query: String) -> [CommandCompletion] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return entries.compactMap { entry in
            let kindWord = entry.kind == .pane ? "pane" : "tab"
            let label = entry.displayLabel
            if !needle.isEmpty,
               !label.lowercased().contains(needle),
               !(entry.subtitle?.lowercased().contains(needle) ?? false),
               !kindWord.contains(needle),
               !entry.handle.lowercased().contains(needle) {
                return nil
            }
            return CommandCompletion(
                id: entry.handle,
                title: label,
                subtitle: entry.subtitle,
                systemImage: entry.systemImage,
                badge: entry.isActive ? "Active" : nil,
                section: entry.kind == .pane ? "Open Panes" : "Open Tabs"
            )
        }
    }

    @MainActor
    static func capture(
        from controller: WorkspaceLayoutController,
        store: WorkspaceStore
    ) -> LauncherLiveTargetsSnapshot {
        let tabs = controller.tabs
        let hasMultipleTabs = tabs.count > 1
        var entries: [Entry] = []

        if hasMultipleTabs {
            for (tabIndex, tab) in tabs.enumerated() {
                guard let handle = controller.tabHandle(for: tab.id) else { continue }
                let title = tab.displayTitle(using: store)
                let subtitle = tab.paneCount > 1
                    ? "Tab \(tabIndex + 1) · \(tab.paneCount) panes"
                    : "Tab \(tabIndex + 1)"
                entries.append(Entry(
                    handle: handle,
                    kind: .tab,
                    title: title,
                    subtitle: subtitle,
                    systemImage: systemImage(for: tab.activePane.selection),
                    isActive: tab.id == controller.activeTabID
                ))
            }
        }

        for (tabIndex, tab) in tabs.enumerated() where tab.paneCount > 1 {
            let leaves = tab.root.allLeaves
            for (paneIndex, pane) in leaves.enumerated() {
                guard let handle = controller.paneHandle(for: pane.id) else { continue }
                let subtitle = hasMultipleTabs
                    ? "Tab \(tabIndex + 1) · Pane \(paneIndex + 1)"
                    : "Pane \(paneIndex + 1)"
                entries.append(Entry(
                    handle: handle,
                    kind: .pane,
                    title: pane.displayTitle(using: store),
                    subtitle: subtitle,
                    systemImage: systemImage(for: pane.selection),
                    isActive: tab.id == controller.activeTabID && pane.id == controller.activePaneID
                ))
            }
        }

        return LauncherLiveTargetsSnapshot(entries: entries)
    }

    private static func systemImage(for selection: WorkspaceSidebarSelection) -> String {
        switch selection {
        case .note, .newDraft, .pendingSubNote: return "doc.text"
        case .pluginPane(let descriptor):
            let icon = descriptor.systemImage.trimmingCharacters(in: .whitespacesAndNewlines)
            return icon.isEmpty ? "puzzlepiece" : icon
        case .search: return "magnifyingglass"
        case .pendingURI: return "hourglass"
        case .empty: return "house"
        }
    }
}

/// Structured preview of a command spec with live-evolving parameter values and trailing modifier chips.
/// Single source of truth for the Omnibar live preview bar, Saved Commands, Pinned Commands, and Recents.
struct CommandPreview: Equatable, Hashable, Sendable {
    enum Segment: Equatable, Hashable, Sendable {
        case literal(String)
        case unboundRequired(parameterID: String, placeholder: String)
        case boundValue(parameterID: String, text: String, isOutputBinding: Bool)
    }

    struct Chip: Identifiable, Equatable, Hashable, Sendable {
        let id: String
        let parameterID: String
        let text: String
        let systemImage: String?
        let isOutputBinding: Bool
    }

    let segments: [Segment]
    let chips: [Chip]
    let usesFallbackTitle: Bool

    /// Plain-text projection shared across Saved Commands, Pinned Commands, Recents, and default save titles.
    var plainText: String {
        let base = segments.map { segment -> String in
            switch segment {
            case .literal(let text): return text
            case .unboundRequired(_, let placeholder): return placeholder
            case .boundValue(_, let text, _): return text
            }
        }
        .joined()
        .trimmingCharacters(in: .whitespacesAndNewlines)

        guard !chips.isEmpty else { return base }
        let chipSummary = chips.map(\.text).joined(separator: " · ")
        if usesFallbackTitle {
            return "\(base): \(chipSummary)"
        }
        return "\(base) · \(chipSummary)"
    }
}

/// Pure spec-driven formatter turning any command descriptor + bound arguments into a `CommandPreview`.
enum CommandPreviewFormatter {
    private enum TemplateToken: Equatable {
        case literal(String)
        case placeholder(id: String, fallback: String?)
    }

    private static let trailingConnectorSuffixes: [String] = [
        " in ",
        " at ",
        " to ",
        " on ",
        " for ",
        " from ",
        " with ",
        ": ",
        " — ",
        " - ",
    ]

    static func format(
        fallbackTitle: String,
        parameterSummary: String?,
        parameters: [CommandParameter],
        arguments: [String: CommandStepArgument],
        upstreamFields: [PipelineUpstreamField] = [],
        includeUnboundRequiredPlaceholders: Bool,
        pluginPrefix: String? = nil,
        liveTargets: LauncherLiveTargetsSnapshot? = nil,
        displayLiteral: (_ parameter: CommandParameter, _ value: CommandValue) -> String
    ) -> CommandPreview {
        let paramsByID = Dictionary(parameters.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var consumedIDs: Set<String> = []
        let rawSegments: [CommandPreview.Segment]
        let usesFallbackTitle: Bool

        if let summary = parameterSummary?.trimmingCharacters(in: .whitespacesAndNewlines), !summary.isEmpty {
            let tokens = parseTemplate(summary)
            var built: [CommandPreview.Segment] = []
            var boundCount = 0
            var unboundRequiredCount = 0
            var pendingLiteral = ""

            for token in tokens {
                switch token {
                case .literal(let text):
                    pendingLiteral += text
                case .placeholder(let id, let fallback):
                    let param = paramsByID[id]
                    if let resolved = resolveArgument(
                        parameterID: id,
                        parameter: param,
                        arguments: arguments,
                        upstreamFields: upstreamFields,
                        displayLiteral: displayLiteral
                    ) {
                        consumedIDs.insert(id)
                        boundCount += 1
                        if !pendingLiteral.isEmpty {
                            appendLiteral(pendingLiteral, to: &built)
                            pendingLiteral = ""
                        }
                        built.append(.boundValue(
                            parameterID: id,
                            text: resolved.text,
                            isOutputBinding: resolved.isOutput
                        ))
                    } else if let param, !param.isOptional, param.defaultValue == nil, includeUnboundRequiredPlaceholders {
                        consumedIDs.insert(id)
                        unboundRequiredCount += 1
                        if !pendingLiteral.isEmpty {
                            appendLiteral(pendingLiteral, to: &built)
                            pendingLiteral = ""
                        }
                        built.append(.unboundRequired(parameterID: id, placeholder: param.placeholder))
                    } else if let fallback, !fallback.isEmpty {
                        if !pendingLiteral.isEmpty {
                            appendLiteral(pendingLiteral, to: &built)
                            pendingLiteral = ""
                        }
                        appendLiteral(fallback, to: &built)
                    } else {
                        pendingLiteral = stripTrailingConnector(from: pendingLiteral)
                        if !pendingLiteral.isEmpty {
                            appendLiteral(pendingLiteral, to: &built)
                            pendingLiteral = ""
                        }
                    }
                }
            }

            if !pendingLiteral.isEmpty {
                appendLiteral(pendingLiteral, to: &built)
            }

            let trimmed = trimOuterWhitespace(built)
            if boundCount == 0 && unboundRequiredCount == 0 && !includeUnboundRequiredPlaceholders {
                rawSegments = [.literal(fallbackTitle)]
                usesFallbackTitle = false
            } else if trimmed.isEmpty {
                rawSegments = [.literal(fallbackTitle)]
                usesFallbackTitle = true
            } else {
                rawSegments = trimmed
                usesFallbackTitle = false
            }
        } else {
            rawSegments = [.literal(fallbackTitle)]
            usesFallbackTitle = true
        }

        let prefixedSegments = applyingPluginPrefix(pluginPrefix, to: rawSegments)

        var chips: [CommandPreview.Chip] = []
        for param in parameters where !consumedIDs.contains(param.id) {
            guard let binding = arguments[param.id] else { continue }
            switch binding {
            case .literal(let value):
                guard value.isBoundValue else { continue }
                chips.append(contentsOf: makeLiteralChips(
                    parameter: param,
                    value: value,
                    liveTargets: liveTargets,
                    displayLiteral: displayLiteral
                ))
            case .output(let stepIndex, let field):
                let label = PipelineUpstreamField.bindingLabel(stepIndex: stepIndex, fieldID: field, in: upstreamFields)
                chips.append(CommandPreview.Chip(
                    id: param.id,
                    parameterID: param.id,
                    text: label,
                    systemImage: param.semanticType == .disposition ? "macwindow" : "arrow.right",
                    isOutputBinding: true
                ))
            }
        }

        return CommandPreview(
            segments: prefixedSegments,
            chips: chips,
            usesFallbackTitle: usesFallbackTitle
        )
    }

    private static func resolveArgument(
        parameterID: String,
        parameter: CommandParameter?,
        arguments: [String: CommandStepArgument],
        upstreamFields: [PipelineUpstreamField],
        displayLiteral: (_ parameter: CommandParameter, _ value: CommandValue) -> String
    ) -> (text: String, isOutput: Bool)? {
        guard let binding = arguments[parameterID] else { return nil }
        switch binding {
        case .literal(let value):
            guard value.isBoundValue else { return nil }
            let text: String
            if let parameter {
                text = leafDisplayText(for: parameter, displayText: displayLiteral(parameter, value))
            } else {
                text = value.displayText
            }
            return (text, false)
        case .output(let stepIndex, let field):
            let label = PipelineUpstreamField.bindingLabel(stepIndex: stepIndex, fieldID: field, in: upstreamFields)
            return (label, true)
        }
    }

    private static func makeLiteralChips(
        parameter: CommandParameter,
        value: CommandValue,
        liveTargets: LauncherLiveTargetsSnapshot?,
        displayLiteral: (_ parameter: CommandParameter, _ value: CommandValue) -> String
    ) -> [CommandPreview.Chip] {
        if parameter.semanticType == .disposition {
            let capabilities = OpenTargetCapabilities(from: [parameter])
            if let disposition = Disposition(wireValue: value.stringValue) {
                if case .split(let direction, let size?) = disposition {
                    return [
                        CommandPreview.Chip(
                            id: "\(parameter.id).kind",
                            parameterID: parameter.id,
                            text: direction.dispositionKind.shortLabel(capabilities: capabilities),
                            systemImage: direction.dispositionKind.defaultSystemImage,
                            isOutputBinding: false
                        ),
                        CommandPreview.Chip(
                            id: "\(parameter.id).size",
                            parameterID: parameter.id,
                            text: size.shortLabel,
                            systemImage: nil,
                            isOutputBinding: false
                        ),
                    ]
                }
                return [
                    CommandPreview.Chip(
                        id: parameter.id,
                        parameterID: parameter.id,
                        text: disposition.shortLabel(capabilities: capabilities),
                        systemImage: disposition.defaultSystemImage,
                        isOutputBinding: false
                    ),
                ]
            }
            if let handle = LiveTargetHandle(value.stringValue) {
                let label = liveTargets?.displayLabel(for: handle) ?? handle.staleLabel
                let icon = liveTargets?.systemImage(for: handle) ?? (
                    handle.isPane ? "rectangle" : "macwindow"
                )
                return [
                    CommandPreview.Chip(
                        id: parameter.id,
                        parameterID: parameter.id,
                        text: label,
                        systemImage: icon,
                        isOutputBinding: false
                    ),
                ]
            }
        }
        let text = leafDisplayText(for: parameter, displayText: displayLiteral(parameter, value))
        guard !text.isEmpty else { return [] }
        return [
            CommandPreview.Chip(
                id: parameter.id,
                parameterID: parameter.id,
                text: text,
                systemImage: nil,
                isOutputBinding: false
            ),
        ]
    }

    /// Ensures bound path parameters always display their leaf title rather than
    /// full breadcrumb chains (`A › B › C`) or raw slash paths (`/a/b/c`).
    static func leafDisplayText(for parameter: CommandParameter, displayText: String) -> String {
        let trimmed = displayText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return trimmed }
        let isPathLike = parameter.kind == .path
            || parameter.semanticType == .path
            || (parameter.semanticType == .uri && CanonicalLogicalPath(absoluteReference: trimmed) != nil)
        guard isPathLike else { return trimmed }

        if trimmed.contains(" › ") {
            if let last = trimmed.components(separatedBy: " › ").last?.trimmingCharacters(in: .whitespacesAndNewlines),
               !last.isEmpty {
                return last
            }
        }
        if trimmed.hasPrefix("/"), let canonical = CanonicalLogicalPath(absoluteReference: trimmed) {
            if canonical.isRoot { return "Root" }
            if let leaf = canonical.leaf, !leaf.isEmpty {
                return WorkspacePath.displayName(forDirectory: leaf)
            }
        }
        return trimmed
    }

    private static func parseTemplate(_ template: String) -> [TemplateToken] {
        var tokens: [TemplateToken] = []
        var cursor = template.startIndex
        while cursor < template.endIndex {
            guard let open = template[cursor...].firstIndex(of: "{"),
                  let close = template[open...].firstIndex(of: "}") else {
                let tail = String(template[cursor...])
                if !tail.isEmpty { tokens.append(.literal(tail)) }
                break
            }
            if open > cursor {
                tokens.append(.literal(String(template[cursor..<open])))
            }
            let inner = String(template[template.index(after: open)..<close])
            if let pipe = inner.firstIndex(of: "|") {
                let id = String(inner[..<pipe]).trimmingCharacters(in: .whitespacesAndNewlines)
                let fallback = String(inner[inner.index(after: pipe)...])
                tokens.append(.placeholder(id: id, fallback: fallback.isEmpty ? nil : fallback))
            } else {
                let id = inner.trimmingCharacters(in: .whitespacesAndNewlines)
                tokens.append(.placeholder(id: id, fallback: nil))
            }
            cursor = template.index(after: close)
        }
        return tokens
    }

    private static func stripTrailingConnector(from text: String) -> String {
        let lower = text.lowercased()
        for suffix in trailingConnectorSuffixes {
            if lower.hasSuffix(suffix) {
                return String(text.dropLast(suffix.count))
            }
        }
        return text.replacingOccurrences(of: #"\s+$"#, with: "", options: .regularExpression)
    }

    private static func appendLiteral(_ text: String, to segments: inout [CommandPreview.Segment]) {
        guard !text.isEmpty else { return }
        if case .literal(let existing) = segments.last {
            segments[segments.count - 1] = .literal(existing + text)
        } else {
            segments.append(.literal(text))
        }
    }

    private static func trimOuterWhitespace(_ segments: [CommandPreview.Segment]) -> [CommandPreview.Segment] {
        var result = segments
        var start = 0
        while start < result.count, case .literal(let first) = result[start] {
            let trimmed = first.replacingOccurrences(of: #"^\s+"#, with: "", options: .regularExpression)
            if trimmed.isEmpty {
                start += 1
            } else {
                result[start] = .literal(trimmed)
                break
            }
        }
        var end = result.count
        while end > start, case .literal(let last) = result[end - 1] {
            let trimmed = last.replacingOccurrences(of: #"\s+$"#, with: "", options: .regularExpression)
            if trimmed.isEmpty {
                end -= 1
            } else {
                result[end - 1] = .literal(trimmed)
                break
            }
        }
        return Array(result[start..<end])
    }

    private static func applyingPluginPrefix(
        _ pluginPrefix: String?,
        to segments: [CommandPreview.Segment]
    ) -> [CommandPreview.Segment] {
        guard let pluginPrefix, !pluginPrefix.isEmpty else { return segments }
        let prefix = "\(pluginPrefix): "
        if case .literal(let first) = segments.first {
            if first.hasPrefix(prefix) { return segments }
            var copy = segments
            copy[0] = .literal(prefix + first)
            return copy
        }
        return [.literal(prefix)] + segments
    }
}

private extension LiveTargetHandle {
    var isPane: Bool {
        if case .pane = self { return true }
        return false
    }
}
