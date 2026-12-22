import Foundation

/// Serializable payload for a pinned TTS29 player pane tab inside Spiti+.
public struct TTS29PanePayload: Codable, Hashable, Sendable {
    public let itemID: String

    public static func canonicalItemID(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    public init(itemID: String) {
        self.itemID = Self.canonicalItemID(itemID)
    }

    public func encodedJSON() -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(self),
              let json = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return json
    }

    public static func decode(from json: String) -> TTS29PanePayload? {
        guard let data = json.data(using: .utf8),
              let decoded = try? JSONDecoder().decode(TTS29PanePayload.self, from: data) else {
            return nil
        }
        return TTS29PanePayload(itemID: decoded.itemID)
    }
}
