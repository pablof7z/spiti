import SpitiPluginKit
import SwiftUI

/// One configured Mosaico Action stored in synced group plugin settings (`plugins.settings.mosaico`).
public struct MosaicoActionDefinition: Identifiable, Equatable, Hashable, Codable, Sendable {
    public var id: String
    public var title: String
    public var prompt: String
    public var askQuestion: String?

    enum CodingKeys: String, CodingKey {
        case id
        case title
        case prompt
        case askQuestion = "ask_question"
    }

    public init(id: String, title: String, prompt: String, askQuestion: String? = nil) {
        self.id = id
        self.title = title
        self.prompt = prompt
        self.askQuestion = askQuestion
    }

    public static func slugify(_ title: String) -> String {
        let lower = title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var out = ""
        var prevDash = false
        for ch in lower {
            if ch.isASCII && (ch.isLetter || ch.isNumber) {
                out.append(ch)
                prevDash = false
            } else if !prevDash && !out.isEmpty {
                out.append("-")
                prevDash = true
            }
        }
        while out.hasSuffix("-") { out.removeLast() }
        return out.isEmpty ? "action" : String(out.prefix(64))
    }
}

public struct MosaicoGroupSettingsDTO: Equatable, Codable, Sendable {
    public var actions: [MosaicoActionDefinition]

    public init(actions: [MosaicoActionDefinition] = []) {
        self.actions = actions
    }
}

public struct MosaicoAskPromptSpec: Identifiable, Equatable, Hashable, Codable, Sendable {
    public var id: String { key }
    public let key: String
    public let question: String
}

public struct MosaicoActionInspection: Equatable, Codable, Sendable {
    public let action: MosaicoActionDefinition
    public let askPrompts: [MosaicoAskPromptSpec]
    public let usesSelection: Bool

    enum CodingKeys: String, CodingKey {
        case action
        case askPrompts = "ask_prompts"
        case usesSelection = "uses_selection"
    }
}

@MainActor
public enum MosaicoActionsStore {
    public static func loadActions(context: any PluginHostContext) -> [MosaicoActionDefinition] {
        guard let raw = context.pluginGroupSettingsJSON(for: "mosaico"),
              let data = raw.data(using: .utf8),
              let decoded = try? JSONDecoder().decode(MosaicoGroupSettingsDTO.self, from: data) else {
            return []
        }
        return decoded.actions
    }

    public static func saveActions(
        _ actions: [MosaicoActionDefinition],
        context: any PluginHostContext
    ) throws {
        let dto = MosaicoGroupSettingsDTO(actions: actions)
        let data = try JSONEncoder().encode(dto)
        let json = String(decoding: data, as: UTF8.self)
        try context.setPluginGroupSettingsJSON(json, for: "mosaico")
    }

    public static func inspectAction(
        _ action: MosaicoActionDefinition,
        context: any PluginHostContext
    ) async -> MosaicoActionInspection? {
        guard let payload = try? JSONEncoder().encode(action),
              let params = String(data: payload, encoding: .utf8),
              let bytes = try? await context.queryPlugin(
                  pluginID: "mosaico",
                  queryID: "inspect_action",
                  paramsJSON: params
              ) else {
            return nil
        }
        return try? JSONDecoder().decode(MosaicoActionInspection.self, from: bytes)
    }

    public static func previewAction(
        prompt: String,
        path: String,
        selection: String?,
        selectionOffset: Int?,
        inputs: [String: String] = [:],
        context: any PluginHostContext
    ) async -> String? {
        struct PreviewReq: Encodable {
            let prompt: String
            let context: RenderCtx
        }
        struct RenderCtx: Encodable {
            let path: String
            let group: String
            let selection: String?
            let selection_offset: Int?
            let inputs: [String: String]
        }
        struct PreviewRes: Decodable {
            let rendered: String
        }
        let req = PreviewReq(
            prompt: prompt,
            context: RenderCtx(
                path: path,
                group: context.activeGroupID ?? "personal",
                selection: selection,
                selection_offset: selectionOffset,
                inputs: inputs
            )
        )
        guard let payload = try? JSONEncoder().encode(req),
              let params = String(data: payload, encoding: .utf8),
              let bytes = try? await context.queryPlugin(
                  pluginID: "mosaico",
                  queryID: "preview_action",
                  paramsJSON: params
              ),
              let res = try? JSONDecoder().decode(PreviewRes.self, from: bytes) else {
            return nil
        }
        return res.rendered
    }
}

/// Native Settings → Mosaico → Actions list.
public struct MosaicoActionsSettingsView: View {
    public let context: any PluginHostContext

    @State private var actions: [MosaicoActionDefinition] = []
    @State private var showingNewSheet = false
    @State private var editingAction: MosaicoActionDefinition?
    @State private var errorMessage: String?

    public init(context: any PluginHostContext) {
        self.context = context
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

            Section("Actions") {
                if actions.isEmpty {
                    Text("No actions configured.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(actions) { action in
                        Button {
                            editingAction = action
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(action.title)
                                    .font(.body)
                                    .foregroundStyle(.primary)
                                Text(action.prompt)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                        .contextMenu {
                            Button("Edit…") {
                                editingAction = action
                            }
                            Button("Delete", role: .destructive) {
                                delete(id: action.id)
                            }
                        }
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button("Delete", role: .destructive) {
                                delete(id: action.id)
                            }
                        }
                    }
                    .onDelete { offsets in
                        var next = actions
                        next.remove(atOffsets: offsets)
                        persist(next)
                    }
                }

                Button {
                    showingNewSheet = true
                } label: {
                    Label("New Action…", systemImage: "plus")
                }
                .accessibilityIdentifier("mosaico-actions-add-button")
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Actions")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear(perform: reload)
        .sheet(isPresented: $showingNewSheet) {
            NavigationStack {
                MosaicoActionEditorView(
                    action: nil,
                    existingIDs: Set(actions.map(\.id)),
                    context: context,
                    onSave: { created in
                        upsert(created, replacingID: nil)
                        showingNewSheet = false
                    },
                    onCancel: {
                        showingNewSheet = false
                    }
                )
            }
        }
        .sheet(item: $editingAction) { action in
            NavigationStack {
                MosaicoActionEditorView(
                    action: action,
                    existingIDs: Set(actions.map(\.id)).subtracting([action.id]),
                    context: context,
                    onSave: { updated in
                        upsert(updated, replacingID: action.id)
                        editingAction = nil
                    },
                    onCancel: {
                        editingAction = nil
                    },
                    onDelete: {
                        delete(id: action.id)
                        editingAction = nil
                    }
                )
            }
        }
    }

    private func reload() {
        actions = MosaicoActionsStore.loadActions(context: context)
    }

    private func upsert(_ updated: MosaicoActionDefinition, replacingID: String?) {
        var next = actions
        if let replacingID, let idx = next.firstIndex(where: { $0.id == replacingID }) {
            next[idx] = updated
        } else {
            next.append(updated)
        }
        persist(next)
    }

    private func delete(id: String) {
        let next = actions.filter { $0.id != id }
        persist(next)
    }

    private func persist(_ next: [MosaicoActionDefinition]) {
        do {
            try MosaicoActionsStore.saveActions(next, context: context)
            actions = next
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

/// Native grouped editor for one Mosaico Action.
public struct MosaicoActionEditorView: View {
    public let originalAction: MosaicoActionDefinition?
    public let existingIDs: Set<String>
    public let context: any PluginHostContext
    public let onSave: (MosaicoActionDefinition) -> Void
    public let onCancel: (() -> Void)?
    public let onDelete: (() -> Void)?

    @Environment(\.dismiss) private var dismiss
    @FocusState private var isTitleFocused: Bool
    @State private var title: String
    @State private var prompt: String
    @State private var askQuestion: String

    public init(
        action: MosaicoActionDefinition?,
        existingIDs: Set<String>,
        context: any PluginHostContext,
        onSave: @escaping (MosaicoActionDefinition) -> Void,
        onCancel: (() -> Void)? = nil,
        onDelete: (() -> Void)? = nil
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
        !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public var body: some View {
        Form {
            Section {
                TextField("Name", text: $title, prompt: Text("Expand, Reflect, Check…"))
                    .focused($isTitleFocused)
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
                        .accessibilityIdentifier("mosaico-action-prompt-editor")
                }
            }

            Section("Ask When Running") {
                TextField(
                    "Question",
                    text: $askQuestion,
                    prompt: Text("Optional — e.g. What should the agent check?")
                )
                .accessibilityIdentifier("mosaico-action-ask-field")
            }

            if let onDelete {
                Section {
                    Button("Delete Action", role: .destructive) {
                        onDelete()
                        dismiss()
                    }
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
                    onSave(saved)
                    if onCancel == nil {
                        dismiss()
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
