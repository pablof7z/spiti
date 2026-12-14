import Foundation

struct PersonalViewsSnapshot: Codable, Equatable {
    static let currentVersion = 1

    var version: Int = Self.currentVersion
    var views: [SavedView] = []
}

/// Manages strictly local per-device, per-group personal saved views ("Pin for me"),
/// persisted atomically alongside `seen-versions.json` in `<rootDirectory>/personal-views.json`.
final class PersonalViewsStore {
    private let fileURL: URL
    private(set) var snapshot: PersonalViewsSnapshot

    init(rootDirectory: URL) {
        self.fileURL = rootDirectory.appendingPathComponent("personal-views.json", isDirectory: false)
        self.snapshot = Self.load(from: fileURL)
    }

    var views: [SavedView] {
        snapshot.views.sorted {
            if $0.order != $1.order { return $0.order < $1.order }
            return $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending
        }
    }

    @discardableResult
    func upsert(_ view: SavedView) -> [SavedView] {
        _ = try? upsertThrowing(view)
        return views
    }

    @discardableResult
    func upsertThrowing(_ view: SavedView) throws -> [SavedView] {
        var personal = view
        personal.scope = .personal
        var updated = snapshot
        if let idx = updated.views.firstIndex(where: { $0.id == personal.id }) {
            updated.views[idx] = personal
        } else {
            if personal.order == 0, !updated.views.isEmpty {
                personal.order = (updated.views.map(\.order).max() ?? -1) + 1
            }
            updated.views.append(personal)
        }
        try persistIfChangedThrowing(updated)
        return views
    }

    @discardableResult
    func delete(id: String) -> [SavedView] {
        var updated = snapshot
        updated.views.removeAll { $0.id == id }
        persistIfChanged(updated)
        return views
    }

    @discardableResult
    func setViews(_ newViews: [SavedView]) -> [SavedView] {
        var updated = snapshot
        updated.views = newViews.enumerated().map { index, item in
            var copy = item
            copy.scope = .personal
            copy.order = index
            return copy
        }
        persistIfChanged(updated)
        return views
    }

    @discardableResult
    private func persistIfChanged(_ updated: PersonalViewsSnapshot) -> Bool {
        (try? persistIfChangedThrowing(updated)) ?? false
    }

    @discardableResult
    private func persistIfChangedThrowing(_ updated: PersonalViewsSnapshot) throws -> Bool {
        guard updated != snapshot else { return false }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(updated)
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try data.write(to: fileURL, options: [.atomic, .completeFileProtection])
        snapshot = updated
        return true
    }

    private static func load(from url: URL) -> PersonalViewsSnapshot {
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode(PersonalViewsSnapshot.self, from: data)
        else {
            return PersonalViewsSnapshot()
        }
        return decoded
    }
}
