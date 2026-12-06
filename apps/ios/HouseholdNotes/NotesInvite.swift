import Foundation

struct NotesInvite: Equatable {
    static let maxNameUTF8Bytes = 120
    private static let handoff = URL(string: "https://notes-staging.f7z.io/invite")!
    private static let prefix = "peer."
    let token: String

    init(token: String) throws {
        guard (1...2048).contains(token.utf8.count),
              token.utf8.allSatisfy(Self.isURLSafe) else { throw CocoaError(.fileReadCorruptFile) }
        self.token = token
    }

    var link: URL {
        URL(string: Self.handoff.absoluteString + "#" + Self.prefix + token)!
    }

    init?(url: URL) {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.port == nil, parts.user == nil, parts.password == nil, parts.query == nil,
              let fragment = parts.fragment, fragment.hasPrefix(Self.prefix) else { return nil }
        let web = parts.scheme == "https" && parts.host == Self.handoff.host && parts.path == Self.handoff.path
        let app = parts.scheme == "household-notes" && parts.host == "invite" && parts.path.isEmpty
        guard web || app else { return nil }
        try? self.init(token: String(fragment.dropFirst(Self.prefix.count)))
    }

    static func extract(from rawText: String) -> URL? {
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        if let direct = URL(string: trimmed), NotesInvite(url: direct) != nil { return direct }
        let punctuation = CharacterSet(charactersIn: ".,;:!?()\"'<>[]{}")
        for token in trimmed.components(separatedBy: .whitespacesAndNewlines) {
            let cleaned = token.trimmingCharacters(in: punctuation)
            if let candidate = URL(string: cleaned), NotesInvite(url: candidate) != nil { return candidate }
        }
        return nil
    }

    private static func isURLSafe(_ byte: UInt8) -> Bool {
        (65...90).contains(byte) || (97...122).contains(byte) || (48...57).contains(byte) || byte == 45 || byte == 95
    }
}
