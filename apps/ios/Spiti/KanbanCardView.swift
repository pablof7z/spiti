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
/// Uses a real `SwiftUI.Button` for row activation, `.contextMenu` for moves,
/// and `.draggable` for Mac/iPad drag-and-drop.
struct KanbanCardView: View {
    static let maxCollapsedChildCount = 5

    let entry: WorkspaceEntrySummary
    let currentColumnID: String
    let moveTargets: [KanbanColumn]
    let isLocked: Bool
    let assigneeLabel: String?
    let onOpen: () -> Void
    let onMove: (KanbanColumn) -> Void
    #if targetEnvironment(macCatalyst)
    @Environment(\.workspaceOpenInNewWindow) private var openInNewWindow
    #endif

    private var availableTargets: [KanbanColumn] {
        moveTargets.filter { $0.id != currentColumnID && !$0.rules.isEmpty }
    }

    var body: some View {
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
        .padding(.vertical, 4)
        .contextMenu {
            Button {
                onOpen()
            } label: {
                Label("Open Note", systemImage: "doc.text")
            }

            #if targetEnvironment(macCatalyst)
            if let openInNewWindow {
                Button {
                    let target: WorkspaceSidebarSelection =
                        entry.path.caseInsensitiveCompare(WorkspacePath.rootReadme) == .orderedSame
                        ? .home
                        : .note(path: entry.path)
                    openInNewWindow(target, nil)
                } label: {
                    Label("Open in New Window", systemImage: "macwindow.badge.plus")
                }
            }
            #endif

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

/// Native `SwiftUI.List` cell for an attached direct child note under a grouped Kanban parent card.
/// Provides native `UICollectionViewListCell` press highlight, native separators, child-scoped context menu,
/// and parent-card drag payload so dragging anywhere on the grouped card moves the parent.
struct KanbanChildRowView: View {
    let child: KanbanChildCardItem
    let parentPath: String
    let isCompactIndented: Bool
    let onOpen: () -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    #if targetEnvironment(macCatalyst)
    @Environment(\.workspaceOpenInNewWindow) private var openInNewWindow
    #endif

    var body: some View {
        Button(action: onOpen) {
            Group {
                if dynamicTypeSize.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: 4) {
                        titleContent
                        if let value = child.propertyValue, !value.isEmpty {
                            propertyBadge(value)
                        }
                    }
                } else {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        titleContent
                        Spacer(minLength: 6)
                        if let value = child.propertyValue, !value.isEmpty {
                            propertyBadge(value)
                                .layoutPriority(1)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                    }
                }
            }
            .padding(.leading, isCompactIndented ? 12 : 0)
            .padding(.vertical, 2)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button(action: onOpen) {
                Label("Open Note", systemImage: "doc.text")
            }
            #if targetEnvironment(macCatalyst)
            if let openInNewWindow {
                Button {
                    let target: WorkspaceSidebarSelection =
                        child.entry.path.caseInsensitiveCompare(WorkspacePath.rootReadme) == .orderedSame
                        ? .home
                        : .note(path: child.entry.path)
                    openInNewWindow(target, nil)
                } label: {
                    Label("Open in New Window", systemImage: "macwindow.badge.plus")
                }
            }
            #endif
        }
        .draggable(parentPath)
        .accessibilityIdentifier("kanban-child-row-\(child.entry.path)")
    }

    private var titleContent: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            if let icon = child.entry.icon,
               !icon.isEmpty,
               !WorkspacePath.isSupportedImagePath(icon) {
                Text(icon)
                    .font(.caption)
                    .accessibilityHidden(true)
            }
            Text(child.entry.displayTitle)
                .font(.subheadline)
                .foregroundStyle(.primary)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                .multilineTextAlignment(.leading)
        }
    }

    private func propertyBadge(_ value: String) -> some View {
        Text(value)
            .font(.caption2.weight(.medium))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Color(.tertiarySystemFill), in: Capsule())
            .lineLimit(1)
    }
}
