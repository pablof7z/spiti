import NotesPeer
import SpitiPluginKit
import SwiftUI

/// Single SwiftUI view boundary dispatching resolved virtual or unavailable plugin paths.
/// Page Settings for the path opens from the sidebar.
struct WorkspacePluginContentView: View {
    let logicalPath: String
    @ObservedObject var store: WorkspaceStore
    @ObservedObject var sync: WorkspaceSyncCoordinator
    @ObservedObject var pluginHost: SpitiPluginHost
    let onOpenPluginSettings: (() -> Void)?
    var onOpenTreeSheet: (() -> Void)? = nil
    var onNavigate: ((WorkspaceDestination) -> Void)? = nil

    @Environment(\.isActiveWorkspacePane) private var isActiveWorkspacePane
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    private var resolvedState: (resolvedPath: String, resourceKind: String, available: Bool, displayTitle: String) {
        switch pluginHost.resolvePath(logicalPath) {
        case .plugin(_, _, _, let resolvedPath, let resourceKind):
            return (resolvedPath, resourceKind, true, WorkspacePath.displayName(for: resolvedPath))
        case .unavailablePlugin(_, _, let resolvedPath, _):
            return (resolvedPath, "", false, WorkspacePath.displayName(for: resolvedPath))
        default:
            return (logicalPath, "", false, WorkspacePath.displayName(for: logicalPath))
        }
    }

    var body: some View {
        let state = resolvedState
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

                }
            }
    }

    @ViewBuilder
    private var contentBody: some View {
        switch pluginHost.resolvePath(logicalPath) {
        case .plugin(_, _, _, let resolvedPath, let resourceKind):
            if let view = pluginHost.makeResourceView(for: resourceKind, logicalPath: resolvedPath) {
                view
            } else {
                PluginPlainTextFallbackView(logicalPath: resolvedPath, context: pluginHost)
            }
        case .unavailablePlugin(let pluginID, _, let resolvedPath, let reason):
            UnavailablePluginView(
                pluginID: pluginID,
                logicalPath: resolvedPath,
                reason: reason,
                onOpenPluginSettings: onOpenPluginSettings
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
