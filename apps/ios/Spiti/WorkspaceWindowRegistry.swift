import Foundation
import SpitiDesignSystem
import SpitiCore

/// Shared keyed, value-carrying, cancellation-aware readiness waiter used by both
/// `WorkspaceCommandRouter` (scene/dispatcher readiness) and `WorkspaceWindowRegistry`
/// (window/location/command-scene readiness).
///
/// Guarantees:
/// - O(1) key-scoped wakeups (no predicate scanning across unrelated waiters).
/// - Each waiter's deadline `Task` is cancelled immediately upon resolution, timeout, or task cancellation.
/// - Registries mutate their state *before* calling `signal(key:value:)`.
@MainActor
final class ReadinessWaiter<Key: Hashable, Value> {
    private struct PendingWaiter {
        let token: UUID
        let continuation: CheckedContinuation<Value?, Never>
        var timeoutTask: Task<Void, Never>?
    }

    private var buckets: [Key: [UUID: PendingWaiter]] = [:]

    var pendingCount: Int {
        buckets.values.reduce(0) { $0 + $1.count }
    }

    func wait(for key: Key, timeout: Duration, immediate: () -> Value?) async -> Value? {
        if let ready = immediate() {
            return ready
        }
        if Task.isCancelled {
            return nil
        }
        let token = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled {
                    continuation.resume(returning: nil)
                    return
                }
                if let ready = immediate() {
                    continuation.resume(returning: ready)
                    return
                }
                var pending = PendingWaiter(token: token, continuation: continuation, timeoutTask: nil)
                let timeoutTask = Task { @MainActor [weak self] in
                    do {
                        try await Task.sleep(for: timeout)
                    } catch {
                        return
                    }
                    self?.complete(key: key, token: token, value: nil)
                }
                pending.timeoutTask = timeoutTask
                buckets[key, default: [:]][token] = pending
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.complete(key: key, token: token, value: nil)
            }
        }
    }

    /// Wakes all waiters registered under `key` with `value` in O(waiters_for_key) and cancels their deadline tasks.
    func signal(key: Key, value: Value) {
        guard let bucket = buckets.removeValue(forKey: key) else { return }
        for pending in bucket.values {
            pending.timeoutTask?.cancel()
            pending.continuation.resume(returning: value)
        }
    }

    /// Cancels and removes all pending waiters across all keys (used on teardown).
    func cancelAll() {
        let allBuckets = buckets
        buckets.removeAll()
        for bucket in allBuckets.values {
            for pending in bucket.values {
                pending.timeoutTask?.cancel()
                pending.continuation.resume(returning: nil)
            }
        }
    }

    private func complete(key: Key, token: UUID, value: Value?) {
        guard var bucket = buckets[key], let pending = bucket.removeValue(forKey: token) else { return }
        if bucket.isEmpty {
            buckets.removeValue(forKey: key)
        } else {
            buckets[key] = bucket
        }
        pending.timeoutTask?.cancel()
        pending.continuation.resume(returning: value)
    }
}

/// Readiness keys for `WorkspaceWindowRegistry`.
enum WindowReadinessKey: Hashable {
    case anyPrimaryWindow
    case location(WorkspaceLocation)
    case windowCommandScene(UUID)
}

/// Ready payload carried directly in `WorkspaceWindowRegistry` readiness signals.
enum WindowReadinessValue: Equatable {
    case windowID(UUID)
    case sceneID(String)
}

/// Cohesive owner extracted from `WorkspacePool` for window registration, O(1) recency & location
/// indexes (`OrderedRecencyIndex<UUID>`), bidirectional `windowToScene`/`sceneToWindow` join,
/// and keyed `ReadinessWaiter<WindowReadinessKey, WindowReadinessValue>`.
@MainActor
final class WorkspaceWindowRegistry {
    private var windowLocations: [UUID: WorkspaceLocation] = [:]
    private var windowToScene: [UUID: String] = [:]
    private var sceneToWindow: [String: UUID] = [:]
    private var primaryWindowOrder = OrderedRecencyIndex<UUID>()
    private var windowsByLocation: [WorkspaceLocation: OrderedRecencyIndex<UUID>] = [:]
    private let readinessWaiter = ReadinessWaiter<WindowReadinessKey, WindowReadinessValue>()

    var windowCount: Int { windowLocations.count }
    var registeredWindowIDs: [UUID] { primaryWindowOrder.orderedElements }

    func location(for windowID: UUID) -> WorkspaceLocation? {
        windowLocations[windowID]
    }

    func sceneID(for windowID: UUID) -> String? {
        windowToScene[windowID]
    }

    func windowID(for sceneID: String) -> UUID? {
        sceneToWindow[sceneID]
    }

    /// O(1) primary fallback window selection (head of recency order).
    func primaryFallbackWindowID() -> UUID? {
        primaryWindowOrder.first
    }

    /// O(1) window selection for a specific workspace location.
    func primaryWindowID(for location: WorkspaceLocation) -> UUID? {
        windowsByLocation[location]?.first
    }

    /// Registers or updates a window's location and optional scene ID, updating all O(1) indexes
    /// *before* signaling affected readiness waiters.
    /// Returns `(crossedZeroToNonZero: Bool)` so callers can drive Mac Dock edge transitions independently.
    @discardableResult
    func registerWindow(
        id windowID: UUID,
        location: WorkspaceLocation,
        sceneID: String?,
        hasDispatcher: (String) -> Bool
    ) -> Bool {
        let wasEmpty = windowLocations.isEmpty

        if let previousLocation = windowLocations[windowID], previousLocation != location {
            removeWindow(windowID, fromLocation: previousLocation)
        }
        windowLocations[windowID] = location
        primaryWindowOrder.moveToFront(windowID)
        var locationIndex = windowsByLocation[location] ?? OrderedRecencyIndex<UUID>()
        locationIndex.moveToFront(windowID)
        windowsByLocation[location] = locationIndex

        if let oldScene = windowToScene[windowID], oldScene != sceneID {
            if sceneToWindow[oldScene] == windowID {
                sceneToWindow.removeValue(forKey: oldScene)
            }
        }
        if let sceneID, !sceneID.isEmpty {
            windowToScene[windowID] = sceneID
            sceneToWindow[sceneID] = windowID
        } else {
            windowToScene.removeValue(forKey: windowID)
        }

        readinessWaiter.signal(key: .anyPrimaryWindow, value: .windowID(windowID))
        readinessWaiter.signal(key: .location(location), value: .windowID(windowID))
        if let sceneID, !sceneID.isEmpty, hasDispatcher(sceneID) {
            readinessWaiter.signal(key: .windowCommandScene(windowID), value: .sceneID(sceneID))
        }

        return wasEmpty && !windowLocations.isEmpty
    }

    /// Updates window recency on focus in O(1).
    func markWindowFocused(_ windowID: UUID) {
        guard let location = windowLocations[windowID] else { return }
        primaryWindowOrder.moveToFront(windowID)
        if var locationIndex = windowsByLocation[location] {
            locationIndex.moveToFront(windowID)
            windowsByLocation[location] = locationIndex
        }
    }

    /// Unregisters a window in O(1). Returns `true` if window count crossed from non-zero to zero.
    @discardableResult
    func unregisterWindow(id windowID: UUID) -> Bool {
        let wasNonEmpty = !windowLocations.isEmpty
        if let location = windowLocations.removeValue(forKey: windowID) {
            removeWindow(windowID, fromLocation: location)
        }
        primaryWindowOrder.remove(windowID)
        if let sceneID = windowToScene.removeValue(forKey: windowID),
           sceneToWindow[sceneID] == windowID {
            sceneToWindow.removeValue(forKey: sceneID)
        }
        return wasNonEmpty && windowLocations.isEmpty
    }

    /// O(1) reverse-join callback invoked by `WorkspaceCommandRouter.register(sceneID:dispatcher:...)`.
    func handleSceneDispatcherRegistered(sceneID: String) {
        guard let windowID = sceneToWindow[sceneID] else { return }
        readinessWaiter.signal(key: .windowCommandScene(windowID), value: .sceneID(sceneID))
    }

    func waitForPrimaryWindow(timeout: Duration = .seconds(3)) async -> UUID? {
        let result = await readinessWaiter.wait(for: .anyPrimaryWindow, timeout: timeout) {
            primaryWindowOrder.first.map { .windowID($0) }
        }
        if case .windowID(let id) = result { return id }
        return nil
    }

    func waitForWindow(at location: WorkspaceLocation, timeout: Duration = .seconds(4)) async -> UUID? {
        let result = await readinessWaiter.wait(for: .location(location), timeout: timeout) {
            windowsByLocation[location]?.first.map { .windowID($0) }
        }
        if case .windowID(let id) = result { return id }
        return nil
    }

    func waitForCommandScene(
        windowID: UUID,
        timeout: Duration = .seconds(5),
        hasDispatcher: @escaping (String) -> Bool
    ) async -> String? {
        let result = await readinessWaiter.wait(for: .windowCommandScene(windowID), timeout: timeout) {
            guard let sceneID = windowToScene[windowID], hasDispatcher(sceneID) else { return nil }
            return .sceneID(sceneID)
        }
        if case .sceneID(let id) = result { return id }
        return nil
    }

    private func removeWindow(_ windowID: UUID, fromLocation location: WorkspaceLocation) {
        guard var index = windowsByLocation[location] else { return }
        index.remove(windowID)
        if index.isEmpty {
            windowsByLocation.removeValue(forKey: location)
        } else {
            windowsByLocation[location] = index
        }
    }
}
