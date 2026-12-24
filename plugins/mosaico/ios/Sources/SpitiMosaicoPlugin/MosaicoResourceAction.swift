import Foundation
import SpitiPluginKit

/// The action and message schema are shared by mounted and direct Mosaico transports.
enum MosaicoResourceAction {
    case reply(target: String, message: String)
    case answer(questionEventID: String, answers: [MosaicoQuestionAnswer])

    var id: String {
        switch self {
        case .reply: return "send_to_session"
        case .answer: return "answer_question"
        }
    }

    var failure: String {
        switch self {
        case .reply: return "Send failed"
        case .answer: return "Could not submit answer"
        }
    }

    private struct Reply: Encodable {
        let target: String
        let message: String
    }

    private struct Answer: Encodable {
        let question_event_id: String
        let answers: [MosaicoQuestionAnswer]
    }

    func encodedBody() throws -> Data {
        switch self {
        case .reply(let target, let message):
            return try JSONEncoder().encode(Reply(target: target, message: message))
        case .answer(let eventID, let answers):
            return try JSONEncoder().encode(Answer(question_event_id: eventID, answers: answers))
        }
    }

    @MainActor
    func invokeMounted<Payload: Decodable>(
        context: any PluginHostContext, path: String, returning _: Payload.Type
    ) async -> (updated: Payload?, cursor: String?, error: String?) {
        await invoke(returning: Payload.self) {
            try await context.invokeVirtualAction(
                at: path, actionID: id, payloadJSON: String(decoding: encodedBody(), as: UTF8.self)
            )
        }
    }

    @MainActor
    func invoke<Payload: Decodable>(
        returning _: Payload.Type,
        perform: () async throws -> PluginActionResult
    ) async -> (updated: Payload?, cursor: String?, error: String?) {
        do {
            let result = try await perform()
            let updated = result.updatedPayload.flatMap {
                try? JSONDecoder().decode(Payload.self, from: $0.bytes)
            }
            return (updated, result.updatedPayload?.cursor, result.ok ? nil : (result.message ?? failure))
        } catch {
            return (nil, nil, error.localizedDescription)
        }
    }
}
