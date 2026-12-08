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
        case setCalendarDate(String?)
        case setDateRange(WorkspaceDateRange?)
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
            case .setCalendarDate(let isoDate):
                return try document.settingCalendarDate(isoDate)
            case .setDateRange(let range):
                return try document.settingDateRange(range)
            case .setIcon(let icon):
                return try document.settingIcon(icon)
            }
        }
    }
}

private enum PropertyValueKind: Equatable {
    case due
    case date
    case dateRange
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
        if normalized == "date" {
            return .date
        }
        if normalized == "date-range" {
            return .dateRange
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
    var isReadOnly: Bool = false
    let onChange: (NotePropertiesView.Change) throws -> Void
    let onHide: () -> Void
    var onHeightChange: ((CGFloat) -> Void)? = nil

    @Environment(\.openURL) private var openURL
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .subheadline) private var keyColumnWidth: CGFloat = 104

    @State private var isAddingProperty = false
    @State private var draftKey = ""
    @State private var draftValue = ""
    @State private var draftDate = Date()
    @State private var draftRangeStart = Date()
    @State private var draftRangeEnd = Calendar.current.date(byAdding: .hour, value: 1, to: Date()) ?? Date()
    @State private var draftRangeHasTime = false
    @State private var pendingDeleteTitle: String?
    @State private var pendingDeleteAction: (() -> Void)?
    @State private var issue: String?
    @State private var focusedDraftField: DraftFocus?

    private enum DraftFocus: Hashable {
        case key
        case value
    }

    private enum DisplayRow: Identifiable {
        case due
        case date
        case dateRange
        case person(NoteDocument.PersonField)
        case custom(NoteDocument.Property)

        var id: String {
            switch self {
            case .due: return "builtin-due"
            case .date: return "builtin-date"
            case .dateRange: return "builtin-date-range"
            case .person(let field): return "builtin-\(field.rawValue.lowercased())"
            case .custom(let prop): return "custom-\(prop.id)"
            }
        }
    }

    var body: some View {
        let document = NoteDocument(source)
        let rows = orderedRows(for: document)

        VStack(alignment: .leading, spacing: 0) {
            if !document.canEditProperties {
                Text("This note’s frontmatter format can’t be safely edited here.")
                    .font(.footnote)
                    .foregroundStyle(HighContrastTint.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.vertical, 8)
            } else {
                ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                    rowView(for: row, document: document)
                    if index < rows.count - 1 || isAddingProperty {
                        Divider()
                            .opacity(0.55)
                    }
                }

                if !isReadOnly {
                    if isAddingProperty {
                        addPropertyDraftRow(document: document)
                    } else {
                        addPropertyButton
                    }
                }

                if document.hasUnsupportedProperties {
                    Text("Other frontmatter properties are preserved in the file.")
                        .font(.caption)
                        .foregroundStyle(HighContrastTint.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.bottom, 6)
                }

                if !rows.isEmpty || !isReadOnly {
                    Divider()
                        .opacity(0.65)
                        .padding(.top, 2)
                }
            }
        }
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
            if document.calendarDate != nil || !document.canEditCalendarDate {
                result.append(.date)
            }
            if document.dateRange != nil || !document.canEditDateRange {
                result.append(.dateRange)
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
            if document.calendarDate != nil || !document.canEditCalendarDate {
                result.append(.date)
            }
            if document.dateRange != nil || !document.canEditDateRange {
                result.append(.dateRange)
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
        case .date:
            calendarDateRow(document)
        case .dateRange:
            dateRangeRow(document)
        case .person(let field):
            personRow(field, document: document)
        case .custom(let property):
            InlineCustomPropertyRow(
                property: property,
                keyColumnWidth: keyColumnWidth,
                isReadOnly: isReadOnly,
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
        let keyLabel = propertyKeyLabel(
            title: "Due",
            canDelete: !isReadOnly && document.canEditDueDate
        ) {
            apply(.setDueDate(nil))
        }
        let valueControl = Group {
            if !document.canEditDueDate {
                Text("Preserved")
                    .font(.subheadline)
                    .foregroundStyle(HighContrastTint.secondaryText)
            } else if let currentDue = document.dueDate {
                if isReadOnly {
                    Text(currentDue.formatted(date: .abbreviated, time: .omitted))
                        .font(.subheadline)
                        .foregroundStyle(Color(.label))
                        .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
                } else {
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
        }
        return propertyRowLayout(key: keyLabel, value: valueControl)
    }

    private func calendarDateRow(_ document: NoteDocument) -> some View {
        let keyLabel = propertyKeyLabel(
            title: "Date",
            canDelete: !isReadOnly && document.canEditCalendarDate
        ) {
            apply(.setCalendarDate(nil))
        }
        let valueControl = Group {
            if !document.canEditCalendarDate {
                Text("Preserved")
                    .font(.subheadline)
                    .foregroundStyle(HighContrastTint.secondaryText)
            } else if let currentDate = document.calendarDate {
                if isReadOnly {
                    Text(currentDate.formatted(date: .abbreviated, time: .omitted))
                        .font(.subheadline)
                        .foregroundStyle(Color(.label))
                        .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
                } else {
                    HStack(spacing: 6) {
                        DatePicker(
                            "Date",
                            selection: Binding(
                                get: { currentDate },
                                set: { apply(.setCalendarDate(NoteDocument.formatISODate($0))) }
                            ),
                            displayedComponents: .date
                        )
                        .labelsHidden()
                        .accessibilityIdentifier("calendar-date-picker")
                        Spacer(minLength: 0)
                    }
                }
            }
        }
        return propertyRowLayout(key: keyLabel, value: valueControl)
    }

    private func dateRangeRow(_ document: NoteDocument) -> some View {
        let keyLabel = propertyKeyLabel(
            title: "Date range",
            canDelete: !isReadOnly && document.canEditDateRange
        ) {
            apply(.setDateRange(nil))
        }
        let valueControl = Group {
            if !document.canEditDateRange {
                Text("Preserved")
                    .font(.subheadline)
                    .foregroundStyle(HighContrastTint.secondaryText)
            } else if let range = document.dateRange {
                if isReadOnly {
                    Text(formattedDateRangeSummary(range))
                        .font(.subheadline)
                        .foregroundStyle(Color(.label))
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
                } else {
                    VStack(alignment: .leading, spacing: 6) {
                        let components: DatePickerComponents = range.hasTime ? [.date, .hourAndMinute] : .date
                        DatePicker(
                            "Start",
                            selection: Binding(
                                get: { range.start },
                                set: { newStart in
                                    let adjustedEnd = max(range.end, newStart)
                                    apply(.setDateRange(WorkspaceDateRange(start: newStart, end: adjustedEnd, hasTime: range.hasTime)))
                                }
                            ),
                            displayedComponents: components
                        )
                        .font(.subheadline)
                        .accessibilityIdentifier("date-range-start-picker")

                        DatePicker(
                            "End",
                            selection: Binding(
                                get: { range.end },
                                set: { newEnd in
                                    let clampedEnd = max(newEnd, range.start)
                                    apply(.setDateRange(WorkspaceDateRange(start: range.start, end: clampedEnd, hasTime: range.hasTime)))
                                }
                            ),
                            in: range.start...,
                            displayedComponents: components
                        )
                        .font(.subheadline)
                        .accessibilityIdentifier("date-range-end-picker")

                        Toggle(
                            "Include time",
                            isOn: Binding(
                                get: { range.hasTime },
                                set: { includeTime in
                                    let cal = Calendar.current
                                    if includeTime {
                                        let startWithTime = cal.date(bySettingHour: 9, minute: 0, second: 0, of: range.start) ?? range.start
                                        let baseEnd = max(range.end, startWithTime)
                                        let endWithTime: Date
                                        if cal.isDate(startWithTime, inSameDayAs: baseEnd) {
                                            endWithTime = cal.date(byAdding: .hour, value: 1, to: startWithTime) ?? baseEnd
                                        } else {
                                            endWithTime = cal.date(bySettingHour: 17, minute: 0, second: 0, of: baseEnd) ?? baseEnd
                                        }
                                        apply(.setDateRange(WorkspaceDateRange(start: startWithTime, end: max(endWithTime, startWithTime), hasTime: true)))
                                    } else {
                                        let startDay = cal.startOfDay(for: range.start)
                                        let endDay = max(startDay, cal.startOfDay(for: range.end))
                                        apply(.setDateRange(WorkspaceDateRange(start: startDay, end: endDay, hasTime: false)))
                                    }
                                }
                            )
                        )
                        .font(.footnote)
                        .tint(Color.spitiAccent)
                        .accessibilityIdentifier("date-range-time-toggle")
                    }
                    .padding(.vertical, 4)
                }
            }
        }
        return propertyRowLayout(key: keyLabel, value: valueControl)
    }

    private func formattedDateRangeSummary(_ range: WorkspaceDateRange) -> String {
        if range.hasTime {
            return "\(range.start.formatted(date: .abbreviated, time: .shortened)) – \(range.end.formatted(date: .abbreviated, time: .shortened))"
        }
        if Calendar.current.isDate(range.start, inSameDayAs: range.end) {
            return range.start.formatted(date: .abbreviated, time: .omitted)
        }
        return "\(range.start.formatted(date: .abbreviated, time: .omitted)) – \(range.end.formatted(date: .abbreviated, time: .omitted))"
    }

    private func personRow(_ field: NoteDocument.PersonField, document: NoteDocument) -> some View {
        let reference = field == .createdBy ? document.createdBy : document.assignedTo
        let editable = !isReadOnly && document.canEditPerson(field)
        let canClear = reference != nil && editable
        let keyLabel = propertyKeyLabel(
            title: field.rawValue,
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

        if isReadOnly {
            Text(reference.map(personLabel) ?? "Not set")
                .font(.subheadline)
                .foregroundStyle(reference == nil ? HighContrastTint.secondaryText : Color(.label))
                .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
        } else if !editable {
            Text("Preserved")
                .font(.subheadline)
                .foregroundStyle(HighContrastTint.secondaryText)
        } else if roster?.choices.isEmpty == false || canClear {
            let selected = if let roster, let member, member.active {
                Optional(member.reference(in: roster))
            } else {
                reference
            }
            let displayTitle = selected.map(personLabel) ?? "Choose member"
            Menu {
                Button {
                    guard selected != nil else { return }
                    if let onSelected {
                        onSelected(nil)
                    } else {
                        apply(.setPerson(field: field, reference: nil))
                    }
                } label: {
                    if selected == nil {
                        Label("Not set", systemImage: "checkmark")
                    } else {
                        Text("Not set")
                    }
                }
                if let selected, member?.active != true {
                    Button {
                    } label: {
                        Label(label, systemImage: "checkmark")
                    }
                }
                if let roster {
                    ForEach(roster.choices) { choice in
                        let ref = choice.reference(in: roster)
                        let choiceTitle = choice.choiceLabel(in: roster)
                        Button {
                            guard ref != selected else { return }
                            if let onSelected {
                                onSelected(ref)
                            } else {
                                apply(.setPerson(field: field, reference: ref))
                            }
                        } label: {
                            if selected == ref {
                                Label(choiceTitle, systemImage: "checkmark")
                            } else {
                                Text(choiceTitle)
                            }
                        }
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Text(displayTitle)
                        .font(.subheadline)
                        .foregroundStyle(selected == nil ? HighContrastTint.secondaryText : Color(.label))
                        .lineLimit(typeSize.isAccessibilitySize ? 2 : 1)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(HighContrastTint.secondaryText)
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(field.rawValue), \(displayTitle)")
            .accessibilityValue(displayTitle)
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

    private func propertyKeyLabel(
        title: String,
        canDelete: Bool,
        onDelete: @escaping () -> Void
    ) -> some View {
        Group {
            if canDelete {
                Menu {
                    Button(role: .destructive, action: onDelete) {
                        Label("Delete \(title)", systemImage: "trash")
                    }
                } label: {
                    Text(title)
                        .font(.subheadline)
                        .foregroundStyle(HighContrastTint.secondaryText)
                        .lineLimit(typeSize.isAccessibilitySize ? 2 : 1)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint("Options for \(title)")
            } else {
                Text(title)
                    .font(.subheadline)
                    .foregroundStyle(HighContrastTint.secondaryText)
                    .lineLimit(typeSize.isAccessibilitySize ? 2 : 1)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
            }
        }
    }

    @ViewBuilder
    private func propertyRowLayout<K: View, V: View>(key: K, value: V) -> some View {
        if typeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 2) {
                key
                value
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 4)
        } else {
            HStack(alignment: .center, spacing: 12) {
                key
                    .frame(width: keyColumnWidth, alignment: .leading)
                value
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var addPropertyButton: some View {
        HStack {
            Button {
                draftKey = ""
                draftValue = ""
                draftDate = Date()
                draftRangeStart = Calendar.current.startOfDay(for: Date())
                draftRangeEnd = draftRangeStart
                draftRangeHasTime = false
                isAddingProperty = true
                DispatchQueue.main.async {
                    focusedDraftField = .key
                }
            } label: {
                Image(systemName: "plus")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(HighContrastTint.secondaryText)
                    .frame(minWidth: 44, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Add property")
            .accessibilityIdentifier("add-property-button")
            Spacer(minLength: 0)
        }
    }

    private func availableSuggestions(for document: NoteDocument) -> [String] {
        var existing = Set(document.customProperties.map(\.id))
        if document.dueDate != nil { existing.insert("due") }
        if document.calendarDate != nil { existing.insert("date") }
        if document.dateRange != nil { existing.insert("date-range") }
        if document.assignedTo != nil { existing.insert("assigned to") }
        if document.createdBy != nil { existing.insert("created by") }

        let base = isContact
            ? ["Role", "Phone", "Email", "Company", "Address", "Website", "Date", "Due", "date-range", "Assigned to", "Created by"]
            : ["Date", "Due", "date-range", "Assigned to", "Created by", "Status", "Role", "Phone", "Email"]
        return base.filter { !existing.contains($0.lowercased()) }
    }

    private func filteredSuggestions(for document: NoteDocument) -> [String] {
        let all = availableSuggestions(for: document)
        let query = draftKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return all }
        return all.filter { $0.localizedCaseInsensitiveContains(query) }
    }

    private func addPropertyDraftRow(document: NoteDocument) -> some View {
        let matchingSuggestions = filteredSuggestions(for: document)
        let kind = PropertyValueKind.classify(key: draftKey, value: draftValue)
        let trimmedKey = draftKey.trimmingCharacters(in: .whitespacesAndNewlines)

        return VStack(alignment: .leading, spacing: 0) {
            let keyControl = InlinePropertyTextField(
                placeholder: "Key",
                text: $draftKey,
                isFocused: Binding(
                    get: { focusedDraftField == .key },
                    set: { focused in
                        if focused {
                            focusedDraftField = .key
                        } else if focusedDraftField == .key {
                            focusedDraftField = nil
                        }
                    }
                ),
                keyboardType: .default,
                autocapitalizationType: .words,
                autocorrectionType: .no,
                returnKeyType: .next,
                accessibilityLabel: "Property key",
                accessibilityIdentifier: "property-key",
                onSubmit: {
                    if kind == .due {
                        apply(.setDueDate(NoteDocument.formatISODate(draftDate)))
                        cancelAddProperty()
                    } else if kind == .date {
                        apply(.setCalendarDate(NoteDocument.formatISODate(draftDate)))
                        cancelAddProperty()
                    } else if kind == .dateRange {
                        apply(.setDateRange(WorkspaceDateRange(start: draftRangeStart, end: max(draftRangeEnd, draftRangeStart), hasTime: draftRangeHasTime)))
                        cancelAddProperty()
                    } else if !trimmedKey.isEmpty {
                        focusedDraftField = .value
                    }
                }
            )
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)

            let valueArea = Group {
                switch kind {
                case .due:
                    HStack(spacing: 6) {
                        DatePicker("Due date", selection: $draftDate, displayedComponents: .date)
                            .labelsHidden()
                            .accessibilityIdentifier("draft-due-date-picker")
                        Spacer(minLength: 4)
                        Button {
                            apply(.setDueDate(NoteDocument.formatISODate(draftDate)))
                            cancelAddProperty()
                        } label: {
                            Image(systemName: "checkmark")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(Color.spitiAccent)
                                .frame(minWidth: 44, minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Save due date")
                        .accessibilityIdentifier("property-save-button")
                    }
                case .date:
                    HStack(spacing: 6) {
                        DatePicker("Date", selection: $draftDate, displayedComponents: .date)
                            .labelsHidden()
                            .accessibilityIdentifier("draft-calendar-date-picker")
                        Spacer(minLength: 4)
                        Button {
                            apply(.setCalendarDate(NoteDocument.formatISODate(draftDate)))
                            cancelAddProperty()
                        } label: {
                            Image(systemName: "checkmark")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(Color.spitiAccent)
                                .frame(minWidth: 44, minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Save date")
                        .accessibilityIdentifier("property-save-button")
                    }
                case .dateRange:
                    VStack(alignment: .leading, spacing: 6) {
                        let components: DatePickerComponents = draftRangeHasTime ? [.date, .hourAndMinute] : .date
                        DatePicker("Start", selection: $draftRangeStart, displayedComponents: components)
                            .font(.subheadline)
                            .onChange(of: draftRangeStart) { _, next in
                                if draftRangeEnd < next { draftRangeEnd = next }
                            }
                        DatePicker("End", selection: $draftRangeEnd, in: draftRangeStart..., displayedComponents: components)
                            .font(.subheadline)
                        HStack(spacing: 8) {
                            Toggle("Include time", isOn: $draftRangeHasTime)
                                .font(.footnote)
                                .tint(Color.spitiAccent)
                            Button {
                                apply(.setDateRange(WorkspaceDateRange(start: draftRangeStart, end: max(draftRangeEnd, draftRangeStart), hasTime: draftRangeHasTime)))
                                cancelAddProperty()
                            } label: {
                                Image(systemName: "checkmark")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(Color.spitiAccent)
                                    .frame(minWidth: 44, minHeight: 44)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Save date range")
                            .accessibilityIdentifier("property-save-button")
                        }
                    }
                case .person(let field):
                    HStack(spacing: 6) {
                        personPicker(field: field, reference: nil, editable: true) { reference in
                            if let reference {
                                apply(.setPerson(field: field, reference: reference))
                                cancelAddProperty()
                            }
                        }
                        Spacer(minLength: 0)
                    }
                case .phone, .email, .url, .text:
                    HStack(spacing: 4) {
                        InlinePropertyTextField(
                            placeholder: placeholder(for: kind),
                            text: $draftValue,
                            isFocused: Binding(
                                get: { focusedDraftField == .value },
                                set: { focused in
                                    if focused {
                                        focusedDraftField = .value
                                    } else if focusedDraftField == .value {
                                        focusedDraftField = nil
                                    }
                                }
                            ),
                            keyboardType: keyboardType(for: kind),
                            autocapitalizationType: uiAutocapitalization(for: kind),
                            autocorrectionType: (kind == .phone || kind == .email || kind == .url) ? .no : .default,
                            returnKeyType: .done,
                            accessibilityLabel: "Property value",
                            accessibilityIdentifier: "property-value",
                            onSubmit: { commitDraftProperty() }
                        )
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)

                        if !trimmedKey.isEmpty {
                            Button {
                                commitDraftProperty()
                            } label: {
                                Image(systemName: "checkmark")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(Color.spitiAccent)
                                    .frame(minWidth: 44, minHeight: 44)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Save property")
                            .accessibilityIdentifier("property-save-button")
                        }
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
            .accessibilityLabel("Cancel adding property")
            .accessibilityIdentifier("property-cancel-button")

            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        keyControl
                        cancelButton
                    }
                    valueArea
                }
            } else {
                HStack(alignment: .center, spacing: 12) {
                    keyControl
                        .frame(width: keyColumnWidth, alignment: .leading)
                    valueArea
                    cancelButton
                }
            }

            // Inline key picker list shown only while typing/tapping Key — no tag pill walls.
            if focusedDraftField == .key && !matchingSuggestions.isEmpty {
                let rowHeight: CGFloat = typeSize.isAccessibilitySize ? 52 : 44
                let listHeight = min(CGFloat(matchingSuggestions.count) * rowHeight, typeSize.isAccessibilitySize ? 208 : 176)
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(matchingSuggestions.enumerated()), id: \.element) { index, suggestion in
                            if index > 0 {
                                Divider()
                                    .opacity(0.5)
                            }
                            Button {
                                selectSuggestion(suggestion)
                            } label: {
                                Text(suggestion)
                                    .font(.subheadline)
                                    .foregroundStyle(Color(.label))
                                    .frame(maxWidth: .infinity, minHeight: rowHeight, alignment: .leading)
                                    .padding(.horizontal, 12)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("property-suggestion-\(suggestion.lowercased().replacingOccurrences(of: " ", with: "-"))")
                        }
                    }
                }
                .frame(height: listHeight)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color(.systemBackground))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(Color(.separator).opacity(0.5), lineWidth: 0.5)
                )
                .padding(.bottom, 6)
            }
        }
        .onAppear {
            if draftKey.isEmpty {
                focusedDraftField = .key
            }
        }
    }

    private func selectSuggestion(_ suggestion: String) {
        let kind = PropertyValueKind.classify(key: suggestion)
        switch kind {
        case .due:
            apply(.setDueDate(NoteDocument.formatISODate(Date())))
            cancelAddProperty()
        case .date:
            apply(.setCalendarDate(NoteDocument.formatISODate(Date())))
            cancelAddProperty()
        case .dateRange:
            let today = Calendar.current.startOfDay(for: Date())
            apply(.setDateRange(WorkspaceDateRange(start: today, end: today, hasTime: false)))
            cancelAddProperty()
        case .person:
            draftKey = suggestion
            draftValue = ""
            focusedDraftField = nil
        case .phone, .email, .url, .text:
            draftKey = suggestion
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
        case .date:
            apply(.setCalendarDate(NoteDocument.formatISODate(draftDate)))
            cancelAddProperty()
        case .dateRange:
            apply(.setDateRange(WorkspaceDateRange(start: draftRangeStart, end: max(draftRangeEnd, draftRangeStart), hasTime: draftRangeHasTime)))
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

    private func uiAutocapitalization(for kind: PropertyValueKind) -> UITextAutocapitalizationType {
        switch kind {
        case .phone, .email, .url: return .none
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
    let isReadOnly: Bool
    let onSave: (String) -> Void
    let onDelete: () -> Void

    @Environment(\.openURL) private var openURL
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var draftValue: String
    @State private var isFocused = false

    init(
        property: NoteDocument.Property,
        keyColumnWidth: CGFloat,
        isReadOnly: Bool,
        onSave: @escaping (String) -> Void,
        onDelete: @escaping () -> Void
    ) {
        self.property = property
        self.keyColumnWidth = keyColumnWidth
        self.isReadOnly = isReadOnly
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
        let keyLabel = Group {
            if isReadOnly {
                Text(displayKey)
                    .font(.subheadline)
                    .foregroundStyle(HighContrastTint.secondaryText)
                    .lineLimit(typeSize.isAccessibilitySize ? 2 : 1)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
            } else {
                Menu {
                    Button(role: .destructive, action: onDelete) {
                        Label("Delete \(displayKey)", systemImage: "trash")
                    }
                } label: {
                    Text(displayKey)
                        .font(.subheadline)
                        .foregroundStyle(HighContrastTint.secondaryText)
                        .lineLimit(typeSize.isAccessibilitySize ? 2 : 1)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint("Options for \(displayKey)")
            }
        }

        let valueArea = Group {
            if isReadOnly {
                let trimmed = draftValue.trimmingCharacters(in: .whitespacesAndNewlines)
                Text(trimmed.isEmpty ? "Empty" : trimmed)
                    .font(.subheadline)
                    .foregroundStyle(trimmed.isEmpty ? HighContrastTint.secondaryText : Color(.label))
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
                    .accessibilityLabel("\(displayKey), \(trimmed.isEmpty ? "Empty" : trimmed)")
                    .accessibilityIdentifier("property-value-\(property.id)")
            } else {
                InlinePropertyTextField(
                    placeholder: "Empty",
                    text: $draftValue,
                    isFocused: $isFocused,
                    keyboardType: keyboardType,
                    autocapitalizationType: uiAutocapitalization,
                    autocorrectionType: (kind == .phone || kind == .email || kind == .url) ? .no : .default,
                    returnKeyType: .done,
                    accessibilityLabel: displayKey,
                    accessibilityIdentifier: "property-value-\(property.id)",
                    onSubmit: { commitIfChanged() },
                    onEndEditing: { commitIfChanged() }
                )
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            }
        }
        .onChange(of: property.value) { _, external in
            if !isFocused && draftValue != external {
                draftValue = external
            }
        }

        let valueWithActions = HStack(alignment: .center, spacing: 2) {
            valueArea
            trailingActionButtons
        }

        Group {
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 2) {
                    keyLabel
                    valueWithActions
                }
                .padding(.vertical, 4)
            } else {
                HStack(alignment: .center, spacing: 12) {
                    keyLabel
                        .frame(width: keyColumnWidth, alignment: .leading)
                    valueWithActions
                }
            }
        }
    }

    @ViewBuilder
    private var trailingActionButtons: some View {
        let trimmed = draftValue.trimmingCharacters(in: .whitespacesAndNewlines)
        switch kind {
        case .phone:
            if let callURL = ContactMessagingURL.call(phone: trimmed) {
                HStack(spacing: 0) {
                    Button {
                        openURL(callURL)
                    } label: {
                        Image(systemName: "phone")
                            .font(.subheadline)
                            .foregroundStyle(Color.spitiAccent)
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
                            .font(.subheadline)
                            .foregroundStyle(Color.spitiAccent)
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
                        .font(.subheadline)
                        .foregroundStyle(Color.spitiAccent)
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
                        .font(.subheadline)
                        .foregroundStyle(Color.spitiAccent)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Open \(trimmed)")
                .accessibilityIdentifier("property-open-\(property.id)")
            }
        case .due, .date, .dateRange, .person, .text:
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

    private var uiAutocapitalization: UITextAutocapitalizationType {
        switch kind {
        case .phone, .email, .url: return .none
        default: return .sentences
        }
    }

    private func commitIfChanged() {
        let trimmed = draftValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed != property.value {
            onSave(trimmed)
        }
    }
}

private final class FullHeightPropertyUITextField: UITextField {
    var shouldBecomeFirstResponderOnWindow = false

    override var intrinsicContentSize: CGSize {
        let base = super.intrinsicContentSize
        return CGSize(width: UIView.noIntrinsicMetric, height: max(44, base.height))
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil && shouldBecomeFirstResponderOnWindow && !isFirstResponder {
            DispatchQueue.main.async { [weak self] in
                guard let self, self.window != nil, self.shouldBecomeFirstResponderOnWindow, !self.isFirstResponder else { return }
                self.becomeFirstResponder()
            }
        }
    }
}

private struct InlinePropertyTextField: UIViewRepresentable {
    let placeholder: String
    @Binding var text: String
    @Binding var isFocused: Bool
    var keyboardType: UIKeyboardType = .default
    var autocapitalizationType: UITextAutocapitalizationType = .sentences
    var autocorrectionType: UITextAutocorrectionType = .default
    var returnKeyType: UIReturnKeyType = .done
    var accessibilityLabel: String
    var accessibilityIdentifier: String
    var onSubmit: () -> Void = {}
    var onEndEditing: () -> Void = {}

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeUIView(context: Context) -> FullHeightPropertyUITextField {
        let field = FullHeightPropertyUITextField()
        field.borderStyle = .none
        field.backgroundColor = .clear
        field.contentVerticalAlignment = .center
        field.font = UIFont.preferredFont(forTextStyle: .subheadline)
        field.adjustsFontForContentSizeCategory = true
        field.textColor = .label
        field.delegate = context.coordinator
        field.addTarget(context.coordinator, action: #selector(Coordinator.editingChanged(_:)), for: .editingChanged)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.shouldBecomeFirstResponderOnWindow = isFocused
        applyConfiguration(to: field)
        return field
    }

    func updateUIView(_ field: FullHeightPropertyUITextField, context: Context) {
        context.coordinator.parent = self
        field.shouldBecomeFirstResponderOnWindow = isFocused
        if field.text != text && !context.coordinator.isUpdatingFromField {
            field.text = text
        }
        applyConfiguration(to: field)

        if isFocused && !field.isFirstResponder && field.window != nil {
            DispatchQueue.main.async {
                if field.shouldBecomeFirstResponderOnWindow && !field.isFirstResponder && field.window != nil {
                    field.becomeFirstResponder()
                }
            }
        } else if !isFocused && field.isFirstResponder {
            field.resignFirstResponder()
        }
    }

    private func applyConfiguration(to field: UITextField) {
        field.placeholder = placeholder
        if field.keyboardType != keyboardType {
            field.keyboardType = keyboardType
        }
        if field.autocapitalizationType != autocapitalizationType {
            field.autocapitalizationType = autocapitalizationType
        }
        if field.autocorrectionType != autocorrectionType {
            field.autocorrectionType = autocorrectionType
        }
        if field.returnKeyType != returnKeyType {
            field.returnKeyType = returnKeyType
        }
        field.accessibilityLabel = accessibilityLabel
        field.accessibilityIdentifier = accessibilityIdentifier
    }

    final class Coordinator: NSObject, UITextFieldDelegate {
        var parent: InlinePropertyTextField
        var isUpdatingFromField = false

        init(_ parent: InlinePropertyTextField) {
            self.parent = parent
        }

        @objc func editingChanged(_ sender: UITextField) {
            isUpdatingFromField = true
            parent.text = sender.text ?? ""
            isUpdatingFromField = false
        }

        func textFieldDidBeginEditing(_ textField: UITextField) {
            if !parent.isFocused {
                DispatchQueue.main.async {
                    self.parent.isFocused = true
                }
            }
        }

        func textFieldDidEndEditing(_ textField: UITextField) {
            if parent.isFocused {
                DispatchQueue.main.async {
                    self.parent.isFocused = false
                }
            }
            parent.onEndEditing()
        }

        func textFieldShouldReturn(_ textField: UITextField) -> Bool {
            parent.onSubmit()
            if parent.returnKeyType == .done {
                textField.resignFirstResponder()
            }
            return false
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
