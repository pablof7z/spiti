import Combine
import Foundation
import NotesPeer
@_spi(SpitiHostTransport) import SpitiPluginKit

/// Bridge forwarding per-note plugin CRDT operations and `invokeNoteAction` (with optional
/// typed `invocationContext`) to `LocalNotes` off `@MainActor`.
@MainActor
final class SpitiPluginNoteDataBridge: PluginNoteDataRawTransport {
    private weak var host: SpitiPluginHost?
    private weak var observedPeer: LocalNotes?
    private var subscription: Task<Void, Never>?
    private var drain: Task<Void, Never>?
    private var drainRequested = false
    private var appliedRevision: UInt64?
    #if DEBUG
    var beforeAction: ((String, String, String) throws -> Void)?
    #endif

    init(host: SpitiPluginHost) {
        self.host = host
    }

    deinit {
        subscription?.cancel()
        drain?.cancel()
    }

    func observe(_ peer: LocalNotes) {
        if observedPeer === peer {
            requestJournalRead()
            return
        }
        stopObserving()
        observedPeer = peer
        subscription = Task { @MainActor [weak self] in
            let changes = notesPeerRevisionStream { observer in
                await peer.subscribeSyncChanges(observer: observer)
            }
            do {
                for try await _ in changes {
                    guard !Task.isCancelled, self?.observedPeer === peer else { break }
                    self?.requestJournalRead()
                }
            } catch {
                // A later workspace reconciliation reattaches or retries the journal read.
            }
        }
        requestJournalRead()
    }

    func stopObserving() {
        subscription?.cancel()
        subscription = nil
        observedPeer = nil
        appliedRevision = nil
        drainRequested = false
    }

    private func requestJournalRead() {
        drainRequested = true
        guard drain == nil else { return }
        drain = Task { @MainActor [weak self] in
            while let self, self.drainRequested, let peer = self.observedPeer {
                self.drainRequested = false
                let applied = self.appliedRevision
                let read = try? await BlockingFFIRunner.call {
                    let revision = peer.syncSnapshot().pluginDataRevision
                    guard revision != applied else { return (revision, nil as FfiPluginSyncDelta?) }
                    return (revision, try peer.drainPluginDataChanges())
                }
                guard self.observedPeer === peer, let store = self.host?.hostStore,
                      store.notes === peer, let (revision, delta) = read else { continue }
                if let delta {
                    self.appliedRevision = revision
                    if delta.fullRefresh || !delta.changedNotes.isEmpty || !delta.updatedProperties.isEmpty {
                        store.applyPluginSyncDelta(delta, pluginDataRevision: revision)
                    }
                }
            }
            self?.drain = nil
        }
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

    func invokeNoteActionRaw<T: Sendable>(
        for logicalPath: String,
        pluginID: String,
        actionID: String,
        author: String,
        role: String,
        encode: @escaping @Sendable () throws -> (payloadJSON: String, invocationContextJSON: String?),
        decode: @escaping @Sendable (String) throws -> T
    ) async throws -> T {
        #if DEBUG
        try beforeAction?(logicalPath, pluginID, actionID)
        #endif
        guard let host, let peer = host.hostStore?.notes else {
            throw PluginTransportError.unavailable("Open a group before running plugin note actions.")
        }
        let (result, pluginDataRev, decoded) = try await BlockingFFIRunner.call { () throws -> (FfiPluginNoteActionResult, UInt64?, Result<T, Error>) in
            let (payloadJSON, contextJSON) = try encode()
            let res: FfiPluginNoteActionResult
            do {
                res = try peer.invokePluginNoteAction(
                    logicalPath: logicalPath,
                    pluginId: pluginID,
                    actionId: actionID,
                    payloadJson: payloadJSON,
                    author: author,
                    role: role,
                    invocationContextJson: contextJSON
                )
            } catch FfiPluginError.InvalidAction(let detail) {
                throw PluginNoteActionRejection(detail: detail)
            } catch FfiPluginError.CapabilityDenied {
                throw PluginNoteTargetUnavailable()
            } catch {
                throw PluginTransportErrorTranslator.translate(error)
            }
            let rev = res.didMutate ? peer.syncSnapshot().pluginDataRevision : nil
            let decoded = Result { try decode(res.payloadJson) }
            return (res, rev, decoded)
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
        return try decoded.get()
    }
}
