import Combine
import Foundation
import SpitiExtensionPoints

/// Scoped sidecar change notification emitted when Mosaico's per-note sidecar data changes.
public struct MosaicoSidecarChange: Equatable, Sendable {
    public let logicalPath: String?
    public let revision: Int

    public init(logicalPath: String?, revision: Int) {
        self.logicalPath = logicalPath
        self.revision = revision
    }
}

public struct MosaicoChannelResource: Equatable, Sendable {
    public let payload: MosaicoChannelPayload
    public let cursor: String?

    public init(payload: MosaicoChannelPayload, cursor: String? = nil) {
        self.payload = payload
        self.cursor = cursor
    }
}

public struct MosaicoSessionResource: Equatable, Sendable {
    public let payload: MosaicoSessionPayload
    public let cursor: String?

    public init(payload: MosaicoSessionPayload, cursor: String? = nil) {
        self.payload = payload
        self.cursor = cursor
    }
}

public struct MosaicoChannelActionResult: Equatable, Sendable {
    public let updated: MosaicoChannelPayload?
    public let cursor: String?

    public init(updated: MosaicoChannelPayload? = nil, cursor: String? = nil) {
        self.updated = updated
        self.cursor = cursor
    }
}

public struct MosaicoSessionActionResult: Equatable, Sendable {
    public let updated: MosaicoSessionPayload?
    public let cursor: String?

    public init(updated: MosaicoSessionPayload? = nil, cursor: String? = nil) {
        self.updated = updated
        self.cursor = cursor
    }
}

public struct MosaicoMountFilterState: Decodable, Equatable, Sendable {
    public let selections: MosaicoMountFilterSelections
    public let rows: [String: [MosaicoPickerItem]]

    public init(selections: MosaicoMountFilterSelections, rows: [String: [MosaicoPickerItem]]) {
        self.selections = selections
        self.rows = rows
    }
}

public struct MosaicoMountDraft: Encodable, Equatable, Sendable {
    public let view: MosaicoViewMode
    public let includeStoppedSessions: Bool
    public let selections: MosaicoMountFilterSelections

    enum CodingKeys: String, CodingKey {
        case view, selections
        case includeStoppedSessions = "include_stopped_sessions"
    }

    public init(
        view: MosaicoViewMode,
        includeStoppedSessions: Bool,
        selections: MosaicoMountFilterSelections
    ) {
        self.view = view
        self.includeStoppedSessions = includeStoppedSessions
        self.selections = selections
    }
}

public enum MosaicoBackendError: LocalizedError, Equatable, Sendable {
    case unavailable(String)
    case invalidInput(String)
    case providerFailure(String)

    public var errorDescription: String? {
        switch self {
        case .unavailable(let detail),
             .invalidInput(let detail),
             .providerFailure(let detail):
            return detail
        }
    }
}

/// Pure-Swift client boundary for Mosaico's Rust `MosaicoClient` UniFFI object.
/// Bridged in `apps/ios/Spiti/Bridges/` so `SpitiMosaicoPlugin` never depends on `NotesPeer`.
public protocol MosaicoBackendClient: AnyObject, Sendable {
    func updateLocalConfig(relay: String?, nsec: String?) throws
    func loadCatalog(relay: String?) async throws -> MosaicoCatalog
    func editMountFilters(
        filters: MosaicoMountFilters,
        catalog: MosaicoCatalog,
        edit: MosaicoMountFilterEdit?
    ) async throws -> MosaicoMountFilterState
    func saveMountOptions(
        expectedGroupID: String,
        original: MountBinding?,
        path: String?,
        draft: MosaicoMountDraft
    ) async throws -> MountBinding
    func readRoster(at logicalPath: String) async throws -> MosaicoRosterPayload
    func readSession(at logicalPath: String) async throws -> MosaicoSessionResource
    func readChannelMounted(at logicalPath: String) async throws -> MosaicoChannelResource
    func readChannelDirect(channel: String, relay: String?) async throws -> MosaicoChannelResource
    func readChannelDeltaDirect(
        channel: String,
        relay: String?,
        sinceCreatedAt: UInt64
    ) async throws -> MosaicoChannelResource
    func sendSessionReply(
        at logicalPath: String,
        target: String,
        message: String
    ) async throws -> MosaicoSessionActionResult
    func answerSessionQuestion(
        at logicalPath: String,
        questionEventID: String,
        answers: [MosaicoQuestionAnswer]
    ) async throws -> MosaicoSessionActionResult
    func sendChannelReplyMounted(
        at logicalPath: String,
        target: String,
        message: String
    ) async throws -> MosaicoChannelActionResult
    func answerChannelQuestionMounted(
        at logicalPath: String,
        questionEventID: String,
        answers: [MosaicoQuestionAnswer]
    ) async throws -> MosaicoChannelActionResult
    func sendChannelReplyDirect(
        channel: String,
        relay: String?,
        target: String,
        message: String
    ) async throws -> MosaicoChannelActionResult
    func answerChannelQuestionDirect(
        channel: String,
        relay: String?,
        questionEventID: String,
        answers: [MosaicoQuestionAnswer]
    ) async throws -> MosaicoChannelActionResult
    func setNoteEnabled(_ enabled: Bool, at logicalPath: String, author: String) async throws
    func setNoteAgent(_ agent: String?, at logicalPath: String, author: String) async throws
    func sendHeadlessAction(
        at logicalPath: String,
        actionID: String,
        payload: [String: CommandValue],
        invocationContext: CommandValue?
    ) async throws -> [String: CommandValue]
    func sessionPropertiesDelta(
        handles: [String],
        sinceRevision: UInt64,
        relay: String?
    ) async throws -> MosaicoSessionPropertiesDelta
    func actionsProjectionDelta(sinceRevision: UInt64) async throws -> MosaicoActionProjectionDelta
    func upsertAction(_ action: MosaicoActionDefinition, replacingID: String?) async throws
    func deleteAction(id: String) async throws
    func inspectInvokedAction(id: String, hasSelection: Bool) async throws -> MosaicoActionInspection
    func previewAction(
        prompt: String,
        path: String,
        group: String,
        selection: String?,
        selectionOffset: Int?,
        inputs: [String: String]
    ) async throws -> String
    func subscribeRoster() -> AsyncThrowingStream<UInt64, Error>
    func subscribeChannelDirect(channel: String, relay: String?) -> AsyncThrowingStream<UInt64, Error>
    func subscribeVirtualPath(_ logicalPath: String) -> AsyncThrowingStream<UInt64, Error>
    @MainActor func sidecarChanges(for logicalPath: String) -> AnyPublisher<MosaicoSidecarChange, Never>
}

/// Workspace-scoped runtime context passed to Mosaico views and stores.
@MainActor
public final class MosaicoRuntime {
    public let services: SpitiServices
    public let navigation: any NavigationService
    public let commands: CommandRegistry
    private let makeClient: @MainActor () -> (any MosaicoBackendClient)?
    private var cachedClient: (any MosaicoBackendClient)?

    public init(
        services: SpitiServices,
        navigation: any NavigationService,
        commands: CommandRegistry? = nil,
        makeClient: @escaping @MainActor () -> (any MosaicoBackendClient)?
    ) {
        self.services = services
        self.navigation = navigation
        self.commands = commands ?? CommandRegistry()
        self.makeClient = makeClient
    }

    public var client: (any MosaicoBackendClient)? {
        if let cachedClient { return cachedClient }
        let resolved = makeClient()
        cachedClient = resolved
        return resolved
    }

    public func rebindClient() {
        cachedClient = makeClient()
    }

    public func clearClient() {
        cachedClient = nil
    }

    func requireClient() throws -> any MosaicoBackendClient {
        guard let client else {
            throw MosaicoBackendError.unavailable("Mosaico client is unavailable.")
        }
        return client
    }
}
