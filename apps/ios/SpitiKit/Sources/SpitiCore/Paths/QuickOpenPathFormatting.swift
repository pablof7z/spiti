import Foundation

public enum QuickOpenPathFormatting {
    /// Normalizes a logical path for canonical filter comparison: trimmed, lowercase,
    /// no trailing slash, guaranteed leading `/` (root is `"/"`).
    /// Never strips `.md` — literal `.md` logical paths like `/projects/workout.md` stay intact.
    public static func normalizedFilterPath(_ raw: String) -> String {
        CanonicalLogicalPath(raw).rawValue
    }

    /// Normalizes a logical path or query for case-preserving fuzzy matching:
    /// trims whitespace and leading/trailing slashes without stripping literal `.md`.
    public static func normalizedMatchPath(_ raw: String) -> String {
        raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }

    /// Formats a user-typed path into a valid workspace `.md` path while preserving typed uppercase
    /// (e.g. `"projects/spiti"` -> `"projects/spiti.md"`, `"trips/Crete Plan"` -> `"trips/Crete-Plan.md"`).
    public static func normalizedCreatePath(from rawInput: String) -> String? {
        var text = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        // Support `>` as path separator just like smooth-new-file.
        text = text.replacingOccurrences(of: #" *-*> *"#, with: "/", options: .regularExpression)
        text = text.replacingOccurrences(of: #" */ *"#, with: "/", options: .regularExpression)
        text = String(text.drop(while: { $0 == "/" }))
        guard !text.isEmpty else { return nil }

        let endsWithSlash = text.hasSuffix("/")
        var parts = text.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        if endsWithSlash {
            parts.removeLast()
        }

        let illegal = CharacterSet(charactersIn: "\\:*?\"<>|\0")
        var cleaned: [String] = []
        for part in parts {
            let trimmed = part.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, trimmed != ".", trimmed != ".." else { return nil }
            guard trimmed.rangeOfCharacter(from: illegal) == nil else { return nil }
            let hyphenated = trimmed.replacingOccurrences(of: #"\s+"#, with: "-", options: .regularExpression)
            guard !hyphenated.isEmpty, !hyphenated.hasPrefix(".") else { return nil }
            cleaned.append(hyphenated)
        }

        guard !cleaned.isEmpty else { return nil }
        return cleaned.joined(separator: "/") + ".md"
    }

    /// Human-readable title for the initial `# Heading` of a newly created note.
    public static func initialTitle(forNotePath path: String) -> String {
        WorkspacePath.fileStem(for: path, in: .empty)
            .replacingOccurrences(of: "-", with: " ")
            .replacingOccurrences(of: "_", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

public enum AddressFormatting {
    public static func singleLine(_ raw: String) -> String {
        raw
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: ", ")
    }
}
