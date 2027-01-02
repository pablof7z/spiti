import Combine
import Foundation
import NotesPeer
import SpitiExtensionPoints
import SpitiMosaicoPlugin
import SpitiCore

/// Thin bridge adapting UniFFI `NotesPeer.MosaicoClient` to `SpitiMosaicoPlugin.MosaicoBackendClient`.
final class MosaicoClientBridge: MosaicoBackendClient, @unchecked Sendable {
    private let client: MosaicoClient
    private let onRefreshFromStore: @MainActor () -> Void
    private let noteDataChangePublisher: @MainActor () -> AnyPublisher<NoteDataChange, Never>
    private let moduleID: String

    init(
        client: MosaicoClient,
        moduleID: String,
        onRefreshFromStore: @escaping @MainActor () -> Void,
        noteDataChangePublisher: @escaping @MainActor () -> AnyPublisher<NoteDataChange, Never>
    ) {
        self.client = client
        self.moduleID = moduleID
        self.onRefreshFromStore = onRefreshFromStore
        self.noteDataChangePublisher = noteDataChangePublisher
    }

    func updateLocalConfig(relay: String?, nsec: String?) throws {
        do {
            try client.updateLocalConfig(relay: relay, nsec: nsec)
        } catch let error as MosaicoError {
            throw Self.mapError(error)
        }
    }

    func loadCatalog(relay: String?) async throws -> MosaicoCatalog {
        let client = self.client
        let ffi: FfiMosaicoCatalog = try await BlockingFFIRunner.call {
            do {
                return try client.loadCatalog(relay: relay)
            } catch let error as MosaicoError {
                throw Self.mapError(error)
            }
        }
        return Self.fromFFI(ffi)
    }

    func editMountFilters(
        filters: MosaicoMountFilters,
        catalog: MosaicoCatalog,
        edit: MosaicoMountFilterEdit?
    ) async throws -> MosaicoMountFilterState {
        let ffiFilters = FfiMosaicoMountFilters(
            workspace: filters.workspace,
            includeWorkspaces: filters.includeWorkspaces,
            excludeWorkspaces: filters.excludeWorkspaces,
            includeChannels: filters.includeChannels,
            excludeChannels: filters.excludeChannels
        )
        let ffiCatalog = FfiMosaicoCatalog(
            workspaces: catalog.workspaces,
            channels: catalog.channels.map {
                FfiMosaicoCatalogChannel(path: $0.path, workspace: $0.workspace, about: $0.about)
            }
        )
        let ffiEdit = edit.map { FfiMosaicoMountFilterEdit(filter: $0.filter.rawValue, value: $0.value) }
        let client = self.client
        let ffi: FfiMosaicoMountFilterState = try await BlockingFFIRunner.call {
            do {
                return try client.editMountFilters(filters: ffiFilters, catalog: ffiCatalog, edit: ffiEdit)
            } catch let error as MosaicoError {
                throw Self.mapError(error)
            }
        }
        return MosaicoMountFilterState(
            selections: MosaicoMountFilterSelections(
                includeWorkspaces: ffi.selections.includeWorkspaces,
                excludeWorkspaces: ffi.selections.excludeWorkspaces,
                includeChannels: ffi.selections.includeChannels,
                excludeChannels: ffi.selections.excludeChannels
            ),
            rows: ffi.rows.mapValues { items in
                items.map {
                    MosaicoPickerItem(
                        id: $0.id,
                        value: $0.value,
                        description: $0.description,
                        selected: $0.selected,
                        available: $0.available
                    )
                }
            }
        )
    }

    func saveMountOptions(
        expectedGroupID: String,
        original: MountBinding?,
        path: String?,
        draft: MosaicoMountDraft
    ) async throws -> MountBinding {
        let ffiOriginal = original.map {
            FfiMountBinding(
                id: $0.id,
                mountPath: $0.mountPath,
                pattern: $0.pattern,
                pluginId: $0.moduleID,
                optionsJson: $0.optionsJSON,
                sourceToken: $0.sourceToken
            )
        }
        let ffiDraft = FfiMosaicoMountDraft(
            view: draft.view.rawValue,
            includeStoppedSessions: draft.includeStoppedSessions,
            selections: FfiMosaicoMountFilterSelections(
                includeWorkspaces: draft.selections.includeWorkspaces,
                excludeWorkspaces: draft.selections.excludeWorkspaces,
                includeChannels: draft.selections.includeChannels,
                excludeChannels: draft.selections.excludeChannels
            )
        )
        let client = self.client
        let saved: FfiMountBinding = try await BlockingFFIRunner.call {
            do {
                return try client.saveMountOptions(
                    expectedGroupId: expectedGroupID,
                    original: ffiOriginal,
                    path: path,
                    draft: ffiDraft
                )
            } catch let error as MosaicoError {
                throw Self.mapError(error)
            }
        }
        await MainActor.run {
            self.onRefreshFromStore()
        }
        return MountBinding(
            id: saved.id,
            moduleID: saved.pluginId,
            mountPath: saved.mountPath,
            pattern: saved.pattern,
            optionsJSON: saved.optionsJson,
            sourceToken: saved.sourceToken
        )
    }

    func readRoster(at logicalPath: String) async throws -> MosaicoRosterPayload {
        let client = self.client
        let ffi: FfiMosaicoRosterPayload = try await BlockingFFIRunner.call {
            do {
                return try client.readRoster(logicalPath: logicalPath)
            } catch let error as MosaicoError {
                throw Self.mapError(error)
            }
        }
        return Self.fromFFI(ffi)
    }

    func readSession(at logicalPath: String) async throws -> MosaicoSessionResource {
        let client = self.client
        let ffi: FfiMosaicoSessionResource = try await BlockingFFIRunner.call {
            do {
                return try client.readSession(logicalPath: logicalPath)
            } catch let error as MosaicoError {
                throw Self.mapError(error)
            }
        }
        return MosaicoSessionResource(payload: Self.fromFFI(ffi.payload), cursor: ffi.cursor)
    }

    func readChannelMounted(at logicalPath: String) async throws -> MosaicoChannelResource {
        let client = self.client
        let ffi: FfiMosaicoChannelResource = try await BlockingFFIRunner.call {
            do {
                return try client.readChannelMounted(logicalPath: logicalPath)
            } catch let error as MosaicoError {
                throw Self.mapError(error)
            }
        }
        return MosaicoChannelResource(payload: Self.fromFFI(ffi.payload), cursor: ffi.cursor)
    }

    func readChannelDirect(channel: String, relay: String?) async throws -> MosaicoChannelResource {
        let client = self.client
        let ffi: FfiMosaicoChannelResource = try await BlockingFFIRunner.call {
            do {
                return try client.readChannelDirect(channel: channel, relay: relay)
            } catch let error as MosaicoError {
                throw Self.mapError(error)
            }
        }
        return MosaicoChannelResource(payload: Self.fromFFI(ffi.payload), cursor: ffi.cursor)
    }

    func readChannelDeltaDirect(
        channel: String,
        relay: String?,
        sinceCreatedAt: UInt64
    ) async throws -> MosaicoChannelResource {
        let client = self.client
        let ffi: FfiMosaicoChannelResource = try await BlockingFFIRunner.call {
            do {
                return try client.readChannelDeltaDirect(
                    channel: channel,
                    relay: relay,
                    sinceCreatedAt: sinceCreatedAt
                )
            } catch let error as MosaicoError {
                throw Self.mapError(error)
            }
        }
        return MosaicoChannelResource(payload: Self.fromFFI(ffi.payload), cursor: ffi.cursor)
    }

    func sendSessionReply(
        at logicalPath: String,
        target: String,
        message: String
    ) async throws -> MosaicoSessionActionResult {
        let client = self.client
        let ffi: FfiMosaicoSessionActionResult = try await BlockingFFIRunner.call {
            do {
                return try client.sendSessionReply(logicalPath: logicalPath, target: target, message: message)
            } catch let error as MosaicoError {
                throw Self.mapError(error)
            }
        }
        return MosaicoSessionActionResult(updated: ffi.updated.map(Self.fromFFI), cursor: ffi.cursor)
    }

    func answerSessionQuestion(
        at logicalPath: String,
        questionEventID: String,
        answers: [MosaicoQuestionAnswer]
    ) async throws -> MosaicoSessionActionResult {
        let ffiAnswers = answers.map { FfiMosaicoQuestionAnswer(questionId: $0.questionId, values: $0.values) }
        let client = self.client
        let ffi: FfiMosaicoSessionActionResult = try await BlockingFFIRunner.call {
            do {
                return try client.answerSessionQuestion(
                    logicalPath: logicalPath,
                    questionEventId: questionEventID,
                    answers: ffiAnswers
                )
            } catch let error as MosaicoError {
                throw Self.mapError(error)
            }
        }
        return MosaicoSessionActionResult(updated: ffi.updated.map(Self.fromFFI), cursor: ffi.cursor)
    }

    func sendChannelReplyMounted(
        at logicalPath: String,
        target: String,
        message: String
    ) async throws -> MosaicoChannelActionResult {
        let client = self.client
        let ffi: FfiMosaicoChannelActionResult = try await BlockingFFIRunner.call {
            do {
                return try client.sendChannelReplyMounted(logicalPath: logicalPath, target: target, message: message)
            } catch let error as MosaicoError {
                throw Self.mapError(error)
            }
        }
        return MosaicoChannelActionResult(updated: ffi.updated.map(Self.fromFFI), cursor: ffi.cursor)
    }

    func answerChannelQuestionMounted(
        at logicalPath: String,
        questionEventID: String,
        answers: [MosaicoQuestionAnswer]
    ) async throws -> MosaicoChannelActionResult {
        let ffiAnswers = answers.map { FfiMosaicoQuestionAnswer(questionId: $0.questionId, values: $0.values) }
        let client = self.client
        let ffi: FfiMosaicoChannelActionResult = try await BlockingFFIRunner.call {
            do {
                return try client.answerChannelQuestionMounted(
                    logicalPath: logicalPath,
                    questionEventId: questionEventID,
                    answers: ffiAnswers
                )
            } catch let error as MosaicoError {
                throw Self.mapError(error)
            }
        }
        return MosaicoChannelActionResult(updated: ffi.updated.map(Self.fromFFI), cursor: ffi.cursor)
    }

    func sendChannelReplyDirect(
        channel: String,
        relay: String?,
        target: String,
        message: String
    ) async throws -> MosaicoChannelActionResult {
        let client = self.client
        let ffi: FfiMosaicoChannelActionResult = try await BlockingFFIRunner.call {
            do {
                return try client.sendChannelReplyDirect(
                    channel: channel,
                    relay: relay,
                    target: target,
                    message: message
                )
            } catch let error as MosaicoError {
                throw Self.mapError(error)
            }
        }
        return MosaicoChannelActionResult(updated: ffi.updated.map(Self.fromFFI), cursor: ffi.cursor)
    }

    func answerChannelQuestionDirect(
        channel: String,
        relay: String?,
        questionEventID: String,
        answers: [MosaicoQuestionAnswer]
    ) async throws -> MosaicoChannelActionResult {
        let ffiAnswers = answers.map { FfiMosaicoQuestionAnswer(questionId: $0.questionId, values: $0.values) }
        let client = self.client
        let ffi: FfiMosaicoChannelActionResult = try await BlockingFFIRunner.call {
            do {
                return try client.answerChannelQuestionDirect(
                    channel: channel,
                    relay: relay,
                    questionEventId: questionEventID,
                    answers: ffiAnswers
                )
            } catch let error as MosaicoError {
                throw Self.mapError(error)
            }
        }
        return MosaicoChannelActionResult(updated: ffi.updated.map(Self.fromFFI), cursor: ffi.cursor)
    }

    func setNoteEnabled(_ enabled: Bool, at logicalPath: String, author: String) async throws {
        let client = self.client
        try await BlockingFFIRunner.call {
            do {
                try client.setNoteEnabled(logicalPath: logicalPath, enabled: enabled, author: author)
            } catch let error as MosaicoError {
                throw Self.mapError(error)
            }
        }
    }

    func setNoteAgent(_ agent: String?, at logicalPath: String, author: String) async throws {
        let client = self.client
        try await BlockingFFIRunner.call {
            do {
                try client.setNoteAgent(logicalPath: logicalPath, agent: agent, author: author)
            } catch let error as MosaicoError {
                throw Self.mapError(error)
            }
        }
    }

    func sendHeadlessAction(
        at logicalPath: String,
        actionID: String,
        payload: [String: CommandValue],
        invocationContext: CommandValue?
    ) async throws -> [String: CommandValue] {
        let payloadData = try JSONEncoder().encode(CommandValue.object(payload))
        let payloadJSON = String(decoding: payloadData, as: UTF8.self)
        let contextJSON: String?
        if let invocationContext {
            let ctxData = try JSONEncoder().encode(invocationContext)
            contextJSON = String(decoding: ctxData, as: UTF8.self)
        } else {
            contextJSON = nil
        }
        let client = self.client
        let responseJSON: String = try await BlockingFFIRunner.call {
            do {
                return try client.sendHeadlessAction(
                    logicalPath: logicalPath,
                    actionId: actionID,
                    payloadJson: payloadJSON,
                    invocationContextJson: contextJSON
                )
            } catch let error as MosaicoError {
                throw Self.mapError(error)
            }
        }
        let decoded = try JSONDecoder().decode(CommandValue.self, from: Data(responseJSON.utf8))
        guard case .object(let values) = decoded else {
            throw MosaicoBackendError.providerFailure("The action returned an invalid result.")
        }
        return values
    }

    func sessionPropertiesDelta(
        handles: [String],
        sinceRevision: UInt64,
        relay: String?
    ) async throws -> MosaicoSessionPropertiesDelta {
        let client = self.client
        let ffi: FfiMosaicoSessionPropertiesDelta = try await BlockingFFIRunner.call {
            do {
                return try client.sessionPropertiesDelta(
                    handles: handles,
                    sinceRevision: sinceRevision,
                    relay: relay
                )
            } catch let error as MosaicoError {
                throw Self.mapError(error)
            }
        }
        return MosaicoSessionPropertiesDelta(
            revision: ffi.revision,
            fullSnapshot: ffi.fullSnapshot,
            changed: ffi.changed.mapValues {
                MosaicoSessionPropertyState(
                    unansweredQuestions: $0.unansweredQuestions,
                    unansweredCount: Int($0.unansweredCount),
                    complete: $0.complete
                )
            }
        )
    }

    func actionsProjectionDelta(sinceRevision: UInt64) async throws -> MosaicoActionProjectionDelta {
        let client = self.client
        let ffi: FfiMosaicoActionProjectionDelta = try await BlockingFFIRunner.call {
            do {
                return try client.actionsProjectionDelta(sinceRevision: sinceRevision)
            } catch let error as MosaicoError {
                throw Self.mapError(error)
            }
        }
        return MosaicoActionProjectionDelta(
            revision: ffi.revision,
            fullSnapshot: ffi.fullSnapshot,
            actions: ffi.actions.map(Self.fromFFI)
        )
    }

    func upsertAction(_ action: MosaicoActionDefinition, replacingID: String?) async throws {
        let ffiAction = FfiMosaicoActionDefinition(
            id: action.id,
            title: action.title,
            prompt: action.prompt,
            askQuestion: action.askQuestion
        )
        let client = self.client
        try await BlockingFFIRunner.call {
            do {
                try client.upsertAction(action: ffiAction, replacingId: replacingID)
            } catch let error as MosaicoError {
                throw Self.mapError(error)
            }
        }
    }

    func deleteAction(id: String) async throws {
        let client = self.client
        try await BlockingFFIRunner.call {
            do {
                try client.deleteAction(id: id)
            } catch let error as MosaicoError {
                throw Self.mapError(error)
            }
        }
    }

    func inspectInvokedAction(id: String, hasSelection: Bool) async throws -> MosaicoActionInspection {
        let client = self.client
        let ffi: FfiMosaicoActionInspection = try await BlockingFFIRunner.call {
            do {
                return try client.inspectInvokedAction(actionId: id, hasSelection: hasSelection)
            } catch let error as MosaicoError {
                throw Self.mapError(error)
            }
        }
        return Self.fromFFI(ffi)
    }

    func previewAction(
        prompt: String,
        path: String,
        group: String,
        selection: String?,
        selectionOffset: Int?,
        inputs: [String: String]
    ) async throws -> String {
        let client = self.client
        return try await BlockingFFIRunner.call {
            do {
                return try client.previewAction(
                    prompt: prompt,
                    path: path,
                    group: group,
                    selection: selection,
                    selectionOffset: selectionOffset.map { UInt32(max(0, $0)) },
                    inputs: inputs
                )
            } catch let error as MosaicoError {
                throw Self.mapError(error)
            }
        }
    }

    func subscribeRoster() -> AsyncThrowingStream<UInt64, Error> {
        let client = self.client
        return notesPeerRevisionStream(mapError: Self.mapAnyError) { observer in
            try await client.subscribeRoster(observer: observer)
        }
    }

    func subscribeChannelDirect(channel: String, relay: String?) -> AsyncThrowingStream<UInt64, Error> {
        let client = self.client
        return notesPeerRevisionStream(mapError: Self.mapAnyError) { observer in
            try await client.subscribeChannelDirect(channel: channel, relay: relay, observer: observer)
        }
    }

    func subscribeVirtualPath(_ logicalPath: String) -> AsyncThrowingStream<UInt64, Error> {
        let client = self.client
        return notesPeerRevisionStream(mapError: Self.mapAnyError) { observer in
            try await client.subscribeVirtualPath(logicalPath: logicalPath, observer: observer)
        }
    }

    @MainActor
    func sidecarChanges(for logicalPath: String) -> AnyPublisher<MosaicoSidecarChange, Never> {
        let target = CanonicalLogicalPath(logicalPath).rawValue
        return noteDataChangePublisher()
            .filter { change in
                guard change.logicalPath == nil || change.logicalPath == target else {
                    return false
                }
                return change.moduleID == nil || change.moduleID == self.moduleID
            }
            .map { MosaicoSidecarChange(logicalPath: $0.logicalPath, revision: $0.revision) }
            .eraseToAnyPublisher()
    }

    // MARK: - FFI Mapping

    private static func mapError(_ error: MosaicoError) -> MosaicoBackendError {
        switch error {
        case .NotFound(let detail): return .unavailable(detail)
        case .InvalidConfig(let detail), .InvalidInput(let detail): return .invalidInput(detail)
        case .Conflict(let detail), .ProviderFailure(let detail): return .providerFailure(detail)
        }
    }

    private static func mapAnyError(_ error: Error) -> Error {
        if let mosaicoError = error as? MosaicoError {
            return mapError(mosaicoError)
        }
        return error
    }

    private static func fromFFI(_ catalog: FfiMosaicoCatalog) -> MosaicoCatalog {
        MosaicoCatalog(
            workspaces: catalog.workspaces,
            channels: catalog.channels.map {
                MosaicoCatalogChannel(path: $0.path, workspace: $0.workspace, about: $0.about)
            }
        )
    }

    private static func fromFFI(_ msg: FfiMosaicoMessage) -> MosaicoMessage {
        MosaicoMessage(
            id: msg.id,
            from: msg.from,
            isSelf: msg.isSelf,
            recipients: msg.recipients,
            body: msg.body,
            createdAt: msg.createdAt,
            questions: msg.questions.compactMap { q in
                guard let kind = MosaicoQuestionKind(rawValue: q.kind) else { return nil }
                return MosaicoQuestion(
                    id: q.id,
                    kind: kind,
                    shortTitle: q.shortTitle,
                    title: q.title,
                    description: q.description,
                    options: q.options.map {
                        MosaicoQuestionOption(id: $0.id, title: $0.title, description: $0.description)
                    }
                )
            },
            answer: msg.answer.map { ans in
                MosaicoAnswerSummary(
                    eventId: ans.eventId,
                    author: ans.author,
                    createdAt: ans.createdAt,
                    answers: ans.answers.map {
                        MosaicoQuestionAnswer(questionId: $0.questionId, values: $0.values)
                    }
                )
            }
        )
    }

    private static func fromFFI(_ s: FfiMosaicoSessionSummary) -> MosaicoSessionSummary {
        MosaicoSessionSummary(
            handle: s.handle,
            agent: s.agent,
            state: s.state,
            title: s.title,
            activity: s.activity,
            host: s.host,
            running: s.running,
            channels: s.channels
        )
    }

    private static func fromFFI(_ a: FfiMosaicoPermanentAgent) -> MosaicoPermanentAgent {
        MosaicoPermanentAgent(
            slug: a.slug,
            harness: a.harness,
            useCriteria: a.useCriteria,
            sourceKind: a.sourceKind,
            description: a.description
        )
    }

    private static func fromFFI(_ c: FfiMosaicoChannelPayload) -> MosaicoChannelPayload {
        MosaicoChannelPayload(
            channel: c.channel,
            about: c.about,
            onlineAgents: c.onlineAgents.map(fromFFI),
            messages: c.messages.map(fromFFI)
        )
    }

    private static func fromFFI(_ s: FfiMosaicoSessionPayload) -> MosaicoSessionPayload {
        MosaicoSessionPayload(
            handle: s.handle,
            agent: s.agent,
            state: s.state,
            title: s.title,
            activity: s.activity,
            host: s.host,
            channels: s.channels,
            messages: s.messages.map(fromFFI)
        )
    }

    private static func fromFFI(_ r: FfiMosaicoRosterPayload) -> MosaicoRosterPayload {
        MosaicoRosterPayload(
            workspace: r.workspace,
            sessions: r.sessions.map(fromFFI),
            permanentAgents: r.permanentAgents.map(fromFFI)
        )
    }

    private static func fromFFI(_ i: FfiMosaicoActionInspection) -> MosaicoActionInspection {
        MosaicoActionInspection(
            action: MosaicoActionDefinition(
                id: i.action.id,
                title: i.action.title,
                prompt: i.action.prompt,
                askQuestion: i.action.askQuestion
            ),
            askPrompts: i.askPrompts.map { MosaicoAskPromptSpec(key: $0.key, question: $0.question) },
            usesSelection: i.usesSelection
        )
    }
}
