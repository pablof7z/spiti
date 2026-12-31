import SwiftUI
import SpitiCore

/// Native `ContentUnavailableView` shown when a synced virtual path belongs to a plugin
/// that is not compiled into this device's build.
struct UnavailablePluginView: View {
    let pluginID: String
    let logicalPath: String

    var body: some View {
        ContentUnavailableView {
            Label("Plugin Unavailable on This Device", systemImage: "puzzlepiece.extension")
        } description: {
            Text("`\(logicalPath)` requires the `\(pluginID)` plugin, which is not compiled into this device’s build.")
        }
        .navigationTitle(pluginID.capitalized)
    }
}
