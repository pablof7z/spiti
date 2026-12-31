import Combine
import SpitiMarkdown
import Foundation
import SpitiExtensionPoints
import SpitiCore

/// Non-`@Observable` controller held via `@ObservationIgnored` on `SegmentedEditorSession`.
/// Owns anchored-block sync, frontmatter offset translation, live in-place prose slice ranges,
/// focused-prose slice freezing, scoped CommonMark reference-definition change signals,
/// and O(1) `EditorDisplayLayout` caching.
@MainActor
final class EditorProjectionController {
    private struct CacheKey: Equatable {
        let structureRevision: Int
        let projectionRevision: Int
        let galleryColumnCount: Int
    }

    private struct PlacementKey: Equatable {
        let id: ScopedID
        let utf16SourceRange: Range<Int>
        let sortOrder: Int
        let acceptsFocus: Bool
    }

    private struct CachedTopLevelRanges {
        let text: String
        let ranges: [NSRange]
    }

    enum AnchoredSyncResult {
        case unchanged
        case contentOnly([ScopedID: ScopedAnchoredBlock])
        case structural
    }

    /// Scoped signal emitted ONLY when a split prose block (`sliceCount > 1`) has its
    /// effective CommonMark link-reference-definition table modified during typing.
    /// Carries the byte-exact changed keys so sibling slices restyle only if they reference one.
    let proseReferenceContextDidChange = PassthroughSubject<(blockID: UUID, changedKeys: Set<Data>), Never>()

    /// Scoped signal emitted when a virtual plugin block updates its `contentVersion` or
    /// `acceptsFocus` without changing placement, waking ONLY that block's leaf view.
    let virtualBlockContentDidChange = PassthroughSubject<ScopedAnchoredBlock, Never>()

    private(set) var anchoredBlocks: [ScopedAnchoredBlock] = []
    private(set) var bodySourceOffsetUTF16: Int = 0
    private var bodyAnchoredBlocks: [BodyAnchoredBlock] = []
    private struct CachedSliceReferenceDefs {
        var fullProseText: String
        var layoutVersion: Int
        var hasAnyDefinitions: Bool
        var sliceTexts: [String]
        var perSliceDefs: [[CommonMarkReferenceDefinition]]
        /// Single shared O(D) byte-exact first-definition-wins table across all slices of this prose block.
        var resolvedReferences: [Data: ResolvedProseReference]

        static func empty(fullProseText: String, layoutVersion: Int) -> CachedSliceReferenceDefs {
            CachedSliceReferenceDefs(
                fullProseText: fullProseText,
                layoutVersion: layoutVersion,
                hasAnyDefinitions: false,
                sliceTexts: [],
                perSliceDefs: [],
                resolvedReferences: [:]
            )
        }

        init(
            fullProseText: String,
            layoutVersion: Int,
            hasAnyDefinitions: Bool,
            sliceTexts: [String],
            perSliceDefs: [[CommonMarkReferenceDefinition]],
            resolvedReferences: [Data: ResolvedProseReference]? = nil
        ) {
            self.fullProseText = fullProseText
            self.layoutVersion = layoutVersion
            self.hasAnyDefinitions = hasAnyDefinitions
            self.sliceTexts = sliceTexts
            self.perSliceDefs = perSliceDefs
            self.resolvedReferences = resolvedReferences ?? (hasAnyDefinitions ? Self.merge(perSliceDefs) : [:])
        }

        mutating func updateSlice(
            at index: Int,
            fullProseText: String,
            layoutVersion: Int,
            text: String,
            defs: [CommonMarkReferenceDefinition]
        ) {
            self.fullProseText = fullProseText
            self.layoutVersion = layoutVersion
            sliceTexts[index] = text
            perSliceDefs[index] = defs
            let merged = Self.merge(perSliceDefs)
            self.resolvedReferences = merged
            self.hasAnyDefinitions = !merged.isEmpty
        }

        /// Single O(D) pass merging per-slice definitions with CommonMark first-definition-wins precedence.
        static func merge(_ perSliceDefs: [[CommonMarkReferenceDefinition]]) -> [Data: ResolvedProseReference] {
            var merged: [Data: ResolvedProseReference] = [:]
            for (sliceIdx, defs) in perSliceDefs.enumerated() {
                for def in defs where merged[def.labelKey] == nil {
                    merged[def.labelKey] = ResolvedProseReference(sliceIndex: sliceIdx, definition: def)
                }
            }
            return merged
        }
    }

    private var liveSliceLayoutsByBlockID: [UUID: ProseSliceLayout] = [:]
    private var sliceLayoutVersionByBlockID: [UUID: Int] = [:]
    private var topLevelRangesByBlockID: [UUID: CachedTopLevelRanges] = [:]
    /// Per-block cached CommonMark link reference definitions surviving geometry/focus invalidations
    /// and keyed by O(1) `(layoutVersion, fullProseText)` without allocating range arrays on lookup.
    private var sliceReferenceDefsByBlockID: [UUID: CachedSliceReferenceDefs] = [:]
    /// Independent per-block content storage so `contentVersion`-only updates
    /// mutate in O(changed) without touching `cachedLayout.items` (zero Swift Array CoW copy).
    private(set) var liveAnchoredBlocksByID: [ScopedID: ScopedAnchoredBlock] = [:]
    private var frozenFocusedProseBlockID: UUID? = nil
    private var hasDeferredFrozenAnchorUpdate: Bool = false
    private var cachedKey: CacheKey? = nil
    private var cachedLayout: EditorDisplayLayout = EditorDisplayLayout(items: [], gridGroups: [], proseSliceLayouts: [:])

    func reset() {
        anchoredBlocks = []
        bodySourceOffsetUTF16 = 0
        bodyAnchoredBlocks = []
        liveSliceLayoutsByBlockID.removeAll()
        sliceLayoutVersionByBlockID.removeAll()
        topLevelRangesByBlockID.removeAll()
        sliceReferenceDefsByBlockID.removeAll()
        liveAnchoredBlocksByID.removeAll()
        frozenFocusedProseBlockID = nil
        hasDeferredFrozenAnchorUpdate = false
        cachedKey = nil
    }

    func liveAnchoredBlock(for id: ScopedID) -> ScopedAnchoredBlock? {
        liveAnchoredBlocksByID[id]
    }

    /// Lazy per-block CommonMark reference-definition lookup.
    /// - O(1) cache hit via `(layoutVersion, fullProseText)` with ZERO allocation.
    /// - O(1) fast-path when `fullProseText` has no `]:`.
    /// - O(D) total shared dictionary across all slices (zero O(S²) string copies).
    func cachedSliceContext(
        for sliceID: ProseSliceID,
        fullProseText: String,
        sliceLayout: ProseSliceLayout
    ) -> MarkdownProseSliceContext? {
        guard sliceLayout.slices.count > 1,
              sliceLayout.slices.indices.contains(sliceID.sliceIndex) else {
            return nil
        }
        let version = sliceLayoutVersionByBlockID[sliceID.blockID] ?? 0
        if let existing = sliceReferenceDefsByBlockID[sliceID.blockID],
           existing.layoutVersion == version,
           existing.fullProseText == fullProseText {
            guard existing.hasAnyDefinitions else { return nil }
            return MarkdownProseSliceContext(
                sliceIndex: sliceID.sliceIndex,
                resolvedReferences: existing.resolvedReferences
            )
        }
        guard fullProseText.contains("]:") else {
            sliceReferenceDefsByBlockID[sliceID.blockID] = .empty(
                fullProseText: fullProseText,
                layoutVersion: version
            )
            return nil
        }
        let sliceTexts = sliceLayout.slices.indices.map { sliceLayout.sliceText(at: $0, in: fullProseText) }
        let existing = sliceReferenceDefsByBlockID[sliceID.blockID]
        let perSlice: [[CommonMarkReferenceDefinition]] = sliceTexts.enumerated().map { idx, sliceText in
            if let existing,
               existing.sliceTexts.indices.contains(idx),
               existing.sliceTexts[idx] == sliceText {
                return existing.perSliceDefs[idx]
            }
            return MarkdownProseBlockBoundaries.referenceDefinitions(in: sliceText)
        }
        let anyNonEmpty = perSlice.contains { !$0.isEmpty }
        let built = CachedSliceReferenceDefs(
            fullProseText: fullProseText,
            layoutVersion: version,
            hasAnyDefinitions: anyNonEmpty,
            sliceTexts: sliceTexts,
            perSliceDefs: perSlice
        )
        sliceReferenceDefsByBlockID[sliceID.blockID] = built
        guard built.hasAnyDefinitions else { return nil }
        return MarkdownProseSliceContext(
            sliceIndex: sliceID.sliceIndex,
            resolvedReferences: built.resolvedReferences
        )
    }

    func invalidateLayoutCache() {
        cachedKey = nil
    }

    private static func placementKeys(for blocks: [ScopedAnchoredBlock]) -> [PlacementKey] {
        blocks.map {
            PlacementKey(
                id: $0.id,
                utf16SourceRange: $0.block.utf16SourceRange,
                sortOrder: $0.block.sortOrder,
                acceptsFocus: $0.block.acceptsFocus
            )
        }
    }

    /// Synchronizes host-provided anchored blocks and frontmatter offset.
    /// - Content-only updates (`contentVersion` / `acceptsFocus` with identical placement keys
    ///   and `bodySourceOffsetUTF16`) patch ONLY the changed virtual block slots in `cachedLayout`
    ///   in O(changed) without bumping `projectionRevision`, reparsing prose, or running
    ///   editor-wide `reconcileSelection`.
    @discardableResult
    func syncAnchoredBlocks(
        _ blocks: [ScopedAnchoredBlock],
        bodySourceOffsetUTF16: Int,
        focusedProseBlockID: UUID?
    ) -> AnchoredSyncResult {
        let normalizedOffset = max(0, bodySourceOffsetUTF16)
        guard anchoredBlocks != blocks || self.bodySourceOffsetUTF16 != normalizedOffset else {
            return .unchanged
        }
        let previousBlocks = anchoredBlocks
        let placementUnchanged = self.bodySourceOffsetUTF16 == normalizedOffset
            && Self.placementKeys(for: previousBlocks) == Self.placementKeys(for: blocks)
        self.anchoredBlocks = blocks
        self.bodySourceOffsetUTF16 = normalizedOffset
        self.bodyAnchoredBlocks = blocks.map { hostBlock in
            let r = hostBlock.block.utf16SourceRange
            let isPoint = r.isEmpty
            let fullLookup = isPoint ? r.lowerBound : max(r.lowerBound, r.upperBound - 1)
            let bodyLookup = max(0, fullLookup - normalizedOffset)
            return BodyAnchoredBlock(
                hostBlock: hostBlock,
                bodyLookupOffsetUTF16: bodyLookup,
                isPointAnchor: isPoint
            )
        }
        if placementUnchanged, cachedKey != nil {
            // Content-only update: update ONLY `liveAnchoredBlocksByID` in O(changed) without
            // mutating `cachedLayout.items` (zero Array CoW) or bumping `projectionRevision`.
            var changedByID: [ScopedID: ScopedAnchoredBlock] = [:]
            for (oldBlock, newBlock) in zip(previousBlocks, blocks) where oldBlock != newBlock {
                changedByID[newBlock.id] = newBlock
                liveAnchoredBlocksByID[newBlock.id] = newBlock
            }
            for updated in changedByID.values {
                virtualBlockContentDidChange.send(updated)
            }
            return .contentOnly(changedByID)
        }
        self.liveAnchoredBlocksByID = Dictionary(uniqueKeysWithValues: blocks.map { ($0.id, $0) })
        self.frozenFocusedProseBlockID = focusedProseBlockID
        self.hasDeferredFrozenAnchorUpdate = (focusedProseBlockID != nil)
        self.cachedKey = nil
        return .structural
    }

    /// Unfreezes the previously focused prose block on blur. Only invalidates `cachedKey`
    /// when a structural anchored-block update was deferred while this prose block was focused.
    @discardableResult
    func unfreezeFocusedProse(blockID: UUID) -> Bool {
        guard frozenFocusedProseBlockID == blockID else { return false }
        frozenFocusedProseBlockID = nil
        guard hasDeferredFrozenAnchorUpdate else { return false }
        hasDeferredFrozenAnchorUpdate = false
        cachedKey = nil
        return true
    }

    func setFocusedProseBlock(_ blockID: UUID?) {
        if let blockID {
            frozenFocusedProseBlockID = blockID
        } else if frozenFocusedProseBlockID != nil {
            frozenFocusedProseBlockID = nil
            if hasDeferredFrozenAnchorUpdate {
                hasDeferredFrozenAnchorUpdate = false
                cachedKey = nil
            }
        }
    }

    /// Returns O(1) cached `EditorDisplayLayout` when revisions and column count match,
    /// recomputing only on structural, projection, or column-count changes.
    func displayLayout(
        structureRevision: Int,
        projectionRevision: Int,
        galleryColumnCount: Int,
        blocks: [SegmentedBlock],
        sourceRangesByBlockID: () -> [UUID: NSRange],
        resolveAssetPath: (String) -> String?
    ) -> EditorDisplayLayout {
        let key = CacheKey(
            structureRevision: structureRevision,
            projectionRevision: projectionRevision,
            galleryColumnCount: galleryColumnCount
        )
        if cachedKey == key {
            return cachedLayout
        }

        var overrides: [UUID: ProseSliceLayout] = [:]
        if let frozenID = frozenFocusedProseBlockID,
           let live = liveSliceLayoutsByBlockID[frozenID],
           blocks.contains(where: { $0.id == frozenID }) {
            overrides[frozenID] = live
        }

        let projected = EditorDisplayProjection.project(
            blocks: blocks,
            sourceRangesByBlockID: bodyAnchoredBlocks.isEmpty ? [:] : sourceRangesByBlockID(),
            anchoredBlocks: bodyAnchoredBlocks,
            proseSliceOverrides: overrides,
            topLevelRangesProvider: { blockID, text in
                if let cached = self.topLevelRangesByBlockID[blockID], cached.text == text {
                    return cached.ranges
                }
                let computed = MarkdownProseBlockBoundaries.topLevelBlockRanges(in: text)
                self.topLevelRangesByBlockID[blockID] = CachedTopLevelRanges(text: text, ranges: computed)
                return computed
            },
            columnCount: galleryColumnCount,
            resolveAssetPath: resolveAssetPath
        )
        let activeBlockIDs = Set(blocks.map(\.id))
        if topLevelRangesByBlockID.count > activeBlockIDs.count {
            topLevelRangesByBlockID = topLevelRangesByBlockID.filter { activeBlockIDs.contains($0.key) }
        }
        if sliceReferenceDefsByBlockID.count > activeBlockIDs.count {
            sliceReferenceDefsByBlockID = sliceReferenceDefsByBlockID.filter { activeBlockIDs.contains($0.key) }
        }
        for (blockID, newLayout) in projected.proseSliceLayouts {
            if liveSliceLayoutsByBlockID[blockID] != newLayout {
                sliceLayoutVersionByBlockID[blockID, default: 0] &+= 1
            }
        }
        liveSliceLayoutsByBlockID = projected.proseSliceLayouts
        cachedLayout = projected
        cachedKey = key
        return projected
    }

    func sliceLayout(for blockID: UUID, fallbackTextLength: Int) -> ProseSliceLayout {
        liveSliceLayoutsByBlockID[blockID] ?? .unsplit(utf16Length: fallbackTextLength)
    }

    /// Updates live slice ranges in-place during `updateProseSlice` without bumping any
    /// `@Observable` revision. Returns the byte-exact set of effective `resolvedReferences` keys
    /// whose resolved definition changed so the caller can notify ONLY sibling slices that
    /// actually reference a changed key AFTER committing `_parsed.blocks`.
    @discardableResult
    func applyInPlaceSliceEdit(
        blockID: UUID,
        sliceIndex: Int,
        oldSliceText: String,
        newSliceText: String,
        updatedFullText: String
    ) -> Set<Data> {
        guard var layout = liveSliceLayoutsByBlockID[blockID],
              layout.slices.indices.contains(sliceIndex) else {
            return []
        }
        let oldLength = layout.slices[sliceIndex].range.length
        let newLength = (newSliceText as NSString).length
        let delta = newLength - oldLength
        if delta != 0 {
            layout.slices[sliceIndex].range.length = newLength
            if sliceIndex + 1 < layout.slices.count {
                for j in (sliceIndex + 1)..<layout.slices.count {
                    layout.slices[j].range.location += delta
                }
            }
            liveSliceLayoutsByBlockID[blockID] = layout
            sliceLayoutVersionByBlockID[blockID, default: 0] &+= 1
        }
        guard layout.slices.count > 1 else { return [] }
        let version = sliceLayoutVersionByBlockID[blockID] ?? 0
        if var existing = sliceReferenceDefsByBlockID[blockID] {
            if !existing.hasAnyDefinitions && !newSliceText.contains("]:") {
                existing.fullProseText = updatedFullText
                existing.layoutVersion = version
                sliceReferenceDefsByBlockID[blockID] = existing
                return []
            }
            if existing.perSliceDefs.indices.contains(sliceIndex) {
                let oldDef = existing.perSliceDefs[sliceIndex]
                let newDef = MarkdownProseBlockBoundaries.referenceDefinitions(in: newSliceText)
                if oldDef == newDef {
                    existing.fullProseText = updatedFullText
                    existing.layoutVersion = version
                    existing.sliceTexts[sliceIndex] = newSliceText
                    sliceReferenceDefsByBlockID[blockID] = existing
                    return []
                }
                let oldResolved = existing.resolvedReferences
                existing.updateSlice(
                    at: sliceIndex,
                    fullProseText: updatedFullText,
                    layoutVersion: version,
                    text: newSliceText,
                    defs: newDef
                )
                sliceReferenceDefsByBlockID[blockID] = existing
                return Self.changedReferenceKeys(from: oldResolved, to: existing.resolvedReferences)
            }
        }
        // Cache wasn't materialized yet for this block: short-circuit when neither old nor new
        // slice contains `]:`, otherwise materialize once to diff the effective table.
        guard oldSliceText.contains("]:") || newSliceText.contains("]:") else { return [] }
        let oldDef = MarkdownProseBlockBoundaries.referenceDefinitions(in: oldSliceText)
        let newDef = MarkdownProseBlockBoundaries.referenceDefinitions(in: newSliceText)
        guard oldDef != newDef else { return [] }
        let sliceTexts = layout.slices.indices.map { layout.sliceText(at: $0, in: updatedFullText) }
        var oldPerSlice: [[CommonMarkReferenceDefinition]] = []
        var newPerSlice: [[CommonMarkReferenceDefinition]] = []
        oldPerSlice.reserveCapacity(sliceTexts.count)
        newPerSlice.reserveCapacity(sliceTexts.count)
        for (idx, sliceText) in sliceTexts.enumerated() {
            if idx == sliceIndex {
                oldPerSlice.append(oldDef)
                newPerSlice.append(newDef)
            } else {
                let defs = MarkdownProseBlockBoundaries.referenceDefinitions(in: sliceText)
                oldPerSlice.append(defs)
                newPerSlice.append(defs)
            }
        }
        let oldResolved = CachedSliceReferenceDefs.merge(oldPerSlice)
        let newResolved = CachedSliceReferenceDefs.merge(newPerSlice)
        sliceReferenceDefsByBlockID[blockID] = CachedSliceReferenceDefs(
            fullProseText: updatedFullText,
            layoutVersion: version,
            hasAnyDefinitions: !newResolved.isEmpty,
            sliceTexts: sliceTexts,
            perSliceDefs: newPerSlice,
            resolvedReferences: newResolved
        )
        return Self.changedReferenceKeys(from: oldResolved, to: newResolved)
    }

    private static func changedReferenceKeys(
        from old: [Data: ResolvedProseReference],
        to new: [Data: ResolvedProseReference]
    ) -> Set<Data> {
        var changed = Set<Data>()
        for (key, oldVal) in old where new[key] != oldVal {
            changed.insert(key)
        }
        for (key, newVal) in new where old[key] != newVal {
            changed.insert(key)
        }
        return changed
    }

    func notifyReferenceContextChanged(blockID: UUID, changedKeys: Set<Data>) {
        guard !changedKeys.isEmpty else { return }
        proseReferenceContextDidChange.send((blockID: blockID, changedKeys: changedKeys))
    }
}
