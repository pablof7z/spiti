import Foundation

enum UserProfileError: LocalizedError, Equatable {
    case invalidDisplayName
    case invalidAvatar

    var errorDescription: String? {
        switch self {
        case .invalidDisplayName:
            return "Enter a valid display name."
        case .invalidAvatar:
            return "Couldn’t use that photo. Try another image."
        }
    }
}

struct UserProfile: Equatable {
    static let maxAvatarBytes = 128 * 1024

    var displayName: String
    var avatarData: Data?

    init(displayName: String = "", avatarData: Data? = nil) {
        self.displayName = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        if let avatarData, !avatarData.isEmpty, avatarData.count <= Self.maxAvatarBytes {
            self.avatarData = avatarData
        } else {
            self.avatarData = nil
        }
    }
}

struct UserProfileStore {
    private struct Metadata: Codable {
        static let currentSchemaVersion = 1

        var schemaVersion: Int
        var displayName: String
    }

    let storageDirectory: URL
    let metadataURL: URL
    let avatarURL: URL

    init(storageDirectory: URL) {
        self.storageDirectory = storageDirectory
        self.metadataURL = storageDirectory.appendingPathComponent("profile.json")
        self.avatarURL = storageDirectory.appendingPathComponent("profile-avatar.jpg")
    }

    var exists: Bool {
        FileManager.default.fileExists(atPath: metadataURL.path)
            || FileManager.default.fileExists(atPath: avatarURL.path)
    }

    func load() -> UserProfile {
        let name: String
        if let data = try? Data(contentsOf: metadataURL),
           let decoded = try? JSONDecoder().decode(Metadata.self, from: data) {
            name = decoded.displayName
        } else {
            name = ""
        }
        let avatar = try? Data(contentsOf: avatarURL)
        return UserProfile(displayName: name, avatarData: avatar)
    }

    func saveDisplayName(_ name: String) throws {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.utf8.count <= NotesInvite.maxNameUTF8Bytes else {
            throw UserProfileError.invalidDisplayName
        }
        try ensureDirectory()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let payload = Metadata(schemaVersion: Metadata.currentSchemaVersion, displayName: trimmed)
        let data = try encoder.encode(payload)
        try data.write(to: metadataURL, options: [.atomic, .completeFileProtection])
    }

    func saveAvatarData(_ data: Data?) throws {
        if let data {
            guard !data.isEmpty, data.count <= UserProfile.maxAvatarBytes else {
                throw UserProfileError.invalidAvatar
            }
            try ensureDirectory()
            try data.write(to: avatarURL, options: [.atomic, .completeFileProtection])
        } else if FileManager.default.fileExists(atPath: avatarURL.path) {
            try FileManager.default.removeItem(at: avatarURL)
        }
    }

    /// One-time migration from a legacy per-workspace `display-name` file into the unified profile.
    @discardableResult
    func migrateLegacyDisplayNameIfNeeded(from workspaceDirectory: URL) -> UserProfile {
        let existing = load()
        guard existing.displayName.isEmpty else { return existing }
        let legacyURL = workspaceDirectory.appendingPathComponent("display-name")
        guard let raw = try? String(contentsOf: legacyURL, encoding: .utf8) else {
            return existing
        }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.utf8.count <= NotesInvite.maxNameUTF8Bytes else {
            return existing
        }
        try? saveDisplayName(trimmed)
        return load()
    }

    private func ensureDirectory() throws {
        try FileManager.default.createDirectory(
            at: storageDirectory,
            withIntermediateDirectories: true,
            attributes: [.protectionKey: FileProtectionType.complete]
        )
    }
}
