import Foundation
import SpitiCore

@MainActor
private enum WorkspaceLauncherStoreRegistry {
    private struct Entry {
        weak var store: WorkspaceStore?
        let history: LauncherHistoryStore
        let pins: LauncherPinStore
    }

    private static var entries: [ObjectIdentifier: Entry] = [:]

    static func entry(for store: WorkspaceStore) -> (history: LauncherHistoryStore, pins: LauncherPinStore) {
        let key = ObjectIdentifier(store)
        if let existing = entries[key], existing.store === store {
            return (existing.history, existing.pins)
        }
        entries = entries.filter { $0.value.store != nil }
        let history = LauncherHistoryStore(namespace: store.cacheNamespace)
        let pins = LauncherPinStore(namespace: store.cacheNamespace)
        entries[key] = Entry(store: store, history: history, pins: pins)
        return (history, pins)
    }
}

extension LauncherHistoryStore {
    /// Installs the default note-open recorder so `WorkspaceStore.beginViewing` updates
    /// launcher recency without `Spiti/Store` depending on `Spiti/Launcher`.
    @MainActor
    static func installDefaultNoteViewRecorder() {
        WorkspaceStore.onNoteViewed = { store, path in
            store.launcherHistory.recordUse(
                target: LauncherRanker.pathTarget(forStoragePath: path, pathCatalog: store.pathCatalog)
            )
        }
    }
}

extension WorkspaceStore {
    var launcherHistory: LauncherHistoryStore {
        WorkspaceLauncherStoreRegistry.entry(for: self).history
    }

    var launcherPins: LauncherPinStore {
        WorkspaceLauncherStoreRegistry.entry(for: self).pins
    }

    func recentlyOpenedNoteDates() -> [String: Date] {
        var result: [String: Date] = [:]
        for (target, entry) in launcherHistory.allEntries() {
            if let logicalPath = target.openLogicalPath,
               let storagePath = pathCatalog.resolveStoragePath(for: logicalPath) {
                let lower = storagePath.lowercased()
                if let existing = result[lower] {
                    if entry.lastUsedAt > existing { result[lower] = entry.lastUsedAt }
                } else {
                    result[lower] = entry.lastUsedAt
                }
            }
        }
        return result
    }

    func recentlyOpenedNotePaths(within interval: TimeInterval = 3600, now: Date = Date()) -> Set<String> {
        let cutoff = now.addingTimeInterval(-interval)
        return Set(recentlyOpenedNoteDates().compactMap { $0.value >= cutoff ? $0.key : nil })
    }
}
