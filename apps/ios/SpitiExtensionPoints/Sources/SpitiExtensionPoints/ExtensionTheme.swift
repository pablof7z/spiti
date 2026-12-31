import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// Shared visual constants exposed by Spiti+ to first-party extension modules.
public enum ExtensionTheme {
    #if canImport(UIKit)
    public static var primaryActionUIColor: UIColor {
        UIColor { traits in
            let highContrast = traits.accessibilityContrast == .high
            switch (traits.userInterfaceStyle == .dark, highContrast) {
            case (false, false):
                return UIColor(red: 0.659, green: 0.286, blue: 0.114, alpha: 1.0)
            case (false, true):
                return UIColor(red: 0.549, green: 0.231, blue: 0.078, alpha: 1.0)
            case (true, false):
                return UIColor(red: 0.737, green: 0.337, blue: 0.149, alpha: 1.0)
            case (true, true):
                return UIColor(red: 0.620, green: 0.267, blue: 0.102, alpha: 1.0)
            }
        }
    }

    public static var primaryActionTint: Color {
        Color(uiColor: primaryActionUIColor)
    }
    #else
    public static let primaryActionTint = Color(red: 0.659, green: 0.286, blue: 0.114)
    #endif
}
