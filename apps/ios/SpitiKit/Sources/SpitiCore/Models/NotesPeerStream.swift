import Foundation
import NotesPeer

private final class SubscriptionBox: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    private var handle: StreamSubscription?

    func store(_ subscription: StreamSubscription) {
        let shouldCancel: Bool
        lock.lock()
        if cancelled {
            shouldCancel = true
        } else {
            handle = subscription
            shouldCancel = false
        }
        lock.unlock()
        if shouldCancel {
            subscription.cancel()
        }
    }

    func cancel() {
        let existing: StreamSubscription?
        lock.lock()
        cancelled = true
        existing = handle
        handle = nil
        lock.unlock()
        existing?.cancel()
    }
}

private final class ContinuationRevisionObserver: RevisionObserver, @unchecked Sendable {
    private let continuation: AsyncThrowingStream<UInt64, Error>.Continuation
    private let mapError: @Sendable (Error) -> Error

    init(
        continuation: AsyncThrowingStream<UInt64, Error>.Continuation,
        mapError: @escaping @Sendable (Error) -> Error
    ) {
        self.continuation = continuation
        self.mapError = mapError
    }

    func onRevision(revision: UInt64) {
        continuation.yield(revision)
    }

    func onClosed(reason: StreamCloseReason) {
        switch reason {
        case .ended:
            continuation.finish()
        case .notFound(let detail):
            continuation.finish(throwing: mapError(FfiPluginError.NotFound(detail: detail)))
        case .failed(let detail):
            continuation.finish(throwing: mapError(FfiPluginError.ProviderFailure(detail: detail)))
        }
    }
}

/// Bridges a UniFFI `StreamSubscription`-backed `subscribe_*` call into a coalescing
/// Swift `AsyncThrowingStream` with deterministic cancellation and zero retain cycles.
///
/// Strictly closure-based so plugin FFI calls stay confined to `apps/ios/Spiti/Bridges/`.
public nonisolated func notesPeerRevisionStream(
    mapError: @escaping @Sendable (Error) -> Error = { $0 },
    subscribe: @escaping @Sendable (any RevisionObserver) async throws -> StreamSubscription
) -> AsyncThrowingStream<UInt64, Error> {
    AsyncThrowingStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
        let box = SubscriptionBox()
        let observer = ContinuationRevisionObserver(continuation: continuation, mapError: mapError)
        let setupTask = Task.detached(priority: .utility) {
            do {
                let handle = try await subscribe(observer)
                box.store(handle)
            } catch {
                continuation.finish(throwing: mapError(error))
            }
        }
        continuation.onTermination = { @Sendable _ in
            setupTask.cancel()
            box.cancel()
        }
    }
}
