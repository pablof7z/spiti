import SwiftUI
import UIKit

enum ResolvedLayoutIcon: Equatable {
    case emoji(String)
    case image(UIImage)
}

/// Shared title, icon, and custom-layout helpers for the sidebar switcher and iPad `.toolbarTitleMenu`.
enum SidebarSwitcherLayoutPresentation {
    static func customLayouts(from layouts: [WorkspaceLayoutDefinition]) -> [WorkspaceLayoutDefinition] {
        layouts.filter { !$0.id.isDefault }
    }

    static func showsLayoutsSection(
        layouts: [WorkspaceLayoutDefinition],
        hasSelectHandler: Bool
    ) -> Bool {
        !customLayouts(from: layouts).isEmpty && hasSelectHandler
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

    static func resolvedIcon(
        explicitIcon: String?,
        rootPaths: [String],
        sidebarTree: [WorkspaceSidebarNode] = [],
        folderIconImage: ((String) -> UIImage?)? = nil,
        noteIconImage: ((String, String?) -> UIImage?)? = nil
    ) -> ResolvedLayoutIcon? {
        if let explicit = explicitIcon?.trimmingCharacters(in: .whitespacesAndNewlines),
           !explicit.isEmpty,
           WorkspacePath.attachmentKind(for: explicit) != .image {
            return .emoji(explicit)
        }
        let uniqueRoots = WorkspaceSidebarTree.deduplicatedRootScopes(from: rootPaths)
        guard uniqueRoots.count == 1,
              let rootNode = WorkspaceSidebarTree.node(forLogicalPath: uniqueRoots[0], in: sidebarTree) else {
            return nil
        }
        // Match WorkspaceStore.computeResolvedNoteIcon and WorkspaceSidebarOutlineController:
        // explicit frontmatter icon (image or emoji) takes precedence over companion folder icon.png.
        if let explicitImage = noteIconImage?(rootNode.notePath, rootNode.icon) {
            return .image(explicitImage)
        }
        if let inherited = rootNode.icon?.trimmingCharacters(in: .whitespacesAndNewlines),
           !inherited.isEmpty,
           WorkspacePath.attachmentKind(for: inherited) != .image {
            return .emoji(inherited)
        }
        if rootNode.icon == nil, rootNode.isDirectory,
           let folderImage = folderIconImage?(rootNode.childDirectory) {
            return .image(folderImage)
        }
        return nil
    }

    static func resolvedIcon(
        for layout: WorkspaceLayoutDefinition,
        sidebarTree: [WorkspaceSidebarNode] = [],
        folderIconImage: ((String) -> UIImage?)? = nil,
        noteIconImage: ((String, String?) -> UIImage?)? = nil
    ) -> ResolvedLayoutIcon? {
        resolvedIcon(
            explicitIcon: layout.icon,
            rootPaths: layout.rootPaths,
            sidebarTree: sidebarTree,
            folderIconImage: folderIconImage,
            noteIconImage: noteIconImage
        )
    }

    static func headerIcon(
        layouts: [WorkspaceLayoutDefinition],
        activeLayoutID: WorkspaceLayoutID,
        hasSelectHandler: Bool = true,
        sidebarTree: [WorkspaceSidebarNode] = []
    ) -> String? {
        guard case .emoji(let emoji) = resolvedHeaderIcon(
            layouts: layouts,
            activeLayoutID: activeLayoutID,
            hasSelectHandler: hasSelectHandler,
            sidebarTree: sidebarTree
        ) else {
            return nil
        }
        return emoji
    }

    static func resolvedHeaderIcon(
        layouts: [WorkspaceLayoutDefinition],
        activeLayoutID: WorkspaceLayoutID,
        hasSelectHandler: Bool = true,
        sidebarTree: [WorkspaceSidebarNode] = [],
        folderIconImage: ((String) -> UIImage?)? = nil,
        noteIconImage: ((String, String?) -> UIImage?)? = nil
    ) -> ResolvedLayoutIcon? {
        if showsLayoutsSection(layouts: layouts, hasSelectHandler: hasSelectHandler),
           let activeLayout = layouts.first(where: { $0.id == activeLayoutID }),
           !activeLayout.id.isDefault {
            return resolvedIcon(
                for: activeLayout,
                sidebarTree: sidebarTree,
                folderIconImage: folderIconImage,
                noteIconImage: noteIconImage
            )
        }
        return nil
    }

    static func displayLabel(
        for layout: WorkspaceLayoutDefinition,
        sidebarTree: [WorkspaceSidebarNode] = []
    ) -> String {
        if case .emoji(let icon) = resolvedIcon(for: layout, sidebarTree: sidebarTree) {
            return "\(icon) \(layout.name)"
        }
        return layout.name
    }
}

/// iPad `.toolbarTitleMenu` section showing only custom layouts (clicking the active group selects Default).
struct SidebarLayoutsMenuSection: View {
    let layouts: [WorkspaceLayoutDefinition]
    let activeLayoutID: WorkspaceLayoutID
    var sidebarTree: [WorkspaceSidebarNode] = []
    var folderIconImage: ((String) -> UIImage?)? = nil
    var noteIconImage: ((String, String?) -> UIImage?)? = nil
    let onSelectLayout: (WorkspaceLayoutID) -> Void

    var body: some View {
        let custom = SidebarSwitcherLayoutPresentation.customLayouts(from: layouts)
        if !custom.isEmpty {
            Section("Layouts") {
                ForEach(custom) { layout in
                    let resolved = SidebarSwitcherLayoutPresentation.resolvedIcon(
                        for: layout,
                        sidebarTree: sidebarTree,
                        folderIconImage: folderIconImage,
                        noteIconImage: noteIconImage
                    )
                    Button {
                        onSelectLayout(layout.id)
                    } label: {
                        if layout.id == activeLayoutID {
                            Label(
                                SidebarSwitcherLayoutPresentation.displayLabel(for: layout, sidebarTree: sidebarTree),
                                systemImage: "checkmark"
                            )
                        } else if case .image(let image) = resolved {
                            Label {
                                Text(layout.name)
                            } icon: {
                                Image(uiImage: image)
                            }
                        } else {
                            Text(SidebarSwitcherLayoutPresentation.displayLabel(for: layout, sidebarTree: sidebarTree))
                        }
                    }
                }
            }
        }
    }
}

struct SidebarGroupSwitcherView: View {
    enum Style {
        case compactDrawer
        case macHeader
    }

    let groupTitle: String
    let joinedGroups: [JoinedGroupEntry]
    let activeGroupLocation: WorkspaceLocation
    var style: Style = .compactDrawer
    let accessibilityID: String
    var layouts: [WorkspaceLayoutDefinition] = []
    var activeLayoutID: WorkspaceLayoutID = .default
    var sidebarTree: [WorkspaceSidebarNode] = []
    var folderIconImage: ((String) -> UIImage?)? = nil
    var noteIconImage: ((String, String?) -> UIImage?)? = nil
    var onSelectLayout: ((WorkspaceLayoutID) -> Void)? = nil
    let onSwitchGroup: (JoinedGroupEntry) async throws -> Void
    let onOpenSettings: () -> Void
    var onWillSwitchGroup: (() -> Void)? = nil
    var onOpenGroupInNewWindow: ((JoinedGroupEntry) -> Void)? = nil

    @State private var isDropdownPresented = false
    @State private var isTriggerHovered = false
    @State private var isSwitching = false
    @State private var switchErrorMessage: String?

    private var customLayouts: [WorkspaceLayoutDefinition] {
        SidebarSwitcherLayoutPresentation.customLayouts(from: layouts)
    }

    private var headerTitle: String {
        SidebarSwitcherLayoutPresentation.headerTitle(
            groupTitle: groupTitle,
            layouts: layouts,
            activeLayoutID: activeLayoutID,
            hasSelectHandler: onSelectLayout != nil
        )
    }

    private var resolvedHeaderIcon: ResolvedLayoutIcon? {
        SidebarSwitcherLayoutPresentation.resolvedHeaderIcon(
            layouts: layouts,
            activeLayoutID: activeLayoutID,
            hasSelectHandler: onSelectLayout != nil,
            sidebarTree: sidebarTree,
            folderIconImage: folderIconImage,
            noteIconImage: noteIconImage
        )
    }

    var body: some View {
        HStack(spacing: 0) {
            Button {
                isDropdownPresented.toggle()
            } label: {
                switcherLabel
            }
            .buttonStyle(.plain)
            .disabled(isSwitching)
            .onHover { hovering in
                isTriggerHovered = hovering
            }
            .background(
                WindowDropdownAnchor(
                    isPresented: $isDropdownPresented,
                    content: {
                        SidebarGroupSwitcherDropdownCard(
                            groupTitle: groupTitle,
                            joinedGroups: joinedGroups,
                            activeGroupLocation: activeGroupLocation,
                            customLayouts: onSelectLayout != nil ? customLayouts : [],
                            activeLayoutID: activeLayoutID,
                            sidebarTree: sidebarTree,
                            folderIconImage: folderIconImage,
                            noteIconImage: noteIconImage,
                            isCompactTouch: style == .compactDrawer,
                            isSwitching: isSwitching,
                            supportsOpenInNewWindow: onOpenGroupInNewWindow != nil,
                            onSelectGroup: { entry in
                                isDropdownPresented = false
                                #if targetEnvironment(macCatalyst)
                                let mods = MacKeyModifiers.consumeCurrent()
                                let disposition = WorkspaceNavigationPolicy.resolve(
                                    support: .windowOnly,
                                    surface: .sidebar,
                                    modifiers: mods,
                                    modifierMap: KeymapStore.shared.navigationModifiers
                                )
                                if disposition == .newWindow, let onOpenGroupInNewWindow {
                                    onOpenGroupInNewWindow(entry)
                                    return
                                }
                                #endif
                                if entry.location == activeGroupLocation {
                                    if !activeLayoutID.isDefault {
                                        onSelectLayout?(.default)
                                    }
                                    return
                                }
                                guard !isSwitching else { return }
                                Task { await performSwitch(to: entry) }
                            },
                            onSelectDefaultLayout: {
                                isDropdownPresented = false
                                if !activeLayoutID.isDefault {
                                    onSelectLayout?(.default)
                                }
                            },
                            onSelectLayout: { layoutID in
                                isDropdownPresented = false
                                onSelectLayout?(layoutID)
                            },
                            onOpenSettings: {
                                isDropdownPresented = false
                                onOpenSettings()
                            }
                        )
                    }
                )
            )
            .accessibilityLabel(headerTitle)
            .accessibilityHint("Shows your layouts and workspaces")
            .accessibilityIdentifier(accessibilityID)

            Spacer(minLength: 0)
        }
        .padding(.horizontal, style == .compactDrawer ? 8 : 0)
        .alert("Couldn’t switch workspaces", isPresented: Binding(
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
        let isHighlighted = isDropdownPresented || isTriggerHovered
        switch style {
        case .compactDrawer:
            HStack(spacing: 6) {
                if case .image(let image) = resolvedHeaderIcon {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: 20, height: 20)
                        .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                        .accessibilityHidden(true)
                } else if case .emoji(let emoji) = resolvedHeaderIcon {
                    Text(emoji)
                        .font(.title3)
                        .accessibilityHidden(true)
                }
                Text(headerTitle)
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(Color(.label))
                    .lineLimit(1)
                    .truncationMode(.tail)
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
            let activeEntry = joinedGroups.first(where: { $0.location == activeGroupLocation })
            HStack(spacing: 6) {
                if case .image(let image) = resolvedHeaderIcon {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: 17, height: 17)
                        .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                        .accessibilityHidden(true)
                } else if case .emoji(let emoji) = resolvedHeaderIcon {
                    Text(emoji)
                        .font(.system(size: 16))
                        .accessibilityHidden(true)
                } else if activeLayoutID.isDefault, activeEntry?.isLocalOnly == true {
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

private struct SidebarGroupSwitcherDropdownCard: View {
    let groupTitle: String
    let joinedGroups: [JoinedGroupEntry]
    let activeGroupLocation: WorkspaceLocation
    let customLayouts: [WorkspaceLayoutDefinition]
    let activeLayoutID: WorkspaceLayoutID
    let sidebarTree: [WorkspaceSidebarNode]
    let folderIconImage: ((String) -> UIImage?)?
    let noteIconImage: ((String, String?) -> UIImage?)?
    let isCompactTouch: Bool
    let isSwitching: Bool
    let supportsOpenInNewWindow: Bool
    let onSelectGroup: (JoinedGroupEntry) -> Void
    let onSelectDefaultLayout: () -> Void
    let onSelectLayout: (WorkspaceLayoutID) -> Void
    let onOpenSettings: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var typeSize
    @ObservedObject private var keymap = KeymapStore.shared
    @State private var hoveredRowID: String?
    @State private var isManageHovered = false

    private var activeLiveModifiers: NavigationModifiers {
        #if targetEnvironment(macCatalyst)
        MacKeyModifiers.state.liveModifiers
        #else
        []
        #endif
    }

    private var groupFeedforwardSuffix: String? {
        guard supportsOpenInNewWindow else { return nil }
        return WorkspaceNavigationPolicy.feedforwardSuffix(
            for: .windowOnly,
            surface: .sidebar,
            modifiers: activeLiveModifiers,
            modifierMap: keymap.navigationModifiers
        )
    }

    private static let cardFillColor = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(white: 0.145, alpha: 1)
            : .systemBackground
    })

    private func memberCountLabel(_ count: Int) -> String {
        count == 1 ? "1 member" : "\(count) members"
    }

    var body: some View {
        let width: CGFloat = typeSize.isAccessibilitySize ? 300 : 256
        let totalRowCount = max(joinedGroups.count, 1) + customLayouts.count

        VStack(alignment: .leading, spacing: 2) {
            if totalRowCount > 6 {
                ScrollView {
                    rowsContent
                }
                .frame(maxHeight: typeSize.isAccessibilitySize ? 400 : 320)
            } else {
                rowsContent
            }

            Divider()
                .padding(.horizontal, 8)
                .padding(.vertical, 4)

            Button(action: onOpenSettings) {
                HStack(spacing: 8) {
                    Image(systemName: "gearshape")
                        .font(.subheadline)
                        .foregroundStyle(isManageHovered ? Color(.label) : Color(.secondaryLabel))
                        .accessibilityHidden(true)
                    Text("Manage Workspaces…")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(isManageHovered ? Color(.label) : Color(.secondaryLabel))
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, isCompactTouch ? 10 : 8)
                .frame(maxWidth: .infinity, minHeight: isCompactTouch ? 44 : 34, alignment: .leading)
                .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            .buttonStyle(GroupSwitcherRowButtonStyle(isHovered: isManageHovered, cornerRadius: 10))
            .onHover { hovering in
                isManageHovered = hovering
            }
            .accessibilityIdentifier("group-switcher-manage-groups")
        }
        .padding(6)
        .frame(width: width)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Self.cardFillColor)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(
                    colorScheme == .dark
                        ? Color.white.opacity(0.10)
                        : Color.black.opacity(0.08),
                    lineWidth: 1
                )
        )
        .shadow(
            color: Color.black.opacity(colorScheme == .dark ? 0.38 : 0.12),
            radius: 16,
            x: 0,
            y: 6
        )
    }

    @ViewBuilder
    private var rowsContent: some View {
        VStack(alignment: .leading, spacing: 2) {
            if !joinedGroups.isEmpty {
                ForEach(joinedGroups) { entry in
                    groupRow(for: entry)
                    if entry.location == activeGroupLocation, !customLayouts.isEmpty {
                        ForEach(customLayouts) { layout in
                            layoutRow(for: layout)
                        }
                    }
                }
            } else {
                fallbackActiveGroupRow
                ForEach(customLayouts) { layout in
                    layoutRow(for: layout)
                }
            }
        }
    }

    private var fallbackActiveGroupRow: some View {
        let isChecked = activeLayoutID.isDefault
        let rowID = "__active_group__"
        let isHovered = hoveredRowID == rowID
        return Button(action: onSelectDefaultLayout) {
            HStack(alignment: .center, spacing: 10) {
                Text(groupTitle)
                    .font(.body.weight(.medium))
                    .foregroundStyle(Color(.label))
                    .lineLimit(1)
                Spacer(minLength: 8)
                if isChecked {
                    Image(systemName: "checkmark")
                        .font(.body.weight(.medium))
                        .foregroundStyle(Color(.label))
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        }
        .buttonStyle(GroupSwitcherRowButtonStyle(isHovered: isHovered, cornerRadius: 11))
        .onHover { hovering in
            if hovering {
                hoveredRowID = rowID
            } else if hoveredRowID == rowID {
                hoveredRowID = nil
            }
        }
    }

    private func groupRow(for entry: JoinedGroupEntry) -> some View {
        let isActiveGroup = entry.location == activeGroupLocation
        let isChecked = isActiveGroup && activeLayoutID.isDefault
        let isHovered = hoveredRowID == entry.id
        let subtitle: String? = entry.isLocalOnly
            ? "Local folder"
            : (entry.memberCount > 0 ? memberCountLabel(entry.memberCount) : nil)
        let accessibilityValue: String = {
            switch (isChecked, subtitle) {
            case (true, let sub?): return "Current workspace, \(sub)"
            case (true, nil): return "Current workspace"
            case (false, let sub?): return sub
            case (false, nil): return ""
            }
        }()

        return Button {
            onSelectGroup(entry)
        } label: {
            HStack(alignment: .center, spacing: 10) {
                if entry.isLocalOnly {
                    Image(systemName: "folder")
                        .font(.subheadline)
                        .foregroundStyle(Color(.secondaryLabel))
                        .frame(width: 20, alignment: .center)
                        .accessibilityHidden(true)
                }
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

                if let feedforward = groupFeedforwardSuffix {
                    Text(feedforward)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(
                            Capsule(style: .continuous)
                                .fill(Color(uiColor: .tertiarySystemFill))
                        )
                        .fixedSize()
                        .accessibilityIdentifier("group-switcher-row-feedforward-\(entry.location.storageIdentifier)")
                } else if isChecked {
                    Image(systemName: "checkmark")
                        .font(.body.weight(.medium))
                        .foregroundStyle(Color(.label))
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        }
        .buttonStyle(GroupSwitcherRowButtonStyle(isHovered: isHovered, cornerRadius: 11))
        .disabled(isSwitching)
        .accessibilityLabel(entry.name)
        .accessibilityValue(accessibilityValue)
        .accessibilityAddTraits(isChecked ? .isSelected : [])
        .accessibilityIdentifier("group-switcher-row-\(entry.location.storageIdentifier)")
        .onHover { hovering in
            if hovering {
                hoveredRowID = entry.id
            } else if hoveredRowID == entry.id {
                hoveredRowID = nil
            }
        }
    }

    private func layoutRow(for layout: WorkspaceLayoutDefinition) -> some View {
        let isSelected = layout.id == activeLayoutID
        let rowID = "layout:\(layout.id.rawValue)"
        let isHovered = hoveredRowID == rowID

        let resolvedIcon = SidebarSwitcherLayoutPresentation.resolvedIcon(
            for: layout,
            sidebarTree: sidebarTree,
            folderIconImage: folderIconImage,
            noteIconImage: noteIconImage
        )

        return Button {
            onSelectLayout(layout.id)
        } label: {
            HStack(alignment: .center, spacing: 10) {
                if case .image(let image) = resolvedIcon {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: 16, height: 16)
                        .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                        .frame(width: 20, alignment: .center)
                        .accessibilityHidden(true)
                } else if case .emoji(let icon) = resolvedIcon {
                    Text(icon)
                        .font(.subheadline)
                        .frame(width: 20, alignment: .center)
                        .accessibilityHidden(true)
                } else {
                    Image(systemName: "square.grid.2x2")
                        .font(.subheadline)
                        .foregroundStyle(Color(.secondaryLabel))
                        .frame(width: 20, alignment: .center)
                        .accessibilityHidden(true)
                }

                Text(layout.name)
                    .font(.body.weight(isSelected ? .medium : .regular))
                    .foregroundStyle(Color(.label))
                    .lineLimit(typeSize.isAccessibilitySize ? 2 : 1)
                    .truncationMode(.tail)

                Spacer(minLength: 8)

                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.body.weight(.medium))
                        .foregroundStyle(Color(.label))
                        .accessibilityHidden(true)
                }
            }
            .padding(.leading, 24)
            .padding(.trailing, 12)
            .padding(.vertical, isCompactTouch ? 10 : 8)
            .frame(maxWidth: .infinity, minHeight: isCompactTouch ? 44 : 36, alignment: .leading)
            .contentShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        }
        .buttonStyle(GroupSwitcherRowButtonStyle(isHovered: isHovered, cornerRadius: 11))
        .accessibilityLabel(layout.name)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("layout-switcher-row-\(layout.id.rawValue)")
        .onHover { hovering in
            if hovering {
                hoveredRowID = rowID
            } else if hoveredRowID == rowID {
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
            .animation(.easeOut(duration: 0.08), value: isHighlighted)
    }
}

// MARK: - Window-level floating dropdown presenter

private struct WindowDropdownAnchor<Content: View>: UIViewRepresentable {
    @Binding var isPresented: Bool
    @ViewBuilder let content: () -> Content

    func makeCoordinator() -> Coordinator {
        Coordinator(isPresented: $isPresented)
    }

    func makeUIView(context: Context) -> UIView {
        let view = UIView(frame: .zero)
        view.backgroundColor = .clear
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        context.coordinator.isPresented = $isPresented
        if isPresented {
            context.coordinator.presentOrUpdate(content: content(), relativeTo: uiView)
        } else {
            context.coordinator.dismiss()
        }
    }

    static func dismantleUIView(_ uiView: UIView, coordinator: Coordinator) {
        coordinator.dismissImmediate()
    }

    @MainActor
    final class Coordinator {
        var isPresented: Binding<Bool>
        private weak var overlayView: DropdownOverlayContainerView?
        private var hostingController: UIHostingController<Content>?

        init(isPresented: Binding<Bool>) {
            self.isPresented = isPresented
        }

        func presentOrUpdate(content: Content, relativeTo anchorView: UIView) {
            guard let window = anchorView.window else { return }

            if let overlay = overlayView, let hosting = hostingController {
                hosting.rootView = content
                overlay.frame = window.bounds
                position(hostingController: hosting, relativeTo: anchorView, in: window)
                return
            }

            let overlay = DropdownOverlayContainerView(frame: window.bounds)
            overlay.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            overlay.onDismiss = { [weak self] in
                guard let self else { return }
                if self.isPresented.wrappedValue {
                    self.isPresented.wrappedValue = false
                }
            }

            let hosting = UIHostingController(rootView: content)
            hosting.view.backgroundColor = .clear
            hosting.safeAreaRegions = []

            overlay.addSubview(hosting.view)
            overlay.cardView = hosting.view
            window.addSubview(overlay)

            position(hostingController: hosting, relativeTo: anchorView, in: window)

            self.overlayView = overlay
            self.hostingController = hosting

            if UIAccessibility.isReduceMotionEnabled {
                hosting.view.alpha = 1
                hosting.view.transform = .identity
            } else {
                hosting.view.alpha = 0
                hosting.view.transform = CGAffineTransform(translationX: 0, y: -4).scaledBy(x: 0.98, y: 0.98)
                UIView.animate(withDuration: 0.10, delay: 0, options: [.curveEaseOut, .allowUserInteraction]) {
                    hosting.view.alpha = 1
                    hosting.view.transform = .identity
                }
            }

            overlay.becomeFirstResponder()
            UIAccessibility.post(notification: .layoutChanged, argument: hosting.view)
        }

        func dismiss() {
            guard let overlay = overlayView, let card = hostingController?.view else { return }
            self.overlayView = nil
            self.hostingController = nil

            if UIAccessibility.isReduceMotionEnabled {
                overlay.removeFromSuperview()
            } else {
                UIView.animate(withDuration: 0.08, delay: 0, options: [.curveEaseIn]) {
                    card.alpha = 0
                    card.transform = CGAffineTransform(translationX: 0, y: -3).scaledBy(x: 0.98, y: 0.98)
                } completion: { _ in
                    overlay.removeFromSuperview()
                }
            }
        }

        func dismissImmediate() {
            overlayView?.removeFromSuperview()
            overlayView = nil
            hostingController = nil
        }

        private func position(
            hostingController: UIHostingController<Content>,
            relativeTo anchorView: UIView,
            in window: UIWindow
        ) {
            let anchorFrame = anchorView.convert(anchorView.bounds, to: window)
            let fitting = hostingController.sizeThatFits(
                in: CGSize(width: window.bounds.width - 16, height: window.bounds.height - 32)
            )
            let margin: CGFloat = 8
            let gap: CGFloat = 6
            let x = max(margin, min(anchorFrame.minX, window.bounds.width - fitting.width - margin))
            let belowY = anchorFrame.maxY + gap
            let maxY = window.bounds.height - fitting.height - margin
            let y = belowY <= maxY ? belowY : max(margin, anchorFrame.minY - fitting.height - gap)
            hostingController.view.frame = CGRect(x: x, y: y, width: fitting.width, height: fitting.height)
        }
    }
}

private final class DropdownOverlayContainerView: UIView, UIGestureRecognizerDelegate {
    weak var cardView: UIView?
    var onDismiss: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        let tap = UITapGestureRecognizer(target: self, action: #selector(handleBackdropTap(_:)))
        tap.cancelsTouchesInView = false
        tap.delegate = self
        addGestureRecognizer(tap)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var canBecomeFirstResponder: Bool { true }

    override var keyCommands: [UIKeyCommand]? {
        [
            UIKeyCommand(
                input: UIKeyCommand.inputEscape,
                modifierFlags: [],
                action: #selector(handleEscapeKey)
            )
        ]
    }

    @objc private func handleEscapeKey() {
        onDismiss?()
    }

    @objc private func handleBackdropTap(_ recognizer: UITapGestureRecognizer) {
        let point = recognizer.location(in: self)
        if let cardView, cardView.frame.contains(point) {
            return
        }
        onDismiss?()
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if let cardView, cardView.frame.contains(touch.location(in: self)) {
            return false
        }
        return true
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        if let cardView, cardView.frame.contains(point) {
            return super.hitTest(point, with: event)
        }
        return self
    }
}
