import SwiftUI

extension KanbanColumnColor {
    var swiftUIColor: Color {
        switch self {
        case .blue: return .blue
        case .indigo: return .indigo
        case .purple: return .purple
        case .pink: return .pink
        case .red: return .red
        case .orange: return .orange
        case .yellow: return .yellow
        case .green: return .green
        case .teal: return .teal
        case .slate: return .secondary
        }
    }
}

/// Native list-row card representing a single Markdown note inside a Kanban column.
/// Uses a real `SwiftUI.Button` for row activation, `.contextMenu`, an explicit native `SwiftUI.Menu`
/// for accessible one-tap moves, and `.draggable` for Mac/iPad drag-and-drop.
struct KanbanCardView: View {
    let entry: WorkspaceEntrySummary
    let currentColumnID: String
    let moveTargets: [KanbanColumn]
    let isLocked: Bool
    let assigneeLabel: String?
    let onOpen: () -> Void
    let onMove: (KanbanColumn) -> Void

    private var availableTargets: [KanbanColumn] {
        moveTargets.filter { $0.id != currentColumnID && !$0.rules.isEmpty }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Button(action: onOpen) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        if let icon = entry.icon, !icon.isEmpty, !WorkspacePath.isSupportedImagePath(icon) {
                            Text(icon)
                                .font(.subheadline)
                                .accessibilityHidden(true)
                        }
                        Text(entry.displayTitle)
                            .font(.headline)
                            .foregroundStyle(.primary)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                        if isLocked {
                            Image(systemName: "lock.fill")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .accessibilityLabel("Locked")
                        }
                    }

                    if let snippet = entry.shortDescription ?? entry.preview, !snippet.isEmpty {
                        Text(snippet)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(3)
                            .multilineTextAlignment(.leading)
                    }

                    if entry.dueLabel() != nil || assigneeLabel != nil || !entry.tags.isEmpty {
                        metadataRow
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("kanban-card-\(entry.path)")

            if !availableTargets.isEmpty {
                Menu {
                    ForEach(availableTargets) { column in
                        Button {
                            onMove(column)
                        } label: {
                            Label(column.trimmedTitle, systemImage: "arrow.right.circle")
                        }
                    }
                } label: {
                    Image(systemName: "arrow.left.arrow.right.circle")
                        .font(.body)
                        .foregroundStyle(.secondary)
                        .frame(minWidth: 28, minHeight: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .foregroundStyle(.secondary)
                .tint(.secondary)
                .accessibilityLabel("Move \(entry.title)")
                .accessibilityIdentifier("kanban-card-move-\(entry.path)")
            }
        }
        .padding(.vertical, 4)
        .contextMenu {
            Button {
                onOpen()
            } label: {
                Label("Open Note", systemImage: "doc.text")
            }

            if !availableTargets.isEmpty {
                Menu {
                    ForEach(availableTargets) { column in
                        Button {
                            onMove(column)
                        } label: {
                            Label(column.trimmedTitle, systemImage: "arrow.right.circle")
                        }
                    }
                } label: {
                    Label("Move to…", systemImage: "arrow.left.arrow.right")
                }
            }
        }
        .draggable(entry.path)
    }

    @ViewBuilder
    private var metadataRow: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                if let due = entry.dueLabel() {
                    Label(due.text, systemImage: due.isOverdue ? "exclamationmark.circle.fill" : "calendar")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(due.isOverdue ? .red : (due.isToday ? HighContrastTint.todayText : .secondary))
                        .lineLimit(1)
                }

                if let assigneeLabel, !assigneeLabel.isEmpty {
                    Label(assigneeLabel, systemImage: "person.fill")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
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
    }
}
