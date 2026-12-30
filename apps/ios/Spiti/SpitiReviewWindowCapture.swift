#if DEBUG && targetEnvironment(macCatalyst)
import CoreFoundation
import UIKit

enum SpitiReviewWindowCapture {
    @MainActor private static var nextCapture = 1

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
    }

    @MainActor
    private static func captureWindow() {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let keyWindow = scenes.lazy.flatMap(\.windows).first { $0.isKeyWindow }
        let fallback = DocumentPickerPresenter.topMostViewController(
            preferredSceneID: ActiveSceneTracker.shared.currentKeySceneID()
        )?.view.window
        guard let directory = SpitiReviewFixtures.reviewStorageDirectory(),
              let window = keyWindow ?? fallback, !window.bounds.isEmpty else { return }
        var drewWindow = false
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            drewWindow = window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        guard drewWindow else { return }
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
