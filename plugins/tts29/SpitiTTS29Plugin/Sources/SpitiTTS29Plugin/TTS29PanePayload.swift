import Foundation

/// Serializable payload for a pinned TTS29 player pane tab inside Spiti+.
public struct TTS29PanePayload: Codable, Hashable, Sendable {
    public let itemID: String

    public init(itemID: String) {
        self.itemID = itemID
    }

    public func encodedJSON() -> String {
        guard let data = try? JSONEncoder().encode(self),
              let json = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return json
    }

    public static func decode(from json: String) -> TTS29PanePayload? {
        guard let data = json.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(TTS29PanePayload.self, from: data)
    }
}
