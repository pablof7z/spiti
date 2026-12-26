import SpitiPluginKit
import SwiftUI
import UIKit

struct LauncherView: View {
    @ObservedObject var store: WorkspaceStore
    let pinStore: LauncherPinStore
    let historyStore: LauncherHistoryStore
    let activeFolder: String?
    let layoutScope: WorkspaceLayoutScope
    let layoutName: String
    @Binding var presentation: LauncherPresentationState
    let onOpenNote: (String, OpenDisposition?) -> Void
    let onCreateNote: (String, OpenDisposition?) -> Void
    let onOpenURLAction: (LauncherURLAction, OpenDisposition?, @escaping (Bool) -> Void) -> Void
    let globalCommandsProvider: () -> [LauncherCommand]
    let scopedCommandsProvider: (CanonicalLogicalPath) -> [LauncherCommand]
    let resolveCommandForTarget: (_ target: CommandTarget) -> LauncherCommand?
    let onRunCommand: (LauncherCommand, _ typedTitle: String?, _ disposition: OpenDisposition?) -> Void
    let onRunComposedCommand: (LauncherPipelineComposition, _ disposition: OpenDisposition?) -> Void
    let onDismiss: () -> Void

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @ObservedObject private var keymap = KeymapStore.shared
    @ObservedObject private var composites = CompositeCommandRegistry.shared
    @State private var selectedItemID: LauncherItem.ID?
    @State private var keyboardScrollToken: Int = 0
    @State private var compositionSession = LauncherCompositionSession()
    @State private var selectedPipeCommandID: String?

    private var isRefreshingComposition: Bool { compositionSession.isRefreshing }

    private var isEditingCompositionText: Bool {
        presentation.composition?.activeParameter?.kind == .text
    }

    private static let commandOptionsStepID = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!

    private var completionRequest: LauncherCompositionSession.CompletionRequest? {
        if let options = presentation.commandOptions,
           let parameter = options.activeParameter,
           parameter.kind != .text {
            return LauncherCompositionSession.CompletionRequest(
                sessionID: presentation.selectionToken, stepID: Self.commandOptionsStepID,
                commandID: options.commandID, parameterID: parameter.id,
                parameterKind: parameter.kind,
                allowsFreeformPath: parameter.allowsFreeformPath,
                scopePath: presentation.spec.pathScope?.path,
                query: query, arguments: options.boundArguments
            )
        }
        guard let draft = presentation.composition,
              let parameter = draft.activeParameter,
              parameter.kind == .entity || parameter.kind == .path else { return nil }
        let scopePath = draft.contextLogicalPath.map { CanonicalLogicalPath($0) } ?? presentation.spec.pathScope?.path
        return LauncherCompositionSession.CompletionRequest(
            sessionID: presentation.selectionToken, stepID: draft.activeStep.id,
            commandID: draft.canonicalCommandID, parameterID: parameter.id,
            parameterKind: parameter.kind,
            allowsFreeformPath: parameter.allowsFreeformPath,
            scopePath: scopePath,
            query: query, arguments: draft.boundArguments
        )
    }

    private var compositionCompletions: [PluginCommandCompletion] {
        compositionSession.completions(for: completionRequest)
    }

    private var isLoadingCompletions: Bool { compositionSession.isLoading(completionRequest) }
    @State private var pinnedTargetsSnapshot: [CommandTarget]
    @State private var historySnapshot: [CommandTarget: LauncherHistoryEntry]
    @State private var executableCommands: [CommandTarget: LauncherCommand] = [:]
    @State private var cachedGlobalDescriptorsWithViews: [LauncherCommandDescriptor] = []
    @State private var cachedGlobalDescriptorsWithoutViews: [LauncherCommandDescriptor] = []
    @State private var cachedScopedDescriptors: [LauncherCommandDescriptor] = []
    @State private var cachedTargetDescriptors: [CommandTarget: LauncherCommandDescriptor] = [:]
    @State private var cachedActiveEntries: [WorkspaceEntrySummary] = []
    @State private var cachedVisibleParentScopes: Set<CanonicalLogicalPath> = []
    private struct CommandsVersion: Equatable {
        let revision: Int
        let presets: [LauncherPreset]
        let pipelines: [CommandPipeline]
        let scope: CanonicalLogicalPath?
        let showHiddenPaths: Bool
    }

    @State private var cachedCommandsVersion: CommandsVersion? = nil
    @State private var urlFeedback: String?
    @State private var pendingURLOpen: UUID?
    @State private var parentSelectionStack: [LauncherItem.ID] = []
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

    // Save current launcher view as meta-command preset
    @State private var showingSavePresetAlert: Bool = false
    @State private var presetNameDraft: String = ""
    @State private var renamingPreset: LauncherPreset? = nil
    @State private var renamePresetDraft: String = ""

    init(
        store: WorkspaceStore,
        pinStore: LauncherPinStore,
        historyStore: LauncherHistoryStore,
        activeFolder: String?,
        layoutScope: WorkspaceLayoutScope = .fullVault,
        layoutName: String = "Default",
        presentation: Binding<LauncherPresentationState>,
        onOpenNote: @escaping (String, OpenDisposition?) -> Void,
        onCreateNote: @escaping (String, OpenDisposition?) -> Void,
        onOpenURLAction: @escaping (LauncherURLAction, OpenDisposition?, @escaping (Bool) -> Void) -> Void,
        globalCommandsProvider: @escaping () -> [LauncherCommand],
        scopedCommandsProvider: @escaping (CanonicalLogicalPath) -> [LauncherCommand],
        resolveCommandForTarget: @escaping (_ target: CommandTarget) -> LauncherCommand?,
        onRunCommand: @escaping (LauncherCommand, _ typedTitle: String?, _ disposition: OpenDisposition?) -> Void,
        onRunComposedCommand: @escaping (LauncherPipelineComposition, _ disposition: OpenDisposition?) -> Void,
        onDismiss: @escaping () -> Void
    ) {
        self.store = store
        self.pinStore = pinStore
        self.historyStore = historyStore
        self.activeFolder = activeFolder
        self.layoutScope = layoutScope
        self.layoutName = layoutName
        self._presentation = presentation
        self.onOpenNote = onOpenNote
        self.onCreateNote = onCreateNote
        self.onOpenURLAction = onOpenURLAction
        self.globalCommandsProvider = globalCommandsProvider
        self.scopedCommandsProvider = scopedCommandsProvider
        self.resolveCommandForTarget = resolveCommandForTarget
        self.onRunCommand = onRunCommand
        self.onRunComposedCommand = onRunComposedCommand
        self.onDismiss = onDismiss

        _pinnedTargetsSnapshot = State(initialValue: pinStore.pinnedTargets())
        _historySnapshot = State(initialValue: historyStore.allEntries())
    }

    private var selectedTab: LauncherTab {
        presentation.spec.tab
    }

    private var query: String {
        presentation.spec.query
    }

    private var queryBinding: Binding<String> {
        Binding(
            get: { presentation.spec.query },
            set: { text in
                guard text != query else { return }
                pendingURLOpen = nil
                urlFeedback = nil
                presentation.spec.query = text
            }
        )
    }

    private var tabBinding: Binding<LauncherTab> {
        Binding(
            get: { presentation.spec.tab },
            set: { selectTab($0) }
        )
    }

    private var activeScope: LauncherScope? {
        guard let pathScope = presentation.spec.pathScope else { return nil }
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
        guard presentation.composition == nil, rankedInput?.text == query else { return [] }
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
        if let options = presentation.commandOptions {
            switch options.currentTier {
            case .root: return "Filter options or press ↩ to \(options.footerVerb)…"
            case .target: return "Choose target…"
            case .splitSize(let axis):
                return axis == .vertical
                    ? "Filter presets or type e.g. 33%, 400px…"
                    : "Filter presets or type e.g. 33%, 300px…"
            case .parameter(let id):
                if let param = options.parameters.first(where: { $0.id == id }) {
                    return param.kind == .text ? "Type \(param.placeholder)…" : "Choose \(param.placeholder)…"
                }
                return "Filter options…"
            case .saveTitle:
                return options.resolvedTitle(catalog: store.commandCatalog)
            }
        }
        if let comp = presentation.composition {
            if comp.isPickingNextPipeCommand { return "Choose next command…" }
            if let param = comp.activeParameter {
                switch param.kind {
                case .entity:
                    return "Choose \(param.placeholder)…"
                case .path:
                    return "Type path for \(comp.title)…"
                case .text:
                    return param.placeholder
                }
            }
            return "Press Return to run \(comp.title)…"
        }
        if let scope = activeScope {
            let target = scope.breadcrumbs.last?.title ?? ""
            return scope.mode == .actions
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
        let activeItem = selectedItem

        VStack(spacing: 0) {
            searchHeader
            Divider()
            resultsContainer(activeItemID: activeItem?.id)
            if let feedback = urlFeedback ?? invalidURLMessage {
                Text(feedback)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(8)
                    .accessibilityIdentifier("launcher-url-feedback")
            }
            if showsFooterBar {
                Divider()
                targetFooter(activeItem: activeItem)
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
        .alert("Save Launcher Command", isPresented: $showingSavePresetAlert) {
            TextField("Command name", text: $presetNameDraft)
            Button("Save") {
                commitSavePreset()
            }
            Button("Cancel", role: .cancel) {
                isSearchFocused = true
            }
        } message: {
            Text("Creates a reusable command that opens the Launcher in this exact tab, scope, and search query.")
        }
        .alert(
            "Rename Launcher Command",
            isPresented: Binding(
                get: { renamingPreset != nil },
                set: { if !$0 { renamingPreset = nil } }
            )
        ) {
            TextField("Command name", text: $renamePresetDraft)
            Button("Save") {
                if var preset = renamingPreset {
                    let trimmed = renamePresetDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty {
                        preset.title = trimmed
                        keymap.savePreset(preset)
                    }
                }
                renamingPreset = nil
                isSearchFocused = true
            }
            Button("Cancel", role: .cancel) {
                renamingPreset = nil
                isSearchFocused = true
            }
        }
        .onAppear {
            isSearchFocused = true
            refreshTabs(resetSelection: true, recordPerf: false)
            if LauncherPerfProbe.shared.isEnabled {
                LauncherPerfProbe.shared.markLauncherReady(entryCount: store.index.entries.filter(\.isDiscoveryAdmitted).count)
            }
        }
        .onDisappear {
            pendingURLOpen = nil
            compositionSession.reset()
            stopRecording(restoreFocus: false)
        }
        .onChange(of: presentation.spec) { previous, current in
            pendingURLOpen = nil
            if previous.query != current.query { urlFeedback = nil }
            refreshTabs(resetSelection: true, recordPerf: true)
        }
        .onChange(of: presentation.composition) { _, _ in
            pendingURLOpen = nil
            urlFeedback = nil
        }
        .onChange(of: presentation.selectionToken) { _, _ in
            compositionSession.reset()
            parentSelectionStack.removeAll()
            pendingURLOpen = nil
            urlFeedback = nil
            isSearchFocused = true
            refreshTabs(resetSelection: true)
        }
        .onChange(of: store.showHiddenPaths) { _, _ in
            refreshTabs(resetSelection: false)
        }
        .onChange(of: store.revisionTick) { _, _ in
            refreshTabs(resetSelection: false)
        }
        .onChange(of: keymap.presets) { _, _ in
            refreshTabs(resetSelection: false)
        }
        .onChange(of: composites.all) { _, _ in
            refreshTabs(resetSelection: false)
        }
        .task(id: completionRequest) {
            await compositionSession.loadCompletions(completionRequest, catalog: store.commandCatalog) { completionRequest }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("launcher-modal")
    }

    private var isRootTabsActive: Bool {
        presentation.composition == nil
            && presentation.commandOptions == nil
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
            presets: keymap.presets,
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
            let savePresetCommand = LauncherCommand(
                descriptor: LauncherCommandDescriptor(
                    target: .command(id: CommandID.launcherSavePreset),
                    title: "Save Current Launcher View as Command…",
                    subtitle: "Create a bindable meta-command for this tab, scope, and query",
                    category: .navigation,
                    systemImage: "bookmark.circle",
                    keywords: ["preset", "meta", "save", "launcher", "command", "hotkey"],
                    footerVerb: "save"
                )
            ) { _, _ in
                beginSavePreset()
            }

            let globalWithViews = globalCommandsProvider() + [savePresetCommand]

            let scopedCmds: [LauncherCommand]
            if let scopePath = scope?.logicalPath {
                scopedCmds = scopedCommandsProvider(scopePath) + [savePresetCommand]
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
                case .scopedCommand, .launcherPreset, .parameterizedCommand, .pipeline:
                    if let resolved = resolveCommandForTarget(target) {
                        commandsByTarget[target] = resolved
                    }
                case .command, .path:
                    break
                }
            }
            executableCommands = commandsByTarget

            let nextTargetDescriptors = commandsByTarget.mapValues(\.descriptor)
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
                scope: scope.map { LauncherPathScope(path: $0.logicalPath, mode: $0.mode) },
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
                case .command, .create, .urlAction:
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
        hasher.combine(presentation.spec.pathScope)
        hasher.combine(presentation.commandOptions?.tierStack)
        hasher.combine(presentation.composition?.steps.count)
        hasher.combine(presentation.composition?.activeStepIndex)
        hasher.combine(presentation.composition?.activeParameterIndex)
        hasher.combine(presentation.composition?.activeStep.boundArguments.count)
        hasher.combine(presentation.lockedDisposition)
        return hasher.finalize()
    }

    private var searchHeader: some View {
        LauncherSearchHeaderView(
            hasActiveHeaderContext: presentation.hasActiveHeaderContext,
            showsBackButton: presentation.commandOptions != nil || presentation.composition != nil,
            scrollAnchorTrigger: headerContextScrollTrigger,
            selectedTab: selectedTab,
            query: queryBinding,
            placeholder: searchPlaceholder,
            isSearchFocused: $isSearchFocused,
            querySelection: presentation.querySelection,
            selectionToken: presentation.selectionToken,
            isEditingCompositionText: isEditingCompositionText,
            isCompact: horizontalSizeClass == .compact,
            onSelectTab: { selectTab($0) },
            onMoveUp: { moveSelection(by: -1) },
            onMoveDown: { moveSelection(by: 1) },
            onTab: { completeSelectedItem(mode: .tab) },
            onShiftTab: { popScopeLevel() },
            onMoveRightAtEnd: { completeSelectedItem(mode: .rightArrow) },
            onMoveLeftAtStart: { popScopeLevel() },
            onBackspaceWhenEmpty: { popScopeLevel() },
            onSubmit: { submitSelectedItem() },
            onShiftSubmit: { submitTypedCreateIfPossible() },
            onDispositionSubmit: { action in
                let mods = keymap.navigationModifiers.modifiers(for: action) ?? []
                submitSelectedItem(explicitModifiers: mods)
            },
            onLauncherCommand: { commandID in
                handleLauncherScopedCommand(commandID)
            },
            onClearQuery: { presentation.spec.query = "" },
            onTapBack: { popScopeLevel() },
            onClearContext: { clearAllHeaderContext() },
            onCancel: dismissLauncher
        ) {
            if let options = presentation.commandOptions {
                LauncherCommandOptionsHeaderView(
                    session: options,
                    displayTitle: options.resolvedTitle(catalog: store.commandCatalog)
                ) {
                    popScopeLevel()
                }
            } else if let comp = presentation.composition {
                compositionHeaderPrefix(comp)
            } else {
                if let locked = presentation.lockedDisposition {
                    let workspaceSupport = DispositionSupport.allPaneTargets(default: .currentPane)
                    let info = locked.presentation(surface: .launcher, support: workspaceSupport)
                    Label(info.actionTitle, systemImage: info.systemImage)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .accessibilityIdentifier("launcher-locked-disposition-badge")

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
                        resolvedBreadcrumbs: resolvedBreadcrumbs(from: scope.breadcrumbs),
                        hasDescendants: cachedVisibleParentScopes.contains(scope.logicalPath),
                        onSelectIndex: { index in
                            if let truncated = scope.truncated(to: index) {
                                presentation.spec.pathScope = LauncherPathScope(path: truncated.logicalPath, mode: truncated.mode)
                            } else {
                                presentation.spec.pathScope = nil
                            }
                            isSearchFocused = true
                        }
                    )
                }
            }
        }
    }

    private func clearAllHeaderContext() {
        compositionSession.reset()
        parentSelectionStack.removeAll()
        pendingRestoredSelectionID = nil
        presentation.commandOptions = nil
        presentation.composition = nil
        presentation.spec.pathScope = nil
        presentation.lockedDisposition = nil
        presentation.spec.query = ""
        isSearchFocused = true
    }

    // MARK: - Composable Plugin Command Pills & Scoped Completion

    private func compositionDisplayLabel(_ comp: LauncherPipelineComposition) -> String {
        if comp.steps.count > 1 {
            return comp.steps.map(\.title).joined(separator: " | ")
        }
        return store.commandCatalog.formattedTitle(
            canonicalCommandID: comp.canonicalCommandID,
            boundArguments: comp.boundArguments,
            includePluginPrefix: false
        )
    }

    @ViewBuilder
    private func compositionHeaderPrefix(_ comp: LauncherPipelineComposition) -> some View {
        LauncherPipelineHeaderView(
            composition: comp,
            commandCatalog: store.commandCatalog,
            onFocusSlot: { stepIndex, paramIdx in
                guard !isRefreshingComposition else { return }
                compositionSession.reset()
                var updated = comp
                updated.isPickingNextPipeCommand = false
                updated.activeStepIndex = stepIndex
                updated.activeParameterIndex = paramIdx
                presentation.composition = updated
                presentation.spec.query = ""
                isSearchFocused = true
            },
            onBindOutput: { stepIndex, parameterID, binding in
                guard !isRefreshingComposition else { return }
                var updated = comp
                updated.activeStepIndex = stepIndex
                updated.activeStep.setBinding(binding, for: parameterID)
                updateCompositionParameters(updated, advance: true, executeIfReady: false)
            }
        )
    }

    private func composableCommands(for draft: LauncherPipelineComposition) -> [ExecutableCommandDescriptor] {
        store.pluginHost.withCommandContext(path: draft.snapshot?.logicalPath, selection: draft.snapshot?.selection) {
            WorkspaceCommandRouter.shared.commandPipelineCatalog(pluginHost: store.pluginHost)
        }
    }

    private func rankedPipeCommands(for draft: LauncherPipelineComposition) -> [(descriptor: ExecutableCommandDescriptor, autoMatchCount: Int)] {
        PipelineCommandChooser.rankPipeCandidates(
            composableCommands(for: draft),
            upstreamFields: draft.upstreamFields(before: draft.steps.count), query: query
        )
    }

    private func selectPipeCommand(_ descriptor: ExecutableCommandDescriptor) {
        guard !isRefreshingComposition, var draft = presentation.composition, draft.isPickingNextPipeCommand else { return }
        draft.appendPipedCommand(descriptor)
        selectedPipeCommandID = nil
        updateCompositionParameters(draft, advance: true, executeIfReady: false)
    }

    @ViewBuilder
    private func compositionResultsView(_ comp: LauncherPipelineComposition) -> some View {
        if comp.isPickingNextPipeCommand {
            LauncherPipePickerListView(
                ranked: rankedPipeCommands(for: comp),
                selection: $selectedPipeCommandID,
                onSelectCommand: selectPipeCommand
            )
        } else if let activeParam = comp.activeParameter {
            switch activeParam.kind {
            case .entity, .path:
                if compositionCompletions.isEmpty && !isLoadingCompletions {
                    ContentUnavailableView(
                        "No Matching \(activeParam.placeholder.capitalized)",
                        systemImage: "magnifyingglass",
                        description: Text("Try a different search term.")
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollViewReader { scrollProxy in
                        List(selection: $compositionSession.selectedCompletionID) {
                            ForEach(compositionCompletions) { option in
                                Button {
                                    selectCompositionCompletion(option)
                                } label: {
                                    HStack(spacing: 10) {
                                        if let img = option.systemImage {
                                            Image(systemName: img)
                                                .font(.system(size: 14, weight: .medium))
                                                .foregroundStyle(.secondary)
                                                .frame(width: 22)
                                        }
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(option.title)
                                                .font(.system(size: 13.5, weight: .medium))
                                                .foregroundStyle(.primary)
                                                .lineLimit(1)
                                            if let subtitle = option.subtitle, !subtitle.isEmpty {
                                                Text(subtitle)
                                                    .font(.system(size: 11.5))
                                                    .foregroundStyle(.secondary)
                                                    .lineLimit(1)
                                            }
                                        }
                                        Spacer(minLength: 8)
                                        if let badge = option.badge {
                                            Text(badge)
                                                .font(.system(size: 11, weight: .medium))
                                                .foregroundStyle(.secondary)
                                                .padding(.horizontal, 7)
                                                .padding(.vertical, 3)
                                                .background(
                                                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                                                        .fill(Color(uiColor: .secondarySystemFill))
                                                )
                                        }
                                    }
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 7)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .id(option.id)
                                .tag(option.id)
                                .listRowInsets(EdgeInsets(top: 1, leading: 8, bottom: 1, trailing: 8))
                                .listRowSeparator(.hidden)
                                .listRowBackground(Color.clear)
                                .accessibilityIdentifier("launcher-completion-\(option.id)")
                            }
                        }
                        .listStyle(.plain)
                        .scrollContentBackground(.hidden)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .accessibilityIdentifier("launcher-composition-list")
                        .onChange(of: keyboardScrollToken) { _, _ in
                            if let id = compositionSession.selectedCompletionID {
                                scrollProxy.scrollTo(id, anchor: .center)
                            }
                        }
                    }
                }

            case .text:
                CompositionPromptTextView(
                    text: queryBinding,
                    placeholder: activeParam.placeholder,
                    focusToken: comp.activeParameterIndex,
                    onSubmit: { modifiers in
                        advanceCompositionSlot(executeIfReady: true, explicitModifiers: modifiers)
                    },
                    onBackspaceWhenEmpty: {
                        popScopeLevel()
                    },
                    onCancel: dismissLauncher,
                    onLauncherCommand: { commandID in
                        handleLauncherScopedCommand(commandID)
                    }
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                #if !targetEnvironment(macCatalyst)
                .safeAreaInset(edge: .bottom, alignment: .leading) {
                    Button("Continue") {
                        advanceCompositionSlot(executeIfReady: true)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Color.spitiAccent)
                    .disabled(isRefreshingComposition || (!activeParam.isOptional && query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
                    .padding(12)
                    .accessibilityIdentifier("launcher-composition-submit")
                }
                #endif
                .onAppear {
                    isSearchFocused = false
                }
                .onChange(of: comp.activeParameterIndex) { _, _ in
                    isSearchFocused = false
                }
            }
        } else {
            List {
                Button {
                    runReadyComposition(comp)
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "arrow.turn.down.left")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(.primary)
                            .frame(width: 22)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(compositionDisplayLabel(comp))
                                .font(.system(size: 13.5, weight: .semibold))
                                .foregroundStyle(.primary)
                            if let path = comp.contextLogicalPath {
                                Text(path)
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        Text("↵ Run")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(Color(uiColor: .secondarySystemFill))
                    )
                }
                .buttonStyle(.plain)
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
                .accessibilityIdentifier("launcher-composition-ready-row")

                if comp.steps.count > 1, comp.savedPipelineID == nil {
                    Button {
                        saveCompositeCommand(comp)
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "star")
                                .font(.system(size: 14, weight: .medium))
                                .frame(width: 22)
                            Text("Save as Command")
                                .font(.system(size: 13.5, weight: .medium))
                            Spacer()
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                    }
                    .buttonStyle(.plain)
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
                    .accessibilityIdentifier("launcher-composition-save-pipeline-row")
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
        }
    }

    private func recordCompositionUse(_ composition: LauncherPipelineComposition) {
        if let target = composition.reusableTarget {
            historyStore.recordUse(target: target)
        } else if composition.steps.count == 1 {
            historyStore.recordUse(target: .command(id: composition.canonicalCommandID))
        }
    }

    private func resolvedCompositionDisposition(
        for comp: LauncherPipelineComposition,
        explicitModifiers: NavigationModifiers?
    ) -> OpenDisposition? {
        guard comp.steps.count == 1,
              let support = store.commandCatalog.dispositionSupport(forCommandID: comp.canonicalCommandID) else {
            return comp.snapshot?.disposition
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
        return WorkspaceNavigationPolicy.modifierDisposition(
            for: support, surface: .launcher, modifiers: modifiers, modifierMap: keymap.navigationModifiers
        ) ?? presentation.lockedDisposition ?? comp.snapshot?.disposition
    }

    private func selectCompositionCompletion(
        _ completion: PluginCommandCompletion,
        executeIfReady: Bool = false,
        modifiers: NavigationModifiers? = nil
    ) {
        guard !isRefreshingComposition, var comp = presentation.composition, let activeParam = comp.activeParameter,
              compositionCompletions.contains(where: { $0.id == completion.id }) else { return }
        comp.activeStep.setArgument(.string(completion.id), for: activeParam.id)
        updateCompositionParameters(comp, advance: true, executeIfReady: executeIfReady, modifiers: modifiers)
    }

    private func saveCompositeCommand(_ comp: LauncherPipelineComposition) {
        guard !isRefreshingComposition else { return }
        compositionSession.save(
            comp.makeSavedPipeline(), commands: composableCommands(for: comp), catalog: store.commandCatalog,
            registry: composites, snapshot: comp.snapshot,
            isCurrent: { presentation.composition == comp }, onSaved: { _ in onDismiss() }
        )
    }

    private func updateCompositionParameters(
        _ draft: LauncherPipelineComposition,
        advance: Bool,
        executeIfReady: Bool,
        modifiers: NavigationModifiers? = nil
    ) {
        let originSession = presentation.selectionToken
        presentation.composition = draft
        presentation.spec.query = ""
        compositionSession.refresh(
            draft, advance: advance, catalog: store.commandCatalog,
            isCurrent: { presentation.selectionToken == originSession && presentation.composition == draft }
        ) { updated in
            presentation.composition = updated
            if executeIfReady && updated.isFullyBound {
                runReadyComposition(updated, modifiers: modifiers)
            } else {
                isSearchFocused = true
            }
        }
    }

    private func runReadyComposition(
        _ composition: LauncherPipelineComposition, modifiers: NavigationModifiers? = nil
    ) {
        guard !isRefreshingComposition else { return }
        let disposition = resolvedCompositionDisposition(for: composition, explicitModifiers: modifiers)
        clearMacKeyModifiers()
        isSearchFocused = false
        recordCompositionUse(composition)
        onRunComposedCommand(composition, disposition)
    }

    private func advanceCompositionSlot(
        executeIfReady: Bool,
        explicitModifiers: NavigationModifiers? = nil
    ) {
        guard !isRefreshingComposition, var comp = presentation.composition else { return }
        if comp.isPickingNextPipeCommand {
            let ranked = rankedPipeCommands(for: comp)
            if let chosen = ranked.first(where: { $0.descriptor.id == selectedPipeCommandID }) ?? ranked.first {
                selectPipeCommand(chosen.descriptor)
            }
            return
        }
        if let activeParam = comp.activeParameter {
            switch activeParam.kind {
            case .entity:
                if let chosen = compositionCompletions.first(where: { $0.id == compositionSession.selectedCompletionID })
                    ?? compositionCompletions.first {
                    selectCompositionCompletion(chosen, executeIfReady: executeIfReady, modifiers: explicitModifiers)
                }
                return
            case .path:
                if let chosen = compositionCompletions.first(where: { $0.id == compositionSession.selectedCompletionID })
                    ?? compositionCompletions.first {
                    selectCompositionCompletion(chosen, executeIfReady: executeIfReady, modifiers: explicitModifiers)
                    return
                }
                guard activeParam.allowsFreeformPath else { return }
                let scopePath = comp.contextLogicalPath.map { CanonicalLogicalPath($0) } ?? presentation.spec.pathScope?.path
                let resolved = CanonicalLogicalPath.resolvedPromptPath(scopePath: scopePath, input: query)?.authoredPath
                    ?? query.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !resolved.isEmpty else { return }
                comp.activeStep.setArgument(.string(resolved), for: activeParam.id)
            case .text:
                let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    comp.activeStep.setArgument(.string(trimmed), for: activeParam.id)
                } else if activeParam.isOptional {
                    comp.activeStep.setBinding(nil, for: activeParam.id)
                } else {
                    return
                }
            }
            updateCompositionParameters(comp, advance: true, executeIfReady: executeIfReady, modifiers: explicitModifiers)
        } else if executeIfReady && comp.isFullyBound {
            runReadyComposition(comp, modifiers: explicitModifiers)
        }
    }

    // MARK: - Results Container

    @ViewBuilder
    private func resultsContainer(activeItemID: LauncherItem.ID?) -> some View {
        if let options = presentation.commandOptions {
            let rows = currentCommandOptionRows(for: options)
            LauncherCommandOptionsListView(
                session: options,
                rows: rows,
                selectedRowID: options.selectedRowID ?? rows.first?.id,
                isLoadingCompletions: isLoadingCompletions
            ) { row in
                applyCommandOptionRow(row, allowExecute: true)
            }
        } else if let comp = presentation.composition {
            compositionResultsView(comp)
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
                            for: item.dispositionSupport,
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
                            onRenamePreset: presetRenameHandler(for: item),
                            onDeletePreset: presetDeleteHandler(for: item)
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
        guard presentation.composition == nil, rankedInput?.text == query,
              rankedInput?.mode == .invalidURL else { return nil }
        return String(localized: "This URL can’t be opened")
    }

    @ViewBuilder
    private func emptyStateView(for tab: LauncherTab) -> some View {
        if invalidURLMessage == nil {
            if activeScope?.mode == .actions {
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
            || (showsKeyboardHints && (isEditingCompositionText || horizontalSizeClass != .compact))
    }

    @ViewBuilder
    private func targetFooter(activeItem: LauncherItem?) -> some View {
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
        } else {
            HStack(spacing: 12) {
                if recordingTarget != nil {
                    Text(recordingHint ?? "Press a shortcut · ⌫ clear · Esc cancel")
                        .font(.caption)
                        .foregroundStyle(recordingHint == nil ? Color.primary : Color.orange)
                        .fontWeight(.medium)
                        .accessibilityIdentifier("launcher-footer-recording")
                } else if isEditingCompositionText {
                    #if targetEnvironment(macCatalyst)
                    HStack(spacing: 12) {
                        keyHint("↩", label: "Continue")
                        keyHint("⇧↩", label: "New line")
                    }
                    .font(.caption)
                    .accessibilityIdentifier("launcher-footer-composition-text")
                    #endif
                } else if let activeItem,
                          let suffix = WorkspaceNavigationPolicy.feedforwardSuffix(
                              for: activeItem.dispositionSupport,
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

                let canPinOrHotkey = presentation.commandOptions == nil
                    && (presentation.composition == nil || presentation.composition?.savedPipelineID != nil)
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
                        if canPinOrHotkey, let pinHint = keymap.displayString(forCommandID: CommandID.launcherTogglePin) {
                            keyHint(pinHint, label: "pin")
                        }
                        if canPinOrHotkey, let recordHint = keymap.displayString(forCommandID: CommandID.launcherRecordHotkey) {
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

    private func keyHint(_ key: String, label: String) -> some View {
        HStack(spacing: 3) {
            Text(key)
                .fontWeight(.semibold)
            Text(label)
        }
    }

    // MARK: - Inline Hotkey Capture

    private func startRecording(for item: LauncherItem) {
        guard let target = item.target else { return }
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

    // MARK: - Save Preset

    private func presetRenameHandler(for item: LauncherItem) -> (() -> Void)? {
        guard case .launcherPreset(let presetID) = item.target,
              let preset = keymap.preset(id: presetID)
        else { return nil }
        return {
            stopRecording(restoreFocus: false)
            renamePresetDraft = preset.title
            renamingPreset = preset
        }
    }

    private func presetDeleteHandler(for item: LauncherItem) -> (() -> Void)? {
        guard case .launcherPreset(let presetID) = item.target else { return nil }
        return {
            if recordingTarget == item.target {
                stopRecording(restoreFocus: false)
            }
            keymap.deletePreset(id: presetID)
        }
    }

    private func beginSavePreset() {
        let scopeName = activeScope?.breadcrumbs.last?.title
        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if let scopeName, !trimmedQuery.isEmpty {
            presetNameDraft = "\(scopeName): \(trimmedQuery)"
        } else if let scopeName {
            presetNameDraft = "\(selectedTab.title) in \(scopeName)"
        } else if !trimmedQuery.isEmpty {
            presetNameDraft = "\(selectedTab.title): \(trimmedQuery)"
        } else {
            presetNameDraft = "Open \(selectedTab.title)"
        }
        isSearchFocused = false
        showingSavePresetAlert = true
    }

    private func commitSavePreset() {
        let trimmed = presetNameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            isSearchFocused = true
            return
        }
        let preset = LauncherPreset(title: trimmed, spec: presentation.spec)
        keymap.savePreset(preset)
        isSearchFocused = true
    }

    // MARK: - Actions & Navigation

    private func handleLauncherScopedCommand(_ commandID: String) {
        if presentation.commandOptions != nil {
            return
        }
        if let comp = presentation.composition {
            guard let target = comp.reusableTarget else { return }
            let label = compositionDisplayLabel(comp)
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
        case CommandID.launcherSavePreset:
            beginSavePreset()
        default:
            break
        }
    }

    private func dismissLauncher() {
        isSearchFocused = false
        onDismiss()
    }

    private func selectTab(_ tab: LauncherTab) {
        guard presentation.commandOptions == nil, presentation.composition == nil else { return }
        let current = activeScope
        let hasDescendants = current.map { cachedVisibleParentScopes.contains($0.logicalPath) } ?? false
        let nextScope = LauncherScope.resolvedScope(
            forSwitchingTo: tab,
            current: current,
            hasVisibleDescendants: hasDescendants
        )
        let nextPathScope = nextScope.map { LauncherPathScope(path: $0.logicalPath, mode: $0.mode) }
        guard presentation.spec.tab != tab || presentation.spec.pathScope != nextPathScope else { return }
        var next = presentation
        next.spec.pathScope = nextPathScope
        next.spec.tab = tab
        presentation = next
    }

    private func moveSelection(by delta: Int) {
        if var options = presentation.commandOptions {
            let ids = currentCommandOptionRows(for: options).map(\.id)
            options.selectedRowID = offsetSelection(options.selectedRowID ?? ids.first, by: delta, in: ids)
            presentation.commandOptions = options
            keyboardScrollToken &+= 1
            return
        }
        if let draft = presentation.composition {
            if draft.isPickingNextPipeCommand {
                let ids = rankedPipeCommands(for: draft).map(\.descriptor.id)
                selectedPipeCommandID = offsetSelection(selectedPipeCommandID, by: delta, in: ids)
            } else {
                let ids = compositionCompletions.map(\.id)
                compositionSession.selectedCompletionID = offsetSelection(compositionSession.selectedCompletionID, by: delta, in: ids)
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
        if presentation.commandOptions != nil {
            drillInSelectedCommandOption(allowExecute: false)
            return
        }
        if presentation.composition != nil {
            advanceCompositionSlot(executeIfReady: false)
            return
        }
        guard let item = selectedItem else { return }
        let isParameterized = item.target.map {
            store.commandCatalog.isParameterized($0)
        } ?? false
        if item.isCommand, (mode == .rightArrow || !isParameterized), openCommandOptionsIfSupported(for: item) {
            return
        }
        if item.isCreate, mode == .rightArrow, openCommandOptionsIfSupported(for: item) {
            return
        }
        switch LauncherRanker.tabTransition(
            for: item,
            currentScope: activeScope,
            isParameterizedCommand: isParameterized,
            visibleParentScopes: cachedVisibleParentScopes,
            pathCatalog: store.pathCatalog,
            mode: mode
        ) {
        case .composeCommand:
            activate(item)
        case .enterSubtree(let logicalPath):
            parentSelectionStack.append(item.id)
            presentation.spec.pathScope = LauncherPathScope(path: logicalPath, mode: .subtree)
            presentation.spec.query = ""
        case .lockTargetActions(let logicalPath):
            parentSelectionStack.append(item.id)
            presentation.spec.pathScope = LauncherPathScope(path: logicalPath, mode: .actions)
            presentation.spec.query = ""
        case .fillQuery(let title):
            presentation.spec.query = title
        case .none:
            break
        }
    }

    private func popScopeLevel() {
        guard !isRefreshingComposition else { return }
        let hadScope = activeScope != nil
        let hadQuery = !query.isEmpty
        let outcome = presentation.popTopContext(
            activeScope: activeScope,
            hasVisibleDescendants: activeScope.map { cachedVisibleParentScopes.contains($0.logicalPath) } ?? false
        )
        switch outcome {
        case .poppedOptionsTier:
            compositionSession.reset()
        case .exitedOptions(let parentItemID):
            compositionSession.reset()
            if let parentItemID {
                if hadQuery {
                    pendingRestoredSelectionID = parentItemID
                }
                selectedItemID = parentItemID
            }
        case .updatedComposition(let comp):
            compositionSession.reset()
            updateCompositionParameters(comp, advance: false, executeIfReady: false)
        case .exitedComposition:
            compositionSession.reset()
        case .poppedScope:
            if hadScope, let restoredSelection = parentSelectionStack.popLast() {
                pendingRestoredSelectionID = restoredSelection
                selectedItemID = restoredSelection
            }
        case .clearedLockedDisposition, .noop:
            break
        }
    }

    // MARK: - Command Options Drill-Down

    private func currentCommandOptionRows(for options: LauncherCommandOptionsSession) -> [LauncherOptionRow] {
        options.rows(
            query: query,
            catalog: store.commandCatalog,
            completions: compositionCompletions
        )
    }

    private func openCommandOptionsIfSupported(for item: LauncherItem) -> Bool {
        if case .create(let path) = item.kind {
            let dispositionSupport = item.dispositionSupport
            guard dispositionSupport != .none else { return false }
            let logical = store.pathCatalog.canonicalLogicalPath(forStorage: path)
            let initialDisposition = presentation.lockedDisposition ?? dispositionSupport.defaultDisposition
            presentation.commandOptions = LauncherCommandOptionsSession(
                commandID: "workspace.create-note-at-path",
                title: "Open \(item.displayTitle)",
                systemImage: "doc.badge.plus",
                footerVerb: "open",
                baseTarget: .path(logical),
                parameters: [],
                boundArguments: [:],
                dispositionSupport: dispositionSupport,
                initialDisposition: initialDisposition,
                parentLauncherItemID: item.id,
                createPath: path
            )
            presentation.spec.query = ""
            return true
        }
        guard case .command(let descriptor, let typedTitle) = item.kind else { return false }
        let (canonicalID, initialBoundArgs): (String, [String: CommandValue]) = {
            switch descriptor.target {
            case .command(let id): return (id, [:])
            case .parameterizedCommand(let id, let bound): return (id, bound)
            case .scopedCommand(let id, _): return (id, [:])
            default: return (descriptor.target.storageID, [:])
            }
        }()
        let execDescriptor = store.commandCatalog.command(id: canonicalID)
        let parameters = execDescriptor?.parameters ?? []
        let dispositionSupport = item.dispositionSupport
        guard LauncherCommandOptionsSession.supportsOptions(
            parameters: parameters,
            dispositionSupport: dispositionSupport
        ) else {
            return false
        }

        var boundArgs = initialBoundArgs
        let textParamID = BuiltInExecutableCommands.definition(for: canonicalID)?.launcherTextParameterID
        if let textParamID, let typedTitle, !typedTitle.isEmpty, boundArgs[textParamID] == nil {
            boundArgs[textParamID] = .string(typedTitle)
        }
        let initialDisposition = presentation.lockedDisposition
            ?? dispositionSupport.defaultDisposition
        let isSaveableTarget: Bool = switch descriptor.target {
        case .command, .parameterizedCommand: true
        default: false
        }
        let canSaveAsCommand = isSaveableTarget
            && WorkspaceCommandRouter.shared.commandPipelineCatalog(pluginHost: store.pluginHost)
                .contains(where: { $0.id == CommandID.normalize(canonicalID) })

        presentation.commandOptions = LauncherCommandOptionsSession(
            commandID: canonicalID,
            title: descriptor.title,
            systemImage: descriptor.systemImage,
            footerVerb: descriptor.footerVerb,
            baseTarget: descriptor.target,
            parameters: parameters,
            boundArguments: boundArgs,
            dispositionSupport: dispositionSupport,
            initialDisposition: initialDisposition,
            parentLauncherItemID: item.id,
            textParameterID: textParamID,
            canSaveAsCommand: canSaveAsCommand
        )
        presentation.spec.query = ""
        return true
    }

    private func drillInSelectedCommandOption(allowExecute: Bool) {
        guard let options = presentation.commandOptions else { return }
        let rows = currentCommandOptionRows(for: options)
        let targetRow = rows.first(where: { $0.id == options.selectedRowID }) ?? rows.first
        guard let targetRow else { return }
        applyCommandOptionRow(targetRow, allowExecute: allowExecute)
    }

    private func applyCommandOptionRow(_ row: LauncherOptionRow, allowExecute: Bool) {
        guard var options = presentation.commandOptions else { return }
        switch options.drillIn(row: row, allowExecute: allowExecute) {
        case .drilled, .updatedValue:
            compositionSession.reset()
            presentation.commandOptions = options
            if options.isEditingTextParameter, let param = options.activeParameter {
                presentation.spec.query = options.boundArguments[param.id]?.stringValue ?? ""
            } else {
                presentation.spec.query = ""
            }
        case .execute:
            executeCommandOptions(options, explicitModifiers: nil)
        case .savePipeline(let title):
            saveCommandOptionsAsPipeline(options, title: title)
        case .noop:
            break
        }
    }

    private func saveCommandOptionsAsPipeline(_ options: LauncherCommandOptionsSession, title: String) {
        let pipeline = options.makeSavedPipeline(title: title)
        let commands = WorkspaceCommandRouter.shared.commandPipelineCatalog(pluginHost: store.pluginHost)
        compositionSession.save(
            pipeline, commands: commands, catalog: store.commandCatalog, registry: composites,
            isCurrent: { presentation.commandOptions == options }
        ) { saved in
            compositionSession.reset()
            presentation.commandOptions = nil
            presentation.spec.tab = .commands
            presentation.spec.pathScope = nil
            presentation.spec.query = saved.title
            refreshTabs(resetSelection: false)
            let savedTarget = CommandTarget.pipeline(id: saved.id)
            let savedItemID = rankedItemsByTab[.commands]?.first(where: { $0.target == savedTarget })?.id
            pendingRestoredSelectionID = savedItemID
            selectedItemID = savedItemID
            isSearchFocused = true
        }
    }

    private func executeCommandOptions(
        _ options: LauncherCommandOptionsSession,
        explicitModifiers: NavigationModifiers?,
        resolvedDispositionOverride: OpenDisposition? = nil
    ) {
        if let missingParamID = options.firstAskParameterID {
            var prompting = options
            prompting.executeAfterNextPick = true
            prompting.tierStack = [.root, .parameter(missingParamID)]
            prompting.selectionStack = ["option.param.\(missingParamID)"]
            prompting.selectedRowID = nil
            compositionSession.reset()
            presentation.commandOptions = prompting
            presentation.spec.query = ""
            isSearchFocused = true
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

        let effectiveDisposition: OpenDisposition?
        if let resolvedDispositionOverride {
            effectiveDisposition = resolvedDispositionOverride
        } else {
            let modifierOverride = WorkspaceNavigationPolicy.modifierDisposition(
                for: options.dispositionSupport,
                surface: .launcher,
                modifiers: modifiers,
                modifierMap: keymap.navigationModifiers
            )
            effectiveDisposition = modifierOverride ?? options.selectedDisposition
        }

        clearMacKeyModifiers()
        if let createPath = options.createPath {
            isSearchFocused = false
            historyStore.recordUse(target: options.baseTarget)
            onCreateNote(createPath, effectiveDisposition)
            return
        }
        historyStore.recordUse(target: options.baseTarget)

        if let execDescriptor = store.commandCatalog.command(id: options.commandID),
           !execDescriptor.parameters.isEmpty {
            let explicitStepDisposition = (effectiveDisposition != options.dispositionSupport.defaultDisposition)
                ? effectiveDisposition : nil
            var comp = LauncherPipelineComposition(
                canonicalCommandID: execDescriptor.id,
                title: execDescriptor.title,
                parameterSummary: execDescriptor.parameterSummary,
                baseParameters: execDescriptor.parameters,
                outputFields: execDescriptor.outputFields,
                boundArguments: options.boundArguments,
                disposition: explicitStepDisposition,
                activeParameterIndex: execDescriptor.parameters.count
            )
            if let firstUnbound = comp.activeStep.firstUnboundParameterIndex {
                comp.activeParameterIndex = firstUnbound
                presentation.commandOptions = nil
                presentation.composition = comp
                presentation.spec.query = ""
                isSearchFocused = execDescriptor.parameters[firstUnbound].kind != .text
                return
            }
            isSearchFocused = false
            onRunComposedCommand(comp, effectiveDisposition)
            return
        }

        isSearchFocused = false
        if let cmd = executableCommands[options.baseTarget] {
            onRunCommand(cmd, options.typedTitleArgument, effectiveDisposition)
        }
    }

    private func submitSelectedItem(explicitModifiers: NavigationModifiers? = nil) {
        if let options = presentation.commandOptions {
            if options.isEditingSaveTitle {
                var updated = options
                let fallback = updated.resolvedTitle(catalog: store.commandCatalog)
                if case .savePipeline(let title) = updated.commitSaveTitle(value: query, fallbackTitle: fallback) {
                    saveCommandOptionsAsPipeline(updated, title: title)
                }
                return
            }
            if options.isEditingTextParameter {
                var updated = options
                switch updated.commitTextParameter(value: query) {
                case .execute:
                    presentation.commandOptions = updated
                    presentation.spec.query = ""
                    executeCommandOptions(updated, explicitModifiers: explicitModifiers)
                case .drilled, .updatedValue:
                    compositionSession.reset()
                    presentation.commandOptions = updated
                    presentation.spec.query = ""
                case .savePipeline(let title):
                    saveCommandOptionsAsPipeline(updated, title: title)
                case .noop:
                    break
                }
                return
            }
            if explicitModifiers != nil {
                if options.currentTier != .root {
                    let rows = currentCommandOptionRows(for: options)
                    if let targetRow = rows.first(where: { $0.id == options.selectedRowID }) ?? rows.first {
                        var updated = options
                        let result = updated.applyAndExecute(row: targetRow)
                        if result.shouldExecute {
                            presentation.commandOptions = updated
                            executeCommandOptions(
                                updated,
                                explicitModifiers: explicitModifiers,
                                resolvedDispositionOverride: result.resolvedDisposition
                            )
                            return
                        }
                    }
                }
                executeCommandOptions(options, explicitModifiers: explicitModifiers)
                return
            }
            drillInSelectedCommandOption(allowExecute: true)
            return
        }
        if presentation.composition != nil {
            advanceCompositionSlot(executeIfReady: true, explicitModifiers: explicitModifiers)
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
        if presentation.composition != nil {
            advanceCompositionSlot(executeIfReady: true)
            return
        }
        refreshRankingIfInputChanged()
        guard let input = rankedInput else { return }
        let isActionsMode = activeScope?.mode == .actions
        if let item = selectedItem, item.urlAction != nil || !input.canCreateNote || selectedTab == .commands || isActionsMode {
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
            historyStore.recordUse(target: LauncherRanker.pathTarget(forStoragePath: existing, pathCatalog: store.pathCatalog))
            isSearchFocused = false
            onOpenNote(existing, presentation.effectiveDisposition(modifierOverride: nil))
        } else {
            clearMacKeyModifiers()
            isSearchFocused = false
            onCreateNote(createPath, presentation.effectiveDisposition(modifierOverride: nil))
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
        guard let target = item.target else { return }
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

        let modifierOverride = WorkspaceNavigationPolicy.modifierDisposition(
            for: item.dispositionSupport,
            surface: .launcher,
            modifiers: modifiers,
            modifierMap: keymap.navigationModifiers
        )
        let resolvedDisposition: OpenDisposition? = {
            guard item.dispositionSupport != .none else { return nil }
            if let preferred = presentation.effectiveDisposition(modifierOverride: modifierOverride) {
                return preferred
            }
            return WorkspaceNavigationPolicy.resolve(
                support: item.dispositionSupport,
                surface: .launcher,
                modifiers: modifiers,
                modifierMap: keymap.navigationModifiers
            )
        }()

        switch item.kind {
        case .note(let path, _, _):
            historyStore.recordUse(target: LauncherRanker.pathTarget(forStoragePath: path, pathCatalog: store.pathCatalog))
            isSearchFocused = false
            onOpenNote(path, resolvedDisposition)
        case .folder(let path):
            let dir = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            let logical = dir.isEmpty ? WorkspacePath.rootLogicalPath : "/\(dir)"
            if let existing = store.pathCatalog.resolveStoragePath(forLogical: logical) {
                historyStore.recordUse(target: LauncherRanker.pathTarget(forStoragePath: existing, pathCatalog: store.pathCatalog))
                isSearchFocused = false
                onOpenNote(existing, resolvedDisposition)
            } else if dir.isEmpty {
                historyStore.recordUse(target: .path(.root))
                isSearchFocused = false
                if let startPath = store.resolvedStartPageStoragePath {
                    onOpenNote(startPath, resolvedDisposition)
                }
            } else {
                clearMacKeyModifiers()
                historyStore.recordUse(target: .logicalPath(dir))
                isSearchFocused = false
                onCreateNote("\(dir).md", resolvedDisposition)
            }
        case .create(let path):
            clearMacKeyModifiers()
            isSearchFocused = false
            onCreateNote(path, resolvedDisposition)
        case .urlAction(let action):
            activateURLAction(action, disposition: resolvedDisposition)
        case .command(let descriptor, let typedTitle):
            clearMacKeyModifiers()
            if descriptor.target == .globalCommand(CommandID.launcherSavePreset) {
                beginSavePreset()
                return
            }
            historyStore.recordUse(target: descriptor.target)
            if let cmd = lookupExecutableCommand(for: descriptor) {
                if case .launcherPreset = descriptor.target {
                    // Preset keeps the Launcher open and updates in place.
                } else {
                    isSearchFocused = false
                }
                let commandOverride = item.dispositionSupport == .none
                    ? nil
                    : presentation.effectiveDisposition(modifierOverride: modifierOverride)
                onRunCommand(cmd, typedTitle, commandOverride)
            }
        }
    }

    private func resolveURL(_ address: String, _ inferred: WorkspaceWebAddress?) -> ResolvedWorkspaceURL? {
        WorkspaceNavigator.resolveURL(address, inferring: inferred, pluginHost: store.pluginHost)
    }

    private func activateURLAction(_ action: LauncherURLAction, disposition: OpenDisposition?) {
        let submittedPresentation = presentation
        let input = LauncherRanker.resolveInput(submittedPresentation.spec.query, resolveURL: resolveURL)
        guard let target = input.urlTarget,
              let currentAction = LauncherURLAction.available(for: target).first(where: action.matchesSelection) else {
            refreshTabs(resetSelection: true)
            return
        }
        if action.operation == .copy {
            pendingURLOpen = nil
            UIPasteboard.general.string = target.url.absoluteString
            urlFeedback = String(localized: "Link copied")
            return
        }

        guard pendingURLOpen == nil else { return }
        let requestID = UUID()
        pendingURLOpen = requestID
        urlFeedback = nil
        onOpenURLAction(currentAction, disposition) { opened in
            guard pendingURLOpen == requestID else { return }
            pendingURLOpen = nil
            guard presentation == submittedPresentation else { return }
            if opened {
                isSearchFocused = false
                onDismiss()
            } else {
                urlFeedback = String(localized: "This URL couldn’t be opened")
            }
        }
    }

    private func lookupExecutableCommand(for descriptor: LauncherCommandDescriptor) -> LauncherCommand? {
        executableCommands[descriptor.target] ?? resolveCommandForTarget(descriptor.target)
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

    private func resolvedBreadcrumbs(for item: LauncherItem) -> [LauncherResolvedBreadcrumb] {
        let relative = LauncherRanker.relativeBreadcrumbs(for: item, in: activeScope)
        return resolvedBreadcrumbs(from: relative)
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
        case .create:
            return nil
        case .urlAction(let action):
            return .system(action.systemImage)
        case .command(let descriptor, _):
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
    let onRenamePreset: (() -> Void)?
    let onDeletePreset: (() -> Void)?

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

                if onRenamePreset != nil || onDeletePreset != nil {
                    Divider()

                    if let onRenamePreset {
                        Button {
                            onRenamePreset()
                        } label: {
                            Label("Rename Command…", systemImage: "pencil")
                        }
                    }

                    if let onDeletePreset {
                        Button(role: .destructive) {
                            onDeletePreset()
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
        case .create: return "launcher-row-create"
        case .urlAction(let action):
            switch action.operation {
            case .open: return "launcher-row-url-open"
            case .openExternally: return "launcher-row-url-external"
            case .copy: return "launcher-row-url-copy"
            }
        case .command: return "launcher-row-cmd:action"
        }
    }

    @ViewBuilder
    private var subtitleRow: some View {
        if let command = item.commandDescriptor {
            if let typedTitle = item.commandTypedTitle, !typedTitle.isEmpty {
                Text("Create “\(typedTitle)”")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            } else if let subtitle = command.subtitle, !subtitle.isEmpty, command.boundTarget == nil {
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        } else if let action = item.urlAction, action.operation == .open {
            Text(action.target.url.absoluteString)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
        } else if !breadcrumbs.isEmpty || item.isCreate || item.isFolder {
            HStack(spacing: 4) {
                if item.isCreate {
                    Text(breadcrumbs.isEmpty ? "Create note" : "Create in")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .fixedSize()
                }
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

            if item.isCreate {
                Image(systemName: "plus.circle")
                    .font(.subheadline)
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 28, height: 28)
                    .accessibilityHidden(true)
            } else if item.target != nil && !isRecordingHotkey && (item.isLauncherPinned || (showsKeyboardHints && (isSelected || isHovered))) {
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

/// Full-area borderless wrapping UITextView used for `.text` slots in composable omnibar commands.
/// Plain Return (and ⌘Return) submits immediately; Shift+Return inserts a newline; Backspace when
/// empty pops back to the previous parameter pill; Esc dismisses.
private struct CompositionPromptTextView: UIViewRepresentable {
    @Binding var text: String
    let placeholder: String
    let focusToken: Int
    let onSubmit: (NavigationModifiers?) -> Void
    let onBackspaceWhenEmpty: () -> Void
    let onCancel: () -> Void
    let onLauncherCommand: (String) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIView(context: Context) -> PromptUITextView {
        let tv = PromptUITextView()
        tv.delegate = context.coordinator
        tv.handlers = context.coordinator
        tv.backgroundColor = .clear
        tv.font = UIFont.systemFont(ofSize: 16)
        tv.textColor = .label
        tv.tintColor = .label
        tv.textContainerInset = UIEdgeInsets(top: 16, left: 14, bottom: 16, right: 14)
        tv.alwaysBounceVertical = true
        tv.keyboardDismissMode = .none
        tv.accessibilityIdentifier = "launcher-composition-text-input"
        tv.accessibilityLabel = placeholder
        #if targetEnvironment(macCatalyst)
        tv.focusEffect = nil
        #endif
        tv.placeholderLabel.text = placeholder
        tv.placeholderLabel.isHidden = !text.isEmpty
        tv.text = text
        context.coordinator.lastFocusToken = focusToken
        DispatchQueue.main.async {
            if tv.window != nil, !tv.isFirstResponder {
                tv.becomeFirstResponder()
            }
        }
        return tv
    }

    func updateUIView(_ tv: PromptUITextView, context: Context) {
        context.coordinator.parent = self
        tv.handlers = context.coordinator
        if tv.text != text {
            tv.text = text
        }
        if tv.placeholderLabel.text != placeholder {
            tv.placeholderLabel.text = placeholder
            tv.accessibilityLabel = placeholder
        }
        tv.placeholderLabel.isHidden = !text.isEmpty
        if context.coordinator.lastFocusToken != focusToken {
            context.coordinator.lastFocusToken = focusToken
            DispatchQueue.main.async {
                if tv.window != nil, !tv.isFirstResponder {
                    tv.becomeFirstResponder()
                }
            }
        }
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: CompositionPromptTextView
        var lastFocusToken: Int = -1

        init(parent: CompositionPromptTextView) {
            self.parent = parent
        }

        func textViewDidChange(_ textView: UITextView) {
            let next = textView.text ?? ""
            if let promptView = textView as? PromptUITextView {
                promptView.placeholderLabel.isHidden = !next.isEmpty
            }
            if parent.text != next {
                parent.text = next
            }
        }

        func submit(_ modifiers: NavigationModifiers? = nil) { parent.onSubmit(modifiers) }
        func backspaceWhenEmpty() { parent.onBackspaceWhenEmpty() }
        func cancel() { parent.onCancel() }
        func launcherCommand(_ commandID: String) { parent.onLauncherCommand(commandID) }
    }

    final class PromptUITextView: UITextView {
        weak var handlers: Coordinator?
        let placeholderLabel: UILabel = {
            let label = UILabel()
            label.font = UIFont.systemFont(ofSize: 16)
            label.textColor = .tertiaryLabel
            label.numberOfLines = 0
            label.translatesAutoresizingMaskIntoConstraints = false
            return label
        }()

        override init(frame: CGRect, textContainer: NSTextContainer?) {
            super.init(frame: frame, textContainer: textContainer)
            addSubview(placeholderLabel)
            NSLayoutConstraint.activate([
                placeholderLabel.topAnchor.constraint(equalTo: topAnchor, constant: 16),
                placeholderLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 19),
                placeholderLabel.trailingAnchor.constraint(lessThanOrEqualTo: frameLayoutGuide.trailingAnchor, constant: -19),
            ])
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window != nil && !isFirstResponder {
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.window != nil, !self.isFirstResponder else { return }
                    self.becomeFirstResponder()
                }
            }
        }

        override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
            for press in presses {
                guard let key = press.key else { continue }
                if key.keyCode == .keyboardReturnOrEnter || key.keyCode == .keypadEnter {
                    let mods = key.modifierFlags
                    if mods.contains(.command) {
                        handlers?.submit(NavigationModifiers(uiKeyModifierFlags: mods))
                        return
                    }
                    if mods.contains(.shift) || mods.contains(.alternate) {
                        super.pressesBegan(presses, with: event)
                        return
                    }
                    handlers?.submit(nil)
                    return
                }
                if key.keyCode == .keyboardEscape {
                    handlers?.cancel()
                    return
                }
                if key.keyCode == .keyboardTab, key.modifierFlags.contains(.shift) {
                    handlers?.backspaceWhenEmpty()
                    return
                }
                if key.keyCode == .keyboardDeleteOrBackspace, (text ?? "").isEmpty {
                    handlers?.backspaceWhenEmpty()
                    return
                }
            }
            super.pressesBegan(presses, with: event)
        }

        override var keyCommands: [UIKeyCommand]? {
            var commands: [UIKeyCommand] = [
                UIKeyCommand(
                    input: UIKeyCommand.inputEscape,
                    modifierFlags: [],
                    action: #selector(handleCancel)
                ),
                UIKeyCommand(
                    input: "\r",
                    modifierFlags: [.command],
                    action: #selector(handleModifierSubmit(_:))
                ),
                UIKeyCommand(
                    input: "\r",
                    modifierFlags: [.command, .alternate],
                    action: #selector(handleModifierSubmit(_:))
                ),
                UIKeyCommand(
                    input: "\r",
                    modifierFlags: [.command, .shift],
                    action: #selector(handleModifierSubmit(_:))
                ),
            ]
            let scopedBindings = MainActor.assumeIsolated { KeymapStore.shared.activeLauncherScopedBindings() }
            for (commandID, binding) in scopedBindings {
                commands.append(UIKeyCommand(
                    title: "",
                    action: #selector(handleLauncherScopedCommand(_:)),
                    input: binding.key.uiKeyCommandInput,
                    modifierFlags: binding.modifiers.uiKeyModifierFlags,
                    propertyList: commandID
                ))
            }
            for command in commands {
                command.wantsPriorityOverSystemBehavior = true
            }
            return commands
        }

        @objc private func handleModifierSubmit(_ command: UIKeyCommand) {
            handlers?.submit(NavigationModifiers(uiKeyModifierFlags: command.modifierFlags))
        }
        @objc private func handleCancel() { handlers?.cancel() }
        @objc private func handleLauncherScopedCommand(_ command: UIKeyCommand) {
            guard let raw = command.propertyList as? String else { return }
            handlers?.launcherCommand(raw)
        }
        #if targetEnvironment(macCatalyst)
        @objc func cancelOperation(_ sender: Any?) {
            handleCancel()
        }
        #endif
    }
}
