import Combine
import Foundation

struct Collaborator: Identifiable, Equatable {
    let peer: LivePeer
    let showNameUntil: ContinuousClock.Instant
    let expiresAt: ContinuousClock.Instant

    var id: UUID { peer.id }
}

struct LiveSocket {
    let send: (Data) async throws -> Void
    let receive: () async throws -> Data
    let close: @Sendable () -> Void
}

@MainActor
final class LiveNoteSession: ObservableObject {
    @Published private(set) var peers: [Collaborator] = []
    @Published private(set) var highlights = LiveEditHighlights()
    private var recentHighlights: [LiveEditHighlights] = []
    private var activity = 0
    private var presence = LivePresence(editing: false)
    private var generation = UUID()
    private let connect: (URLRequest) -> LiveSocket
    private let clock = ContinuousClock()

    init() {
        let session = URLSession(configuration: .ephemeral, delegate: RejectRedirects(), delegateQueue: nil)
        connect = { request in
            let task = session.webSocketTask(with: request)
            task.maximumMessageSize = 1024
            task.resume()
            return LiveSocket(send: { bytes in
                try await task.send(.string(String(decoding: bytes, as: UTF8.self)))
            }, receive: {
                guard case .string(let text) = try await task.receive() else { throw SyncFailure.invalidRequest }
                return Data(text.utf8)
            }, close: { task.cancel(with: .goingAway, reason: nil) })
        }
    }

    init(connect: @escaping (URLRequest) -> LiveSocket) {
        self.connect = connect
    }

    func highlights(at revision: Int) -> LiveEditHighlights? {
        if highlights.revision == revision { return highlights }
        return recentHighlights.last { $0.revision == revision }
    }

    private func recordHighlights(_ next: LiveEditHighlights) {
        guard next != highlights else { return }
        if highlights.revision != nil {
            recentHighlights.append(highlights)
            if recentHighlights.count > 8 { recentHighlights.removeFirst() }
        }
        highlights = next
    }

    func update(_ presence: LivePresence) {
        self.presence = presence
    }

    func typed() {
        activity += 1
    }

    func run(origin: URL, noteID: UUID, name: String, token: String,
             onWriteID: @escaping (UUID?) -> Void = { _ in },
             onRevision: @escaping (Int, Bool) -> Void) async {
        guard var url = URLComponents(url: origin, resolvingAgainstBaseURL: false), url.scheme == "https" else { return }
        url.scheme = "wss"
        url.path = "/v1/live"
        guard let endpoint = url.url else { return }
        var request = URLRequest(url: endpoint)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let generation = UUID()
        self.generation = generation
        peers = []
        defer {
            if self.generation == generation {
                peers = []
                onWriteID(nil)
            }
        }

        let join = LiveJoin(noteID: noteID, name: LiveJoin.presentationName(name))
        var delay = 1
        while !Task.isCancelled, self.generation == generation {
            let socket = connect(request)
            let started = clock.now
            let initialActivity = activity
            do {
                try await withTaskCancellationHandler {
                    try await socket.send(JSONEncoder().encode(join))
                    try await withThrowingTaskGroup(of: Void.self) { group in
                        group.addTask { try await self.receive(socket, generation: generation, onWriteID: onWriteID, onRevision: onRevision) }
                        group.addTask { try await self.publish(socket, generation: generation, initialActivity: initialActivity) }
                        defer { socket.close(); group.cancelAll() }
                        _ = try await group.next()
                    }
                } onCancel: { socket.close() }
            } catch {
                socket.close()
            }
            guard !Task.isCancelled, self.generation == generation else { return }
            peers = []
            onWriteID(nil)
            if started.duration(to: clock.now) > .seconds(5) { delay = 1 }
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            delay = min(delay * 2, 8)
        }
    }

    private func receive(_ socket: LiveSocket, generation: UUID, onWriteID: (UUID?) -> Void,
                         onRevision: (Int, Bool) -> Void) async throws {
        let decoder = JSONDecoder()
        var localPeer: UUID?
        while !Task.isCancelled, self.generation == generation {
            let data = try await socket.receive()
            guard !Task.isCancelled, self.generation == generation else { return }
            let event = try decoder.decode(LiveEvent.self, from: data)
            switch event {
            case .joined(let peerID, let revision, let writeID):
                guard localPeer == nil, revision > 0 else { throw SyncFailure.invalidRequest }
                localPeer = peerID
                var next = highlights
                next.join(at: revision)
                recordHighlights(next)
                onWriteID(writeID)
                onRevision(revision, true)
            case .changed(let edit):
                guard localPeer != nil, edit.revision > 0 else { throw SyncFailure.invalidRequest }
                var next = highlights
                next.apply(edit)
                recordHighlights(next)
                onRevision(edit.revision, false)
            case .peer(let peer):
                guard let localPeer, peer.id != localPeer else { throw SyncFailure.invalidRequest }
                store(peer)
            case .departed(let id):
                peers.removeAll { $0.id == id }
            }
        }
    }

    private func publish(_ socket: LiveSocket, generation: UUID, initialActivity: Int) async throws {
        let encoder = JSONEncoder()
        var sent: LivePresence?
        var nextHeartbeat = clock.now
        while !Task.isCancelled, self.generation == generation {
            let now = clock.now
            if peers.contains(where: { $0.expiresAt <= now }) {
                peers.removeAll { $0.expiresAt <= now }
            }
            var latest = presence
            latest.activity = activity > initialActivity ? activity - initialActivity : nil
            if latest != sent || now >= nextHeartbeat {
                try await socket.send(encoder.encode(latest))
                sent = latest
                nextHeartbeat = now.advanced(by: .seconds(2))
            }
            try await Task.sleep(for: .milliseconds(100))
        }
    }

    private func store(_ peer: LivePeer) {
        guard (1...6000).contains(peer.leaseMS) else { return }
        let now = clock.now
        let expiresAt = now.advanced(by: .milliseconds(peer.leaseMS))
        let index = peers.firstIndex(where: { $0.id == peer.id })
        let previous = index.map { peers[$0] }
        let typed = (peer.activity ?? 0) > (previous?.peer.activity ?? 0)
        let remaining = min(5000, max(0, peer.typingMS ?? 0))
        let deadline = typed ? now.advanced(by: .milliseconds(remaining)) : previous?.showNameUntil ?? now
        let collaborator = Collaborator(peer: peer, showNameUntil: deadline, expiresAt: expiresAt)
        if let index {
            peers[index] = collaborator
        } else {
            peers.append(collaborator)
        }
    }
}
