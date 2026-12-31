import Foundation

/// Executes blocking UniFFI calls (and their boundary JSON encode/decode) off Swift's cooperative thread pool.
public enum BlockingFFIRunner {
    public nonisolated static func call<Value: Sendable>(
        qos: DispatchQoS.QoSClass = .userInitiated,
        _ work: @escaping @Sendable () throws -> Value
    ) async throws -> Value {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: qos).async {
                continuation.resume(with: Result(catching: work))
            }
        }
    }
}
