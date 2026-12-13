import Foundation
import NotesPeer
import SwiftUI

enum AgentEndpointPreferences {
    private static func key(for groupID: UUID) -> String {
        "spiti-agent-endpoint-\(groupID.uuidString.lowercased())"
    }

    static func url(for groupID: UUID, defaults: UserDefaults = .standard) -> URL {
        if let raw = defaults.string(forKey: key(for: groupID))?.trimmingCharacters(in: .whitespacesAndNewlines),
           !raw.isEmpty,
           let parsed = URL(string: raw),
           parsed.scheme == "https" || parsed.scheme == "http" {
            return parsed
        }
        return HTTPAAgentClient.defaultBaseURL
    }

    static func setURLString(_ raw: String, for groupID: UUID, defaults: UserDefaults = .standard) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            defaults.removeObject(forKey: key(for: groupID))
        } else {
            defaults.set(trimmed, forKey: key(for: groupID))
        }
    }
}

@MainActor
final class AgentStore: ObservableObject {
    @Published private(set) var groupID: UUID?
    @Published private(set) var isLocalFolderOnly: Bool = false
    @Published private(set) var isPaused: Bool = false
    @Published private(set) var isLoadingSessions: Bool = false
    @Published private(set) var isOffline: Bool = false
    @Published private(set) var unavailabilityMessage: String?
    @Published private(set) var sessions: [AgentSessionSummary] = []
    @Published private(set) var transcripts: [UUID: [AgentTranscriptItem]] = [:]
    @Published private(set) var streamingSessionIDs: Set<UUID> = []
    @Published var sendErrorMessage: String?

    private var backend: AgentBackend?
    private var cacheURL: URL?
    private var lastEventSeqBySession: [UUID: Int] = [:]
    private var streamTasks: [UUID: Task<Void, Never>] = [:]
    private var streamTokenBySession: [UUID: UUID] = [:]
    private var pendingCacheSaveTask: Task<Void, Never>?
    private let cacheWriteQueue = DispatchQueue(label: "app.pfer.spiti.agent-cache", qos: .utility)

    deinit {
        for task in streamTasks.values {
            task.cancel()
        }
        pendingCacheSaveTask?.cancel()
    }
    private var activeClientMessageIDBySession: [UUID: String] = [:]

    init(
        groupID: UUID? = nil,
        isLocalFolderOnly: Bool = false,
        backend: AgentBackend? = nil,
        cacheURL: URL? = nil
    ) {
        self.groupID = groupID
        self.isLocalFolderOnly = isLocalFolderOnly
        self.backend = backend
        self.cacheURL = cacheURL
        if isLocalFolderOnly {
            self.unavailabilityMessage = "Household Agent is only available for synced Spiti+ groups."
        }
        loadCache()
    }

    func configure(
        groupID: UUID?,
        peer: LocalNotes?,
        isLocalFolderOnly: Bool,
        cacheDirectory: URL?,
        defaults: UserDefaults = .standard
    ) {
        let changedGroup = self.groupID != groupID || self.isLocalFolderOnly != isLocalFolderOnly
        if changedGroup {
            cancelAllStreams()
            sessions = []
            transcripts = [:]
            streamingSessionIDs = []
            lastEventSeqBySession = [:]
            activeClientMessageIDBySession = [:]
            sendErrorMessage = nil
            isPaused = false
            isOffline = false
        }

        self.groupID = groupID
        self.isLocalFolderOnly = isLocalFolderOnly
        self.cacheURL = cacheDirectory?.appendingPathComponent("agent-cache.json")

        if isLocalFolderOnly {
            self.backend = nil
            self.unavailabilityMessage = "Household Agent isn’t available in Mac local-folder mode."
            return
        }

        guard let groupID, let peer else {
            self.backend = nil
            self.unavailabilityMessage = "Join or create a household group to use the Agent."
            return
        }

        let endpoint = AgentEndpointPreferences.url(for: groupID, defaults: defaults)
        self.backend = HTTPAAgentClient(baseURL: endpoint, signer: PeerAgentAuthSigner(peer: peer))
        self.unavailabilityMessage = nil
        if changedGroup || sessions.isEmpty {
            loadCache()
        }
    }

    func configureWithCustomBackend(groupID: UUID, backend: AgentBackend) {
        cancelAllStreams()
        self.groupID = groupID
        self.isLocalFolderOnly = false
        self.backend = backend
        self.cacheURL = nil
        self.unavailabilityMessage = nil
        self.isPaused = false
        self.isOffline = false
    }

    func reloadEndpoint(peer: LocalNotes?, defaults: UserDefaults = .standard) {
        guard !isLocalFolderOnly, let groupID, let peer else { return }
        let endpoint = AgentEndpointPreferences.url(for: groupID, defaults: defaults)
        self.backend = HTTPAAgentClient(baseURL: endpoint, signer: PeerAgentAuthSigner(peer: peer))
        Task { await refreshSessions() }
    }

    func refreshSessions() async {
        guard let groupID, let backend, !isLocalFolderOnly else { return }
        isLoadingSessions = true
        defer { isLoadingSessions = false }

        do {
            let status = try await backend.fetchStatus(groupID: groupID)
            isPaused = status.paused
            isOffline = false
            unavailabilityMessage = status.available ? nil : "No household agent is connected for this group."
            let list = try await backend.listSessions(groupID: groupID)
            sessions = list.sorted { $0.updatedAt > $1.updatedAt }
            saveCache()
        } catch let err as AgentClientError {
            handleClientError(err)
        } catch is URLError {
            isOffline = true
        } catch {
            sendErrorMessage = error.localizedDescription
        }
    }

    func openSession(_ sessionID: UUID) async {
        guard let groupID, let backend, !isLocalFolderOnly else { return }
        do {
            let detail = try await backend.fetchSessionDetail(groupID: groupID, sessionID: sessionID)
            upsertSession(detail.session)
            let isActivelyStreaming = streamingSessionIDs.contains(sessionID)
            let existingCount = transcripts[sessionID]?.count ?? 0
            // Avoid clobbering optimistic user + streaming assistant items right after sending
            // the first prompt before the server flushes the transcript file to disk.
            if !isActivelyStreaming || detail.transcript.count >= existingCount {
                transcripts[sessionID] = detail.transcript
            }
            lastEventSeqBySession[sessionID] = max(lastEventSeqBySession[sessionID] ?? 0, detail.lastEventSeq)
            isOffline = false
            saveCache()
            if detail.session.status == .running && !isActivelyStreaming {
                startStream(for: sessionID)
            }
        } catch let err as AgentClientError {
            handleClientError(err)
        } catch is URLError {
            isOffline = true
        } catch {
            sendErrorMessage = error.localizedDescription
        }
    }

    /// Sends a prompt. If `sessionID` is nil, lazily creates a new server session first so
    /// backing out of a new chat before sending never pollutes the session list.
    @discardableResult
    func sendPrompt(text rawText: String, in sessionID: UUID?) async -> UUID? {
        let text = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, let groupID, let backend, !isLocalFolderOnly else { return sessionID }
        sendErrorMessage = nil

        var targetID = sessionID
        do {
            if targetID == nil {
                let created = try await backend.createSession(groupID: groupID, title: String(text.prefix(80)))
                upsertSession(created)
                targetID = created.id
            }
            guard let activeID = targetID else { return nil }
            let clientMsgID = activeClientMessageIDBySession[activeID] ?? UUID().uuidString
            activeClientMessageIDBySession[activeID] = clientMsgID

            let result = try await backend.sendMessage(
                groupID: groupID,
                sessionID: activeID,
                clientMessageID: clientMsgID,
                text: text
            )
            activeClientMessageIDBySession[activeID] = nil
            isOffline = false
            isPaused = false

            var items = transcripts[activeID] ?? []
            if !result.deduplicated {
                items.append(AgentTranscriptItem(
                    id: "user-\(result.turnID)",
                    turnID: result.turnID,
                    role: .user,
                    text: text,
                    status: .completed
                ))
                items.append(AgentTranscriptItem(
                    id: "assistant-\(result.turnID)",
                    turnID: result.turnID,
                    role: .assistant,
                    text: "",
                    status: .streaming
                ))
                transcripts[activeID] = items
            }
            markSessionStatus(activeID, status: .running)
            startStream(for: activeID)
            saveCache()
            return activeID
        } catch let err as AgentClientError {
            handleClientError(err)
            sendErrorMessage = err.localizedDescription
            return targetID
        } catch is URLError {
            isOffline = true
            sendErrorMessage = "Couldn’t reach the household agent. Your message is kept below."
            return targetID
        } catch {
            sendErrorMessage = error.localizedDescription
            return targetID
        }
    }

    func stop(sessionID: UUID) async {
        guard let groupID, let backend else { return }
        do {
            try await backend.stopTurn(groupID: groupID, sessionID: sessionID)
        } catch {
            sendErrorMessage = "Couldn’t stop the agent right now."
        }
    }

    func rename(sessionID: UUID, title: String) async {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let groupID, let backend else { return }
        do {
            let updated = try await backend.renameSession(groupID: groupID, sessionID: sessionID, title: trimmed)
            upsertSession(updated)
            saveCache()
        } catch let err as AgentClientError {
            sendErrorMessage = err.localizedDescription
        } catch {
            sendErrorMessage = "Couldn’t rename session."
        }
    }

    func delete(sessionID: UUID) async {
        guard let groupID, let backend else { return }
        stopStream(for: sessionID)
        do {
            try await backend.deleteSession(groupID: groupID, sessionID: sessionID)
            sessions.removeAll { $0.id == sessionID }
            transcripts.removeValue(forKey: sessionID)
            saveCache()
        } catch let err as AgentClientError {
            sendErrorMessage = err.localizedDescription
        } catch {
            sendErrorMessage = "Couldn’t delete session."
        }
    }

    func startStream(for sessionID: UUID) {
        guard let groupID, let backend else { return }
        stopStream(for: sessionID)
        let streamToken = UUID()
        streamTokenBySession[sessionID] = streamToken
        streamingSessionIDs.insert(sessionID)
        let afterSeq = lastEventSeqBySession[sessionID] ?? 0

        streamTasks[sessionID] = Task { [weak self] in
            guard let self else { return }
            var streamEndedWithTerminalEvent = false
            var streamError: Error?
            do {
                for try await event in backend.streamEvents(groupID: groupID, sessionID: sessionID, afterSeq: afterSeq) {
                    if Task.isCancelled { break }
                    self.isOffline = false
                    self.apply(event: event, to: sessionID)
                    switch event {
                    case .turnCompleted, .turnStopped, .turnFailed:
                        streamEndedWithTerminalEvent = true
                    default:
                        break
                    }
                }
            } catch {
                if !Task.isCancelled {
                    streamError = error
                }
            }
            if self.streamTokenBySession[sessionID] == streamToken {
                self.streamingSessionIDs.remove(sessionID)
                self.streamTasks.removeValue(forKey: sessionID)
                self.streamTokenBySession.removeValue(forKey: sessionID)
            }

            // If the stream dropped or closed before a terminal event, reconcile with the
            // session endpoint instead of immediately claiming the device is offline.
            if !Task.isCancelled && !streamEndedWithTerminalEvent {
                if let clientErr = streamError as? AgentClientError {
                    switch clientErr {
                    case .unauthorized, .paused, .groupNotConfigured, .unconfigured:
                        self.handleClientError(clientErr)
                        return
                    case .offline, .serverError:
                        break
                    }
                }
                do {
                    let detail = try await backend.fetchSessionDetail(groupID: groupID, sessionID: sessionID)
                    self.upsertSession(detail.session)
                    if !detail.transcript.isEmpty {
                        self.transcripts[sessionID] = detail.transcript
                    }
                    self.lastEventSeqBySession[sessionID] = max(self.lastEventSeqBySession[sessionID] ?? 0, detail.lastEventSeq)
                    self.isOffline = false
                    self.saveCache()
                } catch let err as AgentClientError {
                    self.handleClientError(err)
                } catch is URLError {
                    self.isOffline = true
                } catch {
                    // Non-network error during reconciliation; do not falsely mark offline.
                }
            }
        }
    }

    func stopStream(for sessionID: UUID) {
        streamTasks[sessionID]?.cancel()
        streamTasks.removeValue(forKey: sessionID)
        streamingSessionIDs.remove(sessionID)
    }

    func cancelAllStreams() {
        for task in streamTasks.values {
            task.cancel()
        }
        streamTasks.removeAll()
        streamingSessionIDs.removeAll()
    }

    private func apply(event: AgentStreamEvent, to sessionID: UUID) {
        lastEventSeqBySession[sessionID] = max(lastEventSeqBySession[sessionID] ?? 0, event.seq)
        var items = transcripts[sessionID] ?? []

        func ensureAssistantIndex(turnID: String) -> Int {
            if let idx = items.lastIndex(where: { $0.role == .assistant && $0.turnID == turnID }) {
                return idx
            }
            items.append(AgentTranscriptItem(
                id: "assistant-\(turnID)",
                turnID: turnID,
                role: .assistant,
                text: "",
                status: .streaming
            ))
            return items.count - 1
        }

        switch event {
        case .turnStarted(_, let turnID):
            _ = ensureAssistantIndex(turnID: turnID)
            markSessionStatus(sessionID, status: .running)
        case .textDelta(_, let turnID, let delta):
            let idx = ensureAssistantIndex(turnID: turnID)
            items[idx].text += delta
            items[idx].status = .streaming
        case .activity(_, let turnID, let activity):
            let idx = ensureAssistantIndex(turnID: turnID)
            if let existingIdx = items[idx].activities.firstIndex(where: { $0.id == activity.id }) {
                items[idx].activities[existingIdx] = activity
            } else {
                items[idx].activities.append(activity)
            }
        case .noteLink(_, let turnID, let path, _):
            let idx = ensureAssistantIndex(turnID: turnID)
            if !items[idx].editedPaths.contains(path) {
                items[idx].editedPaths.append(path)
            }
        case .turnCompleted(_, let turnID, let title, let editedPaths):
            let idx = ensureAssistantIndex(turnID: turnID)
            items[idx].status = .completed
            for path in editedPaths where !items[idx].editedPaths.contains(path) {
                items[idx].editedPaths.append(path)
            }
            markSessionStatus(sessionID, status: .idle, title: title, preview: items[idx].text)
            stopStream(for: sessionID)
        case .turnStopped(_, let turnID):
            let idx = ensureAssistantIndex(turnID: turnID)
            items[idx].status = .stopped
            markSessionStatus(sessionID, status: .idle)
            stopStream(for: sessionID)
        case .turnFailed(_, let turnID, _, let message):
            let idx = ensureAssistantIndex(turnID: turnID)
            items[idx].status = .failed
            if items[idx].text.isEmpty {
                items[idx].text = message
            }
            markSessionStatus(sessionID, status: .error)
            stopStream(for: sessionID)
        }

        transcripts[sessionID] = items
        if case .textDelta = event {
            scheduleDebouncedCacheSave()
        } else {
            saveCache()
        }
    }

    private func handleClientError(_ err: AgentClientError) {
        switch err {
        case .paused:
            isPaused = true
        case .groupNotConfigured, .unconfigured:
            unavailabilityMessage = err.localizedDescription
        case .unauthorized:
            unavailabilityMessage = err.localizedDescription
        case .offline:
            isOffline = true
        case .serverError:
            break
        }
    }

    private func upsertSession(_ summary: AgentSessionSummary) {
        if let idx = sessions.firstIndex(where: { $0.id == summary.id }) {
            sessions[idx] = summary
        } else {
            sessions.insert(summary, at: 0)
        }
        sessions.sort { $0.updatedAt > $1.updatedAt }
    }

    private func markSessionStatus(
        _ sessionID: UUID,
        status: AgentSessionStatus,
        title: String? = nil,
        preview: String? = nil
    ) {
        guard let idx = sessions.firstIndex(where: { $0.id == sessionID }) else { return }
        sessions[idx].status = status
        sessions[idx].updatedAt = Date()
        if let title, !title.isEmpty {
            sessions[idx].title = title
        }
        if let preview, !preview.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            sessions[idx].lastMessagePreview = String(preview.trimmingCharacters(in: .whitespacesAndNewlines).prefix(140))
        }
        sessions.sort { $0.updatedAt > $1.updatedAt }
    }

    private func loadCache() {
        guard let cacheURL,
              let groupID,
              let data = try? Data(contentsOf: cacheURL),
              let cached = try? JSONDecoder().decode(AgentCachePayload.self, from: data),
              cached.groupID == groupID else {
            return
        }
        sessions = cached.sessions.sorted { $0.updatedAt > $1.updatedAt }
        transcripts = cached.transcripts
    }

    private func scheduleDebouncedCacheSave() {
        guard pendingCacheSaveTask == nil else { return }
        pendingCacheSaveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled, let self else { return }
            self.pendingCacheSaveTask = nil
            self.saveCache()
        }
    }

    private func saveCache() {
        pendingCacheSaveTask?.cancel()
        pendingCacheSaveTask = nil
        guard let cacheURL, let groupID else { return }
        let payload = AgentCachePayload(groupID: groupID, sessions: sessions, transcripts: transcripts)
        cacheWriteQueue.async {
            guard let data = try? JSONEncoder().encode(payload) else { return }
            try? FileManager.default.createDirectory(at: cacheURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: cacheURL, options: .atomic)
        }
    }
}
