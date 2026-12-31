import NotesPeer
import SpitiExtensionPoints
import SwiftUI
import SpitiCore

/// Immutable snapshot captured when opening Path Settings on a virtual plugin path
/// so pane switches can never redirect an open Settings sheet to a different path.
private struct PluginSettingsSheetItem: Identifiable {
    let id = UUID()
    let resolvedPath: String
    let resourceKind: String
    let available: Bool
    let displayTitle: String
    let capabilities: PathCapabilities
}

/// Single SwiftUI view boundary dispatching resolved virtual or unavailable plugin paths,
/// wrapped in the host Path Shell overflow menu (`...`) and unified `PathSettingsSheet`.
struct WorkspacePluginContentView: View {
    let logicalPath: String
    let store: WorkspaceStore
    let sync: WorkspaceSyncCoordinator
    @ObservedObject var pluginHost: SpitiExtensionHost
    let onOpenPluginSettings: (() -> Void)?
    var onOpenTreeSheet: (() -> Void)? = nil
    var onNavigate: ((WorkspaceDestination) -> Void)? = nil

    @Environment(\.isActiveWorkspacePane) private var isActiveWorkspacePane
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var settingsSheetItem: PluginSettingsSheetItem?

    private var resolvedState: (resolvedPath: String, resourceKind: String, available: Bool, displayTitle: String) {
        switch pluginHost.resolvePath(logicalPath) {
        case .plugin(_, _, _, let resolvedPath, let resourceKind):
            return (resolvedPath, resourceKind, true, WorkspacePath.displayName(for: resolvedPath))
        case .unavailablePlugin(_, _, let resolvedPath):
            return (resolvedPath, "", false, WorkspacePath.displayName(for: resolvedPath))
        default:
            return (logicalPath, "", false, WorkspacePath.displayName(for: logicalPath))
        }
    }

    var body: some View {
        let state = resolvedState
        let shellTarget = PathShellTarget.virtualPlugin(
            logicalPath: state.resolvedPath,
            resourceKind: state.resourceKind,
            available: state.available
        )
        let capabilities = PathActionPolicy.capabilities(for: shellTarget, in: store)
        let pluginActions = state.available
            ? pluginHost.pathOverflowActions(for: .virtual(state.resourceKind), logicalPath: state.resolvedPath)
            : []
        let focusNode = WorkspaceSidebarTree.node(forLogicalPath: state.resolvedPath, in: store.sidebarTree)
        let headerTitle = focusNode?.title ?? state.displayTitle

        contentBody
            #if !targetEnvironment(macCatalyst)
            .navigationBarTitleDisplayMode(horizontalSizeClass == .compact ? .inline : .automatic)
            #endif
            .compactPageHeader(
                title: headerTitle,
                icon: focusNode?.icon,
                iconImage: focusNode.flatMap { store.noteIconImage(forPath: $0.notePath, frontmatterIcon: $0.icon) },
                focusPath: focusNode?.notePath ?? state.resolvedPath,
                isActivePane: isActiveWorkspacePane,
                store: store,
                onNavigate: onNavigate
            )
            .toolbar {
                if isActiveWorkspacePane {
                    if let onOpenTreeSheet {
                        ToolbarItem(placement: .topBarLeading) {
                            WorkspaceSidebarDrawerButton(action: onOpenTreeSheet)
                        }
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        PathOverflowMenu(
                            target: shellTarget,
                            capabilities: capabilities,
                            pluginActions: pluginActions,
                            onOpenSettings: {
                                settingsSheetItem = PluginSettingsSheetItem(
                                    resolvedPath: state.resolvedPath,
                                    resourceKind: state.resourceKind,
                                    available: state.available,
                                    displayTitle: state.displayTitle,
                                    capabilities: capabilities
                                )
                            }
                        )
                    }
                }
            }
            .onChange(of: logicalPath) { _, _ in
                settingsSheetItem = nil
            }
            .sheet(item: $settingsSheetItem) { item in
                let settingsTarget = SettingsPathTarget(
                    scopePath: LayeredSettingsResolver.normalizePath(item.resolvedPath),
                    isDirectory: true,
                    displayTitle: item.displayTitle
                )
                let pluginSections = item.available
                    ? pluginHost.pathSettingsSections(for: .virtual(item.resourceKind), logicalPath: item.resolvedPath)
                        .map { PathSettingsSectionItem(pluginSection: $0) }
                    : []
                PathSettingsSheet(
                    store: store,
                    sync: sync,
                    target: settingsTarget,
                    notePath: item.resolvedPath,
                    noteTitle: item.displayTitle,
                    capabilities: item.capabilities,
                    contributedSections: pluginSections
                )
            }
    }

    @ViewBuilder
    private var contentBody: some View {
        switch pluginHost.resolvePath(logicalPath) {
        case .plugin(_, _, _, let resolvedPath, let resourceKind):
            if let view = pluginHost.makeResourceView(for: resourceKind, logicalPath: resolvedPath) {
                view
            } else {
                ContentUnavailableView(
                    "Unsupported Resource",
                    systemImage: "doc.questionmark",
                    description: Text("No view is registered for `\(resourceKind)` at `\(resolvedPath)`.")
                )
            }
        case .unavailablePlugin(let pluginID, _, let resolvedPath):
            UnavailablePluginView(
                pluginID: pluginID,
                logicalPath: resolvedPath
            )
        default:
            ContentUnavailableView(
                "Path Not Found",
                systemImage: "doc.questionmark",
                description: Text("`\(logicalPath)` is not available.")
            )
        }
    }
}
