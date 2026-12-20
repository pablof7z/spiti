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
    static let shared = MosaicoSessionPropertiesQuerySource()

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
    static let shared = MosaicoSessionPropertiesFeed(
        querySource: .shared
    )

    private struct Registration {
        let bindings: [MosaicoSessionNoteBinding]
        let settingsRevision: Int
        var sink: PluginMetadataSink
        var publishedFieldsByLogicalPath: [String: [PluginNoteMetadataField]]
    }

    private struct SnapshotState {
        let generation: UInt64
        let handles: [String]
        var revision: String
    }

    private let querySource: MosaicoSessionPropertiesQuerySource
    private var registrations: [UUID: Registration] = [:]
    private var generation: UInt64 = 0
    private var snapshotState: SnapshotState?
    private var snapshotTask: Task<Void, Never>?
    private var pollTask: Task<Void, Never>?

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
        sink.replaceMetadata(byLogicalPath: retained)

        registrations[id] = Registration(
            bindings: bindings,
            settingsRevision: settingsRevision,
            sink: sink,
            publishedFieldsByLogicalPath: retained
        )
        generation &+= 1
        startSnapshotIfNeeded()
    }

    func remove(id: UUID) {
        guard registrations.removeValue(forKey: id) != nil else { return }
        querySource.remove(id: id)
        generation &+= 1
        if unionHandles().isEmpty {
            snapshotState = nil
        } else {
            startSnapshotIfNeeded()
        }
    }

    private func startSnapshotIfNeeded() {
        guard snapshotTask == nil else { return }
        let handles = unionHandles()
        guard !handles.isEmpty else { return }
        let activeGeneration = generation

        snapshotTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                guard let params = Self.encodeJSON(["handles": handles]) else { return }
                let data = try await self.querySource.query(
                    queryID: "session_properties",
                    paramsJSON: params
                )
                let snapshot = try JSONDecoder().decode(
                    MosaicoSessionPropertiesSnapshot.self,
                    from: data
                )
                if activeGeneration == self.generation {
                    self.snapshotState = SnapshotState(
                        generation: activeGeneration,
                        handles: handles,
                        revision: snapshot.revision
                    )
                    self.publish(snapshot: snapshot)
                }
            } catch {
                if Task.isCancelled { return }
                if activeGeneration == self.generation {
                    try? await Task.sleep(for: .seconds(5))
                }
            }
            self.snapshotTask = nil
            if activeGeneration != self.generation {
                self.startSnapshotIfNeeded()
            }
            self.startPollIfReady()
        }
    }

    private func startPollIfReady() {
        guard pollTask == nil,
              let snapshotState,
              snapshotState.generation == generation,
              snapshotState.handles == unionHandles() else {
            return
        }

        pollTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.runPollLoop(from: snapshotState)
            self.pollTask = nil
            self.startPollIfReady()
        }
    }

    private func runPollLoop(from initialState: SnapshotState) async {
        var state = initialState
        while !Task.isCancelled, state.generation == generation {
            let waitPayload: [String: Any] = [
                "handles": state.handles,
                "since_revision": state.revision,
                "timeout_ms": 20_000,
            ]
            guard let waitParams = Self.encodeJSON(waitPayload) else { return }
            do {
                let waitData = try await querySource.query(
                    queryID: "wait_session_properties",
                    paramsJSON: waitParams
                )
                guard state.generation == generation else { return }
                let response = try JSONDecoder().decode(
                    MosaicoWaitSessionPropertiesResponse.self,
                    from: waitData
                )
                state.revision = response.snapshot.revision
                snapshotState = state
                if response.changed {
                    publish(snapshot: response.snapshot)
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

    private func publish(snapshot: MosaicoSessionPropertiesSnapshot) {
        for id in Array(registrations.keys) {
            guard var registration = registrations[id] else { continue }
            let fields = MosaicoUIPlugin.metadataFieldsByLogicalPath(
                bindings: registration.bindings.map { ($0.logicalPath, $0.handle) },
                snapshot: snapshot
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
