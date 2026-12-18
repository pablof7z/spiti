import SwiftUI

/// Shared native message row reused across `MosaicoChannelView` and `MosaicoSessionDetailView`.
public struct MosaicoMessageRow: View {
    public let message: MosaicoMessage
    public let hideUnansweredQuestions: Bool
    public let onAnswer: (@MainActor (String, [MosaicoQuestionAnswer]) async -> String?)?

    public init(
        message: MosaicoMessage,
        hideUnansweredQuestions: Bool = false,
        onAnswer: (@MainActor (String, [MosaicoQuestionAnswer]) async -> String?)? = nil
    ) {
        self.message = message
        self.hideUnansweredQuestions = hideUnansweredQuestions
        self.onAnswer = onAnswer
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("@\(message.from)")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                if message.createdAt > 0 {
                    Text(Date(timeIntervalSince1970: TimeInterval(message.createdAt)), style: .time)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            if !message.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text(message.body)
                    .font(.body)
                    .textSelection(.enabled)
            }
            if !message.questions.isEmpty && !(hideUnansweredQuestions && message.hasUnansweredQuestions) {
                MosaicoQuestionCardView(
                    questionEventID: message.id,
                    questions: message.questions,
                    answer: message.answer,
                    onAnswer: onAnswer
                )
            }
        }
        .padding(.vertical, 2)
    }
}
