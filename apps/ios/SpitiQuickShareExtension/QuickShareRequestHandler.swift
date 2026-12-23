import Foundation
import SpitiCaptureKit
import UIKit

/// Zero-UI Action Extension (`com.apple.services`) for single-tap Quick Share to Spiti+.
/// Unconditionally enqueues `.quickShareDefault` to the App Group spool and dismisses immediately.
@objc(QuickShareRequestHandler)
final class QuickShareRequestHandler: NSObject, NSExtensionRequestHandling {
    private var activeContext: NSExtensionContext?

    func beginRequest(with context: NSExtensionContext) {
        activeContext = context
        let items = (context.inputItems as? [NSExtensionItem]) ?? []
        Task { @MainActor [weak self] in
            do {
                let draft = await CapturePayloadExtractor.extract(from: items)
                let spool = try CaptureSpool.shared()
                _ = try spool.enqueue(draft, target: .quickShareDefault)
                let generator = UINotificationFeedbackGenerator()
                generator.prepare()
                generator.notificationOccurred(.success)
                self?.activeContext?.completeRequest(returningItems: nil, completionHandler: nil)
                self?.activeContext = nil
            } catch {
                let generator = UINotificationFeedbackGenerator()
                generator.notificationOccurred(.error)
                self?.activeContext?.cancelRequest(withError: error)
                self?.activeContext = nil
            }
        }
    }
}
