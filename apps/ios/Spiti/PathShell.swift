import SpitiPluginKit
import SwiftUI

/// Capability flags for universal path-level actions owned by the host Path Shell.
/// All path chrome (overflow menu, Path Settings modal, destructive confirmations) gates
/// visibility and authorization strictly through these capabilities rather than branching on view type.
struct PathCapabilities: OptionSet, Hashable, Sendable {
    let rawValue: Int

    static let inspectProperties = PathCapabilities(rawValue: 1 << 0)
    static let pin               = PathCapabilities(rawValue: 1 << 1)
    static let archive           = PathCapabilities(rawValue: 1 << 2)
    static let hide              = PathCapabilities(rawValue: 1 << 3)
    static let delete            = PathCapabilities(rawValue: 1 << 4)
    static let settings          = PathCapabilities(rawValue: 1 << 5)

    static let none: PathCapabilities = []
}

/// Resolved target identity for any path hosted in the detail shell.
enum PathShellTarget: Equatable, Sendable {
    case root(path: String)
    case note(path: String, hasSavedDocument: Bool)
    case view(path: String, hasSavedDocument: Bool)
    case virtualPlugin(logicalPath: String, resourceKind: String, available: Bool)
    case draft

    var actionPath: String? {
        switch self {
        case .root(let path), .note(let path, _), .view(let path, _):
            return path
        case .virtualPlugin(let logicalPath, _, _):
            return logicalPath
        case .draft:
            return nil
        }
    }

    var hasSavedDocument: Bool {
        switch self {
        case .root:
            return true
        case .note(_, let hasSaved), .view(_, let hasSaved):
            return hasSaved
        case .virtualPlugin, .draft:
            return false
        }
    }

    var isVirtualPlugin: Bool {
        if case .virtualPlugin = self { return true }
        return false
    }
}

/// Single authoritative capability resolver and pre-write authorization gate for path actions.
@MainActor
enum PathActionPolicy {
    static func capabilities(for target: PathShellTarget, in store: WorkspaceStore) -> PathCapabilities {
        switch target {
        case .root:
            return [.inspectProperties, .pin, .settings]

        case .note(let path, let hasSavedDocument), .view(let path, let hasSavedDocument):
            var caps: PathCapabilities = [.inspectProperties, .pin, .settings]
            let scopePath = LayeredSettingsResolver.scopePath(forNotePath: path, in: store.pathCatalog)
            if LayeredSettingsResolver.normalizePath(scopePath) != "/" {
                caps.insert(.hide)
            }
            if hasSavedDocument {
                if store.canArchive(path: path) || store.archivedAncestorPath(for: path) != nil {
                    caps.insert(.archive)
                }
                if !WorkspacePath.isRoot(path) {
                    caps.insert(.delete)
                }
            }
            return caps

        case .virtualPlugin(let logicalPath, _, _):
            var caps: PathCapabilities = [.settings]
            if LayeredSettingsResolver.normalizePath(logicalPath) != "/" {
                caps.insert(.hide)
            }
            return caps

        case .draft:
            return [.inspectProperties]
        }
    }

    /// Re-verifies that a captured target still authorizes `required` before executing a mutation.
    /// Prevents pane-switch redirection or stale confirmations from mutating an unauthorized target.
    static func authorize(
        _ required: PathCapabilities,
        for target: PathShellTarget,
        in store: WorkspaceStore
    ) -> Bool {
        capabilities(for: target, in: store).contains(required)
    }

    /// Resolves a `PathShellTarget` for an arbitrary workspace or virtual path.
    static func target(for path: String, in store: WorkspaceStore) -> PathShellTarget {
        if store.pluginHost.isKnownVirtualOrUnavailablePath(path) {
            switch store.pluginHost.resolvePath(path) {
            case .plugin(_, _, _, let resolvedPath, let resourceKind):
                return .virtualPlugin(logicalPath: resolvedPath, resourceKind: resourceKind, available: true)
            case .unavailablePlugin(_, _, let resolvedPath, _):
                return .virtualPlugin(logicalPath: resolvedPath, resourceKind: "", available: false)
            default:
                return .virtualPlugin(logicalPath: path, resourceKind: "", available: false)
            }
        }
        if WorkspacePath.isRoot(path) {
            return .root(path: path)
        }
        let hasSaved = store.exists(path)
        if store.isViewNote(path) {
            return .view(path: path, hasSavedDocument: hasSaved)
        }
        return .note(path: path, hasSavedDocument: hasSaved)
    }
}

/// Extensible descriptor for any section inside the unified Path Property Sheet (`PathSettingsSheet`).
struct PathSettingsSectionItem: Identifiable {
    let id: String
    let title: String
    let systemImage: String
    let iconColor: Color
    let badgeText: String?
    let accessibilityIdentifier: String
    let content: (Binding<NavigationPath>) -> AnyView

    init<Content: View>(
        id: String,
        title: String,
        systemImage: String,
        iconColor: Color = .secondary,
        badgeText: String? = nil,
        accessibilityIdentifier: String,
        @ViewBuilder content: @escaping (Binding<NavigationPath>) -> Content
    ) {
        self.id = id
        self.title = title
        self.systemImage = systemImage
        self.iconColor = iconColor
        self.badgeText = badgeText
        self.accessibilityIdentifier = accessibilityIdentifier
        self.content = { navPath in AnyView(content(navPath)) }
    }

    init<Content: View>(
        id: String,
        title: String,
        systemImage: String,
        iconColor: Color = .secondary,
        badgeText: String? = nil,
        accessibilityIdentifier: String,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.init(
            id: id,
            title: title,
            systemImage: systemImage,
            iconColor: iconColor,
            badgeText: badgeText,
            accessibilityIdentifier: accessibilityIdentifier,
            content: { _ in content() }
        )
    }

    init(pluginSection: PluginPathSettingsSection) {
        self.id = "plugin:\(pluginSection.id)"
        self.title = pluginSection.title
        self.systemImage = pluginSection.systemImage
        self.iconColor = .teal
        self.badgeText = pluginSection.badgeText
        self.accessibilityIdentifier = "path-settings-plugin-\(pluginSection.id)-row"
        self.content = { _ in pluginSection.content }
    }
}

/// Single host-owned overflow menu (`...`) shared by Notes, Views, and Plugin paths.
/// Fixed menu groups:
/// 1. Renderer / plugin transient contributions (e.g. Show Filter Bar, Contact Edit, plugin actions)
/// 2. Host path actions gated by `PathCapabilities` (Properties, Pin/Unpin, Archive/Unarchive, Settings)
/// 3. Destructive actions gated by `PathCapabilities` (Delete)
struct PathOverflowMenu<ViewContributions: View>: View {
    let target: PathShellTarget
    let capabilities: PathCapabilities
    let isPinned: Bool
    let isDirectlyArchived: Bool
    let archivedAncestorPath: String?
    let usesInspectorSidebar: Bool
    let isPropertiesPresented: Bool
    let hasViewContributions: Bool
    let pluginActions: [PluginPathOverflowAction]
    let onToggleProperties: (() -> Void)?
    let onTogglePinned: ((String, Bool) -> Void)?
    let onSetArchived: ((String, Bool) -> Void)?
    let onOpenArchivedParent: ((String) -> Void)?
    let onOpenSettings: (() -> Void)?
    let onRequestDelete: ((String) -> Void)?
    @ViewBuilder let viewContributions: () -> ViewContributions

    init(
        target: PathShellTarget,
        capabilities: PathCapabilities,
        isPinned: Bool = false,
        isDirectlyArchived: Bool = false,
        archivedAncestorPath: String? = nil,
        usesInspectorSidebar: Bool = false,
        isPropertiesPresented: Bool = false,
        hasViewContributions: Bool = false,
        pluginActions: [PluginPathOverflowAction] = [],
        onToggleProperties: (() -> Void)? = nil,
        onTogglePinned: ((String, Bool) -> Void)? = nil,
        onSetArchived: ((String, Bool) -> Void)? = nil,
        onOpenArchivedParent: ((String) -> Void)? = nil,
        onOpenSettings: (() -> Void)? = nil,
        onRequestDelete: ((String) -> Void)? = nil,
        @ViewBuilder viewContributions: @escaping () -> ViewContributions = { EmptyView() }
    ) {
        self.target = target
        self.capabilities = capabilities
        self.isPinned = isPinned
        self.isDirectlyArchived = isDirectlyArchived
        self.archivedAncestorPath = archivedAncestorPath
        self.usesInspectorSidebar = usesInspectorSidebar
        self.isPropertiesPresented = isPropertiesPresented
        self.hasViewContributions = hasViewContributions
        self.pluginActions = pluginActions
        self.onToggleProperties = onToggleProperties
        self.onTogglePinned = onTogglePinned
        self.onSetArchived = onSetArchived
        self.onOpenArchivedParent = onOpenArchivedParent
        self.onOpenSettings = onOpenSettings
        self.onRequestDelete = onRequestDelete
        self.viewContributions = viewContributions
    }

    private var hasLeadingGroup: Bool {
        hasViewContributions || !pluginActions.isEmpty
    }

    var body: some View {
        Menu {
            #if DEBUG && targetEnvironment(simulator)
            let _ = IdleRenderReview.record("note-actions")
            #endif

            if hasLeadingGroup {
                viewContributions()
                ForEach(pluginActions) { action in
                    Button {
                        action.perform()
                    } label: {
                        if action.isSelected {
                            Label(action.title, systemImage: "checkmark")
                        } else {
                            Label(action.title, systemImage: action.systemImage)
                        }
                    }
                    .accessibilityIdentifier("plugin-overflow-action-\(action.id)")
                }
                Divider()
            }

            if capabilities.contains(.inspectProperties), let onToggleProperties {
                Button(action: onToggleProperties) {
                    Label(
                        usesInspectorSidebar
                            ? (isPropertiesPresented ? "Hide Properties" : "Show Properties")
                            : "Properties",
                        systemImage: usesInspectorSidebar ? "sidebar.right" : "info.circle"
                    )
                }
                .accessibilityIdentifier("note-properties-toggle")
            }

            if capabilities.contains(.pin), let path = target.actionPath, let onTogglePinned {
                let pinned = isPinned
                Button {
                    onTogglePinned(path, !pinned)
                } label: {
                    Label(pinned ? "Unpin" : "Pin", systemImage: pinned ? "pin.slash" : "pin")
                }
                .accessibilityIdentifier("note-pin-action")
            }

            if capabilities.contains(.archive), let path = target.actionPath {
                archiveMenuItem(for: path)
            }

            if capabilities.contains(.settings), let onOpenSettings {
                Button(action: onOpenSettings) {
                    Label("Settings", systemImage: "gearshape")
                }
                .accessibilityIdentifier("note-settings-action")
            }

            if capabilities.contains(.delete), let path = target.actionPath, let onRequestDelete {
                Divider()
                Button(role: .destructive) {
                    onRequestDelete(path)
                } label: {
                    Label("Delete", systemImage: "trash")
                }
                .accessibilityIdentifier("note-delete-action")
            }
        } label: {
            Label("Path Actions", systemImage: "ellipsis")
        }
        .accessibilityIdentifier("note-actions")
    }

    @ViewBuilder
    private func archiveMenuItem(for path: String) -> some View {
        let action = NoteArchiveMenuAction.resolve(
            path: path,
            hasSavedDocument: target.hasSavedDocument,
            isDirectlyArchived: isDirectlyArchived,
            archivedAncestorPath: archivedAncestorPath
        )
        switch action {
        case .none:
            EmptyView()
        case .archive:
            if let onSetArchived {
                Button {
                    onSetArchived(path, true)
                } label: {
                    Label("Archive", systemImage: "archivebox")
                }
                .accessibilityIdentifier("note-archive-action")
            }
        case .unarchive:
            if let onSetArchived {
                Button {
                    onSetArchived(path, false)
                } label: {
                    Label("Unarchive", systemImage: "tray.and.arrow.up")
                }
                .accessibilityIdentifier("note-unarchive-action")
            }
        case .openArchivedParent(let ancestor):
            if let onOpenArchivedParent {
                Button {
                    onOpenArchivedParent(ancestor)
                } label: {
                    Label("Open Archived Parent", systemImage: "arrow.up.forward.square")
                }
                .accessibilityIdentifier("note-open-archived-parent-action")
            }
        }
    }
}
