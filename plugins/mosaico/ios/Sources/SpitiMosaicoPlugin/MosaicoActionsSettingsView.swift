import SpitiPluginKit
import SwiftUI

/// One configured Mosaico Action stored in synced group plugin settings (`plugins.settings.mosaico`).
public struct MosaicoActionDefinition: Identifiable, Equatable, Hashable, Codable, Sendable {
    public var id: String
    public var title: String
    public var prompt: String

    public init(id: String, title: String, prompt: String) {
        self.id = id
        self.title = title
        self.prompt = prompt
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

            if actions.isEmpty {
                Section {
                    ContentUnavailableView(
                        "No Actions Yet",
                        systemImage: "sparkles",
                        description: Text("Add reusable prompt templates to run from the omnibar or hooks.")
                    )
                }
            } else {
                Section("Configured Actions") {
                    ForEach(actions) { action in
                        NavigationLink {
                            MosaicoActionEditorView(
                                action: action,
                                existingIDs: Set(actions.map(\.id)).subtracting([action.id]),
                                context: context,
                                onSave: { updated in
                                    upsert(updated, replacingID: action.id)
                                },
                                onDelete: {
                                    delete(id: action.id)
                                }
                            )
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(action.title)
                                    .font(.body)
                                Text(action.prompt)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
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
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Actions")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    showingNewSheet = true
                } label: {
                    Label("New Action", systemImage: "plus")
                }
                .accessibilityIdentifier("mosaico-actions-add-button")
            }
        }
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
    @State private var title: String
    @State private var actionID: String
    @State private var hasCustomID: Bool
    @State private var prompt: String
    @State private var showPreview = false
    @State private var previewWithSelection = ""
    @State private var previewWithoutSelection = ""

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
        self._actionID = State(initialValue: action?.id ?? "")
        self._hasCustomID = State(initialValue: action != nil)
        self._prompt = State(
            initialValue: action?.prompt
                ?? "Read {path} and expand related concepts, adding subpages with links.\n{{#selection}}\n\nSelected text (offset={selection_offset}):\n> {selection}\n{{/selection}}"
        )
    }

    private var normalizedID: String {
        let raw = actionID.trimmingCharacters(in: .whitespacesAndNewlines)
        return raw.isEmpty ? MosaicoActionDefinition.slugify(title) : MosaicoActionDefinition.slugify(raw)
    }

    private var canSave: Bool {
        !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !existingIDs.contains(normalizedID)
    }

    public var body: some View {
        Form {
            Section("Action") {
                TextField("Title (e.g. Expand, Reflect, Check)", text: $title)
                    .onChange(of: title) { _, newTitle in
                        if !hasCustomID {
                            actionID = MosaicoActionDefinition.slugify(newTitle)
                        }
                    }
                    .accessibilityIdentifier("mosaico-action-title-field")

                TextField("Action ID", text: $actionID)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .onChange(of: actionID) { _, newValue in
                        if newValue != MosaicoActionDefinition.slugify(title) {
                            hasCustomID = true
                        }
                    }
                    .accessibilityIdentifier("mosaico-action-id-field")
            }

            Section {
                TextEditor(text: $prompt)
                    .font(.footnote.monospaced())
                    .frame(minHeight: 140)
                    .accessibilityIdentifier("mosaico-action-prompt-editor")

                Menu {
                    Button("Note Path ({path})") {
                        insertToken("{path}")
                    }
                    Button("Optional Selection Block ({{#selection}}…{{/selection}})") {
                        insertToken("\n{{#selection}}\n\nSelected text (offset={selection_offset}):\n> {selection}\n{{/selection}}")
                    }
                    Button("Selection Offset ({selection_offset})") {
                        insertToken("{selection_offset}")
                    }
                    Button("Inline Question ({ask:…})") {
                        insertToken("{ask:What do you want the agent to do with this?}")
                    }
                } label: {
                    Label("Insert Placeholder", systemImage: "curlybraces")
                }
                .accessibilityIdentifier("mosaico-action-insert-placeholder-menu")
            } header: {
                Text("Prompt Template")
            }

            Section {
                DisclosureGroup("Test Rendered Prompt", isExpanded: $showPreview) {
                    VStack(alignment: .leading, spacing: 10) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("With selection")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                            Text(previewWithSelection.isEmpty ? "…" : previewWithSelection)
                                .font(.caption.monospaced())
                        }
                        Divider()
                        VStack(alignment: .leading, spacing: 4) {
                            Text("No selection")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                            Text(previewWithoutSelection.isEmpty ? "…" : previewWithoutSelection)
                                .font(.caption.monospaced())
                        }
                    }
                    .padding(.vertical, 4)
                }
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
        .navigationTitle(originalAction == nil ? "New Action" : title.isEmpty ? "Edit Action" : title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let onCancel {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", action: onCancel)
                }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") {
                    let saved = MosaicoActionDefinition(
                        id: normalizedID,
                        title: title.trimmingCharacters(in: .whitespacesAndNewlines),
                        prompt: prompt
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
        .task(id: "\(showPreview)|\(prompt)") {
            guard showPreview else { return }
            let sampleInputs = ["ask_0": "is this true?"]
            previewWithSelection = await MosaicoActionsStore.previewAction(
                prompt: prompt,
                path: "/projects/example",
                selection: "Hello world",
                selectionOffset: 15,
                inputs: sampleInputs,
                context: context
            ) ?? ""
            previewWithoutSelection = await MosaicoActionsStore.previewAction(
                prompt: prompt,
                path: "/projects/example",
                selection: nil,
                selectionOffset: nil,
                inputs: sampleInputs,
                context: context
            ) ?? ""
        }
    }

    private func insertToken(_ token: String) {
        prompt.append(token)
    }
}
