import Foundation

/// Strictly local, per-device, per-group persistence for Mac workspace tabs and split-pane trees.
/// Stored atomically alongside `personal-views.json` in `<rootDirectory>/workspace-layout.json`
/// and never synchronized via `notes-peer`.
final class WorkspaceLayoutStore {
    let fileURL: URL

    init(rootDirectory: URL) {
        self.fileURL = rootDirectory.appendingPathComponent("workspace-layout.json", isDirectory: false)
    }

    func load() -> WorkspaceLayoutSnapshot? {
        guard let data = try? Data(contentsOf: fileURL) else { return nil }
        guard let decoded = try? JSONDecoder().decode(WorkspaceLayoutSnapshot.self, from: data),
              decoded.version == WorkspaceLayoutSnapshot.currentVersion,
              !decoded.tabs.isEmpty else {
            return nil
        }
        return decoded
    }

    @discardableResult
    func save(_ snapshot: WorkspaceLayoutSnapshot) -> Bool {
        do {
            try saveThrowing(snapshot)
            return true
        } catch {
            return false
        }
    }

    func saveThrowing(_ snapshot: WorkspaceLayoutSnapshot) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(snapshot)
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try data.write(to: fileURL, options: [.atomic, .completeFileProtection])
    }
}
