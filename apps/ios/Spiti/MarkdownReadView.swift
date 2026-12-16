import SwiftUI
import UIKit

/// Native SwiftUI GitHub Flavored Markdown renderer for `.reading` and `.locked` modes.
/// Backed by `MarkdownProseParser` (`swift-markdown` / `cmark-gfm`).
#if targetEnvironment(macCatalyst)
enum WorkspaceLinkOpenMode {
    case splitVertical
    case splitHorizontal
    case newTab
    case backgroundTab
    case externalBrowser
}

extension EnvironmentValues {
    @Entry var workspaceOpenLinkInSplit: ((_ target: String, _ mode: WorkspaceLinkOpenMode) -> Void)? = nil
    @Entry var workspaceOpenWebLink: ((_ url: URL, _ mode: WorkspaceLinkOpenMode) -> Void)? = nil
}
#endif

struct MarkdownReadView: View {
    let markdown: String
    let accentColor: Color
    var appearance: AppearanceSettings = .default
    var roster: HouseholdRoster? = nil
    let workspaceRevisionTick: Int
    let liveMarkers: [LiveCollaboratorMarker]
    let liveHighlights: [AuthoredRange]
    let resolveLinkedEntry: (String) -> WorkspaceEntrySummary?
    var resolveEntryIconImage: (WorkspaceEntrySummary) -> UIImage? = { _ in nil }
    let onOpenLink: (String) -> Void
    let onOpenTag: (String) -> Void
    var revealedSwipeRow: Binding<UUID?> = .constant(nil)
    var onRemoveBullet: ((Range<Int>) -> Void)? = nil
    var onArchiveLink: ((String) -> Void)? = nil
    var canArchiveLink: ((String) -> Bool)? = nil
    var onDoubleTap: (() -> Void)? = nil

    private final class BlockCache {
        var markdown: String?
        var rosterSignature: WorkspaceMentions.RosterSignature?
        var blocks: [MarkdownReadBlock] = []
        var macSegmentsKey: MacSegmentsCacheKey?
        var macSegments: [MacReadSegment] = []
    }

    private struct MacSegmentsCacheKey: Equatable {
        let markdown: String
        let appearance: AppearanceSettings
        let rosterSignature: WorkspaceMentions.RosterSignature
        let workspaceRevisionTick: Int
        let spacing: CGFloat
    }

    enum MacReadSegment: Identifiable {
        case coalescedProse(id: Int, attributedText: NSAttributedString, topPadding: CGFloat)
        case block(id: Int, block: MarkdownReadBlock, topPadding: CGFloat)
        case linkList(id: Int, items: [LinkListItem], topPadding: CGFloat)

        var id: Int {
            switch self {
            case .coalescedProse(let id, _, _),
                 .block(let id, _, _),
                 .linkList(let id, _, _):
                return id
            }
        }
    }

    private struct NestedBlockList: View {
        let parent: MarkdownReadView
        let blocks: [MarkdownReadBlock]
        let spacing: CGFloat

        var body: some View {
            parent.renderBlockList(blocks, spacing: spacing, isTopLevel: false)
        }
    }

    @State private var confirmsBulletRemoval: Range<Int>?
    @State private var blockCache = BlockCache()
    #if targetEnvironment(macCatalyst)
    @Environment(\.workspaceOpenLinkInSplit) private var openLinkInSplit
    #endif

    fileprivate static let linkScheme = "spiti-md-link"
    private static let tagScheme = "spiti-md-tag"

    private var blocks: [MarkdownReadBlock] {
        let sig = WorkspaceMentions.RosterSignature(roster: roster)
        if blockCache.markdown == markdown, blockCache.rosterSignature == sig {
            return blockCache.blocks
        }
        let parsed = MarkdownProseParser.parseReadBlocks(markdown, roster: roster)
        blockCache.markdown = markdown
        blockCache.rosterSignature = sig
        blockCache.blocks = parsed
        return parsed
    }

    private var liveParticipants: [(name: String, editing: Bool)] {
        var seen = Set<String>()
        var participants: [(name: String, editing: Bool)] = []
        for marker in liveMarkers where seen.insert(marker.name).inserted {
            participants.append((marker.name, marker.editing))
        }
        for highlight in liveHighlights where seen.insert(highlight.author).inserted {
            participants.append((highlight.author, true))
        }
        return participants
    }

    private var blankLineHeight: CGFloat {
        let bodyFont = AppearanceTypography.uiFont(
            for: appearance.bodyFont,
            textStyle: .body,
            fontSize: appearance.fontSize
        )
        return ceil(bodyFont.lineHeight + 4)
    }

    var body: some View {
        let _ = workspaceRevisionTick
        VStack(alignment: .leading, spacing: 10) {
            if !liveParticipants.isEmpty {
                livePresenceBar
            }

            renderBlockList(blocks, spacing: 10)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .simultaneousGesture(
            TapGesture(count: 2).onEnded {
                onDoubleTap?()
            },
            isEnabled: onDoubleTap != nil
        )
        .environment(\.openURL, OpenURLAction { url in
            if url.scheme == Self.linkScheme,
               let target = Self.decodePayload(from: url) {
                onOpenLink(target)
                return .handled
            }
            if url.scheme == Self.tagScheme,
               let tag = Self.decodePayload(from: url) {
                onOpenTag(tag)
                return .handled
            }
            onOpenLink(url.absoluteString)
            return .handled
        })
        .confirmationDialog("Remove bullet?", isPresented: Binding(
            get: { confirmsBulletRemoval != nil },
            set: { if !$0 { confirmsBulletRemoval = nil } }
        ), titleVisibility: .visible, presenting: confirmsBulletRemoval) { lines in
            Button("Remove", role: .destructive) { onRemoveBullet?(lines) }
        }
    }

    @ViewBuilder
    private var livePresenceBar: some View {
        HStack(spacing: 6) {
            ForEach(Array(liveParticipants.enumerated()), id: \.offset) { _, participant in
                HStack(spacing: 4) {
                    Circle()
                        .fill(accentColor)
                        .frame(width: 6, height: 6)
                    Text(participant.editing ? "\(participant.name) is editing…" : participant.name)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(
                    Color(uiColor: .secondarySystemGroupedBackground),
                    in: Capsule()
                )
            }
        }
    }

    @ViewBuilder
    private func renderBlockList(_ blocks: [MarkdownReadBlock], spacing: CGFloat, isTopLevel: Bool = true) -> some View {
        #if targetEnvironment(macCatalyst)
        let segments = macSegments(for: blocks, spacing: spacing, useCache: isTopLevel)
        VStack(alignment: .leading, spacing: 0) {
            ForEach(segments) { segment in
                switch segment {
                case .coalescedProse(_, let attributedText, let topPadding):
                    MacSelectableLinkTextView(
                        attributedText: attributedText,
                        onURL: handleMarkdownURL,
                        onOpenLinkInSplit: openLinkInSplit,
                        onDoubleTap: onDoubleTap
                    )
                    .padding(.top, topPadding)
                case .linkList(_, let linkItems, let topPadding):
                    MarkdownLinkListContainer(
                        items: linkItems,
                        appearance: appearance,
                        onOpenLink: onOpenLink,
                        onRemove: onRemoveBullet == nil ? nil : { confirmsBulletRemoval = $0 },
                        onArchive: onArchiveLink,
                        canArchive: canArchiveLink
                    )
                    .padding(.top, topPadding)
                case .block(_, let block, let topPadding):
                    renderBlock(block)
                        .padding(.top, topPadding)
                }
            }
        }
        #else
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(blocks.enumerated()), id: \.element.id) { index, block in
                renderBlock(block)
                    .padding(.top, topSpacing(for: block, at: index, defaultSpacing: spacing))
            }
        }
        #endif
    }

    private func macSegments(for blocks: [MarkdownReadBlock], spacing: CGFloat, useCache: Bool) -> [MacReadSegment] {
        if useCache {
            let key = MacSegmentsCacheKey(
                markdown: markdown,
                appearance: appearance,
                rosterSignature: WorkspaceMentions.RosterSignature(roster: roster),
                workspaceRevisionTick: workspaceRevisionTick,
                spacing: spacing
            )
            if blockCache.macSegmentsKey == key {
                return blockCache.macSegments
            }
            let built = buildMacSegments(from: blocks, spacing: spacing)
            blockCache.macSegmentsKey = key
            blockCache.macSegments = built
            return built
        }
        return buildMacSegments(from: blocks, spacing: spacing)
    }

    func buildMacSegments(from blocks: [MarkdownReadBlock], spacing: CGFloat) -> [MacReadSegment] {
        let bodyFont = AppearanceTypography.uiFont(for: appearance.bodyFont, textStyle: .body, fontSize: appearance.fontSize)
        let boldBodyFont = AppearanceTypography.uiFont(for: appearance.bodyFont, textStyle: .body, weight: .bold, fontSize: appearance.fontSize)
        let monospacedDigitBodyFont = UIFont(
            descriptor: bodyFont.fontDescriptor.addingAttributes([
                .featureSettings: [[
                    UIFontDescriptor.FeatureKey.type: kNumberSpacingType,
                    UIFontDescriptor.FeatureKey.selector: kMonospacedNumbersSelector
                ]]
            ]),
            size: bodyFont.pointSize
        )
        let previewFont = AppearanceTypography.uiFont(for: appearance.bodyFont, textStyle: .subheadline, fontSize: appearance.fontSize)

        var segments: [MacReadSegment] = []
        var currentProse = NSMutableAttributedString()
        var currentProseID: Int?
        var currentProseTopPadding: CGFloat = 0
        var pendingSpacingBeforeNext: CGFloat = 0
        var hasEmittedAnything = false

        func flushProse() {
            guard currentProse.length > 0 else { return }
            segments.append(.coalescedProse(
                id: currentProseID ?? 0,
                attributedText: NSAttributedString(attributedString: currentProse),
                topPadding: currentProseTopPadding
            ))
            currentProse = NSMutableAttributedString()
            currentProseID = nil
            currentProseTopPadding = 0
        }

        func applyParagraphStyle(
            to attr: NSMutableAttributedString,
            lineSpacing: CGFloat,
            spacingBefore: CGFloat,
            firstLineHeadIndent: CGFloat = 0,
            headIndent: CGFloat = 0,
            tabLocation: CGFloat? = nil
        ) {
            guard attr.length > 0 else { return }
            let nsString = attr.string as NSString
            let fullRange = NSRange(location: 0, length: attr.length)
            let firstNewline = nsString.range(of: "\n")

            let baseStyle = NSMutableParagraphStyle()
            baseStyle.lineSpacing = lineSpacing
            baseStyle.firstLineHeadIndent = firstLineHeadIndent
            baseStyle.headIndent = headIndent
            if let tabLocation {
                baseStyle.tabStops = [NSTextTab(textAlignment: .left, location: tabLocation)]
            }

            if firstNewline.location == NSNotFound {
                baseStyle.paragraphSpacingBefore = spacingBefore
                attr.addAttribute(.paragraphStyle, value: baseStyle, range: fullRange)
            } else {
                let firstParaRange = NSRange(location: 0, length: firstNewline.location + 1)
                let firstStyle = (baseStyle.mutableCopy() as? NSMutableParagraphStyle) ?? baseStyle
                firstStyle.paragraphSpacingBefore = spacingBefore
                attr.addAttribute(.paragraphStyle, value: firstStyle, range: firstParaRange)

                let restStart = firstNewline.location + 1
                if restStart < attr.length {
                    let restStyle = (baseStyle.mutableCopy() as? NSMutableParagraphStyle) ?? baseStyle
                    restStyle.firstLineHeadIndent = headIndent
                    attr.addAttribute(.paragraphStyle, value: restStyle, range: NSRange(location: restStart, length: attr.length - restStart))
                }
            }
        }

        func appendProseParagraph(
            _ attr: NSAttributedString,
            blockID: Int,
            lineSpacing: CGFloat,
            spacingBefore: CGFloat,
            extraTopPadding: CGFloat = 0,
            firstLineHeadIndent: CGFloat = 0,
            headIndent: CGFloat = 0,
            tabLocation: CGFloat? = nil
        ) {
            let mutable = NSMutableAttributedString(attributedString: attr)
            if currentProse.length == 0 {
                currentProseID = blockID
                currentProseTopPadding = spacingBefore + extraTopPadding
                applyParagraphStyle(
                    to: mutable,
                    lineSpacing: lineSpacing,
                    spacingBefore: 0,
                    firstLineHeadIndent: firstLineHeadIndent,
                    headIndent: headIndent,
                    tabLocation: tabLocation
                )
                currentProse.append(mutable)
            } else {
                currentProse.append(NSAttributedString(string: "\n", attributes: [.font: bodyFont]))
                applyParagraphStyle(
                    to: mutable,
                    lineSpacing: lineSpacing,
                    spacingBefore: spacingBefore + extraTopPadding,
                    firstLineHeadIndent: firstLineHeadIndent,
                    headIndent: headIndent,
                    tabLocation: tabLocation
                )
                currentProse.append(mutable)
            }
            hasEmittedAnything = true
            pendingSpacingBeforeNext = 0
        }

        func canCoalesceListItem(_ item: MarkdownReadListItem) -> Bool {
            for childBlock in item.blocks {
                switch childBlock {
                case .paragraph, .heading, .blankLines:
                    continue
                case .unorderedList(_, let subItems):
                    let subRuns = Self.partitionUnorderedList(
                        subItems,
                        resolveLinkedEntry: resolveLinkedEntry,
                        resolveEntryIconImage: resolveEntryIconImage
                    )
                    for subRun in subRuns {
                        switch subRun {
                        case .linkList:
                            return false
                        case .blankLines:
                            continue
                        case .bullets(let subBullets):
                            if !subBullets.allSatisfy(canCoalesceListItem) {
                                return false
                            }
                        }
                    }
                case .orderedList(_, _, let subItems):
                    if !subItems.allSatisfy(canCoalesceListItem) {
                        return false
                    }
                case .blockquote, .table, .codeBlock, .thematicBreak, .rawHTML:
                    return false
                }
            }
            return true
        }

        func appendCoalescedListItem(
            _ item: MarkdownReadListItem,
            marker: String,
            markerColor: UIColor,
            markerFont: UIFont,
            depth: Int,
            spacingBefore: CGFloat,
            blockID: Int,
            isOrdered: Bool
        ) {
            let indentBase = CGFloat(depth) * 18
            let tabWidth: CGFloat = isOrdered ? 22 : 16
            let tabLocation = indentBase + tabWidth
            let markerAttr = NSAttributedString(
                string: "\(marker)\t",
                attributes: [
                    .font: markerFont,
                    .foregroundColor: markerColor
                ]
            )

            var usedMarker = false
            var itemPendingSpacing = spacingBefore

            for (childIdx, childBlock) in item.blocks.enumerated() {
                switch childBlock {
                case .blankLines(_, let count):
                    itemPendingSpacing += CGFloat(count) * blankLineHeight

                case .paragraph(let pID, let inlines):
                    let content = NSMutableAttributedString()
                    if !usedMarker {
                        content.append(markerAttr)
                        usedMarker = true
                    }
                    content.append(buildNSAttributedString(inlines, baseFont: bodyFont, baseColor: .label, lineSpacing: 0))
                    appendProseParagraph(
                        content,
                        blockID: childIdx == 0 ? blockID : pID,
                        lineSpacing: 4,
                        spacingBefore: childIdx == 0 ? itemPendingSpacing : (4 + itemPendingSpacing),
                        firstLineHeadIndent: childIdx == 0 ? indentBase : tabLocation,
                        headIndent: tabLocation,
                        tabLocation: tabLocation
                    )
                    itemPendingSpacing = 0

                case .heading(let hID, let level, let inlines):
                    let content = NSMutableAttributedString()
                    if !usedMarker {
                        content.append(markerAttr)
                        usedMarker = true
                    }
                    content.append(buildNSAttributedString(inlines, baseFont: headingFont(for: level), baseColor: .label, lineSpacing: 0))
                    appendProseParagraph(
                        content,
                        blockID: childIdx == 0 ? blockID : hID,
                        lineSpacing: 0,
                        spacingBefore: childIdx == 0 ? itemPendingSpacing : (4 + itemPendingSpacing),
                        firstLineHeadIndent: childIdx == 0 ? indentBase : tabLocation,
                        headIndent: tabLocation,
                        tabLocation: tabLocation
                    )
                    itemPendingSpacing = 0

                case .unorderedList(_, let subItems):
                    let subRuns = Self.partitionUnorderedList(
                        subItems,
                        resolveLinkedEntry: resolveLinkedEntry,
                        resolveEntryIconImage: resolveEntryIconImage
                    )
                    for subRun in subRuns {
                        switch subRun {
                        case .blankLines(let count):
                            itemPendingSpacing += CGFloat(count) * blankLineHeight
                        case .bullets(let subBullets):
                            for (subIdx, subItem) in subBullets.enumerated() {
                                let subSpacing = (subIdx == 0 ? 4 : 6) + itemPendingSpacing
                                appendCoalescedListItem(
                                    subItem,
                                    marker: "•",
                                    markerColor: .label,
                                    markerFont: boldBodyFont,
                                    depth: depth + 1,
                                    spacingBefore: subSpacing,
                                    blockID: subItem.id,
                                    isOrdered: false
                                )
                                itemPendingSpacing = 0
                            }
                        case .linkList:
                            break
                        }
                    }

                case .orderedList(_, let subStart, let subItems):
                    for (subIdx, subItem) in subItems.enumerated() {
                        let extraBlank = (subIdx > 0 && subItem.extraLeadingBlankLines > 0)
                            ? CGFloat(subItem.extraLeadingBlankLines) * blankLineHeight
                            : 0
                        let subSpacing = (subIdx == 0 ? 4 : 6) + extraBlank + itemPendingSpacing
                        appendCoalescedListItem(
                            subItem,
                            marker: "\(subStart + subIdx).",
                            markerColor: .secondaryLabel,
                            markerFont: monospacedDigitBodyFont,
                            depth: depth + 1,
                            spacingBefore: subSpacing,
                            blockID: subItem.id,
                            isOrdered: true
                        )
                        itemPendingSpacing = 0
                    }

                default:
                    break
                }
            }

            if let preview = standaloneBulletPreview(for: item) {
                let previewAttr = NSAttributedString(
                    string: preview,
                    attributes: [
                        .font: previewFont,
                        .foregroundColor: UIColor.secondaryLabel
                    ]
                )
                appendProseParagraph(
                    previewAttr,
                    blockID: blockID,
                    lineSpacing: 2,
                    spacingBefore: 2,
                    firstLineHeadIndent: tabLocation,
                    headIndent: tabLocation,
                    tabLocation: tabLocation
                )
            }
        }

        for block in blocks {
            switch block {
            case .blankLines(_, let count):
                pendingSpacingBeforeNext += CGFloat(count) * blankLineHeight

            case .heading(let id, let level, let inlines):
                let baseSpacing = hasEmittedAnything ? spacing : 0
                let extraTop: CGFloat = level <= 2 ? 6 : 3
                let attr = buildNSAttributedString(inlines, baseFont: headingFont(for: level), baseColor: .label, lineSpacing: 0)
                appendProseParagraph(
                    attr,
                    blockID: id,
                    lineSpacing: 0,
                    spacingBefore: baseSpacing + pendingSpacingBeforeNext,
                    extraTopPadding: extraTop
                )

            case .paragraph(let id, let inlines):
                let baseSpacing = hasEmittedAnything ? spacing : 0
                let attr = buildNSAttributedString(inlines, baseFont: bodyFont, baseColor: .label, lineSpacing: 0)
                appendProseParagraph(
                    attr,
                    blockID: id,
                    lineSpacing: 4,
                    spacingBefore: baseSpacing + pendingSpacingBeforeNext
                )

            case .unorderedList(let id, let items):
                let runs = Self.partitionUnorderedList(
                    items,
                    resolveLinkedEntry: resolveLinkedEntry,
                    resolveEntryIconImage: resolveEntryIconImage
                )
                for (runIndex, run) in runs.enumerated() {
                    let runTopSpacing: CGFloat = runIndex == 0 ? (hasEmittedAnything ? spacing : 0) : 6
                    switch run {
                    case .blankLines(let count):
                        pendingSpacingBeforeNext += CGFloat(count) * blankLineHeight
                    case .linkList(let linkItems):
                        flushProse()
                        segments.append(.linkList(
                            id: linkItems.first?.id ?? id,
                            items: linkItems,
                            topPadding: runTopSpacing + pendingSpacingBeforeNext
                        ))
                        pendingSpacingBeforeNext = 0
                        hasEmittedAnything = true
                    case .bullets(let bulletItems):
                        for (itemIdx, item) in bulletItems.enumerated() {
                            let itemSpacing = itemIdx == 0 ? runTopSpacing : 6
                            if canCoalesceListItem(item) {
                                appendCoalescedListItem(
                                    item,
                                    marker: "•",
                                    markerColor: .label,
                                    markerFont: boldBodyFont,
                                    depth: 0,
                                    spacingBefore: itemSpacing + pendingSpacingBeforeNext,
                                    blockID: item.id,
                                    isOrdered: false
                                )
                            } else {
                                flushProse()
                                segments.append(.block(
                                    id: item.id,
                                    block: .unorderedList(id: item.id, items: [item]),
                                    topPadding: itemSpacing + pendingSpacingBeforeNext
                                ))
                                pendingSpacingBeforeNext = 0
                                hasEmittedAnything = true
                            }
                        }
                    }
                }

            case .orderedList(_, let startIndex, let items):
                for (idx, item) in items.enumerated() {
                    let extraBlank = (idx > 0 && item.extraLeadingBlankLines > 0)
                        ? CGFloat(item.extraLeadingBlankLines) * blankLineHeight
                        : 0
                    let itemSpacing = (idx == 0 ? (hasEmittedAnything ? spacing : 0) : 6) + extraBlank
                    if canCoalesceListItem(item) {
                        appendCoalescedListItem(
                            item,
                            marker: "\(startIndex + idx).",
                            markerColor: .secondaryLabel,
                            markerFont: monospacedDigitBodyFont,
                            depth: 0,
                            spacingBefore: itemSpacing + pendingSpacingBeforeNext,
                            blockID: item.id,
                            isOrdered: true
                        )
                    } else {
                        flushProse()
                        segments.append(.block(
                            id: item.id,
                            block: .orderedList(id: item.id, startIndex: startIndex + idx, items: [item]),
                            topPadding: itemSpacing + pendingSpacingBeforeNext
                        ))
                        pendingSpacingBeforeNext = 0
                        hasEmittedAnything = true
                    }
                }

            case .blockquote, .table, .codeBlock, .thematicBreak, .rawHTML:
                flushProse()
                let topPad = (hasEmittedAnything ? spacing : 0) + pendingSpacingBeforeNext
                segments.append(.block(id: block.id, block: block, topPadding: topPad))
                pendingSpacingBeforeNext = 0
                hasEmittedAnything = true
            }
        }

        flushProse()
        return segments
    }

    private func topSpacing(for block: MarkdownReadBlock, at index: Int, defaultSpacing: CGFloat) -> CGFloat {
        guard index > 0 else { return 0 }
        if case .blankLines = block { return 0 }
        return defaultSpacing
    }

    @ViewBuilder
    private func renderBlock(_ block: MarkdownReadBlock) -> some View {
        switch block {
        case .heading(_, let level, let inlines):
            #if targetEnvironment(macCatalyst)
            MacSelectableLinkTextView(
                attributedText: buildNSAttributedString(inlines, baseFont: headingFont(for: level), baseColor: .label, lineSpacing: 0),
                onURL: handleMarkdownURL,
                onDoubleTap: onDoubleTap
            )
            .padding(.top, level <= 2 ? 6 : 3)
            #else
            Text(buildAttributedString(inlines, baseFont: headingFont(for: level), baseColor: .label))
                .textSelection(.enabled)
                .padding(.top, level <= 2 ? 6 : 3)
                .fixedSize(horizontal: false, vertical: true)
            #endif

        case .paragraph(_, let inlines):
            #if targetEnvironment(macCatalyst)
            MacSelectableLinkTextView(
                attributedText: buildNSAttributedString(
                    inlines,
                    baseFont: AppearanceTypography.uiFont(for: appearance.bodyFont, textStyle: .body, fontSize: appearance.fontSize),
                    baseColor: .label,
                    lineSpacing: 4
                ),
                onURL: handleMarkdownURL,
                onDoubleTap: onDoubleTap
            )
            #else
            Text(buildAttributedString(inlines, baseFont: AppearanceTypography.uiFont(for: appearance.bodyFont, textStyle: .body, fontSize: appearance.fontSize), baseColor: .label))
                .textSelection(.enabled)
                .lineSpacing(4)
                .fixedSize(horizontal: false, vertical: true)
            #endif

        case .blockquote(_, let children):
            HStack(alignment: .top, spacing: 10) {
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .fill(Color(uiColor: .separator))
                    .frame(width: 3)
                NestedBlockList(parent: self, blocks: children, spacing: 6)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.vertical, 2)

        case .unorderedList(_, let items):
            let runs = Self.partitionUnorderedList(
                items,
                resolveLinkedEntry: resolveLinkedEntry,
                resolveEntryIconImage: resolveEntryIconImage
            )
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(runs.enumerated()), id: \.offset) { index, run in
                    switch run {
                    case .linkList(let linkItems):
                        MarkdownLinkListContainer(
                            items: linkItems,
                            appearance: appearance,
                            onOpenLink: onOpenLink,
                            onRemove: onRemoveBullet == nil ? nil : { confirmsBulletRemoval = $0 },
                            onArchive: onArchiveLink,
                            canArchive: canArchiveLink
                        )
                        .padding(.top, index > 0 ? 6 : 0)
                    case .bullets(let bulletItems):
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(bulletItems) { item in
                                bulletRow(item)
                            }
                        }
                        .padding(.top, index > 0 ? 6 : 0)
                    case .blankLines(let count):
                        Color.clear
                            .frame(height: CGFloat(count) * blankLineHeight)
                            .accessibilityHidden(true)
                    }
                }
            }

        case .orderedList(_, let startIndex, let items):
            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(items.enumerated()), id: \.element.id) { idx, item in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("\(startIndex + idx).")
                            .font(AppearanceTypography.swiftUIFont(for: appearance.bodyFont, textStyle: .body, fontSize: appearance.fontSize).monospacedDigit())
                            .foregroundStyle(.secondary)
                        NestedBlockList(parent: self, blocks: item.blocks, spacing: 4)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(.top, idx > 0 && item.extraLeadingBlankLines > 0 ? CGFloat(item.extraLeadingBlankLines) * blankLineHeight : 0)
                }
            }

        case .table(_, let alignments, let header, let rows):
            renderTable(alignments: alignments, header: header, rows: rows)

        case .codeBlock(_, let language, let code):
            MarkdownBlockRendererView(
                language: language,
                code: code,
                context: MarkdownBlockRenderContext(
                    appearance: appearance,
                    accentColor: accentColor,
                    resolveLinkedEntry: resolveLinkedEntry,
                    resolveEntryIconImage: resolveEntryIconImage,
                    onOpenLink: onOpenLink
                )
            )

        case .thematicBreak:
            Divider()
                .padding(.vertical, 6)

        case .rawHTML(_, let text):
            Text(text)
                .font(AppearanceTypography.monospacedSwiftUIFont(textStyle: .callout, fontSize: appearance.fontSize))
                .foregroundStyle(.secondary)
                .textSelection(.enabled)

        case .blankLines(_, let count):
            Color.clear
                .frame(height: CGFloat(count) * blankLineHeight)
                .accessibilityHidden(true)
        }
    }

    @ViewBuilder
    private func renderTable(
        alignments: [MarkdownTableAlignment],
        header: [MarkdownReadTableCell],
        rows: [[MarkdownReadTableCell]]
    ) -> some View {
        ScrollView(.horizontal, showsIndicators: true) {
            Grid(alignment: .topLeading, horizontalSpacing: 0, verticalSpacing: 0) {
                if !header.isEmpty {
                    GridRow {
                        ForEach(positionedCells(header)) { positioned in
                            let cell = positioned.cell
                            let align = positioned.column < alignments.count ? alignments[positioned.column] : .left
                            Text(buildAttributedString(
                                cell.inlines,
                                baseFont: AppearanceTypography.uiFont(for: appearance.bodyFont, textStyle: .subheadline, weight: .bold, fontSize: appearance.fontSize),
                                baseColor: .label
                            ))
                            .multilineTextAlignment(textAlignment(for: align))
                            .frame(maxWidth: .infinity, alignment: frameAlignment(for: align))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(Color(uiColor: .secondarySystemGroupedBackground))
                            .gridCellColumns(max(1, cell.colspan))
                        }
                    }
                    Divider()
                }

                ForEach(Array(rows.enumerated()), id: \.offset) { rowIdx, row in
                    GridRow {
                        ForEach(positionedCells(row)) { positioned in
                            let cell = positioned.cell
                            let align = positioned.column < alignments.count ? alignments[positioned.column] : .left
                            Text(buildAttributedString(
                                cell.inlines,
                                baseFont: AppearanceTypography.uiFont(for: appearance.bodyFont, textStyle: .subheadline, fontSize: appearance.fontSize),
                                baseColor: .label
                            ))
                            .multilineTextAlignment(textAlignment(for: align))
                            .frame(maxWidth: .infinity, alignment: frameAlignment(for: align))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .gridCellColumns(max(1, cell.colspan))
                        }
                    }
                    if rowIdx < rows.count - 1 {
                        Divider()
                    }
                }
            }
            .textSelection(.enabled)
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color(uiColor: .separator), lineWidth: 0.5)
            )
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder
    private func bulletRow(_ item: MarkdownReadListItem) -> some View {
        let row = HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("•")
                .font(AppearanceTypography.swiftUIFont(for: appearance.bodyFont, textStyle: .body, weight: .bold, fontSize: appearance.fontSize))
                .foregroundStyle(.primary)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                NestedBlockList(parent: self, blocks: item.blocks, spacing: 4)
                if let preview = standaloneBulletPreview(for: item) {
                    Text(preview)
                        .font(AppearanceTypography.swiftUIFont(for: appearance.bodyFont, textStyle: .subheadline, fontSize: appearance.fontSize))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        if let sourceLines = item.sourceLines, onRemoveBullet != nil {
            row.modifier(DocumentRowSwipeActions(revealedRow: revealedSwipeRow) {
                confirmsBulletRemoval = sourceLines
            })
        } else {
            row
        }
    }

    struct LinkListItem: Equatable, Identifiable {
        let id: Int
        let target: String
        let title: String
        let subtitle: String?
        let emojiIcon: String?
        let iconImage: UIImage?
        let isExternal: Bool
        var statusBadge: String? = nil
        var sourceLines: Range<Int>? = nil
        var iconImageKey: String? = nil
        var resolvedPath: String? = nil

        var hasIcon: Bool {
            iconImage != nil || emojiIcon != nil
        }

        static func == (lhs: LinkListItem, rhs: LinkListItem) -> Bool {
            lhs.id == rhs.id
                && lhs.target == rhs.target
                && lhs.title == rhs.title
                && lhs.subtitle == rhs.subtitle
                && lhs.emojiIcon == rhs.emojiIcon
                && Self.iconImagesEqual(lhs, rhs)
                && lhs.isExternal == rhs.isExternal
                && lhs.statusBadge == rhs.statusBadge
                && lhs.sourceLines == rhs.sourceLines
                && lhs.resolvedPath == rhs.resolvedPath
        }

        private static func iconImagesEqual(_ lhs: LinkListItem, _ rhs: LinkListItem) -> Bool {
            if lhs.iconImage === rhs.iconImage {
                return true
            }
            guard let lhsImage = lhs.iconImage, let rhsImage = rhs.iconImage else {
                return false
            }
            if let lhsKey = lhs.iconImageKey, let rhsKey = rhs.iconImageKey {
                return lhsKey == rhsKey
            }
            return lhsImage.size == rhsImage.size
                && lhsImage.scale == rhsImage.scale
                && lhsImage.pngData() == rhsImage.pngData()
        }
    }

    enum UnorderedListRun: Equatable {
        case linkList([LinkListItem])
        case bullets([MarkdownReadListItem])
        case blankLines(Int)
    }

    private static func isArchivedStandaloneLink(
        _ item: MarkdownReadListItem,
        resolveLinkedEntry: (String) -> WorkspaceEntrySummary?
    ) -> Bool {
        guard item.blocks.count == 1,
              case .paragraph(_, let inlines) = item.blocks[0] else {
            return false
        }
        let meaningful = inlines.filter { inline in
            if case .text(let s, _) = inline {
                return !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }
            return true
        }
        guard meaningful.count == 1,
              case .link(let target, _, _, _, _) = meaningful[0] else {
            return false
        }
        return resolveLinkedEntry(target)?.isArchived == true
    }

    static func partitionUnorderedList(
        _ items: [MarkdownReadListItem],
        resolveLinkedEntry: (String) -> WorkspaceEntrySummary?,
        resolveEntryIconImage: (WorkspaceEntrySummary) -> UIImage? = { _ in nil }
    ) -> [UnorderedListRun] {
        let visibleItems = items.filter { !isArchivedStandaloneLink($0, resolveLinkedEntry: resolveLinkedEntry) }
        guard !visibleItems.isEmpty else { return [] }

        var groups: [(extraLeadingBlankLines: Int, items: [MarkdownReadListItem])] = []
        var currentGroup: [MarkdownReadListItem] = []
        var currentLeadingBlankLines = 0
        for (index, item) in visibleItems.enumerated() {
            if index > 0 && item.extraLeadingBlankLines > 0 {
                if !currentGroup.isEmpty {
                    groups.append((currentLeadingBlankLines, currentGroup))
                    currentGroup = []
                }
                currentLeadingBlankLines = item.extraLeadingBlankLines
            }
            currentGroup.append(item)
        }
        if !currentGroup.isEmpty {
            groups.append((currentLeadingBlankLines, currentGroup))
        }

        var runs: [UnorderedListRun] = []
        for group in groups {
            if group.extraLeadingBlankLines > 0 {
                runs.append(.blankLines(group.extraLeadingBlankLines))
            }
            runs.append(contentsOf: partitionContiguousUnorderedList(
                group.items,
                resolveLinkedEntry: resolveLinkedEntry,
                resolveEntryIconImage: resolveEntryIconImage
            ))
        }
        return runs
    }

    private static func partitionContiguousUnorderedList(
        _ items: [MarkdownReadListItem],
        resolveLinkedEntry: (String) -> WorkspaceEntrySummary?,
        resolveEntryIconImage: (WorkspaceEntrySummary) -> UIImage? = { _ in nil }
    ) -> [UnorderedListRun] {
        guard !items.isEmpty else { return [] }
        if let allLinks = extractLinkListItems(
            from: items,
            resolveLinkedEntry: resolveLinkedEntry,
            resolveEntryIconImage: resolveEntryIconImage
        ) {
            return [.linkList(allLinks)]
        }

        var runs: [UnorderedListRun] = []
        var pendingBullets: [MarkdownReadListItem] = []
        var pendingLinks: [(raw: MarkdownReadListItem, link: LinkListItem)] = []

        func flushBullets() {
            if !pendingBullets.isEmpty {
                runs.append(.bullets(pendingBullets))
                pendingBullets.removeAll(keepingCapacity: true)
            }
        }

        func flushLinks() {
            guard !pendingLinks.isEmpty else { return }
            if pendingLinks.count >= 2 {
                flushBullets()
                runs.append(.linkList(pendingLinks.map(\.link)))
            } else {
                pendingBullets.append(contentsOf: pendingLinks.map(\.raw))
            }
            pendingLinks.removeAll(keepingCapacity: true)
        }

        for item in items {
            if let linkItem = extractLinkListItem(
                from: item,
                resolveLinkedEntry: resolveLinkedEntry,
                resolveEntryIconImage: resolveEntryIconImage
            ) {
                pendingLinks.append((item, linkItem))
            } else {
                flushLinks()
                pendingBullets.append(item)
            }
        }
        flushLinks()
        flushBullets()
        return runs
    }

    static func extractLinkListItems(
        from items: [MarkdownReadListItem],
        resolveLinkedEntry: (String) -> WorkspaceEntrySummary?,
        resolveEntryIconImage: (WorkspaceEntrySummary) -> UIImage? = { _ in nil }
    ) -> [LinkListItem]? {
        guard !items.isEmpty else { return nil }
        var resolvedItems: [LinkListItem] = []
        resolvedItems.reserveCapacity(items.count)

        for item in items {
            guard let linkItem = extractLinkListItem(
                from: item,
                resolveLinkedEntry: resolveLinkedEntry,
                resolveEntryIconImage: resolveEntryIconImage
            ) else {
                return nil
            }
            resolvedItems.append(linkItem)
        }

        return resolvedItems
    }

    private static func extractLinkListItem(
        from item: MarkdownReadListItem,
        resolveLinkedEntry: (String) -> WorkspaceEntrySummary?,
        resolveEntryIconImage: (WorkspaceEntrySummary) -> UIImage?
    ) -> LinkListItem? {
        guard item.blocks.count == 1,
              case .paragraph(_, let inlines) = item.blocks[0] else {
            return nil
        }
        let meaningful = inlines.filter { inline in
            if case .text(let s, _) = inline {
                return !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }
            return true
        }
        guard meaningful.count == 1,
              case .link(let target, let label, let alias, let usesWikilink, _) = meaningful[0] else {
            return nil
        }

        let resolved = resolveLinkedEntry(target)
        let title: String
        if usesWikilink {
            title = alias ?? resolved?.title ?? label
        } else {
            title = label.isEmpty ? (resolved?.title ?? WorkspacePath.displayName(for: target)) : label
        }

        let descriptions = SegmentedProseTextView.bulletLinkDescriptions(for: resolved)
        let subtitle = descriptions.short ?? descriptions.long

        let iconImage = resolved.flatMap(resolveEntryIconImage)
        let emojiIcon: String? = {
            guard iconImage == nil,
                  let icon = resolved?.icon,
                  !icon.isEmpty,
                  !WorkspacePath.isSupportedImagePath(icon) else {
                return nil
            }
            return icon
        }()

        return LinkListItem(
            id: item.id,
            target: target,
            title: title,
            subtitle: subtitle,
            emojiIcon: emojiIcon,
            iconImage: iconImage,
            isExternal: WorkspacePath.isExternalURL(target),
            statusBadge: resolved?.statusProperty,
            sourceLines: item.sourceLines,
            iconImageKey: iconImage != nil ? resolved?.icon : nil,
            resolvedPath: resolved?.path
        )
    }

    private func standaloneBulletPreview(for item: MarkdownReadListItem) -> String? {
        guard item.blocks.count == 1,
              case .paragraph(_, let inlines) = item.blocks[0],
              inlines.count == 1,
              case .link(let target, _, _, _, _) = inlines[0] else {
            return nil
        }
        let resolved = resolveLinkedEntry(target)
        let descriptions = SegmentedProseTextView.bulletLinkDescriptions(for: resolved)
        return (descriptions.short ?? descriptions.long)?.nilIfEmpty
    }

    private func handleMarkdownURL(_ url: URL) {
        if url.scheme == Self.linkScheme,
           let target = Self.decodePayload(from: url) {
            onOpenLink(target)
            return
        }
        if url.scheme == Self.tagScheme,
           let tag = Self.decodePayload(from: url) {
            onOpenTag(tag)
            return
        }
        onOpenLink(url.absoluteString)
    }

    private func buildAttributedString(
        _ inlines: [MarkdownReadInline],
        baseFont: UIFont,
        baseColor: UIColor
    ) -> AttributedString {
        let combined = buildNSAttributedString(inlines, baseFont: baseFont, baseColor: baseColor, lineSpacing: 0)
        return (try? AttributedString(combined, including: \.uiKit)) ?? AttributedString(combined.string)
    }

    func buildNSAttributedString(
        _ inlines: [MarkdownReadInline],
        baseFont: UIFont,
        baseColor: UIColor,
        lineSpacing: CGFloat
    ) -> NSAttributedString {
        let combined = NSMutableAttributedString()
        let codeFont = UIFont.monospacedSystemFont(ofSize: max(12, baseFont.pointSize - 1.5), weight: .regular)
        let accentUI = UIColor(accentColor)

        for inline in inlines {
            switch inline {
            case .text(let s, let traits):
                var attrs: [NSAttributedString.Key: Any] = [
                    .font: fontWithTraits(baseFont, traits: traits),
                    .foregroundColor: traits.contains(.strikethrough) ? UIColor.secondaryLabel : baseColor
                ]
                if traits.contains(.strikethrough) {
                    attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
                    attrs[.strikethroughColor] = UIColor.secondaryLabel
                }
                combined.append(NSAttributedString(string: s, attributes: attrs))

            case .code(let code):
                if let parsedColor = CardColorSpec.parseInlineCodeColor(code) {
                    combined.append(NSAttributedString(string: code, attributes: [
                        .font: codeFont,
                        .foregroundColor: parsedColor.contrastingTextUIColor,
                        .backgroundColor: parsedColor.uiColor
                    ]))
                } else {
                    combined.append(NSAttributedString(string: code, attributes: [
                        .font: codeFont,
                        .foregroundColor: UIColor.label,
                        .backgroundColor: UIColor.secondarySystemFill
                    ]))
                }

            case .link(let target, let label, let alias, let usesWikilink, let traits):
                let resolved = resolveLinkedEntry(target)
                let displayTitle: String
                if usesWikilink {
                    let core = alias ?? resolved?.title ?? label
                    if let icon = resolved?.icon, !icon.isEmpty, !WorkspacePath.isSupportedImagePath(icon) {
                        displayTitle = "\(icon) \(core)"
                    } else {
                        displayTitle = core
                    }
                } else {
                    displayTitle = label.isEmpty ? (resolved?.title ?? WorkspacePath.displayName(for: target)) : label
                }
                var attrs: [NSAttributedString.Key: Any] = [
                    .font: fontWithTraits(baseFont, traits: traits),
                    .foregroundColor: accentUI
                ]
                if usesWikilink {
                    attrs[.backgroundColor] = accentUI.withAlphaComponent(0.12)
                } else {
                    attrs[.underlineStyle] = NSUnderlineStyle.single.rawValue
                }
                if let url = Self.encodeURL(scheme: Self.linkScheme, payload: target) {
                    attrs[.link] = url
                }
                combined.append(NSAttributedString(string: displayTitle, attributes: attrs))

            case .mention(let displayText, let traits):
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: fontWithTraits(baseFont, traits: traits),
                    .foregroundColor: accentUI,
                    .backgroundColor: accentUI.withAlphaComponent(0.12)
                ]
                combined.append(NSAttributedString(string: displayText, attributes: attrs))

            case .hashtag(let tag, let displayText, let traits):
                let tagColor = HashtagColor.foreground(for: tag)
                var attrs: [NSAttributedString.Key: Any] = [
                    .font: fontWithTraits(baseFont, traits: traits),
                    .foregroundColor: tagColor,
                    .backgroundColor: tagColor.withAlphaComponent(0.12)
                ]
                if let url = Self.encodeURL(scheme: Self.tagScheme, payload: tag) {
                    attrs[.link] = url
                }
                combined.append(NSAttributedString(string: displayText, attributes: attrs))

            case .softBreak:
                combined.append(NSAttributedString(string: "\n", attributes: [.font: baseFont]))

            case .lineBreak:
                combined.append(NSAttributedString(string: "\n", attributes: [.font: baseFont]))
            }
        }

        if lineSpacing > 0, combined.length > 0 {
            let paragraphStyle = NSMutableParagraphStyle()
            paragraphStyle.lineSpacing = lineSpacing
            combined.addAttribute(.paragraphStyle, value: paragraphStyle, range: NSRange(location: 0, length: combined.length))
        }

        return combined
    }

    private func headingFont(for level: Int) -> UIFont {
        AppearanceTypography.headingUIFont(for: appearance, level: level)
    }

    private struct PositionedTableCell: Identifiable {
        let cell: MarkdownReadTableCell
        let column: Int
        var id: Int { cell.id }
    }

    private func positionedCells(_ cells: [MarkdownReadTableCell]) -> [PositionedTableCell] {
        var column = 0
        return cells.map { cell in
            defer { column += max(1, cell.colspan) }
            return PositionedTableCell(cell: cell, column: column)
        }
    }

    private func fontWithTraits(_ base: UIFont, traits: MarkdownInlineTraits) -> UIFont {
        AppearanceTypography.applyTraits(
            to: base,
            bold: traits.contains(.bold),
            italic: traits.contains(.italic)
        )
    }

    private func textAlignment(for alignment: MarkdownTableAlignment) -> TextAlignment {
        switch alignment {
        case .left: return .leading
        case .center: return .center
        case .right: return .trailing
        }
    }

    private func frameAlignment(for alignment: MarkdownTableAlignment) -> Alignment {
        switch alignment {
        case .left: return .leading
        case .center: return .center
        case .right: return .trailing
        }
    }

    private static func encodeURL(scheme: String, payload: String) -> URL? {
        var components = URLComponents()
        components.scheme = scheme
        components.host = "open"
        components.queryItems = [URLQueryItem(name: "v", value: payload)]
        return components.url
    }

    fileprivate static func decodePayload(from url: URL) -> String? {
        URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?
            .first(where: { $0.name == "v" })?
            .value
    }
}

struct MarkdownLinkListContainer: View {
    let items: [MarkdownReadView.LinkListItem]
    let appearance: AppearanceSettings
    let onOpenLink: (String) -> Void
    let onRemove: ((Range<Int>) -> Void)?
    var onArchive: ((String) -> Void)? = nil
    var canArchive: ((String) -> Bool)? = nil

    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        NativeMarkdownLinkListView(
            items: items,
            appearance: appearance,
            isAccessibilitySize: typeSize.isAccessibilitySize,
            onOpenLink: onOpenLink,
            onRemove: onRemove,
            onArchive: onArchive,
            canArchive: canArchive
        )
        .padding(.horizontal, -20)
        .accessibilityIdentifier("markdown-link-list")
    }
}

final class SelfSizingLinkListCollectionView: UICollectionView {
    private var pendingIntrinsicInvalidation = false
    private(set) var lastMeasuredHeight: CGFloat = 0
    private var lastInvalidatedHeight: CGFloat?
    private var lastInvalidatedWidth: CGFloat?

    func resetMeasuredHeightTracking(clearCached: Bool = false) {
        lastInvalidatedHeight = nil
        lastInvalidatedWidth = nil
        if clearCached {
            lastMeasuredHeight = 0
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 0 else { return }
        let contentHeight = ceil(collectionViewLayout.collectionViewContentSize.height)
        guard contentHeight > 0 else { return }
        lastMeasuredHeight = contentHeight
        if abs(bounds.height - contentHeight) > 0.5,
           lastInvalidatedHeight != contentHeight || abs((lastInvalidatedWidth ?? -1) - bounds.width) > 0.5 {
            lastInvalidatedHeight = contentHeight
            lastInvalidatedWidth = bounds.width
            scheduleIntrinsicContentSizeInvalidation()
        }
    }

    func scheduleIntrinsicContentSizeInvalidation() {
        guard !pendingIntrinsicInvalidation else { return }
        pendingIntrinsicInvalidation = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.pendingIntrinsicInvalidation = false
            self.invalidateIntrinsicContentSize()
        }
    }

    override var intrinsicContentSize: CGSize {
        let contentHeight = ceil(collectionViewLayout.collectionViewContentSize.height)
        let resolvedHeight = contentHeight > 0 ? contentHeight : lastMeasuredHeight
        return CGSize(width: UIView.noIntrinsicMetric, height: max(1, resolvedHeight))
    }
}

private final class LinkListStatusPillView: UIView {
    private let label = UILabel()

    init(status: String) {
        super.init(frame: .zero)
        isAccessibilityElement = false
        backgroundColor = HashtagColor.solidUIColor(forSlot: HashtagColor.slot(for: status)).withAlphaComponent(0.13)
        clipsToBounds = true

        let baseFont = UIFont.preferredFont(forTextStyle: .caption2)
        let descriptor = baseFont.fontDescriptor.addingAttributes([
            .traits: [UIFontDescriptor.TraitKey.weight: UIFont.Weight.medium]
        ])
        label.font = UIFontMetrics(forTextStyle: .caption2).scaledFont(for: UIFont(descriptor: descriptor, size: baseFont.pointSize))
        label.adjustsFontForContentSizeCategory = true
        label.textColor = HashtagColor.foreground(for: status)
        label.text = status
        label.numberOfLines = 1
        label.lineBreakMode = .byTruncatingTail
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)

        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 7),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -7),
            label.topAnchor.constraint(equalTo: topAnchor, constant: 3),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -3),
            widthAnchor.constraint(lessThanOrEqualToConstant: 140)
        ])
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        layer.cornerRadius = bounds.height / 2
    }
}

private final class MarkdownLinkListCell: UICollectionViewListCell {
    var minimumRowHeight: CGFloat = 0

    override func preferredLayoutAttributesFitting(
        _ layoutAttributes: UICollectionViewLayoutAttributes
    ) -> UICollectionViewLayoutAttributes {
        let attributes = super.preferredLayoutAttributesFitting(layoutAttributes)
        if minimumRowHeight > 0, attributes.frame.size.height < minimumRowHeight {
            attributes.frame.size.height = minimumRowHeight
        }
        return attributes
    }
}

struct NativeMarkdownLinkListView: UIViewRepresentable {
    let items: [MarkdownReadView.LinkListItem]
    let appearance: AppearanceSettings
    let isAccessibilitySize: Bool
    let onOpenLink: (String) -> Void
    let onRemove: ((Range<Int>) -> Void)?
    var onArchive: ((String) -> Void)? = nil
    var canArchive: ((String) -> Bool)? = nil
    #if targetEnvironment(macCatalyst)
    @Environment(\.workspaceOpenLinkInSplit) private var openLinkInSplit
    #endif

    func makeCoordinator() -> Coordinator {
        #if targetEnvironment(macCatalyst)
        Coordinator(
            onOpenLink: onOpenLink,
            onOpenLinkInSplit: openLinkInSplit,
            onRemove: onRemove,
            onArchive: onArchive,
            canArchive: canArchive
        )
        #else
        Coordinator(
            onOpenLink: onOpenLink,
            onRemove: onRemove,
            onArchive: onArchive,
            canArchive: canArchive
        )
        #endif
    }

    func makeUIView(context: Context) -> SelfSizingLinkListCollectionView {
        var listConfig = UICollectionLayoutListConfiguration(appearance: .plain)
        listConfig.backgroundColor = .clear
        listConfig.showsSeparators = true
        listConfig.headerTopPadding = 0
        listConfig.leadingSwipeActionsConfigurationProvider = { [weak coordinator = context.coordinator] indexPath in
            coordinator?.swipeActions(at: indexPath, edge: .leading)
        }
        listConfig.trailingSwipeActionsConfigurationProvider = { [weak coordinator = context.coordinator] indexPath in
            coordinator?.swipeActions(at: indexPath, edge: .trailing)
        }

        let layout = UICollectionViewCompositionalLayout.list(using: listConfig)
        let collectionView = SelfSizingLinkListCollectionView(frame: .zero, collectionViewLayout: layout)
        collectionView.backgroundColor = .clear
        collectionView.isScrollEnabled = false
        collectionView.alwaysBounceVertical = false
        collectionView.showsVerticalScrollIndicator = false
        collectionView.showsHorizontalScrollIndicator = false
        collectionView.delegate = context.coordinator
        collectionView.accessibilityIdentifier = "markdown-link-list"

        context.coordinator.configureDataSource(for: collectionView)
        context.coordinator.apply(
            items: items,
            appearance: appearance,
            isAccessibilitySize: isAccessibilitySize,
            to: collectionView
        )
        return collectionView
    }

    func updateUIView(_ collectionView: SelfSizingLinkListCollectionView, context: Context) {
        context.coordinator.onOpenLink = onOpenLink
        #if targetEnvironment(macCatalyst)
        context.coordinator.onOpenLinkInSplit = openLinkInSplit
        #endif
        context.coordinator.onRemove = onRemove
        context.coordinator.onArchive = onArchive
        context.coordinator.canArchive = canArchive
        context.coordinator.apply(
            items: items,
            appearance: appearance,
            isAccessibilitySize: isAccessibilitySize,
            to: collectionView
        )
    }

    func sizeThatFits(
        _ proposal: ProposedViewSize,
        uiView collectionView: SelfSizingLinkListCollectionView,
        context: Context
    ) -> CGSize? {
        guard let width = proposal.width, width > 0 else { return nil }
        let estimatedFloor = CGFloat(max(1, items.count)) * (isAccessibilitySize ? 180 : 96)
        if abs(collectionView.bounds.width - width) > 0.5 || collectionView.bounds.height < estimatedFloor {
            collectionView.bounds = CGRect(
                origin: .zero,
                size: CGSize(width: width, height: max(collectionView.bounds.height, estimatedFloor))
            )
            collectionView.collectionViewLayout.invalidateLayout()
        }
        collectionView.layoutIfNeeded()
        let contentHeight = ceil(collectionView.collectionViewLayout.collectionViewContentSize.height)
        return CGSize(width: width, height: max(1, contentHeight))
    }

    final class Coordinator: NSObject, UICollectionViewDelegate {
        private enum Section: Hashable {
            case main
        }

        var onOpenLink: (String) -> Void
        #if targetEnvironment(macCatalyst)
        var onOpenLinkInSplit: ((String, WorkspaceLinkOpenMode) -> Void)?
        #endif
        var onRemove: ((Range<Int>) -> Void)?
        var onArchive: ((String) -> Void)?
        var canArchive: ((String) -> Bool)?
        private var items: [MarkdownReadView.LinkListItem] = []
        private var appearance: AppearanceSettings = .default
        private var isAccessibilitySize: Bool = false
        private var dataSource: UICollectionViewDiffableDataSource<Section, Int>?

        #if targetEnvironment(macCatalyst)
        init(
            onOpenLink: @escaping (String) -> Void,
            onOpenLinkInSplit: ((String, WorkspaceLinkOpenMode) -> Void)?,
            onRemove: ((Range<Int>) -> Void)?,
            onArchive: ((String) -> Void)? = nil,
            canArchive: ((String) -> Bool)? = nil
        ) {
            self.onOpenLink = onOpenLink
            self.onOpenLinkInSplit = onOpenLinkInSplit
            self.onRemove = onRemove
            self.onArchive = onArchive
            self.canArchive = canArchive
        }
        #else
        init(
            onOpenLink: @escaping (String) -> Void,
            onRemove: ((Range<Int>) -> Void)?,
            onArchive: ((String) -> Void)? = nil,
            canArchive: ((String) -> Bool)? = nil
        ) {
            self.onOpenLink = onOpenLink
            self.onRemove = onRemove
            self.onArchive = onArchive
            self.canArchive = canArchive
        }
        #endif

        func swipeActions(at indexPath: IndexPath, edge: HorizontalEdge) -> UISwipeActionsConfiguration? {
            guard items.indices.contains(indexPath.item) else { return nil }
            let item = items[indexPath.item]
            let actions: [UIContextualAction]
            switch edge {
            case .leading:
                let openAction = UIContextualAction(style: .normal, title: "Open") { [weak self] _, _, complete in
                    complete(true)
                    self?.onOpenLink(item.target)
                }
                openAction.image = UIImage(systemName: "arrow.up.right")
                openAction.backgroundColor = .spitiAccent
                actions = [openAction]
            case .trailing:
                var trailing: [UIContextualAction] = []
                if let lines = item.sourceLines, onRemove != nil {
                    let removeAction = UIContextualAction(style: .destructive, title: "Remove") { [weak self] _, _, complete in
                        complete(false)
                        self?.onRemove?(lines)
                    }
                    removeAction.image = UIImage(systemName: "trash")
                    trailing.append(removeAction)
                }
                if !item.isExternal,
                   let resolvedPath = item.resolvedPath,
                   resolvedPath.caseInsensitiveCompare(WorkspacePath.rootReadme) != .orderedSame,
                   onArchive != nil,
                   (canArchive?(resolvedPath) ?? true) {
                    let archiveAction = UIContextualAction(style: .normal, title: "Archive") { [weak self] _, _, complete in
                        complete(true)
                        self?.onArchive?(resolvedPath)
                    }
                    archiveAction.image = UIImage(systemName: "archivebox")
                    archiveAction.backgroundColor = .systemIndigo
                    trailing.append(archiveAction)
                }
                guard !trailing.isEmpty else { return nil }
                actions = trailing
            }
            let configuration = UISwipeActionsConfiguration(actions: actions)
            configuration.performsFirstActionWithFullSwipe = false
            return configuration
        }

        func configureDataSource(for collectionView: UICollectionView) {
            let registration = UICollectionView.CellRegistration<MarkdownLinkListCell, Int> { [weak self] cell, indexPath, _ in
                guard let self, indexPath.item < self.items.count else { return }
                let item = self.items[indexPath.item]
                let appearance = self.appearance
                let isAccessibilitySize = self.isAccessibilitySize
                let listHasAnyIcon = self.items.contains(where: \.hasIcon)

                var content = UIListContentConfiguration.subtitleCell()
                content.text = item.title
                content.textProperties.font = AppearanceTypography.uiFont(
                    for: appearance.bodyFont,
                    textStyle: .body,
                    weight: .medium,
                    fontSize: appearance.fontSize
                )
                content.textProperties.color = .label
                content.textProperties.numberOfLines = 0

                if let subtitle = item.subtitle {
                    content.secondaryText = subtitle
                    content.secondaryTextProperties.font = AppearanceTypography.uiFont(
                        for: appearance.bodyFont,
                        textStyle: .subheadline,
                        fontSize: appearance.fontSize
                    )
                    content.secondaryTextProperties.color = .secondaryLabel
                    content.secondaryTextProperties.numberOfLines = isAccessibilitySize ? 0 : 2
                }
                content.textToSecondaryTextVerticalPadding = 3
                content.imageToTextPadding = 16

                let iconPointSize = Self.iconPointSize(isAccessibilitySize: isAccessibilitySize)
                let iconSize = CGSize(width: iconPointSize, height: iconPointSize)
                if let iconImage = item.iconImage {
                    content.image = Self.scaledIcon(iconImage, pointSize: iconPointSize, cornerRadius: 6)
                    content.imageProperties.maximumSize = iconSize
                    content.imageProperties.reservedLayoutSize = iconSize
                } else if let emojiIcon = item.emojiIcon {
                    content.image = Self.emojiImage(emojiIcon, pointSize: iconPointSize * 0.82)
                    content.imageProperties.maximumSize = iconSize
                    content.imageProperties.reservedLayoutSize = iconSize
                } else if listHasAnyIcon {
                    content.image = Self.placeholderIcon(pointSize: iconPointSize)
                    content.imageProperties.maximumSize = iconSize
                    content.imageProperties.reservedLayoutSize = iconSize
                } else {
                    content.image = nil
                }

                content.directionalLayoutMargins = NSDirectionalEdgeInsets(
                    top: Self.verticalRowPadding,
                    leading: 20,
                    bottom: Self.verticalRowPadding,
                    trailing: 20
                )
                cell.contentConfiguration = content
                cell.minimumRowHeight = Self.minimumRowHeight(isAccessibilitySize: isAccessibilitySize)

                var trailingAccessories: [UICellAccessory] = []
                if let statusBadge = item.statusBadge, !statusBadge.isEmpty {
                    let pillView = LinkListStatusPillView(status: statusBadge)
                    trailingAccessories.append(.customView(configuration: .init(
                        customView: pillView,
                        placement: .trailing(displayed: .always),
                        reservedLayoutWidth: .actual
                    )))
                }

                if item.isExternal {
                    let symbolConfig = UIImage.SymbolConfiguration(textStyle: .footnote, scale: .medium)
                    let imageView = UIImageView(image: UIImage(systemName: "arrow.up.right", withConfiguration: symbolConfig))
                    imageView.tintColor = .tertiaryLabel
                    imageView.isAccessibilityElement = false
                    trailingAccessories.append(.customView(configuration: .init(
                        customView: imageView,
                        placement: .trailing(displayed: .always),
                        reservedLayoutWidth: .actual
                    )))
                } else {
                    trailingAccessories.append(.disclosureIndicator())
                }
                cell.accessories = trailingAccessories

                cell.configurationUpdateHandler = { listCell, state in
                    var bg = UIBackgroundConfiguration.listCell().updated(for: state)
                    if !state.isSelected && !state.isHighlighted {
                        bg.backgroundColor = .clear
                    }
                    listCell.backgroundConfiguration = bg
                }

                cell.accessibilityIdentifier = "markdown-link-list-row-\(indexPath.item)"
                cell.accessibilityValue = item.statusBadge
                cell.accessibilityHint = item.isExternal ? "Opens external link" : "Opens page"
                cell.accessibilityTraits = .button
            }

            dataSource = UICollectionViewDiffableDataSource<Section, Int>(
                collectionView: collectionView
            ) { collectionView, indexPath, itemID in
                collectionView.dequeueConfiguredReusableCell(
                    using: registration,
                    for: indexPath,
                    item: itemID
                )
            }
        }

        func apply(
            items: [MarkdownReadView.LinkListItem],
            appearance: AppearanceSettings,
            isAccessibilitySize: Bool,
            to collectionView: UICollectionView
        ) {
            let needsReload = self.items != items
                || self.appearance != appearance
                || self.isAccessibilitySize != isAccessibilitySize
            guard needsReload else { return }

            self.items = items
            self.appearance = appearance
            self.isAccessibilitySize = isAccessibilitySize

            var snapshot = NSDiffableDataSourceSnapshot<Section, Int>()
            snapshot.appendSections([.main])
            let ids = items.map(\.id)
            snapshot.appendItems(ids, toSection: .main)
            snapshot.reconfigureItems(ids)
            dataSource?.apply(snapshot, animatingDifferences: false)
            collectionView.invalidateIntrinsicContentSize()
        }

        func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
            collectionView.deselectItem(at: indexPath, animated: true)
            guard indexPath.item < items.count else { return }
            onOpenLink(items[indexPath.item].target)
        }

        #if targetEnvironment(macCatalyst)
        func collectionView(
            _ collectionView: UICollectionView,
            contextMenuConfigurationForItemsAt indexPaths: [IndexPath],
            point: CGPoint
        ) -> UIContextMenuConfiguration? {
            guard let indexPath = indexPaths.first,
                  indexPath.item < items.count,
                  let onOpenLinkInSplit else {
                return nil
            }
            let target = items[indexPath.item].target
            if let webURL = WorkspacePath.webURL(from: target) {
                return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in
                    UIMenu(children: [
                        UIAction(title: "Open in Split Right", image: UIImage(systemName: "rectangle.split.2x1")) { _ in
                            onOpenLinkInSplit(webURL.absoluteString, .splitVertical)
                        },
                        UIAction(title: "Open in Split Below", image: UIImage(systemName: "rectangle.split.1x2")) { _ in
                            onOpenLinkInSplit(webURL.absoluteString, .splitHorizontal)
                        },
                        UIAction(title: "Open in New Tab", image: UIImage(systemName: "plus.rectangle.on.rectangle")) { _ in
                            onOpenLinkInSplit(webURL.absoluteString, .newTab)
                        },
                        UIAction(title: "Open in Default Browser", image: UIImage(systemName: "safari")) { _ in
                            onOpenLinkInSplit(webURL.absoluteString, .externalBrowser)
                        },
                    ])
                }
            }
            guard !WorkspacePath.isExternalURL(target),
                  !target.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().hasPrefix("file:") else {
                return nil
            }
            return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in
                UIMenu(children: [
                    UIAction(title: "Open in Split Right", image: UIImage(systemName: "rectangle.split.2x1")) { _ in
                        onOpenLinkInSplit(target, .splitVertical)
                    },
                    UIAction(title: "Open in Split Below", image: UIImage(systemName: "rectangle.split.1x2")) { _ in
                        onOpenLinkInSplit(target, .splitHorizontal)
                    },
                    UIAction(title: "Open in New Tab", image: UIImage(systemName: "plus.rectangle.on.rectangle")) { _ in
                        onOpenLinkInSplit(target, .newTab)
                    },
                ])
            }
        }
        #endif

        private static let verticalRowPadding: CGFloat = 10

        static func iconPointSize(isAccessibilitySize: Bool) -> CGFloat {
            isAccessibilitySize ? 34 : 28
        }

        static func minimumRowHeight(isAccessibilitySize: Bool) -> CGFloat {
            iconPointSize(isAccessibilitySize: isAccessibilitySize) + verticalRowPadding * 2
        }

        private static func placeholderIcon(pointSize: CGFloat) -> UIImage {
            let size = CGSize(width: pointSize, height: pointSize)
            return UIGraphicsImageRenderer(size: size).image { _ in }
                .withRenderingMode(.alwaysOriginal)
        }

        private static func emojiImage(_ icon: String, pointSize: CGFloat) -> UIImage {
            let text = icon as NSString
            let attributes: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: pointSize)]
            let measured = text.size(withAttributes: attributes)
            let side = max(ceil(measured.width), ceil(measured.height), pointSize)
            let canvas = CGSize(width: side, height: side)
            let origin = CGPoint(
                x: (side - measured.width) / 2,
                y: (side - measured.height) / 2
            )
            return UIGraphicsImageRenderer(size: canvas).image { _ in
                text.draw(at: origin, withAttributes: attributes)
            }.withRenderingMode(.alwaysOriginal)
        }

        private static func scaledIcon(_ image: UIImage, pointSize: CGFloat, cornerRadius: CGFloat) -> UIImage {
            let targetSize = CGSize(width: pointSize, height: pointSize)
            let src = image.size
            guard src.width > 0, src.height > 0 else {
                return image.withRenderingMode(.alwaysOriginal)
            }
            let scale = min(targetSize.width / src.width, targetSize.height / src.height)
            let drawSize = CGSize(width: src.width * scale, height: src.height * scale)
            let origin = CGPoint(
                x: (targetSize.width - drawSize.width) / 2,
                y: (targetSize.height - drawSize.height) / 2
            )
            let drawRect = CGRect(origin: origin, size: drawSize)
            return UIGraphicsImageRenderer(size: targetSize).image { _ in
                UIBezierPath(roundedRect: drawRect, cornerRadius: cornerRadius).addClip()
                image.draw(in: drawRect)
            }.withRenderingMode(.alwaysOriginal)
        }
    }
}

struct MarkdownCodeBlockCard: View {
    let language: String?
    let code: String
    var fontSize: FontSizeSetting = .default
    @Environment(\.colorScheme) private var colorScheme
    @State private var copied = false

    private final class HighlightCacheBox: NSObject {
        let code: String
        let attributed: AttributedString
        init(code: String, attributed: AttributedString) {
            self.code = code
            self.attributed = attributed
        }
    }

    private static let highlightCache: NSCache<NSString, HighlightCacheBox> = {
        let cache = NSCache<NSString, HighlightCacheBox>()
        cache.countLimit = 64
        return cache
    }()

    private func cachedHighlightedAttributedString() -> AttributedString {
        let pointSize = AppearanceTypography.scaledPointSize(for: .callout, fontSize: fontSize)
        let lang = language ?? ""
        let schemeTag = colorScheme == .dark ? "d" : "l"
        let utf16Count = code.utf16.count
        let isExact = utf16Count <= 8192
        let key: NSString = isExact
            ? ("\(lang)\u{0}\(pointSize.bitPattern)\u{0}\(schemeTag)\u{0}\(code)" as NSString)
            : ("\(lang):\(pointSize.bitPattern):\(schemeTag):\(utf16Count):\(code.hashValue)" as NSString)
        if let cached = Self.highlightCache.object(forKey: key),
           isExact || cached.code == code {
            return cached.attributed
        }
        let monoUIFont = UIFont.monospacedSystemFont(ofSize: pointSize, weight: .regular)
        let highlighted = CodeSyntaxHighlighter.attributedString(
            for: code,
            language: language,
            font: monoUIFont,
            baseColor: .label
        )
        let attributed = AttributedString(highlighted)
        Self.highlightCache.setObject(HighlightCacheBox(code: code, attributed: attributed), forKey: key)
        return attributed
    }

    private var surfaceFill: Color {
        colorScheme == .dark
            ? Color.white.opacity(0.045)
            : Color.black.opacity(0.035)
    }

    private var borderStroke: Color {
        Color(uiColor: .separator).opacity(colorScheme == .dark ? 0.35 : 0.45)
    }

    var body: some View {
        ZStack(alignment: .topTrailing) {
            ScrollView(.horizontal, showsIndicators: true) {
                Text(cachedHighlightedAttributedString())
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 12)
                    .padding(.trailing, (language?.isEmpty == false ? 80 : 40))
                    .padding(.vertical, 12)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            HStack(spacing: 6) {
                if let language, !language.isEmpty {
                    Text(language)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                }
                Button {
                    UIPasteboard.general.string = code
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    copied = true
                    Task {
                        try? await Task.sleep(for: .seconds(1.5))
                        copied = false
                    }
                } label: {
                    Image(systemName: copied ? "checkmark" : "doc.on.doc")
                        .font(.caption)
                        .foregroundStyle(copied ? .primary : .secondary)
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(copied ? "Copied code" : "Copy code")
            }
            .padding(.top, 6)
            .padding(.trailing, 8)
        }
        .background(
            surfaceFill,
            in: RoundedRectangle(cornerRadius: 6, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(borderStroke, lineWidth: 0.5)
        )
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}

#if targetEnvironment(macCatalyst)
/// Read-only UITextView for Mac Catalyst Markdown blocks so hovering `.link` runs (links & #tags)
/// shows the native macOS pointing-hand cursor while preserving text selection on regular text.
private struct MacSelectableLinkTextView: UIViewRepresentable {
    let attributedText: NSAttributedString
    let onURL: (URL) -> Void
    var onOpenLinkInSplit: ((String, WorkspaceLinkOpenMode) -> Void)? = nil
    var onDoubleTap: (() -> Void)? = nil

    func makeCoordinator() -> Coordinator {
        Coordinator(onURL: onURL, onOpenLinkInSplit: onOpenLinkInSplit, onDoubleTap: onDoubleTap)
    }

    func makeUIView(context: Context) -> UITextView {
        let tv = UITextView(usingTextLayoutManager: false)
        tv.isEditable = false
        tv.isSelectable = true
        tv.isScrollEnabled = false
        tv.backgroundColor = .clear
        tv.textContainerInset = .zero
        tv.textContainer.lineFragmentPadding = 0
        tv.linkTextAttributes = [:]
        tv.delegate = context.coordinator
        tv.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        tv.attributedText = attributedText
        context.coordinator.lastAttributedText = attributedText
        let doubleTap = UITapGestureRecognizer(
            target: context.coordinator,
            action: #selector(Coordinator.handleDoubleTap(_:))
        )
        doubleTap.numberOfTapsRequired = 2
        doubleTap.delegate = context.coordinator
        tv.addGestureRecognizer(doubleTap)
        return tv
    }

    func updateUIView(_ tv: UITextView, context: Context) {
        context.coordinator.onURL = onURL
        context.coordinator.onOpenLinkInSplit = onOpenLinkInSplit
        context.coordinator.onDoubleTap = onDoubleTap
        if context.coordinator.lastAttributedText !== attributedText,
           !tv.attributedText.isEqual(to: attributedText) {
            tv.attributedText = attributedText
            context.coordinator.lastAttributedText = attributedText
            context.coordinator.cachedSizes.removeAll(keepingCapacity: true)
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context: Context) -> CGSize? {
        let width = proposal.width ?? uiView.bounds.width
        guard width > 0 else { return nil }
        let widthBucket = Int((width * 2).rounded())
        if let cached = context.coordinator.cachedSizes[widthBucket] {
            return cached
        }
        let textContainer = uiView.textContainer
        let layoutManager = uiView.layoutManager
        if abs(textContainer.size.width - width) > 0.25 || textContainer.size.height < 1_000_000 {
            textContainer.size = CGSize(width: width, height: .greatestFiniteMagnitude)
        }
        layoutManager.ensureLayout(for: textContainer)
        let usedRect = layoutManager.usedRect(for: textContainer)
        let inset = uiView.textContainerInset
        let height = ceil(usedRect.height + inset.top + inset.bottom)
        let result = CGSize(width: width, height: max(1, height))
        context.coordinator.cachedSizes[widthBucket] = result
        return result
    }

    final class Coordinator: NSObject, UITextViewDelegate, UIGestureRecognizerDelegate {
        var onURL: (URL) -> Void
        var onOpenLinkInSplit: ((String, WorkspaceLinkOpenMode) -> Void)?
        var onDoubleTap: (() -> Void)?
        var lastAttributedText: NSAttributedString?
        var cachedSizes: [Int: CGSize] = [:]

        init(
            onURL: @escaping (URL) -> Void,
            onOpenLinkInSplit: ((String, WorkspaceLinkOpenMode) -> Void)?,
            onDoubleTap: (() -> Void)?
        ) {
            self.onURL = onURL
            self.onOpenLinkInSplit = onOpenLinkInSplit
            self.onDoubleTap = onDoubleTap
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            true
        }

        @objc func handleDoubleTap(_ recognizer: UITapGestureRecognizer) {
            guard recognizer.state == .ended,
                  let onDoubleTap,
                  let tv = recognizer.view as? UITextView else { return }
            let point = recognizer.location(in: tv)
            if let charRange = tv.characterRange(at: point),
               tv.firstRect(for: charRange).insetBy(dx: -4, dy: -4).contains(point) {
                let offset = tv.offset(from: tv.beginningOfDocument, to: charRange.start)
                if offset >= 0, offset < tv.attributedText.length,
                   tv.attributedText.attribute(.link, at: offset, effectiveRange: nil) != nil {
                    return
                }
            }
            tv.selectedTextRange = nil
            onDoubleTap()
        }

        func textView(
            _ textView: UITextView,
            primaryActionFor textItem: UITextItem,
            defaultAction: UIAction
        ) -> UIAction? {
            if case .link(let url) = textItem.content {
                return UIAction { [weak self] _ in
                    self?.onURL(url)
                }
            }
            return defaultAction
        }

        func textView(
            _ textView: UITextView,
            menuConfigurationFor textItem: UITextItem,
            defaultMenu: UIMenu
        ) -> UITextItem.MenuConfiguration? {
            guard case .link(let url) = textItem.content,
                  let onOpenLinkInSplit else {
                return UITextItem.MenuConfiguration(menu: defaultMenu)
            }
            let target: String
            if url.scheme == MarkdownReadView.linkScheme,
               let decoded = MarkdownReadView.decodePayload(from: url) {
                target = decoded
            } else if WorkspacePath.webURL(from: url.absoluteString) != nil {
                target = url.absoluteString
            } else {
                return UITextItem.MenuConfiguration(menu: defaultMenu)
            }

            if let webURL = WorkspacePath.webURL(from: target) {
                let webActions = [
                    UIAction(title: "Open in Split Right", image: UIImage(systemName: "rectangle.split.2x1")) { _ in
                        onOpenLinkInSplit(webURL.absoluteString, .splitVertical)
                    },
                    UIAction(title: "Open in Split Below", image: UIImage(systemName: "rectangle.split.1x2")) { _ in
                        onOpenLinkInSplit(webURL.absoluteString, .splitHorizontal)
                    },
                    UIAction(title: "Open in New Tab", image: UIImage(systemName: "plus.rectangle.on.rectangle")) { _ in
                        onOpenLinkInSplit(webURL.absoluteString, .newTab)
                    },
                    UIAction(title: "Open in Default Browser", image: UIImage(systemName: "safari")) { _ in
                        onOpenLinkInSplit(webURL.absoluteString, .externalBrowser)
                    },
                ]
                let menu = UIMenu(children: [UIMenu(options: .displayInline, children: webActions)] + defaultMenu.children)
                return UITextItem.MenuConfiguration(menu: menu)
            }

            guard !WorkspacePath.isExternalURL(target),
                  !target.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().hasPrefix("file:") else {
                return UITextItem.MenuConfiguration(menu: defaultMenu)
            }

            let splitActions = [
                UIAction(title: "Open in Split Right", image: UIImage(systemName: "rectangle.split.2x1")) { _ in
                    onOpenLinkInSplit(target, .splitVertical)
                },
                UIAction(title: "Open in Split Below", image: UIImage(systemName: "rectangle.split.1x2")) { _ in
                    onOpenLinkInSplit(target, .splitHorizontal)
                },
                UIAction(title: "Open in New Tab", image: UIImage(systemName: "plus.rectangle.on.rectangle")) { _ in
                    onOpenLinkInSplit(target, .newTab)
                },
            ]
            let menu = UIMenu(children: [UIMenu(options: .displayInline, children: splitActions)] + defaultMenu.children)
            return UITextItem.MenuConfiguration(menu: menu)
        }
    }
}
#endif
