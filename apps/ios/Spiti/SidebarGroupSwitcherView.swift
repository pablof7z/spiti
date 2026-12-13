import SwiftUI

struct SidebarGroupSwitcherView: View {
    enum Style {
        case compactDrawer
        case sidebar
    }

    let groupTitle: String
    let rootIcon: String?
    let joinedGroups: [JoinedGroupEntry]
    let activeGroupLocation: WorkspaceLocation
    let hasUnreadRoot: Bool
    let style: Style
    let accessibilityID: String
    let onSwitchGroup: (JoinedGroupEntry) async throws -> Void
    let onOpenSettings: () -> Void
    var onWillSwitchGroup: (() -> Void)? = nil

    @State private var isSwitching = false
    @State private var switchErrorMessage: String?
    @State private var isHovering = false

    private var selectedGroupBinding: Binding<WorkspaceLocation?> {
        Binding(
            get: { activeGroupLocation },
            set: { newLocation in
                guard let newLocation,
                      newLocation != activeGroupLocation,
                      !isSwitching,
                      let entry = joinedGroups.first(where: { $0.location == newLocation }) else {
                    return
                }
                Task { await performSwitch(to: entry) }
            }
        )
    }

    var body: some View {
        Menu {
            if !joinedGroups.isEmpty {
                Picker("Groups", selection: selectedGroupBinding) {
                    ForEach(joinedGroups) { entry in
                        Text(entry.name)
                            .tag(Optional(entry.location))
                    }
                }
            } else {
                Text(groupTitle)
            }

            Divider()

            Button(action: onOpenSettings) {
                Label("Manage Groups…", systemImage: "gearshape")
            }
        } label: {
            switcherLabel
        }
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .disabled(isSwitching)
        .accessibilityLabel(groupTitle)
        .accessibilityValue(hasUnreadRoot ? "Unread changes" : "")
        .accessibilityHint("Shows your groups to switch workspaces")
        .accessibilityIdentifier(accessibilityID)
        .alert("Couldn’t switch groups", isPresented: Binding(
            get: { switchErrorMessage != nil },
            set: { if !$0 { switchErrorMessage = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(switchErrorMessage ?? "")
        }
    }

    @ViewBuilder
    private var switcherLabel: some View {
        let content = HStack(spacing: style == .compactDrawer ? 10 : 8) {
            if let rootIcon, !rootIcon.isEmpty, !WorkspacePath.isSupportedImagePath(rootIcon) {
                Text(rootIcon)
                    .font(style == .compactDrawer ? .title3 : .body)
                    .accessibilityHidden(true)
            }
            Text(groupTitle)
                .font(style == .compactDrawer ? .title3.weight(.bold) : .headline.weight(.semibold))
                .foregroundStyle(Color(.label))
                .lineLimit(1)
                .truncationMode(.tail)
            if hasUnreadRoot {
                Circle()
                    .fill(Color.spitiAccent)
                    .frame(width: 7, height: 7)
                    .accessibilityHidden(true)
            }
            Spacer(minLength: 6)
            Image(systemName: "chevron.up.chevron.down")
                .font(.caption.weight(.semibold))
                .foregroundStyle(Color(.secondaryLabel))
                .accessibilityHidden(true)
        }

        switch style {
        case .compactDrawer:
            content
                .padding(.horizontal, 18)
                .padding(.top, 12)
                .padding(.bottom, 10)
                .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
                .contentShape(Rectangle())
        case .sidebar:
            content
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(isHovering ? Color(.tertiarySystemFill) : .clear)
                )
                .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .padding(.horizontal, 8)
                .padding(.top, 6)
                .padding(.bottom, 2)
                .onHover { hovering in
                    isHovering = hovering
                }
        }
    }

    @MainActor
    private func performSwitch(to entry: JoinedGroupEntry) async {
        isSwitching = true
        onWillSwitchGroup?()
        defer { isSwitching = false }
        do {
            try await onSwitchGroup(entry)
        } catch {
            switchErrorMessage = error.localizedDescription
        }
    }
}
