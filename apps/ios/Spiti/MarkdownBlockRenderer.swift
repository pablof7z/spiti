import SwiftUI
import UIKit

/// Context passed to registered fenced-code-block renderers (e.g. `MarkdownCardsGridView`).
struct MarkdownBlockRenderContext {
    let appearance: AppearanceSettings
    let accentColor: Color
    let resolveLinkedEntry: (String) -> WorkspaceEntrySummary?
    let resolveEntryIconImage: (WorkspaceEntrySummary) -> UIImage?
    let onOpenLink: (String) -> Void
}

/// Registry mapping fenced code block language tags to declarative rendered payloads.
enum MarkdownBlockRendererRegistry {
    enum ResolvedBlock: Equatable {
        case cards(CardsBlockSpec)
        case inlineView(InlineViewBlockSpec)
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
                Button {
                    context.onOpenLink(resolved.target)
                } label: {
                    MarkdownLinkCard(card: resolved, appearance: context.appearance, colorScheme: colorScheme)
                }
                .buttonStyle(.plain)
                #if targetEnvironment(macCatalyst)
                .contextMenu {
                    if let openLinkInSplit {
                        if let webURL = WorkspacePath.webURL(from: resolved.target) {
                            Button("Open in Split Right", systemImage: "rectangle.split.2x1") {
                                openLinkInSplit(webURL.absoluteString, .split(.right))
                            }
                            Button("Open in Split Below", systemImage: "rectangle.split.1x2") {
                                openLinkInSplit(webURL.absoluteString, .split(.down))
                            }
                            Button("Open in New Tab", systemImage: "plus.rectangle.on.rectangle") {
                                openLinkInSplit(webURL.absoluteString, .newTab)
                            }
                            Button("Open in New Window", systemImage: "macwindow.badge.plus") {
                                openLinkInSplit(webURL.absoluteString, .newWindow)
                            }
                            Button("Open in Default Browser", systemImage: "safari") {
                                openLinkInSplit(webURL.absoluteString, .externalApp)
                            }
                        } else if !resolved.isExternal {
                            Button("Open in Split Right", systemImage: "rectangle.split.2x1") {
                                openLinkInSplit(resolved.target, .split(.right))
                            }
                            Button("Open in Split Below", systemImage: "rectangle.split.1x2") {
                                openLinkInSplit(resolved.target, .split(.down))
                            }
                            Button("Open in New Tab", systemImage: "plus.rectangle.on.rectangle") {
                                openLinkInSplit(resolved.target, .newTab)
                            }
                            Button("Open in New Window", systemImage: "macwindow.badge.plus") {
                                openLinkInSplit(resolved.target, .newWindow)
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
        let entry = context.resolveLinkedEntry(item.target)
        let title: String
        if item.usesWikilink {
            title = item.alias ?? entry?.title ?? WorkspacePath.displayName(for: item.target)
        } else {
            title = item.label.isEmpty
                ? (entry?.title ?? WorkspacePath.displayName(for: item.target))
                : item.label
        }

        let descriptions = SegmentedProseTextView.bulletLinkDescriptions(for: entry)
        let subtitle = item.explicitSubtitle ?? descriptions.short ?? descriptions.long

        let iconImage = entry.flatMap(context.resolveEntryIconImage)
        let emojiIcon: String? = {
            guard iconImage == nil,
                  let icon = entry?.icon,
                  !icon.isEmpty,
                  WorkspacePath.attachmentKind(for: icon) != .image else {
                return nil
            }
            return icon
        }()

        let isExternal = WorkspacePath.isExternalURL(item.target)

        return ResolvedMarkdownCard(
            target: item.target,
            title: title,
            subtitle: subtitle,
            emojiIcon: emojiIcon,
            iconImage: iconImage,
            isExternal: isExternal,
            accentColor: spec.color(at: index)
        )
    }
}

private struct ResolvedMarkdownCard {
    let target: String
    let title: String
    let subtitle: String?
    let emojiIcon: String?
    let iconImage: UIImage?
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
                if let iconImage = card.iconImage {
                    Image(uiImage: iconImage)
                        .resizable()
                        .scaledToFill()
                        .frame(width: 22, height: 22)
                        .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                        .accessibilityHidden(true)
                } else if let emojiIcon = card.emojiIcon {
                    Text(emojiIcon)
                        .font(.body)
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
    }
}

// MARK: - Inline Saved View Block Spec & Parser

/// Declarative specification for an embedded `` ```spiti-view `` fenced block inside a note.
/// Shares the canonical `spiti-view` JSON schema with `ViewDocument` and adds optional
/// inline presentation fields (`title`, `icon`, `limit`).
struct InlineViewBlockSpec: Codable, Equatable, Sendable {
    static let defaultLimit = 10
    static let minLimit = 1
    static let maxLimit = 100

    var title: String?
    var icon: String?
    var extendsPath: String?
    var filter: FilterGroup?
    var archived: ArchiveFilterMode?
    var sort: ViewSort?
    var viewAs: ViewPresentation?
    var notesLayout: NotesViewLayout?
    var todoLayout: TodoViewLayout?
    var calendarLayout: CalendarViewLayout?
    var kanbanConfig: KanbanBoardConfig?
    var limit: Int?

    init(
        title: String? = nil,
        icon: String? = nil,
        extendsPath: String? = nil,
        filter: FilterGroup? = nil,
        archived: ArchiveFilterMode? = nil,
        sort: ViewSort? = nil,
        viewAs: ViewPresentation? = nil,
        notesLayout: NotesViewLayout? = nil,
        todoLayout: TodoViewLayout? = nil,
        calendarLayout: CalendarViewLayout? = nil,
        kanbanConfig: KanbanBoardConfig? = nil,
        limit: Int? = nil
    ) {
        self.title = title
        self.icon = icon
        self.extendsPath = extendsPath
        self.filter = filter
        self.archived = archived
        self.sort = sort
        self.viewAs = viewAs
        self.notesLayout = notesLayout
        self.todoLayout = todoLayout
        self.calendarLayout = calendarLayout
        self.kanbanConfig = kanbanConfig
        self.limit = limit
    }

    private enum CodingKeys: String, CodingKey {
        case title, icon
        case extendsPath = "extends"
        case filter = "where"
        case archived
        case sort, viewAs, notesLayout, todoLayout, calendarLayout, kanbanConfig
        case limit
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let rawTitle = try c.decodeIfPresent(String.self, forKey: .title)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        title = (rawTitle?.isEmpty == false) ? rawTitle : nil
        let rawIcon = try c.decodeIfPresent(String.self, forKey: .icon)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        icon = (rawIcon?.isEmpty == false) ? rawIcon : nil
        let rawExtends = try c.decodeIfPresent(String.self, forKey: .extendsPath)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        extendsPath = (rawExtends?.isEmpty == false) ? rawExtends : nil
        if c.contains(.filter) {
            switch try c.decode(FilterNode.self, forKey: .filter) {
            case .group(let group):
                filter = group
            case .rule(let rule):
                filter = FilterGroup(id: "where", children: [.rule(rule)])
            }
        } else {
            filter = nil
        }
        archived = try c.decodeIfPresent(ArchiveFilterMode.self, forKey: .archived)
        sort = try c.decodeIfPresent(ViewSort.self, forKey: .sort)
        viewAs = try c.decodeIfPresent(ViewPresentation.self, forKey: .viewAs)
        notesLayout = try c.decodeIfPresent(NotesViewLayout.self, forKey: .notesLayout)
        todoLayout = try c.decodeIfPresent(TodoViewLayout.self, forKey: .todoLayout)
        calendarLayout = try c.decodeIfPresent(CalendarViewLayout.self, forKey: .calendarLayout)
        kanbanConfig = try c.decodeIfPresent(KanbanBoardConfig.self, forKey: .kanbanConfig)
        limit = try c.decodeIfPresent(Int.self, forKey: .limit)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        if let title = title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
            try c.encode(title, forKey: .title)
        }
        if let icon = icon?.trimmingCharacters(in: .whitespacesAndNewlines), !icon.isEmpty {
            try c.encode(icon, forKey: .icon)
        }
        if let extendsPath = extendsPath?.trimmingCharacters(in: .whitespacesAndNewlines), !extendsPath.isEmpty {
            try c.encode(extendsPath, forKey: .extendsPath)
        }
        if let filter, !filter.children.isEmpty {
            try c.encode(filter, forKey: .filter)
        }
        try c.encodeIfPresent(archived, forKey: .archived)
        try c.encodeIfPresent(sort, forKey: .sort)
        try c.encodeIfPresent(viewAs, forKey: .viewAs)
        try c.encodeIfPresent(notesLayout, forKey: .notesLayout)
        try c.encodeIfPresent(todoLayout, forKey: .todoLayout)
        try c.encodeIfPresent(calendarLayout, forKey: .calendarLayout)
        try c.encodeIfPresent(kanbanConfig, forKey: .kanbanConfig)
        if let limit {
            try c.encode(Self.clampedLimit(limit), forKey: .limit)
        }
    }

    static func clampedLimit(_ raw: Int) -> Int {
        min(max(raw, minLimit), maxLimit)
    }

    var effectiveLimit: Int {
        Self.clampedLimit(limit ?? Self.defaultLimit)
    }

    var hasMeaningfulConfiguration: Bool {
        extendsPath != nil
            || viewAs != nil
            || (filter != nil && !(filter?.children.isEmpty ?? true))
            || todoLayout != nil
            || notesLayout != nil
            || calendarLayout != nil
            || kanbanConfig != nil
            || sort != nil
            || archived != nil
            || title != nil
    }

    func resolve(
        hostPath: String,
        lookupView: (String) -> WorkspaceView?,
        resolveRelativePath: ((String, String) -> String?)? = nil
    ) -> InlineViewResolution {
        let resolvedID = "\(hostPath)#inline-view"
        if let rawExtends = extendsPath?.trimmingCharacters(in: .whitespacesAndNewlines),
           !rawExtends.isEmpty {
            let normalizedExtends = WorkspacePath.normalize(rawExtends) ?? rawExtends
            let base: WorkspaceView?
            let resolvedBasePath: String
            if let direct = lookupView(rawExtends) ?? (normalizedExtends != rawExtends ? lookupView(normalizedExtends) : nil) {
                base = direct
                resolvedBasePath = direct.id
            } else if let rel = resolveRelativePath?(rawExtends, hostPath),
                      let relativeBase = lookupView(rel) {
                base = relativeBase
                resolvedBasePath = relativeBase.id
            } else {
                base = nil
                resolvedBasePath = normalizedExtends
            }

            guard let base else {
                return .unresolvedBase(missingPath: resolvedBasePath)
            }
            if let chained = base.extendsPath?.trimmingCharacters(in: .whitespacesAndNewlines),
               !chained.isEmpty {
                return .chainedExtensionNotAllowed(basePath: resolvedBasePath)
            }

            let inlineFilter = filter ?? FilterGroup(id: "where")
            let mergedFilter = ViewDocument.conjoin(base.filter, inlineFilter)
            let mergedArchived = archived ?? base.archived
            let mergedSort = sort ?? base.sort
            let mergedViewAs = viewAs ?? base.viewAs
            let mergedTodoLayout = todoLayout ?? base.todoLayout
            let mergedNotesLayout = notesLayout ?? base.notesLayout
            let mergedCalendarLayout = calendarLayout ?? base.calendarLayout
            let mergedKanban = kanbanConfig ?? base.kanbanConfig

            let hasOverrides = !inlineFilter.children.isEmpty
                || (archived != nil && mergedArchived != base.archived)
                || (sort != nil && mergedSort != base.sort)
                || (viewAs != nil && mergedViewAs != base.viewAs)
                || (todoLayout != nil && mergedTodoLayout != base.todoLayout)
                || (notesLayout != nil && mergedNotesLayout != base.notesLayout)
                || (calendarLayout != nil && mergedCalendarLayout != base.calendarLayout)

            let merged = WorkspaceView(
                id: resolvedID,
                title: (title?.isEmpty == false ? title! : base.title),
                icon: icon ?? base.icon,
                extendsPath: resolvedBasePath,
                filter: mergedFilter,
                archived: mergedArchived,
                sort: mergedSort,
                viewAs: mergedViewAs,
                notesLayout: mergedNotesLayout,
                todoLayout: mergedTodoLayout,
                calendarLayout: mergedCalendarLayout,
                kanbanConfig: mergedKanban,
                showMatchingCount: base.showMatchingCount,
                showUnreadIndicator: false
            )
            return .resolved(
                view: merged,
                baseViewPath: resolvedBasePath,
                limit: effectiveLimit,
                hasInlineOverrides: hasOverrides
            )
        }

        let resolvedPresentation = viewAs ?? (todoLayout != nil ? .todos : .notes)
        let defaultTitle = resolvedPresentation == .todos ? "Todos" : resolvedPresentation.label
        let standalone = WorkspaceView(
            id: resolvedID,
            title: (title?.isEmpty == false ? title! : defaultTitle),
            icon: icon,
            extendsPath: nil,
            filter: filter ?? FilterGroup(id: "where"),
            archived: archived ?? .exclude,
            sort: sort ?? .defaultRecent,
            viewAs: resolvedPresentation,
            notesLayout: notesLayout ?? .list,
            todoLayout: todoLayout ?? .nested,
            calendarLayout: calendarLayout ?? .month,
            kanbanConfig: kanbanConfig,
            showMatchingCount: true,
            showUnreadIndicator: false
        )
        return .resolved(
            view: standalone,
            baseViewPath: nil,
            limit: effectiveLimit,
            hasInlineOverrides: true
        )
    }

    @MainActor
    func resolve(in store: WorkspaceStore, hostPath: String) -> InlineViewResolution {
        resolve(
            hostPath: hostPath,
            lookupView: { store.view(at: $0) },
            resolveRelativePath: { rawTarget, fromPath in
                store.index.pathCatalog.resolveNoteLink(rawTarget, from: fromPath)
            }
        )
    }
}

enum InlineViewResolution: Equatable {
    case resolved(view: WorkspaceView, baseViewPath: String?, limit: Int, hasInlineOverrides: Bool)
    case unresolvedBase(missingPath: String)
    case chainedExtensionNotAllowed(basePath: String)
}

enum InlineViewBlockParser {
    static func parse(_ code: String) -> InlineViewBlockSpec? {
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("{"), trimmed.hasSuffix("}"),
              let data = trimmed.data(using: .utf8),
              let spec = try? JSONDecoder().decode(InlineViewBlockSpec.self, from: data),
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
