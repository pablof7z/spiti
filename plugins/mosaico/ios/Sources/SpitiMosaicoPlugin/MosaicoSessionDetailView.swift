import SpitiPluginKit
import SwiftUI

/// Shared native `List` + `MosaicoReplyComposer` reused by both `MosaicoSessionView`
/// and `MosaicoInspectorView`.
public struct MosaicoSessionDetailView: View {
    public let session: MosaicoSessionPayload?
    public let errorMessage: String?
    public let onSend: @MainActor (String, String) async -> String?

    public init(
        session: MosaicoSessionPayload?,
        errorMessage: String? = nil,
        onSend: @escaping @MainActor (String, String) async -> String?
    ) {
        self.session = session
        self.errorMessage = errorMessage
        self.onSend = onSend
    }

    public var body: some View {
        if let session {
            VStack(spacing: 0) {
                List {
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
                                MosaicoMessageRow(message: msg)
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
