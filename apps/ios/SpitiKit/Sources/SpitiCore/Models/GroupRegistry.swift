import Foundation

public enum GroupSwitchError: LocalizedError, Equatable {
    case unsavedDraft
    case workspaceUnavailable
    case alreadyInGroup(String)

    public var errorDescription: String? {
        switch self {
        case .unsavedDraft:
            return "Save or resolve your unsaved note before switching workspaces."
        case .workspaceUnavailable:
            return "Couldn’t open this workspace on this device."
        case .alreadyInGroup(let name):
            return "You’re already in “\(name)”."
        }
    }
}

public enum WorkspaceLocation: Codable, Equatable, Hashable {
    case workspace(UUID)
    case localFolder(String)

    private enum CodingKeys: String, CodingKey {
        case kind
        case id
    }

    private enum Kind: String, Codable {
        case workspace
        case localFolder
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try container.decode(Kind.self, forKey: .kind)
        switch kind {
        case .workspace:
            let id = try container.decode(UUID.self, forKey: .id)
            self = .workspace(id)
        case .localFolder:
            let id = try container.decode(String.self, forKey: .id)
            self = .localFolder(id)
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .workspace(let id):
            try container.encode(Kind.workspace, forKey: .kind)
            try container.encode(id, forKey: .id)
        case .localFolder(let id):
            try container.encode(Kind.localFolder, forKey: .kind)
            try container.encode(id, forKey: .id)
        }
    }

    public var isLocalFolder: Bool {
        if case .localFolder = self { return true }
        return false
    }

    public var localFolderShortID: String? {
        if case .localFolder(let id) = self { return id }
        return nil
    }

    public var storageIdentifier: String {
        switch self {
        case .workspace(let id):
            return id.uuidString
        case .localFolder(let id):
            return "local-\(id)"
        }
    }

    /// Resolves the workspace metadata directory (`workspace.sqlite`, layout, searches, blobs).
    /// Local folder workspaces store state under `~/.spiti/workspaces/<short-id>/` on Mac Catalyst
    /// (respecting `SPITI_DEV_ISOLATION=1` and `SPITI_WORKSPACES_BASE_DIR`), while staying isolated
    /// inside `storageDirectory` during unit tests and benchmark runs.
    public func directory(in storageDirectory: URL) -> URL {
        switch self {
        case .workspace(let id):
            return storageDirectory
                .appendingPathComponent("workspaces", isDirectory: true)
                .appendingPathComponent(id.uuidString, isDirectory: true)
        case .localFolder(let id):
            #if targetEnvironment(macCatalyst)
            let env = ProcessInfo.processInfo.environment
            let isIsolatedRun = env["XCTestConfigurationFilePath"] != nil
                || env["SPITI_BENCHMARK_ISOLATED"] == "1"
            if !isIsolatedRun {
                let base: URL
                if let override = env["SPITI_WORKSPACES_BASE_DIR"]?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !override.isEmpty {
                    base = URL(fileURLWithPath: (override as NSString).expandingTildeInPath, isDirectory: true)
                } else {
                    let home = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
                    base = env["SPITI_DEV_ISOLATION"] == "1"
                        ? home.appendingPathComponent(".spiti/dev", isDirectory: true)
                        : home.appendingPathComponent(".spiti", isDirectory: true)
                }
                return base
                    .appendingPathComponent("workspaces", isDirectory: true)
                    .appendingPathComponent(id, isDirectory: true)
            }
            #endif
            return storageDirectory
                .appendingPathComponent("local-workspaces", isDirectory: true)
                .appendingPathComponent(id, isDirectory: true)
        }
    }
}

public struct JoinedGroupEntry: Codable, Equatable, Identifiable, Hashable {
    public let location: WorkspaceLocation
    public var groupID: UUID?
    public var name: String
    public var memberCount: Int
    public var lastActiveAt: Date
    public var localFolderPath: String?

    public var id: String { location.storageIdentifier }
    public var isLocalOnly: Bool { groupID == nil }
    public var isSynced: Bool { groupID != nil }

    public init(
        location: WorkspaceLocation,
        groupID: UUID? = nil,
        name: String,
        memberCount: Int = 0,
        lastActiveAt: Date = Date(),
        localFolderPath: String? = nil
    ) {
        self.location = location
        self.groupID = groupID
        self.name = name
        self.memberCount = memberCount
        self.lastActiveAt = lastActiveAt
        self.localFolderPath = localFolderPath
    }
}

private struct LossyJoinedGroupEntry: Decodable {
    let value: JoinedGroupEntry?

    init(from decoder: Decoder) throws {
        do {
            value = try JoinedGroupEntry(from: decoder)
        } catch {
            value = nil
        }
    }
}

public struct GroupRegistry: Codable, Equatable {
    public static let currentSchemaVersion = 1

    @MainActor
    public static var activeGroupsProvider: (@MainActor () -> [JoinedGroupEntry])?

    @MainActor
    public static var activeGroups: [JoinedGroupEntry] {
        activeGroupsProvider?() ?? []
    }

    public var schemaVersion: Int
    public var groups: [JoinedGroupEntry]

    private enum CodingKeys: String, CodingKey {
        case schemaVersion
        case groups
    }

    public init(schemaVersion: Int = Self.currentSchemaVersion, groups: [JoinedGroupEntry] = []) {
        self.schemaVersion = schemaVersion
        self.groups = groups
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.schemaVersion = try container.decode(Int.self, forKey: .schemaVersion)
        var groupsContainer = try container.nestedUnkeyedContainer(forKey: .groups)
        var decodedGroups: [JoinedGroupEntry] = []
        while !groupsContainer.isAtEnd {
            if let entry = try groupsContainer.decode(LossyJoinedGroupEntry.self).value {
                decodedGroups.append(entry)
            }
        }
        self.groups = decodedGroups
    }

    public var sortedGroups: [JoinedGroupEntry] {
        groups.sorted { lhs, rhs in
            let order = lhs.name.localizedCaseInsensitiveCompare(rhs.name)
            if order != .orderedSame {
                return order == .orderedAscending
            }
            return lhs.location.storageIdentifier < rhs.location.storageIdentifier
        }
    }

    public func entry(forGroupID groupID: UUID) -> JoinedGroupEntry? {
        groups.first { $0.groupID == groupID }
    }

    /// Resolves a canonical `SpitiWorkspaceAddress` (`local` or workspace slug like `personal`).
    /// Returns `nil` when no registered workspace matches (never falls back to another workspace).
    public func entry(forWorkspaceAddress address: SpitiWorkspaceAddress) -> JoinedGroupEntry? {
        switch address {
        case .defaultLocal:
            return groups.first { $0.isLocalOnly && !$0.location.isLocalFolder }
        case .slug:
            return groups.first {
                !$0.isLocalOnly && SpitiWorkspaceAddress.forWorkspaceName($0.name) == address
            }
        }
    }

    public func entry(matching deepLink: SpitiNoteDeepLink) -> JoinedGroupEntry? {
        entry(forWorkspaceAddress: deepLink.workspaceAddress)
    }

    public func entry(forLocation location: WorkspaceLocation) -> JoinedGroupEntry? {
        groups.first { $0.location == location }
    }

    /// Finds the entry whose canonical `localFolderPath` is the longest path-component prefix
    /// of `canonicalPath`. Returns `(entry, relativeSubpath)` where `relativeSubpath` is `nil`
    /// when `canonicalPath` equals the workspace root.
    public func matchEnclosingLocalFolder(for canonicalPath: String) -> (JoinedGroupEntry, String?)? {
        let targetComponents = URL(fileURLWithPath: canonicalPath).standardizedFileURL.pathComponents
        var best: (JoinedGroupEntry, Int, String?)? = nil
        for entry in groups {
            guard let rawRoot = entry.localFolderPath, !rawRoot.isEmpty else { continue }
            let rootComponents = URL(fileURLWithPath: rawRoot).standardizedFileURL.pathComponents
            guard targetComponents.count >= rootComponents.count,
                  Array(targetComponents.prefix(rootComponents.count)) == rootComponents else {
                continue
            }
            let suffix = targetComponents.dropFirst(rootComponents.count)
            let relative = suffix.isEmpty ? nil : suffix.joined(separator: "/")
            if best == nil || rootComponents.count > best!.1 {
                best = (entry, rootComponents.count, relative)
            }
        }
        return best.map { ($0.0, $0.2) }
    }

    @discardableResult
    public mutating func upsert(
        location: WorkspaceLocation,
        groupID: UUID?,
        name: String,
        memberCount: Int,
        localFolderPath: String? = nil,
        activatedAt: Date? = nil
    ) -> Bool {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else { return false }
        let normalizedCount = max(0, memberCount)

        if let index = groups.firstIndex(where: {
            $0.location == location || (groupID != nil && $0.groupID == groupID)
        }) {
            let existing = groups[index]
            let nextLastActive = activatedAt ?? existing.lastActiveAt
            let updated = JoinedGroupEntry(
                location: location,
                groupID: groupID ?? existing.groupID,
                name: trimmedName,
                memberCount: normalizedCount,
                lastActiveAt: nextLastActive,
                localFolderPath: localFolderPath ?? existing.localFolderPath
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
            lastActiveAt: activatedAt ?? Date(),
            localFolderPath: localFolderPath
        ))
        return true
    }

    public mutating func remove(location: WorkspaceLocation) {
        groups.removeAll { $0.location == location }
    }

    public func fallbackEntry(excluding location: WorkspaceLocation) -> JoinedGroupEntry? {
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

public struct GroupRegistryStore {
    public let url: URL

    public init(storageDirectory: URL) {
        self.url = storageDirectory.appendingPathComponent("groups.json")
    }

    public init(url: URL) {
        self.url = url
    }

    public var exists: Bool {
        FileManager.default.fileExists(atPath: url.path)
    }

    public func load() throws -> GroupRegistry {
        do {
            let data = try Data(contentsOf: url)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            return try decoder.decode(GroupRegistry.self, from: data)
        } catch CocoaError.fileReadNoSuchFile {
            return GroupRegistry()
        }
    }

    public func save(_ registry: GroupRegistry) throws {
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
