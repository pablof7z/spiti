import SwiftUI
import UIKit

public struct CardColorSpec: Equatable {
    public let red: Double
    public let green: Double
    public let blue: Double
    public let alpha: Double
    public var rawText: String = ""

    public static func == (lhs: CardColorSpec, rhs: CardColorSpec) -> Bool {
        lhs.red == rhs.red && lhs.green == rhs.green && lhs.blue == rhs.blue && lhs.alpha == rhs.alpha
    }

    public var swiftUIColor: Color {
        Color(red: red, green: green, blue: blue, opacity: alpha)
    }

    public var uiColor: UIColor {
        UIColor(red: red, green: green, blue: blue, alpha: alpha)
    }

    /// High-contrast foreground text color (white or black) chosen via WCAG relative luminance.
    /// Semi-transparent colors composite against the light/dark surface background dynamically.
    public var contrastingTextUIColor: UIColor {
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
    public static func parse(_ raw: String) -> CardColorSpec? {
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
    public static func parseInlineCodeColor(_ raw: String) -> CardColorSpec? {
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

    public init(
        red: Double,
        green: Double,
        blue: Double,
        alpha: Double,
        rawText: String = ""
    ) {
        self.red = red
        self.green = green
        self.blue = blue
        self.alpha = alpha
        self.rawText = rawText
    }
}
