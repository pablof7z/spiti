import SwiftUI
import UIKit
import SpitiCore

public enum AppearanceTypography {
    public static func installedFontFamilies() -> [String] {
        UIFont.familyNames.sorted { lhs, rhs in
            lhs.localizedCaseInsensitiveCompare(rhs) == .orderedAscending
        }
    }

    public static func isFamilyAvailable(_ familyName: String) -> Bool {
        !UIFont.fontNames(forFamilyName: familyName).isEmpty
    }

    public static func scaledPointSize(
        for textStyle: UIFont.TextStyle,
        fontSize: FontSizeSetting = .default
    ) -> CGFloat {
        let base = UIFont.preferredFont(forTextStyle: textStyle).pointSize
        guard fontSize != .default else { return base }
        return (base * fontSize.scaleFactor * 2).rounded() / 2
    }

    /// Resolves a Dynamic Type-scaled `UIFont` for the requested `FontSetting`, text style, and `FontSizeSetting`.
    public static func uiFont(
        for setting: FontSetting,
        textStyle: UIFont.TextStyle = .body,
        weight: UIFont.Weight = .regular,
        italic: Bool = false,
        fontSize: FontSizeSetting = .default
    ) -> UIFont {
        let baseSize = scaledPointSize(for: textStyle, fontSize: fontSize)
        return uiFont(for: setting, pointSize: baseSize, weight: weight, italic: italic)
    }

    /// Resolves a heading `UIFont` using the resolved heading font family and font size scale.
    public static func headingUIFont(
        for appearance: AppearanceSettings,
        level: Int
    ) -> UIFont {
        let bodySize = scaledPointSize(for: .body, fontSize: appearance.fontSize)
        let scale = appearance.fontSize.scaleFactor
        let headingFont = appearance.effectiveHeadingFont
        switch level {
        case 1: return uiFont(for: headingFont, pointSize: bodySize + (9 * scale).rounded(), weight: .bold)
        case 2: return uiFont(for: headingFont, pointSize: bodySize + (4 * scale).rounded(), weight: .bold)
        case 3: return uiFont(for: headingFont, pointSize: bodySize + (2 * scale).rounded(), weight: .semibold)
        case 4: return uiFont(for: headingFont, pointSize: bodySize + (1 * scale).rounded(), weight: .semibold)
        default: return uiFont(for: headingFont, pointSize: bodySize, weight: .semibold)
        }
    }

    /// Resolves a `UIFont` at an explicit point size (e.g. headings derived from Dynamic Type body size).
    public static func uiFont(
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
    public static func applyTraits(to base: UIFont, bold: Bool, italic: Bool) -> UIFont {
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

    /// Resolves a SwiftUI `Font` matching the `FontSetting` and `FontSizeSetting` (for titles and previews).
    public static func swiftUIFont(
        for setting: FontSetting,
        textStyle: UIFont.TextStyle = .body,
        weight: UIFont.Weight = .regular,
        fontSize: FontSizeSetting = .default
    ) -> Font {
        Font(uiFont(for: setting, textStyle: textStyle, weight: weight, fontSize: fontSize))
    }

    /// Resolves the document title SwiftUI `Font` using the heading font and font size scale.
    public static func titleSwiftUIFont(for appearance: AppearanceSettings) -> Font {
        swiftUIFont(
            for: appearance.effectiveHeadingFont,
            textStyle: .largeTitle,
            weight: .bold,
            fontSize: appearance.fontSize
        )
    }

    /// Resolves a monospaced SwiftUI `Font` scaled by `FontSizeSetting` (for code blocks and raw HTML).
    public static func monospacedSwiftUIFont(
        textStyle: UIFont.TextStyle = .callout,
        fontSize: FontSizeSetting = .default
    ) -> Font {
        let size = scaledPointSize(for: textStyle, fontSize: fontSize)
        return Font(UIFont.monospacedSystemFont(ofSize: size, weight: .regular))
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
