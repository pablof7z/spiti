import Foundation
import NotesPeer
import SpitiExtensionPoints
import SpitiPadPlugin

/// Thin bridge adapting UniFFI `NotesPeer.PadStore` to `SpitiPadPlugin.PadStoreClient`.
final class PadStoreBridge: PadStoreClient, @unchecked Sendable {
    #if DEBUG
    @MainActor static var failNextCommitReview: ((String) -> String?)?

    static func seedQuestion(
        in peer: LocalNotes,
        logicalPath: String,
        prompt: String,
        options: [String],
        utf16Start: Int,
        utf16End: Int,
        author: String,
        role: String
    ) async {
        struct OptionPayload: Encodable { let wording: String }
        struct QuestionPayload: Encodable { let options: [OptionPayload] }
        struct CreatePayload: Encodable {
            let body: String
            let question: QuestionPayload
            let utf16_start: Int
            let utf16_end: Int
        }
        let payload = CreatePayload(
            body: prompt,
            question: QuestionPayload(options: options.map { OptionPayload(wording: $0) }),
            utf16_start: utf16Start,
            utf16_end: utf16End
        )
        guard let data = try? JSONEncoder().encode(payload),
              let json = String(data: data, encoding: .utf8) else { return }
        _ = try? await BlockingFFIRunner.call {
            try peer.invokePluginNoteAction(
                logicalPath: logicalPath,
                pluginId: PadModule.moduleID,
                actionId: "create",
                payloadJson: json,
                author: author,
                role: role,
                invocationContextJson: nil
            )
        }
    }
    #endif
    private let store: PadStore
    private weak var host: SpitiPluginHost?

    init(store: PadStore, host: SpitiPluginHost?) {
        self.store = store
        self.host = host
    }

    @MainActor
    func documentRevision(for logicalPath: String) -> Int {
        host?.documentRevision(for: logicalPath) ?? Int(store.documentRevision(logicalPath: logicalPath))
    }

    func reviewProjection(
        logicalPath: String,
        request: PadProjectionRequest,
        author: String,
        role: String
    ) async throws -> PadProjectionResponse {
        let ffiRequest = FfiPadProjectionRequest(
            binding: request.binding.map(Self.toFFI),
            expectedDocument: request.expectedDocument?.uuidString,
            basisDocument: request.basisDocument?.uuidString,
            textRevision: request.textRevision.map { Data($0) },
            anchors: request.anchors.mapValues(Self.toFFI)
        )
        let store = self.store
        let response: FfiPadProjectionResponse = try await BlockingFFIRunner.call {
            do {
                return try store.reviewProjection(
                    logicalPath: logicalPath,
                    request: ffiRequest,
                    author: author,
                    role: role
                )
            } catch let error as PadError {
                throw Self.mapError(error)
            }
        }
        return try Self.fromFFI(response)
    }

    func captureComment(
        logicalPath: String,
        request: PadCaptureCommentRequest,
        author: String,
        role: String
    ) async throws -> PadCaptureCommentResponse {
        let ffiRequest = FfiPadCaptureCommentRequest(
            binding: request.binding.map(Self.toFFI),
            expectedDocument: request.expectedDocument?.uuidString,
            utf16Start: request.utf16Start,
            utf16End: request.utf16End,
            bodyOffset: request.bodyOffset,
            displayedBody: request.displayedBody
        )
        let store = self.store
        let response: FfiPadCaptureCommentResponse = try await BlockingFFIRunner.call {
            do {
                return try store.captureComment(
                    logicalPath: logicalPath,
                    request: ffiRequest,
                    author: author,
                    role: role
                )
            } catch let error as PadError {
                throw Self.mapError(error)
            }
        }
        return try Self.fromFFI(response)
    }

    func commitReview(
        logicalPath: String,
        request: PadCommitReviewRequest,
        author: String,
        role: String
    ) async throws -> PadCommitReviewResponse {
        #if DEBUG
        if let reason = await MainActor.run(body: { Self.failNextCommitReview?(logicalPath) }) {
            throw PadStoreError.rejected(reason)
        }
        #endif
        let ffiRequest = FfiPadCommitReviewRequest(
            binding: Self.toFFI(request.binding),
            incarnation: request.incarnation.uuidString,
            attempt: request.attempt.uuidString,
            entries: request.entries.map { entry in
                FfiPadReviewEntry(
                    threadId: entry.threadID,
                    body: entry.body,
                    answer: entry.answer.map { FfiPadAnswer(wording: $0.wording, optionId: $0.optionID) }
                )
            },
            comments: request.comments.map { comment in
                FfiPadReviewNewComment(
                    draftId: comment.draftID,
                    body: comment.body,
                    capture: FfiPadCapturedComment(
                        documentId: comment.capture.documentID,
                        anchor: Self.toFFI(comment.capture.anchor)
                    )
                )
            }
        )
        let store = self.store
        let response: FfiPadCommitReviewResponse = try await BlockingFFIRunner.call {
            do {
                return try store.commitReview(
                    logicalPath: logicalPath,
                    request: ffiRequest,
                    author: author,
                    role: role
                )
            } catch let error as PadError {
                throw Self.mapError(error)
            }
        }
        return try Self.fromFFI(response)
    }

    func createThread(
        logicalPath: String,
        utf16Start: UInt32,
        utf16End: UInt32,
        body: String?,
        author: String,
        role: String
    ) async throws -> PadCreateThreadResult {
        let store = self.store
        let result: FfiPadCreateThreadResult = try await BlockingFFIRunner.call {
            do {
                return try store.createThread(
                    logicalPath: logicalPath,
                    utf16Start: utf16Start,
                    utf16End: utf16End,
                    body: body,
                    author: author,
                    role: role
                )
            } catch let error as PadError {
                throw Self.mapError(error)
            }
        }
        return PadCreateThreadResult(threadID: result.threadId)
    }

    func deleteThread(
        logicalPath: String,
        threadID: String,
        author: String,
        role: String
    ) async throws {
        let store = self.store
        try await BlockingFFIRunner.call {
            do {
                try store.deleteThread(
                    logicalPath: logicalPath,
                    threadId: threadID,
                    author: author,
                    role: role
                )
            } catch let error as PadError {
                throw Self.mapError(error)
            }
        }
    }

    // MARK: - FFI Mapping

    private static func mapError(_ error: PadError) -> PadStoreError {
        switch error {
        case .NotFound(let detail): return .notFound(detail)
        case .Unavailable(let detail): return .unavailable(detail)
        case .Superseded(let detail): return .superseded(detail)
        case .InvalidInput(let detail): return .invalidInput(detail)
        case .Rejected(let detail): return .rejected(detail)
        case .ProviderFailure(let detail): return .providerFailure(detail)
        }
    }

    private static func toFFI(_ binding: NoteBinding) -> FfiPadNoteBinding {
        FfiPadNoteBinding(
            workspace: binding.workspace,
            endpoint: binding.endpoint,
            document: binding.document.uuidString
        )
    }

    private static func fromFFI(_ binding: FfiPadNoteBinding) throws -> NoteBinding {
        guard let docID = UUID(uuidString: binding.document) else {
            throw PadStoreError.providerFailure("Invalid note document UUID: \(binding.document)")
        }
        return NoteBinding(workspace: binding.workspace, endpoint: binding.endpoint, document: docID)
    }

    private static func toFFI(_ anchor: PadNoteAnchor) -> FfiPadAnchor {
        FfiPadAnchor(
            startCursor: Data(anchor.startCursor),
            endCursor: Data(anchor.endCursor),
            exact: anchor.exact,
            prefix: anchor.prefix,
            suffix: anchor.suffix,
            hintUtf16Start: anchor.hintUTF16Start
        )
    }

    private static func fromFFI(_ anchor: FfiPadAnchor) -> PadNoteAnchor {
        PadNoteAnchor(
            startCursor: Array(anchor.startCursor),
            endCursor: Array(anchor.endCursor),
            exact: anchor.exact,
            prefix: anchor.prefix,
            suffix: anchor.suffix,
            hintUTF16Start: anchor.hintUtf16Start
        )
    }

    private static func fromFFI(_ resolved: FfiPadResolvedAnchor) -> PadResolvedAnchor {
        PadResolvedAnchor(
            status: resolved.status,
            utf16Start: resolved.utf16Start,
            utf16End: resolved.utf16End,
            exact: resolved.exact
        )
    }

    private static func fromFFI(_ response: FfiPadProjectionResponse) throws -> PadProjectionResponse {
        guard let incarnation = UUID(uuidString: response.incarnation) else {
            throw PadStoreError.providerFailure("Invalid incarnation UUID: \(response.incarnation)")
        }
        return PadProjectionResponse(
            binding: try fromFFI(response.binding),
            incarnation: incarnation,
            path: response.path,
            threads: response.threads.map { thread in
                PadProjectedThread(
                    id: thread.id,
                    createdAtMs: thread.createdAtMs,
                    anchor: fromFFI(thread.anchor),
                    messages: thread.messages.map { msg in
                        PadMessage(
                            id: msg.id,
                            role: msg.role,
                            author: msg.author,
                            body: msg.body,
                            atMs: msg.atMs,
                            answer: msg.answer.map { PadAnswer(wording: $0.wording, optionID: $0.optionId) }
                        )
                    },
                    question: thread.question.map { q in
                        PadQuestion(options: q.options.map { PadQuestion.Option(id: $0.id, wording: $0.wording) })
                    }
                )
            },
            placements: response.placements.mapValues(fromFFI),
            textRevision: response.textRevision.map { Array($0) },
            markdown: response.markdown
        )
    }

    private static func fromFFI(_ response: FfiPadCaptureCommentResponse) throws -> PadCaptureCommentResponse {
        guard let incarnation = UUID(uuidString: response.incarnation) else {
            throw PadStoreError.providerFailure("Invalid incarnation UUID: \(response.incarnation)")
        }
        return PadCaptureCommentResponse(
            binding: try fromFFI(response.binding),
            incarnation: incarnation,
            path: response.path,
            capture: PadCapturedComment(
                documentID: response.capture.documentId,
                anchor: fromFFI(response.capture.anchor)
            )
        )
    }

    private static func fromFFI(_ response: FfiPadCommitReviewResponse) throws -> PadCommitReviewResponse {
        guard let incarnation = UUID(uuidString: response.incarnation) else {
            throw PadStoreError.providerFailure("Invalid incarnation UUID: \(response.incarnation)")
        }
        return PadCommitReviewResponse(
            binding: try fromFFI(response.binding),
            incarnation: incarnation,
            path: response.path,
            created: response.created
        )
    }
}
