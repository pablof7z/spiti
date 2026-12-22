import Observation
import SpitiPluginKit
import SwiftUI
import UIKit

/// Native WYSIWYG editable link-list widget rendered in place of link-only bullet lists.
/// Backed by `SelfSizingLinkListCollectionView` (`UICollectionView` + compositional list layout)
/// for true native live-reordering drag & drop, native swipe actions, and native context menus.
struct SegmentedLinkListSection: View {
    let items: [SegmentedLinkListItem]
    let projection: LinkListProjection
    let store: WorkspaceStore
    let parentPath: String
    let appearance: AppearanceSettings
    let allowsEditing: Bool
    var isNoteActivelyEditing: Bool = false
    var focusRequest: SegmentedEditorSession.LinkListFocusRequest? = nil
    var selectedRowIDs: Set<UUID> = []
    var folderSort: SortSpec = .defaultFolder
    var collapseWindow: FolderCollapseWindow = .default
    var onChangeFolderSort: ((SortSpec) -> Void)? = nil
    var onChangeCollapseWindow: ((FolderCollapseWindow) -> Void)? = nil
    var onToggleExpanded: (() -> Void)? = nil

    let onOpenLink: (String, OpenDisposition?) -> Void
    let onAddItem: (SegmentedLinkListItem) -> Void
    let onCreateNoteForTitle: (String) -> String?
    let onUpdateItem: (SegmentedLinkListItem) -> Void
    let onRemoveItems: (Set<UUID>) -> Void
    var deletionCandidates: Set<String> = []
    var onDeleteLinkedNote: ((SegmentedLinkListItem, WorkspaceStore.LinkedNoteDeletion) async throws -> Bool)? = nil
    var onSelectRow: (UUID) -> Void = { _ in }
    var onExtendRowSelection: (UUID) -> Void = { _ in }
    var onToggleRowSelection: (UUID) -> Void = { _ in }
    var onSelectAllRows: (UUID?) -> Void = { _ in }
    var onClearRowSelection: () -> Void = {}
    var onArchiveLink: ((String) -> Void)? = nil
    var canArchiveLink: (String) -> Bool = { _ in false }
    let onReorder: (UUID, UUID) -> Void
    let onMoveItem: (UUID, Int) -> Void
    var onMoveFocusOut: (Int) -> Void = { _ in }
    var onFocusChange: (Bool) -> Void = { _ in }
    var onRequestScrollTo: (AnyHashable) -> Void = { _ in }

    let blockID: UUID
    #if targetEnvironment(macCatalyst)
    @Environment(\.workspaceOpenLinkInSplit) private var openLinkInSplit
    @Environment(\.workspaceOpenWebLink) private var openWebLink
    #endif
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    @State private var controller = SegmentedLinkListController()
    @State private var lastHandledFocusToken: Int = 0

    private func computeHasAnyIcon(for visibleItems: [SegmentedLinkListItem]) -> Bool {
        visibleItems.contains { item in
            store.linkPresentation(for: item.target, from: parentPath)?.icon != nil
        }
    }

    private func matchingNotes(for rawQuery: String) -> [WorkspaceEntrySummary] {
        store.matchingLinkCandidates(query: rawQuery, excludingPath: parentPath)
    }

    private func displayTitle(for item: SegmentedLinkListItem, resolved: WorkspaceEntrySummary?) -> String {
        LinkListDisplayProjection.displayTitle(for: item, resolved: resolved)
    }

    private func syncController(visibleItems: [SegmentedLinkListItem], hasAnyIcon: Bool) {
        controller.items = items
        controller.visibleItems = visibleItems
        controller.store = store
        controller.parentPath = parentPath
        controller.appearance = appearance
        controller.allowsEditing = allowsEditing
        controller.isNoteActivelyEditing = isNoteActivelyEditing
        controller.selectedRowIDs = selectedRowIDs
        controller.hasAnyIcon = hasAnyIcon
        if controller.observedHasAnyIcon != hasAnyIcon {
            controller.observedHasAnyIcon = hasAnyIcon
        }
        controller.blockID = blockID
        controller.onOpenLink = onOpenLink
        controller.onAddItem = onAddItem
        controller.onCreateNoteForTitle = onCreateNoteForTitle
        controller.onUpdateItem = onUpdateItem
        controller.onRemoveItems = onRemoveItems
        controller.deletionCandidates = deletionCandidates
        controller.onSelectRow = onSelectRow
        controller.onExtendRowSelection = onExtendRowSelection
        controller.onToggleRowSelection = onToggleRowSelection
        controller.onSelectAllRows = onSelectAllRows
        controller.onClearRowSelection = onClearRowSelection
        controller.onArchiveLink = onArchiveLink
        controller.canArchiveLink = canArchiveLink
        controller.onReorder = onReorder
        controller.onMoveItem = onMoveItem
        controller.onMoveFocusOut = onMoveFocusOut
        controller.onFocusChange = onFocusChange
        controller.onRequestScrollTo = onRequestScrollTo
        #if targetEnvironment(macCatalyst)
        controller.openLinkInSplit = openLinkInSplit
        controller.openWebLink = openWebLink
        #endif
    }

    var body: some View {
        let _ = store.linkMetadataTick
        let linkPresentationRevision = store.pluginHost.linkPresentationInvalidator.revision
        let currentVisibleItems = projection.displayed
        let collapsedCount = projection.collapsedCount
        let showsFolderSortControls = projection.showsFolderSortControls
        let currentHasAnyIcon = computeHasAnyIcon(for: currentVisibleItems)
        let _ = syncController(visibleItems: currentVisibleItems, hasAnyIcon: currentHasAnyIcon)
        let showListFooter = allowsEditing && controller.isListFocused

        VStack(alignment: .leading, spacing: 0) {
            if allowsEditing && !selectedRowIDs.isEmpty {
                HStack(spacing: 12) {
                    Text("\(selectedRowIDs.count) selected")
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    if selectedRowIDs.count < currentVisibleItems.count {
                        Button("Select All") {
                            onSelectAllRows(nil)
                        }
                        .font(.footnote)
                        .accessibilityIdentifier("link-list-select-all-button")
                    }
                    Button("Remove", role: .destructive) {
                        onRemoveItems(selectedRowIDs)
                    }
                    .font(.footnote.weight(.medium))
                    .accessibilityIdentifier("link-list-batch-remove-button")
                    Button("Done") {
                        onClearRowSelection()
                    }
                    .font(.footnote)
                    .accessibilityIdentifier("link-list-selection-done-button")
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 6)
            } else if showsFolderSortControls {
                HStack(spacing: 0) {
                    Spacer(minLength: 0)
                    FolderSortMenuButton(
                        sort: folderSort,
                        collapseWindow: collapseWindow,
                        propertyOptions: store.availableCustomSortOptions,
                        onSelectSort: { newSort in
                            onChangeFolderSort?(newSort)
                        },
                        onSelectCollapseWindow: onChangeCollapseWindow
                    )
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 2)
            }

            NativeEditableLinkListCollectionView(
                controller: controller,
                visibleItems: currentVisibleItems,
                parentPath: parentPath,
                appearance: appearance,
                allowsEditing: allowsEditing,
                allowsReordering: allowsEditing && !showsFolderSortControls && selectedRowIDs.isEmpty,
                editingItemID: controller.editingItemID,
                selectedRowIDs: selectedRowIDs,
                hasAnyIcon: currentHasAnyIcon,
                linkMetadataTick: store.linkMetadataTick,
                linkPresentationRevision: linkPresentationRevision,
                isAccessibilitySize: dynamicTypeSize.isAccessibilitySize
            )

            if collapsedCount > 0 {
                Button {
                    onToggleExpanded?()
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "ellipsis")
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(.tertiary)
                            .frame(width: currentHasAnyIcon ? 24 : nil, alignment: .center)
                        Text("\(collapsedCount) more")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 20)
                    .padding(.vertical, 8)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Show \(collapsedCount) more items")
                .accessibilityIdentifier("link-list-collapsed-more-button")
            }

            if showListFooter {
                if controller.isComposingNew {
                    inlineAddRow
                } else {
                    Button {
                        controller.beginComposingNew()
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "plus")
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(.secondary)
                                .frame(width: currentHasAnyIcon ? 24 : nil, alignment: .center)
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
        .onChange(of: focusRequest) { _, request in
            handleFocusRequest(request)
        }
        .onAppear {
            handleFocusRequest(focusRequest)
        }
        .onChange(of: allowsEditing) { _, editable in
            if !editable {
                controller.endAllEditing()
            }
        }
        .alert(
            "Delete note?",
            isPresented: Binding(
                get: { controller.pendingNoteDeletion != nil },
                set: { if !$0 { controller.pendingNoteDeletion = nil } }
            ),
            presenting: controller.pendingNoteDeletion
        ) { deletion in
            Button("Delete", role: .destructive) {
                controller.isDeletingNote = true
                Task { @MainActor in
                    defer { controller.isDeletingNote = false }
                    do {
                        if try await onDeleteLinkedNote?(deletion.item, deletion.target) != true {
                            controller.removalIssue = "The note or its links changed. Swipe the row again for the available action."
                        }
                    } catch {
                        controller.removalIssue = error.localizedDescription
                    }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: { deletion in
            Text("Delete “\(deletion.title)” from the workspace and remove its link here?")
        }
        .alert("Couldn’t delete note", isPresented: Binding(
            get: { controller.removalIssue != nil },
            set: { if !$0 { controller.removalIssue = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(controller.removalIssue ?? "")
        }
        .confirmationDialog(
            "Remove link?",
            isPresented: Binding(
                get: { controller.confirmsRemovalID != nil },
                set: { if !$0 { controller.confirmsRemovalID = nil } }
            ),
            titleVisibility: .visible,
            presenting: controller.confirmsRemovalID
        ) { itemID in
            Button("Remove", role: .destructive) {
                if controller.editingItemID == itemID {
                    controller.editingItemID = nil
                }
                onRemoveItems([itemID])
            }
        }
    }

    private func handleFocusRequest(_ request: SegmentedEditorSession.LinkListFocusRequest?) {
        guard allowsEditing,
              let request,
              request.blockID == blockID,
              request.token != lastHandledFocusToken else { return }
        lastHandledFocusToken = request.token
        switch request.target {
        case .item(let itemID):
            if let item = controller.visibleItems.first(where: { $0.id == itemID }) {
                let resolved = store.linkedNoteSummary(item.target, from: parentPath)
                controller.beginInlineEdit(for: item, currentTitle: displayTitle(for: item, resolved: resolved), tapPoint: nil)
            } else if let first = controller.visibleItems.first {
                let resolved = store.linkedNoteSummary(first.target, from: parentPath)
                controller.beginInlineEdit(for: first, currentTitle: displayTitle(for: first, resolved: resolved), tapPoint: nil)
            } else {
                controller.beginComposingNew()
            }
        case .newItem:
            controller.beginComposingNew()
        }
    }

    // MARK: - Inline WYSIWYG Add Row

    private var inlineAddRow: some View {
        let trimmed = controller.newItemDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        let suggestions = matchingNotes(for: controller.newItemDraft)
        let isURL = WorkspacePath.isExternalURL(trimmed)
        let hasExactTitleMatch = suggestions.contains { $0.title.caseInsensitiveCompare(trimmed) == .orderedSame }

        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 12) {
                if controller.hasAnyIcon {
                    Image(systemName: isURL ? "link" : "doc.badge.plus")
                        .font(.system(size: 15))
                        .foregroundStyle(.secondary)
                        .frame(width: 24, height: 24)
                }

                LinkListInlineTextField(
                    text: Binding(
                        get: { controller.newItemDraft },
                        set: { controller.newItemDraft = $0 }
                    ),
                    placeholder: "New note, existing note, or URL",
                    font: AppearanceTypography.uiFont(for: appearance.bodyFont, textStyle: .body, fontSize: appearance.fontSize),
                    textColor: .label,
                    isAutocapitalized: true,
                    returnKeyType: .done,
                    focusToken: controller.activeField == .newItem ? controller.focusToken : 0,
                    pendingTapPoint: nil,
                    accessibilityID: "link-list-inline-input",
                    onBeginEditing: {
                        controller.handleFieldDidBeginEditing(.newItem)
                    },
                    onEndEditing: {
                        controller.handleFieldDidEndEditing(.newItem)
                    },
                    onReturn: {
                        controller.commitNewItemDraft(keepComposing: !trimmed.isEmpty)
                    },
                    onMoveUp: {
                        controller.handleNewItemMoveUp()
                    },
                    onMoveDown: {
                        controller.handleNewItemMoveDown()
                    },
                    onEscape: {
                        controller.cancelComposingNew()
                    }
                )

                if !trimmed.isEmpty {
                    Button {
                        controller.commitNewItemDraft(keepComposing: false)
                    } label: {
                        Image(systemName: "arrow.up.circle.fill")
                            .font(.title3)
                            .foregroundStyle(Color.spitiAccent)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Add")
                }
            }

            if !trimmed.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        if !isURL && !hasExactTitleMatch {
                            Button {
                                controller.createAndAddNote(title: trimmed, keepComposing: true)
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
                                controller.addExternalURL(trimmed, keepComposing: true)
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
                                controller.addSuggestedNote(entry)
                            } label: {
                                HStack(spacing: 4) {
                                    if let icon = entry.icon, !icon.isEmpty, WorkspacePath.attachmentKind(for: icon) != .image {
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
                    .padding(.leading, controller.hasAnyIcon ? 36 : 0)
                }
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
        .id("link-list-add-\(blockID.uuidString)")
    }
}

// MARK: - Observable State Controller

@MainActor
@Observable
final class SegmentedLinkListController {
    enum ActiveField: Equatable {
        case newItem
        case editTitle(UUID)
        case editShortDescription(UUID)
        case editTarget(UUID)
    }

    var editingItemID: UUID? = nil
    var editTitleDraft: String = ""
    var editShortDescriptionDraft: String = ""
    var editShortDescriptionInitial: String = ""
    var editShortDescriptionTargetPath: String? = nil
    var isEditingTargetPath: Bool = false
    var editTargetDraft: String = ""
    var pendingTapPoint: CGPoint? = nil
    var isComposingNew: Bool = false
    var newItemDraft: String = ""
    var activeField: ActiveField? = nil
    var focusToken: Int = 0
    var confirmsRemovalID: UUID? = nil
    var pendingNoteDeletion: (item: SegmentedLinkListItem, target: WorkspaceStore.LinkedNoteDeletion, title: String)?
    var removalIssue: String?
    @ObservationIgnored var isDeletingNote = false
    @ObservationIgnored var deletionCandidates: Set<String> = []
    var observedHasAnyIcon: Bool = false

    var isListFocused: Bool {
        editingItemID != nil || isComposingNew || activeField != nil
    }

    // Bound context updated on render
    @ObservationIgnored var items: [SegmentedLinkListItem] = []
    @ObservationIgnored var visibleItems: [SegmentedLinkListItem] = []
    @ObservationIgnored var store: WorkspaceStore?
    @ObservationIgnored var parentPath: String = ""
    @ObservationIgnored var appearance: AppearanceSettings = .default
    @ObservationIgnored var allowsEditing: Bool = false
    @ObservationIgnored var isNoteActivelyEditing: Bool = false
    @ObservationIgnored var selectedRowIDs: Set<UUID> = []
    @ObservationIgnored var hasAnyIcon: Bool = false
    @ObservationIgnored var blockID: UUID = UUID()
    @ObservationIgnored var onOpenLink: (String, OpenDisposition?) -> Void = { _, _ in }
    @ObservationIgnored var onAddItem: (SegmentedLinkListItem) -> Void = { _ in }
    @ObservationIgnored var onCreateNoteForTitle: (String) -> String? = { _ in nil }
    @ObservationIgnored var onUpdateItem: (SegmentedLinkListItem) -> Void = { _ in }
    @ObservationIgnored var onRemoveItems: (Set<UUID>) -> Void = { _ in }
    @ObservationIgnored var onSelectRow: (UUID) -> Void = { _ in }
    @ObservationIgnored var onExtendRowSelection: (UUID) -> Void = { _ in }
    @ObservationIgnored var onToggleRowSelection: (UUID) -> Void = { _ in }
    @ObservationIgnored var onSelectAllRows: (UUID?) -> Void = { _ in }
    @ObservationIgnored var onClearRowSelection: () -> Void = {}
    @ObservationIgnored var onArchiveLink: ((String) -> Void)? = nil
    @ObservationIgnored var canArchiveLink: (String) -> Bool = { _ in false }
    @ObservationIgnored var onReorder: (UUID, UUID) -> Void = { _, _ in }
    @ObservationIgnored var onMoveItem: (UUID, Int) -> Void = { _, _ in }
    @ObservationIgnored var onMoveFocusOut: (Int) -> Void = { _ in }
    @ObservationIgnored var onFocusChange: (Bool) -> Void = { _ in }
    @ObservationIgnored var onRequestScrollTo: (AnyHashable) -> Void = { _ in }
    @ObservationIgnored var onLayoutInvalidationNeeded: (() -> Void)?
    #if targetEnvironment(macCatalyst)
    @ObservationIgnored var openLinkInSplit: ((String, OpenDisposition) -> Void)?
    @ObservationIgnored var openWebLink: ((URL, OpenDisposition) -> Void)?
    #endif

    @ObservationIgnored private var focusTransitionGeneration: Int = 0
    @ObservationIgnored private var reportedFocus: Bool = false

    private func notifyFocusIfChanged(_ focused: Bool) {
        if reportedFocus != focused {
            reportedFocus = focused
            onFocusChange(focused)
        }
    }

    func matchingNotes(for rawQuery: String) -> [WorkspaceEntrySummary] {
        guard let store else { return [] }
        return store.matchingLinkCandidates(query: rawQuery, excludingPath: parentPath)
    }

    func displayTitle(for item: SegmentedLinkListItem, resolved: WorkspaceEntrySummary?) -> String {
        if item.usesWikilink {
            return item.alias ?? resolved?.title ?? item.label
        }
        return item.label.isEmpty ? (resolved?.title ?? WorkspacePath.displayName(for: item.target)) : item.label
    }

    private static func normalizedShortDescription(_ raw: String) -> String {
        raw
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func beginInlineEdit(
        for item: SegmentedLinkListItem,
        currentTitle: String,
        tapPoint: CGPoint?,
        editingTargetPath: Bool = false
    ) {
        guard allowsEditing else { return }
        focusTransitionGeneration += 1
        commitInlineEditIfNeeded()
        isComposingNew = false
        newItemDraft = ""
        editingItemID = item.id
        editTitleDraft = item.usesWikilink ? (item.alias ?? currentTitle) : item.label
        editTargetDraft = item.target
        let isExternal = WorkspacePath.isExternalURL(item.target)
        let resolved = isExternal ? nil : store?.linkedNoteSummary(item.target, from: parentPath)
        if let resolved, let store {
            let doc = NoteDocument(store.text(for: resolved.path))
            if doc.canEditProperties {
                let descriptions = SegmentedProseTextView.bulletLinkDescriptions(for: resolved)
                let initialSubtitle = descriptions.short ?? descriptions.long ?? ""
                editShortDescriptionDraft = initialSubtitle
                editShortDescriptionInitial = initialSubtitle
                editShortDescriptionTargetPath = resolved.path
                isEditingTargetPath = editingTargetPath
            } else {
                editShortDescriptionDraft = ""
                editShortDescriptionInitial = ""
                editShortDescriptionTargetPath = nil
                isEditingTargetPath = true
            }
        } else {
            editShortDescriptionDraft = ""
            editShortDescriptionInitial = ""
            editShortDescriptionTargetPath = nil
            isEditingTargetPath = true
        }
        pendingTapPoint = tapPoint
        activeField = (editingTargetPath && isEditingTargetPath) ? .editTarget(item.id) : .editTitle(item.id)
        focusToken += 1
        notifyFocusIfChanged(true)
        onLayoutInvalidationNeeded?()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in
            self?.onRequestScrollTo("link-list-row-\(item.id.uuidString)")
        }
    }

    func beginComposingNew() {
        guard allowsEditing else { return }
        focusTransitionGeneration += 1
        commitInlineEditIfNeeded()
        editingItemID = nil
        pendingTapPoint = nil
        newItemDraft = ""
        isComposingNew = true
        activeField = .newItem
        focusToken += 1
        notifyFocusIfChanged(true)
        onLayoutInvalidationNeeded?()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in
            guard let self else { return }
            self.onRequestScrollTo("link-list-add-\(self.blockID.uuidString)")
        }
    }

    func focusEditTitle(for itemID: UUID) {
        guard editingItemID == itemID else { return }
        focusTransitionGeneration += 1
        pendingTapPoint = nil
        activeField = .editTitle(itemID)
        focusToken += 1
    }

    func focusEditShortDescription(for itemID: UUID) {
        guard editingItemID == itemID else { return }
        focusTransitionGeneration += 1
        pendingTapPoint = nil
        activeField = .editShortDescription(itemID)
        focusToken += 1
    }

    func focusEditTarget(for itemID: UUID) {
        guard editingItemID == itemID else { return }
        focusTransitionGeneration += 1
        pendingTapPoint = nil
        isEditingTargetPath = true
        activeField = .editTarget(itemID)
        focusToken += 1
        onLayoutInvalidationNeeded?()
    }

    func toggleEditTargetPath(for itemID: UUID) {
        guard editingItemID == itemID, editShortDescriptionTargetPath != nil else { return }
        focusTransitionGeneration += 1
        pendingTapPoint = nil
        isEditingTargetPath.toggle()
        activeField = isEditingTargetPath ? .editTarget(itemID) : .editTitle(itemID)
        focusToken += 1
        onLayoutInvalidationNeeded?()
    }

    func applyTargetSuggestion(_ entry: WorkspaceEntrySummary) {
        editTargetDraft = WorkspacePath.relativeLink(from: parentPath, to: entry.path)
        if editTitleDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            editTitleDraft = entry.title
        }
        let unchanged = Self.normalizedShortDescription(editShortDescriptionDraft)
            == Self.normalizedShortDescription(editShortDescriptionInitial)
        if unchanged, let store {
            let doc = NoteDocument(store.text(for: entry.path))
            if doc.canEditProperties {
                let descriptions = SegmentedProseTextView.bulletLinkDescriptions(for: entry)
                let seeded = descriptions.short ?? descriptions.long ?? ""
                editShortDescriptionDraft = seeded
                editShortDescriptionInitial = seeded
                editShortDescriptionTargetPath = entry.path
            } else {
                editShortDescriptionDraft = ""
                editShortDescriptionInitial = ""
                editShortDescriptionTargetPath = nil
            }
        }
        onLayoutInvalidationNeeded?()
    }

    func handleFieldDidBeginEditing(_ field: ActiveField) {
        focusTransitionGeneration += 1
        activeField = field
        notifyFocusIfChanged(true)
        onLayoutInvalidationNeeded?()
    }

    func handleFieldDidEndEditing(_ field: ActiveField) {
        let gen = focusTransitionGeneration
        DispatchQueue.main.async { [weak self] in
            guard let self,
                  gen == self.focusTransitionGeneration,
                  self.activeField == field else { return }
            self.activeField = nil
            if self.isComposingNew {
                self.commitNewItemDraft(keepComposing: false)
            }
            self.commitInlineEditIfNeeded()
            self.notifyFocusIfChanged(false)
            self.onLayoutInvalidationNeeded?()
        }
    }

    func endAllEditing() {
        focusTransitionGeneration += 1
        if isComposingNew {
            commitNewItemDraft(keepComposing: false)
        }
        commitInlineEditIfNeeded()
        isComposingNew = false
        editingItemID = nil
        activeField = nil
        notifyFocusIfChanged(false)
        onLayoutInvalidationNeeded?()
    }

    func commitInlineEditIfNeeded() {
        guard let id = editingItemID,
              let original = items.first(where: { $0.id == id }) else {
            editingItemID = nil
            editShortDescriptionDraft = ""
            editShortDescriptionInitial = ""
            editShortDescriptionTargetPath = nil
            isEditingTargetPath = false
            return
        }
        let trimmedTarget = editTargetDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedTitle = editTitleDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedTarget.isEmpty {
            let isExternal = WorkspacePath.isExternalURL(trimmedTarget)
            let resolved = store?.linkedNoteSummary(trimmedTarget, from: parentPath)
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
        if let shortDescPath = editShortDescriptionTargetPath {
            let normalizedDraft = Self.normalizedShortDescription(editShortDescriptionDraft)
            let normalizedInitial = Self.normalizedShortDescription(editShortDescriptionInitial)
            if normalizedDraft != normalizedInitial {
                store?.updateShortDescription(
                    forPath: shortDescPath,
                    value: normalizedDraft.isEmpty ? nil : normalizedDraft
                )
            }
        }
        editingItemID = nil
        pendingTapPoint = nil
        editShortDescriptionDraft = ""
        editShortDescriptionInitial = ""
        editShortDescriptionTargetPath = nil
        isEditingTargetPath = false
        onLayoutInvalidationNeeded?()
    }

    func handleEditItemMoveUp(itemID: UUID) {
        guard let idx = visibleItems.firstIndex(where: { $0.id == itemID }) else { return }
        if idx > 0 {
            let prev = visibleItems[idx - 1]
            let resolved = store?.linkedNoteSummary(prev.target, from: parentPath)
            beginInlineEdit(for: prev, currentTitle: displayTitle(for: prev, resolved: resolved), tapPoint: nil)
        } else {
            focusTransitionGeneration += 1
            commitInlineEditIfNeeded()
            activeField = nil
            notifyFocusIfChanged(false)
            onMoveFocusOut(-1)
        }
    }

    func handleEditItemMoveDownOrReturn(itemID: UUID) {
        guard let idx = visibleItems.firstIndex(where: { $0.id == itemID }) else { return }
        if idx + 1 < visibleItems.count {
            let next = visibleItems[idx + 1]
            let resolved = store?.linkedNoteSummary(next.target, from: parentPath)
            beginInlineEdit(for: next, currentTitle: displayTitle(for: next, resolved: resolved), tapPoint: nil)
        } else {
            beginComposingNew()
        }
    }

    func handleEditItemEscape() {
        let escapedItemID = editingItemID
        focusTransitionGeneration += 1
        commitInlineEditIfNeeded()
        activeField = nil
        notifyFocusIfChanged(false)
        if let escapedItemID, allowsEditing {
            onSelectRow(escapedItemID)
        } else {
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        }
    }

    func handleEditItemShiftMove(itemID: UUID, delta: Int) {
        focusTransitionGeneration += 1
        commitInlineEditIfNeeded()
        activeField = nil
        notifyFocusIfChanged(false)
        onSelectRow(itemID)
        if let idx = visibleItems.firstIndex(where: { $0.id == itemID }) {
            let nextIdx = idx + delta
            if visibleItems.indices.contains(nextIdx) {
                onExtendRowSelection(visibleItems[nextIdx].id)
            }
        }
    }

    func handleEditItemSelectAllRows(itemID: UUID) {
        focusTransitionGeneration += 1
        commitInlineEditIfNeeded()
        activeField = nil
        notifyFocusIfChanged(false)
        onSelectAllRows(itemID)
    }

    func handleNewItemMoveUp() {
        let trimmed = newItemDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            commitNewItemDraft(keepComposing: false)
        }
        if let last = visibleItems.last {
            let resolved = store?.linkedNoteSummary(last.target, from: parentPath)
            beginInlineEdit(for: last, currentTitle: displayTitle(for: last, resolved: resolved), tapPoint: nil)
        } else {
            focusTransitionGeneration += 1
            isComposingNew = false
            newItemDraft = ""
            activeField = nil
            notifyFocusIfChanged(false)
            onMoveFocusOut(-1)
        }
    }

    func handleNewItemMoveDown() {
        focusTransitionGeneration += 1
        let trimmed = newItemDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            commitNewItemDraft(keepComposing: false)
        } else {
            isComposingNew = false
            newItemDraft = ""
            activeField = nil
        }
        notifyFocusIfChanged(false)
        onMoveFocusOut(1)
    }

    func cancelComposingNew() {
        focusTransitionGeneration += 1
        isComposingNew = false
        newItemDraft = ""
        activeField = nil
        notifyFocusIfChanged(false)
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    func commitNewItemDraft(keepComposing: Bool) {
        let trimmed = newItemDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            focusTransitionGeneration += 1
            isComposingNew = false
            activeField = nil
            notifyFocusIfChanged(false)
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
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
                focusTransitionGeneration += 1
                isComposingNew = true
                activeField = .newItem
                focusToken += 1
            } else {
                focusTransitionGeneration += 1
                isComposingNew = false
                activeField = nil
                notifyFocusIfChanged(false)
            }
            return
        }
        createAndAddNote(title: trimmed, keepComposing: keepComposing)
    }

    func createAndAddNote(title: String, keepComposing: Bool) {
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
            focusTransitionGeneration += 1
            isComposingNew = true
            activeField = .newItem
            focusToken += 1
        } else {
            focusTransitionGeneration += 1
            isComposingNew = false
            activeField = nil
            notifyFocusIfChanged(false)
        }
    }

    func addExternalURL(_ urlString: String, keepComposing: Bool) {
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
            focusTransitionGeneration += 1
            isComposingNew = true
            activeField = .newItem
            focusToken += 1
        } else {
            focusTransitionGeneration += 1
            isComposingNew = false
            activeField = nil
            notifyFocusIfChanged(false)
        }
    }

    func addSuggestedNote(_ entry: WorkspaceEntrySummary) {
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
        focusTransitionGeneration += 1
        isComposingNew = true
        activeField = .newItem
        focusToken += 1
    }
}

// MARK: - Native UICollectionView Backing (Live Reorder Drag & Drop + Native Swipe Actions + Context Menus)

private final class LinkListModifierTrackingGestureRecognizer: UIGestureRecognizer {
    var lastModifierFlags: UIKeyModifierFlags = []

    override init(target: Any?, action: Selector?) {
        super.init(target: target, action: action)
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        lastModifierFlags = event.modifierFlags
        super.touchesBegan(touches, with: event)
        state = .failed
    }
}

private struct NativeEditableLinkListCollectionView: UIViewRepresentable {
    let controller: SegmentedLinkListController
    let visibleItems: [SegmentedLinkListItem]
    let parentPath: String
    let appearance: AppearanceSettings
    let allowsEditing: Bool
    var allowsReordering: Bool = true
    let editingItemID: UUID?
    let selectedRowIDs: Set<UUID>
    let hasAnyIcon: Bool
    let linkMetadataTick: Int
    let linkPresentationRevision: Int
    let isAccessibilitySize: Bool
    #if targetEnvironment(macCatalyst)
    @Environment(\.navigationHoverPreview) private var hoverPreview
    #endif

    func makeCoordinator() -> Coordinator {
        Coordinator(controller: controller)
    }

    func makeUIView(context: Context) -> SelfSizingLinkListCollectionView {
        let layout = SelfSizingLinkListCollectionView.makePlainListLayout(
            itemSeparatorHandler: { [weak coordinator = context.coordinator] indexPath, sectionSeparatorConfiguration in
                SelfSizingLinkListCollectionView.separatorConfiguration(
                    base: sectionSeparatorConfiguration,
                    isFirstRow: indexPath.item == 0,
                    hasAnyIcon: coordinator?.hasAnyIcon == true,
                    isAccessibilitySize: coordinator?.isAccessibilitySize == true
                )
            },
            leadingSwipeActions: { [weak coordinator = context.coordinator] indexPath in
                coordinator?.leadingSwipeActions(at: indexPath)
            },
            trailingSwipeActions: { [weak coordinator = context.coordinator] indexPath in
                coordinator?.trailingSwipeActions(at: indexPath)
            }
        )
        let collectionView = SelfSizingLinkListCollectionView.makeConfigured(layout: layout)
        collectionView.allowsMultipleSelection = allowsEditing
        collectionView.delegate = context.coordinator
        collectionView.dragDelegate = context.coordinator
        collectionView.dropDelegate = context.coordinator
        collectionView.dragInteractionEnabled = allowsReordering
        collectionView.reorderingCadence = .immediate

        let modifierTracker = LinkListModifierTrackingGestureRecognizer(target: nil, action: nil)
        collectionView.addGestureRecognizer(modifierTracker)
        context.coordinator.modifierTracker = modifierTracker

        context.coordinator.collectionView = collectionView
        #if targetEnvironment(macCatalyst)
        context.coordinator.hoverPreview = hoverPreview
        #endif
        context.coordinator.configureDataSource(for: collectionView)
        controller.onLayoutInvalidationNeeded = { [weak collectionView] in
            DispatchQueue.main.async {
                guard let collectionView else { return }
                collectionView.resetMeasuredHeightTracking()
                collectionView.collectionViewLayout.invalidateLayout()
                collectionView.setNeedsLayout()
            }
        }
        context.coordinator.apply(
            visibleItems: visibleItems,
            parentPath: parentPath,
            appearance: appearance,
            allowsEditing: allowsEditing,
            editingItemID: editingItemID,
            selectedRowIDs: selectedRowIDs,
            hasAnyIcon: hasAnyIcon,
            linkMetadataTick: linkMetadataTick,
            linkPresentationRevision: linkPresentationRevision,
            isAccessibilitySize: isAccessibilitySize,
            to: collectionView
        )
        SelfSizingLinkListCollectionView.recordMakeUIView()
        return collectionView
    }

    static func dismantleUIView(_ uiView: SelfSizingLinkListCollectionView, coordinator: Coordinator) {
        #if targetEnvironment(macCatalyst)
        coordinator.hoverBridge?.detach()
        coordinator.hoverBridge = nil
        #endif
        SelfSizingLinkListCollectionView.recordDismantleUIView()
    }

    func updateUIView(_ collectionView: SelfSizingLinkListCollectionView, context: Context) {
        collectionView.allowsMultipleSelection = allowsEditing
        collectionView.dragInteractionEnabled = allowsReordering
        context.coordinator.controller = controller
        #if targetEnvironment(macCatalyst)
        context.coordinator.hoverPreview = hoverPreview
        #endif
        controller.onLayoutInvalidationNeeded = { [weak collectionView] in
            DispatchQueue.main.async {
                guard let collectionView else { return }
                collectionView.resetMeasuredHeightTracking()
                collectionView.collectionViewLayout.invalidateLayout()
                collectionView.setNeedsLayout()
            }
        }
        context.coordinator.apply(
            visibleItems: visibleItems,
            parentPath: parentPath,
            appearance: appearance,
            allowsEditing: allowsEditing,
            editingItemID: editingItemID,
            selectedRowIDs: selectedRowIDs,
            hasAnyIcon: hasAnyIcon,
            linkMetadataTick: linkMetadataTick,
            linkPresentationRevision: linkPresentationRevision,
            isAccessibilitySize: isAccessibilitySize,
            to: collectionView
        )
    }

    func sizeThatFits(
        _ proposal: ProposedViewSize,
        uiView collectionView: SelfSizingLinkListCollectionView,
        context: Context
    ) -> CGSize? {
        collectionView.fittingListSize(
            width: proposal.width, rowCount: visibleItems.count, isAccessibilitySize: isAccessibilitySize
        )
    }

    @MainActor
    final class Coordinator: NSObject, UICollectionViewDelegate, UICollectionViewDragDelegate, UICollectionViewDropDelegate {
        private enum Section: Hashable {
            case main
        }

        var controller: SegmentedLinkListController
        weak var collectionView: SelfSizingLinkListCollectionView?
        weak var modifierTracker: LinkListModifierTrackingGestureRecognizer?
        #if targetEnvironment(macCatalyst)
        weak var hoverPreview: NavigationHoverPreviewController?
        var hoverBridge: CollectionViewHoverBridge?
        #endif
        var visibleItems: [SegmentedLinkListItem] = []
        var selectedRowIDs: Set<UUID> = []
        var appearance: AppearanceSettings = .default
        var allowsEditing: Bool = false
        var hasAnyIcon: Bool = false
        var isAccessibilitySize: Bool = false

        private func entry(for item: SegmentedLinkListItem) -> WorkspaceEntrySummary? {
            controller.store?.linkedNoteSummary(item.target, from: controller.parentPath)
        }

        private var lastParentPath: String = ""
        private var lastLinkMetadataTick: Int = -1
        private var lastLinkPresentationRevision: Int = -1
        private var lastEffectiveEditingID: UUID? = nil
        private var dataSource: UICollectionViewDiffableDataSource<Section, UUID>?

        init(controller: SegmentedLinkListController) {
            self.controller = controller
        }

        func configureDataSource(for collectionView: UICollectionView) {
            #if targetEnvironment(macCatalyst)
            let bridgeID = ObjectIdentifier(self)
            hoverBridge?.detach()
            hoverBridge = CollectionViewHoverBridge(
                collectionView: collectionView,
                resolveTarget: { [weak self] indexPath in
                    guard let self,
                          let store = controller.store,
                          let itemID = dataSource?.itemIdentifier(for: indexPath),
                          controller.editingItemID != itemID,
                          let item = visibleItems.first(where: { $0.id == itemID }) else { return nil }
                    if allowsEditing && (controller.isNoteActivelyEditing || controller.isListFocused || !selectedRowIDs.isEmpty) {
                        return nil
                    }
                    let excluded: Set<NavigationModifiers> = allowsEditing ? [[.shift], [.command]] : []
                    return NavigationHoverTarget.workspaceLink(
                        id: "link-list-\(bridgeID)-\(itemID)",
                        rawTarget: item.target,
                        from: controller.parentPath,
                        store: store,
                        surface: .note,
                        visibility: .always,
                        excludedModifiers: excluded
                    )
                },
                onHoverTargetChange: { [weak self] target, previousID in
                    guard let self else { return }
                    if let target {
                        hoverPreview?.beginHover(target)
                    } else if let previousID {
                        hoverPreview?.endHover(id: previousID)
                    }
                }
            )
            #endif
            let displayRegistration = UICollectionView.CellRegistration<LinkListDisplayCell, UUID> { [weak self] cell, _, itemID in
                guard let self,
                      let item = self.visibleItems.first(where: { $0.id == itemID }) else { return }
                let store = self.controller.store
                let resolved = self.entry(for: item)
                let presentation = store?.linkPresentation(for: item.target, from: self.controller.parentPath)
                let title = LinkListDisplayProjection.displayTitle(for: item, presentation: presentation)
                let row = LinkListDisplayRow.forPresentation(
                    presentation,
                    entry: resolved,
                    title: title,
                    isExternal: WorkspacePath.isExternalURL(item.target),
                    listHasAnyIcon: self.hasAnyIcon,
                    missingIconBehavior: .systemSymbol,
                    accessibilityIdentifier: "link-list-row-\(item.id.uuidString)"
                )
                cell.configure(
                    row: row,
                    appearance: self.appearance,
                    isAccessibilitySize: self.isAccessibilitySize
                )
            }

            let editRegistration = UICollectionView.CellRegistration<UICollectionViewListCell, UUID> { [weak self] cell, _, itemID in
                guard let self,
                      let item = self.visibleItems.first(where: { $0.id == itemID }) else { return }
                cell.accessories = []
                cell.configurationUpdateHandler = nil
                cell.backgroundConfiguration = UIBackgroundConfiguration.clear()
                cell.accessibilityIdentifier = "link-list-row-\(item.id.uuidString)"
                cell.contentConfiguration = UIHostingConfiguration {
                    SegmentedLinkListEditCellView(
                        item: item,
                        controller: self.controller,
                        appearance: self.appearance
                    )
                }
                .margins(.all, 0)
            }

            dataSource = UICollectionViewDiffableDataSource<Section, UUID>(collectionView: collectionView) { [weak self] collectionView, indexPath, itemID in
                if let self, self.allowsEditing, self.controller.editingItemID == itemID {
                    return collectionView.dequeueConfiguredReusableCell(using: editRegistration, for: indexPath, item: itemID)
                }
                return collectionView.dequeueConfiguredReusableCell(using: displayRegistration, for: indexPath, item: itemID)
            }
        }

        func apply(
            visibleItems: [SegmentedLinkListItem],
            parentPath: String,
            appearance: AppearanceSettings,
            allowsEditing: Bool,
            editingItemID: UUID?,
            selectedRowIDs: Set<UUID>,
            hasAnyIcon: Bool,
            linkMetadataTick: Int,
            linkPresentationRevision: Int,
            isAccessibilitySize: Bool,
            to collectionView: SelfSizingLinkListCollectionView
        ) {
            let oldItems = self.visibleItems
            let oldIDs = oldItems.map(\.id)
            let newIDs = visibleItems.map(\.id)
            let effectiveEditingID = allowsEditing ? editingItemID : nil
            let editingChanged = (self.lastEffectiveEditingID != effectiveEditingID)
            let metadataChanged = (self.lastParentPath != parentPath)
                || (self.appearance != appearance)
                || (self.allowsEditing != allowsEditing)
                || (self.hasAnyIcon != hasAnyIcon)
                || (self.lastLinkMetadataTick != linkMetadataTick)
                || (self.lastLinkPresentationRevision != linkPresentationRevision)
                || (self.isAccessibilitySize != isAccessibilitySize)

            let previousEditingID = self.lastEffectiveEditingID

            self.visibleItems = visibleItems
            self.selectedRowIDs = selectedRowIDs
            self.lastParentPath = parentPath
            self.appearance = appearance
            self.allowsEditing = allowsEditing
            self.hasAnyIcon = hasAnyIcon
            self.lastLinkMetadataTick = linkMetadataTick
            self.lastLinkPresentationRevision = linkPresentationRevision
            self.isAccessibilitySize = isAccessibilitySize
            self.lastEffectiveEditingID = effectiveEditingID

            guard let dataSource else { return }

            // Reload only items whose cell registration type changed (display <-> inline edit),
            // and reconfigure surviving non-editing items whose data or metadata changed —
            // even when items were added, removed, or reordered in the same update —
            // so an active UITextField inside UIHostingConfiguration never loses first responder
            // and surviving cells never keep stale rows from a previous list.
            let oldIDSet = Set(oldIDs)
            let newIDSet = Set(newIDs)
            var toReload: [UUID] = []
            if editingChanged {
                if let prev = previousEditingID, oldIDSet.contains(prev), newIDSet.contains(prev) {
                    toReload.append(prev)
                }
                if let curr = effectiveEditingID, oldIDSet.contains(curr), newIDSet.contains(curr), !toReload.contains(curr) {
                    toReload.append(curr)
                }
            }
            let reloadSet = Set(toReload)

            var toReconfigure: [UUID] = []
            let oldByID = Dictionary(uniqueKeysWithValues: oldItems.map { ($0.id, $0) })
            for item in visibleItems where oldIDSet.contains(item.id) && item.id != effectiveEditingID && !reloadSet.contains(item.id) {
                if metadataChanged || oldByID[item.id] != item {
                    toReconfigure.append(item.id)
                }
            }

            collectionView.updateRows(
                dataSource, section: .main, previous: oldIDs, next: newIDs,
                reload: toReload, reconfigure: toReconfigure,
                layoutChanged: metadataChanged || editingChanged
            )
            syncCollectionViewSelection(collectionView)
        }

        private func syncCollectionViewSelection(_ collectionView: UICollectionView) {
            guard let dataSource else { return }
            let currentSelected = Set(collectionView.indexPathsForSelectedItems ?? [])
            var desiredSelected = Set<IndexPath>()
            for id in selectedRowIDs where id != controller.editingItemID {
                if let ip = dataSource.indexPath(for: id) {
                    desiredSelected.insert(ip)
                }
            }
            for ip in currentSelected.subtracting(desiredSelected) {
                collectionView.deselectItem(at: ip, animated: false)
            }
            for ip in desiredSelected.subtracting(currentSelected) {
                collectionView.selectItem(at: ip, animated: false, scrollPosition: [])
            }
        }

        // MARK: - Selection (Browse -> Open Link, Multi-Select -> Row Range, Editing -> Inline Edit)

        func collectionView(_ collectionView: UICollectionView, shouldHighlightItemAt indexPath: IndexPath) -> Bool {
            guard let itemID = dataSource?.itemIdentifier(for: indexPath) else { return false }
            return controller.editingItemID != itemID
        }

        func collectionView(_ collectionView: UICollectionView, shouldSelectItemAt indexPath: IndexPath) -> Bool {
            guard let itemID = dataSource?.itemIdentifier(for: indexPath) else { return false }
            return controller.editingItemID != itemID
        }

        func collectionView(_ collectionView: UICollectionView, shouldDeselectItemAt indexPath: IndexPath) -> Bool {
            guard let itemID = dataSource?.itemIdentifier(for: indexPath) else { return false }
            return controller.editingItemID != itemID
        }

        func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
            guard let itemID = dataSource?.itemIdentifier(for: indexPath),
                  controller.editingItemID != itemID,
                  let item = visibleItems.first(where: { $0.id == itemID }) else { return }
            let rawModifiers = modifierTracker?.lastModifierFlags ?? []
            let navModifiers = NavigationModifiers(uiKeyModifierFlags: rawModifiers)
            if allowsEditing {
                if navModifiers == [.shift] {
                    controller.onExtendRowSelection(itemID)
                    syncCollectionViewSelection(collectionView)
                    return
                }
                if navModifiers == [.command] {
                    controller.onToggleRowSelection(itemID)
                    syncCollectionViewSelection(collectionView)
                    return
                }
                if !selectedRowIDs.isEmpty {
                    controller.onToggleRowSelection(itemID)
                    syncCollectionViewSelection(collectionView)
                    return
                }
            }

            collectionView.deselectItem(at: indexPath, animated: true)
            #if targetEnvironment(macCatalyst)
            hoverBridge?.clearHover()
            hoverPreview?.clear()
            #endif
            if allowsEditing && (controller.isNoteActivelyEditing || controller.isListFocused) {
                let resolved = entry(for: item)
                let title = controller.displayTitle(for: item, resolved: resolved)
                controller.beginInlineEdit(for: item, currentTitle: title, tapPoint: nil)
            } else {
                #if targetEnvironment(macCatalyst)
                let disposition: OpenDisposition? = {
                    guard let store = controller.store else { return nil }
                    let excluded: Set<NavigationModifiers> = allowsEditing ? [[.shift], [.command]] : []
                    let support = WorkspaceNavigator
                        .classifyWorkspaceLink(item.target, from: controller.parentPath, store: store)?
                        .dispositionSupport(for: .note) ?? .allPaneTargets()
                    return WorkspaceNavigationPolicy.resolveCurrentMacClick(
                        support: support,
                        surface: .note,
                        trackedModifiers: navModifiers,
                        excludedModifiers: excluded,
                        hoverPreview: hoverPreview
                    )
                }()
                controller.onOpenLink(item.target, disposition)
                #else
                controller.onOpenLink(item.target, nil)
                #endif
            }
        }

        func collectionView(_ collectionView: UICollectionView, didDeselectItemAt indexPath: IndexPath) {
            guard allowsEditing,
                  let itemID = dataSource?.itemIdentifier(for: indexPath),
                  controller.editingItemID != itemID else { return }
            let modifiers = modifierTracker?.lastModifierFlags ?? []
            if modifiers.contains(.shift) {
                controller.onExtendRowSelection(itemID)
            } else {
                controller.onToggleRowSelection(itemID)
            }
            syncCollectionViewSelection(collectionView)
        }

        // MARK: - Native Swipe Actions

        func leadingSwipeActions(at indexPath: IndexPath) -> UISwipeActionsConfiguration? {
            guard allowsEditing,
                  let itemID = dataSource?.itemIdentifier(for: indexPath),
                  controller.editingItemID != itemID,
                  let item = visibleItems.first(where: { $0.id == itemID }) else { return nil }
            let resolved = entry(for: item)
            let title = controller.displayTitle(for: item, resolved: resolved)
            let editAction = UIContextualAction(style: .normal, title: "Edit") { [weak self] _, _, complete in
                complete(true)
                self?.controller.beginInlineEdit(for: item, currentTitle: title, tapPoint: nil)
            }
            editAction.image = UIImage(systemName: "pencil")
            editAction.backgroundColor = .systemGray
            let config = UISwipeActionsConfiguration(actions: [editAction])
            config.performsFirstActionWithFullSwipe = true
            return config
        }

        func trailingSwipeActions(at indexPath: IndexPath) -> UISwipeActionsConfiguration? {
            guard allowsEditing,
                  !controller.isDeletingNote,
                  let itemID = dataSource?.itemIdentifier(for: indexPath),
                  controller.editingItemID != itemID,
                  let item = visibleItems.first(where: { $0.id == itemID }) else { return nil }
            let resolved = entry(for: item)
            let action: UIContextualAction
            if let resolved, controller.deletionCandidates.contains(resolved.path) {
                let title = controller.displayTitle(for: item, resolved: resolved)
                action = UIContextualAction(style: .destructive, title: "Delete") { [weak self] _, _, complete in
                    complete(false)
                    guard let self, self.allowsEditing, self.visibleItems.contains(item),
                          let target = self.controller.store?.linkedNoteDeletion(for: resolved.path) else { return }
                    self.controller.pendingNoteDeletion = (item, target, title)
                }
            } else if resolved != nil {
                action = UIContextualAction(style: .normal, title: "Unlink") { [weak self] _, _, complete in
                    guard let self, self.allowsEditing, self.visibleItems.contains(item) else {
                        complete(false)
                        return
                    }
                    complete(true)
                    self.controller.onRemoveItems([itemID])
                }
                action.backgroundColor = .systemGray
            } else {
                action = UIContextualAction(style: .destructive, title: "Remove") { [weak self] _, _, complete in
                    complete(false)
                    self?.controller.confirmsRemovalID = itemID
                }
                action.image = UIImage(systemName: "trash")
            }
            let config = UISwipeActionsConfiguration(actions: [action])
            config.performsFirstActionWithFullSwipe = false
            return config
        }

        // MARK: - Native Context Menu

        func collectionView(
            _ collectionView: UICollectionView,
            contextMenuConfigurationForItemsAt indexPaths: [IndexPath],
            point: CGPoint
        ) -> UIContextMenuConfiguration? {
            guard indexPaths.count == 1,
                  let indexPath = indexPaths.first,
                  let itemID = dataSource?.itemIdentifier(for: indexPath),
                  controller.editingItemID != itemID,
                  let index = visibleItems.firstIndex(where: { $0.id == itemID }) else { return nil }
            let item = visibleItems[index]
            let resolved = entry(for: item)
            let title = controller.displayTitle(for: item, resolved: resolved)
            let isExternal = WorkspacePath.isExternalURL(item.target)
            let totalVisible = visibleItems.count

            return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
                guard let self else { return nil }
                var sections: [UIMenuElement] = []

                var openActions: [UIMenuElement] = [
                    UIAction(title: "Open", image: UIImage(systemName: isExternal ? "arrow.up.right" : "doc.text")) { _ in
                        self.controller.onOpenLink(item.target, isExternal ? nil : .currentPane)
                    }
                ]
                #if targetEnvironment(macCatalyst)
                if let url = WorkspacePath.webURL(from: item.target), let openWebLink = self.controller.openWebLink {
                    openActions.append(contentsOf: WorkspaceNavigator.openDispositionContextActions(
                        dispositions: [.split(.right), .split(.down), .newTab, .newWindow, .externalApp],
                        surface: .note,
                        support: .webLink(surface: .note)
                    ) { disposition in
                        openWebLink(url, disposition)
                    })
                } else if let openLinkInSplit = self.controller.openLinkInSplit,
                          let store = self.controller.store,
                          let support = WorkspaceNavigator.dispositionSupport(
                              forLinkTarget: item.target,
                              from: self.controller.parentPath,
                              store: store,
                              surface: .note
                          ),
                          case .navigable(_, let supported) = support,
                          supported.contains(.split(.right)) || supported.contains(.newTab) {
                    let dispositions: [OpenDisposition] = [.split(.right), .split(.down), .newTab, .newWindow].filter { supported.contains($0) }
                    openActions.append(contentsOf: WorkspaceNavigator.openDispositionContextActions(
                        dispositions: dispositions,
                        surface: .note,
                        support: support
                    ) { disposition in
                        openLinkInSplit(item.target, disposition)
                    })
                }
                #endif
                sections.append(UIMenu(options: .displayInline, children: openActions))

                if self.allowsEditing {
                    var editActions: [UIMenuElement] = [
                        UIAction(title: "Select", image: UIImage(systemName: "checkmark.circle")) { _ in
                            self.controller.onSelectRow(item.id)
                        },
                        UIAction(title: "Edit", image: UIImage(systemName: "pencil")) { _ in
                            self.controller.beginInlineEdit(for: item, currentTitle: title, tapPoint: nil)
                        }
                    ]
                    if resolved != nil {
                        editActions.append(UIAction(title: "Edit Link Target", image: UIImage(systemName: "link")) { _ in
                            self.controller.beginInlineEdit(for: item, currentTitle: title, tapPoint: nil, editingTargetPath: true)
                        })
                    }
                    if index > 0 {
                        editActions.append(UIAction(title: "Move Up", image: UIImage(systemName: "arrow.up")) { _ in
                            self.controller.onMoveItem(item.id, -1)
                        })
                    }
                    if index < totalVisible - 1 {
                        editActions.append(UIAction(title: "Move Down", image: UIImage(systemName: "arrow.down")) { _ in
                            self.controller.onMoveItem(item.id, 1)
                        })
                    }
                    if let resolvedPath = resolved?.path,
                       let onArchiveLink = self.controller.onArchiveLink,
                       self.controller.canArchiveLink(resolvedPath) {
                        editActions.append(UIAction(title: "Archive", image: UIImage(systemName: "archivebox")) { _ in
                            onArchiveLink(resolvedPath)
                        })
                    }
                    sections.append(UIMenu(options: .displayInline, children: editActions))

                    let trailingActions: [UIMenuElement] = [
                        UIAction(title: "Remove", image: UIImage(systemName: "trash"), attributes: .destructive) { _ in
                            self.controller.confirmsRemovalID = item.id
                        }
                    ]
                    sections.append(UIMenu(options: .displayInline, children: trailingActions))
                } else if let resolvedPath = resolved?.path,
                          let onArchiveLink = self.controller.onArchiveLink,
                          self.controller.canArchiveLink(resolvedPath) {
                    sections.append(UIMenu(options: .displayInline, children: [
                        UIAction(title: "Archive", image: UIImage(systemName: "archivebox")) { _ in
                            onArchiveLink(resolvedPath)
                        }
                    ]))
                }

                return UIMenu(children: sections)
            }
        }

        // MARK: - Native Drag & Drop Reordering

        func collectionView(
            _ collectionView: UICollectionView,
            itemsForBeginning session: UIDragSession,
            at indexPath: IndexPath
        ) -> [UIDragItem] {
            guard allowsEditing,
                  let itemID = dataSource?.itemIdentifier(for: indexPath),
                  controller.editingItemID != itemID else {
                return []
            }
            let provider = NSItemProvider(object: itemID.uuidString as NSString)
            let dragItem = UIDragItem(itemProvider: provider)
            dragItem.localObject = itemID
            return [dragItem]
        }

        func collectionView(_ collectionView: UICollectionView, canHandle session: UIDropSession) -> Bool {
            guard allowsEditing, session.localDragSession != nil else { return false }
            return session.items.contains { dragItem in
                guard let id = dragItem.localObject as? UUID else { return false }
                return visibleItems.contains { $0.id == id }
            }
        }

        func collectionView(
            _ collectionView: UICollectionView,
            dropSessionDidUpdate session: UIDropSession,
            withDestinationIndexPath destinationIndexPath: IndexPath?
        ) -> UICollectionViewDropProposal {
            guard allowsEditing, session.localDragSession != nil, collectionView.hasActiveDrag else {
                return UICollectionViewDropProposal(operation: .cancel)
            }
            return UICollectionViewDropProposal(operation: .move, intent: .insertAtDestinationIndexPath)
        }

        func collectionView(
            _ collectionView: UICollectionView,
            performDropWith coordinator: UICollectionViewDropCoordinator
        ) {
            guard allowsEditing,
                  coordinator.proposal.operation == .move,
                  let dropItem = coordinator.items.first,
                  let sourceIndexPath = dropItem.sourceIndexPath,
                  let draggedID = dataSource?.itemIdentifier(for: sourceIndexPath),
                  !visibleItems.isEmpty else {
                return
            }
            let rawDest = coordinator.destinationIndexPath?.item ?? (visibleItems.count - 1)
            let clampedDest = min(max(0, rawDest), visibleItems.count - 1)
            let destinationIndexPath = IndexPath(item: clampedDest, section: 0)

            guard sourceIndexPath != destinationIndexPath else {
                coordinator.drop(dropItem.dragItem, toItemAt: destinationIndexPath)
                return
            }

            let targetID = visibleItems[clampedDest].id

            // Apply the reordered snapshot immediately so UIKit animates the drop cleanly into place.
            if let dataSource {
                var ids = dataSource.snapshot().itemIdentifiers
                if let fromIdx = ids.firstIndex(of: draggedID) {
                    ids.remove(at: fromIdx)
                    let insertIdx = min(clampedDest, ids.count)
                    ids.insert(draggedID, at: insertIdx)
                    var updatedSnapshot = NSDiffableDataSourceSnapshot<Section, UUID>()
                    updatedSnapshot.appendSections([.main])
                    updatedSnapshot.appendItems(ids, toSection: .main)
                    dataSource.apply(updatedSnapshot, animatingDifferences: true)
                }
            }
            coordinator.drop(dropItem.dragItem, toItemAt: destinationIndexPath)
            controller.onReorder(draggedID, targetID)
        }
    }
}

// MARK: - Inline-Edit Cell Content View (Used Only for the Single Actively-Edited Row)

private struct SegmentedLinkListEditCellView: View {
    let item: SegmentedLinkListItem
    let controller: SegmentedLinkListController
    let appearance: AppearanceSettings
    private var hasAnyIcon: Bool {
        controller.observedHasAnyIcon
    }

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let store = controller.store
        let _ = store?.pluginHost.linkPresentationInvalidator.revision
        let resolved = store?.linkedNoteSummary(item.target, from: controller.parentPath)
        let presentation = store?.linkPresentation(for: item.target, from: controller.parentPath)
        let statusBadge = resolved?.isArchived == true ? "Archived" : nil
        let isExternal = WorkspacePath.isExternalURL(item.target)

        inlineEditRow(
            icon: presentation?.icon,
            statusBadge: statusBadge,
            isExternal: isExternal
        )
    }

    private func inlineEditRow(
        icon: PluginIcon?,
        statusBadge: String?,
        isExternal: Bool
    ) -> some View {
        let suggestions = controller.matchingNotes(for: controller.editTargetDraft)
        let isEditingTitle = controller.activeField == .editTitle(item.id)
        let isEditingShortDescription = controller.activeField == .editShortDescription(item.id)
        let isEditingTarget = controller.activeField == .editTarget(item.id)
        let canEditShortDescription = controller.editingItemID == item.id && controller.editShortDescriptionTargetPath != nil
        let showsTargetField = !canEditShortDescription || controller.isEditingTargetPath
        let iconPointSize = LinkListDisplayCell.iconPointSize(isAccessibilitySize: dynamicTypeSize.isAccessibilitySize)

        return VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .center, spacing: LinkListDisplayCell.imageToTextPadding) {
                if hasAnyIcon {
                    iconSlot(icon: icon, isExternal: isExternal, pointSize: iconPointSize)
                }

                VStack(alignment: .leading, spacing: 3) {
                    LinkListInlineTextField(
                        text: Binding(
                            get: { controller.editTitleDraft },
                            set: { controller.editTitleDraft = $0 }
                        ),
                        placeholder: "Display title",
                        font: AppearanceTypography.uiFont(
                            for: appearance.bodyFont,
                            textStyle: .body,
                            weight: .medium,
                            fontSize: appearance.fontSize
                        ),
                        textColor: .label,
                        isAutocapitalized: true,
                        returnKeyType: .next,
                        focusToken: isEditingTitle ? controller.focusToken : 0,
                        pendingTapPoint: isEditingTitle ? controller.pendingTapPoint : nil,
                        accessibilityID: "link-list-edit-title",
                        onBeginEditing: {
                            controller.pendingTapPoint = nil
                            controller.handleFieldDidBeginEditing(.editTitle(item.id))
                        },
                        onEndEditing: {
                            controller.handleFieldDidEndEditing(.editTitle(item.id))
                        },
                        onReturn: {
                            controller.handleEditItemMoveDownOrReturn(itemID: item.id)
                        },
                        onMoveUp: {
                            controller.handleEditItemMoveUp(itemID: item.id)
                        },
                        onMoveDown: {
                            controller.handleEditItemMoveDownOrReturn(itemID: item.id)
                        },
                        onShiftMoveUp: {
                            controller.handleEditItemShiftMove(itemID: item.id, delta: -1)
                        },
                        onShiftMoveDown: {
                            controller.handleEditItemShiftMove(itemID: item.id, delta: 1)
                        },
                        onSelectAllRows: {
                            controller.handleEditItemSelectAllRows(itemID: item.id)
                        },
                        onEscape: {
                            controller.handleEditItemEscape()
                        }
                    )

                    if canEditShortDescription {
                        LinkListInlineTextField(
                            text: Binding(
                                get: { controller.editShortDescriptionDraft },
                                set: { controller.editShortDescriptionDraft = $0 }
                            ),
                            placeholder: "Short description",
                            font: AppearanceTypography.uiFont(
                                for: appearance.bodyFont,
                                textStyle: .subheadline,
                                fontSize: appearance.fontSize
                            ),
                            textColor: .secondaryLabel,
                            isAutocapitalized: true,
                            returnKeyType: .done,
                            focusToken: isEditingShortDescription ? controller.focusToken : 0,
                            pendingTapPoint: nil,
                            accessibilityID: "link-list-edit-short-description",
                            onBeginEditing: {
                                controller.handleFieldDidBeginEditing(.editShortDescription(item.id))
                            },
                            onEndEditing: {
                                controller.handleFieldDidEndEditing(.editShortDescription(item.id))
                            },
                            onReturn: {
                                controller.handleEditItemMoveDownOrReturn(itemID: item.id)
                            },
                            onMoveUp: {
                                controller.focusEditTitle(for: item.id)
                            },
                            onMoveDown: {
                                controller.handleEditItemMoveDownOrReturn(itemID: item.id)
                            },
                            onEscape: {
                                controller.handleEditItemEscape()
                            }
                        )
                    }

                    if showsTargetField {
                        HStack(spacing: 5) {
                            Image(systemName: "link")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            LinkListInlineTextField(
                                text: Binding(
                                    get: { controller.editTargetDraft },
                                    set: {
                                        controller.editTargetDraft = $0
                                        controller.onLayoutInvalidationNeeded?()
                                    }
                                ),
                                placeholder: "Note path or URL",
                                font: UIFont.preferredFont(forTextStyle: .caption1),
                                textColor: .secondaryLabel,
                                isAutocapitalized: false,
                                returnKeyType: .done,
                                focusToken: isEditingTarget ? controller.focusToken : 0,
                                pendingTapPoint: nil,
                                accessibilityID: "link-list-edit-target",
                                onBeginEditing: {
                                    controller.handleFieldDidBeginEditing(.editTarget(item.id))
                                },
                                onEndEditing: {
                                    controller.handleFieldDidEndEditing(.editTarget(item.id))
                                },
                                onReturn: {
                                    controller.handleEditItemMoveDownOrReturn(itemID: item.id)
                                },
                                onMoveUp: {
                                    if canEditShortDescription {
                                        controller.focusEditShortDescription(for: item.id)
                                    } else {
                                        controller.focusEditTitle(for: item.id)
                                    }
                                },
                                onMoveDown: {
                                    controller.handleEditItemMoveDownOrReturn(itemID: item.id)
                                },
                                onEscape: {
                                    controller.handleEditItemEscape()
                                }
                            )
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                if let statusBadge, !statusBadge.isEmpty {
                    statusBadgeView(statusBadge)
                }

                if canEditShortDescription {
                    Button {
                        controller.toggleEditTargetPath(for: item.id)
                    } label: {
                        Image(systemName: "link")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(controller.isEditingTargetPath ? .primary : .secondary)
                            .frame(width: 24, height: 24)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(controller.isEditingTargetPath ? "Hide link target" : "Edit link target")
                    .accessibilityIdentifier("link-list-toggle-target-button")
                }

                Button {
                    let target = item.target
                    controller.endAllEditing()
                    controller.onOpenLink(target, nil)
                } label: {
                    Image(systemName: isExternal ? "arrow.up.right" : "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Open link")
            }

            if !suggestions.isEmpty && isEditingTarget && showsTargetField {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(suggestions) { entry in
                            Button {
                                controller.applyTargetSuggestion(entry)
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
                    .padding(.leading, hasAnyIcon ? (iconPointSize + LinkListDisplayCell.imageToTextPadding) : 0)
                }
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, LinkListDisplayCell.verticalRowPadding)
        .id("link-list-row-\(item.id.uuidString)")
    }

    private func statusBadgeView(_ statusBadge: String) -> some View {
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

    @ViewBuilder
    private func iconSlot(icon: PluginIcon?, isExternal: Bool, pointSize: CGFloat) -> some View {
        ZStack {
            if let icon {
                icon.swiftUIIconView(size: pointSize, cornerRadius: 6)
                    .foregroundStyle(.secondary)
            } else {
                Image(systemName: isExternal ? "link" : "doc.text")
                    .font(.system(size: pointSize * 0.56))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: pointSize, height: pointSize)
    }
}

// MARK: - Keyboard-Aware Inline UITextField

private final class LinkListUITextField: UITextField {
    var onMoveUp: (() -> Void)?
    var onMoveDown: (() -> Void)?
    var onShiftMoveUp: (() -> Void)?
    var onShiftMoveDown: (() -> Void)?
    var onSelectAllRows: (() -> Void)?
    var onEscape: (() -> Void)?
    var pendingFocusOnMoveToWindow = false
    var pendingTapPoint: CGPoint?

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil && pendingFocusOnMoveToWindow && isEnabled {
            pendingFocusOnMoveToWindow = false
            DispatchQueue.main.async { [weak self] in
                self?.becomeFirstResponderAndPlaceCaret()
            }
        }
    }

    func becomeFirstResponderAndPlaceCaret() {
        guard becomeFirstResponder() else { return }
        placeCaretIfNeeded()
    }

    func placeCaretIfNeeded() {
        let tapPoint = pendingTapPoint
        pendingTapPoint = nil
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isFirstResponder else { return }
            self.layoutIfNeeded()
            if let tapPoint, let pos = self.closestPosition(to: tapPoint) {
                self.selectedTextRange = self.textRange(from: pos, to: pos)
            } else {
                let end = self.endOfDocument
                self.selectedTextRange = self.textRange(from: end, to: end)
            }
        }
    }

    override var keyCommands: [UIKeyCommand]? {
        var cmds: [UIKeyCommand] = []
        let up = UIKeyCommand(input: UIKeyCommand.inputUpArrow, modifierFlags: [], action: #selector(handleMoveUp))
        up.wantsPriorityOverSystemBehavior = true
        cmds.append(up)
        let down = UIKeyCommand(input: UIKeyCommand.inputDownArrow, modifierFlags: [], action: #selector(handleMoveDown))
        down.wantsPriorityOverSystemBehavior = true
        cmds.append(down)
        if onShiftMoveUp != nil {
            let shiftUp = UIKeyCommand(input: UIKeyCommand.inputUpArrow, modifierFlags: .shift, action: #selector(handleShiftMoveUp))
            shiftUp.wantsPriorityOverSystemBehavior = true
            cmds.append(shiftUp)
        }
        if onShiftMoveDown != nil {
            let shiftDown = UIKeyCommand(input: UIKeyCommand.inputDownArrow, modifierFlags: .shift, action: #selector(handleShiftMoveDown))
            shiftDown.wantsPriorityOverSystemBehavior = true
            cmds.append(shiftDown)
        }
        if onSelectAllRows != nil {
            let selectAllCmd = UIKeyCommand(input: "a", modifierFlags: .command, action: #selector(handleCommandA))
            selectAllCmd.wantsPriorityOverSystemBehavior = true
            cmds.append(selectAllCmd)
        }
        let esc = UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(handleEscape))
        esc.wantsPriorityOverSystemBehavior = true
        cmds.append(esc)
        return cmds + (super.keyCommands ?? [])
    }

    @objc private func handleMoveUp() {
        onMoveUp?()
    }

    @objc private func handleMoveDown() {
        onMoveDown?()
    }

    @objc private func handleShiftMoveUp() {
        onShiftMoveUp?()
    }

    @objc private func handleShiftMoveDown() {
        onShiftMoveDown?()
    }

    @objc private func handleCommandA() {
        let allRange = textRange(from: beginningOfDocument, to: endOfDocument)
        let isEmpty = (text ?? "").isEmpty
        if isEmpty || selectedTextRange == allRange {
            onSelectAllRows?()
        } else {
            selectAll(nil)
        }
    }

    @objc private func handleEscape() {
        onEscape?()
    }
}

private struct LinkListInlineTextField: UIViewRepresentable {
    @Binding var text: String
    let placeholder: String
    let font: UIFont
    let textColor: UIColor
    let isAutocapitalized: Bool
    let returnKeyType: UIReturnKeyType
    let focusToken: Int
    let pendingTapPoint: CGPoint?
    let accessibilityID: String
    let onBeginEditing: () -> Void
    let onEndEditing: () -> Void
    let onReturn: () -> Void
    let onMoveUp: () -> Void
    let onMoveDown: () -> Void
    var onShiftMoveUp: (() -> Void)? = nil
    var onShiftMoveDown: (() -> Void)? = nil
    var onSelectAllRows: (() -> Void)? = nil
    let onEscape: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeUIView(context: Context) -> UITextField {
        let tf = LinkListUITextField()
        tf.delegate = context.coordinator
        tf.placeholder = placeholder
        tf.font = font
        tf.textColor = textColor
        tf.adjustsFontForContentSizeCategory = true
        tf.returnKeyType = returnKeyType
        tf.borderStyle = .none
        tf.backgroundColor = .clear
        tf.accessibilityIdentifier = accessibilityID
        tf.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        if !isAutocapitalized {
            tf.autocapitalizationType = .none
            tf.autocorrectionType = .no
        }
        #if targetEnvironment(macCatalyst)
        tf.autocorrectionType = .no
        tf.autocapitalizationType = .none
        tf.spellCheckingType = .no
        tf.inlinePredictionType = .no
        tf.smartQuotesType = .no
        tf.smartDashesType = .no
        tf.smartInsertDeleteType = .no
        #endif
        tf.addTarget(context.coordinator, action: #selector(Coordinator.textDidChange(_:)), for: .editingChanged)
        tf.onMoveUp = { [weak coord = context.coordinator] in
            coord?.parent.onMoveUp()
        }
        tf.onMoveDown = { [weak coord = context.coordinator] in
            coord?.parent.onMoveDown()
        }
        tf.onShiftMoveUp = onShiftMoveUp != nil ? { [weak coord = context.coordinator] in
            coord?.parent.onShiftMoveUp?()
        } : nil
        tf.onShiftMoveDown = onShiftMoveDown != nil ? { [weak coord = context.coordinator] in
            coord?.parent.onShiftMoveDown?()
        } : nil
        tf.onSelectAllRows = onSelectAllRows != nil ? { [weak coord = context.coordinator] in
            coord?.parent.onSelectAllRows?()
        } : nil
        tf.onEscape = { [weak coord = context.coordinator] in
            coord?.parent.onEscape()
        }
        tf.text = text
        context.coordinator.lastFocusToken = focusToken
        if focusToken > 0 {
            tf.pendingTapPoint = pendingTapPoint
            if tf.window != nil {
                DispatchQueue.main.async {
                    tf.becomeFirstResponderAndPlaceCaret()
                }
            } else {
                tf.pendingFocusOnMoveToWindow = true
            }
        }
        return tf
    }

    func updateUIView(_ uiView: UITextField, context: Context) {
        context.coordinator.parent = self
        if uiView.text != text {
            uiView.text = text
        }
        if uiView.font != font {
            uiView.font = font
        }
        uiView.textColor = textColor
        if let linkTF = uiView as? LinkListUITextField,
           focusToken > 0,
           focusToken != context.coordinator.lastFocusToken {
            context.coordinator.lastFocusToken = focusToken
            linkTF.pendingTapPoint = pendingTapPoint
            if linkTF.window != nil {
                DispatchQueue.main.async {
                    linkTF.becomeFirstResponderAndPlaceCaret()
                }
            } else {
                linkTF.pendingFocusOnMoveToWindow = true
            }
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextField, context: Context) -> CGSize? {
        let width = proposal.width ?? 300
        let measured = uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
        let minHeight = ceil(font.lineHeight)
        return CGSize(width: width, height: max(minHeight, ceil(measured)))
    }

    final class Coordinator: NSObject, UITextFieldDelegate {
        var parent: LinkListInlineTextField
        var lastFocusToken: Int = 0

        init(_ parent: LinkListInlineTextField) {
            self.parent = parent
        }

        @objc func textDidChange(_ sender: UITextField) {
            let value = sender.text ?? ""
            if parent.text != value {
                parent.text = value
            }
        }

        func textFieldDidBeginEditing(_ textField: UITextField) {
            parent.onBeginEditing()
        }

        func textFieldDidEndEditing(_ textField: UITextField) {
            parent.onEndEditing()
        }

        func textFieldShouldReturn(_ textField: UITextField) -> Bool {
            parent.onReturn()
            return false
        }
    }
}
