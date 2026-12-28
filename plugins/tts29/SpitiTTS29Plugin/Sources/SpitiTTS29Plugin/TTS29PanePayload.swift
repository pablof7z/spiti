import Foundation

/// Serializable payload for a pinned TTS29 player pane tab inside Spiti+.
public struct TTS29PanePayload: Codable, Hashable, Sendable {
    public let itemID: String

    private enum CodingKeys: String, CodingKey {
        case itemID
    }

    public static func canonicalItemID(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    public init(itemID: String) {
        self.itemID = Self.canonicalItemID(itemID)
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let raw = try container.decode(String.self, forKey: .itemID)
        self.itemID = Self.canonicalItemID(raw)
    }
}
