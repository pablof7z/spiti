import SpitiPluginKit
import SwiftUI

/// Native `ScrollView` + selectable read-only `Text` fallback when a compiled Rust `PathProvider`
/// returns a resource kind without a dedicated SwiftUI renderer.
struct PluginPlainTextFallbackView: View {
    let logicalPath: String
    let context: any PluginHostContext
    @State private var text: String?
    @State private var errorMessage: String?
    @State private var loadedPath: String?

    init(logicalPath: String, context: any PluginHostContext, initialText: String? = nil) {
        self.logicalPath = logicalPath
        self.context = context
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
                let payload = try await context.readVirtualResource(at: logicalPath)
                text = String(data: payload.bytes, encoding: .utf8)
                    ?? "<\(payload.bytes.count) bytes of \(payload.contentType)>"
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}
