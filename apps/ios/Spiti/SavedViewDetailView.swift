import SwiftUI

struct HostNoteViewSwitcher {
    let views: [AttachedViewSpec]
    let selectedID: String?
    let onSelect: (String?) -> Void
}

struct HostNoteViewSwitcherMenu: View {
    let switcher: HostNoteViewSwitcher

    private var resolvedSelectedSpec: AttachedViewSpec? {
        guard let selectedID = switcher.selectedID else { return nil }
        return switcher.views.first(where: { $0.id == selectedID })
    }

    private var effectiveSelectedID: String? {
        resolvedSelectedSpec?.id
    }

    private var activeTitle: String {
        resolvedSelectedSpec?.displayName ?? "Note"
    }

    private var activeIcon: String {
        effectiveSelectedID == nil ? "doc.text" : "rectangle.stack"
    }

    var body: some View {
        #if targetEnvironment(macCatalyst)
        MacHostNoteViewSwitcherButton(
            switcher: switcher,
            effectiveSelectedID: effectiveSelectedID,
            activeTitle: activeTitle,
            activeIcon: activeIcon
        )
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityLabel("Active view: \(activeTitle)")
        .accessibilityIdentifier("host-note-view-switcher-menu")
        #else
        Menu {
            Button {
                switcher.onSelect(nil)
            } label: {
                if effectiveSelectedID == nil {
                    Label("Note", systemImage: "checkmark")
                } else {
                    Label("Note", systemImage: "doc.text")
                }
            }
            Divider()
            ForEach(switcher.views) { spec in
                Button {
                    switcher.onSelect(spec.id)
                } label: {
                    if effectiveSelectedID == spec.id {
                        Label(spec.displayName, systemImage: "checkmark")
                    } else {
                        Label(spec.displayName, systemImage: "rectangle.stack")
                    }
                }
            }
        } label: {
            Label(activeTitle, systemImage: activeIcon)
                .labelStyle(.titleAndIcon)
        }
        .accessibilityLabel("Active view: \(activeTitle)")
        .accessibilityIdentifier("host-note-view-switcher-menu")
        #endif
    }
}

#if targetEnvironment(macCatalyst)
private struct MacHostNoteViewSwitcherButton: UIViewRepresentable {
    let switcher: HostNoteViewSwitcher
    let effectiveSelectedID: String?
    let activeTitle: String
    let activeIcon: String

    struct MenuItemSignature: Equatable {
        let id: String
        let displayName: String
    }

    struct LabelSignature: Equatable {
        let title: String
        let icon: String
    }

    struct MenuSignature: Equatable {
        let selectedID: String?
        let items: [MenuItemSignature]
    }

    final class Coordinator {
        var onSelect: (String?) -> Void
        var lastLabelSignature: LabelSignature?
        var lastMenuSignature: MenuSignature?

        init(onSelect: @escaping (String?) -> Void) {
            self.onSelect = onSelect
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(onSelect: switcher.onSelect)
    }

    func makeUIView(context: Context) -> UIButton {
        let button = UIButton(type: .system)
        button.showsMenuAsPrimaryAction = true
        button.setContentHuggingPriority(.required, for: .horizontal)
        button.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        button.accessibilityIdentifier = "host-note-view-switcher-menu"
        configureIfNeeded(button, coordinator: context.coordinator)
        return button
    }

    func updateUIView(_ button: UIButton, context: Context) {
        context.coordinator.onSelect = switcher.onSelect
        configureIfNeeded(button, coordinator: context.coordinator)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UIButton, context: Context) -> CGSize? {
        let size = uiView.intrinsicContentSize
        guard size.width > 0, size.height > 0 else { return nil }
        if let proposedWidth = proposal.width, proposedWidth.isFinite, proposedWidth >= 0 {
            return CGSize(width: min(size.width, proposedWidth), height: size.height)
        }
        return size
    }

    private func configureIfNeeded(_ button: UIButton, coordinator: Coordinator) {
        let labelSignature = LabelSignature(title: activeTitle, icon: activeIcon)
        let menuSignature = MenuSignature(
            selectedID: effectiveSelectedID,
            items: switcher.views.map { MenuItemSignature(id: $0.id, displayName: $0.displayName) }
        )

        if coordinator.lastLabelSignature != labelSignature {
            coordinator.lastLabelSignature = labelSignature
            var config = UIButton.Configuration.plain()
            config.image = UIImage(systemName: activeIcon)
            config.title = activeTitle
            config.imagePadding = 5
            config.baseForegroundColor = .label
            config.titleLineBreakMode = .byTruncatingTail
            config.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 6, bottom: 4, trailing: 4)
            config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
                var out = incoming
                out.font = UIFont.systemFont(ofSize: 13, weight: .medium)
                return out
            }
            config.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 13, weight: .medium)
            config.indicator = .automatic
            button.configuration = config
            button.accessibilityLabel = "Active view: \(activeTitle)"
            button.invalidateIntrinsicContentSize()
        }

        if coordinator.lastMenuSignature != menuSignature {
            coordinator.lastMenuSignature = menuSignature
            let noteAction = UIAction(
                title: "Note",
                image: UIImage(systemName: effectiveSelectedID == nil ? "checkmark" : "doc.text"),
                state: .off
            ) { [weak coordinator] _ in
                coordinator?.onSelect(nil)
            }

            let viewActions = switcher.views.map { spec in
                UIAction(
                    title: spec.displayName,
                    image: UIImage(systemName: effectiveSelectedID == spec.id ? "checkmark" : "rectangle.stack"),
                    state: .off
                ) { [weak coordinator] _ in
                    coordinator?.onSelect(spec.id)
                }
            }

            let noteSection = UIMenu(options: .displayInline, children: [noteAction])
            let viewsSection = UIMenu(options: .displayInline, children: viewActions)
            button.menu = UIMenu(children: [noteSection, viewsSection])
        }
    }
}
#endif

enum SavedViewSource: Equatable {
    case viewNote(path: String)
    case attached(hostPath: String, spec: AttachedViewSpec)

    var trackingID: String {
        switch self {
        case .viewNote(let path): return path
        case .attached(let hostPath, let spec): return "\(hostPath)#\(spec.id)"
        }
    }

    var viewNotePath: String? {
        if case .viewNote(let path) = self { return path }
        return nil
    }
}

/// Native Saved View screen: clean edge-to-edge content with native inline-editable navigation title,
/// single toolbar options menu (filters hidden by default until opened), and one-tap Save when dirty.
struct SavedViewDetailView: View {
    @ObservedObject var store: WorkspaceStore
    @ObservedObject var sync: WorkspaceSyncCoordinator
    let source: SavedViewSource
    let onOpenPage: (String) -> Void
    let onOpenPageInEditMode: ((String) -> Void)?
    let onOpenPageInSplit: ((String, Bool) -> Void)?
    let onOpenSubNote: ((PendingSubNote) -> Void)?
    let onJumpToHome: () -> Void
    let onOpenTagSearch: (String) -> Void
    let onOpenTreeSheet: (() -> Void)?
    let hostViewSwitcher: HostNoteViewSwitcher?

    @State private var draftTitle: String
    @State private var showsIconEditor = false
    @State private var draftFilter: FilterGroup
    @State private var draftArchived: ArchiveFilterMode
    @State private var draftSort: SavedViewSort
    @State private var draftViewAs: SavedViewPresentation
    @State private var draftNotesLayout: NotesViewLayout
    @State private var draftTodoLayout: TodoViewLayout
    @State private var draftCalendarLayout: CalendarViewLayout
    @State private var draftKanbanConfig: KanbanBoardConfig
    @State private var draftShowCount: Bool
    @State private var draftShowUnread: Bool
    @State private var loadedViewID: String?
    @State private var lastSyncedView: SavedView?
    @State private var evalCache = EvaluationCache()
    @State private var saveErrorMessage: String?
    @State private var showingSaveTargetDialog = false
    @State private var showingKanbanColumnsEditor = false
    @State private var kanbanAlertTitle = ""
    @State private var kanbanAlertMessage: String?
    @State private var inlineSearchQuery = ""
    @State private var isShowingFilterPills = false
    @State private var showingFilterPopover = false
    @State private var compactFilterEditor: CompactFilterEditor?
    @State private var stickyRetention = SavedViewStickyRetention()
    @State private var appleCalendarErrorMessage: String?
    @State private var appleCalendarNeedsSettings = false
    @State private var showingDisableAppleCalendarDialog = false
    @State private var calendarNewEventTrigger = 0
    @State private var calendarRenameTitle = ""
    @State private var isRenamingCalendar = false
    @Environment(\.openURL) private var openURL
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.isActiveWorkspacePane) private var isActiveWorkspacePane

    private struct EvaluationCacheKey: Equatable {
        let viewID: String
        let filter: FilterGroup
        let archived: ArchiveFilterMode
        let sort: SavedViewSort
        let viewAs: SavedViewPresentation
        let notesLayout: NotesViewLayout
        let todoLayout: TodoViewLayout
        let calendarLayout: CalendarViewLayout
        let kanbanConfig: KanbanBoardConfig?
        let currentMemberID: UUID?
        let currentMemberNames: Set<String>
        let rosterSignature: WorkspaceMentions.RosterSignature
        let revisionTick: Int
        let searchQuery: String
    }

    private final class EvaluationCache {
        var key: EvaluationCacheKey?
        var result: SavedViewEvaluationResult?
    }

    init(
        store: WorkspaceStore,
        sync: WorkspaceSyncCoordinator,
        viewID: String,
        onOpenPage: @escaping (String) -> Void,
        onOpenPageInEditMode: ((String) -> Void)? = nil,
        onOpenPageInSplit: ((String, Bool) -> Void)? = nil,
        onOpenSubNote: ((PendingSubNote) -> Void)?,
        onJumpToHome: @escaping () -> Void,
        onOpenTagSearch: @escaping (String) -> Void,
        onOpenTreeSheet: (() -> Void)?,
        hostViewSwitcher: HostNoteViewSwitcher? = nil
    ) {
        self.init(
            store: store,
            sync: sync,
            source: .viewNote(path: viewID),
            onOpenPage: onOpenPage,
            onOpenPageInEditMode: onOpenPageInEditMode,
            onOpenPageInSplit: onOpenPageInSplit,
            onOpenSubNote: onOpenSubNote,
            onJumpToHome: onJumpToHome,
            onOpenTagSearch: onOpenTagSearch,
            onOpenTreeSheet: onOpenTreeSheet,
            hostViewSwitcher: hostViewSwitcher
        )
    }

    init(
        store: WorkspaceStore,
        sync: WorkspaceSyncCoordinator,
        source: SavedViewSource,
        onOpenPage: @escaping (String) -> Void,
        onOpenPageInEditMode: ((String) -> Void)? = nil,
        onOpenPageInSplit: ((String, Bool) -> Void)? = nil,
        onOpenSubNote: ((PendingSubNote) -> Void)?,
        onJumpToHome: @escaping () -> Void,
        onOpenTagSearch: @escaping (String) -> Void,
        onOpenTreeSheet: (() -> Void)?,
        hostViewSwitcher: HostNoteViewSwitcher? = nil
    ) {
        self.store = store
        self.sync = sync
        self.source = source
        self.onOpenPage = onOpenPage
        self.onOpenPageInEditMode = onOpenPageInEditMode
        self.onOpenPageInSplit = onOpenPageInSplit
        self.onOpenSubNote = onOpenSubNote
        self.onJumpToHome = onJumpToHome
        self.onOpenTagSearch = onOpenTagSearch
        self.onOpenTreeSheet = onOpenTreeSheet
        self.hostViewSwitcher = hostViewSwitcher

        let initial: SavedView? = {
            switch source {
            case .viewNote(let path):
                return store.resolveSavedView(at: path)?.resolvedView
            case .attached(let hostPath, let spec):
                let latestSpec = store.attachedViews(for: hostPath).first(where: { $0.id == spec.id }) ?? spec
                return store.resolveAttachedView(latestSpec, on: hostPath).resolvedView
            }
        }()
        _draftTitle = State(initialValue: initial?.title ?? "")
        _draftFilter = State(initialValue: initial?.filter ?? FilterGroup(id: "where"))
        _draftArchived = State(initialValue: initial?.archived ?? .exclude)
        _draftSort = State(initialValue: initial?.sort ?? .defaultRecent)
        _draftViewAs = State(initialValue: initial?.viewAs ?? .notes)
        _draftNotesLayout = State(initialValue: initial?.notesLayout ?? .list)
        _draftTodoLayout = State(initialValue: initial?.todoLayout ?? .nested)
        _draftCalendarLayout = State(initialValue: initial?.calendarLayout ?? .month)
        _draftKanbanConfig = State(initialValue: initial?.effectiveKanbanConfig ?? .fizzyDefaults)
        _draftShowCount = State(initialValue: initial?.showMatchingCount ?? true)
        _draftShowUnread = State(initialValue: initial?.showUnreadIndicator ?? false)
        _loadedViewID = State(initialValue: initial?.id)
        _lastSyncedView = State(initialValue: initial)
    }

    private func currentResolution() -> SavedViewResolution? {
        switch source {
        case .viewNote(let path):
            return store.resolveSavedView(at: path)
        case .attached(let hostPath, let spec):
            let latestSpec = store.attachedViews(for: hostPath).first(where: { $0.id == spec.id }) ?? spec
            return store.resolveAttachedView(latestSpec, on: hostPath)
        }
    }

    private func cachedEvaluation(for view: SavedView) -> SavedViewEvaluationResult {
        let key = EvaluationCacheKey(
            viewID: view.id,
            filter: view.filter,
            archived: view.archived,
            sort: view.sort,
            viewAs: view.viewAs,
            notesLayout: view.notesLayout,
            todoLayout: view.todoLayout,
            calendarLayout: view.calendarLayout,
            kanbanConfig: view.viewAs == .kanban ? view.effectiveKanbanConfig : nil,
            currentMemberID: store.roster?.currentMember?.id,
            currentMemberNames: store.currentMemberMatchNames,
            rosterSignature: WorkspaceMentions.RosterSignature(roster: store.roster),
            revisionTick: store.revisionTick,
            searchQuery: inlineSearchQuery
        )
        if evalCache.key == key, let cached = evalCache.result {
            return cached
        }
        let evaluated = store.evaluateSavedView(view, extraSearchText: inlineSearchQuery)
        evalCache.key = key
        evalCache.result = evaluated
        return evaluated
    }

    private func liveDraftView(from original: SavedView) -> SavedView {
        guard loadedViewID == original.id else { return original }
        var copy = original
        let trimmedTitle = draftTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        copy.title = trimmedTitle.isEmpty ? original.title : trimmedTitle
        copy.filter = draftFilter
        copy.archived = draftArchived
        copy.sort = draftSort
        copy.viewAs = draftViewAs
        copy.notesLayout = draftNotesLayout
        copy.todoLayout = draftTodoLayout
        copy.calendarLayout = draftCalendarLayout
        if draftViewAs == .kanban {
            copy.kanbanConfig = draftKanbanConfig
        }
        copy.showMatchingCount = draftShowCount
        copy.showUnreadIndicator = draftShowUnread
        return copy
    }

    private func isDirty(comparedTo original: SavedView) -> Bool {
        guard loadedViewID == original.id else { return false }
        let trimmed = draftTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let titleChanged = !trimmed.isEmpty && trimmed != original.title
        return titleChanged
            || draftFilter != original.filter
            || draftArchived != original.archived
            || draftSort != original.sort
            || draftViewAs != original.viewAs
            || draftNotesLayout != original.notesLayout
            || draftTodoLayout != original.todoLayout
            || draftCalendarLayout != original.calendarLayout
            || (draftViewAs == .kanban && draftKanbanConfig != original.effectiveKanbanConfig)
            || draftShowCount != original.showMatchingCount
            || draftShowUnread != original.showUnreadIndicator
    }

    var body: some View {
        let _ = store.revisionTick
        let _ = store.appleCalendarMirror.configsByViewID
        let _ = store.appleCalendarMirror.syncingViewIDs

        if case .resolved(let original, let basePath) = currentResolution() {
            let activeView = liveDraftView(from: original)
            let evaluation = cachedEvaluation(for: activeView)
            let retentionKey = SavedViewStickyRetention.ResetKey(
                viewID: source.trackingID,
                filter: activeView.filter,
                archived: activeView.archived,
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
                        let baseTitle = store.savedView(at: basePath)?.title ?? WorkspacePath.displayName(for: basePath)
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
                .modifier(SavedViewKanbanPresentationModifier(
                    showingColumnsEditor: $showingKanbanColumnsEditor,
                    draftKanbanConfig: $draftKanbanConfig,
                    viewFilter: activeView.filter,
                    alertTitle: kanbanAlertTitle,
                    alertMessage: $kanbanAlertMessage,
                    onSaveKanbanConfig: { updatedConfig in
                        applyAndPersistKanbanConfig(updatedConfig, original: original)
                    }
                ))
                .compactFilterSheet(
                    item: $compactFilterEditor,
                    store: store,
                    filter: $draftFilter,
                    archived: $draftArchived,
                    onFilterChanged: showFilterPillsIfNeeded
                )
                .onAppear {
                    let wasLoaded = (loadedViewID == original.id)
                    syncDraftFromStoreIfNeeded(original)
                    let seedView = wasLoaded ? activeView : original
                    let seedKey = SavedViewStickyRetention.ResetKey(
                        viewID: seedView.id,
                        filter: seedView.filter,
                        archived: seedView.archived,
                        viewAs: seedView.viewAs,
                        searchQuery: inlineSearchQuery,
                        kanbanConfig: seedView.viewAs == .kanban ? seedView.effectiveKanbanConfig : nil
                    )
                    let seedEval = cachedEvaluation(for: seedView)
                    stickyRetention.sync(with: seedEval, key: seedKey, index: store.index)
                }
                .onChange(of: source.trackingID) { _, _ in
                    if case .resolved(let next, _) = currentResolution() {
                        loadDraft(from: next)
                        let nextKey = SavedViewStickyRetention.ResetKey(
                            viewID: next.id,
                            filter: next.filter,
                            archived: next.archived,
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
                    let currentKey = SavedViewStickyRetention.ResetKey(
                        viewID: source.trackingID,
                        filter: activeView.filter,
                        archived: activeView.archived,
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
                        draftTitle = calendarRenameTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                    }
                    .disabled(calendarRenameTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                .confirmationDialog(
                    "Stop showing “\(activeView.title)” in Apple Calendar?",
                    isPresented: $showingDisableAppleCalendarDialog,
                    titleVisibility: .visible
                ) {
                    Button("Remove Calendar from Apple Calendar", role: .destructive) {
                        store.appleCalendarMirror.disable(viewID: activeView.id, removeCalendar: true)
                    }
                    Button("Keep Events, Stop Syncing") {
                        store.appleCalendarMirror.disable(viewID: activeView.id, removeCalendar: false)
                    }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    let calendarName = store.appleCalendarMirror.config(for: activeView.id)?.calendarTitle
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
        } else if case .unresolvedBase(let missingPath) = currentResolution() {
            brokenBaseView(
                title: "Base View Not Found",
                message: "This view extends “\(missingPath)”, which no longer exists."
            )
        } else if case .chainedExtensionNotAllowed(let basePath) = currentResolution() {
            brokenBaseView(
                title: "Nested View Extension",
                message: "“\(basePath)” already extends another view. Only one level of extension is supported."
            )
        } else {
            ContentUnavailableView {
                Label("View Removed", systemImage: "line.3.horizontal.decrease.circle")
            } description: {
                Text("This saved view is no longer available.")
            } actions: {
                Button("Open Home", action: onJumpToHome)
                    .buttonStyle(.borderedProminent)
                    .tint(Color.spitiAccent)
            }
            .navigationTitle("View")
        }
    }

    @ViewBuilder
    private func brokenBaseView(title: String, message: String) -> some View {
        let candidates = store.allSavedViews.filter {
            $0.extendsPath == nil && $0.id.lowercased() != source.viewNotePath?.lowercased()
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
        .toolbar {
            if isActiveWorkspacePane, let hostViewSwitcher {
                ToolbarItem(placement: .topBarTrailing) {
                    HostNoteViewSwitcherMenu(switcher: hostViewSwitcher)
                }
                .sharedBackgroundVisibility(.hidden)
            }
        }
    }

    @ViewBuilder
    private func baseContentView(
        original: SavedView,
        activeView: SavedView,
        basePath: String?,
        evaluation: SavedViewEvaluationResult,
        resolved: SavedViewStickyRetention.Resolved,
        dirty: Bool
    ) -> some View {
        VStack(spacing: 0) {
            if isShowingFilterPills && (!draftFilter.isEmpty || draftArchived != .exclude) && activeView.viewAs != .notes && activeView.viewAs != .kanban {
                HStack(alignment: .top, spacing: 8) {
                    ActiveFilterPillsBar(
                        store: store,
                        filter: $draftFilter,
                        archived: $draftArchived,
                        openCompactCriterion: { compactFilterEditor = .criterion($0) },
                        openCompactGroup: { compactFilterEditor = .group($0) },
                        openCompactArchived: { compactFilterEditor = .archived }
                    )
                    Spacer(minLength: 4)
                    Button("Done") {
                        isShowingFilterPills = false
                    }
                    .font(.subheadline)
                    .buttonStyle(.glassProminent)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                Divider()
            }
            resultsContent(original: original, activeView: activeView, evaluation: evaluation, resolved: resolved)
        }
        .navigationTitle(activeView.viewAs == .calendar
            ? [activeView.emojiIcon, activeView.title].compactMap { $0 }.joined(separator: " ")
            : "")
        #if targetEnvironment(macCatalyst)
        .navigationBarTitleDisplayMode(.inline)
        #else
        .navigationBarTitleDisplayMode(activeView.viewAs == .calendar ? .large : .inline)
        #endif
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
            if let hostViewSwitcher {
                ToolbarItem(placement: .topBarTrailing) {
                    HostNoteViewSwitcherMenu(switcher: hostViewSwitcher)
                }
                .sharedBackgroundVisibility(.hidden)
            }
            ToolbarItemGroup(placement: .topBarTrailing) {
                if draftViewAs == .calendar {
                    Button {
                        calendarNewEventTrigger += 1
                    } label: {
                        Label("New Event", systemImage: "plus")
                    }
                    .disabled(store.folderUnavailable)
                    .accessibilityIdentifier("calendar-new-event-button")
                }

                Button {
                    if horizontalSizeClass == .compact {
                        compactFilterEditor = .builder
                    } else {
                        showingFilterPopover = true
                    }
                } label: {
                    Label(
                        "Filters",
                        systemImage: (draftFilter.isEmpty && draftArchived == .exclude)
                            ? "line.3.horizontal.decrease.circle"
                            : "line.3.horizontal.decrease.circle.fill"
                    )
                }
                .accessibilityIdentifier("saved-view-filter-button")
                .popover(isPresented: $showingFilterPopover) {
                    FilterBuilderPopover(
                        store: store,
                        filter: $draftFilter,
                        archived: $draftArchived,
                        onFilterChanged: showFilterPillsIfNeeded
                    )
                }

                displayToolbarControls(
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
                            Image(systemName: "checkmark")
                        } else {
                            Text("Save")
                        }
                    }
                    .accessibilityLabel("Save")
                    .buttonStyle(.borderedProminent)
                    .tint(Color.spitiAccent)
                    .fontWeight(.semibold)
                    .accessibilityIdentifier("saved-view-save-button")
                }
            }
            }
        }
    }

    @ViewBuilder
    private func displayToolbarControls(
        original: SavedView,
        activeView: SavedView,
        evaluation: SavedViewEvaluationResult
    ) -> some View {
        let isMirrored = store.appleCalendarMirror.isEnabled(for: activeView.id)
        let mirrorStatus = store.appleCalendarMirror.statusSubtitle(for: activeView.id)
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
        let editKanbanColumns: (() -> Void)? = activeView.viewAs == .kanban
            ? { showingKanbanColumnsEditor = true }
            : nil

        ViewDisplayToolbarControls(
            sort: $draftSort,
            viewAs: $draftViewAs,
            notesLayout: $draftNotesLayout,
            todoLayout: $draftTodoLayout,
            calendarLayout: $draftCalendarLayout,
            showSidebarToggles: true,
            showMatchingCount: $draftShowCount,
            showUnreadIndicator: $draftShowUnread,
            showFilterPillsToggle: !draftFilter.isEmpty,
            isShowingFilterPills: $isShowingFilterPills,
            isPinned: source.viewNotePath.map { store.isPinned(path: $0) },
            onTogglePinned: source.viewNotePath.map { path in
                {
                    do {
                        try sync.setPinned(!store.isPinned(path: path), path: path)
                    } catch {
                        saveErrorMessage = error.localizedDescription
                    }
                }
            },
            onRenameCalendar: activeView.viewAs == .calendar ? {
                calendarRenameTitle = activeView.title
                isRenamingCalendar = true
            } : nil,
            onEditCalendarIcon: activeView.viewAs == .calendar ? { showsIconEditor = true } : nil,
            isAppleCalendarMirrored: isMirrored,
            appleCalendarStatus: mirrorStatus,
            onToggleAppleCalendarMirror: activeView.viewAs == .calendar ? {
                if isMirrored {
                    showingDisableAppleCalendarDialog = true
                } else {
                    let savedItems = store.evaluateSavedView(original).calendarItems
                    enableAppleCalendarMirror(view: original, items: savedItems)
                }
            } : nil,
            icsExportItem: exportItem,
            onEditKanbanColumns: editKanbanColumns
        )
    }

    @ViewBuilder
    private func resultsContent(
        original: SavedView,
        activeView: SavedView,
        evaluation: SavedViewEvaluationResult,
        resolved: SavedViewStickyRetention.Resolved
    ) -> some View {
        let editableTitle = SavedViewInlineTitle(title: $draftTitle, emoji: activeView.emojiIcon) {
            showsIconEditor = true
        }
        SavedViewResultsView(
            store: store,
            sync: sync,
            activeView: activeView,
            evaluation: evaluation,
            resolved: resolved,
            hasActiveFilters: !activeView.filter.isEmpty || !inlineSearchQuery.isEmpty,
            calendarLayout: $draftCalendarLayout,
            calendarNewEventTrigger: calendarNewEventTrigger,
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
                var updated = draftKanbanConfig
                updated.setColumnFolded(isFolded, forBucketID: bucketID)
                applyAndPersistKanbanConfig(updated, original: original)
            },
            onEditKanbanColumns: { showingKanbanColumnsEditor = true },
            onEditKanbanFilters: {
                if horizontalSizeClass == .compact {
                    compactFilterEditor = .builder
                } else {
                    showingFilterPopover = true
                }
            },
            showsFilterBar: isShowingFilterPills && (!draftFilter.isEmpty || draftArchived != .exclude)
        ) {
            ActiveFilterPillsBar(
                store: store,
                filter: $draftFilter,
                archived: $draftArchived,
                openCompactCriterion: { compactFilterEditor = .criterion($0) },
                openCompactGroup: { compactFilterEditor = .group($0) },
                openCompactArchived: { compactFilterEditor = .archived }
            )
        }
    }

    private func showFilterPillsIfNeeded() {
        if !draftFilter.isEmpty || draftArchived != .exclude {
            isShowingFilterPills = true
        }
    }

    private func syncDraftFromStoreIfNeeded(_ view: SavedView) {
        guard loadedViewID != view.id else { return }
        loadDraft(from: view)
    }

    private func loadDraft(from view: SavedView) {
        loadedViewID = view.id
        lastSyncedView = view
        isShowingFilterPills = false
        draftTitle = view.title
        draftFilter = view.filter
        draftArchived = view.archived
        draftSort = view.sort
        draftViewAs = view.viewAs
        draftNotesLayout = view.notesLayout
        draftTodoLayout = view.todoLayout
        draftCalendarLayout = view.calendarLayout
        draftKanbanConfig = view.effectiveKanbanConfig
        draftShowCount = view.showMatchingCount
        draftShowUnread = view.showUnreadIndicator
    }

    private func applyAndPersistKanbanConfig(_ updatedConfig: KanbanBoardConfig, original: SavedView) {
        guard draftKanbanConfig != updatedConfig || original.effectiveKanbanConfig != updatedConfig else { return }
        draftKanbanConfig = updatedConfig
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
        try Self.persistKanbanConfig(updatedConfig, for: source, store: store, sync: sync)
    }

    @MainActor
    static func persistKanbanConfig(
        _ updatedConfig: KanbanBoardConfig,
        for source: SavedViewSource,
        store: WorkspaceStore,
        sync: WorkspaceSyncCoordinator
    ) throws {
        switch source {
        case .viewNote(let path):
            guard var rawView = store.savedView(at: path) else { return }
            rawView.kanbanConfig = updatedConfig
            try sync.saveViewNote(rawView, at: path)
        case .attached(let hostPath, let spec):
            switch spec {
            case .viewNote(let targetPath):
                guard var rawView = store.savedView(at: targetPath) else { return }
                rawView.kanbanConfig = updatedConfig
                try sync.saveViewNote(rawView, at: targetPath)
            case .overlay(let existing):
                var specs = store.attachedViews(for: hostPath)
                if let idx = specs.firstIndex(where: { $0.id == spec.id }) {
                    var updatedOverlay: SavedViewOverlay
                    if case .overlay(let latest) = specs[idx] {
                        updatedOverlay = latest
                    } else {
                        updatedOverlay = existing
                    }
                    updatedOverlay.kanbanConfig = updatedConfig
                    specs[idx] = .overlay(updatedOverlay)
                    let updatedText = try NoteDocument(store.text(for: hostPath)).settingAttachedViews(specs)
                    store.edit(hostPath, text: updatedText)
                }
            }
        }
    }

    private func saveToCurrentLayer(_ view: SavedView) throws {
        switch source {
        case .viewNote(let path):
            try sync.saveViewNote(view, at: path)
        case .attached(let hostPath, let spec):
            switch spec {
            case .viewNote(let targetPath):
                try sync.saveViewNote(view, at: targetPath)
            case .overlay(let existing):
                var specs = store.attachedViews(for: hostPath)
                let idx = specs.firstIndex(where: { $0.id == spec.id })
                var updatedOverlay: SavedViewOverlay
                if let idx, case .overlay(let latest) = specs[idx] {
                    updatedOverlay = latest
                } else {
                    updatedOverlay = existing
                }
                updatedOverlay.name = view.title
                updatedOverlay.icon = view.icon
                updatedOverlay.filter = view.filter
                updatedOverlay.archived = view.archived
                updatedOverlay.sort = view.sort
                updatedOverlay.viewAs = view.viewAs
                updatedOverlay.notesLayout = view.notesLayout
                updatedOverlay.todoLayout = view.todoLayout
                updatedOverlay.calendarLayout = view.calendarLayout
                if view.viewAs == .kanban {
                    updatedOverlay.kanbanConfig = view.kanbanConfig
                }
                updatedOverlay.showMatchingCount = view.showMatchingCount
                updatedOverlay.showUnreadIndicator = view.showUnreadIndicator
                if let idx {
                    specs[idx] = .overlay(updatedOverlay)
                }
                let updatedText = try NoteDocument(store.text(for: hostPath)).settingAttachedViews(specs)
                store.edit(hostPath, text: updatedText)
            }
        }
    }

    private func saveToBaseView(_ edited: SavedView, basePath: String) throws {
        guard var base = store.savedView(at: basePath) else { return }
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
        try sync.saveViewNote(base, at: basePath)
    }

    private func replaceExtendsBase(with newBasePath: String?) throws {
        switch source {
        case .viewNote(let path):
            guard var view = store.savedView(at: path) else { return }
            view.extendsPath = newBasePath
            try sync.saveViewNote(view, at: path)
        case .attached(let hostPath, let spec):
            var specs = store.attachedViews(for: hostPath)
            guard let idx = specs.firstIndex(where: { $0.id == spec.id }) else { return }
            switch spec {
            case .viewNote:
                if let newBasePath {
                    specs[idx] = .viewNote(path: newBasePath)
                } else {
                    specs.remove(at: idx)
                }
            case .overlay(var overlay):
                overlay.extendsPath = newBasePath
                specs[idx] = .overlay(overlay)
            }
            let updatedText = try NoteDocument(store.text(for: hostPath)).settingAttachedViews(specs)
            store.edit(hostPath, text: updatedText)
        }
    }

    private func handleKanbanMove(path: String, to targetColumn: KanbanColumn, in view: SavedView) {
        let outcome = store.applyKanbanMove(path: path, to: targetColumn, in: view)
        switch outcome {
        case .moved:
            break
        case .movedButMatchedEarlierColumn(let actualColumnTitle):
            kanbanAlertTitle = "Note Updated"
            kanbanAlertMessage = "The note's properties were updated for \"\(targetColumn.trimmedTitle)\", but it still matches the earlier column \"\(actualColumnTitle)\" first."
        case .blockedLocked(let lockedBy):
            kanbanAlertTitle = "Note Is Locked"
            if let lockedBy, !lockedBy.isEmpty {
                kanbanAlertMessage = "This note is locked by \(lockedBy) and can't be moved until it is unlocked."
            } else {
                kanbanAlertMessage = "This note is locked and can't be moved until it is unlocked."
            }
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

    private func enableAppleCalendarMirror(view: SavedView, items: [WorkspaceCalendarItem]) {
        Task {
            do {
                try await store.appleCalendarMirror.enable(
                    view: view,
                    items: items,
                    groupID: store.groupID,
                    groupName: store.groupName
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

/// Shared WYSIWYG results presentation view used by both `SavedViewDetailView` and `WorkspaceSearchView`
/// so Todos, Calendar, Contacts, and Notes (list/cards) render with their real native views and layouts.
struct SavedViewResultsView<FilterBar: View>: View {
    @ObservedObject var store: WorkspaceStore
    var sync: WorkspaceSyncCoordinator?
    let activeView: SavedView
    let evaluation: SavedViewEvaluationResult
    let resolved: SavedViewStickyRetention.Resolved
    let hasActiveFilters: Bool
    @Binding var calendarLayout: CalendarViewLayout
    var calendarNewEventTrigger: Int = 0
    var editableTitle: SavedViewInlineTitle? = nil
    var emptyNotesTitle: String = "No Matching Notes"
    var emptyNotesSearchText: String? = nil
    var noteRowAccessibilityIDPrefix: String = "saved-view-note-"
    let onOpenPage: (String) -> Void
    var onOpenSubNote: ((PendingSubNote) -> Void)? = nil
    var onJumpToHome: () -> Void = {}
    var onOpenTagSearch: (String) -> Void = { _ in }
    var onMoveKanbanCard: ((String, KanbanColumn) -> Void)? = nil
    var onCreateKanbanCard: ((KanbanColumn, String, String, Bool) -> Void)? = nil
    var supportsKanbanSplitOpen: Bool = false
    var onToggleKanbanColumnFolded: ((String, Bool) -> Void)? = nil
    var onEditKanbanColumns: (() -> Void)? = nil
    var onEditKanbanFilters: (() -> Void)? = nil
    var showsFilterBar: Bool = false
    @ViewBuilder let filterBar: () -> FilterBar

    @State private var dummyNavPath: [WorkspaceDestination] = []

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
                    initialSortOption: Self.todoSortOption(for: activeView.sort),
                    todoLayout: activeView.todoLayout,
                    embeddedInSavedView: true,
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
                    onOpenPage: onOpenPage,
                    newEventTrigger: calendarNewEventTrigger,
                    defaultDestinationDirectory: Self.defaultCalendarDestinationDirectory(from: activeView.filter)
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
                    navPath: $dummyNavPath,
                    activeScope: .home,
                    onOpenTagSearch: onOpenTagSearch,
                    onOpenTreeSheet: nil,
                    embedInNavigationStack: false,
                    customTitle: activeView.title,
                    overrideContacts: resolved.entries,
                    nonMatchingPaths: resolved.nonMatchingEntryPaths,
                    embeddedInSavedView: true,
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
                editableTitle: editableTitle,
                showsFilterBar: showsFilterBar,
                hasActiveFilters: hasActiveFilters,
                isNoteLocked: { path in
                    NoteDocument(store.text(for: path)).isLocked
                },
                assigneeLabel: { entry in
                    Self.kanbanAssigneeLabel(for: entry, roster: store.roster)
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
                supportsSplitOpen: supportsKanbanSplitOpen,
                columnValidationIssues: KanbanColumnValidator.validate(
                    columns: activeView.effectiveKanbanConfig.columns,
                    against: activeView.filter
                ),
                onToggleColumnFolded: onToggleKanbanColumnFolded,
                onEditColumns: onEditKanbanColumns,
                onEditFilters: onEditKanbanFilters,
                filterBar: filterBar
            )
            .id(activeView.id)
        }
    }

    static func kanbanAssigneeLabel(
        for entry: WorkspaceEntrySummary,
        roster: HouseholdRoster?
    ) -> String? {
        for (key, value) in entry.frontmatterProperties where KanbanPropertyRule.isAssigneeKey(key) {
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            if let memberID = HouseholdMember.id(for: trimmed),
               let member = roster?.members.first(where: { $0.id == memberID }) {
                return member.name
            }
            let fallback = HouseholdMember.fallbackName(for: trimmed)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return fallback.isEmpty ? trimmed : fallback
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
        List {
            if let editableTitle {
                editableTitle
                    .listRowInsets(EdgeInsets(top: 4, leading: 20, bottom: 8, trailing: 20))
                    .listRowSeparator(.hidden)
            }
            if showsFilterBar {
                filterBar()
                    .listRowInsets(
                        editableTitle != nil
                            ? EdgeInsets(top: 2, leading: 20, bottom: 6, trailing: 20)
                            : EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16)
                    )
                    .listRowSeparator(.hidden)
            }
            if resolved.entries.isEmpty {
                emptyNotesView
                    .listRowSeparator(.hidden)
            } else {
                ForEach(resolved.entries) { entry in
                    let isNonMatching = resolved.nonMatchingEntryPaths.contains(entry.path.lowercased())
                    Button {
                        onOpenPage(entry.path)
                    } label: {
                        WorkspaceEntryRow(entry: entry)
                            .opacity(isNonMatching ? SavedViewStickyRetention.nonMatchingOpacity : 1.0)
                    }
                    .buttonStyle(.plain)
                    .accessibilityValue(isNonMatching ? "No longer matches filter" : "")
                    .accessibilityIdentifier("\(noteRowAccessibilityIDPrefix)\(entry.path)")
                }
            }
        }
        .listStyle(.plain)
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
                        .opacity(isNonMatching ? SavedViewStickyRetention.nonMatchingOpacity : 1.0)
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
                                Text(item.kind.badgeLabel)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                        }
                        .frame(minHeight: 44)
                        .opacity(isNonMatching ? SavedViewStickyRetention.nonMatchingOpacity : 1.0)
                    }
                    .buttonStyle(.plain)
                    .accessibilityValue(isNonMatching ? "No longer matches filter" : "")
                    .accessibilityIdentifier("\(noteRowAccessibilityIDPrefix)\(item.pagePath)")
                }
            }
        }
        .listStyle(.plain)
    }

    static func todoSortOption(for sort: SavedViewSort) -> TodoSortOption {
        switch sort.field {
        case .due: return .dueDate
        case .title: return .pageName
        case .matchingCount: return .mostTodos
        case .updatedAt, .createdAt:
            return sort.direction == .ascending ? .oldestFirst : .mostRecent
        }
    }

    static func defaultCalendarDestinationDirectory(from filter: FilterGroup) -> String {
        guard filter.match == .all else { return "" }
        let positivePathRules = filter.children.compactMap { node -> FilterRule? in
            guard case .rule(let rule) = node,
                  rule.field == .path,
                  rule.op == .equals || rule.op == .inList || rule.op == .startsWith
            else { return nil }
            return rule
        }
        guard positivePathRules.count == 1 else { return "" }
        let nonWhitespace = positivePathRules[0].value.listValue
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard nonWhitespace.count == 1 else { return "" }
        let trimmed = nonWhitespace[0].trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !trimmed.isEmpty else { return "" }
        return CalendarDestinationPickerModel.normalizeDestinationDirectory(trimmed) ?? ""
    }
}

struct SavedViewInlineTitle: View {
    @Binding var title: String
    let emoji: String?
    let onEditIcon: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            PageIconButton(text: emoji, minimumTapSize: 44, action: onEditIcon)
                .accessibilityLabel(emoji == nil ? "Add view icon" : "Change view icon")
                .accessibilityValue(emoji ?? "")
                .accessibilityIdentifier("saved-view-icon-button")

            TextField("Title", text: $title)
                .font(.largeTitle.bold())
                .foregroundStyle(.primary)
                .textFieldStyle(.plain)
                .submitLabel(.done)
                .accessibilityIdentifier("saved-view-title-field")
        }
    }
}

private struct SavedViewKanbanPresentationModifier: ViewModifier {
    @Binding var showingColumnsEditor: Bool
    @Binding var draftKanbanConfig: KanbanBoardConfig
    let viewFilter: FilterGroup
    let alertTitle: String
    @Binding var alertMessage: String?
    let onSaveKanbanConfig: (KanbanBoardConfig) -> Void

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: $showingColumnsEditor) {
                KanbanColumnsEditorSheet(config: draftKanbanConfig, viewFilter: viewFilter) { updatedConfig in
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
