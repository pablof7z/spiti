import SpitiPluginKit
import SwiftUI
import UIKit

struct LauncherView: View {
    let store: WorkspaceStore
    let pinStore: LauncherPinStore
    let historyStore: LauncherHistoryStore
    let activeFolder: String?
    let layoutScope: WorkspaceLayoutScope
    let layoutName: String
    let liveTargets: LauncherLiveTargetsSnapshot
    let isPresented: Bool
    @Binding var presentation: LauncherPresentationState
    let globalCommandsProvider: () -> [LauncherCommand]
    let scopedCommandsProvider: (CanonicalLogicalPath) -> [LauncherCommand]
    let resolveCommandForTarget: (_ target: CommandTarget) -> LauncherCommand?
    let onDispatch: @MainActor (LauncherDispatchRequest) async -> LauncherDispatchOutcome
    let onDismiss: () -> Void

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @ObservedObject private var keymap = KeymapStore.shared
    @ObservedObject private var composites = CompositeCommandRegistry.shared
    @State private var selectedItemID: LauncherItem.ID?
    @State private var keyboardScrollToken: Int = 0
    @State private var bindingEngine = CommandParameterBindingEngine()
    @State private var selectedPipeCommandID: String?

    private var isRefreshingSession: Bool { bindingEngine.isRefreshing }

    private var isEditingCommandText: Bool {
        presentation.commandSession?.isEditingTextParameter == true
    }

    private var completionRequest: CommandParameterBindingEngine.CompletionRequest? {
        guard let session = presentation.commandSession,
              case .parameterValue = session.mode,
              let parameter = session.activeParameter,
              parameter.kind != .text,
              parameter.semanticType != .disposition else { return nil }
        let scopePath = session.contextLogicalPath.map { CanonicalLogicalPath($0) } ?? presentation.pathScope
        return CommandParameterBindingEngine.CompletionRequest(
            sessionID: presentation.selectionToken,
            stepID: session.activeStep.id,
            commandID: session.activeStep.commandID,
            parameter: parameter,
            allowsFreeformPath: parameter.acceptsFreeformPath ?? true,
            scopePath: scopePath,
            query: query,
            arguments: session.activeStep.literalArguments
        )
    }

    private var sessionCompletions: [PluginCommandCompletion] {
        bindingEngine.completions(for: completionRequest)
    }

    private var isLoadingCompletions: Bool { bindingEngine.isLoading(completionRequest) }
    @State private var pinnedTargetsSnapshot: [CommandTarget]
    @State private var historySnapshot: [CommandTarget: LauncherHistoryEntry]
    @State private var cachedGlobalDescriptorsWithViews: [LauncherCommandDescriptor] = []
    @State private var cachedGlobalDescriptorsWithoutViews: [LauncherCommandDescriptor] = []
    @State private var cachedScopedDescriptors: [LauncherCommandDescriptor] = []
    @State private var cachedTargetDescriptors: [CommandTarget: LauncherCommandDescriptor] = [:]
    @State private var cachedActiveEntries: [WorkspaceEntrySummary] = []
    @State private var cachedVisibleParentScopes: Set<CanonicalLogicalPath> = []
    private struct ComposableCacheKey: Equatable {
        let selectionToken: UUID
        let revision: Int
        let logicalPath: String?
        let selection: PluginEditorSelection?
    }
    @State private var cachedComposableKey: ComposableCacheKey? = nil
    @State private var cachedComposableCommands: [ExecutableCommandDescriptor] = []
    @State private var cachedComposableCommandIDs: Set<String> = []
    private struct CommandsVersion: Equatable {
        let revision: Int
        let pipelines: [CommandPipeline]
        let scope: CanonicalLogicalPath?
        let showHiddenPaths: Bool
    }

    private struct FilterKey: Equatable {
        let tab: LauncherTab
        let pathScope: CanonicalLogicalPath?
        let query: String
    }

    private var filterKey: FilterKey {
        FilterKey(tab: presentation.tab, pathScope: presentation.pathScope, query: presentation.query)
    }

    @State private var cachedCommandsVersion: CommandsVersion? = nil
    @State private var urlFeedback: String?
    @State private var parentSelectionStack: [(itemID: LauncherItem.ID, previousTab: LauncherTab)] = []
    @State private var pendingRestoredSelectionID: LauncherItem.ID?
    @State private var rankedInput: LauncherInput?
    @State private var rankedItemsByTab: [LauncherTab: [LauncherItem]] = [:]
    @State private var rowDisplayCache = LauncherRowDisplayCache()

    // Inline hotkey capture & conflict state
    @State private var recordingTarget: CommandTarget?
    @State private var recordingTitle: String = ""
    @State private var recordingHint: String?
    @State private var pendingConflict: HotkeyConflictPrompt?
    @State private var isSearchFocused: Bool = true

    // Rename saved user command
    @State private var renamingPipeline: CommandPipeline? = nil
    @State private var renameCommandDraft: String = ""

    init(
        store: WorkspaceStore,
        pinStore: LauncherPinStore,
        historyStore: LauncherHistoryStore,
        activeFolder: String?,
        layoutScope: WorkspaceLayoutScope = .fullVault,
        layoutName: String = "Default",
        liveTargets: LauncherLiveTargetsSnapshot = .empty,
        isPresented: Bool = true,
        presentation: Binding<LauncherPresentationState>,
        globalCommandsProvider: @escaping () -> [LauncherCommand],
        scopedCommandsProvider: @escaping (CanonicalLogicalPath) -> [LauncherCommand],
        resolveCommandForTarget: @escaping (_ target: CommandTarget) -> LauncherCommand?,
        onDispatch: @escaping @MainActor (LauncherDispatchRequest) async -> LauncherDispatchOutcome,
        onDismiss: @escaping () -> Void
    ) {
        self.store = store
        self.pinStore = pinStore
        self.historyStore = historyStore
        self.activeFolder = activeFolder
        self.layoutScope = layoutScope
        self.layoutName = layoutName
        self.liveTargets = liveTargets
        self.isPresented = isPresented
        self._presentation = presentation
        self.globalCommandsProvider = globalCommandsProvider
        self.scopedCommandsProvider = scopedCommandsProvider
        self.resolveCommandForTarget = resolveCommandForTarget
        self.onDispatch = onDispatch
        self.onDismiss = onDismiss

        _pinnedTargetsSnapshot = State(initialValue: pinStore.pinnedTargets())
        _historySnapshot = State(initialValue: historyStore.allEntries())
    }

    private var selectedTab: LauncherTab {
        presentation.tab
    }

    private var query: String {
        presentation.query
    }

    private var queryBinding: Binding<String> {
        Binding(
            get: { presentation.query },
            set: { text in
                guard text != query else { return }
                urlFeedback = nil
                presentation.query = text
            }
        )
    }

    private var tabBinding: Binding<LauncherTab> {
        Binding(
            get: { presentation.tab },
            set: { selectTab($0) }
        )
    }

    private var activeScope: LauncherScope? {
        guard let pathScope = presentation.pathScope else { return nil }
        return LauncherRanker.scope(
            for: pathScope,
            entries: cachedActiveEntries.isEmpty ? store.index.entries.filter(\.isDiscoveryAdmitted) : cachedActiveEntries,
            pathCatalog: store.pathCatalog
        )
    }

    private var showsKeyboardHints: Bool {
        DevicePlatform.supportsHotkeysUI
    }

    private var activeLiveModifiers: NavigationModifiers {
        #if targetEnvironment(macCatalyst)
        MacKeyModifiers.state.liveModifiers
        #else
        []
        #endif
    }

    private var activeRankedItems: [LauncherItem] {
        rankedItems(for: selectedTab)
    }

    private func rankedItems(for tab: LauncherTab) -> [LauncherItem] {
        guard presentation.commandSession == nil, rankedInput?.text == query else { return [] }
        return rankedItemsByTab[tab] ?? []
    }

    private var selectedItem: LauncherItem? {
        let items = activeRankedItems
        if let selectedItemID, let match = items.first(where: { $0.id == selectedItemID }) {
            return match
        }
        return items.first
    }

    private var searchPlaceholder: String {
        if let session = presentation.commandSession {
            switch session.mode {
            case .parameterList:
                return ""
            case .pipeCommandPicker:
                return "Choose next command…"
            case .saveTitle:
                return session.resolvedTitle(catalog: store.commandCatalog, liveTargets: liveTargets)
            case .dispositionSplitSize(_, let direction, _):
                return direction.splitAxis == .vertical
                    ? "Choose width (e.g. 25%, 360px)…"
                    : "Choose height (e.g. 25%, 360px)…"
            case .parameterValue(let id, _):
                if let param = session.activeStep.resolvedSchema.parameter(id: id) {
                    if param.semanticType == .disposition {
                        return "Choose target…"
                    }
                    switch param.kind {
                    case .entity: return "Choose \(param.placeholder)…"
                    case .path: return "Choose \(param.placeholder)…"
                    case .text: return "Type \(param.placeholder)…"
                    }
                }
                return "Choose option…"
            }
        }
        if let scope = activeScope {
            let target = scope.breadcrumbs.last?.title ?? ""
            return selectedTab == .commands
                ? "Actions for \(target)…"
                : "Search or run in \(target)…"
        }
        switch selectedTab {
        case .pinned: return "Filter pinned…"
        case .recent: return "Search notes, commands, or actions…"
        case .commands: return "Type a command…"
        case .paths: return "Jump to or create a note…"
        }
    }

    var body: some View {
        let _ = store.assetRevisionTick
        let activeCommandSession = presentation.commandSession
        let activeItem = activeCommandSession == nil ? selectedItem : nil
        let sessionRows: [LauncherOptionRow] = {
            guard let session = activeCommandSession,
                  !session.isEditingTextParameter,
                  !session.isEditingSaveTitle,
                  !session.isPickingNextPipeCommand else {
                return []
            }
            return currentCommandOptionRows(for: session)
        }()
        let sessionCanPipe: Bool = activeCommandSession.map { canPipeNextStep($0) } ?? false

        VStack(spacing: 0) {
            searchHeader(sessionCanPipe: sessionCanPipe)
            Divider()
            resultsContainer(activeItemID: activeItem?.id, sessionRows: sessionRows)
            if let feedback = urlFeedback ?? invalidURLMessage {
                Text(feedback)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(8)
                    .accessibilityIdentifier("launcher-url-feedback")
            }
            if showsFooterBar {
                Divider()
                targetFooter(activeItem: activeItem, sessionRows: sessionRows, sessionCanPipe: sessionCanPipe)
            }
        }
        .background(Color(uiColor: .systemBackground))
        .background {
            if let activeTarget = recordingTarget {
                HotkeyCaptureView(
                    isActive: true,
                    onCapture: { result in
                        handleCapture(result, for: activeTarget)
                    },
                    onResign: {
                        if recordingTarget == activeTarget {
                            stopRecording()
                        }
                    }
                )
                .frame(width: 1, height: 1)
                .opacity(0.01)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
        }
        .alert(
            "Rename Command",
            isPresented: Binding(
                get: { renamingPipeline != nil },
                set: { if !$0 { renamingPipeline = nil } }
            )
        ) {
            TextField("Command name", text: $renameCommandDraft)
            Button("Save") {
                let trimmed = renameCommandDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty, let pipeline = renamingPipeline {
                    composites.rename(id: pipeline.id, title: trimmed)
                }
                renamingPipeline = nil
                isSearchFocused = true
            }
            Button("Cancel", role: .cancel) {
                renamingPipeline = nil
                isSearchFocused = true
            }
        }
        .onAppear {
            isSearchFocused = true
            if let session = presentation.commandSession {
                refreshComposableCommandsCacheIfNeeded(for: session)
                refreshAllSessionDynamicSchemas(for: session)
            } else {
                refreshTabs(resetSelection: true, recordPerf: false)
            }
            if LauncherPerfProbe.shared.isEnabled {
                LauncherPerfProbe.shared.markLauncherReady(entryCount: store.index.entries.filter(\.isDiscoveryAdmitted).count)
            }
        }
        .onDisappear {
            isSearchFocused = false
            bindingEngine.reset()
            stopRecording(restoreFocus: false)
        }
        .onChange(of: isPresented) { _, open in
            if !open {
                isSearchFocused = false
            }
        }
        .onChange(of: filterKey) { previous, current in
            if previous.query != current.query {
                urlFeedback = nil
                if let session = presentation.commandSession, session.isPickingNextPipeCommand {
                    let ranked = rankedPipeCommands(for: session)
                    if selectedPipeCommandID == nil || !ranked.contains(where: { $0.descriptor.id == selectedPipeCommandID }) {
                        selectedPipeCommandID = ranked.first?.descriptor.id
                    }
                }
            }
            if presentation.commandSession == nil {
                refreshTabs(resetSelection: true, recordPerf: true)
            }
        }
        .onChange(of: presentation.commandSession) { previous, current in
            urlFeedback = nil
            if let current {
                refreshComposableCommandsCacheIfNeeded(for: current)
            } else if previous != nil {
                refreshTabs(resetSelection: false)
            }
        }
        .onChange(of: presentation.selectionToken) { _, _ in
            bindingEngine.reset()
            cachedComposableKey = nil
            parentSelectionStack.removeAll()
            urlFeedback = nil
            isSearchFocused = true
            if let session = presentation.commandSession {
                refreshComposableCommandsCacheIfNeeded(for: session)
                refreshAllSessionDynamicSchemas(for: session)
            } else {
                refreshTabs(resetSelection: true)
            }
        }
        .onChange(of: store.showHiddenPaths) { _, _ in
            if presentation.commandSession == nil {
                refreshTabs(resetSelection: false)
            }
        }
        .onChange(of: store.revisionTick) { _, _ in
            if let session = presentation.commandSession {
                refreshComposableCommandsCacheIfNeeded(for: session)
            } else {
                refreshTabs(resetSelection: false)
            }
        }
        .onChange(of: composites.all) { _, _ in
            if presentation.commandSession == nil {
                refreshTabs(resetSelection: false)
            }
        }
        .task(id: completionRequest) {
            await bindingEngine.loadCompletions(completionRequest, catalog: store.commandCatalog) { completionRequest }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("launcher-modal")
    }

    private var isRootTabsActive: Bool {
        presentation.commandSession == nil
            && activeScope == nil
            && !LauncherRanker.parseCommandPrefix(query).isCommandMode
    }

    private var isCompactSwipePagerActive: Bool {
        horizontalSizeClass == .compact && isRootTabsActive
    }

    // MARK: - Ranking Refresh

    private func refreshTabs(resetSelection: Bool, recordPerf: Bool = false) {
        let probe = LauncherPerfProbe.shared
        let trackPerf = recordPerf && probe.isEnabled
        let handlerStartT = trackPerf ? CACurrentMediaTime() : 0
        let totalSignpost = trackPerf ? probe.signposter.beginInterval("refreshTabs") : nil
        let prepSignpost = trackPerf ? probe.signposter.beginInterval("refreshTabs.prep") : nil

        let scope = activeScope
        let commandsVersion = CommandsVersion(
            revision: store.revisionTick,
            pipelines: composites.all,
            scope: scope?.logicalPath,
            showHiddenPaths: store.showHiddenPaths
        )
        let activeEntries: [WorkspaceEntrySummary]
        let targetDescriptors: [CommandTarget: LauncherCommandDescriptor]
        let globalDescriptorsWithViews: [LauncherCommandDescriptor]
        let globalDescriptorsWithoutViews: [LauncherCommandDescriptor]
        let scopedDescriptors: [LauncherCommandDescriptor]

        if cachedCommandsVersion == commandsVersion {
            activeEntries = cachedActiveEntries
            targetDescriptors = cachedTargetDescriptors
            globalDescriptorsWithViews = cachedGlobalDescriptorsWithViews
            globalDescriptorsWithoutViews = cachedGlobalDescriptorsWithoutViews
            scopedDescriptors = cachedScopedDescriptors
        } else {
            let filtered = store.index.entries.filter(\.isDiscoveryAdmitted)
            let globalWithViews = globalCommandsProvider()

            let scopedCmds: [LauncherCommand]
            if let scopePath = scope?.logicalPath {
                scopedCmds = scopedCommandsProvider(scopePath)
            } else {
                scopedCmds = []
            }

            var commandsByTarget: [CommandTarget: LauncherCommand] = [:]
            for cmd in globalWithViews {
                commandsByTarget[cmd.target] = cmd
            }
            for cmd in scopedCmds {
                commandsByTarget[cmd.target] = cmd
            }
            let allTrackedTargets = Set(pinnedTargetsSnapshot).union(historySnapshot.keys)
            for target in allTrackedTargets where commandsByTarget[target] == nil {
                switch target {
                case .parameterizedCommand, .pipeline:
                    if let resolved = resolveCommandForTarget(target) {
                        commandsByTarget[target] = resolved
                    }
                case .command:
                    break
                }
            }

            let nextTargetDescriptors = commandsByTarget.mapValues { $0.descriptor }
            let nextGlobalWithViews = globalWithViews.map(\.descriptor)
            let nextGlobalWithoutViews = LauncherRanker.nonViewCommands(from: nextGlobalWithViews)
            let nextScoped = scopedCmds.map(\.descriptor)

            cachedActiveEntries = filtered
            cachedVisibleParentScopes = LauncherRanker.visibleParentScopes(
                from: filtered,
                includeHidden: store.showHiddenPaths,
                pathCatalog: store.pathCatalog
            )
            cachedTargetDescriptors = nextTargetDescriptors
            cachedGlobalDescriptorsWithViews = nextGlobalWithViews
            cachedGlobalDescriptorsWithoutViews = nextGlobalWithoutViews
            cachedScopedDescriptors = nextScoped
            cachedCommandsVersion = commandsVersion

            activeEntries = filtered
            targetDescriptors = nextTargetDescriptors
            globalDescriptorsWithViews = nextGlobalWithViews
            globalDescriptorsWithoutViews = nextGlobalWithoutViews
            scopedDescriptors = nextScoped
        }

        let input = LauncherRanker.resolveInput(query, resolveURL: resolveURL)
        let isCommandPrefix = input.mode == .command
        let tabsToRank: [LauncherTab] = (horizontalSizeClass == .compact && scope == nil && !isCommandPrefix)
            ? LauncherTab.allCases
            : [selectedTab]

        if let prepSignpost {
            probe.signposter.endInterval("refreshTabs.prep", prepSignpost)
        }
        let prepEndT = trackPerf ? CACurrentMediaTime() : 0
        let rankSignpost = trackPerf ? probe.signposter.beginInterval("LauncherRanker.rank") : nil

        var nextByTab: [LauncherTab: [LauncherItem]] = [:]
        for tab in tabsToRank {
            let globalsForTab = (tab == .commands || isCommandPrefix) ? globalDescriptorsWithViews : globalDescriptorsWithoutViews
            let ranked = LauncherRanker.rank(
                tab: tab,
                input: input,
                entries: activeEntries,
                pinnedTargets: pinnedTargetsSnapshot,
                history: historySnapshot,
                globalCommands: globalsForTab,
                scopedCommands: scopedDescriptors,
                resolvedKeyCommands: targetDescriptors,
                activeFolder: activeFolder,
                scope: scope?.logicalPath,
                limit: 50,
                includeHidden: store.showHiddenPaths,
                isHiddenFolder: { store.isHidden(in: $0) },
                pathCatalog: store.pathCatalog
            )
            nextByTab[tab] = applyLayoutScope(to: ranked)
        }
        let rankEndT = trackPerf ? CACurrentMediaTime() : 0
        if let rankSignpost {
            probe.signposter.endInterval("LauncherRanker.rank", rankSignpost)
        }

        rankedInput = input
        rankedItemsByTab = nextByTab

        let currentItems = nextByTab[selectedTab] ?? []
        if let restored = pendingRestoredSelectionID {
            pendingRestoredSelectionID = nil
            selectedItemID = LauncherSelection.resolve(currentID: restored, in: currentItems)
        } else if resetSelection {
            selectedItemID = currentItems.first?.id
        } else {
            selectedItemID = LauncherSelection.resolve(currentID: selectedItemID, in: currentItems)
        }

        if trackPerf {
            let handlerEndT = CACurrentMediaTime()
            if let totalSignpost {
                probe.signposter.endInterval("refreshTabs", totalSignpost)
            }
            probe.recordRefresh(
                queryLen: query.count,
                isCommandMode: isCommandPrefix,
                resultCount: currentItems.count,
                entryCount: activeEntries.count,
                handlerStartT: handlerStartT,
                handlerEndT: handlerEndT,
                prepMs: (prepEndT - handlerStartT) * 1000.0,
                rankMs: (rankEndT - prepEndT) * 1000.0
            )
        }
    }

    private func applyLayoutScope(to items: [LauncherItem]) -> [LauncherItem] {
        guard !layoutScope.isFullVault else { return items }
        return layoutScope.applySearchOrdering(
            items,
            optionalPathOf: { item in
                switch item.kind {
                case .note(let path, _, _):
                    return path
                case .folder(let path):
                    return path
                case .command:
                    return nil
                }
            },
            in: store.pathCatalog,
            strictOnly: true
        )
    }

    // MARK: - Header

    private var headerContextScrollTrigger: Int {
        var hasher = Hasher()
        hasher.combine(presentation.pathScope)
        hasher.combine(presentation.commandSession?.steps.count)
        hasher.combine(presentation.commandSession?.activeStepIndex)
        hasher.combine(presentation.commandSession?.mode)
        hasher.combine(presentation.commandSession?.activeStep.arguments.count)
        hasher.combine(presentation.defaultTarget)
        return hasher.finalize()
    }

    private func searchHeader(sessionCanPipe: Bool) -> some View {
        let activeCommandSession = presentation.commandSession
        let isImplicitParameterFilter = activeCommandSession?.mode == .parameterList && query.isEmpty
        return LauncherSearchHeaderView(
            hasActiveHeaderContext: presentation.hasActiveHeaderContext,
            isCommandSessionHeader: activeCommandSession != nil,
            isImplicitFilterHidden: isImplicitParameterFilter,
            showsBackButton: activeCommandSession != nil,
            scrollAnchorTrigger: headerContextScrollTrigger,
            selectedTab: selectedTab,
            query: queryBinding,
            placeholder: searchPlaceholder,
            isSearchFocused: $isSearchFocused,
            querySelection: presentation.querySelection,
            selectionToken: presentation.selectionToken,
            isEditingCompositionText: isEditingCommandText,
            isCompact: horizontalSizeClass == .compact,
            onSelectTab: { selectTab($0) },
            onMoveUp: { moveSelection(by: -1) },
            onMoveDown: { moveSelection(by: 1) },
            onTab: { completeSelectedItem(mode: .tab) },
            onShiftTab: { popScopeLevel() },
            onMoveRightAtEnd: { completeSelectedItem(mode: .rightArrow) },
            onMoveLeftAtStart: { popScopeLevel() },
            onBackspaceWhenEmpty: { popScopeLevel() },
            onPipe: { beginPipeSelection() },
            onSubmit: { submitSelectedItem() },
            onCommandSubmit: { submitCommandSessionWithCommandReturn() },
            onShiftSubmit: { submitTypedCreateIfPossible() },
            onDispositionSubmit: { disposition in
                let mods = keymap.navigationModifiers.modifiers(for: disposition) ?? []
                submitSelectedItem(explicitModifiers: mods)
            },
            onLauncherCommand: { commandID in
                handleLauncherScopedCommand(commandID)
            },
            onClearQuery: { presentation.query = "" },
            onTapBack: { popScopeLevel() },
            onClearContext: { clearAllHeaderContext() },
            onEscape: { handleEscape() },
            onCancel: dismissLauncher
        ) {
            if let session = activeCommandSession {
                commandSessionPreviewBar(session, canPipe: sessionCanPipe)
            } else {
                if let defaultTarget = presentation.defaultTarget {
                    LauncherDefaultTargetPill(
                        target: defaultTarget,
                        onClear: {
                            presentation.defaultTarget = nil
                            isSearchFocused = true
                        }
                    )

                    if activeScope != nil {
                        Image(systemName: "chevron.forward")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(.tertiary)
                            .accessibilityHidden(true)
                    }
                }
                if let scope = activeScope {
                    LauncherScopeBar(
                        scope: scope,
                        isActionsMode: selectedTab == .commands,
                        resolvedBreadcrumbs: resolvedBreadcrumbs(from: scope.breadcrumbs),
                        hasDescendants: cachedVisibleParentScopes.contains(scope.logicalPath),
                        onSelectIndex: { index in
                            if let truncated = scope.truncated(to: index) {
                                presentation.pathScope = truncated.logicalPath
                                if selectedTab == .commands {
                                    presentation.tab = .paths
                                }
                            } else {
                                presentation.pathScope = nil
                            }
                            isSearchFocused = true
                        }
                    )
                }
            }
        }
    }

    private func clearAllHeaderContext() {
        bindingEngine.reset()
        parentSelectionStack.removeAll()
        pendingRestoredSelectionID = nil
        presentation.commandSession = nil
        presentation.pathScope = nil
        presentation.defaultTarget = nil
        presentation.query = ""
        isSearchFocused = true
    }

    // MARK: - Unified Command Session (Options, Prompting, Dynamic Schemas & Piping)

    @ViewBuilder
    private func commandSessionPreviewBar(_ session: LauncherCommandSession, canPipe: Bool) -> some View {
        LauncherCommandPreviewBar(
            session: session,
            commandCatalog: store.commandCatalog,
            liveTargets: liveTargets,
            scrollAnchorTrigger: headerContextScrollTrigger,
            canPipe: canPipe,
            showsKeyboardHints: showsKeyboardHints,
            isCompact: horizontalSizeClass == .compact,
            isRefreshing: isRefreshingSession,
            onTapBack: { popScopeLevel() },
            onFocusSlot: { stepIndex, paramID in
                guard !isRefreshingSession else { return }
                var updated = session
                updated.activeStepIndex = stepIndex
                updated.mode = .parameterValue(parameterID: paramID, executeWhenReady: false)
                updated.selectedRowID = nil
                presentation.commandSession = updated
                if updated.isEditingTextParameter {
                    presentation.query = updated.activeStep.literalArguments[paramID]?.stringValue ?? ""
                } else {
                    presentation.query = ""
                }
                isSearchFocused = !updated.isEditingTextParameter
            },
            onBindOutput: { stepIndex, parameterID, binding in
                guard !isRefreshingSession else { return }
                var updated = session
                updated.activeStepIndex = stepIndex
                let effect = updated.activeStep.setBinding(binding, for: parameterID)
                updated.mode = .parameterList
                updated.selectedRowID = updated.parameterRowID(stepIndex: stepIndex, parameterID: parameterID)
                presentation.commandSession = updated
                presentation.query = ""
                if let selectorID = effect.refreshSelectorID {
                    refreshSessionDynamicSchemas(
                        step: updated.activeStep,
                        snapshot: updated.snapshot,
                        selectorIDs: [selectorID],
                        executeWhenReady: false
                    )
                }
                isSearchFocused = true
            },
            onBeginPipe: { _ = beginPipeSelection() },
            onRun: { runCommandSessionFromPrimaryAction() },
            onCancel: dismissLauncher
        )
    }

    private func composableCacheKey(for session: LauncherCommandSession) -> ComposableCacheKey {
        ComposableCacheKey(
            selectionToken: presentation.selectionToken,
            revision: store.revisionTick,
            logicalPath: session.snapshot?.logicalPath,
            selection: session.snapshot?.selection
        )
    }

    private func refreshComposableCommandsCacheIfNeeded(for session: LauncherCommandSession) {
        let key = composableCacheKey(for: session)
        guard cachedComposableKey != key else { return }
        let commands = fetchComposableCommands(for: session)
        cachedComposableCommands = commands
        cachedComposableCommandIDs = Set(commands.map(\.id))
        cachedComposableKey = key
    }

    private func fetchComposableCommands(for session: LauncherCommandSession) -> [ExecutableCommandDescriptor] {
        store.pluginHost.withCommandContext(path: session.snapshot?.logicalPath, selection: session.snapshot?.selection) {
            WorkspaceCommandRouter.shared.commandPipelineCatalog(pluginHost: store.pluginHost)
        }
    }

    private func composableCommands(for session: LauncherCommandSession) -> [ExecutableCommandDescriptor] {
        if cachedComposableKey == composableCacheKey(for: session) {
            return cachedComposableCommands
        }
        return fetchComposableCommands(for: session)
    }

    private func composableCommandIDs(for session: LauncherCommandSession) -> Set<String> {
        if cachedComposableKey == composableCacheKey(for: session) {
            return cachedComposableCommandIDs
        }
        return Set(fetchComposableCommands(for: session).map(\.id))
    }

    private func canPipeNextStep(_ session: LauncherCommandSession) -> Bool {
        guard !isRefreshingSession else { return false }
        let eligible = composableCommandIDs(for: session)
        if session.canPipeNextStep(eligibleCommandIDs: eligible) {
            return true
        }
        guard case .parameterValue(let paramID, _) = session.mode,
              let param = session.activeParameter,
              param.kind == .text,
              param.semanticType != .disposition else {
            return false
        }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty || param.isOptional else { return false }
        var probe = session
        if !trimmed.isEmpty {
            probe.activeStep.setLiteral(.string(trimmed), for: paramID)
        }
        probe.mode = .parameterList
        return probe.canPipeNextStep(eligibleCommandIDs: eligible)
    }

    private func beginPipeSelection() -> Bool {
        guard !isRefreshingSession else { return false }
        let applyPipe: (LauncherCommandSession) -> Bool = { session in
            refreshComposableCommandsCacheIfNeeded(for: session)
            presentation.commandSession = session
            presentation.query = ""
            selectedPipeCommandID = rankedPipeCommands(for: session).first?.descriptor.id
            isSearchFocused = true
            return true
        }
        if var session = presentation.commandSession {
            refreshComposableCommandsCacheIfNeeded(for: session)
            if case .parameterValue(let paramID, _) = session.mode,
               let param = session.activeParameter,
               param.kind == .text,
               param.semanticType != .disposition {
                let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty || param.isOptional else { return false }
                if !trimmed.isEmpty {
                    session.activeStep.setLiteral(.string(trimmed), for: paramID)
                }
                session.mode = .parameterList
            }
            let eligible = composableCommandIDs(for: session)
            guard let piped = LauncherCommandSession.startingPipe(from: session, eligibleCommandIDs: eligible) else {
                return false
            }
            return applyPipe(piped)
        }
        let snapshot = presentation.invocationSnapshot
        let catalog = store.pluginHost.withCommandContext(path: snapshot?.logicalPath, selection: snapshot?.selection) {
            WorkspaceCommandRouter.shared.commandPipelineCatalog(pluginHost: store.pluginHost)
        }
        guard selectedTab == .commands || LauncherRanker.parseCommandPrefix(query).isCommandMode,
              let target = selectedItem?.target,
              let session = LauncherCommandSession.startingPipe(fromTarget: target, catalog: catalog, snapshot: snapshot) else {
            return false
        }
        return applyPipe(session)
    }

    private func saveableCommands(for snapshot: CommandPipelineRunner.SnapshotContext?) -> [ExecutableCommandDescriptor] {
        store.pluginHost.withCommandContext(path: snapshot?.logicalPath, selection: snapshot?.selection) {
            WorkspaceCommandRouter.shared.saveableCommandCatalog(pluginHost: store.pluginHost)
        }
    }

    private func rankedPipeCommands(for session: LauncherCommandSession) -> [(descriptor: ExecutableCommandDescriptor, autoMatchCount: Int)] {
        PipelineCommandChooser.rankPipeCandidates(
            composableCommands(for: session),
            upstreamFields: session.upstreamFields(before: session.steps.count),
            query: query
        )
    }

    private func selectPipeCommand(_ descriptor: ExecutableCommandDescriptor) {
        guard !isRefreshingSession, var session = presentation.commandSession, session.isPickingNextPipeCommand else { return }
        session.appendPipedCommand(descriptor)
        selectedPipeCommandID = nil
        presentation.commandSession = session
        presentation.query = ""
        refreshSessionDynamicSchemas(
            step: session.activeStep,
            snapshot: session.snapshot,
            selectorIDs: nil,
            executeWhenReady: false
        )
        isSearchFocused = !session.isEditingTextParameter
    }

    private func refreshAllSessionDynamicSchemas(for session: LauncherCommandSession) {
        for step in session.steps where !step.pluginDynamicSelectorIDs.isEmpty {
            refreshSessionDynamicSchemas(
                step: step,
                snapshot: session.snapshot,
                selectorIDs: nil,
                executeWhenReady: false
            )
        }
    }

    private func refreshSessionDynamicSchemas(
        step: CommandBindingStep,
        snapshot: CommandPipelineRunner.SnapshotContext?,
        selectorIDs: [String]?,
        executeWhenReady: Bool,
        explicitModifiers: NavigationModifiers? = nil
    ) {
        let stepID = step.id
        let originToken = presentation.selectionToken
        bindingEngine.refreshDynamicSchemas(
            for: step,
            selectorIDs: selectorIDs,
            catalog: store.commandCatalog,
            snapshot: snapshot,
            isCurrent: {
                presentation.selectionToken == originToken
                    && presentation.commandSession?.steps.contains(where: { $0.id == stepID }) == true
            },
            onGroup: { selectorID, group in
                guard var live = presentation.commandSession,
                      let idx = live.steps.firstIndex(where: { $0.id == stepID }) else { return }
                live.steps[idx].applyDynamicGroup(group, forSelectorID: selectorID)
                presentation.commandSession = live
            },
            onAllSettled: {
                guard executeWhenReady, var live = presentation.commandSession else { return }
                if live.prepareForExecution() {
                    executeCommandSession(live, explicitModifiers: explicitModifiers)
                } else {
                    presentation.commandSession = live
                    presentation.query = ""
                    isSearchFocused = !live.isEditingTextParameter
                }
            }
        )
    }

    @ViewBuilder
    private func commandSessionResultsView(
        _ session: LauncherCommandSession,
        rows: [LauncherOptionRow]
    ) -> some View {
        if session.isPickingNextPipeCommand {
            LauncherPipePickerListView(
                ranked: rankedPipeCommands(for: session),
                selection: $selectedPipeCommandID,
                scrollToken: keyboardScrollToken,
                onSelectCommand: selectPipeCommand
            )
        } else if session.isEditingTextParameter, let activeParam = session.activeParameter {
            CompositionPromptTextView(
                text: queryBinding,
                placeholder: activeParam.placeholder,
                focusToken: session.activeStepIndex,
                onSubmit: {
                    commitCommandSessionTextParameter(allowExecute: true, forceExecute: false)
                },
                onCommandSubmit: {
                    commitCommandSessionTextParameter(allowExecute: true, forceExecute: true)
                },
                onCommitWithoutExecuting: {
                    commitCommandSessionTextParameter(allowExecute: false, forceExecute: false)
                },
                onBackspaceWhenEmpty: {
                    popScopeLevel()
                },
                onCancel: handleEscape,
                onLauncherCommand: { commandID in
                    handleLauncherScopedCommand(commandID)
                }
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            #if !targetEnvironment(macCatalyst)
            .safeAreaInset(edge: .bottom, alignment: .leading) {
                Button("Continue") {
                    commitCommandSessionTextParameter(allowExecute: true, forceExecute: false)
                }
                .buttonStyle(.borderedProminent)
                .tint(Color.spitiAccent)
                .disabled(isRefreshingSession || (!activeParam.isOptional && query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
                .padding(12)
                .accessibilityIdentifier("launcher-composition-submit")
            }
            #endif
            .onAppear {
                isSearchFocused = false
            }
            .onChange(of: session.mode) { _, _ in
                if session.isEditingTextParameter {
                    isSearchFocused = false
                }
            }
        } else {
            LauncherCommandOptionsListView(
                session: session,
                rows: rows,
                selectedRowID: session.selectedRowID ?? rows.first?.id,
                isLoadingCompletions: isLoadingCompletions,
                onSelectRow: { row in
                    applyCommandOptionRow(row, activation: .select)
                },
                onDrillInRow: { row in
                    applyCommandOptionRow(row, activation: .drillIn)
                }
            )
        }
    }

    private func recordSessionUse(_ session: LauncherCommandSession) {
        if let target = session.reusableTarget {
            historyStore.recordUse(target: target)
        } else if session.steps.count == 1 {
            historyStore.recordUse(target: store.commandCatalog.reusableTarget(for: session.baseTarget))
        }
    }

    // MARK: - Results Container

    @ViewBuilder
    private func resultsContainer(
        activeItemID: LauncherItem.ID?,
        sessionRows: [LauncherOptionRow]
    ) -> some View {
        if let session = presentation.commandSession {
            commandSessionResultsView(session, rows: sessionRows)
        } else if isCompactSwipePagerActive {
            TabView(selection: tabBinding) {
                ForEach(LauncherTab.allCases) { pageTab in
                    resultsList(
                        tab: pageTab,
                        items: rankedItems(for: pageTab),
                        activeItemID: pageTab == selectedTab ? activeItemID : nil
                    )
                    .tag(pageTab)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
        } else {
            resultsList(
                tab: selectedTab,
                items: activeRankedItems,
                activeItemID: activeItemID
            )
        }
    }

    private func resultsList(tab: LauncherTab, items: [LauncherItem], activeItemID: LauncherItem.ID?) -> some View {
        ScrollViewReader { proxy in
            if items.isEmpty {
                ScrollView {
                    emptyStateView(for: tab)
                        .padding(.vertical, 32)
                        .frame(maxWidth: .infinity)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                let currentScope = activeScope
                let isScoped = currentScope != nil
                let liveMods = activeLiveModifiers
                let navModifierMap = keymap.navigationModifiers
                List {
                    ForEach(items) { item in
                        let isRecordingItem = (recordingTarget != nil && item.target == recordingTarget)
                        let relativeCrumbs = LauncherRanker.relativeBreadcrumbs(for: item, in: currentScope)
                        let feedforward = WorkspaceNavigationPolicy.feedforwardSuffix(
                            for: item.openTargetCapabilities(catalog: store.commandCatalog),
                            surface: .launcher,
                            modifiers: liveMods,
                            modifierMap: navModifierMap
                        )
                        LauncherRowView(
                            item: item,
                            icon: resolvedIcon(for: item),
                            boundTargetIcon: resolvedTargetIcon(for: item.boundTarget),
                            breadcrumbs: resolvedBreadcrumbs(from: relativeCrumbs),
                            isScoped: isScoped,
                            showsKeyboardHints: showsKeyboardHints,
                            feedforwardSuffix: feedforward,
                            shortcutText: showsKeyboardHints ? item.target.flatMap { keymap.displayString(for: $0) } : nil,
                            shortcutAccessibilityLabel: showsKeyboardHints ? item.target.flatMap { keymap.binding(for: $0)?.accessibilityLabel } : nil,
                            isRecordingHotkey: isRecordingItem,
                            recordingHint: isRecordingItem ? recordingHint : nil,
                            isSelected: showsKeyboardHints && item.id == activeItemID,
                            onSelect: {
                                selectedItemID = item.id
                                activate(item)
                            },
                            onTogglePin: {
                                togglePin(for: item)
                            },
                            onStartRecordHotkey: {
                                startRecording(for: item)
                            },
                            onClearHotkey: {
                                if let target = item.target {
                                    keymap.setBinding(nil, for: target)
                                }
                            },
                            onRenameSavedCommand: savedCommandRenameHandler(for: item),
                            onDeleteSavedCommand: savedCommandDeleteHandler(for: item)
                        )
                        .id(item.id)
                        .listRowInsets(EdgeInsets(top: 1, leading: 8, bottom: 1, trailing: 8))
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .environment(\.defaultMinListRowHeight, 1)
                .contentMargins(.vertical, 6, for: .scrollContent)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .transaction { $0.animation = nil }
                .onChange(of: keyboardScrollToken) { _, _ in
                    guard let activeItemID else { return }
                    proxy.scrollTo(activeItemID, anchor: .center)
                }
            }
        }
    }

    private var invalidURLMessage: String? {
        guard presentation.commandSession == nil, rankedInput?.text == query,
              rankedInput?.mode == .invalidURL else { return nil }
        return String(localized: "This URL can’t be opened")
    }

    @ViewBuilder
    private func emptyStateView(for tab: LauncherTab) -> some View {
        if invalidURLMessage == nil {
            if activeScope != nil && selectedTab == .commands {
                ContentUnavailableView(
                    "No Matching Actions",
                    systemImage: "bolt",
                    description: Text("Try a different search term.")
                )
            } else {
                switch tab {
                case .pinned:
                    let descriptionText: String = {
                        if showsKeyboardHints {
                            if let pinHint = keymap.displayString(forCommandID: CommandID.launcherTogglePin) {
                                return "Press \(pinHint) on any note, command, or action to pin it here."
                            }
                            return "Click the pin button on any note, command, or action to pin it here."
                        }
                        return "Tap the pin button on any note, command, or action to pin it here."
                    }()
                    ContentUnavailableView(
                        query.isEmpty ? "No Pinned Items" : "No Matching Pinned Items",
                        systemImage: "pin",
                        description: Text(descriptionText)
                    )
                case .commands:
                    ContentUnavailableView(
                        "No Matching Commands",
                        systemImage: "command",
                        description: Text("Try a different search term.")
                    )
                case .recent, .paths:
                    ContentUnavailableView(
                        "No Results",
                        systemImage: "doc.text",
                        description: Text(showsKeyboardHints ? "Type a name and press Return to create a note." : "Type a name to create a note.")
                    )
                }
            }
        }
    }

    // MARK: - Footer (Inline Conflict Confirmation & Action Hints)

    private var showsFooterBar: Bool {
        pendingConflict != nil
            || recordingTarget != nil
            || (showsKeyboardHints && (isEditingCommandText || horizontalSizeClass != .compact))
    }

    @ViewBuilder
    private func targetFooter(
        activeItem: LauncherItem?,
        sessionRows: [LauncherOptionRow],
        sessionCanPipe: Bool
    ) -> some View {
        if let conflict = pendingConflict {
            HStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(Color.orange)
                Text(conflict.message)
                    .font(.caption)
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                Spacer(minLength: 8)
                if conflict.conflict.canReplace {
                    Button("Replace") {
                        keymap.replaceBinding(conflict.binding, for: conflict.target, title: conflict.targetTitle)
                        pendingConflict = nil
                        isSearchFocused = true
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Color.spitiAccent)
                    .controlSize(.small)
                    .accessibilityIdentifier("launcher-conflict-replace")
                }
                Button("Cancel") {
                    pendingConflict = nil
                    isSearchFocused = true
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .accessibilityIdentifier("launcher-conflict-cancel")
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .background(Color(uiColor: .secondarySystemGroupedBackground))
            .accessibilityIdentifier("launcher-conflict-bar")
        } else if let session = presentation.commandSession {
            commandSessionFooter(session, rows: sessionRows, canPipe: sessionCanPipe)
        } else {
            HStack(spacing: 12) {
                if recordingTarget != nil {
                    Text(recordingHint ?? "Press a shortcut · ⌫ clear · Esc cancel")
                        .font(.caption)
                        .foregroundStyle(recordingHint == nil ? Color.primary : Color.orange)
                        .fontWeight(.medium)
                        .accessibilityIdentifier("launcher-footer-recording")
                } else if let activeItem,
                          let suffix = WorkspaceNavigationPolicy.feedforwardSuffix(
                              for: activeItem.openTargetCapabilities(catalog: store.commandCatalog),
                              surface: .launcher,
                              modifiers: activeLiveModifiers,
                              modifierMap: keymap.navigationModifiers
                          ) {
                    HStack(spacing: 5) {
                        Text("\(activeLiveModifiers.displaySymbols)↩")
                            .font(.caption.weight(.semibold).monospaced())
                            .foregroundStyle(.primary)
                        Text("\(activeItem.footerVerb.capitalized) \(suffix)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .accessibilityIdentifier("launcher-footer-feedforward")
                }

                Spacer(minLength: 8)

                if horizontalSizeClass != .compact && recordingTarget == nil {
                    HStack(spacing: 10) {
                        if let activeItem,
                           let tabHint = LauncherRanker.tabHintLabel(
                               for: activeItem,
                               currentScope: activeScope,
                               visibleParentScopes: cachedVisibleParentScopes,
                               pathCatalog: store.pathCatalog
                           ) {
                            keyHint("Tab", label: tabHint)
                        }
                        if let pinHint = keymap.displayString(forCommandID: CommandID.launcherTogglePin) {
                            keyHint(pinHint, label: "pin")
                        }
                        if let recordHint = keymap.displayString(forCommandID: CommandID.launcherRecordHotkey) {
                            keyHint(recordHint, label: "hotkey")
                        }
                    }
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(Color(uiColor: .secondarySystemGroupedBackground))
        }
    }

    @ViewBuilder
    private func commandSessionFooter(
        _ session: LauncherCommandSession,
        rows: [LauncherOptionRow],
        canPipe: Bool
    ) -> some View {
        let verb = session.primaryActionTitle
        let selectedRow = rows.first(where: { $0.id == session.selectedRowID }) ?? rows.first

        HStack(spacing: 12) {
            if recordingTarget != nil {
                Text(recordingHint ?? "Press a shortcut · ⌫ clear · Esc cancel")
                    .font(.caption)
                    .foregroundStyle(recordingHint == nil ? Color.primary : Color.orange)
                    .fontWeight(.medium)
                    .accessibilityIdentifier("launcher-footer-recording")
            } else {
                HStack(spacing: 12) {
                    switch session.mode {
                    case .parameterList:
                        if let selectedRow {
                            keyHint("↩", label: selectedRow.kind == .saveAsCommand ? "Save" : "Edit")
                        } else {
                            keyHint("↩", label: verb)
                        }
                        keyHint("⌘↩", label: verb)
                        keyHint("Esc", label: "Back")

                    case .parameterValue(_, let executeWhenReady):
                        if session.isEditingTextParameter {
                            keyHint("↩", label: executeWhenReady ? verb : "Apply")
                            if !executeWhenReady {
                                keyHint("⌘↩", label: verb)
                            }
                            keyHint("⇧↩", label: "New line")
                            keyHint("Esc", label: "Back")
                        } else {
                            keyHint("↩", label: executeWhenReady ? verb : "Select")
                            if selectedRow?.hasChildren == true {
                                keyHint("→", label: "Size")
                            }
                            if !executeWhenReady {
                                keyHint("⌘↩", label: verb)
                            }
                            keyHint("Esc", label: "Back")
                        }

                    case .dispositionSplitSize(_, _, let executeWhenReady):
                        keyHint("↩", label: executeWhenReady ? verb : "Select")
                        if !executeWhenReady {
                            keyHint("⌘↩", label: verb)
                        }
                        keyHint("Esc", label: "Back")

                    case .saveTitle:
                        keyHint("↩", label: "Save")
                        keyHint("Esc", label: "Back")

                    case .pipeCommandPicker:
                        keyHint("↩", label: "Add step")
                        keyHint("Esc", label: "Back")
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier(
                    session.isEditingTextParameter
                        ? "launcher-footer-composition-text"
                        : "launcher-footer-command-session"
                )
            }

            Spacer(minLength: 8)

            if horizontalSizeClass != .compact && recordingTarget == nil {
                HStack(spacing: 10) {
                    if canPipe {
                        keyHint("|", label: "pipe")
                    }
                    if session.savedPipelineID != nil,
                       let pinHint = keymap.displayString(forCommandID: CommandID.launcherTogglePin) {
                        keyHint(pinHint, label: "pin")
                    }
                    if session.savedPipelineID != nil,
                       let recordHint = keymap.displayString(forCommandID: CommandID.launcherRecordHotkey) {
                        keyHint(recordHint, label: "hotkey")
                    }
                }
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Color(uiColor: .secondarySystemGroupedBackground))
    }

    private func keyHint(_ key: String, label: String) -> some View {
        HStack(spacing: 3) {
            Text(key)
                .fontWeight(.semibold)
            Text(label)
        }
    }

    // MARK: - Inline Hotkey Capture

    private func startRecording(for item: LauncherItem) {
        guard let rawTarget = item.target else { return }
        let target = store.commandCatalog.reusableTarget(for: rawTarget)
        pendingConflict = nil
        recordingHint = nil
        recordingTitle = item.displayTitle
        recordingTarget = target
        isSearchFocused = false
        keymap.isRecording = true
    }

    private func stopRecording(restoreFocus: Bool = true) {
        recordingHint = nil
        recordingTarget = nil
        keymap.isRecording = false
        if restoreFocus {
            isSearchFocused = true
        }
    }

    private func handleCapture(_ result: HotkeyCaptureResult, for target: CommandTarget) {
        switch result {
        case .cancel:
            stopRecording(restoreFocus: true)
        case .clear:
            keymap.setBinding(nil, for: target)
            stopRecording(restoreFocus: true)
        case .missingModifier:
            recordingHint = "Include ⌘, ⌥, or ⌃"
        case .captured(let binding):
            let capturedTitle = recordingTitle
            stopRecording(restoreFocus: false)
            if let conflict = keymap.conflict(for: binding, assigningTo: target) {
                pendingConflict = HotkeyConflictPrompt(
                    target: target,
                    targetTitle: capturedTitle,
                    binding: binding,
                    conflict: conflict
                )
            } else {
                keymap.setBinding(binding, for: target, title: capturedTitle)
                isSearchFocused = true
            }
        }
    }

    // MARK: - Saved User Commands (Rename & Delete)

    private func savedCommandRenameHandler(for item: LauncherItem) -> (() -> Void)? {
        guard case .pipeline(let id) = item.target,
              let pipeline = composites.pipeline(id: id) else { return nil }
        return {
            stopRecording(restoreFocus: false)
            renameCommandDraft = pipeline.title
            renamingPipeline = pipeline
        }
    }

    private func savedCommandDeleteHandler(for item: LauncherItem) -> (() -> Void)? {
        guard case .pipeline(let id) = item.target else { return nil }
        return {
            if recordingTarget == item.target { stopRecording(restoreFocus: false) }
            composites.delete(id: id)
        }
    }

    // MARK: - Actions & Navigation

    private func handleLauncherScopedCommand(_ commandID: String) {
        if let session = presentation.commandSession {
            guard let target = session.reusableTarget else { return }
            let label = session.resolvedTitle(catalog: store.commandCatalog, liveTargets: liveTargets)
            switch commandID {
            case CommandID.launcherTogglePin:
                pinStore.togglePin(target)
                pinnedTargetsSnapshot = pinStore.pinnedTargets()
            case CommandID.launcherRecordHotkey:
                recordingTarget = target
                recordingTitle = label
                recordingHint = nil
                isSearchFocused = false
                keymap.isRecording = true
            default:
                break
            }
            return
        }
        switch commandID {
        case CommandID.launcherTogglePin:
            togglePinOnSelectedItem()
        case CommandID.launcherRecordHotkey:
            if let item = selectedItem, item.target != nil {
                startRecording(for: item)
            }
        default:
            break
        }
    }

    private func handleEscape() {
        if presentation.commandSession != nil {
            popScopeLevel()
        } else {
            dismissLauncher()
        }
    }

    private func dismissLauncher() {
        isSearchFocused = false
        onDismiss()
    }

    private func selectTab(_ tab: LauncherTab) {
        guard isPresented, presentation.commandSession == nil else { return }
        let current = activeScope
        let hasDescendants = current.map { cachedVisibleParentScopes.contains($0.logicalPath) } ?? false
        let resolved = LauncherScope.resolvedState(
            forSwitchingTo: tab,
            currentTab: selectedTab,
            currentScope: current,
            hasVisibleDescendants: hasDescendants
        )
        let nextPathScope = resolved.scope?.logicalPath
        guard presentation.tab != resolved.tab || presentation.pathScope != nextPathScope else { return }
        var next = presentation
        next.pathScope = nextPathScope
        next.tab = resolved.tab
        presentation = next
    }

    private func moveSelection(by delta: Int) {
        if var session = presentation.commandSession {
            if session.isPickingNextPipeCommand {
                let ids = rankedPipeCommands(for: session).map(\.descriptor.id)
                selectedPipeCommandID = offsetSelection(selectedPipeCommandID, by: delta, in: ids)
            } else {
                let ids = currentCommandOptionRows(for: session).map(\.id)
                session.selectedRowID = offsetSelection(session.selectedRowID ?? ids.first, by: delta, in: ids)
                presentation.commandSession = session
            }
            keyboardScrollToken &+= 1
            return
        }
        selectedItemID = LauncherSelection.moved(from: selectedItemID, by: delta, in: activeRankedItems)
        keyboardScrollToken &+= 1
    }

    private func offsetSelection(_ selection: String?, by delta: Int, in ids: [String]) -> String? {
        guard let selection, let index = ids.firstIndex(of: selection) else { return ids.first }
        return ids[(index + delta + ids.count) % ids.count]
    }

    private func completeSelectedItem(mode: LauncherDrillMode = .tab) {
        if presentation.commandSession != nil {
            activateSelectedCommandOption(via: .drillIn)
            return
        }
        guard let item = selectedItem else { return }
        let requiresPrompting = item.target.map { store.commandCatalog.requiresPrompting(for: $0) } ?? false
        if item.isCommand, (mode == .rightArrow || !requiresPrompting), openCommandSessionIfSupported(for: item) {
            return
        }
        switch LauncherRanker.tabTransition(
            for: item,
            currentScope: activeScope,
            isParameterizedCommand: requiresPrompting,
            visibleParentScopes: cachedVisibleParentScopes,
            pathCatalog: store.pathCatalog,
            mode: mode
        ) {
        case .composeCommand:
            activate(item)
        case .enterSubtree(let logicalPath):
            parentSelectionStack.append((item.id, selectedTab))
            presentation.pathScope = logicalPath
            if presentation.tab == .commands {
                presentation.tab = .paths
            }
            presentation.query = ""
        case .lockTargetActions(let logicalPath):
            parentSelectionStack.append((item.id, selectedTab))
            presentation.pathScope = logicalPath
            presentation.tab = .commands
            presentation.query = ""
        case .fillQuery(let title):
            presentation.query = title
        case .none:
            break
        }
    }

    private func popScopeLevel() {
        if isRefreshingSession {
            bindingEngine.reset()
        }
        let hadScope = activeScope != nil
        let outcome = presentation.popTopContext(
            activeScope: activeScope,
            hasVisibleDescendants: activeScope.map { cachedVisibleParentScopes.contains($0.logicalPath) } ?? false
        )
        switch outcome {
        case .stayedInCommandSession:
            isSearchFocused = !(presentation.commandSession?.isEditingTextParameter == true)
        case .exitedCommandSession(let parentItemID):
            bindingEngine.reset()
            isSearchFocused = true
            if let parentItemID {
                pendingRestoredSelectionID = parentItemID
                selectedItemID = parentItemID
            }
        case .poppedScope:
            if hadScope, let restored = parentSelectionStack.popLast() {
                if presentation.pathScope == nil {
                    presentation.tab = restored.previousTab
                }
                pendingRestoredSelectionID = restored.itemID
                selectedItemID = restored.itemID
            }
        case .clearedDefaultTarget, .noop:
            break
        }
    }

    // MARK: - Unified Command Session Drill-Down & Execution

    private func currentCommandOptionRows(for session: LauncherCommandSession) -> [LauncherOptionRow] {
        session.rows(
            query: query,
            catalog: store.commandCatalog,
            completions: sessionCompletions,
            liveTargets: liveTargets
        )
    }

    private func openCommandSessionIfSupported(for item: LauncherItem) -> Bool {
        guard case .command(let descriptor) = item.kind else { return false }
        let snapshot = presentation.invocationSnapshot

        if case .pipeline(let pipelineID) = descriptor.target {
            guard let pipeline = composites.pipeline(id: pipelineID), !pipeline.steps.isEmpty else {
                return false
            }
            let saveable = saveableCommands(for: snapshot)
            let byID = Dictionary(saveable.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            let steps: [CommandBindingStep] = pipeline.steps.map { step in
                let desc = byID[step.commandID] ?? store.commandCatalog.command(id: step.commandID)
                let baseParams = store.commandCatalog.parameters(
                    forCommandID: step.commandID,
                    boundArguments: step.literalArguments
                )
                let resolvedParams = baseParams.isEmpty ? (desc?.parameters ?? []) : baseParams
                return CommandBindingStep(
                    id: step.id,
                    commandID: step.commandID,
                    title: desc?.title ?? CommandRegistry.builtInsByID[step.commandID]?.title ?? step.commandID,
                    systemImage: desc?.systemImage ?? "command",
                    footerVerb: descriptor.footerVerb,
                    parameterSummary: desc?.parameterSummary,
                    baseParameters: resolvedParams,
                    outputFields: desc?.outputFields ?? [],
                    arguments: step.arguments
                )
            }
            guard !steps.allSatisfy(\.baseParameters.isEmpty) else { return false }
            let session = LauncherCommandSession(
                steps: steps,
                activeStepIndex: 0,
                mode: .parameterList,
                baseTarget: .pipeline(id: pipeline.id),
                parentLauncherItemID: item.id,
                savedPipelineID: pipeline.id,
                savedPipelineTitle: pipeline.title,
                canSaveAsCommand: true,
                snapshot: snapshot
            )
            refreshComposableCommandsCacheIfNeeded(for: session)
            presentation.commandSession = session
            presentation.query = ""
            refreshAllSessionDynamicSchemas(for: session)
            return true
        }

        let (canonicalID, initialBoundArgs): (String, [String: CommandValue]) = {
            switch descriptor.target {
            case .command(let id): return (id, [:])
            case .parameterizedCommand(let id, let bound): return (id, bound)
            case .pipeline: return ("", [:])
            }
        }()
        let parameters = store.commandCatalog.parameters(
            forCommandID: canonicalID,
            boundArguments: initialBoundArgs
        )
        guard LauncherCommandSession.supportsOptions(parameters: parameters) else {
            return false
        }

        let boundArgs = presentation.applyingDefaultTarget(to: initialBoundArgs, parameters: parameters)
        let normalizedID = CommandID.normalize(canonicalID)
        let saveableIDs = Set(saveableCommands(for: snapshot).map(\.id))
        let canSaveAsCommand = saveableIDs.contains(normalizedID)
        let execDesc = store.commandCatalog.command(id: canonicalID)

        let session = LauncherCommandSession(
            commandID: canonicalID,
            title: descriptor.title,
            systemImage: descriptor.systemImage,
            footerVerb: descriptor.footerVerb,
            parameterSummary: execDesc?.parameterSummary,
            baseTarget: descriptor.target,
            parameters: parameters,
            outputFields: execDesc?.outputFields ?? [],
            boundArguments: boundArgs,
            mode: .parameterList,
            parentLauncherItemID: item.id,
            canSaveAsCommand: canSaveAsCommand,
            snapshot: snapshot
        )
        refreshComposableCommandsCacheIfNeeded(for: session)
        presentation.commandSession = session
        presentation.query = ""
        refreshAllSessionDynamicSchemas(for: session)
        return true
    }

    private func activateSelectedCommandOption(via activation: LauncherCommandSession.RowActivation) {
        guard let session = presentation.commandSession else { return }
        if session.isPickingNextPipeCommand {
            let ranked = rankedPipeCommands(for: session)
            if let chosen = ranked.first(where: { $0.descriptor.id == selectedPipeCommandID }) ?? ranked.first {
                selectPipeCommand(chosen.descriptor)
            }
            return
        }
        let rows = currentCommandOptionRows(for: session)
        let targetRow = rows.first(where: { $0.id == session.selectedRowID }) ?? rows.first
        guard let targetRow else {
            if activation == .select && session.mode == .parameterList && session.isFullyBound {
                executeCommandSession(session, explicitModifiers: nil)
            }
            return
        }
        applyCommandOptionRow(targetRow, activation: activation)
    }

    private func syncOpenURICapabilitiesIfNeeded(_ session: inout LauncherCommandSession) {
        guard session.activeStep.commandID == CommandID.openURI else { return }
        let updated = store.commandCatalog.parameters(
            forCommandID: CommandID.openURI,
            boundArguments: session.activeStep.literalArguments
        )
        session.syncOpenURICapabilities(parameters: updated)
    }

    private func applyCommandOptionRow(
        _ row: LauncherOptionRow,
        activation: LauncherCommandSession.RowActivation
    ) {
        guard !isRefreshingSession, var session = presentation.commandSession else { return }
        switch session.activate(row: row, via: activation) {
        case .drilled:
            presentation.commandSession = session
            if session.isEditingTextParameter, let param = session.activeParameter {
                presentation.query = session.activeStep.literalArguments[param.id]?.stringValue ?? ""
                isSearchFocused = false
            } else {
                presentation.query = ""
                isSearchFocused = true
            }
        case .updatedValue(let refreshSelectorID):
            syncOpenURICapabilitiesIfNeeded(&session)
            presentation.commandSession = session
            presentation.query = ""
            isSearchFocused = true
            if let refreshSelectorID {
                refreshSessionDynamicSchemas(
                    step: session.activeStep,
                    snapshot: session.snapshot,
                    selectorIDs: [refreshSelectorID],
                    executeWhenReady: false
                )
            }
        case .execute(let refreshSelectorID):
            syncOpenURICapabilitiesIfNeeded(&session)
            presentation.commandSession = session
            presentation.query = ""
            if let refreshSelectorID {
                refreshSessionDynamicSchemas(
                    step: session.activeStep,
                    snapshot: session.snapshot,
                    selectorIDs: [refreshSelectorID],
                    executeWhenReady: true
                )
            } else {
                executeCommandSession(session, explicitModifiers: nil)
            }
        case .savePipeline(let title):
            saveCommandSessionAsPipeline(session, title: title)
        case .noop:
            break
        }
    }

    private func commitCommandSessionTextParameter(
        allowExecute: Bool,
        forceExecute: Bool
    ) {
        guard !isRefreshingSession, var session = presentation.commandSession else { return }
        switch session.commitTextParameter(value: query, allowExecute: allowExecute, forceExecute: forceExecute) {
        case .execute(let refreshSelectorID):
            syncOpenURICapabilitiesIfNeeded(&session)
            presentation.commandSession = session
            presentation.query = ""
            if let refreshSelectorID {
                refreshSessionDynamicSchemas(
                    step: session.activeStep,
                    snapshot: session.snapshot,
                    selectorIDs: [refreshSelectorID],
                    executeWhenReady: true
                )
            } else {
                executeCommandSession(session, explicitModifiers: nil)
            }
        case .drilled:
            syncOpenURICapabilitiesIfNeeded(&session)
            presentation.commandSession = session
            presentation.query = ""
            isSearchFocused = !session.isEditingTextParameter
        case .updatedValue(let refreshSelectorID):
            syncOpenURICapabilitiesIfNeeded(&session)
            presentation.commandSession = session
            presentation.query = ""
            isSearchFocused = true
            if let refreshSelectorID {
                refreshSessionDynamicSchemas(
                    step: session.activeStep,
                    snapshot: session.snapshot,
                    selectorIDs: [refreshSelectorID],
                    executeWhenReady: false
                )
            }
        case .savePipeline(let title):
            saveCommandSessionAsPipeline(session, title: title)
        case .noop:
            break
        }
    }

    private func runCommandSessionFromPrimaryAction() {
        guard !isRefreshingSession, let session = presentation.commandSession else { return }
        if session.isEditingTextParameter {
            commitCommandSessionTextParameter(allowExecute: true, forceExecute: true)
            return
        }
        executeCommandSession(session, explicitModifiers: nil)
    }

    private func submitCommandSessionWithCommandReturn() {
        guard !isRefreshingSession, let session = presentation.commandSession else { return }
        if session.isPickingNextPipeCommand {
            let ranked = rankedPipeCommands(for: session)
            if let chosen = ranked.first(where: { $0.descriptor.id == selectedPipeCommandID }) ?? ranked.first {
                selectPipeCommand(chosen.descriptor)
            }
            return
        }
        if session.isEditingSaveTitle {
            var updated = session
            let fallback = updated.resolvedTitle(catalog: store.commandCatalog, liveTargets: liveTargets)
            if case .savePipeline(let title) = updated.commitSaveTitle(value: query, fallbackTitle: fallback) {
                saveCommandSessionAsPipeline(updated, title: title)
            }
            return
        }
        if session.isEditingTextParameter {
            commitCommandSessionTextParameter(allowExecute: true, forceExecute: true)
            return
        }
        switch session.mode {
        case .parameterValue, .dispositionSplitSize:
            let rows = currentCommandOptionRows(for: session)
            if let targetRow = rows.first(where: { $0.id == session.selectedRowID }) ?? rows.first {
                var updated = session
                let outcome = updated.applyAndExecute(row: targetRow)
                if outcome.shouldExecute {
                    syncOpenURICapabilitiesIfNeeded(&updated)
                    presentation.commandSession = updated
                    presentation.query = ""
                    if let selectorID = outcome.refreshSelectorID {
                        refreshSessionDynamicSchemas(
                            step: updated.activeStep,
                            snapshot: updated.snapshot,
                            selectorIDs: [selectorID],
                            executeWhenReady: true
                        )
                    } else {
                        executeCommandSession(updated, explicitModifiers: nil)
                    }
                    return
                }
            }
            executeCommandSession(session, explicitModifiers: nil)
        case .parameterList:
            executeCommandSession(session, explicitModifiers: nil)
        case .pipeCommandPicker, .saveTitle:
            break
        }
    }

    private func saveCommandSessionAsPipeline(_ session: LauncherCommandSession, title: String) {
        let pipeline = session.makeSavedPipeline(title: title)
        let commands = saveableCommands(for: session.snapshot)
        bindingEngine.save(
            pipeline,
            commands: commands,
            catalog: store.commandCatalog,
            registry: composites,
            snapshot: session.snapshot,
            isCurrent: { presentation.commandSession == session }
        ) { saved in
            bindingEngine.reset()
            presentation.commandSession = nil
            presentation.tab = .commands
            presentation.pathScope = nil
            presentation.query = saved.title
            refreshTabs(resetSelection: false)
            let savedTarget = CommandTarget.pipeline(id: saved.id)
            let savedItemID = rankedItemsByTab[.commands]?.first(where: { $0.target == savedTarget })?.id
            pendingRestoredSelectionID = savedItemID
            selectedItemID = savedItemID
            isSearchFocused = true
        }
    }

    private func executeCommandSession(
        _ session: LauncherCommandSession,
        explicitModifiers: NavigationModifiers?
    ) {
        guard !isRefreshingSession else { return }
        var readySession = session
        guard readySession.prepareForExecution() else {
            presentation.commandSession = readySession
            presentation.query = ""
            isSearchFocused = !readySession.isEditingTextParameter
            return
        }

        let modifiers: NavigationModifiers
        #if targetEnvironment(macCatalyst)
        if let explicitModifiers {
            MacKeyModifiers.clear()
            modifiers = explicitModifiers
        } else {
            modifiers = MacKeyModifiers.consumeCurrent()
        }
        #else
        modifiers = []
        #endif

        var steps = readySession.toPipelineSteps()
        if steps.count == 1 {
            if let explicitModifiers,
               !explicitModifiers.isEmpty,
               let capabilities = OpenTargetCapabilities(from: readySession.parameters),
               let modifierOverride = WorkspaceNavigationPolicy.modifierDisposition(
                   for: capabilities,
                   surface: .launcher,
                   modifiers: modifiers,
                   modifierMap: keymap.navigationModifiers
               ) {
                steps[0].arguments[CommandParameterID.disposition] = .literal(.string(modifierOverride.wireValue))
            } else if let defaultDisp = presentation.defaultTarget,
                      let capabilities = OpenTargetCapabilities(from: readySession.parameters),
                      capabilities.supports(defaultDisp.kind),
                      steps[0].arguments[CommandParameterID.disposition] == nil {
                steps[0].arguments[CommandParameterID.disposition] = .literal(.string(defaultDisp.wireValue))
            }
        }

        clearMacKeyModifiers()
        recordSessionUse(readySession)

        if steps.count == 1 && readySession.savedPipelineID == nil {
            let effectiveArgs = steps[0].literalArguments
            let commandID = steps[0].commandID
            if store.commandCatalog.command(id: commandID) != nil && !readySession.baseParameters.isEmpty {
                isSearchFocused = false
                dispatchRequest(.pipeline(
                    steps: steps,
                    snapshot: readySession.snapshot ?? presentation.invocationSnapshot,
                    validate: false
                ))
                return
            }
            isSearchFocused = false
            dispatchRequest(.command(
                target: readySession.baseTarget,
                arguments: effectiveArgs,
                snapshot: readySession.snapshot ?? presentation.invocationSnapshot
            ))
            return
        }

        isSearchFocused = false
        let validate = readySession.savedPipelineID != nil || steps.count > 1
        dispatchRequest(.pipeline(
            steps: steps,
            snapshot: readySession.snapshot ?? presentation.invocationSnapshot,
            validate: validate
        ))
    }

    private func submitSelectedItem(explicitModifiers: NavigationModifiers? = nil) {
        if let session = presentation.commandSession {
            if session.isPickingNextPipeCommand {
                let ranked = rankedPipeCommands(for: session)
                if let chosen = ranked.first(where: { $0.descriptor.id == selectedPipeCommandID }) ?? ranked.first {
                    selectPipeCommand(chosen.descriptor)
                }
                return
            }
            if session.isEditingSaveTitle {
                var updated = session
                let fallback = updated.resolvedTitle(catalog: store.commandCatalog, liveTargets: liveTargets)
                if case .savePipeline(let title) = updated.commitSaveTitle(value: query, fallbackTitle: fallback) {
                    saveCommandSessionAsPipeline(updated, title: title)
                }
                return
            }
            if session.isEditingTextParameter {
                commitCommandSessionTextParameter(allowExecute: true, forceExecute: false)
                return
            }
            if explicitModifiers != nil {
                submitCommandSessionWithCommandReturn()
                return
            }
            activateSelectedCommandOption(via: .select)
            return
        }
        refreshRankingIfInputChanged()
        guard let item = selectedItem else {
            submitTypedCreateIfPossible()
            return
        }
        activate(item, explicitModifiers: explicitModifiers)
    }

    private func submitTypedCreateIfPossible() {
        if let session = presentation.commandSession {
            if session.isEditingTextParameter {
                commitCommandSessionTextParameter(allowExecute: true, forceExecute: false)
            } else {
                activateSelectedCommandOption(via: .select)
            }
            return
        }
        refreshRankingIfInputChanged()
        guard let input = rankedInput else { return }
        let isActionsMode = activeScope != nil && selectedTab == .commands
        if let item = selectedItem, (item.isCommand && item.target?.openLogicalPath == nil) || !input.canCreateNote || selectedTab == .commands || isActionsMode {
            activate(item)
            return
        }
        guard input.canCreateNote, selectedTab != .commands, !isActionsMode else { return }
        let rawInput: String = {
            let trimmed = input.query
            guard !trimmed.isEmpty else { return "" }
            if let scope = activeScope {
                let relative = trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                return relative.isEmpty ? "" : "\(scope.directoryPath)/\(relative)"
            }
            return trimmed
        }()
        guard let createPath = QuickOpenPathFormatting.normalizedCreatePath(from: rawInput) else {
            if let item = selectedItem { activate(item) }
            return
        }
        if let existing = store.paths.first(where: { $0.caseInsensitiveCompare(createPath) == .orderedSame }) {
            let logical = store.pathCatalog.canonicalLogicalPath(forStorage: existing)
            historyStore.recordUse(target: .openPath(logical))
            isSearchFocused = false
            dispatchOpenURI(logical.authoredPath, disposition: presentation.effectiveDisposition(modifierOverride: nil))
        } else {
            let logical = store.pathCatalog.canonicalLogicalPath(forStorage: createPath)
            clearMacKeyModifiers()
            isSearchFocused = false
            dispatchOpenURI(logical.authoredPath, disposition: presentation.effectiveDisposition(modifierOverride: nil))
        }
    }

    private func dispatchOpenURI(_ uri: String, disposition: Disposition?) {
        dispatchRequest(.openURI(uri, disposition: disposition, snapshot: presentation.invocationSnapshot))
    }

    private func dispatchRequest(_ request: LauncherDispatchRequest) {
        Task { @MainActor in
            let outcome = await onDispatch(request)
            switch outcome {
            case .dismissed:
                onDismiss()
            case .prompt(let nextPresentation):
                presentation = nextPresentation
                isSearchFocused = !(nextPresentation.commandSession?.isEditingTextParameter == true)
            case .failed(let message):
                urlFeedback = message
                isSearchFocused = true
            }
        }
    }

    private func refreshRankingIfInputChanged() {
        if rankedInput?.text != query { refreshTabs(resetSelection: true) }
    }

    private func clearMacKeyModifiers() {
        #if targetEnvironment(macCatalyst)
        MacKeyModifiers.clear()
        #endif
    }

    private func togglePinOnSelectedItem() {
        guard let item = selectedItem else { return }
        togglePin(for: item)
    }

    private func togglePin(for item: LauncherItem) {
        guard let rawTarget = item.target else { return }
        let target = store.commandCatalog.reusableTarget(for: rawTarget)
        pinStore.togglePin(target)
        pinnedTargetsSnapshot = pinStore.pinnedTargets()
        refreshTabs(resetSelection: false)
    }

    private func activate(_ item: LauncherItem, explicitModifiers: NavigationModifiers? = nil) {
        guard rankedInput?.text == query, activeRankedItems.contains(where: { $0.id == item.id }) else { return }
        let modifiers: NavigationModifiers
        #if targetEnvironment(macCatalyst)
        if let explicitModifiers {
            MacKeyModifiers.clear()
            modifiers = explicitModifiers
        } else {
            modifiers = MacKeyModifiers.consumeCurrent()
        }
        #else
        modifiers = []
        #endif

        let activation = LauncherDispatchRequest.resolveActivation(
            for: item,
            presentation: presentation,
            modifiers: modifiers,
            modifierMap: keymap.navigationModifiers,
            catalog: store.commandCatalog
        )
        let resolvedDisposition = activation.disposition

        switch item.kind {
        case .note(let path, _, _):
            let logical = store.pathCatalog.canonicalLogicalPath(forStorage: path)
            historyStore.recordUse(target: .openPath(logical))
            isSearchFocused = false
            dispatchOpenURI(logical.authoredPath, disposition: resolvedDisposition)
        case .folder(let path):
            let dest = LauncherDispatchRequest.resolveFolderDestination(path: path, catalog: store.pathCatalog)
            if dest.clearsModifiers { clearMacKeyModifiers() }
            historyStore.recordUse(target: dest.historyTarget)
            isSearchFocused = false
            dispatchOpenURI(dest.uri, disposition: resolvedDisposition)
        case .command(let descriptor):
            clearMacKeyModifiers()
            historyStore.recordUse(target: store.commandCatalog.reusableTarget(for: descriptor.target))
            isSearchFocused = false
            dispatchRequest(.commandRequest(
                target: descriptor.target,
                presentation: presentation,
                capabilities: activation.capabilities,
                modifierOverride: activation.modifierOverride
            ))
        }
    }

    private func resolveURL(_ address: String, _ inferred: WorkspaceWebAddress?) -> ResolvedWorkspaceURL? {
        WorkspaceNavigator.resolveURL(address, inferring: inferred, pluginHost: store.pluginHost)
    }

    // MARK: - Icon & Breadcrumb Resolution

    private func resolveNoteIcon(
        path: String?,
        frontmatterIcon: String?,
        checkView: Bool = true
    ) -> LauncherResolvedIcon? {
        if let path {
            if checkView, let view = store.view(at: path) {
                if let emoji = view.emojiIcon { return .emoji(emoji) }
                return .system(view.systemIcon)
            }
            if let image = store.noteIconImage(forPath: path, frontmatterIcon: frontmatterIcon) {
                return .image(image)
            }
        }
        if let frontmatterIcon, !frontmatterIcon.isEmpty, WorkspacePath.attachmentKind(for: frontmatterIcon) != .image {
            return .emoji(frontmatterIcon)
        }
        if let path, let icon = store.index.entry(forPath: path)?.documentKind.typeSpecificSystemIcon {
            return .system(icon)
        }
        return nil
    }

    private func resolvedBreadcrumbs(from breadcrumbs: [QuickOpenBreadcrumb]) -> [LauncherResolvedBreadcrumb] {
        breadcrumbs.map { crumb in
            let icon = rowDisplayCache.resolve(.breadcrumb(crumb.directoryPath, crumb.icon), in: store) {
                let ownerPath = store.pathCatalog.resolveStoragePath(forLogical: "/\(crumb.directoryPath)")
                    ?? "\(crumb.directoryPath).md"
                return resolveNoteIcon(path: ownerPath, frontmatterIcon: crumb.icon, checkView: false)
            }
            return LauncherResolvedBreadcrumb(title: crumb.title, icon: icon)
        }
    }

    private func resolvedTargetIcon(for target: LauncherBoundTarget?) -> LauncherResolvedIcon? {
        guard let target else { return nil }
        return rowDisplayCache.resolve(.target(target), in: store) {
            if let icon = resolveNoteIcon(path: target.ownerNotePath, frontmatterIcon: target.icon) {
                return icon
            }
            guard !target.directoryPath.isEmpty else { return nil }
            return store.folderIconImage(forDirectory: target.directoryPath).map(LauncherResolvedIcon.image)
        }
    }

    private func resolvedIcon(for item: LauncherItem) -> LauncherResolvedIcon? {
        switch item.kind {
        case .note(let path, _, let rawIcon):
            return rowDisplayCache.resolve(.note(path, rawIcon), in: store) {
                resolveNoteIcon(path: path, frontmatterIcon: rawIcon)
            }
        case .folder(let path):
            return rowDisplayCache.resolve(.folder(path), in: store) {
                let directory = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                return store.folderIconImage(forDirectory: directory).map(LauncherResolvedIcon.image)
            }
        case .command(let descriptor):
            return .system(descriptor.systemImage)
        }
    }
}

private final class LauncherRowDisplayCache {
    enum Key: Hashable {
        case breadcrumb(String, String?)
        case target(LauncherBoundTarget)
        case note(String, String?)
        case folder(String)
    }

    private struct Version: Equatable {
        let store: ObjectIdentifier
        let group: UUID?
        let revision: Int
        let assetRevision: Int
    }

    private var version: Version?
    private var icons: [Key: LauncherResolvedIcon?] = [:]

    @MainActor
    func resolve(
        _ key: Key,
        in store: WorkspaceStore,
        makeIcon: () -> LauncherResolvedIcon?
    ) -> LauncherResolvedIcon? {
        let current = Version(
            store: ObjectIdentifier(store),
            group: store.groupID,
            revision: store.revisionTick,
            assetRevision: store.assetRevisionTick
        )
        if version != current {
            version = current
            icons.removeAll(keepingCapacity: true)
        }
        if let cached = icons[key] { return cached }
        let icon = makeIcon()
        icons.updateValue(icon, forKey: key)
        return icon
    }
}

// MARK: - Supporting Icon, Breadcrumb & Row Views

enum LauncherResolvedIcon {
    case image(UIImage)
    case emoji(String)
    case system(String)
}

struct LauncherResolvedBreadcrumb {
    let title: String
    let icon: LauncherResolvedIcon?
}

struct LauncherIconView: View {
    let icon: LauncherResolvedIcon
    let size: CGFloat
    var tint: Color? = nil

    var body: some View {
        switch icon {
        case .image(let uiImage):
            Image(uiImage: uiImage)
                .resizable()
                .scaledToFill()
                .frame(width: size, height: size)
                .clipShape(RoundedRectangle(cornerRadius: max(3, size * 0.22), style: .continuous))
                .accessibilityHidden(true)
        case .emoji(let emoji):
            Text(emoji)
                .font(.system(size: size * 0.85))
                .accessibilityHidden(true)
        case .system(let symbol):
            Image(systemName: symbol)
                .font(.system(size: size * 0.78, weight: .medium))
                .foregroundStyle(tint ?? .secondary)
                .frame(width: size, height: size)
                .accessibilityHidden(true)
        }
    }
}

private struct LauncherRowView: View {
    let item: LauncherItem
    let icon: LauncherResolvedIcon?
    let boundTargetIcon: LauncherResolvedIcon?
    let breadcrumbs: [LauncherResolvedBreadcrumb]
    let isScoped: Bool
    let showsKeyboardHints: Bool
    let feedforwardSuffix: String?
    let shortcutText: String?
    let shortcutAccessibilityLabel: String?
    let isRecordingHotkey: Bool
    let recordingHint: String?
    let isSelected: Bool
    let onSelect: () -> Void
    let onTogglePin: () -> Void
    let onStartRecordHotkey: () -> Void
    let onClearHotkey: () -> Void
    let onRenameSavedCommand: (() -> Void)?
    let onDeleteSavedCommand: (() -> Void)?

    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 10) {
            Button(action: onSelect) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        if let icon {
                            LauncherIconView(
                                icon: icon,
                                size: 18,
                                tint: item.commandDescriptor?.isDestructive == true ? .red : nil
                            )
                            .opacity(item.isHidden ? 0.55 : 1)
                        }
                        titleView

                        if !isScoped, let target = item.boundTarget {
                            Text("on")
                                .font(.subheadline)
                                .foregroundStyle(.tertiary)
                                .fixedSize()
                            HStack(spacing: 4) {
                                if let boundTargetIcon {
                                    LauncherIconView(icon: boundTargetIcon, size: 15)
                                }
                                Text(target.title)
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                            }
                        }

                        if item.isHidden {
                            Image(systemName: "eye.slash")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                                .accessibilityLabel("Hidden")
                        }

                        if let feedforwardSuffix {
                            Text(feedforwardSuffix)
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(
                                    Capsule(style: .continuous)
                                        .fill(Color(uiColor: .tertiarySystemFill))
                                )
                                .fixedSize()
                                .accessibilityIdentifier("launcher-row-feedforward-\(item.id)")
                        }
                    }

                    subtitleRow
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            trailingAccessory
        }
        .padding(.horizontal, 12)
        #if targetEnvironment(macCatalyst)
        .padding(.vertical, 6)
        .frame(minHeight: 42)
        #else
        .padding(.vertical, 8)
        .frame(minHeight: 46)
        #endif
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(isSelected ? Color(.secondarySystemFill) : Color.clear)
        )
        .onHover { isHovered = $0 }
        .contextMenu {
            if item.target != nil {
                Button {
                    onStartRecordHotkey()
                } label: {
                    Label("Record Shortcut", systemImage: "keyboard")
                }

                if shortcutText != nil {
                    Button(role: .destructive) {
                        onClearHotkey()
                    } label: {
                        Label("Clear Shortcut", systemImage: "xmark.circle")
                    }
                }

                Divider()

                Button {
                    onTogglePin()
                } label: {
                    Label(
                        item.isLauncherPinned ? "Unpin from Launcher" : "Pin in Launcher",
                        systemImage: item.isLauncherPinned ? "pin.slash" : "pin"
                    )
                }

                if onRenameSavedCommand != nil || onDeleteSavedCommand != nil {
                    Divider()

                    if let onRenameSavedCommand {
                        Button {
                            onRenameSavedCommand()
                        } label: {
                            Label("Rename Command…", systemImage: "pencil")
                        }
                    }

                    if let onDeleteSavedCommand {
                        Button(role: .destructive) {
                            onDeleteSavedCommand()
                        } label: {
                            Label("Delete Command", systemImage: "trash")
                        }
                    }
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
        .accessibilityIdentifier(rowAccessibilityIdentifier)
    }

    private var rowAccessibilityIdentifier: String {
        switch item.kind {
        case .note: return "launcher-row-note"
        case .folder: return "launcher-row-folder"
        case .command: return "launcher-row-cmd:action"
        }
    }

    @ViewBuilder
    private var subtitleRow: some View {
        if let command = item.commandDescriptor {
            if let boundText = command.boundLauncherText, !boundText.isEmpty {
                Text("Create “\(boundText)”")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            } else if let subtitle = command.subtitle, !subtitle.isEmpty, command.boundTarget == nil {
                if !breadcrumbs.isEmpty {
                    HStack(spacing: 4) {
                        Text(subtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .fixedSize()
                        breadcrumbRowView
                    }
                } else {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
        } else if !breadcrumbs.isEmpty || item.isFolder {
            HStack(spacing: 4) {
                breadcrumbRowView
            }
        }
    }

    @ViewBuilder
    private var trailingAccessory: some View {
        HStack(spacing: 6) {
            if isRecordingHotkey {
                HStack(spacing: 4) {
                    Text(recordingHint ?? "Type shortcut…")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(recordingHint == nil ? Color.primary : Color.orange)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(
                            recordingHint == nil
                                ? Color(uiColor: .secondarySystemFill)
                                : Color.orange.opacity(0.16)
                        )
                )
                .accessibilityIdentifier("launcher-row-recording-pill")
            } else if let shortcutText, !shortcutText.isEmpty {
                Text(shortcutText)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(Color(uiColor: .tertiarySystemFill))
                    )
                    .accessibilityLabel(shortcutAccessibilityLabel ?? shortcutText)
            }

            if item.target != nil && !isRecordingHotkey && (item.isLauncherPinned || (showsKeyboardHints && (isSelected || isHovered))) {
                Button(action: onTogglePin) {
                    Image(systemName: item.isLauncherPinned ? "pin.fill" : "pin")
                        .font(.subheadline)
                        .foregroundStyle(item.isLauncherPinned ? Color.accentColor : Color.secondary.opacity(0.45))
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help({
                    let actionLabel = item.isLauncherPinned ? "Unpin from Launcher" : "Pin in Launcher"
                    if showsKeyboardHints, let hint = KeymapStore.shared.displayString(forCommandID: CommandID.launcherTogglePin) {
                        return "\(actionLabel) (\(hint))"
                    }
                    return actionLabel
                }())
                .accessibilityLabel(item.isLauncherPinned ? "Unpin from Launcher" : "Pin in Launcher")
            }
        }
    }

    private var titleView: some View {
        let baseColor: Color = {
            if item.commandDescriptor?.isDestructive == true { return .red }
            return item.isHidden ? .secondary : .primary
        }()
        let titleText = attributedSegment(
            item.displayTitle,
            color: baseColor,
            matches: item.matchedTitleIndices
        )
        return Text(titleText)
            .font(.body)
            .lineLimit(1)
            .truncationMode(.tail)
    }

    @ViewBuilder
    private var breadcrumbRowView: some View {
        ForEach(Array(breadcrumbs.enumerated()), id: \.offset) { index, crumb in
            if index > 0 {
                Image(systemName: "chevron.forward")
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(.tertiary)
                    .fixedSize()
                    .accessibilityHidden(true)
            }
            HStack(spacing: 3) {
                if let icon = crumb.icon {
                    LauncherIconView(icon: icon, size: 12)
                }
                Text(crumb.title)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .layoutPriority(index == breadcrumbs.count - 1 ? 1 : 0)
        }
    }

    private func attributedSegment(
        _ string: String,
        color: Color,
        matches: Set<Int>
    ) -> AttributedString {
        guard !string.isEmpty else { return AttributedString() }
        var result = AttributedString(string)
        result.foregroundColor = color
        guard !matches.isEmpty else { return result }

        let chars = Array(string)
        for index in matches where index >= 0 && index < chars.count {
            let start = string.index(string.startIndex, offsetBy: index)
            let end = string.index(after: start)
            if let attrStart = AttributedString.Index(start, within: result),
               let attrEnd = AttributedString.Index(end, within: result) {
                result[attrStart..<attrEnd].font = .body.weight(.semibold)
                result[attrStart..<attrEnd].foregroundColor = .accentColor
            }
        }
        return result
    }
}
