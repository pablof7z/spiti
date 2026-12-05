import Foundation

struct NotesInvite: Codable, Equatable {
    static let stagingOrigin = URL(string: "https://notes-staging.f7z.io")!
    static let scheme = "household-notes"
    static let maxNameUTF8Bytes = 240
    let name: String
    let credential: String

    init?(name: String, credential: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.utf8.count <= Self.maxNameUTF8Bytes,
              credential.utf8.count == 43,
              credential.utf8.allSatisfy(Self.isURLSafe) else { return nil }
        self.name = name
        self.credential = credential
    }

    static func extract(from rawText: String) -> URL? {
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        if let direct = URL(string: trimmed), NotesInvite(url: direct) != nil {
            return direct
        }
        let punctuation = CharacterSet(charactersIn: ".,;:!?()\"'<>[]{}")
        for token in trimmed.components(separatedBy: .whitespacesAndNewlines) where !token.isEmpty {
            let cleaned = token.trimmingCharacters(in: punctuation)
            if let candidate = URL(string: cleaned), NotesInvite(url: candidate) != nil {
                return candidate
            }
        }
        return nil
    }

    var link: URL? {
        guard let data = try? JSONEncoder().encode(self),
              var parts = URLComponents(url: Self.stagingOrigin, resolvingAgainstBaseURL: false) else { return nil }
        parts.path = "/invite"
        parts.fragment = "v1." + data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        return parts.url
    }

    init?(url: URL) {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.port == nil, parts.user == nil, parts.password == nil, parts.query == nil,
              let fragment = parts.fragment, fragment.hasPrefix("v1.") else { return nil }
        let httpsInvite = parts.scheme == "https" && parts.host == Self.stagingOrigin.host && parts.path == "/invite"
        let appInvite = parts.scheme == Self.scheme && parts.host == "invite" && parts.path.isEmpty
        guard httpsInvite || appInvite else { return nil }
        let payload = fragment.dropFirst(3)
        guard !payload.isEmpty, payload.utf8.count <= 2048, payload.utf8.allSatisfy(Self.isURLSafe) else { return nil }
        var base64 = payload.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        base64 += String(repeating: "=", count: (4 - base64.utf8.count % 4) % 4)
        guard let bytes = Data(base64Encoded: base64), let decoded = try? JSONDecoder().decode(Self.self, from: bytes)
        else { return nil }
        self.init(name: decoded.name, credential: decoded.credential)
    }

    private static func isURLSafe(_ byte: UInt8) -> Bool {
        (65...90).contains(byte) || (97...122).contains(byte) || (48...57).contains(byte) || byte == 45 || byte == 95
    }
}
