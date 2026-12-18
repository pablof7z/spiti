import SpitiPluginKit
import SwiftUI

/// Shared native `List` + `MosaicoReplyComposer` reused by both `MosaicoSessionView`
/// and `MosaicoInspectorView`.
public struct MosaicoSessionDetailView: View {
    public let session: MosaicoSessionPayload?
    public let errorMessage: String?
    public let onSend: @MainActor (String, String) async -> String?
    public let onAnswer: (@MainActor (String, [MosaicoQuestionAnswer]) async -> String?)?

    public init(
        session: MosaicoSessionPayload?,
        errorMessage: String? = nil,
        onSend: @escaping @MainActor (String, String) async -> String?,
        onAnswer: (@MainActor (String, [MosaicoQuestionAnswer]) async -> String?)? = nil
    ) {
        self.session = session
        self.errorMessage = errorMessage
        self.onSend = onSend
        self.onAnswer = onAnswer
    }

    private struct PendingQuestionRow: Identifiable {
        let id: String
        let message: MosaicoMessage
    }

    public var body: some View {
        if let session {
            let unansweredRows = session.messages
                .filter(\.hasUnansweredQuestions)
                .map { PendingQuestionRow(id: "pending:\($0.id)", message: $0) }
            VStack(spacing: 0) {
                List {
                    if !unansweredRows.isEmpty {
                        Section("Needs Your Input") {
                            ForEach(unansweredRows) { row in
                                VStack(alignment: .leading, spacing: 6) {
                                    if !row.message.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                        Text(row.message.body)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    MosaicoQuestionCardView(
                                        questionEventID: row.message.id,
                                        questions: row.message.questions,
                                        answer: row.message.answer,
                                        onAnswer: onAnswer
                                    )
                                }
                            }
                        }
                    }

                    Section("Session") {
                        LabeledContent("Agent", value: "@\(session.handle)")
                        LabeledContent("State", value: session.state)
                        if !session.title.isEmpty {
                            LabeledContent("Status", value: session.title)
                        }
                        if !session.channels.isEmpty {
                            LabeledContent("Channels", value: session.channels.joined(separator: ", "))
                        }
                    }
                    Section("Recent Activity") {
                        if session.messages.isEmpty {
                            Text("No recent messages yet.")
                                .foregroundStyle(.secondary)
                        } else {
                            ForEach(session.messages) { msg in
                                MosaicoMessageRow(
                                    message: msg,
                                    hideUnansweredQuestions: true,
                                    onAnswer: onAnswer
                                )
                            }
                        }
                    }
                }
                .listStyle(.insetGrouped)

                Divider()
                MosaicoReplyComposer(
                    targetHandle: session.handle,
                    placeholder: "Reply to @\(session.handle)…",
                    onSend: onSend
                )
            }
        } else {
            ContentUnavailableView(
                "Mosaico Session Unavailable",
                systemImage: "terminal",
                description: Text(errorMessage ?? "Could not reach the configured Mosaico relay. Check Settings → Mosaico.")
            )
        }
    }
}
