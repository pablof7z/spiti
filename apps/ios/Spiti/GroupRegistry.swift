import Foundation

enum GroupSwitchError: LocalizedError, Equatable {
    case unsavedDraft
    case workspaceUnavailable
    case alreadyInGroup(String)

    var errorDescription: String? {
        switch self {
        case .unsavedDraft:
            return "Save or resolve your unsaved note before switching groups."
        case .workspaceUnavailable:
            return "Couldn’t open that group’s local storage on this device."
        case .alreadyInGroup(let name):
            return "You’re already in “\(name)”."
        }
    }
}

enum WorkspaceLocation: Codable, Equatable, Hashable {
    case legacyRoot
    case workspace(UUID)

    private enum CodingKeys: String, CodingKey {
        case kind
        case id
    }

    private enum Kind: String, Codable {
        case legacyRoot
        case workspace
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try container.decode(Kind.self, forKey: .kind)
        switch kind {
        case .legacyRoot:
            self = .legacyRoot
        case .workspace:
            let id = try container.decode(UUID.self, forKey: .id)
            self = .workspace(id)
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .legacyRoot:
            try container.encode(Kind.legacyRoot, forKey: .kind)
        case .workspace(let id):
            try container.encode(Kind.workspace, forKey: .kind)
            try container.encode(id, forKey: .id)
        }
    }

    var storageIdentifier: String {
        switch self {
        case .legacyRoot:
            return "legacy-root"
        case .workspace(let id):
            return id.uuidString
        }
    }

    func directory(in storageDirectory: URL) -> URL {
        switch self {
        case .legacyRoot:
            return storageDirectory
        case .workspace(let id):
            return storageDirectory
                .appendingPathComponent("workspaces", isDirectory: true)
                .appendingPathComponent(id.uuidString, isDirectory: true)
        }
    }
}

struct JoinedGroupEntry: Codable, Equatable, Identifiable, Hashable {
    let location: WorkspaceLocation
    let groupID: UUID
    var name: String
    var memberCount: Int
    var lastActiveAt: Date

    var id: String { location.storageIdentifier }
}

struct GroupRegistry: Codable, Equatable {
    static let currentSchemaVersion = 1

    var schemaVersion: Int
    var groups: [JoinedGroupEntry]

    init(schemaVersion: Int = Self.currentSchemaVersion, groups: [JoinedGroupEntry] = []) {
        self.schemaVersion = schemaVersion
        self.groups = groups
    }

    var sortedGroups: [JoinedGroupEntry] {
        groups.sorted { lhs, rhs in
            let order = lhs.name.localizedCaseInsensitiveCompare(rhs.name)
            if order != .orderedSame {
                return order == .orderedAscending
            }
            return lhs.location.storageIdentifier < rhs.location.storageIdentifier
        }
    }

    func entry(forGroupID groupID: UUID) -> JoinedGroupEntry? {
        groups.first { $0.groupID == groupID }
    }

    func entry(forLocation location: WorkspaceLocation) -> JoinedGroupEntry? {
        groups.first { $0.location == location }
    }

    @discardableResult
    mutating func upsert(
        location: WorkspaceLocation,
        groupID: UUID,
        name: String,
        memberCount: Int,
        activatedAt: Date? = nil
    ) -> Bool {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else { return false }
        let normalizedCount = max(0, memberCount)

        if let index = groups.firstIndex(where: { $0.location == location || $0.groupID == groupID }) {
            let existing = groups[index]
            let nextLastActive = activatedAt ?? existing.lastActiveAt
            let updated = JoinedGroupEntry(
                location: location,
                groupID: groupID,
                name: trimmedName,
                memberCount: normalizedCount,
                lastActiveAt: nextLastActive
            )
            if existing == updated {
                return false
            }
            groups[index] = updated
            return true
        }

        groups.append(JoinedGroupEntry(
            location: location,
            groupID: groupID,
            name: trimmedName,
            memberCount: normalizedCount,
            lastActiveAt: activatedAt ?? Date()
        ))
        return true
    }

    mutating func remove(location: WorkspaceLocation) {
        groups.removeAll { $0.location == location }
    }

    func fallbackEntry(excluding location: WorkspaceLocation) -> JoinedGroupEntry? {
        groups
            .filter { $0.location != location }
            .sorted { lhs, rhs in
                if lhs.lastActiveAt != rhs.lastActiveAt {
                    return lhs.lastActiveAt > rhs.lastActiveAt
                }
                let nameOrder = lhs.name.localizedCaseInsensitiveCompare(rhs.name)
                if nameOrder != .orderedSame {
                    return nameOrder == .orderedAscending
                }
                return lhs.location.storageIdentifier < rhs.location.storageIdentifier
            }
            .first
    }
}

struct GroupRegistryStore {
    let url: URL

    init(storageDirectory: URL) {
        self.url = storageDirectory.appendingPathComponent("groups.json")
    }

    init(url: URL) {
        self.url = url
    }

    var exists: Bool {
        FileManager.default.fileExists(atPath: url.path)
    }

    func load() throws -> GroupRegistry {
        do {
            let data = try Data(contentsOf: url)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            return try decoder.decode(GroupRegistry.self, from: data)
        } catch CocoaError.fileReadNoSuchFile {
            return GroupRegistry()
        }
    }

    func save(_ registry: GroupRegistry) throws {
        let directory = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
            attributes: [.protectionKey: FileProtectionType.complete]
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(registry)
        try data.write(to: url, options: [.atomic, .completeFileProtection])
    }
}
