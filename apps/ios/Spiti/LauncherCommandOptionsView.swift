import SpitiPluginKit
import SwiftUI

/// Lightweight Row 1 breadcrumb slot rendered inside `LauncherContextHeaderBar` while configuring command options.
struct LauncherCommandOptionsHeaderView: View {
    let session: LauncherCommandSession
    let displayTitle: String
    let canPipe: Bool
    let onTapBack: () -> Void
    let onBeginPipe: () -> Void

    init(
        session: LauncherCommandSession,
        displayTitle: String,
        canPipe: Bool = false,
        onTapBack: @escaping () -> Void,
        onBeginPipe: @escaping () -> Void = {}
    ) {
        self.session = session
        self.displayTitle = displayTitle
        self.canPipe = canPipe
        self.onTapBack = onTapBack
        self.onBeginPipe = onBeginPipe
    }

    var body: some View {
        HStack(spacing: 4) {
            Button(action: onTapBack) {
                Label(displayTitle, systemImage: session.systemImage)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("launcher-options-root-pill")

            if let label = session.mode.breadcrumbTitle {
                Image(systemName: "chevron.forward")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
                Text(label)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            } else if canPipe {
                Button(action: onBeginPipe) {
                    Text("+ |")
                        .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(
                            Capsule(style: .continuous)
                                .fill(Color(uiColor: .secondarySystemFill))
                        )
                }
                .buttonStyle(.plain)
                .help("Pipe output to next command (|)")
                .accessibilityLabel("Pipe to next command")
                .accessibilityIdentifier("launcher-composition-pipe-button")
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("launcher-options-header")
    }
}

/// Native `SwiftUI.List(selection:)`-backed command options and flat option-picker view rendered inside the Omnibar.
struct LauncherCommandOptionsListView: View {
    let session: LauncherCommandSession
    let rows: [LauncherOptionRow]
    let selectedRowID: String?
    let isLoadingCompletions: Bool
    let onSelectRow: (LauncherOptionRow) -> Void

    private var effectiveSelectedID: String? {
        if let selectedRowID, rows.contains(where: { $0.id == selectedRowID }) {
            return selectedRowID
        }
        return rows.first?.id
    }

    var body: some View {
        if session.isEditingSaveTitle {
            VStack(alignment: .leading, spacing: 6) {
                Label("Name this saved command and press ↩ to save, or ⇧Tab to go back.", systemImage: "star.circle")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 14)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .accessibilityIdentifier("launcher-options-save-title-prompt")
        } else if session.isEditingTextParameter, let param = session.activeParameter {
            VStack(alignment: .leading, spacing: 6) {
                Label("Type \(param.placeholder) and press ↩ to apply, or ⇧Tab to go back.", systemImage: "text.cursor")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 14)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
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
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        } else if rows.isEmpty {
            ContentUnavailableView(
                "No Matching Options",
                systemImage: "magnifyingglass",
                description: Text("Try a different filter term.")
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollViewReader { proxy in
                List(selection: Binding(
                    get: { effectiveSelectedID },
                    set: { nextID in
                        guard let nextID, let row = rows.first(where: { $0.id == nextID }) else { return }
                        onSelectRow(row)
                    }
                )) {
                    ForEach(rows) { row in
                        Button {
                            onSelectRow(row)
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: row.systemImage)
                                    .font(.system(size: 14, weight: .medium))
                                    .foregroundStyle(.secondary)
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
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .tag(row.id)
                        .accessibilityIdentifier("launcher-option-row-\(row.id)")
                        .id(row.id)
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .onChange(of: effectiveSelectedID) { _, next in
                    guard let next else { return }
                    proxy.scrollTo(next)
                }
            }
            .accessibilityIdentifier("launcher-options-list")
        }
    }
}
