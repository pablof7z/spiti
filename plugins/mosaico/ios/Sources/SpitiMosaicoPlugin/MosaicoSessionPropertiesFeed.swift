import Foundation
import SpitiPluginKit

fileprivate final class WeakMosaicoPluginHostContext {
    weak var value: (any PluginHostContext)?

    init(_ value: any PluginHostContext) {
        self.value = value
    }
}

@MainActor
final class MosaicoSessionPropertiesQuerySource {
    private var contexts: [UUID: WeakMosaicoPluginHostContext] = [:]
    private var selectedID: UUID?

    func register(id: UUID, context: any PluginHostContext) {
        contexts[id] = WeakMosaicoPluginHostContext(context)
        if selectedID == nil {
            selectedID = id
        }
    }

    func remove(id: UUID) {
        contexts.removeValue(forKey: id)
        if selectedID == id {
            selectedID = nil
        }
    }

    func query(queryID: String, paramsJSON: String) async throws -> Data {
        let candidates = liveContexts()
        guard !candidates.isEmpty else {
            throw MosaicoSessionPropertiesFeedError.noQueryContext
        }

        var lastError: Error?
        for candidate in candidates {
            do {
                let data = try await candidate.context.queryPlugin(
                    pluginID: "mosaico",
                    queryID: queryID,
                    paramsJSON: paramsJSON
                )
                selectedID = candidate.id
                return data
            } catch {
                lastError = error
                if selectedID == candidate.id {
                    selectedID = nil
                }
            }
        }
        throw lastError ?? MosaicoSessionPropertiesFeedError.noQueryContext
    }

    func waitStreamChange(streamID: String, afterRev: UInt64) async throws -> UInt64 {
        let candidates = liveContexts()
        guard !candidates.isEmpty else {
            throw MosaicoSessionPropertiesFeedError.noQueryContext
        }

        var lastError: Error?
        for candidate in candidates {
            do {
                let rev = try await candidate.context.waitPluginStreamChange(
                    pluginID: "mosaico",
                    streamID: streamID,
                    afterRev: afterRev
                )
                selectedID = candidate.id
                return rev
            } catch {
                if Task.isCancelled || error is CancellationError {
                    throw error
                }
                lastError = error
                if selectedID == candidate.id {
                    selectedID = nil
                }
            }
        }
        throw lastError ?? MosaicoSessionPropertiesFeedError.noQueryContext
    }

    private func liveContexts() -> [(id: UUID, context: any PluginHostContext)] {
        contexts = contexts.filter { $0.value.value != nil }
        var result: [(id: UUID, context: any PluginHostContext)] = []
        if let selectedID,
           let selected = contexts[selectedID]?.value {
            result.append((selectedID, selected))
        }
        for (id, weakContext) in contexts where id != selectedID {
            if let context = weakContext.value {
                result.append((id, context))
            }
        }
        if result.isEmpty {
            selectedID = nil
        }
        return result
    }
}

private enum MosaicoSessionPropertiesFeedError: Error {
    case noQueryContext
}

struct MosaicoSessionNoteBinding: Equatable {
    let logicalPath: String
    let handle: String
}

@MainActor
final class MosaicoSessionPropertiesFeed {
    private static let streamID = "session_roster"

    private struct Registration {
        let bindings: [MosaicoSessionNoteBinding]
        let settingsRevision: Int
        var sink: PluginMetadataSink
        var publishedFieldsByLogicalPath: [String: [PluginNoteMetadataField]]
    }

    private struct StreamState {
        let generation: UInt64
        let handles: [String]
        var revision: UInt64
        var sessions: [String: MosaicoSessionPropertyState]
    }

    private let querySource: MosaicoSessionPropertiesQuerySource
    private var registrations: [UUID: Registration] = [:]
    private var generation: UInt64 = 0
    private var streamState: StreamState?
    private var snapshotTask: Task<Void, Never>?
    private var snapshotTaskToken: UUID?
    private var pushTask: Task<Void, Never>?
    private var pushTaskToken: UUID?
    private var cancellingPushTask: Task<Void, Never>?

    init(querySource: MosaicoSessionPropertiesQuerySource) {
        self.querySource = querySource
    }

    func update(
        id: UUID,
        bindings: [MosaicoSessionNoteBinding],
        settingsRevision: Int,
        context: any PluginHostContext,
        sink: PluginMetadataSink
    ) {
        querySource.register(id: id, context: context)

        if var current = registrations[id],
           current.bindings == bindings,
           current.settingsRevision == settingsRevision {
            current.sink = sink
            registrations[id] = current
            return
        }

        let previous = registrations[id]
        let previousByPath = Dictionary(
            (previous?.bindings ?? []).map { ($0.logicalPath, $0.handle) },
            uniquingKeysWith: { first, _ in first }
        )
        let settingsChanged = previous?.settingsRevision != settingsRevision
        var retained: [String: [PluginNoteMetadataField]] = [:]
        if !settingsChanged {
            for binding in bindings where previousByPath[binding.logicalPath] == binding.handle {
                if let existing = previous?.publishedFieldsByLogicalPath[binding.logicalPath] {
                    retained[binding.logicalPath] = existing
                }
            }
        }
        let previousPublished = previous?.publishedFieldsByLogicalPath ?? [:]
        if retained != previousPublished {
            sink.replaceMetadata(byLogicalPath: retained)
        }

        registrations[id] = Registration(
            bindings: bindings,
            settingsRevision: settingsRevision,
            sink: sink,
            publishedFieldsByLogicalPath: retained
        )
        generation &+= 1
        if let activePush = pushTask {
            activePush.cancel()
            cancellingPushTask = activePush
            pushTask = nil
            pushTaskToken = nil
        }
        startSnapshotIfNeeded()
    }

    func remove(id: UUID) {
        guard registrations.removeValue(forKey: id) != nil else { return }
        querySource.remove(id: id)
        generation &+= 1
        if let activePush = pushTask {
            activePush.cancel()
            cancellingPushTask = activePush
            pushTask = nil
            pushTaskToken = nil
        }
        if unionHandles().isEmpty {
            streamState = nil
            snapshotTask?.cancel()
            snapshotTask = nil
            snapshotTaskToken = nil
        } else {
            startSnapshotIfNeeded()
        }
    }

    private func startSnapshotIfNeeded() {
        guard snapshotTask == nil else { return }
        let handles = unionHandles()
        guard !handles.isEmpty else { return }
        let activeGeneration = generation
        let token = UUID()
        snapshotTaskToken = token

        snapshotTask = Task { @MainActor [weak self] in
            guard let self else { return }
            var shouldRetryAfterBackoff = false
            do {
                guard let params = Self.encodeJSON([
                    "handles": handles,
                    "since_revision": 0,
                ]) else {
                    if self.snapshotTaskToken == token {
                        self.snapshotTask = nil
                        self.snapshotTaskToken = nil
                    }
                    return
                }
                let data = try await self.querySource.query(
                    queryID: "session_properties_delta",
                    paramsJSON: params
                )
                let delta = try JSONDecoder().decode(
                    MosaicoSessionPropertiesDelta.self,
                    from: data
                )
                if activeGeneration == self.generation {
                    let state = StreamState(
                        generation: activeGeneration,
                        handles: handles,
                        revision: delta.revision,
                        sessions: delta.changed
                    )
                    self.streamState = state
                    self.publish(sessions: state.sessions)
                }
            } catch {
                if !Task.isCancelled && activeGeneration == self.generation {
                    try? await Task.sleep(for: .seconds(5))
                    if !Task.isCancelled && activeGeneration == self.generation && !self.unionHandles().isEmpty {
                        shouldRetryAfterBackoff = true
                    }
                }
            }
            guard self.snapshotTaskToken == token else { return }
            self.snapshotTask = nil
            self.snapshotTaskToken = nil
            if activeGeneration != self.generation || shouldRetryAfterBackoff {
                self.startSnapshotIfNeeded()
            }
            self.startPushIfReady()
        }
    }

    private func startPushIfReady() {
        guard pushTask == nil,
              let streamState,
              streamState.generation == generation,
              streamState.handles == unionHandles() else {
            return
        }

        let token = UUID()
        pushTaskToken = token
        pushTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.runPushLoop(from: streamState)
            guard self.pushTaskToken == token else { return }
            self.pushTask = nil
            self.pushTaskToken = nil
            self.startPushIfReady()
        }
    }

    private func runPushLoop(from initialState: StreamState) async {
        if let previousPush = cancellingPushTask {
            cancellingPushTask = nil
            await previousPush.value
        }
        var state = initialState
        while !Task.isCancelled, state.generation == generation {
            do {
                let nextRev = try await querySource.waitStreamChange(
                    streamID: Self.streamID,
                    afterRev: state.revision
                )
                guard !Task.isCancelled, state.generation == generation else { return }

                let deltaPayload: [String: Any] = [
                    "handles": state.handles,
                    "since_revision": state.revision,
                ]
                guard let deltaParams = Self.encodeJSON(deltaPayload) else { return }
                let deltaData = try await querySource.query(
                    queryID: "session_properties_delta",
                    paramsJSON: deltaParams
                )
                guard !Task.isCancelled, state.generation == generation else { return }

                let delta = try JSONDecoder().decode(
                    MosaicoSessionPropertiesDelta.self,
                    from: deltaData
                )
                if delta.fullSnapshot {
                    state.sessions = delta.changed
                } else {
                    for (handle, propState) in delta.changed {
                        state.sessions[handle] = propState
                    }
                }
                state.revision = max(delta.revision, nextRev)
                streamState = state
                if delta.fullSnapshot || !delta.changed.isEmpty {
                    publish(sessions: state.sessions)
                }
            } catch {
                if Task.isCancelled || state.generation != generation { return }
                try? await Task.sleep(for: .seconds(5))
                return
            }
        }
    }

    private func unionHandles() -> [String] {
        Array(Set(registrations.values.flatMap { $0.bindings.map(\.handle) })).sorted()
    }

    private func publish(sessions: [String: MosaicoSessionPropertyState]) {
        for id in Array(registrations.keys) {
            guard var registration = registrations[id] else { continue }
            let fields = MosaicoUIPlugin.metadataFieldsByLogicalPath(
                bindings: registration.bindings.map { ($0.logicalPath, $0.handle) },
                sessions: sessions
            )
            registration.publishedFieldsByLogicalPath = fields
            registrations[id] = registration
            registration.sink.replaceMetadata(byLogicalPath: fields)
        }
    }

    private static func encodeJSON(_ object: [String: Any]) -> String? {
        guard let data = try? JSONSerialization.data(withJSONObject: object) else { return nil }
        return String(data: data, encoding: .utf8)
    }
}
