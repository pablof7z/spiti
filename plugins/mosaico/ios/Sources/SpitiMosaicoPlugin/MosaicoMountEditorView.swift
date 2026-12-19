import SpitiPluginKit
import SwiftUI

/// Native SwiftUI form owned by the Mosaico plugin for creating and editing mount bindings.
public struct MosaicoMountEditorView: View {
    public let existingBinding: PluginMountBinding?
    public let context: any PluginHostContext
    public let onSave: @MainActor (PluginMountBinding) throws -> Void
    public let onCancel: @MainActor () -> Void
    public let onRemove: (@MainActor () throws -> Void)?

    @State private var mountPath: String
    @State private var viewMode: MosaicoViewMode
    @State private var includeStoppedSessions: Bool
    @State private var errorMessage: String?

    @State private var catalog: MosaicoCatalog = MosaicoCatalog()
    @State private var isLoadingCatalog = false
    @State private var isLoadingFilters = false
    @State private var initialFilters: [String: [String]]?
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
        let opts = MosaicoMountOptions.decode(fromJSON: binding?.optionsJSON ?? "{}")

        _mountPath = State(initialValue: initialPath)
        _viewMode = State(initialValue: opts.view)
        _includeStoppedSessions = State(initialValue: opts.includeStoppedSessions)
    }

    private var isCreating: Bool { existingBinding == nil }

    private var originalOptions: [String: Any] {
        let data = Data((existingBinding?.optionsJSON ?? "{}").utf8)
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
    }

    private func selection(_ filter: MosaicoMountFilter) -> [String] {
        filters?.selections[filter.rawValue] ?? []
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
                    save()
                }
                .buttonStyle(.borderedProminent)
                .tint(SpitiPluginTheme.primaryActionTint)
                .disabled(initialFilters == nil || isLoadingFilters)
            }
        }
        .task {
            await loadFilters()
            await loadCatalog()
        }
    }

    @MainActor
    private func loadFilters(_ filter: MosaicoMountFilter? = nil, value: String? = nil) async {
        guard !isLoadingFilters else { return }
        isLoadingFilters = true
        defer { isLoadingFilters = false }
        do {
            let input: [String: Any]
            if let draft = filters?.selections {
                input = draft
            } else {
                let keys = MosaicoMountFilter.allCases.map(\.rawValue)
                input = originalOptions.filter { key, _ in key == "workspace" || keys.contains(key) }
            }
            filters = try await MosaicoMountFilterState.load(
                context: context,
                filters: input,
                catalog: catalog,
                edit: filter.map { MosaicoMountFilterEdit(filter: $0, value: value) }
            )
            if initialFilters == nil {
                initialFilters = filters?.selections
            }
            filterError = nil
        } catch {
            filterError = error.localizedDescription
        }
    }

    @MainActor
    private func loadCatalog() async {
        guard !isLoadingCatalog, !isLoadingFilters else { return }
        isLoadingCatalog = true
        defer { isLoadingCatalog = false }
        do {
            let data = try await context.queryPlugin(
                pluginID: "mosaico",
                queryID: "catalog",
                paramsJSON: String(
                    decoding: try JSONSerialization.data(
                        withJSONObject: originalOptions["relay"].map { ["relay": $0] } ?? [:]
                    ),
                    as: UTF8.self
                )
            )
            if data.isEmpty {
                catalog = MosaicoCatalog()
            } else {
                catalog = try JSONDecoder().decode(MosaicoCatalog.self, from: data)
            }
            catalogError = nil
            await loadFilters()
        } catch {
            catalogError = error.localizedDescription
        }
    }

    private func save() {
        let normalizedPath = Self.normalizeLogicalPath(mountPath)
        guard !normalizedPath.isEmpty, normalizedPath != "/" else {
            errorMessage = "Enter a valid path such as /projects/spiti/mosaico."
            return
        }
        if isCreating && context.pathExists(normalizedPath) {
            errorMessage = "\(normalizedPath) already exists. Choose a new path."
            return
        }

        guard let initialFilters, let filters else { return }
        do {
            var options = originalOptions
            let initial = MosaicoMountOptions.decode(fromJSON: existingBinding?.optionsJSON ?? "{}")
            if viewMode != initial.view {
                options["view"] = viewMode.rawValue
            }
            if includeStoppedSessions != initial.includeStoppedSessions {
                options["include_stopped_sessions"] = includeStoppedSessions
            }
            for filter in MosaicoMountFilter.allCases {
                let key = filter.rawValue
                let values = filters.selections[key] ?? []
                if values != (initialFilters[key] ?? []) {
                    options[key] = values.isEmpty ? nil : values
                    if filter == .includeWorkspaces {
                        options.removeValue(forKey: "workspace")
                    }
                }
            }

            let id = existingBinding?.id ?? Self.deriveMountID(for: normalizedPath)
            let isPattern = existingBinding?.pattern != nil
            let binding = PluginMountBinding(
                id: id,
                pluginID: "mosaico",
                mountPath: isPattern ? nil : normalizedPath,
                pattern: existingBinding?.pattern,
                optionsJSON: String(decoding: try JSONSerialization.data(withJSONObject: options), as: UTF8.self)
            )
            try onSave(binding)
            errorMessage = nil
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

    public static func normalizeLogicalPath(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let segments = trimmed.split(separator: "/").map(String.init).filter { !$0.isEmpty }
        guard !segments.isEmpty else { return "/" }
        return "/" + segments.joined(separator: "/")
    }

    public static func deriveMountID(for logicalPath: String) -> String {
        let slug = logicalPath
            .lowercased()
            .map { ch -> Character in
                if ch.isASCII && (ch.isLetter || ch.isNumber) {
                    return ch
                }
                return "-"
            }
        let collapsed = String(slug)
            .split(separator: "-")
            .filter { !$0.isEmpty }
            .joined(separator: "-")
        let base = collapsed.isEmpty ? "mosaico" : collapsed
        return String(base.prefix(48))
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
