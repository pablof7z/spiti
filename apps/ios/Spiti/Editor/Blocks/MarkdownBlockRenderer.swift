import SpitiExtensionPoints
import SpitiMarkdown
import SpitiDesignSystem
import SwiftUI
import UIKit
import SpitiCore

/// Context passed to registered fenced-code-block renderers (e.g. `MarkdownCardsGridView`).
struct MarkdownBlockRenderContext {
    let appearance: AppearanceSettings
    let accentColor: Color
    let resolveLinkPresentation: (String) -> LinkPresentation?
    var resolveHoverTarget: ((String, String) -> NavigationHoverTarget)? = nil
    let onOpenLink: (String, Disposition?) -> Void
}

/// Registry mapping fenced code block language tags to declarative rendered payloads.
enum MarkdownBlockRendererRegistry {
    enum ResolvedBlock: Equatable {
        case cards(CardsBlockSpec)
        case inlineView(InlineViewBlockSpec)
        case kanbanColumn(KanbanColumnBlockParseResult)
        case mermaid(MermaidFlowchartSpec)
    }

    static func normalizedRendererName(_ language: String?) -> String? {
        guard let raw = language?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !raw.isEmpty else {
            return nil
        }
        return raw
    }

    static func resolve(language: String?, code: String) -> ResolvedBlock? {
        guard let name = normalizedRendererName(language) else {
            return nil
        }
        switch name {
        case "cards":
            guard let spec = CardsBlockParser.parse(code) else {
                return nil
            }
            return .cards(spec)
        case ViewDocument.fenceLanguage:
            guard let spec = InlineViewBlockParser.parse(code) else {
                return nil
            }
            return .inlineView(spec)
        case KanbanColumnBlockSpec.fenceLanguage:
            return .kanbanColumn(KanbanColumnBlockParser.parse(code))
        case "mermaid":
            guard let spec = MermaidFlowchartParser.parse(code) else {
                return nil
            }
            return .mermaid(spec)
        default:
            return nil
        }
    }
}

// MARK: - Cards Block Spec & Parser


struct CardsBlockItem: Equatable {
    let target: String
    let label: String
    let alias: String?
    let usesWikilink: Bool
    let explicitSubtitle: String?
}

struct CardsBlockSpec: Equatable {
    let items: [CardsBlockItem]
    let colors: [CardColorSpec]

    /// Returns the cycling palette color for the card at `index`, if any colors were declared.
    func color(at index: Int) -> CardColorSpec? {
        guard !colors.isEmpty, index >= 0 else { return nil }
        return colors[index % colors.count]
    }
}

enum CardsBlockParser {
    /// Parses the body of a `` ```cards `` fenced code block.
    ///
    /// Supports link items (`- [Title](path)` or `- [[path|Title]]`) and an optional
    /// cycling color palette declared as:
    /// ```
    /// - colors:
    ///   - hsl(210, 70%, 50%)
    ///   - hsl(340, 70%, 50%)
    /// ```
    /// (or unbulleted `colors:` with indented `- <color>` lines).
    static func parse(_ code: String) -> CardsBlockSpec? {
        let lines = code.components(separatedBy: .newlines)
        var items: [CardsBlockItem] = []
        var colors: [CardColorSpec] = []
        var inColorsSection = false
        var colorsSectionIndent = 0

        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty {
                continue
            }

            let indent = visualIndentWidth(of: line)
            let isBulleted = hasBulletPrefix(trimmed)
            let withoutBullet = stripBulletPrefix(trimmed)

            if inColorsSection {
                if indent > colorsSectionIndent {
                    if let parsedColor = CardColorSpec.parse(withoutBullet) {
                        colors.append(parsedColor)
                    }
                    continue
                } else if indent == colorsSectionIndent,
                          isBulleted,
                          !withoutBullet.lowercased().hasPrefix("colors:"),
                          parseLinkLine(withoutBullet) == nil,
                          let parsedColor = CardColorSpec.parse(withoutBullet) {
                    colors.append(parsedColor)
                    continue
                } else {
                    inColorsSection = false
                }
            }

            let loweredHeader = withoutBullet.lowercased()
            if loweredHeader == "colors:" || loweredHeader.hasPrefix("colors:") {
                let inlineRest = String(withoutBullet.dropFirst("colors:".count))
                    .trimmingCharacters(in: .whitespaces)
                if !inlineRest.isEmpty {
                    colors.append(contentsOf: parseInlineColorList(inlineRest))
                } else {
                    inColorsSection = true
                    colorsSectionIndent = indent
                }
                continue
            }

            if let item = parseLinkLine(withoutBullet) {
                items.append(item)
            }
        }

        guard !items.isEmpty else { return nil }
        return CardsBlockSpec(items: items, colors: colors)
    }

    private static func visualIndentWidth(of line: String) -> Int {
        var width = 0
        for ch in line {
            if ch == " " {
                width += 1
            } else if ch == "\t" {
                width += 4
            } else {
                break
            }
        }
        return width
    }

    private static func hasBulletPrefix(_ trimmed: String) -> Bool {
        trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") || trimmed.hasPrefix("+ ")
    }

    private static func stripBulletPrefix(_ trimmed: String) -> String {
        for prefix in ["- ", "* ", "+ "] {
            if trimmed.hasPrefix(prefix) {
                return String(trimmed.dropFirst(prefix.count))
                    .trimmingCharacters(in: .whitespaces)
            }
        }
        return trimmed
    }

    private static func parseInlineColorList(_ raw: String) -> [CardColorSpec] {
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("[") && cleaned.hasSuffix("]") {
            cleaned = String(cleaned.dropFirst().dropLast())
        }
        // Split on commas outside parentheses so `hsl(210, 70%, 50%), hsl(340, 70%, 50%)` works.
        var parts: [String] = []
        var current = ""
        var depth = 0
        for ch in cleaned {
            if ch == "(" { depth += 1 }
            else if ch == ")" { depth = max(0, depth - 1) }
            if ch == "," && depth == 0 {
                parts.append(current)
                current = ""
            } else {
                current.append(ch)
            }
        }
        if !current.isEmpty {
            parts.append(current)
        }
        return parts.compactMap { CardColorSpec.parse($0) }
    }

    private static func parseLinkLine(_ text: String) -> CardsBlockItem? {
        if let wikilink = parseWikilink(text) {
            return wikilink
        }
        return parseMarkdownLink(text)
    }

    private static func parseWikilink(_ text: String) -> CardsBlockItem? {
        guard text.hasPrefix("[["),
              let closeRange = text.range(of: "]]") else {
            return nil
        }
        let inner = String(text[text.index(text.startIndex, offsetBy: 2)..<closeRange.lowerBound])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !inner.isEmpty else { return nil }

        let target: String
        let alias: String?
        if let pipe = inner.firstIndex(of: "|") {
            target = String(inner[..<pipe]).trimmingCharacters(in: .whitespacesAndNewlines)
            let rawAlias = String(inner[inner.index(after: pipe)...]).trimmingCharacters(in: .whitespacesAndNewlines)
            alias = rawAlias.isEmpty ? nil : rawAlias
        } else {
            target = inner
            alias = nil
        }
        guard !target.isEmpty else { return nil }

        let trailing = String(text[closeRange.upperBound...])
        let subtitle = parseTrailingSubtitle(trailing)
        return CardsBlockItem(
            target: target,
            label: alias ?? WorkspacePath.displayName(for: target),
            alias: alias,
            usesWikilink: true,
            explicitSubtitle: subtitle
        )
    }

    private static func parseMarkdownLink(_ text: String) -> CardsBlockItem? {
        guard text.hasPrefix("[") else { return nil }

        // Balance `[...]` for the link label so checklist prefixes (`[ ]`),
        // bracket tags (`[Tag]`), and linked images (`[![Logo](...)]`) are not misparsed.
        var bracketDepth = 0
        var cursor = text.startIndex
        var closeBracketIndex: String.Index?
        var escaped = false
        while cursor < text.endIndex {
            let ch = text[cursor]
            if escaped {
                escaped = false
            } else if ch == "\\" {
                escaped = true
            } else if ch == "[" {
                bracketDepth += 1
            } else if ch == "]" {
                bracketDepth -= 1
                if bracketDepth == 0 {
                    closeBracketIndex = cursor
                    break
                }
            }
            cursor = text.index(after: cursor)
        }
        guard let labelEnd = closeBracketIndex else { return nil }
        let afterBracket = text.index(after: labelEnd)
        guard afterBracket < text.endIndex, text[afterBracket] == "(" else { return nil }

        let label = String(text[text.index(after: text.startIndex)..<labelEnd])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if label.hasPrefix("![") {
            return nil
        }

        // Parse destination inside `(...)`: supports `<...>` (including `)` inside)
        // and optional CommonMark link titles (`"..."`, `'...'`, `(...)`).
        var destCursor = text.index(after: afterBracket)
        while destCursor < text.endIndex, text[destCursor].isWhitespace {
            destCursor = text.index(after: destCursor)
        }
        guard destCursor < text.endIndex else { return nil }

        let rawTarget: String
        let endParen: String.Index

        if text[destCursor] == "<" {
            let contentStart = text.index(after: destCursor)
            var scan = contentStart
            var closeAngle: String.Index?
            var angleEscaped = false
            while scan < text.endIndex {
                let ch = text[scan]
                if angleEscaped {
                    angleEscaped = false
                } else if ch == "\\" {
                    angleEscaped = true
                } else if ch == ">" {
                    closeAngle = scan
                    break
                }
                scan = text.index(after: scan)
            }
            guard let angleEnd = closeAngle else { return nil }
            rawTarget = String(text[contentStart..<angleEnd])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard let closing = findClosingParenSkippingOptionalTitle(in: text, from: text.index(after: angleEnd)) else {
                return nil
            }
            endParen = closing
        } else {
            var scan = destCursor
            var parenDepth = 0
            var destEnd: String.Index?
            var destEscaped = false
            while scan < text.endIndex {
                let ch = text[scan]
                if destEscaped {
                    destEscaped = false
                } else if ch == "\\" {
                    destEscaped = true
                } else if ch == "(" {
                    parenDepth += 1
                } else if ch == ")" {
                    if parenDepth == 0 {
                        destEnd = scan
                        break
                    }
                    parenDepth -= 1
                } else if ch.isWhitespace && parenDepth == 0 {
                    destEnd = scan
                    break
                }
                scan = text.index(after: scan)
            }
            guard let targetEnd = destEnd else { return nil }
            rawTarget = String(text[destCursor..<targetEnd])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if text[targetEnd] == ")" {
                endParen = targetEnd
            } else {
                guard let closing = findClosingParenSkippingOptionalTitle(in: text, from: targetEnd) else {
                    return nil
                }
                endParen = closing
            }
        }

        guard !rawTarget.isEmpty else { return nil }

        let trailing = String(text[text.index(after: endParen)...])
        let subtitle = parseTrailingSubtitle(trailing)
        return CardsBlockItem(
            target: rawTarget,
            label: label,
            alias: nil,
            usesWikilink: false,
            explicitSubtitle: subtitle
        )
    }

    private static func findClosingParenSkippingOptionalTitle(
        in text: String,
        from start: String.Index
    ) -> String.Index? {
        var cursor = start
        while cursor < text.endIndex, text[cursor].isWhitespace {
            cursor = text.index(after: cursor)
        }
        guard cursor < text.endIndex else { return nil }
        if text[cursor] == ")" {
            return cursor
        }

        let opener = text[cursor]
        let closer: Character
        switch opener {
        case "\"": closer = "\""
        case "'": closer = "'"
        case "(": closer = ")"
        default: return nil
        }

        cursor = text.index(after: cursor)
        var escaped = false
        var foundTitleEnd = false
        while cursor < text.endIndex {
            let ch = text[cursor]
            if escaped {
                escaped = false
            } else if ch == "\\" {
                escaped = true
            } else if ch == closer {
                cursor = text.index(after: cursor)
                foundTitleEnd = true
                break
            }
            cursor = text.index(after: cursor)
        }
        guard foundTitleEnd else { return nil }

        while cursor < text.endIndex, text[cursor].isWhitespace {
            cursor = text.index(after: cursor)
        }
        guard cursor < text.endIndex, text[cursor] == ")" else { return nil }
        return cursor
    }

    private static func parseTrailingSubtitle(_ trailing: String) -> String? {
        var s = trailing.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        for separator in ["—", "–", "-", ":"] {
            if s.hasPrefix(separator) {
                s = String(s.dropFirst(separator.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                break
            }
        }
        return s.isEmpty ? nil : s
    }
}

// MARK: - Native Card Grid View

struct MarkdownCardsGridView: View {
    let spec: CardsBlockSpec
    let context: MarkdownBlockRenderContext

    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.colorScheme) private var colorScheme
    #if targetEnvironment(macCatalyst)
    @Environment(\.workspaceOpenLinkInSplit) private var openLinkInSplit
    #endif

    private var columns: [GridItem] {
        if typeSize.isAccessibilitySize {
            return [GridItem(.flexible(), spacing: 12)]
        }
        return [GridItem(.adaptive(minimum: 168), spacing: 12)]
    }

    var body: some View {
        LazyVGrid(columns: columns, alignment: .leading, spacing: 12) {
            ForEach(Array(spec.items.enumerated()), id: \.offset) { index, item in
                let resolved = resolveCard(item, index: index)
                let hoverTarget = context.resolveHoverTarget?("cards-grid-\(index)-\(resolved.target)", resolved.target)
                Group {
                    if let hoverTarget {
                        NavigationTargetButton(target: hoverTarget) { disposition in
                            context.onOpenLink(resolved.target, disposition)
                        } label: {
                            MarkdownLinkCard(card: resolved, appearance: context.appearance, colorScheme: colorScheme)
                        }
                    } else {
                        Button {
                            context.onOpenLink(resolved.target, nil)
                        } label: {
                            MarkdownLinkCard(card: resolved, appearance: context.appearance, colorScheme: colorScheme)
                        }
                    }
                }
                .buttonStyle(.plain)
                #if targetEnvironment(macCatalyst)
                .contextMenu {
                    if let openLinkInSplit {
                        if let webURL = WorkspacePath.webURL(from: resolved.target) {
                            OpenDispositionContextMenuButtons(
                                dispositions: [.splitRight, .splitDown, .newTab, .newWindow, .externalApp],
                                surface: .note,
                                capabilities: .webLink(surface: .note)
                            ) { disposition in
                                openLinkInSplit(webURL.absoluteString, disposition)
                            }
                        } else if let hoverCapabilities = hoverTarget?.capabilities,
                                  hoverCapabilities.supported.contains(.splitRight) || hoverCapabilities.supported.contains(.newTab) {
                            let dispositions: [DispositionKind] = [.splitRight, .splitDown, .newTab, .newWindow].filter { hoverCapabilities.supported.contains($0) }
                            OpenDispositionContextMenuButtons(
                                dispositions: dispositions,
                                surface: .note,
                                capabilities: hoverCapabilities
                            ) { disposition in
                                openLinkInSplit(resolved.target, disposition)
                            }
                        } else if !resolved.isExternal {
                            OpenDispositionContextMenuButtons(
                                dispositions: [.splitRight, .splitDown, .newTab, .newWindow],
                                surface: .note,
                                capabilities: .allPaneTargets()
                            ) { disposition in
                                openLinkInSplit(resolved.target, disposition)
                            }
                        }
                    }
                }
                #endif
                .accessibilityIdentifier("markdown-card-\(index)")
                .accessibilityHint(resolved.isExternal ? "Opens external link" : "Opens page")
            }
        }
        .padding(.vertical, 4)
    }

    private func resolveCard(_ item: CardsBlockItem, index: Int) -> ResolvedMarkdownCard {
        let presentation = context.resolveLinkPresentation(item.target)
        let title = LinkPresentationTitle.resolve(
            presentation: presentation,
            usesWikilink: item.usesWikilink,
            alias: item.alias,
            label: item.label,
            target: item.target
        )
        let subtitle = item.explicitSubtitle ?? presentation?.subtitle
        let isExternal = WorkspacePath.isExternalURL(item.target)

        return ResolvedMarkdownCard(
            target: item.target,
            title: title,
            subtitle: subtitle,
            icon: presentation?.icon,
            isExternal: isExternal,
            accentColor: spec.color(at: index)
        )
    }
}

private struct ResolvedMarkdownCard {
    let target: String
    let title: String
    let subtitle: String?
    let icon: ExtensionIcon?
    let isExternal: Bool
    let accentColor: CardColorSpec?
}

private struct MarkdownLinkCard: View {
    let card: ResolvedMarkdownCard
    let appearance: AppearanceSettings
    let colorScheme: ColorScheme

    private var surfaceFill: Color {
        guard let accent = card.accentColor?.swiftUIColor else {
            return Color(uiColor: .secondarySystemGroupedBackground)
        }
        return accent.opacity(colorScheme == .dark ? 0.16 : 0.10)
    }

    private var borderStroke: Color {
        guard let accent = card.accentColor?.swiftUIColor else {
            return Color(uiColor: .separator).opacity(0.35)
        }
        return accent.opacity(colorScheme == .dark ? 0.45 : 0.38)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                if let icon = card.icon {
                    icon.swiftUIIconView(size: 22, cornerRadius: 5)
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }

                Text(card.title)
                    .font(AppearanceTypography.swiftUIFont(
                        for: appearance.bodyFont,
                        textStyle: .headline,
                        weight: .semibold,
                        fontSize: appearance.fontSize
                    ))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)

                Spacer(minLength: 4)

                if card.isExternal {
                    Image(systemName: "arrow.up.right")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.tertiary)
                        .accessibilityHidden(true)
                }
            }

            if let subtitle = card.subtitle, !subtitle.isEmpty {
                Text(subtitle)
                    .font(AppearanceTypography.swiftUIFont(
                        for: appearance.bodyFont,
                        textStyle: .subheadline,
                        fontSize: appearance.fontSize
                    ))
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
                    .multilineTextAlignment(.leading)
            }

            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, minHeight: 108, alignment: .topLeading)
        .padding(14)
        .background(
            Color(uiColor: .secondarySystemGroupedBackground),
            in: RoundedRectangle(cornerRadius: 14, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(card.accentColor == nil ? .clear : surfaceFill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(borderStroke, lineWidth: card.accentColor == nil ? 0.5 : 1)
        )
        #if targetEnvironment(macCatalyst)
        .onHover { hovering in
            let owner = "markdown-card:\(card.target):\(card.title)"
            if hovering {
                MacLinkHoverCursor.enter(owner: owner)
            } else {
                MacLinkHoverCursor.exit(owner: owner, restore: .arrow)
            }
        }
        .onDisappear {
            MacLinkHoverCursor.exit(owner: "markdown-card:\(card.target):\(card.title)", restore: .arrow)
        }
        #else
        .hoverEffect()
        #endif
    }
}

// MARK: - Inline View Block WorkspaceStore Helpers

extension InlineViewBlockSpec {
    @MainActor
    func resolve(in store: WorkspaceStore, hostPath: String) -> InlineViewResolution {
        resolve(
            hostPath: hostPath,
            lookupView: { store.viewDefinitionForInlineExecution(at: $0) },
            resolveRelativePath: { rawTarget, fromPath in
                store.pathCatalog.resolveNoteLink(rawTarget, from: fromPath)
            }
        )
    }
}
