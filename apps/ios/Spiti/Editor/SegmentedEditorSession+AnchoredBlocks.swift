import Foundation
import SpitiMarkdown
import SpitiDesignSystem
import SpitiExtensionPoints
import SpitiCore

extension SegmentedEditorSession {
    // MARK: - Anchored Virtual Block Synchronization & Live Prose Slicing

    var displayLayout: EditorDisplayLayout {
        let structRev = parsedStructureRevision
        let projRev = projectionRevision
        let cols = galleryColumnCount
        return projectionController.displayLayout(
            structureRevision: structRev,
            projectionRevision: projRev,
            galleryColumnCount: cols,
            blocks: _parsed.blocks,
            sourceRangesByBlockID: {
                let doc = self.persistedDocument
                var ranges: [UUID: NSRange] = [:]
                ranges.reserveCapacity(min(doc.blocks.count, doc.blockRanges.count))
                for (idx, block) in doc.blocks.enumerated() where idx < doc.blockRanges.count {
                    ranges[block.id] = doc.blockRanges[idx]
                }
                return ranges
            },
            resolveAssetPath: { target in
                self.store?.resolveAssetPath(target, relativeTo: self.path)
            }
        )
    }

    func enterBlock(at index: Int, edge: BlockEdge) {
        guard let destination = SegmentedEditorNavigation.enterMarkdownBlock(
            at: index,
            edge: edge,
            in: displayLayout,
            blocks: parsed.blocks,
            displayedLinkItemIDs: { self.displayedLinkItemIDs(for: $0) },
            acceptsPluginBlockFocus: { self.acceptsPluginBlockFocus(language: $0, source: $1) },
            allowsVirtualBlockFocus: allowsEditing
        ) else { return }
        applyNavigationDestination(destination)
    }

    func syncAnchoredBlocks(_ blocks: [ScopedAnchoredBlock], bodySourceOffsetUTF16: Int) {
        switch projectionController.syncAnchoredBlocks(
            blocks,
            bodySourceOffsetUTF16: bodySourceOffsetUTF16,
            focusedProseBlockID: focusedProseID
        ) {
        case .unchanged:
            break
        case .contentOnly(let changedByID):
            if case .pluginBlockFocus(.virtual(let id)) = selection,
               let updated = changedByID[id],
               !updated.block.acceptsFocus {
                selection = .virtualPluginBlock(id)
            }
        case .structural:
            projectionRevision &+= 1
            reconcileSelection()
        }
    }

    private func proseBlockEntry(id: UUID) -> (index: Int, text: String)? {
        for (idx, block) in _parsed.blocks.enumerated() {
            if case .prose(let blockID, let text) = block, blockID == id {
                return (idx, text)
            }
        }
        return nil
    }

    func proseSliceLayout(for blockID: UUID) -> ProseSliceLayout {
        _ = displayLayout
        let len = proseBlockEntry(id: blockID).map { ($0.text as NSString).length } ?? 0
        return projectionController.sliceLayout(for: blockID, fallbackTextLength: len)
    }

    func proseSliceText(for sliceID: ProseSliceID) -> String {
        guard let entry = proseBlockEntry(id: sliceID.blockID) else { return "" }
        return proseSliceLayout(for: sliceID.blockID).sliceText(at: sliceID.sliceIndex, in: entry.text)
    }

    func proseSliceRange(for sliceID: ProseSliceID) -> NSRange {
        let layout = proseSliceLayout(for: sliceID.blockID)
        guard layout.slices.indices.contains(sliceID.sliceIndex) else {
            return NSRange(location: 0, length: 0)
        }
        return layout.slices[sliceID.sliceIndex].range
    }

    /// Returns cached cross-slice CommonMark link-reference-definition context for split slices
    /// (`sliceCount > 1`) in O(1), preserving first-definition-wins precedence.
    func proseSliceContext(for sliceID: ProseSliceID) -> MarkdownProseSliceContext? {
        guard let entry = proseBlockEntry(id: sliceID.blockID) else { return nil }
        let layout = proseSliceLayout(for: sliceID.blockID)
        return projectionController.cachedSliceContext(
            for: sliceID,
            fullProseText: entry.text,
            sliceLayout: layout
        )
    }

    /// Splices `newSliceText` into `_parsed.blocks` and shifts subsequent slice ranges in-place
    /// inside `@ObservationIgnored` `projectionController` with zero `@Observable` bumps.
    func updateProseSlice(for sliceID: ProseSliceID, text newSliceText: String) {
        guard allowsEditing,
              let entry = proseBlockEntry(id: sliceID.blockID) else {
            return
        }
        let fullText = entry.text
        let layout = proseSliceLayout(for: sliceID.blockID)
        guard layout.slices.indices.contains(sliceID.sliceIndex) else {
            updateProse(blockID: sliceID.blockID, text: newSliceText)
            return
        }
        if layout.slices.count == 1 {
            updateProse(blockID: sliceID.blockID, text: newSliceText)
            projectionController.applyInPlaceSliceEdit(
                blockID: sliceID.blockID,
                sliceIndex: 0,
                oldSliceText: fullText,
                newSliceText: newSliceText,
                updatedFullText: newSliceText
            )
            return
        }
        let span = layout.slices[sliceID.sliceIndex].range
        let ns = fullText as NSString
        let loc = max(0, min(span.location, ns.length))
        let len = max(0, min(span.length, ns.length - loc))
        let clampedSpan = NSRange(location: loc, length: len)
        let oldSliceText = ns.substring(with: clampedSpan)
        guard !oldSliceText.utf16.elementsEqual(newSliceText.utf16) else { return }
        let updatedFullText = ns.replacingCharacters(in: clampedSpan, with: newSliceText)
        let changedRefKeys = projectionController.applyInPlaceSliceEdit(
            blockID: sliceID.blockID,
            sliceIndex: sliceID.sliceIndex,
            oldSliceText: oldSliceText,
            newSliceText: newSliceText,
            updatedFullText: updatedFullText
        )
        // Commit `_parsed.blocks` BEFORE notifying sibling slices so synchronous restyle reads
        // the updated text and updated slice ranges together.
        updateProse(blockID: sliceID.blockID, text: updatedFullText)
        if !changedRefKeys.isEmpty {
            projectionController.notifyReferenceContextChanged(
                blockID: sliceID.blockID,
                changedKeys: changedRefKeys
            )
        }
    }

    /// Composes full-block `(before, after)` strings when splitting a prose slice for
    /// checklist spawning or attachment insertion.
    func composeWholeBlockBeforeAfter(
        for sliceID: ProseSliceID,
        sliceBefore: String,
        sliceAfter: String
    ) -> (before: String, after: String) {
        guard let entry = proseBlockEntry(id: sliceID.blockID) else {
            return (sliceBefore, sliceAfter)
        }
        let fullText = entry.text
        let layout = proseSliceLayout(for: sliceID.blockID)
        guard layout.slices.count > 1,
              layout.slices.indices.contains(sliceID.sliceIndex) else {
            return (sliceBefore, sliceAfter)
        }
        let ns = fullText as NSString
        let span = layout.slices[sliceID.sliceIndex].range
        let loc = max(0, min(span.location, ns.length))
        let end = max(loc, min(NSMaxRange(span), ns.length))
        let prefix = loc > 0 ? ns.substring(with: NSRange(location: 0, length: loc)) : ""
        let suffix = end < ns.length ? ns.substring(with: NSRange(location: end, length: ns.length - end)) : ""
        return (prefix + sliceBefore, sliceAfter + suffix)
    }

    func focusProseSlice(_ sliceID: ProseSliceID, at localOffset: Int? = nil) {
        let sliceText = proseSliceText(for: sliceID)
        let resolvedLocal = localOffset.map { max(0, min($0, (sliceText as NSString).length)) }
            ?? (sliceText as NSString).length
        focusProseSlice(sliceID, selection: NSRange(location: resolvedLocal, length: 0))
    }

    func focusProseSlice(_ sliceID: ProseSliceID, selection localRange: NSRange) {
        let sliceSpan = proseSliceRange(for: sliceID)
        let fullRange = NSRange(location: sliceSpan.location + localRange.location, length: localRange.length)
        proseFocusOffset = localRange.location
        proseFocusSelection = localRange
        setLastProseSelection(fullRange, for: sliceID.blockID)
        onRequestActiveField?(nil)
        setSelection(.prose(sliceID))
        setLastInsertionAnchorProse(blockID: sliceID.blockID, selection: fullRange)
        proseFocusTokens[sliceID, default: 0] += 1
    }

    func updateProseSliceSelection(sliceID: ProseSliceID, localSelection: NSRange) {
        let sliceSpan = proseSliceRange(for: sliceID)
        let fullRange = NSRange(location: sliceSpan.location + localSelection.location, length: localSelection.length)
        updateProseSelection(blockID: sliceID.blockID, selection: fullRange)
    }

    @discardableResult
    func moveFocusAcrossDisplayItems(fromProseSlice sliceID: ProseSliceID, delta: Int) -> Bool {
        guard allowsEditing else { return false }
        let direction: NavigationDirection = delta < 0 ? .up : .down
        if selection != .prose(sliceID) {
            selection = .prose(sliceID)
        }
        return navigate(direction: direction)
    }

    /// Backspace at offset 0 of a continuation prose slice (`sliceIndex > 0`) joins it onto
    /// `sliceIndex - 1` by removing the interstitial separator (normal Undoable `"Delete"`),
    /// so a virtual block never traps the user's cursor.
    @discardableResult
    func handleProseSliceBackspaceAtStart(sliceID: ProseSliceID) -> Bool {
        guard sliceID.sliceIndex > 0 else {
            return handleProseBackspaceAtStart(blockID: sliceID.blockID)
        }
        return mergeProseSlice(blockID: sliceID.blockID, mergingSliceIndex: sliceID.sliceIndex, intoPrevious: true)
    }

    /// Forward Delete at end of a prose slice before a continuation slice joins `sliceIndex + 1`
    /// onto `sliceIndex` symmetrically.
    @discardableResult
    func handleProseSliceForwardDeleteAtEnd(sliceID: ProseSliceID) -> Bool {
        let layout = proseSliceLayout(for: sliceID.blockID)
        guard sliceID.sliceIndex + 1 < layout.slices.count else {
            return handleProseForwardDeleteAtEnd(blockID: sliceID.blockID)
        }
        return mergeProseSlice(blockID: sliceID.blockID, mergingSliceIndex: sliceID.sliceIndex + 1, intoPrevious: false)
    }

    @discardableResult
    private func mergeProseSlice(blockID: UUID, mergingSliceIndex: Int, intoPrevious: Bool) -> Bool {
        guard allowsEditing,
              let blockIndex = _parsed.blocks.firstIndex(where: { $0.id == blockID }),
              case .prose(_, let fullText) = _parsed.blocks[blockIndex] else {
            return false
        }
        let layout = proseSliceLayout(for: blockID)
        let prevIndex = mergingSliceIndex - 1
        guard prevIndex >= 0, mergingSliceIndex < layout.slices.count else { return false }
        let prevSpan = layout.slices[prevIndex]
        let nextSpan = layout.slices[mergingSliceIndex]
        let joinFullOffset = NSMaxRange(prevSpan.range)
        let removeRange = NSRange(location: joinFullOffset, length: max(0, nextSpan.range.location - joinFullOffset))
        guard removeRange.length > 0 else { return false }

        let ns = fullText as NSString
        guard NSMaxRange(removeRange) <= ns.length else { return false }
        let beforeFullOffset = intoPrevious ? nextSpan.range.location : joinFullOffset
        let beforeSel = UndoSelection.prose(blockIndex: blockIndex, range: NSRange(location: beforeFullOffset, length: 0))
        let afterSel = UndoSelection.prose(blockIndex: blockIndex, range: NSRange(location: joinFullOffset, length: 0))

        let mergedText = ns.replacingCharacters(in: removeRange, with: "")
        var updated = parsed
        updated.blocks[blockIndex] = .prose(id: blockID, text: mergedText)
        _ = projectionController.unfreezeFocusedProse(blockID: blockID)
        projectionController.invalidateLayoutCache()
        projectionRevision &+= 1
        _ = commitParsedDocument(
            updated,
            undoActionName: "Delete",
            isStructural: true,
            selectionBefore: beforeSel,
            selectionAfter: afterSel
        )
        let mapped = proseSliceLayout(for: blockID).sliceSelection(forWholeBlockRange: NSRange(location: joinFullOffset, length: 0))
        focusProseSlice(ProseSliceID(blockID: blockID, sliceIndex: mapped.sliceIndex), selection: mapped.localRange)
        return true
    }

    // MARK: - Unified Plugin Block Focus, Selection & Source Updates

    var selectedVirtualPluginBlockID: ScopedID? {
        if case .virtualPluginBlock(let id) = selection { return id }
        return nil
    }

    var focusedPluginBlockTarget: PluginBlockTarget? {
        if case .pluginBlockFocus(let target) = selection { return target }
        return nil
    }

    func pluginBlockFocusRequest(for target: PluginBlockTarget) -> BlockFocusRequest? {
        guard let req = pluginBlockFocusRequest, req.target == target else { return nil }
        return req.request
    }

    func selectVirtualPluginBlock(_ scopedID: ScopedID) {
        guard projectionController.anchoredBlocks.contains(where: { $0.id == scopedID }) else { return }
        flushPendingPersist()
        commitQuickNoteIfNeeded()
        setSelection(.virtualPluginBlock(scopedID))
    }

    func focusPluginBlock(target: PluginBlockTarget, edge: BlockEdge) {
        guard allowsEditing else { return }
        flushPendingPersist()
        commitQuickNoteIfNeeded()
        pluginClaimedFocus = false
        bumpPluginBlockFocusRequest(target: target, edge: edge)
        setSelection(.pluginBlockFocus(target))
    }

    func claimPluginBlockFocus(target: PluginBlockTarget) {
        guard allowsEditing else { return }
        switch target {
        case .fenced(let blockID):
            guard parsed.blocks.contains(where: {
                if case .pluginBlock(let id, _, _, _) = $0 { return id == blockID }
                return false
            }) else { return }
        case .virtual(let scopedID):
            guard projectionController.anchoredBlocks.contains(where: { $0.id == scopedID }) else { return }
        }
        pluginClaimedFocus = true
        if selection != .pluginBlockFocus(target) {
            setSelection(.pluginBlockFocus(target))
        }
    }

    func releasePluginBlockFocus(target: PluginBlockTarget) {
        if case .pluginBlockFocus(let activeTarget) = selection, activeTarget == target {
            pluginClaimedFocus = false
            pluginBlockFocusRequest = nil
            setSelection(nil)
        }
    }

    func exitPluginBlockFocus(target: PluginBlockTarget, direction: BlockVerticalDirection) {
        guard allowsEditing else { return }
        let layout = displayLayout
        guard let itemIndex = SegmentedEditorNavigation.displayItemIndex(
            for: .pluginBlockFocus(target),
            in: layout
        ) else {
            return
        }
        let navDirection: NavigationDirection = (direction == .up) ? .up : .down
        guard let destination = SegmentedEditorNavigation.exitDisplayItem(
            at: itemIndex,
            direction: navDirection,
            in: layout,
            blocks: parsed.blocks,
            displayedLinkItemIDs: { self.displayedLinkItemIDs(for: $0) },
            acceptsPluginBlockFocus: { self.acceptsPluginBlockFocus(language: $0, source: $1) },
            allowsVirtualBlockFocus: allowsEditing
        ) else {
            return
        }
        pluginClaimedFocus = false
        pluginBlockFocusRequest = nil
        applyNavigationDestination(destination)
    }

    func updatePluginBlockSource(blockID: UUID, newSource: String, undoActionName: String? = nil) {
        guard allowsEditing else { return }
        flushPendingPersist()
        guard let idx = parsed.blocks.firstIndex(where: { $0.id == blockID }),
              case .pluginBlock(_, let language, let existingSource, let fence) = parsed.blocks[idx],
              existingSource != newSource else {
            return
        }
        let beforeSelection = captureCurrentSelection()
        var updated = parsed
        updated.blocks[idx] = .pluginBlock(id: blockID, language: language, rawCode: newSource, fence: fence)
        _ = commitParsedDocument(
            updated,
            undoActionName: undoActionName ?? "Edit Block",
            isStructural: true,
            selectionBefore: beforeSelection,
            selectionAfter: beforeSelection
        )
    }

    /// Programmatically scrolls to and focuses/selects an anchored virtual block.
    @discardableResult
    func focusAnchoredBlock(_ scopedID: ScopedID) -> Bool {
        guard let hostBlock = projectionController.anchoredBlocks.first(where: { $0.id == scopedID }) else {
            return false
        }
        if allowsEditing && hostBlock.block.acceptsFocus {
            focusPluginBlock(target: .virtual(scopedID), edge: .start)
        } else {
            selectVirtualPluginBlock(scopedID)
        }
        requestScrollToDisplayItem(.virtualPluginBlock(scopedID))
        return true
    }
}
