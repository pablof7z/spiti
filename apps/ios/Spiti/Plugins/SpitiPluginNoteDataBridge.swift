import Foundation
import NotesPeer
import SpitiPluginKit

enum PluginProviderFFI {
    static func compiledHeadlessAction(peer: LocalNotes, pluginID: String, actionID: String) -> PluginHeadlessAction? {
        guard let action = try? peer.compiledHeadlessAction(
            pluginId: pluginID, actionId: actionID
        ) else { return nil }
        let fields = action.outputFields.map { field in
            PluginCommandOutputField(
                id: field.id, label: field.label, semanticType: CommandSemanticType(rawValue: field.semanticType),
                mayBeMissing: field.mayBeMissing
            )
        }
        return PluginHeadlessAction(
            pluginID: pluginID, actionID: action.actionId, canonicalID: action.canonicalId, outputFields: fields
        )
    }

    /// Provider FFI can block on remote I/O, so keep it off Swift's cooperative executor.
    nonisolated static func call<Value: Sendable>(
        qos: DispatchQoS.QoSClass = .userInitiated,
        _ call: @escaping @Sendable () throws -> Value
    ) async throws -> Value {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: qos).async {
                continuation.resume(with: Result(catching: call))
            }
        }
    }
}

/// Bridge forwarding per-note plugin CRDT operations and `invokeNoteAction` (with optional
/// typed `invocationContext`) to `LocalNotes` off `@MainActor`.
@MainActor
final class SpitiPluginNoteDataBridge: PluginNoteDataHost {
    private let notes: () -> LocalNotes?
    private let revisions: () -> (workspace: Int, noteData: Int)
    private let invalidate: () -> Void

    init(
        notes: @escaping () -> LocalNotes?,
        revisions: @escaping () -> (workspace: Int, noteData: Int),
        invalidate: @escaping () -> Void
    ) {
        self.notes = notes
        self.revisions = revisions
        self.invalidate = invalidate
    }

    var dataRevision: Int { revisions().noteData }

    var documentRevision: Int {
        let revision = revisions()
        return revision.workspace &+ revision.noteData
    }

    func invokeNoteAction(
        for logicalPath: String,
        pluginID: String,
        actionID: String,
        payloadJSON: String,
        author: String,
        role: String,
        invocationContext: CommandValue?
    ) async throws -> PluginNoteActionResult {
        guard let peer = notes() else {
            throw WorkspaceError.Save
        }
        let contextJSON = invocationContext?.encodedJSONString()
        let result = try await PluginProviderFFI.call {
            try peer.invokePluginNoteAction(
                logicalPath: logicalPath,
                pluginId: pluginID,
                actionId: actionID,
                payloadJson: payloadJSON,
                author: author,
                role: role,
                invocationContextJson: contextJSON
            )
        }
        if result.didMutate {
            invalidate()
        }
        return PluginNoteActionResult(
            ok: result.ok,
            payloadJSON: result.payloadJson
        )
    }
}
