import Foundation
import SpitiExtensionPoints

/// Canonical 4-key filter selections used by `FilterResponse.selections` and `MosaicoMountDraft.selections`.
public struct MosaicoMountFilterSelections: Codable, Equatable, Hashable, Sendable {
    public var includeWorkspaces: [String]
    public var excludeWorkspaces: [String]
    public var includeChannels: [String]
    public var excludeChannels: [String]

    enum CodingKeys: String, CodingKey {
        case includeWorkspaces = "include_workspaces"
        case excludeWorkspaces = "exclude_workspaces"
        case includeChannels = "include_channels"
        case excludeChannels = "exclude_channels"
    }

    public init(
        includeWorkspaces: [String] = [],
        excludeWorkspaces: [String] = [],
        includeChannels: [String] = [],
        excludeChannels: [String] = []
    ) {
        self.includeWorkspaces = includeWorkspaces
        self.excludeWorkspaces = excludeWorkspaces
        self.includeChannels = includeChannels
        self.excludeChannels = excludeChannels
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.includeWorkspaces = try c.decodeIfPresent([String].self, forKey: .includeWorkspaces) ?? []
        self.excludeWorkspaces = try c.decodeIfPresent([String].self, forKey: .excludeWorkspaces) ?? []
        self.includeChannels = try c.decodeIfPresent([String].self, forKey: .includeChannels) ?? []
        self.excludeChannels = try c.decodeIfPresent([String].self, forKey: .excludeChannels) ?? []
    }

    subscript(_ filter: MosaicoMountFilter) -> [String] {
        switch filter {
        case .includeWorkspaces: return includeWorkspaces
        case .excludeWorkspaces: return excludeWorkspaces
        case .includeChannels: return includeChannels
        case .excludeChannels: return excludeChannels
        }
    }
}

/// 5-field filter input supporting single `workspace` alongside the 4 canonical filter keys.
public struct MosaicoMountFilters: Codable, Equatable, Hashable, Sendable {
    public var workspace: String?
    public var includeWorkspaces: [String]
    public var excludeWorkspaces: [String]
    public var includeChannels: [String]
    public var excludeChannels: [String]

    enum CodingKeys: String, CodingKey {
        case workspace
        case includeWorkspaces = "include_workspaces"
        case excludeWorkspaces = "exclude_workspaces"
        case includeChannels = "include_channels"
        case excludeChannels = "exclude_channels"
    }

    public init(
        workspace: String? = nil,
        includeWorkspaces: [String] = [],
        excludeWorkspaces: [String] = [],
        includeChannels: [String] = [],
        excludeChannels: [String] = []
    ) {
        self.workspace = workspace
        self.includeWorkspaces = includeWorkspaces
        self.excludeWorkspaces = excludeWorkspaces
        self.includeChannels = includeChannels
        self.excludeChannels = excludeChannels
    }

    public init(selections: MosaicoMountFilterSelections) {
        self.workspace = nil
        self.includeWorkspaces = selections.includeWorkspaces
        self.excludeWorkspaces = selections.excludeWorkspaces
        self.includeChannels = selections.includeChannels
        self.excludeChannels = selections.excludeChannels
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.workspace = try c.decodeIfPresent(String.self, forKey: .workspace)
        self.includeWorkspaces = try c.decodeIfPresent([String].self, forKey: .includeWorkspaces) ?? []
        self.excludeWorkspaces = try c.decodeIfPresent([String].self, forKey: .excludeWorkspaces) ?? []
        self.includeChannels = try c.decodeIfPresent([String].self, forKey: .includeChannels) ?? []
        self.excludeChannels = try c.decodeIfPresent([String].self, forKey: .excludeChannels) ?? []
    }
}

public enum LoadedMountOptions: Equatable, Hashable, Sendable {
    case valid(MosaicoMountOptions)
    case invalid(error: String)
}

/// Stateless mount options decoder, relay catalog/filter query client, and mount save coordinator.
@MainActor
public enum MosaicoMountStore {
    private enum SaveError: LocalizedError {
        case groupUnavailable

        var errorDescription: String? {
            "Open a group before editing a mount."
        }
    }

    public static func loadMountOptions(from binding: MountBinding?) -> LoadedMountOptions {
        guard let binding else {
            return .valid(MosaicoMountOptions())
        }
        do {
            return .valid(try binding.decodeOptions(MosaicoMountOptions.self))
        } catch {
            return .invalid(error: error.localizedDescription)
        }
    }

    static func loadCatalog(
        relay: String?,
        runtime: MosaicoRuntime
    ) async throws -> MosaicoCatalog {
        try await runtime.requireClient().loadCatalog(relay: relay)
    }

    static func loadFilters(
        filters: MosaicoMountFilters,
        catalog: MosaicoCatalog,
        edit: MosaicoMountFilterEdit?,
        runtime: MosaicoRuntime
    ) async throws -> MosaicoMountFilterState {
        try await runtime.requireClient().editMountFilters(
            filters: filters,
            catalog: catalog,
            edit: edit
        )
    }

    static func saveMount(
        runtime: MosaicoRuntime,
        original: MountBinding?,
        newPath: String,
        draft: MosaicoMountDraft,
        expectedGroupID: String?
    ) async throws -> MountBinding {
        guard let expectedGroupID else { throw SaveError.groupUnavailable }
        return try await runtime.requireClient().saveMountOptions(
            expectedGroupID: expectedGroupID,
            original: original,
            path: original == nil ? newPath : nil,
            draft: draft
        )
    }
}
