import Foundation
import SpitiExtensionPoints

struct MosaicoSessionNoteBinding: Equatable {
    let logicalPath: String
    let handle: String
}

@MainActor
final class MosaicoSessionPropertiesFeed {
    private struct Registration {
        weak var runtime: MosaicoRuntime?
        var bindingsByLogicalPath: [String: String]
        var settingsRevision: Int
        var sink: MetadataSink
        var publishedFieldsByLogicalPath: [String: [NoteMetadataField]]
        var latestSessions: [String: MosaicoSessionPropertyState]

        var sortedHandles: [String] {
            Array(Set(bindingsByLogicalPath.values)).sorted()
        }

        var sortedBindings: [MosaicoSessionNoteBinding] {
            bindingsByLogicalPath.map { MosaicoSessionNoteBinding(logicalPath: $0.key, handle: $0.value) }
                .sorted { lhs, rhs in
                    if lhs.logicalPath != rhs.logicalPath { return lhs.logicalPath < rhs.logicalPath }
                    return lhs.handle < rhs.handle
                }
        }
    }

    private var registration: Registration?
    private var generation: UInt64 = 0
    private var streamTask: Task<Void, Never>?
    private var streamTaskToken: UUID?

    init() {}

    func update(
        bindings: [MosaicoSessionNoteBinding],
        settingsRevision: Int,
        runtime: MosaicoRuntime,
        sink: MetadataSink
    ) {
        let nextMap = Dictionary(
            bindings.map { ($0.logicalPath, $0.handle) },
            uniquingKeysWith: { first, _ in first }
        )
        if var current = registration,
           current.runtime === runtime,
           current.bindingsByLogicalPath == nextMap,
           current.settingsRevision == settingsRevision {
            current.sink = sink
            registration = current
            return
        }

        let previous = registration
        let settingsChanged = previous?.settingsRevision != settingsRevision
        let previousHandles = previous?.sortedHandles ?? []
        let nextHandles = Array(Set(nextMap.values)).sorted()
        let handlesChanged = previousHandles != nextHandles

        var retained: [String: [NoteMetadataField]] = [:]
        var upserts: [String: [NoteMetadataField]] = [:]
        var removals = Set<String>()

        let previousPublished = previous?.publishedFieldsByLogicalPath ?? [:]
        let reusableSessions = settingsChanged ? [:] : (previous?.latestSessions ?? [:])

        if !settingsChanged {
            for (path, handle) in nextMap {
                if previous?.bindingsByLogicalPath[path] == handle,
                   let existing = previousPublished[path] {
                    retained[path] = existing
                } else if let fields = Self.fieldsForBinding(handle: handle, sessions: reusableSessions) {
                    retained[path] = fields
                    upserts[path] = fields
                }
            }
            for path in previousPublished.keys where retained[path] == nil {
                removals.insert(path)
            }
            if !upserts.isEmpty || !removals.isEmpty {
                sink.patchMetadata(upserts: upserts, removals: removals)
            }
        } else if !previousPublished.isEmpty {
            sink.replaceMetadata(byLogicalPath: [:])
        }

        let needsRestart = previous == nil
            || previous?.runtime !== runtime
            || settingsChanged
            || handlesChanged

        registration = Registration(
            runtime: runtime,
            bindingsByLogicalPath: nextMap,
            settingsRevision: settingsRevision,
            sink: sink,
            publishedFieldsByLogicalPath: retained,
            latestSessions: needsRestart ? [:] : reusableSessions
        )

        if needsRestart {
            restartStream()
        }
    }

    func applyBindingDelta(
        upserts: [String: String],
        removals: Set<String>,
        settingsRevision: Int,
        runtime: MosaicoRuntime,
        sink: MetadataSink
    ) {
        guard var current = registration, current.runtime === runtime else {
            let bindings = upserts.map { MosaicoSessionNoteBinding(logicalPath: $0.key, handle: $0.value) }
            update(bindings: bindings, settingsRevision: settingsRevision, runtime: runtime, sink: sink)
            return
        }

        let previousHandles = current.sortedHandles
        let settingsChanged = current.settingsRevision != settingsRevision
        current.sink = sink
        current.settingsRevision = settingsRevision

        var metadataUpserts: [String: [NoteMetadataField]] = [:]
        var metadataRemovals = Set<String>()

        for path in removals where upserts[path] == nil {
            current.bindingsByLogicalPath.removeValue(forKey: path)
            if current.publishedFieldsByLogicalPath.removeValue(forKey: path) != nil {
                metadataRemovals.insert(path)
            }
        }

        for (path, handle) in upserts {
            current.bindingsByLogicalPath[path] = handle
            if !settingsChanged, let fields = Self.fieldsForBinding(handle: handle, sessions: current.latestSessions) {
                if current.publishedFieldsByLogicalPath[path] != fields {
                    current.publishedFieldsByLogicalPath[path] = fields
                    metadataUpserts[path] = fields
                }
            } else if current.publishedFieldsByLogicalPath.removeValue(forKey: path) != nil {
                metadataRemovals.insert(path)
            }
        }

        let nextHandles = current.sortedHandles
        let handlesChanged = previousHandles != nextHandles

        if settingsChanged {
            current.latestSessions.removeAll()
            let hadPublished = !current.publishedFieldsByLogicalPath.isEmpty
            current.publishedFieldsByLogicalPath.removeAll()
            if hadPublished || !metadataRemovals.isEmpty {
                sink.replaceMetadata(byLogicalPath: [:])
            }
        } else if !metadataUpserts.isEmpty || !metadataRemovals.isEmpty {
            sink.patchMetadata(upserts: metadataUpserts, removals: metadataRemovals)
        }

        registration = current
        if settingsChanged || handlesChanged {
            restartStream()
        }
    }

    func handleLocalConfigChanged(
        settingsRevision: Int,
        runtime: MosaicoRuntime,
        sink: MetadataSink
    ) {
        guard let current = registration else { return }
        update(
            bindings: current.sortedBindings,
            settingsRevision: settingsRevision,
            runtime: runtime,
            sink: sink
        )
    }

    func cancel() {
        guard registration != nil || streamTask != nil else { return }
        registration = nil
        generation &+= 1
        streamTask?.cancel()
        streamTask = nil
        streamTaskToken = nil
    }

    private func restartStream() {
        generation &+= 1
        streamTask?.cancel()
        streamTask = nil
        streamTaskToken = nil

        guard let registration else { return }
        let handles = registration.sortedHandles
        guard !handles.isEmpty else { return }

        let activeGeneration = generation
        let token = UUID()
        streamTaskToken = token
        streamTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.runStreamLoop(handles: handles, activeGeneration: activeGeneration)
            guard self.streamTaskToken == token else { return }
            self.streamTask = nil
            self.streamTaskToken = nil
        }
    }

    private func runStreamLoop(handles: [String], activeGeneration: UInt64) async {
        var appliedRevision: UInt64 = 0
        var sessions: [String: MosaicoSessionPropertyState] = [:]

        func apply(_ delta: MosaicoSessionPropertiesDelta) {
            if delta.fullSnapshot {
                sessions = delta.changed
                appliedRevision = delta.revision
                publishFull(sessions: sessions)
                return
            }
            var changedHandles = Set<String>()
            for (handle, propState) in delta.changed {
                if sessions[handle] != propState {
                    sessions[handle] = propState
                    changedHandles.insert(handle)
                }
            }
            appliedRevision = delta.revision
            if !changedHandles.isEmpty {
                publishIncremental(changedHandles: changedHandles, sessions: sessions)
            }
        }

        while !Task.isCancelled, generation == activeGeneration {
            guard let runtime = registration?.runtime, let client = runtime.client else { return }
            do {
                let initial = try await client.sessionPropertiesDelta(
                    handles: handles,
                    sinceRevision: appliedRevision,
                    relay: nil
                )
                guard !Task.isCancelled, generation == activeGeneration else { return }
                apply(initial)

                let stream = client.subscribeRoster()
                for try await nextRev in stream {
                    guard !Task.isCancelled, generation == activeGeneration else { return }
                    guard let liveClient = registration?.runtime?.client else { return }
                    if nextRev == appliedRevision {
                        continue
                    }
                    let delta = try await liveClient.sessionPropertiesDelta(
                        handles: handles,
                        sinceRevision: appliedRevision,
                        relay: nil
                    )
                    guard !Task.isCancelled, generation == activeGeneration else { return }
                    apply(delta)
                }
            } catch {
                // Fall through to retry backoff unless cancelled or superseded.
            }
            guard !Task.isCancelled, generation == activeGeneration else { return }
            // timer-allow: retry-backoff
            try? await Task.sleep(for: .seconds(5))
        }
    }

    private func publishFull(sessions: [String: MosaicoSessionPropertyState]) {
        guard var current = registration else { return }
        current.latestSessions = sessions
        let fields = MosaicoModule.metadataFieldsByLogicalPath(
            bindings: current.sortedBindings.map { ($0.logicalPath, $0.handle) },
            sessions: sessions
        )
        current.publishedFieldsByLogicalPath = fields
        registration = current
        current.sink.replaceMetadata(byLogicalPath: fields)
    }

    private func publishIncremental(
        changedHandles: Set<String>,
        sessions: [String: MosaicoSessionPropertyState]
    ) {
        guard var current = registration else { return }
        current.latestSessions = sessions
        var upserts: [String: [NoteMetadataField]] = [:]
        var removals = Set<String>()

        for (logicalPath, handle) in current.bindingsByLogicalPath where changedHandles.contains(handle) {
            if let fields = Self.fieldsForBinding(handle: handle, sessions: sessions) {
                if current.publishedFieldsByLogicalPath[logicalPath] != fields {
                    current.publishedFieldsByLogicalPath[logicalPath] = fields
                    upserts[logicalPath] = fields
                }
            } else if current.publishedFieldsByLogicalPath.removeValue(forKey: logicalPath) != nil {
                removals.insert(logicalPath)
            }
        }
        registration = current
        if !upserts.isEmpty || !removals.isEmpty {
            current.sink.patchMetadata(upserts: upserts, removals: removals)
        }
    }

    private static func fieldsForBinding(
        handle: String,
        sessions: [String: MosaicoSessionPropertyState]
    ) -> [NoteMetadataField]? {
        let normalized = MosaicoModule.normalizeAgentHandle(handle)
        guard let state = sessions[normalized],
              state.complete,
              let hasUnanswered = state.unansweredQuestions else {
            return nil
        }
        return [
            NoteMetadataField(
                key: MosaicoModule.unansweredQuestionsPropertyKey,
                label: "Unanswered Questions",
                value: hasUnanswered ? "true" : "false"
            )
        ]
    }
}
