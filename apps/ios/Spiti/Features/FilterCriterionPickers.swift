import SwiftUI
import SpitiMarkdown
import SpitiDesignSystem
import SpitiCore

struct FilterInlineSearchBar: View {
    let prompt: String
    @Binding var searchText: String
    var onSubmit: (() -> Void)? = nil

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            TextField(prompt, text: $searchText)
                .textFieldStyle(.plain)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .onSubmit {
                    onSubmit?()
                }
                .accessibilityIdentifier("criterion-search-field")
            if !searchText.isEmpty {
                Button {
                    searchText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(Color(.secondarySystemFill), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

/// Multi-path tree picker reusing `WorkspaceSidebarOutlineView` (`.pathMultiPicker`).
struct FilterPathCriterionView: View {
    let store: WorkspaceStore
    @Binding var state: FilterCriterionEditorState
    @Binding var searchText: String
    let englishPreview: String?

    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.permitsRelativeViewPaths) private var permitsRelativePaths
    @State private var relativePathInput = ""
    @State private var expandedTreeNodeIDs: Set<String> = []
    @State private var showsCustomPathDepth = false
    @State private var customPathDepth = ""
    @State private var dummySelection: WorkspaceSidebarSelection? = nil

    var body: some View {
        let filtered = WorkspaceSidebarTree.filtered(store.sidebarTree, matching: searchText)
        let effectiveExpanded = searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? expandedTreeNodeIDs
            : expandedTreeNodeIDs.union(filtered.expandedIDs)

        return VStack(spacing: 0) {
            VStack(spacing: 8) {
                FilterInlineSearchBar(prompt: "Search folders & notes", searchText: $searchText)

                if permitsRelativePaths {
                    HStack {
                        TextField("Relative path (e.g. ./work)", text: $relativePathInput)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .accessibilityIdentifier("criterion-relative-path")
                            .onSubmit(addRelativePath)
                        Button("Add", action: addRelativePath)
                            .disabled(!WorkspacePath.isRelativeFilterPath(relativePathInput))
                    }
                    ForEach(state.selectedValues.filter(WorkspacePath.isRelativeFilterPath).sorted(), id: \.self) { path in
                        Button(role: .destructive) {
                            state.selectedValues.remove(path)
                        } label: {
                            Label(path, systemImage: "minus.circle")
                        }
                        .accessibilityLabel("Remove path \(path)")
                    }
                }

                Toggle("Exclude", isOn: $state.isNegated)
                    .toggleStyle(.switch)
                    .accessibilityIdentifier("criterion-negate-toggle")

                if let preview = englishPreview {
                    HStack(spacing: 8) {
                        Text(preview)
                            .font(.footnote)
                            .foregroundStyle(state.isNegated ? Color.red : Color.secondary)
                            .lineLimit(typeSize.isAccessibilitySize ? nil : 2)
                            .accessibilityIdentifier("criterion-english-preview")
                        Spacer(minLength: 4)
                        Button("Clear") {
                            state.presenceOp = nil
                            state.selectedValues.removeAll()
                            state.maxPathDepth = nil
                        }
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(.primary)
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("criterion-path-clear")
                        pathDepthMenu
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)

            Divider()

            if filtered.nodes.isEmpty {
                ContentUnavailableView(
                    "No Matching Folders",
                    systemImage: "folder",
                    description: Text("Try a different search term.")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                WorkspaceSidebarOutlineView(
                    mode: .pathMultiPicker,
                    tree: filtered.nodes,
                    pinnedItems: [],
                    assetRevisionTick: store.assetRevisionTick,
                    unseenPaths: [],
                    hasUnseenContacts: false,
                    folderIconImage: { store.folderIconImage(forDirectory: $0) },
                    noteIconImage: { store.noteIconImage(forPath: $0, frontmatterIcon: $1) },
                    selection: $dummySelection,
                    expandedNodeIDs: Binding(
                        get: { effectiveExpanded },
                        set: { expandedTreeNodeIDs = $0 }
                    ),
                    selectedFilterPaths: state.selectedValues,
                    onToggleFilterPath: { canonicalPath in
                        togglePathSelection(canonicalPath)
                    },
                    onSelect: { _ in },
                    onOpenPinned: { _ in },
                    onSetPinned: { _, _ in },
                    onCreateNote: { _ in },
                    onDeleteNotes: { _ in },
                    onMoveNode: { _, _, _ in }
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityIdentifier("criterion-path-tree")
            }
        }
        .alert("Maximum Depth", isPresented: $showsCustomPathDepth) {
            TextField("Levels", text: $customPathDepth)
                .keyboardType(.numberPad)
            Button("Apply") {
                if let depth = Int32(customPathDepth), depth > 0 {
                    state.maxPathDepth = depth
                }
            }
            .disabled(Int32(customPathDepth).map { $0 > 0 } != true)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Enter how many levels below the selected paths to match.")
        }
        .onAppear {
            if expandedTreeNodeIDs.isEmpty && !state.selectedValues.isEmpty {
                expandedTreeNodeIDs = WorkspaceSidebarTree.ancestorIDs(
                    forFilterPaths: state.selectedValues,
                    in: store.sidebarTree
                )
            }
        }
    }

    private func addRelativePath() {
        let path = relativePathInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard WorkspacePath.isRelativeFilterPath(path) else { return }
        state.selectedValues.insert(path)
        relativePathInput = ""
    }

    private var pathDepthMenu: some View {
        Menu {
            Picker("Match Depth", selection: $state.maxPathDepth) {
                Text("All Levels").tag(nil as Int32?)
                Text("Immediate Children").tag(Int32(1) as Int32?)
                if let depth = state.maxPathDepth, depth > 1 {
                    Text("Up to \(depth) Levels").tag(depth as Int32?)
                }
            }
            Button("Set Maximum Depth…") {
                customPathDepth = String(state.maxPathDepth ?? 2)
                showsCustomPathDepth = true
            }
        } label: {
            Image(systemName: "ellipsis.circle")
                .frame(minWidth: 44, minHeight: 44)
        }
        .foregroundStyle(.secondary)
        .accessibilityLabel("Path Options")
        .accessibilityValue(state.maxPathDepth.map {
            $0 == 1 ? "Immediate Children" : "Up to \($0) Levels"
        } ?? "All Levels")
        .accessibilityIdentifier("criterion-path-options")
    }

    private func togglePathSelection(_ canonicalPath: String) {
        state.presenceOp = nil
        let normalizedTarget = QuickOpenPathFormatting.normalizedFilterPath(canonicalPath)
        if let existing = state.selectedValues.first(where: {
            QuickOpenPathFormatting.normalizedFilterPath($0) == normalizedTarget
        }) {
            state.selectedValues.remove(existing)
            if state.selectedValues.isEmpty { state.maxPathDepth = nil }
        } else {
            state.selectedValues.insert(canonicalPath)
        }
    }
}

/// Date comparison and quick-fill controls for temporal fields and date-typed properties.
struct FilterDateCriterionSection: View {
    let field: FilterField
    let roster: HouseholdRoster?
    @Binding var state: FilterCriterionEditorState
    let englishPreview: String?
    var dateWindowDaysFocused: FocusState<Bool>.Binding

    private struct DateQuickPreset: Identifiable {
        let id: String
        let title: String
        let op: FilterOperator
        let amount: Int
        let unit: RelativeDateUnit
        let direction: RelativeDateDirection
    }

    private var contextualDatePresets: [DateQuickPreset] {
        switch field {
        case .createdAt, .updatedAt:
            return [
                DateQuickPreset(id: "last24h", title: "Last 24 hours", op: .greaterThanOrEqual, amount: 24, unit: .hours, direction: .ago),
                DateQuickPreset(id: "last7d", title: "Last 7 days", op: .greaterThanOrEqual, amount: 7, unit: .days, direction: .ago),
                DateQuickPreset(id: "last30d", title: "Last 30 days", op: .greaterThanOrEqual, amount: 30, unit: .days, direction: .ago),
            ]
        case .lastPresence:
            return [
                DateQuickPreset(id: "last5m", title: "Last 5 minutes", op: .greaterThanOrEqual, amount: 5, unit: .minutes, direction: .ago),
                DateQuickPreset(id: "last15m", title: "Last 15 minutes", op: .greaterThanOrEqual, amount: 15, unit: .minutes, direction: .ago),
                DateQuickPreset(id: "last1h", title: "Last hour", op: .greaterThanOrEqual, amount: 1, unit: .hours, direction: .ago),
            ]
        default:
            return [
                DateQuickPreset(id: "today", title: "Today", op: .equals, amount: 0, unit: .days, direction: .ago),
                DateQuickPreset(id: "last7d", title: "Last 7 days", op: .greaterThanOrEqual, amount: 7, unit: .days, direction: .ago),
                DateQuickPreset(id: "next7d", title: "Next 7 days", op: .lessThanOrEqual, amount: 7, unit: .days, direction: .fromNow),
            ]
        }
    }

    private var dateConditionSelection: Binding<FilterOperator> {
        Binding(
            get: { state.presenceOp ?? state.dateComparisonOp },
            set: { newOp in
                if newOp == .exists || newOp == .isEmpty {
                    state.presenceOp = newOp
                } else {
                    state.presenceOp = nil
                    state.dateComparisonOp = newOp
                }
                state.isDateExpressionActive = true
            }
        )
    }

    var body: some View {
        Group {
            Section {
                Picker("Condition", selection: dateConditionSelection) {
                    Text("After").tag(FilterOperator.greaterThan)
                    Text("On or after").tag(FilterOperator.greaterThanOrEqual)
                    Text("Before").tag(FilterOperator.lessThan)
                    Text("On or before").tag(FilterOperator.lessThanOrEqual)
                    Text("On").tag(FilterOperator.equals)
                    Text("Is set").tag(FilterOperator.exists)
                    Text("Is empty").tag(FilterOperator.isEmpty)
                }
                .accessibilityIdentifier("criterion-date-operator-picker")

                if state.presenceOp == nil {
                    Picker(
                        "Compare to",
                        selection: Binding(
                            get: { state.dateTargetKind },
                            set: { newKind in
                                state.dateTargetKind = newKind
                                state.isDateExpressionActive = true
                            }
                        )
                    ) {
                        ForEach(DateTargetKind.allCases) { kind in
                            Text(kind.label).tag(kind)
                        }
                    }
                    .pickerStyle(.segmented)
                    .accessibilityIdentifier("criterion-date-target-picker")

                    if state.dateTargetKind == .relative {
                        HStack {
                            Text("Amount")
                                .accessibilityHidden(true)
                            TextField(
                                "0",
                                text: Binding(
                                    get: { state.relativeAmountText },
                                    set: { newValue in
                                        state.relativeAmountText = newValue
                                        state.isDateExpressionActive = true
                                    }
                                )
                            )
                            .keyboardType(.numberPad)
                            .multilineTextAlignment(.trailing)
                            .monospacedDigit()
                            .focused(dateWindowDaysFocused)
                            .accessibilityLabel("Amount")
                            .accessibilityIdentifier("criterion-date-amount-field")

                            Stepper(
                                "",
                                value: Binding(
                                    get: { state.enteredRelativeAmount ?? 0 },
                                    set: { newValue in
                                        state.relativeAmountText = max(0, newValue).formatted(.number.grouping(.never))
                                        state.isDateExpressionActive = true
                                    }
                                ),
                                in: 0...9999
                            )
                            .labelsHidden()
                            .accessibilityIdentifier("criterion-date-amount-stepper")
                        }

                        Picker(
                            "Unit",
                            selection: Binding(
                                get: { state.relativeUnit },
                                set: { newUnit in
                                    state.relativeUnit = newUnit
                                    state.isDateExpressionActive = true
                                }
                            )
                        ) {
                            ForEach(RelativeDateUnit.allCases) { unit in
                                Text(unit.label(for: state.enteredRelativeAmount ?? 2)).tag(unit)
                            }
                        }
                        .accessibilityIdentifier("criterion-date-unit-picker")

                        Picker(
                            "Direction",
                            selection: Binding(
                                get: { state.relativeDirection },
                                set: { newDir in
                                    state.relativeDirection = newDir
                                    state.isDateExpressionActive = true
                                }
                            )
                        ) {
                            ForEach(RelativeDateDirection.allCases) { dir in
                                Text(dir.label).tag(dir)
                            }
                        }
                        .pickerStyle(.segmented)
                        .accessibilityIdentifier("criterion-date-direction-picker")
                    } else {
                        DatePicker(
                            "Date",
                            selection: Binding(
                                get: { state.absoluteDate },
                                set: { newDate in
                                    state.absoluteDate = newDate
                                    state.isDateExpressionActive = true
                                }
                            ),
                            displayedComponents: .date
                        )
                        .accessibilityIdentifier("criterion-absolute-date-picker")
                    }
                }
            } footer: {
                if state.isWaitingForRelativeAmount {
                    Text("Enter 0 or a positive whole number.")
                } else if let preview = englishPreview {
                    Text(preview)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("criterion-english-preview")
                } else if let candidate = state.candidateDateRule {
                    let preview = ViewRuleFormatter.englishPhrase(for: candidate, roster: roster)
                    Button("Apply: \(preview)") {
                        state.isDateExpressionActive = true
                    }
                    .font(.footnote.weight(.medium))
                    .buttonStyle(.plain)
                    .foregroundStyle(.primary)
                    .accessibilityIdentifier("criterion-date-apply-default")
                }
            }

            Section("Quick Fill") {
                ForEach(contextualDatePresets) { preset in
                    let isSelected = state.isDateExpressionActive
                        && state.presenceOp == nil
                        && state.dateTargetKind == .relative
                        && state.dateComparisonOp == preset.op
                        && state.enteredRelativeAmount == preset.amount
                        && state.relativeUnit == preset.unit
                        && state.relativeDirection == preset.direction
                    dateChoice(preset.title, selected: isSelected) {
                        state.presenceOp = nil
                        state.dateTargetKind = .relative
                        state.dateComparisonOp = preset.op
                        state.relativeAmountText = preset.amount.formatted(.number.grouping(.never))
                        state.relativeUnit = preset.unit
                        state.relativeDirection = preset.direction
                        state.isDateExpressionActive = true
                    }
                    .accessibilityIdentifier("criterion-date-preset-\(preset.id)")
                }
            }
        }
    }

    private func dateChoice(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Text(title)
                    .foregroundStyle(.primary)
                Spacer()
                if selected {
                    Image(systemName: "checkmark")
                        .foregroundStyle(.primary)
                        .fontWeight(.semibold)
                        .accessibilityHidden(true)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
