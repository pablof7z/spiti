import CryptoKit
import Foundation
import NotesPeer

protocol AgentAuthSigner: Sendable {
    var endpointID: String { get }
    func sign(payload: Data) -> Data
}

struct PeerAgentAuthSigner: AgentAuthSigner {
    private let peer: LocalNotes

    init(peer: LocalNotes) {
        self.peer = peer
    }

    var endpointID: String {
        peer.endpointId()
    }

    func sign(payload: Data) -> Data {
        peer.signAgentAuth(payload: payload)
    }
}

protocol AgentBackend: Sendable {
    func fetchStatus(groupID: UUID) async throws -> AgentServerStatus
    func listSessions(groupID: UUID) async throws -> [AgentSessionSummary]
    func createSession(groupID: UUID, title: String?) async throws -> AgentSessionSummary
    func fetchSessionDetail(groupID: UUID, sessionID: UUID) async throws -> AgentSessionDetail
    func renameSession(groupID: UUID, sessionID: UUID, title: String) async throws -> AgentSessionSummary
    func deleteSession(groupID: UUID, sessionID: UUID) async throws
    func sendMessage(groupID: UUID, sessionID: UUID, clientMessageID: String, text: String) async throws -> AgentSendResult
    func stopTurn(groupID: UUID, sessionID: UUID) async throws
    func streamEvents(groupID: UUID, sessionID: UUID, afterSeq: Int) -> AsyncThrowingStream<AgentStreamEvent, Error>
}

enum AgentRequestSigning {
    static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func base64URLEncode(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func canonicalPayload(
        method: String,
        pathAndQuery: String,
        groupID: UUID,
        timestamp: Int64,
        body: Data
    ) -> Data {
        let canonical = [
            "spiti-agent-v1",
            method.uppercased(),
            pathAndQuery,
            groupID.uuidString.lowercased(),
            String(timestamp),
            sha256Hex(body),
        ].joined(separator: "\n")
        return Data(canonical.utf8)
    }

    static func applyHeaders(
        to request: inout URLRequest,
        method: String,
        pathAndQuery: String,
        groupID: UUID,
        body: Data,
        signer: AgentAuthSigner,
        timestamp: Int64 = Int64(Date().timeIntervalSince1970)
    ) {
        let payload = canonicalPayload(
            method: method,
            pathAndQuery: pathAndQuery,
            groupID: groupID,
            timestamp: timestamp,
            body: body
        )
        let signature = signer.sign(payload: payload)
        request.setValue(groupID.uuidString.lowercased(), forHTTPHeaderField: "X-Spiti-Group")
        request.setValue(signer.endpointID, forHTTPHeaderField: "X-Spiti-Endpoint")
        request.setValue(String(timestamp), forHTTPHeaderField: "X-Spiti-Timestamp")
        request.setValue(base64URLEncode(signature), forHTTPHeaderField: "X-Spiti-Signature")
    }
}

struct AgentSSEParser {
    private var currentID: Int = 0
    private var currentEvent: String = ""
    private var dataLines: [String] = []
    private var lineBuffer = Data()

    mutating func feed(byte: UInt8) -> AgentStreamEvent? {
        if byte == 0x0A { // '\n'
            let line = String(decoding: lineBuffer, as: UTF8.self)
            lineBuffer.removeAll(keepingCapacity: true)
            return feed(line: line)
        }
        lineBuffer.append(byte)
        return nil
    }

    mutating func finish() -> AgentStreamEvent? {
        if !lineBuffer.isEmpty {
            let line = String(decoding: lineBuffer, as: UTF8.self)
            lineBuffer.removeAll(keepingCapacity: true)
            if let evt = feed(line: line) {
                return evt
            }
        }
        return feed(line: "")
    }

    mutating func feed(line rawLine: String) -> AgentStreamEvent? {
        let line = rawLine.hasSuffix("\r") ? String(rawLine.dropLast()) : rawLine
        if line.isEmpty {
            defer {
                currentEvent = ""
                dataLines.removeAll(keepingCapacity: true)
            }
            guard !currentEvent.isEmpty, !dataLines.isEmpty else { return nil }
            let joined = dataLines.joined(separator: "\n")
            return Self.decodeEvent(seq: currentID, name: currentEvent, jsonString: joined)
        }
        if line.hasPrefix(":") {
            return nil
        }
        if line.hasPrefix("id:") {
            let value = line.dropFirst(3).trimmingCharacters(in: .whitespaces)
            if let parsed = Int(value) { currentID = parsed }
        } else if line.hasPrefix("event:") {
            currentEvent = line.dropFirst(6).trimmingCharacters(in: .whitespaces)
        } else if line.hasPrefix("data:") {
            let raw = line.dropFirst(5)
            let trimmed = raw.hasPrefix(" ") ? String(raw.dropFirst()) : String(raw)
            dataLines.append(trimmed)
        }
        return nil
    }

    static func decodeEvent(seq: Int, name: String, jsonString: String) -> AgentStreamEvent? {
        guard let data = jsonString.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let turnID = obj["turn_id"] as? String else {
            return nil
        }
        switch name {
        case "turn_started":
            return .turnStarted(seq: seq, turnID: turnID)
        case "text_delta":
            guard let delta = obj["delta"] as? String else { return nil }
            return .textDelta(seq: seq, turnID: turnID, delta: delta)
        case "activity":
            let id = (obj["activity_id"] as? String) ?? UUID().uuidString
            let kind = AgentActivityItem.Kind(rawValue: (obj["kind"] as? String) ?? "tool") ?? .tool
            let label = (obj["label"] as? String) ?? "Working…"
            let notePath = obj["note_path"] as? String
            let state = AgentActivityItem.State(rawValue: (obj["state"] as? String) ?? "running") ?? .running
            return .activity(seq: seq, turnID: turnID, item: AgentActivityItem(
                id: id,
                kind: kind,
                label: label,
                notePath: notePath,
                state: state
            ))
        case "note_link":
            guard let path = obj["path"] as? String else { return nil }
            let action = (obj["action"] as? String) ?? "edited"
            return .noteLink(seq: seq, turnID: turnID, path: path, action: action)
        case "turn_completed":
            let title = obj["title"] as? String
            let paths = (obj["edited_paths"] as? [String]) ?? []
            return .turnCompleted(seq: seq, turnID: turnID, title: title, editedPaths: paths)
        case "turn_stopped":
            return .turnStopped(seq: seq, turnID: turnID)
        case "turn_failed":
            let code = (obj["error_code"] as? String) ?? "failed"
            let message = (obj["message"] as? String) ?? "Agent turn failed."
            return .turnFailed(seq: seq, turnID: turnID, errorCode: code, message: message)
        default:
            return nil
        }
    }
}

final class HTTPAAgentClient: AgentBackend {
    static let defaultBaseURL = URL(string: "https://notes.f7z.io/agent")!

    private let baseURL: URL
    private let signer: AgentAuthSigner
    private let session: URLSession

    init(baseURL: URL, signer: AgentAuthSigner, session: URLSession = .shared) {
        self.baseURL = baseURL
        self.signer = signer
        self.session = session
    }

    private func buildRequest(
        method: String,
        path: String,
        groupID: UUID,
        body: Data = Data(),
        extraHeaders: [String: String] = [:]
    ) throws -> URLRequest {
        let normalizedBase = baseURL.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let url = URL(string: "\(normalizedBase)\(path)") else {
            throw AgentClientError.unconfigured
        }
        var req = URLRequest(url: url)
        req.httpMethod = method
        if !body.isEmpty {
            req.httpBody = body
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        for (k, v) in extraHeaders {
            req.setValue(v, forHTTPHeaderField: k)
        }
        AgentRequestSigning.applyHeaders(
            to: &req,
            method: method,
            pathAndQuery: path,
            groupID: groupID,
            body: body,
            signer: signer
        )
        return req
    }

    private func perform(_ request: URLRequest) async throws -> Data {
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch is CancellationError {
            throw CancellationError()
        } catch let urlError as URLError where urlError.code == .cancelled {
            throw CancellationError()
        } catch {
            throw AgentClientError.offline("Can’t reach the household agent right now.")
        }
        guard let http = response as? HTTPURLResponse else {
            throw AgentClientError.offline("Invalid server response.")
        }
        switch http.statusCode {
        case 200...299:
            return data
        case 401, 403:
            throw AgentClientError.unauthorized
        case 404:
            if let err = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                let code = err["error"] as? String
                if code == "group_not_configured" {
                    throw AgentClientError.groupNotConfigured
                }
                if code == "session_not_found" {
                    throw AgentClientError.serverError(404, "Session not found.")
                }
                if let msg = err["message"] as? String, !msg.isEmpty {
                    throw AgentClientError.serverError(404, msg)
                }
            }
            throw AgentClientError.serverError(404, "The server at this endpoint doesn’t provide the Spiti+ Agent API.")
        case 423:
            throw AgentClientError.paused
        default:
            let message = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["message"] as? String
            throw AgentClientError.serverError(http.statusCode, message ?? "Server error (\(http.statusCode)).")
        }
    }

    func fetchStatus(groupID: UUID) async throws -> AgentServerStatus {
        let path = "/v1/groups/\(groupID.uuidString.lowercased())/status"
        var request = try buildRequest(method: "GET", path: path, groupID: groupID)
        request.timeoutInterval = 10
        let data = try await perform(request)
        return try JSONDecoder().decode(AgentServerStatus.self, from: data)
    }

    func listSessions(groupID: UUID) async throws -> [AgentSessionSummary] {
        struct Envelope: Decodable { let sessions: [AgentSessionSummary] }
        let path = "/v1/groups/\(groupID.uuidString.lowercased())/sessions"
        let data = try await perform(buildRequest(method: "GET", path: path, groupID: groupID))
        return try JSONDecoder().decode(Envelope.self, from: data).sessions
    }

    func createSession(groupID: UUID, title: String?) async throws -> AgentSessionSummary {
        let path = "/v1/groups/\(groupID.uuidString.lowercased())/sessions"
        let payload = title.map { ["title": $0] } ?? [:]
        let body = try JSONSerialization.data(withJSONObject: payload)
        let data = try await perform(buildRequest(method: "POST", path: path, groupID: groupID, body: body))
        return try JSONDecoder().decode(AgentSessionSummary.self, from: data)
    }

    func fetchSessionDetail(groupID: UUID, sessionID: UUID) async throws -> AgentSessionDetail {
        let path = "/v1/groups/\(groupID.uuidString.lowercased())/sessions/\(sessionID.uuidString.lowercased())"
        let data = try await perform(buildRequest(method: "GET", path: path, groupID: groupID))
        return try JSONDecoder().decode(AgentSessionDetail.self, from: data)
    }

    func renameSession(groupID: UUID, sessionID: UUID, title: String) async throws -> AgentSessionSummary {
        let path = "/v1/groups/\(groupID.uuidString.lowercased())/sessions/\(sessionID.uuidString.lowercased())"
        let body = try JSONSerialization.data(withJSONObject: ["title": title])
        let data = try await perform(buildRequest(method: "PATCH", path: path, groupID: groupID, body: body))
        return try JSONDecoder().decode(AgentSessionSummary.self, from: data)
    }

    func deleteSession(groupID: UUID, sessionID: UUID) async throws {
        let path = "/v1/groups/\(groupID.uuidString.lowercased())/sessions/\(sessionID.uuidString.lowercased())"
        _ = try await perform(buildRequest(method: "DELETE", path: path, groupID: groupID))
    }

    func sendMessage(groupID: UUID, sessionID: UUID, clientMessageID: String, text: String) async throws -> AgentSendResult {
        let path = "/v1/groups/\(groupID.uuidString.lowercased())/sessions/\(sessionID.uuidString.lowercased())/messages"
        let body = try JSONSerialization.data(withJSONObject: [
            "client_message_id": clientMessageID,
            "text": text,
        ])
        let data = try await perform(buildRequest(method: "POST", path: path, groupID: groupID, body: body))
        return try JSONDecoder().decode(AgentSendResult.self, from: data)
    }

    func stopTurn(groupID: UUID, sessionID: UUID) async throws {
        let path = "/v1/groups/\(groupID.uuidString.lowercased())/sessions/\(sessionID.uuidString.lowercased())/stop"
        _ = try await perform(buildRequest(method: "POST", path: path, groupID: groupID))
    }

    func streamEvents(groupID: UUID, sessionID: UUID, afterSeq: Int) -> AsyncThrowingStream<AgentStreamEvent, Error> {
        let path = "/v1/groups/\(groupID.uuidString.lowercased())/sessions/\(sessionID.uuidString.lowercased())/stream"
        var extra: [String: String] = ["Accept": "text/event-stream"]
        if afterSeq > 0 {
            extra["Last-Event-ID"] = String(afterSeq)
        }
        return AsyncThrowingStream { continuation in
            let req: URLRequest
            do {
                var built = try buildRequest(method: "GET", path: path, groupID: groupID, extraHeaders: extra)
                built.timeoutInterval = 300
                req = built
            } catch {
                continuation.finish(throwing: error)
                return
            }
            let task = Task {
                do {
                    let (bytes, response) = try await session.bytes(for: req)
                    guard let http = response as? HTTPURLResponse else {
                        continuation.finish(throwing: AgentClientError.offline("Invalid streaming response."))
                        return
                    }
                    guard (200...299).contains(http.statusCode) else {
                        switch http.statusCode {
                        case 401, 403:
                            continuation.finish(throwing: AgentClientError.unauthorized)
                        case 423:
                            continuation.finish(throwing: AgentClientError.paused)
                        default:
                            continuation.finish(throwing: AgentClientError.serverError(http.statusCode, "Streaming connection failed (\(http.statusCode))."))
                        }
                        return
                    }
                    var parser = AgentSSEParser()
                    // Read raw bytes instead of `bytes.lines`, because Foundation's AsyncLineSequence
                    // skips empty lines and SSE relies on blank lines (`\n\n`) to delimit events.
                    for try await byte in bytes {
                        if Task.isCancelled { break }
                        if let event = parser.feed(byte: byte) {
                            continuation.yield(event)
                        }
                    }
                    if !Task.isCancelled, let trailing = parser.finish() {
                        continuation.yield(trailing)
                    }
                    continuation.finish()
                } catch {
                    if !Task.isCancelled {
                        continuation.finish(throwing: error)
                    } else {
                        continuation.finish()
                    }
                }
            }
            continuation.onTermination = { _ in
                task.cancel()
            }
        }
    }
}
