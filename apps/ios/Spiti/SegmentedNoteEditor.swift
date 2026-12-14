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

    let onTapIcon: () -> Void
    let onShowProperties: () -> Void
    let onHideProperties: () -> Void
    let onPropertyChange: (NotePropertiesView.Change) throws -> Void
    let imageProvider: (String) -> UIImage?

    let onEdit: (_ original: String, _ updated: String) -> Bool
    let onOpenLinkedTarget: (String, Bool) -> Void
    let onOpenPendingSubNote: (MarkdownBlock) -> Void
    let onOpenTag: (String) -> Void
    let onTapImage: (String, String) -> Void
    let onInsertPhoto: () -> Void
    let onDismissKeyboard: () -> Void
    var onRequestEdit: () -> Void = {}
    let onFocusChange: (Bool) -> Void
    let onSelectionChange: (Range<Int>?) -> Void

    @State private var session = SegmentedEditorSession()
    @State private var lastInsertToken: Int = 0
    @State private var lastFocusTitleTrigger: Int = 0
    @State private var pendingDoubleTapProseBlockID: UUID?
    @State private var pendingDoubleTapBottomCanvas = false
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
        let previousMode = session.interactionMode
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
        if previousMode != interactionMode,
           interactionMode == .locked || (previousMode == .editing && interactionMode == .reading) {
            session.flushPendingPersist()
        }
        session.interactionMode = interactionMode
    }

    var body: some View {
        let _ = syncSessionContext()
        GeometryReader { geo in
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        // Document Title (+ inline page icon button)
                        if showsDocumentTitle {
                            HStack(alignment: .center, spacing: 10) {
                                if let pageIconImage {
                                    Button {
                                        if interactionMode.allowsMetadataEditing { onTapIcon() }
                                    } label: {
                                        Image(uiImage: pageIconImage)
                                            .resizable()
                                            .scaledToFit()
                                            .frame(width: 34, height: 34)
                                    }
                                    .buttonStyle(.plain)
                                    .disabled(!interactionMode.allowsMetadataEditing)
                                    .accessibilityLabel("Change page icon")
                                } else if let pageIcon, !pageIcon.isEmpty, !WorkspacePath.isSupportedImagePath(pageIcon) {
                                    Button {
                                        if interactionMode.allowsMetadataEditing { onTapIcon() }
                                    } label: {
                                        Text(pageIcon)
                                            .font(.system(size: 30))
                                    }
                                    .buttonStyle(.plain)
                                    .disabled(!interactionMode.allowsMetadataEditing)
                                    .accessibilityLabel("Change page icon")
                                } else if showsProperties && interactionMode.allowsMetadataEditing {
                                    Button {
                                        onTapIcon()
                                    } label: {
                                        Image(systemName: "face.smiling")
                                            .font(.system(size: 20))
                                            .foregroundStyle(.tertiary)
                                            .frame(width: 34, height: 34)
                                            .overlay(
                                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                                    .strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                                                    .foregroundStyle(.tertiary)
                                            )
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityLabel("Add page icon")
                                }

                                TextField("Title", text: Binding(
                                    get: { session.parsed.title },
                                    set: { session.updateTitle($0) }
                                ), axis: .vertical)
                                    .font(AppearanceTypography.titleSwiftUIFont(for: appearance))
                                    .foregroundStyle(.primary)
                                    .disabled(!allowsDocumentEditing)
                                    .focused($activeField, equals: .title)
                                    .accessibilityIdentifier("segmented-note-title")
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
                                if allowsDocumentEditing {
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
                                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) {
                                                withAnimation(.easeOut(duration: 0.25)) {
                                                    proxy.scrollTo(blockID, anchor: .center)
                                                }
                                            }
                                        } else if session.focusedProseID == blockID {
                                            session.flushPendingPersist()
                                            session.focusedProseID = nil
                                            if activeField == nil && session.focusedItemID == nil {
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
                                    onDismissKeyboard: { session.dismissEditing() },
                                    onBackspaceAtStart: {
                                        session.handleProseBackspaceAtStart(blockIndex: blockIndex)
                                    },
                                    liveMarkers: session.markers(for: blockID),
                                    liveHighlights: session.highlights(for: blockID),
                                    requestedSourceOffset: session.focusedProseID == blockID ? session.proseFocusOffset : nil,
                                    onSourceSelection: { selection in
                                        guard session.focusedProseID == blockID, let span = session.sourceRange(for: blockID) else { return }
                                        onSelectionChange(selection.map { ($0.lowerBound + span.location)..<($0.upperBound + span.location) })
                                    },
                                    autocompleteItems: { trigger in
                                        SegmentedAutocompleteItem.items(for: trigger, store: store, currentPath: path)
                                    }
                                    )
                                    .padding(.horizontal, 16)
                                    .id(blockID)
                                } else {
                                    MarkdownReadView(
                                        markdown: text,
                                        accentColor: accent,
                                        appearance: appearance,
                                        workspaceRevisionTick: store.revisionTick,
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
                                        onDoubleTap: interactionMode == .reading ? {
                                            pendingDoubleTapProseBlockID = blockID
                                            pendingDoubleTapBottomCanvas = false
                                            onRequestEdit()
                                        } : nil
                                    )
                                    .padding(.horizontal, 20)
                                    .id(blockID)
                                }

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
                                    assignedMemberForItem: { session.assignedMemberName(for: $0) },
                                    previewForItem: { session.notePreview(for: $0) },
                                    onToggle: { session.toggleItem(blockIndex: blockIndex, itemID: $0) },
                                    onTitleChange: { session.updateItemTitle(blockIndex: blockIndex, itemID: $0, newTitle: $1) },
                                    onFocusItem: { session.activateChecklistFocus(itemID: $0, proxy: proxy) },
                                    onReturnKey: { session.handleChecklistReturn(blockIndex: blockIndex, itemID: $0) },
                                    onBackspaceWhenEmpty: { session.handleChecklistBackspaceWhenEmpty(blockIndex: blockIndex, itemID: $0, proxy: proxy) },
                                    onMoveFocus: { session.moveChecklistFocus(blockIndex: blockIndex, itemID: $0, delta: $1, proxy: proxy) },
                                    onToolbarHeading: { session.applyHeading($0) },
                                    onToolbarToggleChecklist: { session.toggleChecklistMode() },
                                    onToolbarToggleBullet: { session.breakOutOfChecklistIntoProse(asBullet: true) },
                                    onToolbarCreatePage: { session.createPageFromCurrentContext() },
                                    onToolbarInsertPhoto: onInsertPhoto,
                                    onToolbarDismiss: { session.dismissEditing() },
                                    onSetDueDate: { session.setDueDate(blockIndex: blockIndex, itemID: $0, date: $1) },
                                    onSelectMention: { session.assignMentionedMember($1, blockIndex: blockIndex, itemID: $0) },
                                    onIndent: { session.indentItem(blockIndex: blockIndex, itemID: $0, delta: $1) },
                                    onReorder: { session.reorderItem(blockIndex: blockIndex, draggedID: $0, targetID: $1) },
                                    onDelete: { session.deleteItem(blockIndex: blockIndex, itemID: $0) },
                                    onOpenItemPage: { session.openOrCreateItemPage(blockIndex: blockIndex, itemID: $0) },
                                    onAddNew: { session.appendNewItem(blockIndex: blockIndex) }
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
                    .contentShape(Rectangle())
                    .onTapGesture(count: 2) {
                        guard interactionMode == .reading else { return }
                        pendingDoubleTapProseBlockID = nil
                        pendingDoubleTapBottomCanvas = false
                        onRequestEdit()
                    }
                }
                .scrollDismissesKeyboard(.interactively)
                .background(Color(uiColor: .systemBackground))
                .onChange(of: focusEditorTrigger) { _, _ in
                    guard allowsDocumentEditing else { return }
                    session.commitQuickNoteIfNeeded()
                    session.pruneEmptyChecklistItems(keeping: nil)
                    let targetProseID = pendingDoubleTapProseBlockID
                    let focusBottom = pendingDoubleTapBottomCanvas
                    pendingDoubleTapProseBlockID = nil
                    pendingDoubleTapBottomCanvas = false
                    if let targetProseID,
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
            session.loadFromBody(bodyText)
            lastInsertToken = pendingInsertToken
            lastFocusTitleTrigger = focusTitleTrigger
            if autoFocus && allowsDocumentEditing && session.parsed.blocks.isEmpty {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                    activeField = .title
                }
            }
        }
        .onChange(of: interactionMode) { oldMode, newMode in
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
                ToolbarItemGroup(placement: .keyboard) {
                    if state.allowsDocumentEditing {
                        editingToolbarControls(state: state)
                        Spacer()
                        Button("Done") {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            session.dismissEditing()
                        }
                        .fontWeight(.semibold)
                    } else if state.allowsChecklistEditing {
                        Spacer()
                        Button("Done") {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            session.dismissEditing()
                        }
                        .fontWeight(.semibold)
                    }
                }
                #endif
            }
    }

    @ViewBuilder
    private func editingToolbarControls(state: SegmentedToolbarState) -> some View {
        Menu {
            Button {
                session.applyHeading(.h1)
            } label: {
                Label("Heading 1", systemImage: state.heading == .h1 && !state.isInChecklist ? "checkmark" : "")
            }
            Button {
                session.applyHeading(.h2)
            } label: {
                Label("Heading 2", systemImage: state.heading == .h2 && !state.isInChecklist ? "checkmark" : "")
            }
            Button {
                session.applyHeading(.h3)
            } label: {
                Label("Heading 3", systemImage: state.heading == .h3 && !state.isInChecklist ? "checkmark" : "")
            }
            Divider()
            Button {
                session.applyHeading(.body)
            } label: {
                Label("Body", systemImage: state.heading == .body && !state.isInChecklist ? "checkmark" : "")
            }
        } label: {
            Text("Aa")
        }
        .accessibilityLabel("Text Style")

        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            if session.focusedProseID != nil {
                session.proseAction = .toggleBold
            }
        } label: {
            Image(systemName: "bold")
        }
        .accessibilityLabel("Bold")
        .disabled(!state.canFormatProse)

        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            session.toggleChecklistMode()
        } label: {
            Image(systemName: state.isInChecklist ? "checklist.checked" : "checklist")
        }
        .accessibilityLabel(state.isInChecklist ? "Turn off checklist" : "Turn on checklist")

        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            if session.isInChecklist {
                session.breakOutOfChecklistIntoProse(asBullet: true)
            } else if session.focusedProseID != nil {
                session.proseAction = .toggleBullet
            }
        } label: {
            Image(systemName: "list.bullet")
        }
        .accessibilityLabel("Bullet List")

        Button {
            session.createPageFromCurrentContext()
        } label: {
            Image(systemName: "doc.badge.plus")
        }
        .accessibilityLabel("Create Page from Selection")

        Button {
            onInsertPhoto()
        } label: {
            Image(systemName: "photo")
        }
        .accessibilityLabel("Insert Photo")
    }
}
