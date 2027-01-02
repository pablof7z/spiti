import Foundation
#if canImport(UIKit)
import UIKit
#endif

/// Policy-free O(1) ordered recency index backed by a dictionary of doubly-linked nodes.
/// Supports O(1) `moveToFront`, `appendIfAbsent`, `remove`, `first`, and `contains` without array shifts.
public struct OrderedRecencyIndex<ID: Hashable> {
    private final class Node {
        let id: ID
        var prev: Node?
        var next: Node?
        init(id: ID) { self.id = id }
    }

    private var nodes: [ID: Node] = [:]
    private var head: Node?
    private var tail: Node?

    public init() {}

    public var first: ID? { head?.id }
    public var count: Int { nodes.count }
    public var isEmpty: Bool { nodes.isEmpty }

    public func contains(_ id: ID) -> Bool {
        nodes[id] != nil
    }

    /// Inserts `id` at the front or promotes an existing `id` to the front in O(1).
    /// Returns `true` if the head changed or `id` was newly inserted.
    @discardableResult
    public mutating func moveToFront(_ id: ID) -> Bool {
        if let existing = nodes[id] {
            if existing === head { return false }
            detach(existing)
            attachFront(existing)
            return true
        }
        let node = Node(id: id)
        nodes[id] = node
        attachFront(node)
        return true
    }

    /// Appends `id` at the tail in O(1) if not already present.
    @discardableResult
    public mutating func appendIfAbsent(_ id: ID) -> Bool {
        guard nodes[id] == nil else { return false }
        let node = Node(id: id)
        nodes[id] = node
        attachBack(node)
        return true
    }

    /// Removes `id` in O(1). Returns `true` if `id` was present.
    @discardableResult
    public mutating func remove(_ id: ID) -> Bool {
        guard let existing = nodes.removeValue(forKey: id) else { return false }
        detach(existing)
        return true
    }

    /// Materializes elements in front-to-back order (for diagnostics/tests).
    public var orderedElements: [ID] {
        var result: [ID] = []
        result.reserveCapacity(nodes.count)
        var cursor = head
        while let current = cursor {
            result.append(current.id)
            cursor = current.next
        }
        return result
    }

    private mutating func attachFront(_ node: Node) {
        node.prev = nil
        node.next = head
        head?.prev = node
        head = node
        if tail == nil {
            tail = node
        }
    }

    private mutating func attachBack(_ node: Node) {
        node.next = nil
        node.prev = tail
        tail?.next = node
        tail = node
        if head == nil {
            head = node
        }
    }

    private mutating func detach(_ node: Node) {
        let prev = node.prev
        let next = node.next
        if let prev {
            prev.next = next
        } else {
            head = next
        }
        if let next {
            next.prev = prev
        } else {
            tail = prev
        }
        node.prev = nil
        node.next = nil
    }
}

/// Lifecycle event emitted by `ActiveSceneTracker` for policy-free observers.
public enum SceneFocusLifecycleEvent {
    case focused(sceneID: String)
    case foregroundChanged(sceneID: String, isForeground: Bool)
    case removed(sceneID: String)
}

/// Tracks the most recently active window scene across both Mac Catalyst and iPadOS in O(1).
/// Exposes generic observer hooks so routers can maintain their own projections without coupling.
@MainActor
public final class ActiveSceneTracker {
    public static let shared = ActiveSceneTracker()
    public static let fallbackSceneID = "default"

    public static func registrationID(for windowSceneID: String?) -> String {
        guard let trimmed = windowSceneID?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return fallbackSceneID
        }
        return trimmed
    }

    public static func isRealSceneID(_ id: String) -> Bool {
        let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmed.isEmpty && trimmed != fallbackSceneID
    }

    private var recentIndex = OrderedRecencyIndex<String>()
    private var foregroundIndex = OrderedRecencyIndex<String>()
    public let windowHandles = OpaqueHandleTable<String>(prefix: "window")
    private var nextObserverID: Int = 1
    private var observers: [Int: () -> Void] = [:]
    private var lifecycleObservers: [Int: (SceneFocusLifecycleEvent) -> Void] = [:]

    public var recentSceneIDs: [String] { recentIndex.orderedElements }
    public var mostRecentSceneID: String? { recentIndex.first }
    public var mostRecentForegroundSceneID: String? { foregroundIndex.first }

    public init() {}

    public func windowHandle(for sceneID: String?) -> String? {
        guard let sceneID, Self.isRealSceneID(sceneID) else { return nil }
        return windowHandles.handle(for: sceneID)
    }

    public func isForeground(sceneID: String) -> Bool {
        foregroundIndex.contains(sceneID)
    }

    public func markActive(sceneID: String) {
        guard !sceneID.isEmpty else { return }
        let recencyChanged = recentIndex.moveToFront(sceneID)
        let fgChanged = foregroundIndex.moveToFront(sceneID)
        if recencyChanged || fgChanged {
            notifyLifecycle(.focused(sceneID: sceneID))
            notifyObservers()
        }
    }

    public func setForeground(sceneID: String, isForeground: Bool) {
        guard !sceneID.isEmpty else { return }
        let changed: Bool
        if isForeground {
            changed = foregroundIndex.moveToFront(sceneID)
        } else {
            changed = foregroundIndex.remove(sceneID)
        }
        if changed {
            notifyLifecycle(.foregroundChanged(sceneID: sceneID, isForeground: isForeground))
            notifyObservers()
        }
    }

    public func remove(sceneID: String) {
        windowHandles.remove(key: sceneID)
        let removedRecent = recentIndex.remove(sceneID)
        let removedFg = foregroundIndex.remove(sceneID)
        if removedRecent || removedFg {
            notifyLifecycle(.removed(sceneID: sceneID))
            notifyObservers()
        }
    }

    @discardableResult
    public func addObserver(_ observer: @escaping () -> Void) -> Int {
        let id = nextObserverID
        nextObserverID += 1
        observers[id] = observer
        return id
    }

    @discardableResult
    public func addLifecycleObserver(_ observer: @escaping (SceneFocusLifecycleEvent) -> Void) -> Int {
        let id = nextObserverID
        nextObserverID += 1
        lifecycleObservers[id] = observer
        return id
    }

    public func removeObserver(_ id: Int) {
        observers.removeValue(forKey: id)
        lifecycleObservers.removeValue(forKey: id)
    }

    public func currentKeySceneID() -> String? {
        if let fg = foregroundIndex.first { return fg }
        return recentIndex.first
    }

    #if targetEnvironment(macCatalyst)
    public func closeWindow(sceneID: String? = nil) -> Bool {
        guard let id = sceneID ?? currentKeySceneID(),
              let scene = UIApplication.shared.connectedScenes.first(where: { $0.session.persistentIdentifier == id }) else {
            return false
        }
        UIApplication.shared.requestSceneSessionDestruction(scene.session, options: nil, errorHandler: nil)
        return true
    }
    #endif

    private func notifyObservers() {
        for observer in observers.values {
            observer()
        }
    }

    private func notifyLifecycle(_ event: SceneFocusLifecycleEvent) {
        for observer in lifecycleObservers.values {
            observer(event)
        }
    }
}

/// Generic, policy-free per-scene registry backed by `OrderedRecencyIndex<String>` and `ActiveSceneTracker`.
/// Guards `unregister` with a registration token so overlapping `.onAppear`/`.onDisappear`
/// transitions never remove the incoming view's entry.
@MainActor
public final class SceneRegistry<Entry> {
    private struct Slot {
        let token: UUID
        var entry: Entry
    }

    private let tracker: ActiveSceneTracker
    private var entriesByScene: [String: Slot] = [:]
    private var insertionIndex = OrderedRecencyIndex<String>()
    private var foregroundIndex = OrderedRecencyIndex<String>()
    private var recencyIndex = OrderedRecencyIndex<String>()
    private var trackerObserverID: Int?

    public init(tracker: ActiveSceneTracker = .shared) {
        self.tracker = tracker
        self.trackerObserverID = tracker.addLifecycleObserver { [weak self] event in
            self?.handleTrackerEvent(event)
        }
    }

    deinit {
        if let id = trackerObserverID {
            let tracker = self.tracker
            Task { @MainActor in tracker.removeObserver(id) }
        }
    }

    @discardableResult
    public func register(sceneID: String, entry: Entry, token: UUID = UUID()) -> UUID {
        entriesByScene[sceneID] = Slot(token: token, entry: entry)
        insertionIndex.appendIfAbsent(sceneID)
        recencyIndex.appendIfAbsent(sceneID)
        if tracker.isForeground(sceneID: sceneID) {
            foregroundIndex.moveToFront(sceneID)
        }
        return token
    }

    public func update(sceneID: String, token: UUID, _ mutate: (inout Entry) -> Void) {
        guard var slot = entriesByScene[sceneID], slot.token == token else { return }
        mutate(&slot.entry)
        entriesByScene[sceneID] = slot
    }

    public func unregister(sceneID: String, token: UUID? = nil) {
        if let token, let existing = entriesByScene[sceneID], existing.token != token {
            return
        }
        entriesByScene.removeValue(forKey: sceneID)
        insertionIndex.remove(sceneID)
        foregroundIndex.remove(sceneID)
        recencyIndex.remove(sceneID)
    }

    public func entry(for sceneID: String) -> Entry? {
        entriesByScene[sceneID]?.entry
    }

    public func token(for sceneID: String) -> UUID? {
        entriesByScene[sceneID]?.token
    }

    public func sceneID(where matches: (Entry) -> Bool) -> String? {
        if let activeSceneID, let active = entry(for: activeSceneID), matches(active) { return activeSceneID }
        return insertionIndex.orderedElements.first { id in entry(for: id).map(matches) == true }
    }

    public var allEntries: [Entry] {
        insertionIndex.orderedElements.compactMap { entriesByScene[$0]?.entry }
    }

    public var registeredSceneIDs: [String] {
        insertionIndex.orderedElements
    }

    public var isEmpty: Bool {
        entriesByScene.isEmpty
    }

    /// O(1) active scene resolution from maintained foreground, recency, and insertion indexes.
    public var activeSceneID: String? {
        foregroundIndex.first ?? recencyIndex.first ?? insertionIndex.first
    }

    public var activeEntry: Entry? {
        guard let id = activeSceneID else { return nil }
        return entriesByScene[id]?.entry
    }

    private func handleTrackerEvent(_ event: SceneFocusLifecycleEvent) {
        switch event {
        case .focused(let sceneID):
            guard entriesByScene[sceneID] != nil else { return }
            recencyIndex.moveToFront(sceneID)
            foregroundIndex.moveToFront(sceneID)
        case .foregroundChanged(let sceneID, let isForeground):
            guard entriesByScene[sceneID] != nil else { return }
            if isForeground {
                foregroundIndex.moveToFront(sceneID)
            } else {
                foregroundIndex.remove(sceneID)
            }
        case .removed(let sceneID):
            foregroundIndex.remove(sceneID)
            recencyIndex.remove(sceneID)
        }
    }
}
