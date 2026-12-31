import SpitiExtensionPoints
import SwiftUI
import UIKit

extension UIColor {
    /// Spiti+'s Hearth Terracotta brand accent, backed by `ExtensionTheme.primaryActionUIColor`
    /// so app chrome and compiled plugins share one WCAG AA adaptive source of truth.
    static var spitiAccent: UIColor {
        ExtensionTheme.primaryActionUIColor
    }
}

extension Color {
    static var spitiAccent: Color {
        ExtensionTheme.primaryActionTint
    }
}
