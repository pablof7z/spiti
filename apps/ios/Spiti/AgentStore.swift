import Foundation
import NotesPeer
import SwiftUI

enum AgentEndpointValidationResult: Equatable, Sendable {
    case useDefault
    case custom(URL)
    case invalid(String)
}

enum AgentPreferences {
    private static let retiredDefaultURL = "https://agent.f7z.io"
    private static let legacyDisabledPrefix = "spiti-agent-disabled-"
    private static let legacyEndpointPrefix = "spiti-agent-endpoint-"

    static func legacyDisabledKey(for groupID: UUID) -> String {
        "\(legacyDisabledPrefix)\(groupID.uuidString.lowercased())"
    }

    static func legacyEndpointKey(for groupID: UUID) -> String {
        "\(legacyEndpointPrefix)\(groupID.uuidString.lowercased())"
    }

    private static func groupKey(for groupID: UUID) -> String {
        groupID.uuidString
    }

    private static func existingEntry(
        for groupID: UUID,
        in document: LocalSettingsDocument
    ) -> (key: String, prefs: GroupAgentPreferences)? {
        let target = groupID.uuidString.lowercased()
        for (key, prefs) in document.groupAgent where key.lowercased() == target {
            return (key, prefs)
        }
        return nil
    }

    static func validateEndpoint(_ raw: String) -> AgentEndpointValidationResult {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return .useDefault
        }
        let normalizedTrimmed = trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "/")).lowercased()
        if normalizedTrimmed == retiredDefaultURL {
            return .useDefault
        }
        guard trimmed.rangeOfCharacter(from: .whitespacesAndNewlines) == nil,
              let components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(),
              scheme == "https" || scheme == "http",
              let host = components.host,
              !host.isEmpty,
              let parsed = components.url
        else {
            return .invalid("Enter a valid http:// or https:// server address, or leave blank for the default.")
        }
        let defaultNormalized = HTTPAAgentClient.defaultBaseURL.absoluteString
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            .lowercased()
        if normalizedTrimmed == defaultNormalized {
            return .useDefault
        }
        return .custom(parsed)
    }

    static func isEnabled(for groupID: UUID, in document: LocalSettingsDocument) -> Bool {
        existingEntry(for: groupID, in: document)?.prefs.isEnabled ?? true
    }

    static func isEnabled(for groupID: UUID, store: LocalSettingsStore) -> Bool {
        isEnabled(for: groupID, in: store.load())
    }

    static func setEnabled(_ enabled: Bool, for groupID: UUID, in document: inout LocalSettingsDocument) {
        let existing = existingEntry(for: groupID, in: document)
        let key = existing?.key ?? groupKey(for: groupID)
        var prefs = existing?.prefs ?? GroupAgentPreferences()
        prefs.isEnabled = enabled ? nil : false
        if prefs.isEmpty {
            document.groupAgent.removeValue(forKey: key)
        } else {
            document.groupAgent[key] = prefs
        }
    }

    static func setEnabled(_ enabled: Bool, for groupID: UUID, store: LocalSettingsStore) throws {
        var doc = store.load()
        setEnabled(enabled, for: groupID, in: &doc)
        try store.save(doc)
    }

    static func url(for groupID: UUID, in document: LocalSettingsDocument) -> URL {
        guard let raw = existingEntry(for: groupID, in: document)?.prefs.endpoint else {
            return HTTPAAgentClient.defaultBaseURL
        }
        switch validateEndpoint(raw) {
        case .custom(let url):
            return url
        case .useDefault, .invalid:
            return HTTPAAgentClient.defaultBaseURL
        }
    }

    static func url(for groupID: UUID, store: LocalSettingsStore) -> URL {
        url(for: groupID, in: store.load())
    }

    @discardableResult
    static func setURLString(
        _ raw: String,
        for groupID: UUID,
        in document: inout LocalSettingsDocument
    ) -> AgentEndpointValidationResult {
        let result = validateEndpoint(raw)
        let existing = existingEntry(for: groupID, in: document)
        let key = existing?.key ?? groupKey(for: groupID)
        var prefs = existing?.prefs ?? GroupAgentPreferences()
        switch result {
        case .useDefault:
            prefs.endpoint = nil
        case .custom(let validURL):
            prefs.endpoint = validURL.absoluteString
        case .invalid:
            return result
        }
        if prefs.isEmpty {
            document.groupAgent.removeValue(forKey: key)
        } else {
            document.groupAgent[key] = prefs
        }
        return result
    }

    @discardableResult
    static func setURLString(
        _ raw: String,
        for groupID: UUID,
        store: LocalSettingsStore
    ) throws -> AgentEndpointValidationResult {
        var doc = store.load()
        let result = setURLString(raw, for: groupID, in: &doc)
        if case .invalid = result {
            return result
        }
        try store.save(doc)
        return result
    }

    /// One-time migration from legacy `UserDefaults` keys (`spiti-agent-disabled-<uuid>` and
    /// `spiti-agent-endpoint-<uuid>`) into `LocalSettingsDocument`.
    /// Preserves any existing overrides in `LocalSettingsDocument`, persists to disk first,
    /// and removes migrated keys from `defaults` only after saving succeeds.
    @discardableResult
    static func migrateLegacyUserDefaultsIfNeeded(
        into store: LocalSettingsStore,
        defaults: UserDefaults = .standard
    ) -> LocalSettingsDocument {
        var doc = store.load()
        let allEntries = defaults.dictionaryRepresentation()
        var legacyDisabledKeys: [(key: String, groupID: UUID)] = []
        var legacyEndpointKeys: [(key: String, groupID: UUID)] = []

        for key in allEntries.keys {
            if key.hasPrefix(legacyDisabledPrefix) {
                let rawID = String(key.dropFirst(legacyDisabledPrefix.count))
                if let groupID = UUID(uuidString: rawID) {
                    legacyDisabledKeys.append((key, groupID))
                }
            } else if key.hasPrefix(legacyEndpointPrefix) {
                let rawID = String(key.dropFirst(legacyEndpointPrefix.count))
                if let groupID = UUID(uuidString: rawID) {
                    legacyEndpointKeys.append((key, groupID))
                }
            }
        }

        guard !legacyDisabledKeys.isEmpty || !legacyEndpointKeys.isEmpty else {
            return doc
        }

        var modifiedDocument = false

        for (key, groupID) in legacyDisabledKeys {
            let disabled = defaults.bool(forKey: key)
            if disabled, existingEntry(for: groupID, in: doc)?.prefs.isEnabled == nil {
                setEnabled(false, for: groupID, in: &doc)
                modifiedDocument = true
            }
        }

        for (key, groupID) in legacyEndpointKeys {
            if let raw = defaults.string(forKey: key),
               existingEntry(for: groupID, in: doc)?.prefs.endpoint == nil,
               case .custom(let validURL) = validateEndpoint(raw) {
                setURLString(validURL.absoluteString, for: groupID, in: &doc)
                modifiedDocument = true
            }
        }

        if modifiedDocument {
            do {
                try store.save(doc)
            } catch {
                return doc
            }
        }

        for (key, _) in legacyDisabledKeys {
            defaults.removeObject(forKey: key)
        }
        for (key, _) in legacyEndpointKeys {
            defaults.removeObject(forKey: key)
        }

        return doc
    }
}

@MainActor
final class AgentStore: ObservableObject {
    @Published private(set) var groupID: UUID?
    @Published private(set) var isEnabled = false
    @Published private(set) var hasCheckedConnection = false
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
    private var endpoint: URL?
    private var localSettingsStore: LocalSettingsStore?
    private var connectionID = UUID()
    private var sessionRefreshID: UUID?

    private var activeBackend: AgentBackend? { isEnabled ? backend : nil }

    var canStartSession: Bool {
        isEnabled && hasCheckedConnection && !isOffline && !isPaused && unavailabilityMessage == nil
    }

    var statusText: String {
        if !isEnabled { return "Off" }
        if isLoadingSessions { return "Checking…" }
        if isOffline { return "Offline" }
        if isPaused { return "Paused" }
        if unavailabilityMessage != nil { return "Unavailable" }
        return hasCheckedConnection ? "Connected" : "Unchecked"
    }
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
        cacheURL: URL? = nil,
        localSettingsStore: LocalSettingsStore? = nil
    ) {
        self.groupID = groupID
        self.isLocalFolderOnly = isLocalFolderOnly
        self.localSettingsStore = localSettingsStore
        if let groupID, !isLocalFolderOnly {
            self.isEnabled = localSettingsStore.map { AgentPreferences.isEnabled(for: groupID, store: $0) } ?? true
        } else {
            self.isEnabled = false
        }
        self.backend = backend
        self.cacheURL = cacheURL
        if isLocalFolderOnly {
            self.unavailabilityMessage = "Join or create a household group to use the Agent."
        }
        loadCache()
    }

    func configure(
        groupID: UUID?,
        peer: LocalNotes?,
        isLocalFolderOnly: Bool,
        cacheDirectory: URL?,
        localSettingsStore: LocalSettingsStore? = nil
    ) {
        if let localSettingsStore {
            self.localSettingsStore = localSettingsStore
        }
        let changedGroup = self.groupID != groupID || self.isLocalFolderOnly != isLocalFolderOnly
        if changedGroup {
            resetConnection()
            sessions = []
            transcripts = [:]
            streamingSessionIDs = []
            lastEventSeqBySession = [:]
            activeClientMessageIDBySession = [:]
        }

        self.groupID = groupID
        self.isLocalFolderOnly = isLocalFolderOnly
        let settingsDoc = self.localSettingsStore?.load() ?? LocalSettingsDocument()
        self.isEnabled = !isLocalFolderOnly && groupID.map { AgentPreferences.isEnabled(for: $0, in: settingsDoc) } == true
        self.cacheURL = cacheDirectory?.appendingPathComponent("agent-cache.json")

        if isLocalFolderOnly {
            self.backend = nil
            self.unavailabilityMessage = "Switch to a household group to use the Agent."
            return
        }

        guard let groupID, let peer else {
            self.backend = nil
            self.unavailabilityMessage = "Join or create a household group to use the Agent."
            return
        }

        let endpoint = AgentPreferences.url(for: groupID, in: settingsDoc)
        if changedGroup || self.endpoint != endpoint || backend == nil {
            self.endpoint = endpoint
            self.backend = HTTPAAgentClient(baseURL: endpoint, signer: PeerAgentAuthSigner(peer: peer))
        }
        if changedGroup || sessions.isEmpty {
            loadCache()
        }
    }

    func configureWithCustomBackend(
        groupID: UUID,
        backend: AgentBackend,
        localSettingsStore: LocalSettingsStore? = nil
    ) {
        if let localSettingsStore {
            self.localSettingsStore = localSettingsStore
        }
        resetConnection()
        self.groupID = groupID
        self.isLocalFolderOnly = false
        let settingsDoc = self.localSettingsStore?.load() ?? LocalSettingsDocument()
        self.isEnabled = AgentPreferences.isEnabled(for: groupID, in: settingsDoc)
        self.backend = backend
        self.cacheURL = nil
    }

    func setEnabled(_ enabled: Bool, for groupID: UUID, localSettingsStore: LocalSettingsStore? = nil) {
        guard self.groupID == groupID, isEnabled != enabled else { return }
        if let store = localSettingsStore ?? self.localSettingsStore {
            try? AgentPreferences.setEnabled(enabled, for: groupID, store: store)
        }
        isEnabled = enabled
        resetConnection()
    }

    func reloadEndpoint(for groupID: UUID, peer: LocalNotes, localSettingsStore: LocalSettingsStore? = nil) {
        guard self.groupID == groupID else { return }
        let settingsDoc = (localSettingsStore ?? self.localSettingsStore)?.load() ?? LocalSettingsDocument()
        let endpoint = AgentPreferences.url(for: groupID, in: settingsDoc)
        guard self.endpoint != endpoint else { return }
        self.endpoint = endpoint
        backend = HTTPAAgentClient(baseURL: endpoint, signer: PeerAgentAuthSigner(peer: peer))
        resetConnection()
    }

    func syncPreferences(for groupID: UUID, peer: LocalNotes, in document: LocalSettingsDocument) {
        guard self.groupID == groupID else { return }
        let nextEnabled = AgentPreferences.isEnabled(for: groupID, in: document)
        let nextEndpoint = AgentPreferences.url(for: groupID, in: document)
        var needsReset = false
        if isEnabled != nextEnabled {
            isEnabled = nextEnabled
            needsReset = true
        }
        if endpoint != nextEndpoint {
            endpoint = nextEndpoint
            backend = HTTPAAgentClient(baseURL: nextEndpoint, signer: PeerAgentAuthSigner(peer: peer))
            needsReset = true
        }
        if needsReset {
            resetConnection()
        }
    }

    private func resetConnection() {
        connectionID = UUID()
        sessionRefreshID = nil
        isLoadingSessions = false
        hasCheckedConnection = false
        unavailabilityMessage = nil
        sendErrorMessage = nil
        isOffline = false
        isPaused = false
        cancelAllStreams()
    }

    func refreshSessions() async {
        guard let groupID, let backend = activeBackend else { return }
        let refreshID = UUID()
        sessionRefreshID = refreshID
        isLoadingSessions = true
        defer {
            if sessionRefreshID == refreshID {
                sessionRefreshID = nil
                isLoadingSessions = false
            }
        }

        do {
            let status = try await backend.fetchStatus(groupID: groupID)
            guard sessionRefreshID == refreshID, !Task.isCancelled else { return }
            if status.available {
                let list = try await backend.listSessions(groupID: groupID)
                guard sessionRefreshID == refreshID, !Task.isCancelled else { return }
                sessions = list.sorted { $0.updatedAt > $1.updatedAt }
                saveCache()
            }
            isPaused = status.paused
            isOffline = false
            unavailabilityMessage = status.available ? nil : AgentClientError.groupNotConfigured.localizedDescription
            hasCheckedConnection = true
        } catch {
            guard sessionRefreshID == refreshID, !Task.isCancelled, !(error is CancellationError) else { return }
            isPaused = false
            isOffline = false
            hasCheckedConnection = false
            if let clientError = error as? AgentClientError {
                handleClientError(clientError)
                unavailabilityMessage = clientError.localizedDescription
            } else {
                unavailabilityMessage = "Couldn’t check whether the household agent is available."
            }
        }
    }

    func openSession(_ sessionID: UUID) async {
        guard let groupID, let backend = activeBackend else { return }
        let connectionID = self.connectionID
        do {
            let detail = try await backend.fetchSessionDetail(groupID: groupID, sessionID: sessionID)
            guard self.connectionID == connectionID else { return }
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
            guard self.connectionID == connectionID else { return }
            handleClientError(err)
        } catch is URLError {
            guard self.connectionID == connectionID else { return }
            isOffline = true
        } catch {
            guard self.connectionID == connectionID else { return }
            sendErrorMessage = "Couldn’t open this session."
        }
    }

    /// Sends a prompt. If `sessionID` is nil, lazily creates a new server session first so
    /// backing out of a new chat before sending never pollutes the session list.
    @discardableResult
    func sendPrompt(text rawText: String, in sessionID: UUID?) async -> UUID? {
        let text = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, let groupID, let backend = activeBackend else { return sessionID }
        sendErrorMessage = nil
        let connectionID = self.connectionID

        var targetID = sessionID
        do {
            if targetID == nil {
                let created = try await backend.createSession(groupID: groupID, title: String(text.prefix(80)))
                guard self.connectionID == connectionID else { return sessionID }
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
            guard self.connectionID == connectionID else { return sessionID }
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
            guard self.connectionID == connectionID else { return sessionID }
            handleClientError(err)
            sendErrorMessage = err.localizedDescription
            return targetID
        } catch is URLError {
            guard self.connectionID == connectionID else { return sessionID }
            isOffline = true
            sendErrorMessage = "Couldn’t reach the household agent. Your message is kept below."
            return targetID
        } catch {
            guard self.connectionID == connectionID else { return sessionID }
            sendErrorMessage = "Couldn’t send your message. Try again."
            return targetID
        }
    }

    func stop(sessionID: UUID) async {
        guard let groupID, let backend = activeBackend else { return }
        let connectionID = self.connectionID
        do {
            try await backend.stopTurn(groupID: groupID, sessionID: sessionID)
        } catch {
            guard self.connectionID == connectionID else { return }
            sendErrorMessage = "Couldn’t stop the agent right now."
        }
    }

    func rename(sessionID: UUID, title: String) async {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let groupID, let backend = activeBackend else { return }
        let connectionID = self.connectionID
        do {
            let updated = try await backend.renameSession(groupID: groupID, sessionID: sessionID, title: trimmed)
            guard self.connectionID == connectionID else { return }
            upsertSession(updated)
            saveCache()
        } catch let err as AgentClientError {
            guard self.connectionID == connectionID else { return }
            sendErrorMessage = err.localizedDescription
        } catch {
            guard self.connectionID == connectionID else { return }
            sendErrorMessage = "Couldn’t rename session."
        }
    }

    func delete(sessionID: UUID) async {
        guard let groupID, let backend = activeBackend else { return }
        let connectionID = self.connectionID
        stopStream(for: sessionID)
        do {
            try await backend.deleteSession(groupID: groupID, sessionID: sessionID)
            guard self.connectionID == connectionID else { return }
            sessions.removeAll { $0.id == sessionID }
            transcripts.removeValue(forKey: sessionID)
            saveCache()
        } catch let err as AgentClientError {
            guard self.connectionID == connectionID else { return }
            sendErrorMessage = err.localizedDescription
        } catch {
            guard self.connectionID == connectionID else { return }
            sendErrorMessage = "Couldn’t delete session."
        }
    }

    func startStream(for sessionID: UUID) {
        guard let groupID, let backend = activeBackend else { return }
        stopStream(for: sessionID)
        let streamToken = UUID()
        let streamConnectionID = connectionID
        streamTokenBySession[sessionID] = streamToken
        streamingSessionIDs.insert(sessionID)
        let afterSeq = lastEventSeqBySession[sessionID] ?? 0

        streamTasks[sessionID] = Task { [weak self] in
            guard let self else { return }
            var streamEndedWithTerminalEvent = false
            var streamError: Error?
            do {
                for try await event in backend.streamEvents(groupID: groupID, sessionID: sessionID, afterSeq: afterSeq) {
                    if Task.isCancelled || self.connectionID != streamConnectionID { break }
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
                if !Task.isCancelled && self.connectionID == streamConnectionID {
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
            if !Task.isCancelled && self.connectionID == streamConnectionID && !streamEndedWithTerminalEvent {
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
                    guard !Task.isCancelled, self.connectionID == streamConnectionID else { return }
                    self.upsertSession(detail.session)
                    if !detail.transcript.isEmpty {
                        self.transcripts[sessionID] = detail.transcript
                    }
                    self.lastEventSeqBySession[sessionID] = max(self.lastEventSeqBySession[sessionID] ?? 0, detail.lastEventSeq)
                    self.isOffline = false
                    self.saveCache()
                } catch let err as AgentClientError {
                    guard self.connectionID == streamConnectionID else { return }
                    self.handleClientError(err)
                } catch is URLError {
                    guard !Task.isCancelled, self.connectionID == streamConnectionID else { return }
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
        streamTokenBySession.removeAll()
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
            try? FileManager.default.createDirectory(
                at: cacheURL.deletingLastPathComponent(),
                withIntermediateDirectories: true,
                attributes: [.protectionKey: FileProtectionType.complete]
            )
            try? data.write(to: cacheURL, options: [.atomic, .completeFileProtection])
        }
    }
}
