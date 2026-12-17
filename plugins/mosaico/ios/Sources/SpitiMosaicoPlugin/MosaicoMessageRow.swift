import SwiftUI

/// Shared native message row reused across `MosaicoChannelView` and `MosaicoSessionDetailView`.
public struct MosaicoMessageRow: View {
    public let message: MosaicoMessage

    public init(message: MosaicoMessage) {
        self.message = message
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
            Text(message.body)
                .font(.body)
                .textSelection(.enabled)
        }
        .padding(.vertical, 2)
    }
}
