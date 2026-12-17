import SwiftUI

struct AgentSessionsView: View {
    @ObservedObject var agentStore: AgentStore
    let groupName: String?
    let onOpenNote: (String) -> Void
    let onShowSettings: (() -> Void)?
    var onOpenSession: ((AgentSessionRoute) -> Void)? = nil
    var onDismiss: (() -> Void)? = nil

    @Environment(\.isActiveWorkspacePane) private var isActiveWorkspacePane
    @State private var activeSessionRoute: AgentSessionRoute?
    @State private var renamingSession: AgentSessionSummary?
    @State private var renameDraft: String = ""

    private func openRoute(_ route: AgentSessionRoute) {
        if let onOpenSession {
            onOpenSession(route)
        } else {
            activeSessionRoute = route
        }
    }

    enum AgentSessionRoute: Hashable, Identifiable {
        case existing(UUID)
        case newSession

        var id: String {
            switch self {
            case .existing(let id): return id.uuidString
            case .newSession: return "new-session"
            }
        }
    }

    var body: some View {
        Group {
            if let unavailable = agentStore.unavailabilityMessage, agentStore.sessions.isEmpty {
                ContentUnavailableView {
                    Label("Household Agent Unavailable", systemImage: "sparkles")
                } description: {
                    Text(unavailable)
                } actions: {
                    Button("Try Again") {
                        Task { await agentStore.refreshSessions() }
                    }
                    .buttonStyle(.bordered)
                    .disabled(agentStore.isLoadingSessions)
                    if let onShowSettings {
                        Button("Open Settings") { onShowSettings() }
                            .buttonStyle(.borderedProminent)
                            .tint(Color.spitiAccent)
                    }
                }
                .accessibilityIdentifier("agent-unavailable-state")
            } else if agentStore.sessions.isEmpty && agentStore.isLoadingSessions {
                ProgressView("Checking Agent…")
            } else if agentStore.sessions.isEmpty {
                ContentUnavailableView {
                    Label("No Agent Sessions Yet", systemImage: "sparkles")
                } description: {
                    Text("Delegate household research or ask the agent to update notes in \(groupName ?? "this workspace").")
                } actions: {
                    Button {
                        openRoute(.newSession)
                    } label: {
                        Label("New Session", systemImage: "square.and.pencil")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Color.spitiAccent)
                    .disabled(!agentStore.canStartSession)
                    .accessibilityIdentifier("agent-empty-new-session")
                }
            } else {
                List {
                    if agentStore.isPaused {
                        Section {
                            Label("Agent is paused. Ask your household admin to resume it before sending new messages.", systemImage: "pause.circle.fill")
                                .font(.subheadline)
                                .foregroundStyle(.orange)
                        }
                        .accessibilityIdentifier("agent-paused-banner")
                    } else if let message = agentStore.unavailabilityMessage {
                        Section {
                            Label(message, systemImage: "exclamationmark.triangle")
                                .font(.subheadline)
                                .foregroundStyle(HighContrastTint.secondaryText)
                        }
                    } else if agentStore.isOffline {
                        Section {
                            Label("Offline — showing saved sessions. Pull to refresh when reconnected.", systemImage: "wifi.slash")
                                .font(.subheadline)
                                .foregroundStyle(HighContrastTint.secondaryText)
                        }
                        .accessibilityIdentifier("agent-offline-banner")
                    }

                    Section {
                        ForEach(agentStore.sessions) { session in
                            Button {
                                openRoute(.existing(session.id))
                            } label: {
                                AgentSessionRow(
                                    session: session,
                                    isStreaming: agentStore.streamingSessionIDs.contains(session.id) || session.status == .running
                                )
                            }
                            .tint(.primary)
                            .accessibilityIdentifier("agent-session-row-\(session.id.uuidString)")
                            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                Button(role: .destructive) {
                                    Task { await agentStore.delete(sessionID: session.id) }
                                } label: {
                                    Label("Delete", systemImage: "trash")
                                }
                                Button {
                                    renamingSession = session
                                    renameDraft = session.title
                                } label: {
                                    Label("Rename", systemImage: "pencil")
                                }
                                .tint(.secondary)
                            }
                        }
                    } header: {
                        if let groupName, !groupName.isEmpty {
                            Text(groupName)
                                .foregroundStyle(HighContrastTint.secondaryText)
                        }
                    }
                }
                .listStyle(.insetGrouped)
                .refreshable {
                    await agentStore.refreshSessions()
                }
                .accessibilityIdentifier("agent-sessions-list")
            }
        }
        .navigationTitle("Agent")
        .navigationBarTitleDisplayMode(.large)
        .toolbar {
            if isActiveWorkspacePane {
            if let onDismiss {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", action: onDismiss)
                        .buttonStyle(.glassProminent)
                        .accessibilityIdentifier("agent-sheet-done-button")
                }
            } else if let onShowSettings {
                ToolbarItem(placement: .topBarLeading) {
                    Button(action: onShowSettings) {
                        Label("Settings", systemImage: "gearshape")
                    }
                    .accessibilityLabel("Settings")
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    openRoute(.newSession)
                } label: {
                    Label("New Agent Session", systemImage: "square.and.pencil")
                }
                .disabled(!agentStore.canStartSession)
                .accessibilityLabel("New Agent Session")
                .accessibilityIdentifier("agent-new-session-button")
            }
            }
        }
        .modifier(AgentLocalSessionDestinationModifier(
            enabled: onOpenSession == nil,
            activeSessionRoute: $activeSessionRoute,
            agentStore: agentStore,
            onOpenNote: onOpenNote
        ))
        .alert("Rename Session", isPresented: Binding(
            get: { renamingSession != nil },
            set: { if !$0 { renamingSession = nil } }
        )) {
            TextField("Session title", text: $renameDraft)
            Button("Save") {
                if let target = renamingSession {
                    let title = renameDraft
                    renamingSession = nil
                    Task { await agentStore.rename(sessionID: target.id, title: title) }
                }
            }
            Button("Cancel", role: .cancel) {
                renamingSession = nil
            }
        }
        .task(id: agentStore.groupID) {
            await agentStore.refreshSessions()
        }
    }
}

private struct AgentSessionRow: View {
    let session: AgentSessionSummary
    let isStreaming: Bool

    private var relativeTime: String {
        session.updatedAt.formatted(.relative(presentation: .numeric, unitsStyle: .abbreviated))
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            ZStack {
                Circle()
                    .fill(Color(.tertiarySystemFill))
                    .frame(width: 36, height: 36)
                Image(systemName: "sparkles")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(HighContrastTint.secondaryText)
            }
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 4) {
                Text(session.title)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)

                if let preview = session.lastMessagePreview, !preview.isEmpty {
                    Text(preview)
                        .font(.subheadline)
                        .foregroundStyle(HighContrastTint.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }

                HStack(spacing: 10) {
                    if isStreaming {
                        HStack(spacing: 5) {
                            ProgressView()
                                .controlSize(.mini)
                            Text("Running")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(HighContrastTint.secondaryText)
                        }
                    } else {
                        Text(relativeTime)
                            .font(.caption)
                            .foregroundStyle(HighContrastTint.secondaryText)
                    }
                    if session.sourceChannels.contains("telegram") {
                        HStack(spacing: 3) {
                            Image(systemName: "paperplane")
                                .font(.caption2)
                            Text("Telegram & App")
                                .font(.caption)
                        }
                        .foregroundStyle(HighContrastTint.secondaryText)
                    }
                }
            }
        }
        .padding(.vertical, 4)
        .frame(minHeight: 44)
        .accessibilityElement(children: .combine)
        .accessibilityValue(isStreaming ? "Running" : relativeTime)
    }
}

private struct AgentLocalSessionDestinationModifier: ViewModifier {
    let enabled: Bool
    @Binding var activeSessionRoute: AgentSessionsView.AgentSessionRoute?
    @ObservedObject var agentStore: AgentStore
    let onOpenNote: (String) -> Void

    func body(content: Content) -> some View {
        if enabled {
            content.navigationDestination(item: $activeSessionRoute) { route in
                AgentChatView(
                    agentStore: agentStore,
                    initialSessionID: {
                        if case .existing(let id) = route { return id }
                        return nil
                    }(),
                    onOpenNote: onOpenNote
                )
            }
        } else {
            content
        }
    }
}
