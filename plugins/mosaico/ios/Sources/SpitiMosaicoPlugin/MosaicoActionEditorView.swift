import SpitiPluginKit
import SwiftUI

/// Native grouped editor for one Mosaico Action.
public struct MosaicoActionEditorView: View {
    public let originalAction: MosaicoActionDefinition?
    public let existingIDs: Set<String>
    public let context: any PluginHostContext
    public let onSave: @MainActor (MosaicoActionDefinition) async throws -> Void
    public let onCancel: (() -> Void)?
    public let onDelete: (@MainActor () async throws -> Void)?

    @Environment(\.dismiss) private var dismiss
    @FocusState private var isTitleFocused: Bool
    @State private var title: String
    @State private var prompt: String
    @State private var askQuestion: String
    @State private var isSaving = false
    @State private var errorMessage: String?

    public init(
        action: MosaicoActionDefinition?,
        existingIDs: Set<String>,
        context: any PluginHostContext,
        onSave: @escaping @MainActor (MosaicoActionDefinition) async throws -> Void,
        onCancel: (() -> Void)? = nil,
        onDelete: (@MainActor () async throws -> Void)? = nil
    ) {
        self.originalAction = action
        self.existingIDs = existingIDs
        self.context = context
        self.onSave = onSave
        self.onCancel = onCancel
        self.onDelete = onDelete
        self._title = State(initialValue: action?.title ?? "")
        self._prompt = State(initialValue: action?.prompt ?? "")
        self._askQuestion = State(initialValue: action?.askQuestion ?? "")
    }

    private var resolvedID: String {
        if let existing = originalAction?.id, !existing.isEmpty {
            return existing
        }
        let base = MosaicoActionDefinition.slugify(title)
        if !existingIDs.contains(base) {
            return base
        }
        var suffix = 2
        while existingIDs.contains("\(base)-\(suffix)") {
            suffix += 1
        }
        return "\(base)-\(suffix)"
    }

    private var canSave: Bool {
        !isSaving
            && !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public var body: some View {
        Form {
            if let errorMessage {
                Section {
                    Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote)
                        .foregroundStyle(.red)
                }
            }

            Section {
                TextField("Name", text: $title, prompt: Text("Expand, Reflect, Check…"))
                    .focused($isTitleFocused)
                    .disabled(isSaving)
                    .accessibilityIdentifier("mosaico-action-title-field")
            }

            Section("Prompt") {
                ZStack(alignment: .topLeading) {
                    if prompt.isEmpty {
                        Text("Expand related concepts, adding subpages with links.")
                            .font(.body)
                            .foregroundStyle(.tertiary)
                            .padding(.top, 8)
                            .padding(.leading, 5)
                            .allowsHitTesting(false)
                    }
                    TextEditor(text: $prompt)
                        .font(.body)
                        .frame(minHeight: 120)
                        .disabled(isSaving)
                        .accessibilityIdentifier("mosaico-action-prompt-editor")
                }
            }

            Section("Ask When Running") {
                TextField(
                    "Question",
                    text: $askQuestion,
                    prompt: Text("Optional — e.g. What should the agent check?")
                )
                .disabled(isSaving)
                .accessibilityIdentifier("mosaico-action-ask-field")
            }

            if let onDelete {
                Section {
                    Button("Delete Action", role: .destructive) {
                        Task { @MainActor in
                            isSaving = true
                            defer { isSaving = false }
                            do {
                                try await onDelete()
                                errorMessage = nil
                                if onCancel == nil {
                                    dismiss()
                                }
                            } catch {
                                errorMessage = error.localizedDescription
                            }
                        }
                    }
                    .disabled(isSaving)
                }
            }
        }
        .formStyle(.grouped)
        #if targetEnvironment(macCatalyst)
        .frame(minWidth: 460, minHeight: 360)
        #endif
        .navigationTitle(originalAction == nil ? "New Action" : title.isEmpty ? "Edit Action" : title)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            if originalAction == nil {
                isTitleFocused = true
            }
        }
        .toolbar {
            if let onCancel {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", action: onCancel)
                        .disabled(isSaving)
                }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") {
                    let trimmedAsk = askQuestion.trimmingCharacters(in: .whitespacesAndNewlines)
                    let saved = MosaicoActionDefinition(
                        id: resolvedID,
                        title: title.trimmingCharacters(in: .whitespacesAndNewlines),
                        prompt: prompt,
                        askQuestion: trimmedAsk.isEmpty ? nil : trimmedAsk
                    )
                    Task { @MainActor in
                        isSaving = true
                        defer { isSaving = false }
                        do {
                            try await onSave(saved)
                            errorMessage = nil
                            if onCancel == nil {
                                dismiss()
                            }
                        } catch {
                            errorMessage = error.localizedDescription
                        }
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(SpitiPluginTheme.primaryActionTint)
                .disabled(!canSave)
                .accessibilityIdentifier("mosaico-action-save-button")
            }
        }
    }
}
