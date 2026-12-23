import Foundation

enum AvatarInitials {
    static func from(_ name: String) -> String {
        let tokens = name
            .split(whereSeparator: \.isWhitespace)
            .map { token in
                String(token.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) })
            }
            .filter { !$0.isEmpty }
        guard let first = tokens.first?.first else { return "?" }
        if tokens.count >= 2, let last = tokens.last?.first {
            return String([first, last]).uppercased()
        }
        return String(first).uppercased()
    }
}
