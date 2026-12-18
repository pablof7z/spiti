import SpitiPluginKit
import SwiftUI
import UIKit

extension UIColor {
    /// Spiti+'s Hearth Terracotta brand accent, backed by `SpitiPluginTheme.primaryActionUIColor`
    /// so app chrome and compiled plugins share one WCAG AA adaptive source of truth.
    static var spitiAccent: UIColor {
        SpitiPluginTheme.primaryActionUIColor
    }
}

extension Color {
    static var spitiAccent: Color {
        SpitiPluginTheme.primaryActionTint
    }
}
