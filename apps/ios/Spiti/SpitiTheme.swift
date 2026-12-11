import SwiftUI
import UIKit

extension UIColor {
    /// Spiti+ crisp cobalt-blue accent.
    static var spitiAccent: UIColor {
        UIColor(named: "AccentColor") ?? UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor(red: 0.376, green: 0.647, blue: 0.980, alpha: 1.0)
                : UIColor(red: 0.145, green: 0.388, blue: 0.922, alpha: 1.0)
        }
    }
}

extension Color {
    static var spitiAccent: Color {
        Color("AccentColor")
    }
}
