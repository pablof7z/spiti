import SwiftUI
import UIKit

struct QuickOpenView: View {
    @ObservedObject var store: WorkspaceStore
    let historyStore: QuickOpenHistoryStore
    let activeFolder: String?
    let onOpenNote: (String) -> Void
    let onCreateNote: (String) -> Void
    let onTogglePin: (String, Bool) -> Void
    let onDismiss: () -> Void

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @ObservedObject private var hotkeys = HotkeysStore.shared
    @State private var query = ""
    @State private var rankedItems: [QuickOpenItem] = []
    @State private var selectedItemID: String? = nil
    @State private var historySnapshot: [String: QuickOpenHistoryEntry] = [:]

    private var selectedItem: QuickOpenItem? {
        if let selectedItemID, let match = rankedItems.first(where: { $0.id == selectedItemID }) {
            return match
        }
        return rankedItems.first
    }

    var body: some View {
        let activeItem = selectedItem

        VStack(spacing: 0) {
            searchHeader
            Divider()
            resultsList(items: rankedItems, activeItemID: activeItem?.id)
            Divider()
            targetFooter(activeItem: activeItem)
        }
        .background(Color(uiColor: .systemBackground))
        #if targetEnvironment(macCatalyst)
        .frame(minWidth: 540, idealWidth: 600, minHeight: 400, idealHeight: 480)
        #endif
        .onAppear {
            historySnapshot = historyStore.allEntries()
            refreshRankedItems(resetSelection: true)
        }
        .onChange(of: query) { _, _ in
            refreshRankedItems(resetSelection: true)
        }
        .onChange(of: store.revisionTick) { _, _ in
            refreshRankedItems(resetSelection: false)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("quick-open-modal")
    }

    private func refreshRankedItems(resetSelection: Bool) {
        let updated = QuickOpenRanker.rank(
            query: query,
            entries: store.index.entries.filter { !$0.isArchived },
            history: historySnapshot,
            activeFolder: activeFolder,
            limit: 50
        )
        rankedItems = updated
        if resetSelection {
            selectedItemID = updated.first?.id
        } else {
            selectedItemID = QuickOpenSelection.resolve(currentID: selectedItemID, in: updated)
        }
    }

    private var searchHeader: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
                .font(.body)
                .accessibilityHidden(true)

            QuickOpenTextField(
                text: $query,
                placeholder: "Jump to or create a note…",
                onMoveUp: { moveSelection(by: -1) },
                onMoveDown: { moveSelection(by: 1) },
                onTab: { completeSelectedItem() },
                onSubmit: { submitSelectedItem() },
                onShiftSubmit: { submitTypedCreateIfPossible() },
                onTogglePin: { togglePinOnSelectedItem() },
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

    private func resultsList(items: [QuickOpenItem], activeItemID: String?) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 2) {
                    if items.isEmpty {
                        ContentUnavailableView(
                            "No Notes Yet",
                            systemImage: "doc.text",
                            description: Text("Type a path and press Return to create a note.")
                        )
                        .padding(.vertical, 32)
                    } else {
                        ForEach(items) { item in
                            QuickOpenRowView(
                                item: item,
                                isSelected: item.id == activeItemID,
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
                HStack(spacing: 0) {
                    Text("Press ↵ to \(activeItem.footerVerb) ")
                        .foregroundStyle(.secondary)
                    Text(activeItem.footerTargetPath)
                        .foregroundStyle(Color.accentColor)
                        .fontWeight(.medium)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .font(.caption)
                .accessibilityIdentifier("quick-open-footer-target")
            } else {
                Text("Type a note name or path")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 8)

            if horizontalSizeClass != .compact {
                HStack(spacing: 10) {
                    keyHint("↑↓", label: "navigate")
                    keyHint("Tab", label: "complete")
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
        query = item.completionText
    }

    private func submitSelectedItem() {
        guard let item = selectedItem else {
            submitTypedCreateIfPossible()
            return
        }
        activate(item)
    }

    private func submitTypedCreateIfPossible() {
        guard let createPath = QuickOpenPathFormatting.normalizedCreatePath(from: query) else {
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

    private func activate(_ item: QuickOpenItem) {
        switch item.kind {
        case .note(let path, _, _, _):
            onOpenNote(path)
        case .folder(let path):
            let dir = path.hasSuffix("/") ? path : path + "/"
            let readmePath = "\(dir)README.md"
            if let existing = store.paths.first(where: { $0.caseInsensitiveCompare(readmePath) == .orderedSame }) {
                onOpenNote(existing)
            } else {
                onCreateNote(readmePath)
            }
        case .create(let path):
            onCreateNote(path)
        }
    }
}

private struct QuickOpenRowView: View {
    let item: QuickOpenItem
    let isSelected: Bool
    let onSelect: () -> Void
    let onTogglePin: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Button(action: onSelect) {
                HStack(spacing: 12) {
                    leftPathView
                        .frame(maxWidth: .infinity, alignment: .leading)

                    rightFilenameView
                        .frame(maxWidth: 220, alignment: .trailing)
                }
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
                    if let hint = HotkeysStore.shared.displayString(for: .quickOpenTogglePin) {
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
        .padding(.vertical, 5)
        .frame(minHeight: 36)
        #else
        .padding(.vertical, 8)
        .frame(minHeight: 44)
        #endif
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(isSelected ? Color(.secondarySystemFill) : Color.clear)
        )
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }

    private var leftPathView: some View {
        let split = item.splitPath
        let parentLen = split.leafFolder.isEmpty && split.parentPrefix == "/" ? 0 : split.parentPrefix.count
        let parentText = attributedSegment(
            split.parentPrefix,
            baseOffset: 0,
            color: .secondary,
            matches: split.leafFolder.isEmpty && split.parentPrefix == "/" ? [] : item.matchedPathIndices
        )
        let leafText = attributedSegment(
            split.leafFolder,
            baseOffset: parentLen,
            color: Color.accentColor,
            matches: item.matchedPathIndices
        )
        return (Text(parentText) + Text(leafText))
            .font(.subheadline)
            .lineLimit(1)
            .truncationMode(.head)
    }

    @ViewBuilder
    private var rightFilenameView: some View {
        let split = item.splitPath
        if !split.filename.isEmpty {
            let prefixLen = (split.leafFolder.isEmpty && split.parentPrefix == "/" ? 0 : split.parentPrefix.count)
                + split.leafFolder.count
            let filenameText = attributedSegment(
                split.filename,
                baseOffset: prefixLen,
                color: .primary,
                matches: item.matchedPathIndices
            )
            Text(filenameText)
                .font(.body)
                .lineLimit(1)
                .truncationMode(.tail)
        } else {
            Text("Tab to enter")
                .font(.caption)
                .foregroundStyle(.tertiary)
                .lineLimit(1)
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
    let onSubmit: () -> Void
    var onShiftSubmit: (() -> Void)? = nil
    var onTogglePin: (() -> Void)? = nil
    let onCancel: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeUIView(context: Context) -> KeyCommandTextField {
        let field = KeyCommandTextField()
        field.delegate = context.coordinator
        field.placeholder = placeholder
        field.font = UIFont.preferredFont(forTextStyle: .body)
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
        if uiView.text != text {
            uiView.text = text
            let end = uiView.endOfDocument
            uiView.selectedTextRange = uiView.textRange(from: end, to: end)
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: KeyCommandTextField, context: Context) -> CGSize? {
        let width = proposal.width ?? uiView.intrinsicContentSize.width
        let intrinsicHeight = uiView.sizeThatFits(CGSize(width: max(width, 1), height: .greatestFiniteMagnitude)).height
        let height = max(28, ceil(intrinsicHeight))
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
        func shiftSubmit() { parent.onShiftSubmit?() }
        func togglePin() { parent.onTogglePin?() }
        func cancel() { parent.onCancel() }
    }

    final class KeyCommandTextField: UITextField {
        weak var handlers: Coordinator?
        private var didRequestInitialFocus = false

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window != nil && !didRequestInitialFocus {
                didRequestInitialFocus = true
                becomeFirstResponder()
            }
        }

        override var keyCommands: [UIKeyCommand]? {
            let up = UIKeyCommand(input: UIKeyCommand.inputUpArrow, modifierFlags: [], action: #selector(handleMoveUp))
            let down = UIKeyCommand(input: UIKeyCommand.inputDownArrow, modifierFlags: [], action: #selector(handleMoveDown))
            let ctrlP = UIKeyCommand(input: "p", modifierFlags: .control, action: #selector(handleMoveUp))
            let ctrlN = UIKeyCommand(input: "n", modifierFlags: .control, action: #selector(handleMoveDown))
            let tab = UIKeyCommand(input: "\t", modifierFlags: [], action: #selector(handleTab))
            let shiftReturn = UIKeyCommand(input: "\r", modifierFlags: .shift, action: #selector(handleShiftReturn))
            let esc = UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(handleCancel))

            var commands = [up, down, ctrlP, ctrlN, esc]
            if handlers?.parent.onTab != nil {
                commands.append(tab)
            }
            if handlers?.parent.onShiftSubmit != nil {
                commands.append(shiftReturn)
            }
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
        @objc private func handleTogglePin() { handlers?.togglePin() }
        @objc private func handleCancel() { handlers?.cancel() }
    }
}
