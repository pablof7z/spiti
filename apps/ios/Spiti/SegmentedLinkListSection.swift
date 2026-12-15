import SwiftUI
import UIKit

/// Native WYSIWYG editable link-list widget rendered in place of link-only bullet lists.
/// Matches `MarkdownLinkListContainer` visuals while supporting:
/// - Tap a row to open its linked note or URL
/// - Tap `+` to type inline right in the list (link an existing note via chips, paste a URL, or create a brand-new note on Return)
/// - Swipe right / long-press `Edit` to edit any row inline in place (no modal sheet)
/// - Swipe left to remove, drag & drop to reorder
struct SegmentedLinkListSection: View {
    let items: [SegmentedLinkListItem]
    let store: WorkspaceStore
    let parentPath: String
    let appearance: AppearanceSettings
    let allowsEditing: Bool
    @Binding var revealedSwipeRow: UUID?

    let onOpenLink: (String) -> Void
    let onAddItem: (SegmentedLinkListItem) -> Void
    let onCreateNoteForTitle: (String) -> String?
    let onUpdateItem: (SegmentedLinkListItem) -> Void
    let onRemoveItem: (UUID) -> Void
    var onArchiveLink: ((String) -> Void)? = nil
    var canArchiveLink: (String) -> Bool = { _ in false }
    let onReorder: (UUID, UUID) -> Void
    let onMoveItem: (UUID, Int) -> Void
    let onEditRawMarkdown: () -> Void
    var onFocusChange: (Bool) -> Void = { _ in }
    var onRequestScrollTo: (AnyHashable) -> Void = { _ in }

    let blockID: UUID
    #if targetEnvironment(macCatalyst)
    @Environment(\.workspaceOpenLinkInSplit) private var openLinkInSplit
    @Environment(\.workspaceOpenWebLink) private var openWebLink
    #endif

    private enum InlineFocus: Hashable {
        case newItem
        case editTitle(UUID)
        case editTarget(UUID)
    }

    @FocusState private var inlineFocus: InlineFocus?
    @State private var isComposingNew = false
    @State private var newItemDraft = ""
    @State private var editingItemID: UUID?
    @State private var editTitleDraft = ""
    @State private var editTargetDraft = ""
    @State private var confirmsRemovalID: UUID?

    private var visibleItems: [SegmentedLinkListItem] {
        items.filter { item in
            guard let resolved = store.index.checklistLinkedNote(item.target, from: parentPath) else {
                return true
            }
            return !resolved.isArchived
        }
    }

    private var hasAnyIcon: Bool {
        visibleItems.contains { item in
            let resolved = store.index.checklistLinkedNote(item.target, from: parentPath)
            if let resolved, store.noteIconImage(forPath: resolved.path, frontmatterIcon: resolved.icon) != nil {
                return true
            }
            if let icon = resolved?.icon?.trimmingCharacters(in: .whitespacesAndNewlines),
               !icon.isEmpty,
               !WorkspacePath.isSupportedImagePath(icon) {
                return true
            }
            return false
        }
    }

    private func matchingNotes(for rawQuery: String) -> [WorkspaceEntrySummary] {
        let query = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty, !WorkspacePath.isExternalURL(query) else { return [] }
        let candidates = store.index.entries.filter { $0.path != parentPath && !$0.isView }
        return Array(candidates.filter {
            $0.title.localizedCaseInsensitiveContains(query) || $0.path.localizedCaseInsensitiveContains(query)
        }.prefix(8))
    }

    var body: some View {
        let _ = store.linkMetadataTick
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(visibleItems.enumerated()), id: \.element.id) { index, item in
                let resolved = store.index.checklistLinkedNote(item.target, from: parentPath)
                let iconImage = resolved.flatMap { store.noteIconImage(forPath: $0.path, frontmatterIcon: $0.icon) }
                let emojiIcon: String? = {
                    guard iconImage == nil,
                          let raw = resolved?.icon?.trimmingCharacters(in: .whitespacesAndNewlines),
                          !raw.isEmpty,
                          !WorkspacePath.isSupportedImagePath(raw) else {
                        return nil
                    }
                    return raw
                }()
                let displayTitle: String = {
                    if item.usesWikilink {
                        return item.alias ?? resolved?.title ?? item.label
                    }
                    return item.label.isEmpty ? (resolved?.title ?? WorkspacePath.displayName(for: item.target)) : item.label
                }()
                let descriptions = SegmentedProseTextView.bulletLinkDescriptions(for: resolved)
                let subtitle = descriptions.short ?? descriptions.long
                let statusBadge = resolved?.statusProperty
                let isExternal = WorkspacePath.isExternalURL(item.target)

                if editingItemID == item.id && allowsEditing {
                    inlineEditRow(
                        item: item,
                        emojiIcon: emojiIcon,
                        iconImage: iconImage,
                        isExternal: isExternal
                    )
                } else {
                    linkRow(
                        item: item,
                        resolvedPath: resolved?.path,
                        index: index,
                        totalVisible: visibleItems.count,
                        title: displayTitle,
                        subtitle: subtitle,
                        emojiIcon: emojiIcon,
                        iconImage: iconImage,
                        statusBadge: statusBadge,
                        isExternal: isExternal
                    )
                }

                if index < visibleItems.count - 1 || (allowsEditing && isComposingNew) {
                    Divider()
                        .padding(.leading, hasAnyIcon ? 56 : 20)
                }
            }

            if allowsEditing {
                if isComposingNew {
                    inlineAddRow
                } else {
                    Divider()
                        .padding(.leading, hasAnyIcon ? 56 : 20)
                    Button {
                        commitInlineEditIfNeeded()
                        revealedSwipeRow = nil
                        newItemDraft = ""
                        isComposingNew = true
                        DispatchQueue.main.async {
                            inlineFocus = .newItem
                            onRequestScrollTo("link-list-add-\(blockID.uuidString)")
                        }
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "plus")
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(.secondary)
                                .frame(width: hasAnyIcon ? 24 : nil, alignment: .center)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 20)
                        .padding(.vertical, 9)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Add item")
                    .accessibilityIdentifier("link-list-add-button")
                }
            }
        }
        .accessibilityIdentifier("segmented-link-list")
        .onChange(of: newItemDraft.isEmpty) { wasEmpty, isEmpty in
            if wasEmpty && !isEmpty && isComposingNew {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                    onRequestScrollTo("link-list-add-\(blockID.uuidString)")
                }
            }
        }
        .onChange(of: inlineFocus) { _, newFocus in
            onFocusChange(newFocus != nil)
            if let newFocus {
                let targetID: AnyHashable = switch newFocus {
                case .newItem: "link-list-add-\(blockID.uuidString)"
                case .editTitle(let id), .editTarget(let id): "link-list-row-\(id.uuidString)"
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) {
                    onRequestScrollTo(targetID)
                }
            }
            if newFocus == nil {
                if isComposingNew {
                    commitNewItemDraft(keepComposing: false)
                }
                commitInlineEditIfNeeded()
            }
        }
        .confirmationDialog(
            "Remove link?",
            isPresented: Binding(
                get: { confirmsRemovalID != nil },
                set: { if !$0 { confirmsRemovalID = nil } }
            ),
            titleVisibility: .visible,
            presenting: confirmsRemovalID
        ) { itemID in
            Button("Remove", role: .destructive) {
                if editingItemID == itemID {
                    editingItemID = nil
                }
                onRemoveItem(itemID)
            }
        }
    }

    // MARK: - Inline WYSIWYG Add Row

    private var inlineAddRow: some View {
        let trimmed = newItemDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        let suggestions = matchingNotes(for: newItemDraft)
        let isURL = WorkspacePath.isExternalURL(trimmed)
        let hasExactTitleMatch = suggestions.contains { $0.title.caseInsensitiveCompare(trimmed) == .orderedSame }

        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 12) {
                if hasAnyIcon {
                    Image(systemName: isURL ? "link" : "doc.badge.plus")
                        .font(.system(size: 15))
                        .foregroundStyle(.secondary)
                        .frame(width: 24, height: 24)
                }

                TextField("New note, existing note, or URL", text: $newItemDraft)
                    .font(AppearanceTypography.swiftUIFont(for: appearance.bodyFont, textStyle: .body, fontSize: appearance.fontSize))
                    .foregroundStyle(.primary)
                    .focused($inlineFocus, equals: .newItem)
                    .submitLabel(.done)
                    .onSubmit {
                        commitNewItemDraft(keepComposing: !trimmed.isEmpty)
                    }
                    .accessibilityIdentifier("link-list-inline-input")

                if !trimmed.isEmpty {
                    Button {
                        commitNewItemDraft(keepComposing: false)
                    } label: {
                        Image(systemName: "arrow.up.circle.fill")
                            .font(.title3)
                            .foregroundStyle(Color.spitiAccent)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Add")
                } else {
                    Button {
                        isComposingNew = false
                        inlineFocus = nil
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.body)
                            .foregroundStyle(.tertiary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Cancel")
                }
            }

            if !trimmed.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        if !isURL && !hasExactTitleMatch {
                            Button {
                                createAndAddNote(title: trimmed, keepComposing: true)
                            } label: {
                                Label("Create \"\(trimmed)\"", systemImage: "doc.badge.plus")
                                    .font(.caption.weight(.medium))
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(Color.accentColor.opacity(0.14), in: Capsule())
                                    .foregroundStyle(Color.accentColor)
                            }
                            .buttonStyle(.plain)
                        }

                        if isURL {
                            Button {
                                addExternalURL(trimmed, keepComposing: true)
                            } label: {
                                Label("Add Link", systemImage: "link")
                                    .font(.caption.weight(.medium))
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(Color.accentColor.opacity(0.14), in: Capsule())
                                    .foregroundStyle(Color.accentColor)
                            }
                            .buttonStyle(.plain)
                        }

                        ForEach(suggestions) { entry in
                            Button {
                                UISelectionFeedbackGenerator().selectionChanged()
                                let target = WorkspacePath.relativeLink(from: parentPath, to: entry.path)
                                let item = SegmentedLinkListItem(
                                    target: target,
                                    label: entry.title,
                                    alias: nil,
                                    usesWikilink: true
                                )
                                onAddItem(item)
                                newItemDraft = ""
                                inlineFocus = .newItem
                            } label: {
                                HStack(spacing: 4) {
                                    if let icon = entry.icon, !icon.isEmpty, !WorkspacePath.isSupportedImagePath(icon) {
                                        Text(icon)
                                            .font(.caption)
                                    } else {
                                        Image(systemName: "doc.text")
                                            .font(.caption2)
                                    }
                                    Text(entry.title)
                                        .font(.caption.weight(.medium))
                                        .lineLimit(1)
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(Color(uiColor: .secondarySystemGroupedBackground), in: Capsule())
                                .foregroundStyle(.primary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.leading, hasAnyIcon ? 36 : 0)
                }
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
        .id("link-list-add-\(blockID.uuidString)")
    }

    private func commitNewItemDraft(keepComposing: Bool) {
        let trimmed = newItemDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            isComposingNew = false
            inlineFocus = nil
            return
        }
        if WorkspacePath.isExternalURL(trimmed) {
            addExternalURL(trimmed, keepComposing: keepComposing)
            return
        }
        let suggestions = matchingNotes(for: trimmed)
        if let exact = suggestions.first(where: { $0.title.caseInsensitiveCompare(trimmed) == .orderedSame }) {
            let target = WorkspacePath.relativeLink(from: parentPath, to: exact.path)
            onAddItem(SegmentedLinkListItem(target: target, label: exact.title, alias: nil, usesWikilink: true))
            newItemDraft = ""
            if keepComposing {
                inlineFocus = .newItem
            } else {
                isComposingNew = false
                inlineFocus = nil
            }
            return
        }
        createAndAddNote(title: trimmed, keepComposing: keepComposing)
    }

    private func createAndAddNote(title: String, keepComposing: Bool) {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        if let createdTarget = onCreateNoteForTitle(title) {
            onAddItem(SegmentedLinkListItem(
                target: createdTarget,
                label: title,
                alias: nil,
                usesWikilink: true
            ))
        } else {
            onAddItem(SegmentedLinkListItem(
                target: title,
                label: title,
                alias: nil,
                usesWikilink: true
            ))
        }
        newItemDraft = ""
        if keepComposing {
            inlineFocus = .newItem
        } else {
            isComposingNew = false
            inlineFocus = nil
        }
    }

    private func addExternalURL(_ urlString: String, keepComposing: Bool) {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        let label = URL(string: urlString)?.host ?? urlString
        onAddItem(SegmentedLinkListItem(
            target: urlString,
            label: label,
            alias: nil,
            usesWikilink: false
        ))
        newItemDraft = ""
        if keepComposing {
            inlineFocus = .newItem
        } else {
            isComposingNew = false
            inlineFocus = nil
        }
    }

    // MARK: - Inline WYSIWYG Edit Row

    private func beginInlineEdit(for item: SegmentedLinkListItem, currentTitle: String) {
        commitInlineEditIfNeeded()
        isComposingNew = false
        newItemDraft = ""
        revealedSwipeRow = nil
        editingItemID = item.id
        editTitleDraft = item.usesWikilink ? (item.alias ?? currentTitle) : item.label
        editTargetDraft = item.target
        DispatchQueue.main.async {
            inlineFocus = .editTitle(item.id)
        }
    }

    private func commitInlineEditIfNeeded() {
        guard let id = editingItemID,
              let original = items.first(where: { $0.id == id }) else {
            editingItemID = nil
            return
        }
        let trimmedTarget = editTargetDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedTitle = editTitleDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedTarget.isEmpty {
            let isExternal = WorkspacePath.isExternalURL(trimmedTarget)
            let resolved = store.index.checklistLinkedNote(trimmedTarget, from: parentPath)
            let defaultTitle = resolved?.title ?? WorkspacePath.displayName(for: trimmedTarget)
            let usesWikilink = isExternal ? false : original.usesWikilink
            let updated = SegmentedLinkListItem(
                id: original.id,
                bulletMarker: original.bulletMarker,
                target: trimmedTarget,
                label: trimmedTitle.isEmpty ? defaultTitle : trimmedTitle,
                alias: usesWikilink ? (trimmedTitle.isEmpty || trimmedTitle == defaultTitle ? nil : trimmedTitle) : nil,
                usesWikilink: usesWikilink
            )
            if updated != original {
                onUpdateItem(updated)
            }
        }
        editingItemID = nil
    }

    private func inlineEditRow(
        item: SegmentedLinkListItem,
        emojiIcon: String?,
        iconImage: UIImage?,
        isExternal: Bool
    ) -> some View {
        let suggestions = matchingNotes(for: editTargetDraft)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 12) {
                if hasAnyIcon {
                    iconSlot(iconImage: iconImage, emojiIcon: emojiIcon, isExternal: isExternal)
                }

                TextField("Display title", text: $editTitleDraft)
                    .font(AppearanceTypography.swiftUIFont(for: appearance.bodyFont, textStyle: .body, fontSize: appearance.fontSize))
                    .foregroundStyle(.primary)
                    .focused($inlineFocus, equals: .editTitle(item.id))
                    .submitLabel(.done)
                    .onSubmit {
                        commitInlineEditIfNeeded()
                        inlineFocus = nil
                    }

                Button("Done") {
                    commitInlineEditIfNeeded()
                    inlineFocus = nil
                }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Color.accentColor)
                .buttonStyle(.plain)
            }

            HStack(spacing: 6) {
                Image(systemName: "link")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                TextField("Note path or URL", text: $editTargetDraft)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .focused($inlineFocus, equals: .editTarget(item.id))
                    .submitLabel(.done)
                    .onSubmit {
                        commitInlineEditIfNeeded()
                        inlineFocus = nil
                    }
            }
            .padding(.leading, hasAnyIcon ? 36 : 0)

            if !suggestions.isEmpty && inlineFocus == .editTarget(item.id) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(suggestions) { entry in
                            Button {
                                editTargetDraft = WorkspacePath.relativeLink(from: parentPath, to: entry.path)
                                if editTitleDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                    editTitleDraft = entry.title
                                }
                            } label: {
                                Text(entry.title)
                                    .font(.caption.weight(.medium))
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(Color(uiColor: .secondarySystemGroupedBackground), in: Capsule())
                                    .foregroundStyle(.primary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.leading, hasAnyIcon ? 36 : 0)
                }
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
        .background(Color(uiColor: .secondarySystemGroupedBackground).opacity(0.45))
        .id("link-list-row-\(item.id.uuidString)")
    }

    // MARK: - Display Row

    @ViewBuilder
    private func linkRow(
        item: SegmentedLinkListItem,
        resolvedPath: String?,
        index: Int,
        totalVisible: Int,
        title: String,
        subtitle: String?,
        emojiIcon: String?,
        iconImage: UIImage?,
        statusBadge: String?,
        isExternal: Bool
    ) -> some View {
        let baseRow = Button {
            revealedSwipeRow = nil
            onOpenLink(item.target)
        } label: {
            HStack(alignment: .center, spacing: 12) {
                if hasAnyIcon {
                    iconSlot(iconImage: iconImage, emojiIcon: emojiIcon, isExternal: isExternal)
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(AppearanceTypography.swiftUIFont(for: appearance.bodyFont, textStyle: .body, fontSize: appearance.fontSize))
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)

                    if let subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(AppearanceTypography.swiftUIFont(for: appearance.bodyFont, textStyle: .subheadline, fontSize: appearance.fontSize))
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                if let statusBadge, !statusBadge.isEmpty {
                    Text(statusBadge)
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(Color(uiColor: HashtagColor.foreground(for: statusBadge)))
                        .lineLimit(1)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(
                            Color(uiColor: HashtagColor.solidUIColor(forSlot: HashtagColor.slot(for: statusBadge)))
                                .opacity(0.13),
                            in: Capsule()
                        )
                }

                Image(systemName: isExternal ? "arrow.up.right" : "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, subtitle == nil ? 11 : 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)

        let withContextMenu = baseRow.contextMenu {
            Button {
                onOpenLink(item.target)
            } label: {
                Label("Open", systemImage: isExternal ? "arrow.up.right" : "doc.text")
            }

            #if targetEnvironment(macCatalyst)
            if isExternal, let url = URL(string: item.target), let openWebLink {
                Button {
                    openWebLink(url, .splitVertical)
                } label: {
                    Label("Open in Split Right", systemImage: "rectangle.split.2x1")
                }
                Button {
                    openWebLink(url, .newTab)
                } label: {
                    Label("Open in New Tab", systemImage: "plus.rectangle.on.rectangle")
                }
                Button {
                    openWebLink(url, .externalBrowser)
                } label: {
                    Label("Open in Browser", systemImage: "safari")
                }
            } else if !isExternal, let openLinkInSplit {
                Button {
                    openLinkInSplit(item.target, .splitVertical)
                } label: {
                    Label("Open in Split Right", systemImage: "rectangle.split.2x1")
                }
                Button {
                    openLinkInSplit(item.target, .splitHorizontal)
                } label: {
                    Label("Open in Split Below", systemImage: "rectangle.split.1x2")
                }
                Button {
                    openLinkInSplit(item.target, .newTab)
                } label: {
                    Label("Open in New Tab", systemImage: "plus.rectangle.on.rectangle")
                }
            }
            #endif

            if allowsEditing {
                Divider()

                Button {
                    beginInlineEdit(for: item, currentTitle: title)
                } label: {
                    Label("Edit", systemImage: "pencil")
                }

                if index > 0 {
                    Button {
                        onMoveItem(item.id, -1)
                    } label: {
                        Label("Move Up", systemImage: "arrow.up")
                    }
                }

                if index < totalVisible - 1 {
                    Button {
                        onMoveItem(item.id, 1)
                    } label: {
                        Label("Move Down", systemImage: "arrow.down")
                    }
                }

                if let resolvedPath, let onArchiveLink, canArchiveLink(resolvedPath) {
                    Button {
                        onArchiveLink(resolvedPath)
                    } label: {
                        Label("Archive", systemImage: "archivebox")
                    }
                }

                Divider()

                Button {
                    onEditRawMarkdown()
                } label: {
                    Label("Edit Raw Markdown", systemImage: "chevron.left.forwardslash.chevron.right")
                }

                Button(role: .destructive) {
                    confirmsRemovalID = item.id
                } label: {
                    Label("Remove", systemImage: "trash")
                }
            }
        }

        if allowsEditing {
            withContextMenu
                .modifier(DocumentRowSwipeActions(
                    revealedRow: $revealedSwipeRow,
                    onOpen: { beginInlineEdit(for: item, currentTitle: title) },
                    onRemove: { confirmsRemovalID = item.id }
                ))
                .draggable(item.id.uuidString) {
                    HStack(spacing: 8) {
                        if let emojiIcon {
                            Text(emojiIcon)
                        }
                        Text(title)
                            .font(.body)
                            .foregroundStyle(.primary)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(
                        Color(uiColor: .secondarySystemGroupedBackground),
                        in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                    )
                }
                .dropDestination(for: String.self) { dropped, _ in
                    guard let raw = dropped.first,
                          let draggedID = UUID(uuidString: raw),
                          items.contains(where: { $0.id == draggedID }) else {
                        return false
                    }
                    onReorder(draggedID, item.id)
                    return true
                }
        } else {
            withContextMenu
        }
    }

    @ViewBuilder
    private func iconSlot(iconImage: UIImage?, emojiIcon: String?, isExternal: Bool) -> some View {
        ZStack {
            if let iconImage {
                Image(uiImage: iconImage)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 24, height: 24)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            } else if let emojiIcon {
                Text(emojiIcon)
                    .font(.system(size: 18))
            } else {
                Image(systemName: isExternal ? "link" : "doc.text")
                    .font(.system(size: 15))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: 24, height: 24)
    }
}

/// Reusable sheet for adding/picking a link item (used by `CardsBlockEditorSheet`).
struct LinkListItemEditorSheet: View {
    let store: WorkspaceStore
    let parentPath: String
    let existingItem: SegmentedLinkListItem?
    let onSave: (SegmentedLinkListItem) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var targetText: String
    @State private var aliasText: String
    @State private var usesWikilink: Bool
    @State private var searchQuery: String = ""

    init(
        store: WorkspaceStore,
        parentPath: String,
        existingItem: SegmentedLinkListItem?,
        onSave: @escaping (SegmentedLinkListItem) -> Void
    ) {
        self.store = store
        self.parentPath = parentPath
        self.existingItem = existingItem
        self.onSave = onSave
        _targetText = State(initialValue: existingItem?.target ?? "")
        _aliasText = State(initialValue: existingItem.map { $0.usesWikilink ? ($0.alias ?? "") : $0.label } ?? "")
        _usesWikilink = State(initialValue: existingItem?.usesWikilink ?? true)
    }

    private var matchingEntries: [WorkspaceEntrySummary] {
        let query = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let candidates = store.index.entries.filter { $0.path != parentPath && !$0.isView }
        if query.isEmpty {
            return Array(candidates.sorted { $0.updatedAt > $1.updatedAt }.prefix(25))
        }
        return Array(candidates.filter {
            $0.title.localizedCaseInsensitiveContains(query) || $0.path.localizedCaseInsensitiveContains(query)
        }.prefix(25))
    }

    private var canSave: Bool {
        !targetText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Link") {
                    TextField("Note path or URL", text: $targetText)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    TextField("Custom label (optional)", text: $aliasText)
                }

                Section("Pick a Note") {
                    TextField("Search notes…", text: $searchQuery)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()

                    ForEach(matchingEntries) { entry in
                        Button {
                            let relative = WorkspacePath.relativeLink(from: parentPath, to: entry.path)
                            targetText = relative
                            usesWikilink = true
                            if existingItem == nil {
                                saveAndDismiss(target: relative, alias: aliasText, wikilink: true)
                            }
                        } label: {
                            HStack(spacing: 10) {
                                if let icon = entry.icon, !icon.isEmpty, !WorkspacePath.isSupportedImagePath(icon) {
                                    Text(icon)
                                } else {
                                    Image(systemName: "doc.text")
                                        .foregroundStyle(.secondary)
                                }
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(entry.title)
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                    if let dir = entry.directoryLabel, !dir.isEmpty {
                                        Text(dir)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                }
                                Spacer(minLength: 0)
                                if targetText == entry.path || targetText == WorkspacePath.relativeLink(from: parentPath, to: entry.path) {
                                    Image(systemName: "checkmark")
                                        .foregroundStyle(Color.accentColor)
                                }
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .navigationTitle(existingItem == nil ? "Add Link" : "Edit Link")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        let trimmedTarget = targetText.trimmingCharacters(in: .whitespacesAndNewlines)
                        let isExternal = WorkspacePath.isExternalURL(trimmedTarget)
                        saveAndDismiss(
                            target: trimmedTarget,
                            alias: aliasText,
                            wikilink: isExternal ? false : usesWikilink
                        )
                    }
                    .disabled(!canSave)
                }
            }
        }
    }

    private func saveAndDismiss(target: String, alias: String, wikilink: Bool) {
        let trimmedTarget = target.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTarget.isEmpty else { return }
        let trimmedAlias = alias.trimmingCharacters(in: .whitespacesAndNewlines)
        let item = SegmentedLinkListItem(
            id: existingItem?.id ?? UUID(),
            bulletMarker: existingItem?.bulletMarker ?? "-",
            target: trimmedTarget,
            label: trimmedAlias.isEmpty ? WorkspacePath.displayName(for: trimmedTarget) : trimmedAlias,
            alias: wikilink ? (trimmedAlias.isEmpty ? nil : trimmedAlias) : nil,
            usesWikilink: wikilink
        )
        onSave(item)
        dismiss()
    }
}
