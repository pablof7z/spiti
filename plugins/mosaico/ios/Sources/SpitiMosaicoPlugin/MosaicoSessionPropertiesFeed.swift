import Foundation
import SpitiPluginKit

struct MosaicoSessionNoteBinding: Equatable {
    let logicalPath: String
    let handle: String
}

@MainActor
final class MosaicoSessionPropertiesFeed {
    private static let pluginID = "mosaico"
    private static let streamID = "session_roster"

    private struct Registration {
        weak var context: (any PluginHostContext)?
        let bindings: [MosaicoSessionNoteBinding]
        let settingsRevision: Int
        var sink: PluginMetadataSink
        var publishedFieldsByLogicalPath: [String: [PluginNoteMetadataField]]
    }

    private struct SessionPropertiesDeltaRequest: Encodable, Sendable {
        let handles: [String]
        let sinceRevision: UInt64

        enum CodingKeys: String, CodingKey {
            case handles
            case sinceRevision = "since_revision"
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
        context: any PluginHostContext,
        sink: PluginMetadataSink
    ) {
        if var current = registration,
           current.context.map({ ($0 as AnyObject) === (context as AnyObject) }) == true,
           current.bindings == bindings,
           current.settingsRevision == settingsRevision {
            current.sink = sink
            registration = current
            return
        }

        let previous = registration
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

        registration = Registration(
            context: context,
            bindings: bindings,
            settingsRevision: settingsRevision,
            sink: sink,
            publishedFieldsByLogicalPath: retained
        )
        restartStream()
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
        let handles = Array(Set(registration.bindings.map(\.handle))).sorted()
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
            } else {
                for (handle, propState) in delta.changed {
                    sessions[handle] = propState
                }
            }
            appliedRevision = delta.revision
            if delta.fullSnapshot || !delta.changed.isEmpty {
                publish(sessions: sessions)
            }
        }

        while !Task.isCancelled, generation == activeGeneration {
            guard let context = registration?.context else { return }
            do {
                let initial = try await fetchDelta(
                    context: context,
                    handles: handles,
                    sinceRevision: appliedRevision
                )
                guard !Task.isCancelled, generation == activeGeneration else { return }
                apply(initial)

                let stream = context.subscribePluginStream(
                    pluginID: Self.pluginID,
                    streamID: Self.streamID
                )
                for try await nextRev in stream {
                    guard !Task.isCancelled, generation == activeGeneration else { return }
                    guard let liveContext = registration?.context else { return }
                    if nextRev == appliedRevision {
                        continue
                    }
                    let delta = try await fetchDelta(
                        context: liveContext,
                        handles: handles,
                        sinceRevision: appliedRevision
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

    private func fetchDelta(
        context: any PluginHostContext,
        handles: [String],
        sinceRevision: UInt64
    ) async throws -> MosaicoSessionPropertiesDelta {
        try await context.queryPlugin(
            pluginID: Self.pluginID,
            queryID: "session_properties_delta",
            params: SessionPropertiesDeltaRequest(handles: handles, sinceRevision: sinceRevision),
            as: MosaicoSessionPropertiesDelta.self
        )
    }

    private func publish(sessions: [String: MosaicoSessionPropertyState]) {
        guard var current = registration else { return }
        let fields = MosaicoUIPlugin.metadataFieldsByLogicalPath(
            bindings: current.bindings.map { ($0.logicalPath, $0.handle) },
            sessions: sessions
        )
        current.publishedFieldsByLogicalPath = fields
        registration = current
        current.sink.replaceMetadata(byLogicalPath: fields)
    }
}
