import SwiftUI

enum KanbanEditorSelection: Hashable {
    case filters
    case nestedNotes
    case openTarget
    case column(String)
}

/// Native Apple Settings-style sheet editor for configuring Kanban board filters, nested notes,
/// columns, matching filters, colors, folded defaults, fallback catch-all behavior, and column order.
/// Uses a spacious `NavigationSplitView` (sidebar + detail) on Mac/iPad and a `NavigationStack`
/// on compact iPhone screens.
struct KanbanColumnsEditorSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    @ObservedObject var store: WorkspaceStore
    @State private var draft: KanbanBoardConfig
    @State private var draftFilter: FilterGroup
    @State private var draftArchived: ArchiveFilterMode
    @State private var selection: KanbanEditorSelection?
    @State private var detailNavigationPath = NavigationPath()
    @State private var compactNavigationPath = NavigationPath()
    @State private var didApplyInitialCompactNavigation = false
    private let initialSelection: KanbanEditorSelection?
    let onSaveFilter: ((FilterGroup, ArchiveFilterMode) -> Void)?
    let onSave: (KanbanBoardConfig) -> Void

    init(
        store: WorkspaceStore,
        config: KanbanBoardConfig,
        viewFilter: FilterGroup = FilterGroup(),
        archived: ArchiveFilterMode = .exclude,
        initialSelection: KanbanEditorSelection? = nil,
        onSaveFilter: ((FilterGroup, ArchiveFilterMode) -> Void)? = nil,
        onSave: @escaping (KanbanBoardConfig) -> Void
    ) {
        self.store = store
        self._draft = State(initialValue: config)
        self._draftFilter = State(initialValue: viewFilter)
        self._draftArchived = State(initialValue: archived)
        self.initialSelection = initialSelection
        let resolvedInitial: KanbanEditorSelection
        if let initialSelection {
            resolvedInitial = initialSelection
        } else if let firstColumnID = config.columns.first?.id {
            resolvedInitial = .column(firstColumnID)
        } else {
            resolvedInitial = .filters
        }
        self._selection = State(initialValue: resolvedInitial)
        self.onSaveFilter = onSaveFilter
        self.onSave = onSave
    }

    private var usesSplitLayout: Bool {
        DevicePlatform.isMac || horizontalSizeClass == .regular
    }

    private var activeBoardFilterCount: Int {
        draftFilter.visibleEditorNodes.count + (draftArchived != .exclude ? 1 : 0)
    }

    private var columnIssues: [String: String] {
        KanbanColumnValidator.validate(columns: draft.columns, against: draftFilter)
    }

    private var allColumnsValid: Bool {
        let issues = columnIssues
        return draft.columns.allSatisfy { $0.isValid && issues[$0.id] == nil }
    }

    private func columnBinding(for columnID: String) -> Binding<KanbanColumn>? {
        guard draft.columns.contains(where: { $0.id == columnID }) else { return nil }
        return Binding(
            get: {
                draft.columns.first(where: { $0.id == columnID })
                    ?? KanbanColumn(id: columnID, title: "")
            },
            set: { updated in
                if let idx = draft.columns.firstIndex(where: { $0.id == columnID }) {
                    draft.columns[idx] = updated
                }
            }
        )
    }

    private func addColumn() {
        let newColumn = KanbanColumn(
            title: "In Progress",
            color: .blue,
            startsFolded: false,
            filter: FilterGroup(children: [
                .rule(FilterRule(field: .property("status"), op: .equals, value: .string("in-progress")))
            ])
        )
        draft.columns.append(newColumn)
        if usesSplitLayout {
            selection = .column(newColumn.id)
        }
    }

    private func deleteColumns(at offsets: IndexSet) {
        let deletedIDs = Set(offsets.map { draft.columns[$0].id })
        draft.columns.remove(atOffsets: offsets)
        if case .column(let selectedID) = selection, deletedIDs.contains(selectedID) {
            selection = draft.columns.first.map { .column($0.id) } ?? .nestedNotes
        }
    }

    private func saveAndDismiss() {
        onSaveFilter?(draftFilter, draftArchived)
        onSave(draft.normalizedForSave())
        dismiss()
    }

    @ViewBuilder
    private func columnRowContent(for column: KanbanColumn) -> some View {
        KanbanColumnSummaryRow(
            column: column,
            conflictIssue: columnIssues[column.id],
            roster: store.roster
        )
    }

    var body: some View {
        Group {
            if usesSplitLayout {
                splitBody
            } else {
                compactBody
            }
        }
    }

    // MARK: - Mac & iPad Split (Apple Settings Style)

    private var splitBody: some View {
        NavigationSplitView {
            List(selection: $selection) {
                Section("Board") {
                    NavigationLink(value: KanbanEditorSelection.filters) {
                        HStack(spacing: 10) {
                            SettingsIconBadge(systemImage: "line.3.horizontal.decrease", color: .teal, size: 24)
                            Text("Filters")
                                .foregroundStyle(Color(.label))
                            Spacer(minLength: 8)
                            if activeBoardFilterCount > 0 {
                                Text("\(activeBoardFilterCount)")
                                    .font(.subheadline)
                                    .foregroundStyle(Color(.secondaryLabel))
                            }
                        }
                    }
                    .accessibilityIdentifier("kanban-editor-board-filters-row")

                    NavigationLink(value: KanbanEditorSelection.nestedNotes) {
                        HStack(spacing: 10) {
                            SettingsIconBadge(systemImage: "square.stack.3d.up.fill", color: .indigo, size: 24)
                            Text("Nested Notes")
                                .foregroundStyle(Color(.label))
                            Spacer(minLength: 8)
                            Text(draft.childNotes.label)
                                .font(.subheadline)
                                .foregroundStyle(Color(.secondaryLabel))
                        }
                    }
                    .accessibilityIdentifier("kanban-editor-nested-notes-row")

                    NavigationLink(value: KanbanEditorSelection.openTarget) {
                        HStack(spacing: 10) {
                            SettingsIconBadge(systemImage: draft.openTarget.systemImage, color: .teal, size: 24)
                            Text("Open Cards In")
                                .foregroundStyle(Color(.label))
                            Spacer(minLength: 8)
                            Text(draft.openTarget.displayName)
                                .font(.subheadline)
                                .foregroundStyle(Color(.secondaryLabel))
                        }
                    }
                    .accessibilityIdentifier("kanban-editor-open-target-row")
                }

                Section("Columns") {
                    ForEach(draft.columns) { column in
                        NavigationLink(value: KanbanEditorSelection.column(column.id)) {
                            columnRowContent(for: column)
                        }
                        .accessibilityIdentifier("kanban-editor-column-row-\(column.id)")
                    }
                    .onMove { offsets, destination in
                        draft.columns.move(fromOffsets: offsets, toOffset: destination)
                    }
                    .onDelete { offsets in
                        deleteColumns(at: offsets)
                    }

                    Button {
                        addColumn()
                    } label: {
                        Label("Add Column", systemImage: "plus.circle")
                    }
                    .accessibilityIdentifier("kanban-editor-add-column")
                }
            }
            .listStyle(.sidebar)
            .tint(Color(.secondarySystemFill))
            .toolbar(removing: .sidebarToggle)
            .navigationSplitViewColumnWidth(min: 230, ideal: 265, max: 310)
            .navigationTitle("Kanban Settings")
            .navigationBarTitleDisplayMode(.inline)
        } detail: {
            NavigationStack(path: $detailNavigationPath) {
                splitDetailContent
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Cancel") {
                                dismiss()
                            }
                        }
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Save") {
                                saveAndDismiss()
                            }
                            .fontWeight(.semibold)
                            .disabled(!allColumnsValid)
                            .accessibilityIdentifier("kanban-editor-save")
                        }
                    }
            }
        }
        .navigationSplitViewStyle(.balanced)
        .frame(minWidth: 740, idealWidth: 820, minHeight: 540, idealHeight: 680)
        .presentationSizing(.fitted)
        .onChange(of: selection) { _, _ in
            detailNavigationPath = NavigationPath()
        }
    }

    @ViewBuilder
    private var splitDetailContent: some View {
        switch selection {
        case .filters:
            boardFiltersDetailView(navigationPath: $detailNavigationPath)
        case .nestedNotes:
            nestedNotesDetailView
        case .openTarget:
            openTargetDetailView
        case .column(let columnID):
            if let binding = columnBinding(for: columnID) {
                KanbanColumnRuleEditorView(
                    store: store,
                    column: binding,
                    viewFilter: draftFilter,
                    navigationPath: $detailNavigationPath,
                    onToggleFallback: { enabled in
                        guard enabled else { return }
                        for idx in draft.columns.indices where draft.columns[idx].id != columnID {
                            draft.columns[idx].isFallback = false
                        }
                    }
                )
                .id(columnID)
            } else {
                boardFiltersDetailView(navigationPath: $detailNavigationPath)
            }
        case nil:
            boardFiltersDetailView(navigationPath: $detailNavigationPath)
        }
    }

    private func boardFiltersDetailView(navigationPath: Binding<NavigationPath>) -> some View {
        let hasActiveFilters = !draftFilter.visibleEditorNodes.isEmpty || draftArchived != .exclude
        return List {
            if hasActiveFilters {
                Section("Active") {
                    FilterBuilderActiveRows(
                        store: store,
                        filter: $draftFilter,
                        archived: $draftArchived,
                        isRoot: true
                    )
                }
            }

            Section(hasActiveFilters ? "Add Filter" : "Filter By") {
                FilterBuilderCategoryRows(
                    includeArchived: true
                )
            }
        }
        .listStyle(.insetGrouped)
        .filterBuilderNavigationDestinations(
            store: store,
            filter: $draftFilter,
            archived: $draftArchived,
            navigationPath: navigationPath
        )
        .navigationTitle("Board Filters")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var nestedNotesDetailView: some View {
        Form {
            Section("Nested Notes") {
                KanbanChildNotesModePicker(selection: $draft.childNotes)
                    .listRowInsets(EdgeInsets(top: 12, leading: 12, bottom: 12, trailing: 12))
            }
        }
        .navigationTitle("Nested Notes")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var openTargetDetailView: some View {
        Form {
            Section {
                ForEach(KanbanNoteOpenTarget.allCases) { target in
                    Button {
                        draft.openTarget = target
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: target.systemImage)
                                .foregroundStyle(.secondary)
                                .frame(width: 22)
                            Text(target.displayName)
                                .foregroundStyle(.primary)
                            Spacer()
                            if draft.openTarget == target {
                                Image(systemName: "checkmark")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.primary)
                            }
                        }
                    }
                    .accessibilityIdentifier("kanban-open-target-\(target.rawValue)")
                }
            } header: {
                Text("Open Cards In")
            } footer: {
                Text("Applies when clicking a card on this board or in an embedded column. Modifier clicks still override.")
            }
        }
        .navigationTitle("Open Cards In")
        .navigationBarTitleDisplayMode(.inline)
    }

    // MARK: - Compact iPhone Stack

    private var compactBody: some View {
        NavigationStack(path: $compactNavigationPath) {
            List {
                Section("Board") {
                    NavigationLink(value: KanbanEditorSelection.filters) {
                        HStack(spacing: 10) {
                            SettingsIconBadge(systemImage: "line.3.horizontal.decrease", color: .teal, size: 24)
                            Text("Filters")
                                .foregroundStyle(.primary)
                            Spacer(minLength: 8)
                            if activeBoardFilterCount > 0 {
                                Text("\(activeBoardFilterCount)")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .accessibilityIdentifier("kanban-editor-board-filters-row")

                    KanbanChildNotesModePicker(selection: $draft.childNotes)
                        .listRowInsets(EdgeInsets(top: 12, leading: 12, bottom: 12, trailing: 12))

                    Picker("Open Cards In", selection: $draft.openTarget) {
                        ForEach(KanbanNoteOpenTarget.allCases) { target in
                            Label(target.displayName, systemImage: target.systemImage)
                                .tag(target)
                        }
                    }
                    .accessibilityIdentifier("kanban-editor-open-target-picker")
                }

                Section("Columns") {
                    ForEach(draft.columns) { column in
                        NavigationLink(value: KanbanEditorSelection.column(column.id)) {
                            columnRowContent(for: column)
                        }
                        .accessibilityIdentifier("kanban-editor-column-row-\(column.id)")
                    }
                    .onMove { offsets, destination in
                        draft.columns.move(fromOffsets: offsets, toOffset: destination)
                    }
                    .onDelete { offsets in
                        deleteColumns(at: offsets)
                    }

                    Button {
                        addColumn()
                    } label: {
                        Label("Add Column", systemImage: "plus.circle")
                    }
                    .accessibilityIdentifier("kanban-editor-add-column")
                }
            }
            .listStyle(.insetGrouped)
            .navigationDestination(for: KanbanEditorSelection.self) { dest in
                switch dest {
                case .filters:
                    boardFiltersDetailView(navigationPath: $compactNavigationPath)
                case .nestedNotes:
                    nestedNotesDetailView
                case .openTarget:
                    openTargetDetailView
                case .column(let columnID):
                    if let binding = columnBinding(for: columnID) {
                        KanbanColumnRuleEditorView(
                            store: store,
                            column: binding,
                            viewFilter: draftFilter,
                            navigationPath: $compactNavigationPath,
                            onToggleFallback: { enabled in
                                guard enabled else { return }
                                for idx in draft.columns.indices where draft.columns[idx].id != columnID {
                                    draft.columns[idx].isFallback = false
                                }
                            }
                        )
                    }
                }
            }
            .navigationTitle("Kanban Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        saveAndDismiss()
                    }
                    .fontWeight(.semibold)
                    .disabled(!allColumnsValid)
                    .accessibilityIdentifier("kanban-editor-save")
                }
            }
        }
        .onAppear {
            guard !didApplyInitialCompactNavigation else { return }
            didApplyInitialCompactNavigation = true
            if case .column(let columnID) = initialSelection,
               draft.columns.contains(where: { $0.id == columnID }) {
                compactNavigationPath.append(KanbanEditorSelection.column(columnID))
            }
        }
    }
}

/// Shared column summary row used by both `KanbanColumnsEditorSheet` and `KanbanColumnsSettingsContentView`.
private struct KanbanColumnSummaryRow: View {
    let column: KanbanColumn
    let conflictIssue: String?
    let roster: HouseholdRoster?

    var body: some View {
        let isRowValid = column.isValid && conflictIssue == nil
        let filterSummary = ViewRuleFormatter.englishSummary(
            for: column.filter,
            roster: roster
        )
        HStack(spacing: 10) {
            Circle()
                .fill(column.color.swiftUIColor)
                .frame(width: 10, height: 10)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(column.trimmedTitle.isEmpty ? "Untitled Column" : column.trimmedTitle)
                        .font(.body.weight(.medium))
                        .foregroundStyle(isRowValid ? Color.primary : Color.red)
                        .lineLimit(1)
                    if column.startsFolded {
                        Text("Folded")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color(.tertiarySystemFill), in: Capsule())
                    }
                }

                if let conflictIssue {
                    Label(conflictIssue, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.red)
                        .lineLimit(2)
                } else if column.isFallback {
                    Text("Fallback (unmatched notes)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                } else if !column.hasMatchingCriteria {
                    Text("Add at least one filter")
                        .font(.caption)
                        .foregroundStyle(.red)
                        .lineLimit(1)
                } else {
                    Text(filterSummary)
                        .font(.caption)
                        .foregroundStyle(column.isValid ? Color.secondary : Color.red)
                        .lineLimit(2)
                }
            }
        }
    }
}

private extension KanbanBoardConfig {
    func normalizedForSave() -> KanbanBoardConfig {
        var normalized = self
        for idx in normalized.columns.indices {
            if normalized.columns[idx].isFallback {
                normalized.columns[idx].filter = FilterGroup()
            }
            normalized.columns[idx].childPropertyKey = normalized.columns[idx].trimmedChildPropertyKey
        }
        return normalized
    }
}

/// Embedded Kanban Columns & Nested Notes settings pane contributed to the unified `PathSettingsSheet`.
struct KanbanColumnsSettingsContentView: View {
    @ObservedObject var store: WorkspaceStore
    @State private var draft: KanbanBoardConfig
    let viewFilter: FilterGroup
    var navigationPath: Binding<NavigationPath>? = nil
    let onSave: (KanbanBoardConfig) -> Void

    init(
        store: WorkspaceStore,
        config: KanbanBoardConfig,
        viewFilter: FilterGroup = FilterGroup(),
        navigationPath: Binding<NavigationPath>? = nil,
        onSave: @escaping (KanbanBoardConfig) -> Void
    ) {
        self.store = store
        self._draft = State(initialValue: config)
        self.viewFilter = viewFilter
        self.navigationPath = navigationPath
        self.onSave = onSave
    }

    private var columnIssues: [String: String] {
        KanbanColumnValidator.validate(columns: draft.columns, against: viewFilter)
    }

    private var allColumnsValid: Bool {
        let issues = columnIssues
        return draft.columns.allSatisfy { $0.isValid && issues[$0.id] == nil }
    }

    private func columnBinding(for columnID: String) -> Binding<KanbanColumn>? {
        guard draft.columns.contains(where: { $0.id == columnID }) else { return nil }
        return Binding(
            get: {
                draft.columns.first(where: { $0.id == columnID })
                    ?? KanbanColumn(id: columnID, title: "")
            },
            set: { updated in
                if let idx = draft.columns.firstIndex(where: { $0.id == columnID }) {
                    draft.columns[idx] = updated
                }
            }
        )
    }

    private func addColumn() {
        let newColumn = KanbanColumn(
            title: "In Progress",
            color: .blue,
            startsFolded: false,
            filter: FilterGroup(children: [
                .rule(FilterRule(field: .property("status"), op: .equals, value: .string("in-progress")))
            ])
        )
        draft.columns.append(newColumn)
    }

    private func persistIfValid(_ config: KanbanBoardConfig) {
        let issues = KanbanColumnValidator.validate(columns: config.columns, against: viewFilter)
        guard config.columns.allSatisfy({ $0.isValid && issues[$0.id] == nil }) else { return }
        onSave(config.normalizedForSave())
    }

    var body: some View {
        List {
            Section {
                KanbanChildNotesModePicker(selection: $draft.childNotes)
                    .listRowInsets(EdgeInsets(top: 12, leading: 12, bottom: 12, trailing: 12))
            } header: {
                Text("Nested Notes")
            } footer: {
                Text(draft.childNotes.accessibilityDescription)
            }

            Section {
                Picker("Open Cards In", selection: $draft.openTarget) {
                    ForEach(KanbanNoteOpenTarget.allCases) { target in
                        Label(target.displayName, systemImage: target.systemImage)
                            .tag(target)
                    }
                }
                .accessibilityIdentifier("kanban-settings-open-target-picker")
            } header: {
                Text("Card Opening")
            } footer: {
                Text("Applies when clicking a card on this board or in an embedded column. Modifier clicks still override.")
            }

            Section {
                ForEach(draft.columns) { column in
                    NavigationLink(value: KanbanEditorSelection.column(column.id)) {
                        KanbanColumnSummaryRow(
                            column: column,
                            conflictIssue: columnIssues[column.id],
                            roster: store.roster
                        )
                    }
                    .accessibilityIdentifier("kanban-editor-column-row-\(column.id)")
                }
                .onMove { offsets, destination in
                    draft.columns.move(fromOffsets: offsets, toOffset: destination)
                }
                .onDelete { offsets in
                    draft.columns.remove(atOffsets: offsets)
                }

                Button {
                    addColumn()
                } label: {
                    Label("Add Column", systemImage: "plus.circle")
                }
                .accessibilityIdentifier("kanban-editor-add-column")
            } header: {
                Text("Columns")
            } footer: {
                Text(allColumnsValid
                     ? "Drag to reorder. Evaluated top-to-bottom (left-to-right on the board); first match wins."
                     : "Resolve highlighted column issues to save column changes.")
            }
        }
        .listStyle(.insetGrouped)
        .navigationDestination(for: KanbanEditorSelection.self) { dest in
            if case .column(let columnID) = dest, let binding = columnBinding(for: columnID) {
                KanbanColumnRuleEditorView(
                    store: store,
                    column: binding,
                    viewFilter: viewFilter,
                    navigationPath: navigationPath,
                    onToggleFallback: { enabled in
                        guard enabled else { return }
                        for idx in draft.columns.indices where draft.columns[idx].id != columnID {
                            draft.columns[idx].isFallback = false
                        }
                    }
                )
            }
        }
        .navigationTitle("Columns")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: draft) { _, updated in
            persistIfValid(updated)
        }
    }
}

struct KanbanColumnRuleEditorView: View {
    @ObservedObject var store: WorkspaceStore
    @Binding var column: KanbanColumn
    var viewFilter: FilterGroup = FilterGroup()
    var navigationPath: Binding<NavigationPath>? = nil
    var onToggleFallback: ((Bool) -> Void)? = nil

    private var conflictIssue: String? {
        KanbanColumnValidator.validate(column: column, against: viewFilter)
    }

    var body: some View {
        Form {
            Section("Column") {
                TextField("Column Name", text: $column.title)
                    .accessibilityIdentifier("kanban-column-title-field")

                Picker("Color", selection: $column.color) {
                    ForEach(KanbanColumnColor.allCases) { color in
                        HStack {
                            Circle()
                                .fill(color.swiftUIColor)
                                .frame(width: 10, height: 10)
                            Text(color.label)
                        }
                        .tag(color)
                    }
                }

                Toggle("Start Folded", isOn: $column.startsFolded)
            }

            Section {
                Toggle(
                    "Use as Fallback",
                    isOn: Binding(
                        get: { column.isFallback },
                        set: { newValue in
                            column.isFallback = newValue
                            onToggleFallback?(newValue)
                        }
                    )
                )
                .accessibilityIdentifier("kanban-column-fallback-toggle")
            } footer: {
                Text("Shows notes that match this board's filters but don't match any other column. Fallback columns don't take matching filters.")
            }

            if !column.isFallback {
                if column.hasMatchingCriteria {
                    Section {
                        FilterBuilderActiveRows(
                            store: store,
                            filter: $column.filter,
                            isRoot: true
                        )
                    } header: {
                        Text("Active")
                    } footer: {
                        if let conflictIssue {
                            Label(conflictIssue, systemImage: "exclamationmark.triangle.fill")
                                .foregroundStyle(.red)
                        }
                    }
                }

                Section {
                    FilterBuilderCategoryRows(
                        includeArchived: false
                    )
                } header: {
                    Text(column.hasMatchingCriteria ? "Add Filter" : "Filter By")
                } footer: {
                    if !column.hasMatchingCriteria {
                        if let conflictIssue {
                            Label(conflictIssue, systemImage: "exclamationmark.triangle.fill")
                                .foregroundStyle(.red)
                        } else {
                            Text("Add at least one filter or use as fallback.")
                                .foregroundStyle(.red)
                        }
                    }
                }
            }

            Section {
                HStack(spacing: 8) {
                    TextField(
                        "Property key (e.g. status, phase)",
                        text: Binding(
                            get: { column.childPropertyKey ?? "" },
                            set: { newValue in
                                let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
                                column.childPropertyKey = trimmed.isEmpty ? nil : newValue
                            }
                        )
                    )
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .accessibilityIdentifier("kanban-column-child-property-field")

                    Menu {
                        Button("None") {
                            column.childPropertyKey = nil
                        }
                        let availableKeys = Array(
                            Set(store.index.allPropertyKeys).union(store.propertyRegistry.allRegisteredKeys)
                        ).sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
                        if !availableKeys.isEmpty {
                            Divider()
                            ForEach(availableKeys, id: \.self) { suggestion in
                                Button(suggestion) {
                                    column.childPropertyKey = suggestion
                                }
                            }
                        }
                    } label: {
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .frame(minWidth: 28, minHeight: 28)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Choose child row property")
                    .accessibilityIdentifier("kanban-column-child-property-menu")
                }
            } header: {
                Text("Child Row Property")
            } footer: {
                Text("When Nested Notes is set to Grouped, shows this property's value on attached child rows in this column.")
            }
        }
        .filterBuilderNavigationDestinations(
            store: store,
            filter: $column.filter,
            navigationPath: navigationPath
        )
        .navigationTitle(column.trimmedTitle.isEmpty ? "Edit Column" : column.trimmedTitle)
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// Apple Settings-style visual schematic paired with a native `SwiftUI.Picker` (`.segmented`)
/// for `KanbanChildNotesMode`. The text-free miniature board illustrations above the segmented
/// control depict how nested child notes appear without explanatory prose.
private struct KanbanChildNotesModePicker: View {
    @Binding var selection: KanbanChildNotesMode

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                ForEach(KanbanChildNotesMode.allCases) { mode in
                    let isSelected = selection == mode
                    KanbanChildNotesIllustration(mode: mode, isSelected: isSelected)
                        .frame(height: 64)
                        .frame(maxWidth: .infinity)
                        .padding(6)
                        .background(
                            Color(.secondarySystemGroupedBackground),
                            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(
                                    isSelected ? Color.primary : Color(.separator).opacity(0.45),
                                    lineWidth: isSelected ? 2 : 0.75
                                )
                        )
                        .contentShape(Rectangle())
                        .onTapGesture {
                            withAnimation(.snappy(duration: 0.18)) {
                                selection = mode
                            }
                        }
                }
            }
            .accessibilityHidden(true)

            Picker("Nested Notes", selection: $selection) {
                ForEach(KanbanChildNotesMode.allCases) { mode in
                    Text(mode.label).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("kanban-child-notes-picker")
        }
    }
}

private struct KanbanChildNotesIllustration: View {
    let mode: KanbanChildNotesMode
    let isSelected: Bool

    private var parentFill: Color {
        isSelected ? Color.primary.opacity(0.18) : Color.primary.opacity(0.12)
    }

    private var childFill: Color {
        isSelected ? Color.secondary.opacity(0.24) : Color.secondary.opacity(0.16)
    }

    private var lineFill: Color {
        isSelected ? Color.primary.opacity(0.48) : Color.secondary.opacity(0.45)
    }

    private var subLineFill: Color {
        Color.secondary.opacity(0.35)
    }

    var body: some View {
        HStack(alignment: .top, spacing: 5) {
            // Column 1
            miniColumn {
                switch mode {
                case .separate:
                    parentCardBlock
                    standaloneChildBlock
                case .grouped:
                    groupedParentWithChildrenBlock
                case .hidden:
                    parentCardBlock
                }
            }

            // Column 2
            miniColumn {
                switch mode {
                case .separate:
                    standaloneChildBlock
                case .grouped, .hidden:
                    EmptyView()
                }
            }
        }
        .accessibilityHidden(true)
    }

    private func miniColumn<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            content()
            Spacer(minLength: 0)
        }
        .padding(4)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(
            Color(.tertiarySystemFill).opacity(0.55),
            in: RoundedRectangle(cornerRadius: 6, style: .continuous)
        )
    }

    private var parentCardBlock: some View {
        VStack(alignment: .leading, spacing: 3) {
            Capsule()
                .fill(lineFill)
                .frame(width: 20, height: 3.5)
            Capsule()
                .fill(subLineFill)
                .frame(width: 14, height: 2.5)
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(parentFill, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
    }

    private var standaloneChildBlock: some View {
        HStack(spacing: 3) {
            Capsule()
                .fill(subLineFill)
                .frame(width: 14, height: 3)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(childFill, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
    }

    private var groupedParentWithChildrenBlock: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 3) {
                Capsule()
                    .fill(lineFill)
                    .frame(width: 20, height: 3.5)
                Capsule()
                    .fill(subLineFill)
                    .frame(width: 14, height: 2.5)
            }
            .padding(.horizontal, 4)
            .padding(.top, 5)
            .padding(.bottom, 4)

            attachedMiniRow
            attachedMiniRow
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(parentFill, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
    }

    private var attachedMiniRow: some View {
        VStack(spacing: 0) {
            Rectangle()
                .fill(Color(.separator).opacity(0.5))
                .frame(height: 0.5)
            HStack(spacing: 3) {
                Capsule()
                    .fill(subLineFill)
                    .frame(width: 12, height: 2.5)
                Spacer(minLength: 2)
                Capsule()
                    .fill(childFill)
                    .frame(width: 7, height: 3)
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 3)
        }
    }
}
