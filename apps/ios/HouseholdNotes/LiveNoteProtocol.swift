import Foundation

struct LiveRange: Codable, Equatable {
    let revision: Int
    let start: Int
    let end: Int
}

struct LivePresence: Encodable, Equatable {
    var editing = false
    var range: LiveRange?

    enum CodingKeys: String, CodingKey { case type, editing, range }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode("presence", forKey: .type)
        try container.encode(editing, forKey: .editing)
        try container.encode(range, forKey: .range)
    }
}

struct LiveJoin: Encodable {
    let type = "join"
    let noteID: UUID
    let name: String

    static func presentationName(_ value: String) -> String {
        let cleaned = value.components(separatedBy: .controlCharacters.union(.newlines))
            .joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        var prefix = ""
        var byteCount = 0
        for character in cleaned {
            let count = String(character).utf8.count
            guard byteCount + count <= 240 else { break }
            prefix.append(character)
            byteCount += count
        }
        let name = prefix.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? "Someone" : name
    }
}

struct LivePeer: Decodable, Equatable, Identifiable {
    let peerID: UUID
    let name: String
    let editing: Bool
    let range: LiveRange?
    let leaseMS: Int

    var id: UUID { peerID }
}

enum LiveEvent: Decodable {
    case joined(peerID: UUID, revision: Int)
    case peer(LivePeer)
    case departed(UUID)
    case changed(Int)

    private enum Key: String, CodingKey { case type, peerID, revision }
    private enum Kind: String, Decodable { case joined, peer, departed, changed }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: Key.self)
        switch try fields.decode(Kind.self, forKey: .type) {
        case .joined:
            self = .joined(peerID: try fields.decode(UUID.self, forKey: .peerID),
                           revision: try fields.decode(Int.self, forKey: .revision))
        case .peer:
            self = .peer(try LivePeer(from: decoder))
        case .departed:
            self = .departed(try fields.decode(UUID.self, forKey: .peerID))
        case .changed:
            self = .changed(try fields.decode(Int.self, forKey: .revision))
        }
    }
}
