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

    @State private var isPopoverPresented = false
    @State private var isTriggerHovered = false
    @State private var isSwitching = false
    @State private var switchErrorMessage: String?

    var body: some View {
        HStack(spacing: 0) {
            Button {
                isPopoverPresented.toggle()
            } label: {
                switcherLabel
            }
            .buttonStyle(.plain)
            .disabled(isSwitching)
            .onHover { hovering in
                isTriggerHovered = hovering
            }
            .accessibilityLabel(groupTitle)
            .accessibilityValue(hasUnreadRoot ? "Unread changes" : "")
            .accessibilityHint("Shows your groups to switch workspaces")
            .accessibilityIdentifier(accessibilityID)
            .popover(
                isPresented: $isPopoverPresented,
                attachmentAnchor: .rect(.bounds),
                arrowEdge: .top
            ) {
                SidebarGroupSwitcherPopover(
                    groupTitle: groupTitle,
                    joinedGroups: joinedGroups,
                    activeGroupLocation: activeGroupLocation,
                    isCompactTouch: style == .compactDrawer,
                    isSwitching: isSwitching,
                    onSelectGroup: { entry in
                        isPopoverPresented = false
                        guard entry.location != activeGroupLocation, !isSwitching else { return }
                        Task { await performSwitch(to: entry) }
                    },
                    onOpenGroupInNewWindow: onOpenGroupInNewWindow.map { handler in
                        { entry in
                            isPopoverPresented = false
                            handler(entry)
                        }
                    },
                    onOpenSettings: {
                        isPopoverPresented = false
                        onOpenSettings()
                    }
                )
                .presentationCompactAdaptation(.popover)
            }

            Spacer(minLength: 0)
        }
        .padding(.horizontal, style == .compactDrawer ? 8 : 0)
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
        let isHighlighted = isPopoverPresented || isTriggerHovered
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
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(minHeight: 44, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(isHighlighted ? Color(.tertiarySystemFill) : Color.clear)
            )
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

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
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Color(.secondaryLabel))
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(isHighlighted ? Color(.tertiarySystemFill) : Color.clear)
            )
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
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

private struct SidebarGroupSwitcherPopover: View {
    let groupTitle: String
    let joinedGroups: [JoinedGroupEntry]
    let activeGroupLocation: WorkspaceLocation
    let isCompactTouch: Bool
    let isSwitching: Bool
    let onSelectGroup: (JoinedGroupEntry) -> Void
    let onOpenGroupInNewWindow: ((JoinedGroupEntry) -> Void)?
    let onOpenSettings: () -> Void

    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var hoveredRowID: String?
    @State private var isManageHovered = false

    private func memberCountLabel(_ count: Int) -> String {
        count == 1 ? "1 member" : "\(count) members"
    }

    var body: some View {
        let minWidth: CGFloat = typeSize.isAccessibilitySize ? 280 : 248
        let idealWidth: CGFloat = typeSize.isAccessibilitySize ? 310 : 268
        let maxWidth: CGFloat = typeSize.isAccessibilitySize ? 360 : 320

        VStack(alignment: .leading, spacing: 4) {
            if joinedGroups.count > 6 {
                ScrollView {
                    groupRows
                }
                .frame(maxHeight: typeSize.isAccessibilitySize ? 400 : 320)
            } else {
                groupRows
            }

            Divider()
                .padding(.horizontal, 8)
                .padding(.vertical, 2)

            Button(action: onOpenSettings) {
                HStack(spacing: 8) {
                    Image(systemName: "gearshape")
                        .font(.subheadline)
                        .foregroundStyle(isManageHovered ? Color(.label) : Color(.secondaryLabel))
                        .accessibilityHidden(true)
                    Text("Manage Groups…")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(isManageHovered ? Color(.label) : Color(.secondaryLabel))
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, isCompactTouch ? 10 : 8)
                .frame(maxWidth: .infinity, minHeight: isCompactTouch ? 44 : 36, alignment: .leading)
                .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            .buttonStyle(GroupSwitcherRowButtonStyle(isHovered: isManageHovered, cornerRadius: 10))
            .onHover { hovering in
                isManageHovered = hovering
            }
            .accessibilityIdentifier("group-switcher-manage-groups")
        }
        .padding(8)
        .frame(minWidth: minWidth, idealWidth: idealWidth, maxWidth: maxWidth)
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    private var groupRows: some View {
        VStack(alignment: .leading, spacing: 2) {
            if !joinedGroups.isEmpty {
                ForEach(joinedGroups) { entry in
                    groupRow(for: entry)
                }
            } else {
                HStack(alignment: .center, spacing: 10) {
                    Text(groupTitle)
                        .font(.body.weight(.medium))
                        .foregroundStyle(Color(.label))
                        .lineLimit(1)
                    Spacer(minLength: 8)
                    Image(systemName: "checkmark")
                        .font(.body.weight(.medium))
                        .foregroundStyle(Color(.label))
                        .accessibilityHidden(true)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            }
        }
    }

    private func groupRow(for entry: JoinedGroupEntry) -> some View {
        let isActive = entry.location == activeGroupLocation
        let isHovered = hoveredRowID == entry.id
        let subtitle: String? = entry.memberCount > 0 ? memberCountLabel(entry.memberCount) : nil
        let accessibilityValue: String = {
            switch (isActive, subtitle) {
            case (true, let sub?): return "Current group, \(sub)"
            case (true, nil): return "Current group"
            case (false, let sub?): return sub
            case (false, nil): return ""
            }
        }()

        return HStack(spacing: 4) {
            Button {
                onSelectGroup(entry)
            } label: {
                HStack(alignment: .center, spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(entry.name)
                            .font(.body.weight(.medium))
                            .foregroundStyle(Color(.label))
                            .multilineTextAlignment(.leading)
                            .lineLimit(typeSize.isAccessibilitySize ? 2 : 1)
                            .truncationMode(.tail)

                        if let subtitle {
                            Text(subtitle)
                                .font(.subheadline)
                                .foregroundStyle(Color(.secondaryLabel))
                                .lineLimit(1)
                        }
                    }

                    Spacer(minLength: 8)

                    if isActive {
                        Image(systemName: "checkmark")
                            .font(.body.weight(.medium))
                            .foregroundStyle(Color(.label))
                            .accessibilityHidden(true)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            .buttonStyle(GroupSwitcherRowButtonStyle(isHovered: isHovered, cornerRadius: 12))
            .disabled(isSwitching)
            .accessibilityLabel(entry.name)
            .accessibilityValue(accessibilityValue)
            .accessibilityAddTraits(isActive ? .isSelected : [])
            .accessibilityIdentifier("group-switcher-row-\(entry.location.storageIdentifier)")
            .contextMenu {
                if let onOpenGroupInNewWindow {
                    Button {
                        onOpenGroupInNewWindow(entry)
                    } label: {
                        Label("Open in New Window", systemImage: "macwindow.badge.plus")
                    }
                }
            }
        }
        .overlay(alignment: .trailing) {
            if let onOpenGroupInNewWindow, isHovered {
                Button {
                    onOpenGroupInNewWindow(entry)
                } label: {
                    Image(systemName: "macwindow.badge.plus")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Color(.secondaryLabel))
                        .frame(width: 28, height: 28)
                        .background(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(Color(.tertiarySystemFill))
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.trailing, isActive ? 36 : 10)
                .help("Open in New Window")
                .accessibilityLabel("Open \(entry.name) in New Window")
            }
        }
        .onHover { hovering in
            if hovering {
                hoveredRowID = entry.id
            } else if hoveredRowID == entry.id {
                hoveredRowID = nil
            }
        }
    }
}

private struct GroupSwitcherRowButtonStyle: ButtonStyle {
    let isHovered: Bool
    let cornerRadius: CGFloat

    func makeBody(configuration: Configuration) -> some View {
        let isHighlighted = configuration.isPressed || isHovered
        configuration.label
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(isHighlighted ? Color(.secondarySystemFill) : Color.clear)
            )
            .animation(.easeOut(duration: 0.12), value: isHighlighted)
    }
}
