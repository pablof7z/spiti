import Foundation
#if canImport(UIKit)
import UIKit
#endif

/// Tracks the most recently active window scene across both Mac Catalyst and iPadOS.
/// Exposes a generic observer hook so routers (such as `WorkspaceCommandRouter`) can
/// react to scene switches without coupling this primitive to any specific router.
@MainActor
final class ActiveSceneTracker {
    static let shared = ActiveSceneTracker()

    private(set) var recentSceneIDs: [String] = []
    private var nextObserverID: Int = 1
    private var observers: [Int: () -> Void] = [:]

    init() {}

    func markActive(sceneID: String) {
        guard !sceneID.isEmpty else { return }
        let changed = recentSceneIDs.first != sceneID
        recentSceneIDs.removeAll { $0 == sceneID }
        recentSceneIDs.insert(sceneID, at: 0)
        if changed {
            notifyObservers()
        }
    }

    func remove(sceneID: String) {
        let before = recentSceneIDs.count
        recentSceneIDs.removeAll { $0 == sceneID }
        if recentSceneIDs.count != before {
            notifyObservers()
        }
    }

    @discardableResult
    func addObserver(_ observer: @escaping () -> Void) -> Int {
        let id = nextObserverID
        nextObserverID += 1
        observers[id] = observer
        return id
    }

    func removeObserver(_ id: Int) {
        observers.removeValue(forKey: id)
    }

    func currentKeySceneID() -> String? {
        #if canImport(UIKit)
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        if let keyScene = scenes.first(where: { $0.windows.contains(where: \.isKeyWindow) }) {
            return keyScene.session.persistentIdentifier
        }
        if let active = scenes.first(where: { $0.activationState == .foregroundActive }) {
            return active.session.persistentIdentifier
        }
        #endif
        return nil
    }

    private func notifyObservers() {
        for observer in observers.values {
            observer()
        }
    }
}

/// Generic per-scene registry backed by `ActiveSceneTracker`.
/// Guards `unregister` with a registration token so overlapping `.onAppear`/`.onDisappear`
/// transitions (such as switching workspace groups with `.id(ObjectIdentifier(sync))`)
/// never remove the incoming view's entry.
@MainActor
final class SceneRegistry<Entry> {
    private struct Slot {
        let token: UUID
        let entry: Entry
    }

    private let tracker: ActiveSceneTracker
    private var entriesByScene: [String: Slot] = [:]
    private var insertionOrder: [String] = []

    init(tracker: ActiveSceneTracker = .shared) {
        self.tracker = tracker
    }

    @discardableResult
    func register(sceneID: String, entry: Entry, token: UUID = UUID()) -> UUID {
        entriesByScene[sceneID] = Slot(token: token, entry: entry)
        if !insertionOrder.contains(sceneID) {
            insertionOrder.append(sceneID)
        }
        return token
    }

    func unregister(sceneID: String, token: UUID? = nil) {
        if let token, let existing = entriesByScene[sceneID], existing.token != token {
            return
        }
        entriesByScene.removeValue(forKey: sceneID)
        insertionOrder.removeAll { $0 == sceneID }
    }

    func entry(for sceneID: String) -> Entry? {
        entriesByScene[sceneID]?.entry
    }

    var allEntries: [Entry] {
        insertionOrder.compactMap { entriesByScene[$0]?.entry }
    }

    var isEmpty: Bool {
        entriesByScene.isEmpty
    }

    var activeEntry: Entry? {
        if let keySceneID = tracker.currentKeySceneID(), let slot = entriesByScene[keySceneID] {
            return slot.entry
        }
        for recentID in tracker.recentSceneIDs {
            if let slot = entriesByScene[recentID] {
                return slot.entry
            }
        }
        for sceneID in insertionOrder {
            if let slot = entriesByScene[sceneID] {
                return slot.entry
            }
        }
        return nil
    }
}
