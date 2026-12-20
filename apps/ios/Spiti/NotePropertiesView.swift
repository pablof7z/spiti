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
    enum ChangeReceipt {
        case updated
        case templateVariables([TemplateVariable])
    }

    enum Change {
        case save(key: String, value: String?, propertyType: PropertyType? = nil, renaming: String? = nil)
        case remove(key: String)
        case setIcon(String?)
        case setArchived(Bool)
        case setTemplateVariables([TemplateVariable], replacing: [TemplateVariable])

        func receipt(for savedSource: String) -> ChangeReceipt {
            if case .setTemplateVariables = self {
                return .templateVariables(NoteDocument(savedSource).templateVariables)
            }
            return .updated
        }

        func applying(to source: String) throws -> String {
            let document = NoteDocument(source)
            switch self {
            case .save(let key, let value, let propertyType, let previous):
                return try document.settingProperty(key: key, value: value, propertyType: propertyType, renaming: previous)
            case .remove(let key):
                return try document.removingProperty(key: key)
            case .setIcon(let icon):
                return try document.settingIcon(icon)
            case .setArchived(let archived):
                return try document.settingArchived(archived)
            case .setTemplateVariables(let variables, replacing: let previous):
                return try document.settingTemplateVariables(variables, replacing: previous)
            }
        }
    }

    static func summaryItems(
        for document: NoteDocument,
        roster: HouseholdRoster?,
        propertyRegistry: PropertyRegistry = .empty,
        autoHiddenKeys: [String] = WorkspaceStore.defaultAutoHidePropertyKeys
    ) -> [String] {
        let hidden = Set(autoHiddenKeys.map { PropertySchema.normalizeKey($0) })
        var items: [String] = []
        for entry in document.typedProperties(registry: propertyRegistry) {
            if hidden.contains(entry.property.id) { continue }
            let formatted = formattedSummaryValue(entry.parsed, raw: entry.property.value, roster: roster)
            if formatted.isEmpty {
                items.append(entry.property.key)
            } else {
                items.append("\(entry.property.key): \(formatted)")
            }
        }
        return items
    }

    static func formattedSummaryValue(
        _ parsed: ParsedPropertyValue,
        raw: String,
        roster: HouseholdRoster?
    ) -> String {
        switch parsed {
        case .date(_, let date):
            return date.formatted(date: .numeric, time: .omitted)
        case .datetime(_, let date, _):
            return date.formatted(date: .numeric, time: .shortened)
        case .dateRange(let range):
            return formattedDateRangeSummary(range)
        case .boolean(let flag):
            return flag ? "Yes" : "No"
        case .number(_, let rawNum):
            return rawNum
        case .path(let path):
            return path
        case .entityMember(let memberID, let fallback):
            if let roster, let member = roster.members.first(where: { $0.id == memberID }) {
                let name = member.choiceLabel(in: roster)
                return member.active ? name : "\(name) (former member)"
            }
            return fallback ?? memberID.uuidString
        case .text(let value):
            return value.trimmingCharacters(in: .whitespacesAndNewlines)
        case .mismatch(let rawText):
            return rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        }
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

struct InlinePropertiesSummaryBar: View {
    let source: String
    let roster: HouseholdRoster?
    var propertyRegistry: PropertyRegistry = .empty
    var autoHiddenKeys: [String] = WorkspaceStore.defaultAutoHidePropertyKeys
    let isReadOnly: Bool
    let onTap: () -> Void

    var body: some View {
        let document = NoteDocument(source)
        let items = NotePropertiesView.summaryItems(
            for: document,
            roster: roster,
            propertyRegistry: propertyRegistry,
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
    var hiddenEditablePropertyKeys: Set<String> = []
    var propertyRegistry: PropertyRegistry = .empty
    var workspacePaths: [String] = []
    var layoutStyle: LayoutStyle = .inline
    var onChangePropertyType: ((String, PropertyType) -> Void)? = nil
    var onOpenPath: ((String) -> Void)? = nil
    let onChange: (NotePropertiesView.Change) throws -> Void
    let onHide: () -> Void

    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .subheadline) private var keyColumnWidth: CGFloat = 132

    @State private var draftKey = ""
    @State private var draftValue = ""
    @State private var draftExplicitType: PropertyType? = nil
    @State private var draftDate = Date()
    @State private var draftBool = true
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
        case property(NoteDocument.Property)

        var id: String {
            switch self {
            case .archived: return "system-archived"
            case .property(let prop): return "prop-\(prop.id)"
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
        if allowsArchiving && document.isArchived {
            result.append(.archived)
        }
        for prop in document.userProperties {
            if hiddenEditablePropertyKeys.contains(PropertySchema.normalizeKey(prop.key)) {
                continue
            }
            if isContact && prop.id == "type" && prop.value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "contact" {
                continue
            }
            result.append(.property(prop))
        }
        return result
    }

    @ViewBuilder
    private func rowView(for row: DisplayRow, document: NoteDocument) -> some View {
        switch row {
        case .archived:
            propertyRowLayout(
                key: Text("Archived")
                    .font(.subheadline)
                    .foregroundStyle(HighContrastTint.secondaryText)
                    .frame(maxWidth: .infinity, minHeight: PropertyPanelMetrics.rowMinHeight, alignment: .leading),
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

        case .property(let property):
            let resolvedType = propertyRegistry.resolvedType(forKey: property.key, sampleRawValue: property.value)
            let parsed = PropertySchema.parseValue(property.value, as: resolvedType)
            InlineTypedPropertyRow(
                property: property,
                propertyType: resolvedType,
                parsedValue: parsed,
                roster: roster,
                isContact: isContact,
                workspacePaths: workspacePaths,
                keyColumnWidth: effectiveKeyColumnWidth,
                layoutStyle: layoutStyle,
                isReadOnly: isReadOnly,
                onChangeType: onChangePropertyType.map { handler in
                    { newType in handler(property.key, newType) }
                },
                onOpenPath: onOpenPath,
                onSave: { newKey, newValue, effectiveType in
                    let trimmedKey = newKey.trimmingCharacters(in: .whitespacesAndNewlines)
                    let targetKey = trimmedKey.isEmpty ? property.key : trimmedKey
                    apply(.save(key: targetKey, value: newValue, propertyType: effectiveType, renaming: property.key))
                },
                onDelete: {
                    apply(.remove(key: property.key))
                }
            )
        }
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
                    if let trailing { trailing }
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
                if let trailing { trailing }
            }
            .frame(maxWidth: .infinity, minHeight: PropertyPanelMetrics.rowMinHeight, alignment: .leading)
        }
    }

    private func availableSuggestions(for document: NoteDocument) -> [String] {
        var seen = Set(document.userProperties.map(\.id))
        var combined: [String] = []
        for key in workspacePropertyKeys + propertyRegistry.allRegisteredKeys {
            let norm = PropertySchema.normalizeKey(key)
            if !norm.isEmpty && !document.isReservedUserPropertyKey(norm) && seen.insert(norm).inserted {
                combined.append(key)
            }
        }
        return combined.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    private func filteredSuggestions(for document: NoteDocument) -> [String] {
        let all = availableSuggestions(for: document).filter {
            !hiddenEditablePropertyKeys.contains(PropertySchema.normalizeKey($0))
        }
        let query = draftKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return all }
        return all.filter { $0.localizedCaseInsensitiveContains(query) }
    }

    private var effectiveDraftType: PropertyType {
        if let explicit = draftExplicitType { return explicit }
        let trimmedKey = draftKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedKey.isEmpty, let registered = propertyRegistry.registeredType(forKey: trimmedKey) {
            return registered
        }
        return .string
    }

    private func addPropertyDraftRow(
        document: NoteDocument,
        matchingSuggestions: [String]
    ) -> some View {
        let draftType = effectiveDraftType
        let trimmedKey = draftKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasDraft = !trimmedKey.isEmpty || !draftValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        let keyControl = HStack(spacing: 4) {
            Menu {
                ForEach(PropertyType.allCases) { type in
                    Button {
                        draftExplicitType = type
                    } label: {
                        if draftType == type {
                            Label(type.displayName, systemImage: "checkmark")
                        } else {
                            Label(type.displayName, systemImage: type.systemImage)
                        }
                    }
                }
            } label: {
                Image(systemName: draftType.systemImage)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(HighContrastTint.secondaryText)
                    .frame(width: 20, height: PropertyPanelMetrics.rowMinHeight)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Property type: \(draftType.displayName)")
            .accessibilityIdentifier("draft-property-type-menu")

            InlinePropertyTextField(
                placeholder: "Property",
                text: $draftKey,
                isFocused: Binding(
                    get: { focusedDraftField == .key },
                    set: { focused in
                        if focused { focusedDraftField = .key }
                        else if focusedDraftField == .key { focusedDraftField = nil }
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
                onEscape: { focusedDraftField = nil },
                onTab: {
                    if !trimmedKey.isEmpty { focusedDraftField = .value }
                },
                onSubmit: {
                    guard !trimmedKey.isEmpty else { return }
                    if draftType == .date || draftType == .datetime || draftType == .dateRange || draftType == .boolean {
                        commitDraftProperty(refocusKey: false)
                    } else {
                        focusedDraftField = .value
                    }
                }
            )

            if !matchingSuggestions.isEmpty {
                Menu {
                    ForEach(matchingSuggestions, id: \.self) { suggestion in
                        let suggestedType = propertyRegistry.resolvedType(forKey: suggestion)
                        Button {
                            draftKey = suggestion
                            draftExplicitType = propertyRegistry.registeredType(forKey: suggestion)
                            if suggestedType == .string || suggestedType == .number {
                                focusedDraftField = .value
                            } else {
                                focusedDraftField = nil
                            }
                        } label: {
                            Label(suggestion, systemImage: suggestedType.systemImage)
                        }
                    }
                } label: {
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(HighContrastTint.secondaryText)
                        .frame(width: 22, height: PropertyPanelMetrics.rowMinHeight)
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
            switch draftType {
            case .date:
                HStack(spacing: 4) {
                    DatePicker("Date", selection: $draftDate, displayedComponents: .date)
                        .labelsHidden()
                        .controlSize(PropertyPanelMetrics.isMac ? .small : .regular)
                        .accessibilityIdentifier("draft-date-picker")
                    Spacer(minLength: 4)
                    if !trimmedKey.isEmpty {
                        saveDraftButton
                    }
                }

            case .datetime:
                HStack(spacing: 4) {
                    DatePicker("Date & Time", selection: $draftDate, displayedComponents: [.date, .hourAndMinute])
                        .labelsHidden()
                        .controlSize(PropertyPanelMetrics.isMac ? .small : .regular)
                        .accessibilityIdentifier("draft-datetime-picker")
                    Spacer(minLength: 4)
                    if !trimmedKey.isEmpty {
                        saveDraftButton
                    }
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
                        if !trimmedKey.isEmpty {
                            saveDraftButton
                        }
                    }
                }

            case .boolean:
                HStack(spacing: 6) {
                    Toggle("Value", isOn: $draftBool)
                        .labelsHidden()
                        .controlSize(PropertyPanelMetrics.isMac ? .small : .regular)
                        .accessibilityIdentifier("draft-boolean-toggle")
                    Spacer(minLength: 4)
                    if !trimmedKey.isEmpty {
                        saveDraftButton
                    }
                }

            case .entityMember:
                HStack(spacing: 4) {
                    if let roster, !roster.choices.isEmpty {
                        Menu {
                            ForEach(roster.choices) { choice in
                                Button(choice.choiceLabel(in: roster)) {
                                    guard !trimmedKey.isEmpty else { return }
                                    let ref = choice.reference(in: roster)
                                    if apply(.save(key: trimmedKey, value: ref, propertyType: .entityMember, renaming: nil)) {
                                        registerDraftTypeIfExplicit(key: trimmedKey, type: .entityMember)
                                        resetDraft(refocusKey: false)
                                    }
                                }
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Text("Choose member")
                                    .font(.subheadline)
                                    .foregroundStyle(HighContrastTint.secondaryText)
                                Image(systemName: "chevron.up.chevron.down")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(HighContrastTint.secondaryText)
                            }
                            .frame(maxWidth: .infinity, minHeight: PropertyPanelMetrics.rowMinHeight, alignment: .leading)
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("draft-member-picker")
                    } else {
                        Text("Sync household members")
                            .font(.subheadline)
                            .foregroundStyle(HighContrastTint.secondaryText)
                    }
                }

            case .path:
                HStack(spacing: 4) {
                    Menu {
                        ForEach(workspacePaths.prefix(40), id: \.self) { candidatePath in
                            Button(candidatePath) {
                                guard !trimmedKey.isEmpty else { return }
                                if apply(.save(key: trimmedKey, value: candidatePath, propertyType: .path, renaming: nil)) {
                                    registerDraftTypeIfExplicit(key: trimmedKey, type: .path)
                                    resetDraft(refocusKey: false)
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Text(draftValue.isEmpty ? "Choose note path" : draftValue)
                                .font(.subheadline)
                                .foregroundStyle(draftValue.isEmpty ? HighContrastTint.secondaryText : Color(.label))
                                .lineLimit(1)
                            Image(systemName: "chevron.up.chevron.down")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(HighContrastTint.secondaryText)
                        }
                        .frame(maxWidth: .infinity, minHeight: PropertyPanelMetrics.rowMinHeight, alignment: .leading)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("draft-path-picker")
                }

            case .number, .string:
                HStack(spacing: 4) {
                    InlinePropertyTextField(
                        placeholder: draftType == .number ? "0" : "Value",
                        text: $draftValue,
                        isFocused: Binding(
                            get: { focusedDraftField == .value },
                            set: { focused in
                                if focused { focusedDraftField = .value }
                                else if focusedDraftField == .value { focusedDraftField = nil }
                            }
                        ),
                        keyboardType: draftType == .number ? .decimalPad : .default,
                        autocapitalizationType: draftType == .number ? .none : .sentences,
                        autocorrectionType: draftType == .number ? .no : .default,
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
                        saveDraftButton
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
            forceStacked: layoutStyle == .inspector && draftType == .dateRange
        )
    }

    private var saveDraftButton: some View {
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

    private func registerDraftTypeIfExplicit(key: String, type: PropertyType) {
        if let explicit = draftExplicitType {
            onChangePropertyType?(key, explicit)
        } else if propertyRegistry.registeredType(forKey: key) == nil && type != .string {
            onChangePropertyType?(key, type)
        }
    }

    private func commitDraftProperty(refocusKey: Bool) {
        let key = draftKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return }
        if hiddenEditablePropertyKeys.contains(PropertySchema.normalizeKey(key)) {
            issue = "`\(key)` is managed by a plugin and cannot be edited in frontmatter."
            return
        }
        let type = effectiveDraftType
        let valueToSave: String
        switch type {
        case .date:
            valueToSave = NoteDocument.formatISODate(draftDate)
        case .datetime:
            valueToSave = NoteDocument.formatISODateTime(draftDate)
        case .dateRange:
            let range = WorkspaceDateRange(
                start: draftRangeStart,
                end: max(draftRangeEnd, draftRangeStart),
                hasTime: draftRangeHasTime
            )
            valueToSave = range.formattedYAML()
        case .boolean:
            valueToSave = draftBool ? "true" : "false"
        case .entityMember, .path, .number, .string:
            valueToSave = draftValue.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        registerDraftTypeIfExplicit(key: key, type: type)
        do {
            try onChange(.save(key: key, value: valueToSave, propertyType: type, renaming: nil))
            resetDraft(refocusKey: refocusKey)
        } catch {
            issue = error.localizedDescription
        }
    }

    private func resetDraft(refocusKey: Bool) {
        draftKey = ""
        draftValue = ""
        draftExplicitType = nil
        draftDate = Date()
        draftBool = true
        draftRangeStart = Calendar.current.startOfDay(for: Date())
        draftRangeEnd = draftRangeStart
        draftRangeHasTime = false
        focusedDraftField = refocusKey ? .key : nil
    }

    @discardableResult
    private func apply(_ change: NotePropertiesView.Change) -> Bool {
        do {
            try onChange(change)
            return true
        } catch {
            issue = error.localizedDescription
            return false
        }
    }
}

private struct InlineTypedPropertyRow: View {
    let property: NoteDocument.Property
    let propertyType: PropertyType
    let parsedValue: ParsedPropertyValue
    let roster: HouseholdRoster?
    let isContact: Bool
    let workspacePaths: [String]
    let keyColumnWidth: CGFloat
    let layoutStyle: InlinePropertiesPanel.LayoutStyle
    let isReadOnly: Bool
    let onChangeType: ((PropertyType) -> Void)?
    let onOpenPath: ((String) -> Void)?
    let onSave: (String, String, PropertyType) -> Void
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
        propertyType: PropertyType,
        parsedValue: ParsedPropertyValue,
        roster: HouseholdRoster?,
        isContact: Bool,
        workspacePaths: [String],
        keyColumnWidth: CGFloat,
        layoutStyle: InlinePropertiesPanel.LayoutStyle,
        isReadOnly: Bool,
        onChangeType: ((PropertyType) -> Void)?,
        onOpenPath: ((String) -> Void)?,
        onSave: @escaping (String, String, PropertyType) -> Void,
        onDelete: @escaping () -> Void
    ) {
        self.property = property
        self.propertyType = propertyType
        self.parsedValue = parsedValue
        self.roster = roster
        self.isContact = isContact
        self.workspacePaths = workspacePaths
        self.keyColumnWidth = keyColumnWidth
        self.layoutStyle = layoutStyle
        self.isReadOnly = isReadOnly
        self.onChangeType = onChangeType
        self.onOpenPath = onOpenPath
        self.onSave = onSave
        self.onDelete = onDelete
        _draftKey = State(initialValue: property.key)
        _draftValue = State(initialValue: property.value)
    }

    var body: some View {
        let keyColumn = HStack(spacing: 4) {
            typeMenuButton
            if isReadOnly {
                Text(property.key)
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
                    .onSubmit { commitKeyIfChanged() }
                    .onChange(of: isKeyFocused) { _, focused in
                        if !focused { commitKeyIfChanged() }
                    }
                    .onChange(of: property.key) { _, external in
                        if !isKeyFocused && draftKey != external { draftKey = external }
                    }
                    .frame(maxWidth: .infinity, minHeight: PropertyPanelMetrics.rowMinHeight, alignment: .leading)
                    .accessibilityIdentifier("property-key-\(property.id)")
            }
        }

        let deleteButton: AnyView? = isReadOnly ? nil : AnyView(
            Button(action: onDelete) {
                Image(systemName: "xmark")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(HighContrastTint.secondaryText.opacity(0.8))
                    .frame(width: PropertyPanelMetrics.iconButtonSize, height: PropertyPanelMetrics.iconButtonSize)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Remove \(property.key)")
            .accessibilityIdentifier("property-remove-\(property.id)")
        )

        let forceStacked = layoutStyle == .inspector && propertyType == .dateRange
        if typeSize.isAccessibilitySize || forceStacked {
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .center, spacing: 6) {
                    keyColumn
                    if let deleteButton { deleteButton }
                }
                valueControl
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 2)
            .accessibilityIdentifier("property-row-\(property.id)")
        } else {
            HStack(alignment: .center, spacing: layoutStyle == .inspector ? 8 : 10) {
                keyColumn
                    .frame(width: keyColumnWidth, alignment: .leading)
                valueControl
                    .frame(maxWidth: .infinity, alignment: .leading)
                if let deleteButton { deleteButton }
            }
            .frame(maxWidth: .infinity, minHeight: PropertyPanelMetrics.rowMinHeight, alignment: .leading)
            .accessibilityIdentifier("property-row-\(property.id)")
        }
    }

    @ViewBuilder
    private var typeMenuButton: some View {
        if let onChangeType, !isReadOnly {
            Menu {
                ForEach(PropertyType.allCases) { candidate in
                    Button {
                        onChangeType(candidate)
                    } label: {
                        if candidate == propertyType {
                            Label(candidate.displayName, systemImage: "checkmark")
                        } else {
                            Label(candidate.displayName, systemImage: candidate.systemImage)
                        }
                    }
                }
            } label: {
                Image(systemName: propertyType.systemImage)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(HighContrastTint.secondaryText)
                    .frame(width: 20, height: PropertyPanelMetrics.rowMinHeight)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Change type for \(property.key), currently \(propertyType.displayName)")
            .accessibilityIdentifier("property-type-menu-\(property.id)")
        } else {
            Image(systemName: propertyType.systemImage)
                .font(.caption.weight(.medium))
                .foregroundStyle(HighContrastTint.secondaryText)
                .frame(width: 18, height: PropertyPanelMetrics.rowMinHeight)
        }
    }

    @ViewBuilder
    private var valueControl: some View {
        switch parsedValue {
        case .mismatch(let rawText):
            mismatchView(rawText: rawText)

        case .date(_, let date):
            if isReadOnly {
                Text(date.formatted(date: .abbreviated, time: .omitted))
                    .font(.subheadline)
                    .frame(maxWidth: .infinity, minHeight: PropertyPanelMetrics.rowMinHeight, alignment: .leading)
            } else {
                HStack(spacing: 4) {
                    DatePicker(
                        property.key,
                        selection: Binding(
                            get: { date },
                            set: { onSave(property.key, NoteDocument.formatISODate($0), .date) }
                        ),
                        displayedComponents: .date
                    )
                    .labelsHidden()
                    .controlSize(PropertyPanelMetrics.isMac ? .small : .regular)
                    .accessibilityIdentifier("property-date-picker-\(property.id)")
                    Spacer(minLength: 0)
                }
            }

        case .datetime(_, let date, _):
            if isReadOnly {
                Text(date.formatted(date: .abbreviated, time: .shortened))
                    .font(.subheadline)
                    .frame(maxWidth: .infinity, minHeight: PropertyPanelMetrics.rowMinHeight, alignment: .leading)
            } else {
                HStack(spacing: 4) {
                    DatePicker(
                        property.key,
                        selection: Binding(
                            get: { date },
                            set: { onSave(property.key, NoteDocument.formatISODateTime($0), .datetime) }
                        ),
                        displayedComponents: [.date, .hourAndMinute]
                    )
                    .labelsHidden()
                    .controlSize(PropertyPanelMetrics.isMac ? .small : .regular)
                    .accessibilityIdentifier("property-datetime-picker-\(property.id)")
                    Spacer(minLength: 0)
                }
            }

        case .dateRange(let range):
            if isReadOnly {
                Text(NotePropertiesView.formattedDateRangeSummary(range))
                    .font(.subheadline)
                    .frame(maxWidth: .infinity, minHeight: PropertyPanelMetrics.rowMinHeight, alignment: .leading)
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    let components: DatePickerComponents = range.hasTime ? [.date, .hourAndMinute] : .date
                    DatePicker(
                        "Start",
                        selection: Binding(
                            get: { range.start },
                            set: { nextStart in
                                let updated = WorkspaceDateRange(start: nextStart, end: max(range.end, nextStart), hasTime: range.hasTime)
                                onSave(property.key, updated.formattedYAML(), .dateRange)
                            }
                        ),
                        displayedComponents: components
                    )
                    .font(.subheadline)
                    .controlSize(PropertyPanelMetrics.isMac ? .small : .regular)

                    DatePicker(
                        "End",
                        selection: Binding(
                            get: { range.end },
                            set: { nextEnd in
                                let updated = WorkspaceDateRange(start: range.start, end: max(nextEnd, range.start), hasTime: range.hasTime)
                                onSave(property.key, updated.formattedYAML(), .dateRange)
                            }
                        ),
                        in: range.start...,
                        displayedComponents: components
                    )
                    .font(.subheadline)
                    .controlSize(PropertyPanelMetrics.isMac ? .small : .regular)

                    Toggle(
                        "Include time",
                        isOn: Binding(
                            get: { range.hasTime },
                            set: { hasTime in
                                let updated = WorkspaceDateRange(start: range.start, end: range.end, hasTime: hasTime)
                                onSave(property.key, updated.formattedYAML(), .dateRange)
                            }
                        )
                    )
                    .font(.footnote)
                    .controlSize(PropertyPanelMetrics.isMac ? .small : .regular)
                }
            }

        case .boolean(let flag):
            HStack {
                Toggle(
                    property.key,
                    isOn: Binding(
                        get: { flag },
                        set: { onSave(property.key, $0 ? "true" : "false", .boolean) }
                    )
                )
                .labelsHidden()
                .disabled(isReadOnly)
                .controlSize(PropertyPanelMetrics.isMac ? .small : .regular)
                .accessibilityIdentifier("property-boolean-toggle-\(property.id)")
                Spacer(minLength: 0)
            }

        case .entityMember(let memberID, let fallbackLabel):
            memberPicker(memberID: memberID, fallbackLabel: fallbackLabel)

        case .path(let path):
            pathControl(path: path)

        case .number, .text:
            textControl
        }
    }

    @ViewBuilder
    private func mismatchView(rawText: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.caption)
                .foregroundStyle(.orange)
                .accessibilityLabel("Type mismatch: expected \(propertyType.displayName)")
            Text(rawText)
                .font(.subheadline)
                .foregroundStyle(Color(.label))
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
            if !isReadOnly {
                Menu {
                    if let onChangeType {
                        Button("Change type to Text") {
                            onChangeType(.string)
                        }
                    }
                    if propertyType == .date {
                        Button("Set to Today") {
                            onSave(property.key, NoteDocument.formatISODate(Date()), .date)
                        }
                    } else if propertyType == .boolean {
                        Button("Set to True") {
                            onSave(property.key, "true", .boolean)
                        }
                        Button("Set to False") {
                            onSave(property.key, "false", .boolean)
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .font(.subheadline)
                        .foregroundStyle(HighContrastTint.secondaryText)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("property-mismatch-menu-\(property.id)")
            }
        }
        .accessibilityIdentifier("property-mismatch-\(property.id)")
    }

    @ViewBuilder
    private func memberPicker(memberID: UUID, fallbackLabel: String?) -> some View {
        let member = roster?.members.first(where: { $0.id == memberID })
        let displayTitle: String = {
            if let roster, let member {
                let name = member.choiceLabel(in: roster)
                return member.active ? name : "\(name) (former member)"
            }
            return fallbackLabel ?? memberID.uuidString
        }()

        if isReadOnly || roster?.choices.isEmpty != false {
            Text(displayTitle)
                .font(.subheadline)
                .foregroundStyle(Color(.label))
                .frame(maxWidth: .infinity, minHeight: PropertyPanelMetrics.rowMinHeight, alignment: .leading)
        } else if let roster {
            Menu {
                ForEach(roster.choices) { choice in
                    Button {
                        onSave(property.key, choice.reference(in: roster), .entityMember)
                    } label: {
                        if choice.id == memberID {
                            Label(choice.choiceLabel(in: roster), systemImage: "checkmark")
                        } else {
                            Text(choice.choiceLabel(in: roster))
                        }
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Text(displayTitle)
                        .font(.subheadline)
                        .foregroundStyle(Color(.label))
                        .lineLimit(1)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(HighContrastTint.secondaryText)
                }
                .frame(maxWidth: .infinity, minHeight: PropertyPanelMetrics.rowMinHeight, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(property.key), \(displayTitle)")
            .accessibilityIdentifier("property-member-picker-\(property.id)")
        }
    }

    @ViewBuilder
    private func pathControl(path: String) -> some View {
        HStack(spacing: 4) {
            if let onOpenPath {
                Button {
                    onOpenPath(path)
                } label: {
                    Text(path)
                        .font(.subheadline)
                        .foregroundStyle(Color(.label))
                        .underline()
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, minHeight: PropertyPanelMetrics.rowMinHeight, alignment: .leading)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("property-path-open-\(property.id)")
            } else {
                Text(path)
                    .font(.subheadline)
                    .foregroundStyle(Color(.label))
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, minHeight: PropertyPanelMetrics.rowMinHeight, alignment: .leading)
            }
            if !isReadOnly && !workspacePaths.isEmpty {
                Menu {
                    ForEach(workspacePaths.prefix(40), id: \.self) { candidate in
                        Button {
                            onSave(property.key, candidate, .path)
                        } label: {
                            if candidate.caseInsensitiveCompare(path) == .orderedSame {
                                Label(candidate, systemImage: "checkmark")
                            } else {
                                Text(candidate)
                            }
                        }
                    }
                } label: {
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(HighContrastTint.secondaryText)
                        .frame(width: 22, height: PropertyPanelMetrics.rowMinHeight)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("property-path-picker-\(property.id)")
            }
        }
    }

    @ViewBuilder
    private var textControl: some View {
        if isReadOnly {
            let trimmed = draftValue.trimmingCharacters(in: .whitespacesAndNewlines)
            HStack(spacing: 4) {
                Text(trimmed.isEmpty ? "Empty" : trimmed)
                    .font(.subheadline)
                    .foregroundStyle(trimmed.isEmpty ? HighContrastTint.secondaryText : Color(.label))
                    .frame(maxWidth: .infinity, minHeight: PropertyPanelMetrics.rowMinHeight, alignment: .leading)
                valueActionButtons(for: trimmed)
            }
        } else {
            HStack(spacing: 4) {
                InlinePropertyTextField(
                    placeholder: propertyType == .number ? "0" : "Value",
                    text: $draftValue,
                    isFocused: $isFocused,
                    keyboardType: propertyType == .number ? .decimalPad : .default,
                    autocapitalizationType: propertyType == .number ? .none : .sentences,
                    autocorrectionType: propertyType == .number ? .no : .default,
                    returnKeyType: .done,
                    accessibilityLabel: property.key,
                    accessibilityIdentifier: "property-value-\(property.id)",
                    onSubmit: { commitValueIfChanged() },
                    onEndEditing: { commitValueIfChanged() }
                )
                .frame(maxWidth: .infinity, minHeight: PropertyPanelMetrics.rowMinHeight, alignment: .leading)
                .onChange(of: property.value) { _, external in
                    if !isFocused && draftValue != external { draftValue = external }
                }
                valueActionButtons(for: draftValue.trimmingCharacters(in: .whitespacesAndNewlines))
            }
        }
    }

    /// Value-based contact/link actions (never branching on hardcoded property key names).
    @ViewBuilder
    private func valueActionButtons(for trimmed: String) -> some View {
        if let webURL = ContactMessagingURL.web(trimmed),
           trimmed.lowercased().hasPrefix("http://") || trimmed.lowercased().hasPrefix("https://") {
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
            .accessibilityLabel("Open \(trimmed)")
            .accessibilityIdentifier("property-open-\(property.id)")
        } else if WorkspaceEntrySummary.looksLikeEmail(trimmed), let mailURL = ContactMessagingURL.email(trimmed) {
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
        } else if isContact && WorkspaceEntrySummary.looksLikePhoneNumber(trimmed),
                  let telURL = ContactMessagingURL.call(phone: trimmed) {
            Button {
                openURL(telURL)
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
        }
    }

    private func commitKeyIfChanged() {
        let trimmedKey = draftKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveKey = trimmedKey.isEmpty ? property.key : trimmedKey
        if effectiveKey != property.key {
            onSave(effectiveKey, property.value, propertyType)
        }
    }

    private func commitValueIfChanged() {
        let trimmedValue = draftValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedValue != property.value {
            onSave(property.key, trimmedValue, propertyType)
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
    var hiddenEditablePropertyKeys: Set<String> = []
    var propertyRegistry: PropertyRegistry = .empty
    var workspacePaths: [String] = []
    var readOnlyMetadataFields: [PathMetadataField] = []
    var isSheetPresentation: Bool = false
    var onChangePropertyType: ((String, PropertyType) -> Void)? = nil
    var onOpenPath: ((String) -> Void)? = nil
    let onSaveIcon: (String?) throws -> Void
    let onChange: (NotePropertiesView.Change) throws -> NotePropertiesView.ChangeReceipt
    let onDismiss: () -> Void

    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .subheadline) private var iconKeyWidth: CGFloat = 92
    @State private var showsIconEditor = false
    @State private var showsTemplateVariablesEditor = false

    private var parsedDocument: NoteDocument {
        NoteDocument(source)
    }

    private var showsTemplateVariablesRow: Bool {
        parsedDocument.isTemplate && parsedDocument.canEditStructuredProperties
    }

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
        .sheet(isPresented: $showsTemplateVariablesEditor) {
            TemplateVariablesEditorSheet(
                variables: parsedDocument.templateVariables,
                isReadOnly: isReadOnly,
                onSave: { updated, previous in
                    guard case .templateVariables(let saved) = try onChange(.setTemplateVariables(updated, replacing: previous)) else {
                        throw NoteDocument.EditError.unavailable
                    }
                    return saved
                }
            )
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

                    if showsTemplateVariablesRow {
                        VStack(alignment: .leading, spacing: 0) {
                            templateVariablesRow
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
                            propertyRegistry: propertyRegistry,
                            workspacePaths: workspacePaths,
                            layoutStyle: .inspector,
                            onChangePropertyType: onChangePropertyType,
                            onOpenPath: onOpenPath,
                            onChange: { _ = try onChange($0) },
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

                if showsTemplateVariablesRow {
                    templateVariablesRow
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
                    propertyRegistry: propertyRegistry,
                    workspacePaths: workspacePaths,
                    layoutStyle: .inspector,
                    onChangePropertyType: onChangePropertyType,
                    onOpenPath: onOpenPath,
                    onChange: { _ = try onChange($0) },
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
    private var templateVariablesRow: some View {
        let count = parsedDocument.templateVariables.count
        let summary = count == 0 ? "None" : (count == 1 ? "1 variable" : "\(count) variables")
        let keyLabel = Text("Variables")
            .font(.subheadline)
            .foregroundStyle(HighContrastTint.secondaryText)
            .frame(maxWidth: .infinity, minHeight: PropertyPanelMetrics.rowMinHeight, alignment: .leading)

        let actionButton = Button {
            showsTemplateVariablesEditor = true
        } label: {
            Text(summary)
                .font(.subheadline)
                .frame(maxWidth: .infinity, minHeight: PropertyPanelMetrics.rowMinHeight, alignment: .leading)
        }
        .accessibilityLabel("Template Variables, \(summary)")
        .accessibilityIdentifier("property-template-variables-button")

        inspectorPropertyRow(keyLabel, value: actionButton)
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

        inspectorPropertyRow(keyLabel, value: valueView)
    }

    @ViewBuilder
    private func inspectorPropertyRow<Key: View, Value: View>(_ key: Key, value: Value) -> some View {
        if typeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 2) {
                key
                value
            }
            .padding(.vertical, 2)
        } else {
            HStack(alignment: .center, spacing: 8) {
                key.frame(width: effectiveKeyColumnWidth, alignment: .leading)
                value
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
