import SpitiPluginKit
import SwiftUI

#if targetEnvironment(macCatalyst)
struct MacWorkspaceDetailObserver<Content: View>: View {
    @ObservedObject var controller: WorkspaceLayoutController
    let content: (WorkspaceLayoutController) -> Content

    var body: some View {
        content(controller)
    }
}

struct EquatableToolbarContent: Equatable {
    let identity: String
    let view: AnyView

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.identity == rhs.identity
    }
}
#endif

extension EnvironmentValues {
    @Entry var workspaceWindowSceneID: String? = nil

    /// Whether this view belongs to the currently active workspace pane.
    /// Defaults to `true` for single-pane layouts and modal sheets; inactive
    /// split panes set this to `false` so only the active pane populates the
    /// shared window toolbar.
    @Entry var isActiveWorkspacePane: Bool = true
    @Entry var workspacePaneID: UUID? = nil
}

@MainActor
final class WorkspaceSplitToolbarActionsBox {
    var onShowSettings: () -> Void = {}
    var onGoBack: () -> Void = {}
    var onGoForward: () -> Void = {}
    var onToggleSidebar: () -> Void = {}
}

#if targetEnvironment(macCatalyst)
struct MacSidebarToolbarModifier: ViewModifier {
    let groupTitle: String
    let actions: WorkspaceSplitToolbarActionsBox

    func body(content: Content) -> some View {
        content.toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button(action: { actions.onShowSettings() }) {
                    Label("Settings", systemImage: "gearshape")
                }
                .buttonStyle(.plain)
                .help("Settings (⌘,)")
                .accessibilityLabel("Settings, \(groupTitle)")
                .accessibilityIdentifier("sidebar-settings-button")

                Button(action: { actions.onToggleSidebar() }) {
                    Label("Toggle Sidebar", systemImage: "sidebar.left")
                }
                .buttonStyle(.plain)
                .help("Toggle Sidebar")
                .accessibilityLabel("Toggle Sidebar")
                .accessibilityIdentifier("mac-toggle-sidebar-button")
            }
            .sharedBackgroundVisibility(.hidden)
        }
    }
}
#endif

struct SidebarSettingsToolbarModifier: ViewModifier {
    let actions: WorkspaceSplitToolbarActionsBox

    func body(content: Content) -> some View {
        content.toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button(action: { actions.onShowSettings() }) {
                    Label("Settings", systemImage: "gearshape")
                }
                .accessibilityIdentifier("sidebar-settings-button")
            }
        }
    }
}

#if targetEnvironment(macCatalyst)
/// Back and forward as one Safari-style capsule with a vertical divider.
/// Both directions stay visible; the one that cannot move is disabled.
struct MacHistoryNavigationButtons: View {
    let canGoBack: Bool
    let canGoForward: Bool
    let onBack: () -> Void
    let onForward: () -> Void
    var backIdentifier: String? = nil
    var forwardIdentifier: String? = nil
    var appliesGlassCapsule: Bool = true

    var body: some View {
        let content = HStack(spacing: 0) {
            Self.directionButton(
                systemImage: "chevron.backward",
                label: "Back",
                isEnabled: canGoBack,
                identifier: backIdentifier,
                action: onBack
            )
            Rectangle()
                .fill(Color(uiColor: .separator))
                .frame(width: 1, height: 14)
                .accessibilityHidden(true)
            Self.directionButton(
                systemImage: "chevron.forward",
                label: "Forward",
                isEnabled: canGoForward,
                identifier: forwardIdentifier,
                action: onForward
            )
        }
        .buttonStyle(.plain)

        if appliesGlassCapsule {
            content
                .padding(.horizontal, 2)
                .glassEffect(.regular, in: .capsule)
        } else {
            content
        }
    }

    @ViewBuilder
    static func directionButton(
        systemImage: String,
        label: String,
        isEnabled: Bool,
        identifier: String?,
        action: @escaping () -> Void
    ) -> some View {
        let button = Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(isEnabled ? Color.primary : Color.secondary.opacity(0.45))
                .frame(width: 28, height: 24)
                .contentShape(Rectangle())
        }
        .disabled(!isEnabled)
        .accessibilityLabel(label)
        .help(label)
        if let identifier {
            button.accessibilityIdentifier(identifier)
        } else {
            button
        }
    }
}

struct MacDetailLeadingToolbarModifier: ViewModifier {
    var showsSidebarToggle: Bool = false
    let canGoBack: Bool
    let canGoForward: Bool
    let showsLeadingSpacer: Bool
    let leadingToolbar: EquatableToolbarContent?
    let actions: WorkspaceSplitToolbarActionsBox?
    var pluginHost: SpitiPluginHost? = nil

    func body(content: Content) -> some View {
        content
            .toolbar {
                if showsSidebarToggle, let actions {
                    ToolbarItem(placement: .topBarLeading) {
                        Button(action: { actions.onToggleSidebar() }) {
                            Label("Toggle Sidebar", systemImage: "sidebar.left")
                        }
                        .buttonStyle(.plain)
                        .help("Toggle Sidebar")
                        .accessibilityLabel("Toggle Sidebar")
                        .accessibilityIdentifier("mac-toggle-sidebar-button")
                    }
                    .sharedBackgroundVisibility(.hidden)
                }
                if let actions, canGoBack || canGoForward {
                    ToolbarItem(placement: .topBarLeading) {
                        MacHistoryNavigationButtons(
                            canGoBack: canGoBack,
                            canGoForward: canGoForward,
                            onBack: { actions.onGoBack() },
                            onForward: { actions.onGoForward() },
                            backIdentifier: "mac-history-back",
                            forwardIdentifier: "mac-history-forward",
                            appliesGlassCapsule: false
                        )
                    }
                }
                if let leadingToolbar {
                    if showsLeadingSpacer {
                        ToolbarSpacer(.fixed, placement: .topBarLeading)
                    }
                    ToolbarItem(placement: .topBarLeading) { leadingToolbar.view }
                        .sharedBackgroundVisibility(.hidden)
                }
            }
            .modifier(MacPluginWindowToolbarModifier(pluginHost: pluginHost))
    }
}

/// Isolated leaf view subscribing to `SpitiPluginHost.sidebarAccessoriesSubject` (non-`@Published`)
/// so high-frequency updates (such as audio playback progress) never re-render `WorkspaceSplitView`
/// or note editors.
struct SidebarAccessoriesHostView: View {
    let pluginHost: SpitiPluginHost
    let onHeightChange: (CGFloat) -> Void

    @Environment(\.pluginNavigation) private var pluginNavigation
    @State private var accessories: [HostSidebarAccessory] = []

    var body: some View {
        Group {
            if !accessories.isEmpty {
                VStack(spacing: 6) {
                    ForEach(accessories) { item in
                        SidebarAccessoryCardView(
                            accessory: item.accessory,
                            onPrimaryTap: {
                                if let target = item.accessory.primaryTarget {
                                    pluginNavigation.openPluginTarget(target, disposition: nil, revealIfOpen: true)
                                }
                            }
                        )
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { onHeightChange($0) }
            } else {
                Color.clear
                    .frame(height: 0)
                    .onAppear { onHeightChange(0) }
            }
        }
        .onReceive(pluginHost.sidebarAccessoriesSubject) { next in
            accessories = next
            if next.isEmpty {
                onHeightChange(0)
            }
        }
        .task(id: ObjectIdentifier(pluginHost)) {
            pluginHost.acquireSidebarAccessoryObserver()
            defer { pluginHost.releaseSidebarAccessoryObserver() }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(3600))
            }
        }
    }
}

struct SidebarAccessoryCardView: View {
    let accessory: PluginSidebarAccessory
    let onPrimaryTap: () -> Void
    @Environment(\.pluginNavigation) private var pluginNavigation

    var body: some View {
        let primaryButton = Button(action: onPrimaryTap) {
            HStack(spacing: 8) {
                accessoryIcon
                VStack(alignment: .leading, spacing: 1) {
                    Text(accessory.title)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    if let subtitle = accessory.subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 4)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(accessory.primaryTarget == nil)

        VStack(spacing: 0) {
            HStack(spacing: 8) {
                if let target = accessory.primaryTarget {
                    primaryButton
                        .navigationHoverTarget(
                            NavigationHoverTarget.pluginTarget(
                                id: "sidebar-accessory-\(accessory.id)",
                                title: accessory.title,
                                capabilities: target.capabilities,
                                surface: .sidebar,
                                visibility: .modifiersOnly
                            )
                        )
                        .contextMenu {
                            OpenDispositionContextMenuButtons(
                                dispositions: [.splitRight, .splitDown, .newTab, .newWindow],
                                surface: .sidebar,
                                capabilities: target.capabilities
                            ) { disposition in
                                pluginNavigation.openPluginTarget(
                                    target,
                                    disposition: disposition,
                                    revealIfOpen: false
                                )
                            }
                        }
                } else {
                    primaryButton
                }

                ForEach(Array(accessory.actions.prefix(2))) { action in
                    Button(action: action.perform) {
                        Image(systemName: action.systemImage)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.primary)
                            .frame(width: 24, height: 24)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(action.accessibilityLabel)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)

            if let progress = accessory.progress {
                GeometryReader { geo in
                    let clamped = min(max(progress, 0), 1)
                    ZStack(alignment: .leading) {
                        Rectangle()
                            .fill(Color.primary.opacity(0.08))
                        Rectangle()
                            .fill(Color.primary.opacity(0.4))
                            .frame(width: geo.size.width * clamped)
                    }
                }
                .frame(height: 2)
            }
        }
        .background(Color(uiColor: .secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
        )
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("sidebar-accessory-\(accessory.id)")
    }

    @ViewBuilder
    private var accessoryIcon: some View {
        switch accessory.icon {
        case .image(_, let image):
            Image(uiImage: image)
                .resizable()
                .scaledToFit()
                .frame(width: 26, height: 26)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        case .text(let emoji):
            Text(emoji)
                .font(.system(size: 16))
                .frame(width: 26, height: 26)
        case .systemSymbol(let name):
            Image(systemName: name)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 26, height: 26)
        }
    }
}
#endif
