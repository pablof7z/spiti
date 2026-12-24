import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// Shared visual constants exposed by Spiti+ to compiled UI plugins.
public enum SpitiPluginTheme {
    #if canImport(UIKit)
    /// Single source of truth for Spiti+'s Hearth Terracotta brand accent, harmonized with
    /// the Twin Hearth app icon and tuned for >= 4.5:1 WCAG AA contrast with white foreground
    /// text across Light, Dark, and High Contrast appearances.
    /// Reserve for deliberate primary actions (e.g. Save, Retry, prominent CTAs) and prose links —
    /// never for passive chrome, icons, labels, dropdowns, switches, or toolbar filter buttons.
    /// Global `AccentColor` stays neutral monochrome so native UIKit/SwiftUI controls never leak color.
    public static var primaryActionUIColor: UIColor {
        UIColor { traits in
            let highContrast = traits.accessibilityContrast == .high
            switch (traits.userInterfaceStyle == .dark, highContrast) {
            case (false, false):
                return UIColor(red: 0.659, green: 0.286, blue: 0.114, alpha: 1.0) // #A8491D (5.78:1 white-on-fill)
            case (false, true):
                return UIColor(red: 0.549, green: 0.231, blue: 0.078, alpha: 1.0) // #8C3B14 (7.63:1 white-on-fill)
            case (true, false):
                return UIColor(red: 0.737, green: 0.337, blue: 0.149, alpha: 1.0) // #BC5626 (4.67:1 white-on-fill)
            case (true, true):
                return UIColor(red: 0.620, green: 0.267, blue: 0.102, alpha: 1.0) // #9E441A (6.37:1 white-on-fill)
            }
        }
    }

    /// Hearth Terracotta primary action tint matching Spiti+'s `Color.spitiAccent`.
    public static var primaryActionTint: Color {
        Color(uiColor: primaryActionUIColor)
    }
    #else
    /// Hearth Terracotta primary action tint matching Spiti+'s `Color.spitiAccent`.
    public static let primaryActionTint = Color(red: 0.659, green: 0.286, blue: 0.114)
    #endif
}
