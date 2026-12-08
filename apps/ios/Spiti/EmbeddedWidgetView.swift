import SwiftUI

struct EmbeddedWidgetCardView: View {
    let block: EmbeddedWidgetBlock
    let entries: [WorkspaceEntrySummary]
    let onSelectEntry: (String) -> Void
    let onEditSource: () -> Void

    @Environment(\.dynamicTypeSize) private var typeSize

    private var scopeLabel: String? {
        guard let raw = block.config.pathPattern?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else { return nil }
        return TodoPathPatternFilter(raw)?.chipLabel ?? raw
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            headerView

            Divider()
                .opacity(0.6)
                .accessibilityHidden(true)

            if entries.isEmpty {
                Text(block.kind.emptyMessage)
                    .font(.subheadline)
                    .foregroundStyle(HighContrastTint.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                    .accessibilityIdentifier("widget-\(block.kind.rawValue)-empty")
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                        Button {
                            onSelectEntry(entry.path)
                        } label: {
                            WorkspaceEntryRow(
                                entry: entry,
                                showRelativeDate: block.kind == .recent,
                                showsDueBadge: true
                            )
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("widget-\(block.kind.rawValue)-\(entry.path)")

                        if index < entries.count - 1 {
                            Divider()
                                .padding(.leading, 14)
                                .opacity(0.55)
                                .accessibilityHidden(true)
                        }
                    }
                }
                .padding(.vertical, 2)
            }

            if block.config.hasInvalidPattern {
                Divider()
                    .opacity(0.5)
                    .accessibilityHidden(true)
                Label("Invalid path regex — using prefix match.", systemImage: "info.circle")
                    .font(.caption)
                    .foregroundStyle(HighContrastTint.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
            }
        }
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color(.secondarySystemBackground))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Color(.separator).opacity(0.45), lineWidth: 0.5)
        )
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("embedded-widget-\(block.kind.rawValue)")
    }

    private var headerView: some View {
        HStack(alignment: .center, spacing: 8) {
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 2) {
                    headerTitleLabel
                    if let scope = scopeLabel {
                        Text(scope)
                            .font(.caption)
                            .foregroundStyle(HighContrastTint.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            } else {
                headerTitleLabel
                if let scope = scopeLabel {
                    Text(scope)
                        .font(.caption)
                        .foregroundStyle(HighContrastTint.secondaryText)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }

            Spacer(minLength: 8)

            Button(action: onEditSource) {
                Image(systemName: "pencil")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(HighContrastTint.secondaryText)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Edit \(block.kind.title) widget")
            .accessibilityHint("Shows the Markdown block so you can edit or remove it")
            .accessibilityIdentifier("widget-edit-\(block.kind.rawValue)")
        }
        .padding(.leading, 14)
        .padding(.trailing, 4)
        .frame(minHeight: 44)
    }

    private var headerTitleLabel: some View {
        HStack(spacing: 6) {
            Image(systemName: block.kind.systemImage)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Color.spitiAccent)
                .accessibilityHidden(true)

            Text(block.kind.title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
