import Combine
import SpitiDesignSystem
import Foundation
import NotesPeer
import SpitiExtensionPoints
import SpitiCore

/// Bridge for atomic 3-clock (`text`, `access`, `sidecar`) note observation backed by
/// `notes-peer::note_observation` off `@MainActor`.
@MainActor
final class NoteObservationBridge {
    private let hostStoreProvider: () -> WorkspaceStore?
    private let recordScopedNoteDataChange: (String, String?) -> Void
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
        weak var subscription: NoteReviewObservation?
        var initialized = false
        var document: String?
        var revision: FfiAdmittedNoteRevision?

        init(id: UUID, subscription: NoteReviewObservation) {
            self.id = id
            self.subscription = subscription
        }
    }

    private var observations: [String: Observation] = [:]

    init(
        hostStoreProvider: @escaping () -> WorkspaceStore?,
        recordScopedNoteDataChange: @escaping (String, String?) -> Void
    ) {
        self.hostStoreProvider = hostStoreProvider
        self.recordScopedNoteDataChange = recordScopedNoteDataChange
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

    func observeReview(for logicalPath: String) -> NoteReviewObservation {
        let path = CanonicalLogicalPath(logicalPath).rawValue
        if let observation = observations[path]?.subscription { return observation }
        let id = UUID()
        let subscription = NoteReviewObservation(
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
                guard self.observedPeer === peer, self.hostStoreProvider()?.notes === peer,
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
                        .admitted(NoteReviewRevision(document: $0, generation: self.generation))
                    } ?? .unavailable)
                }
                for path in delta.changedPaths {
                    self.recordScopedNoteDataChange(path, nil)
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
                guard self.observedPeer === peer, let store = self.hostStoreProvider(), store.notes === peer,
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
}
