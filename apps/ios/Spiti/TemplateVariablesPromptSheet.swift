import SwiftUI

/// Native SwiftUI prompt sheet collecting free-text values for a `type: template` note's `vars:`.
/// Dismissing or pressing Esc aborts atomically before any note draft or file is created.
struct TemplateVariablesPromptSheet: View {
    let request: TemplateLaunchRequest
    let initialValues: [String: String]
    let onCancel: () -> Void
    let onSubmit: ([String: String]) -> Void

    @State private var values: [String: String]
    @FocusState private var focusedVariableID: String?

    init(
        request: TemplateLaunchRequest,
        initialValues: [String: String] = [:],
        onCancel: @escaping () -> Void,
        onSubmit: @escaping ([String: String]) -> Void
    ) {
        self.request = request
        self.initialValues = initialValues
        self.onCancel = onCancel
        self.onSubmit = onSubmit

        var seed: [String: String] = [:]
        for variable in request.variables {
            seed[variable.name] = initialValues[variable.name] ?? variable.defaultValue ?? ""
        }
        _values = State(initialValue: seed)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    ForEach(Array(request.variables.enumerated()), id: \.element.id) { index, variable in
                        let isLast = index == request.variables.count - 1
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
                                    focusedVariableID = request.variables[index + 1].id
                                }
                            }
                            .accessibilityIdentifier("template-var-field-\(variable.id)")
                        }
                    }
                } header: {
                    Text("Variables")
                }
            }
            .navigationTitle(request.displayName)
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
                if focusedVariableID == nil, let first = request.variables.first {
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

    let initialVariables: [TemplateVariable]
    let isReadOnly: Bool
    let onSave: ([TemplateVariable]) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var variables: [TemplateVariable]
    @State private var navigationPath: [Destination] = []

    init(
        variables: [TemplateVariable],
        isReadOnly: Bool = false,
        onSave: @escaping ([TemplateVariable]) -> Void
    ) {
        self.initialVariables = variables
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
                        ForEach(variables) { variable in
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
                            variables.move(fromOffsets: source, toOffset: destination)
                            onSave(variables)
                        }
                        .onDelete { offsets in
                            guard !isReadOnly else { return }
                            variables.remove(atOffsets: offsets)
                            onSave(variables)
                        }
                    } header: {
                        Text("Prompt Variables")
                    }
                }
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
                            variables.append(newVar)
                            onSave(variables)
                        },
                        onDelete: nil
                    )
                case .edit(let variable):
                    TemplateVariableDetailForm(
                        existing: variable,
                        existingNames: Set(variables.map(\.id)).subtracting([variable.id]),
                        isReadOnly: isReadOnly,
                        onSave: { updated in
                            if let idx = variables.firstIndex(where: { $0.id == variable.id }) {
                                variables[idx] = updated
                                onSave(variables)
                            }
                        },
                        onDelete: {
                            variables.removeAll { $0.id == variable.id }
                            onSave(variables)
                        }
                    )
                }
            }
        }
        .accessibilityIdentifier("template-vars-editor-sheet")
    }
}

/// Pushed native `Form` editor for a single `TemplateVariable` inside `TemplateVariablesEditorSheet`.
struct TemplateVariableDetailForm: View {
    let existing: TemplateVariable?
    let existingNames: Set<String>
    let isReadOnly: Bool
    let onSave: (TemplateVariable) -> Void
    let onDelete: (() -> Void)?

    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var label: String
    @State private var defaultValue: String

    init(
        existing: TemplateVariable?,
        existingNames: Set<String>,
        isReadOnly: Bool = false,
        onSave: @escaping (TemplateVariable) -> Void,
        onDelete: (() -> Void)? = nil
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
        !trimmedName.isEmpty && existingNames.contains(trimmedName.lowercased())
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
                        onDelete()
                        dismiss()
                    }
                    .accessibilityIdentifier("template-var-detail-delete")
                }
            }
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
                        onSave(built)
                        dismiss()
                    }
                    .disabled(!isNameValid)
                    .accessibilityIdentifier("template-var-detail-save")
                }
            }
        }
    }
}
