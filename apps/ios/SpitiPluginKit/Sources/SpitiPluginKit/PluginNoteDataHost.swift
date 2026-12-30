import Combine
import Foundation

/// Scoped change notification emitted when plugin-owned per-note data changes.
/// `logicalPath == nil` denotes a wildcard/group-level reset; `pluginID == nil` denotes
/// a change that may affect any plugin on that note.
public struct PluginNoteDataChange: Equatable, Sendable {
    public let logicalPath: String?
    public let pluginID: String?
    public let revision: Int

    public init(logicalPath: String?, pluginID: String?, revision: Int) {
        self.logicalPath = logicalPath
        self.pluginID = pluginID
        self.revision = revision
    }
}

/// A note action that the host definitively rejected before writing.
public struct PluginNoteActionRejection: LocalizedError, Sendable {
    public let detail: String
    public var errorDescription: String? { detail }

    public init(detail: String) {
        self.detail = detail
    }
}

/// The target cannot be disclosed under the host's current admission.
public struct PluginNoteTargetUnavailable: LocalizedError, Sendable {
    public var errorDescription: String? { "The note is unavailable." }
    public init() {}
}

/// Host-issued identity of an admitted note. Its logical route can change.
public struct PluginNoteBinding: Codable, Hashable, Sendable {
    private let workspace: String
    private let endpoint: String
    public let document: UUID
}

/// A request checked against the note's current admission. A submission carries
/// the identity and store incarnation of the exact attempt being sent or checked.
public struct PluginBoundNoteRequest<Payload: Encodable & Sendable>: Encodable, Sendable {
    private struct Request: Encodable, Sendable {
        let binding: PluginNoteBinding?
        let expectedDocument: UUID?
        let incarnation: UUID?
        let attempt: UUID?
        let payload: Payload
    }

    private let request: Request

    public init(
        payload: Payload,
        binding: PluginNoteBinding? = nil,
        expectedDocument: UUID? = nil,
        incarnation: UUID? = nil,
        attempt: UUID? = nil
    ) {
        request = Request(
            binding: binding, expectedDocument: expectedDocument,
            incarnation: incarnation, attempt: attempt, payload: payload
        )
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(request, forKey: .request)
    }

    private enum CodingKeys: String, CodingKey {
        case request = "_spiti_note_action"
    }
}

public struct PluginBoundNoteResult<Result: Decodable & Sendable>: Decodable, Sendable {
    public let binding: PluginNoteBinding
    public let incarnation: UUID
    public let path: String
    public let result: Result
}

/// A bound result was superseded before delivery. Read-only projections can load again.
public struct PluginNoteResultSuperseded: Error, Sendable {
    public init() {}
}

public struct PluginNoteReviewRevision: Equatable, Sendable {
    public let document: UUID
    public let generation: UInt64

    public init(document: UUID, generation: UInt64) {
        self.document = document
        self.generation = generation
    }
}

@MainActor
public final class PluginNoteReviewObservation {
    public enum Status: Equatable, Sendable {
        case loading
        case unavailable
        case admitted(PluginNoteReviewRevision)
    }

    private let state = CurrentValueSubject<Status, Never>(.loading)
    private let validate: @MainActor () -> Bool
    private let refresh: @MainActor () async -> Void
    private let retire: @MainActor () -> Void

    public init(
        validate: @escaping @MainActor () -> Bool = { true },
        refresh: @escaping @MainActor () async -> Void = {},
        retire: @escaping @MainActor () -> Void = {}
    ) {
        self.validate = validate
        self.refresh = refresh
        self.retire = retire
    }

    public var status: Status { state.value }

    public var revision: PluginNoteReviewRevision? {
        guard case .admitted(let revision) = state.value else { return nil }
        return revision
    }

    public var isCurrent: Bool { validate() }

    public func settle() async { await refresh() }

    public func end() { retire() }

    public var changes: AnyPublisher<Status, Never> { state.eraseToAnyPublisher() }

    @_spi(SpitiHostTransport)
    public func publish(_ status: Status) {
        guard status != state.value else { return }
        state.send(status)
    }

}

/// Focused sub-protocol for per-note plugin actions and scoped per-path revision observation.
@MainActor
public protocol PluginNoteDataHost: AnyObject {
    func observeReview(for logicalPath: String) -> PluginNoteReviewObservation
    func dataRevision(for logicalPath: String) -> Int
    func documentRevision(for logicalPath: String) -> Int
    func changes(for logicalPath: String, pluginID: String?) -> AnyPublisher<PluginNoteDataChange, Never>
    func documentChanges(for logicalPath: String) -> AnyPublisher<Int, Never>
    func invokeNoteAction<Request: Encodable & Sendable, Response: Decodable & Sendable>(
        for logicalPath: String,
        pluginID: String,
        actionID: String,
        payload: Request,
        author: String,
        role: String,
        invocationContext: CommandValue?,
        returning responseType: Response.Type
    ) async throws -> Response
}

public extension PluginNoteDataHost {
    func observeReview(for logicalPath: String) -> PluginNoteReviewObservation {
        PluginNoteReviewObservation()
    }

    func changes(for logicalPath: String) -> AnyPublisher<PluginNoteDataChange, Never> {
        changes(for: logicalPath, pluginID: nil)
    }

    func invokeNoteAction<Request: Encodable & Sendable, Response: Decodable & Sendable>(
        for logicalPath: String,
        pluginID: String,
        actionID: String,
        payload: Request,
        author: String,
        role: String,
        invocationContext: CommandValue?,
        returning responseType: Response.Type
    ) async throws -> Response {
        throw PluginTransportError.unsupported
    }

    func invokeNoteAction<Request: Encodable & Sendable, Response: Decodable & Sendable>(
        for logicalPath: String,
        pluginID: String,
        actionID: String,
        payload: Request,
        author: String,
        role: String,
        returning responseType: Response.Type
    ) async throws -> Response {
        try await invokeNoteAction(
            for: logicalPath,
            pluginID: pluginID,
            actionID: actionID,
            payload: payload,
            author: author,
            role: role,
            invocationContext: nil,
            returning: responseType
        )
    }

    func invokeNoteAction<Request: Encodable & Sendable>(
        for logicalPath: String,
        pluginID: String,
        actionID: String,
        payload: Request,
        author: String,
        role: String,
        invocationContext: CommandValue? = nil
    ) async throws {
        _ = try await invokeNoteAction(
            for: logicalPath,
            pluginID: pluginID,
            actionID: actionID,
            payload: payload,
            author: author,
            role: role,
            invocationContext: invocationContext,
            returning: IgnoredNoteActionResponse.self
        )
    }
}

/// No-op default implementation so test doubles and non-editor hosts stay lightweight.
@MainActor
public final class NoopPluginNoteDataHost: PluginNoteDataHost {
    public init() {}

    public func dataRevision(for logicalPath: String) -> Int { 0 }

    public func documentRevision(for logicalPath: String) -> Int { 0 }

    public func changes(for logicalPath: String, pluginID: String?) -> AnyPublisher<PluginNoteDataChange, Never> {
        Empty(completeImmediately: false).eraseToAnyPublisher()
    }

    public func documentChanges(for logicalPath: String) -> AnyPublisher<Int, Never> {
        Empty(completeImmediately: false).eraseToAnyPublisher()
    }

    public func invokeNoteAction<Request: Encodable & Sendable, Response: Decodable & Sendable>(
        for logicalPath: String,
        pluginID: String,
        actionID: String,
        payload: Request,
        author: String,
        role: String,
        invocationContext: CommandValue?,
        returning responseType: Response.Type
    ) async throws -> Response {
        throw PluginTransportError.unsupported
    }
}
