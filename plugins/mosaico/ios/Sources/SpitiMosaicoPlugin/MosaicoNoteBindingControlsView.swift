import SpitiPluginKit
import SwiftUI

/// Native controls for Mosaico-owned per-note metadata (`mosaico` opt-in toggle and `mosaico-agent` binding).
/// Writes exclusively via `PluginNoteDataHost.invokeNoteAction` into `plugin/<note_uuid>` without touching Markdown.
public struct MosaicoNoteBindingControlsView: View {
    public let noteLogicalPath: String
    public let context: any PluginHostContext

    @State private var isEnabled = false
    @State private var boundAgent = ""
    @State private var agentDraft = ""
    @State private var isSaving = false
    @State private var actionError: String?

    public init(
        noteLogicalPath: String,
        context: any PluginHostContext
    ) {
        self.noteLogicalPath = noteLogicalPath
        self.context = context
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
        .onReceive(context.noteData.changes(for: noteLogicalPath, pluginID: "mosaico")) { _ in
            syncFromContext()
        }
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
        } catch {
            actionError = error.localizedDescription
        }
    }
}
