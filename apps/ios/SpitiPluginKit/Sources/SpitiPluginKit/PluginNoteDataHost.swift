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

/// Focused sub-protocol for per-note plugin actions and scoped per-path revision observation.
@MainActor
public protocol PluginNoteDataHost: AnyObject {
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
