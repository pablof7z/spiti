import SpitiExtensionPoints
import SpitiDesignSystem
import SwiftUI
import SpitiCore

/// Live-updating single-criterion editor used both inside `FilterBuilderPopover` drill-down
/// and directly inside a per-pill `.popover`. Uses a native `Exclude` switch across all filters
/// and delegates path and date criteria to `FilterPathCriterionView` and `FilterDateCriterionSection`.
struct FilterCriterionEditorView: View {
    let store: WorkspaceStore
    @Binding var filter: FilterGroup
    let field: FilterField
    let isStandalone: Bool
    var onFilterChanged: (() -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.filterPresentation) private var filterPresentation
    @State private var state: FilterCriterionEditorState
    @State private var searchText = ""
    @FocusState private var dateWindowDaysFocused: Bool
    @State private var liveMetadataRevision: UInt64 = 0

    init(
        store: WorkspaceStore,
        filter: Binding<FilterGroup>,
        existingRuleID: String?,
        field: FilterField,
        initialRule: FilterRule?,
        isStandalone: Bool = false,
        onFilterChanged: (() -> Void)? = nil
    ) {
        self.store = store
        self._filter = filter
        self.field = field
        self.isStandalone = isStandalone
        self.onFilterChanged = onFilterChanged
        let defaultPropertyMode: PropertyFilterMode
        if case .property(let key) = field {
            if store.pluginHost.computedPropertyDescriptor(forKey: key)?.kind == .boolean
                || store.pluginHost.persistedPluginPropertyDescriptor(forKey: key)?.propertyType == .boolean {
                defaultPropertyMode = .values
            } else if let explicit = store.propertyRegistry.registeredType(forKey: key) {
                switch explicit {
                case .date, .datetime, .dateRange:
                    defaultPropertyMode = .date
                default:
                    defaultPropertyMode = .values
                }
            } else {
                let sample = store.index.propertyValueSummaries(forKey: key).first?.value
                let inferred = store.propertyRegistry.resolvedType(forKey: key, sampleRawValue: sample)
                switch inferred {
                case .date, .datetime, .dateRange:
                    defaultPropertyMode = .date
                default:
                    defaultPropertyMode = Self.inferredPropertyMode(forKey: key, in: store.index)
                }
            }
        } else {
            defaultPropertyMode = .values
        }
        _state = State(initialValue: FilterCriterionEditorState(
            existingRuleID: existingRuleID,
            field: field,
            initialRule: initialRule,
            defaultPropertyMode: defaultPropertyMode
        ))
    }

    static func inferredPropertyMode(forKey key: String, in index: WorkspaceIndex) -> PropertyFilterMode {
        let summaries = index.propertyValueSummaries(forKey: key)
        guard !summaries.isEmpty else { return .values }
        let allDates = summaries.allSatisfy { NoteDocument.parseFlexibleDate($0.value) != nil }
        return allDates ? .date : .values
    }

    private var hasRuleInFilter: Bool {
        filter.children.contains { node in
            if case .rule(let r) = node { return r.id == state.ruleID }
            return false
        }
    }

    private var englishPreview: String? {
        state.builtRule.map { ViewRuleFormatter.englishPhrase(for: $0, roster: store.roster) }
    }

    var body: some View {
        let _ = liveMetadataRevision
        Group {
            if field == .path {
                FilterPathCriterionView(
                    store: store,
                    state: $state,
                    searchText: $searchText,
                    englishPreview: englishPreview
                )
            } else {
                standardListBody
            }
        }
        .navigationTitle(field == .path ? "Folder / Path" : field.label)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if isStandalone {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .buttonStyle(.glassProminent)
                        .tint(Color.spitiAccent)
                        .accessibilityIdentifier("criterion-done-button")
                }
            }
            if dateWindowDaysFocused {
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") { dateWindowDaysFocused = false }
                        .accessibilityIdentifier("criterion-date-window-keyboard-done")
                }
            }
        }
        .onChange(of: state) { _, _ in syncToFilter() }
        .onReceive(store.livePropertySignalBus.publisherForAnyChange()) {
            liveMetadataRevision &+= 1
        }
    }

    private func syncToFilter() {
        if state.isWaitingForRelativeAmount { return }
        if let updated = state.builtRule {
            if let idx = filter.children.firstIndex(where: {
                if case .rule(let r) = $0 { return r.id == state.ruleID }
                return false
            }) {
                filter.children[idx] = .rule(updated)
            } else {
                filter.children.append(.rule(updated))
            }
        } else {
            filter.children.removeAll { node in
                if case .rule(let r) = node { return r.id == state.ruleID }
                return false
            }
        }
        onFilterChanged?()
    }

    private func removeThisRule() {
        filter.children.removeAll { node in
            if case .rule(let r) = node { return r.id == state.ruleID }
            return false
        }
        onFilterChanged?()
        if isStandalone {
            dismiss()
        }
    }

    // MARK: - Standard List-Based Criteria

    private var computedPropertyDescriptor: ComputedPropertyDescriptor? {
        guard case .property(let key) = field else { return nil }
        return store.pluginHost.computedPropertyDescriptor(forKey: key)
    }

    private var isBooleanComputedProperty: Bool {
        computedPropertyDescriptor?.kind == .boolean
    }

    private var isPropertyField: Bool {
        field.isPropertyField
    }

    private var resolvedPropertyType: PropertyType? {
        guard case .property(let key) = field else { return nil }
        if isBooleanComputedProperty { return .boolean }
        if let persisted = store.pluginHost.persistedPluginPropertyDescriptor(forKey: key) {
            return PropertyType(ffi: persisted.propertyType)
        }
        let sample = store.index.propertyValueSummaries(forKey: key).first?.value
        return store.propertyRegistry.resolvedType(forKey: key, sampleRawValue: sample)
    }

    private var inlineSearchPrompt: String {
        switch field {
        case .tags: return "Search tags"
        case .property:
            if resolvedPropertyType == .entityMember { return "Search people" }
            return "Search or enter value"
        default: return "Search"
        }
    }

    private var standardListBody: some View {
        List {
            if isPropertyField && !isBooleanComputedProperty && resolvedPropertyType != .entityMember && resolvedPropertyType != .boolean {
                Section {
                    Picker("Filter as", selection: $state.propertyMode) {
                        ForEach(PropertyFilterMode.allCases) { mode in
                            Text(mode.label).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                    .accessibilityLabel("Property filter type")
                    .accessibilityIdentifier("criterion-property-mode-picker")
                }
            }

            if field == .tags || (isPropertyField && !isBooleanComputedProperty && resolvedPropertyType != .boolean && state.propertyMode == .values) {
                Section {
                    FilterInlineSearchBar(
                        prompt: inlineSearchPrompt,
                        searchText: $searchText,
                        onSubmit: isPropertyField ? { submitTypedPropertyValue() } : nil
                    )
                    .listRowInsets(EdgeInsets(top: 6, leading: 12, bottom: 6, trailing: 12))
                    .listRowBackground(Color.clear)
                }
            }

            if !state.usesDateEditor {
                if let currentPresence = state.presenceOp {
                    Section {
                        Picker(
                            "Match",
                            selection: Binding(
                                get: { currentPresence },
                                set: { state.presenceOp = $0 }
                            )
                        ) {
                            Text("Is set").tag(FilterOperator.exists)
                            Text("Is empty").tag(FilterOperator.isEmpty)
                        }
                        .accessibilityIdentifier("criterion-presence-picker")
                    } footer: {
                        if let preview = englishPreview {
                            Text(preview)
                                .foregroundStyle(.secondary)
                                .accessibilityIdentifier("criterion-english-preview")
                        }
                    }
                } else if state.showsExcludeSwitch {
                    Section {
                        Toggle("Exclude", isOn: $state.isNegated)
                            .toggleStyle(.switch)
                            .accessibilityIdentifier("criterion-negate-toggle")
                    } footer: {
                        if let preview = englishPreview {
                            Text(preview)
                                .foregroundStyle(state.isNegated ? Color.red : Color.secondary)
                                .accessibilityIdentifier("criterion-english-preview")
                        }
                    }
                } else if let preview = englishPreview {
                    Section {
                        Text(preview)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .accessibilityIdentifier("criterion-english-preview")
                    }
                }
            }

            criterionBody

            if hasRuleInFilter {
                Section {
                    Button("Remove Filter", role: .destructive) {
                        removeThisRule()
                    }
                    .accessibilityIdentifier("criterion-remove-button")
                }
            }
        }
        .listStyle(.insetGrouped)
        .accessibilityIdentifier("filter-criteria-list")
    }

    @ViewBuilder
    private var criterionBody: some View {
        switch field {
        case .tags:
            tagsPickerSection
        case .mentions:
            mentionsPickerSection
        case .type:
            typePickerSection
        case .status:
            statusPickerSection
        case .path:
            EmptyView()
        case .text:
            textPickerSection
        case .property(let key):
            if state.propertyMode == .date {
                FilterDateCriterionSection(
                    field: field,
                    roster: store.roster,
                    state: $state,
                    englishPreview: englishPreview,
                    dateWindowDaysFocused: $dateWindowDaysFocused
                )
            } else if resolvedPropertyType == .entityMember {
                memberPropertyPickerSection(forKey: key)
            } else {
                propertyPickerSection(forKey: key)
            }
        case .presence:
            EmptyView()
        case .createdAt, .updatedAt, .lastPresence:
            FilterDateCriterionSection(
                field: field,
                roster: store.roster,
                state: $state,
                englishPreview: englishPreview,
                dateWindowDaysFocused: $dateWindowDaysFocused
            )
        }
    }

    // MARK: - Tags

    static func filterTags(
        _ tags: [WorkspaceTagSummary],
        matching rawQuery: String
    ) -> [WorkspaceTagSummary] {
        let trimmed = rawQuery.trimmingCharacters(in: CharacterSet(charactersIn: "# \t\n"))
        guard !trimmed.isEmpty else { return tags }
        let foldedQuery = trimmed.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
        let typoQuery = TypoQuery(trimmed)
        return tags
            .compactMap { summary -> (summary: WorkspaceTagSummary, score: Int)? in
                let foldedTag = summary.tag.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
                if let match = QuickOpenFuzzyMatcher.match(query: foldedQuery, candidate: foldedTag) {
                    return (summary, match.score)
                }
                if typoQuery?.matches(summary.tag) == true {
                    return (summary, Int.min / 2)
                }
                return nil
            }
            .sorted { lhs, rhs in
                if lhs.score != rhs.score { return lhs.score > rhs.score }
                if lhs.summary.count != rhs.summary.count { return lhs.summary.count > rhs.summary.count }
                return lhs.summary.tag.localizedCaseInsensitiveCompare(rhs.summary.tag) == .orderedAscending
            }
            .map(\.summary)
    }

    private var filteredTags: [WorkspaceTagSummary] {
        Self.filterTags(store.index.allTags, matching: searchText)
    }

    private var tagsPickerSection: some View {
        Section {
            if filteredTags.isEmpty {
                let typed = searchText.trimmingCharacters(in: CharacterSet(charactersIn: "# \t\n")).lowercased()
                if !typed.isEmpty {
                    TagFilterSwitch(tag: typed, isOn: selection(for: typed))
                        .accessibilityIdentifier("criterion-tag-\(typed)")
                } else {
                    Text("No tags yet")
                        .foregroundStyle(.secondary)
                }
            } else {
                ForEach(filteredTags) { summary in
                    TagFilterSwitch(
                        tag: summary.tag,
                        count: summary.count,
                        isOn: selection(for: summary.tag)
                    )
                    .accessibilityIdentifier("criterion-tag-\(summary.tag)")
                }
            }
        }
    }

    // MARK: - Entity: Member Property

    private func memberPropertyPickerSection(forKey key: String) -> some View {
        let trimmed = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let members = (store.roster?.choices ?? []).filter { member in
            trimmed.isEmpty || member.name.lowercased().contains(trimmed)
        }
        return Group {
            Section {
                if trimmed.isEmpty || "current user".contains(trimmed) || "me".contains(trimmed) {
                    optionSwitch(
                        title: "Current user",
                        token: ViewAssigneeToken.currentUser,
                        leadingIcon: "person.fill"
                    )
                }
                ForEach(members) { member in
                    Toggle(isOn: selection(for: member.id.uuidString)) {
                        HStack(spacing: 12) {
                            ContactAvatarBadge(name: member.name, size: 26)
                                .accessibilityHidden(true)
                            Text(member.name)
                        }
                    }
                    .toggleStyle(.switch)
                    .accessibilityIdentifier("criterion-member-\(member.name)")
                }
            }
            Section {
                presenceSwitch(title: "Any person", op: .exists, leadingIcon: "person.fill.checkmark")
                presenceSwitch(title: "Empty", op: .isEmpty, leadingIcon: "person.slash")
            }
        }
    }

    // MARK: - Mentions

    private var mentionsPickerSection: some View {
        let trimmed = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let members = (store.roster?.choices ?? []).filter { member in
            trimmed.isEmpty || member.name.lowercased().contains(trimmed)
        }
        return Section {
            if trimmed.isEmpty || "current user".contains(trimmed) || "me".contains(trimmed) {
                optionSwitch(
                    title: "Current user",
                    token: ViewAssigneeToken.currentUser,
                    leadingIcon: "person.fill"
                )
            }
            if trimmed.isEmpty || "any mention".contains(trimmed) {
                presenceSwitch(
                    title: "Any mention",
                    op: .exists,
                    leadingIcon: "at"
                )
            }
            if trimmed.isEmpty || "no mentions".contains(trimmed) {
                presenceSwitch(
                    title: "No mentions",
                    op: .isEmpty,
                    leadingIcon: "at.badge.minus"
                )
            }
            ForEach(members) { member in
                Toggle(isOn: selection(for: member.id.uuidString)) {
                    HStack(spacing: 12) {
                        ContactAvatarBadge(name: member.name, size: 26)
                            .accessibilityHidden(true)
                        Text(member.name)
                    }
                }
                .toggleStyle(.switch)
                .accessibilityIdentifier("criterion-mention-member-\(member.name)")
            }
        }
    }

    // MARK: - Type

    private var typePickerSection: some View {
        Section {
            ForEach(FilterTypeChoice.allCases.filter { $0.isVisible(for: filterPresentation) }) { choice in
                optionSwitch(title: choice.label, token: choice.rawValue, leadingIcon: choice.systemImage)
            }
        }
    }

    // MARK: - Todo Status

    private var statusPickerSection: some View {
        Section {
            ForEach(FilterStatusChoice.allCases) { choice in
                optionSwitch(title: choice.label, token: choice.rawValue, leadingIcon: choice.systemImage)
            }
        }
    }

    // MARK: - Property Values

    static func filterPropertyValues(
        _ values: [WorkspacePropertyValueSummary],
        matching rawQuery: String
    ) -> [WorkspacePropertyValueSummary] {
        let trimmed = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return values }
        let foldedQuery = trimmed.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
        let typoQuery = TypoQuery(trimmed)
        return values
            .compactMap { summary -> (summary: WorkspacePropertyValueSummary, score: Int)? in
                let foldedValue = summary.value.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
                if let match = QuickOpenFuzzyMatcher.match(query: foldedQuery, candidate: foldedValue) {
                    return (summary, match.score)
                }
                if typoQuery?.matches(summary.value) == true {
                    return (summary, Int.min / 2)
                }
                return nil
            }
            .sorted { lhs, rhs in
                if lhs.score != rhs.score { return lhs.score > rhs.score }
                if lhs.summary.count != rhs.summary.count { return lhs.summary.count > rhs.summary.count }
                return lhs.summary.value.localizedCaseInsensitiveCompare(rhs.summary.value) == .orderedAscending
            }
            .map(\.summary)
    }

    private func propertySelection(for value: String) -> Binding<Bool> {
        Binding(
            get: { state.containsSelectedValueCaseInsensitive(value) },
            set: { state.setSelectedValueCaseInsensitive(value, isSelected: $0) }
        )
    }

    private func submitTypedPropertyValue() {
        guard case .property(let key) = field else { return }
        let trimmed = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let existing = store.index.propertyValueSummaries(forKey: key)
        let resolved = existing.first { $0.value.caseInsensitiveCompare(trimmed) == .orderedSame }?.value ?? trimmed
        state.setSelectedValueCaseInsensitive(resolved, isSelected: true)
        searchText = ""
    }

    @ViewBuilder
    private func propertyPickerSection(forKey key: String) -> some View {
        let allValues: [WorkspacePropertyValueSummary] = {
            if isBooleanComputedProperty {
                let canonical = PropertySchema.normalizeKey(key)
                let liveProperties = store.liveQueryPropertiesByPath
                var counts: [String: Int] = ["true": 0, "false": 0]
                for fields in liveProperties.values {
                    if let val = fields[canonical]?.raw.lowercased() {
                        counts[val, default: 0] += 1
                    }
                }
                return [
                    WorkspacePropertyValueSummary(value: "true", count: counts["true"] ?? 0),
                    WorkspacePropertyValueSummary(value: "false", count: counts["false"] ?? 0),
                ]
            }
            if resolvedPropertyType == .boolean {
                let summaries = store.index.propertyValueSummaries(forKey: key)
                let trueCount = summaries.first { $0.value.lowercased() == "true" }?.count ?? 0
                let falseCount = summaries.first { $0.value.lowercased() == "false" }?.count ?? 0
                return [
                    WorkspacePropertyValueSummary(value: "true", count: trueCount),
                    WorkspacePropertyValueSummary(value: "false", count: falseCount),
                ]
            }
            return store.index.propertyValueSummaries(forKey: key)
        }()
        let filteredExisting = Self.filterPropertyValues(allValues, matching: searchText)
        let trimmed = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let existingLower = Set(allValues.map { $0.value.lowercased() })
        let customSelected = state.selectedValues
            .filter { !existingLower.contains($0.lowercased()) }
            .filter { value in
                trimmed.isEmpty || value.localizedCaseInsensitiveContains(trimmed)
            }
            .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
        let hasExactMatch = !trimmed.isEmpty && (
            allValues.contains { $0.value.caseInsensitiveCompare(trimmed) == .orderedSame }
            || state.containsSelectedValueCaseInsensitive(trimmed)
        )

        Section {
            if !trimmed.isEmpty && !hasExactMatch {
                Toggle(isOn: propertySelection(for: trimmed)) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(trimmed)
                            .fixedSize(horizontal: false, vertical: true)
                        Text("New value")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
                .toggleStyle(.switch)
                .accessibilityIdentifier("criterion-property-value-custom")
            }

            ForEach(customSelected, id: \.self) { value in
                Toggle(isOn: propertySelection(for: value)) {
                    Text(value)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .toggleStyle(.switch)
                .accessibilityIdentifier("criterion-property-value-\(value)")
            }

            ForEach(filteredExisting) { summary in
                Toggle(isOn: propertySelection(for: summary.value)) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(summary.value)
                            .fixedSize(horizontal: false, vertical: true)
                        Text("^[\(summary.count) item](inflect: true)")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
                .toggleStyle(.switch)
                .accessibilityIdentifier("criterion-property-value-\(summary.value)")
            }

            if filteredExisting.isEmpty && customSelected.isEmpty && trimmed.isEmpty {
                Text("No values yet — type above to add one")
                    .foregroundStyle(.secondary)
            }
        }

        Section {
            presenceSwitch(title: "Any value", op: .exists, leadingIcon: "checkmark.circle")
            presenceSwitch(title: "No value", op: .isEmpty, leadingIcon: "minus.circle")
        }
    }

    // MARK: - Contains text

    private var textPickerSection: some View {
        Section {
            TextField(
                "Text to match",
                text: Binding(
                    get: { state.singleText },
                    set: { newValue in
                        if !newValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            state.presenceOp = nil
                        }
                        state.singleText = newValue
                    }
                )
            )
            .autocorrectionDisabled()
            .accessibilityIdentifier("criterion-text-textfield")
        }
    }

    private func selection(for token: String) -> Binding<Bool> {
        Binding(
            get: { state.selectedValues.contains(token) },
            set: { isSelected in
                state.presenceOp = nil
                if isSelected {
                    state.selectedValues.insert(token)
                } else {
                    state.selectedValues.remove(token)
                }
            }
        )
    }

    private func optionSwitch(title: String, token: String, leadingIcon: String) -> some View {
        Toggle(isOn: selection(for: token)) {
            if typeSize.isAccessibilitySize {
                Text(title)
            } else {
                Label {
                    Text(title)
                } icon: {
                    Image(systemName: leadingIcon)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .toggleStyle(.switch)
        .accessibilityIdentifier("criterion-option-\(token)")
    }

    private func presenceSwitch(title: String, op: FilterOperator, leadingIcon: String) -> some View {
        Toggle(
            isOn: Binding(
                get: { state.presenceOp == op },
                set: { isOn in
                    if isOn {
                        state.selectedValues.removeAll()
                        state.isNegated = false
                        state.presenceOp = op
                    } else if state.presenceOp == op {
                        state.presenceOp = nil
                    }
                }
            )
        ) {
            if typeSize.isAccessibilitySize {
                Text(title)
            } else {
                Label {
                    Text(title)
                } icon: {
                    Image(systemName: leadingIcon)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .toggleStyle(.switch)
        .accessibilityIdentifier("criterion-presence-\(op.rawValue)")
    }
}
