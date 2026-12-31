import Foundation
import UIKit
import SpitiCore

enum DevicePlatform {
    static var isMac: Bool {
        ProcessInfo.processInfo.isiOSAppOnMac || ProcessInfo.processInfo.isMacCatalystApp
    }

    static var isPhone: Bool {
        !isMac && UIDevice.current.userInterfaceIdiom == .phone
    }

    /// Hotkeys settings and keyboard shortcut hints are shown on Mac and iPad,
    /// not on iPhone where touch is the primary input.
    static var supportsHotkeysUI: Bool {
        supportsHotkeysUI(isMac: isMac, idiom: UIDevice.current.userInterfaceIdiom)
    }

    static func supportsHotkeysUI(isMac: Bool, idiom: UIUserInterfaceIdiom) -> Bool {
        isMac || idiom != .phone
    }

    static var deviceName: String {
        if isMac { return "Mac" }
        return UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone"
    }
}
