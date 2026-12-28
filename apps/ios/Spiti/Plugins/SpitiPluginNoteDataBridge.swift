import Combine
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
    private weak var host: SpitiPluginHost?

    init(host: SpitiPluginHost) {
        self.host = host
    }

    func dataRevision(for logicalPath: String) -> Int {
        host?.noteDataRevision(for: logicalPath) ?? 0
    }

    func documentRevision(for logicalPath: String) -> Int {
        host?.documentRevision(for: logicalPath) ?? 0
    }

    func changes(for logicalPath: String, pluginID: String?) -> AnyPublisher<PluginNoteDataChange, Never> {
        guard let host else {
            return Empty(completeImmediately: false).eraseToAnyPublisher()
        }
        let target = CanonicalLogicalPath(logicalPath).rawValue
        let normalizedPluginID = pluginID?.trimmingCharacters(in: .whitespacesAndNewlines)
        return host.noteDataChangeSubject
            .filter { change in
                guard change.logicalPath == nil || change.logicalPath == target else {
                    return false
                }
                if let filterPlugin = normalizedPluginID, !filterPlugin.isEmpty {
                    return change.pluginID == nil || change.pluginID == filterPlugin
                }
                return true
            }
            .eraseToAnyPublisher()
    }

    func documentChanges(for logicalPath: String) -> AnyPublisher<Int, Never> {
        guard let host else {
            return Empty(completeImmediately: false).eraseToAnyPublisher()
        }
        let target = CanonicalLogicalPath(logicalPath).rawValue
        let dataEvents = host.noteDataChangeSubject
            .filter { $0.logicalPath == nil || $0.logicalPath == target }
            .map { _ in () }
        let contentEvents = host.noteContentChangeSubject
            .filter { $0 == nil || $0 == target }
            .map { _ in () }
        return Publishers.Merge(dataEvents, contentEvents)
            .compactMap { [weak host] _ in
                host?.documentRevision(for: target)
            }
            .eraseToAnyPublisher()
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
        guard let host, let peer = host.hostStore?.notes else {
            throw WorkspaceError.Save
        }
        let contextJSON = invocationContext?.encodedJSONString()
        let (result, pluginDataRev) = try await PluginProviderFFI.call {
            let res = try peer.invokePluginNoteAction(
                logicalPath: logicalPath,
                pluginId: pluginID,
                actionId: actionID,
                payloadJson: payloadJSON,
                author: author,
                role: role,
                invocationContextJson: contextJSON
            )
            let rev = res.didMutate ? peer.syncSnapshot().pluginDataRevision : nil
            return (res, rev)
        }
        if result.didMutate, let store = host.hostStore, store.notes === peer {
            if let pluginDataRev {
                store.recordObservedPluginDataRevision(pluginDataRev)
            }
            var targetStoragePaths = Set(result.updatedProperties.map(\.storagePath))
            if let resolved = store.pathCatalog.resolveStoragePath(forLogical: logicalPath) {
                targetStoragePaths.insert(resolved)
            }
            if !targetStoragePaths.isEmpty {
                store.applyPersistedPluginPropertyDelta(
                    storagePaths: targetStoragePaths,
                    updatedProperties: result.updatedProperties
                )
            }
            host.notifyScopedNoteDataMutation(logicalPath: logicalPath, pluginID: pluginID)
        }
        return PluginNoteActionResult(
            ok: result.ok,
            payloadJSON: result.payloadJson
        )
    }
}
