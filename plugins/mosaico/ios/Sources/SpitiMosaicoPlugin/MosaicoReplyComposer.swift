import SpitiPluginKit
import SwiftUI

/// Shared native chat composer reused across `MosaicoChannelView`
/// and `MosaicoSessionView`.
public struct MosaicoReplyComposer: View {
    public let targetHandle: String?
    private let targetLabel: String?
    private let usesLinkedRecipient: Bool
    public let placeholder: String
    public let availableTargets: [MosaicoSessionSummary]
    public let onSelectTarget: ((String) -> Void)?
    public let onSend: @MainActor (String?, String) async -> String?

    @State private var draft = ""
    @State private var isSending = false
    @State private var statusMessage: String?

    public init(
        targetHandle: String?,
        targetLabel: String? = nil,
        usesLinkedRecipient: Bool = false,
        placeholder: String,
        availableTargets: [MosaicoSessionSummary] = [],
        onSelectTarget: ((String) -> Void)? = nil,
        onSend: @escaping @MainActor (String?, String) async -> String?
    ) {
        self.targetHandle = targetHandle
        self.targetLabel = targetLabel
        self.usesLinkedRecipient = usesLinkedRecipient
        self.placeholder = placeholder
        self.availableTargets = availableTargets
        self.onSelectTarget = onSelectTarget
        self.onSend = onSend
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let statusMessage, !statusMessage.isEmpty {
                Text(statusMessage)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 4)
            }

            HStack(alignment: .bottom, spacing: 8) {
                if !availableTargets.isEmpty, let onSelectTarget {
                    Menu {
                        ForEach(availableTargets) { agent in
                            Button {
                                onSelectTarget(agent.handle)
                            } label: {
                                if agent.handle == targetHandle {
                                    Label("@\(agent.handle)", systemImage: "checkmark")
                                } else {
                                    Text("@\(agent.handle)")
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Text(targetLabel ?? targetHandle.map { "@\($0)" } ?? "Target")
                                .font(.caption.weight(.medium))
                                .lineLimit(1)
                            Image(systemName: "chevron.up.chevron.down")
                                .font(.caption2)
                        }
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(
                            Capsule(style: .continuous)
                                .fill(Color(.secondarySystemBackground))
                        )
                        .overlay(
                            Capsule(style: .continuous)
                                .strokeBorder(Color(.separator).opacity(0.45), lineWidth: 0.5)
                        )
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Target agent")
                }

                HStack(alignment: .bottom, spacing: 6) {
                    TextField(placeholder, text: $draft, axis: .vertical)
                        .textFieldStyle(.plain)
                        .lineLimit(1...5)
                        .disabled(isSending || !hasRecipient)
                        .onSubmit(submit)
                        .padding(.vertical, 7)
                        .padding(.leading, 12)

                    Button(action: submit) {
                        Image(systemName: "arrow.up.circle.fill")
                            .font(.title2)
                            .symbolRenderingMode(.hierarchical)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(canSend ? SpitiPluginTheme.primaryActionTint : Color(.tertiaryLabel))
                    .disabled(!canSend)
                    .padding(.trailing, 5)
                    .padding(.bottom, 4)
                    .accessibilityLabel("Send")
                }
                .background(
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .fill(Color(.secondarySystemBackground))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .strokeBorder(Color(.separator).opacity(0.45), lineWidth: 0.5)
                )
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color(.systemBackground))
    }

    private var hasRecipient: Bool { targetHandle?.isEmpty == false || usesLinkedRecipient }

    private var canSend: Bool {
        !isSending
            && hasRecipient
            && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func submit() {
        guard hasRecipient else { return }
        let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isSending else { return }
        isSending = true
        statusMessage = nil
        Task { @MainActor in
            let feedback = await onSend(targetHandle, trimmed)
            isSending = false
            if feedback == nil {
                draft = ""
            } else {
                statusMessage = feedback
            }
        }
    }
}
