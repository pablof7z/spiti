import SwiftUI

struct CommandPaletteView: View {
    let items: [WorkspaceCommandItem]
    let historyStore: CommandPaletteHistoryStore
    let onExecute: (WorkspaceCommandItem) -> Void
    let onDismiss: () -> Void

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @ObservedObject private var hotkeys = HotkeysStore.shared
    @State private var query = ""
    @State private var matches: [CommandPaletteMatch]
    @State private var selectedID: String?
    @State private var recentIDsSnapshot: [String]

    init(
        items: [WorkspaceCommandItem],
        historyStore: CommandPaletteHistoryStore,
        onExecute: @escaping (WorkspaceCommandItem) -> Void,
        onDismiss: @escaping () -> Void
    ) {
        self.items = items
        self.historyStore = historyStore
        self.onExecute = onExecute
        self.onDismiss = onDismiss

        let recentIDs = historyStore.recentIDs()
        let initialMatches = CommandPaletteFilter.filter(
            items: items,
            query: "",
            recentIDs: recentIDs
        )
        _recentIDsSnapshot = State(initialValue: recentIDs)
        _matches = State(initialValue: initialMatches)
        _selectedID = State(initialValue: initialMatches.first?.id)
    }

    private var showsKeyboardHints: Bool {
        DevicePlatform.supportsHotkeysUI
    }

    private var selectedMatch: CommandPaletteMatch? {
        if let selectedID, let found = matches.first(where: { $0.id == selectedID }) {
            return found
        }
        return matches.first
    }

    var body: some View {
        let activeMatch = selectedMatch

        VStack(spacing: 0) {
            searchHeader
            Divider()
            resultsList(activeID: activeMatch?.id)
            if showsKeyboardHints {
                Divider()
                footer(activeMatch: activeMatch)
            }
        }
        .background(Color(uiColor: .systemBackground))
        .onChange(of: query) { _, _ in
            refreshMatches(resetSelection: true)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("command-palette-sheet")
    }

    private func refreshMatches(resetSelection: Bool) {
        let updated = CommandPaletteFilter.filter(
            items: items,
            query: query,
            recentIDs: recentIDsSnapshot
        )
        matches = updated
        if resetSelection {
            selectedID = updated.first?.id
        } else {
            selectedID = CommandPaletteSelection.resolve(currentID: selectedID, in: updated)
        }
    }

    private var searchHeader: some View {
        HStack(spacing: 10) {
            Image(systemName: "command")
                .foregroundStyle(.secondary)
                .font(.body)
                .accessibilityHidden(true)

            QuickOpenTextField(
                text: $query,
                placeholder: "Type a command…",
                accessibilityIdentifier: "command-palette-search",
                accessibilityLabel: "Search commands",
                onMoveUp: { moveSelection(by: -1) },
                onMoveDown: { moveSelection(by: 1) },
                onSubmit: { runSelected() },
                onCancel: onDismiss
            )
            .fixedSize(horizontal: false, vertical: true)

            if !query.isEmpty {
                Button {
                    query = ""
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

    private func resultsList(activeID: String?) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 2) {
                    if matches.isEmpty {
                        ContentUnavailableView(
                            "No Matching Commands",
                            systemImage: "magnifyingglass",
                            description: Text("Try a different search term.")
                        )
                        .padding(.vertical, 32)
                    } else {
                        ForEach(matches) { match in
                            CommandPaletteRowView(
                                match: match,
                                showRecentBadge: query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && match.isRecent,
                                shortcutText: showsKeyboardHints ? match.item.hotkeyAction.flatMap { hotkeys.displayString(for: $0) } : nil,
                                shortcutAccessibilityLabel: showsKeyboardHints ? match.item.hotkeyAction.flatMap { hotkeys.binding(for: $0)?.accessibilityLabel } : nil,
                                isSelected: showsKeyboardHints && match.id == activeID,
                                onSelect: {
                                    selectedID = match.id
                                    execute(match.item)
                                }
                            )
                            .id(match.id)
                        }
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .onChange(of: activeID) { _, newID in
                guard let newID else { return }
                withAnimation(.easeOut(duration: 0.1)) {
                    proxy.scrollTo(newID, anchor: .center)
                }
            }
        }
    }

    private func footer(activeMatch: CommandPaletteMatch?) -> some View {
        HStack(spacing: 12) {
            if let activeMatch {
                HStack(spacing: 4) {
                    Text(activeMatch.item.category.title)
                        .foregroundStyle(.secondary)
                    if let subtitle = activeMatch.item.subtitle, !subtitle.isEmpty {
                        Text("·")
                            .foregroundStyle(.tertiary)
                        Text(subtitle)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                .font(.caption)
            } else {
                Text("Search commands across your workspace")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 8)

            if horizontalSizeClass != .compact {
                HStack(spacing: 10) {
                    keyHint("↑↓", label: "navigate")
                    keyHint("↵", label: "run")
                    keyHint("Esc", label: "close")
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
        selectedID = CommandPaletteSelection.moved(from: selectedID, by: delta, in: matches)
    }

    private func runSelected() {
        guard let item = selectedMatch?.item else { return }
        execute(item)
    }

    private func execute(_ item: WorkspaceCommandItem) {
        onExecute(item)
    }
}

private struct CommandPaletteRowView: View {
    let match: CommandPaletteMatch
    let showRecentBadge: Bool
    let shortcutText: String?
    let shortcutAccessibilityLabel: String?
    let isSelected: Bool
    let onSelect: () -> Void

    var body: some View {
        Button(action: onSelect) {
            HStack(spacing: 12) {
                Image(systemName: match.item.systemImage)
                    .font(.body)
                    .foregroundStyle(match.item.isDestructive ? Color.red : Color.secondary)
                    .frame(width: 22, alignment: .center)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 2) {
                    Text(highlightedTitle)
                        .font(.body)
                        .lineLimit(1)
                        .truncationMode(.tail)

                    HStack(spacing: 6) {
                        Text(match.item.category.title)
                            .font(.caption)
                            .foregroundStyle(.secondary)

                        if showRecentBadge {
                            Text("Recent")
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(Color.accentColor)
                        }

                        if let subtitle = match.item.subtitle, !subtitle.isEmpty {
                            Text("·")
                                .font(.caption)
                                .foregroundStyle(.tertiary)
                            Text(subtitle)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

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
                        .accessibilityHidden(true)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 12)
        #if targetEnvironment(macCatalyst)
        .padding(.vertical, 6)
        .frame(minHeight: 38)
        #else
        .padding(.vertical, 8)
        .frame(minHeight: 44)
        #endif
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(isSelected ? Color(uiColor: .secondarySystemFill) : Color.clear)
        )
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityLabelText)
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
        .accessibilityIdentifier("command-palette-row-\(match.item.id)")
    }

    private var accessibilityLabelText: String {
        var parts = [match.item.title, match.item.category.title]
        if let subtitle = match.item.subtitle, !subtitle.isEmpty {
            parts.append(subtitle)
        }
        if let shortcutAccessibilityLabel, !shortcutAccessibilityLabel.isEmpty {
            parts.append("Shortcut \(shortcutAccessibilityLabel)")
        }
        return parts.joined(separator: ", ")
    }

    private var highlightedTitle: AttributedString {
        let title = match.item.title
        var result = AttributedString(title)
        result.foregroundColor = match.item.isDestructive ? .red : .primary
        guard !match.matchedTitleIndices.isEmpty else { return result }

        let chars = Array(title)
        var currentIndex = result.startIndex
        for i in chars.indices {
            let nextIndex = result.index(afterCharacter: currentIndex)
            if match.matchedTitleIndices.contains(i) {
                result[currentIndex..<nextIndex].inlinePresentationIntent = .stronglyEmphasized
            }
            currentIndex = nextIndex
        }
        return result
    }
}
