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
    static let fallbackSceneID = "default"

    static func registrationID(for windowSceneID: String?) -> String {
        guard let trimmed = windowSceneID?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return fallbackSceneID
        }
        return trimmed
    }

    static func isRealSceneID(_ id: String) -> Bool {
        let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmed.isEmpty && trimmed != fallbackSceneID
    }

    private(set) var recentSceneIDs: [String] = []
    let windowHandles = OpaqueHandleTable<String>(prefix: "window")
    private var nextObserverID: Int = 1
    private var observers: [Int: () -> Void] = [:]

    init() {}

    func windowHandle(for sceneID: String?) -> String? {
        guard let sceneID, Self.isRealSceneID(sceneID) else { return nil }
        return windowHandles.handle(for: sceneID)
    }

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
        windowHandles.remove(key: sceneID)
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

    func foregroundActiveSceneIDs() -> Set<String> {
        #if canImport(UIKit)
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return Set(scenes.filter { $0.activationState == .foregroundActive }.map { $0.session.persistentIdentifier })
        #else
        return []
        #endif
    }

    func currentKeySceneID() -> String? {
        #if canImport(UIKit)
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        if let keyScene = scenes.first(where: {
            $0.activationState == .foregroundActive && $0.windows.contains(where: \.isKeyWindow)
        }) {
            return keyScene.session.persistentIdentifier
        }
        if let active = scenes.first(where: { $0.activationState == .foregroundActive }) {
            return active.session.persistentIdentifier
        }
        #endif
        return nil
    }

    #if targetEnvironment(macCatalyst)
    func closeWindow(sceneID: String? = nil) -> Bool {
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
}

/// Generic per-scene registry backed by `ActiveSceneTracker`.
/// Guards `unregister` with a registration token so overlapping `.onAppear`/`.onDisappear`
/// transitions (such as switching workspace groups with `.id(ObjectIdentifier(sync))`)
/// never remove the incoming view's entry.
@MainActor
final class SceneRegistry<Entry> {
    private struct Slot {
        let token: UUID
        var entry: Entry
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

    func update(sceneID: String, token: UUID, _ mutate: (inout Entry) -> Void) {
        guard var slot = entriesByScene[sceneID], slot.token == token else { return }
        mutate(&slot.entry)
        entriesByScene[sceneID] = slot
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

    func token(for sceneID: String) -> UUID? {
        entriesByScene[sceneID]?.token
    }

    func sceneID(where matches: (Entry) -> Bool) -> String? {
        if let activeSceneID, let active = entry(for: activeSceneID), matches(active) { return activeSceneID }
        return insertionOrder.first { id in entry(for: id).map(matches) == true }
    }

    var allEntries: [Entry] {
        insertionOrder.compactMap { entriesByScene[$0]?.entry }
    }

    var registeredSceneIDs: [String] {
        insertionOrder
    }

    var isEmpty: Bool {
        entriesByScene.isEmpty
    }

    var activeSceneID: String? {
        let foregroundIDs = tracker.foregroundActiveSceneIDs()
        for recentID in tracker.recentSceneIDs where foregroundIDs.contains(recentID) {
            if entriesByScene[recentID] != nil {
                return recentID
            }
        }
        if let keySceneID = tracker.currentKeySceneID(), entriesByScene[keySceneID] != nil {
            return keySceneID
        }
        for recentID in tracker.recentSceneIDs where entriesByScene[recentID] != nil {
            return recentID
        }
        for sceneID in insertionOrder where entriesByScene[sceneID] != nil {
            return sceneID
        }
        return nil
    }

    var activeEntry: Entry? {
        guard let id = activeSceneID else { return nil }
        return entriesByScene[id]?.entry
    }
}
