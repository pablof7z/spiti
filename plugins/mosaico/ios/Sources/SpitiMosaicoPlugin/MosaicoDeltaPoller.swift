import Foundation

/// Shared delta polling loop for mounted sessions and mounted or direct channels.
@MainActor
enum MosaicoDeltaPoller {
    static func pollLoop<Payload>(
        currentCursor: @MainActor () -> String?,
        idleRetryNanoseconds: UInt64 = 1_000_000_000,
        next: @MainActor (String?) async throws -> (payload: Payload, cursor: String)?,
        onUpdate: @MainActor (Payload, String) -> Void
    ) async {
        while !Task.isCancelled {
            if let delta = try? await next(currentCursor()), !Task.isCancelled {
                onUpdate(delta.payload, delta.cursor)
            } else {
                try? await Task.sleep(nanoseconds: idleRetryNanoseconds)
            }
        }
    }
}
