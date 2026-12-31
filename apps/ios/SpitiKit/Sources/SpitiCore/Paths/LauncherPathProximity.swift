import Foundation

/// Pure hierarchical proximity between a candidate path/folder and an anchor directory
/// (`activeFolder` at root, or the active `Tab` scope directory when scoped).
public struct LauncherPathProximity: Equatable, Comparable, Sendable {
    /// Proximity bands ordered from closest to furthest:
    /// - 0: exact anchor directory (current parent folder) or direct ancestor folder
    /// - 1: direct child/sibling note inside anchor directory
    /// - 2: same project / nearby subtree (shared LCA depth >= 2, or >= 1 for top-level anchors)
    /// - 3: unrelated branch or non-path item
    public let band: Int
    /// Shortest-path directory hops between anchor and candidate (lower is closer).
    public let treeDistance: Int
    /// Depth of the lowest common ancestor (higher is closer).
    public let lcaDepth: Int

    public static let unrelated = LauncherPathProximity(band: 3, treeDistance: Int.max, lcaDepth: 0)

    public static func < (lhs: LauncherPathProximity, rhs: LauncherPathProximity) -> Bool {
        if lhs.band != rhs.band { return lhs.band < rhs.band }
        if lhs.treeDistance != rhs.treeDistance { return lhs.treeDistance < rhs.treeDistance }
        return lhs.lcaDepth > rhs.lcaDepth
    }

    public static func compute(
        anchorSegments: [Substring],
        candidateDir: String,
        isFolderCandidate: Bool
    ) -> LauncherPathProximity {
        let candSegments = candidateDir.split(separator: "/")
        if anchorSegments.isEmpty {
            let depth = candSegments.count + (isFolderCandidate ? 0 : 1)
            return LauncherPathProximity(band: 3, treeDistance: depth, lcaDepth: 0)
        }
        var lca = 0
        let minCount = min(anchorSegments.count, candSegments.count)
        while lca < minCount && anchorSegments[lca].caseInsensitiveCompare(candSegments[lca]) == .orderedSame {
            lca += 1
        }
        let hopsUp = anchorSegments.count - lca
        let hopsDown = candSegments.count - lca
        let distance = hopsUp + hopsDown

        if isFolderCandidate && hopsDown == 0 && lca == candSegments.count && lca > 0 {
            return LauncherPathProximity(band: 0, treeDistance: hopsUp, lcaDepth: lca)
        }
        if hopsUp == 0 && hopsDown == 0 {
            return LauncherPathProximity(band: 1, treeDistance: 0, lcaDepth: lca)
        }
        let projectThreshold = anchorSegments.count >= 2 ? 2 : 1
        if lca >= projectThreshold {
            return LauncherPathProximity(band: 2, treeDistance: distance, lcaDepth: lca)
        }
        return LauncherPathProximity(band: 3, treeDistance: distance + (isFolderCandidate ? 0 : 1), lcaDepth: lca)
    }

    public init(
        band: Int,
        treeDistance: Int,
        lcaDepth: Int
    ) {
        self.band = band
        self.treeDistance = treeDistance
        self.lcaDepth = lcaDepth
    }
}
