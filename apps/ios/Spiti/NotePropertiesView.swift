import SwiftUI
import UIKit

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

    static func maps(address raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let encoded = trimmed.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) else {
            return nil
        }
        return URL(string: "https://maps.apple.com/?q=\(encoded)")
    }

    static func web(_ raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let lower = trimmed.lowercased()
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") {
            return WorkspacePath.webURL(from: trimmed)
        }
        // Reject explicit non-web schemes (e.g. file:, spiti:, mailto:, tel:, sms:, javascript:)
        if let colon = trimmed.firstIndex(of: ":"),
           trimmed[..<colon].allSatisfy({ $0.isLetter || $0.isNumber || $0 == "+" || $0 == "-" || $0 == "." }) {
            return nil
        }
        if trimmed.contains(".") && !trimmed.contains(" ") {
            return WorkspacePath.webURL(from: "https://\(trimmed)")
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
        case setArchived(Bool)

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
            case .setArchived(let archived):
                return try document.settingArchived(archived)
            }
        }
    }

    static func summaryItems(
        for document: NoteDocument,
        roster: HouseholdRoster?,
        autoHiddenKeys: [String] = WorkspaceStore.defaultAutoHidePropertyKeys
    ) -> [String] {
        let hidden = Set(
            autoHiddenKeys.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        )
        func isHidden(_ key: String) -> Bool {
            hidden.contains(key.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
        }
        var items: [String] = []
        if !isHidden("assigned to"), let assignedTo = document.assignedTo {
            items.append("Assigned to: \(personLabel(assignedTo, roster: roster))")
        }
        for prop in document.customProperties {
            if isHidden(prop.key) { continue }
            let trimmedVal = prop.value.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmedVal.isEmpty {
                items.append(prop.key)
            } else {
                items.append("\(prop.key): \(trimmedVal)")
            }
        }
        if !isHidden("date"), let calDate = document.calendarDate {
            items.append("Date: \(calDate.formatted(date: .numeric, time: .omitted))")
        }
        if !isHidden("due"), let due = document.dueDate {
            items.append("Due: \(due.formatted(date: .numeric, time: .omitted))")
        }
        if !isHidden("date-range"), let range = document.dateRange {
            items.append("Date range: \(formattedDateRangeSummary(range))")
        }
        return items
    }

    static func personLabel(_ reference: String, roster: HouseholdRoster?) -> String {
        if let roster, let member = roster.member(for: reference) {
            let name = member.choiceLabel(in: roster)
            return member.active ? name : "\(name) (former member)"
        }
        return HouseholdMember.fallbackName(for: reference)
    }

    static func formattedDateRangeSummary(_ range: WorkspaceDateRange) -> String {
        if range.hasTime {
            return "\(range.start.formatted(date: .numeric, time: .shortened)) – \(range.end.formatted(date: .numeric, time: .shortened))"
        }
        if Calendar.current.isDate(range.start, inSameDayAs: range.end) {
            return range.start.formatted(date: .numeric, time: .omitted)
        }
        return "\(range.start.formatted(date: .numeric, time: .omitted)) – \(range.end.formatted(date: .numeric, time: .omitted))"
    }
}

private enum PropertyPanelMetrics {
    #if targetEnvironment(macCatalyst)
    static let isMac = true
    static let rowMinHeight: CGFloat = 28
    static let fieldHeight: CGFloat = 26
    static let iconButtonSize: CGFloat = 24
    static let rowSpacing: CGFloat = 2
    #else
    static let isMac = false
    static let rowMinHeight: CGFloat = 38
    static let fieldHeight: CGFloat = 36
    static let iconButtonSize: CGFloat = 44
    static let rowSpacing: CGFloat = 2
    #endif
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

struct InlinePropertiesSummaryBar: View {
    let source: String
    let roster: HouseholdRoster?
    var autoHiddenKeys: [String] = WorkspaceStore.defaultAutoHidePropertyKeys
    let isReadOnly: Bool
    let onTap: () -> Void

    var body: some View {
        let document = NoteDocument(source)
        let items = NotePropertiesView.summaryItems(
            for: document,
            roster: roster,
            autoHiddenKeys: autoHiddenKeys
        )
        let summaryText = items.joined(separator: " • ")

        Group {
            if !summaryText.isEmpty {
                if isReadOnly {
                    summaryLabel(summaryText)
                        .accessibilityLabel("Properties: \(summaryText)")
                        .accessibilityIdentifier("inline-properties-summary")
                } else {
                    Button(action: onTap) {
                        summaryLabel(summaryText)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Properties: \(summaryText)")
                    .accessibilityHint("Opens properties editor")
                    .accessibilityIdentifier("inline-properties-summary")
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func summaryLabel(_ text: String) -> some View {
        Text(text)
            .font(PropertyPanelMetrics.isMac ? .caption : .footnote)
            .foregroundStyle(HighContrastTint.secondaryText)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 2)
            .contentShape(Rectangle())
    }
}

struct InlinePropertiesPanel: View {
    enum LayoutStyle {
        case inline
        case inspector
    }

    let source: String
    let roster: HouseholdRoster?
    let isContact: Bool
    var isReadOnly: Bool = false
    var allowsArchiving: Bool = true
    var workspacePropertyKeys: [String] = []
    var allowedPropertyValues: [String: [String]] = [:]
    var layoutStyle: LayoutStyle = .inline
    let onChange: (NotePropertiesView.Change) throws -> Void
    let onHide: () -> Void

    @Environment(\.openURL) private var openURL
    #if targetEnvironment(macCatalyst)
    @Environment(\.workspaceOpenWebLink) private var openWebLink
    #endif
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .subheadline) private var keyColumnWidth: CGFloat = 112

    @State private var draftKey = ""
    @State private var draftValue = ""
    @State private var draftDate = Date()
    @State private var draftRangeStart = Calendar.current.startOfDay(for: Date())
    @State private var draftRangeEnd = Calendar.current.startOfDay(for: Date())
    @State private var draftRangeHasTime = false
    @State private var issue: String?
    @State private var focusedDraftField: DraftFocus?

    private enum DraftFocus: Hashable {
        case key
        case value
    }

    private enum DisplayRow: Identifiable {
        case archived
        case due
        case date
        case dateRange
        case person(NoteDocument.PersonField)
        case custom(NoteDocument.Property)

        var id: String {
            switch self {
            case .archived: return "builtin-archived"
            case .due: return "builtin-due"
            case .date: return "builtin-date"
            case .dateRange: return "builtin-date-range"
            case .person(let field): return "builtin-\(field.rawValue.lowercased())"
            case .custom(let prop): return "custom-\(prop.id)"
            }
        }
    }

    private var effectiveKeyColumnWidth: CGFloat {
        switch layoutStyle {
        case .inline:
            return PropertyPanelMetrics.isMac ? max(116, keyColumnWidth) : keyColumnWidth
        case .inspector:
            return PropertyPanelMetrics.isMac ? min(max(82, keyColumnWidth * 0.75), 96) : min(max(84, keyColumnWidth * 0.78), 100)
        }
    }

    var body: some View {
        let document = NoteDocument(source)
        let rows = orderedRows(for: document)
        let matchingSuggestions = filteredSuggestions(for: document)

        VStack(alignment: .leading, spacing: layoutStyle == .inspector ? 6 : PropertyPanelMetrics.rowSpacing) {
            if !document.canEditProperties {
                Text("This note’s properties can’t be edited.")
                    .font(.footnote)
                    .foregroundStyle(HighContrastTint.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.vertical, 4)
            } else {
                if rows.isEmpty && isReadOnly && layoutStyle == .inspector {
                    Text("No properties")
                        .font(.subheadline)
                        .foregroundStyle(HighContrastTint.secondaryText)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 4)
                }

                ForEach(rows) { row in
                    rowView(for: row, document: document)
                }

                if !isReadOnly {
                    addPropertyDraftRow(document: document, matchingSuggestions: matchingSuggestions)
                }

                if layoutStyle == .inline && (!rows.isEmpty || !isReadOnly) {
                    Divider()
                        .opacity(0.45)
                        .padding(.top, 4)
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("inline-properties-panel")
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
            let contactCustom = custom.filter { prop in
                !(prop.id == "type" && prop.value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "contact")
            }
            let priority = ["role", "phone", "mobile", "tel", "email", "company", "address", "website", "url"]
            var addedIDs: Set<String> = []
            for key in priority {
                if let prop = contactCustom.first(where: { $0.id == key }) {
                    result.append(.custom(prop))
                    addedIDs.insert(prop.id)
                }
            }
            for prop in contactCustom where !addedIDs.contains(prop.id) {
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
        } else {
            if allowsArchiving && document.isArchived {
                result.append(.archived)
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
            for prop in custom {
                result.append(.custom(prop))
            }
        }
        return result
    }

    @ViewBuilder
    private func rowView(for row: DisplayRow, document: NoteDocument) -> some View {
        switch row {
        case .archived:
            propertyRowLayout(
                key: propertyKeyLabel(title: "Archived"),
                value: Toggle(
                    "Archived",
                    isOn: Binding(
                        get: { document.isArchived },
                        set: { apply(.setArchived($0)) }
                    )
                )
                .labelsHidden()
                .disabled(isReadOnly)
                .accessibilityLabel("Archived")
                .accessibilityIdentifier("property-archived-toggle"),
                trailing: nil
            )
            .accessibilityIdentifier("property-archived-row")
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
                keyColumnWidth: effectiveKeyColumnWidth,
                isReadOnly: isReadOnly,
                allowedValues: allowedPropertyValues[property.id] ?? [],
                onSave: { newKey, newValue in
                    let trimmedKey = newKey.trimmingCharacters(in: .whitespacesAndNewlines)
                    let effectiveKey = trimmedKey.isEmpty ? property.key : trimmedKey
                    apply(.save(key: effectiveKey, value: newValue, renaming: property.key))
                },
                onDelete: {
                    apply(.remove(key: property.key))
                }
            )
        }
    }

    private func removeRowButton(title: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(HighContrastTint.secondaryText.opacity(0.8))
                .frame(width: PropertyPanelMetrics.iconButtonSize, height: PropertyPanelMetrics.iconButtonSize)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Remove \(title)")
        .accessibilityIdentifier("property-remove-\(id)")
    }

    private func dueRow(_ document: NoteDocument) -> some View {
        let canDelete = !isReadOnly && document.canEditDueDate
        let keyLabel = propertyKeyLabel(title: "Due")
        let valueControl = Group {
            if !document.canEditDueDate {
                Text("Can’t edit")
                    .font(.subheadline)
                    .foregroundStyle(HighContrastTint.secondaryText)
            } else if let currentDue = document.dueDate {
                if isReadOnly {
                    Text(currentDue.formatted(date: .abbreviated, time: .omitted))
                        .font(.subheadline)
                        .foregroundStyle(Color(.label))
                        .frame(maxWidth: .infinity, minHeight: PropertyPanelMetrics.rowMinHeight, alignment: .leading)
                } else {
                    HStack(spacing: 4) {
                        DatePicker(
                            "Due date",
                            selection: Binding(
                                get: { currentDue },
                                set: { apply(.setDueDate(NoteDocument.formatISODate($0))) }
                            ),
                            displayedComponents: .date
                        )
                        .labelsHidden()
                        .controlSize(PropertyPanelMetrics.isMac ? .small : .regular)
                        .accessibilityIdentifier("due-date-picker")
                        Spacer(minLength: 0)
                    }
                }
            }
        }
        return propertyRowLayout(
            key: keyLabel,
            value: valueControl,
            trailing: canDelete ? AnyView(removeRowButton(title: "Due", id: "due") { apply(.setDueDate(nil)) }) : nil
        )
    }

    private func calendarDateRow(_ document: NoteDocument) -> some View {
        let canDelete = !isReadOnly && document.canEditCalendarDate
        let keyLabel = propertyKeyLabel(title: "Date")
        let valueControl = Group {
            if !document.canEditCalendarDate {
                Text("Can’t edit")
                    .font(.subheadline)
                    .foregroundStyle(HighContrastTint.secondaryText)
            } else if let currentDate = document.calendarDate {
                if isReadOnly {
                    Text(currentDate.formatted(date: .abbreviated, time: .omitted))
                        .font(.subheadline)
                        .foregroundStyle(Color(.label))
                        .frame(maxWidth: .infinity, minHeight: PropertyPanelMetrics.rowMinHeight, alignment: .leading)
                } else {
                    HStack(spacing: 4) {
                        DatePicker(
                            "Date",
                            selection: Binding(
                                get: { currentDate },
                                set: { apply(.setCalendarDate(NoteDocument.formatISODate($0))) }
                            ),
                            displayedComponents: .date
                        )
                        .labelsHidden()
                        .controlSize(PropertyPanelMetrics.isMac ? .small : .regular)
                        .accessibilityIdentifier("calendar-date-picker")
                        Spacer(minLength: 0)
                    }
                }
            }
        }
        return propertyRowLayout(
            key: keyLabel,
            value: valueControl,
            trailing: canDelete ? AnyView(removeRowButton(title: "Date", id: "date") { apply(.setCalendarDate(nil)) }) : nil
        )
    }

    private func dateRangeRow(_ document: NoteDocument) -> some View {
        let canDelete = !isReadOnly && document.canEditDateRange
        let keyLabel = propertyKeyLabel(title: "Date range")
        let valueControl = Group {
            if !document.canEditDateRange {
                Text("Can’t edit")
                    .font(.subheadline)
                    .foregroundStyle(HighContrastTint.secondaryText)
            } else if let range = document.dateRange {
                if isReadOnly {
                    Text(NotePropertiesView.formattedDateRangeSummary(range))
                        .font(.subheadline)
                        .foregroundStyle(Color(.label))
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, minHeight: PropertyPanelMetrics.rowMinHeight, alignment: .leading)
                } else {
                    VStack(alignment: .leading, spacing: 4) {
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
                        .controlSize(PropertyPanelMetrics.isMac ? .small : .regular)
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
                        .controlSize(PropertyPanelMetrics.isMac ? .small : .regular)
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
                        .controlSize(PropertyPanelMetrics.isMac ? .small : .regular)
                        .accessibilityIdentifier("date-range-time-toggle")
                    }
                    .padding(.vertical, 2)
                }
            }
        }
        return propertyRowLayout(
            key: keyLabel,
            value: valueControl,
            trailing: canDelete ? AnyView(removeRowButton(title: "Date range", id: "date-range") { apply(.setDateRange(nil)) }) : nil,
            forceStacked: layoutStyle == .inspector
        )
    }

    private func personRow(_ field: NoteDocument.PersonField, document: NoteDocument) -> some View {
        let reference = document.assignedTo
        let editable = !isReadOnly && document.canEditPerson(field)
        let canClear = reference != nil && editable
        let keyLabel = propertyKeyLabel(title: field.rawValue)
        let valueControl = personPicker(field: field, reference: reference, editable: editable)
        let id = "assigned-to"
        return propertyRowLayout(
            key: keyLabel,
            value: valueControl,
            trailing: canClear ? AnyView(removeRowButton(title: field.rawValue, id: id) { apply(.setPerson(field: field, reference: nil)) }) : nil
        )
    }

    @ViewBuilder
    private func personPicker(
        field: NoteDocument.PersonField,
        reference: String?,
        editable: Bool,
        onSelected: ((String?) -> Void)? = nil
    ) -> some View {
        let member = reference.flatMap { roster?.member(for: $0) }
        let label = reference.map { NotePropertiesView.personLabel($0, roster: roster) } ?? "Choose member"

        if isReadOnly {
            Text(reference.map { NotePropertiesView.personLabel($0, roster: roster) } ?? "Not set")
                .font(.subheadline)
                .foregroundStyle(reference == nil ? HighContrastTint.secondaryText : Color(.label))
                .frame(maxWidth: .infinity, minHeight: PropertyPanelMetrics.rowMinHeight, alignment: .leading)
        } else if !editable {
            Text("Can’t edit")
                .font(.subheadline)
                .foregroundStyle(HighContrastTint.secondaryText)
        } else if roster?.choices.isEmpty == false {
            let selected = if let roster, let member, member.active {
                Optional(member.reference(in: roster))
            } else {
                reference
            }
            let displayTitle = selected.map { NotePropertiesView.personLabel($0, roster: roster) } ?? "Choose member"
            Menu {
                if let selected, member.map({ !$0.active || $0.hidden }) == true {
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
                .frame(maxWidth: .infinity, minHeight: PropertyPanelMetrics.rowMinHeight, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(field.rawValue), \(displayTitle)")
            .accessibilityValue(displayTitle)
            .accessibilityIdentifier("assigned-to-picker")
        } else {
            Text(roster == nil ? "Sync household members to assign" : label)
                .font(.subheadline)
                .foregroundStyle(HighContrastTint.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func propertyKeyLabel(title: String) -> some View {
        Text(title)
            .font(.subheadline)
            .foregroundStyle(HighContrastTint.secondaryText)
            .lineLimit(typeSize.isAccessibilitySize ? 2 : 1)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, minHeight: PropertyPanelMetrics.rowMinHeight, alignment: .leading)
    }

    @ViewBuilder
    private func propertyRowLayout<K: View, V: View>(
        key: K,
        value: V,
        trailing: AnyView?,
        forceStacked: Bool = false
    ) -> some View {
        if typeSize.isAccessibilitySize || forceStacked {
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .center, spacing: 6) {
                    key
                    if let trailing {
                        trailing
                    }
                }
                value
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 2)
        } else {
            HStack(alignment: .center, spacing: layoutStyle == .inspector ? 8 : 10) {
                key
                    .frame(width: effectiveKeyColumnWidth, alignment: .leading)
                value
                    .frame(maxWidth: .infinity, alignment: .leading)
                if let trailing {
                    trailing
                }
            }
            .frame(maxWidth: .infinity, minHeight: PropertyPanelMetrics.rowMinHeight, alignment: .leading)
        }
    }

    private func availableSuggestions(for document: NoteDocument) -> [String] {
        var existing = Set(document.customProperties.map(\.id))
        if document.dueDate != nil { existing.insert("due") }
        if document.calendarDate != nil { existing.insert("date") }
        if document.dateRange != nil { existing.insert("date-range") }
        if document.assignedTo != nil { existing.insert("assigned to") }

        let builtIn = isContact
            ? ["Role", "Phone", "Email", "Company", "Address", "Website", "Date", "Due", "date-range", "Assigned to"]
            : ["Date", "Due", "date-range", "Assigned to", "Status", "Role", "Phone", "Email"]

        var seen = existing
        var combined: [String] = []
        for key in allowedPropertyValues.keys.sorted() {
            let norm = key.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if !norm.isEmpty && seen.insert(norm).inserted {
                combined.append(key)
            }
        }
        for key in workspacePropertyKeys {
            let norm = key.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if !norm.isEmpty && seen.insert(norm).inserted {
                combined.append(key)
            }
        }
        for key in builtIn {
            let norm = key.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if seen.insert(norm).inserted {
                combined.append(key)
            }
        }
        return combined.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    private func filteredSuggestions(for document: NoteDocument) -> [String] {
        let all = availableSuggestions(for: document)
        let query = draftKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return all }
        return all.filter { $0.localizedCaseInsensitiveContains(query) }
    }

    private func addPropertyDraftRow(
        document: NoteDocument,
        matchingSuggestions: [String]
    ) -> some View {
        let kind = PropertyValueKind.classify(key: draftKey, value: draftValue)
        let trimmedKey = draftKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasDraft = !trimmedKey.isEmpty || !draftValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        let keyControl = HStack(spacing: 4) {
            InlinePropertyTextField(
                placeholder: "Property",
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
                autocapitalizationType: .none,
                autocorrectionType: .no,
                returnKeyType: .next,
                accessibilityLabel: "Property name",
                accessibilityIdentifier: "property-key",
                handlesArrowNavigation: false,
                onMoveUp: {},
                onMoveDown: {},
                onEscape: {
                    focusedDraftField = nil
                },
                onTab: {
                    if !trimmedKey.isEmpty {
                        focusedDraftField = .value
                    }
                },
                onSubmit: {
                    if kind == .due {
                        apply(.setDueDate(NoteDocument.formatISODate(draftDate)))
                        resetDraft(refocusKey: false)
                    } else if kind == .date {
                        apply(.setCalendarDate(NoteDocument.formatISODate(draftDate)))
                        resetDraft(refocusKey: false)
                    } else if kind == .dateRange {
                        apply(.setDateRange(WorkspaceDateRange(start: draftRangeStart, end: max(draftRangeEnd, draftRangeStart), hasTime: draftRangeHasTime)))
                        resetDraft(refocusKey: false)
                    } else if !trimmedKey.isEmpty {
                        focusedDraftField = .value
                    }
                }
            )

            if !matchingSuggestions.isEmpty {
                Menu {
                    ForEach(matchingSuggestions, id: \.self) { suggestion in
                        Button(suggestion) {
                            selectSuggestion(suggestion)
                        }
                    }
                } label: {
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(HighContrastTint.secondaryText)
                        .frame(width: 24, height: PropertyPanelMetrics.rowMinHeight)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Choose property")
            }
        }
        .padding(.horizontal, focusedDraftField == .key ? 6 : 0)
        .frame(maxWidth: .infinity, minHeight: PropertyPanelMetrics.rowMinHeight, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .stroke(focusedDraftField == .key ? Color(.separator) : Color.clear, lineWidth: 1)
        )

        let valueArea = Group {
            switch kind {
            case .due:
                HStack(spacing: 4) {
                    DatePicker("Due date", selection: $draftDate, displayedComponents: .date)
                        .labelsHidden()
                        .controlSize(PropertyPanelMetrics.isMac ? .small : .regular)
                        .accessibilityIdentifier("draft-due-date-picker")
                    Spacer(minLength: 4)
                    Button {
                        apply(.setDueDate(NoteDocument.formatISODate(draftDate)))
                        resetDraft(refocusKey: false)
                    } label: {
                        Image(systemName: "checkmark")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                            .frame(width: PropertyPanelMetrics.iconButtonSize, height: PropertyPanelMetrics.iconButtonSize)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Save due date")
                    .accessibilityIdentifier("property-save-button")
                }
            case .date:
                HStack(spacing: 4) {
                    DatePicker("Date", selection: $draftDate, displayedComponents: .date)
                        .labelsHidden()
                        .controlSize(PropertyPanelMetrics.isMac ? .small : .regular)
                        .accessibilityIdentifier("draft-calendar-date-picker")
                    Spacer(minLength: 4)
                    Button {
                        apply(.setCalendarDate(NoteDocument.formatISODate(draftDate)))
                        resetDraft(refocusKey: false)
                    } label: {
                        Image(systemName: "checkmark")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                            .frame(width: PropertyPanelMetrics.iconButtonSize, height: PropertyPanelMetrics.iconButtonSize)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Save date")
                    .accessibilityIdentifier("property-save-button")
                }
            case .dateRange:
                VStack(alignment: .leading, spacing: 4) {
                    let components: DatePickerComponents = draftRangeHasTime ? [.date, .hourAndMinute] : .date
                    DatePicker("Start", selection: $draftRangeStart, displayedComponents: components)
                        .font(.subheadline)
                        .controlSize(PropertyPanelMetrics.isMac ? .small : .regular)
                        .onChange(of: draftRangeStart) { _, next in
                            if draftRangeEnd < next { draftRangeEnd = next }
                        }
                    DatePicker("End", selection: $draftRangeEnd, in: draftRangeStart..., displayedComponents: components)
                        .font(.subheadline)
                        .controlSize(PropertyPanelMetrics.isMac ? .small : .regular)
                    HStack(spacing: 6) {
                        Toggle("Include time", isOn: $draftRangeHasTime)
                            .font(.footnote)
                            .controlSize(PropertyPanelMetrics.isMac ? .small : .regular)
                        Button {
                            apply(.setDateRange(WorkspaceDateRange(start: draftRangeStart, end: max(draftRangeEnd, draftRangeStart), hasTime: draftRangeHasTime)))
                            resetDraft(refocusKey: false)
                        } label: {
                            Image(systemName: "checkmark")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.primary)
                                .frame(width: PropertyPanelMetrics.iconButtonSize, height: PropertyPanelMetrics.iconButtonSize)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Save date range")
                        .accessibilityIdentifier("property-save-button")
                    }
                }
            case .person(let field):
                HStack(spacing: 4) {
                    personPicker(field: field, reference: nil, editable: true) { reference in
                        if let reference {
                            apply(.setPerson(field: field, reference: reference))
                            resetDraft(refocusKey: false)
                        }
                    }
                    Spacer(minLength: 0)
                }
            case .phone, .email, .url, .text:
                let draftAllowedChoices = allowedPropertyValues[NoteDocument.normalizedKey(trimmedKey)] ?? []
                if !trimmedKey.isEmpty && !draftAllowedChoices.isEmpty {
                    Menu {
                        ForEach(draftAllowedChoices, id: \.self) { choice in
                            Button {
                                do {
                                    try onChange(.save(key: trimmedKey, value: choice, renaming: nil))
                                    resetDraft(refocusKey: false)
                                } catch {
                                    issue = error.localizedDescription
                                }
                            } label: {
                                Text(choice)
                            }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Text("Choose…")
                                .font(.subheadline)
                                .foregroundStyle(HighContrastTint.secondaryText)
                            Image(systemName: "chevron.up.chevron.down")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(HighContrastTint.secondaryText)
                        }
                        .frame(maxWidth: .infinity, minHeight: PropertyPanelMetrics.rowMinHeight, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Choose value for \(trimmedKey)")
                    .accessibilityIdentifier("property-draft-choices-picker")
                } else {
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
                            onSubmit: { commitDraftProperty(refocusKey: true) },
                            onEndEditing: {
                                if !draftKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                    && !draftValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                    commitDraftProperty(refocusKey: false)
                                }
                            }
                        )
                        .frame(maxWidth: .infinity, minHeight: PropertyPanelMetrics.rowMinHeight, alignment: .leading)

                        if !trimmedKey.isEmpty {
                            Button {
                                commitDraftProperty(refocusKey: false)
                            } label: {
                                Image(systemName: "checkmark")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.primary)
                                    .frame(width: PropertyPanelMetrics.iconButtonSize, height: PropertyPanelMetrics.iconButtonSize)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Save property")
                            .accessibilityIdentifier("property-save-button")
                        }
                    }
                }
            }
        }

        let clearDraftButton: AnyView? = hasDraft ? AnyView(
            Button {
                resetDraft(refocusKey: false)
            } label: {
                Image(systemName: "xmark")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(HighContrastTint.secondaryText.opacity(0.8))
                    .frame(width: PropertyPanelMetrics.iconButtonSize, height: PropertyPanelMetrics.iconButtonSize)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Clear new property")
            .accessibilityIdentifier("property-cancel-button")
        ) : nil

        return propertyRowLayout(
            key: keyControl,
            value: valueArea,
            trailing: clearDraftButton,
            forceStacked: layoutStyle == .inspector && kind == .dateRange
        )
    }

    private func selectSuggestion(_ suggestion: String) {
        let kind = PropertyValueKind.classify(key: suggestion)
        switch kind {
        case .due:
            apply(.setDueDate(NoteDocument.formatISODate(Date())))
            resetDraft(refocusKey: false)
        case .date:
            apply(.setCalendarDate(NoteDocument.formatISODate(Date())))
            resetDraft(refocusKey: false)
        case .dateRange:
            let today = Calendar.current.startOfDay(for: Date())
            apply(.setDateRange(WorkspaceDateRange(start: today, end: today, hasTime: false)))
            resetDraft(refocusKey: false)
        case .person:
            draftKey = suggestion
            draftValue = ""
            focusedDraftField = nil
        case .phone, .email, .url, .text:
            draftKey = suggestion
            focusedDraftField = .value
        }
    }

    private func commitDraftProperty(refocusKey: Bool) {
        let key = draftKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return }
        let kind = PropertyValueKind.classify(key: key, value: draftValue)
        switch kind {
        case .due:
            apply(.setDueDate(NoteDocument.formatISODate(draftDate)))
            resetDraft(refocusKey: refocusKey)
        case .date:
            apply(.setCalendarDate(NoteDocument.formatISODate(draftDate)))
            resetDraft(refocusKey: refocusKey)
        case .dateRange:
            apply(.setDateRange(WorkspaceDateRange(start: draftRangeStart, end: max(draftRangeEnd, draftRangeStart), hasTime: draftRangeHasTime)))
            resetDraft(refocusKey: refocusKey)
        case .person:
            break
        case .phone, .email, .url, .text:
            let canonicalKey = ["role", "phone", "email", "address", "company", "website", "url"]
                .contains(key.lowercased()) ? key.lowercased() : key
            do {
                try onChange(.save(key: canonicalKey, value: draftValue.trimmingCharacters(in: .whitespacesAndNewlines), renaming: nil))
                resetDraft(refocusKey: refocusKey)
            } catch {
                issue = error.localizedDescription
            }
        }
    }

    private func resetDraft(refocusKey: Bool) {
        draftKey = ""
        draftValue = ""
        draftDate = Date()
        draftRangeStart = Calendar.current.startOfDay(for: Date())
        draftRangeEnd = draftRangeStart
        draftRangeHasTime = false
        focusedDraftField = refocusKey ? .key : nil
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
    let allowedValues: [String]
    let onSave: (String, String) -> Void
    let onDelete: () -> Void

    @Environment(\.openURL) private var openURL
    #if targetEnvironment(macCatalyst)
    @Environment(\.workspaceOpenWebLink) private var openWebLink
    #endif
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var draftKey: String
    @State private var draftValue: String
    @State private var isFocused = false
    @FocusState private var isKeyFocused: Bool

    init(
        property: NoteDocument.Property,
        keyColumnWidth: CGFloat,
        isReadOnly: Bool,
        allowedValues: [String] = [],
        onSave: @escaping (String, String) -> Void,
        onDelete: @escaping () -> Void
    ) {
        self.property = property
        self.keyColumnWidth = keyColumnWidth
        self.isReadOnly = isReadOnly
        self.allowedValues = allowedValues
        self.onSave = onSave
        self.onDelete = onDelete
        _draftKey = State(initialValue: property.key)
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
                    .frame(maxWidth: .infinity, minHeight: PropertyPanelMetrics.rowMinHeight, alignment: .leading)
            } else {
                TextField("Property", text: $draftKey)
                    .font(.subheadline)
                    .foregroundStyle(HighContrastTint.secondaryText)
                    .focused($isKeyFocused)
                    .submitLabel(.done)
                    .onSubmit { commitIfChanged() }
                    .onChange(of: isKeyFocused) { _, focused in
                        if !focused { commitIfChanged() }
                    }
                    .onChange(of: property.key) { _, external in
                        if !isKeyFocused && draftKey != external {
                            draftKey = external
                        }
                    }
                    .frame(maxWidth: .infinity, minHeight: PropertyPanelMetrics.rowMinHeight, alignment: .leading)
                    .accessibilityIdentifier("property-key-\(property.id)")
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
                    .frame(maxWidth: .infinity, minHeight: PropertyPanelMetrics.rowMinHeight, alignment: .leading)
                    .accessibilityLabel("\(displayKey), \(trimmed.isEmpty ? "Empty" : trimmed)")
                    .accessibilityIdentifier("property-value-\(property.id)")
            } else if !allowedValues.isEmpty {
                let currentTrimmed = draftValue.trimmingCharacters(in: .whitespacesAndNewlines)
                let displayTitle = currentTrimmed.isEmpty ? "Choose…" : currentTrimmed
                let hasCustomValue = !currentTrimmed.isEmpty
                    && !allowedValues.contains(where: { $0.caseInsensitiveCompare(currentTrimmed) == .orderedSame })
                Menu {
                    if hasCustomValue {
                        Button {
                        } label: {
                            Label(currentTrimmed, systemImage: "checkmark")
                        }
                    }
                    ForEach(allowedValues, id: \.self) { choice in
                        let isSelected = currentTrimmed.caseInsensitiveCompare(choice) == .orderedSame
                        Button {
                            guard !isSelected else { return }
                            draftValue = choice
                            onSave(draftKey, choice)
                        } label: {
                            if isSelected {
                                Label(choice, systemImage: "checkmark")
                            } else {
                                Text(choice)
                            }
                        }
                    }
                    if !currentTrimmed.isEmpty {
                        Divider()
                        Button {
                            draftValue = ""
                            onSave(draftKey, "")
                        } label: {
                            Text("Clear")
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(displayTitle)
                            .font(.subheadline)
                            .foregroundStyle(currentTrimmed.isEmpty ? HighContrastTint.secondaryText : Color(.label))
                            .lineLimit(typeSize.isAccessibilitySize ? 2 : 1)
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(HighContrastTint.secondaryText)
                    }
                    .frame(maxWidth: .infinity, minHeight: PropertyPanelMetrics.rowMinHeight, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(displayKey), \(displayTitle)")
                .accessibilityValue(displayTitle)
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
                .frame(maxWidth: .infinity, minHeight: PropertyPanelMetrics.rowMinHeight, alignment: .leading)
            }
        }
        .onChange(of: property.value) { _, external in
            if !isFocused && draftValue != external {
                draftValue = external
            }
        }

        let removeButton = Button(action: onDelete) {
            Image(systemName: "xmark")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(HighContrastTint.secondaryText.opacity(0.8))
                .frame(width: PropertyPanelMetrics.iconButtonSize, height: PropertyPanelMetrics.iconButtonSize)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Remove \(displayKey)")
        .accessibilityIdentifier("property-remove-\(property.id)")

        let valueWithActions = HStack(alignment: .center, spacing: 2) {
            valueArea
            trailingActionButtons
            if !isReadOnly {
                removeButton
            }
        }

        Group {
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .center, spacing: 6) {
                        keyLabel
                        if !isReadOnly {
                            removeButton
                        }
                    }
                    HStack(alignment: .center, spacing: 2) {
                        valueArea
                        trailingActionButtons
                    }
                }
                .padding(.vertical, 2)
            } else {
                HStack(alignment: .center, spacing: 10) {
                    keyLabel
                        .frame(width: keyColumnWidth, alignment: .leading)
                    valueWithActions
                }
                .frame(minHeight: PropertyPanelMetrics.rowMinHeight)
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
                            .foregroundStyle(.primary)
                            .frame(width: PropertyPanelMetrics.iconButtonSize, height: PropertyPanelMetrics.iconButtonSize)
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
                            .foregroundStyle(.primary)
                            .frame(width: PropertyPanelMetrics.iconButtonSize, height: PropertyPanelMetrics.iconButtonSize)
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
                        .foregroundStyle(.primary)
                        .frame(width: PropertyPanelMetrics.iconButtonSize, height: PropertyPanelMetrics.iconButtonSize)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Email \(trimmed)")
                .accessibilityIdentifier("property-email-\(property.id)")
            }
        case .url:
            if let webURL = ContactMessagingURL.web(trimmed) {
                Button {
                    #if targetEnvironment(macCatalyst)
                    if let validWeb = WorkspacePath.webURL(from: webURL.absoluteString),
                       WorkspaceNavigator.handleModifiedWebURLClick(validWeb, surface: .note, openWebLink: openWebLink) {
                        return
                    }
                    #endif
                    openURL(webURL)
                } label: {
                    Image(systemName: "arrow.up.right.square")
                        .font(.subheadline)
                        .foregroundStyle(.primary)
                        .frame(width: PropertyPanelMetrics.iconButtonSize, height: PropertyPanelMetrics.iconButtonSize)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                #if targetEnvironment(macCatalyst)
                .contextMenu {
                    if let validWeb = WorkspacePath.webURL(from: webURL.absoluteString), let openWebLink {
                        Button {
                            openWebLink(validWeb, .split(.right))
                        } label: {
                            Label("Open in Split Right", systemImage: "rectangle.split.2x1")
                        }
                        Button {
                            openWebLink(validWeb, .split(.down))
                        } label: {
                            Label("Open in Split Below", systemImage: "rectangle.split.1x2")
                        }
                        Button {
                            openWebLink(validWeb, .newTab)
                        } label: {
                            Label("Open in New Tab", systemImage: "plus.rectangle.on.rectangle")
                        }
                        Button {
                            openWebLink(validWeb, .newWindow)
                        } label: {
                            Label("Open in New Window", systemImage: "macwindow.badge.plus")
                        }
                        Divider()
                        Button {
                            openWebLink(validWeb, .externalApp)
                        } label: {
                            Label("Open in Default Browser", systemImage: "safari")
                        }
                    }
                }
                #endif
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
        let trimmedKey = draftKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveKey = trimmedKey.isEmpty ? property.key : trimmedKey
        let trimmedValue = draftValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if effectiveKey != property.key || trimmedValue != property.value {
            onSave(effectiveKey, trimmedValue)
        }
    }
}

private final class FullHeightPropertyUITextField: UITextField {
    var shouldBecomeFirstResponderOnWindow = false
    var handlesArrowNavigation = false
    var onMoveUp: (() -> Void)?
    var onMoveDown: (() -> Void)?
    var onEscape: (() -> Void)?
    var onTab: (() -> Void)?

    override var intrinsicContentSize: CGSize {
        let base = super.intrinsicContentSize
        return CGSize(width: UIView.noIntrinsicMetric, height: max(PropertyPanelMetrics.fieldHeight, base.height))
    }

    override var keyCommands: [UIKeyCommand]? {
        var commands = super.keyCommands ?? []
        if handlesArrowNavigation {
            let up = UIKeyCommand(input: UIKeyCommand.inputUpArrow, modifierFlags: [], action: #selector(handleMoveUp))
            up.wantsPriorityOverSystemBehavior = true
            let down = UIKeyCommand(input: UIKeyCommand.inputDownArrow, modifierFlags: [], action: #selector(handleMoveDown))
            down.wantsPriorityOverSystemBehavior = true
            let esc = UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(handleEscape))
            esc.wantsPriorityOverSystemBehavior = true
            commands.append(contentsOf: [up, down, esc])
        }
        if onTab != nil {
            let tab = UIKeyCommand(input: "\t", modifierFlags: [], action: #selector(handleTab))
            tab.wantsPriorityOverSystemBehavior = true
            commands.append(tab)
        }
        return commands
    }

    @objc private func handleMoveUp() { onMoveUp?() }
    @objc private func handleMoveDown() { onMoveDown?() }
    @objc private func handleEscape() { onEscape?() }
    @objc private func handleTab() { onTab?() }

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
    var handlesArrowNavigation: Bool = false
    var onMoveUp: (() -> Void)? = nil
    var onMoveDown: (() -> Void)? = nil
    var onEscape: (() -> Void)? = nil
    var onTab: (() -> Void)? = nil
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
        field.handlesArrowNavigation = handlesArrowNavigation
        field.onMoveUp = onMoveUp
        field.onMoveDown = onMoveDown
        field.onEscape = onEscape
        field.onTab = onTab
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

private final class EmojiPreferredTextField: UITextField {
    override var textInputContextIdentifier: String? { "" }

    override var textInputMode: UITextInputMode? {
        for mode in UITextInputMode.activeInputModes {
            if mode.primaryLanguage == "emoji" {
                return mode
            }
        }
        return super.textInputMode
    }
}

private struct EmojiKeyboardInput: UIViewRepresentable {
    @Environment(\.dynamicTypeSize) private var typeSize
    let onPickedEmoji: (String) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onPickedEmoji: onPickedEmoji)
    }

    func makeUIView(context: Context) -> UITextField {
        let tf = EmojiPreferredTextField()
        tf.accessibilityLabel = "Tap an emoji on your keyboard"
        tf.font = .preferredFont(forTextStyle: .title2)
        tf.adjustsFontForContentSizeCategory = true
        tf.textAlignment = .center
        tf.borderStyle = .none
        tf.backgroundColor = .clear
        tf.addTarget(context.coordinator, action: #selector(Coordinator.changed(_:)), for: .editingChanged)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            tf.becomeFirstResponder()
        }
        return tf
    }

    func updateUIView(_ uiView: UITextField, context: Context) {
        context.coordinator.onPickedEmoji = onPickedEmoji
        uiView.placeholder = typeSize.isAccessibilitySize ? "Emoji" : "Tap an emoji on your keyboard"
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextField, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite else { return nil }
        return CGSize(width: width, height: max(44, uiView.intrinsicContentSize.height))
    }

    final class Coordinator: NSObject {
        var onPickedEmoji: (String) -> Void

        init(onPickedEmoji: @escaping (String) -> Void) {
            self.onPickedEmoji = onPickedEmoji
        }

        @objc func changed(_ tf: UITextField) {
            let trimmed = (tf.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if let last = trimmed.last {
                let candidate = String(last)
                if NoteDocument.isEmoji(candidate) {
                    onPickedEmoji(candidate)
                }
            }
            tf.text = ""
        }
    }
}

struct PageIconButton: View {
    let text: String?
    var image: UIImage?
    var allowsEditing = true
    var minimumTapSize: CGFloat?
    let action: () -> Void

    var body: some View {
        if allowsEditing {
            Button(action: action) {
                icon
                    .frame(minWidth: minimumTapSize, minHeight: minimumTapSize)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(text == nil && image == nil ? "Add page icon" : "Change page icon")
        } else {
            icon.accessibilityHidden(true)
        }
    }

    @ViewBuilder
    private var icon: some View {
        if let image {
            Image(uiImage: image)
                .resizable()
                .scaledToFit()
                .frame(width: 34, height: 34)
        } else if let text {
            Text(text)
                .font(.system(size: 30))
        } else {
            Image(systemName: "face.smiling")
                .font(.system(size: 20))
                .foregroundStyle(.tertiary)
                .frame(width: 34, height: 34)
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                        .foregroundStyle(.tertiary)
                )
        }
    }
}

struct NoteIconEditor: View {
    let currentIcon: String?
    let onSave: (String?) throws -> Void
    @Environment(\.dismiss) private var dismiss
    @ScaledMetric(relativeTo: .title2) private var quickIconSize: CGFloat = 22
    @State private var issue: String?

    private let quickIcons = [
        "🏠", "📋", "📌", "✅", "🛒", "📅", "💡", "🛠️",
        "✈️", "🎄", "🎁", "🍽️", "🚗", "💰", "🏥", "📚",
        "💻", "🎯", "🌱", "🐾", "❤️", "⭐️", "🔥", "🎉"
    ]

    init(icon: String?, onSave: @escaping (String?) throws -> Void) {
        self.currentIcon = icon
        self.onSave = onSave
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    EmojiKeyboardInput { picked in
                        commit(picked)
                    }
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .padding(.horizontal, 16)
                    .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .accessibilityIdentifier("note-emoji-field")

                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 44), spacing: 8)], spacing: 10) {
                        ForEach(quickIcons, id: \.self) { icon in
                            Button {
                                commit(icon)
                            } label: {
                                Text(icon)
                                    .font(.system(size: min(quickIconSize, 30)))
                                    .frame(width: 44, height: 44)
                                    .background(
                                        currentIcon == icon ? Color(uiColor: .tertiarySystemFill) : .clear,
                                        in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    if let issue {
                        Text(issue)
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 8)
            }
            .scrollDismissesKeyboard(.never)
            .navigationTitle("Icon")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                if currentIcon != nil {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Remove", role: .destructive) {
                            commit(nil)
                        }
                    }
                }
            }
        }
        .presentationDetents([.medium])
    }

    private func commit(_ icon: String?) {
        do {
            try onSave(icon)
            dismiss()
        } catch {
            issue = error.localizedDescription
        }
    }
}

struct NotePropertiesInspectorView: View {
    let source: String
    let roster: HouseholdRoster?
    let isContact: Bool
    var isReadOnly: Bool = false
    var allowsArchiving: Bool = true
    var pageIcon: String? = nil
    var pageIconImage: UIImage? = nil
    var workspacePropertyKeys: [String] = []
    var allowedPropertyValues: [String: [String]] = [:]
    var readOnlyMetadataFields: [PathMetadataField] = []
    var isSheetPresentation: Bool = false
    let onSaveIcon: (String?) throws -> Void
    let onChange: (NotePropertiesView.Change) throws -> Void
    let onDismiss: () -> Void

    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .subheadline) private var iconKeyWidth: CGFloat = 92
    @State private var showsIconEditor = false

    private var iconText: String? {
        pageIcon.flatMap {
            $0.isEmpty || WorkspacePath.attachmentKind(for: $0) == .image ? nil : $0
        }
    }

    private var hasIcon: Bool {
        pageIconImage != nil || iconText != nil
    }

    private var showsIconRow: Bool {
        !isReadOnly || hasIcon
    }

    private var effectiveKeyColumnWidth: CGFloat {
        PropertyPanelMetrics.isMac ? min(max(82, iconKeyWidth * 0.88), 96) : min(max(84, iconKeyWidth * 0.9), 100)
    }

    var body: some View {
        Group {
            if isSheetPresentation {
                sheetBody
            } else {
                sidebarBody
            }
        }
        .sheet(isPresented: $showsIconEditor) {
            NoteIconEditor(icon: pageIcon, onSave: onSaveIcon)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("note-properties-inspector")
    }

    private var sheetBody: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if showsIconRow {
                        VStack(alignment: .leading, spacing: 0) {
                            iconRow
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(
                            Color(uiColor: .secondarySystemGroupedBackground),
                            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                        )
                    }

                    VStack(alignment: .leading, spacing: 0) {
                        InlinePropertiesPanel(
                            source: source,
                            roster: roster,
                            isContact: isContact,
                            isReadOnly: isReadOnly,
                            allowsArchiving: allowsArchiving,
                            workspacePropertyKeys: workspacePropertyKeys,
                            allowedPropertyValues: allowedPropertyValues,
                            layoutStyle: .inspector,
                            onChange: onChange,
                            onHide: onDismiss
                        )
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(
                        Color(uiColor: .secondarySystemGroupedBackground),
                        in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                    )

                    if !readOnlyMetadataFields.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Info")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(HighContrastTint.secondaryText)
                                .padding(.bottom, 2)
                            readOnlyMetadataSection
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .background(
                            Color(uiColor: .secondarySystemGroupedBackground),
                            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                        )
                        .accessibilityIdentifier("note-properties-info-section")
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("Properties")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", action: onDismiss)
                        .accessibilityIdentifier("note-properties-close")
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private var sidebarBody: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                Text("Properties")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(HighContrastTint.secondaryText)
                    .padding(.bottom, 2)

                if showsIconRow {
                    iconRow
                    Divider()
                        .opacity(0.45)
                }

                InlinePropertiesPanel(
                    source: source,
                    roster: roster,
                    isContact: isContact,
                    isReadOnly: isReadOnly,
                    allowsArchiving: allowsArchiving,
                    workspacePropertyKeys: workspacePropertyKeys,
                    allowedPropertyValues: allowedPropertyValues,
                    layoutStyle: .inspector,
                    onChange: onChange,
                    onHide: onDismiss
                )

                if !readOnlyMetadataFields.isEmpty {
                    Divider()
                        .opacity(0.45)
                        .padding(.top, 4)

                    Text("Info")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(HighContrastTint.secondaryText)
                        .padding(.bottom, 2)

                    readOnlyMetadataSection
                        .accessibilityIdentifier("note-properties-info-section")
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
        }
        .scrollDismissesKeyboard(.interactively)
        .scrollEdgeEffectStyle(.soft, for: [.top, .bottom])
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    @ViewBuilder
    private var readOnlyMetadataSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(readOnlyMetadataFields) { field in
                let formatted = field.value.displayText(roster: roster)
                if typeSize.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(field.label)
                            .font(.subheadline)
                            .foregroundStyle(HighContrastTint.secondaryText)
                        Text(formatted)
                            .font(.subheadline)
                            .foregroundStyle(Color(.label))
                            .textSelection(.enabled)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 2)
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("metadata-\(field.key)")
                } else {
                    HStack(alignment: .center, spacing: 8) {
                        Text(field.label)
                            .font(.subheadline)
                            .foregroundStyle(HighContrastTint.secondaryText)
                            .lineLimit(1)
                            .frame(width: effectiveKeyColumnWidth, alignment: .leading)
                        Text(formatted)
                            .font(.subheadline)
                            .foregroundStyle(Color(.label))
                            .lineLimit(2)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxWidth: .infinity, minHeight: PropertyPanelMetrics.rowMinHeight, alignment: .leading)
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("metadata-\(field.key)")
                }
            }
        }
    }

    @ViewBuilder
    private var iconRow: some View {
        let keyLabel = Text("Icon")
            .font(.subheadline)
            .foregroundStyle(HighContrastTint.secondaryText)
            .frame(maxWidth: .infinity, minHeight: PropertyPanelMetrics.rowMinHeight, alignment: .leading)

        let valueView = Group {
            if isReadOnly {
                iconPreviewLabel
                    .frame(maxWidth: .infinity, minHeight: PropertyPanelMetrics.rowMinHeight, alignment: .leading)
            } else {
                Button {
                    showsIconEditor = true
                } label: {
                    HStack(spacing: 6) {
                        iconPreviewLabel
                        Spacer(minLength: 4)
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(HighContrastTint.secondaryText)
                    }
                    .frame(maxWidth: .infinity, minHeight: PropertyPanelMetrics.rowMinHeight, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(hasIcon ? "Change page icon" : "Add page icon")
                .accessibilityIdentifier("property-page-icon-button")
            }
        }

        if typeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 2) {
                keyLabel
                valueView
            }
            .padding(.vertical, 2)
        } else {
            HStack(alignment: .center, spacing: 8) {
                keyLabel
                    .frame(width: effectiveKeyColumnWidth, alignment: .leading)
                valueView
            }
            .frame(maxWidth: .infinity, minHeight: PropertyPanelMetrics.rowMinHeight, alignment: .leading)
        }
    }

    @ViewBuilder
    private var iconPreviewLabel: some View {
        if let pageIconImage {
            HStack(spacing: 6) {
                Image(uiImage: pageIconImage)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 22, height: 22)
                Text("Custom")
                    .font(.subheadline)
                    .foregroundStyle(Color(.label))
            }
        } else if let iconText {
            Text(iconText)
                .font(.title3)
        } else {
            Text("Add icon…")
                .font(.subheadline)
                .foregroundStyle(HighContrastTint.secondaryText)
        }
    }
}
