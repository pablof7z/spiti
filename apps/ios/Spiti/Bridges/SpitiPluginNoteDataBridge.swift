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
    private var cursor: FfiNoteObservationWatermark?
    private var dirtyDocuments: Set<String> = []
    private var fullIndex = false
    private var indexRead: Task<Void, Never>?
    private var indexRequested = false
    private var generation: UInt64 = 0

    private final class Observation {
        let id: UUID
        weak var subscription: PluginNoteReviewObservation?
        var initialized = false
        var document: String?
        var revision: FfiAdmittedNoteRevision?

        init(id: UUID, subscription: PluginNoteReviewObservation) {
            self.id = id
            self.subscription = subscription
        }
    }

    private var observations: [String: Observation] = [:]
    #if DEBUG
    var beforeAction: ((String, String, String) throws -> Void)?
    #endif

    init(host: SpitiPluginHost) {
        self.host = host
    }

    deinit {
        subscription?.cancel()
        drain?.cancel()
        indexRead?.cancel()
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
                await peer.subscribeNoteObservations(observer: observer)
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
        cursor = nil
        dirtyDocuments.removeAll()
        fullIndex = false
        drainRequested = false
        indexRequested = false
        for observation in Array(observations.values) {
            observation.initialized = false
            observation.document = nil
            observation.revision = nil
            observation.subscription?.publish(.loading)
        }
    }

    func observeReview(for logicalPath: String) -> PluginNoteReviewObservation {
        let path = CanonicalLogicalPath(logicalPath).rawValue
        if let observation = observations[path]?.subscription { return observation }
        let id = UUID()
        let subscription = PluginNoteReviewObservation(
            validate: { [weak self] in
                guard let self, self.observations[path]?.id == id,
                      let peer = self.observedPeer else { return false }
                return self.cursor == peer.noteObservationWatermark()
            },
            refresh: { [weak self] in
                guard let self, self.observations[path]?.id == id else { return }
                self.requestJournalRead()
                await self.drain?.value
            },
            retire: { [weak self] in
                guard let self, self.observations[path]?.id == id else { return }
                self.observations.removeValue(forKey: path)
            }
        )
        observations[path] = Observation(id: id, subscription: subscription)
        requestJournalRead()
        return subscription
    }

    private func requestJournalRead() {
        drainRequested = true
        guard drain == nil else { return }
        drain = Task { @MainActor [weak self] in
            while let self, self.drainRequested, let peer = self.observedPeer {
                self.drainRequested = false
                self.observations = self.observations.filter { $0.value.subscription != nil }
                let observations = self.observations
                let targets = observations.map { path, observation in
                    FfiObservedNote(
                        path: path,
                        document: observation.document,
                        bootstrap: !observation.initialized
                    )
                }
                let cursor = self.cursor
                let delta = try? await BlockingFFIRunner.call {
                    try peer.readNoteObservations(since: cursor, observed: targets)
                }
                guard self.observedPeer === peer, self.host?.hostStore?.notes === peer,
                      let delta else { continue }
                if delta.watermark != peer.noteObservationWatermark() {
                    self.drainRequested = true
                    continue
                }
                self.dirtyDocuments.formUnion(delta.dirtyDocuments)
                self.fullIndex = self.fullIndex || delta.fullIndex
                self.cursor = delta.watermark
                for update in delta.updates {
                    guard let observation = observations[update.path],
                          self.observations[update.path] === observation else { continue }
                    if let document = update.revision?.document {
                        observation.document = document
                    }
                    let revisionForPath = update.revision.flatMap {
                        CanonicalLogicalPath($0.path) == CanonicalLogicalPath(update.path) ? $0 : nil
                    }
                    let changed = !observation.initialized || observation.revision != revisionForPath
                    observation.initialized = true
                    guard changed else { continue }
                    observation.revision = revisionForPath
                    self.generation &+= 1
                    let revision = revisionForPath.flatMap { UUID(uuidString: $0.document) }
                    observation.subscription?.publish(revision.map {
                        .admitted(PluginNoteReviewRevision(document: $0, generation: self.generation))
                    } ?? .unavailable)
                }
                for path in delta.changedPaths {
                    self.host?.recordScopedNoteDataChange(logicalPath: path, pluginID: nil)
                }
                self.requestPropertyRead()
            }
            self?.drain = nil
        }
    }

    private func requestPropertyRead() {
        indexRequested = true
        guard indexRead == nil else { return }
        indexRead = Task { @MainActor [weak self] in
            while let self, self.indexRequested, let peer = self.observedPeer {
                self.indexRequested = false
                let documents = self.dirtyDocuments
                let full = self.fullIndex
                guard full || !documents.isEmpty else { continue }
                let read = try? await BlockingFFIRunner.call(qos: .utility) {
                    let before = peer.noteObservationWatermark()
                    let delta = try peer.readNoteObservationProperties(documents: Array(documents), fullRefresh: full)
                    return (before, delta)
                }
                guard self.observedPeer === peer, let store = self.host?.hostStore, store.notes === peer,
                      let (watermark, delta) = read else { continue }
                guard watermark == self.cursor, watermark == peer.noteObservationWatermark() else {
                    self.requestJournalRead()
                    continue
                }
                self.dirtyDocuments.subtract(documents)
                self.fullIndex = false
                store.applyPersistedPluginPropertyDelta(
                    storagePaths: Set(delta.changedNotes.map(\.storagePath)),
                    updatedProperties: delta.updatedProperties,
                    fullRefresh: delta.fullRefresh
                )
            }
            self?.indexRead = nil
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
        let observationPath = CanonicalLogicalPath(logicalPath).rawValue
        while true {
            let observation = observations[observationPath]
            let admittedRevision = observation?.revision
            let (result, decoded) = try await BlockingFFIRunner.call { () throws -> (FfiPluginNoteActionResult, Result<T, Error>) in
                let payloadJSON: String
                let contextJSON: String?
                do {
                    (payloadJSON, contextJSON) = try encode()
                } catch {
                    throw PluginNoteActionRejection(detail: error.localizedDescription)
                }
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
                let decoded = Result { try decode(res.payloadJson) }
                return (res, decoded)
            }
            guard host.hostStore?.notes === peer else { throw PluginNoteTargetUnavailable() }
            if let delivery = result.delivery, delivery != peer.noteObservationWatermark() {
                requestJournalRead()
                await drain?.value
                if result.canReplayDelivery { continue }
                guard observedPeer === peer, cursor == peer.noteObservationWatermark(),
                      let observation, let admittedRevision,
                      observations[observationPath] === observation,
                      observation.revision == admittedRevision else {
                    throw PluginNoteResultSuperseded()
                }
            }
            if result.didMutate, !result.journaled, let store = host.hostStore, store.notes === peer {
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
}
