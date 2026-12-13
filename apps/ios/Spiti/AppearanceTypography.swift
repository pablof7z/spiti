import SwiftUI
import UIKit

enum AppearanceTypography {
    static func installedFontFamilies() -> [String] {
        UIFont.familyNames.sorted { lhs, rhs in
            lhs.localizedCaseInsensitiveCompare(rhs) == .orderedAscending
        }
    }

    static func isFamilyAvailable(_ familyName: String) -> Bool {
        !UIFont.fontNames(forFamilyName: familyName).isEmpty
    }

    /// Resolves a Dynamic Type-scaled `UIFont` for the requested `FontSetting` and text style.
    static func uiFont(
        for setting: FontSetting,
        textStyle: UIFont.TextStyle = .body,
        weight: UIFont.Weight = .regular,
        italic: Bool = false
    ) -> UIFont {
        let baseSize = UIFont.preferredFont(forTextStyle: textStyle).pointSize
        return uiFont(for: setting, pointSize: baseSize, weight: weight, italic: italic)
    }

    /// Resolves a `UIFont` at an explicit point size (e.g. headings derived from Dynamic Type body size).
    static func uiFont(
        for setting: FontSetting,
        pointSize: CGFloat,
        weight: UIFont.Weight = .regular,
        italic: Bool = false
    ) -> UIFont {
        let base: UIFont
        switch setting {
        case .default:
            base = systemFont(design: .default, pointSize: pointSize, weight: weight)
        case .serif:
            base = systemFont(design: .serif, pointSize: pointSize, weight: weight)
        case .mono:
            base = systemFont(design: .monospaced, pointSize: pointSize, weight: weight)
        case .custom(let familyName):
            if let custom = customFont(familyName: familyName, pointSize: pointSize, weight: weight) {
                base = custom
            } else {
                // Graceful cross-device fallback (e.g., Mac-only font synced to iPhone).
                let lower = familyName.lowercased()
                let fallbackDesign: UIFontDescriptor.SystemDesign =
                    (lower.contains("mono") || lower.contains("code") || lower.contains("courier"))
                    ? .monospaced
                    : .default
                base = systemFont(design: fallbackDesign, pointSize: pointSize, weight: weight)
            }
        }
        return applyTraits(to: base, bold: weight >= .semibold, italic: italic)
    }

    /// Applies bold and italic traits sequentially so fonts without an italic face
    /// (such as `PT Mono` on macOS) preserve their bold face on `***bold italic***`.
    static func applyTraits(to base: UIFont, bold: Bool, italic: Bool) -> UIFont {
        var current = base
        if bold,
           let desc = current.fontDescriptor.withSymbolicTraits(
               current.fontDescriptor.symbolicTraits.union(.traitBold)
           )
        {
            current = UIFont(descriptor: desc, size: current.pointSize)
        }
        if italic,
           let desc = current.fontDescriptor.withSymbolicTraits(
               current.fontDescriptor.symbolicTraits.union(.traitItalic)
           )
        {
            current = UIFont(descriptor: desc, size: current.pointSize)
        }
        return current
    }

    /// Resolves a SwiftUI `Font` matching the `FontSetting` (for titles and previews).
    static func swiftUIFont(
        for setting: FontSetting,
        textStyle: UIFont.TextStyle = .body,
        weight: UIFont.Weight = .regular
    ) -> Font {
        Font(uiFont(for: setting, textStyle: textStyle, weight: weight))
    }

    private static func systemFont(
        design: UIFontDescriptor.SystemDesign,
        pointSize: CGFloat,
        weight: UIFont.Weight
    ) -> UIFont {
        let base = UIFont.systemFont(ofSize: pointSize, weight: weight)
        guard design != .default,
              let descriptor = base.fontDescriptor.withDesign(design)
        else {
            return base
        }
        return UIFont(descriptor: descriptor, size: pointSize)
    }

    private static func customFont(
        familyName: String,
        pointSize: CGFloat,
        weight: UIFont.Weight
    ) -> UIFont? {
        guard isFamilyAvailable(familyName) else { return nil }
        var descriptor = UIFontDescriptor(fontAttributes: [.family: familyName])
        if weight != .regular {
            let weighted = descriptor.addingAttributes([
                .traits: [UIFontDescriptor.TraitKey.weight: weight]
            ])
            descriptor = weighted
        }
        let font = UIFont(descriptor: descriptor, size: pointSize)
        if weight >= .semibold,
           !font.fontDescriptor.symbolicTraits.contains(.traitBold),
           let boldDesc = font.fontDescriptor.withSymbolicTraits(.traitBold)
        {
            return UIFont(descriptor: boldDesc, size: pointSize)
        }
        return font
    }
}
