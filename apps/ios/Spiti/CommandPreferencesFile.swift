import Foundation

/// Stores command definitions and their shortcut overrides in a single durable snapshot.
enum CommandPreferencesFile {
    static let storageKey = "spiti.keymap.v2"

    private struct PersistedPayload: Codable {
        struct OverrideRecord: Codable {
            let target: CommandTarget
            let override: KeymapOverride
        }
        var overrides: [OverrideRecord]
        var presets: [LauncherPreset]
        var pipelines: [CommandPipeline]?
    }

    static func load(from defaults: UserDefaults) -> (overrides: [CommandTarget: KeymapOverride], presets: [LauncherPreset], pipelines: [CommandPipeline]) {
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

    static func save(
        overrides: [CommandTarget: KeymapOverride],
        presets: [LauncherPreset],
        pipelines: [CommandPipeline],
        to defaults: UserDefaults
    ) {
        if overrides.isEmpty && presets.isEmpty && pipelines.isEmpty {
            defaults.removeObject(forKey: storageKey)
            return
        }
        let records = overrides
            .map { PersistedPayload.OverrideRecord(target: $0.key, override: $0.value) }
            .sorted { $0.target.storageID < $1.target.storageID }
        let payload = PersistedPayload(overrides: records, presets: presets, pipelines: pipelines)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        if let data = try? encoder.encode(payload) {
            defaults.set(data, forKey: storageKey)
        }
    }
}
