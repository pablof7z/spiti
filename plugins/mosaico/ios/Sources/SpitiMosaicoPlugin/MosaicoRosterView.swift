import SpitiPluginKit
import SwiftUI

/// Native `List` view for the Mosaico mount root (`mosaico.roster`).
public struct MosaicoRosterView: View {
    public let logicalPath: String
    public let context: any PluginHostContext
    @State private var roster: MosaicoRosterPayload?
    @State private var errorMessage: String?
    @State private var isLoading: Bool
    @State private var loadedPath: String?

    public init(
        logicalPath: String,
        context: any PluginHostContext,
        initialRoster: MosaicoRosterPayload? = nil,
        initialError: String? = nil
    ) {
        self.logicalPath = logicalPath
        self.context = context
        _roster = State(initialValue: initialRoster)
        _errorMessage = State(initialValue: initialError)
        _isLoading = State(initialValue: initialRoster == nil && initialError == nil)
        _loadedPath = State(initialValue: (initialRoster != nil || initialError != nil) ? logicalPath : nil)
    }

    public var body: some View {
        Group {
            if let roster, (!roster.sessions.isEmpty || !roster.permanentAgents.isEmpty) {
                List {
                    if !roster.sessions.isEmpty {
                        Section("Active Sessions") {
                            ForEach(roster.sessions) { s in
                                Button {
                                    context.openPath("\(logicalPath)/sessions/\(s.handle)")
                                } label: {
                                    LabeledContent("@\(s.handle)", value: s.state)
                                }
                            }
                        }
                    }
                    if !roster.permanentAgents.isEmpty {
                        Section("Permanent Agents") {
                            ForEach(roster.permanentAgents) { a in
                                LabeledContent("@\(a.slug)", value: a.harness)
                            }
                        }
                    }
                }
                .listStyle(.insetGrouped)
            } else if isLoading {
                ProgressView("Loading Mosaico roster…")
            } else {
                ContentUnavailableView(
                    "Mosaico Roster Unavailable",
                    systemImage: "person.2",
                    description: Text(errorMessage ?? "No active sessions or agents reported.")
                )
            }
        }
        .navigationTitle("Mosaico")
        .task(id: logicalPath) {
            guard loadedPath != logicalPath else { return }
            loadedPath = logicalPath
            roster = nil
            errorMessage = nil
            await reload()
        }
    }

    @MainActor
    private func reload() async {
        isLoading = true
        defer { isLoading = false }
        do {
            let artifact = try await context.readVirtualResource(at: logicalPath)
            roster = try JSONDecoder().decode(MosaicoRosterPayload.self, from: artifact.bytes)
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
