import SpitiPluginKit
import SwiftUI
import UIKit

struct InlineViewBlockEditorSheet: View {
    enum Mode {
        case insert
        case edit

        var navigationTitle: String {
            switch self {
            case .insert: return "Insert Inline View"
            case .edit: return "Edit Inline View"
            }
        }

        var confirmTitle: String {
            switch self {
            case .insert: return "Insert"
            case .edit: return "Save"
            }
        }
    }

    @ObservedObject var store: WorkspaceStore
    let parentPath: String
    let mode: Mode
    let onSave: (_ expected: String?, _ updated: String) -> Bool

    @Environment(\.dismiss) private var dismiss

    private let initialResolvedBasePath: String?
    @State private var originalRawCode: String?
    @State private var selectedBasePath: String
    @State private var unresolvedInitialBasePath: String?
    @State private var customTitle: String
    @State private var todoLayout: TodoViewLayout
    @State private var presentation: ViewPresentation
    @State private var notesLayout: NotesViewLayout
    @State private var rowProperties: [RowPropertyKey]?
    @State private var sortSpec: SortSpec
    @State private var didEditSort = false
    @State private var limit: Int
    @State private var filter: FilterGroup
    @State private var preservedSpec: InlineViewBlockSpec
    @State private var showingFiltersSheet = false
    @State private var isRawJSONExpanded = false
    @State private var rawJSONText: String
    @State private var lastSyncedJSON: String
    @State private var liveSignalRevision: UInt64 = 0
    @State private var rawJSONModified = false
    @State private var rawJSONError: String?
    @State private var saveRejected = false
    @State private var cachedPreview: ViewEvaluationResult?

    private static let customSourceTag = "__custom__"

    init(
        store: WorkspaceStore,
        parentPath: String,
        initialRawCode: String?,
        mode: Mode,
        onSave: @escaping (_ expected: String?, _ updated: String) -> Bool
    ) {
        self.store = store
        self.parentPath = parentPath
        self.mode = mode
        self.onSave = onSave

        let parsed: InlineViewBlockSpec
        if let initialRawCode, let existing = InlineViewBlockParser.parse(initialRawCode) {
            parsed = existing
        } else {
            parsed = InlineViewBlockSpec(viewAs: .notes, notesLayout: .list, limit: InlineViewBlockSpec.defaultLimit)
        }

        let resolvedView: WorkspaceView?
        let initialBaseTag: String
        let missingOrChainedBase: String?
        switch parsed.resolve(in: store, hostPath: parentPath) {
        case .resolved(let effective, let basePath, _):
            resolvedView = effective
            initialBaseTag = basePath ?? Self.customSourceTag
            missingOrChainedBase = nil
        case .unresolvedBase(let path), .chainedExtensionNotAllowed(let path):
            resolvedView = nil
            initialBaseTag = parsed.extendsPath ?? path
            missingOrChainedBase = initialBaseTag
        }
        let effectiveSort = (parsed.sort ?? resolvedView?.sort ?? .defaultRecent).withLimit(nil)
        let effectiveLayout = parsed.todoLayout ?? resolvedView?.todoLayout ?? .nested
        let initialLimit = parsed.limit.map(InlineViewBlockSpec.clampedLimit)
            ?? parsed.sort?.limit
            ?? resolvedView?.sort.limit
            ?? InlineViewBlockSpec.defaultLimit
        let initialJSON = initialRawCode ?? InlineViewBlockParser.serialize(parsed)

        _originalRawCode = State(initialValue: initialRawCode)
        _preservedSpec = State(initialValue: parsed)
        initialResolvedBasePath = initialBaseTag == Self.customSourceTag ? nil : initialBaseTag
        _selectedBasePath = State(initialValue: initialBaseTag)
        _unresolvedInitialBasePath = State(initialValue: missingOrChainedBase)
        _customTitle = State(initialValue: parsed.title ?? "")
        _todoLayout = State(initialValue: effectiveLayout)
        _presentation = State(initialValue: resolvedView?.viewAs ?? parsed.viewAs ?? .notes)
        _notesLayout = State(initialValue: resolvedView?.notesLayout ?? parsed.notesLayout ?? .list)
        _rowProperties = State(initialValue: resolvedView?.rowProperties ?? parsed.rowProperties)
        _sortSpec = State(initialValue: effectiveSort)
        _limit = State(initialValue: initialLimit)
        _filter = State(initialValue: parsed.filter ?? FilterGroup(id: "where"))
        _rawJSONText = State(initialValue: initialJSON)
        _lastSyncedJSON = State(initialValue: initialJSON)
    }

    private var availableBaseViews: [WorkspaceView] {
        store.allViews.filter { $0.extendsPath == nil && $0.viewAs == .todos }
    }

    private var hostDirectory: String? {
        guard presentation == .todos,
              let directory = store.pathCatalog.containingDirectory(forStorage: parentPath),
              !directory.isRoot else { return nil }
        return directory.relativeDirectoryPath
    }

    private var isScopedToHostDirectory: Bool {
        guard let hostDirectory else { return false }
        return InlineViewFilterHelpers.isScopedToDirectory(filter, directory: hostDirectory)
    }

    private func buildSpecFromForm() -> InlineViewBlockSpec {
        let basePath = selectedBasePath == Self.customSourceTag ? nil : selectedBasePath
        let baseView = basePath.flatMap { store.view(at: $0) }
        let trimmedTitle = customTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let savedSort = sortSpec

        var spec = preservedSpec
        spec.extendsPath = basePath == initialResolvedBasePath ? preservedSpec.extendsPath : basePath
        spec.title = trimmedTitle.isEmpty ? nil : trimmedTitle
        spec.filter = filter.children.isEmpty ? nil : filter
        spec.limit = limit

        if let baseView {
            spec.viewAs = (presentation == baseView.viewAs) ? preservedSpec.viewAs : presentation
            if presentation == .todos {
                spec.todoLayout = todoLayout == baseView.todoLayout ? nil : todoLayout
            } else if presentation == .notes {
                spec.notesLayout = notesLayout == baseView.notesLayout ? nil : notesLayout
                spec.rowProperties = rowProperties == baseView.rowProperties ? preservedSpec.rowProperties : rowProperties
            }
            if didEditSort {
                spec.sort = savedSort == baseView.sort ? nil : savedSort
            }
        } else if basePath == nil {
            spec.viewAs = presentation
            if presentation == .todos {
                spec.todoLayout = todoLayout
            } else if presentation == .notes {
                spec.notesLayout = notesLayout
                spec.rowProperties = rowProperties
            }
            if didEditSort {
                spec.sort = savedSort == .defaultRecent ? nil : savedSort
            }
        }
        return spec
    }

    private var previewView: WorkspaceView? {
        let spec = rawJSONModified ? InlineViewBlockParser.parse(rawJSONText) : buildSpecFromForm()
        let directory = store.pathCatalog.containingDirectory(forStorage: parentPath)
        guard let spec, case .resolved(let view, _, _) = try? spec.prepare(
            in: store, hostPath: parentPath, directory: directory
        ) else { return nil }
        return view
    }

    private var previewQueryKey: WorkspaceStore.ViewEvaluationKey? {
        previewView.map { store.viewEvaluationKey(for: $0, liveSignalRevision: liveSignalRevision) }
    }

    private func recomputePreviewCount() {
        cachedPreview = previewView.map { store.evaluateView($0) }
    }

    var body: some View {
        let previewDependency = previewView.map(ViewLiveDependency.extract(from:)) ?? .none
        NavigationStack {
            Form {
                Section("Source") {
                    if presentation == .notes || presentation == .todos {
                        Picker("View as", selection: $presentation) {
                            Text("Notes").tag(ViewPresentation.notes)
                            Text("Todos").tag(ViewPresentation.todos)
                        }
                        .onChange(of: presentation) { _, value in
                            if value == .notes { selectedBasePath = Self.customSourceTag }
                            syncRawJSONFromForm()
                        }
                    }
                    if presentation == .todos || selectedBasePath != Self.customSourceTag {
                    Picker("Source", selection: $selectedBasePath) {
                        Text("Custom Todo Query").tag(Self.customSourceTag)
                        if let unresolvedInitialBasePath,
                           !availableBaseViews.contains(where: { $0.id == unresolvedInitialBasePath }) {
                            Text("Current (\(unresolvedInitialBasePath))").tag(unresolvedInitialBasePath)
                        }
                        ForEach(availableBaseViews) { candidate in
                            Text(candidate.title).tag(candidate.id)
                        }
                    }
                    .onChange(of: selectedBasePath) { _, newValue in
                        if newValue == Self.customSourceTag {
                            if presentation == .todos && filter.children.isEmpty {
                                filter = InlineViewFilterHelpers.defaultCustomTodoFilter()
                            }
                        } else if let base = store.view(at: newValue) {
                            todoLayout = base.todoLayout
                            sortSpec = base.sort
                            didEditSort = false
                        }
                        syncRawJSONFromForm()
                    }

                    }
                    TextField(
                        selectedBasePath == Self.customSourceTag
                            ? "Title (optional)"
                            : "Title override (optional)",
                        text: $customTitle
                    )
                    .accessibilityIdentifier("inline-view-editor-title")
                    .onChange(of: customTitle) { _, _ in syncRawJSONFromForm() }
                }

                if presentation == .todos || presentation == .notes {
                    Section("Display") {
                        if presentation == .notes {
                            Picker("Layout", selection: $notesLayout) {
                                ForEach(NotesViewLayout.allCases) { layout in
                                    Text(layout.label).tag(layout)
                                }
                            }
                            .pickerStyle(.segmented)
                            .onChange(of: notesLayout) { _, _ in syncRawJSONFromForm() }
                            Menu {
                                ForEach(SortKey.standardViewKeys.filter { $0 != .matchingCount }) { key in
                                    Button(key.label) {
                                        let direction = sortSpec.primary.key == key
                                            ? sortSpec.primary.direction.toggled : key.defaultDirection
                                        setNotesSort(SortSpec(key: key, direction: direction))
                                    }
                                }
                                CustomSortSubmenu(
                                    currentSort: sortSpec,
                                    standardKeys: SortKey.standardViewKeys.filter { $0 != .matchingCount },
                                    propertyOptions: store.availableCustomSortOptions,
                                    onSelectSort: setNotesSort
                                )
                            } label: {
                                LabeledContent("Sort", value: sortSpec.shortSummary)
                            }
                        } else {
                        Picker("Layout", selection: $todoLayout) {
                            ForEach(TodoViewLayout.allCases) { layout in
                                Text(layout.label).tag(layout)
                            }
                        }
                        .pickerStyle(.segmented)
                        .onChange(of: todoLayout) { _, _ in syncRawJSONFromForm() }

                        Picker("Sort", selection: $sortSpec) {
                            ForEach(SortSpec.todoPresets, id: \.spec) { preset in
                                Text(preset.label).tag(preset.spec)
                            }
                            if !SortSpec.todoPresets.contains(where: { $0.spec == sortSpec }) {
                                Text(sortSpec.shortSummary).tag(sortSpec)
                            }
                        }
                        .onChange(of: sortSpec) { _, _ in
                            didEditSort = true
                            syncRawJSONFromForm()
                        }

                        }
                        Stepper(value: $limit, in: InlineViewBlockSpec.minLimit...InlineViewBlockSpec.maxLimit) {
                            HStack {
                                Text("Show up to")
                                Spacer()
                                Text("\(limit) \(limit == 1 ? "item" : "items")")
                                    .foregroundStyle(.secondary)
                                    .monospacedDigit()
                            }
                        }
                        .onChange(of: limit) { _, _ in syncRawJSONFromForm() }
                    }
                }

                Section("Filters") {
                    if let hostDirectory {
                        Toggle("Only in \(hostDirectory)", isOn: Binding(
                            get: { isScopedToHostDirectory },
                            set: { enabled in
                                filter = InlineViewFilterHelpers.settingDirectoryScope(
                                    in: filter,
                                    enabled: enabled,
                                    directory: hostDirectory
                                )
                                syncRawJSONFromForm()
                            }
                        ))
                    }

                    Button {
                        showingFiltersSheet = true
                    } label: {
                        HStack {
                            Label("Filter Rules", systemImage: "line.3.horizontal.decrease.circle")
                            Spacer()
                            Text(filter.visibleEditorNodes.isEmpty ? "None" : "\(filter.visibleEditorNodes.count) active")
                                .foregroundStyle(.secondary)
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        }
                    }
                    .foregroundStyle(.primary)

                    if let error = cachedPreview?.executionError {
                        Text(error).foregroundStyle(.secondary)
                    } else if let count = cachedPreview?.matchingCount {
                        HStack {
                            Text(presentation == .notes ? "Matching notes" : "Matching items")
                                .foregroundStyle(.secondary)
                            Spacer()
                            Text("\(count)")
                                .font(.subheadline.weight(.medium).monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                if presentation == .notes && notesLayout == .list {
                    Section("Show Properties") {
                        ForEach(store.notesRowPropertyOptions) { option in
                            Toggle(option.label, isOn: Binding(
                                get: { rowProperties?.contains(option.key) ?? false },
                                set: { selected in
                                    var fields = rowProperties ?? []
                                    fields.removeAll { $0 == option.key }
                                    if selected { fields.append(option.key) }
                                    rowProperties = fields
                                    syncRawJSONFromForm()
                                }
                            ))
                            .accessibilityIdentifier("inline-view-property-" + option.key.rawValue)
                        }
                    }
                }

                Section {
                    DisclosureGroup("Raw JSON", isExpanded: $isRawJSONExpanded) {
                        TextEditor(text: $rawJSONText)
                            .font(.system(.footnote, design: .monospaced))
                            .frame(minHeight: 120)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .onChange(of: rawJSONText) { _, newValue in
                                guard newValue != lastSyncedJSON else { return }
                                rawJSONModified = true
                                rawJSONError = InlineViewBlockParser.parse(newValue) == nil
                                    ? "Must be a valid spiti-view JSON object."
                                    : nil
                            }
                    }
                    if let rawJSONError {
                        Text(rawJSONError)
                            .font(.caption)
                            .foregroundStyle(HighContrastTint.overdueText)
                    }
                }
            }
            .navigationTitle(mode.navigationTitle)
            .navigationBarTitleDisplayMode(.inline)
            .onAppear { recomputePreviewCount() }
            .onReceive(store.livePropertySignalBus.publisher(for: previewDependency)) {
                liveSignalRevision &+= 1
            }
            .onChange(of: previewQueryKey) { _, _ in recomputePreviewCount() }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(mode.confirmTitle) {
                        let output: String
                        if rawJSONModified {
                            output = rawJSONText.trimmingCharacters(in: .whitespacesAndNewlines)
                        } else {
                            output = InlineViewBlockParser.serialize(buildSpecFromForm())
                        }
                        if onSave(originalRawCode, output) {
                            dismiss()
                        } else {
                            saveRejected = true
                        }
                    }
                    .disabled(rawJSONModified && rawJSONError != nil)
                    .accessibilityIdentifier("inline-view-editor-save-button")
                }
            }
            .alert("The note changed", isPresented: $saveRejected) {
                Button("OK", role: .cancel) {}
            } message: {
                Text("Close this form and reopen the View from the current note.")
            }
            .sheet(isPresented: $showingFiltersSheet) {
                FilterBuilderPopover(
                    store: store,
                    filter: $filter,
                    permitsRelativePaths: true,
                    onFilterChanged: { syncRawJSONFromForm() }
                )
                .environment(\.filterPresentation, presentation)
            }
        }
    }

    private func setNotesSort(_ sort: SortSpec) {
        sortSpec = sort
        didEditSort = true
        syncRawJSONFromForm()
    }

    private func syncRawJSONFromForm() {
        rawJSONModified = false
        rawJSONError = nil
        let serialized = InlineViewBlockParser.serialize(buildSpecFromForm())
        lastSyncedJSON = serialized
        rawJSONText = serialized
    }
}
