import Foundation
import TTS29PlaybackUI

public struct TTS29InboxPayload: Codable, Sendable {
    public let relay: String
    public let groupID: String
    public let signedInPubkey: String?
    public let blossomURLs: [String]
    public let items: [SpokenItem]

    enum CodingKeys: String, CodingKey {
        case relay, items
        case groupID = "group_id"
        case signedInPubkey = "signed_in_pubkey"
        case blossomURLs = "blossom_urls"
    }
}

public struct TTS29ItemPayload: Codable, Sendable {
    public let relay: String
    public let groupID: String
    public let signedInPubkey: String?
    public let blossomURLs: [String]
    public let item: SpokenItem

    enum CodingKeys: String, CodingKey {
        case relay, item
        case groupID = "group_id"
        case signedInPubkey = "signed_in_pubkey"
        case blossomURLs = "blossom_urls"
    }
}

public struct TTS29LatestUnheardResult: Codable, Sendable {
    public let itemID: String?
    public let title: String?

    enum CodingKeys: String, CodingKey {
        case title
        case itemID = "item_id"
    }
}

public struct TTS29MountOptions: Codable, Equatable, Sendable {
    public var relay: String?
    public var groupID: String?
    public var blossomURLs: [String]
    public var includeArchived: Bool

    enum CodingKeys: String, CodingKey {
        case relay
        case groupID = "group_id"
        case blossomURLs = "blossom_urls"
        case includeArchived = "include_archived"
    }

    public init(
        relay: String? = nil,
        groupID: String? = nil,
        blossomURLs: [String] = [],
        includeArchived: Bool = false
    ) {
        self.relay = relay
        self.groupID = groupID
        self.blossomURLs = blossomURLs
        self.includeArchived = includeArchived
    }

    public static func decode(from json: String) -> TTS29MountOptions {
        guard let data = json.data(using: .utf8),
              let decoded = try? JSONDecoder().decode(TTS29MountOptions.self, from: data) else {
            return TTS29MountOptions()
        }
        return decoded
    }

    public func encodeJSON() -> String {
        guard let data = try? JSONEncoder().encode(self),
              let json = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return json
    }
}
