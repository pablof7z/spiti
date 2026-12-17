import NotesPeer
import SpitiPluginKit
import SwiftUI

/// Single SwiftUI view boundary dispatching resolved virtual or unavailable plugin paths.
struct WorkspacePluginContentView: View {
    let logicalPath: String
    @ObservedObject var pluginHost: SpitiPluginHost
    let onOpenPluginSettings: (() -> Void)?

    var body: some View {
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
