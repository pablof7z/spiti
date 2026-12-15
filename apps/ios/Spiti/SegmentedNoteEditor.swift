import SwiftUI
import UIKit

enum EditorInteractionMode: Equatable {
    case locked
    case reading
    case editing

    var allowsDocumentEditing: Bool { self == .editing }
    var allowsChecklistEditing: Bool { self != .locked }
    var allowsMetadataEditing: Bool { self == .editing }
}

final class EditorFlushHandle {
    var flush: (() -> Void)?
    var dismissEditing: (() -> Void)?
}

struct SegmentedNoteEditor: View {
    let store: WorkspaceStore
    let path: String
    let bodyText: String
    let interactionMode: EditorInteractionMode
    let autoFocus: Bool
    let focusTitleTrigger: Int
    let focusEditorTrigger: Int
    let liveMarkers: [LiveCollaboratorMarker]
    let liveHighlights: [AuthoredRange]
    let pendingInsertToken: Int
    let pendingInsertText: String?
    var flushHandle: EditorFlushHandle? = nil

    let showsProperties: Bool
    let canShowProperties: Bool
    let propertiesSource: String
    let workspacePropertyKeys: [String]
    var autoHiddenPropertyKeys: [String] = WorkspaceStore.defaultAutoHidePropertyKeys
    var appearance: AppearanceSettings = .default
    let roster: HouseholdRoster?
    let isContact: Bool
    let pageIcon: String?
    var pageIconImage: UIImage? = nil
    var showsDocumentTitle: Bool = true
    var isArchived: Bool = false
    var alwaysMountProseEditors: Bool = true
    var pinnedProseBlockIndex: Int? = nil

    let onTapIcon: () -> Void
    let onShowProperties: () -> Void
    let onHideProperties: () -> Void
    let onPropertyChange: (NotePropertiesView.Change) throws -> Void
    let imageProvider: (String) -> UIImage?

    let onEdit: (_ original: String, _ updated: String) -> Bool
    let onOpenLinkedTarget: (String, Bool) -> Void
    let onOpenCreatedPage: (String) -> Void
    let onOpenPendingSubNote: (MarkdownBlock) -> Void
    let onOpenTag: (String) -> Void
    var onArchiveLink: ((String) -> Void)? = nil
    let onTapImage: (String, String) -> Void
    let onInsertPhoto: () -> Void
    let onDismissKeyboard: () -> Void
    var onRequestEdit: () -> Void = {}
    let onFocusChange: (Bool) -> Void
    let onSelectionChange: (Range<Int>?) -> Void

    private final class InitialLoadTracker {
        var loadedPath: String?
    }

    @State private var revealedSwipeRow: UUID?
    @State private var session = SegmentedEditorSession()
    @State private var initialLoadTracker = InitialLoadTracker()
    @State private var lastInsertToken: Int = 0
    @State private var lastFocusTitleTrigger: Int = 0
    @State private var pendingDoubleTapProseBlockID: UUID?
    @State private var pendingDoubleTapBottomCanvas = false
    @State private var pendingTapTitle = false
    @State private var isTableFocused = false
    @State private var isLinkListFocused = false
    @FocusState private var activeField: ActiveField?

    enum ActiveField: Hashable {
        case title
        case checklistItem(UUID)
        case quickNote(UUID)
    }

    private var allowsDocumentEditing: Bool {
        interactionMode.allowsDocumentEditing
    }

    private var accent: Color {
        Color.accentColor
    }

    private func syncSessionContext() {
        let isInitialLoad = (initialLoadTracker.loadedPath == nil)
        let isPathSwitch = (!isInitialLoad && initialLoadTracker.loadedPath != path)
        if isInitialLoad || isPathSwitch {
            initialLoadTracker.loadedPath = path
            session.interactionMode = interactionMode
            if isInitialLoad || session.persistedBody != bodyText {
                session.loadFromBody(bodyText)
            }
        }
        session.store = store
        session.path = path
        session.showsProperties = showsProperties
        session.liveMarkers = liveMarkers
        session.liveHighlights = liveHighlights
        session.onEdit = onEdit
        session.onHideProperties = onHideProperties
        session.onOpenLinkedTarget = onOpenLinkedTarget
        session.onOpenPendingSubNote = onOpenPendingSubNote
        session.onDismissKeyboard = onDismissKeyboard
        session.onRequestActiveField = { field in
            activeField = field
        }
        flushHandle?.flush = { [weak session] in
            session?.flushPendingPersist()
        }
        flushHandle?.dismissEditing = { [weak session] in
            session?.flushPendingPersist()
            session?.dismissEditing()
            activeField = nil
            isTableFocused = false
            isLinkListFocused = false
            onFocusChange(false)
        }
    }

    var body: some View {
        let _ = syncSessionContext()
        GeometryReader { geo in
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        Color.clear
                            .frame(height: 0)
                            .id("segmented-editor-top")
                        // Document Title (+ inline page icon button)
                        if showsDocumentTitle {
                            HStack(alignment: .center, spacing: 10) {
                                let iconText = pageIcon.flatMap {
                                    $0.isEmpty || WorkspacePath.isSupportedImagePath($0) ? nil : $0
                                }
                                if pageIconImage != nil || iconText != nil || (showsProperties && interactionMode.allowsMetadataEditing) {
                                    PageIconButton(
                                        text: iconText,
                                        image: pageIconImage,
                                        allowsEditing: interactionMode.allowsMetadataEditing,
                                        action: onTapIcon
                                    )
                                }

                                if allowsDocumentEditing {
                                    #if targetEnvironment(macCatalyst)
                                    MacPlainTitleTextView(
                                        text: Binding(
                                            get: { session.parsed.title },
                                            set: { session.updateTitle($0) }
                                        ),
                                        placeholder: "Title",
                                        font: AppearanceTypography.headingUIFont(for: appearance, level: 1),
                                        isFocused: Binding(
                                            get: { activeField == .title },
                                            set: { focused in
                                                if focused {
                                                    activeField = .title
                                                } else if activeField == .title {
                                                    activeField = nil
                                                }
                                            }
                                        )
                                    )
                                    .accessibilityIdentifier("segmented-note-title")
                                    #else
                                    TextField("Title", text: Binding(
                                        get: { session.parsed.title },
                                        set: { session.updateTitle($0) }
                                    ), axis: .vertical)
                                        .font(AppearanceTypography.titleSwiftUIFont(for: appearance))
                                        .foregroundStyle(.primary)
                                        .focused($activeField, equals: .title)
                                        .accessibilityIdentifier("segmented-note-title")
                                    #endif
                                } else {
                                    let readTitle = WorkspaceArchiveDisplay.titled(session.parsed.title, isArchived: isArchived)
                                    Text(readTitle.isEmpty ? "Title" : readTitle)
                                        .font(AppearanceTypography.titleSwiftUIFont(for: appearance))
                                        .foregroundStyle(readTitle.isEmpty ? .tertiary : .primary)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .contentShape(Rectangle())
                                        .onTapGesture {
                                            guard interactionMode == .reading else { return }
                                            pendingTapTitle = true
                                            onRequestEdit()
                                        }
                                        .accessibilityIdentifier("segmented-note-title")
                                }
                            }
                            .padding(.horizontal, 20)
                            .padding(.top, 8)
                        }

                        // Frontmatter / Properties as its own native segmented block
                        if canShowProperties {
                            if showsProperties {
                                InlinePropertiesPanel(
                                    source: propertiesSource,
                                    roster: roster,
                                    isContact: isContact,
                                    isReadOnly: !interactionMode.allowsMetadataEditing,
                                    allowsArchiving: path.caseInsensitiveCompare(WorkspacePath.rootReadme) != .orderedSame,
                                    workspacePropertyKeys: workspacePropertyKeys,
                                    onChange: onPropertyChange,
                                    onHide: onHideProperties
                                )
                                .padding(.horizontal, 20)
                                .padding(.bottom, 4)
                            } else {
                                InlinePropertiesSummaryBar(
                                    source: propertiesSource,
                                    roster: roster,
                                    autoHiddenKeys: autoHiddenPropertyKeys,
                                    isReadOnly: !interactionMode.allowsMetadataEditing,
                                    onTap: onShowProperties
                                )
                                .padding(.horizontal, 20)
                            }
                        }

                        // Alternating Rich Prose, Native Checklist, and Image Blocks
                        ForEach(Array(session.parsed.blocks.enumerated()), id: \.element.id) { blockIndex, block in
                            switch block {
                            case .prose(let blockID, let text):
                                if allowsDocumentEditing && (alwaysMountProseEditors || session.focusedProseID == blockID || pinnedProseBlockIndex == blockIndex) {
                                    SegmentedProseTextView(
                                    markdown: Binding(
                                        get: {
                                            if let currentBlock = session.parsed.blocks.first(where: { $0.id == blockID }),
                                               case .prose(_, let current) = currentBlock {
                                                return current
                                            }
                                            return text
                                        },
                                        set: { newValue in
                                            session.updateProse(blockID: blockID, text: newValue)
                                        }
                                    ),
                                    actionTrigger: Binding(
                                        get: { session.focusedProseID == blockID ? session.proseAction : .none },
                                        set: { newAction in
                                            if session.focusedProseID == blockID { session.proseAction = newAction }
                                        }
                                    ),
                                    isEditable: allowsDocumentEditing,
                                    accentUIColor: UIColor(accent),
                                    appearance: appearance,
                                    requestFocusToken: session.proseFocusTokens[blockID] ?? 0,
                                    workspaceRevisionTick: store.revisionTick,
                                    resolveLinkedEntry: { target in
                                        store.index.checklistLinkedNote(target, from: path)
                                    },
                                    onFocusChanged: { focused in
                                        if focused {
                                            session.commitQuickNoteIfNeeded()
                                            session.pruneEmptyChecklistItems(keeping: nil)
                                            if showsProperties {
                                                withAnimation(.easeOut(duration: 0.2)) {
                                                    onHideProperties()
                                                }
                                            }
                                            session.focusedProseID = blockID
                                            session.focusedItemID = nil
                                            onFocusChange(true)
                                        } else if session.focusedProseID == blockID {
                                            session.resegmentAfterProseBlur(blockID: blockID)
                                            session.focusedProseID = nil
                                            if activeField == nil && session.focusedItemID == nil && !isTableFocused && !isLinkListFocused {
                                                onFocusChange(false)
                                            }
                                        }
                                    },
                                    onActiveStateChanged: { state in
                                        if session.focusedProseID == blockID {
                                            session.updateProseActiveState(state)
                                        }
                                    },
                                    onOpenLink: { target in
                                        onOpenLinkedTarget(target, WorkspacePath.isExternalURL(target))
                                    },
                                    onOpenTag: onOpenTag,
                                    onPromoteLine: { title in
                                        session.createCompanionPage(title: title, initialNote: nil, dueISODate: nil)
                                    },
                                    onOpenCreatedPage: { target in
                                        session.flushPendingPersist()
                                        onOpenCreatedPage(target)
                                    },
                                    onSpawnChecklist: { before, itemTitle, after in
                                        session.spawnChecklistFromProse(
                                            blockIndex: blockIndex,
                                            before: before,
                                            initialTitle: itemTitle,
                                            after: after
                                        )
                                    },
                                    onInsertPhoto: onInsertPhoto,
                                    onPasteImage: { image in
                                        session.pasteImage(image, afterBlockIndex: blockIndex)
                                    },
                                    onBackspaceAtStart: {
                                        session.handleProseBackspaceAtStart(blockID: blockID)
                                    },
                                    onArrowUpAtStart: {
                                        session.moveFocusAcrossBlocks(fromProseID: blockID, delta: -1)
                                    },
                                    onArrowDownAtEnd: {
                                        session.moveFocusAcrossBlocks(fromProseID: blockID, delta: 1)
                                    },
                                    liveMarkers: session.markers(for: blockID),
                                    liveHighlights: session.highlights(for: blockID),
                                    requestedSourceOffset: session.focusedProseID == blockID ? session.proseFocusOffset : nil,
                                    roster: store.roster,
                                    onSourceSelection: { selection in
                                        guard session.focusedProseID == blockID, let span = session.sourceRange(for: blockID) else { return }
                                        onSelectionChange(selection.map { ($0.lowerBound + span.location)..<($0.upperBound + span.location) })
                                    },
                                    autocompleteItems: { trigger in
                                        SegmentedAutocompleteItem.items(for: trigger, store: store, currentPath: path)
                                    }
                                    )
                                    .padding(.horizontal, 20)
                                    .id(blockID)
                                } else {
                                    MarkdownReadView(
                                        markdown: text,
                                        accentColor: accent,
                                        appearance: appearance,
                                        roster: store.roster,
                                        workspaceRevisionTick: store.linkMetadataTick,
                                        liveMarkers: session.markers(for: blockID),
                                        liveHighlights: session.highlights(for: blockID),
                                        resolveLinkedEntry: { target in
                                            store.index.checklistLinkedNote(target, from: path)
                                        },
                                        resolveEntryIconImage: { entry in
                                            store.noteIconImage(forPath: entry.path, frontmatterIcon: entry.icon)
                                        },
                                        onOpenLink: { target in
                                            onOpenLinkedTarget(target, WorkspacePath.isExternalURL(target))
                                        },
                                        onOpenTag: onOpenTag,
                                        revealedSwipeRow: $revealedSwipeRow,
                                        onRemoveBullet: interactionMode.allowsChecklistEditing ? { lines in
                                            session.removeBullet(blockID: blockID, source: text, lines: lines)
                                        } : nil,
                                        onArchiveLink: interactionMode.allowsChecklistEditing ? onArchiveLink : nil,
                                        canArchiveLink: { store.canArchive(path: $0) },
                                        onSingleTap: allowsDocumentEditing ? {
                                            revealedSwipeRow = nil
                                            session.flushPendingPersist()
                                            session.commitQuickNoteIfNeeded()
                                            session.pruneEmptyChecklistItems(keeping: nil)
                                            activeField = nil
                                            isTableFocused = false
                                            session.focusProseBlock(blockID)
                                            onFocusChange(true)
                                        } : nil,
                                        onDoubleTap: interactionMode == .reading ? {
                                            pendingDoubleTapProseBlockID = blockID
                                            pendingDoubleTapBottomCanvas = false
                                            onRequestEdit()
                                        } : nil
                                    )
                                    .padding(.horizontal, 20)
                                    .id(blockID)
                                }

                            case .linkList(let blockID, let items):
                                SegmentedLinkListSection(
                                    items: items,
                                    store: store,
                                    parentPath: path,
                                    appearance: appearance,
                                    allowsEditing: allowsDocumentEditing,
                                    revealedSwipeRow: $revealedSwipeRow,
                                    onOpenLink: { target in
                                        onOpenLinkedTarget(target, WorkspacePath.isExternalURL(target))
                                    },
                                    onAddItem: { newItem in
                                        session.addLinkListItem(blockID: blockID, item: newItem)
                                    },
                                    onCreateNoteForTitle: { title in
                                        session.createCompanionPage(title: title, initialNote: nil, dueISODate: nil)
                                    },
                                    onUpdateItem: { updatedItem in
                                        session.updateLinkListItem(blockID: blockID, item: updatedItem)
                                    },
                                    onRemoveItem: { itemID in
                                        session.removeLinkListItem(blockID: blockID, itemID: itemID)
                                    },
                                    onReorder: { draggedID, targetID in
                                        session.reorderLinkListItem(blockID: blockID, draggedID: draggedID, targetID: targetID)
                                    },
                                    onMoveItem: { itemID, delta in
                                        session.moveLinkListItem(blockID: blockID, itemID: itemID, delta: delta)
                                    },
                                    onEditRawMarkdown: {
                                        session.convertBlockToRawProse(blockID: blockID)
                                        onFocusChange(true)
                                    },
                                    onFocusChange: { focused in
                                        isLinkListFocused = focused
                                        if focused {
                                            session.flushPendingPersist()
                                            session.focusedProseID = nil
                                            session.focusedItemID = nil
                                            activeField = nil
                                            onFocusChange(true)
                                        } else if activeField == nil && session.focusedItemID == nil && session.focusedProseID == nil && !isTableFocused {
                                            session.flushPendingPersist()
                                            onFocusChange(false)
                                        }
                                    },
                                    onRequestScrollTo: { targetID in
                                        withAnimation(.easeOut(duration: 0.25)) {
                                            proxy.scrollTo(targetID, anchor: UnitPoint(x: 0.5, y: 0.35))
                                        }
                                    },
                                    blockID: blockID
                                )
                                .id(blockID)

                            case .table(let blockID, let table):
                                SegmentedTableSection(
                                    table: table,
                                    appearance: appearance,
                                    accentColor: accent,
                                    roster: store.roster,
                                    workspaceRevisionTick: store.linkMetadataTick,
                                    allowsEditing: allowsDocumentEditing,
                                    resolveLinkedEntry: { target in
                                        store.index.checklistLinkedNote(target, from: path)
                                    },
                                    onOpenLink: { target in
                                        onOpenLinkedTarget(target, WorkspacePath.isExternalURL(target))
                                    },
                                    onOpenTag: onOpenTag,
                                    onUpdate: { updatedTable, debounced in
                                        session.updateTable(blockID: blockID, table: updatedTable, debounced: debounced)
                                    },
                                    onEditRawMarkdown: {
                                        session.convertBlockToRawProse(blockID: blockID)
                                        onFocusChange(true)
                                    },
                                    onDelete: {
                                        session.deleteTable(blockID: blockID)
                                    },
                                    onFocusChange: { focused in
                                        isTableFocused = focused
                                        if focused {
                                            session.flushPendingPersist()
                                            session.focusedProseID = nil
                                            session.focusedItemID = nil
                                            onFocusChange(true)
                                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) {
                                                withAnimation(.easeOut(duration: 0.25)) {
                                                    proxy.scrollTo(blockID, anchor: UnitPoint(x: 0.5, y: 0.35))
                                                }
                                            }
                                        } else if activeField == nil && session.focusedItemID == nil && session.focusedProseID == nil {
                                            session.flushPendingPersist()
                                            onFocusChange(false)
                                        }
                                    }
                                )
                                .id(blockID)

                            case .cards(let blockID, let rawCode, _):
                                SegmentedCardsSection(
                                    rawCode: rawCode,
                                    store: store,
                                    parentPath: path,
                                    appearance: appearance,
                                    accentColor: accent,
                                    allowsEditing: allowsDocumentEditing,
                                    onOpenLink: { target in
                                        onOpenLinkedTarget(target, WorkspacePath.isExternalURL(target))
                                    },
                                    onUpdateRawCode: { updatedRaw in
                                        session.updateCardsBlock(blockID: blockID, rawCode: updatedRaw)
                                    },
                                    onEditRawMarkdown: {
                                        session.convertBlockToRawProse(blockID: blockID)
                                        onFocusChange(true)
                                    }
                                )
                                .id(blockID)

                            case .checklist(let blockID, let items):
                                SegmentedChecklistSection(
                                    items: items,
                                    store: store,
                                    parentPath: path,
                                    accent: accent,
                                    appearance: appearance,
                                    allowsChecklistEditing: interactionMode.allowsChecklistEditing,
                                    allowsDocumentEditing: allowsDocumentEditing,
                                    focusedItemID: session.focusedItemID,
                                    itemFocusTokens: session.itemFocusTokens,
                                    activeField: $activeField,
                                    quickNoteDraft: Binding(
                                        get: { session.quickNoteDraft },
                                        set: { session.quickNoteDraft = $0 }
                                    ),
                                    revealedSwipeRow: $revealedSwipeRow,
                                    duePickerItemID: Binding(
                                        get: { session.duePickerItemID },
                                        set: { session.duePickerItemID = $0 }
                                    ),
                                    duePickerDate: Binding(
                                        get: { session.duePickerDate },
                                        set: { session.duePickerDate = $0 }
                                    ),
                                    displayTitleForItem: { session.displayTitle(for: $0) },
                                    dueDateForItem: { session.dueDate(for: $0) },
                                    assignedReferenceForItem: { session.assignedMemberReference(for: $0) },
                                    previewForItem: { session.notePreview(for: $0) },
                                    onToggle: { session.toggleItem(blockIndex: blockIndex, itemID: $0) },
                                    onTitleChange: { session.updateItemTitle(blockIndex: blockIndex, itemID: $0, newTitle: $1) },
                                    onFocusItem: { session.activateChecklistFocus(itemID: $0, proxy: proxy) },
                                    onReturnKey: { session.handleChecklistReturn(blockIndex: blockIndex, itemID: $0) },
                                    onBackspaceWhenEmpty: { session.handleChecklistBackspaceWhenEmpty(blockIndex: blockIndex, itemID: $0, proxy: proxy) },
                                    onMoveFocus: { session.moveChecklistFocus(blockIndex: blockIndex, itemID: $0, delta: $1, proxy: proxy) },
                                    toolbarActions: SegmentedEditorToolbarActions.forSession(session, onInsertPhoto: onInsertPhoto),
                                    onSetDueDate: { session.setDueDate(blockIndex: blockIndex, itemID: $0, date: $1) },
                                    onSelectMention: { session.assignMentionedMember($1, blockIndex: blockIndex, itemID: $0) },
                                    onSetAssignee: { session.setAssignee($1, blockIndex: blockIndex, itemID: $0) },
                                    onIndent: { session.indentItem(blockIndex: blockIndex, itemID: $0, delta: $1) },
                                    onReorder: { session.reorderItem(blockIndex: blockIndex, draggedID: $0, targetID: $1) },
                                    onDelete: { session.deleteItem(blockIndex: blockIndex, itemID: $0) },
                                    onOpenItemPage: { session.openOrCreateItemPage(blockIndex: blockIndex, itemID: $0) }
                                )
                                .id(blockID)

                            case .image(_, let alt, let target):
                                if let uiImage = imageProvider(target) {
                                    Button {
                                        onTapImage(target, alt)
                                    } label: {
                                        Image(uiImage: uiImage)
                                            .resizable()
                                            .scaledToFit()
                                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                            .frame(maxHeight: 360)
                                    }
                                    .buttonStyle(.plain)
                                    .padding(.horizontal, 20)
                                    .padding(.vertical, 4)
                                } else {
                                    HStack(spacing: 10) {
                                        Image(systemName: "photo")
                                            .foregroundStyle(.secondary)
                                        Text(alt.isEmpty ? "Image unavailable" : alt)
                                            .font(.subheadline)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(2)
                                        Spacer(minLength: 0)
                                    }
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 12)
                                    .background(
                                        Color(uiColor: .secondarySystemGroupedBackground),
                                        in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    )
                                    .padding(.horizontal, 20)
                                    .padding(.vertical, 4)
                                    .accessibilityElement(children: .combine)
                                    .accessibilityLabel(alt.isEmpty ? "Image unavailable" : alt)
                                }
                            }
                        }

                        // Full-screen tappable empty canvas below content so tapping anywhere opens/focuses editor
                        Spacer(minLength: 0)
                            .frame(maxWidth: .infinity, minHeight: max(360, geo.size.height * 0.65))
                            .contentShape(Rectangle())
                            .accessibilityIdentifier("note-body-canvas")
                            .onTapGesture {
                                session.handleBottomCanvasTap()
                            }
                            .simultaneousGesture(
                                TapGesture(count: 2).onEnded {
                                    guard interactionMode == .reading else { return }
                                    pendingDoubleTapProseBlockID = nil
                                    pendingDoubleTapBottomCanvas = true
                                    onRequestEdit()
                                }
                            )
                    }
                    .frame(maxWidth: 760, minHeight: geo.size.height, alignment: .topLeading)
                    .frame(maxWidth: .infinity, alignment: .center)
                }
                .scrollDismissesKeyboard(.interactively)
                .background(Color(uiColor: .systemBackground))
                .onChange(of: path) { oldPath, newPath in
                    guard oldPath != newPath else { return }
                    let promotedFromDraft = oldPath.hasSuffix("__draft__.md") && session.persistedBody == bodyText
                    if !promotedFromDraft {
                        revealedSwipeRow = nil
                        pendingDoubleTapProseBlockID = nil
                        pendingDoubleTapBottomCanvas = false
                        pendingTapTitle = false
                        session.dismissEditing()
                        activeField = nil
                        proxy.scrollTo("segmented-editor-top", anchor: .top)
                    }
                    if session.persistedBody != bodyText {
                        session.loadFromBody(bodyText)
                    }
                }
                .onChange(of: focusEditorTrigger) { _, _ in
                    guard allowsDocumentEditing else { return }
                    session.commitQuickNoteIfNeeded()
                    session.pruneEmptyChecklistItems(keeping: nil)
                    let targetProseID = pendingDoubleTapProseBlockID
                    let focusBottom = pendingDoubleTapBottomCanvas
                    let focusTitle = pendingTapTitle
                    pendingDoubleTapProseBlockID = nil
                    pendingDoubleTapBottomCanvas = false
                    pendingTapTitle = false
                    if focusTitle {
                        DispatchQueue.main.async {
                            activeField = .title
                        }
                    } else if let targetProseID,
                       session.parsed.blocks.contains(where: { if case .prose(let id, _) = $0 { return id == targetProseID }; return false }) {
                        session.focusProseBlock(targetProseID)
                    } else if focusBottom {
                        session.handleBottomCanvasTap()
                    } else if let firstProse = session.parsed.blocks.first(where: { if case .prose = $0 { return true }; return false }) {
                        session.focusProseBlock(firstProse.id)
                    } else {
                        session.handleBottomCanvasTap()
                    }
                }
                .onChange(of: activeField) { _, newField in
                    revealedSwipeRow = nil
                    switch newField {
                    case .checklistItem(let itemID), .quickNote(let itemID):
                        if showsProperties {
                            withAnimation(.easeOut(duration: 0.2)) {
                                onHideProperties()
                            }
                        }
                        if session.focusedItemID != itemID {
                            session.activateChecklistFocus(itemID: itemID, proxy: proxy)
                        }
                        onFocusChange(true)
                    case .title:
                        session.commitQuickNoteIfNeeded()
                        session.pruneEmptyChecklistItems(keeping: nil)
                        session.focusedItemID = nil
                        session.focusedProseID = nil
                        if canShowProperties && !showsProperties {
                            withAnimation(.easeOut(duration: 0.2)) {
                                onShowProperties()
                            }
                        }
                        onFocusChange(true)
                    case nil:
                        session.flushPendingPersist()
                        if session.focusedProseID == nil {
                            session.commitQuickNoteIfNeeded()
                            session.pruneEmptyChecklistItems(keeping: nil)
                            onFocusChange(false)
                        }
                    }
                }
            }
        }
        .modifier(SegmentedEditorToolbarModifier(session: session, onInsertPhoto: onInsertPhoto))
        .onAppear {
            syncSessionContext()
            session.interactionMode = interactionMode
            if session.persistedBody != bodyText {
                session.loadFromBody(bodyText)
            }
            lastInsertToken = pendingInsertToken
            lastFocusTitleTrigger = focusTitleTrigger
            if autoFocus && allowsDocumentEditing {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                    guard allowsDocumentEditing else { return }
                    if session.parsed.blocks.isEmpty {
                        activeField = .title
                    } else if let firstProse = session.parsed.blocks.first(where: { if case .prose = $0 { return true }; return false }) {
                        session.focusProseBlock(firstProse.id)
                    } else {
                        session.handleBottomCanvasTap()
                    }
                }
            }
        }
        .onChange(of: interactionMode) { oldMode, newMode in
            if newMode == .locked || (oldMode == .editing && newMode == .reading) {
                session.flushPendingPersist()
            }
            session.interactionMode = newMode
            if newMode == .locked || (oldMode == .editing && newMode == .reading) {
                session.dismissEditing()
            }
        }
        .onDisappear {
            session.flushPendingPersist()
            session.commitQuickNoteIfNeeded()
            session.pruneEmptyChecklistItems(keeping: nil)
        }
        .alert("Quick note changed elsewhere", isPresented: Binding(
            get: { session.showsQuickNoteConflict },
            set: { session.showsQuickNoteConflict = $0 }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Your text is still in the quick-note field. Copy it before leaving this note.")
        }
        .onChange(of: bodyText) { _, newValue in
            if session.persistedBody != newValue {
                session.loadFromBody(newValue)
            }
        }
        .onChange(of: focusTitleTrigger) { _, newVal in
            guard newVal != lastFocusTitleTrigger, allowsDocumentEditing else { return }
            lastFocusTitleTrigger = newVal
            activeField = .title
        }
        .onChange(of: pendingInsertToken) { _, newVal in
            guard newVal != lastInsertToken, let inserted = pendingInsertText, !inserted.isEmpty else { return }
            lastInsertToken = newVal
            session.insertExternalSnippet(inserted)
        }
    }
}

// MARK: - Isolated Native System Editing Toolbar

/// Observes only `session.toolbarState` so typing in prose blocks does not
/// re-evaluate the toolbar or trigger Mac Catalyst `NSToolbar` / `NSMenu` rebuilds.
private struct SegmentedEditorToolbarModifier: ViewModifier {
    let session: SegmentedEditorSession
    let onInsertPhoto: () -> Void

    func body(content: Content) -> some View {
        let state = session.toolbarState
        content
            #if targetEnvironment(macCatalyst)
            .toolbarRole(.editor)
            #endif
            .toolbar {
                #if targetEnvironment(macCatalyst)
                if state.allowsDocumentEditing {
                    ToolbarItemGroup(placement: .secondaryAction) {
                        editingToolbarControls(state: state)
                    }
                }
                #else
                if state.allowsDocumentEditing {
                    ToolbarItem(placement: .keyboard) {
                        ScrollView(.horizontal) {
                            HStack(spacing: 0) {
                                editingToolbarControls(state: state)
                            }
                        }
                        .scrollIndicators(.hidden)
                        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
                        .frame(height: 44)
                        .buttonStyle(.plain)
                    }
                }
                #endif
            }
    }

    @ViewBuilder
    private func editingToolbarControls(state: SegmentedToolbarState) -> some View {
        let actions = SegmentedEditorToolbarActions.forSession(session, onInsertPhoto: onInsertPhoto)

        Menu {
            ForEach(SegmentedEditorToolbarSpec.headingLevels) { option in
                Button {
                    actions.onHeading(option.level)
                } label: {
                    Label(
                        option.title,
                        systemImage: SegmentedEditorToolbarSpec.isHeadingActive(option.level, in: state) ? "checkmark" : ""
                    )
                }
            }
            Divider()
            Button {
                actions.onHeading(SegmentedEditorToolbarSpec.bodyOption.level)
            } label: {
                Label(
                    SegmentedEditorToolbarSpec.bodyOption.title,
                    systemImage: SegmentedEditorToolbarSpec.isHeadingActive(SegmentedEditorToolbarSpec.bodyOption.level, in: state) ? "checkmark" : ""
                )
            }
        } label: {
            toolbarLabel(Text(SegmentedEditorToolbarSpec.textStyleTitle))
        }
        .accessibilityLabel(SegmentedEditorToolbarSpec.textStyleAccessibilityLabel)

        Button {
            actions.onToggleBold()
        } label: {
            toolbarLabel(Image(systemName: SegmentedEditorToolbarSpec.boldSymbol))
        }
        .accessibilityLabel(SegmentedEditorToolbarSpec.boldAccessibilityLabel)
        .disabled(!state.canFormatProse)

        Button {
            actions.onToggleChecklist()
        } label: {
            toolbarLabel(Image(systemName: SegmentedEditorToolbarSpec.checklistSymbol(for: state)))
        }
        .accessibilityLabel(SegmentedEditorToolbarSpec.checklistAccessibilityLabel(for: state))

        Button {
            actions.onToggleBullet()
        } label: {
            toolbarLabel(Image(systemName: SegmentedEditorToolbarSpec.bulletSymbol))
        }
        .accessibilityLabel(SegmentedEditorToolbarSpec.bulletAccessibilityLabel)

        Button {
            actions.onCreatePage()
        } label: {
            toolbarLabel(Image(systemName: SegmentedEditorToolbarSpec.createPageSymbol))
        }
        .accessibilityLabel(SegmentedEditorToolbarSpec.createPageAccessibilityLabel)

        Button {
            actions.onInsertPhoto()
        } label: {
            toolbarLabel(Image(systemName: SegmentedEditorToolbarSpec.insertPhotoSymbol))
        }
        .accessibilityLabel(SegmentedEditorToolbarSpec.insertPhotoAccessibilityLabel)
    }

    private func toolbarLabel(_ label: some View) -> some View {
        #if targetEnvironment(macCatalyst)
        label
        #else
        label
            .frame(minWidth: 60, minHeight: 44)
            .contentShape(Rectangle())
        #endif
    }
}

#if targetEnvironment(macCatalyst)
/// Native multi-line title input on Mac Catalyst with all system text substitutions disabled.
private struct MacPlainTitleTextView: UIViewRepresentable {
    @Binding var text: String
    let placeholder: String
    let font: UIFont
    @Binding var isFocused: Bool

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeUIView(context: Context) -> UITextView {
        let tv = UITextView()
        tv.delegate = context.coordinator
        tv.isScrollEnabled = false
        tv.backgroundColor = .clear
        tv.textContainerInset = .zero
        tv.textContainer.lineFragmentPadding = 0
        tv.font = font
        tv.textColor = .label
        tv.adjustsFontForContentSizeCategory = true
        tv.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        tv.autocorrectionType = .no
        tv.autocapitalizationType = .none
        tv.spellCheckingType = .no
        tv.inlinePredictionType = .no
        tv.smartQuotesType = .no
        tv.smartDashesType = .no
        tv.smartInsertDeleteType = .no
        tv.accessibilityIdentifier = "segmented-note-title"
        tv.text = text

        let placeholderLabel = UILabel()
        placeholderLabel.text = placeholder
        placeholderLabel.font = font
        placeholderLabel.textColor = .tertiaryLabel
        placeholderLabel.translatesAutoresizingMaskIntoConstraints = false
        placeholderLabel.isHidden = !text.isEmpty
        tv.addSubview(placeholderLabel)
        NSLayoutConstraint.activate([
            placeholderLabel.leadingAnchor.constraint(equalTo: tv.leadingAnchor),
            placeholderLabel.topAnchor.constraint(equalTo: tv.topAnchor)
        ])
        context.coordinator.placeholderLabel = placeholderLabel
        return tv
    }

    func updateUIView(_ uiView: UITextView, context: Context) {
        context.coordinator.parent = self
        if uiView.font != font {
            uiView.font = font
            context.coordinator.placeholderLabel?.font = font
        }
        if !context.coordinator.isSyncing && uiView.text != text {
            uiView.text = text
        }
        context.coordinator.placeholderLabel?.isHidden = !(uiView.text ?? "").isEmpty
        if isFocused && !uiView.isFirstResponder {
            DispatchQueue.main.async {
                if self.isFocused && !uiView.isFirstResponder {
                    uiView.becomeFirstResponder()
                }
            }
        } else if !isFocused && uiView.isFirstResponder {
            DispatchQueue.main.async {
                if !self.isFocused && uiView.isFirstResponder {
                    uiView.resignFirstResponder()
                }
            }
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context: Context) -> CGSize? {
        let rawWidth = proposal.width ?? 680
        let width = rawWidth.isFinite ? max(1, rawWidth) : 680
        if abs(uiView.textContainer.size.width - width) > 0.25
            || uiView.textContainer.size.height != .greatestFiniteMagnitude {
            uiView.textContainer.size = CGSize(width: width, height: .greatestFiniteMagnitude)
        }
        uiView.layoutManager.ensureLayout(for: uiView.textContainer)
        let used = uiView.layoutManager.usedRect(for: uiView.textContainer)
        let minHeight = ceil(font.lineHeight)
        return CGSize(width: width, height: max(minHeight, ceil(used.height)))
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: MacPlainTitleTextView
        weak var placeholderLabel: UILabel?
        var isSyncing = false

        init(_ parent: MacPlainTitleTextView) {
            self.parent = parent
        }

        func textViewDidBeginEditing(_ textView: UITextView) {
            if !parent.isFocused {
                parent.isFocused = true
            }
        }

        func textViewDidEndEditing(_ textView: UITextView) {
            if parent.isFocused {
                parent.isFocused = false
            }
        }

        func textViewDidChange(_ textView: UITextView) {
            let value = textView.text ?? ""
            placeholderLabel?.isHidden = !value.isEmpty
            isSyncing = true
            parent.text = value
            isSyncing = false
        }
    }
}
#endif
