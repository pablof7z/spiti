import SwiftUI
import UIKit
import SpitiCore

/// Deterministic 18-slot hashtag palette matching Opensidian's `colored-hashtags` plugin
/// so identical hashtags share the same WCAG AA (>= 4.5:1) color across both apps.
public enum HashtagColor {
    public static let paletteSize = 18

    private struct SlotSpec {
        let hue: Double
        let lightSat: Double
        let lightLum: Double
        let darkSat: Double
        let darkLum: Double
        let solidSat: Double
        let solidLum: Double
    }

    // Exact HSL palette from plugins-opensidian/colored-hashtags/styles.css.
    private static let palette: [SlotSpec] = [
        SlotSpec(hue: 350, lightSat: 74, lightLum: 38, darkSat: 78, darkLum: 76, solidSat: 68, solidLum: 42),
        SlotSpec(hue:  10, lightSat: 74, lightLum: 36, darkSat: 78, darkLum: 74, solidSat: 68, solidLum: 41),
        SlotSpec(hue:  24, lightSat: 74, lightLum: 34, darkSat: 78, darkLum: 72, solidSat: 68, solidLum: 38),
        SlotSpec(hue:  36, lightSat: 74, lightLum: 31, darkSat: 78, darkLum: 70, solidSat: 68, solidLum: 35),
        SlotSpec(hue:  48, lightSat: 74, lightLum: 28, darkSat: 78, darkLum: 68, solidSat: 68, solidLum: 32),
        SlotSpec(hue:  78, lightSat: 74, lightLum: 25, darkSat: 78, darkLum: 68, solidSat: 68, solidLum: 29),
        SlotSpec(hue: 122, lightSat: 74, lightLum: 26, darkSat: 78, darkLum: 69, solidSat: 68, solidLum: 30),
        SlotSpec(hue: 150, lightSat: 74, lightLum: 27, darkSat: 78, darkLum: 68, solidSat: 68, solidLum: 30),
        SlotSpec(hue: 172, lightSat: 74, lightLum: 25, darkSat: 78, darkLum: 68, solidSat: 68, solidLum: 29),
        SlotSpec(hue: 192, lightSat: 74, lightLum: 28, darkSat: 78, darkLum: 70, solidSat: 68, solidLum: 32),
        SlotSpec(hue: 208, lightSat: 74, lightLum: 32, darkSat: 78, darkLum: 72, solidSat: 68, solidLum: 36),
        SlotSpec(hue: 224, lightSat: 74, lightLum: 38, darkSat: 78, darkLum: 75, solidSat: 68, solidLum: 44),
        SlotSpec(hue: 244, lightSat: 74, lightLum: 42, darkSat: 78, darkLum: 78, solidSat: 68, solidLum: 48),
        SlotSpec(hue: 264, lightSat: 74, lightLum: 42, darkSat: 78, darkLum: 78, solidSat: 68, solidLum: 47),
        SlotSpec(hue: 284, lightSat: 74, lightLum: 39, darkSat: 78, darkLum: 76, solidSat: 68, solidLum: 44),
        SlotSpec(hue: 308, lightSat: 74, lightLum: 36, darkSat: 78, darkLum: 75, solidSat: 68, solidLum: 41),
        SlotSpec(hue: 330, lightSat: 74, lightLum: 38, darkSat: 78, darkLum: 76, solidSat: 68, solidLum: 42),
        SlotSpec(hue: 214, lightSat: 28, lightLum: 33, darkSat: 32, darkLum: 74, solidSat: 28, solidLum: 38),
    ]

    private static let foregroundColors: [UIColor] = palette.map { spec in
        let light = hslToUIColor(h: spec.hue, s: spec.lightSat, l: spec.lightLum)
        let dark = hslToUIColor(h: spec.hue, s: spec.darkSat, l: spec.darkLum)
        return UIColor { traits in
            traits.userInterfaceStyle == .dark ? dark : light
        }
    }

    private static let solidUIColors: [UIColor] = palette.map { spec in
        hslToUIColor(h: spec.hue, s: spec.solidSat, l: spec.solidLum)
    }

    public static func normalize(_ raw: String) -> String {
        var tag = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if tag.hasPrefix("#") {
            tag.removeFirst()
        }
        tag = tag.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !tag.isEmpty else { return "" }
        return tag
    }

    public static func hash(_ normalized: String) -> UInt32 {
        var h: UInt32 = 0x811c9dc5
        for unit in normalized.utf16 {
            h ^= UInt32(unit)
            h &*= 0x01000193
        }
        h ^= h >> 16
        h &*= 0x85ebca6b
        h ^= h >> 13
        h &*= 0xc2b2ae35
        h ^= h >> 16
        return h
    }

    public static func slot(for rawTag: String) -> Int {
        let normalized = normalize(rawTag)
        guard !normalized.isEmpty else { return 0 }
        return Int(hash(normalized) % UInt32(paletteSize))
    }

    public static func foreground(forSlot slot: Int) -> UIColor {
        let clamped = ((slot % paletteSize) + paletteSize) % paletteSize
        return foregroundColors[clamped]
    }

    public static func solidUIColor(forSlot slot: Int) -> UIColor {
        let clamped = ((slot % paletteSize) + paletteSize) % paletteSize
        return solidUIColors[clamped]
    }

    public static func foreground(for tag: String) -> UIColor {
        foreground(forSlot: slot(for: tag))
    }

    public static func color(for tag: String) -> Color {
        Color(foreground(for: tag))
    }

    public static func solidColor(for tag: String) -> Color {
        Color(solidUIColor(forSlot: slot(for: tag)))
    }

    public static func attributedList(_ tags: [String]) -> AttributedString {
        var result = AttributedString()
        for (index, tag) in tags.enumerated() {
            if index > 0 {
                result.append(AttributedString(" "))
            }
            let display = tag.hasPrefix("#") ? tag : "#\(tag)"
            var segment = AttributedString(display)
            segment.foregroundColor = color(for: tag)
            result.append(segment)
        }
        return result
    }

    /// Converts CSS HSL (h in 0..<360, s/l in 0...100) to sRGB UIColor.
    private static func hslToUIColor(h: Double, s: Double, l: Double) -> UIColor {
        let sat = s / 100.0
        let lum = l / 100.0
        let c = (1.0 - abs(2.0 * lum - 1.0)) * sat
        let hp = h.truncatingRemainder(dividingBy: 360.0) / 60.0
        let x = c * (1.0 - abs(hp.truncatingRemainder(dividingBy: 2.0) - 1.0))
        let (r1, g1, b1): (Double, Double, Double)
        switch hp {
        case ..<1: (r1, g1, b1) = (c, x, 0)
        case ..<2: (r1, g1, b1) = (x, c, 0)
        case ..<3: (r1, g1, b1) = (0, c, x)
        case ..<4: (r1, g1, b1) = (0, x, c)
        case ..<5: (r1, g1, b1) = (x, 0, c)
        default:   (r1, g1, b1) = (c, 0, x)
        }
        let m = lum - c / 2.0
        return UIColor(red: r1 + m, green: g1 + m, blue: b1 + m, alpha: 1.0)
    }
}
