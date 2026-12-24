import Foundation
import SpitiPluginKit

/// Shared delta polling for mounted sessions and mounted or direct channels.
@MainActor
enum MosaicoDeltaPoller {
    static func pollLoop<Payload: Decodable>(
        context: any PluginHostContext,
        logicalPath: String,
        currentCursor: @MainActor () -> String?,
        timeoutMs: UInt32 = 3000,
        idleRetryNanoseconds: UInt64 = 1_000_000_000,
        onUpdate: @MainActor (Payload, String) -> Void
    ) async {
        await pollLoop(currentCursor: currentCursor, idleRetryNanoseconds: idleRetryNanoseconds, next: { cursor in
            guard let delta = try await context.pollVirtualDelta(at: logicalPath, sinceCursor: cursor, timeoutMs: timeoutMs),
                  let updated = delta.payload else { return nil }
            let payload = try JSONDecoder().decode(Payload.self, from: updated.bytes)
            return (payload, delta.cursor)
        }, onUpdate: onUpdate)
    }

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
