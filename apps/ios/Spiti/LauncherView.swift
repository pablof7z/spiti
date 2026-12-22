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
    let onCreateNote: (String) -> Void
    let onOpenURLAction: (LauncherURLAction, OpenDisposition?, @escaping (Bool) -> Void) -> Void
    let globalCommandsProvider: () -> [LauncherCommand]
    let scopedCommandsProvider: (CanonicalLogicalPath) -> [LauncherCommand]
    let resolveCommandForTarget: (_ target: CommandTarget) -> LauncherCommand?
    let onRunCommand: (LauncherCommand, _ typedTitle: String?, _ disposition: OpenDisposition?) -> Void
    let onRunComposedCommand: (LauncherCommandComposition, _ disposition: OpenDisposition?) -> Void
    let onDismiss: () -> Void

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @ObservedObject private var keymap = KeymapStore.shared
    @State private var selectedItemID: LauncherItem.ID?
    @State private var keyboardScrollToken: Int = 0
    @State private var compositionCompletions: [PluginCommandCompletion] = []
    @State private var selectedCompletionID: String?
    @State private var isLoadingCompletions: Bool = false
    @State private var compositionMutationToken: UInt64 = 0

    private var isEditingCompositionText: Bool {
        presentation.composition?.activeParameter?.kind == .text
    }
    @State private var completionFetchGeneration: UInt64 = 0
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
        let scope: CanonicalLogicalPath?
        let showHiddenPaths: Bool
    }

    @State private var cachedCommandsVersion: CommandsVersion? = nil
    @State private var urlFeedback: String?
    @State private var pendingURLOpen: UUID?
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
        onCreateNote: @escaping (String) -> Void,
        onOpenURLAction: @escaping (LauncherURLAction, OpenDisposition?, @escaping (Bool) -> Void) -> Void,
        globalCommandsProvider: @escaping () -> [LauncherCommand],
        scopedCommandsProvider: @escaping (CanonicalLogicalPath) -> [LauncherCommand],
        resolveCommandForTarget: @escaping (_ target: CommandTarget) -> LauncherCommand?,
        onRunCommand: @escaping (LauncherCommand, _ typedTitle: String?, _ disposition: OpenDisposition?) -> Void,
        onRunComposedCommand: @escaping (LauncherCommandComposition, _ disposition: OpenDisposition?) -> Void,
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
            entries: cachedActiveEntries.isEmpty ? store.index.entries.filter { !$0.isArchived } : cachedActiveEntries,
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
        if let comp = presentation.composition {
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
            refreshCompositionCompletionsIfNeeded()
            if LauncherPerfProbe.shared.isEnabled {
                LauncherPerfProbe.shared.markLauncherReady(entryCount: store.index.entries.filter { !$0.isArchived }.count)
            }
        }
        .onDisappear {
            pendingURLOpen = nil
            compositionMutationToken &+= 1
            stopRecording(restoreFocus: false)
        }
        .onChange(of: presentation.spec) { previous, current in
            pendingURLOpen = nil
            if previous.query != current.query { urlFeedback = nil }
            refreshTabs(resetSelection: true, recordPerf: true)
            refreshCompositionCompletionsIfNeeded()
        }
        .onChange(of: presentation.composition) { _, _ in
            pendingURLOpen = nil
            urlFeedback = nil
            refreshCompositionCompletionsIfNeeded()
        }
        .onChange(of: presentation.selectionToken) { _, _ in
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
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("launcher-modal")
    }

    private var isRootTabsActive: Bool {
        presentation.composition == nil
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
            let filtered = store.index.entries.filter { !$0.isArchived }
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
                case .scopedCommand, .quickAction, .template, .launcherPreset, .parameterizedCommand:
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
        if resetSelection {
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

    private var searchHeader: some View {
        HStack(spacing: 8) {
            if presentation.composition == nil {
                Menu {
                    Picker("Launcher View", selection: Binding(
                        get: { selectedTab },
                        set: { newTab in
                            selectTab(newTab)
                            isSearchFocused = true
                        }
                    )) {
                        ForEach(LauncherTab.allCases) { tab in
                            Label("\(tab.title) (\(tab.shortcutHint))", systemImage: tab.systemImage)
                                .tag(tab)
                        }
                    }
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: selectedTab.selectedSystemImage)
                            .font(.system(size: 14, weight: .medium))
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(.tertiary)
                    }
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 5)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(Color(uiColor: .secondarySystemFill))
                    )
                    .contentShape(Rectangle())
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .help("Switch Launcher view (\(selectedTab.title), \(selectedTab.shortcutHint))")
                .accessibilityLabel("Launcher view: \(selectedTab.title)")
                .accessibilityIdentifier("launcher-view-switcher")
            }

            if let comp = presentation.composition {
                compositionHeaderPrefix(comp)
                    .layoutPriority(0)
            }

            if let scope = activeScope {
                scopeBreadcrumbPrefix(scope)
                    .layoutPriority(0)
            }

            if isEditingCompositionText {
                Spacer(minLength: 0)
            } else {
                QuickOpenTextField(
                    text: queryBinding,
                    placeholder: searchPlaceholder,
                    isFocused: $isSearchFocused,
                    querySelection: presentation.querySelection,
                    selectionToken: presentation.selectionToken,
                    accessibilityIdentifier: "launcher-input",
                    accessibilityLabel: "Search notes, commands, or actions",
                    onMoveUp: { moveSelection(by: -1) },
                    onMoveDown: { moveSelection(by: 1) },
                    onTab: { completeSelectedItem() },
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
                    onSelectTab: { tab in
                        selectTab(tab)
                    },
                    onCancel: dismissLauncher
                )
                .frame(minWidth: 140, maxWidth: .infinity)
                .layoutPriority(1)
                .fixedSize(horizontal: false, vertical: true)
            }

            if !query.isEmpty {
                Button {
                    presentation.spec.query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
            }

            if horizontalSizeClass == .compact {
                Button("Cancel", action: dismissLauncher)
                    .font(.body)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func scopeBreadcrumbPrefix(_ activeScope: LauncherScope) -> some View {
        let resolved = resolvedBreadcrumbs(from: activeScope.breadcrumbs)
        let isActionsMode = activeScope.mode == .actions
        let hasDescendants = cachedVisibleParentScopes.contains(activeScope.logicalPath)
        return HStack(spacing: 5) {
            ForEach(resolved.indices, id: \.self) { index in
                if index > 0 {
                    Image(systemName: "chevron.forward")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.tertiary)
                        .accessibilityHidden(true)
                }
                Button {
                    if isActionsMode && index == resolved.count - 1 && !hasDescendants {
                        return
                    }
                    if let truncated = activeScope.truncated(to: index) {
                        presentation.spec.pathScope = LauncherPathScope(path: truncated.logicalPath, mode: truncated.mode)
                    } else {
                        presentation.spec.pathScope = nil
                    }
                } label: {
                    HStack(spacing: 4) {
                        if let icon = resolved[index].icon {
                            LauncherIconView(icon: icon, size: 15)
                        }
                        Text(resolved[index].title)
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                .buttonStyle(.plain)
            }
            if isActionsMode {
                Text("Actions")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(
                        Capsule(style: .continuous)
                            .fill(Color(uiColor: .tertiarySystemFill))
                    )
                    .accessibilityIdentifier("launcher-scope-actions-badge")
            } else {
                Image(systemName: "chevron.forward")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(Color(uiColor: .secondarySystemFill))
        )
        .accessibilityElement(children: .contain)
        .accessibilityLabel(
            isActionsMode
                ? "Actions for \(activeScope.breadcrumbs.map(\.title).joined(separator: ", "))"
                : "Scoped to \(activeScope.breadcrumbs.map(\.title).joined(separator: ", "))"
        )
        .accessibilityIdentifier("launcher-scope-breadcrumbs")
    }

    // MARK: - Composable Plugin Command Pills & Scoped Completion

    private func compositionDisplayLabel(_ comp: LauncherCommandComposition) -> String {
        store.pluginHost.formattedParameterizedTitle(
            canonicalCommandID: comp.canonicalCommandID,
            fallbackTitle: comp.title,
            parameterSummary: comp.parameterSummary,
            parameters: comp.allParameters,
            boundArguments: comp.boundArguments,
            includePluginPrefix: false
        )
    }

    @ViewBuilder
    private func compositionHeaderPrefix(_ comp: LauncherCommandComposition) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                if let logicalPath = comp.contextLogicalPath, !logicalPath.isEmpty {
                    let displayName = URL(fileURLWithPath: logicalPath).lastPathComponent
                    HStack(spacing: 4) {
                        Image(systemName: "doc.text")
                            .font(.system(size: 11, weight: .medium))
                        Text(displayName.isEmpty ? logicalPath : displayName)
                            .font(.system(size: 12.5, weight: .medium))
                            .lineLimit(1)
                    }
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(Color(uiColor: .secondarySystemFill))
                    )
                    .accessibilityIdentifier("launcher-composition-context-badge")
                }

                if let hostCmd = store.pluginHost.launcherCommands().first(where: { $0.canonicalCommandID == comp.canonicalCommandID }) {
                    Text("\(hostCmd.pluginDisplayName):")
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(.secondary)
                }

                ForEach(Array(comp.allParameters.enumerated()), id: \.element.id) { idx, param in
                    let isActive = (idx == comp.activeParameterIndex)
                    if param.kind == .text && isActive {
                        EmptyView()
                    } else if let boundValue = comp.boundArguments[param.id], !boundValue.isEmpty {
                        let label = store.pluginHost.displayTitle(
                            for: comp.canonicalCommandID,
                            parameterID: param.id,
                            value: boundValue
                        ) ?? boundValue
                        Button {
                            compositionMutationToken &+= 1
                            var updated = comp
                            updated.activeParameterIndex = idx
                            presentation.composition = updated
                            presentation.spec.query = ""
                            isSearchFocused = true
                        } label: {
                            Text(label)
                                .font(.system(size: 13.5, weight: .semibold))
                                .foregroundStyle(.primary)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(
                                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                                        .fill(Color(uiColor: .tertiarySystemFill))
                                )
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("launcher-composition-pill-\(param.id)")
                    } else if isActive {
                        Text(param.placeholder)
                            .font(.system(size: 13.5, weight: .medium))
                            .foregroundStyle(.primary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .fill(Color.spitiAccent.opacity(0.10))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .stroke(Color.spitiAccent.opacity(0.65), lineWidth: 1.25)
                            )
                            .accessibilityIdentifier("launcher-composition-pill-active-\(param.id)")
                    } else {
                        Text(param.placeholder)
                            .font(.system(size: 13.5, weight: .medium))
                            .foregroundStyle(.tertiary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .overlay(
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [3, 2]))
                                    .foregroundStyle(Color(uiColor: .separator))
                            )
                    }
                }
            }
        }
        .frame(maxWidth: 420)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("launcher-composition-header")
    }

    @ViewBuilder
    private func compositionResultsView(_ comp: LauncherCommandComposition) -> some View {
        if let activeParam = comp.activeParameter {
            switch activeParam.kind {
            case .entity:
                if compositionCompletions.isEmpty && !isLoadingCompletions {
                    ContentUnavailableView(
                        "No Matching \(activeParam.placeholder.capitalized)",
                        systemImage: "magnifyingglass",
                        description: Text("Try a different search term.")
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollViewReader { scrollProxy in
                        List {
                            ForEach(compositionCompletions) { option in
                                let isSelected = option.id == selectedCompletionID
                                Button {
                                    selectCompositionCompletion(option)
                                } label: {
                                    HStack(spacing: 10) {
                                        if let img = option.systemImage {
                                            Image(systemName: img)
                                                .font(.system(size: 14, weight: .medium))
                                                .foregroundStyle(isSelected ? .primary : .secondary)
                                                .frame(width: 22)
                                        }
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(option.title)
                                                .font(.system(size: 13.5, weight: isSelected ? .semibold : .medium))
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
                                    .background(
                                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                                            .fill(isSelected ? Color(uiColor: .secondarySystemFill) : Color.clear)
                                    )
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .id(option.id)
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
                            if let id = selectedCompletionID {
                                scrollProxy.scrollTo(id, anchor: .center)
                            }
                        }
                    }
                }

            case .path:
                let resolvedPath = CanonicalLogicalPath.resolvedPromptPath(
                    scopePath: comp.contextLogicalPath.map { CanonicalLogicalPath($0) } ?? presentation.spec.pathScope?.path,
                    input: query
                )
                let displayTarget = resolvedPath?.rawValue ?? "/"
                List {
                    Button {
                        advanceCompositionSlot(executeIfReady: true)
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "arrow.turn.down.left")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.primary)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("\(comp.title) at \(displayTarget)")
                                    .font(.body.weight(.medium))
                                    .foregroundStyle(.primary)
                                Text("Press Return to run on this path.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(Color(uiColor: .secondarySystemFill))
                        )
                    }
                    .buttonStyle(.plain)
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
                    .accessibilityIdentifier("launcher-locked-prompt-row")
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)

            case .text:
                CompositionPromptTextView(
                    text: queryBinding,
                    placeholder: activeParam.placeholder,
                    focusToken: comp.activeParameterIndex,
                    onSubmit: {
                        advanceCompositionSlot(executeIfReady: true)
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
                    clearMacKeyModifiers()
                    isSearchFocused = false
                    historyStore.recordUse(target: comp.reusableTarget)
                    onRunComposedCommand(comp, nil)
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
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
        }
    }

    private func refreshCompositionCompletionsIfNeeded() {
        guard let comp = presentation.composition,
              let param = comp.activeParameter,
              param.kind == .entity else {
            compositionCompletions = []
            selectedCompletionID = nil
            isLoadingCompletions = false
            return
        }
        completionFetchGeneration &+= 1
        let gen = completionFetchGeneration
        let cmdID = comp.canonicalCommandID
        let paramID = param.id
        let q = query
        let bound = comp.boundArguments
        isLoadingCompletions = true
        Task { @MainActor in
            let items = await store.pluginHost.completeLauncherArgument(
                canonicalCommandID: cmdID,
                parameterID: paramID,
                query: q,
                boundArguments: bound
            )
            guard gen == completionFetchGeneration else { return }
            isLoadingCompletions = false
            compositionCompletions = items
            if let current = selectedCompletionID, items.contains(where: { $0.id == current }) {
                selectedCompletionID = current
            } else {
                selectedCompletionID = items.first?.id
            }
        }
    }

    private func resolvedCompositionDisposition(
        for comp: LauncherCommandComposition,
        explicitModifiers: NavigationModifiers?
    ) -> OpenDisposition? {
        guard let hostCmd = store.pluginHost.launcherCommands().first(where: {
            $0.canonicalCommandID == comp.canonicalCommandID
        }),
              let support = hostCmd.command.dispositionSupport?.dispositionSupport,
              support != .none else {
            return nil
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
        return WorkspaceNavigationPolicy.resolve(
            support: support,
            surface: .launcher,
            modifiers: modifiers,
            modifierMap: keymap.navigationModifiers
        )
    }

    private func selectCompositionCompletion(_ completion: PluginCommandCompletion) {
        guard var comp = presentation.composition,
              let activeParam = comp.activeParameter else { return }
        // Changing a base parameter invalidates any previously bound dynamic parameter values
        // (e.g., switching ActionA -> ActionB clears stale `ask_0` text).
        let editedBaseParam = comp.baseParameters.contains(where: { $0.id == activeParam.id })
        if editedBaseParam && comp.boundArguments[activeParam.id] != completion.id {
            for dyn in comp.dynamicParameters {
                comp.boundArguments.removeValue(forKey: dyn.id)
            }
        }
        comp.boundArguments[activeParam.id] = completion.id
        compositionMutationToken &+= 1
        let token = compositionMutationToken
        let cmdID = comp.canonicalCommandID
        let bound = comp.boundArguments
        Task { @MainActor in
            let nextDynamic = await store.pluginHost.dynamicParameters(
                for: cmdID,
                boundArguments: bound
            )
            guard compositionMutationToken == token,
                  presentation.composition?.canonicalCommandID == cmdID else { return }
            comp.dynamicParameters = nextDynamic
            let all = comp.allParameters
            if let nextUnbound = all.firstIndex(where: {
                (comp.boundArguments[$0.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }) {
                comp.activeParameterIndex = nextUnbound
            } else {
                comp.activeParameterIndex = all.count
            }
            presentation.composition = comp
            presentation.spec.query = ""
            isSearchFocused = true
        }
    }

    private func advanceCompositionSlot(
        executeIfReady: Bool,
        explicitModifiers: NavigationModifiers? = nil
    ) {
        guard var comp = presentation.composition else { return }
        if let activeParam = comp.activeParameter {
            switch activeParam.kind {
            case .entity:
                if let chosen = compositionCompletions.first(where: { $0.id == selectedCompletionID })
                    ?? compositionCompletions.first {
                    selectCompositionCompletion(chosen)
                }
                return
            case .path:
                let resolved = CanonicalLogicalPath.resolvedPromptPath(
                    scopePath: comp.contextLogicalPath.map { CanonicalLogicalPath($0) } ?? presentation.spec.pathScope?.path,
                    input: query
                )?.rawValue ?? query.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !resolved.isEmpty else { return }
                if comp.baseParameters.contains(where: { $0.id == activeParam.id }),
                   comp.boundArguments[activeParam.id] != resolved {
                    for dyn in comp.dynamicParameters {
                        comp.boundArguments.removeValue(forKey: dyn.id)
                    }
                }
                comp.boundArguments[activeParam.id] = resolved
            case .text:
                let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { return }
                comp.boundArguments[activeParam.id] = trimmed
            }
            compositionMutationToken &+= 1
            let token = compositionMutationToken
            let cmdID = comp.canonicalCommandID
            let bound = comp.boundArguments
            Task { @MainActor in
                let nextDynamic = await store.pluginHost.dynamicParameters(
                    for: cmdID,
                    boundArguments: bound
                )
                guard compositionMutationToken == token,
                      presentation.composition?.canonicalCommandID == cmdID else { return }
                comp.dynamicParameters = nextDynamic
                let all = comp.allParameters
                if let nextUnbound = all.firstIndex(where: {
                    (comp.boundArguments[$0.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                }) {
                    comp.activeParameterIndex = nextUnbound
                    presentation.composition = comp
                    presentation.spec.query = ""
                    isSearchFocused = true
                    return
                }
                comp.activeParameterIndex = all.count
                presentation.composition = comp
                presentation.spec.query = ""
                if executeIfReady {
                    let disposition = resolvedCompositionDisposition(for: comp, explicitModifiers: explicitModifiers)
                    clearMacKeyModifiers()
                    isSearchFocused = false
                    historyStore.recordUse(target: comp.reusableTarget)
                    onRunComposedCommand(comp, disposition)
                }
            }
        } else if executeIfReady {
            let disposition = resolvedCompositionDisposition(for: comp, explicitModifiers: explicitModifiers)
            clearMacKeyModifiers()
            isSearchFocused = false
            historyStore.recordUse(target: comp.reusableTarget)
            onRunComposedCommand(comp, disposition)
        }
    }

    // MARK: - Results Container

    @ViewBuilder
    private func resultsContainer(activeItemID: LauncherItem.ID?) -> some View {
        if let comp = presentation.composition {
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
                        let tabHintLabel = LauncherRanker.tabHintLabel(
                            for: item,
                            currentScope: currentScope,
                            visibleParentScopes: cachedVisibleParentScopes,
                            pathCatalog: store.pathCatalog
                        )
                        LauncherRowView(
                            item: item,
                            icon: resolvedIcon(for: item),
                            boundTargetIcon: resolvedTargetIcon(for: item.boundTarget),
                            breadcrumbs: resolvedBreadcrumbs(from: relativeCrumbs),
                            isScoped: isScoped,
                            showsKeyboardHints: showsKeyboardHints,
                            tabHintLabel: tabHintLabel,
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
            || (showsKeyboardHints && horizontalSizeClass != .compact)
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
                    HStack(spacing: 12) {
                        HStack(spacing: 5) {
                            Text("↩")
                                .font(.caption.weight(.semibold).monospaced())
                                .foregroundStyle(.primary)
                            Text("Send")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        HStack(spacing: 5) {
                            Text("⇧↩")
                                .font(.caption.weight(.semibold).monospaced())
                                .foregroundStyle(.secondary)
                            Text("New line")
                                .font(.caption)
                                .foregroundStyle(.tertiary)
                        }
                    }
                    .accessibilityIdentifier("launcher-footer-composition-text")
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
        if let comp = presentation.composition {
            let target = comp.reusableTarget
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
        if presentation.composition != nil {
            guard !compositionCompletions.isEmpty else { return }
            let ids = compositionCompletions.map(\.id)
            if let current = selectedCompletionID, let idx = ids.firstIndex(of: current) {
                let nextIdx = (idx + delta + ids.count) % ids.count
                selectedCompletionID = ids[nextIdx]
            } else {
                selectedCompletionID = ids.first
            }
            keyboardScrollToken &+= 1
            return
        }
        selectedItemID = LauncherSelection.moved(from: selectedItemID, by: delta, in: activeRankedItems)
        keyboardScrollToken &+= 1
    }

    private func completeSelectedItem() {
        if presentation.composition != nil {
            advanceCompositionSlot(executeIfReady: false)
            return
        }
        guard let item = selectedItem else { return }
        let isParameterized = item.target.map {
            store.pluginHost.isParameterizedLauncherCommand($0)
        } ?? false
        switch LauncherRanker.tabTransition(
            for: item,
            currentScope: activeScope,
            isParameterizedCommand: isParameterized,
            visibleParentScopes: cachedVisibleParentScopes,
            pathCatalog: store.pathCatalog
        ) {
        case .composeCommand:
            activate(item)
        case .enterSubtree(let logicalPath):
            presentation.spec.pathScope = LauncherPathScope(path: logicalPath, mode: .subtree)
            presentation.spec.query = ""
        case .lockTargetActions(let logicalPath):
            presentation.spec.pathScope = LauncherPathScope(path: logicalPath, mode: .actions)
            presentation.spec.query = ""
        case .fillQuery(let title):
            presentation.spec.query = title
        case .none:
            break
        }
    }

    private func popScopeLevel() {
        if var comp = presentation.composition {
            compositionMutationToken &+= 1
            let token = compositionMutationToken
            if comp.activeParameterIndex > 0 {
                let prevIndex = comp.activeParameterIndex - 1
                let prevParam = comp.allParameters[prevIndex]
                comp.boundArguments.removeValue(forKey: prevParam.id)
                if comp.baseParameters.contains(where: { $0.id == prevParam.id }) {
                    for dyn in comp.dynamicParameters {
                        comp.boundArguments.removeValue(forKey: dyn.id)
                    }
                }
                let cmdID = comp.canonicalCommandID
                let bound = comp.boundArguments
                comp.activeParameterIndex = prevIndex
                presentation.composition = comp
                presentation.spec.query = ""
                Task { @MainActor in
                    let nextDynamic = await store.pluginHost.dynamicParameters(
                        for: cmdID,
                        boundArguments: bound
                    )
                    guard compositionMutationToken == token,
                          var latest = presentation.composition,
                          latest.canonicalCommandID == cmdID else { return }
                    latest.dynamicParameters = nextDynamic
                    presentation.composition = latest
                }
            } else {
                presentation.composition = nil
                presentation.spec.query = ""
            }
            return
        }
        guard let current = activeScope else {
            return
        }
        if let popped = current.popped(
            hasVisibleDescendants: cachedVisibleParentScopes.contains(current.logicalPath)
        ) {
            presentation.spec.pathScope = LauncherPathScope(path: popped.logicalPath, mode: popped.mode)
        } else {
            presentation.spec.pathScope = nil
        }
    }

    private func submitSelectedItem(explicitModifiers: NavigationModifiers? = nil) {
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
            onOpenNote(existing, nil)
        } else {
            clearMacKeyModifiers()
            isSearchFocused = false
            onCreateNote(createPath)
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

        let resolvedDisposition: OpenDisposition? = {
            guard item.dispositionSupport != .none else { return nil }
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
                onCreateNote("\(dir).md")
            }
        case .create(let path):
            clearMacKeyModifiers()
            isSearchFocused = false
            onCreateNote(path)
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
                onRunCommand(cmd, typedTitle, resolvedDisposition)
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

private enum LauncherResolvedIcon {
    case image(UIImage)
    case emoji(String)
    case system(String)
}

private struct LauncherResolvedBreadcrumb {
    let title: String
    let icon: LauncherResolvedIcon?
}

private struct LauncherIconView: View {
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
    let tabHintLabel: String?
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
                if item.isFolder, showsKeyboardHints, let tabHintLabel {
                    Text("· Tab for \(tabHintLabel)")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .fixedSize()
                }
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

// MARK: - Key-Command Search Input Field

struct QuickOpenTextField: UIViewRepresentable {
    @Binding var text: String
    let placeholder: String
    @Binding var isFocused: Bool
    var querySelection: LauncherQuerySelection = .end
    var selectionToken: UUID = UUID()
    var accessibilityIdentifier: String = "launcher-input"
    var accessibilityLabel: String = "Search notes, commands, or actions"
    let onMoveUp: () -> Void
    let onMoveDown: () -> Void
    var onTab: (() -> Void)? = nil
    var onBackspaceWhenEmpty: (() -> Void)? = nil
    let onSubmit: () -> Void
    var onShiftSubmit: (() -> Void)? = nil
    var onDispositionSubmit: ((NavigationModifierAction) -> Void)? = nil
    var onLauncherCommand: ((String) -> Void)? = nil
    var onSelectTab: ((LauncherTab) -> Void)? = nil
    let onCancel: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeUIView(context: Context) -> KeyCommandTextField {
        let field = KeyCommandTextField()
        field.delegate = context.coordinator
        field.placeholder = placeholder
        field.font = UIFontMetrics(forTextStyle: .body).scaledFont(for: .systemFont(ofSize: 16))
        field.adjustsFontForContentSizeCategory = true
        field.autocorrectionType = .no
        field.autocapitalizationType = .none
        field.spellCheckingType = .no
        field.returnKeyType = .go
        field.borderStyle = .none
        field.backgroundColor = .clear
        field.textColor = .label
        field.accessibilityIdentifier = accessibilityIdentifier
        field.accessibilityLabel = accessibilityLabel
        field.addTarget(context.coordinator, action: #selector(Coordinator.textDidChange(_:)), for: .editingChanged)
        field.handlers = context.coordinator
        return field
    }

    func updateUIView(_ uiView: KeyCommandTextField, context: Context) {
        context.coordinator.parent = self
        if uiView.placeholder != placeholder {
            uiView.placeholder = placeholder
        }
        let textChanged = uiView.text != text
        if textChanged {
            uiView.text = text
        }

        if isFocused, uiView.window != nil, !uiView.isFirstResponder {
            DispatchQueue.main.async {
                guard self.isFocused, uiView.window != nil else { return }
                if !uiView.isFirstResponder {
                    uiView.becomeFirstResponder()
                }
                if context.coordinator.lastAppliedSelectionToken != self.selectionToken {
                    context.coordinator.lastAppliedSelectionToken = self.selectionToken
                    Self.applySelection(self.querySelection, to: uiView)
                }
            }
        } else if !isFocused, uiView.isFirstResponder {
            uiView.resignFirstResponder()
        } else if uiView.isFirstResponder {
            if context.coordinator.lastAppliedSelectionToken != selectionToken {
                context.coordinator.lastAppliedSelectionToken = selectionToken
                Self.applySelection(querySelection, to: uiView)
            } else if textChanged {
                Self.applySelection(.end, to: uiView)
            }
        }
    }

    static func applySelection(_ selection: LauncherQuerySelection, to field: UITextField) {
        switch selection {
        case .end:
            let end = field.endOfDocument
            field.selectedTextRange = field.textRange(from: end, to: end)
        case .selectAll:
            field.selectedTextRange = field.textRange(from: field.beginningOfDocument, to: field.endOfDocument)
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: KeyCommandTextField, context: Context) -> CGSize? {
        let width = proposal.width ?? uiView.intrinsicContentSize.width
        let intrinsicHeight = uiView.sizeThatFits(CGSize(width: max(width, 1), height: .greatestFiniteMagnitude)).height
        let height = max(30, ceil(intrinsicHeight))
        return CGSize(width: width, height: height)
    }

    final class Coordinator: NSObject, UITextFieldDelegate {
        var parent: QuickOpenTextField
        var lastAppliedSelectionToken: UUID?

        init(_ parent: QuickOpenTextField) {
            self.parent = parent
        }

        @objc func textDidChange(_ sender: UITextField) {
            let updated = sender.text ?? ""
            if parent.text != updated {
                parent.text = updated
            }
        }

        func textFieldShouldReturn(_ textField: UITextField) -> Bool {
            parent.onSubmit()
            return false
        }

        func moveUp() { parent.onMoveUp() }
        func moveDown() { parent.onMoveDown() }
        func tabComplete() { parent.onTab?() }
        func backspaceWhenEmpty() { parent.onBackspaceWhenEmpty?() }
        func shiftSubmit() { parent.onShiftSubmit?() }
        func dispositionSubmit(_ action: NavigationModifierAction) { parent.onDispositionSubmit?(action) }
        func launcherCommand(_ commandID: String) { parent.onLauncherCommand?(commandID) }
        func selectTab(_ tab: LauncherTab) { parent.onSelectTab?(tab) }
        func cancel() { parent.onCancel() }
    }

    final class KeyCommandTextField: UITextField {
        weak var handlers: Coordinator?

        override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
            if markedTextRange == nil,
               presses.contains(where: { press in
                   guard let key = press.key, key.keyCode == .keyboardEscape else { return false }
                   return key.modifierFlags.subtracting(.shift).isEmpty
               }) {
                handlers?.cancel()
                return
            }
            if markedTextRange == nil, handlers?.parent.onLauncherCommand != nil {
                let scopedBindings = MainActor.assumeIsolated { KeymapStore.shared.activeLauncherScopedBindings() }
                for press in presses {
                    guard let key = press.key,
                          let pressedKey = HotkeyKey.from(uiKey: key) else { continue }
                    let candidate = HotkeyBinding(key: pressedKey, modifiers: HotkeyModifiers(uiFlags: key.modifierFlags))
                    if let match = scopedBindings.first(where: { $0.binding == candidate }) {
                        handlers?.launcherCommand(match.commandID)
                        return
                    }
                }
            }
            super.pressesBegan(presses, with: event)
        }

        override func deleteBackward() {
            if (text ?? "").isEmpty {
                handlers?.backspaceWhenEmpty()
                return
            }
            super.deleteBackward()
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard window != nil, let handlers, handlers.parent.isFocused else { return }
            let applyPendingSelection: () -> Void = { [weak self] in
                guard let self, let handlers = self.handlers else { return }
                if handlers.lastAppliedSelectionToken != handlers.parent.selectionToken {
                    handlers.lastAppliedSelectionToken = handlers.parent.selectionToken
                    QuickOpenTextField.applySelection(handlers.parent.querySelection, to: self)
                }
            }
            if becomeFirstResponder() {
                applyPendingSelection()
            } else {
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.window != nil, self.handlers?.parent.isFocused == true else { return }
                    if !self.isFirstResponder {
                        self.becomeFirstResponder()
                    }
                    applyPendingSelection()
                }
            }
        }

        override var keyCommands: [UIKeyCommand]? {
            let up = UIKeyCommand(input: UIKeyCommand.inputUpArrow, modifierFlags: [], action: #selector(handleMoveUp))
            let down = UIKeyCommand(input: UIKeyCommand.inputDownArrow, modifierFlags: [], action: #selector(handleMoveDown))
            let shiftUp = UIKeyCommand(input: UIKeyCommand.inputUpArrow, modifierFlags: .shift, action: #selector(handleMoveUp))
            let shiftDown = UIKeyCommand(input: UIKeyCommand.inputDownArrow, modifierFlags: .shift, action: #selector(handleMoveDown))
            let tab = UIKeyCommand(input: "\t", modifierFlags: [], action: #selector(handleTab))
            let esc = UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(handleCancel))
            let shiftEsc = UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: .shift, action: #selector(handleCancel))

            var commands = [up, down, shiftUp, shiftDown, esc, shiftEsc]
            if handlers?.parent.onTab != nil {
                commands.append(tab)
            }

            // Single declarative table for launcher-reserved navigation keys
            let modifierMap = MainActor.assumeIsolated { KeymapStore.shared.navigationModifiers }
            for reserved in LauncherReservedKeys.entries(isMac: DevicePlatform.isMac, modifierMap: modifierMap) {
                switch reserved.action {
                case .selectTab(.pinned):
                    if handlers?.parent.onSelectTab != nil {
                        commands.append(UIKeyCommand(
                            input: reserved.binding.key.uiKeyCommandInput,
                            modifierFlags: reserved.binding.modifiers.uiKeyModifierFlags,
                            action: #selector(handleSelectTab1)
                        ))
                    }
                case .selectTab(.recent):
                    if handlers?.parent.onSelectTab != nil {
                        commands.append(UIKeyCommand(
                            input: reserved.binding.key.uiKeyCommandInput,
                            modifierFlags: reserved.binding.modifiers.uiKeyModifierFlags,
                            action: #selector(handleSelectTab2)
                        ))
                    }
                case .selectTab(.commands):
                    if handlers?.parent.onSelectTab != nil {
                        commands.append(UIKeyCommand(
                            input: reserved.binding.key.uiKeyCommandInput,
                            modifierFlags: reserved.binding.modifiers.uiKeyModifierFlags,
                            action: #selector(handleSelectTab3)
                        ))
                    }
                case .selectTab(.paths):
                    if handlers?.parent.onSelectTab != nil {
                        commands.append(UIKeyCommand(
                            input: reserved.binding.key.uiKeyCommandInput,
                            modifierFlags: reserved.binding.modifiers.uiKeyModifierFlags,
                            action: #selector(handleSelectTab4)
                        ))
                    }
                case .moveUp:
                    commands.append(UIKeyCommand(
                        input: reserved.binding.key.uiKeyCommandInput,
                        modifierFlags: reserved.binding.modifiers.uiKeyModifierFlags,
                        action: #selector(handleMoveUp)
                    ))
                case .moveDown:
                    commands.append(UIKeyCommand(
                        input: reserved.binding.key.uiKeyCommandInput,
                        modifierFlags: reserved.binding.modifiers.uiKeyModifierFlags,
                        action: #selector(handleMoveDown)
                    ))
                case .shiftSubmit:
                    if handlers?.parent.onShiftSubmit != nil {
                        commands.append(UIKeyCommand(
                            input: reserved.binding.key.uiKeyCommandInput,
                            modifierFlags: reserved.binding.modifiers.uiKeyModifierFlags,
                            action: #selector(handleShiftReturn)
                        ))
                    }
                case .dispositionSubmit(let action):
                    commands.append(UIKeyCommand(
                        title: "",
                        action: #selector(handleDispositionReturn(_:)),
                        input: reserved.binding.key.uiKeyCommandInput,
                        modifierFlags: reserved.binding.modifiers.uiKeyModifierFlags,
                        propertyList: action.rawValue
                    ))
                }
            }

            // Single dynamic table for all `.launcher`-scoped bindings from KeymapStore
            if handlers?.parent.onLauncherCommand != nil {
                let scopedBindings = MainActor.assumeIsolated { KeymapStore.shared.activeLauncherScopedBindings() }
                for (commandID, binding) in scopedBindings {
                    let cmd = UIKeyCommand(
                        title: "",
                        action: #selector(handleLauncherScopedCommand(_:)),
                        input: binding.key.uiKeyCommandInput,
                        modifierFlags: binding.modifiers.uiKeyModifierFlags,
                        propertyList: commandID
                    )
                    commands.append(cmd)
                }
            }

            for command in commands {
                command.wantsPriorityOverSystemBehavior = true
            }
            return commands
        }

        @objc private func handleMoveUp() { handlers?.moveUp() }
        @objc private func handleMoveDown() { handlers?.moveDown() }
        @objc private func handleTab() { handlers?.tabComplete() }
        @objc private func handleShiftReturn() { handlers?.shiftSubmit() }
        @objc private func handleSelectTab1() { handlers?.selectTab(.pinned) }
        @objc private func handleSelectTab2() { handlers?.selectTab(.recent) }
        @objc private func handleSelectTab3() { handlers?.selectTab(.commands) }
        @objc private func handleSelectTab4() { handlers?.selectTab(.paths) }
        @objc private func handleDispositionReturn(_ command: UIKeyCommand) {
            guard let raw = command.propertyList as? String,
                  let action = NavigationModifierAction(rawValue: raw) else { return }
            handlers?.dispositionSubmit(action)
        }
        @objc private func handleLauncherScopedCommand(_ command: UIKeyCommand) {
            guard let commandID = command.propertyList as? String else { return }
            handlers?.launcherCommand(commandID)
        }
        @objc private func handleCancel() { handlers?.cancel() }
        #if targetEnvironment(macCatalyst)
        @objc func cancelOperation(_ sender: Any?) {
            handleCancel()
        }
        #endif
    }
}

/// Full-area borderless wrapping UITextView used for `.text` slots in composable omnibar commands.
/// Plain Return (and ⌘Return) submits immediately; Shift+Return inserts a newline; Backspace when
/// empty pops back to the previous parameter pill; Esc dismisses.
private struct CompositionPromptTextView: UIViewRepresentable {
    @Binding var text: String
    let placeholder: String
    let focusToken: Int
    let onSubmit: () -> Void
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

        func submit() { parent.onSubmit() }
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
                    if mods.contains(.shift) || mods.contains(.alternate) {
                        super.pressesBegan(presses, with: event)
                        return
                    }
                    handlers?.submit()
                    return
                }
                if key.keyCode == .keyboardEscape {
                    handlers?.cancel()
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
                    action: #selector(handleSubmit)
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

        @objc private func handleSubmit() { handlers?.submit() }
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
