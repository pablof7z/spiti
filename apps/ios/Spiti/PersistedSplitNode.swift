import Foundation

// MARK: - Persistence Models

indirect enum PersistedSplitNode: Codable, Equatable {
    case leaf(
        id: UUID,
        selection: WorkspaceSidebarSelection,
        webTitle: String? = nil,
        targetName: String? = nil
    )
    case split(id: UUID, axis: SplitAxis, ratio: Double, first: PersistedSplitNode, second: PersistedSplitNode)

    private enum CodingKeys: String, CodingKey {
        case kind
        case id
        case selection
        case webTitle
        case targetName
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

    private static func cleanedTargetName(_ raw: String?) -> String? {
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
                webTitle: Self.cleanedWebTitle(pane.webTitle, for: persisted),
                targetName: Self.cleanedTargetName(pane.targetName)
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
        case .leaf(let id, let selection, let webTitle, let targetName):
            let persisted = selection.persistedSelection
            return .leaf(WorkspacePaneState(
                id: id,
                selection: persisted,
                webTitle: Self.cleanedWebTitle(webTitle, for: persisted),
                targetName: Self.cleanedTargetName(targetName)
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
        case .leaf(let id, let selection, let webTitle, _):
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
            let targetName = try container.decodeIfPresent(String.self, forKey: .targetName)
            self = .leaf(
                id: id,
                selection: selection,
                webTitle: Self.cleanedWebTitle(directTitle, for: selection),
                targetName: Self.cleanedTargetName(targetName)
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
        case .leaf(let id, let selection, let webTitle, let targetName):
            let persisted = selection.persistedSelection
            try container.encode(Kind.leaf, forKey: .kind)
            try container.encode(id, forKey: .id)
            try container.encode(persisted, forKey: .selection)
            try container.encodeIfPresent(Self.cleanedWebTitle(webTitle, for: persisted), forKey: .webTitle)
            try container.encodeIfPresent(Self.cleanedTargetName(targetName), forKey: .targetName)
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
