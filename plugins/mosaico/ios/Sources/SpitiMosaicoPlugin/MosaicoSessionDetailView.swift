import SpitiPluginKit
import SwiftUI

/// Shared native session status header + chat timeline + `MosaicoReplyComposer`
/// used by `MosaicoSessionView`.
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
            let entries = MosaicoChatEntry.buildEntries(from: session.messages)

            VStack(spacing: 0) {
                sessionHeader(session)
                Divider()

                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            if !unansweredRows.isEmpty {
                                VStack(alignment: .leading, spacing: 8) {
                                    Text("Needs Your Input")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.secondary)
                                    ForEach(unansweredRows) { row in
                                        VStack(alignment: .leading, spacing: 6) {
                                            if !row.message.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                                MosaicoMarkdownView(markdown: row.message.body, isOnTint: false)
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
                                        .padding(12)
                                        .background(
                                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                                .fill(Color(.secondarySystemBackground))
                                        )
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                                .strokeBorder(Color(.separator).opacity(0.45), lineWidth: 0.5)
                                        )
                                    }
                                }
                                .padding(.bottom, 12)
                            }

                            if entries.isEmpty {
                                ContentUnavailableView(
                                    "No Messages Yet",
                                    systemImage: "bubble.left",
                                    description: Text("Recent activity for @\(session.handle) will appear here.")
                                )
                                .padding(.top, 32)
                            } else {
                                ForEach(entries) { entry in
                                    if entry.showDaySeparator && entry.message.createdAt > 0 {
                                        MosaicoChatDaySeparator(timestamp: entry.message.createdAt)
                                    }
                                    MosaicoMessageRow(
                                        message: entry.message,
                                        isGroupedWithPrevious: entry.isGroupedWithPrevious,
                                        isGroupedWithNext: entry.isGroupedWithNext,
                                        hideUnansweredQuestions: true,
                                        onAnswer: onAnswer
                                    )
                                    .id(entry.id)
                                }
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 12)
                    }
                    .background(Color(.systemBackground))
                    .defaultScrollAnchor(.bottom)
                    .onAppear {
                        if let lastID = entries.last?.id {
                            proxy.scrollTo(lastID, anchor: .bottom)
                        }
                    }
                    .onChange(of: entries.last?.id) { _, newLastID in
                        guard let newLastID else { return }
                        withAnimation(.easeOut(duration: 0.2)) {
                            proxy.scrollTo(newLastID, anchor: .bottom)
                        }
                    }
                }

                Divider()
                MosaicoReplyComposer(
                    targetHandle: session.handle,
                    placeholder: "Reply to @\(session.handle)…"
                ) { handle, message in
                    guard let handle else { return "Select an agent to reply." }
                    return await onSend(handle, message)
                }
            }
        } else {
            ContentUnavailableView(
                "Mosaico Session Unavailable",
                systemImage: "terminal",
                description: Text(errorMessage ?? "Could not reach the configured Mosaico relay. Check Settings → Mosaico.")
            )
        }
    }

    @ViewBuilder
    private func sessionHeader(_ session: MosaicoSessionPayload) -> some View {
        let tint = MosaicoSenderStyle.color(for: session.handle)
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text(MosaicoSenderStyle.initials(for: session.handle))
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(tint)
                    .frame(width: 26, height: 26)
                    .background(Circle().fill(tint.opacity(0.16)))
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 6) {
                        Text("@\(session.handle)")
                            .font(.subheadline.weight(.semibold))
                        Text(session.state)
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(Capsule().fill(Color(.tertiarySystemFill)))
                    }
                    if !session.title.isEmpty {
                        Text(session.title)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                }
                Spacer()
            }
            if !session.channels.isEmpty {
                Text(session.channels.joined(separator: " · "))
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Color(.secondarySystemBackground).opacity(0.5))
    }
}
