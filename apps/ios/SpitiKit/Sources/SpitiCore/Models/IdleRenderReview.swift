#if DEBUG && targetEnvironment(simulator)
import Foundation
import NotesPeer
import os

public enum IdleRenderReview {
    private static let log: OSLog? = ProcessInfo.processInfo.environment["SPITI_IDLE_RENDER_REVIEW"] == "1"
        ? OSLog(subsystem: "app.pfer.spiti.idle-render", category: .pointsOfInterest)
        : nil

    public static func record(_ event: StaticString) {
        guard let log else { return }
        os_signpost(.event, log: log, name: event)
    }

    public static func pollSync(with notes: LocalNotes) async {
        guard log != nil else { return }
        while !Task.isCancelled {
            do {
                try await Task.sleep(for: .seconds(2))
                let snapshot = notes.syncSnapshot()
                guard snapshot.phase == .synced, snapshot.connectedPeers > 0 else { continue }
                try await notes.synchronize()
                try Task.checkCancellation()
                record("sync-completed")
            } catch is CancellationError {
                return
            } catch {
                // Only successful rounds count toward the idle window.
                continue
            }
        }
    }
}
#endif
