import SwiftUI

/// Native View screen: clean edge-to-edge content with native inline-editable navigation title,
/// single toolbar options menu (filters hidden by default until opened), and one-tap Save when dirty.
struct ViewDetailView: View {
    @ObservedObject var store: WorkspaceStore
    @ObservedObject var sync: WorkspaceSyncCoordinator
    let path: String
    let onOpenPage: (String) -> Void
    let onOpenPageInEditMode: ((String) -> Void)?
    let onOpenPageInSplit: ((String, Bool) -> Void)?
    let onOpenSubNote: ((PendingSubNote) -> Void)?
    let onJumpToHome: () -> Void
    let onOpenTagSearch: (String) -> Void
    let onOpenTreeSheet: (() -> Void)?
    let onNavigate: ((WorkspaceDestination) -> Void)?
    let usesInspectorSidebar: Bool
    let onToggleProperties: (() -> Void)?
    let onRequestDelete: ((String) -> Void)?

    @State private var draftView: WorkspaceView
    @State private var showsIconEditor = false
    @State private var showsPathSettings = false
    @State private var pendingPostSettingsAction: (() -> Void)? = nil
    @State private var lastSyncedView: WorkspaceView?
    @State private var evalCache = EvaluationCache()
    @State private var saveErrorMessage: String?
    @State private var showingSaveTargetDialog = false
    @State private var showingKanbanColumnsEditor = false
    @State private var kanbanEditorInitialSelection: KanbanEditorSelection? = nil
    @State private var kanbanAlertTitle = ""
    @State private var kanbanAlertMessage: String?
    @State private var inlineSearchQuery = ""
    @State private var isShowingFilterPills = false
    @State private var showingFilterPopover = false
    @State private var compactFilterEditor: CompactFilterEditor?
    @State private var stickyRetention = ViewStickyRetention()
    @State private var appleCalendarErrorMessage: String?
    @State private var appleCalendarNeedsSettings = false
    @State private var showingDisableAppleCalendarDialog = false
    @State private var calendarRenameTitle = ""
    @State private var isRenamingCalendar = false
    @Environment(\.openURL) private var openURL
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.activeWorkspaceLayoutID) private var activeWorkspaceLayoutID
    @Environment(\.isActiveWorkspacePane) private var isActiveWorkspacePane
    @Environment(AppleCalendarMirrorController.self) private var calendarMirror: AppleCalendarMirrorController?

    private final class EvaluationCache {
        var key: WorkspaceStore.ViewEvaluationKey?
        var result: ViewEvaluationResult?
    }

    init(
        store: WorkspaceStore,
        sync: WorkspaceSyncCoordinator,
        path: String,
        onOpenPage: @escaping (String) -> Void,
        onOpenPageInEditMode: ((String) -> Void)? = nil,
        onOpenPageInSplit: ((String, Bool) -> Void)? = nil,
        onOpenSubNote: ((PendingSubNote) -> Void)?,
        onJumpToHome: @escaping () -> Void,
        onOpenTagSearch: @escaping (String) -> Void,
        onOpenTreeSheet: (() -> Void)?,
        onNavigate: ((WorkspaceDestination) -> Void)? = nil,
        usesInspectorSidebar: Bool = false,
        onToggleProperties: (() -> Void)? = nil,
        onRequestDelete: ((String) -> Void)? = nil
    ) {
        self.store = store
        self.sync = sync
        self.path = path
        self.onOpenPage = onOpenPage
        self.onOpenPageInEditMode = onOpenPageInEditMode
        self.onOpenPageInSplit = onOpenPageInSplit
        self.onOpenSubNote = onOpenSubNote
        self.onJumpToHome = onJumpToHome
        self.onOpenTagSearch = onOpenTagSearch
        self.onOpenTreeSheet = onOpenTreeSheet
        self.onNavigate = onNavigate
        self.usesInspectorSidebar = usesInspectorSidebar
        self.onToggleProperties = onToggleProperties
        self.onRequestDelete = onRequestDelete

        let initial = store.resolveView(at: path)?.resolvedView
        _draftView = State(initialValue: initial ?? WorkspaceView(id: path, title: "", filter: FilterGroup(id: "where")))
        _lastSyncedView = State(initialValue: initial)
    }

    private func currentResolution() -> ViewResolution? {
        store.resolveView(at: path)
    }

    private func cachedEvaluation(for view: WorkspaceView) -> ViewEvaluationResult {
        let key = store.viewEvaluationKey(for: view, extraSearchText: inlineSearchQuery)
        if evalCache.key == key, let cached = evalCache.result {
            return cached
        }
        let evaluated = store.evaluateView(view, extraSearchText: inlineSearchQuery)
        evalCache.key = key
        evalCache.result = evaluated
        return evaluated
    }

    private var draftKanbanConfigBinding: Binding<KanbanBoardConfig> {
        Binding(
            get: { draftView.effectiveKanbanConfig },
            set: { draftView.kanbanConfig = $0 }
        )
    }

    private func liveDraftView(from original: WorkspaceView) -> WorkspaceView {
        guard lastSyncedView?.id == original.id else { return original }
        var copy = draftView
        copy.id = original.id
        copy.icon = original.icon
        copy.extendsPath = original.extendsPath
        let trimmedTitle = draftView.title.trimmingCharacters(in: .whitespacesAndNewlines)
        copy.title = trimmedTitle.isEmpty ? original.title : trimmedTitle
        copy.kanbanConfig = copy.viewAs == .kanban ? draftView.effectiveKanbanConfig : original.kanbanConfig
        return copy
    }

    private func isDirty(comparedTo original: WorkspaceView) -> Bool {
        guard lastSyncedView?.id == original.id else { return false }
        var normalizedOriginal = original
        if draftView.viewAs == .kanban {
            normalizedOriginal.kanbanConfig = original.effectiveKanbanConfig
        }
        return liveDraftView(from: original) != normalizedOriginal
    }

    var body: some View {
        let _ = store.revisionTick
        let resolution = currentResolution()

        if case .resolved(let original, let basePath) = resolution {
            let activeView = liveDraftView(from: original)
            let evaluation = cachedEvaluation(for: activeView)
            let retentionKey = ViewStickyRetention.ResetKey(
                viewID: path,
                filter: activeView.filter,
                viewAs: activeView.viewAs,
                searchQuery: inlineSearchQuery,
                kanbanConfig: activeView.viewAs == .kanban ? activeView.effectiveKanbanConfig : nil
            )
            let resolved = stickyRetention.resolved(
                against: evaluation,
                key: retentionKey,
                view: activeView,
                index: store.index
            )
            let dirty = isDirty(comparedTo: original)

            baseContentView(
                original: original,
                activeView: activeView,
                basePath: basePath,
                evaluation: evaluation,
                resolved: resolved,
                dirty: dirty
            )
            .sheet(isPresented: $showsIconEditor) {
                    NoteIconEditor(icon: original.emojiIcon) { icon in
                        var updated = activeView
                        guard updated.emojiIcon != icon else { return }
                        updated.icon = icon
                        try saveToCurrentLayer(updated)
                    }
                }
                .sheet(
                    isPresented: $showsPathSettings,
                    onDismiss: {
                        let nextAction = pendingPostSettingsAction
                        pendingPostSettingsAction = nil
                        nextAction?()
                    }
                ) {
                    let shellTarget = PathShellTarget.view(path: path, hasSavedDocument: store.exists(path))
                    let capabilities = PathActionPolicy.capabilities(for: shellTarget, in: store)
                    let settingsTarget = LayeredSettingsResolver.target(
                        forNotePath: path,
                        title: activeView.title,
                        in: store.pathCatalog
                    )
                    PathSettingsSheet(
                        store: store,
                        sync: sync,
                        target: settingsTarget,
                        notePath: path,
                        noteTitle: activeView.title,
                        capabilities: capabilities,
                        contributedSections: viewSettingsSections(
                            original: original,
                            activeView: activeView,
                            basePath: basePath,
                            evaluation: evaluation
                        ),
                        onOpenPath: { ancestor in
                            showsPathSettings = false
                            onOpenPage(ancestor)
                        }
                    )
                }
                .confirmationDialog(
                    "Where should these changes be saved?",
                    isPresented: $showingSaveTargetDialog,
                    titleVisibility: .visible
                ) {
                    Button("Save to This View") {
                        do {
                            try saveToCurrentLayer(activeView)
                            lastSyncedView = activeView
                        } catch {
                            saveErrorMessage = error.localizedDescription
                        }
                    }
                    if let basePath {
                        let baseTitle = store.view(at: basePath)?.title ?? WorkspacePath.displayName(for: basePath)
                        Button("Update Base View (“\(baseTitle)”)") {
                            do {
                                try saveToBaseView(activeView, basePath: basePath)
                                lastSyncedView = activeView
                            } catch {
                                saveErrorMessage = error.localizedDescription
                            }
                        }
                    }
                    Button("Cancel", role: .cancel) {}
                }
                .modifier(ViewKanbanPresentationModifier(
                    store: store,
                    showingColumnsEditor: $showingKanbanColumnsEditor,
                    initialSelection: kanbanEditorInitialSelection,
                    draftKanbanConfig: draftKanbanConfigBinding,
                    viewFilter: activeView.filter,
                    alertTitle: kanbanAlertTitle,
                    alertMessage: $kanbanAlertMessage,
                    onSaveBoardFilters: { updatedFilter in
                        draftView.filter = updatedFilter
                    },
                    onSaveKanbanConfig: { updatedConfig in
                        applyAndPersistKanbanConfig(updatedConfig, original: original)
                    }
                ))
                .compactFilterSheet(
                    item: $compactFilterEditor,
                    store: store,
                    filter: $draftView.filter,
                    onFilterChanged: showFilterPillsIfNeeded
                )
                .environment(\.filterPresentation, activeView.viewAs)
                .onAppear {
                    let wasLoaded = (lastSyncedView?.id == original.id)
                    syncDraftFromStoreIfNeeded(original)
                    let seedView = wasLoaded ? activeView : original
                    let seedKey = ViewStickyRetention.ResetKey(
                        viewID: seedView.id,
                        filter: seedView.filter,
                        viewAs: seedView.viewAs,
                        searchQuery: inlineSearchQuery,
                        kanbanConfig: seedView.viewAs == .kanban ? seedView.effectiveKanbanConfig : nil
                    )
                    let seedEval = cachedEvaluation(for: seedView)
                    stickyRetention.sync(with: seedEval, key: seedKey, index: store.index)
                }
                .onChange(of: path) { _, _ in
                    if case .resolved(let next, _) = currentResolution() {
                        loadDraft(from: next)
                        let nextKey = ViewStickyRetention.ResetKey(
                            viewID: next.id,
                            filter: next.filter,
                            viewAs: next.viewAs,
                            searchQuery: inlineSearchQuery,
                            kanbanConfig: next.viewAs == .kanban ? next.effectiveKanbanConfig : nil
                        )
                        let nextEval = cachedEvaluation(for: next)
                        stickyRetention.sync(with: nextEval, key: nextKey, index: store.index)
                    }
                }
                .onChange(of: original) { _, updated in
                    if let baseline = lastSyncedView, updated != baseline, !isDirty(comparedTo: baseline) {
                        loadDraft(from: updated)
                    }
                }
                .onChange(of: retentionKey) { _, nextKey in
                    let nextEval = cachedEvaluation(for: activeView)
                    stickyRetention.sync(with: nextEval, key: nextKey, index: store.index)
                }
                .onChange(of: store.revisionTick) { _, _ in
                    let currentKey = ViewStickyRetention.ResetKey(
                        viewID: path,
                        filter: activeView.filter,
                        viewAs: activeView.viewAs,
                        searchQuery: inlineSearchQuery,
                        kanbanConfig: activeView.viewAs == .kanban ? activeView.effectiveKanbanConfig : nil
                    )
                    let nextEval = cachedEvaluation(for: activeView)
                    stickyRetention.sync(with: nextEval, key: currentKey, index: store.index)
                }
                .onDisappear {
                    stickyRetention.clear()
                }
                .alert("Rename View", isPresented: $isRenamingCalendar) {
                    TextField("Title", text: $calendarRenameTitle)
                    Button("Cancel", role: .cancel) {}
                    Button("Rename") {
                        draftView.title = calendarRenameTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                    }
                    .disabled(calendarRenameTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                .confirmationDialog(
                    "Stop showing “\(activeView.title)” in Apple Calendar?",
                    isPresented: $showingDisableAppleCalendarDialog,
                    titleVisibility: .visible
                ) {
                    Button("Remove Calendar from Apple Calendar", role: .destructive) {
                        calendarMirror?.disable(viewID: activeView.id, removeCalendar: true)
                    }
                    Button("Keep Events, Stop Syncing") {
                        calendarMirror?.disable(viewID: activeView.id, removeCalendar: false)
                    }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    let calendarName = calendarMirror?.config(for: activeView.id)?.calendarTitle
                        ?? AppleCalendarMirrorCoordinator.managedCalendarTitle(
                            viewTitle: activeView.title,
                            groupName: store.groupName
                        )
                    Text("You can remove “\(calendarName)” or leave its current events in Apple Calendar without further updates.")
                }
                .alert(
                    "Couldn’t Save View",
                    isPresented: Binding(
                        get: { saveErrorMessage != nil },
                        set: { if !$0 { saveErrorMessage = nil } }
                    )
                ) {
                    Button("OK", role: .cancel) {}
                } message: {
                    Text(saveErrorMessage ?? "Please try again.")
                }
                .alert(
                    "Apple Calendar",
                    isPresented: Binding(
                        get: { appleCalendarErrorMessage != nil },
                        set: { if !$0 { appleCalendarErrorMessage = nil; appleCalendarNeedsSettings = false } }
                    )
                ) {
                    if appleCalendarNeedsSettings, let settingsURL = URL(string: UIApplication.openSettingsURLString) {
                        Button("Open Settings") {
                            openURL(settingsURL)
                        }
                    }
                    Button("OK", role: .cancel) {}
                } message: {
                    Text(appleCalendarErrorMessage ?? "")
                }
        } else if case .invalidDefinition(let message) = resolution {
            InvalidViewMessage(message: message)
                .navigationTitle("View")
        } else if let diagnostic = viewDiagnostic(for: resolution) {
            brokenBaseView(title: diagnostic.title, message: diagnostic.message)
        } else {
            ContentUnavailableView {
                Label("View Removed", systemImage: "line.3.horizontal.decrease.circle")
            } description: {
                Text("This view is no longer available.")
            } actions: {
                Button("Open Home", action: onJumpToHome)
                    .buttonStyle(.borderedProminent)
                    .tint(Color.spitiAccent)
            }
            .navigationTitle("View")
        }
    }

    private func viewDiagnostic(for resolution: ViewResolution?) -> (title: String, message: String)? {
        switch resolution {
        case .unresolvedBase(let missingPath):
            return ("Base View Not Found", "This view extends “\(missingPath)”, which no longer exists.")
        case .chainedExtensionNotAllowed(let basePath):
            return ("Nested View Extension", "“\(basePath)” already extends another view. Only one level of extension is supported.")
        case .invalidDefinition, .resolved, nil:
            return nil
        }
    }

    @ViewBuilder
    private func brokenBaseView(title: String, message: String) -> some View {
        let candidates = store.allViews.filter {
            $0.extendsPath == nil && $0.id.lowercased() != path.lowercased()
        }
        ContentUnavailableView {
            Label(title, systemImage: "exclamationmark.triangle")
        } description: {
            Text(message)
        } actions: {
            if !candidates.isEmpty {
                Menu("Choose Base View…") {
                    ForEach(candidates) { candidate in
                        Button(candidate.title) {
                            try? replaceExtendsBase(with: candidate.id)
                        }
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(Color.spitiAccent)
            }
            Button("Detach from Base View") {
                try? replaceExtendsBase(with: nil)
            }
            .buttonStyle(.bordered)
        }
        .navigationTitle("View")
    }

    private struct InvalidViewMessage: UIViewRepresentable {
        let message: String

        private var configuration: UIContentUnavailableConfiguration {
            var configuration = UIContentUnavailableConfiguration.empty()
            configuration.image = UIImage(systemName: "exclamationmark.triangle")
            configuration.text = "Invalid View"
            configuration.secondaryText = message
            return configuration
        }

        func makeUIView(context: Context) -> UIContentUnavailableView {
            UIContentUnavailableView(configuration: configuration)
        }

        func updateUIView(_ view: UIContentUnavailableView, context: Context) {
            view.configuration = configuration
        }
    }

    @ViewBuilder
    private func baseContentView(
        original: WorkspaceView,
        activeView: WorkspaceView,
        basePath: String?,
        evaluation: ViewEvaluationResult,
        resolved: ViewStickyRetention.Resolved,
        dirty: Bool
    ) -> some View {
        VStack(spacing: 0) {
            if store.isArchived(path: path) {
                let isDirect = store.isDirectlyArchived(path: path)
                let ancestorPath = store.archivedAncestorPath(for: path)
                let ancestorTitle = ancestorPath.map {
                    store.index.entry(forPath: $0)?.title ?? WorkspacePath.displayName(for: $0)
                }
                ArchivedNoteStatusBar(
                    isDirectlyArchived: isDirect,
                    ancestorTitle: ancestorTitle,
                    canUnarchive: true,
                    onUnarchive: {
                        do {
                            try store.setArchived(false, path: path)
                        } catch {
                            saveErrorMessage = error.localizedDescription
                        }
                    },
                    onOpenAncestor: ancestorPath.map { target in
                        { onOpenPage(target) }
                    }
                )
            }
            if isShowingFilterPills && !draftView.filter.isEmpty && activeView.viewAs != .notes && activeView.viewAs != .kanban {
                HStack(alignment: .top, spacing: 8) {
                    ActiveFilterPillsBar(
                        store: store,
                        filter: $draftView.filter,
                        openCompactCriterion: { compactFilterEditor = .criterion($0) },
                        openCompactGroup: { compactFilterEditor = .group($0) }
                    )
                    Spacer(minLength: 4)
                    Button("Done") {
                        isShowingFilterPills = false
                    }
                    .font(.subheadline)
                    .buttonStyle(.glassProminent)
                    .tint(Color.spitiAccent)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                Divider()
            }
            if let error = evaluation.executionError {
                ContentUnavailableView("Invalid View", systemImage: "exclamationmark.triangle", description: Text(error))
            } else {
                resultsContent(original: original, activeView: activeView, evaluation: evaluation, resolved: resolved)
            }
        }
        .navigationTitle(activeView.viewAs == .calendar
            ? [activeView.emojiIcon, activeView.title].compactMap { $0 }.joined(separator: " ")
            : "")
        #if targetEnvironment(macCatalyst)
        .navigationBarTitleDisplayMode(.inline)
        #else
        .navigationBarTitleDisplayMode((activeView.viewAs == .calendar && horizontalSizeClass != .compact) ? .large : .inline)
        #endif
        .compactPageHeader(
            title: activeView.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? WorkspacePath.displayName(for: path)
                : activeView.title,
            icon: activeView.emojiIcon,
            iconImage: store.noteIconImage(forPath: path, frontmatterIcon: activeView.emojiIcon),
            focusPath: path,
            isActivePane: isActiveWorkspacePane,
            store: store,
            onNavigate: onNavigate ?? { destination in
                if case .file(let targetPath, _, _) = destination {
                    onOpenPage(targetPath)
                }
            }
        )
        #if targetEnvironment(macCatalyst)
        .searchable(text: $inlineSearchQuery, placement: .toolbar, prompt: "Search")
        .searchToolbarBehavior(.minimize)
        #endif
        .toolbar {
            if isActiveWorkspacePane {
            if let onOpenTreeSheet {
                ToolbarItem(placement: .topBarLeading) {
                    WorkspaceSidebarDrawerButton(action: onOpenTreeSheet)
                }
            }
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    if horizontalSizeClass == .compact {
                        compactFilterEditor = .builder
                    } else {
                        showingFilterPopover = true
                    }
                } label: {
                    Label(
                        "Filters",
                        systemImage: draftView.filter.isEmpty
                            ? "line.3.horizontal.decrease.circle"
                            : "line.3.horizontal.decrease.circle.fill"
                    )
                }
                .accessibilityIdentifier("view-filter-button")
                .popover(isPresented: $showingFilterPopover) {
                    FilterBuilderPopover(
                        store: store,
                        filter: $draftView.filter,
                        onFilterChanged: showFilterPillsIfNeeded
                    )
                    .environment(\.filterPresentation, activeView.viewAs)
                }

                pathOverflowMenu(
                    original: original,
                    activeView: activeView,
                    evaluation: evaluation
                )
            }
            if dirty {
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        if basePath != nil {
                            showingSaveTargetDialog = true
                        } else {
                            do {
                                try saveToCurrentLayer(activeView)
                                lastSyncedView = activeView
                            } catch {
                                saveErrorMessage = error.localizedDescription
                            }
                        }
                    } label: {
                        if activeView.viewAs == .calendar && horizontalSizeClass == .compact {
                            Label("Save", systemImage: "checkmark")
                        } else {
                            Text("Save")
                        }
                    }
                    .accessibilityLabel("Save")
                    .buttonStyle(.borderedProminent)
                    .tint(Color.spitiAccent)
                    .fontWeight(.semibold)
                    .accessibilityIdentifier("view-save-button")
                }
            }
            }
        }
    }

    @ViewBuilder
    private func pathOverflowMenu(
        original: WorkspaceView,
        activeView: WorkspaceView,
        evaluation: ViewEvaluationResult
    ) -> some View {
        let shellTarget = PathShellTarget.view(path: path, hasSavedDocument: store.exists(path))
        let capabilities = PathActionPolicy.capabilities(for: shellTarget, in: store)
        let isMirrored = calendarMirror?.isEnabled(for: activeView.id) ?? false
        let mirrorStatus = calendarMirror?.statusSubtitle(for: activeView.id)
        let exportItem: ICalendarExportItem? = {
            guard activeView.viewAs == .calendar else { return nil }
            let items = evaluation.calendarItems
            let title = activeView.title
            let gid = store.groupID
            return ICalendarExportItem(
                filename: ICalendarExporter.suggestedFilename(for: title),
                makeData: {
                    ICalendarExporter.export(
                        items: items,
                        viewTitle: title,
                        groupID: gid
                    ) ?? Data()
                }
            )
        }()

        PathOverflowMenu(
            target: shellTarget,
            capabilities: capabilities,
            isPinned: store.isPinned(path: path, in: activeWorkspaceLayoutID),
            isDirectlyArchived: store.isDirectlyArchived(path: path),
            archivedAncestorPath: store.archivedAncestorPath(for: path),
            usesInspectorSidebar: usesInspectorSidebar,
            hasViewContributions: true,
            onToggleProperties: onToggleProperties,
            onTogglePinned: { capturedPath, nextPinned in
                let capturedTarget = PathActionPolicy.target(for: capturedPath, in: store)
                guard PathActionPolicy.authorize(.pin, for: capturedTarget, in: store) else { return }
                do {
                    try store.setPinned(nextPinned, path: capturedPath, in: activeWorkspaceLayoutID)
                } catch {
                    saveErrorMessage = error.localizedDescription
                }
            },
            onSetArchived: { capturedPath, archived in
                let capturedTarget = PathActionPolicy.target(for: capturedPath, in: store)
                guard PathActionPolicy.authorize(.archive, for: capturedTarget, in: store) else { return }
                do {
                    try store.setArchived(archived, path: capturedPath)
                } catch {
                    saveErrorMessage = error.localizedDescription
                }
            },
            onOpenArchivedParent: { ancestor in
                onOpenPage(ancestor)
            },
            onOpenSettings: {
                showsPathSettings = true
            },
            onRequestDelete: onRequestDelete
        ) {
            if !draftView.filter.isEmpty {
                Toggle(isOn: $isShowingFilterPills) {
                    Label("Show Filter Bar", systemImage: "slider.horizontal.3")
                }
                .accessibilityIdentifier("view-show-filter-bar-toggle")
            }

            Menu {
                ForEach(SortKey.standardViewKeys) { key in
                    Button {
                        if draftView.sort.primary.key == key && !draftView.sort.isCompound {
                            draftView.sort.direction = draftView.sort.direction.toggled
                        } else {
                            draftView.sort = SortSpec(key: key, direction: key.defaultDirection)
                        }
                    } label: {
                        if draftView.sort.primary.key == key && !draftView.sort.isCompound {
                            Label(
                                key.label,
                                systemImage: draftView.sort.direction.systemImage
                            )
                        } else {
                            Text(key.label)
                        }
                    }
                }

                Divider()

                CustomSortSubmenu(
                    currentSort: draftView.sort,
                    standardKeys: SortKey.standardViewKeys,
                    propertyOptions: store.availableCustomSortOptions,
                    onSelectSort: { draftView.sort = $0 }
                )
            } label: {
                Label(
                    "Sort: \(draftView.sort.shortSummary)",
                    systemImage: draftView.sort.direction.systemImage
                )
            }

            Menu {
                ForEach(ViewPresentation.allCases) { mode in
                    Button {
                        draftView.viewAs = mode
                    } label: {
                        if draftView.viewAs == mode {
                            Label(mode.label, systemImage: "checkmark")
                        } else {
                            Label(mode.label, systemImage: mode.defaultIcon)
                        }
                    }
                }
            } label: {
                Label("View as: \(draftView.viewAs.label)", systemImage: draftView.viewAs.defaultIcon)
            }

            switch draftView.viewAs {
            case .notes:
                Menu {
                    ForEach(NotesViewLayout.allCases) { layout in
                        Button {
                            draftView.notesLayout = layout
                        } label: {
                            if draftView.notesLayout == layout {
                                Label(layout.label, systemImage: "checkmark")
                            } else {
                                Label(layout.label, systemImage: layout.systemImage)
                            }
                        }
                    }
                } label: {
                    Label("Layout: \(draftView.notesLayout.label)", systemImage: draftView.notesLayout.systemImage)
                }
            case .todos:
                Menu {
                    ForEach(TodoViewLayout.allCases) { layout in
                        Button {
                            draftView.todoLayout = layout
                        } label: {
                            if draftView.todoLayout == layout {
                                Label(layout.label, systemImage: "checkmark")
                            } else {
                                Label(layout.label, systemImage: layout.systemImage)
                            }
                        }
                    }
                } label: {
                    Label("Layout: \(draftView.todoLayout.label)", systemImage: draftView.todoLayout.systemImage)
                }
            case .calendar:
                Menu {
                    ForEach(CalendarViewLayout.allCases) { layout in
                        Button {
                            draftView.calendarLayout = layout
                        } label: {
                            if draftView.calendarLayout == layout {
                                Label(layout.label, systemImage: "checkmark")
                            } else {
                                Text(layout.label)
                            }
                        }
                    }
                } label: {
                    Label("Layout: \(draftView.calendarLayout.label)", systemImage: "calendar")
                }

                if calendarMirror != nil {
                    Button {
                        if isMirrored {
                            showingDisableAppleCalendarDialog = true
                        } else {
                            let savedItems = store.evaluateView(original).calendarItems
                            enableAppleCalendarMirror(view: original, items: savedItems)
                        }
                    } label: {
                        Label(
                            isMirrored ? "Shown in Apple Calendar" : "Show in Apple Calendar",
                            systemImage: isMirrored ? "checkmark.circle.fill" : "calendar.badge.plus"
                        )
                    }
                    .accessibilityIdentifier("apple-calendar-mirror-toggle")
                    if let mirrorStatus, !mirrorStatus.isEmpty {
                        Text(mirrorStatus)
                    }
                }
                if let exportItem {
                    ShareLink(
                        item: exportItem,
                        preview: SharePreview(exportItem.filename, image: Image(systemName: "calendar"))
                    ) {
                        Label("Export .ics…", systemImage: "square.and.arrow.up")
                    }
                    .accessibilityIdentifier("apple-calendar-export-ics")
                }
            case .contacts, .kanban:
                EmptyView()
            }
        }
    }

    private func persistSettingsChange(_ updated: WorkspaceView, basePath: String?) {
        guard basePath == nil else { return }
        do {
            try saveToCurrentLayer(updated)
            lastSyncedView = updated
        } catch {
            saveErrorMessage = error.localizedDescription
        }
    }

    private func viewSettingsSections(
        original: WorkspaceView,
        activeView: WorkspaceView,
        basePath: String?,
        evaluation: ViewEvaluationResult
    ) -> [PathSettingsSectionItem] {
        let isMirrored = calendarMirror?.isEnabled(for: activeView.id) ?? false
        let mirrorStatus = calendarMirror?.statusSubtitle(for: activeView.id)
        let exportItem: ICalendarExportItem? = {
            guard activeView.viewAs == .calendar else { return nil }
            let items = evaluation.calendarItems
            let title = activeView.title
            let gid = store.groupID
            return ICalendarExportItem(
                filename: ICalendarExporter.suggestedFilename(for: title),
                makeData: {
                    ICalendarExporter.export(
                        items: items,
                        viewTitle: title,
                        groupID: gid
                    ) ?? Data()
                }
            )
        }()

        var sections: [PathSettingsSectionItem] = [
            PathSettingsSectionItem(
                id: "view-display",
                title: "View",
                systemImage: activeView.viewAs.defaultIcon,
                iconColor: .indigo,
                badgeText: activeView.viewAs.label,
                accessibilityIdentifier: "path-settings-view-display-row"
            ) {
                ViewDisplaySettingsContentView(
                    draftView: $draftView,
                    isAppleCalendarMirrored: isMirrored,
                    appleCalendarStatus: mirrorStatus,
                    onRenameCalendar: activeView.viewAs == .calendar ? {
                        pendingPostSettingsAction = {
                            calendarRenameTitle = activeView.title
                            isRenamingCalendar = true
                        }
                        showsPathSettings = false
                    } : nil,
                    onEditCalendarIcon: activeView.viewAs == .calendar ? {
                        pendingPostSettingsAction = {
                            showsIconEditor = true
                        }
                        showsPathSettings = false
                    } : nil,
                    onToggleAppleCalendarMirror: (activeView.viewAs == .calendar && calendarMirror != nil) ? {
                        if isMirrored {
                            pendingPostSettingsAction = {
                                showingDisableAppleCalendarDialog = true
                            }
                            showsPathSettings = false
                        } else {
                            let savedItems = store.evaluateView(original).calendarItems
                            enableAppleCalendarMirror(view: original, items: savedItems)
                        }
                    } : nil,
                    icsExportItem: exportItem,
                    onCommitChange: {
                        persistSettingsChange(liveDraftView(from: original), basePath: basePath)
                    }
                )
            },
            PathSettingsSectionItem(
                id: "view-filters",
                title: "Filters",
                systemImage: "line.3.horizontal.decrease.circle",
                iconColor: .blue,
                badgeText: draftView.filter.isEmpty ? nil : "\(draftView.filter.visibleEditorNodes.count)",
                accessibilityIdentifier: "path-settings-view-filters-row"
            ) { navPath in
                ViewFiltersSettingsContentView(
                    store: store,
                    filter: $draftView.filter,
                    navigationPath: navPath,
                    onFilterChanged: {
                        showFilterPillsIfNeeded()
                        persistSettingsChange(liveDraftView(from: original), basePath: basePath)
                    }
                )
            }
        ]

        if activeView.viewAs == .kanban {
            sections.append(
                PathSettingsSectionItem(
                    id: "kanban-columns",
                    title: "Columns",
                    systemImage: "rectangle.split.3x1",
                    iconColor: .teal,
                    badgeText: "\(activeView.effectiveKanbanConfig.columns.count)",
                    accessibilityIdentifier: "path-settings-kanban-columns-row"
                ) { navPath in
                    KanbanColumnsSettingsContentView(
                        store: store,
                        config: activeView.effectiveKanbanConfig,
                        viewFilter: activeView.filter,
                        navigationPath: navPath,
                        onSave: { updatedConfig in
                            applyAndPersistKanbanConfig(updatedConfig, original: original)
                        }
                    )
                }
            )
        }
        return sections
    }

    @ViewBuilder
    private func resultsContent(
        original: WorkspaceView,
        activeView: WorkspaceView,
        evaluation: ViewEvaluationResult,
        resolved: ViewStickyRetention.Resolved
    ) -> some View {
        let editableTitle = ViewInlineTitle(title: $draftView.title, emoji: activeView.emojiIcon) {
            showsIconEditor = true
        }
        ViewResultsView(
            store: store,
            sync: sync,
            activeView: activeView,
            evaluation: evaluation,
            resolved: resolved,
            hasActiveFilters: !activeView.filter.isEmpty || !inlineSearchQuery.isEmpty,
            calendarLayout: $draftView.calendarLayout,
            editableTitle: editableTitle,
            onOpenPage: onOpenPage,
            onOpenSubNote: onOpenSubNote,
            onJumpToHome: onJumpToHome,
            onOpenTagSearch: onOpenTagSearch,
            onMoveKanbanCard: { path, targetColumn in
                handleKanbanMove(path: path, to: targetColumn, in: activeView)
            },
            onCreateKanbanCard: { column, title, description, openInSplit in
                do {
                    let createdPath = try store.createKanbanCard(
                        in: activeView,
                        column: column,
                        title: title,
                        description: description
                    )
                    if openInSplit {
                        if let onOpenPageInSplit {
                            onOpenPageInSplit(createdPath, true)
                        } else if let onOpenPageInEditMode {
                            onOpenPageInEditMode(createdPath)
                        } else {
                            onOpenPage(createdPath)
                        }
                    }
                } catch {
                    saveErrorMessage = error.localizedDescription
                }
            },
            supportsKanbanSplitOpen: onOpenPageInSplit != nil,
            onToggleKanbanColumnFolded: { bucketID, isFolded in
                var updated = draftView.effectiveKanbanConfig
                updated.setColumnFolded(isFolded, forBucketID: bucketID)
                applyAndPersistKanbanConfig(updated, original: original)
            },
            onEditKanbanColumn: { columnID in
                kanbanEditorInitialSelection = .column(columnID)
                showingKanbanColumnsEditor = true
            },
            onReorderKanbanColumns: { orderedIDs in
                var updated = draftView.effectiveKanbanConfig
                if updated.reorderColumns(to: orderedIDs) {
                    applyAndPersistKanbanConfig(updated, original: original)
                }
            },
            onEditKanbanColumns: {
                kanbanEditorInitialSelection = nil
                showingKanbanColumnsEditor = true
            },
            onEditKanbanFilters: {
                if horizontalSizeClass == .compact {
                    compactFilterEditor = .builder
                } else {
                    showingFilterPopover = true
                }
            },
            showsFilterBar: isShowingFilterPills && !draftView.filter.isEmpty
        ) {
            ActiveFilterPillsBar(
                store: store,
                filter: $draftView.filter,
                openCompactCriterion: { compactFilterEditor = .criterion($0) },
                openCompactGroup: { compactFilterEditor = .group($0) }
            )
        }
    }

    private func showFilterPillsIfNeeded() {
        if !draftView.filter.isEmpty {
            isShowingFilterPills = true
        }
    }

    private func syncDraftFromStoreIfNeeded(_ view: WorkspaceView) {
        guard lastSyncedView?.id != view.id else { return }
        loadDraft(from: view)
    }

    private func loadDraft(from view: WorkspaceView) {
        lastSyncedView = view
        isShowingFilterPills = false
        draftView = view
    }

    private func applyAndPersistKanbanConfig(_ updatedConfig: KanbanBoardConfig, original: WorkspaceView) {
        guard draftView.effectiveKanbanConfig != updatedConfig || original.effectiveKanbanConfig != updatedConfig else { return }
        draftView.kanbanConfig = updatedConfig
        guard original.viewAs == .kanban else { return }
        do {
            try persistKanbanConfigToCurrentLayer(updatedConfig)
            if var synced = lastSyncedView {
                synced.kanbanConfig = updatedConfig
                lastSyncedView = synced
            }
        } catch {
            saveErrorMessage = error.localizedDescription
        }
    }

    private func persistKanbanConfigToCurrentLayer(_ updatedConfig: KanbanBoardConfig) throws {
        try Self.persistKanbanConfig(updatedConfig, for: path, store: store, sync: sync)
    }

    @MainActor
    static func persistKanbanConfig(
        _ updatedConfig: KanbanBoardConfig,
        for path: String,
        store: WorkspaceStore,
        sync: WorkspaceSyncCoordinator
    ) throws {
        guard var rawView = store.view(at: path) else { return }
        rawView.kanbanConfig = updatedConfig
        try store.saveViewNote(rawView, at: path)
    }

    private func saveToCurrentLayer(_ view: WorkspaceView) throws {
        try store.saveViewNote(view, at: path)
    }

    private func saveToBaseView(_ edited: WorkspaceView, basePath: String) throws {
        guard var base = store.view(at: basePath) else { return }
        base.sort = edited.sort
        base.viewAs = edited.viewAs
        base.notesLayout = edited.notesLayout
        base.todoLayout = edited.todoLayout
        base.calendarLayout = edited.calendarLayout
        if edited.viewAs == .kanban {
            base.kanbanConfig = edited.kanbanConfig
        }
        base.showMatchingCount = edited.showMatchingCount
        base.showUnreadIndicator = edited.showUnreadIndicator
        try store.saveViewNote(base, at: basePath)
    }

    private func replaceExtendsBase(with newBasePath: String?) throws {
        guard var view = store.view(at: path) else { return }
        view.extendsPath = newBasePath
        try store.saveViewNote(view, at: path)
    }

    private func handleKanbanMove(path: String, to targetColumn: KanbanColumn, in view: WorkspaceView) {
        let outcome = store.applyKanbanMove(path: path, to: targetColumn, in: view)
        switch outcome {
        case .moved:
            break
        case .movedButMatchedEarlierColumn(let actualColumnTitle):
            kanbanAlertTitle = "Note Updated"
            kanbanAlertMessage = "The note's properties were updated for \"\(targetColumn.trimmedTitle)\", but it still matches the earlier column \"\(actualColumnTitle)\" first."
        case .missingCurrentUser:
            kanbanAlertTitle = "Can't Assign to Current User"
            kanbanAlertMessage = "Set your profile name or join a household group to use \"Current user\" column rules."
        case .invalidColumn:
            kanbanAlertTitle = "Can't Move Card"
            kanbanAlertMessage = "This column has no property rules configured."
        case .failed(let message):
            kanbanAlertTitle = "Couldn't Move Card"
            kanbanAlertMessage = message
        }
    }

    private func enableAppleCalendarMirror(view: WorkspaceView, items: [WorkspaceCalendarItem]) {
        guard let calendarMirror else { return }
        Task {
            do {
                try await calendarMirror.enable(
                    view: view,
                    items: items
                )
            } catch let mirrorError as AppleCalendarMirrorError {
                appleCalendarNeedsSettings = (mirrorError == .permissionDenied)
                appleCalendarErrorMessage = mirrorError.errorDescription
            } catch {
                appleCalendarNeedsSettings = false
                appleCalendarErrorMessage = error.localizedDescription
            }
        }
    }
}

/// Shared WYSIWYG results presentation view used by both `ViewDetailView` and `WorkspaceSearchView`
/// so Todos, Calendar, Contacts, and Notes (list/cards) render with their real native views and layouts.
struct ViewResultsView<FilterBar: View>: View {
    @ObservedObject var store: WorkspaceStore
    var sync: WorkspaceSyncCoordinator?
    let activeView: WorkspaceView
    let evaluation: ViewEvaluationResult
    let resolved: ViewStickyRetention.Resolved
    let hasActiveFilters: Bool
    @Binding var calendarLayout: CalendarViewLayout
    var editableTitle: ViewInlineTitle? = nil
    var emptyNotesTitle: String = "No Matching Notes"
    var emptyNotesSearchText: String? = nil
    var noteRowAccessibilityIDPrefix: String = "view-note-"
    var navigationSurface: NavigationSurface = .view
    let onOpenPage: (String) -> Void
    var onOpenSubNote: ((PendingSubNote) -> Void)? = nil
    var onJumpToHome: () -> Void = {}
    var onOpenTagSearch: (String) -> Void = { _ in }
    var onMoveKanbanCard: ((String, KanbanColumn) -> Void)? = nil
    var onCreateKanbanCard: ((KanbanColumn, String, String, Bool) -> Void)? = nil
    var supportsKanbanSplitOpen: Bool = false
    var onToggleKanbanColumnFolded: ((String, Bool) -> Void)? = nil
    var onEditKanbanColumn: ((String) -> Void)? = nil
    var onReorderKanbanColumns: (([String]) -> Void)? = nil
    var onEditKanbanColumns: (() -> Void)? = nil
    var onEditKanbanFilters: (() -> Void)? = nil
    var showsFilterBar: Bool = false
    @ViewBuilder let filterBar: () -> FilterBar

    var body: some View {
        switch activeView.viewAs {
        case .todos:
            if let sync {
                let includesCompleted = evaluation.todoGroups.contains { $0.items.contains(where: \.isChecked) }
                TodosView(
                    store: store,
                    sync: sync,
                    activeScope: .home,
                    onOpenPage: onOpenPage,
                    onOpenSubNote: onOpenSubNote,
                    onJumpToNotes: onJumpToHome,
                    onOpenTreeSheet: nil,
                    customTitle: activeView.title,
                    allowedItemIDs: resolved.allowedTodoItemIDs,
                    nonMatchingItemIDs: resolved.nonMatchingTodoItemIDs,
                    nonMatchingGroupPaths: resolved.nonMatchingTodoGroupPaths,
                    includeMatchedCompletedInSections: includesCompleted,
                    initialSort: activeView.sort,
                    todoLayout: activeView.todoLayout,
                    editableTitle: editableTitle
                )
            } else {
                fallbackTodosList
            }
        case .calendar:
            if let sync {
                CalendarView(
                    store: store,
                    sync: sync,
                    items: resolved.calendarItems,
                    nonMatchingItemIDs: resolved.nonMatchingCalendarItemIDs,
                    hasFilters: hasActiveFilters,
                    layout: $calendarLayout,
                    onOpenPage: onOpenPage
                )
                .id(activeView.id)
            } else {
                fallbackCalendarList
            }
        case .contacts:
            if let sync {
                ContactsTabView(
                    store: store,
                    sync: sync,
                    customTitle: activeView.title,
                    overrideContacts: resolved.entries,
                    nonMatchingPaths: resolved.nonMatchingEntryPaths,
                    editableTitle: editableTitle,
                    onSelectContact: onOpenPage
                )
            } else {
                notesListBody
            }
        case .notes:
            if activeView.notesLayout == .cards {
                notesCardsBody
            } else {
                notesListBody
            }
        case .kanban:
            KanbanBoardView(
                board: evaluation.kanbanBoard ?? .empty,
                explicitColumns: activeView.effectiveKanbanConfig.columns.filter { !$0.isFallback },
                pathCatalog: store.pathCatalog,
                editableTitle: editableTitle,
                showsFilterBar: showsFilterBar,
                hasActiveFilters: hasActiveFilters,
                assigneeLabel: { entry in
                    Self.kanbanAssigneeLabel(for: entry, roster: store.roster, registry: store.propertyRegistry)
                },
                onOpenPage: onOpenPage,
                onMoveCard: { path, target in
                    if let onMoveKanbanCard {
                        onMoveKanbanCard(path, target)
                    } else {
                        _ = store.applyKanbanMove(path: path, to: target, in: activeView)
                    }
                },
                onCreateCard: onCreateKanbanCard,
                openTarget: activeView.effectiveKanbanConfig.openTarget,
                supportsSplitOpen: supportsKanbanSplitOpen,
                columnValidationIssues: KanbanColumnValidator.validate(
                    columns: activeView.effectiveKanbanConfig.columns,
                    against: activeView.filter
                ),
                onToggleColumnFolded: onToggleKanbanColumnFolded,
                onEditColumn: onEditKanbanColumn,
                onReorderColumns: onReorderKanbanColumns,
                onEditColumns: onEditKanbanColumns,
                onEditFilters: onEditKanbanFilters,
                filterBar: filterBar
            )
            .id(activeView.id)
        }
    }

    static func kanbanAssigneeLabel(
        for entry: WorkspaceEntrySummary,
        roster: HouseholdRoster?,
        registry: PropertyRegistry = .empty
    ) -> String? {
        for key in entry.frontmatterProperties.keys.sorted() {
            guard let raw = entry.frontmatterProperties[key],
                  registry.resolvedType(forKey: key, sampleRawValue: raw) == .entityMember else {
                continue
            }
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            if let roster, let member = roster.member(for: trimmed) {
                return member.choiceLabel(in: roster)
            }
            return HouseholdMember.fallbackName(for: trimmed)
        }
        return nil
    }

    private var notesCardsBody: some View {
        ScrollView {
            if let editableTitle {
                editableTitle
                    .padding(.horizontal, 20)
                    .padding(.top, 4)
            }
            if showsFilterBar {
                filterBar()
                    .padding(.horizontal, editableTitle != nil ? 20 : 16)
                    .padding(.top, editableTitle != nil ? 4 : 8)
            }
            if resolved.entries.isEmpty {
                emptyNotesView
                    .padding(.top, 40)
            } else {
                NotesCardGridView(
                    entries: resolved.entries,
                    nonMatchingPaths: resolved.nonMatchingEntryPaths,
                    onSelectPath: onOpenPage
                )
            }
        }
    }

    private var notesListBody: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if let editableTitle {
                    editableTitle
                        .padding(.horizontal, 20)
                        .padding(.top, 4)
                        .padding(.bottom, 8)
                }
                if showsFilterBar {
                    filterBar()
                        .padding(.horizontal, editableTitle != nil ? 20 : 16)
                        .padding(.top, editableTitle != nil ? 2 : 6)
                        .padding(.bottom, 6)
                }
                if resolved.entries.isEmpty {
                    emptyNotesView
                        .frame(maxWidth: .infinity)
                        .padding(.top, 40)
                } else {
                    NotesResultList(
                        entries: resolved.entries,
                        store: store,
                        sync: sync,
                        view: activeView,
                        dimmedTargets: resolved.nonMatchingEntryPaths,
                        rowAccessibilityIDPrefix: noteRowAccessibilityIDPrefix,
                        surface: navigationSurface,
                        onOpenPage: onOpenPage
                    )
                    .padding(.bottom, 16)
                }
            }
        }
    }

    @ViewBuilder
    private var emptyNotesView: some View {
        if let emptyNotesSearchText {
            ContentUnavailableView.search(text: emptyNotesSearchText)
        } else {
            ContentUnavailableView {
                Label(emptyNotesTitle, systemImage: activeView.systemIcon)
            }
        }
    }

    private var fallbackTodosList: some View {
        List {
            if resolved.todoGroups.isEmpty {
                emptyNotesView
                    .listRowSeparator(.hidden)
            } else {
                ForEach(resolved.todoGroups) { group in
                    let isNonMatching = resolved.nonMatchingTodoGroupPaths.contains(group.pagePath.lowercased())
                    Button {
                        onOpenPage(group.pagePath)
                    } label: {
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(group.title)
                                    .font(.body)
                                    .foregroundStyle(.primary)
                                if let first = group.items.first {
                                    Text(first.displayText)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                            }
                            Spacer(minLength: 8)
                            Text("\(isNonMatching ? 0 : group.items.count)")
                                .font(.subheadline.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        .frame(minHeight: 44)
                        .opacity(isNonMatching ? ViewStickyRetention.nonMatchingOpacity : 1.0)
                    }
                    .buttonStyle(.plain)
                    .accessibilityValue(isNonMatching ? "No longer matches filter" : "")
                    .accessibilityIdentifier("\(noteRowAccessibilityIDPrefix)\(group.pagePath)")
                }
            }
        }
        .listStyle(.plain)
    }

    private var fallbackCalendarList: some View {
        List {
            if resolved.calendarItems.isEmpty {
                emptyNotesView
                    .listRowSeparator(.hidden)
            } else {
                ForEach(resolved.calendarItems) { item in
                    let isNonMatching = resolved.nonMatchingCalendarItemIDs.contains(item.id)
                    Button {
                        onOpenPage(item.pagePath)
                    } label: {
                        HStack(spacing: 10) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(WorkspaceArchiveDisplay.titled(item.title, isArchived: store.isArchived(path: item.pagePath)))
                                    .font(.body)
                                    .foregroundStyle(.primary)
                                Text(item.propertyKey.capitalized)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                        }
                        .frame(minHeight: 44)
                        .opacity(isNonMatching ? ViewStickyRetention.nonMatchingOpacity : 1.0)
                    }
                    .buttonStyle(.plain)
                    .accessibilityValue(isNonMatching ? "No longer matches filter" : "")
                    .accessibilityIdentifier("\(noteRowAccessibilityIDPrefix)\(item.pagePath)")
                }
            }
        }
        .listStyle(.plain)
    }
}

struct ViewInlineTitle: View {
    @Binding var title: String
    let emoji: String?
    let onEditIcon: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            PageIconButton(text: emoji, minimumTapSize: 44, action: onEditIcon)
                .accessibilityLabel(emoji == nil ? "Add view icon" : "Change view icon")
                .accessibilityValue(emoji ?? "")
                .accessibilityIdentifier("view-icon-button")

            TextField("Title", text: $title)
                .font(.largeTitle.bold())
                .foregroundStyle(.primary)
                .textFieldStyle(.plain)
                .submitLabel(.done)
                .accessibilityIdentifier("view-title-field")
        }
    }
}

private struct ViewKanbanPresentationModifier: ViewModifier {
    let store: WorkspaceStore
    @Binding var showingColumnsEditor: Bool
    let initialSelection: KanbanEditorSelection?
    @Binding var draftKanbanConfig: KanbanBoardConfig
    let viewFilter: FilterGroup
    let alertTitle: String
    @Binding var alertMessage: String?
    let onSaveBoardFilters: (FilterGroup) -> Void
    let onSaveKanbanConfig: (KanbanBoardConfig) -> Void

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: $showingColumnsEditor) {
                KanbanColumnsEditorSheet(
                    store: store,
                    config: draftKanbanConfig,
                    viewFilter: viewFilter,
                    initialSelection: initialSelection,
                    onSaveFilter: onSaveBoardFilters
                ) { updatedConfig in
                    onSaveKanbanConfig(updatedConfig)
                }
            }
            .alert(alertTitle, isPresented: Binding(
                get: { alertMessage != nil },
                set: { if !$0 { alertMessage = nil } }
            )) {
                Button("OK", role: .cancel) { alertMessage = nil }
            } message: {
                Text(alertMessage ?? "")
            }
    }
}

/// Embedded View display & sidebar settings pane contributed to the unified `PathSettingsSheet`.
private struct ViewDisplaySettingsContentView: View {
    @Binding var draftView: WorkspaceView
    let isAppleCalendarMirrored: Bool
    let appleCalendarStatus: String?
    let onRenameCalendar: (() -> Void)?
    let onEditCalendarIcon: (() -> Void)?
    let onToggleAppleCalendarMirror: (() -> Void)?
    let icsExportItem: ICalendarExportItem?
    let onCommitChange: () -> Void

    var body: some View {
        Form {
            Section("Presentation") {
                Picker("View As", selection: $draftView.viewAs) {
                    ForEach(ViewPresentation.allCases) { mode in
                        Label(mode.label, systemImage: mode.defaultIcon).tag(mode)
                    }
                }
                .accessibilityIdentifier("view-settings-view-as-picker")

                switch draftView.viewAs {
                case .notes:
                    Picker("Layout", selection: $draftView.notesLayout) {
                        ForEach(NotesViewLayout.allCases) { layout in
                            Label(layout.label, systemImage: layout.systemImage).tag(layout)
                        }
                    }
                case .todos:
                    Picker("Layout", selection: $draftView.todoLayout) {
                        ForEach(TodoViewLayout.allCases) { layout in
                            Label(layout.label, systemImage: layout.systemImage).tag(layout)
                        }
                    }
                case .calendar:
                    Picker("Layout", selection: $draftView.calendarLayout) {
                        ForEach(CalendarViewLayout.allCases) { layout in
                            Text(layout.label).tag(layout)
                        }
                    }
                case .contacts, .kanban:
                    EmptyView()
                }

                Picker("Sort By", selection: $draftView.sort.key) {
                    ForEach(SortKey.standardViewKeys) { key in
                        Text(key.label).tag(key)
                    }
                    if draftView.sort.key.isCustomProperty || draftView.sort.key == .lastPresence {
                        Text(draftView.sort.key.label).tag(draftView.sort.key)
                    }
                }

                Picker("Order", selection: $draftView.sort.direction) {
                    Text("Descending").tag(SortDirection.descending)
                    Text("Ascending").tag(SortDirection.ascending)
                }
            }

            Section("Sidebar") {
                Toggle("Show Count", isOn: $draftView.showMatchingCount)
                    .accessibilityIdentifier("view-settings-show-count-toggle")
                Toggle("Unread Dot", isOn: $draftView.showUnreadIndicator)
                    .accessibilityIdentifier("view-settings-unread-dot-toggle")
            }

            if draftView.viewAs == .calendar {
                Section("Calendar") {
                    if let onRenameCalendar {
                        Button(action: onRenameCalendar) {
                            Label("Rename View", systemImage: "pencil")
                        }
                    }
                    if let onEditCalendarIcon {
                        Button(action: onEditCalendarIcon) {
                            Label("Change View Icon", systemImage: "face.smiling")
                        }
                    }
                    if let onToggleAppleCalendarMirror {
                        Button(action: onToggleAppleCalendarMirror) {
                            Label(
                                isAppleCalendarMirrored ? "Shown in Apple Calendar" : "Show in Apple Calendar",
                                systemImage: isAppleCalendarMirrored ? "checkmark.circle.fill" : "calendar.badge.plus"
                            )
                        }
                        if let appleCalendarStatus, !appleCalendarStatus.isEmpty {
                            Text(appleCalendarStatus)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }
                    if let icsExportItem {
                        ShareLink(
                            item: icsExportItem,
                            preview: SharePreview(icsExportItem.filename, image: Image(systemName: "calendar"))
                        ) {
                            Label("Export .ics…", systemImage: "square.and.arrow.up")
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("View")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: draftView.viewAs) { _, _ in onCommitChange() }
        .onChange(of: draftView.notesLayout) { _, _ in onCommitChange() }
        .onChange(of: draftView.todoLayout) { _, _ in onCommitChange() }
        .onChange(of: draftView.calendarLayout) { _, _ in onCommitChange() }
        .onChange(of: draftView.sort) { _, _ in onCommitChange() }
        .onChange(of: draftView.showMatchingCount) { _, _ in onCommitChange() }
        .onChange(of: draftView.showUnreadIndicator) { _, _ in onCommitChange() }
    }
}

extension PathSettingsSectionItem {
    /// View settings sections (Display, Filters, and Kanban Columns) for standalone Settings entry points
    /// such as Command Palette when not hosted inside a live `ViewDetailView`.
    @MainActor
    static func standaloneViewSections(
        for path: String,
        store: WorkspaceStore,
        sync: WorkspaceSyncCoordinator
    ) -> [PathSettingsSectionItem] {
        guard case .resolved(let current, _) = store.resolveView(at: path),
              let rawInitial = store.view(at: path) else { return [] }
        let viewBinding = Binding<WorkspaceView>(
            get: { store.view(at: path) ?? rawInitial },
            set: { updated in try? store.saveViewNote(updated, at: path) }
        )
        let filterBinding = Binding<FilterGroup>(
            get: { (store.view(at: path) ?? rawInitial).filter },
            set: { updated in
                var copy = store.view(at: path) ?? rawInitial
                copy.filter = updated
                try? store.saveViewNote(copy, at: path)
            }
        )

        var sections: [PathSettingsSectionItem] = [
            PathSettingsSectionItem(
                id: "view-display",
                title: "View",
                systemImage: current.viewAs.defaultIcon,
                iconColor: .indigo,
                badgeText: current.viewAs.label,
                accessibilityIdentifier: "path-settings-view-display-row"
            ) {
                ViewDisplaySettingsContentView(
                    draftView: viewBinding,
                    isAppleCalendarMirrored: false,
                    appleCalendarStatus: nil,
                    onRenameCalendar: nil,
                    onEditCalendarIcon: nil,
                    onToggleAppleCalendarMirror: nil,
                    icsExportItem: nil,
                    onCommitChange: {}
                )
            },
            PathSettingsSectionItem(
                id: "view-filters",
                title: "Filters",
                systemImage: "line.3.horizontal.decrease.circle",
                iconColor: .blue,
                badgeText: current.filter.isEmpty ? nil : "\(current.filter.visibleEditorNodes.count)",
                accessibilityIdentifier: "path-settings-view-filters-row"
            ) { navPath in
                ViewFiltersSettingsContentView(
                    store: store,
                    filter: filterBinding,
                    navigationPath: navPath
                )
            }
        ]
        if current.viewAs == .kanban {
            sections.append(
                PathSettingsSectionItem(
                    id: "kanban-columns",
                    title: "Columns",
                    systemImage: "rectangle.split.3x1",
                    iconColor: .teal,
                    badgeText: "\(current.effectiveKanbanConfig.columns.count)",
                    accessibilityIdentifier: "path-settings-kanban-columns-row"
                ) { navPath in
                    KanbanColumnsSettingsContentView(
                        store: store,
                        config: current.effectiveKanbanConfig,
                        viewFilter: current.filter,
                        navigationPath: navPath,
                        onSave: { updatedConfig in
                            try? ViewDetailView.persistKanbanConfig(
                                updatedConfig,
                                for: path,
                                store: store,
                                sync: sync
                            )
                        }
                    )
                }
            )
        }
        return sections
    }
}

/// Projects evaluated entries into shared native link-list display rows.
struct NotesResultList: View {
    let entries: [WorkspaceEntrySummary]
    @ObservedObject var store: WorkspaceStore
    var sync: WorkspaceSyncCoordinator?
    let view: WorkspaceView
    var hostPath = ""
    var dimmedTargets: Set<String> = []
    var rowAccessibilityIDPrefix = "view-note-"
    var surface: NavigationSurface = .view
    let onOpenPage: (String) -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    #if targetEnvironment(macCatalyst)
    @Environment(\.workspaceOpenResolvedNote) private var openResolvedNote
    #endif

    var body: some View {
        let selection = view.rowProperties ?? []
        let unread = selection.contains(.unread) ? store.activeUnseenPaths : []
        let hasAnyIcon = entries.contains {
            $0.documentKind.typeSpecificSystemIcon != nil || store.hasNoteIcon(forPath: $0.path, frontmatterIcon: $0.icon)
        }
        let rows = entries.map { entry in
            var row = LinkListDisplayRow.forEntry(
                entry, title: entry.title,
                iconImage: store.noteIconImage(forPath: entry.path, frontmatterIcon: entry.icon),
                isExternal: false, isDimmed: dimmedTargets.contains(entry.path.lowercased()),
                listHasAnyIcon: hasAnyIcon, accessibilityIdentifier: rowAccessibilityIDPrefix + entry.path
            )
            row.notesMetadata = store.notesRowMetadata(for: entry, selection: selection, isUnread: unread.contains(entry.path.lowercased()))
            return ReadOnlyLinkList.Row(path: entry.path, display: row)
        }
        ReadOnlyLinkList(
            rows: rows, appearance: store.resolvedAppearance(forNotePath: hostPath).effective,
            hasAnyIcon: hasAnyIcon, isAccessibilitySize: dynamicTypeSize.isAccessibilitySize,
            pathCatalog: store.pathCatalog,
            surface: surface,
            onOpen: { path, disposition in
                #if targetEnvironment(macCatalyst)
                if disposition != .currentPane, let openResolvedNote {
                    openResolvedNote(WorkspaceResolvedNoteTarget(path: path), disposition)
                    return
                }
                #endif
                onOpenPage(path)
            },
            contextActions: contextActions
        )
    }

    private func contextActions(for path: String) -> [UIMenuElement] {
        var openActions: [UIMenuElement] = [UIAction(title: "Open", image: UIImage(systemName: "doc.text")) { _ in
            onOpenPage(path)
        }]
        #if targetEnvironment(macCatalyst)
        if let openResolvedNote {
            openActions.append(contentsOf: WorkspaceNavigator.workspaceNoteContextActions(
                target: WorkspaceResolvedNoteTarget(path: path), openLinkInSplit: openResolvedNote
            ))
        }
        #endif
        var sections: [UIMenuElement] = [UIMenu(options: .displayInline, children: openActions)]
        if let sync, store.canArchive(path: path) {
            sections.append(UIMenu(options: .displayInline, children: [
                UIAction(title: "Archive", image: UIImage(systemName: "archivebox")) { _ in
                    try? store.setArchived(true, path: path)
                }
            ]))
        }
        return sections
    }
}
