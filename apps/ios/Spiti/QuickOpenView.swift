import SwiftUI
import UIKit

struct QuickOpenScopedAction {
    let descriptor: QuickOpenActionDescriptor
    let perform: (_ typedTitle: String?) -> Void
}

struct QuickOpenView: View {
    @ObservedObject var store: WorkspaceStore
    let historyStore: QuickOpenHistoryStore
    let activeFolder: String?
    let onOpenNote: (String) -> Void
    let onCreateNote: (String) -> Void
    let onTogglePin: (String, Bool) -> Void
    let scopedActionsProvider: (_ scopeDirectory: String, _ scopeNotePath: String?) -> [QuickOpenScopedAction]
    let onDismiss: () -> Void

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @ObservedObject private var hotkeys = HotkeysStore.shared
    @State private var query = ""
    @State private var scope: QuickOpenScope?
    @State private var isShiftHeld = false
    @State private var shiftCommandScope: QuickOpenScope?
    @State private var preShiftSelectedID: String?
    @State private var scopedActions: [QuickOpenScopedAction] = []
    @State private var rankedItems: [QuickOpenItem]
    @State private var selectedItemID: String?
    @State private var historySnapshot: [String: QuickOpenHistoryEntry]
    @State private var showHiddenPaths: Bool

    init(
        store: WorkspaceStore,
        historyStore: QuickOpenHistoryStore,
        activeFolder: String?,
        onOpenNote: @escaping (String) -> Void,
        onCreateNote: @escaping (String) -> Void,
        onTogglePin: @escaping (String, Bool) -> Void,
        scopedActionsProvider: @escaping (_ scopeDirectory: String, _ scopeNotePath: String?) -> [QuickOpenScopedAction] = { _, _ in [] },
        onDismiss: @escaping () -> Void
    ) {
        self.store = store
        self.historyStore = historyStore
        self.activeFolder = activeFolder
        self.onOpenNote = onOpenNote
        self.onCreateNote = onCreateNote
        self.onTogglePin = onTogglePin
        self.scopedActionsProvider = scopedActionsProvider
        self.onDismiss = onDismiss

        let initialShowHidden = store.showHiddenPaths
        let initialHistory = historyStore.allEntries()
        let initialItems = QuickOpenRanker.rank(
            query: "",
            entries: store.index.entries.filter { !$0.isArchived },
            history: initialHistory,
            activeFolder: activeFolder,
            limit: 50,
            includeHidden: initialShowHidden,
            isHiddenFolder: { dir in
                store.isHidden(scopePath: "/\(dir)")
            },
            pathCatalog: store.index.pathCatalog
        )
        _showHiddenPaths = State(initialValue: initialShowHidden)
        _historySnapshot = State(initialValue: initialHistory)
        _rankedItems = State(initialValue: initialItems)
        _selectedItemID = State(initialValue: initialItems.first?.id)
    }

    private var showsKeyboardHints: Bool {
        DevicePlatform.supportsHotkeysUI
    }

    private var selectedItem: QuickOpenItem? {
        if let selectedItemID, let match = rankedItems.first(where: { $0.id == selectedItemID }) {
            return match
        }
        return rankedItems.first
    }

    var body: some View {
        let _ = store.assetRevisionTick
        let activeItem = selectedItem

        VStack(spacing: 0) {
            searchHeader
            Divider()
            resultsList(items: rankedItems, activeItemID: activeItem?.id)
            if showsKeyboardHints {
                Divider()
                targetFooter(activeItem: activeItem)
            }
        }
        .background(Color(uiColor: .systemBackground))
        .onChange(of: query) { _, _ in
            refreshRankedItems(resetSelection: true)
        }
        .onChange(of: scope) { _, _ in
            refreshRankedItems(resetSelection: true)
        }
        .onChange(of: isShiftHeld) { _, held in
            refreshRankedItems(resetSelection: held)
            if !held, let restored = preShiftSelectedID {
                selectedItemID = QuickOpenSelection.resolve(currentID: restored, in: rankedItems)
                preShiftSelectedID = nil
            }
        }
        .onChange(of: showHiddenPaths) { _, _ in
            refreshRankedItems(resetSelection: false)
        }
        .onChange(of: store.showHiddenPaths) { _, newValue in
            if showHiddenPaths != newValue {
                showHiddenPaths = newValue
            }
        }
        .onChange(of: store.revisionTick) { _, _ in
            refreshRankedItems(resetSelection: false)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("quick-open-modal")
    }

    private func refreshRankedItems(resetSelection: Bool) {
        let activeEntries = store.index.entries.filter { !$0.isArchived }
        let effectiveScope = scope ?? (isShiftHeld ? shiftCommandScope : nil)
        let resolvedActions: [QuickOpenScopedAction]
        if let scopeDir = effectiveScope?.directoryPath {
            let notePath = store.index.pathCatalog.resolveStoragePath(forLogical: "/\(scopeDir)")
            resolvedActions = scopedActionsProvider(scopeDir, notePath)
        } else {
            resolvedActions = []
        }
        scopedActions = resolvedActions

        let updated = QuickOpenRanker.rank(
            query: query,
            entries: activeEntries,
            history: historySnapshot,
            activeFolder: activeFolder,
            scopeDirectory: effectiveScope?.directoryPath,
            scopedActions: resolvedActions.map(\.descriptor),
            commandsOnly: isShiftHeld && effectiveScope != nil,
            limit: 50,
            includeHidden: showHiddenPaths,
            isHiddenFolder: { dir in
                store.isHidden(scopePath: "/\(dir)")
            },
            pathCatalog: store.index.pathCatalog
        )
        rankedItems = updated
        if resetSelection {
            selectedItemID = updated.first?.id
        } else {
            selectedItemID = QuickOpenSelection.resolve(currentID: selectedItemID, in: updated)
        }
    }

    private func handleShiftHoldChanged(_ held: Bool) {
        guard held != isShiftHeld else { return }
        if held {
            preShiftSelectedID = selectedItemID
            if scope == nil, let current = selectedItem {
                shiftCommandScope = QuickOpenRanker.scopeForTab(
                    item: current,
                    entries: store.index.entries.filter { !$0.isArchived },
                    pathCatalog: store.index.pathCatalog
                )
            } else {
                shiftCommandScope = nil
            }
            isShiftHeld = true
        } else {
            shiftCommandScope = nil
            isShiftHeld = false
        }
    }

    private var searchHeader: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
                .font(.system(size: 16, weight: .medium))
                .accessibilityHidden(true)

            if let activeScope = scope ?? (isShiftHeld ? shiftCommandScope : nil) {
                scopeBreadcrumbPrefix(activeScope)
                    .layoutPriority(0)
            }

            QuickOpenTextField(
                text: $query,
                placeholder: scope == nil ? "Jump to or create a note…" : "Open or create in \(scope?.breadcrumbs.last?.title ?? "")…",
                onMoveUp: { moveSelection(by: -1) },
                onMoveDown: { moveSelection(by: 1) },
                onTab: { completeSelectedItem() },
                onBackspaceWhenEmpty: { popScopeLevel() },
                onSubmit: { submitSelectedItem() },
                onShiftSubmit: { submitTypedCreateIfPossible() },
                onShiftHoldChange: { handleShiftHoldChanged($0) },
                onTogglePin: { togglePinOnSelectedItem() },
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
                .accessibilityIdentifier("quick-open-toggle-hidden")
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

    private func scopeBreadcrumbPrefix(_ activeScope: QuickOpenScope) -> some View {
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
                            QuickOpenIconView(icon: icon, size: 15)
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
        .accessibilityIdentifier("quick-open-scope-breadcrumbs")
    }

    private func resultsList(items: [QuickOpenItem], activeItemID: String?) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 2) {
                    if items.isEmpty {
                        ContentUnavailableView(
                            "No Notes Yet",
                            systemImage: "doc.text",
                            description: Text(showsKeyboardHints ? "Type a path and press Return to create a note." : "Type a path to create a note.")
                        )
                        .padding(.vertical, 32)
                    } else {
                        ForEach(items) { item in
                            QuickOpenRowView(
                                item: item,
                                icon: resolvedIcon(for: item),
                                breadcrumbs: resolvedBreadcrumbs(for: item),
                                showsKeyboardHints: showsKeyboardHints,
                                isSelected: showsKeyboardHints && item.id == activeItemID,
                                onSelect: {
                                    selectedItemID = item.id
                                    activate(item)
                                },
                                onTogglePin: {
                                    if let path = item.notePath {
                                        onTogglePin(path, !item.isPinned)
                                    }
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

    private func targetFooter(activeItem: QuickOpenItem?) -> some View {
        HStack(spacing: 12) {
            if let activeItem {
                let footerIcon = resolvedIcon(for: activeItem)
                HStack(spacing: 4) {
                    Text("Press ↵ to \(activeItem.footerVerb)")
                        .foregroundStyle(.secondary)
                    if let footerIcon, !activeItem.isCreate {
                        QuickOpenIconView(icon: footerIcon, size: 14)
                    }
                    Text(activeItem.notePath != nil ? activeItem.displayTitle : activeItem.footerTargetPath)
                        .foregroundStyle(Color.accentColor)
                        .fontWeight(.medium)
                        .lineLimit(1)
                        .truncationMode(activeItem.notePath != nil ? .tail : .middle)
                }
                .font(.caption)
                .accessibilityIdentifier("quick-open-footer-target")
            } else {
                Text("Type a note title or path")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 8)

            if horizontalSizeClass != .compact {
                HStack(spacing: 10) {
                    keyHint("↑↓", label: "navigate")
                    keyHint("Tab", label: "complete")
                    keyHint("⇧", label: "commands")
                        .foregroundStyle(isShiftHeld ? Color.accentColor : Color.secondary.opacity(0.6))
                    if let pinHint = hotkeys.displayString(for: .quickOpenTogglePin) {
                        keyHint(pinHint, label: "pin")
                    }
                    keyHint("↵", label: "open")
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

    private func moveSelection(by delta: Int) {
        selectedItemID = QuickOpenSelection.moved(from: selectedItemID, by: delta, in: rankedItems)
    }

    private func completeSelectedItem() {
        guard let item = selectedItem else { return }
        if item.isAction { return }
        if let nextScope = QuickOpenRanker.scopeForTab(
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
        if isShiftHeld {
            submitSelectedItem()
            return
        }
        let rawInput: String = {
            let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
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
            onOpenNote(existing)
        } else {
            onCreateNote(createPath)
        }
    }

    private func togglePinOnSelectedItem() {
        guard let item = selectedItem, let path = item.notePath else { return }
        onTogglePin(path, !item.isPinned)
    }

    private func resolvedBreadcrumbs(for item: QuickOpenItem) -> [QuickOpenResolvedBreadcrumb] {
        let relative = QuickOpenRanker.relativeBreadcrumbs(for: item, in: scope ?? (isShiftHeld ? shiftCommandScope : nil))
        return resolvedBreadcrumbs(from: relative)
    }

    private func resolvedBreadcrumbs(from breadcrumbs: [QuickOpenBreadcrumb]) -> [QuickOpenResolvedBreadcrumb] {
        breadcrumbs.map { crumb in
            let ownerPath = store.index.pathCatalog.resolveStoragePath(forLogical: "/\(crumb.directoryPath)")
                ?? "\(crumb.directoryPath).md"
            let icon: QuickOpenResolvedIcon?
            if let image = store.noteIconImage(forPath: ownerPath, frontmatterIcon: crumb.icon) {
                icon = .image(image)
            } else if let rawIcon = crumb.icon, !rawIcon.isEmpty, !WorkspacePath.isSupportedImagePath(rawIcon) {
                icon = .emoji(rawIcon)
            } else {
                icon = nil
            }
            return QuickOpenResolvedBreadcrumb(title: crumb.title, icon: icon)
        }
    }

    private func resolvedIcon(for item: QuickOpenItem) -> QuickOpenResolvedIcon? {
        switch item.kind {
        case .note(let path, _, let rawIcon, _, _):
            if let view = store.savedView(at: path) {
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
        case .action(let descriptor, _):
            return .system(descriptor.systemImage)
        }
    }

    private func activate(_ item: QuickOpenItem) {
        switch item.kind {
        case .note(let path, _, _, _, _):
            onOpenNote(path)
        case .folder(let path):
            let dir = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            let logical = dir.isEmpty ? WorkspacePath.rootLogicalPath : "/\(dir)"
            if let existing = store.index.pathCatalog.resolveStoragePath(forLogical: logical) {
                onOpenNote(existing)
            } else if dir.isEmpty {
                onOpenNote(WorkspacePath.rootStoragePath)
            } else {
                onCreateNote("\(dir).md")
            }
        case .create(let path):
            onCreateNote(path)
        case .action(let descriptor, let typedTitle):
            if let action = scopedActions.first(where: { $0.descriptor.id == descriptor.id }) {
                action.perform(typedTitle)
            }
        }
    }
}

private enum QuickOpenResolvedIcon {
    case image(UIImage)
    case emoji(String)
    case system(String)
}

private struct QuickOpenResolvedBreadcrumb {
    let title: String
    let icon: QuickOpenResolvedIcon?
}

private struct QuickOpenIconView: View {
    let icon: QuickOpenResolvedIcon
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

private struct QuickOpenRowView: View {
    let item: QuickOpenItem
    let icon: QuickOpenResolvedIcon?
    let breadcrumbs: [QuickOpenResolvedBreadcrumb]
    let showsKeyboardHints: Bool
    let isSelected: Bool
    let onSelect: () -> Void
    let onTogglePin: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Button(action: onSelect) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        if let icon {
                            QuickOpenIconView(icon: icon, size: 18, tint: item.actionDescriptor?.isDestructive == true ? .red : nil)
                                .opacity(item.isHidden ? 0.55 : 1)
                        }
                        titleView
                        if item.isHidden {
                            Image(systemName: "eye.slash")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                                .accessibilityLabel("Hidden")
                        }
                    }

                    if let action = item.actionDescriptor {
                        let typedTitle = item.actionTypedTitle
                        let detailText: String? = {
                            if let typedTitle, !typedTitle.isEmpty {
                                return "Create “\(typedTitle)”"
                            }
                            return action.subtitle
                        }()
                        if let detailText, !detailText.isEmpty {
                            HStack(spacing: 4) {
                                Text(detailText)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                if !breadcrumbs.isEmpty {
                                    Text("in")
                                        .font(.caption)
                                        .foregroundStyle(.tertiary)
                                        .fixedSize()
                                    breadcrumbRowView
                                }
                            }
                        } else if !breadcrumbs.isEmpty {
                            HStack(spacing: 4) {
                                breadcrumbRowView
                            }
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
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if item.notePath != nil {
                Button(action: onTogglePin) {
                    Image(systemName: item.isPinned ? "pin.fill" : "pin")
                        .font(.subheadline)
                        .foregroundStyle(item.isPinned ? Color.accentColor : Color.secondary.opacity(0.45))
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help({
                    let actionLabel = item.isPinned ? "Unpin" : "Pin"
                    if showsKeyboardHints, let hint = HotkeysStore.shared.displayString(for: .quickOpenTogglePin) {
                        return "\(actionLabel) (\(hint))"
                    }
                    return actionLabel
                }())
                .accessibilityLabel(item.isPinned ? "Unpin note" : "Pin note")
            } else if item.isCreate {
                Image(systemName: "plus.circle")
                    .font(.subheadline)
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 28, height: 28)
                    .accessibilityHidden(true)
            } else if let action = item.actionDescriptor {
                Text(action.category.badgeLabel)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.tertiary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .fill(Color(.tertiarySystemFill))
                    )
                    .accessibilityHidden(true)
            } else {
                Image(systemName: "folder")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(width: 28, height: 28)
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 12)
        #if targetEnvironment(macCatalyst)
        .padding(.vertical, 6)
        .frame(minHeight: 44)
        #else
        .padding(.vertical, 8)
        .frame(minHeight: 48)
        #endif
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(isSelected ? Color(.secondarySystemFill) : Color.clear)
        )
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }

    private var titleView: some View {
        let baseColor: Color = {
            if item.actionDescriptor?.isDestructive == true { return .red }
            return item.isHidden ? .secondary : .primary
        }()
        let titleText = attributedSegment(
            item.displayTitle,
            baseOffset: 0,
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
                    QuickOpenIconView(icon: icon, size: 12)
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
        baseOffset: Int,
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
            if matches.contains(baseOffset + i) {
                result[currentIndex..<nextIndex].inlinePresentationIntent = .stronglyEmphasized
            }
            currentIndex = nextIndex
        }
        return result
    }
}

struct QuickOpenTextField: UIViewRepresentable {
    @Binding var text: String
    let placeholder: String
    var accessibilityIdentifier: String = "quick-open-input"
    var accessibilityLabel: String = "Search or enter a note path"
    let onMoveUp: () -> Void
    let onMoveDown: () -> Void
    var onTab: (() -> Void)? = nil
    var onBackspaceWhenEmpty: (() -> Void)? = nil
    let onSubmit: () -> Void
    var onShiftSubmit: (() -> Void)? = nil
    var onShiftHoldChange: ((Bool) -> Void)? = nil
    var onTogglePin: (() -> Void)? = nil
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
        func shiftHoldChanged(_ held: Bool) { parent.onShiftHoldChange?(held) }
        func togglePin() { parent.onTogglePin?() }
        func cancel() { parent.onCancel() }
    }

    final class KeyCommandTextField: UITextField {
        weak var handlers: Coordinator?
        private var didRequestInitialFocus = false
        private var heldShiftKeyCodes: Set<UIKeyboardHIDUsage> = []

        private func clearShiftHoldIfNeeded() {
            guard !heldShiftKeyCodes.isEmpty else { return }
            heldShiftKeyCodes.removeAll()
            handlers?.shiftHoldChanged(false)
        }

        override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
            if markedTextRange == nil,
               presses.contains(where: { press in
                   guard let key = press.key, key.keyCode == .keyboardEscape else { return false }
                   return key.modifierFlags.subtracting(.shift).isEmpty
               }) {
                clearShiftHoldIfNeeded()
                handlers?.cancel()
                return
            }
            let wasEmpty = heldShiftKeyCodes.isEmpty
            for press in presses {
                guard let code = press.key?.keyCode else { continue }
                if code == .keyboardLeftShift || code == .keyboardRightShift {
                    heldShiftKeyCodes.insert(code)
                }
            }
            if wasEmpty && !heldShiftKeyCodes.isEmpty {
                handlers?.shiftHoldChanged(true)
            }
            super.pressesBegan(presses, with: event)
        }

        override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
            let hadShift = !heldShiftKeyCodes.isEmpty
            for press in presses {
                guard let code = press.key?.keyCode else { continue }
                if code == .keyboardLeftShift || code == .keyboardRightShift {
                    heldShiftKeyCodes.remove(code)
                }
            }
            if hadShift && heldShiftKeyCodes.isEmpty {
                handlers?.shiftHoldChanged(false)
            }
            super.pressesEnded(presses, with: event)
        }

        override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
            let hadShift = !heldShiftKeyCodes.isEmpty
            for press in presses {
                guard let code = press.key?.keyCode else { continue }
                if code == .keyboardLeftShift || code == .keyboardRightShift {
                    heldShiftKeyCodes.remove(code)
                }
            }
            if hadShift && heldShiftKeyCodes.isEmpty {
                handlers?.shiftHoldChanged(false)
            }
            super.pressesCancelled(presses, with: event)
        }

        override func resignFirstResponder() -> Bool {
            clearShiftHoldIfNeeded()
            return super.resignFirstResponder()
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
            if window == nil {
                clearShiftHoldIfNeeded()
                return
            }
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
            #if targetEnvironment(macCatalyst)
            let cmdReturn = UIKeyCommand(input: "\r", modifierFlags: .command, action: #selector(handleCommandReturn))
            let cmdShiftReturn = UIKeyCommand(input: "\r", modifierFlags: [.command, .shift], action: #selector(handleCommandShiftReturn))
            commands.append(cmdReturn)
            commands.append(cmdShiftReturn)
            #endif
            if handlers?.parent.onTogglePin != nil,
               let pinBinding = MainActor.assumeIsolated({ HotkeysStore.shared.binding(for: .quickOpenTogglePin) }) {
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
        @objc private func handleCancel() {
            clearShiftHoldIfNeeded()
            handlers?.cancel()
        }
        #if targetEnvironment(macCatalyst)
        @objc func cancelOperation(_ sender: Any?) {
            handleCancel()
        }
        #endif
    }
}
