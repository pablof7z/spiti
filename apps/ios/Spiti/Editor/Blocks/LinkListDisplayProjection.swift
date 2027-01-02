import Foundation
import SpitiDesignSystem
import NotesPeer
import SpitiExtensionPoints
import SpitiCore

/// Note-level link-list display options shared by `SegmentedEditorSession` and `SegmentedLinkListSection`.
struct LinkListDisplayOptions: Equatable {
    var folderSort: SortSpec = .defaultFolder
    var collapseWindow: FolderCollapseWindow = .default
    /// Note-level capability (true when the host note applies folder sort and collapse rules).
    var appliesFolderOrdering: Bool = false
}

/// Deterministic visual projection of a `.linkList` block's displayed rows.
struct LinkListProjection: Equatable {
    let displayed: [SegmentedLinkListItem]
    let collapsedCount: Int
    /// Per-block derived flag computed from `options.appliesFolderOrdering`,
    /// internal link presence, and directory cards.
    let appliesFolderOrdering: Bool
}

/// One-pass index of entries that should remain visible through folder-collapse filtering.
/// Building this once avoids scanning the full workspace catalog for every link-list row.
struct LinkListActivitySnapshot {
    private let activeAncestorDirectories: Set<String>

    static func companionDirectory(
        of entry: WorkspaceEntrySummary,
        pathCatalog: LogicalPathCatalog
    ) -> String? {
        let directory = pathCatalog.companionDirectory(forStorage: entry.path)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            .lowercased()
        return directory.isEmpty ? nil : directory
    }

    static func isDirectlyActive(
        _ entry: WorkspaceEntrySummary,
        recentCutoff: Date,
        activeLowerPath: String?,
        recentOpens: [String: Date],
        unseenLower: Set<String>
    ) -> Bool {
        let lowerPath = entry.path.lowercased()
        return activeLowerPath == lowerPath
            || (recentOpens[lowerPath].map { $0 >= recentCutoff } ?? false)
            || unseenLower.contains(lowerPath)
            || entry.updatedAt >= recentCutoff
    }

    init(
        entries: [WorkspaceEntrySummary],
        pathCatalog: LogicalPathCatalog,
        showHiddenPaths: Bool,
        recentCutoff: Date,
        activeLowerPath: String?,
        recentOpens: [String: Date],
        unseenLower: Set<String>
    ) {
        var activeAncestorDirectories: Set<String> = []
        for entry in entries {
            guard entry.isDiscoveryAdmitted, (showHiddenPaths || !entry.isHidden), !entry.isContact else { continue }
            guard Self.isDirectlyActive(
                entry,
                recentCutoff: recentCutoff,
                activeLowerPath: activeLowerPath,
                recentOpens: recentOpens,
                unseenLower: unseenLower
            ) else { continue }

            var logicalDirectory = WorkspacePath.parentDirectory(
                of: pathCatalog.logicalPath(forStorage: entry.path)
                    .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            )
            while !logicalDirectory.isEmpty {
                let normalized = logicalDirectory
                    .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                    .lowercased()
                if !normalized.isEmpty {
                    activeAncestorDirectories.insert(normalized)
                }
                logicalDirectory = WorkspacePath.parentDirectory(of: logicalDirectory)
            }
        }
        self.activeAncestorDirectories = activeAncestorDirectories
    }

    func containsActiveDescendant(in companionDirectory: String) -> Bool {
        activeAncestorDirectories.contains(companionDirectory)
    }
}

/// Single owner of link-list filtering, sorting, and collapse partitioning so
/// keyboard navigation, multi-row selection, off-screen `LazyVStack` blocks,
/// headless tests, and `SegmentedLinkListSection` always observe identical row order.
enum LinkListDisplayProjection {
    static func displayTitle(for item: SegmentedLinkListItem, presentation: LinkPresentation?) -> String {
        LinkPresentationTitle.resolve(
            presentation: presentation,
            usesWikilink: item.usesWikilink,
            alias: item.alias,
            label: item.label,
            target: item.target
        )
    }

    static func displayTitle(for item: SegmentedLinkListItem, resolved: WorkspaceEntrySummary?) -> String {
        let presentation = resolved.map { LinkPresentation(title: $0.title) }
        return displayTitle(for: item, presentation: presentation)
    }

    static let siblingCollapseTriggerCount = 50
    static let siblingCollapseKeepCount = 5

    @MainActor
    static func project(
        items: [SegmentedLinkListItem],
        store: WorkspaceStore?,
        parentPath: String,
        options: LinkListDisplayOptions,
        isExpanded: Bool,
        keepCount: Int = siblingCollapseKeepCount,
        now: Date = Date()
    ) -> LinkListProjection {
        let appliesFolderOrdering: Bool = {
            guard options.appliesFolderOrdering else { return false }
            if items.contains(where: { !WorkspacePath.isExternalURL($0.target) }) {
                return true
            }
            guard let store else { return false }
            return !store.directoryCards(
                forDocumentPath: parentPath,
                includeHidden: store.showHiddenPaths
            ).isEmpty
        }()

        let visible: [SegmentedLinkListItem] = items.filter { item in
            guard let store,
                  let resolved = store.resolvedLinkSummary(item.target, from: parentPath) else {
                return true
            }
            return resolved.isDiscoveryAdmitted
        }

        let sorted: [SegmentedLinkListItem]
        if appliesFolderOrdering, let store {
            let sortContext = store.currentItemSortContext
            sorted = ItemSorter.sort(visible, by: options.folderSort) { item in
                let resolved = store.linkedNoteSummary(item.target, from: parentPath)
                let presentation = store.linkPresentation(for: item.target, from: parentPath)
                let itemPath = resolved?.path ?? item.target
                return SortableItem(
                    title: displayTitle(for: item, presentation: presentation),
                    canonicalPath: itemPath,
                    createdAt: resolved?.createdAt,
                    updatedAt: resolved?.updatedAt,
                    lastPresence: sortContext.lastPresence(forPath: itemPath),
                    matchingCount: nil,
                    resolvedProperties: sortContext.properties(for: itemPath),
                    roster: sortContext.roster
                )
            }
        } else {
            sorted = visible
        }

        guard appliesFolderOrdering,
              !isExpanded,
              sorted.count > siblingCollapseTriggerCount,
              let interval = options.collapseWindow.timeInterval,
              let store else {
            return LinkListProjection(
                displayed: sorted,
                collapsedCount: 0,
                appliesFolderOrdering: appliesFolderOrdering
            )
        }

        let recentCutoff = now.addingTimeInterval(-interval)
        let activeLower = store.activeVisiblePath?.lowercased()
        let recentOpens = store.recentlyOpenedNoteDates()
        let unseenLower = Set(store.activeUnseenPaths.map { $0.lowercased() })
        let pathCatalog = store.pathCatalog
        let activity = LinkListActivitySnapshot(
            entries: store.linkMetadata.entries,
            pathCatalog: pathCatalog,
            showHiddenPaths: store.showHiddenPaths,
            recentCutoff: recentCutoff,
            activeLowerPath: activeLower,
            recentOpens: recentOpens,
            unseenLower: unseenLower
        )

        var displayed: [SegmentedLinkListItem] = []
        displayed.reserveCapacity(sorted.count)
        var collapsedCount = 0

        for (index, item) in sorted.enumerated() {
            if index < keepCount {
                displayed.append(item)
                continue
            }
            guard let resolved = store.linkedNoteSummary(item.target, from: parentPath) else {
                displayed.append(item)
                continue
            }
            if LinkListActivitySnapshot.isDirectlyActive(
                resolved,
                recentCutoff: recentCutoff,
                activeLowerPath: activeLower,
                recentOpens: recentOpens,
                unseenLower: unseenLower
            ) {
                displayed.append(item)
                continue
            }
            guard let companionDirectory = LinkListActivitySnapshot.companionDirectory(
                of: resolved,
                pathCatalog: pathCatalog
            ) else {
                collapsedCount += 1
                continue
            }
            if activity.containsActiveDescendant(in: companionDirectory) {
                displayed.append(item)
            } else {
                collapsedCount += 1
            }
        }

        return LinkListProjection(
            displayed: displayed,
            collapsedCount: collapsedCount,
            appliesFolderOrdering: appliesFolderOrdering
        )
    }
}
