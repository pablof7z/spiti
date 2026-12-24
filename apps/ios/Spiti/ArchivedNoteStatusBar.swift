import SwiftUI

struct ArchivedNoteStatusBar: View {
    let isDirectlyArchived: Bool
    let ancestorTitle: String?
    let canUnarchive: Bool
    let onUnarchive: () -> Void
    let onOpenAncestor: (() -> Void)?

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Label(
                    isDirectlyArchived
                        ? "This item is archived."
                        : "Archived via \(ancestorTitle ?? "parent folder").",
                    systemImage: "archivebox"
                )
                .font(.footnote)
                .foregroundStyle(.secondary)
                .lineLimit(2)

                Spacer(minLength: 8)

                if isDirectlyArchived && canUnarchive {
                    Button("Unarchive", action: onUnarchive)
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .accessibilityLabel("Unarchive")
                        .accessibilityIdentifier("archived-note-unarchive-button")
                } else if !isDirectlyArchived, let onOpenAncestor {
                    Button("Open \(ancestorTitle ?? "Parent")", action: onOpenAncestor)
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .accessibilityLabel("Open \(ancestorTitle ?? "Parent")")
                        .accessibilityIdentifier("archived-note-open-ancestor-button")
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .background(Color(.secondarySystemGroupedBackground))
            Divider()
        }
        .accessibilityIdentifier("archived-note-status-bar")
    }
}
