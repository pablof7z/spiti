import SpitiPluginKit
import SwiftUI

/// Native controls for Mosaico-owned per-note metadata (`mosaico` opt-in toggle and `mosaico-agent` binding).
/// Writes exclusively via `PluginNoteDataHost.invokeNoteAction` into `plugin/<note_uuid>` without touching Markdown.
public struct MosaicoNoteBindingControlsView: View {
    public let noteLogicalPath: String
    public let context: any PluginHostContext
    public var onBindingChanged: (() async -> Void)?

    @State private var isEnabled = false
    @State private var boundAgent = ""
    @State private var agentDraft = ""
    @State private var isSaving = false
    @State private var actionError: String?

    public init(
        noteLogicalPath: String,
        context: any PluginHostContext,
        onBindingChanged: (() async -> Void)? = nil
    ) {
        self.noteLogicalPath = noteLogicalPath
        self.context = context
        self.onBindingChanged = onBindingChanged
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Toggle(
                "Enable Mosaico",
                isOn: Binding(
                    get: { isEnabled },
                    set: { next in
                        Task { await setEnabled(next) }
                    }
                )
            )
            .disabled(isSaving)
            .accessibilityIdentifier("mosaico-note-enable-toggle")

            HStack(spacing: 8) {
                TextField("Agent handle", text: $agentDraft)
                    .textFieldStyle(.roundedBorder)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .disabled(isSaving)
                    .onSubmit {
                        Task { await saveAgent(agentDraft) }
                    }
                    .accessibilityIdentifier("mosaico-note-agent-field")

                if normalizedDraft != boundAgent {
                    Button("Bind") {
                        Task { await saveAgent(agentDraft) }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(SpitiPluginTheme.primaryActionTint)
                    .disabled(isSaving)
                    .accessibilityIdentifier("mosaico-note-agent-save")
                } else if !boundAgent.isEmpty {
                    Button("Clear", role: .destructive) {
                        Task { await saveAgent("") }
                    }
                    .buttonStyle(.bordered)
                    .disabled(isSaving)
                    .accessibilityIdentifier("mosaico-note-agent-clear")
                }
            }

            if let actionError {
                Text(actionError)
                    .font(.footnote)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .onAppear(perform: syncFromContext)
        .onChange(of: noteLogicalPath) { _, _ in syncFromContext() }
        .onChange(of: context.noteData.dataRevision) { _, _ in syncFromContext() }
    }

    private var normalizedDraft: String {
        MosaicoUIPlugin.normalizeAgentHandle(agentDraft)
    }

    @MainActor
    private func syncFromContext() {
        let props = context.workspace.noteSummary(for: noteLogicalPath)?.properties ?? [:]
        isEnabled = props["mosaico"]?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "true"
        let currentAgent = MosaicoUIPlugin.normalizeAgentHandle(props["mosaico-agent"] ?? "")
        boundAgent = currentAgent
        agentDraft = currentAgent
    }

    @MainActor
    private func setEnabled(_ next: Bool) async {
        isSaving = true
        defer { isSaving = false }
        let previous = isEnabled
        isEnabled = next
        do {
            let payload = try JSONSerialization.data(withJSONObject: ["enabled": next])
            let json = String(data: payload, encoding: .utf8) ?? "{}"
            _ = try await context.noteData.invokeNoteAction(
                for: noteLogicalPath,
                pluginID: "mosaico",
                actionID: "set_enabled",
                payloadJSON: json,
                author: context.editor.currentUserName,
                role: "human"
            )
            actionError = nil
            syncFromContext()
            await onBindingChanged?()
        } catch {
            isEnabled = previous
            actionError = error.localizedDescription
        }
    }

    @MainActor
    private func saveAgent(_ raw: String) async {
        isSaving = true
        defer { isSaving = false }
        let normalized = MosaicoUIPlugin.normalizeAgentHandle(raw)
        let payloadObj: [String: Any] = normalized.isEmpty ? ["agent": NSNull()] : ["agent": normalized]
        do {
            let payload = try JSONSerialization.data(withJSONObject: payloadObj)
            let json = String(data: payload, encoding: .utf8) ?? "{}"
            _ = try await context.noteData.invokeNoteAction(
                for: noteLogicalPath,
                pluginID: "mosaico",
                actionID: "set_agent",
                payloadJSON: json,
                author: context.editor.currentUserName,
                role: "human"
            )
            actionError = nil
            syncFromContext()
            await onBindingChanged?()
        } catch {
            actionError = error.localizedDescription
        }
    }
}

/// Docked `.inspector(isPresented:)` tab anchored to the active note's Mosaico-owned metadata.
/// Composes `MosaicoNoteBindingControlsView` with shared `MosaicoSessionDetailView`.
public struct MosaicoInspectorView: View {
    public let noteLogicalPath: String
    public let context: any PluginHostContext
    @State private var session: MosaicoSessionPayload?
    @State private var sessionLogicalPath: String?
    @State private var errorMessage: String?
    @State private var isLoading: Bool
    @State private var loadedNotePath: String?
    @State private var lastCursor: String?

    public init(
        noteLogicalPath: String,
        context: any PluginHostContext,
        initialSession: MosaicoSessionPayload? = nil,
        initialError: String? = nil
    ) {
        self.noteLogicalPath = noteLogicalPath
        self.context = context
        _session = State(initialValue: initialSession)
        _errorMessage = State(initialValue: initialError)
        _isLoading = State(initialValue: initialSession == nil && initialError == nil)
        _loadedNotePath = State(initialValue: (initialSession != nil || initialError != nil) ? noteLogicalPath : nil)
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            MosaicoNoteBindingControlsView(
                noteLogicalPath: noteLogicalPath,
                context: context,
                onBindingChanged: {
                    session = nil
                    sessionLogicalPath = nil
                    errorMessage = nil
                    lastCursor = nil
                    await reload()
                }
            )
            .padding(.horizontal, 14)
            .padding(.vertical, 10)

            Divider()

            Group {
                if isLoading {
                    ProgressView("Loading agent…")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if session != nil {
                    MosaicoSessionDetailView(
                        session: session,
                        errorMessage: errorMessage,
                        onSend: sendReply,
                        onAnswer: answerQuestion
                    )
                } else {
                    ContentUnavailableView(
                        "No Bound Mosaico Agent",
                        systemImage: "bubble.left.and.text.bubble.right",
                        description: Text(
                            errorMessage
                                ?? "Enable Mosaico or bind an agent above to follow and reply from this note."
                        )
                    )
                }
            }
        }
        .task(id: "\(noteLogicalPath)#\(context.noteData.dataRevision)") {
            if loadedNotePath != noteLogicalPath {
                loadedNotePath = noteLogicalPath
                session = nil
                sessionLogicalPath = nil
                errorMessage = nil
                lastCursor = nil
                await reload()
            }
            if let targetPath = sessionLogicalPath, session != nil {
                await MosaicoDeltaPoller.pollLoop(
                    context: context,
                    logicalPath: targetPath,
                    currentCursor: { lastCursor }
                ) { (decoded: MosaicoSessionPayload, cursor: String) in
                    lastCursor = cursor
                    session = decoded
                }
            }
        }
    }

    @MainActor
    private func reload() async {
        isLoading = true
        defer { isLoading = false }
        let props = context.workspace.noteSummary(for: noteLogicalPath)?.properties ?? [:]
        guard let rawHandle = props["mosaico-agent"]?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawHandle.isEmpty else {
            errorMessage = "No `mosaico-agent` assigned to this note."
            return
        }
        let handle = rawHandle.hasPrefix("@") ? String(rawHandle.dropFirst()) : rawHandle
        guard let mount = MosaicoUIPlugin.nearestMount(for: noteLogicalPath, context: context) else {
            errorMessage = "No Mosaico mount configured for this group."
            return
        }
        let targetPath = "\(mount.logicalPath)/sessions/\(handle)"
        sessionLogicalPath = targetPath
        do {
            let artifact = try await context.readVirtualResource(at: targetPath)
            session = try JSONDecoder().decode(MosaicoSessionPayload.self, from: artifact.bytes)
            lastCursor = artifact.cursor
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    @MainActor
    private func sendReply(target: String, message: String) async -> String? {
        guard let targetPath = sessionLogicalPath else {
            return "No mounted Mosaico session path."
        }
        do {
            let body = try JSONSerialization.data(
                withJSONObject: ["target": target, "message": message]
            )
            let json = String(data: body, encoding: .utf8) ?? "{}"
            let result = try await context.invokeVirtualAction(
                at: targetPath,
                actionID: "send_to_session",
                payloadJSON: json
            )
            if let updated = result.updatedPayload,
               let decoded = try? JSONDecoder().decode(MosaicoSessionPayload.self, from: updated.bytes) {
                session = decoded
                if let cursor = updated.cursor {
                    lastCursor = cursor
                }
            }
            return result.ok ? nil : (result.message ?? "Send failed")
        } catch {
            return error.localizedDescription
        }
    }

    @MainActor
    private func answerQuestion(
        questionEventID: String,
        answers: [MosaicoQuestionAnswer]
    ) async -> String? {
        guard let targetPath = sessionLogicalPath else {
            return "No mounted Mosaico session path."
        }
        return await MosaicoDeltaPoller.invokeAnswerQuestion(
            context: context,
            logicalPath: targetPath,
            questionEventID: questionEventID,
            answers: answers
        ) { (decoded: MosaicoSessionPayload, cursor: String?) in
            session = decoded
            if let cursor {
                lastCursor = cursor
            }
        }
    }
}
