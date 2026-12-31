import Foundation
import NotesPeer

/// Typed UniFFI boundary for per-path `.settings.json` reads and writes on `LocalNotes`.
public enum PathSettingsBridge {
    public static func loadAll(from notes: LocalNotes) -> [String: SettingsNode] {
        let rawPathSettings = (try? notes.pathSettings()) ?? [:]
        var decoded: [String: SettingsNode] = [:]
        decoded.reserveCapacity(rawPathSettings.count)
        for (path, json) in rawPathSettings {
            if let node = SettingsNode.fromJSON(json), !node.isEmpty {
                decoded[path] = node
            }
        }
        return decoded
    }

    public static func save(path: String, node: SettingsNode?, to notes: LocalNotes) throws {
        try notes.setPathSettings(
            path: path,
            settingsJson: node?.jsonString()
        )
    }
}

private extension SettingsNode {
    func jsonString() -> String? {
        guard !isEmpty else { return nil }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(SettingsJSONValue.object(raw)) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func fromJSON(_ string: String) -> SettingsNode? {
        guard let data = string.data(using: .utf8),
              let decoded = try? JSONDecoder().decode(SettingsJSONValue.self, from: data),
              case .object(let map) = decoded
        else {
            return nil
        }
        return SettingsNode(raw: map)
    }
}
