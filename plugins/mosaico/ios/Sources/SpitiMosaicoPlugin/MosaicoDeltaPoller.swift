import Foundation
import SpitiPluginKit

/// Shared virtual-resource delta polling and `answer_question` invocation helpers
/// reused across `MosaicoChannelView`, `MosaicoSessionView`, and `MosaicoInspectorView`.
@MainActor
enum MosaicoDeltaPoller {
    static func pollLoop<Payload: Decodable>(
        context: any PluginHostContext,
        logicalPath: String,
        currentCursor: @MainActor () -> String?,
        timeoutMs: UInt32 = 3000,
        idleRetryNanoseconds: UInt64 = 1_000_000_000,
        onUpdate: @MainActor (Payload, String) -> Void
    ) async {
        while !Task.isCancelled {
            let cursor = currentCursor()
            if let delta = try? await context.pollVirtualDelta(
                at: logicalPath,
                sinceCursor: cursor,
                timeoutMs: timeoutMs
            ) {
                if let updated = delta.payload,
                   let decoded = try? JSONDecoder().decode(Payload.self, from: updated.bytes) {
                    onUpdate(decoded, delta.cursor)
                }
            } else {
                try? await Task.sleep(nanoseconds: idleRetryNanoseconds)
            }
        }
    }

    private struct AnswerQuestionRequestBody: Encodable {
        let question_event_id: String
        let answers: [MosaicoQuestionAnswer]
    }

    static func invokeAnswerQuestion<Payload: Decodable>(
        context: any PluginHostContext,
        logicalPath: String,
        questionEventID: String,
        answers: [MosaicoQuestionAnswer],
        onPayload: @MainActor (Payload, String?) -> Void
    ) async -> String? {
        do {
            let body = try JSONEncoder().encode(
                AnswerQuestionRequestBody(question_event_id: questionEventID, answers: answers)
            )
            let json = String(data: body, encoding: .utf8) ?? "{}"
            let result = try await context.invokeVirtualAction(
                at: logicalPath,
                actionID: "answer_question",
                payloadJSON: json
            )
            if let updated = result.updatedPayload,
               let decoded = try? JSONDecoder().decode(Payload.self, from: updated.bytes) {
                onPayload(decoded, updated.cursor)
            }
            return result.ok ? nil : (result.message ?? "Failed to submit answer")
        } catch {
            return error.localizedDescription
        }
    }
}
