import SpitiPluginKit
import SwiftUI

/// Helper for matching and managing stable Spiti+ group member identities for non-session Mosaico agents.
@MainActor
public enum MosaicoAgentIdentityActions {
    public static func matchingMember(
        for agent: MosaicoPermanentAgent,
        in members: [PluginGroupMember]
    ) -> PluginGroupMember? {
        members.first {
            $0.active && !$0.hidden && $0.name.caseInsensitiveCompare(agent.slug) == .orderedSame
        }
    }

    @discardableResult
    public static func addIdentity(
        for agent: MosaicoPermanentAgent,
        context: any PluginHostContext
    ) throws -> PluginGroupMember {
        try context.upsertGroupMember(
            stableKey: agent.stableIdentityKey,
            name: agent.slug,
            detail: agent.identityDetail
        )
    }

    @discardableResult
    public static func addAllMissingIdentities(
        for agents: [MosaicoPermanentAgent],
        context: any PluginHostContext
    ) throws -> [PluginGroupMember] {
        let existing = context.groupMembers
        var added: [PluginGroupMember] = []
        for agent in agents where matchingMember(for: agent, in: existing) == nil {
            let member = try addIdentity(for: agent, context: context)
            added.append(member)
        }
        return added
    }
}

/// Reusable native row displaying a non-session Mosaico agent and its group-identity status.
struct MosaicoPermanentAgentIdentityRow: View {
    let agent: MosaicoPermanentAgent
    let existingMember: PluginGroupMember?
    let onAdd: () -> Void
    let onRemove: (PluginGroupMember) -> Void

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(agent.slug)
                    .font(.body)
                    .foregroundStyle(.primary)
                Text(agent.displayDescription)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Spacer(minLength: 8)
            if let existingMember {
                Label("Added", systemImage: "checkmark.circle.fill")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .contextMenu {
                        Button(role: .destructive) {
                            onRemove(existingMember)
                        } label: {
                            Label("Remove Identity", systemImage: "trash")
                        }
                    }
            } else {
                Button("Add", action: onAdd)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            if let existingMember {
                Button("Remove", role: .destructive) {
                    onRemove(existingMember)
                }
            }
        }
    }
}

/// Native pushed Settings view for adding stable Spiti+ member identities for non-session Mosaico agents.
public struct MosaicoAgentIdentitiesView: View {
    public let mountLogicalPath: String
    public let context: any PluginHostContext

    @State private var agents: [MosaicoPermanentAgent]
    @State private var members: [PluginGroupMember]
    @State private var isLoading: Bool
    @State private var errorMessage: String?

    public init(
        mountLogicalPath: String,
        context: any PluginHostContext,
        initialAgents: [MosaicoPermanentAgent]? = nil
    ) {
        self.mountLogicalPath = mountLogicalPath
        self.context = context
        _agents = State(initialValue: initialAgents ?? [])
        _members = State(initialValue: context.groupMembers)
        _isLoading = State(initialValue: initialAgents == nil)
    }

    private var missingCount: Int {
        agents.filter { MosaicoAgentIdentityActions.matchingMember(for: $0, in: members) == nil }.count
    }

    public var body: some View {
        Group {
            if !agents.isEmpty {
                List {
                    if let errorMessage {
                        Section {
                            Text(errorMessage)
                                .foregroundStyle(.red)
                        }
                    }
                    Section {
                        ForEach(agents) { agent in
                            MosaicoPermanentAgentIdentityRow(
                                agent: agent,
                                existingMember: MosaicoAgentIdentityActions.matchingMember(
                                    for: agent,
                                    in: members
                                ),
                                onAdd: { add(agent) },
                                onRemove: { remove($0) }
                            )
                        }
                    } header: {
                        Text("Agents (\(agents.count))")
                    }
                }
                .listStyle(.insetGrouped)
            } else if isLoading {
                ProgressView("Loading Mosaico agents…")
            } else {
                ContentUnavailableView(
                    "No Agents Available",
                    systemImage: "person.badge.plus",
                    description: Text(errorMessage ?? "Configure your Mosaico relay in Settings → Mosaico to load available agents.")
                )
            }
        }
        .navigationTitle("Agent Identities")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if missingCount > 0 {
                ToolbarItem(placement: .primaryAction) {
                    Button("Add All (\(missingCount))") {
                        addAll()
                    }
                }
            }
        }
        .task {
            guard agents.isEmpty else { return }
            await reload()
        }
    }

    @MainActor
    private func reload() async {
        isLoading = true
        defer { isLoading = false }
        do {
            let artifact = try await context.readVirtualResource(at: mountLogicalPath)
            let payload = try JSONDecoder().decode(MosaicoRosterPayload.self, from: artifact.bytes)
            agents = payload.permanentAgents
            members = context.groupMembers
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func add(_ agent: MosaicoPermanentAgent) {
        do {
            _ = try MosaicoAgentIdentityActions.addIdentity(for: agent, context: context)
            members = context.groupMembers
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func addAll() {
        do {
            _ = try MosaicoAgentIdentityActions.addAllMissingIdentities(for: agents, context: context)
            members = context.groupMembers
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func remove(_ member: PluginGroupMember) {
        do {
            try context.removeGroupMember(id: member.id)
            members = context.groupMembers
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

/// Thin modal wrapper around `MosaicoAgentIdentitiesView` for callers presenting it as a sheet.
public struct MosaicoAgentIdentitiesSheet: View {
    public let mountLogicalPath: String
    public let context: any PluginHostContext
    public let onDismiss: @MainActor () -> Void
    private let initialAgents: [MosaicoPermanentAgent]?

    public init(
        mountLogicalPath: String,
        context: any PluginHostContext,
        initialAgents: [MosaicoPermanentAgent]? = nil,
        onDismiss: @escaping @MainActor () -> Void
    ) {
        self.mountLogicalPath = mountLogicalPath
        self.context = context
        self.initialAgents = initialAgents
        self.onDismiss = onDismiss
    }

    public var body: some View {
        NavigationStack {
            MosaicoAgentIdentitiesView(
                mountLogicalPath: mountLogicalPath,
                context: context,
                initialAgents: initialAgents
            )
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done", action: onDismiss)
                }
            }
        }
    }
}
