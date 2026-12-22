import SpitiPluginKit
import SwiftUI

/// Native `List` container index view for `mosaico.channels_index` and `mosaico.sessions_index`.
public struct MosaicoIndexListView: View {
    public let logicalPath: String
    public let title: String
    public let context: any PluginHostContext
    @Environment(\.pluginNavigation) private var pluginNavigation
    @State private var nodes: [PluginVirtualNode]?
    @State private var errorMessage: String?
    @State private var isLoading: Bool
    @State private var loadedPath: String?

    public init(
        logicalPath: String,
        title: String,
        context: any PluginHostContext,
        initialNodes: [PluginVirtualNode]? = nil,
        initialError: String? = nil
    ) {
        self.logicalPath = logicalPath
        self.title = title
        self.context = context
        _nodes = State(initialValue: initialNodes)
        _errorMessage = State(initialValue: initialError)
        _isLoading = State(initialValue: initialNodes == nil && initialError == nil)
        _loadedPath = State(initialValue: (initialNodes != nil || initialError != nil) ? logicalPath : nil)
    }

    public var body: some View {
        Group {
            if let nodes, !nodes.isEmpty {
                List {
                    Section(title) {
                        ForEach(nodes) { node in
                            Button {
                                pluginNavigation.openPath(node.logicalPath)
                            } label: {
                                LabeledContent(node.title, value: node.badgeText ?? "")
                            }
                        }
                    }
                }
                .listStyle(.insetGrouped)
            } else if isLoading {
                ProgressView("Loading \(title.lowercased())…")
            } else {
                ContentUnavailableView(
                    "No \(title)",
                    systemImage: "tray",
                    description: Text(errorMessage ?? "Nothing active right now.")
                )
            }
        }
        .navigationTitle(title)
        .task(id: logicalPath) {
            guard loadedPath != logicalPath else { return }
            loadedPath = logicalPath
            nodes = nil
            errorMessage = nil
            await reload()
        }
    }

    @MainActor
    private func reload() async {
        isLoading = true
        defer { isLoading = false }
        do {
            let page = try await context.listVirtualChildren(at: logicalPath, cursor: nil, limit: 100)
            nodes = page.nodes
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
