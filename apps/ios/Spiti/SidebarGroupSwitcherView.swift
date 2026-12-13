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
    var onWillSwitchGroup: (() -> Void)? = nil

    @State private var isSwitching = false
    @State private var switchErrorMessage: String?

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
    }

    @ViewBuilder
    private var switcherLabel: some View {
        switch style {
        case .compactDrawer:
            HStack(spacing: 8) {
                if let rootIcon, !rootIcon.isEmpty, !WorkspacePath.isSupportedImagePath(rootIcon) {
                    Text(rootIcon)
                        .font(.headline)
                        .accessibilityHidden(true)
                }
                Text(groupTitle)
                    .font(.headline.weight(.semibold))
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
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .glassEffect(.regular.interactive(), in: .capsule)
            .contentShape(Capsule())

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
                        .frame(width: 6, height: 6)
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
