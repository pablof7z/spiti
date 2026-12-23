import Foundation
import NotesPeer
import SpitiPluginKit

/// Bridge forwarding per-note plugin CRDT operations and `invokeNoteAction` (with optional
/// typed `invocationContext`) to `LocalNotes` off `@MainActor`.
@MainActor
final class SpitiPluginNoteDataBridge: PluginNoteDataHost {
    private weak var host: SpitiPluginHost?

    init(host: SpitiPluginHost) {
        self.host = host
    }

    var dataRevision: Int {
        host?.noteDataRevision ?? 0
    }

    var documentRevision: Int {
        (host?.hostStore?.revisionTick ?? 0) &+ (host?.noteDataRevision ?? 0)
    }

    func readEntries(for logicalPath: String, pluginID: String) throws -> [PluginNoteEntry] {
        guard let peer = host?.hostStore?.notes else { return [] }
        let entries = try peer.readPluginNoteEntries(logicalPath: logicalPath, pluginId: pluginID)
        return entries.map { PluginNoteEntry(key: $0.key, valueJSON: $0.valueJson) }
    }

    func upsertEntry(for logicalPath: String, pluginID: String, key: String, valueJSON: String) throws {
        guard let peer = host?.hostStore?.notes else { return }
        try peer.upsertPluginNoteEntry(
            logicalPath: logicalPath,
            pluginId: pluginID,
            key: key,
            valueJson: valueJSON
        )
        peer.nudgeSync()
        host?.bumpNoteDataRevision()
    }

    func deleteEntry(for logicalPath: String, pluginID: String, key: String) throws -> Bool {
        guard let peer = host?.hostStore?.notes else { return false }
        let removed = try peer.deletePluginNoteEntry(
            logicalPath: logicalPath,
            pluginId: pluginID,
            key: key
        )
        if removed {
            peer.nudgeSync()
            host?.bumpNoteDataRevision()
        }
        return removed
    }

    func createTextAnchor(for logicalPath: String, utf16Start: UInt32, utf16End: UInt32) throws -> PluginTextAnchor {
        guard let peer = host?.hostStore?.notes else {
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
        guard let peer = host?.hostStore?.notes, !anchors.isEmpty else { return [] }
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
        guard let peer = host?.hostStore?.notes else {
            throw WorkspaceError.Save
        }
        let contextJSON = invocationContext?.encodedJSONString()
        let result = try await Task.detached(priority: .userInitiated) {
            try peer.invokePluginNoteAction(
                logicalPath: logicalPath,
                pluginId: pluginID,
                actionId: actionID,
                payloadJson: payloadJSON,
                author: author,
                role: role,
                invocationContextJson: contextJSON
            )
        }.value
        if result.didMutate && actionID != "list" && result.ok {
            peer.nudgeSync()
            host?.bumpNoteDataRevision()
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
