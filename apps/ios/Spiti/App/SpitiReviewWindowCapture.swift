import SpitiDesignSystem
import SpitiPlatform
#if DEBUG && targetEnvironment(macCatalyst)
import CoreFoundation
import SwiftUI
import UIKit
import SpitiCore

enum SpitiReviewWindowCapture {
    @MainActor private static var nextCapture = 1
    @MainActor private static weak var pinSettingsAnchor: UIView?

    struct PinSettingsAnchor: UIViewRepresentable {
        func makeUIView(context: Context) -> UIView {
            let view = UIView()
            view.isUserInteractionEnabled = false
            view.accessibilityElementsHidden = true
            SpitiReviewWindowCapture.pinSettingsAnchor = view
            return view
        }

        func updateUIView(_ uiView: UIView, context: Context) {}
    }

    /// Exports the actual synthetic UIKit window for the macOS UI review runner.
    @MainActor
    static func registerWindowCapture() {
        guard let directory = SpitiReviewFixtures.reviewStorageDirectory(), UIReviewScenario.current == .sidebarShowcase else { return }
        while FileManager.default.fileExists(
            atPath: directory.appendingPathComponent("review-window-\(nextCapture).png").path
        ) {
            nextCapture += 1
        }
        let notification = "app.pfer.spiti.ui-review.capture.\(directory.lastPathComponent)"
        CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), nil, { _, _, _, _, _ in
            Task { @MainActor in SpitiReviewWindowCapture.captureWindow() }
        }, notification as CFString, nil, .deliverImmediately)
        let settingsNotification = "app.pfer.spiti.ui-review.capture-pin-settings.\(directory.lastPathComponent)"
        CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), nil, { _, _, _, _, _ in
            Task { @MainActor in SpitiReviewWindowCapture.capturePinSettings() }
        }, settingsNotification as CFString, nil, .deliverImmediately)
    }

    @MainActor
    private static func capturePinSettings() {
        guard let anchor = pinSettingsAnchor, anchor.window != nil else { return }
        var responder: UIResponder? = anchor
        while let current = responder {
            if let controller = current as? UIViewController {
                capture(controller.view)
                return
            }
            responder = current.next
        }
    }

    @MainActor
    private static func captureWindow() {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let keyWindow = scenes.lazy.flatMap(\.windows).first { $0.isKeyWindow }
        let fallback = DocumentPickerPresenter.topMostViewController(
            preferredSceneID: ActiveSceneTracker.shared.currentKeySceneID()
        )?.view.window
        guard let window = keyWindow ?? fallback else { return }
        capture(window)
    }

    @MainActor
    private static func capture(_ view: UIView) {
        guard let directory = SpitiReviewFixtures.reviewStorageDirectory(), !view.bounds.isEmpty else { return }
        var drewView = false
        let image = UIGraphicsImageRenderer(bounds: view.bounds).image { _ in
            drewView = view.drawHierarchy(in: view.bounds, afterScreenUpdates: true)
        }
        guard drewView else { return }
        let file = directory.appendingPathComponent("review-window-\(nextCapture).png")
        guard let data = image.pngData(), (try? data.write(to: file, options: .atomic)) != nil else { return }
        nextCapture += 1
        let acknowledgment = "app.pfer.spiti.ui-review.captured.\(directory.lastPathComponent)"
        CFNotificationCenterPostNotification(
            CFNotificationCenterGetDarwinNotifyCenter(), CFNotificationName(rawValue: acknowledgment as CFString), nil, nil, true
        )
    }
}
#endif
