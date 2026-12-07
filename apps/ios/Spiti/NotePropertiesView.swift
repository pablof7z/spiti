import SwiftUI

struct NotePropertiesView: View {
    enum Change {
        case save(key: String, value: String, renaming: String?)
        case remove(key: String)
        case setPerson(field: NoteDocument.PersonField, reference: String?)
        case setDueDate(String?)
        case setIcon(String?)

        func applying(to source: String) throws -> String {
            let document = NoteDocument(source)
            switch self {
            case .save(let key, let value, let previous):
                return try document.settingProperty(key: key, value: value, renaming: previous)
            case .remove(let key):
                return try document.removingProperty(key: key)
            case .setPerson(let field, let reference):
                return try document.settingPerson(field, reference: reference)
            case .setDueDate(let isoDate):
                return try document.settingDueDate(isoDate)
            case .setIcon(let icon):
                return try document.settingIcon(icon)
            }
        }
    }

    let source: String
    let roster: HouseholdRoster?
    let onChange: (Change) throws -> Void

    @State private var draft: PropertyDraft?
    @State private var showsIconEditor = false
    @State private var issue: String?

    private struct PropertyDraft: Identifiable {
        let id = UUID()
        var property: NoteDocument.Property?
    }

    var body: some View {
        let document = NoteDocument(source)
        Form {
            if document.canEditProperties {
                Section {
                    Button { showsIconEditor = true } label: {
                        LabeledContent("Icon", value: document.icon ?? "Choose Emoji")
                    }
                    .accessibilityIdentifier("note-icon-property")
                }
                dueDateSection(document)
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
        .sheet(isPresented: $showsIconEditor) {
            NoteIconEditor(icon: document.icon, onSave: { try onChange(.setIcon($0)) })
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

    private func dueDateSection(_ document: NoteDocument) -> some View {
        Section {
            if !document.canEditDueDate {
                LabeledContent("Due date", value: "Preserved")
            } else {
                let hasDue = document.dueDate != nil
                Toggle("Due date", isOn: Binding(
                    get: { hasDue },
                    set: { enabled in
                        if enabled {
                            apply(.setDueDate(NoteDocument.formatISODate(Date())))
                        } else {
                            apply(.setDueDate(nil))
                        }
                    }
                ))
                .accessibilityIdentifier("due-date-toggle")

                if let currentDue = document.dueDate {
                    DatePicker(
                        "Date",
                        selection: Binding(
                            get: { currentDue },
                            set: { apply(.setDueDate(NoteDocument.formatISODate($0))) }
                        ),
                        displayedComponents: .date
                    )
                    .accessibilityIdentifier("due-date-picker")
                }
            }
        } footer: {
            Text("Entries due within 7 days appear on Home.")
                .foregroundStyle(.secondary)
        }
    }

    private func peopleSection(_ document: NoteDocument) -> some View {
        Section {
            person(.createdBy, reference: document.createdBy, editable: document.canEditPerson(.createdBy))
            person(.assignedTo, reference: document.assignedTo, editable: document.canEditPerson(.assignedTo))
        } footer: {
            if roster == nil {
                Text("Connect to sync the household member list.").foregroundStyle(.secondary)
            } else if roster?.choices.isEmpty == true {
                Text("No household members are available to select.").foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private func person(_ field: NoteDocument.PersonField, reference: String?, editable: Bool) -> some View {
        let canClear = field == .assignedTo && reference != nil
        let member = reference.flatMap { roster?.member(for: $0) }
        let label = reference.map(personLabel) ?? "Not set"

        if !editable {
            LabeledContent(field.rawValue, value: "Preserved")
        } else if roster?.choices.isEmpty == false || canClear {
            let selected = if let roster, let member, member.active {
                Optional(member.reference(in: roster))
            } else {
                reference
            }
            Picker(field.rawValue, selection: Binding(
                get: { selected },
                set: { value in
                    guard value != selected, value != nil || canClear else { return }
                    apply(.setPerson(field: field, reference: value))
                }
            )) {
                if selected == nil || canClear {
                    Text("Not set").tag(String?.none)
                }
                if let selected, member?.active != true {
                    Text(label).tag(Optional(selected))
                }
                if let roster {
                    ForEach(roster.choices) { choice in
                        Text(choice.choiceLabel(in: roster)).tag(Optional(choice.reference(in: roster)))
                    }
                }
            }
            .pickerStyle(.menu)
            .accessibilityIdentifier(field == .createdBy ? "created-by-picker" : "assigned-to-picker")
        } else {
            LabeledContent(field.rawValue, value: label)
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
                                .foregroundStyle(.secondary)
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
            }
        } footer: {
            if document.hasUnsupportedProperties {
                Text("The note also contains properties in another format. Their original text is preserved.")
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func apply(_ change: Change) {
        do { try onChange(change) }
        catch { issue = error.localizedDescription }
    }
}

private struct NoteIconEditor: View {
    let onSave: (String?) throws -> Void
    @Environment(\.dismiss) private var dismiss
    @ScaledMetric(relativeTo: .title2) private var tileSize = 44.0
    @State private var value: String
    @State private var issue: String?

    init(icon: String?, onSave: @escaping (String?) throws -> Void) {
        self.onSave = onSave
        _value = State(initialValue: icon ?? "")
    }

    var body: some View {
        let emoji = value.trimmingCharacters(in: .whitespacesAndNewlines)
        NavigationStack {
            Form {
                Section {
                    TextField("Emoji", text: $value)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("note-emoji-field")
                } footer: {
                    Text("Use a suggestion or your emoji keyboard.")
                }
                Section("Suggestions") {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: tileSize))]) {
                        ForEach(["🏠", "🏗️", "📦", "🛠️", "🛒", "📅", "⭐", "📌", "👤", "✅", "💡", "❤️"], id: \.self) { icon in
                            Button { value = icon } label: {
                                Text(icon)
                                    .font(.title2)
                                    .frame(minWidth: tileSize, minHeight: tileSize)
                            }
                            .buttonStyle(.borderless)
                            .accessibilityAddTraits(emoji == icon ? .isSelected : [])
                        }
                    }
                }
                if !value.isEmpty {
                    Button("Clear Icon") { value = "" }
                }
                if let issue {
                    Text(issue).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Icon")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        do {
                            try onSave(emoji.isEmpty ? nil : emoji)
                            dismiss()
                        } catch {
                            issue = error.localizedDescription
                        }
                    }
                    .disabled(!emoji.isEmpty && !NoteDocument.isEmoji(emoji))
                }
            }
        }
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
                Section("Key") {
                    TextField("Property name", text: $key)
                        .accessibilityIdentifier("property-key")
                    if property == nil {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(["phone", "email", "role", "address", "company"], id: \.self) { suggestion in
                                    Button(suggestion) {
                                        key = suggestion
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                                }
                            }
                            .padding(.vertical, 2)
                        }
                    }
                }
                Section("Value") {
                    TextField("Property value", text: $value, axis: .vertical)
                        .lineLimit(2...8)
                        .accessibilityIdentifier("property-value")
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
