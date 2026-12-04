import Combine
import Foundation

struct Collaborator: Identifiable, Equatable {
    let peer: LivePeer
    let colorIndex: Int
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

    func update(_ presence: LivePresence) {
        self.presence = presence
    }

    func run(origin: URL, noteID: UUID, name: String, token: String,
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
        defer { if self.generation == generation { peers = [] } }

        let join = LiveJoin(noteID: noteID, name: LiveJoin.presentationName(name))
        var delay = 1
        while !Task.isCancelled, self.generation == generation {
            let socket = connect(request)
            let started = clock.now
            do {
                try await withTaskCancellationHandler {
                    try await socket.send(JSONEncoder().encode(join))
                    try await withThrowingTaskGroup(of: Void.self) { group in
                        group.addTask { try await self.receive(socket, generation: generation, onRevision: onRevision) }
                        group.addTask { try await self.publish(socket, generation: generation) }
                        defer { socket.close(); group.cancelAll() }
                        _ = try await group.next()
                    }
                } onCancel: { socket.close() }
            } catch {
                socket.close()
            }
            guard !Task.isCancelled, self.generation == generation else { return }
            peers = []
            if started.duration(to: clock.now) > .seconds(5) { delay = 1 }
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            delay = min(delay * 2, 8)
        }
    }

    private func receive(_ socket: LiveSocket, generation: UUID, onRevision: (Int, Bool) -> Void) async throws {
        let decoder = JSONDecoder()
        var localPeer: UUID?
        while !Task.isCancelled, self.generation == generation {
            let data = try await socket.receive()
            guard !Task.isCancelled, self.generation == generation else { return }
            let event = try decoder.decode(LiveEvent.self, from: data)
            switch event {
            case .joined(let peerID, let revision):
                guard localPeer == nil, revision > 0 else { throw SyncFailure.invalidRequest }
                localPeer = peerID
                onRevision(revision, true)
            case .changed(let revision):
                guard localPeer != nil, revision > 0 else { throw SyncFailure.invalidRequest }
                onRevision(revision, false)
            case .peer(let peer):
                guard let localPeer, peer.id != localPeer else { throw SyncFailure.invalidRequest }
                store(peer)
            case .departed(let id):
                peers.removeAll { $0.id == id }
            }
        }
    }

    private func publish(_ socket: LiveSocket, generation: UUID) async throws {
        let encoder = JSONEncoder()
        var sent: LivePresence?
        var nextHeartbeat = clock.now
        while !Task.isCancelled, self.generation == generation {
            let now = clock.now
            if peers.contains(where: { $0.expiresAt <= now }) {
                peers.removeAll { $0.expiresAt <= now }
            }
            let latest = presence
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
        if let index = peers.firstIndex(where: { $0.id == peer.id }) {
            let previous = peers[index]
            let changed = peer.range != previous.peer.range || peer.editing != previous.peer.editing
            peers[index] = Collaborator(peer: peer, colorIndex: previous.colorIndex,
                                        showNameUntil: changed ? now.advanced(by: .seconds(2)) : previous.showNameUntil,
                                        expiresAt: expiresAt)
        } else {
            let used = Set(peers.map(\.colorIndex))
            let color = (0..<5).first { !used.contains($0) } ?? peers.count % 5
            peers.append(Collaborator(peer: peer, colorIndex: color,
                                      showNameUntil: now.advanced(by: .seconds(2)), expiresAt: expiresAt))
        }
    }
}
