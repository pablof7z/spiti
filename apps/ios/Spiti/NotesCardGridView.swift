import SwiftUI

/// Responsive card-grid layout for Notes views showing tiles with title, preview, due badge, and colored tags.
struct NotesCardGridView: View {
    let entries: [WorkspaceEntrySummary]
    var nonMatchingPaths: Set<String> = []
    let onSelectPath: (String) -> Void

    @Environment(\.dynamicTypeSize) private var typeSize

    private var columns: [GridItem] {
        if typeSize.isAccessibilitySize {
            return [GridItem(.flexible(), spacing: 12)]
        }
        return [GridItem(.adaptive(minimum: 168, maximum: 280), spacing: 12)]
    }

    var body: some View {
        LazyVGrid(columns: columns, alignment: .leading, spacing: 12) {
            ForEach(entries) { entry in
                let isNonMatching = nonMatchingPaths.contains(entry.path.lowercased())
                Button {
                    onSelectPath(entry.path)
                } label: {
                    NotePreviewCard(entry: entry)
                        .opacity(isNonMatching ? ViewStickyRetention.nonMatchingOpacity : 1.0)
                }
                .buttonStyle(.plain)
                .accessibilityValue(isNonMatching ? "No longer matches filter" : "")
                .accessibilityIdentifier("note-card-\(entry.path)")
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }
}

private struct NotePreviewCard: View {
    let entry: WorkspaceEntrySummary

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                if let icon = entry.icon, !icon.isEmpty, WorkspacePath.attachmentKind(for: icon) != .image {
                    Text(icon)
                        .font(.subheadline)
                        .accessibilityHidden(true)
                }
                Text(entry.displayTitle)
                    .font(.headline)
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
            }

            if let snippet = entry.shortDescription ?? entry.preview, !snippet.isEmpty {
                Text(snippet)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(4)
                    .multilineTextAlignment(.leading)
            }

            Spacer(minLength: 4)

            if let due = entry.dueLabel() {
                Label(due.text, systemImage: due.isOverdue ? "exclamationmark.circle.fill" : "calendar")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(due.isOverdue ? .red : (due.isToday ? HighContrastTint.todayText : .secondary))
                    .lineLimit(1)
            }

            if !entry.tags.isEmpty {
                HStack(spacing: 5) {
                    ForEach(entry.tags.prefix(3), id: \.self) { tag in
                        Text("#\(tag)")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(HashtagColor.color(for: tag))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(HashtagColor.solidColor(for: tag).opacity(0.13), in: Capsule())
                            .lineLimit(1)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, minHeight: 132, alignment: .topLeading)
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color(.separator).opacity(0.35), lineWidth: 0.5)
        )
    }
}
