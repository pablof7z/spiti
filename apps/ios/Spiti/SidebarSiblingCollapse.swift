import Foundation
import UIKit

// MARK: - Sibling Collapsing Partition

extension WorkspaceSidebarTree {
    /// Sibling/item count above which inactive items auto-collapse (<= 50 never collapses).
    static let siblingCollapseTriggerCount = 50
    /// Default number of leading items kept visible alongside active/unread/recent items when collapsed.
    static let siblingCollapseKeepCount = 5

    struct SiblingDisplayPartition: Equatable {
        let visibleNodes: [WorkspaceSidebarNode]
        let collapsedCount: Int
        let activeRescuedPathsLower: Set<String>

        init(
            visibleNodes: [WorkspaceSidebarNode],
            collapsedCount: Int,
            activeRescuedPathsLower: Set<String> = []
        ) {
            self.visibleNodes = visibleNodes
            self.collapsedCount = collapsedCount
            self.activeRescuedPathsLower = activeRescuedPathsLower
        }
    }

    private enum SubtreeVisibilityReason {
        case hidden
        case activeOnly(Set<String>)
        case nonActive
    }

    /// Collapses inactive sibling nodes (both folders and leaves) when a parent has more than
    /// `siblingCollapseTriggerCount` (50) siblings and the user has not expanded them. The first
    /// `keepCount` (default 5) siblings plus any nodes that (themselves or via any descendant) are
    /// currently opened, recently opened, recently modified within `collapseWindow`, or have unread
    /// changes stay visible.
    static func partitionSiblingsForDisplay(
        _ nodes: [WorkspaceSidebarNode],
        isExpanded: Bool,
        collapseWindow: FolderCollapseWindow = .default,
        keepCount: Int = siblingCollapseKeepCount,
        activeNotePaths: Set<String>,
        recentlyOpenedAtByPath: [String: Date] = [:],
        unseenPaths: Set<String>,
        liveUpdatedAtForPath: ((String) -> Date?)? = nil,
        now: Date = Date()
    ) -> SiblingDisplayPartition {
        guard !isExpanded,
              nodes.count > siblingCollapseTriggerCount,
              let interval = collapseWindow.timeInterval else {
            return SiblingDisplayPartition(visibleNodes: nodes, collapsedCount: 0)
        }

        let recentCutoff = now.addingTimeInterval(-interval)
        var visible: [WorkspaceSidebarNode] = []
        visible.reserveCapacity(nodes.count)
        var collapsedCount = 0
        var activeRescued: Set<String> = []

        for (index, node) in nodes.enumerated() {
            if index < keepCount {
                visible.append(node)
                continue
            }
            switch subtreeVisibilityReason(
                node,
                activeNotePaths: activeNotePaths,
                recentlyOpenedAtByPath: recentlyOpenedAtByPath,
                unseenPaths: unseenPaths,
                liveUpdatedAtForPath: liveUpdatedAtForPath,
                recentCutoff: recentCutoff
            ) {
            case .nonActive:
                visible.append(node)
            case .activeOnly(let matchedActivePaths):
                visible.append(node)
                activeRescued.formUnion(matchedActivePaths)
            case .hidden:
                collapsedCount += 1
            }
        }

        return SiblingDisplayPartition(
            visibleNodes: visible,
            collapsedCount: collapsedCount,
            activeRescuedPathsLower: activeRescued
        )
    }

    private static func subtreeVisibilityReason(
        _ node: WorkspaceSidebarNode,
        activeNotePaths: Set<String>,
        recentlyOpenedAtByPath: [String: Date],
        unseenPaths: Set<String>,
        liveUpdatedAtForPath: ((String) -> Date?)?,
        recentCutoff: Date
    ) -> SubtreeVisibilityReason {
        let lowerPath = node.notePath.lowercased()
        let effectiveUpdatedAt: Date? = {
            let live = liveUpdatedAtForPath?(node.notePath)
            switch (node.updatedAt, live) {
            case (let a?, let b?): return max(a, b)
            case (let a?, nil): return a
            case (nil, let b?): return b
            case (nil, nil): return nil
            }
        }()
        if (recentlyOpenedAtByPath[lowerPath].map { $0 >= recentCutoff } ?? false)
            || unseenPaths.contains(lowerPath)
            || (effectiveUpdatedAt.map { $0 >= recentCutoff } ?? false) {
            return .nonActive
        }

        var matchedActivePaths: Set<String> = []
        if activeNotePaths.contains(lowerPath) {
            matchedActivePaths.insert(lowerPath)
        }
        if let children = node.children {
            for child in children {
                switch subtreeVisibilityReason(
                    child,
                    activeNotePaths: activeNotePaths,
                    recentlyOpenedAtByPath: recentlyOpenedAtByPath,
                    unseenPaths: unseenPaths,
                    liveUpdatedAtForPath: liveUpdatedAtForPath,
                    recentCutoff: recentCutoff
                ) {
                case .nonActive:
                    return .nonActive
                case .activeOnly(let childActive):
                    matchedActivePaths.formUnion(childActive)
                case .hidden:
                    break
                }
            }
        }
        return matchedActivePaths.isEmpty ? .hidden : .activeOnly(matchedActivePaths)
    }
}

// MARK: - Selection-Only Sidebar Snapshot Eligibility

extension WorkspaceSidebarOutlineController {
    func effectiveSnapshotNodeID(forLowerPath lowerPath: String) -> String? {
        guard let nodeID = nodeIDByLowerPath[lowerPath] else { return nil }
        guard isFlatForestMode else { return nodeID }
        if let root = displayedTree.first(where: { $0.id == nodeID }) {
            return root.id
        }
        return displayedTree.first(where: {
            WorkspaceSidebarTree.node(forNotePath: lowerPath, in: [$0]) != nil
        })?.id
    }

    func selectionAffectsLeafCollapse(
        previous: WorkspaceSidebarSelection?,
        next: WorkspaceSidebarSelection?
    ) -> Bool {
        guard dataSource != nil else { return true }
        if case .note(let prevPath) = previous,
           activeRescuedNotePathsLower.contains(prevPath.lowercased()) {
            return true
        }
        if case .note(let nextPath) = next,
           let nodeID = effectiveSnapshotNodeID(forLowerPath: nextPath.lowercased()) {
            let notesSnapshot = dataSource.snapshot(for: .notes)
            if !notesSnapshot.contains(.note(nodeID)) {
                return true
            }
        }
        return false
    }

    func recentlyOpenedChangeAffectsLeafCollapse(
        previous: [String: Date],
        next: [String: Date]
    ) -> Bool {
        guard dataSource != nil else { return true }
        let notesSnapshot = dataSource.snapshot(for: .notes)
        for (lowerPath, prevDate) in previous {
            if next[lowerPath] != prevDate && next[lowerPath] == nil {
                return true
            }
        }
        for (lowerPath, nextDate) in next {
            guard previous[lowerPath] != nextDate else { continue }
            if let nodeID = effectiveSnapshotNodeID(forLowerPath: lowerPath),
               !notesSnapshot.contains(.note(nodeID)) {
                return true
            }
        }
        return false
    }

    func unseenChangeAffectsLeafCollapse(
        previous: Set<String>,
        next: Set<String>
    ) -> Bool {
        guard dataSource != nil else { return true }
        let notesSnapshot = dataSource.snapshot(for: .notes)
        let selectedLower: String? = {
            if case .note(let path) = currentSelection { return path.lowercased() }
            return nil
        }()

        for lowerPath in next.subtracting(previous) {
            if let nodeID = effectiveSnapshotNodeID(forLowerPath: lowerPath),
               !notesSnapshot.contains(.note(nodeID)) {
                return true
            }
        }
        for lowerPath in previous.subtracting(next) {
            if lowerPath == selectedLower {
                if let nodeID = effectiveSnapshotNodeID(forLowerPath: lowerPath),
                   notesSnapshot.contains(.note(nodeID)) {
                    activeRescuedNotePathsLower.insert(lowerPath)
                }
                continue
            }
            if let nodeID = effectiveSnapshotNodeID(forLowerPath: lowerPath),
               notesSnapshot.contains(.note(nodeID)) {
                return true
            }
        }
        return false
    }

    func activeSelectedNotePathsLower() -> Set<String> {
        if case .note(let path) = currentSelection { return [path.lowercased()] }
        return []
    }

    func applyNotesSectionSnapshot() {
        notesSectionSnapshotApplyCount += 1
        var notesSnapshot = NSDiffableDataSourceSectionSnapshot<RowID>()
        var nextActiveRescued: Set<String> = []
        let nodesToShow = displayedTree
        if !nodesToShow.isEmpty {
            let shouldCollapseLeaves = (mode == .fullSidebar || mode == .compactDrawer)
            let activePaths = activeSelectedNotePathsLower()
            func appendNodes(_ nodes: [WorkspaceSidebarNode], to parent: RowID?, parentKey: String, directory: String) {
                let displayNodes: [WorkspaceSidebarNode]
                let collapsedCount: Int
                let allowLeafCollapse = shouldCollapseLeaves && !(projectionKind == .multiRoot && parent == nil)
                if allowLeafCollapse {
                    let window = collapseWindowForDirectory?(directory) ?? .default
                    let partition = WorkspaceSidebarTree.partitionSiblingsForDisplay(
                        nodes,
                        isExpanded: expandedCollapsedLeafParents.contains(parentKey),
                        collapseWindow: window,
                        activeNotePaths: activePaths,
                        recentlyOpenedAtByPath: recentlyOpenedAtByLowerPath,
                        unseenPaths: unseenPathsLower,
                        liveUpdatedAtForPath: liveUpdatedAtForPath
                    )
                    displayNodes = partition.visibleNodes
                    collapsedCount = partition.collapsedCount
                    nextActiveRescued.formUnion(partition.activeRescuedPathsLower)
                } else {
                    displayNodes = nodes
                    collapsedCount = 0
                }

                var ids = displayNodes.map { RowID.note($0.id) }
                if collapsedCount > 0 {
                    ids.append(.collapsedLeaves(parentKey: parentKey, count: collapsedCount))
                }
                notesSnapshot.append(ids, to: parent)
                if !isFlatForestMode {
                    for node in displayNodes {
                        if let children = node.children, !children.isEmpty {
                            let rowID = RowID.note(node.id)
                            appendNodes(children, to: rowID, parentKey: node.id, directory: node.childDirectory)
                            if expandedNodeIDs.contains(node.id) {
                                notesSnapshot.expand([rowID])
                            }
                        }
                    }
                }
            }
            let rootKey = notesRootDestinationNodeID ?? "__root__"
            let rootDirectory = notesRootDestinationDirectory ?? ""
            appendNodes(nodesToShow, to: nil, parentKey: rootKey, directory: rootDirectory)
        }
        activeRescuedNotePathsLower = nextActiveRescued
        dataSource.apply(notesSnapshot, to: .notes, animatingDifferences: false)
        updateEmptyRootsUnavailableConfiguration()
        updateTreeGuidesOverlay()
    }
}
