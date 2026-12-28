import SpitiPluginKit
import SwiftUI
import UIKit

/// Context passed to registered fenced-code-block renderers (e.g. `MarkdownCardsGridView`).
struct MarkdownBlockRenderContext {
    let appearance: AppearanceSettings
    let accentColor: Color
    let resolveLinkPresentation: (String) -> PluginLinkPresentation?
    var resolveHoverTarget: ((String, String) -> NavigationHoverTarget)? = nil
    let onOpenLink: (String, OpenDisposition?) -> Void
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

struct CardColorSpec: Equatable {
    let red: Double
    let green: Double
    let blue: Double
    let alpha: Double
    var rawText: String = ""

    static func == (lhs: CardColorSpec, rhs: CardColorSpec) -> Bool {
        lhs.red == rhs.red && lhs.green == rhs.green && lhs.blue == rhs.blue && lhs.alpha == rhs.alpha
    }

    var swiftUIColor: Color {
        Color(red: red, green: green, blue: blue, opacity: alpha)
    }

    var uiColor: UIColor {
        UIColor(red: red, green: green, blue: blue, alpha: alpha)
    }

    /// High-contrast foreground text color (white or black) chosen via WCAG relative luminance.
    /// Semi-transparent colors composite against the light/dark surface background dynamically.
    var contrastingTextUIColor: UIColor {
        if alpha >= 0.999 {
            return Self.relativeLuminance(r: red, g: green, b: blue) <= 0.179 ? .white : .black
        }
        let r = red, g = green, b = blue, a = alpha
        return UIColor { traits in
            let bg: Double = traits.userInterfaceStyle == .dark ? 0.0 : 1.0
            let cr = r * a + bg * (1.0 - a)
            let cg = g * a + bg * (1.0 - a)
            let cb = b * a + bg * (1.0 - a)
            return Self.relativeLuminance(r: cr, g: cg, b: cb) <= 0.179 ? .white : .black
        }
    }

    private static func relativeLuminance(r: Double, g: Double, b: Double) -> Double {
        func linearize(_ c: Double) -> Double {
            c <= 0.04045 ? (c / 12.92) : pow((c + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linearize(r) + 0.7152 * linearize(g) + 0.0722 * linearize(b)
    }

    /// Parses CSS `hsl(...)` / `hsla(...)`, `rgb(...)` / `rgba(...)`,
    /// `#RGB` / `#RGBA` / `#RRGGBB` / `#RRGGBBAA`, or common named colors into an sRGB `CardColorSpec`.
    static func parse(_ raw: String) -> CardColorSpec? {
        let trimmed = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let lower = trimmed.lowercased()

        let parsed: CardColorSpec?
        if lower.hasPrefix("hsl(") || lower.hasPrefix("hsla(") {
            parsed = parseHSL(lower)
        } else if lower.hasPrefix("rgb(") || lower.hasPrefix("rgba(") {
            parsed = parseRGB(lower)
        } else if lower.hasPrefix("#") {
            parsed = parseHex(lower)
        } else {
            parsed = parseNamedColor(lower)
        }
        guard var spec = parsed else { return nil }
        spec.rawText = trimmed
        return spec
    }

    /// Parses explicit color literals inside inline Markdown code spans
    /// (`#RGB`, `#RGBA`, `#RRGGBB`, `#RRGGBBAA`, `rgb(...)`, `rgba(...)`, `hsl(...)`, `hsla(...)`).
    /// Intentionally excludes bare named words like `red` or `blue` to avoid false positives in prose/code.
    static func parseInlineCodeColor(_ raw: String) -> CardColorSpec? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let lower = trimmed.lowercased()

        if lower.hasPrefix("#") {
            return parseHex(lower)
        }
        if lower.hasPrefix("hsl(") || lower.hasPrefix("hsla(") {
            return parseHSL(lower)
        }
        if lower.hasPrefix("rgb(") || lower.hasPrefix("rgba(") {
            return parseRGB(lower)
        }
        return nil
    }

    private static func parseHSL(_ lower: String) -> CardColorSpec? {
        guard lower.hasSuffix(")"),
              let open = lower.firstIndex(of: "("),
              let firstClose = lower.firstIndex(of: ")"),
              firstClose == lower.index(before: lower.endIndex),
              open < firstClose else {
            return nil
        }
        let inner = String(lower[lower.index(after: open)..<firstClose])
            .replacingOccurrences(of: "/", with: " ")
            .replacingOccurrences(of: ",", with: " ")
        let tokens = inner.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        guard tokens.count == 3 || tokens.count == 4 else { return nil }

        let hString = tokens[0]
            .replacingOccurrences(of: "deg", with: "")
        guard let rawH = Double(hString), rawH.isFinite else { return nil }

        guard let sVal = parsePercentageOrUnit(tokens[1], defaultScale: 100),
              let lVal = parsePercentageOrUnit(tokens[2], defaultScale: 100) else {
            return nil
        }

        let alpha: Double
        if tokens.count == 4 {
            guard let aVal = parseAlpha(tokens[3]) else { return nil }
            alpha = aVal
        } else {
            alpha = 1.0
        }

        let h = ((rawH.truncatingRemainder(dividingBy: 360)) + 360)
            .truncatingRemainder(dividingBy: 360)
        let s = min(max(sVal, 0), 1)
        let l = min(max(lVal, 0), 1)

        let c = (1.0 - abs(2.0 * l - 1.0)) * s
        let x = c * (1.0 - abs((h / 60.0).truncatingRemainder(dividingBy: 2.0) - 1.0))
        let m = l - c / 2.0

        let (r1, g1, b1): (Double, Double, Double)
        switch h {
        case 0..<60:    (r1, g1, b1) = (c, x, 0)
        case 60..<120:  (r1, g1, b1) = (x, c, 0)
        case 120..<180: (r1, g1, b1) = (0, c, x)
        case 180..<240: (r1, g1, b1) = (0, x, c)
        case 240..<300: (r1, g1, b1) = (x, 0, c)
        default:        (r1, g1, b1) = (c, 0, x)
        }

        let r = min(max(r1 + m, 0), 1)
        let g = min(max(g1 + m, 0), 1)
        let b = min(max(b1 + m, 0), 1)
        let a = min(max(alpha, 0), 1)
        guard r.isFinite, g.isFinite, b.isFinite, a.isFinite else { return nil }
        return CardColorSpec(red: r, green: g, blue: b, alpha: a)
    }

    private static func parseRGB(_ lower: String) -> CardColorSpec? {
        guard lower.hasSuffix(")"),
              let open = lower.firstIndex(of: "("),
              let firstClose = lower.firstIndex(of: ")"),
              firstClose == lower.index(before: lower.endIndex),
              open < firstClose else {
            return nil
        }
        let inner = String(lower[lower.index(after: open)..<firstClose])
            .replacingOccurrences(of: "/", with: " ")
            .replacingOccurrences(of: ",", with: " ")
        let tokens = inner.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        guard tokens.count == 3 || tokens.count == 4 else { return nil }

        guard let r = parseRGBChannel(tokens[0]),
              let g = parseRGBChannel(tokens[1]),
              let b = parseRGBChannel(tokens[2]) else {
            return nil
        }

        let alpha: Double
        if tokens.count == 4 {
            guard let aVal = parseAlpha(tokens[3]) else { return nil }
            alpha = aVal
        } else {
            alpha = 1.0
        }

        return CardColorSpec(red: r, green: g, blue: b, alpha: alpha)
    }

    private static func parseRGBChannel(_ token: String) -> Double? {
        if token.hasSuffix("%") {
            guard let value = Double(token.dropLast()), value.isFinite, value >= 0, value <= 100 else { return nil }
            return value / 100.0
        }
        guard let value = Double(token), value.isFinite, value >= 0, value <= 255 else { return nil }
        return value / 255.0
    }

    private static func parsePercentageOrUnit(_ token: String, defaultScale: Double) -> Double? {
        if token.hasSuffix("%") {
            guard let value = Double(token.dropLast()), value.isFinite else { return nil }
            return value / 100.0
        }
        guard let value = Double(token), value.isFinite else { return nil }
        return value > 1.0 ? value / defaultScale : value
    }

    private static func parseAlpha(_ token: String) -> Double? {
        if token.hasSuffix("%") {
            guard let value = Double(token.dropLast()), value.isFinite else { return nil }
            return min(max(value / 100.0, 0), 1)
        }
        guard let value = Double(token), value.isFinite else { return nil }
        return min(max(value, 0), 1)
    }

    private static func parseHex(_ lower: String) -> CardColorSpec? {
        let hex = String(lower.dropFirst())
        guard !hex.isEmpty, hex.allSatisfy({ $0.isASCII && $0.isHexDigit }) else {
            return nil
        }
        guard hex.allSatisfy(\.isHexDigit) else { return nil }
        let expanded: String
        switch hex.count {
        case 3:
            expanded = hex.map { "\($0)\($0)" }.joined() + "ff"
        case 4:
            expanded = hex.map { "\($0)\($0)" }.joined()
        case 6:
            expanded = hex + "ff"
        case 8:
            expanded = hex
        default:
            return nil
        }
        guard let value = UInt64(expanded, radix: 16) else { return nil }
        let r = Double((value >> 24) & 0xff) / 255.0
        let g = Double((value >> 16) & 0xff) / 255.0
        let b = Double((value >> 8) & 0xff) / 255.0
        let a = Double(value & 0xff) / 255.0
        return CardColorSpec(red: r, green: g, blue: b, alpha: a)
    }

    private static func parseNamedColor(_ lower: String) -> CardColorSpec? {
        switch lower {
        case "red":    return CardColorSpec(red: 0.90, green: 0.28, blue: 0.26, alpha: 1)
        case "orange": return CardColorSpec(red: 0.95, green: 0.55, blue: 0.18, alpha: 1)
        case "yellow": return CardColorSpec(red: 0.92, green: 0.74, blue: 0.16, alpha: 1)
        case "green":  return CardColorSpec(red: 0.24, green: 0.72, blue: 0.36, alpha: 1)
        case "mint":   return CardColorSpec(red: 0.18, green: 0.76, blue: 0.64, alpha: 1)
        case "teal":   return CardColorSpec(red: 0.18, green: 0.66, blue: 0.76, alpha: 1)
        case "cyan":   return CardColorSpec(red: 0.20, green: 0.68, blue: 0.90, alpha: 1)
        case "blue":   return CardColorSpec(red: 0.22, green: 0.52, blue: 0.95, alpha: 1)
        case "indigo": return CardColorSpec(red: 0.36, green: 0.38, blue: 0.88, alpha: 1)
        case "purple": return CardColorSpec(red: 0.62, green: 0.36, blue: 0.88, alpha: 1)
        case "pink":   return CardColorSpec(red: 0.92, green: 0.32, blue: 0.56, alpha: 1)
        case "brown":  return CardColorSpec(red: 0.64, green: 0.46, blue: 0.32, alpha: 1)
        case "gray", "grey":
            return CardColorSpec(red: 0.55, green: 0.56, blue: 0.60, alpha: 1)
        default:
            return nil
        }
    }
}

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
                                openLinkInSplit(webURL.absoluteString, PanePlacement(disposition: disposition))
                            }
                        } else if let hoverCapabilities = hoverTarget?.capabilities,
                                  hoverCapabilities.supported.contains(.splitRight) || hoverCapabilities.supported.contains(.newTab) {
                            let dispositions: [OpenDisposition] = [.splitRight, .splitDown, .newTab, .newWindow].filter { hoverCapabilities.supported.contains($0) }
                            OpenDispositionContextMenuButtons(
                                dispositions: dispositions,
                                surface: .note,
                                capabilities: hoverCapabilities
                            ) { disposition in
                                openLinkInSplit(resolved.target, PanePlacement(disposition: disposition))
                            }
                        } else if !resolved.isExternal {
                            OpenDispositionContextMenuButtons(
                                dispositions: [.splitRight, .splitDown, .newTab, .newWindow],
                                surface: .note,
                                capabilities: .allPaneTargets()
                            ) { disposition in
                                openLinkInSplit(resolved.target, PanePlacement(disposition: disposition))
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
    let icon: PluginIcon?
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

// MARK: - Inline View Block Spec & Parser

/// Declarative specification for an embedded `` ```spiti-view `` fenced block inside a note.
/// Shares the single canonical `ViewDocument.BlockPayload` schema and `extends` inheritance logic.
typealias InlineViewBlockSpec = ViewDocument.BlockPayload

extension InlineViewBlockSpec {
    func resolve(
        hostPath: String,
        lookupView: (String) -> WorkspaceView?,
        resolveRelativePath: ((String, String) -> String?)? = nil
    ) -> InlineViewResolution {
        let resolvedID = "\(hostPath)#inline-view"
        switch ViewDocument.resolveBase(
            extendsPath: extendsPath,
            hostPath: hostPath,
            lookupView: lookupView,
            resolveRelativePath: resolveRelativePath
        ) {
        case .unresolvedBase(let missingPath):
            return .unresolvedBase(missingPath: missingPath)
        case .chainedExtensionNotAllowed(let basePath):
            return .chainedExtensionNotAllowed(basePath: basePath)
        case .found(let base):
            let resolvedLimit = self.limit.map(InlineViewBlockSpec.clampedLimit)
                ?? self.sort?.limit
                ?? base.sort.limit
                ?? InlineViewBlockSpec.defaultLimit
            var merged = ViewDocument.merge(
                base: base,
                override: self,
                id: resolvedID,
                showUnreadIndicator: false
            )
            merged.sort = merged.sort.withLimit(resolvedLimit)
            let hasOverrides = !(filter?.children.isEmpty ?? true)
                || (sort != nil && merged.sort != base.sort)
                || (viewAs != nil && merged.viewAs != base.viewAs)
                || (todoLayout != nil && merged.todoLayout != base.todoLayout)
                || (notesLayout != nil && merged.notesLayout != base.notesLayout)
                || (rowProperties != nil && merged.rowProperties != base.rowProperties)
                || (calendarLayout != nil && merged.calendarLayout != base.calendarLayout)
            return .resolved(
                view: merged,
                baseViewPath: base.id,
                hasInlineOverrides: hasOverrides
            )
        case .none:
            let resolvedPresentation = viewAs ?? (todoLayout != nil ? .todos : .notes)
            let defaultTitle = resolvedPresentation == .todos ? "Todos" : resolvedPresentation.label
            let resolvedLimit = self.limit.map(InlineViewBlockSpec.clampedLimit)
                ?? self.sort?.limit
                ?? InlineViewBlockSpec.defaultLimit
            let standalone = WorkspaceView(
                id: resolvedID,
                title: (title?.isEmpty == false ? title! : defaultTitle),
                icon: icon,
                extendsPath: nil,
                filter: filter ?? FilterGroup(id: "where"),
                sort: (sort ?? .defaultRecent).withLimit(resolvedLimit),
                viewAs: resolvedPresentation,
                notesLayout: notesLayout ?? .list,
                todoLayout: todoLayout ?? .nested,
                calendarLayout: calendarLayout ?? .month,
                kanbanConfig: kanbanConfig,
                showMatchingCount: true,
                showUnreadIndicator: false,
                rowProperties: rowProperties
            )
            return .resolved(
                view: standalone,
                baseViewPath: nil,
                hasInlineOverrides: true
            )
        }
    }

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
    @MainActor
    func prepare(in store: WorkspaceStore, hostPath: String, directory: CanonicalLogicalPath?) throws -> InlineViewResolution {
        let authored = resolve(in: store, hostPath: hostPath)
        guard case .resolved(let view, let basePath, let overrides) = authored else { return authored }
        let bound = try ViewEvaluator.prepare(view, directory: directory)
        return .resolved(
            view: bound,
            baseViewPath: basePath,
            hasInlineOverrides: overrides || bound.filter != view.filter
        )
    }

}

enum InlineViewResolution: Equatable {
    case resolved(view: WorkspaceView, baseViewPath: String?, hasInlineOverrides: Bool)
    case unresolvedBase(missingPath: String)
    case chainedExtensionNotAllowed(basePath: String)
}

enum InlineViewBlockParser {
    static func parse(_ code: String) -> InlineViewBlockSpec? {
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("{"), trimmed.hasSuffix("}"),
              let data = trimmed.data(using: .utf8),
              let spec = try? ViewDocument.decodeExecutionPayload(data),
              spec.hasMeaningfulConfiguration else {
            return nil
        }
        return spec
    }

    static func serialize(_ spec: InlineViewBlockSpec) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(spec),
              let json = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return json
    }
}
