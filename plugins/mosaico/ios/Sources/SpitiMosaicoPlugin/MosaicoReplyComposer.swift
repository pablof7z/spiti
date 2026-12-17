import SpitiPluginKit
import SwiftUI

/// Shared native `TextField` + `Button` reply composer reused across
/// `MosaicoChannelView`, `MosaicoSessionView`, and `MosaicoInspectorView`.
public struct MosaicoReplyComposer: View {
    public let targetHandle: String?
    public let placeholder: String
    public let onSend: @MainActor (String, String) async -> String?

    @State private var draft = ""
    @State private var isSending = false
    @State private var statusMessage: String?

    public init(
        targetHandle: String?,
        placeholder: String,
        onSend: @escaping @MainActor (String, String) async -> String?
    ) {
        self.targetHandle = targetHandle
        self.placeholder = placeholder
        self.onSend = onSend
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let statusMessage, !statusMessage.isEmpty {
                Text(statusMessage)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: 8) {
                TextField(placeholder, text: $draft)
                    .textFieldStyle(.roundedBorder)
                    .disabled(isSending || targetHandle == nil)
                    .onSubmit(submit)
                Button(action: submit) {
                    Label("Send", systemImage: "arrow.up.circle.fill")
                        .labelStyle(.iconOnly)
                }
                .buttonStyle(.borderedProminent)
                .tint(SpitiPluginTheme.primaryActionTint)
                .disabled(
                    isSending
                        || targetHandle == nil
                        || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                )
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private func submit() {
        guard let target = targetHandle, !target.isEmpty else { return }
        let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isSending else { return }
        isSending = true
        statusMessage = nil
        Task { @MainActor in
            let feedback = await onSend(target, trimmed)
            isSending = false
            if feedback == nil {
                draft = ""
            } else {
                statusMessage = feedback
            }
        }
    }
}
