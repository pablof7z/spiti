import SwiftUI
import SpitiDesignSystem
import SpitiCore

struct TemplateChoice: Identifiable {
    let logicalPath: CanonicalLogicalPath
    let title: String
    let label: String
    let displayPath: String

    var id: CanonicalLogicalPath { logicalPath }

    static func options(from templates: [TemplateSummary]) -> [Self] {
        let counts = Dictionary(grouping: templates) { $0.title.lowercased() }.mapValues(\.count)
        return templates.map { template in
            let duplicateTitle = (counts[template.title.lowercased()] ?? 0) > 1
            let label = duplicateTitle ? "\(template.title) (\(template.displayPath))" : template.title
            return TemplateChoice(
                logicalPath: template.logicalPath,
                title: template.title,
                label: label,
                displayPath: template.displayPath
            )
        }
        .sorted { lhs, rhs in
            let order = lhs.label.localizedCaseInsensitiveCompare(rhs.label)
            if order != .orderedSame { return order == .orderedAscending }
            return lhs.displayPath.localizedCaseInsensitiveCompare(rhs.displayPath) == .orderedAscending
        }
    }
}

/// Native SwiftUI prompt sheet collecting free-text values for a `type: template` note's `vars:`.
/// Dismissing or pressing Esc aborts atomically before any note draft or file is created.
struct TemplateVariablesPromptSheet: View {
    let title: String
    let variables: [TemplateVariable]
    let onCancel: () -> Void
    let onSubmit: ([String: String]) -> Void

    @State private var values: [String: String]
    @FocusState private var focusedVariableID: String?

    init(
        title: String,
        variables: [TemplateVariable],
        initialValues: [String: String],
        onCancel: @escaping () -> Void,
        onSubmit: @escaping ([String: String]) -> Void
    ) {
        self.title = title
        self.variables = variables
        self.onCancel = onCancel
        self.onSubmit = onSubmit

        _values = State(initialValue: initialValues)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    ForEach(Array(variables.enumerated()), id: \.element.id) { index, variable in
                        let isLast = index == variables.count - 1
                        VStack(alignment: .leading, spacing: 4) {
                            Text(variable.displayLabel)
                                .font(.subheadline)
                                .accessibilityHidden(true)
                            TextField(
                                variable.displayLabel,
                                text: binding(for: variable.name),
                                prompt: Text(variable.displayLabel)
                            )
                            .focused($focusedVariableID, equals: variable.id)
                            .submitLabel(isLast ? .done : .next)
                            .onSubmit {
                                if isLast {
                                    commitSubmit()
                                } else {
                                    focusedVariableID = variables[index + 1].id
                                }
                            }
                            .accessibilityIdentifier("template-var-field-\(variable.id)")
                        }
                    }
                } header: {
                    Text("Variables")
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", role: .cancel, action: onCancel)
                        .keyboardShortcut(.cancelAction)
                        .accessibilityIdentifier("template-vars-cancel-button")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Create", action: commitSubmit)
                        .accessibilityIdentifier("template-vars-create-button")
                }
            }
            .onAppear {
                if focusedVariableID == nil, let first = variables.first {
                    DispatchQueue.main.async {
                        focusedVariableID = first.id
                    }
                }
            }
        }
        .accessibilityIdentifier("template-vars-prompt-sheet")
    }

    private func binding(for name: String) -> Binding<String> {
        Binding(
            get: { values[name] ?? "" },
            set: { values[name] = $0 }
        )
    }

    private func commitSubmit() {
        onSubmit(values)
    }
}

/// Native SwiftUI sheet for authoring, reordering, and deleting frontmatter `vars:` on a `type: template` note.
struct TemplateVariablesEditorSheet: View {
    enum Destination: Hashable {
        case create
        case edit(TemplateVariable)
    }

    let isReadOnly: Bool
    let onSave: (_ updated: [TemplateVariable], _ previous: [TemplateVariable]) throws -> [TemplateVariable]

    @Environment(\.dismiss) private var dismiss
    @State private var variables: [TemplateVariable]
    @State private var navigationPath: [Destination] = []
    @State private var saveIssue: String?

    init(
        variables: [TemplateVariable],
        isReadOnly: Bool = false,
        onSave: @escaping ([TemplateVariable], [TemplateVariable]) throws -> [TemplateVariable]
    ) {
        self.isReadOnly = isReadOnly
        self.onSave = onSave
        _variables = State(initialValue: variables)
    }

    var body: some View {
        NavigationStack(path: $navigationPath) {
            List {
                if variables.isEmpty {
                    Section {
                        Text("No prompt variables yet. Add a variable to prompt for values when creating a note from this template.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                } else {
                    Section {
                        ForEach(variables, id: \.id) { variable in
                            NavigationLink(value: Destination.edit(variable)) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(variable.displayLabel)
                                        .font(.body)
                                    HStack(spacing: 6) {
                                        Text("{{\(variable.name)}}")
                                            .font(.caption.monospaced())
                                            .foregroundStyle(.secondary)
                                        if let defaultValue = variable.defaultValue {
                                            Text("· \(defaultValue)")
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                        }
                                    }
                                }
                            }
                            .accessibilityIdentifier("template-var-row-\(variable.id)")
                        }
                        .onMove { source, destination in
                            guard !isReadOnly else { return }
                            updateList { $0.move(fromOffsets: source, toOffset: destination) }
                        }
                        .onDelete { offsets in
                            guard !isReadOnly else { return }
                            updateList { $0.remove(atOffsets: offsets) }
                        }
                    } header: {
                        Text("Prompt Variables")
                    }
                }
            }
            .alert("Couldn’t Save Variables", isPresented: Binding(
                get: { saveIssue != nil },
                set: { if !$0 { saveIssue = nil } }
            )) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(saveIssue ?? "")
            }
            .listStyle(.insetGrouped)
            .navigationTitle("Template Variables")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                        .accessibilityIdentifier("template-vars-editor-done")
                }
                if !isReadOnly {
                    ToolbarItemGroup(placement: .topBarTrailing) {
                        if !variables.isEmpty {
                            EditButton()
                        }
                        Button {
                            navigationPath.append(.create)
                        } label: {
                            Label("Add Variable", systemImage: "plus")
                        }
                        .accessibilityIdentifier("template-vars-editor-add")
                    }
                }
            }
            .navigationDestination(for: Destination.self) { destination in
                switch destination {
                case .create:
                    TemplateVariableDetailForm(
                        existing: nil,
                        existingNames: Set(variables.map(\.id)),
                        isReadOnly: isReadOnly,
                        onSave: { newVar in
                            try save(variables + [newVar])
                        },
                        onDelete: nil
                    )
                case .edit(let variable):
                    TemplateVariableDetailForm(
                        existing: variable,
                        existingNames: Set(variables.map(\.id)).subtracting([variable.id]),
                        isReadOnly: isReadOnly,
                        onSave: { updated in
                            try save(variables.map { $0.id == variable.id ? updated : $0 })
                        },
                        onDelete: {
                            try save(variables.filter { $0.id != variable.id })
                        }
                    )
                }
            }
        }
        .accessibilityIdentifier("template-vars-editor-sheet")
    }
    private func save(_ updated: [TemplateVariable]) throws {
        variables = try onSave(updated, variables)
    }

    private func updateList(_ update: (inout [TemplateVariable]) -> Void) {
        var updated = variables
        update(&updated)
        do {
            try save(updated)
        } catch {
            saveIssue = error.localizedDescription
        }
    }

}

/// Pushed native `Form` editor for a single `TemplateVariable` inside `TemplateVariablesEditorSheet`.
struct TemplateVariableDetailForm: View {
    let existing: TemplateVariable?
    let existingNames: Set<String>
    let isReadOnly: Bool
    let onSave: (TemplateVariable) throws -> Void
    let onDelete: (() throws -> Void)?

    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var label: String
    @State private var defaultValue: String
    @State private var saveIssue: String?

    init(
        existing: TemplateVariable?,
        existingNames: Set<String>,
        isReadOnly: Bool = false,
        onSave: @escaping (TemplateVariable) throws -> Void,
        onDelete: (() throws -> Void)? = nil
    ) {
        self.existing = existing
        self.existingNames = existingNames
        self.isReadOnly = isReadOnly
        self.onSave = onSave
        self.onDelete = onDelete
        _name = State(initialValue: existing?.name ?? "")
        _label = State(initialValue: existing?.label ?? "")
        _defaultValue = State(initialValue: existing?.defaultValue ?? "")
    }

    private var trimmedName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var isDuplicate: Bool {
        TemplateVariable.identifier(for: trimmedName).map(existingNames.contains) ?? false
    }

    private var isNameValid: Bool {
        TemplateVariable.isValidName(trimmedName) && !isDuplicate
    }

    var body: some View {
        Form {
            Section {
                TextField("Variable name", text: $name, prompt: Text("e.g. topic"))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .disabled(isReadOnly)
                    .accessibilityIdentifier("template-var-detail-name")

                if !trimmedName.isEmpty && !TemplateVariable.isValidName(trimmedName) {
                    Text("Use letters, numbers, underscores, or hyphens.")
                        .font(.caption)
                        .foregroundStyle(.red)
                } else if isDuplicate {
                    Text("A variable with this name already exists.")
                        .font(.caption)
                        .foregroundStyle(.red)
                }

                TextField("Prompt label", text: $label, prompt: Text("Optional human label"))
                    .disabled(isReadOnly)
                    .accessibilityIdentifier("template-var-detail-label")

                TextField("Default value", text: $defaultValue, prompt: Text("Optional, e.g. {{date}}"))
                    .disabled(isReadOnly)
                    .accessibilityIdentifier("template-var-detail-default")
            } footer: {
                if !trimmedName.isEmpty, TemplateVariable.isValidName(trimmedName) {
                    Text("Use {{\(trimmedName)}} in the template title, body, or properties.")
                }
            }

            if !isReadOnly, let onDelete {
                Section {
                    Button("Delete Variable", role: .destructive) {
                        saveAndDismiss(onDelete)
                    }
                    .accessibilityIdentifier("template-var-detail-delete")
                }
            }
        }
        .alert("Couldn’t Save Variable", isPresented: Binding(
            get: { saveIssue != nil },
            set: { if !$0 { saveIssue = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(saveIssue ?? "")
        }
        .navigationTitle(existing == nil ? "New Variable" : "Edit Variable")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !isReadOnly {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        let built = TemplateVariable(
                            name: trimmedName,
                            label: label,
                            defaultValue: defaultValue
                        )
                        saveAndDismiss { try onSave(built) }
                    }
                    .disabled(!isNameValid)
                    .accessibilityIdentifier("template-var-detail-save")
                }
            }
        }
    }
    private func saveAndDismiss(_ save: () throws -> Void) {
        do {
            try save()
            dismiss()
        } catch {
            saveIssue = error.localizedDescription
        }
    }

}
