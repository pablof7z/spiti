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

/// Focused sub-protocol for per-note plugin actions and scoped per-path revision observation.
@MainActor
public protocol PluginNoteDataHost: AnyObject {
    func dataRevision(for logicalPath: String) -> Int
    func documentRevision(for logicalPath: String) -> Int
    func changes(for logicalPath: String, pluginID: String?) -> AnyPublisher<PluginNoteDataChange, Never>
    func documentChanges(for logicalPath: String) -> AnyPublisher<Int, Never>
    func invokeNoteAction(
        for logicalPath: String,
        pluginID: String,
        actionID: String,
        payloadJSON: String,
        author: String,
        role: String,
        invocationContext: CommandValue?
    ) async throws -> PluginNoteActionResult
}

public extension PluginNoteDataHost {
    func changes(for logicalPath: String) -> AnyPublisher<PluginNoteDataChange, Never> {
        changes(for: logicalPath, pluginID: nil)
    }

    func invokeNoteAction(
        for logicalPath: String,
        pluginID: String,
        actionID: String,
        payloadJSON: String,
        author: String,
        role: String
    ) async throws -> PluginNoteActionResult {
        try await invokeNoteAction(
            for: logicalPath,
            pluginID: pluginID,
            actionID: actionID,
            payloadJSON: payloadJSON,
            author: author,
            role: role,
            invocationContext: nil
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

    public func invokeNoteAction(
        for logicalPath: String,
        pluginID: String,
        actionID: String,
        payloadJSON: String,
        author: String,
        role: String,
        invocationContext: CommandValue?
    ) async throws -> PluginNoteActionResult {
        PluginNoteActionResult(ok: false, payloadJSON: "{}")
    }
}
