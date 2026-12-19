import Foundation
import SpitiPluginKit

/// Device-local TTS29 settings (`groupID` & `blossomURLs` in `UserDefaults`; `relay` & `nsec` from shared `SpitiLocalStore`).
@MainActor
public final class TTS29LocalSettingsStore: ObservableObject {
    public static let shared = TTS29LocalSettingsStore()

    private enum Keys {
        static let groupID = "spiti.tts29.groupID"
        static let blossomURLs = "spiti.tts29.blossomURLs"
    }

    private let defaults: UserDefaults

    @Published public var groupID: String
    @Published public var blossomURLsText: String

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.groupID = defaults.string(forKey: Keys.groupID) ?? ""
        self.blossomURLsText = defaults.string(forKey: Keys.blossomURLs) ?? ""
    }

    public var parsedBlossomURLs: [String] {
        blossomURLsText
            .split(whereSeparator: { $0 == "\n" || $0 == "," })
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    public func save(
        groupID: String,
        blossomURLsText: String,
        context: any PluginHostContext
    ) throws {
        let trimmedGroup = groupID.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedBlossom = blossomURLsText.trimmingCharacters(in: .whitespacesAndNewlines)

        let payload = LocalConfigPayload(
            relay: context.localStore.string(forKey: SpitiLocalStore.Keys.nostrRelay),
            groupID: trimmedGroup.isEmpty ? nil : trimmedGroup,
            nsec: context.localStore.secret(forKey: SpitiLocalStore.Keys.nostrNsec),
            blossomURLs: trimmedBlossom
                .split(whereSeparator: { $0 == "\n" || $0 == "," })
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        let data = try encoder.encode(payload)
        let json = String(data: data, encoding: .utf8) ?? "{}"
        try context.setPluginLocalConfig(pluginID: "tts29", configJSON: json)

        defaults.set(trimmedGroup, forKey: Keys.groupID)
        defaults.set(trimmedBlossom, forKey: Keys.blossomURLs)

        self.groupID = trimmedGroup
        self.blossomURLsText = trimmedBlossom
    }

    public func syncToRust(context: any PluginHostContext) throws {
        let trimmedGroup = groupID.trimmingCharacters(in: .whitespacesAndNewlines)
        let payload = LocalConfigPayload(
            relay: context.localStore.string(forKey: SpitiLocalStore.Keys.nostrRelay),
            groupID: trimmedGroup.isEmpty ? nil : trimmedGroup,
            nsec: context.localStore.secret(forKey: SpitiLocalStore.Keys.nostrNsec),
            blossomURLs: parsedBlossomURLs
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        let data = try encoder.encode(payload)
        let json = String(data: data, encoding: .utf8) ?? "{}"
        try context.setPluginLocalConfig(pluginID: "tts29", configJSON: json)
    }

    private struct LocalConfigPayload: Encodable {
        let relay: String?
        let groupID: String?
        let nsec: String?
        let blossomURLs: [String]

        enum CodingKeys: String, CodingKey {
            case relay, nsec
            case groupID = "group_id"
            case blossomURLs = "blossom_urls"
        }
    }
}
