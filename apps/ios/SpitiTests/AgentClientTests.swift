import CryptoKit
import XCTest
@testable import Spiti

private struct TestEd25519Signer: AgentAuthSigner {
    let privateKey = Curve25519.Signing.PrivateKey()

    var endpointID: String {
        privateKey.publicKey.rawRepresentation.map { String(format: "%02x", $0) }.joined()
    }

    func sign(payload: Data) -> Data {
        (try? privateKey.signature(for: payload)) ?? Data()
    }
}

private final class StubAgentBackend: AgentBackend, @unchecked Sendable {
    var statusError: AgentClientError?
    var sendError: AgentClientError?
    var sessionsByGroup: [UUID: [AgentSessionSummary]] = [:]
    var streamEventsToEmit: [AgentStreamEvent] = []

    func fetchStatus(groupID: UUID) async throws -> AgentServerStatus {
        if let statusError { throw statusError }
        return AgentServerStatus(groupID: groupID, available: true, paused: false, memberID: "m1", memberName: "Pablo")
    }

    func listSessions(groupID: UUID) async throws -> [AgentSessionSummary] {
        sessionsByGroup[groupID] ?? []
    }

    func createSession(groupID: UUID, title: String?) async throws -> AgentSessionSummary {
        let s = AgentSessionSummary(id: UUID(), groupID: groupID, title: title ?? "New session", status: .idle)
        sessionsByGroup[groupID, default: []].insert(s, at: 0)
        return s
    }

    func fetchSessionDetail(groupID: UUID, sessionID: UUID) async throws -> AgentSessionDetail {
        let s = (sessionsByGroup[groupID] ?? []).first { $0.id == sessionID }
            ?? AgentSessionSummary(id: sessionID, groupID: groupID, title: "Session", status: .idle)
        return AgentSessionDetail(session: s, transcript: [], lastEventSeq: 0)
    }

    func renameSession(groupID: UUID, sessionID: UUID, title: String) async throws -> AgentSessionSummary {
        AgentSessionSummary(id: sessionID, groupID: groupID, title: title, status: .idle)
    }

    func deleteSession(groupID: UUID, sessionID: UUID) async throws {
        sessionsByGroup[groupID]?.removeAll { $0.id == sessionID }
    }

    func sendMessage(groupID: UUID, sessionID: UUID, clientMessageID: String, text: String) async throws -> AgentSendResult {
        if let sendError { throw sendError }
        return AgentSendResult(turnID: "turn-1", status: .streaming, sessionID: sessionID, deduplicated: false)
    }

    func stopTurn(groupID: UUID, sessionID: UUID) async throws {}

    func streamEvents(groupID: UUID, sessionID: UUID, afterSeq: Int) -> AsyncThrowingStream<AgentStreamEvent, Error> {
        let events = streamEventsToEmit.filter { $0.seq > afterSeq }
        return AsyncThrowingStream { continuation in
            for event in events {
                continuation.yield(event)
            }
            continuation.finish()
        }
    }
}

final class AgentClientTests: XCTestCase {
    func testEd25519CanonicalRequestSigningVerifiesWithPublicKey() throws {
        let signer = TestEd25519Signer()
        let groupID = UUID()
        let body = Data("{\"text\":\"hello\"}".utf8)
        var req = URLRequest(url: URL(string: "https://agent.f7z.io/v1/groups/\(groupID.uuidString.lowercased())/sessions")!)
        AgentRequestSigning.applyHeaders(
            to: &req,
            method: "POST",
            pathAndQuery: "/v1/groups/\(groupID.uuidString.lowercased())/sessions",
            groupID: groupID,
            body: body,
            signer: signer,
            timestamp: 1_765_280_000
        )

        XCTAssertEqual(req.value(forHTTPHeaderField: "X-Spiti-Group"), groupID.uuidString.lowercased())
        XCTAssertEqual(req.value(forHTTPHeaderField: "X-Spiti-Endpoint"), signer.endpointID)
        XCTAssertEqual(req.value(forHTTPHeaderField: "X-Spiti-Timestamp"), "1765280000")

        let sigB64 = try XCTUnwrap(req.value(forHTTPHeaderField: "X-Spiti-Signature"))
        let padded = sigB64
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
            .padding(toLength: ((sigB64.count + 3) / 4) * 4, withPad: "=", startingAt: 0)
        let sigData = try XCTUnwrap(Data(base64Encoded: padded))
        let expectedPayload = AgentRequestSigning.canonicalPayload(
            method: "POST",
            pathAndQuery: "/v1/groups/\(groupID.uuidString.lowercased())/sessions",
            groupID: groupID,
            timestamp: 1_765_280_000,
            body: body
        )
        XCTAssertTrue(signer.privateKey.publicKey.isValidSignature(sigData, for: expectedPayload))
    }

    func testSSEParserHandlesDeltasActivitiesNoteLinksAndCompletion() {
        var parser = AgentSSEParser()
        let lines = [
            ": keepalive",
            "id: 1",
            "event: text_delta",
            "data: {\"turn_id\":\"t1\",\"delta\":\"Hello \"}",
            "",
            "id: 2",
            "event: note_link",
            "data: {\"turn_id\":\"t1\",\"path\":\"projects/kitchen.md\",\"action\":\"edited\"}",
            "",
            "id: 3",
            "event: turn_completed",
            "data: {\"turn_id\":\"t1\",\"title\":\"Kitchen\",\"edited_paths\":[\"projects/kitchen.md\"]}",
            "",
        ]
        var decoded: [AgentStreamEvent] = []
        for line in lines {
            if let evt = parser.feed(line: line) {
                decoded.append(evt)
            }
        }
        XCTAssertEqual(decoded.count, 3)
        XCTAssertEqual(decoded[0], .textDelta(seq: 1, turnID: "t1", delta: "Hello "))
        XCTAssertEqual(decoded[1], .noteLink(seq: 2, turnID: "t1", path: "projects/kitchen.md", action: "edited"))
        XCTAssertEqual(decoded[2], .turnCompleted(seq: 3, turnID: "t1", title: "Kitchen", editedPaths: ["projects/kitchen.md"]))
    }

    @MainActor
    func testAgentConnectionStatusRequiresSuccessfulCheckAndRecovers() async {
        let group = UUID()
        let backend = StubAgentBackend()
        let store = AgentStore(groupID: group, backend: backend)
        XCTAssertEqual(store.statusText, "Unchecked")
        XCTAssertFalse(store.canStartSession)

        backend.statusError = .groupNotConfigured
        await store.refreshSessions()
        XCTAssertEqual(store.statusText, "Unavailable")
        XCTAssertEqual(store.unavailabilityMessage, AgentClientError.groupNotConfigured.localizedDescription)
        XCTAssertFalse(store.canStartSession)

        backend.statusError = .serverError(404, "The server at this endpoint doesn’t provide the Spiti+ Agent API.")
        await store.refreshSessions()
        XCTAssertEqual(store.statusText, "Unavailable")
        XCTAssertEqual(store.unavailabilityMessage, backend.statusError?.localizedDescription)
        XCTAssertFalse(store.canStartSession)

        backend.statusError = nil
        await store.refreshSessions()
        XCTAssertEqual(store.statusText, "Connected")
        XCTAssertNil(store.unavailabilityMessage)
        XCTAssertTrue(store.canStartSession)
    }

    @MainActor
    func testAgentPreferenceIsPerGroupAndMigratesOnlyTheOldDefault() async throws {
        let suite = "AgentPreferencesTests-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let group = UUID()
        let otherGroup = UUID()
        let backend = StubAgentBackend()
        let store = AgentStore(groupID: group, backend: backend)

        XCTAssertTrue(AgentPreferences.isEnabled(for: group, defaults: defaults))
        store.setEnabled(false, for: group, defaults: defaults)
        XCTAssertFalse(AgentPreferences.isEnabled(for: group, defaults: defaults))
        XCTAssertTrue(AgentPreferences.isEnabled(for: otherGroup, defaults: defaults))
        XCTAssertEqual(store.statusText, "Off")
        await store.refreshSessions()
        XCTAssertFalse(store.hasCheckedConnection)
        let session = await store.sendPrompt(text: "Synthetic prompt", in: nil)
        XCTAssertNil(session)
        XCTAssertTrue(backend.sessionsByGroup.isEmpty)

        store.setEnabled(true, for: group, defaults: defaults)
        await store.refreshSessions()
        XCTAssertTrue(store.canStartSession)

        AgentPreferences.setURLString("https://agent.f7z.io/", for: group, defaults: defaults)
        XCTAssertEqual(AgentPreferences.url(for: group, defaults: defaults).absoluteString, "https://notes.f7z.io/agent")
        AgentPreferences.setURLString("https://example.com/custom-agent", for: group, defaults: defaults)
        XCTAssertEqual(AgentPreferences.url(for: group, defaults: defaults).absoluteString, "https://example.com/custom-agent")
    }

    @MainActor
    func testAgentStoreHandlesStreamingPausedLocalFolderAndOfflineCache() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("spiti-agent-cache-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let cacheURL = dir.appendingPathComponent("agent-cache.json")

        let groupA = UUID()
        let backend = StubAgentBackend()
        backend.streamEventsToEmit = [
            .textDelta(seq: 1, turnID: "turn-1", delta: "Compared 3 options."),
            .noteLink(seq: 2, turnID: "turn-1", path: "projects/kitchen.md", action: "edited"),
            .turnCompleted(seq: 3, turnID: "turn-1", title: "Kitchen research", editedPaths: ["projects/kitchen.md"]),
        ]

        let store = AgentStore(groupID: groupA, isLocalFolderOnly: false, backend: backend, cacheURL: cacheURL)
        let sessionID = await store.sendPrompt(text: "Research kitchen tiles", in: nil)
        XCTAssertNotNil(sessionID)

        try await Task.sleep(for: .milliseconds(80))
        let transcript = store.transcripts[sessionID!] ?? []
        XCTAssertEqual(transcript.count, 2)
        XCTAssertEqual(transcript[1].text, "Compared 3 options.")
        XCTAssertEqual(transcript[1].editedPaths, ["projects/kitchen.md"])

        // Offline reload reads cached session & transcript cleanly.
        let offlineStore = AgentStore(groupID: groupA, isLocalFolderOnly: false, backend: nil, cacheURL: cacheURL)
        XCTAssertEqual(offlineStore.sessions.count, 1)
        XCTAssertEqual(offlineStore.transcripts[sessionID!]?.count, 2)

        // Paused state surfaces cleanly on 423.
        backend.sendError = .paused
        _ = await store.sendPrompt(text: "Another message", in: sessionID)
        XCTAssertTrue(store.isPaused)
        XCTAssertNotNil(store.sendErrorMessage)

        // Local-folder-only Mac mode shows clear unavailable message.
        let localOnlyStore = AgentStore(groupID: nil, isLocalFolderOnly: true, backend: nil, cacheURL: nil)
        XCTAssertTrue(localOnlyStore.isLocalFolderOnly)
        XCTAssertNotNil(localOnlyStore.unavailabilityMessage)
    }

    func testSSEParserFeedsRawBytesPreservingBlankLineBoundariesAndUTF8() {
        var parser = AgentSSEParser()
        let raw = ": keepalive\n\nid: 1\nevent: text_delta\ndata: {\"turn_id\":\"t1\",\"delta\":\"Καλημέρα \"}\n\nid: 2\r\nevent: turn_completed\r\ndata: {\"turn_id\":\"t1\",\"title\":\"Nosara\",\"edited_paths\":[\"nosara.md\"]}\r\n\r\n"
        var decoded: [AgentStreamEvent] = []
        for byte in Data(raw.utf8) {
            if let evt = parser.feed(byte: byte) {
                decoded.append(evt)
            }
        }
        if let trailing = parser.finish() {
            decoded.append(trailing)
        }
        XCTAssertEqual(decoded.count, 2)
        XCTAssertEqual(decoded[0], .textDelta(seq: 1, turnID: "t1", delta: "Καλημέρα "))
        XCTAssertEqual(decoded[1], .turnCompleted(seq: 2, turnID: "t1", title: "Nosara", editedPaths: ["nosara.md"]))
    }

    func testAgentMarkdownParserAndNotePathLinkification() {
        let md = """
        ## Tools available

        - **Read files**: Markdown and text.
          - `crm/pantelis.md`
        1. Create a note at nosara-weather-for-upcoming-trip.md
        > Note: check [Nosara](nosara-weather-for-upcoming-trip.md) and https://example.com/a.md

        ```bash
        echo "hi"
        ```
        """
        let blocks = AgentMarkdownBlock.parse(md)
        XCTAssertEqual(blocks, [
            .heading(level: 2, text: "Tools available"),
            .bulletItem(indent: 0, text: "**Read files**: Markdown and text."),
            .bulletItem(indent: 1, text: "`crm/pantelis.md`"),
            .numberedItem(indent: 0, number: "1", text: "Create a note at nosara-weather-for-upcoming-trip.md"),
            .blockquote(text: "Note: check [Nosara](nosara-weather-for-upcoming-trip.md) and https://example.com/a.md"),
            .codeBlock(language: "bash", code: "echo \"hi\""),
        ])

        let linked = AgentMarkdownBlock.linkifyNotePaths("Created `crm/pantelis.md` and nosara.md; ignored /Users/p/a.md and https://x.io/b.md and [X](x.md)")
        XCTAssertTrue(linked.contains("[crm/pantelis.md](spiti-note://open/crm/pantelis.md)"))
        XCTAssertTrue(linked.contains("[nosara.md](spiti-note://open/nosara.md)"))
        XCTAssertTrue(linked.contains("/Users/p/a.md"))
        XCTAssertTrue(linked.contains("https://x.io/b.md"))
        XCTAssertTrue(linked.contains("[X](x.md)"))

        XCTAssertEqual(AgentMarkdownBlock.resolveNotePath(from: URL(string: "spiti-note://open/crm/pantelis.md")!), "crm/pantelis.md")
        XCTAssertEqual(AgentMarkdownBlock.resolveNotePath(from: URL(string: "nosara.md")!), "nosara.md")
        XCTAssertNil(AgentMarkdownBlock.resolveNotePath(from: URL(string: "https://example.com/nosara.md")!))
    }
}
