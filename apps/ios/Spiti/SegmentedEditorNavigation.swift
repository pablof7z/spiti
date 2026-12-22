import Foundation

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

    func steppingFocus(direction: VerticalDirection, in displayedIDs: [UUID]) -> LinkRowSelection? {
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
    case title
    case prose(blockID: UUID)
    case checklistItem(blockID: UUID, itemID: UUID)
    case table(blockID: UUID)
    /// Coarse focus inside a `.linkList` inline text field; `SegmentedLinkListController` owns sub-row field state.
    case linkListEdit(blockID: UUID)
    /// Multi-row (1...N) selection inside a `.linkList` block.
    case linkListRows(blockID: UUID, rows: LinkRowSelection)
    /// Whole-block `NodeSelection` on any `SegmentedBlock.isAtomicBlock`.
    case atomicBlock(blockID: UUID)
    /// Plugin-managed interactive focus inside a `.pluginBlock`.
    case pluginBlockFocus(blockID: UUID)
    /// Ephemeral boundary caret between/before/after non-prose blocks (never persisted to Markdown).
    case gapCursor(GapAnchor)
}

enum VerticalDirection: Equatable {
    case up
    case down
}

enum NavigationAxis: Equatable {
    case vertical
    case horizontal
}

enum BlockEdge: Equatable {
    case start
    case end
}

enum NavigationDestination: Equatable {
    case title
    case prose(blockID: UUID, atEnd: Bool)
    case checklistItem(blockID: UUID, itemID: UUID)
    case linkListEdit(blockID: UUID, itemID: UUID)
    case linkListRow(blockID: UUID, itemID: UUID)
    case atomicBlock(blockID: UUID)
    case pluginBlockFocus(blockID: UUID, edge: BlockEdge)
    case gapCursor(GapAnchor)
}

/// Pure, stateless vertical navigation and gap-boundary algebra over `[SegmentedBlock]`.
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

    /// True iff boundary `index` (`0...blocks.count`) sits before/between/after visible non-prose blocks
    /// with no `.prose` neighbor on either side and no phantom double gap across invisible 0-row link lists.
    static func isGapBoundary(
        at index: Int,
        in blocks: [SegmentedBlock],
        displayedLinkItemIDs: (UUID) -> [UUID]
    ) -> Bool {
        guard !blocks.isEmpty, index >= 0, index <= blocks.count else { return false }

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

    /// Enters `blocks[index]` from `edge` (`.start` when moving down, `.end` when moving up),
    /// skipping empty checklists/linkLists and stopping at valid `.gapCursor` boundaries around `.table`.
    static func enterBlock(
        at index: Int,
        edge: BlockEdge,
        in blocks: [SegmentedBlock],
        displayedLinkItemIDs: (UUID) -> [UUID],
        acceptsPluginBlockFocus: (String, String) -> Bool = { _, _ in false }
    ) -> NavigationDestination? {
        if index < 0 {
            return .title
        }
        if index >= blocks.count {
            if isGapBoundary(at: blocks.count, in: blocks, displayedLinkItemIDs: displayedLinkItemIDs) {
                return .gapCursor(.trailing)
            }
            return nil
        }

        let block = blocks[index]
        switch block {
        case .prose(let id, _):
            return .prose(blockID: id, atEnd: edge == .end)

        case .checklist(let blockID, let items):
            if let item = (edge == .start ? items.first : items.last) {
                return .checklistItem(blockID: blockID, itemID: item.id)
            }
            let nextIdx = edge == .start ? index + 1 : index - 1
            return enterBlock(
                at: nextIdx,
                edge: edge,
                in: blocks,
                displayedLinkItemIDs: displayedLinkItemIDs,
                acceptsPluginBlockFocus: acceptsPluginBlockFocus
            )

        case .linkList(let blockID, _):
            let displayed = displayedLinkItemIDs(blockID)
            if let itemID = (edge == .start ? displayed.first : displayed.last) {
                return .linkListEdit(blockID: blockID, itemID: itemID)
            }
            let nextIdx = edge == .start ? index + 1 : index - 1
            return enterBlock(
                at: nextIdx,
                edge: edge,
                in: blocks,
                displayedLinkItemIDs: displayedLinkItemIDs,
                acceptsPluginBlockFocus: acceptsPluginBlockFocus
            )

        case .pluginBlock(let id, let language, let rawCode, _):
            if acceptsPluginBlockFocus(language, rawCode) {
                return .pluginBlockFocus(blockID: id, edge: edge)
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
                if isGapBoundary(at: index + 1, in: blocks, displayedLinkItemIDs: displayedLinkItemIDs) {
                    return .gapCursor(gapAnchor(forBoundaryIndex: index + 1, in: blocks))
                }
                return enterBlock(
                    at: index + 1,
                    edge: .start,
                    in: blocks,
                    displayedLinkItemIDs: displayedLinkItemIDs,
                    acceptsPluginBlockFocus: acceptsPluginBlockFocus
                )
            } else {
                if isGapBoundary(at: index, in: blocks, displayedLinkItemIDs: displayedLinkItemIDs) {
                    return .gapCursor(gapAnchor(forBoundaryIndex: index, in: blocks))
                }
                return enterBlock(
                    at: index - 1,
                    edge: .end,
                    in: blocks,
                    displayedLinkItemIDs: displayedLinkItemIDs,
                    acceptsPluginBlockFocus: acceptsPluginBlockFocus
                )
            }
        }
    }

    /// Pure vertical transition from `current` in `direction`.
    static func step(
        from current: EditorSelection,
        direction: VerticalDirection,
        blocks: [SegmentedBlock],
        displayedLinkItemIDs: (UUID) -> [UUID],
        acceptsPluginBlockFocus: (String, String) -> Bool = { _, _ in false }
    ) -> NavigationDestination? {
        switch current {
        case .title:
            guard direction == .down else { return nil }
            if isGapBoundary(at: 0, in: blocks, displayedLinkItemIDs: displayedLinkItemIDs) {
                return .gapCursor(gapAnchor(forBoundaryIndex: 0, in: blocks))
            }
            return enterBlock(
                at: 0,
                edge: .start,
                in: blocks,
                displayedLinkItemIDs: displayedLinkItemIDs,
                acceptsPluginBlockFocus: acceptsPluginBlockFocus
            )

        case .gapCursor(let anchor):
            guard let boundaryIdx = boundaryIndex(for: anchor, in: blocks) else { return nil }
            if direction == .up {
                return enterBlock(
                    at: boundaryIdx - 1,
                    edge: .end,
                    in: blocks,
                    displayedLinkItemIDs: displayedLinkItemIDs,
                    acceptsPluginBlockFocus: acceptsPluginBlockFocus
                )
            } else {
                guard boundaryIdx < blocks.count else { return nil }
                return enterBlock(
                    at: boundaryIdx,
                    edge: .start,
                    in: blocks,
                    displayedLinkItemIDs: displayedLinkItemIDs,
                    acceptsPluginBlockFocus: acceptsPluginBlockFocus
                )
            }

        case .linkListRows(let blockID, let rows):
            let displayed = displayedLinkItemIDs(blockID)
            if let focusIdx = displayed.firstIndex(of: rows.focusID) {
                let nextRowIdx = direction == .up ? focusIdx - 1 : focusIdx + 1
                if displayed.indices.contains(nextRowIdx) {
                    return .linkListRow(blockID: blockID, itemID: displayed[nextRowIdx])
                }
            }
            guard let blockIndex = blocks.firstIndex(where: { $0.id == blockID }) else { return nil }
            return exitBlock(
                at: blockIndex,
                direction: direction,
                in: blocks,
                displayedLinkItemIDs: displayedLinkItemIDs,
                acceptsPluginBlockFocus: acceptsPluginBlockFocus
            )

        case .prose(let blockID),
             .checklistItem(let blockID, _),
             .table(let blockID),
             .linkListEdit(let blockID),
             .atomicBlock(let blockID),
             .pluginBlockFocus(let blockID):
            guard let blockIndex = blocks.firstIndex(where: { $0.id == blockID }) else { return nil }
            return exitBlock(
                at: blockIndex,
                direction: direction,
                in: blocks,
                displayedLinkItemIDs: displayedLinkItemIDs,
                acceptsPluginBlockFocus: acceptsPluginBlockFocus
            )
        }
    }

    static func exitBlock(
        at blockIndex: Int,
        direction: VerticalDirection,
        in blocks: [SegmentedBlock],
        displayedLinkItemIDs: (UUID) -> [UUID],
        acceptsPluginBlockFocus: (String, String) -> Bool = { _, _ in false }
    ) -> NavigationDestination? {
        if direction == .up {
            if isGapBoundary(at: blockIndex, in: blocks, displayedLinkItemIDs: displayedLinkItemIDs) {
                return .gapCursor(gapAnchor(forBoundaryIndex: blockIndex, in: blocks))
            }
            return enterBlock(
                at: blockIndex - 1,
                edge: .end,
                in: blocks,
                displayedLinkItemIDs: displayedLinkItemIDs,
                acceptsPluginBlockFocus: acceptsPluginBlockFocus
            )
        } else {
            let nextBoundary = blockIndex + 1
            // Skip invisible blocks after `blockIndex` so we find the real next boundary.
            var resolvedBoundary = nextBoundary
            while resolvedBoundary < blocks.count && !isVisibleBlock(blocks[resolvedBoundary], displayedLinkItemIDs: displayedLinkItemIDs) {
                resolvedBoundary += 1
            }
            if isGapBoundary(at: resolvedBoundary, in: blocks, displayedLinkItemIDs: displayedLinkItemIDs) {
                return .gapCursor(gapAnchor(forBoundaryIndex: resolvedBoundary, in: blocks))
            }
            return enterBlock(
                at: resolvedBoundary,
                edge: .start,
                in: blocks,
                displayedLinkItemIDs: displayedLinkItemIDs,
                acceptsPluginBlockFocus: acceptsPluginBlockFocus
            )
        }
    }
}
