import NotesPeer
import SwiftUI

/// Native `ContentUnavailableView` shown when a synced virtual path belongs to a plugin
/// that is either disabled in this group or not compiled on this device.
struct UnavailablePluginView: View {
    let pluginID: String
    let logicalPath: String
    let reason: FfiUnavailableReason
    let onOpenPluginSettings: (() -> Void)?

    var body: some View {
        ContentUnavailableView {
            Label(titleText, systemImage: "puzzlepiece.extension")
        } description: {
            Text(descriptionText)
        } actions: {
            if reason == .disabledInGroup, let onOpenPluginSettings {
                Button("Open Plugin Settings", action: onOpenPluginSettings)
                    .buttonStyle(.borderedProminent)
                    .tint(Color.spitiAccent)
            }
        }
        .navigationTitle(pluginID.capitalized)
    }

    private var titleText: String {
        switch reason {
        case .notCompiled:
            return "Plugin Unavailable on This Device"
        case .disabledInGroup:
            return "Plugin Disabled in This Group"
        }
    }

    private var descriptionText: String {
        switch reason {
        case .notCompiled:
            return "`\(logicalPath)` requires the `\(pluginID)` plugin, which is not compiled into this device’s build."
        case .disabledInGroup:
            return "`\(logicalPath)` requires `\(pluginID)`. Enable it in Settings → \(pluginID.capitalized) to open this path."
        }
    }
}
