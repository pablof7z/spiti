import SwiftUI
import UIKit

/// Shared title, icon, and menu-section primitives for the sidebar switcher and iPad `.toolbarTitleMenu`.
enum SidebarSwitcherLayoutPresentation {
    static func showsLayoutsSection(
        layouts: [WorkspaceLayoutDefinition],
        hasSelectHandler: Bool
    ) -> Bool {
        layouts.count > 1 && hasSelectHandler
    }

    static func headerTitle(
        groupTitle: String,
        layouts: [WorkspaceLayoutDefinition],
        activeLayoutID: WorkspaceLayoutID,
        hasSelectHandler: Bool = true
    ) -> String {
        if showsLayoutsSection(layouts: layouts, hasSelectHandler: hasSelectHandler),
           let activeLayout = layouts.first(where: { $0.id == activeLayoutID }),
           !activeLayout.id.isDefault {
            return activeLayout.name
        }
        return groupTitle
    }

    static func headerIcon(
        rootIcon: String?,
        layouts: [WorkspaceLayoutDefinition],
        activeLayoutID: WorkspaceLayoutID,
        hasSelectHandler: Bool = true
    ) -> String? {
        if showsLayoutsSection(layouts: layouts, hasSelectHandler: hasSelectHandler),
           let activeLayout = layouts.first(where: { $0.id == activeLayoutID }),
           !activeLayout.id.isDefault {
            return activeLayout.icon
        }
        return rootIcon
    }

    static func displayLabel(for layout: WorkspaceLayoutDefinition) -> String {
        if let icon = layout.icon, !icon.isEmpty {
            return "\(icon) \(layout.name)"
        }
        return layout.name
    }
}

struct SidebarLayoutsMenuSection: View {
    let layouts: [WorkspaceLayoutDefinition]
    let activeLayoutID: WorkspaceLayoutID
    let onSelectLayout: (WorkspaceLayoutID) -> Void
    let onEditLayout: ((WorkspaceLayoutDefinition) -> Void)?
    let onCreateLayout: (() -> Void)?

    private var activeLayout: WorkspaceLayoutDefinition? {
        layouts.first(where: { $0.id == activeLayoutID })
    }

    var body: some View {
        Section("Layouts") {
            ForEach(layouts) { layout in
                Button {
                    onSelectLayout(layout.id)
                } label: {
                    if layout.id == activeLayoutID {
                        Label(
                            SidebarSwitcherLayoutPresentation.displayLabel(for: layout),
                            systemImage: "checkmark"
                        )
                    } else {
                        Text(SidebarSwitcherLayoutPresentation.displayLabel(for: layout))
                    }
                }
            }

            if let activeLayout, !activeLayout.id.isDefault, let onEditLayout {
                Button {
                    onEditLayout(activeLayout)
                } label: {
                    Label("Edit \"\(activeLayout.name)\"…", systemImage: "slider.horizontal.3")
                }
            }

            if let onCreateLayout {
                Button {
                    onCreateLayout()
                } label: {
                    Label("New Layout…", systemImage: "plus")
                }
            }
        }
    }
}

/// Native `SwiftUI.Menu`-backed workspace group and layout switcher (`UIMenu` / `NSMenu`).
/// Displays zero layout chrome when only the implicit `Default` layout exists.
/// When 2+ layouts exist and a custom layout is active, renders that layout's icon and name
/// directly in the header label (e.g. `Mosaico ▾`).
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
    var layouts: [WorkspaceLayoutDefinition] = []
    var activeLayoutID: WorkspaceLayoutID = .default
    var onSelectLayout: ((WorkspaceLayoutID) -> Void)? = nil
    var onCreateLayout: (() -> Void)? = nil
    var onEditLayout: ((WorkspaceLayoutDefinition) -> Void)? = nil
    let onSwitchGroup: (JoinedGroupEntry) async throws -> Void
    let onOpenSettings: () -> Void
    var onOpenGroupInNewWindow: ((JoinedGroupEntry) -> Void)? = nil
    var onWillSwitchGroup: (() -> Void)? = nil

    @State private var isSwitching = false
    @State private var switchErrorMessage: String?

    private var showsLayoutsSection: Bool {
        SidebarSwitcherLayoutPresentation.showsLayoutsSection(
            layouts: layouts,
            hasSelectHandler: onSelectLayout != nil
        )
    }

    private var headerTitle: String {
        SidebarSwitcherLayoutPresentation.headerTitle(
            groupTitle: groupTitle,
            layouts: layouts,
            activeLayoutID: activeLayoutID,
            hasSelectHandler: onSelectLayout != nil
        )
    }

    private var headerIcon: String? {
        SidebarSwitcherLayoutPresentation.headerIcon(
            rootIcon: rootIcon,
            layouts: layouts,
            activeLayoutID: activeLayoutID,
            hasSelectHandler: onSelectLayout != nil
        )
    }

    var body: some View {
        HStack(spacing: 0) {
            Menu {
                if showsLayoutsSection, let onSelectLayout {
                    SidebarLayoutsMenuSection(
                        layouts: layouts,
                        activeLayoutID: activeLayoutID,
                        onSelectLayout: onSelectLayout,
                        onEditLayout: onEditLayout,
                        onCreateLayout: onCreateLayout
                    )
                }

                Section(showsLayoutsSection ? "Groups" : "") {
                    if !joinedGroups.isEmpty {
                        ForEach(joinedGroups) { entry in
                            let isActive = entry.location == activeGroupLocation
                            Button {
                                guard !isActive, !isSwitching else { return }
                                Task { await performSwitch(to: entry) }
                            } label: {
                                if isActive {
                                    Label(entry.name, systemImage: "checkmark")
                                } else if entry.isLocalOnly {
                                    Label(entry.name, systemImage: "folder")
                                } else {
                                    Text(entry.name)
                                }
                            }
                        }
                    } else {
                        Button {} label: {
                            Label(groupTitle, systemImage: "checkmark")
                        }
                        .disabled(true)
                    }

                    if let onOpenGroupInNewWindow, !joinedGroups.isEmpty {
                        Menu {
                            ForEach(joinedGroups) { entry in
                                Button {
                                    onOpenGroupInNewWindow(entry)
                                } label: {
                                    Label(entry.name, systemImage: "macwindow.badge.plus")
                                }
                            }
                        } label: {
                            Label("Open Group in New Window", systemImage: "macwindow.badge.plus")
                        }
                    }
                }

                Section {
                    Button(action: onOpenSettings) {
                        Label("Manage Groups…", systemImage: "gearshape")
                    }
                    .accessibilityIdentifier("group-switcher-manage-groups")
                }
            } label: {
                switcherLabel
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .disabled(isSwitching)
            .accessibilityLabel(headerTitle)
            .accessibilityValue(hasUnreadRoot ? "Unread changes" : "")
            .accessibilityHint(showsLayoutsSection ? "Shows layouts and groups" : "Shows your groups to switch workspaces")
            .accessibilityIdentifier(accessibilityID)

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
        switch style {
        case .compactDrawer:
            HStack(spacing: 6) {
                if let headerIcon, !headerIcon.isEmpty, WorkspacePath.attachmentKind(for: headerIcon) != .image {
                    Text(headerIcon)
                        .font(.title3)
                        .accessibilityHidden(true)
                }
                Text(headerTitle)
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
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

        case .macHeader:
            let activeEntry = joinedGroups.first(where: { $0.location == activeGroupLocation })
            HStack(spacing: 6) {
                if let headerIcon, !headerIcon.isEmpty, WorkspacePath.attachmentKind(for: headerIcon) != .image {
                    Text(headerIcon)
                        .font(.system(size: 16))
                        .accessibilityHidden(true)
                } else if activeEntry?.isLocalOnly == true && activeLayoutID.isDefault {
                    Image(systemName: "folder")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(Color(.secondaryLabel))
                        .accessibilityHidden(true)
                }
                Text(headerTitle)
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
