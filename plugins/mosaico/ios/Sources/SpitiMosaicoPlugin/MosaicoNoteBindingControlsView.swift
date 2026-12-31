import Combine
import SpitiExtensionPoints
import SwiftUI

/// Native controls for Mosaico-owned per-note metadata (`mosaico` opt-in toggle and `mosaico-agent` binding).
public struct MosaicoNoteBindingControlsView: View {
    public let noteLogicalPath: String
    public let runtime: MosaicoRuntime

    @State private var isEnabled = false
    @State private var boundAgent = ""
    @State private var agentDraft = ""
    @State private var isSaving = false
    @State private var actionError: String?

    public init(
        noteLogicalPath: String,
        runtime: MosaicoRuntime
    ) {
        self.noteLogicalPath = noteLogicalPath
        self.runtime = runtime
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
                    .tint(ExtensionTheme.primaryActionTint)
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
        .onReceive(sidecarChangesPublisher) { _ in
            syncFromContext()
        }
    }

    private var sidecarChangesPublisher: AnyPublisher<MosaicoSidecarChange, Never> {
        runtime.client?.sidecarChanges(for: noteLogicalPath)
            ?? Empty(completeImmediately: false).eraseToAnyPublisher()
    }

    private var normalizedDraft: String {
        MosaicoModule.normalizeAgentHandle(agentDraft)
    }

    @MainActor
    private func syncFromContext() {
        let props = runtime.services.workspace.noteSummary(for: noteLogicalPath)?.properties ?? [:]
        isEnabled = props["mosaico"]?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "true"
        let currentAgent = MosaicoModule.normalizeAgentHandle(props["mosaico-agent"] ?? "")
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
            try await MosaicoResourceClient.setNoteEnabled(next, at: noteLogicalPath, runtime: runtime)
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
        let normalized = MosaicoModule.normalizeAgentHandle(raw)
        do {
            try await MosaicoResourceClient.setNoteAgent(
                normalized.isEmpty ? nil : normalized,
                at: noteLogicalPath,
                runtime: runtime
            )
            actionError = nil
            syncFromContext()
        } catch {
            actionError = error.localizedDescription
        }
    }
}
