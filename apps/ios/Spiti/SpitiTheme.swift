import SwiftUI
import UIKit

extension UIColor {
    /// Spiti+'s Hearth Terracotta brand accent, harmonized with the Twin Hearth app icon.
    static var spitiAccent: UIColor {
        UIColor(named: "AccentColor") ?? UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor(red: 0.816, green: 0.427, blue: 0.165, alpha: 1.0)
                : UIColor(red: 0.710, green: 0.322, blue: 0.137, alpha: 1.0)
        }
    }
}

extension Color {
    static var spitiAccent: Color {
        Color("AccentColor")
    }
}
