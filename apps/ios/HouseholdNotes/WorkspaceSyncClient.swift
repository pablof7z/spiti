import Combine
import Foundation

@MainActor
final class WorkspaceSyncCoordinator: ObservableObject {
    @Published private(set) var status: SyncCoordinator.Status
    let store: WorkspaceStore
    private let enabled: Bool
    private let origin: URL?
    private let credential: InstallationCredential
    private var active = false
    private var running: Task<Void, Never>?
    private var liveTask: Task<Void, Never>?
    private var liveSocket: URLSessionWebSocketTask?
    private var subscribedPath: String?
    private var needsAnotherPass = false

    @Published private(set) var livePeers: [Collaborator] = []

    init(store: WorkspaceStore, origin: URL?, credential: InstallationCredential) {
        self.store = store
        self.origin = origin
        self.enabled = origin != nil
        self.credential = credential
        self.status = origin == nil ? .localOnly : (store.hasPendingChanges ? .waiting : .synced)

        store.didSave = { [weak self] in self?.kick() }
        store.onLocalDelta = { [weak self] path, delta in
            self?.sendLiveDelta(path: path, delta: delta)
        }
    }

    func setActive(_ active: Bool) {
        self.active = active
        if active {
            kick()
            if let path = subscribedPath {
                connectLive(path: path)
            }
        } else {
            running?.cancel()
            running = nil
            disconnectLive()
        }
    }

    func credentialChanged() {
        status = store.hasPendingChanges ? .waiting : .synced
        kick()
    }

    func kick() {
        guard enabled, active else { return }
        if running != nil {
            needsAnotherPass = true
            return
        }
        running = Task { [weak self] in
            await self?.runSyncLoop()
        }
    }

    func subscribeLive(path: String) {
        subscribedPath = path
        livePeers = []
        guard enabled, active else { return }
        connectLive(path: path)
    }

    func unsubscribeLive() {
        subscribedPath = nil
        livePeers = []
        disconnectLive()
    }

    private func runSyncLoop() async {
        defer { running = nil }
        while active && enabled {
            needsAnotherPass = false
            do {
                try await syncOnce()
                status = store.hasPendingChanges ? .waiting : .synced
                if !needsAnotherPass {
                    try await Task.sleep(for: .seconds(8))
                }
            } catch SyncFailure.approvalRequired {
                status = .approvalRequired
                return
            } catch SyncFailure.requestTooLarge {
                status = .requestTooLarge
                return
            } catch SyncFailure.invalidRequest {
                status = .invalidRequest
                return
            } catch is CancellationError {
                return
            } catch {
                status = .waiting
                do {
                    try await Task.sleep(for: .seconds(3))
                } catch {
                    return
                }
            }
        }
    }

    private func syncOnce() async throws {
        guard let origin, let token = try credential.read() else {
            throw SyncFailure.approvalRequired
        }
        var request = URLRequest(url: origin.appendingPathComponent("v2/workspace/sync"))
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 20

        let payload = ["files": store.prepareSyncPayload()]
        request.httpBody = try JSONEncoder().encode(payload)

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw SyncFailure.unavailable }
        switch http.statusCode {
        case 200:
            let decoded = try JSONDecoder().decode(WorkspaceServerSyncResponse.self, from: data)
            try store.applySyncResponse(decoded)
        case 401, 403:
            throw SyncFailure.approvalRequired
        case 413:
            throw SyncFailure.requestTooLarge
        case 400:
            throw SyncFailure.invalidRequest
        default:
            throw SyncFailure.unavailable
        }
    }

    // MARK: - Live WebSocket (/v2/live)

    private func connectLive(path: String) {
        disconnectLive()
        guard let origin, let token = try? credential.read() else { return }
        guard var components = URLComponents(url: origin.appendingPathComponent("v2/live"), resolvingAgainstBaseURL: false) else {
            return
        }
        components.scheme = components.scheme == "https" ? "wss" : "ws"
        guard let wsURL = components.url else { return }

        var request = URLRequest(url: wsURL)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let socket = URLSession.shared.webSocketTask(with: request)
        liveSocket = socket
        socket.resume()

        let name = LiveJoin.presentationName(store.displayName)
        let subscribePayload: [String: Any] = ["type": "subscribe", "path": path, "name": name]
        if let data = try? JSONSerialization.data(withJSONObject: subscribePayload),
           let text = String(data: data, encoding: .utf8) {
            socket.send(.string(text)) { _ in }
        }

        liveTask = Task { [weak self, weak socket] in
            guard let socket else { return }
            while !Task.isCancelled {
                do {
                    let message = try await socket.receive()
                    if case .string(let text) = message {
                        self?.handleLiveMessage(text)
                    }
                } catch {
                    break
                }
            }
        }
    }

    private func disconnectLive() {
        liveTask?.cancel()
        liveTask = nil
        liveSocket?.cancel(with: .normalClosure, reason: nil)
        liveSocket = nil
    }

    private func sendLiveDelta(path: String, delta: Data) {
        guard let socket = liveSocket, subscribedPath == path, !delta.isEmpty else { return }
        let payload: [String: Any] = [
            "type": "loro",
            "path": path,
            "update": delta.base64EncodedString(),
        ]
        if let data = try? JSONSerialization.data(withJSONObject: payload),
           let text = String(data: data, encoding: .utf8) {
            socket.send(.string(text)) { _ in }
        }
    }

    private func handleLiveMessage(_ raw: String) {
        guard let data = raw.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = obj["type"] as? String else { return }

        switch type {
        case "subscribed":
            if let path = obj["path"] as? String,
               let snapB64 = obj["snapshot"] as? String,
               let bytes = Data(base64Encoded: snapB64) {
                store.applyLiveDelta(path: path, bytes: bytes)
            }
        case "loro":
            if let path = obj["path"] as? String,
               let updateB64 = obj["update"] as? String,
               let bytes = Data(base64Encoded: updateB64) {
                store.applyLiveDelta(path: path, bytes: bytes)
            }
        case "workspace_changed":
            kick()
        case "peer":
            if let peerIDStr = obj["peerID"] as? String,
               let peerID = UUID(uuidString: peerIDStr),
               let name = obj["name"] as? String {
                let editing = (obj["editing"] as? Bool) ?? false
                let leaseMS = (obj["leaseMS"] as? Int) ?? 15000
                let peer = LivePeer(peerID: peerID, name: name, editing: editing, range: nil, leaseMS: leaseMS)
                let now = ContinuousClock.now
                let entry = Collaborator(peer: peer, showNameUntil: now.advanced(by: .seconds(5)), expiresAt: now.advanced(by: .milliseconds(leaseMS)))
                livePeers.removeAll { $0.peer.peerID == peerID }
                livePeers.append(entry)
            }
        case "departed":
            if let peerIDStr = obj["peerID"] as? String, let peerID = UUID(uuidString: peerIDStr) {
                livePeers.removeAll { $0.peer.peerID == peerID }
            }
        default:
            break
        }
    }
}
