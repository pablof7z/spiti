import Foundation
import SpitiPluginKit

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

struct MosaicoMountFilterState: Decodable, Sendable {
    let selections: MosaicoMountFilterSelections
    let rows: [String: [MosaicoPickerItem]]
}

struct MosaicoMountDraft: Encodable, Sendable {
    let view: MosaicoViewMode
    let includeStoppedSessions: Bool
    let selections: MosaicoMountFilterSelections

    enum CodingKeys: String, CodingKey {
        case view, selections
        case includeStoppedSessions = "include_stopped_sessions"
    }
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

    private struct CatalogRequest: Encodable, Sendable {
        let relay: String?
    }

    private struct FilterEditPayload: Encodable, Sendable {
        let filter: String
        let value: String?

        private enum CodingKeys: String, CodingKey {
            case filter, value
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(filter, forKey: .filter)
            if let value {
                try container.encode(value, forKey: .value)
            } else {
                try container.encodeNil(forKey: .value)
            }
        }
    }

    private struct FilterRequest: Encodable, Sendable {
        let filters: MosaicoMountFilters
        let catalog: MosaicoCatalog
        let edit: FilterEditPayload?
    }

    public static func loadMountOptions(from binding: PluginMountBinding?) -> LoadedMountOptions {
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
        context: any PluginHostContext
    ) async throws -> MosaicoCatalog {
        try await context.queryPlugin(
            pluginID: "mosaico",
            queryID: "catalog",
            params: CatalogRequest(relay: relay),
            as: MosaicoCatalog.self
        )
    }

    static func loadFilters(
        filters: MosaicoMountFilters,
        catalog: MosaicoCatalog,
        edit: MosaicoMountFilterEdit?,
        context: any PluginHostContext
    ) async throws -> MosaicoMountFilterState {
        let request = FilterRequest(
            filters: filters,
            catalog: catalog,
            edit: edit.map { FilterEditPayload(filter: $0.filter.rawValue, value: $0.value) }
        )
        return try await context.queryPlugin(
            pluginID: "mosaico",
            queryID: "mount_filters",
            params: request,
            as: MosaicoMountFilterState.self
        )
    }

    static func saveMount(
        context: any PluginHostContext,
        original: PluginMountBinding?,
        newPath: String,
        draft: MosaicoMountDraft,
        expectedGroupID: String?
    ) async throws -> PluginMountBinding {
        guard let expectedGroupID else { throw SaveError.groupUnavailable }
        return try await context.saveMountOptions(
            expectedGroupID: expectedGroupID,
            pluginID: "mosaico",
            original: original,
            path: original == nil ? newPath : nil,
            edits: draft
        )
    }
}
