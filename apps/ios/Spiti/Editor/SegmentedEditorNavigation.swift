import Foundation
import SpitiMarkdown
import SpitiDesignSystem
import SpitiExtensionPoints
import SpitiCore

/// Stable UUID-anchored boundary position for an ephemeral `GapCursor`.
/// Anchoring to the following block's UUID (or `.trailing` for EOF) prevents
/// cursor drift when unpersisted empty prose blocks are pruned synchronously.
enum GapAnchor: Equatable, Hashable {
    case before(blockID: UUID)
    case trailing
}

/// Non-empty, validated selection of displayed rows inside a `.linkList` block.
struct LinkRowSelection: Equatable, Hashable {
    private(set) var anchorID: UUID
    private(set) var focusID: UUID
    private(set) var selectedIDs: Set<UUID>

    init(single itemID: UUID) {
        self.anchorID = itemID
        self.focusID = itemID
        self.selectedIDs = [itemID]
    }

    init?(all displayedIDs: [UUID], preferredFocus: UUID? = nil) {
        guard let first = displayedIDs.first, let last = displayedIDs.last else { return nil }
        self.anchorID = first
        self.focusID = preferredFocus.flatMap { displayedIDs.contains($0) ? $0 : nil } ?? last
        self.selectedIDs = Set(displayedIDs)
    }

    init?(anchorID: UUID, focusID: UUID, selectedIDs: Set<UUID>, in displayedIDs: [UUID]) {
        let valid = Set(displayedIDs)
        let filtered = selectedIDs.intersection(valid)
        guard !filtered.isEmpty else { return nil }
        self.selectedIDs = filtered
        let fallback = displayedIDs.first(where: { filtered.contains($0) })!
        self.anchorID = filtered.contains(anchorID) ? anchorID : fallback
        self.focusID = filtered.contains(focusID) ? focusID : fallback
    }

    func extending(to targetID: UUID, in displayedIDs: [UUID]) -> LinkRowSelection? {
        guard let targetIdx = displayedIDs.firstIndex(of: targetID) else {
            return reconciled(with: displayedIDs)
        }
        let anchorIdx = displayedIDs.firstIndex(of: anchorID) ?? targetIdx
        let lower = min(anchorIdx, targetIdx)
        let upper = max(anchorIdx, targetIdx)
        let rangeIDs = Set(displayedIDs[lower...upper])
        return LinkRowSelection(
            anchorID: displayedIDs[anchorIdx],
            focusID: targetID,
            selectedIDs: rangeIDs,
            in: displayedIDs
        )
    }

    func steppingFocus(direction: NavigationDirection, in displayedIDs: [UUID]) -> LinkRowSelection? {
        guard !direction.isHorizontal else { return self }
        guard let focusIdx = displayedIDs.firstIndex(of: focusID) else {
            return reconciled(with: displayedIDs)
        }
        let nextIdx = direction == .up ? focusIdx - 1 : focusIdx + 1
        guard displayedIDs.indices.contains(nextIdx) else { return self }
        return extending(to: displayedIDs[nextIdx], in: displayedIDs)
    }

    func toggling(_ itemID: UUID, in displayedIDs: [UUID]) -> LinkRowSelection? {
        guard displayedIDs.contains(itemID) else { return reconciled(with: displayedIDs) }
        var updated = selectedIDs
        if updated.contains(itemID) {
            updated.remove(itemID)
            guard !updated.isEmpty else { return nil }
            let nextFocus: UUID
            if focusID == itemID {
                nextFocus = displayedIDs.first(where: { updated.contains($0) })!
            } else {
                nextFocus = focusID
            }
            let nextAnchor = updated.contains(anchorID) ? anchorID : nextFocus
            return LinkRowSelection(anchorID: nextAnchor, focusID: nextFocus, selectedIDs: updated, in: displayedIDs)
        } else {
            updated.insert(itemID)
            return LinkRowSelection(anchorID: itemID, focusID: itemID, selectedIDs: updated, in: displayedIDs)
        }
    }

    func reconciled(with displayedIDs: [UUID]) -> LinkRowSelection? {
        LinkRowSelection(anchorID: anchorID, focusID: focusID, selectedIDs: selectedIDs, in: displayedIDs)
    }
}

/// Single source of truth for active editor selection in `SegmentedEditorSession`.
enum EditorSelection: Equatable {
    case prose(ProseSliceID)
    case checklistItem(blockID: UUID, itemID: UUID)
    case table(blockID: UUID)
    /// Coarse focus inside a `.linkList` inline text field; `SegmentedLinkListController` owns sub-row field state.
    case linkListEdit(blockID: UUID)
    /// Multi-row (1...N) selection inside a `.linkList` block.
    case linkListRows(blockID: UUID, rows: LinkRowSelection)
    /// Whole-block `NodeSelection` on any `SegmentedBlock.isAtomicBlock`.
    case atomicBlock(blockID: UUID)
    /// Whole-block non-deletable selection on a virtual anchored plugin block.
    case virtualPluginBlock(ScopedID)
    /// Plugin-managed interactive focus inside a fenced or virtual plugin block.
    case pluginBlockFocus(PluginBlockTarget)
    /// Ephemeral boundary caret between/before/after non-prose blocks (never persisted to Markdown).
    case gapCursor(GapAnchor)
}

enum NavigationDirection: Equatable {
    case up
    case down
    case left
    case right

    var isHorizontal: Bool {
        self == .left || self == .right
    }

    var linearDirection: NavigationDirection {
        switch self {
        case .up, .left: return .up
        case .down, .right: return .down
        }
    }
}

struct GridNavigationGroup: Equatable {
    let blockIDs: [UUID]
    let columns: Int
}

struct ImageGalleryEntry: Identifiable, Equatable {
    let blockIndex: Int
    let blockID: UUID
    let label: String
    let target: String
    var id: UUID { blockID }
}

enum EditorDisplayItemID: Hashable, Equatable {
    case block(UUID)
    case proseSlice(ProseSliceID)
    case imageGallery(UUID)
    case virtualPluginBlock(ScopedID)
}

enum EditorDisplayItem: Identifiable, Equatable {
    case proseSlice(ProseSliceItem)
    case block(index: Int, block: SegmentedBlock)
    case imageGallery(id: UUID, items: [ImageGalleryEntry])
    case virtualPluginBlock(ScopedAnchoredBlock)

    var id: EditorDisplayItemID {
        switch self {
        case .proseSlice(let slice): return .proseSlice(slice.id)
        case .block(_, let block): return .block(block.id)
        case .imageGallery(let id, _): return .imageGallery(id)
        case .virtualPluginBlock(let hostBlock): return .virtualPluginBlock(hostBlock.id)
        }
    }

    var firstMarkdownBlockIndex: Int? {
        switch self {
        case .proseSlice(let slice): return slice.blockIndex
        case .block(let index, _): return index
        case .imageGallery(_, let items): return items.first?.blockIndex
        case .virtualPluginBlock: return nil
        }
    }

    func ownsMarkdownBlock(id: UUID) -> Bool {
        switch self {
        case .proseSlice(let slice): return slice.blockID == id
        case .block(_, let block): return block.id == id
        case .imageGallery(_, let entries): return entries.contains(where: { $0.blockID == id })
        case .virtualPluginBlock: return false
        }
    }
}

struct EditorDisplayLayout: Equatable {
    let items: [EditorDisplayItem]
    let gridGroups: [GridNavigationGroup]
    var proseSliceLayouts: [UUID: ProseSliceLayout] = [:]
}

enum BlockEdge: Equatable {
    case start
    case end
}

enum NavigationDestination: Equatable {
    case prose(ProseSliceID, atEnd: Bool)
    case checklistItem(blockID: UUID, itemID: UUID)
    case linkListEdit(blockID: UUID, itemID: UUID)
    case linkListRow(blockID: UUID, itemID: UUID)
    case atomicBlock(blockID: UUID)
    case virtualPluginBlock(ScopedID)
    case pluginBlockFocus(PluginBlockTarget, edge: BlockEdge)
    case gapCursor(GapAnchor)
}

/// Pure, stateless 1D/2D navigation and gap-boundary algebra over `[SegmentedBlock]`.
enum SegmentedEditorNavigation {
    static func gapAnchor(forBoundaryIndex index: Int, in blocks: [SegmentedBlock]) -> GapAnchor {
        if index >= 0, index < blocks.count {
            return .before(blockID: blocks[index].id)
        }
        return .trailing
    }

    static func boundaryIndex(for anchor: GapAnchor, in blocks: [SegmentedBlock]) -> Int? {
        switch anchor {
        case .before(let blockID):
            return blocks.firstIndex(where: { $0.id == blockID })
        case .trailing:
            return blocks.count
        }
    }

    /// True if `block` renders visible interactive content (skips empty checklists and 0-displayed-row link lists).
    static func isVisibleBlock(
        _ block: SegmentedBlock,
        displayedLinkItemIDs: (UUID) -> [UUID]
    ) -> Bool {
        switch block {
        case .checklist(_, let items):
            return !items.isEmpty
        case .linkList(let id, _):
            return !displayedLinkItemIDs(id).isEmpty
        case .prose, .table, .cards, .inlineView, .kanbanColumn, .mermaid, .pluginBlock, .attachment:
            return true
        }
    }

    static func isInsideGridGroup(
        boundaryIndex: Int,
        in blocks: [SegmentedBlock],
        gridGroups: [GridNavigationGroup]
    ) -> Bool {
        guard boundaryIndex > 0, boundaryIndex < blocks.count, !gridGroups.isEmpty else {
            return false
        }
        let prevID = blocks[boundaryIndex - 1].id
        let nextID = blocks[boundaryIndex].id
        return gridGroups.contains { group in
            guard let prevIdx = group.blockIDs.firstIndex(of: prevID),
                  let nextIdx = group.blockIDs.firstIndex(of: nextID) else {
                return false
            }
            return nextIdx == prevIdx + 1
        }
    }

    /// True iff boundary `index` (`0...blocks.count`) sits before/between/after visible non-prose blocks
    /// with no `.prose` neighbor on either side, no phantom double gap across invisible 0-row link lists,
    /// and not strictly inside a `GridNavigationGroup`.
    static func isGapBoundary(
        at index: Int,
        in blocks: [SegmentedBlock],
        gridGroups: [GridNavigationGroup] = [],
        displayedLinkItemIDs: (UUID) -> [UUID]
    ) -> Bool {
        guard !blocks.isEmpty, index >= 0, index <= blocks.count else { return false }

        if isInsideGridGroup(boundaryIndex: index, in: blocks, gridGroups: gridGroups) {
            return false
        }

        // Prevent duplicate consecutive gap slots around invisible blocks (e.g. all-archived link lists):
        // attach the gap to the first visible block after an invisible run (or `.trailing` if none).
        if index < blocks.count, !isVisibleBlock(blocks[index], displayedLinkItemIDs: displayedLinkItemIDs) {
            return false
        }

        let prevVisible: SegmentedBlock? = {
            var i = index - 1
            while i >= 0 {
                if isVisibleBlock(blocks[i], displayedLinkItemIDs: displayedLinkItemIDs) {
                    return blocks[i]
                }
                i -= 1
            }
            return nil
        }()

        let nextVisible: SegmentedBlock? = (index < blocks.count) ? blocks[index] : nil

        // If the entire document has no visible blocks, don't emit a gap.
        if prevVisible == nil && nextVisible == nil {
            return false
        }

        if case .prose = prevVisible { return false }
        if case .prose = nextVisible { return false }
        return true
    }

    /// Convenience wrapper over `enterDisplayItem` for unsplit `[SegmentedBlock]` callers (tests).
    static func enterBlock(
        at index: Int,
        edge: BlockEdge,
        in blocks: [SegmentedBlock],
        gridGroups: [GridNavigationGroup] = [],
        displayedLinkItemIDs: (UUID) -> [UUID],
        acceptsPluginBlockFocus: (String, String) -> Bool = { _, _ in false }
    ) -> NavigationDestination? {
        let layout = unsplitLayout(for: blocks, gridGroups: gridGroups)
        return enterDisplayItem(
            at: index,
            edge: edge,
            in: layout,
            blocks: blocks,
            displayedLinkItemIDs: displayedLinkItemIDs,
            acceptsPluginBlockFocus: acceptsPluginBlockFocus
        )
    }

    /// Convenience wrapper over `step(from:direction:displayLayout:...)` for unsplit `[SegmentedBlock]` callers (tests).
    static func step(
        from current: EditorSelection,
        direction: NavigationDirection,
        blocks: [SegmentedBlock],
        gridGroups: [GridNavigationGroup] = [],
        displayedLinkItemIDs: (UUID) -> [UUID],
        acceptsPluginBlockFocus: (String, String) -> Bool = { _, _ in false }
    ) -> NavigationDestination? {
        let layout = unsplitLayout(for: blocks, gridGroups: gridGroups)
        return step(
            from: current,
            direction: direction,
            displayLayout: layout,
            blocks: blocks,
            displayedLinkItemIDs: displayedLinkItemIDs,
            acceptsPluginBlockFocus: acceptsPluginBlockFocus
        )
    }

    private static func unsplitLayout(
        for blocks: [SegmentedBlock],
        gridGroups: [GridNavigationGroup]
    ) -> EditorDisplayLayout {
        let items: [EditorDisplayItem] = blocks.enumerated().map { index, block in
            if case .prose(let id, let text) = block {
                let slice = ProseSliceItem(
                    id: ProseSliceID(blockID: id, sliceIndex: 0),
                    blockIndex: index,
                    sliceCount: 1,
                    rangeInBlock: NSRange(location: 0, length: (text as NSString).length)
                )
                return .proseSlice(slice)
            }
            return .block(index: index, block: block)
        }
        return EditorDisplayLayout(items: items, gridGroups: gridGroups)
    }

    // MARK: - Display-Layout Navigation (Split Prose Slices + Virtual Plugin Blocks)

    static func displayItemIndex(
        for selection: EditorSelection,
        in layout: EditorDisplayLayout
    ) -> Int? {
        switch selection {
        case .prose(let sliceID):
            return layout.items.firstIndex {
                if case .proseSlice(let item) = $0 { return item.id == sliceID }
                return false
            }
        case .virtualPluginBlock(let scopedID), .pluginBlockFocus(.virtual(let scopedID)):
            return layout.items.firstIndex {
                if case .virtualPluginBlock(let hostBlock) = $0 { return hostBlock.id == scopedID }
                return false
            }
        case .checklistItem(let blockID, _),
             .table(let blockID),
             .linkListEdit(let blockID),
             .linkListRows(let blockID, _),
             .atomicBlock(let blockID),
             .pluginBlockFocus(.fenced(let blockID)):
            return layout.items.firstIndex { item in
                switch item {
                case .proseSlice, .virtualPluginBlock: return false
                case .block, .imageGallery: return item.ownsMarkdownBlock(id: blockID)
                }
            }
        case .gapCursor:
            return nil
        }
    }

    /// Enters `blocks[blockIndex]` from `edge` using the single display-item ownership mapping
    /// (`ownsMarkdownBlock(id:)`), handling split prose slices, regular blocks, and any member of
    /// an `.imageGallery` uniformly.
    static func enterMarkdownBlock(
        at blockIndex: Int,
        edge: BlockEdge,
        in layout: EditorDisplayLayout,
        blocks: [SegmentedBlock],
        displayedLinkItemIDs: (UUID) -> [UUID],
        acceptsPluginBlockFocus: (String, String) -> Bool = { _, _ in false },
        allowsVirtualBlockFocus: Bool = true
    ) -> NavigationDestination? {
        if blockIndex < 0 {
            return nil
        }
        if blockIndex >= blocks.count {
            return enterDisplayItem(
                at: layout.items.count,
                edge: edge,
                in: layout,
                blocks: blocks,
                displayedLinkItemIDs: displayedLinkItemIDs,
                acceptsPluginBlockFocus: acceptsPluginBlockFocus,
                allowsVirtualBlockFocus: allowsVirtualBlockFocus
            )
        }
        let blockID = blocks[blockIndex].id
        let targetItemIndex: Int? = if edge == .end {
            layout.items.lastIndex { $0.ownsMarkdownBlock(id: blockID) }
        } else {
            layout.items.firstIndex { $0.ownsMarkdownBlock(id: blockID) }
        }
        guard let targetItemIndex else {
            return enterDisplayItem(
                at: layout.items.count,
                edge: edge,
                in: layout,
                blocks: blocks,
                displayedLinkItemIDs: displayedLinkItemIDs,
                acceptsPluginBlockFocus: acceptsPluginBlockFocus,
                allowsVirtualBlockFocus: allowsVirtualBlockFocus
            )
        }
        if case .imageGallery = layout.items[targetItemIndex] {
            return .atomicBlock(blockID: blockID)
        }
        return enterDisplayItem(
            at: targetItemIndex,
            edge: edge,
            in: layout,
            blocks: blocks,
            displayedLinkItemIDs: displayedLinkItemIDs,
            acceptsPluginBlockFocus: acceptsPluginBlockFocus,
            allowsVirtualBlockFocus: allowsVirtualBlockFocus
        )
    }

    static func enterDisplayItem(
        at itemIndex: Int,
        edge: BlockEdge,
        in layout: EditorDisplayLayout,
        blocks: [SegmentedBlock],
        displayedLinkItemIDs: (UUID) -> [UUID],
        acceptsPluginBlockFocus: (String, String) -> Bool = { _, _ in false },
        allowsVirtualBlockFocus: Bool = true
    ) -> NavigationDestination? {
        if itemIndex < 0 {
            return nil
        }
        if itemIndex >= layout.items.count {
            if isGapBoundary(
                at: blocks.count,
                in: blocks,
                gridGroups: layout.gridGroups,
                displayedLinkItemIDs: displayedLinkItemIDs
            ) {
                return .gapCursor(.trailing)
            }
            return nil
        }

        switch layout.items[itemIndex] {
        case .proseSlice(let slice):
            return .prose(slice.id, atEnd: edge == .end)

        case .virtualPluginBlock(let hostBlock):
            if allowsVirtualBlockFocus && hostBlock.block.acceptsFocus {
                return .pluginBlockFocus(.virtual(hostBlock.id), edge: edge)
            }
            return .virtualPluginBlock(hostBlock.id)

        case .imageGallery(_, let entries):
            if let target = (edge == .start ? entries.first : entries.last) {
                return .atomicBlock(blockID: target.blockID)
            }
            let nextIdx = edge == .start ? itemIndex + 1 : itemIndex - 1
            return enterDisplayItem(
                at: nextIdx,
                edge: edge,
                in: layout,
                blocks: blocks,
                displayedLinkItemIDs: displayedLinkItemIDs,
                acceptsPluginBlockFocus: acceptsPluginBlockFocus,
                allowsVirtualBlockFocus: allowsVirtualBlockFocus
            )

        case .block(let blockIndex, let block):
            switch block {
            case .checklist(let blockID, let items):
                if let item = (edge == .start ? items.first : items.last) {
                    return .checklistItem(blockID: blockID, itemID: item.id)
                }
            case .linkList(let blockID, _):
                let displayed = displayedLinkItemIDs(blockID)
                if let itemID = (edge == .start ? displayed.first : displayed.last) {
                    return .linkListEdit(blockID: blockID, itemID: itemID)
                }
            case .pluginBlock(let id, let language, let rawCode, _):
                if acceptsPluginBlockFocus(language, rawCode) {
                    return .pluginBlockFocus(.fenced(id), edge: edge)
                }
                return .atomicBlock(blockID: id)
            case .attachment(let id, _, _),
                 .cards(let id, _, _),
                 .inlineView(let id, _, _),
                 .kanbanColumn(let id, _, _),
                 .mermaid(let id, _, _):
                return .atomicBlock(blockID: id)
            case .table:
                if edge == .start {
                    let nextItem = itemIndex + 1
                    if nextItem < layout.items.count,
                       case .virtualPluginBlock = layout.items[nextItem] {
                        return enterDisplayItem(
                            at: nextItem,
                            edge: .start,
                            in: layout,
                            blocks: blocks,
                            displayedLinkItemIDs: displayedLinkItemIDs,
                            acceptsPluginBlockFocus: acceptsPluginBlockFocus,
                            allowsVirtualBlockFocus: allowsVirtualBlockFocus
                        )
                    }
                    if isGapBoundary(
                        at: blockIndex + 1,
                        in: blocks,
                        gridGroups: layout.gridGroups,
                        displayedLinkItemIDs: displayedLinkItemIDs
                    ) {
                        return .gapCursor(gapAnchor(forBoundaryIndex: blockIndex + 1, in: blocks))
                    }
                } else {
                    if isGapBoundary(
                        at: blockIndex,
                        in: blocks,
                        gridGroups: layout.gridGroups,
                        displayedLinkItemIDs: displayedLinkItemIDs
                    ) {
                        return .gapCursor(gapAnchor(forBoundaryIndex: blockIndex, in: blocks))
                    }
                }
            case .prose(let id, _):
                return .prose(ProseSliceID(blockID: id, sliceIndex: 0), atEnd: edge == .end)
            }
            let nextIdx = edge == .start ? itemIndex + 1 : itemIndex - 1
            return enterDisplayItem(
                at: nextIdx,
                edge: edge,
                in: layout,
                blocks: blocks,
                displayedLinkItemIDs: displayedLinkItemIDs,
                acceptsPluginBlockFocus: acceptsPluginBlockFocus,
                allowsVirtualBlockFocus: allowsVirtualBlockFocus
            )
        }
    }

    static func exitDisplayItem(
        at itemIndex: Int,
        direction: NavigationDirection,
        in layout: EditorDisplayLayout,
        blocks: [SegmentedBlock],
        displayedLinkItemIDs: (UUID) -> [UUID],
        acceptsPluginBlockFocus: (String, String) -> Bool = { _, _ in false },
        allowsVirtualBlockFocus: Bool = true
    ) -> NavigationDestination? {
        let linear = direction.linearDirection
        if linear == .up {
            if let firstBlockIdx = layout.items[itemIndex].firstMarkdownBlockIndex,
               !(layout.items[itemIndex].isContinuationProseSlice),
               isGapBoundary(
                   at: firstBlockIdx,
                   in: blocks,
                   gridGroups: layout.gridGroups,
                   displayedLinkItemIDs: displayedLinkItemIDs
               ) {
                return .gapCursor(gapAnchor(forBoundaryIndex: firstBlockIdx, in: blocks))
            }
            return enterDisplayItem(
                at: itemIndex - 1,
                edge: .end,
                in: layout,
                blocks: blocks,
                displayedLinkItemIDs: displayedLinkItemIDs,
                acceptsPluginBlockFocus: acceptsPluginBlockFocus,
                allowsVirtualBlockFocus: allowsVirtualBlockFocus
            )
        } else {
            var nextItemIdx = itemIndex + 1
            while nextItemIdx < layout.items.count {
                if case .block(_, let nextBlock) = layout.items[nextItemIdx],
                   !isVisibleBlock(nextBlock, displayedLinkItemIDs: displayedLinkItemIDs) {
                    nextItemIdx += 1
                    continue
                }
                break
            }
            if nextItemIdx < layout.items.count {
                if let nextBlockIdx = layout.items[nextItemIdx].firstMarkdownBlockIndex,
                   !(layout.items[nextItemIdx].isContinuationProseSlice),
                   isGapBoundary(
                       at: nextBlockIdx,
                       in: blocks,
                       gridGroups: layout.gridGroups,
                       displayedLinkItemIDs: displayedLinkItemIDs
                   ) {
                    return .gapCursor(gapAnchor(forBoundaryIndex: nextBlockIdx, in: blocks))
                }
                return enterDisplayItem(
                    at: nextItemIdx,
                    edge: .start,
                    in: layout,
                    blocks: blocks,
                    displayedLinkItemIDs: displayedLinkItemIDs,
                    acceptsPluginBlockFocus: acceptsPluginBlockFocus,
                    allowsVirtualBlockFocus: allowsVirtualBlockFocus
                )
            }
            if isGapBoundary(
                at: blocks.count,
                in: blocks,
                gridGroups: layout.gridGroups,
                displayedLinkItemIDs: displayedLinkItemIDs
            ) {
                return .gapCursor(.trailing)
            }
            return nil
        }
    }

    static func step(
        from current: EditorSelection,
        direction: NavigationDirection,
        displayLayout layout: EditorDisplayLayout,
        blocks: [SegmentedBlock],
        displayedLinkItemIDs: (UUID) -> [UUID],
        acceptsPluginBlockFocus: (String, String) -> Bool = { _, _ in false },
        allowsVirtualBlockFocus: Bool = true
    ) -> NavigationDestination? {
        if case .atomicBlock(let blockID) = current,
           let group = layout.gridGroups.first(where: { $0.blockIDs.contains(blockID) }),
           let idx = group.blockIDs.firstIndex(of: blockID),
           let galleryItemIdx = displayItemIndex(for: current, in: layout) {
            let count = group.blockIDs.count
            let cols = max(1, group.columns)
            let firstItemIdx = displayItemIndex(for: .atomicBlock(blockID: group.blockIDs[0]), in: layout) ?? galleryItemIdx
            let lastItemIdx = displayItemIndex(for: .atomicBlock(blockID: group.blockIDs[count - 1]), in: layout) ?? galleryItemIdx
            switch direction {
            case .right:
                if idx + 1 < count { return .atomicBlock(blockID: group.blockIDs[idx + 1]) }
                return exitDisplayItem(
                    at: lastItemIdx,
                    direction: .down,
                    in: layout,
                    blocks: blocks,
                    displayedLinkItemIDs: displayedLinkItemIDs,
                    acceptsPluginBlockFocus: acceptsPluginBlockFocus,
                    allowsVirtualBlockFocus: allowsVirtualBlockFocus
                )
            case .left:
                if idx > 0 { return .atomicBlock(blockID: group.blockIDs[idx - 1]) }
                return exitDisplayItem(
                    at: firstItemIdx,
                    direction: .up,
                    in: layout,
                    blocks: blocks,
                    displayedLinkItemIDs: displayedLinkItemIDs,
                    acceptsPluginBlockFocus: acceptsPluginBlockFocus,
                    allowsVirtualBlockFocus: allowsVirtualBlockFocus
                )
            case .down:
                if idx + cols < count { return .atomicBlock(blockID: group.blockIDs[idx + cols]) }
                let row = idx / cols
                let lastRow = (count - 1) / cols
                if row < lastRow { return .atomicBlock(blockID: group.blockIDs[count - 1]) }
                return exitDisplayItem(
                    at: lastItemIdx,
                    direction: .down,
                    in: layout,
                    blocks: blocks,
                    displayedLinkItemIDs: displayedLinkItemIDs,
                    acceptsPluginBlockFocus: acceptsPluginBlockFocus,
                    allowsVirtualBlockFocus: allowsVirtualBlockFocus
                )
            case .up:
                if idx >= cols { return .atomicBlock(blockID: group.blockIDs[idx - cols]) }
                return exitDisplayItem(
                    at: firstItemIdx,
                    direction: .up,
                    in: layout,
                    blocks: blocks,
                    displayedLinkItemIDs: displayedLinkItemIDs,
                    acceptsPluginBlockFocus: acceptsPluginBlockFocus,
                    allowsVirtualBlockFocus: allowsVirtualBlockFocus
                )
            }
        }

        let linear = direction.linearDirection
        switch current {
        case .gapCursor(let anchor):
            guard let boundaryIdx = boundaryIndex(for: anchor, in: blocks) else { return nil }
            if linear == .up {
                // Find the last display item before the first item at/after `boundaryIdx`.
                let firstAtOrAfter = layout.items.firstIndex {
                    if let idx = $0.firstMarkdownBlockIndex { return idx >= boundaryIdx }
                    return false
                } ?? layout.items.count
                return enterDisplayItem(
                    at: firstAtOrAfter - 1,
                    edge: .end,
                    in: layout,
                    blocks: blocks,
                    displayedLinkItemIDs: displayedLinkItemIDs,
                    acceptsPluginBlockFocus: acceptsPluginBlockFocus,
                    allowsVirtualBlockFocus: allowsVirtualBlockFocus
                )
            } else {
                guard boundaryIdx < blocks.count else { return nil }
                guard let targetItemIdx = layout.items.firstIndex(where: {
                    $0.firstMarkdownBlockIndex == boundaryIdx
                }) else {
                    return nil
                }
                return enterDisplayItem(
                    at: targetItemIdx,
                    edge: .start,
                    in: layout,
                    blocks: blocks,
                    displayedLinkItemIDs: displayedLinkItemIDs,
                    acceptsPluginBlockFocus: acceptsPluginBlockFocus,
                    allowsVirtualBlockFocus: allowsVirtualBlockFocus
                )
            }

        case .linkListRows(let blockID, let rows):
            let displayed = displayedLinkItemIDs(blockID)
            if let focusIdx = displayed.firstIndex(of: rows.focusID) {
                let nextRowIdx = linear == .up ? focusIdx - 1 : focusIdx + 1
                if displayed.indices.contains(nextRowIdx) {
                    return .linkListRow(blockID: blockID, itemID: displayed[nextRowIdx])
                }
            }
            guard let itemIdx = displayItemIndex(for: current, in: layout) else { return nil }
            return exitDisplayItem(
                at: itemIdx,
                direction: linear,
                in: layout,
                blocks: blocks,
                displayedLinkItemIDs: displayedLinkItemIDs,
                acceptsPluginBlockFocus: acceptsPluginBlockFocus,
                allowsVirtualBlockFocus: allowsVirtualBlockFocus
            )

        default:
            guard let itemIdx = displayItemIndex(for: current, in: layout) else { return nil }
            return exitDisplayItem(
                at: itemIdx,
                direction: linear,
                in: layout,
                blocks: blocks,
                displayedLinkItemIDs: displayedLinkItemIDs,
                acceptsPluginBlockFocus: acceptsPluginBlockFocus,
                allowsVirtualBlockFocus: allowsVirtualBlockFocus
            )
        }
    }
}

private extension EditorDisplayItem {
    var isContinuationProseSlice: Bool {
        if case .proseSlice(let slice) = self { return slice.sliceIndex > 0 }
        return false
    }
}
