import SwiftUI
import UIKit

struct LauncherView: View {
    @ObservedObject var store: WorkspaceStore
    let pinStore: LauncherPinStore
    let historyStore: LauncherHistoryStore
    let activeFolder: String?
    let onOpenNote: (String) -> Void
    let onCreateNote: (String) -> Void
    let globalCommandsProvider: (_ includeViewOpenCommands: Bool) -> [LauncherCommand]
    let scopedCommandsProvider: (_ scopeDirectory: String, _ scopeNotePath: String?) -> [LauncherCommand]
    let resolveCommandForKey: (_ key: LauncherItemKey) -> LauncherCommand?
    let onRunCommand: (LauncherCommand, _ typedTitle: String?) -> Void
    let onDismiss: () -> Void

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @ObservedObject private var hotkeys = HotkeysStore.shared
    @State private var selectedTab: LauncherTab = .recent
    @State private var query = ""
    @State private var scope: LauncherScope?
    @State private var selectedItemID: String?
    @State private var pinnedKeysSnapshot: [LauncherItemKey]
    @State private var historySnapshot: [LauncherItemKey: LauncherHistoryEntry]
    @State private var showHiddenPaths: Bool
    @State private var cachedGlobalCommandsWithViews: [LauncherCommand] = []
    @State private var cachedGlobalCommandsWithoutViews: [LauncherCommand] = []
    @State private var cachedScopedCommands: [LauncherCommand] = []
    @State private var cachedResolvedKeyCommands: [LauncherItemKey: LauncherCommand] = [:]
    @State private var rankedItemsByTab: [LauncherTab: [LauncherItem]] = [:]

    init(
        store: WorkspaceStore,
        pinStore: LauncherPinStore,
        historyStore: LauncherHistoryStore,
        activeFolder: String?,
        initialTab: LauncherTab = .recent,
        initialQuery: String = "",
        initialScope: LauncherScope? = nil,
        onOpenNote: @escaping (String) -> Void,
        onCreateNote: @escaping (String) -> Void,
        globalCommandsProvider: @escaping (_ includeViewOpenCommands: Bool) -> [LauncherCommand],
        scopedCommandsProvider: @escaping (_ scopeDirectory: String, _ scopeNotePath: String?) -> [LauncherCommand],
        resolveCommandForKey: @escaping (_ key: LauncherItemKey) -> LauncherCommand?,
        onRunCommand: @escaping (LauncherCommand, _ typedTitle: String?) -> Void,
        onDismiss: @escaping () -> Void
    ) {
        self.store = store
        self.pinStore = pinStore
        self.historyStore = historyStore
        self.activeFolder = activeFolder
        self.onOpenNote = onOpenNote
        self.onCreateNote = onCreateNote
        self.globalCommandsProvider = globalCommandsProvider
        self.scopedCommandsProvider = scopedCommandsProvider
        self.resolveCommandForKey = resolveCommandForKey
        self.onRunCommand = onRunCommand
        self.onDismiss = onDismiss

        _selectedTab = State(initialValue: initialTab)
        _query = State(initialValue: initialQuery)
        _scope = State(initialValue: initialScope)
        _showHiddenPaths = State(initialValue: store.showHiddenPaths)
        _pinnedKeysSnapshot = State(initialValue: pinStore.pinnedKeys())
        _historySnapshot = State(initialValue: historyStore.allEntries())
    }

    private var showsKeyboardHints: Bool {
        DevicePlatform.supportsHotkeysUI
    }

    private var activeRankedItems: [LauncherItem] {
        rankedItemsByTab[selectedTab] ?? []
    }

    private var selectedItem: LauncherItem? {
        let items = activeRankedItems
        if let selectedItemID, let match = items.first(where: { $0.id == selectedItemID }) {
            return match
        }
        return items.first
    }

    private var searchPlaceholder: String {
        if let scope {
            let target = scope.breadcrumbs.last?.title ?? ""
            return "Search or run in \(target)…"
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
            if horizontalSizeClass != .compact {
                Divider()
                regularTabBar
            }
            Divider()
            resultsContainer(activeItemID: activeItem?.id)
            if showsKeyboardHints {
                Divider()
                targetFooter(activeItem: activeItem)
            }
        }
        .background(Color(uiColor: .systemBackground))
        .onAppear {
            refreshAllTabs(resetSelection: true)
        }
        .onChange(of: query) { _, _ in
            refreshAllTabs(resetSelection: true)
        }
        .onChange(of: scope) { _, _ in
            refreshAllTabs(resetSelection: true)
        }
        .onChange(of: selectedTab) { _, _ in
            selectedItemID = activeRankedItems.first?.id
        }
        .onChange(of: showHiddenPaths) { _, _ in
            refreshAllTabs(resetSelection: false)
        }
        .onChange(of: store.showHiddenPaths) { _, newValue in
            if showHiddenPaths != newValue {
                showHiddenPaths = newValue
            }
        }
        .onChange(of: store.revisionTick) { _, _ in
            refreshAllTabs(resetSelection: false)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("launcher-modal")
    }

    // MARK: - Ranking Refresh

    private func refreshAllTabs(resetSelection: Bool) {
        let activeEntries = store.index.entries.filter { !$0.isArchived }
        let globalWithViews = globalCommandsProvider(true)
        let globalWithoutViews = globalCommandsProvider(false)
        cachedGlobalCommandsWithViews = globalWithViews
        cachedGlobalCommandsWithoutViews = globalWithoutViews

        let scopedCmds: [LauncherCommand]
        if let scopeDir = scope?.directoryPath {
            let notePath = store.index.pathCatalog.resolveStoragePath(forLogical: "/\(scopeDir)")
            scopedCmds = scopedCommandsProvider(scopeDir, notePath)
        } else {
            scopedCmds = []
        }
        cachedScopedCommands = scopedCmds

        // Resolve live commands for pinned and recent command/quick-action keys.
        var keyCommandMap: [LauncherItemKey: LauncherCommand] = [:]
        for cmd in globalWithViews {
            keyCommandMap[cmd.pinKey] = cmd
        }
        let allTrackedKeys = Set(pinnedKeysSnapshot).union(historySnapshot.keys)
        for key in allTrackedKeys {
            guard keyCommandMap[key] == nil else { continue }
            switch key {
            case .command, .scopedCommand, .quickAction:
                if let resolved = resolveCommandForKey(key) {
                    keyCommandMap[key] = resolved
                }
            case .note, .folder:
                break
            }
        }
        cachedResolvedKeyCommands = keyCommandMap

        let keyDescriptors = keyCommandMap.mapValues(\.descriptor)
        let globalDescriptorsWithViews = globalWithViews.map(\.descriptor)
        let globalDescriptorsWithoutViews = globalWithoutViews.map(\.descriptor)
        let scopedDescriptors = scopedCmds.map(\.descriptor)

        let isCommandPrefix = LauncherRanker.parseCommandPrefix(query).isCommandMode
        var nextByTab: [LauncherTab: [LauncherItem]] = [:]
        for tab in LauncherTab.allCases {
            let globalsForTab = (tab == .commands || isCommandPrefix) ? globalDescriptorsWithViews : globalDescriptorsWithoutViews
            nextByTab[tab] = LauncherRanker.rank(
                tab: tab,
                query: query,
                entries: activeEntries,
                pinnedKeys: pinnedKeysSnapshot,
                history: historySnapshot,
                globalCommands: globalsForTab,
                scopedCommands: scopedDescriptors,
                resolvedKeyCommands: keyDescriptors,
                activeFolder: activeFolder,
                scopeDirectory: scope?.directoryPath,
                limit: 50,
                includeHidden: showHiddenPaths,
                isHiddenFolder: { dir in
                    store.isHidden(scopePath: "/\(dir)")
                },
                pathCatalog: store.index.pathCatalog
            )
        }
        rankedItemsByTab = nextByTab

        let currentItems = nextByTab[selectedTab] ?? []
        if resetSelection {
            selectedItemID = currentItems.first?.id
        } else {
            selectedItemID = LauncherSelection.resolve(currentID: selectedItemID, in: currentItems)
        }
    }

    // MARK: - Header & Tab Bar

    private var searchHeader: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
                .font(.system(size: 16, weight: .medium))
                .accessibilityHidden(true)

            if let scope {
                scopeBreadcrumbPrefix(scope)
                    .layoutPriority(0)
            }

            QuickOpenTextField(
                text: $query,
                placeholder: searchPlaceholder,
                accessibilityIdentifier: "launcher-input",
                accessibilityLabel: "Search notes, commands, or actions",
                onMoveUp: { moveSelection(by: -1) },
                onMoveDown: { moveSelection(by: 1) },
                onTab: { completeSelectedItem() },
                onBackspaceWhenEmpty: { popScopeLevel() },
                onSubmit: { submitSelectedItem() },
                onShiftSubmit: { submitTypedCreateIfPossible() },
                onTogglePin: { togglePinOnSelectedItem() },
                onSelectTab: { tab in
                    selectTab(tab)
                },
                onCancel: onDismiss
            )
            .frame(minWidth: 140, maxWidth: .infinity)
            .layoutPriority(1)
            .fixedSize(horizontal: false, vertical: true)

            if store.hasAnyHiddenPaths || showHiddenPaths {
                Button {
                    showHiddenPaths.toggle()
                } label: {
                    Image(systemName: showHiddenPaths ? "eye" : "eye.slash")
                        .font(.subheadline)
                        .foregroundStyle(showHiddenPaths ? Color(.label) : Color(.secondaryLabel))
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(showHiddenPaths ? "Hide Hidden Paths" : "Show Hidden Paths")
                .accessibilityLabel(showHiddenPaths ? "Hide Hidden Paths" : "Show Hidden Paths")
                .accessibilityIdentifier("launcher-toggle-hidden")
            }

            if !query.isEmpty || scope != nil {
                Button {
                    if !query.isEmpty {
                        query = ""
                    } else {
                        scope = nil
                    }
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
            }

            if horizontalSizeClass == .compact {
                Button("Cancel", action: onDismiss)
                    .font(.body)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var regularTabBar: some View {
        HStack(spacing: 4) {
            ForEach(LauncherTab.allCases) { tab in
                let isSelected = selectedTab == tab
                Button {
                    selectTab(tab)
                } label: {
                    Image(systemName: isSelected ? tab.selectedSystemImage : tab.systemImage)
                        .font(.system(size: 13, weight: isSelected ? .semibold : .regular))
                        .foregroundStyle(isSelected ? Color(.label) : Color(.secondaryLabel))
                        .frame(width: 32, height: 26)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(isSelected ? Color(uiColor: .secondarySystemFill) : Color.clear)
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("\(tab.title) (\(tab.shortcutHint))")
                .accessibilityLabel(tab.title)
                .accessibilityAddTraits(isSelected ? [.isSelected] : [])
                .accessibilityIdentifier("launcher-tab-\(tab.title.lowercased())")
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(Color(uiColor: .secondarySystemGroupedBackground).opacity(0.6))
    }

    private func scopeBreadcrumbPrefix(_ activeScope: LauncherScope) -> some View {
        let resolved = resolvedBreadcrumbs(from: activeScope.breadcrumbs)
        return HStack(spacing: 5) {
            ForEach(resolved.indices, id: \.self) { index in
                if index > 0 {
                    Image(systemName: "chevron.forward")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.tertiary)
                        .accessibilityHidden(true)
                }
                Button {
                    scope = activeScope.truncated(to: index)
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
            Image(systemName: "chevron.forward")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(Color(uiColor: .secondarySystemFill))
        )
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Scoped to \(activeScope.breadcrumbs.map(\.title).joined(separator: ", "))")
        .accessibilityIdentifier("launcher-scope-breadcrumbs")
    }

    // MARK: - Results Container (Mac/iPad single list vs iPhone native TabView swipe pager)

    @ViewBuilder
    private func resultsContainer(activeItemID: String?) -> some View {
        if horizontalSizeClass == .compact && scope == nil && !LauncherRanker.parseCommandPrefix(query).isCommandMode {
            TabView(selection: $selectedTab) {
                ForEach(LauncherTab.allCases) { pageTab in
                    resultsList(
                        tab: pageTab,
                        items: rankedItemsByTab[pageTab] ?? [],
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

    private func resultsList(tab: LauncherTab, items: [LauncherItem], activeItemID: String?) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 2) {
                    if items.isEmpty {
                        emptyStateView(for: tab)
                            .padding(.vertical, 32)
                    } else {
                        ForEach(items) { item in
                            LauncherRowView(
                                item: item,
                                icon: resolvedIcon(for: item),
                                boundTargetIcon: resolvedTargetIcon(for: item.boundTarget),
                                breadcrumbs: resolvedBreadcrumbs(for: item),
                                isScoped: scope != nil,
                                showsKeyboardHints: showsKeyboardHints,
                                shortcutText: showsKeyboardHints ? item.commandDescriptor?.hotkeyAction.flatMap { hotkeys.displayString(for: $0) } : nil,
                                shortcutAccessibilityLabel: showsKeyboardHints ? item.commandDescriptor?.hotkeyAction.flatMap { hotkeys.binding(for: $0)?.accessibilityLabel } : nil,
                                isSelected: showsKeyboardHints && item.id == activeItemID,
                                onSelect: {
                                    selectedItemID = item.id
                                    activate(item)
                                },
                                onTogglePin: {
                                    togglePin(for: item)
                                }
                            )
                            .id(item.id)
                        }
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .onChange(of: activeItemID) { _, newID in
                guard let newID else { return }
                withAnimation(.easeOut(duration: 0.1)) {
                    proxy.scrollTo(newID, anchor: .center)
                }
            }
        }
    }

    @ViewBuilder
    private func emptyStateView(for tab: LauncherTab) -> some View {
        switch tab {
        case .pinned:
            let pinHint = hotkeys.displayString(for: .launcherTogglePin) ?? "⌥P"
            ContentUnavailableView(
                query.isEmpty ? "No Pinned Items" : "No Matching Pinned Items",
                systemImage: "pin",
                description: Text(
                    showsKeyboardHints
                        ? "Press \(pinHint) on any note, command, or action to pin it here."
                        : "Tap the pin button on any note, command, or action to pin it here."
                )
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

    // MARK: - Footer

    private func targetFooter(activeItem: LauncherItem?) -> some View {
        HStack(spacing: 12) {
            if let activeItem {
                let footerIcon = resolvedIcon(for: activeItem)
                HStack(spacing: 4) {
                    Text("Press ↵ to \(activeItem.footerVerb)")
                        .foregroundStyle(.secondary)
                    if let footerIcon, !activeItem.isCreate {
                        LauncherIconView(icon: footerIcon, size: 14)
                    }
                    Text(activeItem.footerTargetLabel)
                        .foregroundStyle(Color.accentColor)
                        .fontWeight(.medium)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .font(.caption)
                .accessibilityIdentifier("launcher-footer-target")
            } else {
                Text("Search notes, commands, or actions")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 8)

            if horizontalSizeClass != .compact {
                HStack(spacing: 10) {
                    keyHint("↑↓", label: "navigate")
                    keyHint("Tab", label: "scope")
                    if let pinHint = hotkeys.displayString(for: .launcherTogglePin) {
                        keyHint(pinHint, label: "pin")
                    }
                    keyHint("↵", label: activeItem?.footerVerb ?? "open")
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

    // MARK: - Actions & Navigation

    private func selectTab(_ tab: LauncherTab) {
        let nextScope = LauncherScope.resolvedScope(forSwitchingTo: tab, current: scope)
        guard selectedTab != tab || scope != nextScope else { return }
        scope = nextScope
        selectedTab = tab
    }

    private func moveSelection(by delta: Int) {
        selectedItemID = LauncherSelection.moved(from: selectedItemID, by: delta, in: activeRankedItems)
    }

    private func completeSelectedItem() {
        guard let item = selectedItem else { return }
        if item.isCommand { return }
        if let nextScope = LauncherRanker.scopeForTab(
            item: item,
            entries: store.index.entries.filter { !$0.isArchived },
            pathCatalog: store.index.pathCatalog
        ) {
            scope = nextScope
            query = ""
            return
        }
        query = item.displayTitle
    }

    private func popScopeLevel() {
        guard let current = scope else { return }
        scope = current.popped()
    }

    private func submitSelectedItem() {
        guard let item = selectedItem else {
            submitTypedCreateIfPossible()
            return
        }
        activate(item)
    }

    private func submitTypedCreateIfPossible() {
        let parsed = LauncherRanker.parseCommandPrefix(query)
        guard !parsed.isCommandMode, selectedTab != .commands else {
            submitSelectedItem()
            return
        }
        let rawInput: String = {
            let trimmed = parsed.query
            guard !trimmed.isEmpty else { return "" }
            if let scope {
                let relative = trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                return relative.isEmpty ? "" : "\(scope.directoryPath)/\(relative)"
            }
            return trimmed
        }()
        guard let createPath = QuickOpenPathFormatting.normalizedCreatePath(from: rawInput) else {
            submitSelectedItem()
            return
        }
        if let existing = store.paths.first(where: { $0.caseInsensitiveCompare(createPath) == .orderedSame }) {
            historyStore.recordUse(key: .notePath(existing))
            onOpenNote(existing)
        } else {
            onCreateNote(createPath)
        }
    }

    private func togglePinOnSelectedItem() {
        guard let item = selectedItem else { return }
        togglePin(for: item)
    }

    private func togglePin(for item: LauncherItem) {
        guard let key = item.pinKey else { return }
        let aliasKeys: [LauncherItemKey]
        if let notePath = item.notePath {
            let companionDir = store.index.pathCatalog.companionDirectory(forStorage: notePath)
            aliasKeys = companionDir.isEmpty ? [] : [.folderDirectory(companionDir)]
        } else {
            aliasKeys = []
        }
        pinStore.togglePin(primaryKey: key, aliasKeys: aliasKeys)
        pinnedKeysSnapshot = pinStore.pinnedKeys()
        refreshAllTabs(resetSelection: false)
    }

    private func activate(_ item: LauncherItem) {
        switch item.kind {
        case .note(let path, _, _, _):
            historyStore.recordUse(key: .notePath(path))
            onOpenNote(path)
        case .folder(let path):
            let dir = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            let logical = dir.isEmpty ? WorkspacePath.rootLogicalPath : "/\(dir)"
            if let existing = store.index.pathCatalog.resolveStoragePath(forLogical: logical) {
                historyStore.recordUse(key: .notePath(existing))
                onOpenNote(existing)
            } else if dir.isEmpty {
                historyStore.recordUse(key: .notePath(WorkspacePath.rootStoragePath))
                onOpenNote(WorkspacePath.rootStoragePath)
            } else {
                historyStore.recordUse(key: .folderDirectory(dir))
                onCreateNote("\(dir).md")
            }
        case .create(let path):
            onCreateNote(path)
        case .command(let descriptor, let typedTitle):
            historyStore.recordUse(key: descriptor.pinKey)
            if let cmd = lookupExecutableCommand(for: descriptor) {
                onRunCommand(cmd, typedTitle)
            }
        }
    }

    private func lookupExecutableCommand(for descriptor: LauncherCommandDescriptor) -> LauncherCommand? {
        if let match = cachedScopedCommands.first(where: { $0.pinKey == descriptor.pinKey }) {
            return match
        }
        if let match = cachedGlobalCommandsWithViews.first(where: { $0.pinKey == descriptor.pinKey }) {
            return match
        }
        if let match = cachedGlobalCommandsWithoutViews.first(where: { $0.pinKey == descriptor.pinKey }) {
            return match
        }
        if let match = cachedResolvedKeyCommands[descriptor.pinKey] {
            return match
        }
        return resolveCommandForKey(descriptor.pinKey)
    }

    // MARK: - Icon & Breadcrumb Resolution

    private func resolvedBreadcrumbs(for item: LauncherItem) -> [LauncherResolvedBreadcrumb] {
        let relative = LauncherRanker.relativeBreadcrumbs(for: item, in: scope)
        return resolvedBreadcrumbs(from: relative)
    }

    private func resolvedBreadcrumbs(from breadcrumbs: [QuickOpenBreadcrumb]) -> [LauncherResolvedBreadcrumb] {
        breadcrumbs.map { crumb in
            let ownerPath = store.index.pathCatalog.resolveStoragePath(forLogical: "/\(crumb.directoryPath)")
                ?? "\(crumb.directoryPath).md"
            let icon: LauncherResolvedIcon?
            if let image = store.noteIconImage(forPath: ownerPath, frontmatterIcon: crumb.icon) {
                icon = .image(image)
            } else if let rawIcon = crumb.icon, !rawIcon.isEmpty, !WorkspacePath.isSupportedImagePath(rawIcon) {
                icon = .emoji(rawIcon)
            } else {
                icon = nil
            }
            return LauncherResolvedBreadcrumb(title: crumb.title, icon: icon)
        }
    }

    private func resolvedTargetIcon(for target: LauncherBoundTarget?) -> LauncherResolvedIcon? {
        guard let target else { return nil }
        if let ownerPath = target.ownerNotePath {
            if let view = store.view(at: ownerPath) {
                if let emoji = view.emojiIcon { return .emoji(emoji) }
                return .system(view.systemIcon)
            }
            if let image = store.noteIconImage(forPath: ownerPath, frontmatterIcon: target.icon) {
                return .image(image)
            }
        }
        if let rawIcon = target.icon, !rawIcon.isEmpty, !WorkspacePath.isSupportedImagePath(rawIcon) {
            return .emoji(rawIcon)
        }
        if !target.directoryPath.isEmpty, let image = store.folderIconImage(forDirectory: target.directoryPath) {
            return .image(image)
        }
        return nil
    }

    private func resolvedIcon(for item: LauncherItem) -> LauncherResolvedIcon? {
        switch item.kind {
        case .note(let path, _, let rawIcon, _):
            if let view = store.view(at: path) {
                if let emoji = view.emojiIcon {
                    return .emoji(emoji)
                }
                return .system(view.systemIcon)
            }
            if let image = store.noteIconImage(forPath: path, frontmatterIcon: rawIcon) {
                return .image(image)
            }
            if let rawIcon, !rawIcon.isEmpty, !WorkspacePath.isSupportedImagePath(rawIcon) {
                return .emoji(rawIcon)
            }
            return nil
        case .folder(let path):
            let dir = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            if let image = store.folderIconImage(forDirectory: dir) {
                return .image(image)
            }
            let logical = dir.isEmpty ? WorkspacePath.rootLogicalPath : "/\(dir)"
            if let ownerPath = store.index.pathCatalog.resolveStoragePath(forLogical: logical),
               let folderIcon = store.index.entry(forPath: ownerPath)?.icon,
               !folderIcon.isEmpty,
               !WorkspacePath.isSupportedImagePath(folderIcon) {
                return .emoji(folderIcon)
            }
            return nil
        case .create:
            return nil
        case .command(let descriptor, _):
            return .system(descriptor.systemImage)
        }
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
    let shortcutText: String?
    let shortcutAccessibilityLabel: String?
    let isSelected: Bool
    let onSelect: () -> Void
    let onTogglePin: () -> Void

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

                        // Bound target rendered inline at root: `[action-icon] Action on [target-icon] Target`
                        // Omitted inside a scope because the target is already in the scope chip.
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
        .contextMenu {
            if item.pinKey != nil {
                Button {
                    onTogglePin()
                } label: {
                    Label(
                        item.isLauncherPinned ? "Unpin from Launcher" : "Pin in Launcher",
                        systemImage: item.isLauncherPinned ? "pin.slash" : "pin"
                    )
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
        .accessibilityIdentifier("launcher-row-\(item.id)")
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
                if item.isFolder && showsKeyboardHints {
                    Text("· Tab to enter")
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
            if let shortcutText, !shortcutText.isEmpty {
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
            } else if item.pinKey != nil {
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
                    if showsKeyboardHints, let hint = HotkeysStore.shared.displayString(for: .launcherTogglePin) {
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
        var currentIndex = result.startIndex
        for i in chars.indices {
            let nextIndex = result.index(afterCharacter: currentIndex)
            if matches.contains(i) {
                result[currentIndex..<nextIndex].inlinePresentationIntent = .stronglyEmphasized
            }
            currentIndex = nextIndex
        }
        return result
    }
}

// MARK: - Key-Command Search Input Field

struct QuickOpenTextField: UIViewRepresentable {
    @Binding var text: String
    let placeholder: String
    var accessibilityIdentifier: String = "launcher-input"
    var accessibilityLabel: String = "Search notes, commands, or actions"
    let onMoveUp: () -> Void
    let onMoveDown: () -> Void
    var onTab: (() -> Void)? = nil
    var onBackspaceWhenEmpty: (() -> Void)? = nil
    let onSubmit: () -> Void
    var onShiftSubmit: (() -> Void)? = nil
    var onTogglePin: (() -> Void)? = nil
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
        if uiView.text != text {
            uiView.text = text
            let end = uiView.endOfDocument
            uiView.selectedTextRange = uiView.textRange(from: end, to: end)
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
        func togglePin() { parent.onTogglePin?() }
        func selectTab(_ tab: LauncherTab) { parent.onSelectTab?(tab) }
        func cancel() { parent.onCancel() }
    }

    final class KeyCommandTextField: UITextField {
        weak var handlers: Coordinator?
        private var didRequestInitialFocus = false

        override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
            if markedTextRange == nil,
               presses.contains(where: { press in
                   guard let key = press.key, key.keyCode == .keyboardEscape else { return false }
                   return key.modifierFlags.subtracting(.shift).isEmpty
               }) {
                handlers?.cancel()
                return
            }
            if markedTextRange == nil,
               handlers?.parent.onTogglePin != nil,
               let pinBinding = MainActor.assumeIsolated({ HotkeysStore.shared.binding(for: .launcherTogglePin) }),
               presses.contains(where: { press in
                   guard let key = press.key,
                         let pressedKey = HotkeyKey.from(uiKey: key) else { return false }
                   return HotkeyBinding(key: pressedKey, modifiers: HotkeyModifiers(uiFlags: key.modifierFlags)) == pinBinding
               }) {
                handlers?.togglePin()
                return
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
            guard window != nil else { return }
            if !didRequestInitialFocus {
                didRequestInitialFocus = true
                if !becomeFirstResponder() {
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.window != nil, !self.isFirstResponder else { return }
                        self.becomeFirstResponder()
                    }
                }
            }
        }

        override var keyCommands: [UIKeyCommand]? {
            let up = UIKeyCommand(input: UIKeyCommand.inputUpArrow, modifierFlags: [], action: #selector(handleMoveUp))
            let down = UIKeyCommand(input: UIKeyCommand.inputDownArrow, modifierFlags: [], action: #selector(handleMoveDown))
            let shiftUp = UIKeyCommand(input: UIKeyCommand.inputUpArrow, modifierFlags: .shift, action: #selector(handleMoveUp))
            let shiftDown = UIKeyCommand(input: UIKeyCommand.inputDownArrow, modifierFlags: .shift, action: #selector(handleMoveDown))
            let ctrlP = UIKeyCommand(input: "p", modifierFlags: .control, action: #selector(handleMoveUp))
            let ctrlN = UIKeyCommand(input: "n", modifierFlags: .control, action: #selector(handleMoveDown))
            let tab = UIKeyCommand(input: "\t", modifierFlags: [], action: #selector(handleTab))
            let shiftReturn = UIKeyCommand(input: "\r", modifierFlags: .shift, action: #selector(handleShiftReturn))
            let esc = UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(handleCancel))
            let shiftEsc = UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: .shift, action: #selector(handleCancel))

            var commands = [up, down, shiftUp, shiftDown, ctrlP, ctrlN, esc, shiftEsc]
            if handlers?.parent.onTab != nil {
                commands.append(tab)
            }
            if handlers?.parent.onShiftSubmit != nil {
                commands.append(shiftReturn)
            }
            if handlers?.parent.onSelectTab != nil {
                commands.append(UIKeyCommand(input: "1", modifierFlags: .command, action: #selector(handleSelectTab1)))
                commands.append(UIKeyCommand(input: "2", modifierFlags: .command, action: #selector(handleSelectTab2)))
                commands.append(UIKeyCommand(input: "3", modifierFlags: .command, action: #selector(handleSelectTab3)))
                commands.append(UIKeyCommand(input: "4", modifierFlags: .command, action: #selector(handleSelectTab4)))
            }
            #if targetEnvironment(macCatalyst)
            let cmdReturn = UIKeyCommand(input: "\r", modifierFlags: .command, action: #selector(handleCommandReturn))
            let cmdShiftReturn = UIKeyCommand(input: "\r", modifierFlags: [.command, .shift], action: #selector(handleCommandShiftReturn))
            commands.append(cmdReturn)
            commands.append(cmdShiftReturn)
            #endif
            if handlers?.parent.onTogglePin != nil,
               let pinBinding = MainActor.assumeIsolated({ HotkeysStore.shared.binding(for: .launcherTogglePin) }) {
                let pinCommand = UIKeyCommand(
                    input: pinBinding.key.uiKeyCommandInput,
                    modifierFlags: pinBinding.modifiers.uiKeyModifierFlags,
                    action: #selector(handleTogglePin)
                )
                commands.append(pinCommand)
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
        #if targetEnvironment(macCatalyst)
        @objc private func handleCommandReturn() {
            MainActor.assumeIsolated {
                MacKeyModifiers.record(flags: .command)
            }
            handlers?.parent.onSubmit()
        }
        @objc private func handleCommandShiftReturn() {
            MainActor.assumeIsolated {
                MacKeyModifiers.record(flags: [.command, .shift])
            }
            handlers?.parent.onSubmit()
        }
        #endif
        @objc private func handleTogglePin() { handlers?.togglePin() }
        @objc private func handleCancel() { handlers?.cancel() }
        #if targetEnvironment(macCatalyst)
        @objc func cancelOperation(_ sender: Any?) {
            handleCancel()
        }
        #endif
    }
}
