import Combine
import Foundation

/// Stores command definitions and their shortcut overrides in a single durable snapshot.
@MainActor
final class CommandPreferencesFile: ObservableObject {
    static let shared = CommandPreferencesFile(defaults: SpitiAppPreferences.resolve())
    private let defaults: UserDefaults
    static let storageKey = "spiti.keymap.v2"

    @Published var overrides: [CommandTarget: KeymapOverride]
    @Published var presets: [LauncherPreset]
    let compositeCommands: CompositeCommandRegistry
    var didPersistComposite: (() -> Void)?

    init(defaults: UserDefaults) {
        self.defaults = defaults
        let loaded = Self.load(from: defaults)
        overrides = loaded.overrides
        presets = loaded.presets
        compositeCommands = CompositeCommandRegistry(pipelines: loaded.pipelines)
        compositeCommands.didChange = { [weak self] change in self?.commitCompositeChange(change) }
    }

    private struct PersistedPayload: Codable {
        struct OverrideRecord: Codable {
            let target: CommandTarget
            let override: KeymapOverride
        }
        var overrides: [OverrideRecord]
        var presets: [LauncherPreset]
        var pipelines: [CommandPipeline]?
    }

    private static func load(from defaults: UserDefaults) -> (overrides: [CommandTarget: KeymapOverride], presets: [LauncherPreset], pipelines: [CommandPipeline]) {
        guard let data = defaults.data(forKey: storageKey),
              let payload = try? JSONDecoder().decode(PersistedPayload.self, from: data)
        else {
            return ([:], [], [])
        }
        var map: [CommandTarget: KeymapOverride] = [:]
        map.reserveCapacity(payload.overrides.count)
        for record in payload.overrides {
            map[record.target] = record.override
        }
        return (map, payload.presets, payload.pipelines ?? [])
    }

    func persist() {
        let pipelines = compositeCommands.all
        if overrides.isEmpty && presets.isEmpty && pipelines.isEmpty {
            defaults.removeObject(forKey: Self.storageKey)
            return
        }
        let records = overrides
            .map { PersistedPayload.OverrideRecord(target: $0.key, override: $0.value) }
            .sorted { $0.target.storageID < $1.target.storageID }
        let payload = PersistedPayload(overrides: records, presets: presets, pipelines: pipelines)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        if let data = try? encoder.encode(payload) {
            defaults.set(data, forKey: Self.storageKey)
        }
    }

    func updateShortcutTitle(for target: CommandTarget, title: String) {
        if case .custom(let binding, _, let disposition) = overrides[target] {
            overrides[target] = .custom(binding: binding, lastKnownTitle: title, disposition: disposition)
        }
    }

    private func commitCompositeChange(_ change: CompositeCommandRegistry.Change) {
        switch change {
        case .saved(let pipeline):
            updateShortcutTitle(for: .pipeline(id: pipeline.id), title: pipeline.title)
        case .deleted(let id, let removedDefinition):
            let removedOverride = overrides.removeValue(forKey: .pipeline(id: id)) != nil
            guard removedDefinition || removedOverride else { return }
        case .relocated:
            break
        }
        persist()
        didPersistComposite?()
    }
}
