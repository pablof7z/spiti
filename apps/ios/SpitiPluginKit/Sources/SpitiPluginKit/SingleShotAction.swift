import Foundation
import os

/// Thread-safe single-shot async continuation latch.
/// Guarantees every awaiting caller resumes at most once on `resolve(_:)`, `cancel()`,
/// task cancellation, or `deinit` (never leaking an unresolved continuation).
public final class SingleShotAction<Value: Sendable>: @unchecked Sendable {
    private enum State {
        case pending(CheckedContinuation<Value?, Never>?)
        case finished(Value?)
    }

    private let state = OSAllocatedUnfairLock(initialState: State.pending(nil))

    public init() {}

    deinit {
        cancel()
    }

    public func resolve(_ value: Value) {
        let continuation: CheckedContinuation<Value?, Never>? = state.withLock { current in
            guard case .pending(let cont) = current else { return nil }
            current = .finished(value)
            return cont
        }
        continuation?.resume(returning: value)
    }

    public func cancel() {
        let continuation: CheckedContinuation<Value?, Never>? = state.withLock { current in
            guard case .pending(let cont) = current else { return nil }
            current = .finished(nil)
            return cont
        }
        continuation?.resume(returning: nil)
    }

    public func finish(_ value: Value?) {
        if let value {
            resolve(value)
        } else {
            cancel()
        }
    }

    public func wait() async -> Value? {
        await value()
    }

    public func wait(timeout: Duration) async -> Value? {
        let timer = Task { [weak self] in
            try? await Task.sleep(for: timeout)
            guard !Task.isCancelled else { return }
            self?.cancel()
        }
        defer { timer.cancel() }
        return await value()
    }

    public func value() async -> Value? {
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let immediate: Value?? = state.withLock { current in
                    switch current {
                    case .finished(let value):
                        return .some(value)
                    case .pending:
                        current = .pending(continuation)
                        return .none
                    }
                }
                if case .some(let value) = immediate {
                    continuation.resume(returning: value)
                }
            }
        } onCancel: {
            self.cancel()
        }
    }
}

/// Shared bounded `@MainActor` condition waiter supporting timeout and task cancellation.
@MainActor
public final class AsyncConditionWaiter {
    private var waiters: [UUID: (ready: () -> Bool, continuation: CheckedContinuation<Bool, Never>)] = [:]

    public init() {}

    public func waitUntil(timeout: Duration, ready: @escaping () -> Bool) async -> Bool {
        await wait(timeout: timeout, ready: ready)
    }

    public func wait(timeout: Duration, ready: @escaping () -> Bool) async -> Bool {
        if ready() { return true }
        let token = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if ready() {
                    continuation.resume(returning: true)
                    return
                }
                waiters[token] = (ready, continuation)
                Task { @MainActor [weak self] in
                    try? await Task.sleep(for: timeout)
                    guard let pending = self?.waiters.removeValue(forKey: token) else { return }
                    pending.continuation.resume(returning: pending.ready())
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                guard let pending = self?.waiters.removeValue(forKey: token) else { return }
                pending.continuation.resume(returning: false)
            }
        }
    }

    public func notify() {
        let readyTokens = waiters.filter { $0.value.ready() }.map(\.key)
        for token in readyTokens {
            if let waiter = waiters.removeValue(forKey: token) {
                waiter.continuation.resume(returning: true)
            }
        }
    }
}

import SwiftUI

public extension PluginEditorHost {
    @discardableResult
    func presentEditorOverlay(_ overlay: PluginEditorOverlay) -> Bool {
        presentEditorOverlay(overlay, onDismiss: nil)
    }
}

public extension PluginHostContext {
    func presentSheet(_ view: AnyView) {
        presentSheet(view, onDismiss: nil)
    }
}

public extension PluginWorkspaceHost {
    func workspaceURI(forLogicalPath logicalPath: String) -> String {
        let trimmed = logicalPath.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalized = trimmed.hasPrefix("/") ? trimmed : "/\(trimmed)"
        return "spiti://local\(normalized)"
    }
}
