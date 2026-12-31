import SpitiExtensionPoints
import SwiftUI

/// Deterministic visual identity (initials + semantic tint) for a Mosaico sender handle.
public enum MosaicoSenderStyle {
    private static let palette: [Color] = [
        .indigo,
        .teal,
        .orange,
        .purple,
        .mint,
        .pink,
        .cyan,
        .brown,
    ]

    public static func color(for handle: String) -> Color {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in handle.lowercased().utf8 {
            hash ^= UInt64(byte)
            hash &*= 0x00000100000001b3
        }
        return palette[Int(hash % UInt64(palette.count))]
    }

    public static func initials(for handle: String) -> String {
        let cleaned = handle.trimmingCharacters(in: CharacterSet(charactersIn: "@ "))
        let parts = cleaned
            .split { !$0.isLetter && !$0.isNumber }
            .filter { !$0.isEmpty }
        if parts.count >= 2,
           let first = parts[0].first,
           let second = parts[1].first {
            return String([first, second]).uppercased()
        }
        let alnum = cleaned.filter { $0.isLetter || $0.isNumber }
        if alnum.count >= 2 {
            return String(alnum.prefix(2)).uppercased()
        }
        if let first = alnum.first {
            return String(first).uppercased()
        }
        return "?"
    }
}

/// Grouping metadata computed across a chronological list of Mosaico chat messages.
public struct MosaicoChatEntry: Identifiable, Sendable {
    public var id: String { message.id }
    public let message: MosaicoMessage
    public let showDaySeparator: Bool
    public let isGroupedWithPrevious: Bool
    public let isGroupedWithNext: Bool

    public static func buildEntries(
        from messages: [MosaicoMessage],
        calendar: Calendar = .current
    ) -> [MosaicoChatEntry] {
        let groupWindowSeconds: UInt64 = 300
        return messages.indices.map { idx in
            let msg = messages[idx]
            let prev = idx > 0 ? messages[idx - 1] : nil
            let next = idx + 1 < messages.count ? messages[idx + 1] : nil

            let showDay: Bool
            if msg.createdAt == 0 {
                showDay = false
            } else if let prev, prev.createdAt > 0 {
                let d1 = Date(timeIntervalSince1970: TimeInterval(prev.createdAt))
                let d2 = Date(timeIntervalSince1970: TimeInterval(msg.createdAt))
                showDay = !calendar.isDate(d1, inSameDayAs: d2)
            } else {
                showDay = true
            }

            let groupedWithPrev: Bool
            if showDay {
                groupedWithPrev = false
            } else if let prev {
                let sameSender = prev.from.caseInsensitiveCompare(msg.from) == .orderedSame
                    && prev.isSelf == msg.isSelf
                let closeInTime = msg.createdAt >= prev.createdAt
                    && (msg.createdAt - prev.createdAt) <= groupWindowSeconds
                groupedWithPrev = sameSender && closeInTime
            } else {
                groupedWithPrev = false
            }

            let groupedWithNext: Bool
            if let next {
                let sameDay: Bool
                if msg.createdAt > 0 && next.createdAt > 0 {
                    let d1 = Date(timeIntervalSince1970: TimeInterval(msg.createdAt))
                    let d2 = Date(timeIntervalSince1970: TimeInterval(next.createdAt))
                    sameDay = calendar.isDate(d1, inSameDayAs: d2)
                } else {
                    sameDay = true
                }
                let sameSender = next.from.caseInsensitiveCompare(msg.from) == .orderedSame
                    && next.isSelf == msg.isSelf
                let closeInTime = next.createdAt >= msg.createdAt
                    && (next.createdAt - msg.createdAt) <= groupWindowSeconds
                groupedWithNext = sameDay && sameSender && closeInTime
            } else {
                groupedWithNext = false
            }

            return MosaicoChatEntry(
                message: msg,
                showDaySeparator: showDay,
                isGroupedWithPrevious: groupedWithPrev,
                isGroupedWithNext: groupedWithNext
            )
        }
    }
}

/// Centered calendar day separator pill shown when the day changes in a chat feed.
public struct MosaicoChatDaySeparator: View {
    public let timestamp: UInt64

    public init(timestamp: UInt64) {
        self.timestamp = timestamp
    }

    public var body: some View {
        HStack {
            Spacer()
            Text(formattedDay)
                .font(.caption2.weight(.medium))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 10)
                .padding(.vertical, 3)
                .background(
                    Capsule(style: .continuous)
                        .fill(Color(.tertiarySystemFill))
                )
            Spacer()
        }
        .padding(.vertical, 10)
    }

    private var formattedDay: String {
        let date = Date(timeIntervalSince1970: TimeInterval(timestamp))
        let cal = Calendar.current
        if cal.isDateInToday(date) {
            return "Today"
        }
        if cal.isDateInYesterday(date) {
            return "Yesterday"
        }
        if cal.component(.year, from: date) == cal.component(.year, from: Date()) {
            return date.formatted(.dateTime.month(.abbreviated).day())
        }
        return date.formatted(.dateTime.month(.abbreviated).day().year())
    }
}

/// Shared native chat bubble row reused across `MosaicoChannelView` and `MosaicoSessionDetailView`.
public struct MosaicoMessageRow: View {
    public let message: MosaicoMessage
    public let isGroupedWithPrevious: Bool
    public let isGroupedWithNext: Bool
    public let hideUnansweredQuestions: Bool
    public let onAnswer: (@MainActor (String, [MosaicoQuestionAnswer]) async -> String?)?

    public init(
        message: MosaicoMessage,
        isGroupedWithPrevious: Bool = false,
        isGroupedWithNext: Bool = false,
        hideUnansweredQuestions: Bool = false,
        onAnswer: (@MainActor (String, [MosaicoQuestionAnswer]) async -> String?)? = nil
    ) {
        self.message = message
        self.isGroupedWithPrevious = isGroupedWithPrevious
        self.isGroupedWithNext = isGroupedWithNext
        self.hideUnansweredQuestions = hideUnansweredQuestions
        self.onAnswer = onAnswer
    }

    private var hasVisibleBody: Bool {
        !message.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var hasVisibleQuestions: Bool {
        !message.questions.isEmpty && !(hideUnansweredQuestions && message.hasUnansweredQuestions)
    }

    public var body: some View {
        Group {
            if message.isSelf {
                outgoingRow
            } else {
                incomingRow
            }
        }
        .padding(.top, isGroupedWithPrevious ? 2 : 10)
        .padding(.bottom, isGroupedWithNext ? 1 : 2)
    }

    private var incomingRow: some View {
        let senderTint = MosaicoSenderStyle.color(for: message.from)
        return HStack(alignment: .top, spacing: 8) {
            if isGroupedWithPrevious {
                Color.clear
                    .frame(width: 28, height: 1)
            } else {
                Text(MosaicoSenderStyle.initials(for: message.from))
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(senderTint)
                    .frame(width: 28, height: 28)
                    .background(
                        Circle()
                            .fill(senderTint.opacity(0.16))
                    )
                    .accessibilityHidden(true)
            }

            VStack(alignment: .leading, spacing: 3) {
                if !isGroupedWithPrevious {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text("@\(message.from)")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(senderTint)
                            .lineLimit(1)
                        if message.createdAt > 0 {
                            Text(Date(timeIntervalSince1970: TimeInterval(message.createdAt)), style: .time)
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }
                    }
                    .padding(.leading, 2)
                }

                VStack(alignment: .leading, spacing: 8) {
                    if hasVisibleBody {
                        MosaicoMarkdownView(markdown: message.body, isOnTint: false)
                    }
                    if hasVisibleQuestions {
                        MosaicoQuestionCardView(
                            questionEventID: message.id,
                            questions: message.questions,
                            answer: message.answer,
                            onAnswer: onAnswer
                        )
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(Color(.secondarySystemBackground))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(Color(.separator).opacity(0.35), lineWidth: 0.5)
                )
                .frame(maxWidth: 640, alignment: .leading)
            }

            Spacer(minLength: 28)
        }
    }

    private var outgoingRow: some View {
        HStack(alignment: .bottom, spacing: 8) {
            Spacer(minLength: 36)

            VStack(alignment: .trailing, spacing: 3) {
                VStack(alignment: .leading, spacing: 8) {
                    if hasVisibleBody {
                        MosaicoMarkdownView(markdown: message.body, isOnTint: true)
                            .foregroundStyle(.white)
                    }
                    if hasVisibleQuestions {
                        MosaicoQuestionCardView(
                            questionEventID: message.id,
                            questions: message.questions,
                            answer: message.answer,
                            onAnswer: onAnswer
                        )
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(ExtensionTheme.primaryActionTint)
                )
                .frame(maxWidth: 600, alignment: .trailing)

                if !isGroupedWithNext && message.createdAt > 0 {
                    Text(Date(timeIntervalSince1970: TimeInterval(message.createdAt)), style: .time)
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .padding(.trailing, 4)
                }
            }
        }
    }
}
