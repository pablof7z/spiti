import SwiftUI
import UIKit

extension UIColor {
    /// Spiti+'s Hearth Terracotta brand accent, harmonized with the Twin Hearth app icon.
    /// Reserve for deliberate primary actions (e.g. Save, Retry, prominent CTAs) and prose links —
    /// never for passive chrome, icons, labels, dropdowns, switches, or toolbar filter buttons.
    /// Global `AccentColor` stays neutral monochrome so native UIKit/SwiftUI controls never leak color.
    static var spitiAccent: UIColor {
        UIColor { traits in
            let highContrast = traits.accessibilityContrast == .high
            switch (traits.userInterfaceStyle == .dark, highContrast) {
            case (false, false):
                return UIColor(red: 0.710, green: 0.322, blue: 0.137, alpha: 1.0) // #B55223
            case (false, true):
                return UIColor(red: 0.588, green: 0.255, blue: 0.094, alpha: 1.0) // #964118
            case (true, false):
                return UIColor(red: 0.816, green: 0.427, blue: 0.165, alpha: 1.0) // #D06D2A
            case (true, true):
                return UIColor(red: 0.902, green: 0.541, blue: 0.243, alpha: 1.0) // #E68A3E
            }
        }
    }
}

extension Color {
    static var spitiAccent: Color {
        Color(uiColor: .spitiAccent)
    }
}
