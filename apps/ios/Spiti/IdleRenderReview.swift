#if DEBUG && targetEnvironment(simulator)
import Foundation
import os

enum IdleRenderReview {
    private static let log: OSLog? = ProcessInfo.processInfo.environment["SPITI_IDLE_RENDER_REVIEW"] == "1"
        ? OSLog(subsystem: "app.pfer.spiti.idle-render", category: .pointsOfInterest)
        : nil

    static func record(_ event: StaticString) {
        guard let log else { return }
        os_signpost(.event, log: log, name: event)
    }
}
#endif
