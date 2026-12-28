import Foundation
import Network
#if canImport(TTS29PlayerBridge)
import TTS29PlayerBridge
#endif

/// Dedicated external TCP/NDJSON transport for querying item titles from the local TTS29 player bridge.
enum TTS29PlayerBridgeClient {
    #if targetEnvironment(macCatalyst) && canImport(TTS29PlayerBridge)
    nonisolated static func fetchItemTitle(itemID: String) async -> String? {
        guard let endpoint = PlayerBridgeDiscovery.readEndpoint(),
              let port = NWEndpoint.Port(rawValue: endpoint.port) else {
            return nil
        }
        let connection = NWConnection(host: .ipv4(.loopback), port: port, using: .tcp)
        let queue = DispatchQueue(label: "app.pfer.spiti.tts29.link-title")
        defer { connection.cancel() }

        let connected: Bool = await withCheckedContinuation { cont in
            let lock = NSLock()
            var resumed = false
            func finish(_ ok: Bool) {
                lock.lock()
                defer { lock.unlock() }
                guard !resumed else { return }
                resumed = true
                cont.resume(returning: ok)
            }
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready: finish(true)
                case .failed, .cancelled: finish(false)
                default: break
                }
            }
            queue.asyncAfter(deadline: .now() + 2.0) { finish(false) }
            connection.start(queue: queue)
        }
        guard connected else { return nil }

        let encoder = JSONEncoder()
        guard let authData = try? encoder.encode(PlayerBridgeClientMessage.auth(token: endpoint.token)),
              let subData = try? encoder.encode(PlayerBridgeClientMessage.subscribe(itemID: itemID)) else {
            return nil
        }
        var payload = Data()
        payload.append(authData)
        payload.append(0x0A)
        payload.append(subData)
        payload.append(0x0A)

        let sent: Bool = await withCheckedContinuation { cont in
            connection.send(content: payload, completion: .contentProcessed { error in
                cont.resume(returning: error == nil)
            })
        }
        guard sent else { return nil }

        return await withCheckedContinuation { cont in
            let lock = NSLock()
            var resumed = false
            var buffer = Data()
            func finish(_ value: String?) {
                lock.lock()
                defer { lock.unlock() }
                guard !resumed else { return }
                resumed = true
                cont.resume(returning: value)
            }
            queue.asyncAfter(deadline: .now() + 2.0) { finish(nil) }

            func readNext() {
                connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, isComplete, error in
                    if let data, !data.isEmpty {
                        buffer.append(data)
                        while let newlineIndex = buffer.firstIndex(of: 0x0A) {
                            let line = buffer.prefix(upTo: newlineIndex)
                            buffer.removeSubrange(...newlineIndex)
                            if let msg = try? JSONDecoder().decode(PlayerBridgeServerMessage.self, from: line) {
                                switch msg {
                                case .snapshot(let snap):
                                    if snap.itemID == itemID {
                                        let subject = snap.rootItem?.subject.trimmingCharacters(in: .whitespacesAndNewlines)
                                        finish(subject?.isEmpty == false ? subject : nil)
                                        return
                                    }
                                case .activePlayback:
                                    break
                                }
                            }
                        }
                    }
                    if isComplete || error != nil {
                        finish(nil)
                        return
                    }
                    readNext()
                }
            }
            readNext()
        }
    }
    #endif
}
