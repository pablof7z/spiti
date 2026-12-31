import SpitiExtensionPoints
import SwiftUI

/// Native `List` container index view for `mosaico.channels_index` and `mosaico.sessions_index`.
public struct MosaicoIndexListView: View {
    public let logicalPath: String
    public let title: String
    public let runtime: MosaicoRuntime
    @Environment(\.extensionNavigation) private var extensionNavigation
    @State private var nodes: [VirtualNode]?
    @State private var errorMessage: String?
    @State private var isLoading: Bool
    @State private var loadedPath: String?

    public init(
        logicalPath: String,
        title: String,
        runtime: MosaicoRuntime,
        initialNodes: [VirtualNode]? = nil,
        initialError: String? = nil
    ) {
        self.logicalPath = logicalPath
        self.title = title
        self.runtime = runtime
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
                                extensionNavigation.openPath(node.logicalPath, disposition: nil)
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
            let page = try await runtime.services.workspace.listVirtualChildren(at: logicalPath, cursor: nil, limit: 100)
            nodes = page.nodes
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
