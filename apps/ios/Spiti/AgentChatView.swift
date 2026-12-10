import SwiftUI

struct AgentChatView: View {
    @ObservedObject var agentStore: AgentStore
    let initialSessionID: UUID?
    let onOpenNote: (String) -> Void

    @State private var sessionID: UUID?
    @State private var draftText: String = ""
    @FocusState private var composerFocused: Bool

    init(agentStore: AgentStore, initialSessionID: UUID?, onOpenNote: @escaping (String) -> Void) {
        self.agentStore = agentStore
        self.initialSessionID = initialSessionID
        self.onOpenNote = onOpenNote
        _sessionID = State(initialValue: initialSessionID)
    }

    private var currentSession: AgentSessionSummary? {
        guard let sessionID else { return nil }
        return agentStore.sessions.first { $0.id == sessionID }
    }

    private var messages: [AgentTranscriptItem] {
        guard let sessionID else { return [] }
        return agentStore.transcripts[sessionID] ?? []
    }

    private var isStreaming: Bool {
        guard let sessionID else { return false }
        return agentStore.streamingSessionIDs.contains(sessionID) || currentSession?.status == .running
    }

    var body: some View {
        VStack(spacing: 0) {
            if agentStore.isPaused {
                bannerRow(
                    icon: "pause.circle.fill",
                    text: "Agent is paused. Ask an operator to resume it.",
                    tint: .orange
                )
            } else if agentStore.isOffline {
                bannerRow(
                    icon: "wifi.slash",
                    text: "Offline — reconnect to send messages.",
                    tint: HighContrastTint.secondaryText
                )
            }

            if let err = agentStore.sendErrorMessage, !err.isEmpty {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                    Text(err)
                        .font(.footnote)
                        .foregroundStyle(.primary)
                    Spacer()
                    Button("Dismiss") {
                        agentStore.sendErrorMessage = nil
                    }
                    .font(.footnote.weight(.semibold))
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(Color(.secondarySystemBackground))
                .accessibilityIdentifier("agent-send-error-banner")
            }

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 14) {
                        if messages.isEmpty {
                            VStack(spacing: 10) {
                                Image(systemName: "sparkles")
                                    .font(.largeTitle)
                                    .foregroundStyle(HighContrastTint.linkText)
                                Text("Start a Household Agent Session")
                                    .font(.headline)
                                Text("Ask it to research options, summarize notes, or update unlocked Spiti+ documents live.")
                                    .font(.subheadline)
                                    .foregroundStyle(HighContrastTint.secondaryText)
                                    .multilineTextAlignment(.center)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.top, 48)
                            .padding(.horizontal, 24)
                        } else {
                            ForEach(messages) { item in
                                AgentMessageBubble(item: item, onOpenNote: onOpenNote)
                                    .id(item.id)
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 14)
                }
                .onChange(of: messages.last?.text) { _, _ in
                    if let lastID = messages.last?.id {
                        withAnimation(.easeOut(duration: 0.15)) {
                            proxy.scrollTo(lastID, anchor: .bottom)
                        }
                    }
                }
                .onChange(of: messages.count) { _, _ in
                    if let lastID = messages.last?.id {
                        proxy.scrollTo(lastID, anchor: .bottom)
                    }
                }
            }

            Divider()
            composerBar
        }
        .navigationTitle(currentSession?.title ?? "New Session")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: sessionID) {
            if let sessionID {
                await agentStore.openSession(sessionID)
            } else {
                composerFocused = true
            }
        }
    }

    private func bannerRow(icon: String, text: String, tint: Color) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .foregroundStyle(tint)
            Text(text)
                .font(.footnote)
                .foregroundStyle(.primary)
            Spacer()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(Color(.secondarySystemBackground))
    }

    private var composerBar: some View {
        HStack(alignment: .bottom, spacing: 10) {
            TextField("Ask the household agent…", text: $draftText, axis: .vertical)
                .lineLimit(1...6)
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .fill(Color(.secondarySystemBackground))
                )
                .focused($composerFocused)
                .disabled(agentStore.isPaused || agentStore.isLocalFolderOnly)
                .accessibilityIdentifier("agent-composer-field")

            if isStreaming, let activeID = sessionID {
                Button {
                    Task { await agentStore.stop(sessionID: activeID) }
                } label: {
                    Image(systemName: "stop.circle.fill")
                        .font(.system(size: 32))
                        .foregroundStyle(.red)
                }
                .frame(minWidth: 44, minHeight: 44)
                .accessibilityLabel("Stop agent")
                .accessibilityIdentifier("agent-stop-button")
            } else {
                Button {
                    sendCurrentDraft()
                } label: {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.system(size: 32))
                        .foregroundStyle(canSend ? HighContrastTint.linkText : Color(.tertiaryLabel))
                }
                .disabled(!canSend)
                .frame(minWidth: 44, minHeight: 44)
                .accessibilityLabel("Send message")
                .accessibilityIdentifier("agent-send-button")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(.bar)
    }

    private var canSend: Bool {
        !draftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !agentStore.isPaused
            && !agentStore.isLocalFolderOnly
    }

    private func sendCurrentDraft() {
        let pending = draftText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !pending.isEmpty else { return }
        draftText = ""
        Task {
            let previousError = agentStore.sendErrorMessage
            let resolvedID = await agentStore.sendPrompt(text: pending, in: sessionID)
            if let resolvedID {
                sessionID = resolvedID
            }
            // Preserve user's draft if sending failed so nothing is lost.
            if agentStore.sendErrorMessage != nil && agentStore.sendErrorMessage != previousError {
                draftText = pending
            }
        }
    }
}

private struct AgentMessageBubble: View {
    let item: AgentTranscriptItem
    let onOpenNote: (String) -> Void

    var body: some View {
        VStack(alignment: item.role == .user ? .trailing : .leading, spacing: 8) {
            if item.role == .assistant && !item.activities.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(item.activities) { activity in
                        HStack(spacing: 6) {
                            if activity.state == .running {
                                ProgressView()
                                    .controlSize(.mini)
                            } else {
                                Image(systemName: activity.state == .error ? "exclamationmark.circle" : "checkmark.circle.fill")
                                    .font(.caption)
                                    .foregroundStyle(activity.state == .error ? .red : HighContrastTint.linkText)
                            }
                            Text(activity.label)
                                .font(.caption)
                                .foregroundStyle(HighContrastTint.secondaryText)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Capsule().fill(Color(.secondarySystemBackground)))
                    }
                }
            }

            if !item.text.isEmpty || item.status == .streaming {
                HStack {
                    if item.role == .user { Spacer(minLength: 40) }
                    Group {
                        if item.text.isEmpty && item.status == .streaming {
                            HStack(spacing: 8) {
                                ProgressView()
                                    .controlSize(.small)
                                Text("Thinking…")
                                    .font(.subheadline)
                                    .foregroundStyle(HighContrastTint.secondaryText)
                            }
                        } else {
                            Text(renderedMarkdown(item.text))
                                .font(.body)
                                .foregroundStyle(item.role == .user ? Color.white : Color.primary)
                                .textSelection(.enabled)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .fill(item.role == .user ? Self.userBubbleFill : Color(.secondarySystemBackground))
                    )
                    if item.role == .assistant { Spacer(minLength: 24) }
                }
            }

            if item.role == .assistant && !item.editedPaths.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(item.editedPaths, id: \.self) { path in
                            Button {
                                onOpenNote(path)
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: "doc.text")
                                        .foregroundStyle(HighContrastTint.linkText)
                                    Text("Open \(WorkspacePath.displayName(for: path))")
                                        .foregroundStyle(Color(.label))
                                }
                                .font(.footnote.weight(.semibold))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .background(
                                    Capsule()
                                        .fill(Color(.secondarySystemBackground))
                                )
                                .overlay(
                                    Capsule()
                                        .strokeBorder(Color(.separator), lineWidth: 1)
                                )
                            }
                            .buttonStyle(.plain)
                            .frame(minHeight: 44)
                            .accessibilityIdentifier("agent-note-chip-\(path)")
                        }
                    }
                }
            }

            if item.status == .stopped {
                Text("Stopped")
                    .font(.caption2)
                    .foregroundStyle(HighContrastTint.secondaryText)
            }
        }
        .frame(maxWidth: .infinity, alignment: item.role == .user ? .trailing : .leading)
    }

    private static let userBubbleFill = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.45, green: 0.19, blue: 0.06, alpha: 1.0)
            : UIColor(red: 0.56, green: 0.22, blue: 0.07, alpha: 1.0)
    })

    private func renderedMarkdown(_ source: String) -> AttributedString {
        (try? AttributedString(markdown: source, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(source)
    }
}
