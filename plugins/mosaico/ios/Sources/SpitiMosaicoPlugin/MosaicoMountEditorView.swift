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
    @State private var includeWorkspaces: [String]
    @State private var excludeWorkspaces: [String]
    @State private var includeChannels: [String]
    @State private var excludeChannels: [String]
    @State private var includeStoppedSessions: Bool
    @State private var errorMessage: String?

    @State private var catalog: MosaicoCatalog = MosaicoCatalog()
    @State private var isLoadingCatalog: Bool = true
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
        _includeWorkspaces = State(initialValue: opts.effectiveIncludeWorkspaces)
        _excludeWorkspaces = State(initialValue: opts.excludeWorkspaces)
        _includeChannels = State(initialValue: opts.includeChannels)
        _excludeChannels = State(initialValue: opts.excludeChannels)
        _includeStoppedSessions = State(initialValue: opts.includeStoppedSessions)
    }

    private var isCreating: Bool { existingBinding == nil }

    private var workspaceItems: [MosaicoPickerItem] {
        catalog.workspaces.map { ws in
            MosaicoPickerItem(value: ws, title: ws, subtitle: nil)
        }
    }

    private var eligibleChannelItems: [MosaicoPickerItem] {
        Self.eligibleChannels(
            from: catalog.channels,
            includeWorkspaces: includeWorkspaces,
            excludeWorkspaces: excludeWorkspaces
        ).map { ch in
            MosaicoPickerItem(
                value: ch.path,
                title: ch.path,
                subtitle: ch.about.isEmpty ? nil : ch.about
            )
        }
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
                    MosaicoCatalogPickerView(
                        title: "Include Workspaces",
                        emptyHint: "Leave unselected to include all workspaces on the relay.",
                        items: workspaceItems,
                        selection: $includeWorkspaces,
                        opposingSelection: $excludeWorkspaces,
                        isLoading: isLoadingCatalog,
                        loadError: catalogError,
                        onRefresh: loadCatalog
                    )
                } label: {
                    LabeledContent(
                        "Include",
                        value: Self.selectionSummary(includeWorkspaces, emptyLabel: "All")
                    )
                }

                NavigationLink {
                    MosaicoCatalogPickerView(
                        title: "Exclude Workspaces",
                        emptyHint: "Select workspaces to hide from this mount.",
                        items: workspaceItems,
                        selection: $excludeWorkspaces,
                        opposingSelection: $includeWorkspaces,
                        isLoading: isLoadingCatalog,
                        loadError: catalogError,
                        onRefresh: loadCatalog
                    )
                } label: {
                    LabeledContent(
                        "Exclude",
                        value: Self.selectionSummary(excludeWorkspaces, emptyLabel: "None")
                    )
                }
            } header: {
                HStack(spacing: 6) {
                    Text("Workspaces")
                    if isLoadingCatalog {
                        ProgressView()
                            .controlSize(.mini)
                    }
                }
            } footer: {
                Text("Choose from workspaces on the relay. Leave Include empty to show all workspaces.")
            }

            Section {
                NavigationLink {
                    MosaicoCatalogPickerView(
                        title: "Include Channels",
                        emptyHint: "Leave unselected to include all channels.",
                        items: eligibleChannelItems,
                        selection: $includeChannels,
                        opposingSelection: $excludeChannels,
                        isLoading: isLoadingCatalog,
                        loadError: catalogError,
                        onRefresh: loadCatalog
                    )
                } label: {
                    LabeledContent(
                        "Include",
                        value: Self.selectionSummary(includeChannels, emptyLabel: "All")
                    )
                }

                NavigationLink {
                    MosaicoCatalogPickerView(
                        title: "Exclude Channels",
                        emptyHint: "Select channels to hide from this mount.",
                        items: eligibleChannelItems,
                        selection: $excludeChannels,
                        opposingSelection: $includeChannels,
                        isLoading: isLoadingCatalog,
                        loadError: catalogError,
                        onRefresh: loadCatalog
                    )
                } label: {
                    LabeledContent(
                        "Exclude",
                        value: Self.selectionSummary(excludeChannels, emptyLabel: "None")
                    )
                }
            } header: {
                HStack(spacing: 6) {
                    Text("Channels")
                    if isLoadingCatalog {
                        ProgressView()
                            .controlSize(.mini)
                    }
                }
            } footer: {
                Text("Choose from channels on the relay. Selecting a parent channel includes its subchannels.")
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
            }
        }
        .task {
            await loadCatalog()
        }
    }

    @MainActor
    private func loadCatalog() async {
        isLoadingCatalog = true
        defer { isLoadingCatalog = false }
        do {
            let data = try await context.queryPlugin(
                pluginID: "mosaico",
                queryID: "catalog",
                paramsJSON: "{}"
            )
            if data.isEmpty {
                catalog = MosaicoCatalog()
            } else {
                catalog = try JSONDecoder().decode(MosaicoCatalog.self, from: data)
            }
            catalogError = nil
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

        let options = MosaicoMountOptions(
            view: viewMode,
            workspace: nil,
            includeWorkspaces: includeWorkspaces,
            excludeWorkspaces: excludeWorkspaces,
            includeChannels: includeChannels,
            excludeChannels: excludeChannels,
            includeStoppedSessions: includeStoppedSessions
        )

        let id = existingBinding?.id ?? Self.deriveMountID(for: normalizedPath)
        let isPattern = existingBinding?.pattern != nil
        let binding = PluginMountBinding(
            id: id,
            pluginID: "mosaico",
            mountPath: isPattern ? nil : normalizedPath,
            pattern: isPattern ? existingBinding?.pattern : nil,
            optionsJSON: options.encodeToJSON()
        )

        do {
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

    public static func eligibleChannels(
        from channels: [MosaicoCatalogChannel],
        includeWorkspaces: [String],
        excludeWorkspaces: [String]
    ) -> [MosaicoCatalogChannel] {
        let includeSet = Set(includeWorkspaces.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() })
        let excludeSet = Set(excludeWorkspaces.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() })
        return channels.filter { ch in
            let ws = ch.workspace.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if !includeSet.isEmpty && !includeSet.contains(ws) {
                return false
            }
            if !excludeSet.isEmpty && excludeSet.contains(ws) {
                return false
            }
            return true
        }
    }

    public static func toggleSelection(
        _ value: String,
        selection: inout [String],
        opposingSelection: inout [String]
    ) {
        if let idx = selection.firstIndex(where: { $0.caseInsensitiveCompare(value) == .orderedSame }) {
            selection.remove(at: idx)
        } else {
            selection.append(value)
            opposingSelection.removeAll { $0.caseInsensitiveCompare(value) == .orderedSame }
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

public struct MosaicoPickerItem: Identifiable, Hashable, Sendable {
    public var id: String { value.lowercased() }
    public let value: String
    public let title: String
    public let subtitle: String?

    public init(value: String, title: String, subtitle: String? = nil) {
        self.value = value
        self.title = title
        self.subtitle = subtitle
    }
}

/// Native searchable multi-select list backed by items discovered from the Mosaico relay.
public struct MosaicoCatalogPickerView: View {
    public let title: String
    public let emptyHint: String
    public let items: [MosaicoPickerItem]
    @Binding public var selection: [String]
    @Binding public var opposingSelection: [String]
    public let isLoading: Bool
    public let loadError: String?
    public let onRefresh: () async -> Void

    @State private var searchText: String = ""

    public init(
        title: String,
        emptyHint: String,
        items: [MosaicoPickerItem],
        selection: Binding<[String]>,
        opposingSelection: Binding<[String]>,
        isLoading: Bool,
        loadError: String?,
        onRefresh: @escaping () async -> Void
    ) {
        self.title = title
        self.emptyHint = emptyHint
        self.items = items
        self._selection = selection
        self._opposingSelection = opposingSelection
        self.isLoading = isLoading
        self.loadError = loadError
        self.onRefresh = onRefresh
    }

    private var savedNotOnRelay: [String] {
        let known = Set(items.map { $0.value.lowercased() })
        return selection.filter { !known.contains($0.lowercased()) }
    }

    private var filteredItems: [MosaicoPickerItem] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return items }
        return items.filter { item in
            item.title.lowercased().contains(q)
                || (item.subtitle?.lowercased().contains(q) ?? false)
        }
    }

    private var filteredSavedNotOnRelay: [String] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return savedNotOnRelay }
        return savedNotOnRelay.filter { $0.lowercased().contains(q) }
    }

    public var body: some View {
        Group {
            if isLoading && items.isEmpty && selection.isEmpty {
                ProgressView("Loading from relay…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let loadError, items.isEmpty && selection.isEmpty {
                ContentUnavailableView {
                    Label("Unable to Load from Relay", systemImage: "wifi.exclamationmark")
                } description: {
                    Text(loadError)
                } actions: {
                    Button("Retry") {
                        Task { await onRefresh() }
                    }
                }
            } else if items.isEmpty && selection.isEmpty {
                ContentUnavailableView(
                    "Nothing on Relay",
                    systemImage: "tray",
                    description: Text("No matching items were found on the configured Mosaico relay.")
                )
            } else {
                List {
                    if !filteredSavedNotOnRelay.isEmpty {
                        Section("Saved (Not on Relay)") {
                            ForEach(filteredSavedNotOnRelay, id: \.self) { value in
                                row(
                                    item: MosaicoPickerItem(
                                        value: value,
                                        title: value,
                                        subtitle: "Not currently on relay"
                                    )
                                )
                            }
                        }
                    }

                    Section {
                        if filteredItems.isEmpty {
                            Text("No matches for \"\(searchText)\".")
                                .foregroundStyle(.secondary)
                        } else {
                            ForEach(filteredItems) { item in
                                row(item: item)
                            }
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
            if !selection.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Clear") {
                        selection.removeAll()
                    }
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
        let isSelected = selection.contains { $0.caseInsensitiveCompare(item.value) == .orderedSame }
        Button {
            MosaicoMountEditorView.toggleSelection(
                item.value,
                selection: &selection,
                opposingSelection: &opposingSelection
            )
        } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.title)
                        .foregroundStyle(.primary)
                    if let subtitle = item.subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                }
                Spacer()
                if isSelected {
                    Image(systemName: "checkmark")
                        .fontWeight(.semibold)
                        .foregroundStyle(.primary)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
