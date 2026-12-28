import SpitiPluginKit
import SwiftUI

/// Native `ScrollView` + selectable read-only `Text` fallback when a compiled Rust `PathProvider`
/// returns a resource kind without a dedicated SwiftUI renderer.
struct PluginPlainTextFallbackView: View {
    let logicalPath: String
    let host: SpitiPluginHost
    @State private var text: String?
    @State private var errorMessage: String?
    @State private var loadedPath: String?

    init(logicalPath: String, host: SpitiPluginHost, initialText: String? = nil) {
        self.logicalPath = logicalPath
        self.host = host
        _text = State(initialValue: initialText)
        _loadedPath = State(initialValue: initialText != nil ? logicalPath : nil)
    }

    var body: some View {
        Group {
            if let text {
                ScrollView {
                    Text(text)
                        .font(.system(.body, design: .monospaced))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding()
                        .textSelection(.enabled)
                }
            } else if let errorMessage {
                ContentUnavailableView(
                    "Unable to Load Resource",
                    systemImage: "exclamationmark.triangle",
                    description: Text(errorMessage)
                )
            } else {
                ProgressView("Loading…")
            }
        }
        .navigationTitle(logicalPath)
        .task(id: logicalPath) {
            guard loadedPath != logicalPath else { return }
            loadedPath = logicalPath
            text = nil
            errorMessage = nil
            do {
                let resource = try await host.readPlainTextResource(at: logicalPath)
                text = resource.text
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}
