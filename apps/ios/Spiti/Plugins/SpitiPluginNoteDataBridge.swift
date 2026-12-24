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

    func readEntries(for logicalPath: String, pluginID: String) throws -> [PluginNoteEntry] {
        guard let peer = notes() else { return [] }
        let entries = try peer.readPluginNoteEntries(logicalPath: logicalPath, pluginId: pluginID)
        return entries.map { PluginNoteEntry(key: $0.key, valueJSON: $0.valueJson) }
    }

    func upsertEntry(for logicalPath: String, pluginID: String, key: String, valueJSON: String) throws {
        guard let peer = notes() else { return }
        try peer.upsertPluginNoteEntry(
            logicalPath: logicalPath,
            pluginId: pluginID,
            key: key,
            valueJson: valueJSON
        )
        peer.nudgeSync()
        invalidate()
    }

    func deleteEntry(for logicalPath: String, pluginID: String, key: String) throws -> Bool {
        guard let peer = notes() else { return false }
        let removed = try peer.deletePluginNoteEntry(
            logicalPath: logicalPath,
            pluginId: pluginID,
            key: key
        )
        if removed {
            peer.nudgeSync()
            invalidate()
        }
        return removed
    }

    func createTextAnchor(for logicalPath: String, utf16Start: UInt32, utf16End: UInt32) throws -> PluginTextAnchor {
        guard let peer = notes() else {
            throw WorkspaceError.Save
        }
        let anchor = try peer.createTextAnchor(
            logicalPath: logicalPath,
            utf16Start: utf16Start,
            utf16End: utf16End
        )
        return Self.mapAnchor(anchor)
    }

    func resolveTextAnchors(
        for logicalPath: String,
        anchors: [PluginTextAnchor]
    ) throws -> [PluginResolvedTextAnchor] {
        guard let peer = notes(), !anchors.isEmpty else { return [] }
        let ffiAnchors = anchors.map {
            FfiTextAnchor(
                startCursor: $0.startCursor,
                endCursor: $0.endCursor,
                exact: $0.exact,
                prefix: $0.prefix,
                suffix: $0.suffix,
                hintUtf16Start: $0.hintUTF16Start
            )
        }
        let resolved = try peer.resolveTextAnchors(logicalPath: logicalPath, anchors: ffiAnchors)
        return resolved.map { item in
            let status: PluginResolvedAnchorStatus
            switch item.status {
            case .resolved: status = .resolved
            case .fallback: status = .fallback
            case .orphaned: status = .orphaned
            }
            return PluginResolvedTextAnchor(
                status: status,
                utf16Start: item.utf16Start,
                utf16End: item.utf16End,
                exact: item.exact
            )
        }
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

    private static func mapAnchor(_ a: FfiTextAnchor) -> PluginTextAnchor {
        PluginTextAnchor(
            startCursor: Data(a.startCursor),
            endCursor: Data(a.endCursor),
            exact: a.exact,
            prefix: a.prefix,
            suffix: a.suffix,
            hintUTF16Start: a.hintUtf16Start
        )
    }
}
