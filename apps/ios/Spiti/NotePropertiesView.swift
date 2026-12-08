import SwiftUI

enum ContactMessagingURL {
    static func normalizedPhone(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        var result = ""
        for ch in trimmed {
            if ch.isNumber {
                result.append(ch)
            } else if ch == "+" && result.isEmpty {
                result.append(ch)
            }
        }
        return result
    }

    static func call(phone: String) -> URL? {
        let normalized = normalizedPhone(phone)
        guard normalized.contains(where: \.isNumber) else { return nil }
        return URL(string: "tel:\(normalized)")
    }

    static func whatsApp(phone: String) -> URL? {
        let digits = normalizedPhone(phone).filter(\.isNumber)
        guard !digits.isEmpty else { return nil }
        return URL(string: "https://wa.me/\(digits)")
    }

    static func viber(phone: String) -> URL? {
        let normalized = normalizedPhone(phone)
        guard normalized.contains(where: \.isNumber) else { return nil }
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        guard let encoded = normalized.addingPercentEncoding(withAllowedCharacters: allowed) else { return nil }
        return URL(string: "viber://chat?number=\(encoded)")
    }

    static func sms(phone: String) -> URL? {
        let normalized = normalizedPhone(phone)
        guard normalized.contains(where: \.isNumber) else { return nil }
        return URL(string: "sms:\(normalized)")
    }

    static func email(_ raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.contains("@") else { return nil }
        return URL(string: "mailto:\(trimmed)")
    }

    static func web(_ raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.lowercased().hasPrefix("http://") || trimmed.lowercased().hasPrefix("https://") {
            return URL(string: trimmed)
        }
        if trimmed.contains(".") && !trimmed.contains(" ") {
            return URL(string: "https://\(trimmed)")
        }
        return nil
    }
}

enum NotePropertiesView {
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
}

private enum PropertyValueKind: Equatable {
    case due
    case person(NoteDocument.PersonField)
    case phone
    case email
    case url
    case text

    static func classify(key: String, value: String = "") -> PropertyValueKind {
        let normalized = key.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if normalized == "due" {
            return .due
        }
        if normalized == "created by" {
            return .person(.createdBy)
        }
        if normalized == "assigned to" {
            return .person(.assignedTo)
        }
        if ["phone", "mobile", "tel", "telephone", "cell"].contains(normalized) {
            return .phone
        }
        if ["email", "mail"].contains(normalized) {
            return .email
        }
        if ["url", "website", "link"].contains(normalized)
            || value.lowercased().hasPrefix("http://")
            || value.lowercased().hasPrefix("https://") {
            return .url
        }
        return .text
    }

    var systemImage: String {
        switch self {
        case .due: return "calendar"
        case .person: return "person"
        case .phone: return "phone"
        case .email: return "envelope"
        case .url: return "link"
        case .text: return "text.alignleft"
        }
    }

    static func iconName(forKey key: String, value: String = "") -> String {
        let normalized = key.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch normalized {
        case "role", "company", "organization", "org", "trade", "specialty", "profession", "job":
            return "briefcase"
        case "address", "location", "city":
            return "mappin.and.ellipse"
        case "status", "category":
            return "tag"
        case "birthday":
            return "gift"
        default:
            return classify(key: key, value: value).systemImage
        }
    }
}

private struct InlinePropertiesHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        let next = nextValue()
        if next > 0 { value = next }
    }
}

struct InlinePropertiesPanel: View {
    let source: String
    let roster: HouseholdRoster?
    let isContact: Bool
    let onChange: (NotePropertiesView.Change) throws -> Void
    let onHide: () -> Void
    var onHeightChange: ((CGFloat) -> Void)? = nil

    @Environment(\.openURL) private var openURL
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .subheadline) private var keyColumnWidth: CGFloat = 112

    @State private var isAddingProperty = false
    @State private var draftKey = ""
    @State private var draftValue = ""
    @State private var draftDate = Date()
    @State private var pendingDeleteTitle: String?
    @State private var pendingDeleteAction: (() -> Void)?
    @State private var issue: String?
    @FocusState private var focusedDraftField: DraftFocus?

    private enum DraftFocus: Hashable {
        case key
        case value
    }

    private enum DisplayRow: Identifiable {
        case due
        case person(NoteDocument.PersonField)
        case custom(NoteDocument.Property)

        var id: String {
            switch self {
            case .due: return "builtin-due"
            case .person(let field): return "builtin-\(field.rawValue.lowercased())"
            case .custom(let prop): return "custom-\(prop.id)"
            }
        }
    }

    var body: some View {
        let document = NoteDocument(source)
        let rows = orderedRows(for: document)

        VStack(alignment: .leading, spacing: 0) {
            headerBar

            if !document.canEditProperties {
                Text("This note’s frontmatter format can’t be safely edited here.")
                    .font(.footnote)
                    .foregroundStyle(HighContrastTint.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 12)
                    .padding(.bottom, 12)
            } else {
                if !rows.isEmpty {
                    Divider()
                        .padding(.horizontal, 12)
                }

                ForEach(rows) { row in
                    rowView(for: row, document: document)
                    Divider()
                        .padding(.horizontal, 12)
                }

                if isAddingProperty {
                    addPropertyDraftRow(document: document)
                } else {
                    addPropertyButton
                }

                if document.hasUnsupportedProperties {
                    Text("Other frontmatter properties are preserved in the file.")
                        .font(.caption)
                        .foregroundStyle(HighContrastTint.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 12)
                        .padding(.bottom, 10)
                }
            }
        }
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color(.secondarySystemBackground))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Color(.separator).opacity(0.45), lineWidth: 0.5)
        )
        .fixedSize(horizontal: false, vertical: true)
        .background(
            GeometryReader { proxy in
                Color.clear.preference(key: InlinePropertiesHeightKey.self, value: proxy.size.height)
            }
        )
        .onPreferenceChange(InlinePropertiesHeightKey.self) { height in
            if height > 0 {
                onHeightChange?(height)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("inline-properties-panel")
        .confirmationDialog(
            pendingDeleteTitle.map { "Delete \($0)?" } ?? "Delete property?",
            isPresented: Binding(
                get: { pendingDeleteTitle != nil },
                set: { if !$0 { pendingDeleteTitle = nil; pendingDeleteAction = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Delete", role: .destructive) {
                pendingDeleteAction?()
                pendingDeleteTitle = nil
                pendingDeleteAction = nil
            }
            Button("Cancel", role: .cancel) {}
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

    private var headerBar: some View {
        HStack(spacing: 8) {
            Label("Properties", systemImage: "list.bullet.rectangle")
                .font(.caption.weight(.semibold))
                .foregroundStyle(HighContrastTint.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Button(action: onHide) {
                Image(systemName: "chevron.up")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(HighContrastTint.secondaryText)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Hide properties")
            .accessibilityIdentifier("hide-properties-button")
        }
        .padding(.leading, 12)
        .padding(.trailing, 4)
    }

    private func orderedRows(for document: NoteDocument) -> [DisplayRow] {
        var result: [DisplayRow] = []
        let custom = document.customProperties

        if isContact {
            let priority = ["role", "phone", "mobile", "tel", "email", "company", "address", "website", "url"]
            var addedIDs: Set<String> = []
            for key in priority {
                if let prop = custom.first(where: { $0.id == key }) {
                    result.append(.custom(prop))
                    addedIDs.insert(prop.id)
                }
            }
            for prop in custom where !addedIDs.contains(prop.id) {
                result.append(.custom(prop))
            }
            if document.dueDate != nil || !document.canEditDueDate {
                result.append(.due)
            }
            if document.assignedTo != nil || !document.canEditPerson(.assignedTo) {
                result.append(.person(.assignedTo))
            }
            if document.createdBy != nil || !document.canEditPerson(.createdBy) {
                result.append(.person(.createdBy))
            }
        } else {
            if document.dueDate != nil || !document.canEditDueDate {
                result.append(.due)
            }
            if document.assignedTo != nil || !document.canEditPerson(.assignedTo) {
                result.append(.person(.assignedTo))
            }
            if document.createdBy != nil || !document.canEditPerson(.createdBy) {
                result.append(.person(.createdBy))
            }
            for prop in custom {
                result.append(.custom(prop))
            }
        }
        return result
    }

    @ViewBuilder
    private func rowView(for row: DisplayRow, document: NoteDocument) -> some View {
        switch row {
        case .due:
            dueRow(document)
        case .person(let field):
            personRow(field, document: document)
        case .custom(let property):
            InlineCustomPropertyRow(
                property: property,
                keyColumnWidth: keyColumnWidth,
                onSave: { newValue in
                    apply(.save(key: property.key, value: newValue, renaming: property.key))
                },
                onDelete: {
                    apply(.remove(key: property.key))
                }
            )
        }
    }

    private func dueRow(_ document: NoteDocument) -> some View {
        let keyLabel = propertyKeyMenu(
            title: "Due",
            systemImage: "calendar",
            canDelete: document.canEditDueDate
        ) {
            apply(.setDueDate(nil))
        }
        let valueControl = Group {
            if !document.canEditDueDate {
                Text("Preserved")
                    .font(.subheadline)
                    .foregroundStyle(HighContrastTint.secondaryText)
            } else if let currentDue = document.dueDate {
                HStack(spacing: 6) {
                    DatePicker(
                        "Due date",
                        selection: Binding(
                            get: { currentDue },
                            set: { apply(.setDueDate(NoteDocument.formatISODate($0))) }
                        ),
                        displayedComponents: .date
                    )
                    .labelsHidden()
                    .accessibilityIdentifier("due-date-picker")
                    Spacer(minLength: 0)
                }
            }
        }
        return propertyRowLayout(key: keyLabel, value: valueControl)
    }

    private func personRow(_ field: NoteDocument.PersonField, document: NoteDocument) -> some View {
        let reference = field == .createdBy ? document.createdBy : document.assignedTo
        let editable = document.canEditPerson(field)
        let canClear = reference != nil && editable
        let keyLabel = propertyKeyMenu(
            title: field.rawValue,
            systemImage: "person",
            canDelete: canClear
        ) {
            apply(.setPerson(field: field, reference: nil))
        }
        let valueControl = personPicker(field: field, reference: reference, editable: editable)
        return propertyRowLayout(key: keyLabel, value: valueControl)
    }

    @ViewBuilder
    private func personPicker(
        field: NoteDocument.PersonField,
        reference: String?,
        editable: Bool,
        onSelected: ((String?) -> Void)? = nil
    ) -> some View {
        let canClear = reference != nil
        let member = reference.flatMap { roster?.member(for: $0) }
        let label = reference.map(personLabel) ?? "Choose member"

        if !editable {
            Text("Preserved")
                .font(.subheadline)
                .foregroundStyle(HighContrastTint.secondaryText)
        } else if roster?.choices.isEmpty == false || canClear {
            let selected = if let roster, let member, member.active {
                Optional(member.reference(in: roster))
            } else {
                reference
            }
            Picker(field.rawValue, selection: Binding(
                get: { selected },
                set: { value in
                    guard value != selected else { return }
                    if let onSelected {
                        onSelected(value)
                    } else {
                        apply(.setPerson(field: field, reference: value))
                    }
                }
            )) {
                Text("Not set").tag(String?.none)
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
            .labelsHidden()
            .tint(HighContrastTint.accent)
            .frame(minHeight: 44, alignment: .leading)
            .accessibilityIdentifier(field == .createdBy ? "created-by-picker" : "assigned-to-picker")
        } else {
            Text(roster == nil ? "Sync household members to assign" : label)
                .font(.subheadline)
                .foregroundStyle(HighContrastTint.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func personLabel(_ reference: String) -> String {
        if let roster, let member = roster.member(for: reference) {
            let name = member.choiceLabel(in: roster)
            return member.active ? name : "\(name) (former member)"
        }
        return HouseholdMember.fallbackName(for: reference)
    }

    private func propertyKeyMenu(
        title: String,
        systemImage: String,
        canDelete: Bool,
        onDelete: @escaping () -> Void
    ) -> some View {
        Group {
            if canDelete {
                Button {
                    pendingDeleteTitle = title
                    pendingDeleteAction = onDelete
                } label: {
                    keyLabelContent(title: title, systemImage: systemImage)
                }
                .buttonStyle(.plain)
                .contextMenu {
                    Button(role: .destructive, action: onDelete) {
                        Label("Delete \(title)", systemImage: "trash")
                    }
                }
                .accessibilityHint("Options for \(title)")
            } else {
                keyLabelContent(title: title, systemImage: systemImage)
            }
        }
    }

    private func keyLabelContent(title: String, systemImage: String) -> some View {
        Label {
            Text(title)
                .lineLimit(typeSize.isAccessibilitySize ? 2 : 1)
                .fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: systemImage)
                .accessibilityHidden(true)
        }
        .font(.subheadline.weight(.medium))
        .foregroundStyle(HighContrastTint.secondaryText)
        .frame(minHeight: 44, alignment: .leading)
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private func propertyRowLayout<K: View, V: View>(key: K, value: V) -> some View {
        if typeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 4) {
                key
                value
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
        } else {
            HStack(alignment: .center, spacing: 10) {
                key
                    .frame(width: keyColumnWidth, alignment: .leading)
                value
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 2)
        }
    }

    private var addPropertyButton: some View {
        Button {
            draftKey = ""
            draftValue = ""
            draftDate = Date()
            isAddingProperty = true
        } label: {
            Label("Add property", systemImage: "plus")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(HighContrastTint.accent)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .padding(.horizontal, 12)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("add-property-button")
    }

    private func availableSuggestions(for document: NoteDocument) -> [String] {
        var existing = Set(document.customProperties.map(\.id))
        if document.dueDate != nil { existing.insert("due") }
        if document.assignedTo != nil { existing.insert("assigned to") }
        if document.createdBy != nil { existing.insert("created by") }

        let base = isContact
            ? ["Role", "Phone", "Email", "Company", "Address", "Website", "Due", "Assigned to", "Created by"]
            : ["Due", "Assigned to", "Created by", "Status", "Role", "Phone", "Email"]
        return base.filter { !existing.contains($0.lowercased()) }
    }

    private func addPropertyDraftRow(document: NoteDocument) -> some View {
        let suggestions = availableSuggestions(for: document)
        let kind = PropertyValueKind.classify(key: draftKey, value: draftValue)
        let trimmedKey = draftKey.trimmingCharacters(in: .whitespacesAndNewlines)

        return VStack(alignment: .leading, spacing: 8) {
            if !suggestions.isEmpty {
                TagFlowLayout(spacing: 6) {
                    ForEach(suggestions, id: \.self) { suggestion in
                        let isSelected = trimmedKey.caseInsensitiveCompare(suggestion) == .orderedSame
                        Button {
                            selectSuggestion(suggestion)
                        } label: {
                            Text(suggestion)
                                .font(.caption.weight(.medium))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 8)
                                .background(
                                    Capsule()
                                        .fill(isSelected ? HighContrastTint.accent : Color(.tertiarySystemFill))
                                )
                                .foregroundStyle(isSelected ? Color.white : Color(.label))
                        }
                        .buttonStyle(.plain)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                        .accessibilityIdentifier("property-suggestion-\(suggestion.lowercased().replacingOccurrences(of: " ", with: "-"))")
                    }
                }
                .padding(.horizontal, 12)
            }

            let keyField = TextField("Property", text: $draftKey)
                .font(.subheadline.weight(.medium))
                .textInputAutocapitalization(.words)
                .autocorrectionDisabled()
                .submitLabel(.next)
                .focused($focusedDraftField, equals: .key)
                .onSubmit {
                    if kind == .due {
                        apply(.setDueDate(NoteDocument.formatISODate(draftDate)))
                        cancelAddProperty()
                    } else {
                        focusedDraftField = .value
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 8)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color(.systemBackground))
                )
                .accessibilityIdentifier("property-key")

            let valueArea = Group {
                switch kind {
                case .due:
                    HStack(spacing: 8) {
                        DatePicker("Due date", selection: $draftDate, displayedComponents: .date)
                            .labelsHidden()
                            .accessibilityIdentifier("draft-due-date-picker")
                        Spacer(minLength: 4)
                        Button {
                            apply(.setDueDate(NoteDocument.formatISODate(draftDate)))
                            cancelAddProperty()
                        } label: {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.title3)
                                .foregroundStyle(HighContrastTint.accent)
                                .frame(minWidth: 44, minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .frame(minWidth: 44, minHeight: 44)
                        .accessibilityLabel("Save due date")
                        .accessibilityIdentifier("property-save-button")
                    }
                case .person(let field):
                    HStack(spacing: 8) {
                        personPicker(field: field, reference: nil, editable: true) { reference in
                            if let reference {
                                apply(.setPerson(field: field, reference: reference))
                                cancelAddProperty()
                            }
                        }
                        Spacer(minLength: 0)
                    }
                case .phone, .email, .url, .text:
                    HStack(spacing: 6) {
                        TextField(placeholder(for: kind), text: $draftValue)
                            .font(.subheadline)
                            .keyboardType(keyboardType(for: kind))
                            .textInputAutocapitalization(autocapitalization(for: kind))
                            .autocorrectionDisabled(kind == .phone || kind == .email || kind == .url)
                            .submitLabel(.done)
                            .focused($focusedDraftField, equals: .value)
                            .onSubmit { commitDraftProperty() }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 8)
                            .background(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(Color(.systemBackground))
                            )
                            .accessibilityIdentifier("property-value")

                        Button {
                            commitDraftProperty()
                        } label: {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.title3)
                                .foregroundStyle(trimmedKey.isEmpty ? Color(.tertiaryLabel) : HighContrastTint.accent)
                                .frame(minWidth: 44, minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .frame(minWidth: 44, minHeight: 44)
                        .disabled(trimmedKey.isEmpty)
                        .accessibilityLabel("Add property")
                        .accessibilityIdentifier("property-save-button")
                    }
                }
            }

            let cancelButton = Button {
                cancelAddProperty()
            } label: {
                Image(systemName: "xmark")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(HighContrastTint.secondaryText)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .frame(minWidth: 44, minHeight: 44)
            .accessibilityLabel("Cancel adding property")
            .accessibilityIdentifier("property-cancel-button")

            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 6) {
                        keyField
                        cancelButton
                    }
                    valueArea
                }
                .padding(.horizontal, 12)
            } else {
                HStack(alignment: .center, spacing: 8) {
                    keyField
                        .frame(width: keyColumnWidth)
                    valueArea
                    cancelButton
                }
                .padding(.leading, 12)
                .padding(.trailing, 4)
            }
        }
        .padding(.vertical, 10)
    }

    private func selectSuggestion(_ suggestion: String) {
        let kind = PropertyValueKind.classify(key: suggestion)
        switch kind {
        case .due:
            apply(.setDueDate(NoteDocument.formatISODate(Date())))
            cancelAddProperty()
        case .person:
            draftKey = suggestion
            draftValue = ""
            focusedDraftField = nil
        case .phone, .email, .url, .text:
            draftKey = suggestion.lowercased()
            focusedDraftField = .value
        }
    }

    private func commitDraftProperty() {
        let key = draftKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return }
        let kind = PropertyValueKind.classify(key: key, value: draftValue)
        switch kind {
        case .due:
            apply(.setDueDate(NoteDocument.formatISODate(draftDate)))
            cancelAddProperty()
        case .person:
            break
        case .phone, .email, .url, .text:
            let canonicalKey = ["role", "phone", "email", "address", "company", "website", "url"]
                .contains(key.lowercased()) ? key.lowercased() : key
            do {
                try onChange(.save(key: canonicalKey, value: draftValue.trimmingCharacters(in: .whitespacesAndNewlines), renaming: nil))
                cancelAddProperty()
            } catch {
                issue = error.localizedDescription
            }
        }
    }

    private func cancelAddProperty() {
        isAddingProperty = false
        draftKey = ""
        draftValue = ""
        focusedDraftField = nil
    }

    private func placeholder(for kind: PropertyValueKind) -> String {
        switch kind {
        case .phone: return "+30 …"
        case .email: return "name@example.com"
        case .url: return "https://…"
        default: return "Value"
        }
    }

    private func keyboardType(for kind: PropertyValueKind) -> UIKeyboardType {
        switch kind {
        case .phone: return .phonePad
        case .email: return .emailAddress
        case .url: return .URL
        default: return .default
        }
    }

    private func autocapitalization(for kind: PropertyValueKind) -> TextInputAutocapitalization {
        switch kind {
        case .phone, .email, .url: return .never
        default: return .sentences
        }
    }

    private func apply(_ change: NotePropertiesView.Change) {
        do { try onChange(change) }
        catch { issue = error.localizedDescription }
    }
}

private struct InlineCustomPropertyRow: View {
    let property: NoteDocument.Property
    let keyColumnWidth: CGFloat
    let onSave: (String) -> Void
    let onDelete: () -> Void

    @Environment(\.openURL) private var openURL
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .subheadline) private var actionCircleSize: CGFloat = 34
    @State private var draftValue: String
    @State private var isEditing = false
    @State private var confirmingDelete = false
    @FocusState private var isFocused: Bool

    init(
        property: NoteDocument.Property,
        keyColumnWidth: CGFloat,
        onSave: @escaping (String) -> Void,
        onDelete: @escaping () -> Void
    ) {
        self.property = property
        self.keyColumnWidth = keyColumnWidth
        self.onSave = onSave
        self.onDelete = onDelete
        _draftValue = State(initialValue: property.value)
    }

    private var kind: PropertyValueKind {
        PropertyValueKind.classify(key: property.key, value: draftValue)
    }

    private var displayKey: String {
        if property.key == property.key.lowercased(), let first = property.key.first {
            return first.uppercased() + property.key.dropFirst()
        }
        return property.key
    }

    var body: some View {
        let keyButton = Button {
            confirmingDelete = true
        } label: {
            Label {
                Text(displayKey)
                    .lineLimit(typeSize.isAccessibilitySize ? 2 : 1)
                    .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: PropertyValueKind.iconName(forKey: property.key, value: draftValue))
                    .accessibilityHidden(true)
            }
            .font(.subheadline.weight(.medium))
            .foregroundStyle(HighContrastTint.secondaryText)
            .frame(minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button(role: .destructive, action: onDelete) {
                Label("Delete \(displayKey)", systemImage: "trash")
            }
        }
        .accessibilityHint("Options for \(displayKey)")

        let valueArea = Group {
            if isEditing {
                TextField("Empty", text: $draftValue)
                    .font(.subheadline)
                    .foregroundStyle(Color(.label))
                    .keyboardType(keyboardType)
                    .textInputAutocapitalization(autocapitalization)
                    .autocorrectionDisabled(kind == .phone || kind == .email || kind == .url)
                    .submitLabel(.done)
                    .focused($isFocused)
                    .onSubmit { finishEditing() }
                    .onChange(of: isFocused) { _, focused in
                        if !focused { finishEditing() }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 8)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(Color(.systemBackground))
                    )
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .accessibilityLabel(displayKey)
                    .accessibilityIdentifier("property-value-\(property.id)")
            } else {
                Button {
                    draftValue = property.value
                    isEditing = true
                    isFocused = true
                } label: {
                    let trimmed = draftValue.trimmingCharacters(in: .whitespacesAndNewlines)
                    Text(trimmed.isEmpty ? "Empty" : trimmed)
                        .font(.subheadline)
                        .foregroundStyle(trimmed.isEmpty ? Color(.tertiaryLabel) : Color(.label))
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.vertical, 8)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(displayKey), \(draftValue.isEmpty ? "Empty" : draftValue)")
                .accessibilityHint("Double-tap to edit")
                .accessibilityIdentifier("property-value-\(property.id)")
            }
        }
        .onChange(of: property.value) { _, external in
            if !isEditing && draftValue != external {
                draftValue = external
            }
        }

        let valueWithActions = HStack(alignment: .center, spacing: 4) {
            valueArea
            trailingActionButtons
        }

        Group {
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 2) {
                    keyButton
                    valueWithActions
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 4)
            } else {
                HStack(alignment: .center, spacing: 10) {
                    keyButton
                        .frame(width: keyColumnWidth, alignment: .leading)
                    valueWithActions
                }
                .padding(.leading, 12)
                .padding(.trailing, 6)
            }
        }
        .confirmationDialog("Delete \(displayKey)?", isPresented: $confirmingDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive, action: onDelete)
            Button("Cancel", role: .cancel) {}
        }
    }

    @ViewBuilder
    private var trailingActionButtons: some View {
        let trimmed = draftValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let circleSize = min(54, max(34, actionCircleSize))
        switch kind {
        case .phone:
            if let callURL = ContactMessagingURL.call(phone: trimmed) {
                HStack(spacing: typeSize.isAccessibilitySize ? 8 : 4) {
                    Button {
                        openURL(callURL)
                    } label: {
                        Image(systemName: "phone")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(HighContrastTint.accent)
                            .frame(width: circleSize, height: circleSize)
                            .background(Circle().fill(HighContrastTint.accent.opacity(0.12)))
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Call \(trimmed)")
                    .accessibilityIdentifier("property-call-\(property.id)")

                    Menu {
                        if let whatsAppURL = ContactMessagingURL.whatsApp(phone: trimmed) {
                            Button {
                                openURL(whatsAppURL)
                            } label: {
                                Label("WhatsApp", systemImage: "bubble.left.fill")
                            }
                        }
                        if let viberURL = ContactMessagingURL.viber(phone: trimmed) {
                            Button {
                                openURL(viberURL)
                            } label: {
                                Label("Viber", systemImage: "phone.bubble.fill")
                            }
                        }
                        if let smsURL = ContactMessagingURL.sms(phone: trimmed) {
                            Divider()
                            Button {
                                openURL(smsURL)
                            } label: {
                                Label("Messages", systemImage: "message")
                            }
                        }
                    } label: {
                        Image(systemName: "message")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(HighContrastTint.accent)
                            .frame(width: circleSize, height: circleSize)
                            .background(Circle().fill(HighContrastTint.accent.opacity(0.12)))
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Message \(trimmed)")
                    .accessibilityIdentifier("property-message-\(property.id)")
                }
            }
        case .email:
            if let mailURL = ContactMessagingURL.email(trimmed) {
                Button {
                    openURL(mailURL)
                } label: {
                    Image(systemName: "envelope")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(HighContrastTint.accent)
                        .frame(width: circleSize, height: circleSize)
                        .background(Circle().fill(HighContrastTint.accent.opacity(0.12)))
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Email \(trimmed)")
                .accessibilityIdentifier("property-email-\(property.id)")
            }
        case .url:
            if let webURL = ContactMessagingURL.web(trimmed) {
                Button {
                    openURL(webURL)
                } label: {
                    Image(systemName: "arrow.up.right.square")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(HighContrastTint.accent)
                        .frame(width: circleSize, height: circleSize)
                        .background(Circle().fill(HighContrastTint.accent.opacity(0.12)))
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Open \(trimmed)")
                .accessibilityIdentifier("property-open-\(property.id)")
            }
        case .due, .person, .text:
            EmptyView()
        }
    }

    private var keyboardType: UIKeyboardType {
        switch kind {
        case .phone: return .phonePad
        case .email: return .emailAddress
        case .url: return .URL
        default: return .default
        }
    }

    private var autocapitalization: TextInputAutocapitalization {
        switch kind {
        case .phone, .email, .url: return .never
        default: return .sentences
        }
    }

    private func finishEditing() {
        commitIfChanged()
        isEditing = false
        isFocused = false
    }

    private func commitIfChanged() {
        let trimmed = draftValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed != property.value {
            onSave(trimmed)
        }
    }
}

struct NoteIconEditor: View {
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
