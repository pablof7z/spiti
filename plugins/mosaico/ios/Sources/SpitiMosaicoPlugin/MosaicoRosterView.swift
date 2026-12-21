import SpitiPluginKit
import SwiftUI

/// Native `List` view for the Mosaico mount root (`mosaico.roster`).
public struct MosaicoRosterView: View {
    public let logicalPath: String
    public let context: any PluginHostContext
    @Environment(\.pluginNavigation) private var pluginNavigation
    @State private var roster: MosaicoRosterPayload?
    @State private var members: [PluginGroupMember]
    @State private var errorMessage: String?
    @State private var identityError: String?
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
        _members = State(initialValue: context.groupMembers)
        _errorMessage = State(initialValue: initialError)
        _isLoading = State(initialValue: initialRoster == nil && initialError == nil)
        _loadedPath = State(initialValue: (initialRoster != nil || initialError != nil) ? logicalPath : nil)
    }

    public var body: some View {
        Group {
            if let roster, (!roster.sessions.isEmpty || !roster.permanentAgents.isEmpty) {
                let missingCount = roster.permanentAgents.filter {
                    MosaicoAgentIdentityActions.matchingMember(for: $0, in: members) == nil
                }.count
                List {
                    if let identityError {
                        Section {
                            Text(identityError)
                                .foregroundStyle(.red)
                        }
                    }
                    if !roster.sessions.isEmpty {
                        Section("Active Sessions") {
                            ForEach(roster.sessions) { s in
                                Button {
                                    pluginNavigation.openPath("\(logicalPath)/sessions/\(s.handle)")
                                } label: {
                                    LabeledContent("@\(s.handle)", value: s.state)
                                }
                            }
                        }
                    }
                    if !roster.permanentAgents.isEmpty {
                        Section {
                            ForEach(roster.permanentAgents) { agent in
                                MosaicoPermanentAgentIdentityRow(
                                    agent: agent,
                                    existingMember: MosaicoAgentIdentityActions.matchingMember(
                                        for: agent,
                                        in: members
                                    ),
                                    onAdd: { addIdentity(for: agent) },
                                    onRemove: { removeIdentity($0) }
                                )
                            }
                        } header: {
                            HStack {
                                Text("Agents")
                                Spacer()
                                if missingCount > 0 {
                                    Button("Add All (\(missingCount))") {
                                        addAllIdentities(roster.permanentAgents)
                                    }
                                    .font(.caption)
                                    .textCase(nil)
                                }
                            }
                        } footer: {
                            Text("Add agents as stable group identities to assign notes to them, filter Views and Kanban boards, and mention them across devices.")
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
            members = context.groupMembers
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
            members = context.groupMembers
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func addIdentity(for agent: MosaicoPermanentAgent) {
        do {
            _ = try MosaicoAgentIdentityActions.addIdentity(for: agent, context: context)
            members = context.groupMembers
            identityError = nil
        } catch {
            identityError = error.localizedDescription
        }
    }

    private func addAllIdentities(_ agents: [MosaicoPermanentAgent]) {
        do {
            _ = try MosaicoAgentIdentityActions.addAllMissingIdentities(for: agents, context: context)
            members = context.groupMembers
            identityError = nil
        } catch {
            identityError = error.localizedDescription
        }
    }

    private func removeIdentity(_ member: PluginGroupMember) {
        do {
            try context.removeGroupMember(id: member.id)
            members = context.groupMembers
            identityError = nil
        } catch {
            identityError = error.localizedDescription
        }
    }
}
