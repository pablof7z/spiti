import Combine
import Foundation
import SpitiCore

/// Stores personal shortcut overrides and navigation modifiers in UserDefaults.
@MainActor
final class CommandPreferencesFile: ObservableObject {
    static let shared = CommandPreferencesFile(defaults: SpitiAppPreferences.resolve())
    private let defaults: UserDefaults
    static let storageKey = "spiti.keymap.v2"
    static let navigationModifiersStorageKey = "spiti.navigationModifierMap.v1"

    @Published var overrides: [CommandTarget: KeymapOverride]

    init(defaults: UserDefaults) {
        self.defaults = defaults
        overrides = Self.load(from: defaults)
    }

    private struct OverrideRecord: Codable {
        let target: CommandTarget
        let override: KeymapOverride
    }

    private struct DecodedPayload: Decodable {
        var overrides: [LossyElement<OverrideRecord>]?
    }

    private struct EncodedPayload: Encodable {
        var overrides: [OverrideRecord]
    }

    private static func load(from defaults: UserDefaults) -> [CommandTarget: KeymapOverride] {
        guard let data = defaults.data(forKey: storageKey),
              let payload = try? JSONDecoder().decode(DecodedPayload.self, from: data)
        else {
            return [:]
        }
        let validOverrides = (payload.overrides ?? []).compactMap(\.value)
        var map: [CommandTarget: KeymapOverride] = [:]
        map.reserveCapacity(validOverrides.count)
        for record in validOverrides {
            map[record.target] = record.override
        }
        return map
    }

    func persist() {
        if overrides.isEmpty {
            defaults.removeObject(forKey: Self.storageKey)
            return
        }
        let records = overrides
            .map { OverrideRecord(target: $0.key, override: $0.value) }
            .sorted { $0.target.storageID < $1.target.storageID }
        let payload = EncodedPayload(overrides: records)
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
