import SpitiExtensionPoints
@testable import SpitiPlatform
@testable import SpitiMarkdown
@testable import SpitiDesignSystem
import SwiftUI
import UIKit
import XCTest
@testable import Spiti
@testable import SpitiCore

@MainActor
final class AccentColorTests: XCTestCase {
    private func rgba(_ color: UIColor, style: UIUserInterfaceStyle, contrast: UIAccessibilityContrast = .normal) -> (CGFloat, CGFloat, CGFloat, CGFloat) {
        let traits = UITraitCollection { mutable in
            mutable.userInterfaceStyle = style
            mutable.accessibilityContrast = contrast
        }
        let resolved = color.resolvedColor(with: traits)
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        resolved.getRed(&r, green: &g, blue: &b, alpha: &a)
        return (r, g, b, a)
    }

    private func relativeLuminance(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> CGFloat {
        func lin(_ c: CGFloat) -> CGFloat {
            c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * lin(r) + 0.7152 * lin(g) + 0.0722 * lin(b)
    }

    private func contrastRatio(_ c1: (CGFloat, CGFloat, CGFloat), _ c2: (CGFloat, CGFloat, CGFloat)) -> CGFloat {
        let l1 = relativeLuminance(c1.0, c1.1, c1.2)
        let l2 = relativeLuminance(c2.0, c2.1, c2.2)
        return (max(l1, l2) + 0.05) / (min(l1, l2) + 0.05)
    }

    func testGlobalAccentColorRemainsNeutralMonochromeAcrossAllAppearances() throws {
        let accent = try XCTUnwrap(UIColor(named: "AccentColor"), "AccentColor asset must exist")
        for style: UIUserInterfaceStyle in [.light, .dark] {
            for contrast: UIAccessibilityContrast in [.normal, .high] {
                let (r, g, b, _) = rgba(accent, style: style, contrast: contrast)
                let spread = max(r, g, b) - min(r, g, b)
                XCTAssertLessThanOrEqual(
                    spread,
                    0.05,
                    "Global AccentColor must stay neutral monochrome (style=\(style.rawValue), contrast=\(contrast.rawValue), rgb=\((r, g, b)))"
                )
            }
        }
    }

    func testSpitiAccentMeetsWCAGAAWithWhiteTextAndIncreasesUnderHighContrast() {
        let white: (CGFloat, CGFloat, CGFloat) = (1, 1, 1)

        let lightNormal = rgba(.spitiAccent, style: .light, contrast: .normal)
        let lightHigh = rgba(.spitiAccent, style: .light, contrast: .high)
        let darkNormal = rgba(.spitiAccent, style: .dark, contrast: .normal)
        let darkHigh = rgba(.spitiAccent, style: .dark, contrast: .high)

        let rLN = contrastRatio(white, (lightNormal.0, lightNormal.1, lightNormal.2))
        let rLH = contrastRatio(white, (lightHigh.0, lightHigh.1, lightHigh.2))
        let rDN = contrastRatio(white, (darkNormal.0, darkNormal.1, darkNormal.2))
        let rDH = contrastRatio(white, (darkHigh.0, darkHigh.1, darkHigh.2))

        XCTAssertGreaterThanOrEqual(rLN, 4.5, "Light normal spitiAccent white-on-fill contrast \(rLN) < 4.5")
        XCTAssertGreaterThanOrEqual(rLH, 4.5, "Light high-contrast spitiAccent white-on-fill contrast \(rLH) < 4.5")
        XCTAssertGreaterThanOrEqual(rDN, 4.5, "Dark normal spitiAccent white-on-fill contrast \(rDN) < 4.5")
        XCTAssertGreaterThanOrEqual(rDH, 4.5, "Dark high-contrast spitiAccent white-on-fill contrast \(rDH) < 4.5")

        XCTAssertGreaterThan(rLH, rLN, "Light high-contrast spitiAccent must increase white-on-fill contrast")
        XCTAssertGreaterThan(rDH, rDN, "Dark high-contrast spitiAccent must increase white-on-fill contrast")

        // Also verify HighContrastTint.linkText on 14% light capsule meets WCAG AA (>= 4.5:1)
        let capBg: (CGFloat, CGFloat, CGFloat) = (
            lightNormal.0 * 0.14 + 0.86,
            lightNormal.1 * 0.14 + 0.86,
            lightNormal.2 * 0.14 + 0.86
        )
        let capRatio = contrastRatio((lightNormal.0, lightNormal.1, lightNormal.2), capBg)
        XCTAssertGreaterThanOrEqual(capRatio, 4.5, "Light linkText on 14% capsule contrast \(capRatio) < 4.5")

        // Verify ExtensionTheme.primaryActionUIColor shares the exact same adaptive values
        for style: UIUserInterfaceStyle in [.light, .dark] {
            for contrast: UIAccessibilityContrast in [.normal, .high] {
                let appRGB = rgba(.spitiAccent, style: style, contrast: contrast)
                let pluginRGB = rgba(ExtensionTheme.primaryActionUIColor, style: style, contrast: contrast)
                XCTAssertEqual(pluginRGB.0, appRGB.0, accuracy: 0.001)
                XCTAssertEqual(pluginRGB.1, appRGB.1, accuracy: 0.001)
                XCTAssertEqual(pluginRGB.2, appRGB.2, accuracy: 0.001)
            }
        }
    }

    func testProseLinksUseSpitiAccentNotSystemBlue() throws {
        let styled = MarkdownProseStyler.style(
            markdown: "Visit [[Home]] and [Site](https://example.com) #tag",
            accentColor: .spitiAccent
        )
        let firstLink = try XCTUnwrap(styled.links.first, "Expected at least one styled link")
        let foundLinkColor = try XCTUnwrap(
            styled.attributedText.attribute(.foregroundColor, at: firstLink.range.location, effectiveRange: nil) as? UIColor,
            "Expected link foreground color attribute"
        )
        let linkRGB = rgba(foundLinkColor, style: .light, contrast: .normal)
        let spitiRGB = rgba(.spitiAccent, style: .light, contrast: .normal)
        let blueRGB = rgba(.systemBlue, style: .light, contrast: .normal)

        XCTAssertEqual(linkRGB.0, spitiRGB.0, accuracy: 0.02)
        XCTAssertEqual(linkRGB.1, spitiRGB.1, accuracy: 0.02)
        XCTAssertEqual(linkRGB.2, spitiRGB.2, accuracy: 0.02)
        XCTAssertGreaterThan(abs(linkRGB.2 - blueRGB.2), 0.3, "Prose links must not resolve to systemBlue")
    }
}
