import SpitiExtensionPoints
import SwiftUI
import UIKit

public extension UIColor {
    /// Spiti+'s Hearth Terracotta brand accent, backed by `ExtensionTheme.primaryActionUIColor`
    /// so app chrome and compiled plugins share one WCAG AA adaptive source of truth.
    static var spitiAccent: UIColor {
        ExtensionTheme.primaryActionUIColor
    }
}

public extension Color {
    static var spitiAccent: Color {
        ExtensionTheme.primaryActionTint
    }
}

#if canImport(UIKit)
public enum HighContrastTint {
    public static let accent = Color.spitiAccent

    public static let secondaryText = Color(uiColor: UIColor { traits in
        if traits.userInterfaceStyle == .dark {
            return UIColor(white: 0.78, alpha: 1)
        }
        return UIColor(white: 0.30, alpha: 1)
    })

    public static let linkText = Color.spitiAccent

    public static let destructiveText = Color(uiColor: UIColor { traits in
        if traits.userInterfaceStyle == .dark {
            return UIColor(red: 1.0, green: 0.48, blue: 0.46, alpha: 1)
        }
        return UIColor(red: 0.74, green: 0.12, blue: 0.12, alpha: 1)
    })

    public static let overdueText = destructiveText

    public static let todayText = Color(uiColor: UIColor { traits in
        if traits.userInterfaceStyle == .dark {
            return UIColor(red: 1.0, green: 0.72, blue: 0.30, alpha: 1)
        }
        return UIColor(red: 0.64, green: 0.34, blue: 0.0, alpha: 1)
    })
}
#endif
