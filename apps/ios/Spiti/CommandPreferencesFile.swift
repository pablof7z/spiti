import Combine
import Foundation

/// Stores saved command definitions and shortcut overrides in a single durable snapshot.
@MainActor
final class CommandPreferencesFile: ObservableObject {
    static let shared = CommandPreferencesFile(defaults: SpitiAppPreferences.resolve())
    private let defaults: UserDefaults
    static let storageKey = "spiti.keymap.v2"
    static let navigationModifiersStorageKey = "spiti.navigationModifierMap.v1"

    @Published var overrides: [CommandTarget: KeymapOverride]
    let compositeCommands: CompositeCommandRegistry
    var didPersistComposite: (() -> Void)?

    init(defaults: UserDefaults) {
        self.defaults = defaults
        let loaded = Self.load(from: defaults)
        overrides = loaded.overrides
        compositeCommands = CompositeCommandRegistry(pipelines: loaded.pipelines)
        compositeCommands.didChange = { [weak self] change in self?.commitCompositeChange(change) }
    }

    private struct OverrideRecord: Codable {
        let target: CommandTarget
        let override: KeymapOverride
    }

    private struct DecodedPayload: Decodable {
        var overrides: [LossyElement<OverrideRecord>]?
        var pipelines: [LossyElement<CommandPipeline>]?
    }

    private struct EncodedPayload: Encodable {
        var overrides: [OverrideRecord]
        var pipelines: [CommandPipeline]
    }

    private static func load(from defaults: UserDefaults) -> (overrides: [CommandTarget: KeymapOverride], pipelines: [CommandPipeline]) {
        guard let data = defaults.data(forKey: storageKey),
              let payload = try? JSONDecoder().decode(DecodedPayload.self, from: data)
        else {
            return ([:], [])
        }
        let validOverrides = (payload.overrides ?? []).compactMap(\.value)
        var map: [CommandTarget: KeymapOverride] = [:]
        map.reserveCapacity(validOverrides.count)
        for record in validOverrides {
            map[record.target] = record.override
        }
        let pipelines = (payload.pipelines ?? []).compactMap(\.value)
        return (map, pipelines)
    }

    func persist() {
        let pipelines = compositeCommands.all
        if overrides.isEmpty && pipelines.isEmpty {
            defaults.removeObject(forKey: Self.storageKey)
            return
        }
        let records = overrides
            .map { OverrideRecord(target: $0.key, override: $0.value) }
            .sorted { $0.target.storageID < $1.target.storageID }
        let payload = EncodedPayload(overrides: records, pipelines: pipelines)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        if let data = try? encoder.encode(payload) {
            defaults.set(data, forKey: Self.storageKey)
        }
    }

    func updateShortcutTitle(for target: CommandTarget, title: String) {
        if case .custom(let binding, _) = overrides[target] {
            overrides[target] = .custom(binding: binding, lastKnownTitle: title)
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

    static func loadNavigationModifiers(from defaults: UserDefaults) -> NavigationModifierMap {
        guard let data = defaults.data(forKey: navigationModifiersStorageKey),
              let decoded = try? JSONDecoder().decode(NavigationModifierMap.self, from: data)
        else {
            return .defaults
        }
        return decoded
    }

    static func saveNavigationModifiers(_ map: NavigationModifierMap, to defaults: UserDefaults) {
        if map == .defaults {
            defaults.removeObject(forKey: navigationModifiersStorageKey)
            return
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        if let data = try? encoder.encode(map) {
            defaults.set(data, forKey: navigationModifiersStorageKey)
        }
    }
}
