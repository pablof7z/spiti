import Foundation

/// Strictly local, per-device, per-group persistence for workspace tabs, split-pane trees,
/// sidebar expansion state, and last-active layout selection.
/// Stored atomically under `<rootDirectory>/workspace-layouts/` and never synchronized via `notes-peer`.
final class WorkspaceLayoutStore {
    let rootDirectory: URL
    let layoutsDirectory: URL
    let activeRegistryURL: URL
    private let singleLayoutFileURL: URL

    init(rootDirectory: URL) {
        self.rootDirectory = rootDirectory
        self.layoutsDirectory = rootDirectory.appendingPathComponent("workspace-layouts", isDirectory: true)
        self.activeRegistryURL = rootDirectory.appendingPathComponent("workspace-layout-active.json", isDirectory: false)
        self.singleLayoutFileURL = rootDirectory.appendingPathComponent("workspace-layout.json", isDirectory: false)
    }

    func snapshotURL(for layoutID: WorkspaceLayoutID) -> URL {
        layoutsDirectory.appendingPathComponent("\(layoutID.rawValue).json", isDirectory: false)
    }

    func load(layoutID: WorkspaceLayoutID = .default) -> WorkspaceLayoutSnapshot? {
        if layoutID.isDefault {
            migrateSingleLayoutFileIfNeeded()
        }
        let url = snapshotURL(for: layoutID)
        guard let data = try? Data(contentsOf: url) else { return nil }
        guard let decoded = try? JSONDecoder().decode(WorkspaceLayoutSnapshot.self, from: data),
              (1...WorkspaceLayoutSnapshot.currentVersion).contains(decoded.version),
              !decoded.tabs.isEmpty else {
            return nil
        }
        return decoded
    }

    @discardableResult
    func save(_ snapshot: WorkspaceLayoutSnapshot, layoutID: WorkspaceLayoutID = .default) -> Bool {
        do {
            try saveThrowing(snapshot, layoutID: layoutID)
            return true
        } catch {
            return false
        }
    }

    func saveThrowing(_ snapshot: WorkspaceLayoutSnapshot, layoutID: WorkspaceLayoutID = .default) throws {
        var normalized = snapshot
        normalized.version = WorkspaceLayoutSnapshot.currentVersion
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(normalized)
        try FileManager.default.createDirectory(at: layoutsDirectory, withIntermediateDirectories: true)
        try data.write(to: snapshotURL(for: layoutID), options: [.atomic, .completeFileProtection])
    }

    func deleteSnapshot(for layoutID: WorkspaceLayoutID) {
        guard !layoutID.isDefault else { return }
        try? FileManager.default.removeItem(at: snapshotURL(for: layoutID))
    }

    func loadActiveLayoutID() -> WorkspaceLayoutID {
        guard let data = try? Data(contentsOf: activeRegistryURL),
              let registry = try? JSONDecoder().decode(ActiveLayoutRegistry.self, from: data) else {
            return .default
        }
        return registry.lastActiveLayoutID
    }

    @discardableResult
    func saveActiveLayoutID(_ layoutID: WorkspaceLayoutID) -> Bool {
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(ActiveLayoutRegistry(lastActiveLayoutID: layoutID))
            try FileManager.default.createDirectory(at: rootDirectory, withIntermediateDirectories: true)
            try data.write(to: activeRegistryURL, options: [.atomic, .completeFileProtection])
            return true
        } catch {
            return false
        }
    }

    func persistedLayoutIDs() -> [WorkspaceLayoutID] {
        migrateSingleLayoutFileIfNeeded()
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: layoutsDirectory,
            includingPropertiesForKeys: nil
        ) else {
            return []
        }
        return entries.compactMap { url in
            guard url.pathExtension.lowercased() == "json" else {
                return nil
            }
            let stem = url.deletingPathExtension().lastPathComponent
            return WorkspaceLayoutID(validated: stem)
        }
    }

    func persistedLeafPaneIDs(for layoutID: WorkspaceLayoutID) -> [UUID] {
        guard let snapshot = load(layoutID: layoutID) else { return [] }
        return snapshot.tabs.flatMap { $0.toWorkspaceTab().root.allLeaves.map(\.id) }
    }

    /// Reconciles moved note paths across all persisted layout snapshots on disk (excluding any layout
    /// currently reconciled in memory when `excludingLayoutID` is provided).
    func remapMovedPaths(_ pathMapping: [String: String], excludingLayoutID: WorkspaceLayoutID? = nil) {
        guard !pathMapping.isEmpty else { return }
        let lowerMap = Dictionary(
            pathMapping.map { ($0.key.lowercased(), $0.value) },
            uniquingKeysWith: { _, latest in latest }
        )
        reconcilePersistedSnapshots(excludingLayoutID: excludingLayoutID) { id, selection, webTitle, targetName, changed in
            guard let remapped = selection.remappedForMovedPaths(lowerMap) else {
                return .leaf(id: id, selection: selection, webTitle: webTitle, targetName: targetName)
            }
            changed = true
            return .leaf(id: id, selection: remapped, webTitle: webTitle, targetName: targetName)
        }
    }

    /// Reconciles deleted note paths across all persisted layout snapshots on disk.
    func handleDeletedNotes(
        _ deletedPaths: Set<String>,
        fallbackSelection: WorkspaceSidebarSelection = .empty,
        excludingLayoutID: WorkspaceLayoutID? = nil
    ) {
        guard !deletedPaths.isEmpty else { return }
        let lowerDeleted = Set(deletedPaths.map { $0.lowercased() })
        reconcilePersistedSnapshots(excludingLayoutID: excludingLayoutID) { id, selection, webTitle, targetName, changed in
            guard selection.isDeleted(in: lowerDeleted) else {
                return .leaf(id: id, selection: selection, webTitle: webTitle, targetName: targetName)
            }
            changed = true
            return .leaf(id: id, selection: fallbackSelection, targetName: targetName)
        }
    }

    private func reconcilePersistedSnapshots(
        excludingLayoutID: WorkspaceLayoutID?,
        transformLeaf: (UUID, WorkspaceSidebarSelection, String?, String?, inout Bool) -> PersistedSplitNode
    ) {
        for layoutID in persistedLayoutIDs() where layoutID != excludingLayoutID {
            guard let snapshot = load(layoutID: layoutID) else { continue }
            var changed = false
            let updatedTabs: [PersistedWorkspaceTab] = snapshot.tabs.map { tab in
                let updatedRoot = tab.root.mappingLeaves { id, selection, webTitle, targetName in
                    transformLeaf(id, selection, webTitle, targetName, &changed)
                }
                return PersistedWorkspaceTab(
                    id: tab.id,
                    activePaneID: tab.activePaneID,
                    root: updatedRoot
                )
            }
            if changed {
                let updated = WorkspaceLayoutSnapshot(
                    activeTabID: snapshot.activeTabID,
                    tabs: updatedTabs,
                    expandedNodeIDs: snapshot.expandedNodeIDs
                )
                save(updated, layoutID: layoutID)
            }
        }
    }

    private func migrateSingleLayoutFileIfNeeded() {
        let fm = FileManager.default
        let defaultURL = snapshotURL(for: .default)
        guard !fm.fileExists(atPath: defaultURL.path),
              fm.fileExists(atPath: singleLayoutFileURL.path) else {
            return
        }
        guard let data = try? Data(contentsOf: singleLayoutFileURL) else { return }
        do {
            try fm.createDirectory(at: layoutsDirectory, withIntermediateDirectories: true)
            try data.write(to: defaultURL, options: [.atomic, .completeFileProtection])
            try? fm.removeItem(at: singleLayoutFileURL)
        } catch {
            // Preserve original file if directory creation or atomic write failed.
        }
    }
}
