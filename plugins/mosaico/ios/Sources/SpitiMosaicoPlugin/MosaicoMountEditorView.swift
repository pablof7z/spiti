import SpitiPluginKit
import SwiftUI

/// Native SwiftUI form owned by the Mosaico plugin for creating and editing mount bindings.
public struct MosaicoMountEditorView: View {
    public let existingBinding: PluginMountBinding?
    public let context: any PluginHostContext
    public let onSave: @MainActor (PluginMountBinding) throws -> Void
    public let onCancel: @MainActor () -> Void
    public let onRemove: (@MainActor () throws -> Void)?

    private let loadedOptions: LoadedMountOptions

    @State private var editingGroupID: String?
    @State private var mountPath: String
    @State private var viewMode: MosaicoViewMode
    @State private var includeStoppedSessions: Bool
    @State private var errorMessage: String?

    @State private var catalog: MosaicoCatalog = MosaicoCatalog()
    @State private var isLoadingCatalog = false
    @State private var isLoadingFilters = false
    @State private var saving = false
    @State private var filters: MosaicoMountFilterState?
    @State private var filterError: String?
    @State private var catalogError: String?

    public init(
        binding: PluginMountBinding?,
        suggestedMountPath: String?,
        context: any PluginHostContext,
        onSave: @escaping @MainActor (PluginMountBinding) throws -> Void,
        onCancel: @escaping @MainActor () -> Void,
        onRemove: (@MainActor () throws -> Void)? = nil
    ) {
        self.existingBinding = binding
        self.context = context
        self.onSave = onSave
        self.onCancel = onCancel
        self.onRemove = onRemove

        let initialPath = binding?.mountPath ?? binding?.pattern ?? suggestedMountPath ?? "/mosaico"
        let loaded = MosaicoMountStore.loadMountOptions(from: binding)
        self.loadedOptions = loaded

        let opts: MosaicoMountOptions
        let initialFilterError: String?
        switch loaded {
        case .valid(let decoded):
            opts = decoded
            initialFilterError = nil
        case .invalid(let error):
            opts = MosaicoMountOptions()
            initialFilterError = error
        }

        _editingGroupID = State(initialValue: context.activeGroupID)
        _mountPath = State(initialValue: initialPath)
        _viewMode = State(initialValue: opts.view)
        _includeStoppedSessions = State(initialValue: opts.includeStoppedSessions)
        _filterError = State(initialValue: initialFilterError)
    }

    private var isCreating: Bool { existingBinding == nil }

    private var validOptions: MosaicoMountOptions? {
        if case .valid(let opts) = loadedOptions { return opts }
        return nil
    }

    private func selection(_ filter: MosaicoMountFilter) -> [String] {
        filters?.selections[filter] ?? []
    }

    private func picker(_ filter: MosaicoMountFilter) -> MosaicoCatalogPickerView {
        MosaicoCatalogPickerView(
            title: filter.title,
            emptyHint: filter.emptyHint,
            items: filters?.rows[filter.rawValue] ?? [],
            isLoading: isLoadingCatalog || isLoadingFilters,
            loadError: filterError ?? catalogError,
            onEdit: { value in await loadFilters(filter, value: value) },
            onRefresh: loadCatalog
        )
    }

    public var body: some View {
        Form {
            if let errorMessage {
                Section {
                    Text(errorMessage)
                        .foregroundStyle(.red)
                }
            }

            Section {
                if isCreating {
                    TextField("Path", text: $mountPath, prompt: Text("/projects/spiti/mosaico"))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                } else {
                    LabeledContent("Path", value: mountPath)
                }
            } header: {
                Text("Location")
            } footer: {
                if isCreating {
                    Text("Must be a new path that does not already exist in this group.")
                }
            }

            Section("View") {
                Picker("Show", selection: $viewMode) {
                    ForEach(MosaicoViewMode.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                if viewMode != .channels {
                    Toggle("Include Stopped Sessions", isOn: $includeStoppedSessions)
                }
            }

            if let catalogError, catalog.workspaces.isEmpty && catalog.channels.isEmpty {
                Section("Relay") {
                    Text(catalogError)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Button("Retry Loading from Relay") {
                        Task { await loadCatalog() }
                    }
                }
            }

            Section {
                NavigationLink {
                    picker(.includeWorkspaces)
                } label: {
                    LabeledContent("Include", value: Self.selectionSummary(selection(.includeWorkspaces), emptyLabel: "All"))
                }
                NavigationLink {
                    picker(.excludeWorkspaces)
                } label: {
                    LabeledContent("Exclude", value: Self.selectionSummary(selection(.excludeWorkspaces), emptyLabel: "None"))
                }
            } header: {
                HStack(spacing: 6) {
                    Text("Workspaces")
                    if isLoadingCatalog || isLoadingFilters {
                        ProgressView().controlSize(.mini)
                    }
                }
            } footer: {
                Text("Choose from workspaces on the relay. Leave Include empty to show all workspaces.")
            }

            Section {
                NavigationLink {
                    picker(.includeChannels)
                } label: {
                    LabeledContent("Include", value: Self.selectionSummary(selection(.includeChannels), emptyLabel: "All"))
                }
                NavigationLink {
                    picker(.excludeChannels)
                } label: {
                    LabeledContent("Exclude", value: Self.selectionSummary(selection(.excludeChannels), emptyLabel: "None"))
                }
            } header: {
                Text("Channels")
            } footer: {
                Text("Choose from channels on the relay. Selecting a parent channel includes its subchannels.")
            }

            if let filterError {
                Section {
                    Text(filterError).foregroundStyle(.secondary)
                    Button("Retry Filters") {
                        Task { await loadFilters() }
                    }
                }
            }

            if let onRemove, !isCreating {
                Section {
                    Button("Remove Mount", role: .destructive) {
                        do {
                            try onRemove()
                            errorMessage = nil
                        } catch {
                            errorMessage = error.localizedDescription
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle(isCreating ? "Mount Mosaico View" : "Mosaico Mount")
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") {
                    onCancel()
                }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button(isCreating ? "Mount" : "Save") {
                    saving = true
                }
                .buttonStyle(.borderedProminent)
                .tint(SpitiPluginTheme.primaryActionTint)
                .disabled(filters == nil || isLoadingFilters || saving)
            }
        }
        .task {
            await loadFilters()
            await loadCatalog()
        }
        .task(id: saving) {
            guard saving else { return }
            await save()
        }
    }

    @MainActor
    private func loadFilters(_ filter: MosaicoMountFilter? = nil, value: String? = nil) async {
        guard case .valid(let originalOpts) = loadedOptions else { return }
        guard !isLoadingFilters else { return }
        isLoadingFilters = true
        defer { isLoadingFilters = false }
        do {
            let input: MosaicoMountFilters
            if let draft = filters?.selections {
                input = MosaicoMountFilters(selections: draft)
            } else {
                input = originalOpts.filters
            }
            filters = try await MosaicoMountStore.loadFilters(
                filters: input,
                catalog: catalog,
                edit: filter.map { MosaicoMountFilterEdit(filter: $0, value: value) },
                context: context
            )
            filterError = nil
        } catch {
            filterError = error.localizedDescription
        }
    }

    @MainActor
    private func loadCatalog() async {
        guard case .valid(let originalOpts) = loadedOptions else { return }
        guard !isLoadingCatalog, !isLoadingFilters else { return }
        isLoadingCatalog = true
        defer { isLoadingCatalog = false }
        do {
            catalog = try await MosaicoMountStore.loadCatalog(
                relay: originalOpts.relay,
                context: context
            )
            catalogError = nil
            await loadFilters()
        } catch {
            catalogError = error.localizedDescription
        }
    }

    @MainActor
    private func save() async {
        defer { saving = false }
        guard let filters else { return }
        do {
            let saved = try await MosaicoMountStore.saveMount(
                context: context,
                original: existingBinding,
                newPath: mountPath,
                draft: MosaicoMountDraft(
                    view: viewMode,
                    includeStoppedSessions: includeStoppedSessions,
                    selections: filters.selections
                ),
                expectedGroupID: editingGroupID
            )
            try onSave(saved)
            errorMessage = nil
        } catch is CancellationError {
            return
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public static func selectionSummary(_ items: [String], emptyLabel: String) -> String {
        switch items.count {
        case 0:
            return emptyLabel
        case 1:
            return items[0]
        case 2:
            return "\(items[0]), \(items[1])"
        default:
            return "\(items.count) selected"
        }
    }
}

/// Native searchable multi-select list backed by items discovered from the Mosaico relay.
public struct MosaicoCatalogPickerView: View {
    public let title: String
    public let emptyHint: String
    public let items: [MosaicoPickerItem]
    public let isLoading: Bool
    public let loadError: String?
    public let onEdit: @MainActor (String?) async -> Void
    public let onRefresh: @MainActor () async -> Void

    @State private var searchText: String = ""

    public init(
        title: String,
        emptyHint: String,
        items: [MosaicoPickerItem],
        isLoading: Bool,
        loadError: String?,
        onEdit: @escaping @MainActor (String?) async -> Void,
        onRefresh: @escaping @MainActor () async -> Void
    ) {
        self.title = title
        self.emptyHint = emptyHint
        self.items = items
        self.isLoading = isLoading
        self.loadError = loadError
        self.onEdit = onEdit
        self.onRefresh = onRefresh
    }

    private var filteredItems: [MosaicoPickerItem] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return items }
        return items.filter { item in
            item.value.localizedCaseInsensitiveContains(q)
                || item.description.localizedCaseInsensitiveContains(q)
        }
    }

    public var body: some View {
        Group {
            if isLoading && items.isEmpty {
                ProgressView("Loading from relay…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let loadError, items.isEmpty {
                ContentUnavailableView {
                    Label("Unable to Load from Relay", systemImage: "wifi.exclamationmark")
                } description: {
                    Text(loadError)
                } actions: {
                    Button("Retry") {
                        Task { await onRefresh() }
                    }
                }
            } else if items.isEmpty {
                ContentUnavailableView(
                    "Nothing on Relay",
                    systemImage: "tray",
                    description: Text("No matching items were found on the configured Mosaico relay.")
                )
            } else {
                List {
                    let saved = filteredItems.filter { !$0.available }
                    let available = filteredItems.filter(\.available)
                    if !saved.isEmpty {
                        Section("Saved (Not on Relay)") {
                            ForEach(saved) { item in row(item: item) }
                        }
                    }

                    Section {
                        if available.isEmpty {
                            Text("No matching choices.")
                                .foregroundStyle(.secondary)
                        } else {
                            ForEach(available) { item in row(item: item) }
                        }
                    } footer: {
                        Text(emptyHint)
                    }
                }
                .searchable(text: $searchText, prompt: "Filter")
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if items.contains(where: \.selected) {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Clear") {
                        Task { await onEdit(nil) }
                    }
                    .disabled(isLoading)
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    Task { await onRefresh() }
                } label: {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }
                .disabled(isLoading)
            }
        }
    }

    @ViewBuilder
    private func row(item: MosaicoPickerItem) -> some View {
        Button {
            Task { await onEdit(item.value) }
        } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.value)
                        .foregroundStyle(.primary)
                    let subtitle = item.available ? item.description : "Not currently on relay"
                    if !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                }
                Spacer()
                if item.selected {
                    Image(systemName: "checkmark")
                        .fontWeight(.semibold)
                        .foregroundStyle(.primary)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isLoading)
    }
}
