import SpitiExtensionPoints
import SpitiDesignSystem
import SwiftUI
import UIKit
import SpitiCore

/// Single typed editing value for both draft ("Add property") and existing property rows.
enum EditablePropertyValue: Equatable {
    case date(Date)
    case datetime(Date)
    case dateRange(WorkspaceDateRange)
    case boolean(Bool)
    case entityMember(memberID: UUID?, fallbackLabel: String?)
    case path(String)
    case number(String)
    case text(String)

    var propertyType: PropertyType {
        switch self {
        case .date: return .date
        case .datetime: return .datetime
        case .dateRange: return .dateRange
        case .boolean: return .boolean
        case .entityMember: return .entityMember
        case .path: return .path
        case .number: return .number
        case .text: return .string
        }
    }

    var hasNonEmptyText: Bool {
        switch self {
        case .text(let value), .number(let value), .path(let value):
            return !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .date, .datetime, .dateRange, .boolean, .entityMember:
            return false
        }
    }

    static func defaultValue(
        for type: PropertyType,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> EditablePropertyValue {
        switch type {
        case .date:
            return .date(now)
        case .datetime:
            return .datetime(now)
        case .dateRange:
            let start = calendar.startOfDay(for: now)
            return .dateRange(WorkspaceDateRange(start: start, end: start, hasTime: false))
        case .boolean:
            return .boolean(true)
        case .entityMember:
            return .entityMember(memberID: nil, fallbackLabel: nil)
        case .path:
            return .path("")
        case .number:
            return .number("")
        case .string:
            return .text("")
        }
    }

    init?(parsed: ParsedPropertyValue, raw: String) {
        switch parsed {
        case .date(_, let date):
            self = .date(date)
        case .datetime(_, let date, _):
            self = .datetime(date)
        case .dateRange(let range):
            self = .dateRange(range)
        case .boolean(let flag):
            self = .boolean(flag)
        case .entityMember(let memberID, let fallbackLabel):
            self = .entityMember(memberID: memberID, fallbackLabel: fallbackLabel)
        case .path(let path):
            self = .path(path)
        case .number(_, let rawNum):
            self = .number(rawNum)
        case .text(let value):
            self = .text(value)
        case .mismatch:
            return nil
        }
    }

    func adapted(to type: PropertyType, now: Date = Date(), calendar: Calendar = .current) -> EditablePropertyValue {
        if propertyType == type { return self }
        switch (self, type) {
        case (.text(let value), .number):
            return .number(value)
        case (.number(let value), .string):
            return .text(value)
        default:
            return Self.defaultValue(for: type, now: now, calendar: calendar)
        }
    }

    func encodedYAML(roster: HouseholdRoster?) -> String {
        switch self {
        case .date(let date):
            return NoteDocument.formatISODate(date)
        case .datetime(let date):
            return NoteDocument.formatISODateTime(date)
        case .dateRange(let range):
            return WorkspaceDateRange(
                start: range.start,
                end: max(range.end, range.start),
                hasTime: range.hasTime
            ).formattedYAML()
        case .boolean(let flag):
            return flag ? "true" : "false"
        case .entityMember(let memberID, let fallbackLabel):
            if let memberID {
                if let roster, let member = roster.members.first(where: { $0.id == memberID }) {
                    return member.reference(in: roster)
                }
                if let fallbackLabel {
                    let trimmed = fallbackLabel.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty {
                        let label = trimmed
                            .replacingOccurrences(of: "[", with: "［")
                            .replacingOccurrences(of: "]", with: "］")
                            .components(separatedBy: .newlines)
                            .joined(separator: " ")
                        return "[@\(label)](\(HouseholdMember.memberDestination(for: memberID)))"
                    }
                }
                return memberID.uuidString
            }
            return (fallbackLabel ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        case .path(let path):
            return path.trimmingCharacters(in: .whitespacesAndNewlines)
        case .number(let raw):
            return raw.trimmingCharacters(in: .whitespacesAndNewlines)
        case .text(let raw):
            return raw.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }
}

/// Shared typed value editor reused by both `InlinePropertiesPanel` (draft row) and `InlineTypedPropertyRow` (existing row).
struct TypedPropertyValueEditor<Trailing: View>: View {
    enum Mode {
        case draft
        case existing(propertyID: String, propertyKey: String)

        var isDraft: Bool {
            if case .draft = self { return true }
            return false
        }

        private var existingInfo: (id: String, key: String)? {
            if case .existing(let id, let key) = self { return (id, key) }
            return nil
        }

        var datePickerLabel: String { existingInfo?.key ?? "Date" }
        var dateTimePickerLabel: String { existingInfo?.key ?? "Date & Time" }
        var booleanToggleLabel: String { existingInfo?.key ?? "Value" }
        var textFieldAccessibilityLabel: String { existingInfo?.key ?? "Property value" }
        var datePickerID: String { existingInfo.map { "property-date-picker-\($0.id)" } ?? "draft-date-picker" }
        var dateTimePickerID: String { existingInfo.map { "property-datetime-picker-\($0.id)" } ?? "draft-datetime-picker" }
        var booleanToggleID: String { existingInfo.map { "property-boolean-toggle-\($0.id)" } ?? "draft-boolean-toggle" }
        var memberPickerID: String { existingInfo.map { "property-member-picker-\($0.id)" } ?? "draft-member-picker" }
        var pathPickerID: String { existingInfo.map { "property-path-picker-\($0.id)" } ?? "draft-path-picker" }
        var pathOpenID: String? { existingInfo.map { "property-path-open-\($0.id)" } }
        var textFieldID: String { existingInfo.map { "property-value-\($0.id)" } ?? "property-value" }

        func memberAccessibilityLabel(displayTitle: String) -> String? {
            existingInfo.map { "\($0.key), \(displayTitle)" }
        }
    }

    @Binding var value: EditablePropertyValue
    let mode: Mode
    let roster: HouseholdRoster?
    let workspacePaths: [String]
    let isReadOnly: Bool
    @Binding var isTextFocused: Bool
    var onOpenPath: ((String) -> Void)? = nil
    var onImmediateSelection: ((EditablePropertyValue) -> Void)? = nil
    var onSubmitText: () -> Void = {}
    var onEndEditingText: () -> Void = {}
    @ViewBuilder let trailingAccessory: () -> Trailing

    var body: some View {
        switch value {
        case .date(let date):
            datePickerControl(date: date, includesTime: false)

        case .datetime(let date):
            datePickerControl(date: date, includesTime: true)

        case .dateRange(let range):
            dateRangeControl(range: range)

        case .boolean(let flag):
            booleanControl(flag: flag)

        case .entityMember(let memberID, let fallbackLabel):
            memberControl(memberID: memberID, fallbackLabel: fallbackLabel)

        case .path(let path):
            pathControl(path: path)

        case .number(let raw):
            textControl(raw: raw, isNumber: true)

        case .text(let raw):
            textControl(raw: raw, isNumber: false)
        }
    }

    @ViewBuilder
    private func datePickerControl(date: Date, includesTime: Bool) -> some View {
        if isReadOnly {
            Text(date.formatted(date: .abbreviated, time: includesTime ? .shortened : .omitted))
                .font(.subheadline)
                .frame(maxWidth: .infinity, minHeight: PropertyPanelMetrics.rowMinHeight, alignment: .leading)
        } else {
            HStack(spacing: 4) {
                DatePicker(
                    includesTime ? mode.dateTimePickerLabel : mode.datePickerLabel,
                    selection: Binding(
                        get: { date },
                        set: { value = includesTime ? .datetime($0) : .date($0) }
                    ),
                    displayedComponents: includesTime ? [.date, .hourAndMinute] : .date
                )
                .labelsHidden()
                .controlSize(PropertyPanelMetrics.isMac ? .small : .regular)
                .accessibilityIdentifier(includesTime ? mode.dateTimePickerID : mode.datePickerID)
                Spacer(minLength: mode.isDraft ? 4 : 0)
                trailingAccessory()
            }
        }
    }

    @ViewBuilder
    private func dateRangeControl(range: WorkspaceDateRange) -> some View {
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
                            value = .dateRange(
                                WorkspaceDateRange(start: nextStart, end: max(range.end, nextStart), hasTime: range.hasTime)
                            )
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
                            value = .dateRange(
                                WorkspaceDateRange(start: range.start, end: max(nextEnd, range.start), hasTime: range.hasTime)
                            )
                        }
                    ),
                    in: range.start...,
                    displayedComponents: components
                )
                .font(.subheadline)
                .controlSize(PropertyPanelMetrics.isMac ? .small : .regular)

                HStack(spacing: 6) {
                    Toggle(
                        "Include time",
                        isOn: Binding(
                            get: { range.hasTime },
                            set: { hasTime in
                                value = .dateRange(
                                    WorkspaceDateRange(start: range.start, end: range.end, hasTime: hasTime)
                                )
                            }
                        )
                    )
                    .font(.footnote)
                    .controlSize(PropertyPanelMetrics.isMac ? .small : .regular)
                    trailingAccessory()
                }
            }
        }
    }

    private func booleanControl(flag: Bool) -> some View {
        HStack(spacing: 6) {
            Toggle(
                mode.booleanToggleLabel,
                isOn: Binding(
                    get: { flag },
                    set: { value = .boolean($0) }
                )
            )
            .labelsHidden()
            .disabled(isReadOnly)
            .controlSize(PropertyPanelMetrics.isMac ? .small : .regular)
            .accessibilityIdentifier(mode.booleanToggleID)
            Spacer(minLength: mode.isDraft ? 4 : 0)
            trailingAccessory()
        }
    }

    @ViewBuilder
    private func memberControl(memberID: UUID?, fallbackLabel: String?) -> some View {
        let displayTitle: String = {
            if let memberID {
                return NotePropertiesView.memberDisplayLabel(
                    memberID: memberID,
                    fallback: fallbackLabel,
                    roster: roster
                )
            }
            return "Choose member"
        }()

        if let roster, !roster.choices.isEmpty, !isReadOnly {
            let menu = Menu {
                ForEach(roster.choices) { choice in
                    Button {
                        let picked = EditablePropertyValue.entityMember(
                            memberID: choice.id,
                            fallbackLabel: choice.choiceLabel(in: roster)
                        )
                        value = picked
                        onImmediateSelection?(picked)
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
                        .foregroundStyle(memberID == nil ? HighContrastTint.secondaryText : Color(.label))
                        .lineLimit(1)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(HighContrastTint.secondaryText)
                }
                .frame(maxWidth: .infinity, minHeight: PropertyPanelMetrics.rowMinHeight, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier(mode.memberPickerID)

            if let label = mode.memberAccessibilityLabel(displayTitle: displayTitle) {
                menu.accessibilityLabel(label)
            } else {
                menu
            }
        } else {
            Text(memberID == nil ? "Sync household members" : displayTitle)
                .font(.subheadline)
                .foregroundStyle(memberID == nil ? HighContrastTint.secondaryText : Color(.label))
                .frame(maxWidth: .infinity, minHeight: PropertyPanelMetrics.rowMinHeight, alignment: .leading)
        }
    }

    @ViewBuilder
    private func pathControl(path: String) -> some View {
        let trimmedPath = path.trimmingCharacters(in: .whitespacesAndNewlines)

        if mode.isDraft {
            Menu {
                pathMenuItems(currentPath: trimmedPath)
            } label: {
                HStack(spacing: 4) {
                    Text(trimmedPath.isEmpty ? "Choose note path" : trimmedPath)
                        .font(.subheadline)
                        .foregroundStyle(trimmedPath.isEmpty ? HighContrastTint.secondaryText : Color(.label))
                        .lineLimit(1)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(HighContrastTint.secondaryText)
                }
                .frame(maxWidth: .infinity, minHeight: PropertyPanelMetrics.rowMinHeight, alignment: .leading)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier(mode.pathPickerID)
        } else {
            HStack(spacing: 4) {
                if let onOpenPath, !trimmedPath.isEmpty {
                    let openButton = Button {
                        onOpenPath(trimmedPath)
                    } label: {
                        Text(trimmedPath)
                            .font(.subheadline)
                            .foregroundStyle(Color(.label))
                            .underline()
                            .lineLimit(1)
                            .frame(maxWidth: .infinity, minHeight: PropertyPanelMetrics.rowMinHeight, alignment: .leading)
                    }
                    .buttonStyle(.plain)
                    if let openID = mode.pathOpenID {
                        openButton.accessibilityIdentifier(openID)
                    } else {
                        openButton
                    }
                } else {
                    Text(trimmedPath)
                        .font(.subheadline)
                        .foregroundStyle(Color(.label))
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, minHeight: PropertyPanelMetrics.rowMinHeight, alignment: .leading)
                }
                if !isReadOnly && !workspacePaths.isEmpty {
                    Menu {
                        pathMenuItems(currentPath: trimmedPath)
                    } label: {
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(HighContrastTint.secondaryText)
                            .frame(width: 22, height: PropertyPanelMetrics.rowMinHeight)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier(mode.pathPickerID)
                }
            }
        }
    }

    @ViewBuilder
    private func pathMenuItems(currentPath: String) -> some View {
        ForEach(workspacePaths.prefix(40), id: \.self) { candidate in
            Button {
                let picked = EditablePropertyValue.path(candidate)
                value = picked
                onImmediateSelection?(picked)
            } label: {
                if !currentPath.isEmpty && candidate.caseInsensitiveCompare(currentPath) == .orderedSame {
                    Label(candidate, systemImage: "checkmark")
                } else {
                    Text(candidate)
                }
            }
        }
    }

    @ViewBuilder
    private func textControl(raw: String, isNumber: Bool) -> some View {
        if isReadOnly {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            HStack(spacing: 4) {
                Text(trimmed.isEmpty ? "Empty" : trimmed)
                    .font(.subheadline)
                    .foregroundStyle(trimmed.isEmpty ? HighContrastTint.secondaryText : Color(.label))
                    .frame(maxWidth: .infinity, minHeight: PropertyPanelMetrics.rowMinHeight, alignment: .leading)
                trailingAccessory()
            }
        } else {
            HStack(spacing: 4) {
                InlinePropertyTextField(
                    placeholder: isNumber ? "0" : "Value",
                    text: Binding(
                        get: { raw },
                        set: { value = isNumber ? .number($0) : .text($0) }
                    ),
                    isFocused: $isTextFocused,
                    keyboardType: isNumber ? .decimalPad : .default,
                    autocapitalizationType: isNumber ? .none : .sentences,
                    autocorrectionType: isNumber ? .no : .default,
                    returnKeyType: .done,
                    accessibilityLabel: mode.textFieldAccessibilityLabel,
                    accessibilityIdentifier: mode.textFieldID,
                    onSubmit: onSubmitText,
                    onEndEditing: onEndEditingText
                )
                .frame(maxWidth: .infinity, minHeight: PropertyPanelMetrics.rowMinHeight, alignment: .leading)
                trailingAccessory()
            }
        }
    }
}

struct InlineTypedPropertyRow: View {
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
        if case .mismatch(let rawText) = parsedValue {
            mismatchView(rawText: rawText)
        } else if let editable = EditablePropertyValue(parsed: parsedValue, raw: property.value) {
            TypedPropertyValueEditor(
                value: existingValueBinding(base: editable),
                mode: .existing(propertyID: property.id, propertyKey: property.key),
                roster: roster,
                workspacePaths: workspacePaths,
                isReadOnly: isReadOnly,
                isTextFocused: $isFocused,
                onOpenPath: onOpenPath,
                onSubmitText: { commitValueIfChanged() },
                onEndEditingText: { commitValueIfChanged() }
            ) {
                if propertyType == .string || propertyType == .number {
                    valueActionButtons(for: draftValue.trimmingCharacters(in: .whitespacesAndNewlines))
                }
            }
            .onChange(of: property.value) { _, external in
                if !isFocused && draftValue != external { draftValue = external }
            }
        }
    }

    private func existingValueBinding(base: EditablePropertyValue) -> Binding<EditablePropertyValue> {
        Binding(
            get: {
                switch base {
                case .number: return .number(draftValue)
                case .text: return .text(draftValue)
                default: return base
                }
            },
            set: { next in
                switch next {
                case .number(let raw), .text(let raw):
                    draftValue = raw
                default:
                    onSave(property.key, next.encodedYAML(roster: roster), next.propertyType)
                }
            }
        )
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
                            onSave(property.key, EditablePropertyValue.date(Date()).encodedYAML(roster: roster), .date)
                        }
                    } else if propertyType == .boolean {
                        Button("Set to True") {
                            onSave(property.key, EditablePropertyValue.boolean(true).encodedYAML(roster: roster), .boolean)
                        }
                        Button("Set to False") {
                            onSave(property.key, EditablePropertyValue.boolean(false).encodedYAML(roster: roster), .boolean)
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

    /// Value-based contact/link actions (never branching on hardcoded property key names).
    @ViewBuilder
    private func valueActionButtons(for trimmed: String) -> some View {
        if let webURL = ContactMessagingURL.web(trimmed),
           trimmed.lowercased().hasPrefix("http://") || trimmed.lowercased().hasPrefix("https://") {
            NavigationTargetButton(
                target: .webURL(
                    id: "property-web-\(property.id)-\(webURL.absoluteString)",
                    url: webURL,
                    surface: .note,
                    visibility: .always
                )
            ) { disposition in
                #if targetEnvironment(macCatalyst)
                let webLinkHandler = openWebLink
                #else
                let webLinkHandler: ((URL, Disposition) -> Void)? = nil
                #endif
                WorkspaceNavigator.openExternalURL(
                    webURL,
                    surface: .note,
                    disposition: disposition,
                    openURL: openURL,
                    openWebLink: webLinkHandler
                )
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

final class FullHeightPropertyUITextField: UITextField {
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

struct InlinePropertyTextField: UIViewRepresentable {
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
