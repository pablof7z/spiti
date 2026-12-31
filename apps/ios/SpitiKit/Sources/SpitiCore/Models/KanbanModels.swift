import Foundation
import SpitiExtensionPoints

public enum KanbanColumnColor: String, Codable, CaseIterable, Identifiable, Hashable, Sendable {
    case blue
    case indigo
    case purple
    case pink
    case red
    case orange
    case yellow
    case green
    case teal
    case slate

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .blue: return "Blue"
        case .indigo: return "Indigo"
        case .purple: return "Purple"
        case .pink: return "Pink"
        case .red: return "Red"
        case .orange: return "Orange"
        case .yellow: return "Yellow"
        case .green: return "Green"
        case .teal: return "Teal"
        case .slate: return "Slate"
        }
    }
}

/// Writable mutations derived from a Kanban column's `FilterGroup` when moving or creating a card.
public enum KanbanColumnWriteAction: Equatable, Hashable, Sendable {
    case setProperty(key: String, value: String)
    case removeProperty(key: String)
    case setPropertyToCurrentUser(key: String)
    case addTags([String])
    case moveToDirectory(String)
}

public enum KanbanChildNotesMode: String, Codable, CaseIterable, Identifiable, Hashable, Sendable {
    case separate
    case grouped
    case hidden

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .separate: return "Separate"
        case .grouped: return "Grouped"
        case .hidden: return "Hidden"
        }
    }

    public var accessibilityDescription: String {
        switch self {
        case .separate:
            return "Separate cards. Every matching nested note appears as its own card in its column."
        case .grouped:
            return "Grouped under parent. Direct matching child notes attach as compact rows at the bottom of their parent card."
        case .hidden:
            return "Hidden. Matching child notes are omitted and only top-level matching notes appear as cards."
        }
    }

    public init(from decoder: Decoder) throws {
        let single = try decoder.singleValueContainer()
        let raw = try single.decode(String.self)
        if let parsed = KanbanChildNotesMode(rawValue: raw) {
            self = parsed
            return
        }
        if decoder.requiresCanonicalViewQuery {
            throw ViewQueryError.invalid("Unknown Kanban childNotes mode '\(raw)'. Use separate, grouped, or hidden.")
        }
        self = .separate
    }

    public func encode(to encoder: Encoder) throws {
        var single = encoder.singleValueContainer()
        try single.encode(rawValue)
    }
}

public struct KanbanColumn: Codable, Equatable, Hashable, Identifiable, Sendable {
    public var id: String
    public var title: String
    public var color: KanbanColumnColor
    public var startsFolded: Bool
    public var isFallback: Bool
    public var filter: FilterGroup
    public var childPropertyKey: String?

    public init(
        id: String = UUID().uuidString,
        title: String,
        color: KanbanColumnColor = .blue,
        startsFolded: Bool = false,
        isFallback: Bool = false,
        filter: FilterGroup = FilterGroup(),
        childPropertyKey: String? = nil
    ) {
        self.id = id
        self.title = title
        self.color = color
        self.startsFolded = startsFolded
        self.isFallback = isFallback
        self.filter = isFallback ? FilterGroup() : filter
        self.childPropertyKey = Self.normalizedChildPropertyKey(childPropertyKey)
    }

    private enum CodingKeys: String, CodingKey, CaseIterable {
        case id
        case title
        case color
        case startsFolded
        case isFallback
        case filter
        case childPropertyKey
    }

    public init(from decoder: Decoder) throws {
        try decoder.rejectUnknownViewFields(CodingKeys.allCases.map(\.stringValue))
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
        color = try c.decode(KanbanColumnColor.self, forKey: .color)
        startsFolded = try c.decodeIfPresent(Bool.self, forKey: .startsFolded) ?? false
        isFallback = try c.decodeIfPresent(Bool.self, forKey: .isFallback) ?? false
        let decodedFilter = try c.decodeIfPresent(FilterGroup.self, forKey: .filter) ?? FilterGroup()
        filter = isFallback ? FilterGroup() : decodedFilter
        childPropertyKey = Self.normalizedChildPropertyKey(
            try c.decodeIfPresent(String.self, forKey: .childPropertyKey)
        )
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(title, forKey: .title)
        try c.encode(color, forKey: .color)
        try c.encode(startsFolded, forKey: .startsFolded)
        if isFallback {
            try c.encode(true, forKey: .isFallback)
        }
        if !isFallback, !filter.children.isEmpty {
            try c.encode(filter, forKey: .filter)
        }
        if let key = trimmedChildPropertyKey {
            try c.encode(key, forKey: .childPropertyKey)
        }
    }

    public static func == (lhs: KanbanColumn, rhs: KanbanColumn) -> Bool {
        lhs.id == rhs.id
            && lhs.title == rhs.title
            && lhs.color == rhs.color
            && lhs.startsFolded == rhs.startsFolded
            && lhs.isFallback == rhs.isFallback
            && lhs.childPropertyKey == rhs.childPropertyKey
            && lhs.filter.semanticallyEquals(rhs.filter)
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(id)
        hasher.combine(title)
        hasher.combine(color)
        hasher.combine(startsFolded)
        hasher.combine(isFallback)
        hasher.combine(childPropertyKey)
        filter.hashSemantically(into: &hasher)
    }

    public static func normalizedChildPropertyKey(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    public var trimmedChildPropertyKey: String? {
        Self.normalizedChildPropertyKey(childPropertyKey)
    }

    public var trimmedTitle: String {
        title.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public var hasMatchingCriteria: Bool {
        !isFallback && !filter.children.isEmpty
    }

    public var isValid: Bool {
        guard !trimmedTitle.isEmpty else { return false }
        if isFallback { return true }
        return !filter.children.isEmpty
    }

    public var acceptsCardDrop: Bool {
        !isFallback && !extractWriteActions().isEmpty
    }

    public static func defaultFallback(startsFolded: Bool = false) -> KanbanColumn {
        KanbanColumn(
            id: KanbanBoardConfig.maybeColumnID,
            title: "Maybe?",
            color: .indigo,
            startsFolded: startsFolded,
            isFallback: true,
            filter: FilterGroup()
        )
    }

    /// Delegates to canonical Rust `ViewEngine` (`extract_kanban_write_actions`).
    public func extractWriteActions() -> [KanbanColumnWriteAction] {
        ViewEngineBridge.extractKanbanWriteActions(for: self)
    }
}

public struct KanbanBoardConfig: Codable, Equatable, Hashable, Sendable {
    public static let maybeColumnID = "__maybe__"
    public static let defaultNotNowID = "not-now"
    public static let defaultDoneID = "done"
    public static let openTargetCapabilities: OpenTargetCapabilities = KanbanOpenTargets.capabilities

    public var columns: [KanbanColumn]
    public var childNotes: KanbanChildNotesMode
    public var openTarget: DispositionKind

    public init(
        columns: [KanbanColumn],
        childNotes: KanbanChildNotesMode = .separate,
        openTarget: DispositionKind = KanbanOpenTargets.defaultDisposition
    ) {
        self.columns = columns
        self.childNotes = childNotes
        self.openTarget = Self.openTargetCapabilities.supports(openTarget)
            ? openTarget
            : KanbanOpenTargets.defaultDisposition
    }

    private enum CodingKeys: String, CodingKey, CaseIterable {
        case columns
        case childNotes
        case openTarget
    }

    public init(from decoder: Decoder) throws {
        try decoder.rejectUnknownViewFields(CodingKeys.allCases.map(\.stringValue))
        let c = try decoder.container(keyedBy: CodingKeys.self)
        columns = try c.decode([KanbanColumn].self, forKey: .columns)
        childNotes = try c.decodeIfPresent(KanbanChildNotesMode.self, forKey: .childNotes) ?? .separate
        if let rawTarget = try c.decodeIfPresent(String.self, forKey: .openTarget) {
            guard let parsed = DispositionKind(wireValue: rawTarget),
                  Self.openTargetCapabilities.supports(parsed) else {
                let allowed = KanbanOpenTargets.allowed.map(\.wireValue).joined(separator: ", ")
                throw ViewQueryError.invalid("Unsupported Kanban openTarget '\(rawTarget)'. Use one of: \(allowed).")
            }
            openTarget = parsed
        } else {
            openTarget = KanbanOpenTargets.defaultDisposition
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(columns, forKey: .columns)
        if childNotes != .separate {
            try c.encode(childNotes, forKey: .childNotes)
        }
        if openTarget != KanbanOpenTargets.defaultDisposition {
            try c.encode(openTarget.wireValue, forKey: .openTarget)
        }
    }

    public mutating func setColumnFolded(_ folded: Bool, forBucketID bucketID: String) {
        if let idx = columns.firstIndex(where: { $0.id == bucketID }) {
            columns[idx].startsFolded = folded
        }
    }

    @discardableResult
    public mutating func moveColumn(id sourceID: String, toPositionOf targetID: String) -> Bool {
        guard sourceID != targetID,
              let fromIndex = columns.firstIndex(where: { $0.id == sourceID }),
              let toIndex = columns.firstIndex(where: { $0.id == targetID }) else {
            return false
        }
        let moved = columns.remove(at: fromIndex)
        columns.insert(moved, at: toIndex)
        return true
    }

    @discardableResult
    public mutating func reorderColumns(to orderedIDs: [String]) -> Bool {
        let byID = Dictionary(uniqueKeysWithValues: columns.map { ($0.id, $0) })
        var seen: Set<String> = []
        var reordered: [KanbanColumn] = []
        reordered.reserveCapacity(columns.count)
        for id in orderedIDs where seen.insert(id).inserted {
            if let column = byID[id] {
                reordered.append(column)
            }
        }
        for column in columns where !seen.contains(column.id) {
            reordered.append(column)
        }
        guard reordered.map(\.id) != columns.map(\.id) else { return false }
        columns = reordered
        return true
    }

    public static var fizzyDefaults: KanbanBoardConfig {
        KanbanBoardConfig(
            columns: [
                KanbanColumn(
                    id: defaultNotNowID,
                    title: "Not Now",
                    color: .slate,
                    startsFolded: true,
                    filter: FilterGroup(children: [
                        .rule(FilterRule(id: "not-now-status", field: .property("status"), op: .equals, value: .string("not-now")))
                    ])
                ),
                .defaultFallback(startsFolded: false),
                KanbanColumn(
                    id: defaultDoneID,
                    title: "Done",
                    color: .green,
                    startsFolded: true,
                    filter: FilterGroup(children: [
                        .rule(FilterRule(id: "done-status", field: .property("status"), op: .equals, value: .string("done")))
                    ])
                )
            ]
        )
    }
}

public struct KanbanChildCardItem: Equatable, Identifiable {
    public let entry: WorkspaceEntrySummary
    public let propertyValue: String?

    public var id: String { entry.id }

    public init(
        entry: WorkspaceEntrySummary,
        propertyValue: String?
    ) {
        self.entry = entry
        self.propertyValue = propertyValue
    }
}

public struct KanbanCardItem: Equatable, Identifiable {
    public let entry: WorkspaceEntrySummary
    public let children: [KanbanChildCardItem]

    public var id: String { entry.id }

    public init(
        entry: WorkspaceEntrySummary,
        children: [KanbanChildCardItem]
    ) {
        self.entry = entry
        self.children = children
    }
}

public struct KanbanColumnBucket: Equatable, Identifiable {
    public let id: String
    public let column: KanbanColumn?
    public let title: String
    public let color: KanbanColumnColor
    public let isCatchAll: Bool
    public let startsFolded: Bool
    public let cards: [KanbanCardItem]

    public var entries: [WorkspaceEntrySummary] {
        cards.map(\.entry)
    }

    public init(
        id: String,
        column: KanbanColumn?,
        title: String,
        color: KanbanColumnColor,
        isCatchAll: Bool,
        startsFolded: Bool,
        cards: [KanbanCardItem]
    ) {
        self.id = id
        self.column = column
        self.title = title
        self.color = color
        self.isCatchAll = isCatchAll
        self.startsFolded = startsFolded
        self.cards = cards
    }

    public init(
        id: String,
        column: KanbanColumn?,
        title: String,
        color: KanbanColumnColor,
        isCatchAll: Bool,
        startsFolded: Bool,
        entries: [WorkspaceEntrySummary]
    ) {
        self.init(
            id: id,
            column: column,
            title: title,
            color: color,
            isCatchAll: isCatchAll,
            startsFolded: startsFolded,
            cards: entries.map { KanbanCardItem(entry: $0, children: []) }
        )
    }
}

public struct KanbanBoardResult: Equatable {
    public let buckets: [KanbanColumnBucket]
    public let totalVisibleCount: Int

    public static let empty = KanbanBoardResult(buckets: [], totalVisibleCount: 0)

    public init(
        buckets: [KanbanColumnBucket],
        totalVisibleCount: Int
    ) {
        self.buckets = buckets
        self.totalVisibleCount = totalVisibleCount
    }
}

/// Static satisfiability validator for Kanban column rules against a resolved view's `where` filter.
/// Validation delegates to canonical Rust `ViewEngine` (`validate_kanban_columns`).
public enum KanbanColumnValidator {
    private static let maxDNFBranches = 64

    public static func validate(
        columns: [KanbanColumn],
        against viewFilter: FilterGroup
    ) -> [String: String] {
        ViewEngineBridge.validateKanbanColumns(columns, against: viewFilter)
    }

    public static func validate(
        column: KanbanColumn,
        against viewFilter: FilterGroup
    ) -> String? {
        ViewEngineBridge.validateKanbanColumns([column], against: viewFilter)[column.id]
    }

    public static func bestSatisfiableBranch(
        for column: KanbanColumn?,
        in viewFilter: FilterGroup
    ) -> [FilterRule]? {
        guard let branches = expandDNF(viewFilter, limit: maxDNFBranches), !branches.isEmpty else {
            return nil
        }
        let satisfiable: [[FilterRule]]
        if let column {
            satisfiable = branches.filter { branch in
                let branchFilter = FilterGroup(id: "branch", match: .all, children: branch.map(FilterNode.rule))
                return ViewEngineBridge.validateKanbanColumns([column], against: branchFilter)[column.id] == nil
            }
        } else {
            satisfiable = branches
        }
        guard !satisfiable.isEmpty else { return nil }

        return satisfiable.min { lhs, rhs in
            let lhsPathCount = lhs.filter { $0.field == .path && ($0.op == .startsWith || $0.op == .equals || $0.op == .inList) }.count
            let rhsPathCount = rhs.filter { $0.field == .path && ($0.op == .startsWith || $0.op == .equals || $0.op == .inList) }.count
            if lhsPathCount != rhsPathCount {
                return lhsPathCount < rhsPathCount
            }
            return lhs.count < rhs.count
        }
    }

    private static func expandDNF(_ group: FilterGroup, limit: Int) -> [[FilterRule]]? {
        guard !group.children.isEmpty else { return [[]] }
        switch group.match {
        case .any:
            var result: [[FilterRule]] = []
            for child in group.children {
                guard let childBranches = expandChild(child, limit: limit) else { return nil }
                result.append(contentsOf: childBranches)
                if result.count > limit { return nil }
            }
            return result
        case .all:
            var acc: [[FilterRule]] = [[]]
            for child in group.children {
                guard let childBranches = expandChild(child, limit: limit) else { return nil }
                var next: [[FilterRule]] = []
                next.reserveCapacity(min(limit, acc.count * childBranches.count))
                for lhs in acc {
                    for rhs in childBranches {
                        next.append(lhs + rhs)
                        if next.count > limit { return nil }
                    }
                }
                acc = next
            }
            return acc
        }
    }

    private static func expandChild(_ node: FilterNode, limit: Int) -> [[FilterRule]]? {
        switch node {
        case .rule(let rule):
            return [[rule]]
        case .group(let group):
            return expandDNF(group, limit: limit)
        }
    }
}
