import Combine
import Foundation

@MainActor
final class ExpansionStateStore: ObservableObject {
    static let storageKey = "household-notes-expanded-branches-v1"

    @Published private(set) var revision = 0
    private let defaults: UserDefaults
    private var entries: [String: [String]]

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let stored = defaults.dictionary(forKey: Self.storageKey) as? [String: [String]] {
            self.entries = stored
        } else {
            self.entries = [:]
        }
    }

    func isExpanded(childPath: String, in parentPath: String) -> Bool {
        guard let parentKey = normalizedKey(parentPath),
              let childKey = normalizedKey(childPath) else { return false }
        return entries[parentKey]?.contains(childKey) == true
    }

    func expandedChildren(in parentPath: String) -> Set<String> {
        guard let parentKey = normalizedKey(parentPath),
              let list = entries[parentKey] else { return [] }
        return Set(list)
    }

    @discardableResult
    func toggleExpanded(childPath: String, in parentPath: String) -> Bool {
        let next = !isExpanded(childPath: childPath, in: parentPath)
        setExpanded(next, childPath: childPath, in: parentPath)
        return next
    }

    func setExpanded(_ expanded: Bool, childPath: String, in parentPath: String) {
        guard let parentKey = normalizedKey(parentPath),
              let childKey = normalizedKey(childPath) else { return }
        var list = entries[parentKey] ?? []
        if expanded {
            if !list.contains(childKey) {
                list.append(childKey)
                entries[parentKey] = list
                persist()
            }
        } else {
            if let idx = list.firstIndex(of: childKey) {
                list.remove(at: idx)
                if list.isEmpty {
                    entries.removeValue(forKey: parentKey)
                } else {
                    entries[parentKey] = list
                }
                persist()
            }
        }
    }

    private func normalizedKey(_ rawPath: String) -> String? {
        WorkspacePath.normalize(rawPath)?.lowercased()
    }

    private func persist() {
        defaults.set(entries, forKey: Self.storageKey)
        revision += 1
    }
}

struct OutlineNode: Equatable, Hashable, Identifiable {
    let id: String
    let ownerPath: String
    let blockIndex: Int
    let block: MarkdownBlock
    let visualDepth: Int
    let resolvedLinkPath: String?
    let isExpanded: Bool
    let isCycle: Bool
    let isVirtualEmptyChild: Bool
    let isPlaceholderTitle: Bool

    static func == (lhs: OutlineNode, rhs: OutlineNode) -> Bool {
        lhs.id == rhs.id
            && lhs.ownerPath == rhs.ownerPath
            && lhs.blockIndex == rhs.blockIndex
            && lhs.block == rhs.block
            && lhs.visualDepth == rhs.visualDepth
            && lhs.resolvedLinkPath == rhs.resolvedLinkPath
            && lhs.isExpanded == rhs.isExpanded
            && lhs.isCycle == rhs.isCycle
            && lhs.isVirtualEmptyChild == rhs.isVirtualEmptyChild
            && lhs.isPlaceholderTitle == rhs.isPlaceholderTitle
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }
}

enum OutlineProjection {
    static func build(
        rootPath: String,
        bodyForPath: (String) -> String,
        isExpanded: (_ childPath: String, _ parentPath: String) -> Bool
    ) -> [OutlineNode] {
        let normalizedRoot = WorkspacePath.normalize(rootPath) ?? rootPath
        var result: [OutlineNode] = []
        let ancestors: Set<String> = [normalizedRoot.lowercased()]
        projectFile(
            path: normalizedRoot,
            branchKey: "root",
            baseDepth: 0,
            parentLabel: nil,
            isRoot: true,
            ancestors: ancestors,
            bodyForPath: bodyForPath,
            isExpanded: isExpanded,
            into: &result
        )
        return result
    }

    static func visibleOwnerPaths(in nodes: [OutlineNode]) -> [String] {
        var seen = Set<String>()
        var ordered: [String] = []
        for node in nodes {
            let key = node.ownerPath.lowercased()
            if seen.insert(key).inserted {
                ordered.append(node.ownerPath)
            }
        }
        return ordered
    }

    private static func projectFile(
        path: String,
        branchKey: String,
        baseDepth: Int,
        parentLabel: String?,
        isRoot: Bool,
        ancestors: Set<String>,
        bodyForPath: (String) -> String,
        isExpanded: (_ childPath: String, _ parentPath: String) -> Bool,
        into result: inout [OutlineNode]
    ) {
        let body = bodyForPath(path)
        let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)

        if !isRoot && trimmed.isEmpty {
            let placeholder = MarkdownBlock(
                id: "virtual-0",
                kind: .bullet(indentLevel: 0, marker: "-"),
                rawRange: NSRange(location: 0, length: 0),
                lineRange: NSRange(location: 0, length: 0),
                prefixRange: NSRange(location: 0, length: 0),
                contentRange: NSRange(location: 0, length: 0),
                rawText: "",
                displayText: "",
                linkTarget: nil,
                isExternalLink: false
            )
            result.append(OutlineNode(
                id: "\(branchKey)|\(path)#virtual-0",
                ownerPath: path,
                blockIndex: 0,
                block: placeholder,
                visualDepth: baseDepth,
                resolvedLinkPath: nil,
                isExpanded: false,
                isCycle: false,
                isVirtualEmptyChild: true,
                isPlaceholderTitle: false
            ))
            return
        }

        let blocks = MarkdownBlocks.parse(body)
        var skippedMatchingHeading = false
        var emittedChildContent = false

        for (index, block) in blocks.enumerated() {
            if !isRoot && !skippedMatchingHeading {
                let isLeadingEmpty = block.kind == .paragraph && block.rawText.trimmingCharacters(in: .whitespaces).isEmpty
                if isLeadingEmpty { continue }
                skippedMatchingHeading = true
                if case .heading = block.kind,
                   let parentLabel,
                   block.displayText.trimmingCharacters(in: .whitespacesAndNewlines)
                    .caseInsensitiveCompare(parentLabel.trimmingCharacters(in: .whitespacesAndNewlines)) == .orderedSame {
                    continue
                }
            }

            if !isRoot
                && index == blocks.count - 1
                && block.kind == .paragraph
                && block.rawText.isEmpty
                && body.hasSuffix("\n") {
                continue
            }

            let resolvedLink: String?
            if block.isListItem, let target = block.linkTarget, !block.isExternalLink {
                resolvedLink = WorkspacePath.resolveLink(target, from: path)
            } else {
                resolvedLink = nil
            }

            let isCycle = resolvedLink.map { ancestors.contains($0.lowercased()) } ?? false
            let expanded = resolvedLink.map { !isCycle && isExpanded($0, path) } ?? false
            let depth = baseDepth + block.indentLevel
            let nodeID = "\(branchKey)|\(path)#\(index)"

            result.append(OutlineNode(
                id: nodeID,
                ownerPath: path,
                blockIndex: index,
                block: block,
                visualDepth: depth,
                resolvedLinkPath: resolvedLink,
                isExpanded: expanded,
                isCycle: isCycle,
                isVirtualEmptyChild: false,
                isPlaceholderTitle: isRoot && body.isEmpty && index == 0
            ))
            emittedChildContent = true

            if expanded, let childPath = resolvedLink {
                var childAncestors = ancestors
                childAncestors.insert(childPath.lowercased())
                projectFile(
                    path: childPath,
                    branchKey: "\(branchKey)/\(index)->\(childPath)",
                    baseDepth: depth + 1,
                    parentLabel: block.displayText,
                    isRoot: false,
                    ancestors: childAncestors,
                    bodyForPath: bodyForPath,
                    isExpanded: isExpanded,
                    into: &result
                )
            }
        }

        if !isRoot && !emittedChildContent {
            let placeholder = MarkdownBlock(
                id: "virtual-after-heading",
                kind: .bullet(indentLevel: 0, marker: "-"),
                rawRange: NSRange(location: (body as NSString).length, length: 0),
                lineRange: NSRange(location: (body as NSString).length, length: 0),
                prefixRange: NSRange(location: (body as NSString).length, length: 0),
                contentRange: NSRange(location: (body as NSString).length, length: 0),
                rawText: "",
                displayText: "",
                linkTarget: nil,
                isExternalLink: false
            )
            result.append(OutlineNode(
                id: "\(branchKey)|\(path)#virtual-tail",
                ownerPath: path,
                blockIndex: blocks.count,
                block: placeholder,
                visualDepth: baseDepth,
                resolvedLinkPath: nil,
                isExpanded: false,
                isCycle: false,
                isVirtualEmptyChild: true,
                isPlaceholderTitle: false
            ))
        }
    }
}

// MARK: - Single-TextView Multi-File Document Projection

struct InlinePendingBranch: Equatable {
    let parentPath: String
    let blockRawRange: NSRange
    let blockRawText: String
    let block: MarkdownBlock
    let targetPath: String
    let initialTitle: String
}

struct ProjectedLine: Equatable {
    let id: String
    let ownerPath: String
    let branchKey: String
    let blockIndex: Int
    let block: MarkdownBlock
    let projectedRange: NSRange      // UTF-16 range of this line's text (excluding trailing \n)
    let fullLineRange: NSRange       // UTF-16 range including trailing \n if present
    let baseDepth: Int               // extra visual depth from expanded ancestor files (0 for root)
    let visualDepth: Int             // baseDepth + block.indentLevel
    let resolvedLinkPath: String?    // normalized target path if internal linked list item
    let isExpanded: Bool
    let isCycle: Bool
    let isVirtualEmptyChild: Bool
    let isInlinePendingParent: Bool
    let isInlinePendingChild: Bool
    let sourceHasSkippedHeading: String?
}

struct ProjectedSegment: Equatable {
    let ownerPath: String
    let branchKey: String
    let projectedRange: NSRange      // UTF-16 span of this contiguous slice inside OutlineDocument.text
    let originalSourceRange: NSRange // UTF-16 span inside ownerPath's raw body
    let isVirtualEmptyChild: Bool
    let isInlinePendingChild: Bool
    let skippedLeadingPrefix: String? // leading heading/whitespace omitted when projecting child
}

struct ProjectedFileEdit: Equatable {
    let path: String
    let newBody: String
}

struct OutlineDocument: Equatable {
    let rootPath: String
    let text: String
    let lines: [ProjectedLine]
    let segments: [ProjectedSegment]
    let visibleOwnerPaths: [String]
    let isMultiFile: Bool

    static func build(
        rootPath: String,
        bodyForPath: (String) -> String,
        isExpanded: (_ childPath: String, _ parentPath: String) -> Bool,
        inlinePending: InlinePendingBranch? = nil
    ) -> OutlineDocument {
        let normalizedRoot = WorkspacePath.normalize(rootPath) ?? rootPath
        var rawPieces: [Piece] = []
        let ancestors: Set<String> = [normalizedRoot.lowercased()]

        emitFile(
            path: normalizedRoot,
            branchKey: "root",
            baseDepth: 0,
            parentLabel: nil,
            isRoot: true,
            ancestors: ancestors,
            bodyForPath: bodyForPath,
            isExpanded: isExpanded,
            inlinePending: inlinePending,
            into: &rawPieces
        )

        // Assemble continuous UTF-16 string and map projected ranges.
        var fullText = ""
        var lines: [ProjectedLine] = []
        var segments: [ProjectedSegment] = []
        var utf16Cursor = 0

        for (pieceIndex, piece) in rawPieces.enumerated() {
            let needsSeparator = pieceIndex > 0
            if needsSeparator {
                fullText.append("\n")
                utf16Cursor += 1
            }

            let start = utf16Cursor
            fullText.append(piece.text)
            let len = piece.text.utf16.count
            utf16Cursor += len
            let hasTrailingNewline = pieceIndex < rawPieces.count - 1
            let lineRange = NSRange(location: start, length: len)
            let fullRange = NSRange(location: start, length: len + (hasTrailingNewline ? 1 : 0))

            let line = ProjectedLine(
                id: piece.id,
                ownerPath: piece.ownerPath,
                branchKey: piece.branchKey,
                blockIndex: piece.blockIndex,
                block: piece.block,
                projectedRange: lineRange,
                fullLineRange: fullRange,
                baseDepth: piece.baseDepth,
                visualDepth: piece.visualDepth,
                resolvedLinkPath: piece.resolvedLinkPath,
                isExpanded: piece.isExpanded,
                isCycle: piece.isCycle,
                isVirtualEmptyChild: piece.isVirtualEmptyChild,
                isInlinePendingParent: piece.isInlinePendingParent,
                isInlinePendingChild: piece.isInlinePendingChild,
                sourceHasSkippedHeading: piece.skippedLeadingPrefix
            )
            lines.append(line)

            if let last = segments.last,
               last.ownerPath.caseInsensitiveCompare(piece.ownerPath) == .orderedSame,
               last.branchKey == piece.branchKey,
               last.isVirtualEmptyChild == piece.isVirtualEmptyChild,
               last.isInlinePendingChild == piece.isInlinePendingChild,
               !piece.isVirtualEmptyChild,
               !piece.isInlinePendingChild {
                let mergedProjected = NSRange(
                    location: last.projectedRange.location,
                    length: NSMaxRange(lineRange) - last.projectedRange.location
                )
                let mergedSource = NSRange(
                    location: last.originalSourceRange.location,
                    length: max(0, NSMaxRange(piece.sourceRange) - last.originalSourceRange.location)
                )
                segments[segments.count - 1] = ProjectedSegment(
                    ownerPath: last.ownerPath,
                    branchKey: last.branchKey,
                    projectedRange: mergedProjected,
                    originalSourceRange: mergedSource,
                    isVirtualEmptyChild: false,
                    isInlinePendingChild: false,
                    skippedLeadingPrefix: last.skippedLeadingPrefix
                )
            } else {
                segments.append(ProjectedSegment(
                    ownerPath: piece.ownerPath,
                    branchKey: piece.branchKey,
                    projectedRange: lineRange,
                    originalSourceRange: piece.sourceRange,
                    isVirtualEmptyChild: piece.isVirtualEmptyChild,
                    isInlinePendingChild: piece.isInlinePendingChild,
                    skippedLeadingPrefix: piece.skippedLeadingPrefix
                ))
            }
        }

        // Preserve exact verbatim root body when nothing is expanded and no inline pending branch is active.
        let isMultiFile = segments.contains {
            $0.ownerPath.caseInsensitiveCompare(normalizedRoot) != .orderedSame
                || $0.isInlinePendingChild
                || $0.isVirtualEmptyChild
        }
        if !isMultiFile {
            let rawRoot = bodyForPath(normalizedRoot)
            if rawRoot != fullText {
                fullText = rawRoot
                if !segments.isEmpty {
                    let len = (rawRoot as NSString).length
                    segments = [ProjectedSegment(
                        ownerPath: normalizedRoot,
                        branchKey: "root",
                        projectedRange: NSRange(location: 0, length: len),
                        originalSourceRange: NSRange(location: 0, length: len),
                        isVirtualEmptyChild: false,
                        isInlinePendingChild: false,
                        skippedLeadingPrefix: nil
                    )]
                }
            }
        }

        var seenOwners = Set<String>()
        var visibleOwners: [String] = []
        for line in lines {
            let key = line.ownerPath.lowercased()
            if seenOwners.insert(key).inserted {
                visibleOwners.append(line.ownerPath)
            }
        }

        return OutlineDocument(
            rootPath: normalizedRoot,
            text: fullText,
            lines: lines,
            segments: segments,
            visibleOwnerPaths: visibleOwners,
            isMultiFile: isMultiFile
        )
    }

    func line(atUTF16Offset offset: Int) -> ProjectedLine? {
        guard !lines.isEmpty else { return nil }
        let clamped = max(0, min(offset, (text as NSString).length))
        for line in lines {
            if clamped >= line.projectedRange.location && clamped <= NSMaxRange(line.projectedRange) {
                return line
            }
        }
        return lines.last(where: { $0.projectedRange.location <= clamped }) ?? lines.first
    }

    func segmentIndex(containing offset: Int) -> Int? {
        for (idx, seg) in segments.enumerated() {
            if offset >= seg.projectedRange.location && offset <= NSMaxRange(seg.projectedRange) {
                return idx
            }
        }
        return nil
    }

    /// Maps a single text replacement in `OutlineDocument.text` back to owning `.md` file updates.
    func routeEdit(
        range: NSRange,
        replacement: String,
        bodyForPath: (String) -> String
    ) -> [ProjectedFileEdit] {
        let projectedNS = text as NSString
        guard range.location != NSNotFound,
              range.location <= projectedNS.length,
              range.length <= projectedNS.length - range.location else {
            return []
        }

        // Fast path: single-file document with no expanded children.
        if !isMultiFile {
            let updated = projectedNS.replacingCharacters(in: range, with: replacement)
            return [ProjectedFileEdit(path: rootPath, newBody: updated)]
        }

        // Single-segment edit (typing, Return, Backspace, Paste inside one file's slice).
        if let segIdx = segments.firstIndex(where: {
            range.location >= $0.projectedRange.location && NSMaxRange(range) <= NSMaxRange($0.projectedRange)
        }) {
            let seg = segments[segIdx]
            let localRange = NSRange(
                location: range.location - seg.projectedRange.location,
                length: range.length
            )
            let segText = projectedNS.substring(with: seg.projectedRange) as NSString
            let updatedSegText = segText.replacingCharacters(in: localRange, with: replacement)

            if seg.isInlinePendingChild {
                // Handled specially by the editor (lazy file promotion on first non-empty content).
                return [ProjectedFileEdit(path: seg.ownerPath, newBody: updatedSegText)]
            }

            if seg.isVirtualEmptyChild {
                let existing = bodyForPath(seg.ownerPath)
                let cleaned = updatedSegText.trimmingCharacters(in: .whitespacesAndNewlines)
                if cleaned.isEmpty || cleaned == "-" || cleaned == "*" {
                    return []
                }
                let nextBody: String
                if existing.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    nextBody = updatedSegText
                } else if existing.hasSuffix("\n") {
                    nextBody = existing + updatedSegText
                } else {
                    nextBody = existing + "\n" + updatedSegText
                }
                return [ProjectedFileEdit(path: seg.ownerPath, newBody: nextBody)]
            }

            let ownerBody = bodyForPath(seg.ownerPath) as NSString
            let clampedSource = NSRange(
                location: min(seg.originalSourceRange.location, ownerBody.length),
                length: min(seg.originalSourceRange.length, max(0, ownerBody.length - min(seg.originalSourceRange.location, ownerBody.length)))
            )
            let updatedOwner = ownerBody.replacingCharacters(in: clampedSource, with: updatedSegText)
            return [ProjectedFileEdit(path: seg.ownerPath, newBody: updatedOwner)]
        }

        // Cross-segment selection replacement/deletion: apply intersected ranges per touched file
        // cleanly without merging two separate files together.
        var editsByOwner: [String: [(NSRange, String)]] = [:]
        var ownerOrder: [String] = []
        var insertedReplacement = false

        for seg in segments {
            let inter = NSIntersectionRange(range, seg.projectedRange)
            guard inter.length > 0 else { continue }
            guard !seg.isVirtualEmptyChild && !seg.isInlinePendingChild else { continue }
            let localStart = inter.location - seg.projectedRange.location
            let sourceRange = NSRange(location: seg.originalSourceRange.location + localStart, length: inter.length)
            let rep = insertedReplacement ? "" : replacement
            insertedReplacement = true
            let key = seg.ownerPath.lowercased()
            if editsByOwner[key] == nil {
                ownerOrder.append(seg.ownerPath)
            }
            editsByOwner[key, default: []].append((sourceRange, rep))
        }

        var results: [ProjectedFileEdit] = []
        for ownerPath in ownerOrder {
            guard let patches = editsByOwner[ownerPath.lowercased()] else { continue }
            let mutable = NSMutableString(string: bodyForPath(ownerPath))
            for (patchRange, rep) in patches.sorted(by: { $0.0.location > $1.0.location }) {
                let loc = min(patchRange.location, mutable.length)
                let len = min(patchRange.length, max(0, mutable.length - loc))
                mutable.replaceCharacters(in: NSRange(location: loc, length: len), with: rep)
            }
            results.append(ProjectedFileEdit(path: ownerPath, newBody: mutable as String))
        }
        return results
    }

    // MARK: - Private Emission

    private struct Piece {
        let id: String
        let ownerPath: String
        let branchKey: String
        let blockIndex: Int
        let block: MarkdownBlock
        let text: String
        let sourceRange: NSRange
        let baseDepth: Int
        let visualDepth: Int
        let resolvedLinkPath: String?
        let isExpanded: Bool
        let isCycle: Bool
        let isVirtualEmptyChild: Bool
        let isInlinePendingParent: Bool
        let isInlinePendingChild: Bool
        let skippedLeadingPrefix: String?
    }

    private static func emitFile(
        path: String,
        branchKey: String,
        baseDepth: Int,
        parentLabel: String?,
        isRoot: Bool,
        ancestors: Set<String>,
        bodyForPath: (String) -> String,
        isExpanded: (_ childPath: String, _ parentPath: String) -> Bool,
        inlinePending: InlinePendingBranch?,
        into pieces: inout [Piece]
    ) {
        let body = bodyForPath(path)
        let nsBody = body as NSString
        let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)

        if !isRoot && trimmed.isEmpty {
            let placeholder = MarkdownBlock(
                id: "virtual-0",
                kind: .bullet(indentLevel: 0, marker: "-"),
                rawRange: NSRange(location: 0, length: 0),
                lineRange: NSRange(location: 0, length: 0),
                prefixRange: NSRange(location: 0, length: 0),
                contentRange: NSRange(location: 0, length: 0),
                rawText: "- ",
                displayText: "",
                linkTarget: nil,
                isExternalLink: false
            )
            pieces.append(Piece(
                id: "\(branchKey)|\(path)#virtual-0",
                ownerPath: path,
                branchKey: branchKey,
                blockIndex: 0,
                block: placeholder,
                text: "- ",
                sourceRange: NSRange(location: nsBody.length, length: 0),
                baseDepth: baseDepth,
                visualDepth: baseDepth,
                resolvedLinkPath: nil,
                isExpanded: false,
                isCycle: false,
                isVirtualEmptyChild: true,
                isInlinePendingParent: false,
                isInlinePendingChild: false,
                skippedLeadingPrefix: nil
            ))
            return
        }

        let blocks = MarkdownBlocks.parse(body)
        var skippedMatchingHeading = false
        var skippedPrefixText: String?
        var emittedChildContent = false

        for (index, block) in blocks.enumerated() {
            if !isRoot && !skippedMatchingHeading {
                let isLeadingEmpty = block.kind == .paragraph && block.rawText.trimmingCharacters(in: .whitespaces).isEmpty
                if isLeadingEmpty { continue }
                skippedMatchingHeading = true
                if case .heading = block.kind,
                   let parentLabel,
                   block.displayText.trimmingCharacters(in: .whitespacesAndNewlines)
                    .caseInsensitiveCompare(parentLabel.trimmingCharacters(in: .whitespacesAndNewlines)) == .orderedSame {
                    skippedPrefixText = nsBody.substring(with: block.lineRange)
                    continue
                }
            }

            if !isRoot
                && index == blocks.count - 1
                && block.kind == .paragraph
                && block.rawText.isEmpty
                && body.hasSuffix("\n") {
                continue
            }

            let resolvedLink: String?
            if block.isListItem, let target = block.linkTarget, !block.isExternalLink {
                resolvedLink = WorkspacePath.resolveLink(target, from: path)
            } else {
                resolvedLink = nil
            }

            let isPendingParent: Bool = {
                guard let pending = inlinePending else { return false }
                return path.caseInsensitiveCompare(pending.parentPath) == .orderedSame
                    && block.linkTarget == nil
                    && block.rawRange == pending.blockRawRange
                    && block.rawText == pending.blockRawText
            }()

            let isCycle = resolvedLink.map { ancestors.contains($0.lowercased()) } ?? false
            let expanded = resolvedLink.map { !isCycle && isExpanded($0, path) } ?? false
            let depth = baseDepth + block.indentLevel
            let nodeID = "\(branchKey)|\(path)#\(index)"

            pieces.append(Piece(
                id: nodeID,
                ownerPath: path,
                branchKey: branchKey,
                blockIndex: index,
                block: block,
                text: block.rawText,
                sourceRange: block.rawRange,
                baseDepth: baseDepth,
                visualDepth: depth,
                resolvedLinkPath: resolvedLink,
                isExpanded: expanded,
                isCycle: isCycle,
                isVirtualEmptyChild: false,
                isInlinePendingParent: isPendingParent,
                isInlinePendingChild: false,
                skippedLeadingPrefix: skippedPrefixText
            ))
            emittedChildContent = true

            if isPendingParent, let pending = inlinePending {
                let placeholder = MarkdownBlock(
                    id: "inline-pending",
                    kind: .bullet(indentLevel: 0, marker: "-"),
                    rawRange: NSRange(location: 0, length: 0),
                    lineRange: NSRange(location: 0, length: 0),
                    prefixRange: NSRange(location: 0, length: 0),
                    contentRange: NSRange(location: 0, length: 0),
                    rawText: "- ",
                    displayText: "",
                    linkTarget: nil,
                    isExternalLink: false
                )
                pieces.append(Piece(
                    id: "inline-pending|\(pending.targetPath)#0",
                    ownerPath: pending.targetPath,
                    branchKey: "inline-pending",
                    blockIndex: 0,
                    block: placeholder,
                    text: "- ",
                    sourceRange: NSRange(location: 0, length: 0),
                    baseDepth: depth + 1,
                    visualDepth: depth + 1,
                    resolvedLinkPath: nil,
                    isExpanded: false,
                    isCycle: false,
                    isVirtualEmptyChild: true,
                    isInlinePendingParent: false,
                    isInlinePendingChild: true,
                    skippedLeadingPrefix: "# \(pending.initialTitle)\n"
                ))
            } else if expanded, let childPath = resolvedLink {
                var childAncestors = ancestors
                childAncestors.insert(childPath.lowercased())
                emitFile(
                    path: childPath,
                    branchKey: "\(branchKey)/\(index)->\(childPath)",
                    baseDepth: depth + 1,
                    parentLabel: block.displayText,
                    isRoot: false,
                    ancestors: childAncestors,
                    bodyForPath: bodyForPath,
                    isExpanded: isExpanded,
                    inlinePending: inlinePending,
                    into: &pieces
                )
            }
        }

        if !isRoot && !emittedChildContent {
            let placeholder = MarkdownBlock(
                id: "virtual-after-heading",
                kind: .bullet(indentLevel: 0, marker: "-"),
                rawRange: NSRange(location: nsBody.length, length: 0),
                lineRange: NSRange(location: nsBody.length, length: 0),
                prefixRange: NSRange(location: nsBody.length, length: 0),
                contentRange: NSRange(location: nsBody.length, length: 0),
                rawText: "- ",
                displayText: "",
                linkTarget: nil,
                isExternalLink: false
            )
            pieces.append(Piece(
                id: "\(branchKey)|\(path)#virtual-tail",
                ownerPath: path,
                branchKey: branchKey,
                blockIndex: blocks.count,
                block: placeholder,
                text: "- ",
                sourceRange: NSRange(location: nsBody.length, length: 0),
                baseDepth: baseDepth,
                visualDepth: baseDepth,
                resolvedLinkPath: nil,
                isExpanded: false,
                isCycle: false,
                isVirtualEmptyChild: true,
                isInlinePendingParent: false,
                isInlinePendingChild: false,
                skippedLeadingPrefix: skippedPrefixText
            ))
        }
    }
}
