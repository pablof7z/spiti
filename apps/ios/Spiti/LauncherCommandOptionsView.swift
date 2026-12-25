import SpitiPluginKit
import SwiftUI

/// Breadcrumb prefix shown inside the omnibar search header while configuring command options.
struct LauncherCommandOptionsHeaderView: View {
    let session: LauncherCommandOptionsSession
    let onTapBack: () -> Void

    var body: some View {
        HStack(spacing: 4) {
            Button(action: onTapBack) {
                HStack(spacing: 4) {
                    Image(systemName: session.systemImage)
                        .font(.system(size: 11, weight: .semibold))
                    Text(session.title)
                        .font(.system(size: 12.5, weight: .semibold))
                        .lineLimit(1)
                }
                .foregroundStyle(.primary)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Color(uiColor: .secondarySystemFill))
                )
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("launcher-options-root-pill")

            ForEach(Array(session.tierStack.dropFirst().enumerated()), id: \.offset) { _, tier in
                if let label = tier.breadcrumbTitle {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.tertiary)
                    Text(label)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(Color(uiColor: .tertiarySystemFill))
                        )
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("launcher-options-header")
    }
}

/// Transient-style command options and nested option-picker list rendered inside the omnibar.
struct LauncherCommandOptionsListView: View {
    let session: LauncherCommandOptionsSession
    let rows: [LauncherOptionRow]
    let selectedRowID: String?
    let isLoadingCompletions: Bool
    let onSelectRow: (LauncherOptionRow) -> Void

    var body: some View {
        if session.isEditingTextParameter, let param = session.activeParameter {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Image(systemName: "text.cursor")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(.secondary)
                    Text("Type \(param.placeholder) and press ↩ to apply, or ← to go back.")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityIdentifier("launcher-options-text-prompt")
        } else if isLoadingCompletions && rows.isEmpty {
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text("Loading options…")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 18)
            .frame(maxWidth: .infinity, alignment: .leading)
        } else if rows.isEmpty {
            Text("No matching options")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 16)
                .padding(.vertical, 18)
                .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(rows) { row in
                            optionRowButton(row, isSelected: row.id == (selectedRowID ?? rows.first?.id))
                                .id(row.id)
                        }
                    }
                    .padding(.vertical, 6)
                    .padding(.horizontal, 8)
                }
                .onChange(of: selectedRowID) { _, next in
                    guard let next else { return }
                    proxy.scrollTo(next)
                }
            }
            .accessibilityIdentifier("launcher-options-list")
        }
    }

    private func optionRowButton(_ row: LauncherOptionRow, isSelected: Bool) -> some View {
        Button {
            onSelectRow(row)
        } label: {
            HStack(spacing: 10) {
                Image(systemName: row.systemImage)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(isSelected ? Color.spitiAccent : .secondary)
                    .frame(width: 22)

                VStack(alignment: .leading, spacing: 2) {
                    Text(row.title)
                        .font(.system(size: 14, weight: row.kind == .execute ? .semibold : .medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    if let subtitle = row.subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 8)

                if row.isSelectedValue {
                    Image(systemName: "checkmark")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Color.spitiAccent)
                }

                if let badge = row.valueBadge, !badge.isEmpty {
                    Text(badge)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .fill(Color(uiColor: .secondarySystemFill))
                        )
                }

                if row.hasChildren {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.tertiary)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isSelected ? Color.spitiAccent.opacity(0.14) : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("launcher-option-row-\(row.id)")
    }
}
