import SwiftUI

struct SidebarGroupSwitcherView: View {
    enum Style {
        case compactDrawer
        case macHeader
    }

    let groupTitle: String
    let rootIcon: String?
    let joinedGroups: [JoinedGroupEntry]
    let activeGroupLocation: WorkspaceLocation
    let hasUnreadRoot: Bool
    var style: Style = .compactDrawer
    let accessibilityID: String
    let onSwitchGroup: (JoinedGroupEntry) async throws -> Void
    let onOpenSettings: () -> Void
    var onOpenGroupInNewWindow: ((JoinedGroupEntry) -> Void)? = nil
    var onWillSwitchGroup: (() -> Void)? = nil

    @State private var isSwitching = false
    @State private var switchErrorMessage: String?

    var body: some View {
        menuControl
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

    private var menuControl: some View {
        Menu {
            if !joinedGroups.isEmpty {
                ForEach(joinedGroups) { entry in
                    Button {
                        guard entry.location != activeGroupLocation, !isSwitching else { return }
                        Task { await performSwitch(to: entry) }
                    } label: {
                        if entry.location == activeGroupLocation {
                            Label(entry.name, systemImage: "checkmark")
                        } else {
                            Text(entry.name)
                        }
                    }
                }
            } else {
                Text(groupTitle)
            }

            if let onOpenGroupInNewWindow, !joinedGroups.isEmpty {
                Divider()
                Menu {
                    ForEach(joinedGroups) { entry in
                        Button(entry.name) {
                            onOpenGroupInNewWindow(entry)
                        }
                    }
                } label: {
                    Label("Open in New Window", systemImage: "macwindow.badge.plus")
                }
            }

            Divider()

            Button(action: onOpenSettings) {
                Label("Manage Groups…", systemImage: "gearshape")
            }
        } label: {
            switcherLabel
        }
    }

    @ViewBuilder
    private var switcherLabel: some View {
        switch style {
        case .compactDrawer:
            HStack(spacing: 6) {
                if let rootIcon, !rootIcon.isEmpty, !WorkspacePath.isSupportedImagePath(rootIcon) {
                    Text(rootIcon)
                        .font(.title3)
                        .accessibilityHidden(true)
                }
                Text(groupTitle)
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(Color(.label))
                    .lineLimit(1)
                    .truncationMode(.tail)
                if hasUnreadRoot {
                    Circle()
                        .fill(Color.spitiAccent)
                        .frame(width: 9, height: 9)
                        .accessibilityHidden(true)
                }
                Image(systemName: "chevron.down")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color(.secondaryLabel))
                    .accessibilityHidden(true)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())

        case .macHeader:
            HStack(spacing: 6) {
                if let rootIcon, !rootIcon.isEmpty, !WorkspacePath.isSupportedImagePath(rootIcon) {
                    Text(rootIcon)
                        .font(.system(size: 16))
                        .accessibilityHidden(true)
                }
                Text(groupTitle)
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(Color(.label))
                    .lineLimit(1)
                    .truncationMode(.tail)
                if hasUnreadRoot {
                    Circle()
                        .fill(Color.spitiAccent)
                        .frame(width: 8, height: 8)
                        .accessibilityHidden(true)
                }
                Image(systemName: "chevron.down")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color(.secondaryLabel))
                    .accessibilityHidden(true)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .hoverEffect(.highlight)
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
