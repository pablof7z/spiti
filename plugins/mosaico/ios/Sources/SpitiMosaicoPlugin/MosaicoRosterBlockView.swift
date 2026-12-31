import SpitiExtensionPoints
import SwiftUI

/// Native `GroupBox` live roster card rendered for ```` ```mosaico ```` fenced code blocks.
public struct MosaicoRosterBlockView: View {
    public let noteLogicalPath: String
    public let runtime: MosaicoRuntime
    @State private var roster: MosaicoRosterPayload?
    @State private var errorMessage: String?
    @State private var loadedNotePath: String?

    public init(
        noteLogicalPath: String,
        runtime: MosaicoRuntime,
        initialRoster: MosaicoRosterPayload? = nil,
        initialError: String? = nil
    ) {
        self.noteLogicalPath = noteLogicalPath
        self.runtime = runtime
        _roster = State(initialValue: initialRoster)
        _errorMessage = State(initialValue: initialError)
        _loadedNotePath = State(initialValue: (initialRoster != nil || initialError != nil) ? noteLogicalPath : nil)
    }

    public var body: some View {
        Group {
            if let roster, !roster.sessions.isEmpty {
                GroupBox {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(roster.sessions.prefix(8)) { s in
                            LabeledContent("@\(s.handle)", value: s.state)
                        }
                    }
                } label: {
                    HStack {
                        Label("Mosaico Roster", systemImage: "bubble.left.and.text.bubble.right")
                        Spacer()
                        Button("Refresh") {
                            Task { await reload() }
                        }
                        .buttonStyle(.borderless)
                    }
                }
            } else {
                ContentUnavailableView(
                    "Mosaico Offline",
                    systemImage: "bubble.left.and.text.bubble.right",
                    description: Text(errorMessage ?? "Enable Mosaico and add a mount to view live agents.")
                )
            }
        }
        .task(id: noteLogicalPath) {
            guard loadedNotePath != noteLogicalPath else { return }
            loadedNotePath = noteLogicalPath
            roster = nil
            errorMessage = nil
            await reload()
        }
    }

    @MainActor
    private func reload() async {
        guard let mount = MosaicoModule.nearestMount(for: noteLogicalPath, workspace: runtime.services.workspace) else {
            errorMessage = "No Mosaico mount configured."
            return
        }
        do {
            roster = try await MosaicoResourceClient.readRoster(at: mount.logicalPath, runtime: runtime)
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
