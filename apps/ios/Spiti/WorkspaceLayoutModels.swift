import CoreGraphics
import Foundation
import SwiftUI

private struct ActiveWorkspaceLayoutIDKey: EnvironmentKey {
    static let defaultValue: WorkspaceLayoutID = .default
}

extension EnvironmentValues {
    var activeWorkspaceLayoutID: WorkspaceLayoutID {
        get { self[ActiveWorkspaceLayoutIDKey.self] }
        set { self[ActiveWorkspaceLayoutIDKey.self] = newValue }
    }
}
import SpitiPluginKit

enum SplitAxis: String, Codable, Equatable, Hashable, Sendable {
    /// Side-by-side panes separated by a vertical divider (iTerm2 `⌘D`).
    case vertical
    /// Stacked top-and-bottom panes separated by a horizontal divider (iTerm2 `⇧⌘D`).
    case horizontal
}

enum SplitDirection: Equatable, Hashable, Sendable {
    case left
    case right
    case up
    case down
}

extension WorkspaceSidebarSelection: Codable, Sendable {
    private enum CodingKeys: String, CodingKey {
        case kind
        case path
        case url
        case pluginPane
    }

    var externalWebURL: URL? {
        guard case .web(let url) = self else { return nil }
        return WorkspacePath.webURL(from: url)
    }

    var persistedSelection: WorkspaceSidebarSelection {
        switch self {
        case .home, .newDraft, .whatsNew, .pendingUpdates:
            return .home
        case .search:
            return .search
        case .note(let path):
            return .note(path: path)
        case .web(let url):
            if let valid = WorkspacePath.webURL(from: url) {
                return .web(url: valid.absoluteString)
            }
            return .home
        case .pluginPane(let descriptor):
            return .pluginPane(descriptor)
        }
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try container.decode(String.self, forKey: .kind)
        switch kind {
        case "home":
            self = .home
        case "search":
            self = .search
        case "note":
            let path = try container.decode(String.self, forKey: .path)
            self = .note(path: path)
        case "web":
            let url = try container.decode(String.self, forKey: .url)
            if let valid = WorkspacePath.webURL(from: url) {
                self = .web(url: valid.absoluteString)
            } else {
                self = .home
            }
        case "pluginPane":
            let descriptor = try container.decode(PluginPaneDescriptor.self, forKey: .pluginPane)
            self = .pluginPane(descriptor)
        default:
            // Unknown pane kinds degrade cleanly to .home instead of discarding the window layout.
            self = .home
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch persistedSelection {
        case .home, .newDraft, .whatsNew, .pendingUpdates:
            try container.encode("home", forKey: .kind)
        case .search:
            try container.encode("search", forKey: .kind)
        case .note(let path):
            try container.encode("note", forKey: .kind)
            try container.encode(path, forKey: .path)
        case .web(let url):
            try container.encode("web", forKey: .kind)
            try container.encode(url, forKey: .url)
        case .pluginPane(let descriptor):
            try container.encode("pluginPane", forKey: .kind)
            try container.encode(descriptor, forKey: .pluginPane)
        }
    }
}

struct WorkspaceHistoryEntry: Equatable, Hashable, Sendable {
    var selection: WorkspaceSidebarSelection
}

struct WorkspacePaneState: Equatable, Identifiable {
    let id: UUID
    var selection: WorkspaceSidebarSelection
    var webTitle: String? = nil
    var detailNavPath: [WorkspaceDestination] = []
    var history: [WorkspaceHistoryEntry]
    var historyIndex: Int
    var pendingAutoFocusPath: String?

    init(
        id: UUID = UUID(),
        selection: WorkspaceSidebarSelection = .home,
        webTitle: String? = nil,
        detailNavPath: [WorkspaceDestination] = [],
        history: [WorkspaceHistoryEntry]? = nil,
        historyIndex: Int? = nil,
        pendingAutoFocusPath: String? = nil
    ) {
        self.id = id
        self.selection = selection
        self.webTitle = selection.isWeb ? webTitle : nil
        self.detailNavPath = detailNavPath
        let resolvedHistory: [WorkspaceHistoryEntry]
        if let history, !history.isEmpty {
            resolvedHistory = history
        } else if case .newDraft = selection {
            resolvedHistory = [WorkspaceHistoryEntry(selection: .home)]
        } else {
            resolvedHistory = [WorkspaceHistoryEntry(selection: selection)]
        }
        self.history = resolvedHistory
        let defaultIndex = resolvedHistory.count - 1
        self.historyIndex = min(max(0, historyIndex ?? defaultIndex), resolvedHistory.count - 1)
        self.pendingAutoFocusPath = pendingAutoFocusPath
    }

    var canGoBack: Bool {
        historyIndex > 0
    }

    var canGoForward: Bool {
        historyIndex < history.count - 1
    }

    mutating func navigate(
        to target: WorkspaceSidebarSelection,
        recordHistory: Bool = true
    ) {
        if target.activeNotePath != pendingAutoFocusPath {
            pendingAutoFocusPath = nil
        }
        if !target.isWeb {
            webTitle = nil
        } else if selection != target {
            webTitle = nil
        }
        selection = target
        detailNavPath = []
        guard recordHistory else { return }
        if case .newDraft = target { return }
        let entry = WorkspaceHistoryEntry(selection: target)
        if historyIndex < history.count, history[historyIndex] == entry {
            return
        }
        if historyIndex < history.count - 1 {
            history.removeSubrange((historyIndex + 1)...)
        }
        history.append(entry)
        historyIndex = history.count - 1
    }

    mutating func goBack() -> Bool {
        pendingAutoFocusPath = nil
        detailNavPath = []
        if historyIndex > 0 {
            historyIndex -= 1
            selection = history[historyIndex].selection
            return true
        } else if selection != .home {
            history = [WorkspaceHistoryEntry(selection: .home)]
            historyIndex = 0
            selection = .home
            return true
        }
        return false
    }

    mutating func goForward() -> Bool {
        guard historyIndex < history.count - 1 else { return false }
        pendingAutoFocusPath = nil
        detailNavPath = []
        historyIndex += 1
        selection = history[historyIndex].selection
        return true
    }

    @MainActor
    func displayTitle(using store: WorkspaceStore) -> String {
        switch selection {
        case .home:
            return store.index.entry(forPath: WorkspacePath.rootStoragePath)?.title ?? "Home"
        case .search:
            return "Search"
        case .newDraft(let draft):
            return draft.displayTitle
        case .note(let path):
            return store.index.entry(forPath: path)?.title ?? WorkspacePath.displayName(for: path)
        case .web(let urlString):
            if let title = webTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
                return title
            }
            if WorkspacePath.isBlankBrowserURLString(urlString) {
                return "Browser"
            }
            if let url = WorkspacePath.webURL(from: urlString) {
                return WorkspacePath.displayHost(for: url)
            }
            return urlString
        case .pluginPane(let descriptor):
            let trimmed = descriptor.title.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? descriptor.pluginID.capitalized : trimmed
        case .whatsNew:
            return "What’s New"
        case .pendingUpdates:
            return "Pending Updates"
        }
    }
}

indirect enum SplitNode: Equatable, Identifiable {
    static let minRatio: Double = 0.15
    static let maxRatio: Double = 0.85
    static let minPaneWidth: CGFloat = 280
    static let minPaneHeight: CGFloat = 200
    static let dividerThickness: CGFloat = 1

    case leaf(WorkspacePaneState)
    case split(id: UUID, axis: SplitAxis, ratio: Double, first: SplitNode, second: SplitNode)

    var id: UUID {
        switch self {
        case .leaf(let pane):
            return pane.id
        case .split(let id, _, _, _, _):
            return id
        }
    }

    static func clampedRatio(_ ratio: Double) -> Double {
        guard ratio.isFinite else { return 0.5 }
        return min(max(ratio, minRatio), maxRatio)
    }

    var paneCount: Int {
        switch self {
        case .leaf:
            return 1
        case .split(_, _, _, let first, let second):
            return first.paneCount + second.paneCount
        }
    }

    var allLeaves: [WorkspacePaneState] {
        switch self {
        case .leaf(let pane):
            return [pane]
        case .split(_, _, _, let first, let second):
            return first.allLeaves + second.allLeaves
        }
    }

    var firstLeafID: UUID {
        switch self {
        case .leaf(let pane):
            return pane.id
        case .split(_, _, _, let first, _):
            return first.firstLeafID
        }
    }

    var lastLeafID: UUID {
        switch self {
        case .leaf(let pane):
            return pane.id
        case .split(_, _, _, _, let second):
            return second.lastLeafID
        }
    }

    func pane(id: UUID) -> WorkspacePaneState? {
        switch self {
        case .leaf(let pane):
            return pane.id == id ? pane : nil
        case .split(_, _, _, let first, let second):
            return first.pane(id: id) ?? second.pane(id: id)
        }
    }

    func containsPane(id: UUID) -> Bool {
        pane(id: id) != nil
    }

    func updatingPane(id: UUID, _ transform: (inout WorkspacePaneState) -> Void) -> SplitNode {
        switch self {
        case .leaf(var pane):
            if pane.id == id {
                transform(&pane)
            }
            return .leaf(pane)
        case .split(let splitID, let axis, let ratio, let first, let second):
            return .split(
                id: splitID,
                axis: axis,
                ratio: ratio,
                first: first.updatingPane(id: id, transform),
                second: second.updatingPane(id: id, transform)
            )
        }
    }

    func mappingLeaves(_ transform: (WorkspacePaneState) -> WorkspacePaneState) -> SplitNode {
        switch self {
        case .leaf(let pane):
            return .leaf(transform(pane))
        case .split(let splitID, let axis, let ratio, let first, let second):
            return .split(
                id: splitID,
                axis: axis,
                ratio: ratio,
                first: first.mappingLeaves(transform),
                second: second.mappingLeaves(transform)
            )
        }
    }

    func swappingPanes(_ firstID: UUID, _ secondID: UUID) -> SplitNode {
        guard firstID != secondID,
              let firstPane = pane(id: firstID),
              let secondPane = pane(id: secondID) else {
            return self
        }
        return mappingLeaves { leaf in
            if leaf.id == firstID { return secondPane }
            if leaf.id == secondID { return firstPane }
            return leaf
        }
    }

    func splittingPane(
        id targetID: UUID,
        axis: SplitAxis,
        placement: SplitPlacement = .after,
        newPane: WorkspacePaneState,
        splitID: UUID = UUID(),
        ratio: Double = 0.5
    ) -> SplitNode {
        switch self {
        case .leaf(let pane):
            guard pane.id == targetID else { return self }
            let firstLeaf: SplitNode = placement == .before ? .leaf(newPane) : .leaf(pane)
            let secondLeaf: SplitNode = placement == .before ? .leaf(pane) : .leaf(newPane)
            return .split(
                id: splitID,
                axis: axis,
                ratio: Self.clampedRatio(ratio),
                first: firstLeaf,
                second: secondLeaf
            )
        case .split(let id, let existingAxis, let existingRatio, let first, let second):
            return .split(
                id: id,
                axis: existingAxis,
                ratio: existingRatio,
                first: first.splittingPane(id: targetID, axis: axis, placement: placement, newPane: newPane, splitID: splitID, ratio: ratio),
                second: second.splittingPane(id: targetID, axis: axis, placement: placement, newPane: newPane, splitID: splitID, ratio: ratio)
            )
        }
    }

    func removingPane(id targetID: UUID) -> (node: SplitNode?, fallbackFocusID: UUID?) {
        switch self {
        case .leaf(let pane):
            if pane.id == targetID {
                return (nil, nil)
            }
            return (self, nil)
        case .split(let id, let axis, let ratio, let first, let second):
            if first.containsPane(id: targetID) {
                let result = first.removingPane(id: targetID)
                if let remainingFirst = result.node {
                    return (
                        .split(id: id, axis: axis, ratio: ratio, first: remainingFirst, second: second),
                        result.fallbackFocusID ?? remainingFirst.lastLeafID
                    )
                } else {
                    return (second, second.firstLeafID)
                }
            }
            if second.containsPane(id: targetID) {
                let result = second.removingPane(id: targetID)
                if let remainingSecond = result.node {
                    return (
                        .split(id: id, axis: axis, ratio: ratio, first: first, second: remainingSecond),
                        result.fallbackFocusID ?? remainingSecond.firstLeafID
                    )
                } else {
                    return (first, first.lastLeafID)
                }
            }
            return (self, nil)
        }
    }

    func updatingRatio(splitID targetID: UUID, ratio newRatio: Double) -> SplitNode {
        switch self {
        case .leaf:
            return self
        case .split(let id, let axis, let ratio, let first, let second):
            let resolvedRatio = (id == targetID) ? Self.clampedRatio(newRatio) : ratio
            return .split(
                id: id,
                axis: axis,
                ratio: resolvedRatio,
                first: first.updatingRatio(splitID: targetID, ratio: newRatio),
                second: second.updatingRatio(splitID: targetID, ratio: newRatio)
            )
        }
    }

    /// Computes effective split sizes along an axis, respecting minimum readable pane dimensions when space allows.
    static func resolvedChildLengths(
        totalLength: CGFloat,
        ratio: Double,
        minChildLength: CGFloat
    ) -> (first: CGFloat, second: CGFloat) {
        let usable = max(0, totalLength - dividerThickness)
        guard usable > 0 else { return (0, 0) }
        if usable <= minChildLength * 2 {
            let half = usable / 2
            return (half, usable - half)
        }
        let minAllowed = minChildLength
        let maxAllowed = usable - minChildLength
        let desired = usable * CGFloat(clampedRatio(ratio))
        let first = min(max(desired, minAllowed), maxAllowed)
        return (first, usable - first)
    }

    func layoutFrames(
        in rect: CGRect,
        minWidth: CGFloat = SplitNode.minPaneWidth,
        minHeight: CGFloat = SplitNode.minPaneHeight
    ) -> [UUID: CGRect] {
        switch self {
        case .leaf(let pane):
            return [pane.id: rect]
        case .split(_, let axis, let ratio, let first, let second):
            switch axis {
            case .vertical:
                let lengths = Self.resolvedChildLengths(
                    totalLength: rect.width,
                    ratio: ratio,
                    minChildLength: minWidth
                )
                let firstRect = CGRect(x: rect.minX, y: rect.minY, width: lengths.first, height: rect.height)
                let secondRect = CGRect(
                    x: rect.minX + lengths.first + Self.dividerThickness,
                    y: rect.minY,
                    width: lengths.second,
                    height: rect.height
                )
                return first.layoutFrames(in: firstRect, minWidth: minWidth, minHeight: minHeight)
                    .merging(second.layoutFrames(in: secondRect, minWidth: minWidth, minHeight: minHeight)) { _, new in new }
            case .horizontal:
                let lengths = Self.resolvedChildLengths(
                    totalLength: rect.height,
                    ratio: ratio,
                    minChildLength: minHeight
                )
                let firstRect = CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: lengths.first)
                let secondRect = CGRect(
                    x: rect.minX,
                    y: rect.minY + lengths.first + Self.dividerThickness,
                    width: rect.width,
                    height: lengths.second
                )
                return first.layoutFrames(in: firstRect, minWidth: minWidth, minHeight: minHeight)
                    .merging(second.layoutFrames(in: secondRect, minWidth: minWidth, minHeight: minHeight)) { _, new in new }
            }
        }
    }

    func canSplit(
        paneID: UUID,
        axis: SplitAxis,
        in containerSize: CGSize,
        minWidth: CGFloat = SplitNode.minPaneWidth,
        minHeight: CGFloat = SplitNode.minPaneHeight
    ) -> Bool {
        guard containerSize.width > 0, containerSize.height > 0 else { return true }
        let frames = layoutFrames(
            in: CGRect(origin: .zero, size: containerSize),
            minWidth: minWidth,
            minHeight: minHeight
        )
        guard let targetFrame = frames[paneID] else { return false }
        switch axis {
        case .vertical:
            return (targetFrame.width - Self.dividerThickness) >= minWidth * 2
        case .horizontal:
            return (targetFrame.height - Self.dividerThickness) >= minHeight * 2
        }
    }
}

struct WorkspaceTab: Equatable, Identifiable {
    let id: UUID
    var root: SplitNode
    var activePaneID: UUID

    init(
        id: UUID = UUID(),
        root: SplitNode,
        activePaneID: UUID? = nil
    ) {
        self.id = id
        self.root = root
        if let activePaneID, root.containsPane(id: activePaneID) {
            self.activePaneID = activePaneID
        } else {
            self.activePaneID = root.firstLeafID
        }
    }

    init(
        id: UUID = UUID(),
        selection: WorkspaceSidebarSelection = .home,
        pendingAutoFocusPath: String? = nil
    ) {
        let pane = WorkspacePaneState(
            selection: selection,
            pendingAutoFocusPath: pendingAutoFocusPath
        )
        self.id = id
        self.root = .leaf(pane)
        self.activePaneID = pane.id
    }

    var paneCount: Int {
        root.paneCount
    }

    var activePane: WorkspacePaneState {
        root.pane(id: activePaneID) ?? root.allLeaves[0]
    }

    @MainActor
    func displayTitle(using store: WorkspaceStore) -> String {
        let base = activePane.displayTitle(using: store)
        if paneCount > 1 {
            return "\(base) (\(paneCount))"
        }
        return base
    }
}

// MARK: - Persistence Models

indirect enum PersistedSplitNode: Codable, Equatable {
    case leaf(id: UUID, selection: WorkspaceSidebarSelection, webTitle: String? = nil)
    case split(id: UUID, axis: SplitAxis, ratio: Double, first: PersistedSplitNode, second: PersistedSplitNode)

    private enum CodingKeys: String, CodingKey {
        case kind
        case id
        case selection
        case webTitle
        case axis
        case ratio
        case first
        case second
    }

    private enum Kind: String, Codable {
        case leaf
        case split
    }

    private static func cleanedWebTitle(_ raw: String?, for selection: WorkspaceSidebarSelection) -> String? {
        guard selection.isWeb else { return nil }
        let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (trimmed?.isEmpty == false) ? trimmed : nil
    }

    init(from node: SplitNode) {
        switch node {
        case .leaf(let pane):
            let persisted = pane.selection.persistedSelection
            self = .leaf(
                id: pane.id,
                selection: persisted,
                webTitle: Self.cleanedWebTitle(pane.webTitle, for: persisted)
            )
        case .split(let id, let axis, let ratio, let first, let second):
            self = .split(
                id: id,
                axis: axis,
                ratio: SplitNode.clampedRatio(ratio),
                first: PersistedSplitNode(from: first),
                second: PersistedSplitNode(from: second)
            )
        }
    }

    func toSplitNode() -> SplitNode {
        switch self {
        case .leaf(let id, let selection, let webTitle):
            let persisted = selection.persistedSelection
            return .leaf(WorkspacePaneState(
                id: id,
                selection: persisted,
                webTitle: Self.cleanedWebTitle(webTitle, for: persisted)
            ))
        case .split(let id, let axis, let ratio, let first, let second):
            return .split(
                id: id,
                axis: axis,
                ratio: SplitNode.clampedRatio(ratio),
                first: first.toSplitNode(),
                second: second.toSplitNode()
            )
        }
    }

    func mappingLeaves(
        _ transform: (UUID, WorkspaceSidebarSelection, String?) -> PersistedSplitNode
    ) -> PersistedSplitNode {
        switch self {
        case .leaf(let id, let selection, let webTitle):
            return transform(id, selection, webTitle)
        case .split(let id, let axis, let ratio, let first, let second):
            return .split(
                id: id,
                axis: axis,
                ratio: ratio,
                first: first.mappingLeaves(transform),
                second: second.mappingLeaves(transform)
            )
        }
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try container.decode(Kind.self, forKey: .kind)
        let id = try container.decode(UUID.self, forKey: .id)
        switch kind {
        case .leaf:
            let selection = try container.decode(WorkspaceSidebarSelection.self, forKey: .selection)
            let directTitle = try container.decodeIfPresent(String.self, forKey: .webTitle)
            self = .leaf(
                id: id,
                selection: selection,
                webTitle: Self.cleanedWebTitle(directTitle, for: selection)
            )
        case .split:
            let axis = try container.decode(SplitAxis.self, forKey: .axis)
            let ratio = try container.decode(Double.self, forKey: .ratio)
            let first = try container.decode(PersistedSplitNode.self, forKey: .first)
            let second = try container.decode(PersistedSplitNode.self, forKey: .second)
            self = .split(
                id: id,
                axis: axis,
                ratio: SplitNode.clampedRatio(ratio),
                first: first,
                second: second
            )
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .leaf(let id, let selection, let webTitle):
            let persisted = selection.persistedSelection
            try container.encode(Kind.leaf, forKey: .kind)
            try container.encode(id, forKey: .id)
            try container.encode(persisted, forKey: .selection)
            try container.encodeIfPresent(Self.cleanedWebTitle(webTitle, for: persisted), forKey: .webTitle)
        case .split(let id, let axis, let ratio, let first, let second):
            try container.encode(Kind.split, forKey: .kind)
            try container.encode(id, forKey: .id)
            try container.encode(axis, forKey: .axis)
            try container.encode(SplitNode.clampedRatio(ratio), forKey: .ratio)
            try container.encode(first, forKey: .first)
            try container.encode(second, forKey: .second)
        }
    }
}

struct PersistedWorkspaceTab: Codable, Equatable {
    var id: UUID
    var activePaneID: UUID
    var root: PersistedSplitNode

    init(id: UUID, activePaneID: UUID, root: PersistedSplitNode) {
        self.id = id
        self.activePaneID = activePaneID
        self.root = root
    }

    init(from tab: WorkspaceTab) {
        self.id = tab.id
        self.activePaneID = tab.activePaneID
        self.root = PersistedSplitNode(from: tab.root)
    }

    func toWorkspaceTab() -> WorkspaceTab {
        WorkspaceTab(id: id, root: root.toSplitNode(), activePaneID: activePaneID)
    }
}

struct WorkspaceLayoutID: RawRepresentable, Codable, Equatable, Hashable, Sendable, Identifiable {
    static let `default` = WorkspaceLayoutID(rawValue: "default")

    let rawValue: String

    var id: String { rawValue }

    var isDefault: Bool {
        rawValue == Self.default.rawValue
    }

    init(rawValue: String) {
        let normalized = rawValue.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        self.rawValue = Self.isValid(normalized) ? normalized : Self.default.rawValue
    }

    init?(validated raw: String) {
        let normalized = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard Self.isValid(normalized) else { return nil }
        self.rawValue = normalized
    }

    static func generate() -> WorkspaceLayoutID {
        WorkspaceLayoutID(rawValue: UUID().uuidString.lowercased())
    }

    private static func isValid(_ value: String) -> Bool {
        guard !value.isEmpty, value.count <= 64 else { return false }
        return value.unicodeScalars.allSatisfy { scalar in
            (scalar.value >= 97 && scalar.value <= 122) // a-z
                || (scalar.value >= 48 && scalar.value <= 57) // 0-9
                || scalar == "-"
        }
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        guard let valid = WorkspaceLayoutID(validated: raw) else {
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Invalid WorkspaceLayoutID '\(raw)'"
            )
        }
        self = valid
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

struct WorkspaceLayoutDefinition: Codable, Equatable, Hashable, Identifiable, Sendable {
    let id: WorkspaceLayoutID
    var order: UInt32
    var name: String
    var icon: String?
    var rootPaths: [String]
    var pinnedPaths: [String]

    static func makeDefault(pinnedPaths: [String] = []) -> WorkspaceLayoutDefinition {
        WorkspaceLayoutDefinition(
            id: .default,
            order: 0,
            name: "Default",
            icon: nil,
            rootPaths: [],
            pinnedPaths: pinnedPaths
        )
    }

    var scope: WorkspaceLayoutScope {
        WorkspaceLayoutScope(layoutID: id, rootPaths: rootPaths)
    }
}

struct WorkspaceLayoutScope: Equatable, Hashable, Sendable {
    static let fullVault = WorkspaceLayoutScope(layoutID: .default, rootPaths: [])

    let layoutID: WorkspaceLayoutID
    let rootPaths: [String]

    init(layoutID: WorkspaceLayoutID, rootPaths: [String]) {
        self.layoutID = layoutID
        if layoutID.isDefault {
            self.rootPaths = []
        } else {
            var seen = Set<String>()
            var cleaned: [String] = []
            for raw in rootPaths {
                guard let normalized = Self.rootScopePath(from: raw) else { continue }
                let lower = normalized.lowercased()
                if seen.insert(lower).inserted {
                    cleaned.append(normalized)
                }
            }
            self.rootPaths = cleaned
        }
    }

    var isFullVault: Bool {
        rootPaths.isEmpty
    }

    /// Validates and canonicalizes a non-root directory scope path, returning `nil` for the vault root.
    static func rootScopePath(from raw: String) -> String? {
        let canonical = CanonicalLogicalPath(raw)
        return canonical.isRoot ? nil : canonical.rawValue
    }

    func contains(path: String, in catalog: LogicalPathCatalog) -> Bool {
        if isFullVault { return true }
        let logical = CanonicalLogicalPath(catalog.logicalPath(forStorage: path))
        for root in rootPaths {
            let rootPath = CanonicalLogicalPath(root)
            if logical == rootPath || logical.rawValue.lowercased().hasPrefix("\(rootPath.rawValue.lowercased())/") {
                return true
            }
        }
        return false
    }

    func suggestedRootToAdd(forOutOfScopePath path: String, in catalog: LogicalPathCatalog) -> String? {
        if catalog.isFolderReadme(forStorage: path) {
            return Self.rootScopePath(from: catalog.logicalPath(forStorage: path))
        }
        guard let containing = catalog.containingDirectory(forStorage: path),
              !containing.isRoot else {
            return nil
        }
        return containing.rawValue
    }

    /// Boosts in-layout items ahead of out-of-scope items (or filters strictly to in-layout items)
    /// while preserving the caller's existing relative ranking within each partition.
    func applySearchOrdering<Item>(
        _ items: [Item],
        pathOf: (Item) -> String,
        in catalog: LogicalPathCatalog,
        strictOnly: Bool
    ) -> [Item] {
        applySearchOrdering(items, optionalPathOf: { pathOf($0) }, in: catalog, strictOnly: strictOnly)
    }

    /// Variant for heterogeneous result lists (e.g. Launcher commands + notes) where non-path items
    /// return `nil` from `optionalPathOf` and remain in the primary partition in both modes.
    func applySearchOrdering<Item>(
        _ items: [Item],
        optionalPathOf: (Item) -> String?,
        in catalog: LogicalPathCatalog,
        strictOnly: Bool
    ) -> [Item] {
        guard !isFullVault else { return items }
        var inScope: [Item] = []
        var outOfScope: [Item] = []
        inScope.reserveCapacity(items.count)
        for item in items {
            guard let path = optionalPathOf(item) else {
                inScope.append(item)
                continue
            }
            if contains(path: path, in: catalog) {
                inScope.append(item)
            } else if !strictOnly {
                outOfScope.append(item)
            }
        }
        return strictOnly ? inScope : (inScope + outOfScope)
    }
}

enum LayoutSearchScopeMode: String, CaseIterable, Identifiable, Equatable, Sendable {
    case allBoosted
    case inLayoutOnly

    var id: String { rawValue }
}

struct ActiveLayoutRegistry: Codable, Equatable, Sendable {
    var lastActiveLayoutID: WorkspaceLayoutID

    init(lastActiveLayoutID: WorkspaceLayoutID = .default) {
        self.lastActiveLayoutID = lastActiveLayoutID
    }
}

struct WorkspaceLayoutSnapshot: Codable, Equatable {
    static let currentVersion = 2

    var version: Int = Self.currentVersion
    var activeTabID: UUID
    var tabs: [PersistedWorkspaceTab]
    var expandedNodeIDs: [String]

    private enum CodingKeys: String, CodingKey {
        case version
        case activeTabID
        case tabs
        case expandedNodeIDs
    }

    init(
        version: Int = Self.currentVersion,
        activeTabID: UUID,
        tabs: [PersistedWorkspaceTab],
        expandedNodeIDs: [String] = []
    ) {
        self.version = version
        self.activeTabID = activeTabID
        self.tabs = tabs
        self.expandedNodeIDs = expandedNodeIDs
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let version = try container.decode(Int.self, forKey: .version)
        guard (1...Self.currentVersion).contains(version) else {
            throw DecodingError.dataCorruptedError(
                forKey: .version,
                in: container,
                debugDescription: "Unsupported WorkspaceLayoutSnapshot version \(version)"
            )
        }
        self.version = version
        self.activeTabID = try container.decode(UUID.self, forKey: .activeTabID)
        self.tabs = try container.decode([PersistedWorkspaceTab].self, forKey: .tabs)
        self.expandedNodeIDs = try container.decodeIfPresent([String].self, forKey: .expandedNodeIDs) ?? []
    }
}

extension WorkspaceSidebarSelection {
    func remappedForMovedPaths(_ lowerMap: [String: String]) -> WorkspaceSidebarSelection? {
        guard case .note(let path) = self,
              let remapped = lowerMap[path.lowercased()],
              remapped != path else {
            return nil
        }
        return .note(path: remapped)
    }

    func isDeleted(in lowerDeleted: Set<String>) -> Bool {
        guard case .note(let path) = self else { return false }
        return lowerDeleted.contains(path.lowercased())
    }
}

struct DetachedWindowTarget: Codable, Equatable, Hashable, Sendable {
    let id: UUID
    let location: WorkspaceLocation
    let selection: WorkspaceSidebarSelection
    let webTitle: String?
    let autoFocus: Bool
    let draft: NewNoteDraft?

    init(
        id: UUID = UUID(),
        location: WorkspaceLocation,
        sidebarSelection: WorkspaceSidebarSelection,
        webTitle: String? = nil,
        autoFocus: Bool = false
    ) {
        self.id = id
        self.location = location
        if case .newDraft(let draft) = sidebarSelection {
            self.selection = .home
            self.webTitle = nil
            self.autoFocus = true
            self.draft = draft
        } else {
            let persisted = sidebarSelection.persistedSelection
            self.selection = persisted
            let cleanedTitle = webTitle?.trimmingCharacters(in: .whitespacesAndNewlines)
            self.webTitle = persisted.isWeb && cleanedTitle?.isEmpty == false ? cleanedTitle : nil
            self.autoFocus = autoFocus
            self.draft = nil
        }
    }

    var resolvedSidebarSelection: WorkspaceSidebarSelection {
        if let draft {
            return .newDraft(draft)
        }
        return selection.persistedSelection
    }
}
