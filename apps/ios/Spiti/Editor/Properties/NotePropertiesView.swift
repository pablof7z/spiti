import SwiftUI
import SpitiDesignSystem
import UIKit
import SpitiCore

extension WorkspacePropertyMutation {
    func receipt(for savedSource: String) -> NotePropertiesView.ChangeReceipt {
        if case .setTemplateVariables = self {
            return .templateVariables(NoteDocument(savedSource).templateVariables)
        }
        return .updated
    }
}

enum NotePropertiesView {
    enum ChangeReceipt {
        case updated
        case templateVariables([TemplateVariable])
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
            return memberDisplayLabel(memberID: memberID, fallback: fallback, roster: roster)
        case .text(let value):
            return value.trimmingCharacters(in: .whitespacesAndNewlines)
        case .mismatch(let rawText):
            return rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    static func memberDisplayLabel(
        memberID: UUID,
        fallback: String?,
        roster: HouseholdRoster?
    ) -> String {
        if let roster, let member = roster.members.first(where: { $0.id == memberID }) {
            let name = member.choiceLabel(in: roster)
            return member.active ? name : "\(name) (former member)"
        }
        return fallback ?? memberID.uuidString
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

enum PropertyPanelMetrics {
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
    let onChange: (WorkspacePropertyMutation) throws -> Void
    let onHide: () -> Void

    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .subheadline) private var keyColumnWidth: CGFloat = 132

    @State private var draftKey = ""
    @State private var draftExplicitType: PropertyType? = nil
    @State private var draftValue: EditablePropertyValue = .text("")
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
                    apply(.set(key: targetKey, value: newValue, propertyType: effectiveType, renaming: property.key))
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

    private func currentDraftValue(for type: PropertyType) -> EditablePropertyValue {
        draftValue.adapted(to: type)
    }

    private func addPropertyDraftRow(
        document: NoteDocument,
        matchingSuggestions: [String]
    ) -> some View {
        let draftType = effectiveDraftType
        let trimmedKey = draftKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let currentValue = currentDraftValue(for: draftType)
        let hasDraft = !trimmedKey.isEmpty || currentValue.hasNonEmptyText

        let keyControl = HStack(spacing: 4) {
            Menu {
                ForEach(PropertyType.allCases) { type in
                    Button {
                        draftExplicitType = type
                        draftValue = draftValue.adapted(to: type)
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
                            draftValue = draftValue.adapted(to: suggestedType)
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

        let valueArea = TypedPropertyValueEditor(
            value: Binding(
                get: { currentDraftValue(for: draftType) },
                set: { draftValue = $0 }
            ),
            mode: .draft,
            roster: roster,
            workspacePaths: workspacePaths,
            isReadOnly: false,
            isTextFocused: Binding(
                get: { focusedDraftField == .value },
                set: { focused in
                    if focused { focusedDraftField = .value }
                    else if focusedDraftField == .value { focusedDraftField = nil }
                }
            ),
            onImmediateSelection: { picked in
                guard !trimmedKey.isEmpty else { return }
                let encoded = picked.encodedYAML(roster: roster)
                if apply(.set(key: trimmedKey, value: encoded, propertyType: picked.propertyType, renaming: nil)) {
                    registerDraftTypeIfExplicit(key: trimmedKey, type: picked.propertyType)
                    resetDraft(refocusKey: false)
                }
            },
            onSubmitText: { commitDraftProperty(refocusKey: true) },
            onEndEditingText: {
                if !draftKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    && currentDraftValue(for: effectiveDraftType).hasNonEmptyText {
                    commitDraftProperty(refocusKey: false)
                }
            }
        ) {
            if !trimmedKey.isEmpty {
                saveDraftButton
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
        let type = effectiveDraftType
        let valueToSave = currentDraftValue(for: type).encodedYAML(roster: roster)
        do {
            try onChange(.set(key: key, value: valueToSave, propertyType: type, renaming: nil))
            registerDraftTypeIfExplicit(key: key, type: type)
            resetDraft(refocusKey: refocusKey)
        } catch {
            issue = error.localizedDescription
        }
    }

    private func resetDraft(refocusKey: Bool) {
        draftKey = ""
        draftExplicitType = nil
        draftValue = .text("")
        focusedDraftField = refocusKey ? .key : nil
    }

    @discardableResult
    private func apply(_ change: WorkspacePropertyMutation) -> Bool {
        do {
            try onChange(change)
            return true
        } catch {
            issue = error.localizedDescription
            return false
        }
    }
}
