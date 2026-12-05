import SwiftUI

struct NotePropertiesView: View {
    enum Change {
        case save(key: String, value: String, renaming: String?)
        case remove(key: String)
        case setPerson(field: NoteDocument.PersonField, reference: String?)

        func applying(to source: String) throws -> String {
            let document = NoteDocument(source)
            switch self {
            case .save(let key, let value, let previous):
                return try document.settingProperty(key: key, value: value, renaming: previous)
            case .remove(let key):
                return try document.removingProperty(key: key)
            case .setPerson(let field, let reference):
                return try document.settingPerson(field, reference: reference)
            }
        }
    }

    let source: String
    let roster: HouseholdRoster?
    let onChange: (Change) throws -> Void

    @State private var draft: PropertyDraft?
    @State private var issue: String?

    private struct PropertyDraft: Identifiable {
        let id = UUID()
        var property: NoteDocument.Property?
    }

    var body: some View {
        let document = NoteDocument(source)
        Form {
            if document.canEditProperties {
                peopleSection(document)
                customSection(document)
            } else {
                ContentUnavailableView(
                    "Properties unavailable",
                    systemImage: "doc.text",
                    description: Text("This note’s frontmatter format can’t be safely edited here. The original text is available in the note.")
                        .foregroundStyle(.primary)
                )
            }
        }
        .navigationTitle("Properties")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $draft) { draft in
            PropertyEditor(property: draft.property, onChange: onChange)
        }
        .alert("Couldn’t change property", isPresented: Binding(
            get: { issue != nil },
            set: { if !$0 { issue = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(issue ?? "")
        }
    }

    private func peopleSection(_ document: NoteDocument) -> some View {
        Section {
            person(.createdBy, reference: document.createdBy, editable: document.canEditPerson(.createdBy))
            person(.assignedTo, reference: document.assignedTo, editable: document.canEditPerson(.assignedTo))
        } footer: {
            if roster == nil {
                Text("Connect to sync the household member list.").foregroundStyle(HighContrastTint.secondaryText)
            } else if roster?.choices.isEmpty == true {
                Text("No household members are available to select.").foregroundStyle(HighContrastTint.secondaryText)
            }
        }
    }

    @ViewBuilder
    private func person(_ field: NoteDocument.PersonField, reference: String?, editable: Bool) -> some View {
        let canClear = field == .assignedTo && reference != nil
        let member = reference.flatMap { roster?.member(for: $0) }
        let label = reference.map(personLabel) ?? "Not set"

        if !editable {
            LabeledContent(field.rawValue) {
                Text("Preserved").foregroundStyle(HighContrastTint.secondaryText)
            }
        } else if roster?.choices.isEmpty == false || canClear {
            Menu {
                if let roster {
                    ForEach(roster.choices) { choice in
                        Button {
                            apply(.setPerson(field: field, reference: choice.reference(in: roster)))
                        } label: {
                            if choice.id == member?.id {
                                Label(choice.choiceLabel(in: roster), systemImage: "checkmark")
                            } else {
                                Text(choice.choiceLabel(in: roster))
                            }
                        }
                    }
                }
                if canClear {
                    Button("Clear assignment") { apply(.setPerson(field: field, reference: nil)) }
                }
            } label: {
                LabeledContent(field.rawValue) {
                    HStack(spacing: 6) {
                        Text(label).foregroundStyle(HighContrastTint.secondaryText)
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(HighContrastTint.secondaryText)
                            .accessibilityHidden(true)
                    }
                }
                .foregroundStyle(.primary)
                .contentShape(Rectangle())
            }
            .tint(.primary)
            .accessibilityLabel(field.rawValue)
            .accessibilityValue(label)
        } else {
            LabeledContent(field.rawValue) {
                Text(label).foregroundStyle(HighContrastTint.secondaryText)
            }
        }
    }

    private func personLabel(_ reference: String) -> String {
        if let roster, let member = roster.member(for: reference) {
            let name = member.choiceLabel(in: roster)
            return member.active ? name : "\(name) (former member)"
        }
        return HouseholdMember.fallbackName(for: reference)
    }

    private func customSection(_ document: NoteDocument) -> some View {
        Section {
            ForEach(document.customProperties) { property in
                Button {
                    draft = PropertyDraft(property: property)
                } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(property.key)
                            .font(.body.weight(.medium))
                            .foregroundStyle(.primary)
                        if !property.value.isEmpty {
                            Text(property.value)
                                .font(.subheadline)
                                .foregroundStyle(HighContrastTint.secondaryText)
                                .lineLimit(2)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityElement(children: .combine)
                .swipeActions(allowsFullSwipe: false) {
                    Button("Delete", role: .destructive) { apply(.remove(key: property.key)) }
                }
            }

            Button {
                draft = PropertyDraft()
            } label: {
                Label("Add Property", systemImage: "plus")
                    .foregroundStyle(HighContrastTint.linkText)
            }
            .tint(HighContrastTint.linkText)
        } footer: {
            if document.hasUnsupportedProperties {
                Text("The note also contains properties in another format. Their original text is preserved.")
                    .foregroundStyle(HighContrastTint.secondaryText)
            }
        }
    }

    private func apply(_ change: Change) {
        do { try onChange(change) }
        catch { issue = error.localizedDescription }
    }
}

private struct PropertyEditor: View {
    let property: NoteDocument.Property?
    let onChange: (NotePropertiesView.Change) throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var key: String
    @State private var value: String
    @State private var issue: String?

    init(property: NoteDocument.Property?, onChange: @escaping (NotePropertiesView.Change) throws -> Void) {
        self.property = property
        self.onChange = onChange
        _key = State(initialValue: property?.key ?? "")
        _value = State(initialValue: property?.value ?? "")
    }

    private var canSave: Bool {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains(where: \.isNewline) else { return false }
        if let property {
            return key != property.key || value != property.value
        }
        return true
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Property name", text: $key)
                        .accessibilityIdentifier("property-key")
                } header: {
                    Text("Key").foregroundStyle(Color(.label))
                }
                Section {
                    TextField("Property value", text: $value, axis: .vertical)
                        .lineLimit(2...8)
                        .accessibilityIdentifier("property-value")
                } header: {
                    Text("Value").foregroundStyle(Color(.label))
                }
                if let property {
                    Button("Delete Property", role: .destructive) {
                        apply(.remove(key: property.key))
                    }
                }
            }
            .navigationTitle(property == nil ? "Add Property" : "Edit Property")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { apply(.save(key: key, value: value, renaming: property?.key)) }
                        .disabled(!canSave)
                }
            }
            .alert("Couldn’t change property", isPresented: Binding(
                get: { issue != nil },
                set: { if !$0 { issue = nil } }
            )) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(issue ?? "")
            }
        }
    }

    private func apply(_ change: NotePropertiesView.Change) {
        do {
            try onChange(change)
            dismiss()
        } catch {
            issue = error.localizedDescription
        }
    }
}
