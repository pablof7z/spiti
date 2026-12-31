import Foundation
import SpitiDesignSystem
import SpitiMarkdown
import SpitiExtensionPoints
import SpitiCore

/// Stable identity for one displayed slice of a `.prose` `SegmentedBlock`.
/// Unsplit prose always uses `sliceIndex == 0` so SwiftUI identity stays stable
/// when a virtual block is inserted after paragraph 1.
struct ProseSliceID: Equatable, Hashable, Sendable {
    let blockID: UUID
    let sliceIndex: Int

    init(blockID: UUID, sliceIndex: Int = 0) {
        self.blockID = blockID
        self.sliceIndex = sliceIndex
    }
}

/// One UTF-16 slice within a `.prose` block plus the exact interstitial separator
/// (`\n`, `\n\n`, etc.) that follows it before the next slice.
/// Invariant: `slices.map { text[span.range] + span.separatorAfter }.joined() == fullText`.
struct ProseSliceSpan: Equatable, Hashable, Sendable {
    var range: NSRange
    var separatorAfter: String
}

/// Complete slice layout for a single `.prose` block.
struct ProseSliceLayout: Equatable, Hashable, Sendable {
    var slices: [ProseSliceSpan]

    static func unsplit(utf16Length: Int) -> ProseSliceLayout {
        ProseSliceLayout(slices: [
            ProseSliceSpan(range: NSRange(location: 0, length: max(0, utf16Length)), separatorAfter: "")
        ])
    }

    func sliceText(at sliceIndex: Int, in fullText: String) -> String {
        guard slices.indices.contains(sliceIndex) else { return "" }
        let ns = fullText as NSString
        let span = slices[sliceIndex].range
        let loc = max(0, min(span.location, ns.length))
        let len = max(0, min(span.length, ns.length - loc))
        return ns.substring(with: NSRange(location: loc, length: len))
    }

    func sliceSelection(forWholeBlockRange fullRange: NSRange) -> (sliceIndex: Int, localRange: NSRange) {
        guard !slices.isEmpty else { return (0, NSRange(location: 0, length: 0)) }
        let start = max(0, fullRange.location)
        let end = max(start, NSMaxRange(fullRange))
        for (idx, span) in slices.enumerated() {
            let sliceStart = span.range.location
            let sliceEnd = NSMaxRange(span.range)
            if start <= sliceEnd || idx == slices.count - 1 {
                let localStart = max(0, min(start - sliceStart, span.range.length))
                let localEnd = max(localStart, min(end - sliceStart, span.range.length))
                return (idx, NSRange(location: localStart, length: localEnd - localStart))
            }
        }
        let lastIdx = slices.count - 1
        let lastLen = slices[lastIdx].range.length
        return (lastIdx, NSRange(location: lastLen, length: 0))
    }
}

/// Projected display descriptor for one `.prose` slice inside `EditorDisplayLayout`.
struct ProseSliceItem: Identifiable, Equatable, Hashable {
    let id: ProseSliceID
    let blockIndex: Int
    let sliceCount: Int
    let rangeInBlock: NSRange

    var blockID: UUID { id.blockID }
    var sliceIndex: Int { id.sliceIndex }
}

/// Body-relative anchored virtual block prepared for `EditorDisplayProjection`.
struct BodyAnchoredBlock: Equatable, Hashable, Sendable {
    let hostBlock: ScopedAnchoredBlock
    /// Clamped body-relative UTF-16 lookup offset (already adjusted by `bodySourceOffsetUTF16`
    /// and `upperBound - 1` for non-empty ranges).
    let bodyLookupOffsetUTF16: Int
    let isPointAnchor: Bool
}

/// CommonMark-exact prose boundary resolver backed by `MarkdownProseBlockBoundaries`.
enum ProseParagraphSplitter {
    /// Resolves the end-of-enclosing-block UTF-16 offset in `text` for a local anchor offset
    /// using precomputed CommonMark `topLevelRanges` (parsed at most once per prose block).
    static func enclosingBoundaryUTF16(
        in text: String,
        topLevelRanges: [NSRange],
        at localOffset: Int,
        isPointAnchor: Bool
    ) -> Int {
        let totalLength = (text as NSString).length
        guard totalLength > 0 else { return 0 }
        let clamped = max(0, min(localOffset, totalLength))
        guard !topLevelRanges.isEmpty else { return totalLength }

        // Binary-search monotonically ordered `topLevelRanges` for the last block with `location <= clamped` (O(log P)).
        var low = 0
        var high = topLevelRanges.count
        while low < high {
            let mid = low + (high - low) / 2
            if topLevelRanges[mid].location <= clamped {
                low = mid + 1
            } else {
                high = mid
            }
        }
        if low == 0 {
            return NSMaxRange(topLevelRanges[0])
        }
        return NSMaxRange(topLevelRanges[low - 1])
    }

    /// Convenience overload for tests and single-anchor callers.
    static func enclosingBoundaryUTF16(
        in text: String,
        at localOffset: Int,
        isPointAnchor: Bool
    ) -> Int {
        enclosingBoundaryUTF16(
            in: text,
            topLevelRanges: MarkdownProseBlockBoundaries.topLevelBlockRanges(in: text),
            at: localOffset,
            isPointAnchor: isPointAnchor
        )
    }

    /// Splits `text` at the given sorted, deduplicated UTF-16 boundary offsets while preserving
    /// exact interstitial separators verbatim in `ProseSliceSpan.separatorAfter`.
    static func split(text: String, atBoundaries rawBoundaries: [Int]) -> ProseSliceLayout {
        let ns = text as NSString
        let total = ns.length
        guard total > 0, !rawBoundaries.isEmpty else {
            return .unsplit(utf16Length: total)
        }

        let sortedUnique = Array(Set(rawBoundaries)).sorted()
        var slices: [ProseSliceSpan] = []
        var cursor = 0

        for boundary in sortedUnique {
            let splitEnd = max(cursor, min(boundary, total))
            guard splitEnd < total else { continue }
            // Advance past interstitial blank lines / newlines into the separator.
            var nextStart = splitEnd
            while nextStart < total {
                let unit = ns.character(at: nextStart)
                if unit == 0x0A || unit == 0x0D || unit == 0x20 || unit == 0x09 {
                    nextStart += 1
                } else {
                    break
                }
            }
            // Do not create a trailing empty slice after trailing whitespace.
            guard nextStart < total else { continue }
            // Preserve leading indentation on the next line (back up to the last newline).
            var sepEnd = nextStart
            while sepEnd > splitEnd {
                let prev = ns.character(at: sepEnd - 1)
                if prev == 0x0A || prev == 0x0D {
                    break
                }
                sepEnd -= 1
            }
            guard sepEnd > splitEnd else { continue }
            let separator = ns.substring(with: NSRange(location: splitEnd, length: sepEnd - splitEnd))
            slices.append(ProseSliceSpan(
                range: NSRange(location: cursor, length: splitEnd - cursor),
                separatorAfter: separator
            ))
            cursor = sepEnd
        }

        slices.append(ProseSliceSpan(
            range: NSRange(location: cursor, length: total - cursor),
            separatorAfter: ""
        ))
        return ProseSliceLayout(slices: slices)
    }
}

/// Pure view-layer projection that splits `.prose` blocks into `.proseSlice` items around
/// body-relative anchored virtual blocks and coalesces consecutive standalone images into galleries.
enum EditorDisplayProjection {
    private struct BlockPlacement: Hashable {
        let blockIndex: Int
        /// For `.prose` blocks, the UTF-16 boundary inside the prose block (`<= text.utf16.count`).
        /// For non-prose blocks, `nil` (always placed immediately after the block).
        let proseBoundaryUTF16: Int?
    }

    static func project(
        blocks: [SegmentedBlock],
        sourceRangesByBlockID: [UUID: NSRange] = [:],
        anchoredBlocks: [BodyAnchoredBlock] = [],
        proseSliceOverrides: [UUID: ProseSliceLayout] = [:],
        topLevelRangesProvider: (UUID, String) -> [NSRange] = { _, text in
            MarkdownProseBlockBoundaries.topLevelBlockRanges(in: text)
        },
        columnCount: Int,
        resolveAssetPath: (String) -> String?
    ) -> EditorDisplayLayout {
        let clampedColumns = max(1, columnCount)
        let sortedAnchored = anchoredBlocks.sorted { lhs, rhs in
            if lhs.hostBlock.block.utf16SourceRange.upperBound != rhs.hostBlock.block.utf16SourceRange.upperBound {
                return lhs.hostBlock.block.utf16SourceRange.upperBound < rhs.hostBlock.block.utf16SourceRange.upperBound
            }
            if lhs.hostBlock.block.sortOrder != rhs.hostBlock.block.sortOrder {
                return lhs.hostBlock.block.sortOrder < rhs.hostBlock.block.sortOrder
            }
            if lhs.hostBlock.id.moduleID != rhs.hostBlock.id.moduleID {
                return lhs.hostBlock.id.moduleID < rhs.hostBlock.id.moduleID
            }
            return lhs.hostBlock.id.id < rhs.hostBlock.id.id
        }

        // Map each anchored block to either a prose internal boundary or after a block index.
        // Index block source ranges ONCE in O(B) and resolve each anchor in O(log B).
        // Parse top-level CommonMark ranges at most ONCE per prose block that actually has anchors
        // (and skip parsing completely when the prose block's slice geometry is frozen).
        var anchoredAfterBlock: [Int: [ScopedAnchoredBlock]] = [:]
        var proseBoundariesByBlockIndex: [Int: [Int: [ScopedAnchoredBlock]]] = [:]
        var cachedTopRangesByBlockID: [UUID: [NSRange]] = [:]

        if !blocks.isEmpty && !sortedAnchored.isEmpty {
            var indexedRanges: [(blockIndex: Int, start: Int, end: Int)] = []
            indexedRanges.reserveCapacity(blocks.count)
            for (idx, block) in blocks.enumerated() {
                if let range = sourceRangesByBlockID[block.id] {
                    indexedRanges.append((idx, range.location, NSMaxRange(range)))
                }
            }
            for anchored in sortedAnchored {
                let targetIndex = resolveTargetBlockIndex(
                    forBodyOffset: anchored.bodyLookupOffsetUTF16,
                    blockCount: blocks.count,
                    indexedRanges: indexedRanges
                )
                let block = blocks[targetIndex]
                if case .prose(let blockID, let text) = block {
                    let blockStart = sourceRangesByBlockID[blockID]?.location ?? 0
                    let localOffset = max(0, anchored.bodyLookupOffsetUTF16 - blockStart)
                    if proseSliceOverrides[blockID] != nil {
                        // Frozen prose block: place against existing slice spans without reparsing CommonMark AST.
                        proseBoundariesByBlockIndex[targetIndex, default: [:]][localOffset, default: []].append(anchored.hostBlock)
                    } else {
                        let topRanges: [NSRange]
                        if let cached = cachedTopRangesByBlockID[blockID] {
                            topRanges = cached
                        } else {
                            let computed = topLevelRangesProvider(blockID, text)
                            cachedTopRangesByBlockID[blockID] = computed
                            topRanges = computed
                        }
                        let boundary = ProseParagraphSplitter.enclosingBoundaryUTF16(
                            in: text,
                            topLevelRanges: topRanges,
                            at: localOffset,
                            isPointAnchor: anchored.isPointAnchor
                        )
                        proseBoundariesByBlockIndex[targetIndex, default: [:]][boundary, default: []].append(anchored.hostBlock)
                    }
                } else {
                    anchoredAfterBlock[targetIndex, default: []].append(anchored.hostBlock)
                }
            }
        }

        var items: [EditorDisplayItem] = []
        var gridGroups: [GridNavigationGroup] = []
        var resolvedSliceLayouts: [UUID: ProseSliceLayout] = [:]
        var index = 0

        while index < blocks.count {
            let block = blocks[index]
            switch block {
            case .prose(let blockID, let text):
                let totalLen = (text as NSString).length
                let boundaryMap = proseBoundariesByBlockIndex[index] ?? [:]
                let layout: ProseSliceLayout
                if let overrideLayout = proseSliceOverrides[blockID] {
                    layout = overrideLayout
                } else if boundaryMap.isEmpty {
                    layout = .unsplit(utf16Length: totalLen)
                } else {
                    layout = ProseParagraphSplitter.split(text: text, atBoundaries: Array(boundaryMap.keys))
                }
                resolvedSliceLayouts[blockID] = layout

                // Attach each anchored block in this prose block to the slice whose end is >= its boundary (O(N+M) two-pointer).
                var anchoredAfterSlice: [Int: [ScopedAnchoredBlock]] = [:]
                var scanSliceIdx = 0
                for (boundary, hostBlocks) in boundaryMap.sorted(by: { $0.key < $1.key }) {
                    while scanSliceIdx + 1 < layout.slices.count
                        && NSMaxRange(layout.slices[scanSliceIdx].range) < boundary {
                        scanSliceIdx += 1
                    }
                    anchoredAfterSlice[scanSliceIdx, default: []].append(contentsOf: hostBlocks)
                }

                let sliceCount = layout.slices.count
                for (sliceIdx, span) in layout.slices.enumerated() {
                    let sliceItem = ProseSliceItem(
                        id: ProseSliceID(blockID: blockID, sliceIndex: sliceIdx),
                        blockIndex: index,
                        sliceCount: sliceCount,
                        rangeInBlock: span.range
                    )
                    items.append(.proseSlice(sliceItem))
                    if let attached = anchoredAfterSlice[sliceIdx] {
                        for hostBlock in attached {
                            items.append(.virtualPluginBlock(hostBlock))
                        }
                    }
                }
                index += 1

            case .attachment(let id, let label, let target)
                where WorkspacePath.attachmentKind(for: resolveAssetPath(target) ?? target) == .image:
                // An anchored block after an image breaks the gallery run cleanly after that image.
                if anchoredAfterBlock[index] != nil {
                    items.append(.block(index: index, block: block))
                    for hostBlock in anchoredAfterBlock[index] ?? [] {
                        items.append(.virtualPluginBlock(hostBlock))
                    }
                    index += 1
                    continue
                }
                var run = [ImageGalleryEntry(blockIndex: index, blockID: id, label: label, target: target)]
                var scan = index + 1
                while scan < blocks.count,
                      case .attachment(let nextID, let nextLabel, let nextTarget) = blocks[scan],
                      WorkspacePath.attachmentKind(for: resolveAssetPath(nextTarget) ?? nextTarget) == .image {
                    run.append(ImageGalleryEntry(blockIndex: scan, blockID: nextID, label: nextLabel, target: nextTarget))
                    if anchoredAfterBlock[scan] != nil {
                        scan += 1
                        break
                    }
                    scan += 1
                }
                if run.count >= 2 {
                    items.append(.imageGallery(id: run[0].blockID, items: run))
                    gridGroups.append(GridNavigationGroup(
                        blockIDs: run.map(\.blockID),
                        columns: min(clampedColumns, run.count)
                    ))
                    let lastIndex = scan - 1
                    for hostBlock in anchoredAfterBlock[lastIndex] ?? [] {
                        items.append(.virtualPluginBlock(hostBlock))
                    }
                } else {
                    items.append(.block(index: index, block: block))
                    for hostBlock in anchoredAfterBlock[index] ?? [] {
                        items.append(.virtualPluginBlock(hostBlock))
                    }
                }
                index = scan

            default:
                items.append(.block(index: index, block: block))
                for hostBlock in anchoredAfterBlock[index] ?? [] {
                    items.append(.virtualPluginBlock(hostBlock))
                }
                index += 1
            }
        }

        return EditorDisplayLayout(
            items: items,
            gridGroups: gridGroups,
            proseSliceLayouts: resolvedSliceLayouts
        )
    }

    private static func resolveTargetBlockIndex(
        forBodyOffset offset: Int,
        blockCount: Int,
        indexedRanges: [(blockIndex: Int, start: Int, end: Int)]
    ) -> Int {
        guard !indexedRanges.isEmpty else { return max(0, blockCount - 1) }
        var low = 0
        var high = indexedRanges.count
        while low < high {
            let mid = low + (high - low) / 2
            if indexedRanges[mid].start <= offset {
                low = mid + 1
            } else {
                high = mid
            }
        }
        if low == 0 {
            return indexedRanges[0].blockIndex
        }
        return indexedRanges[low - 1].blockIndex
    }
}
