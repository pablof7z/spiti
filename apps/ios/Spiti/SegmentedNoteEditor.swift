import SwiftUI
import UIKit

enum EditorInteractionMode: Equatable {
    case locked
    case reading
    case editing

    var allowsTextEditing: Bool { self == .editing }
    var allowsChecklistToggle: Bool { self != .locked }
    var allowsReordering: Bool { self == .editing }
    var allowsWidgetEditing: Bool { self == .editing }
    var allowsMetadataEditing: Bool { self != .locked }
}

struct SegmentedNoteEditor: View {
    let store: WorkspaceStore
    let path: String
    let bodyText: String
    let interactionMode: EditorInteractionMode
    let autoFocus: Bool
    let focusTitleTrigger: Int
    let focusEditorTrigger: Int
    let pendingSelectionRange: NSRange?
    let liveMarkers: [LiveCollaboratorMarker]
    let liveHighlights: [AuthoredRange]
    var focusLastItemTrigger: Int = 0
    let pendingInsertToken: Int
    let pendingInsertText: String?

    let showsProperties: Bool
    let canShowProperties: Bool
    let propertiesSource: String
    let workspacePropertyKeys: [String]
    let roster: HouseholdRoster?
    let isContact: Bool
    let pageIcon: String?

    let onTapIcon: () -> Void
    let onShowProperties: () -> Void
    let onHideProperties: () -> Void
    let onPropertyChange: (NotePropertiesView.Change) throws -> Void
    let imageProvider: (String) -> UIImage?
    let widgetContentProvider: (EmbeddedWidgetBlock, Bool) -> EmbeddedWidgetContent

    let onEdit: (_ original: String, _ updated: String) -> Bool
    let onOpenLinkedTarget: (String, Bool) -> Void
    let onOpenPendingSubNote: (MarkdownBlock) -> Void
    let onOpenTag: (String) -> Void
    let onOpenWidgetEntry: (String) -> Void
    let onToggleWidgetTodo: (EmbeddedWidgetTodoRow) -> Void
    let onConfigureWidget: (EmbeddedWidgetBlock) -> Void
    let onEditWidgetSource: (EmbeddedWidgetBlock, String) -> Void
    let onTapImage: (String, String) -> Void
    let onInsertPhoto: () -> Void
    let onDismissKeyboard: () -> Void
    let onFocusChange: (Bool) -> Void
    let onSelectionChange: (Range<Int>?) -> Void

    @State private var parsed = SegmentedDocument(title: "", hasLeadingTitle: true, blocks: [])
    @State private var persistedBody = ""
    @State private var persistedDocument = SegmentedDocument(title: "", hasLeadingTitle: false, blocks: [])
    @State private var focusedItemID: UUID?
    @State private var focusedProseID: UUID?
    @State private var proseAction: SegmentedProseAction = .none
    @State private var proseActiveState = SegmentedProseActiveState()
    @State private var proseFocusOffset: Int?
    @State private var proseFocusTokens: [UUID: Int] = [:]
    @State private var itemFocusTokens: [UUID: Int] = [:]
    @State private var quickNoteDraft: String = ""
    @State private var quickNoteBaseline: QuickNoteBaseline?
    private struct QuickNoteBaseline {
        let itemID: UUID
        let childPath: String?
        let text: String
    }
    @State private var quickNoteConflicts: [UUID: String] = [:]
    @State private var showsQuickNoteConflict = false
    @State private var duePickerItemID: UUID?
    @State private var duePickerDate: Date = Date()
    @State private var lastInsertToken: Int = 0
    @State private var lastFocusTitleTrigger: Int = 0
    @State private var lastFocusLastItemTrigger: Int = 0
    @FocusState private var activeField: ActiveField?

    enum ActiveField: Hashable {
        case title
        case checklistItem(UUID)
        case quickNote(UUID)
    }

    private var isEditable: Bool {
        interactionMode.allowsTextEditing
    }

    private var accent: Color {
        Color.accentColor
    }

    private var isInChecklist: Bool {
        focusedItemID != nil
    }

    private var isEditingAnything: Bool {
        activeField != nil || focusedProseID != nil || focusedItemID != nil
    }

    private var hasPinnedWidget: Bool {
        parsed.blocks.contains { block in
            if case .widget(_, let w, _) = block { return w.kind == .pinned }
            return false
        }
    }

    var body: some View {
        GeometryReader { geo in
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                    // Document Title (+ inline page icon button)
                    HStack(alignment: .center, spacing: 10) {
                        if let pageIcon, !pageIcon.isEmpty {
                            Button {
                                if isEditable { onTapIcon() }
                            } label: {
                                Text(pageIcon)
                                    .font(.system(size: 30))
                            }
                            .buttonStyle(.plain)
                            .disabled(!isEditable)
                            .accessibilityLabel("Change page icon")
                        } else if showsProperties && isEditable {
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
                            get: { parsed.title },
                            set: updateTitle
                        ), axis: .vertical)
                            .font(.system(.largeTitle, design: .default, weight: .bold))
                            .foregroundStyle(.primary)
                            .disabled(!isEditable)
                            .focused($activeField, equals: .title)
                            .accessibilityIdentifier("segmented-note-title")
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 8)

                    // Frontmatter / Properties as its own native segmented block
                    if canShowProperties {
                        if showsProperties {
                            InlinePropertiesPanel(
                                source: propertiesSource,
                                roster: roster,
                                isContact: isContact,
                                isReadOnly: !isEditable,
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
                                isReadOnly: !isEditable,
                                onTap: onShowProperties
                            )
                            .padding(.horizontal, 20)
                        }
                    }

                    // Alternating Rich Prose, Native Checklist, Widget, and Image Blocks
                    ForEach(Array(parsed.blocks.enumerated()), id: \.element.id) { blockIndex, block in
                        switch block {
                        case .prose(let blockID, let text):
                            SegmentedProseTextView(
                                markdown: Binding(
                                    get: {
                                        if let currentBlock = parsed.blocks.first(where: { $0.id == blockID }),
                                           case .prose(_, let current) = currentBlock {
                                            return current
                                        }
                                        return text
                                    },
                                    set: { newValue in
                                        guard let index = parsed.blocks.firstIndex(where: { $0.id == blockID }) else { return }
                                        parsed.blocks[index] = .prose(id: blockID, text: newValue)
                                        persist()
                                    }
                                ),
                                actionTrigger: Binding(
                                    get: { focusedProseID == blockID ? proseAction : .none },
                                    set: { newAction in
                                        if focusedProseID == blockID { proseAction = newAction }
                                    }
                                ),
                                isEditable: isEditable,
                                accentUIColor: UIColor(accent),
                                requestFocusToken: proseFocusTokens[blockID] ?? 0,
                                workspaceRevisionTick: store.revisionTick,
                                resolveLinkedEntry: { target in
                                    store.index.checklistLinkedNote(target, from: path)
                                },
                                onFocusChanged: { focused in
                                    if focused {
                                        commitQuickNoteIfNeeded()
                                        if showsProperties {
                                            withAnimation(.easeOut(duration: 0.2)) {
                                                onHideProperties()
                                            }
                                        }
                                        focusedProseID = blockID
                                        focusedItemID = nil
                                        onFocusChange(true)
                                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) {
                                            withAnimation(.easeOut(duration: 0.25)) {
                                                proxy.scrollTo(blockID, anchor: .center)
                                            }
                                        }
                                    } else if focusedProseID == blockID {
                                        focusedProseID = nil
                                        if activeField == nil && focusedItemID == nil {
                                            onFocusChange(false)
                                        }
                                    }
                                },
                                onActiveStateChanged: { state in
                                    if focusedProseID == blockID {
                                        proseActiveState = state
                                    }
                                },
                                onOpenLink: { target in
                                    onOpenLinkedTarget(target, WorkspacePath.isExternalURL(target))
                                },
                                onOpenTag: onOpenTag,
                                onPromoteLine: { title in
                                    createCompanionPage(title: title, initialNote: nil, dueISODate: nil)
                                },
                                onSpawnChecklist: { before, itemTitle, after in
                                    spawnChecklistFromProse(
                                        blockIndex: blockIndex,
                                        before: before,
                                        initialTitle: itemTitle,
                                        after: after
                                    )
                                },
                                onInsertPhoto: onInsertPhoto,
                                onPasteImage: { image in
                                    pasteImage(image, afterBlockIndex: blockIndex)
                                },
                                onDismissKeyboard: dismissEditing,
                                onBackspaceAtStart: {
                                    handleProseBackspaceAtStart(blockIndex: blockIndex)
                                },
                                liveMarkers: markers(for: blockID),
                                liveHighlights: highlights(for: blockID),
                                requestedSourceOffset: focusedProseID == blockID ? proseFocusOffset : nil,
                                onSourceSelection: { selection in
                                    guard focusedProseID == blockID, let span = sourceRange(for: blockID) else { return }
                                    onSelectionChange(selection.map { ($0.lowerBound + span.location)..<($0.upperBound + span.location) })
                                }
                            )
                            .padding(.horizontal, 16)
                            .id(blockID)

                        case .checklist(let blockID, let items):
                            SegmentedChecklistSection(
                                items: items,
                                store: store,
                                parentPath: path,
                                accent: accent,
                                isEditable: isEditable,
                                allowsToggle: interactionMode.allowsChecklistToggle,
                                focusedItemID: focusedItemID,
                                itemFocusTokens: itemFocusTokens,
                                activeField: $activeField,
                                quickNoteDraft: $quickNoteDraft,
                                duePickerItemID: $duePickerItemID,
                                duePickerDate: $duePickerDate,
                                displayTitleForItem: { item in
                                    displayTitle(for: item)
                                },
                                dueDateForItem: { item in
                                    dueDate(for: item)
                                },
                                previewForItem: { item in
                                    notePreview(for: item)
                                },
                                onToggle: { itemID in
                                    toggleItem(blockIndex: blockIndex, itemID: itemID)
                                },
                                onTitleChange: { itemID, newTitle in
                                    updateItemTitle(blockIndex: blockIndex, itemID: itemID, newTitle: newTitle)
                                },
                                onFocusItem: { itemID in
                                    activateChecklistFocus(itemID: itemID, proxy: proxy)
                                },
                                onReturnKey: { itemID in
                                    handleChecklistReturn(blockIndex: blockIndex, itemID: itemID)
                                },
                                onBackspaceWhenEmpty: { itemID in
                                    handleChecklistBackspaceWhenEmpty(blockIndex: blockIndex, itemID: itemID, proxy: proxy)
                                },
                                onToolbarHeading: { applyHeading($0) },
                                onToolbarToggleChecklist: { toggleChecklistMode() },
                                onToolbarToggleBullet: { breakOutOfChecklistIntoProse(asBullet: true) },
                                onToolbarCreatePage: { createPageFromCurrentContext() },
                                onToolbarInsertPhoto: onInsertPhoto,
                                onToolbarDismiss: dismissEditing,
                                onSetDueDate: { itemID, date in
                                    setDueDate(blockIndex: blockIndex, itemID: itemID, date: date)
                                },
                                onIndent: { itemID, delta in
                                    indentItem(blockIndex: blockIndex, itemID: itemID, delta: delta)
                                },
                                onReorder: { draggedID, targetID in
                                    reorderItem(blockIndex: blockIndex, draggedID: draggedID, targetID: targetID)
                                },
                                onDelete: { itemID in
                                    deleteItem(blockIndex: blockIndex, itemID: itemID)
                                },
                                onOpenItemPage: { itemID in
                                    openOrCreateItemPage(blockIndex: blockIndex, itemID: itemID)
                                },
                                onAddNew: {
                                    appendNewItem(blockIndex: blockIndex)
                                }
                            )
                            .id(blockID)

                        case .widget(_, let widgetBlock, let rawFence):
                            EmbeddedWidgetCardView(
                                block: widgetBlock,
                                content: widgetContentProvider(widgetBlock, hasPinnedWidget),
                                onSelectEntry: onOpenWidgetEntry,
                                onToggleTodo: isEditable ? onToggleWidgetTodo : nil,
                                onConfigure: isEditable ? { onConfigureWidget(widgetBlock) } : nil,
                                onEditSource: isEditable ? { onEditWidgetSource(widgetBlock, rawFence) } : nil
                            )
                            .padding(.horizontal, 16)
                            .padding(.vertical, 4)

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
                        .onTapGesture {
                            if isEditable {
                                handleBottomCanvasTap()
                            }
                        }
                }
                .frame(maxWidth: 760, minHeight: geo.size.height, alignment: .topLeading)
                .frame(maxWidth: .infinity, alignment: .center)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(Color(uiColor: .systemBackground))
            .onChange(of: focusLastItemTrigger) { _, newVal in
                guard newVal != lastFocusLastItemTrigger, isEditable else { return }
                lastFocusLastItemTrigger = newVal
                if persistedBody != bodyText {
                    loadFromBody(bodyText)
                }
                focusPendingSelection(proxy: proxy)
            }
            .onChange(of: focusEditorTrigger) { _, _ in
                guard isEditable else { return }
                if let firstProse = parsed.blocks.first(where: { if case .prose = $0 { return true }; return false }) {
                    focusProseBlock(firstProse.id)
                } else {
                    handleBottomCanvasTap()
                }
            }
            // Guarantees focusing ANY existing checklist item (tap, Tab, Return) opens the Reminders focus card!
            .onChange(of: activeField) { _, newField in
                switch newField {
                case .checklistItem(let itemID), .quickNote(let itemID):
                    if showsProperties {
                        withAnimation(.easeOut(duration: 0.2)) {
                            onHideProperties()
                        }
                    }
                    if focusedItemID != itemID {
                        activateChecklistFocus(itemID: itemID, proxy: proxy)
                    }
                    onFocusChange(true)
                case .title:
                    commitQuickNoteIfNeeded()
                    focusedItemID = nil
                    focusedProseID = nil
                    if canShowProperties && !showsProperties {
                        withAnimation(.easeOut(duration: 0.2)) {
                            onShowProperties()
                        }
                    }
                    onFocusChange(true)
                case nil:
                    if focusedProseID == nil {
                        commitQuickNoteIfNeeded()
                        onFocusChange(false)
                    }
                }
            }
        }
        }
        .toolbar {
            #if targetEnvironment(macCatalyst)
            if isEditable {
                ToolbarItemGroup(placement: .principal) {
                    editingToolbarControls
                }
            }
            #else
            ToolbarItemGroup(placement: .keyboard) {
                if isEditable {
                    editingToolbarControls
                    Spacer()
                    Button("Done") {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        dismissEditing()
                    }
                    .fontWeight(.semibold)
                }
            }
            #endif
        }
        .onAppear {
            loadFromBody(bodyText)
            lastInsertToken = pendingInsertToken
            lastFocusTitleTrigger = focusTitleTrigger
            lastFocusLastItemTrigger = focusLastItemTrigger
            if autoFocus && isEditable {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                    activeField = .title
                }
            }
        }
        .onDisappear {
            commitQuickNoteIfNeeded()
        }
        .alert("Quick note changed elsewhere", isPresented: $showsQuickNoteConflict) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Your text is still in the quick-note field. Copy it before leaving this note.")
        }
        .onChange(of: bodyText) { _, newValue in
            if persistedBody != newValue {
                loadFromBody(newValue)
            }
        }
        .onChange(of: focusTitleTrigger) { _, newVal in
            guard newVal != lastFocusTitleTrigger, isEditable else { return }
            lastFocusTitleTrigger = newVal
            activeField = .title
        }
        .onChange(of: pendingInsertToken) { _, newVal in
            guard newVal != lastInsertToken, let inserted = pendingInsertText, !inserted.isEmpty else { return }
            lastInsertToken = newVal
            insertExternalSnippet(inserted)
        }
    }

    // MARK: - Native System Editing Toolbar (Monochrome, Zero Custom Chrome)

    @ViewBuilder
    private var editingToolbarControls: some View {
        Menu {
            Button {
                applyHeading(.h1)
            } label: {
                Label("Heading 1", systemImage: proseActiveState.heading == .h1 && !isInChecklist ? "checkmark" : "")
            }
            Button {
                applyHeading(.h2)
            } label: {
                Label("Heading 2", systemImage: proseActiveState.heading == .h2 && !isInChecklist ? "checkmark" : "")
            }
            Button {
                applyHeading(.h3)
            } label: {
                Label("Heading 3", systemImage: proseActiveState.heading == .h3 && !isInChecklist ? "checkmark" : "")
            }
            Divider()
            Button {
                applyHeading(.body)
            } label: {
                Label("Body", systemImage: proseActiveState.heading == .body && !isInChecklist ? "checkmark" : "")
            }
        } label: {
            Text("Aa")
        }
        .accessibilityLabel("Text Style")

        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            toggleChecklistMode()
        } label: {
            Image(systemName: isInChecklist ? "checklist.checked" : "checklist")
        }
        .accessibilityLabel(isInChecklist ? "Turn off checklist" : "Turn on checklist")

        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            if isInChecklist {
                breakOutOfChecklistIntoProse(asBullet: true)
            } else if focusedProseID != nil {
                proseAction = .toggleBullet
            }
        } label: {
            Image(systemName: "list.bullet")
        }
        .accessibilityLabel("Bullet List")

        Button {
            createPageFromCurrentContext()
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

    // MARK: - Loading & Persistence

    private func loadFromBody(_ text: String) {
        parsed = SegmentedDocumentCodec.parse(text, preservingIDsFrom: parsed.blocks)
        persistedBody = text
        persistedDocument = parsed
    }

    private func persist(allowReading: Bool = false) {
        guard isEditable || (allowReading && interactionMode.allowsChecklistToggle) else { return }
        let updated = SegmentedDocumentCodec.applyingChanges(from: persistedDocument, to: parsed, in: persistedBody)
        guard updated != persistedBody else { return }
        guard onEdit(persistedBody, updated) else { return }
        persistedBody = updated
        persistedDocument = SegmentedDocumentCodec.parse(updated, preservingIDsFrom: parsed.blocks)
    }

    private func updateTitle(_ value: String) {
        guard isEditable else { return }
        let lines = value.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
        parsed.title = lines.first.map(String.init) ?? ""
        parsed.hasLeadingTitle = true
        if lines.count > 1 {
            jumpFromTitleIntoBody(carrying: String(lines[1]))
        } else {
            persist()
        }
    }

    private func insertExternalSnippet(_ snippet: String) {
        let trimmed = snippet.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let appended = SegmentedDocumentCodec.parse(trimmed).blocks
        parsed.blocks.append(contentsOf: appended)
        persist()
    }

    private func pasteImage(_ image: UIImage, afterBlockIndex blockIndex: Int) {
        guard isEditable,
              let markdown = store.savePhoto(image, forNotePath: path) else { return }
        let imageBlocks = SegmentedDocumentCodec.parse(markdown).blocks
        guard !imageBlocks.isEmpty else { return }
        let insertIdx = min(blockIndex + 1, parsed.blocks.count)
        withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
            parsed.blocks.insert(contentsOf: imageBlocks, at: insertIdx)
        }
        persist()
    }

    private func dismissEditing() {
        commitQuickNoteIfNeeded()
        withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
            focusedItemID = nil
            focusedProseID = nil
            activeField = nil
            duePickerItemID = nil
        }
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        onDismissKeyboard()
    }

    // MARK: - Frontmatter-Only Metadata & Single-Source-of-Truth Title Sync

    private func resolvedChildPath(for item: SegmentedChecklistItem) -> String? {
        guard let target = item.linkTarget, !target.isEmpty else { return nil }
        return WorkspacePath.resolveLink(target, from: path)
    }

    private func displayTitle(for item: SegmentedChecklistItem) -> String {
        if let target = item.linkTarget,
           let linked = store.index.checklistLinkedNote(target, from: path) {
            return linked.title
        }
        return item.title
    }

    private func dueDate(for item: SegmentedChecklistItem) -> Date? {
        guard let childPath = resolvedChildPath(for: item), store.exists(childPath) else { return nil }
        return NoteDocument(store.text(for: childPath)).dueDate
    }

    private func notePreview(for item: SegmentedChecklistItem) -> String? {
        guard let target = item.linkTarget else { return nil }
        let linked = store.index.checklistLinkedNote(target, from: path)
        return WorkspaceIndex.checklistPreview(for: linked, itemTitle: displayTitle(for: item))
    }

    private func createCompanionPage(title: String, initialNote: String?, dueISODate: String?) -> String? {
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanTitle.isEmpty else { return nil }

        let companionDir = WorkspacePath.companionDirectory(for: path)
        let slug = WorkspacePath.slugify(cleanTitle)
        let childPath = store.availablePath(inDirectory: companionDir, slug: slug)

        var source = "# \(cleanTitle)\n"
        if let note = initialNote?.trimmingCharacters(in: .whitespacesAndNewlines), !note.isEmpty {
            source += "\n\(note)\n"
        }
        if let dueISODate {
            if let withDue = try? NoteDocument(source).settingDueDate(dueISODate) {
                source = withDue
            }
        }

        store.edit(childPath, text: source)
        return WorkspacePath.relativeLink(from: path, to: childPath)
    }

    private func sourceChecklistBlock(for itemID: UUID) -> MarkdownBlock? {
        let projection = SegmentedDocumentCodec.parse(persistedBody, preservingIDsFrom: persistedDocument.blocks)
        for (index, block) in projection.blocks.enumerated() {
            guard case .checklist(_, let items) = block,
                  let row = items.firstIndex(where: { $0.id == itemID }) else { continue }
            let range = projection.blockRanges[index]
            let lines = (persistedBody as NSString).substring(with: range).components(separatedBy: "\n")
            let offset = range.location + lines.prefix(row).reduce(0) { $0 + $1.utf16.count + 1 }
            return MarkdownBlocks.parse(persistedBody).first { $0.rawRange.location == offset && $0.isChecklist }
        }
        return nil
    }

    private func ensureLinkedChildPath(blockIndex: Int, itemID: UUID, initialNote: String? = nil, dueISODate: String? = nil) -> String? {
        guard blockIndex < parsed.blocks.count,
              case .checklist(_, let items) = parsed.blocks[blockIndex],
              let item = items.first(where: { $0.id == itemID }) else { return nil }

        if let existing = resolvedChildPath(for: item), store.exists(existing) { return existing }
        guard initialNote != nil || dueISODate != nil,
              let block = sourceChecklistBlock(for: itemID), block.linkTarget == nil else { return nil }
        let parent = NoteDocument(store.text(for: path))
        guard !parent.isLocked, parent.body.utf16.elementsEqual(persistedBody.utf16) else { return nil }
        let draft = PendingSubNote(parentPath: path, block: block)
        guard !draft.title.isEmpty else { return nil }
        let childPath = store.proposedSubNotePath(for: draft)
        var source = draft.initialBody
        if let initialNote {
            source += "\n\(initialNote)\n"
        }
        if let dueISODate, let updated = try? NoteDocument(source).settingDueDate(dueISODate) {
            source = updated
        }
        store.promotePendingSubNote(parentPath: path, block: block, targetPath: childPath, initialText: source)
        if store.didFailSave(childPath) {
            onOpenLinkedTarget(WorkspacePath.relativeLink(from: path, to: childPath), false)
            return nil
        }
        loadFromBody(NoteDocument(store.text(for: path)).body)
        return childPath
    }

    private func commitQuickNoteIfNeeded() {
        guard let itemID = focusedItemID,
              let blockIdx = blockIndex(containing: itemID),
              case .checklist(_, let items) = parsed.blocks[blockIdx],
              let item = items.first(where: { $0.id == itemID }) else { return }

        guard let baseline = quickNoteBaseline, baseline.itemID == itemID else { return }
        let trimmedNote = quickNoteDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmedNote != baseline.text else { return }
        let childPath = resolvedChildPath(for: item)
        guard baseline.childPath == childPath else {
            quickNoteConflicts[itemID] = trimmedNote
            showsQuickNoteConflict = true
            return
        }

        if let childPath, store.exists(childPath) {
            switch SegmentedDocumentCodec.leadNoteEdit(
                in: store.text(for: childPath), baseline: baseline.text, draft: trimmedNote, titleFallback: displayTitle(for: item)
            ) {
            case .conflicting:
                quickNoteConflicts[itemID] = trimmedNote
                showsQuickNoteConflict = true
                return
            case .unchanged:
                break
            case .replace(let updated):
                store.edit(childPath, text: updated)
            }
            quickNoteBaseline = QuickNoteBaseline(itemID: itemID, childPath: childPath, text: trimmedNote)
            quickNoteConflicts.removeValue(forKey: itemID)
        } else if let createdPath = ensureLinkedChildPath(blockIndex: blockIdx, itemID: itemID, initialNote: trimmedNote) {
            quickNoteBaseline = QuickNoteBaseline(itemID: itemID, childPath: createdPath, text: trimmedNote)
        }
    }

    // MARK: - Focus & Canvas Navigation

    private func blockIndex(containing itemID: UUID) -> Int? {
        parsed.blocks.firstIndex { block in
            if case .checklist(_, let items) = block {
                return items.contains(where: { $0.id == itemID })
            }
            return false
        }
    }

    private func activateChecklistFocus(itemID: UUID, proxy: ScrollViewProxy) {
        if focusedItemID != itemID {
            commitQuickNoteIfNeeded()
        }
        if showsProperties {
            withAnimation(.easeOut(duration: 0.2)) {
                onHideProperties()
            }
        }
        let entering = focusedItemID != itemID || quickNoteBaseline?.itemID != itemID
        withAnimation(.spring(response: 0.3, dampingFraction: 0.82)) {
            focusedItemID = itemID
            focusedProseID = nil
        }
        if entering {
            var childPath: String?
            if let blockIdx = blockIndex(containing: itemID),
               case .checklist(_, let items) = parsed.blocks[blockIdx],
               let item = items.first(where: { $0.id == itemID }) {
                childPath = resolvedChildPath(for: item)
            }
            let baseline = childPath.map { SegmentedDocumentCodec.extractLeadNoteText(from: store.text(for: $0)) } ?? ""
            quickNoteBaseline = QuickNoteBaseline(itemID: itemID, childPath: childPath, text: baseline)
            quickNoteDraft = quickNoteConflicts[itemID] ?? baseline
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) {
            withAnimation(.easeOut(duration: 0.25)) {
                proxy.scrollTo(itemID, anchor: .center)
            }
        }
    }

    private func sourceRange(for blockID: UUID) -> NSRange? {
        guard let index = persistedDocument.blocks.firstIndex(where: { $0.id == blockID }),
              persistedDocument.blockRanges.indices.contains(index) else { return nil }
        return persistedDocument.blockRanges[index]
    }

    private func markers(for blockID: UUID) -> [LiveCollaboratorMarker] {
        guard !liveMarkers.isEmpty, let source = sourceRange(for: blockID) else { return [] }
        return liveMarkers.compactMap { marker in
            guard marker.range.lowerBound >= source.location, marker.range.lowerBound <= NSMaxRange(source) else { return nil }
            return LiveCollaboratorMarker(
                endpoint: marker.endpoint, name: marker.name, editing: marker.editing,
                range: (marker.range.lowerBound - source.location)..<(min(NSMaxRange(source), marker.range.upperBound) - source.location),
                showNameUntil: marker.showNameUntil
            )
        }
    }

    private func highlights(for blockID: UUID) -> [AuthoredRange] {
        guard !liveHighlights.isEmpty, let source = sourceRange(for: blockID) else { return [] }
        return liveHighlights.compactMap { highlight in
            let lower = max(source.location, highlight.range.lowerBound)
            let upper = min(NSMaxRange(source), highlight.range.upperBound)
            guard lower < upper else { return nil }
            return AuthoredRange(author: highlight.author, range: (lower - source.location)..<(upper - source.location))
        }
    }

    private func focusPendingSelection(proxy: ScrollViewProxy) {
        guard let selection = pendingSelectionRange,
              let index = parsed.blockRanges.firstIndex(where: {
                  selection.location >= $0.location && selection.location <= NSMaxRange($0)
              }) else { return }
        let range = parsed.blockRanges[index]
        switch parsed.blocks[index] {
        case .checklist(_, let items):
            let prefix = (persistedBody as NSString).substring(with: NSRange(
                location: range.location, length: selection.location - range.location
            ))
            let line = prefix.components(separatedBy: "\n").count - 1
            guard items.indices.contains(line) else { return }
            activateChecklistFocus(itemID: items[line].id, proxy: proxy)
            focusChecklistItem(items[line].id)
        case .prose(let id, _):
            focusProseBlock(id, at: selection.location - range.location)
        case .widget, .image:
            break
        }
    }

    private func jumpFromTitleIntoBody(carrying remainder: String) {
        if let first = parsed.blocks.first, case .prose(let firstID, let existing) = first {
            if !remainder.isEmpty {
                let updated = existing.isEmpty ? remainder : "\(remainder)\n\(existing)"
                parsed.blocks[0] = .prose(id: firstID, text: updated)
            }
            persist()
            focusProseBlock(firstID)
        } else {
            let newID = UUID()
            parsed.blocks.insert(.prose(id: newID, text: remainder), at: 0)
            persist()
            focusProseBlock(newID)
        }
    }

    private func focusProseBlock(_ blockID: UUID, at offset: Int? = nil) {
        proseFocusOffset = offset
        focusedItemID = nil
        activeField = nil
        focusedProseID = blockID
        proseFocusTokens[blockID, default: 0] += 1
    }

    private func focusChecklistItem(_ itemID: UUID) {
        focusedProseID = nil
        focusedItemID = itemID
        activeField = .checklistItem(itemID)
        itemFocusTokens[itemID, default: 0] += 1
    }

    private func focusEndOfBlock(at index: Int) {
        guard index >= 0, index < parsed.blocks.count else {
            focusedItemID = nil
            focusedProseID = nil
            activeField = .title
            return
        }
        switch parsed.blocks[index] {
        case .prose(let id, _):
            focusProseBlock(id)
        case .checklist(_, let items):
            if let last = items.last {
                focusChecklistItem(last.id)
            } else {
                focusEndOfBlock(at: index - 1)
            }
        case .widget, .image:
            focusEndOfBlock(at: index - 1)
        }
    }

    private func mergeAdjacentProseBlocks() {
        var i = 0
        while i + 1 < parsed.blocks.count {
            if case .prose(let idA, let textA) = parsed.blocks[i],
               case .prose(_, let textB) = parsed.blocks[i + 1] {
                let merged = textA.isEmpty ? textB : (textB.isEmpty ? textA : "\(textA)\n\(textB)")
                parsed.blocks[i] = .prose(id: idA, text: merged)
                parsed.blocks.remove(at: i + 1)
            } else {
                i += 1
            }
        }
    }

    private func handleProseBackspaceAtStart(blockIndex: Int) -> Bool {
        guard blockIndex < parsed.blocks.count,
              case .prose(_, let text) = parsed.blocks[blockIndex] else { return false }

        let isEmpty = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if blockIndex == 0 {
            if isEmpty {
                parsed.blocks.remove(at: 0)
                persist()
                focusedProseID = nil
                activeField = .title
                return true
            }
            return false
        }

        if case .image = parsed.blocks[blockIndex - 1] {
            parsed.blocks.remove(at: blockIndex - 1)
            if isEmpty && blockIndex - 1 < parsed.blocks.count {
                parsed.blocks.remove(at: blockIndex - 1)
            }
            mergeAdjacentProseBlocks()
            persist()
            focusEndOfBlock(at: min(blockIndex - 2, parsed.blocks.count - 1))
            return true
        }

        if isEmpty {
            parsed.blocks.remove(at: blockIndex)
            mergeAdjacentProseBlocks()
            persist()
            focusEndOfBlock(at: min(blockIndex - 1, parsed.blocks.count - 1))
            return true
        }

        // Non-empty prose right below another block: jump smoothly to the end of the previous block
        focusEndOfBlock(at: blockIndex - 1)
        return true
    }

    private func handleChecklistBackspaceWhenEmpty(blockIndex: Int, itemID: UUID, proxy: ScrollViewProxy) {
        guard blockIndex < parsed.blocks.count,
              case .checklist(let id, var items) = parsed.blocks[blockIndex],
              let idx = items.firstIndex(where: { $0.id == itemID }) else { return }

        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        items.remove(at: idx)

        if idx > 0 {
            // Go to previous checklist row
            let prevID = items[idx - 1].id
            withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                parsed.blocks[blockIndex] = .checklist(id: id, items: items)
            }
            persist()
            activateChecklistFocus(itemID: prevID, proxy: proxy)
            focusChecklistItem(prevID)
        } else {
            // First row of this checklist block
            withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                if items.isEmpty {
                    parsed.blocks.remove(at: blockIndex)
                    mergeAdjacentProseBlocks()
                } else {
                    parsed.blocks[blockIndex] = .checklist(id: id, items: items)
                }
            }
            persist()
            focusEndOfBlock(at: blockIndex - 1)
        }
    }

    private func handleBottomCanvasTap() {
        if focusedItemID != nil {
            commitQuickNoteIfNeeded()
            withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                focusedItemID = nil
                activeField = nil
            }
        }
        if case .prose(let lastID, _) = parsed.blocks.last {
            focusProseBlock(lastID)
        } else {
            let newID = UUID()
            parsed.blocks.append(.prose(id: newID, text: ""))
            persist()
            focusProseBlock(newID)
        }
    }

    // MARK: - Toolbar Actions

    private func applyHeading(_ level: SegmentedHeadingLevel) {
        UISelectionFeedbackGenerator().selectionChanged()
        if isInChecklist {
            breakOutOfChecklistIntoProse(heading: level)
            return
        }
        if focusedProseID != nil {
            proseAction = .setHeading(level)
        } else {
            let prefix: String
            switch level {
            case .h1: prefix = "# "
            case .h2: prefix = "## "
            case .h3: prefix = "### "
            case .body: prefix = ""
            }
            let newID = UUID()
            parsed.blocks.append(.prose(id: newID, text: prefix))
            persist()
            focusProseBlock(newID)
        }
    }

    private func toggleChecklistMode() {
        if isInChecklist {
            breakOutOfChecklistIntoProse()
        } else if focusedProseID != nil {
            proseAction = .convertLineToChecklist
        } else {
            let newItem = SegmentedChecklistItem(isChecked: false, title: "")
            withAnimation(.spring(response: 0.28, dampingFraction: 0.82)) {
                if case .checklist(let id, var items) = parsed.blocks.last {
                    items.append(newItem)
                    parsed.blocks[parsed.blocks.count - 1] = .checklist(id: id, items: items)
                } else {
                    parsed.blocks.append(.checklist(items: [newItem]))
                }
                focusedItemID = newItem.id
                quickNoteDraft = ""
                activeField = .checklistItem(newItem.id)
            }
            persist()
        }
    }

    private func breakOutOfChecklistIntoProse(heading: SegmentedHeadingLevel? = nil, asBullet: Bool = false) {
        commitQuickNoteIfNeeded()
        guard let itemID = focusedItemID,
              let blockIdx = blockIndex(containing: itemID),
              case .checklist(let id, let items) = parsed.blocks[blockIdx],
              let idx = items.firstIndex(where: { $0.id == itemID }) else { return }

        let item = items[idx]
        let resolvedTitle = displayTitle(for: item)
        let rawTitle: String
        if let target = item.linkTarget, !target.isEmpty, !resolvedTitle.trimmingCharacters(in: .whitespaces).isEmpty {
            if item.usesWikilink {
                if let alias = item.wikilinkAlias, !alias.isEmpty {
                    rawTitle = "[[\(target)|\(alias)]]"
                } else {
                    rawTitle = "[[\(target)]]"
                }
            } else {
                rawTitle = "[\(resolvedTitle)](\(target))"
            }
        } else {
            rawTitle = resolvedTitle
        }
        let proseLine: String
        if asBullet {
            proseLine = "- \(rawTitle)"
        } else if let heading {
            switch heading {
            case .h1: proseLine = "# \(rawTitle)"
            case .h2: proseLine = "## \(rawTitle)"
            case .h3: proseLine = "### \(rawTitle)"
            case .body: proseLine = rawTitle
            }
        } else {
            proseLine = rawTitle
        }

        let beforeItems = Array(items[..<idx])
        let afterItems = idx + 1 < items.count ? Array(items[(idx + 1)...]) : []
        let newProseID = UUID()

        var replacement: [SegmentedBlock] = []
        if !beforeItems.isEmpty {
            replacement.append(.checklist(id: id, items: beforeItems))
        }
        replacement.append(.prose(id: newProseID, text: proseLine))
        if !afterItems.isEmpty {
            replacement.append(.checklist(items: afterItems))
        }

        withAnimation(.spring(response: 0.28, dampingFraction: 0.84)) {
            parsed.blocks.replaceSubrange(blockIdx...blockIdx, with: replacement)
        }
        persist()
        focusProseBlock(newProseID)
    }

    private func createPageFromCurrentContext() {
        if let itemID = focusedItemID, let blockIdx = blockIndex(containing: itemID) {
            openOrCreateItemPage(blockIndex: blockIdx, itemID: itemID)
        } else if focusedProseID != nil {
            proseAction = .createPageFromSelection
        }
    }

    // MARK: - Prose -> Checklist Spawn

    private func spawnChecklistFromProse(blockIndex: Int, before: String, initialTitle: String, after: String) {
        guard blockIndex < parsed.blocks.count else { return }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        let cleanBefore = before.trimmingCharacters(in: .newlines)
        let cleanAfter = after.trimmingCharacters(in: .newlines)
        let newItem = SegmentedDocumentCodec.parseChecklistLine("- [ ] \(initialTitle)")
            ?? SegmentedChecklistItem(isChecked: false, title: initialTitle)
        var replacement: [SegmentedBlock] = []
        if !cleanBefore.isEmpty { replacement.append(.prose(text: cleanBefore)) }
        replacement.append(.checklist(items: [newItem]))
        if !cleanAfter.isEmpty { replacement.append(.prose(text: cleanAfter)) }

        withAnimation(.spring(response: 0.3, dampingFraction: 0.82)) {
            parsed.blocks.replaceSubrange(blockIndex...blockIndex, with: replacement)
            focusedProseID = nil
            focusedItemID = newItem.id
            quickNoteBaseline = QuickNoteBaseline(itemID: newItem.id, childPath: nil, text: "")
            quickNoteDraft = ""
            activeField = .checklistItem(newItem.id)
            itemFocusTokens[newItem.id, default: 0] += 1
        }
        persist()
    }

    // MARK: - Checklist Operations

    private func mutateChecklist(blockIndex: Int, _ body: (inout [SegmentedChecklistItem]) -> Void) {
        guard blockIndex < parsed.blocks.count,
              case .checklist(let id, var items) = parsed.blocks[blockIndex] else { return }
        body(&items)
        if items.isEmpty {
            parsed.blocks.remove(at: blockIndex)
        } else {
            parsed.blocks[blockIndex] = .checklist(id: id, items: items)
        }
        persist()
    }

    private func toggleItem(blockIndex: Int, itemID: UUID) {
        guard interactionMode.allowsChecklistToggle, parsed.blocks.indices.contains(blockIndex),
              case .checklist(let id, var items) = parsed.blocks[blockIndex],
              let index = items.firstIndex(where: { $0.id == itemID }) else { return }
        items[index].isChecked.toggle()
        parsed.blocks[blockIndex] = .checklist(id: id, items: items)
        persist(allowReading: true)
    }

    private func updateItemTitle(blockIndex: Int, itemID: UUID, newTitle: String) {
        guard blockIndex < parsed.blocks.count,
              case .checklist(let id, var items) = parsed.blocks[blockIndex],
              let idx = items.firstIndex(where: { $0.id == itemID }) else { return }

        // If linked to a child .md file, update its # H1 title directly as single source of truth!
        if let childPath = resolvedChildPath(for: items[idx]), store.exists(childPath) {
            let currentSource = store.text(for: childPath)
            let updatedSource = SegmentedDocumentCodec.updatingLeadingTitle(in: currentSource, to: newTitle)
            store.edit(childPath, text: updatedSource)
            items[idx].title = newTitle
            parsed.blocks[blockIndex] = .checklist(id: id, items: items)
            if !items[idx].usesWikilink {
                persist()
            }
        } else {
            items[idx].title = newTitle
            parsed.blocks[blockIndex] = .checklist(id: id, items: items)
            persist()
        }
    }

    private func handleChecklistReturn(blockIndex: Int, itemID: UUID) {
        commitQuickNoteIfNeeded()
        guard blockIndex < parsed.blocks.count,
              case .checklist(let id, var items) = parsed.blocks[blockIndex],
              let idx = items.firstIndex(where: { $0.id == itemID }) else { return }

        if displayTitle(for: items[idx]).trimmingCharacters(in: .whitespaces).isEmpty {
            breakOutOfChecklistIntoProse()
            return
        }

        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        let next = SegmentedChecklistItem(isChecked: false, title: "", indentLevel: items[idx].indentLevel)
        withAnimation(.spring(response: 0.28, dampingFraction: 0.82)) {
            items.insert(next, at: idx + 1)
            parsed.blocks[blockIndex] = .checklist(id: id, items: items)
            focusedItemID = next.id
            quickNoteBaseline = QuickNoteBaseline(itemID: next.id, childPath: nil, text: "")
            quickNoteDraft = ""
            activeField = .checklistItem(next.id)
            itemFocusTokens[next.id, default: 0] += 1
        }
        persist()
    }

    private func setDueDate(blockIndex: Int, itemID: UUID, date: Date?) {
        UISelectionFeedbackGenerator().selectionChanged()
        let iso = date.map { NoteDocument.formatISODate($0) }

        guard let childPath = ensureLinkedChildPath(blockIndex: blockIndex, itemID: itemID, dueISODate: iso),
              store.exists(childPath) else { return }

        let currentSource = store.text(for: childPath)
        if let updated = try? NoteDocument(currentSource).settingDueDate(iso) {
            store.edit(childPath, text: updated)
        }
    }

    private func indentItem(blockIndex: Int, itemID: UUID, delta: Int) {
        UISelectionFeedbackGenerator().selectionChanged()
        mutateChecklist(blockIndex: blockIndex) { items in
            guard let idx = items.firstIndex(where: { $0.id == itemID }) else { return }
            items[idx].indentLevel = max(0, min(max(2, items[idx].indentLevel), items[idx].indentLevel + delta))
        }
    }

    private func reorderItem(blockIndex: Int, draggedID: UUID, targetID: UUID) {
        guard draggedID != targetID, isEditable,
              let source = sourceChecklistBlock(for: draggedID),
              let target = sourceChecklistBlock(for: targetID) else { return }
        applyChecklistBranchEdit(from: source, to: target)
    }

    private func deleteItem(blockIndex: Int, itemID: UUID) {
        guard isEditable, let source = sourceChecklistBlock(for: itemID) else { return }
        applyChecklistBranchEdit(from: source, to: nil)
    }

    private func applyChecklistBranchEdit(from source: MarkdownBlock, to target: MarkdownBlock?) {
        let blocks = MarkdownBlocks.parse(persistedBody)
        guard let from = blocks.firstIndex(of: source) else { return }
        let to = target.flatMap { blocks.firstIndex(of: $0) }
        guard target == nil || to != nil,
              let updated = MarkdownBlocks.editChecklistBranch(in: persistedBody, blocks: blocks, from: from, to: to),
              onEdit(persistedBody, updated) else { return }
        loadFromBody(updated)
        if let focusedItemID, blockIndex(containing: focusedItemID) == nil {
            dismissEditing()
        }
    }

    private func openOrCreateItemPage(blockIndex: Int, itemID: UUID) {
        commitQuickNoteIfNeeded()
        guard blockIndex < parsed.blocks.count,
              case .checklist(_, let items) = parsed.blocks[blockIndex],
              let item = items.first(where: { $0.id == itemID }) else { return }

        if let target = item.linkTarget, !target.isEmpty {
            dismissEditing()
            onOpenLinkedTarget(target, false)
            return
        }

        guard isEditable, let block = sourceChecklistBlock(for: itemID) else { return }
        dismissEditing()
        onOpenPendingSubNote(block)
    }

    private func appendNewItem(blockIndex: Int) {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        let newItem = SegmentedChecklistItem(isChecked: false, title: "")
        withAnimation(.spring(response: 0.28, dampingFraction: 0.82)) {
            mutateChecklist(blockIndex: blockIndex) { items in
                items.append(newItem)
            }
            focusedItemID = newItem.id
            quickNoteBaseline = QuickNoteBaseline(itemID: newItem.id, childPath: nil, text: "")
            quickNoteDraft = ""
            activeField = .checklistItem(newItem.id)
            itemFocusTokens[newItem.id, default: 0] += 1
        }
    }
}

// MARK: - Native Checklist Section & Row

private struct SegmentedChecklistSection: View {
    let items: [SegmentedChecklistItem]
    let store: WorkspaceStore
    let parentPath: String
    let accent: Color
    let isEditable: Bool
    let allowsToggle: Bool
    let focusedItemID: UUID?
    let itemFocusTokens: [UUID: Int]
    @FocusState.Binding var activeField: SegmentedNoteEditor.ActiveField?
    @Binding var quickNoteDraft: String
    @Binding var duePickerItemID: UUID?
    @Binding var duePickerDate: Date

    let displayTitleForItem: (SegmentedChecklistItem) -> String
    let dueDateForItem: (SegmentedChecklistItem) -> Date?
    let previewForItem: (SegmentedChecklistItem) -> String?
    let onToggle: (UUID) -> Void
    let onTitleChange: (UUID, String) -> Void
    let onFocusItem: (UUID) -> Void
    let onReturnKey: (UUID) -> Void
    let onBackspaceWhenEmpty: (UUID) -> Void
    let onToolbarHeading: (SegmentedHeadingLevel) -> Void
    let onToolbarToggleChecklist: () -> Void
    let onToolbarToggleBullet: () -> Void
    let onToolbarCreatePage: () -> Void
    let onToolbarInsertPhoto: () -> Void
    let onToolbarDismiss: () -> Void
    let onSetDueDate: (UUID, Date?) -> Void
    let onIndent: (UUID, Int) -> Void
    let onReorder: (UUID, UUID) -> Void
    let onDelete: (UUID) -> Void
    let onOpenItemPage: (UUID) -> Void
    let onAddNew: () -> Void

    var body: some View {
        VStack(spacing: 4) {
            ForEach(items) { item in
                let isFocused = focusedItemID == item.id && isEditable
                let title = displayTitleForItem(item)
                let due = dueDateForItem(item)
                let preview = previewForItem(item)

                SegmentedChecklistRow(
                    item: item,
                    displayTitle: title,
                    dueDate: due,
                    preview: preview,
                    accent: accent,
                    isEditable: isEditable,
                    allowsToggle: allowsToggle,
                    isFocused: isFocused,
                    focusToken: itemFocusTokens[item.id] ?? 0,
                    activeField: $activeField,
                    quickNoteDraft: $quickNoteDraft,
                    isShowingDuePicker: Binding(
                        get: { duePickerItemID == item.id },
                        set: { showing in duePickerItemID = showing ? item.id : nil }
                    ),
                    duePickerDate: $duePickerDate,
                    onToggle: { onToggle(item.id) },
                    onTitleChange: { onTitleChange(item.id, $0) },
                    onFocus: { onFocusItem(item.id) },
                    onReturnKey: { onReturnKey(item.id) },
                    onBackspaceWhenEmpty: { onBackspaceWhenEmpty(item.id) },
                    onToolbarHeading: onToolbarHeading,
                    onToolbarToggleChecklist: onToolbarToggleChecklist,
                    onToolbarToggleBullet: onToolbarToggleBullet,
                    onToolbarCreatePage: onToolbarCreatePage,
                    onToolbarInsertPhoto: onToolbarInsertPhoto,
                    onToolbarDismiss: onToolbarDismiss,
                    onSetDueDate: { onSetDueDate(item.id, $0) },
                    onIndent: { onIndent(item.id, $0) },
                    onOpenItemPage: { onOpenItemPage(item.id) }
                )
                .id(item.id)
                .draggable(item.id.uuidString) {
                    HStack(spacing: 10) {
                        Image(systemName: item.isChecked ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(item.isChecked ? accent : .secondary)
                        Text(title.isEmpty ? "Item" : title)
                            .font(.body)
                            .foregroundStyle(.primary)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                    .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
                .dropDestination(for: String.self) { dropped, _ in
                    guard let raw = dropped.first, let draggedID = UUID(uuidString: raw) else { return false }
                    onReorder(draggedID, item.id)
                    return true
                }
                .contextMenu {
                    if isEditable || item.linkTarget != nil {
                        Button {
                            onOpenItemPage(item.id)
                        } label: {
                            Label("Details", systemImage: "info.circle")
                        }
                    }

                    if allowsToggle {
                        Button {
                            onToggle(item.id)
                        } label: {
                            Label(
                                item.isChecked ? "Mark as Incomplete" : "Mark as Completed",
                                systemImage: item.isChecked ? "circle" : "checkmark.circle"
                            )
                        }
                    }

                    if isEditable {
                        Menu {
                            Button("Today") { onSetDueDate(item.id, Date()) }
                            Button("Tomorrow") {
                                onSetDueDate(item.id, Calendar.current.date(byAdding: .day, value: 1, to: Date()))
                            }
                            Button("Next Week") {
                                onSetDueDate(item.id, Calendar.current.date(byAdding: .day, value: 7, to: Date()))
                            }
                            Divider()
                            Button {
                                onFocusItem(item.id)
                                duePickerDate = due ?? Date()
                                duePickerItemID = item.id
                            } label: {
                                Label("Choose Date…", systemImage: "calendar")
                            }
                            if due != nil {
                                Divider()
                                Button(role: .destructive) {
                                    onSetDueDate(item.id, nil)
                                } label: {
                                    Label("Clear Date", systemImage: "xmark.circle")
                                }
                            }
                        } label: {
                            Label("Due Date", systemImage: "calendar")
                        }

                        Button {
                            onIndent(item.id, item.indentLevel > 0 ? -1 : 1)
                        } label: {
                            Label(
                                item.indentLevel > 0 ? "Outdent Item" : "Indent Item",
                                systemImage: item.indentLevel > 0 ? "arrow.left.to.line" : "arrow.right.to.line"
                            )
                        }

                        Divider()

                        Button(role: .destructive) {
                            onDelete(item.id)
                        } label: {
                            Label("Delete", systemImage: "trash")
                        }
                    }
                }
            }
        }
    }
}

private struct SegmentedChecklistRow: View {
    let item: SegmentedChecklistItem
    let displayTitle: String
    let dueDate: Date?
    let preview: String?
    let accent: Color
    let isEditable: Bool
    let allowsToggle: Bool
    let isFocused: Bool
    let focusToken: Int
    @FocusState.Binding var activeField: SegmentedNoteEditor.ActiveField?
    @Binding var quickNoteDraft: String
    @Binding var isShowingDuePicker: Bool
    @Binding var duePickerDate: Date

    let onToggle: () -> Void
    let onTitleChange: (String) -> Void
    let onFocus: () -> Void
    let onReturnKey: () -> Void
    let onBackspaceWhenEmpty: () -> Void
    let onToolbarHeading: (SegmentedHeadingLevel) -> Void
    let onToolbarToggleChecklist: () -> Void
    let onToolbarToggleBullet: () -> Void
    let onToolbarCreatePage: () -> Void
    let onToolbarInsertPhoto: () -> Void
    let onToolbarDismiss: () -> Void
    let onSetDueDate: (Date?) -> Void
    let onIndent: (Int) -> Void
    let onOpenItemPage: () -> Void

    private static let dueFormatter: DateFormatter = {
        let df = DateFormatter()
        df.dateStyle = .medium
        df.timeStyle = .none
        return df
    }()

    private var dueDisplayText: String? {
        guard let dueDate else { return nil }
        let cal = Calendar.current
        if cal.isDateInToday(dueDate) { return "Today" }
        if cal.isDateInTomorrow(dueDate) { return "Tomorrow" }
        return Self.dueFormatter.string(from: dueDate)
    }

    private var isOverdueOrToday: Bool {
        guard let dueDate else { return false }
        let cal = Calendar.current
        return cal.isDateInToday(dueDate) || dueDate < cal.startOfDay(for: Date())
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 4) {
                SegmentedCircularCheckbox(isChecked: item.isChecked, tint: accent, isEnabled: allowsToggle, action: onToggle)
                    .padding(.top, 2)

                VStack(alignment: .leading, spacing: 4) {
                    ChecklistTitleTextField(
                        text: Binding(
                            get: { displayTitle },
                            set: { onTitleChange($0) }
                        ),
                        placeholder: "To-do",
                        isChecked: item.isChecked,
                        isEditable: isEditable,
                        focusToken: focusToken,
                        onBeginEditing: onFocus,
                        onReturn: onReturnKey,
                        onBackspaceWhenEmpty: onBackspaceWhenEmpty,
                        onToolbarHeading: onToolbarHeading,
                        onToolbarToggleChecklist: onToolbarToggleChecklist,
                        onToolbarToggleBullet: onToolbarToggleBullet,
                        onToolbarCreatePage: onToolbarCreatePage,
                        onToolbarInsertPhoto: onToolbarInsertPhoto,
                        onToolbarDismiss: onToolbarDismiss
                    )
                    .padding(.top, 10)

                    if let preview, !isFocused {
                        Text(preview)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }

                    if let dueText = dueDisplayText {
                        Label(dueText, systemImage: "calendar")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(isOverdueOrToday ? .red : .secondary)
                            .padding(.top, 1)
                    }

                    if isFocused {
                        TextField("Add Note", text: $quickNoteDraft)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .focused($activeField, equals: .quickNote(item.id))
                            .padding(.top, 2)

                        HStack(spacing: 10) {
                            SegmentedQuickPill(
                                icon: "calendar",
                                isActive: dueDate != nil,
                                activeTint: .red,
                                accessibility: "Due Date",
                                action: {
                                    UISelectionFeedbackGenerator().selectionChanged()
                                    duePickerDate = dueDate ?? Date()
                                    isShowingDuePicker = true
                                }
                            )
                            .popover(isPresented: $isShowingDuePicker, arrowEdge: .top) {
                                SegmentedDueDatePopover(
                                    selectedDate: $duePickerDate,
                                    hasExistingDue: dueDate != nil,
                                    accent: accent,
                                    onSelectDate: { picked in
                                        onSetDueDate(picked)
                                        isShowingDuePicker = false
                                    }
                                )
                                .presentationCompactAdaptation(.popover)
                            }

                            SegmentedQuickPill(
                                icon: item.indentLevel > 0 ? "decrease.indent" : "increase.indent",
                                isActive: item.indentLevel > 0,
                                activeTint: accent,
                                accessibility: item.indentLevel > 0 ? "Outdent" : "Indent",
                                action: { onIndent(item.indentLevel > 0 ? -1 : 1) }
                            )

                            Spacer()
                        }
                        .padding(.top, 8)
                        .padding(.bottom, 6)
                        .transition(.opacity.combined(with: .move(edge: .top)))
                    }
                }
                .padding(.bottom, 8)

                Spacer(minLength: 4)

                if item.linkTarget != nil && !isFocused {
                    Button {
                        UISelectionFeedbackGenerator().selectionChanged()
                        onOpenItemPage()
                    } label: {
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.tertiary)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .padding(.top, 2)
                    .padding(.trailing, 4)
                } else if isFocused {
                    Button {
                        onOpenItemPage()
                    } label: {
                        Image(systemName: "info.circle")
                            .font(.system(size: 19))
                            .foregroundStyle(.primary)
                            .frame(width: 44, height: 44)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Details")
                    .padding(.trailing, 4)
                }
            }
            .padding(.leading, CGFloat(min(item.indentLevel, 4)) * 24)
            .padding(.horizontal, isFocused ? 6 : 10)
            .background(
                Group {
                    if isFocused {
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .fill(Color(uiColor: .secondarySystemGroupedBackground))
                            .shadow(color: .black.opacity(0.08), radius: 12, x: 0, y: 4)
                    } else {
                        Color.clear
                    }
                }
            )
            .padding(.horizontal, isFocused ? 10 : 0)

            if !isFocused {
                Divider()
                    .padding(.leading, 58 + CGFloat(min(item.indentLevel, 4)) * 24)
                    .opacity(0.5)
            }
        }
        .animation(.spring(response: 0.3, dampingFraction: 0.82), value: isFocused)
    }
}

private struct SegmentedCircularCheckbox: View {
    let isChecked: Bool
    let tint: Color
    let isEnabled: Bool
    let action: () -> Void

    @State private var pulse = false

    var body: some View {
        Button {
            guard isEnabled else { return }
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            withAnimation(.spring(response: 0.28, dampingFraction: 0.65)) {
                pulse = true
                action()
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) {
                withAnimation(.spring(response: 0.25, dampingFraction: 0.8)) {
                    pulse = false
                }
            }
        } label: {
            ZStack {
                Circle()
                    .strokeBorder(isChecked ? tint : Color(uiColor: .tertiaryLabel), lineWidth: 1.75)
                    .frame(width: 22, height: 22)

                if isChecked {
                    Circle()
                        .fill(tint)
                        .frame(width: 22, height: 22)
                        .transition(.scale(scale: 0.5).combined(with: .opacity))

                    Image(systemName: "checkmark")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(.white)
                        .transition(.scale(scale: 0.6).combined(with: .opacity))
                }
            }
            .scaleEffect(pulse ? 1.16 : 1.0)
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .accessibilityLabel(isChecked ? "Completed" : "Not completed")
    }
}

private struct SegmentedDueDatePopover: View {
    @Binding var selectedDate: Date
    let hasExistingDue: Bool
    let accent: Color
    let onSelectDate: (Date?) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                presetChip("Today") { onSelectDate(Date()) }
                presetChip("Tomorrow") {
                    onSelectDate(Calendar.current.date(byAdding: .day, value: 1, to: Date()))
                }
                presetChip("Next Week") {
                    onSelectDate(Calendar.current.date(byAdding: .day, value: 7, to: Date()))
                }
                if hasExistingDue {
                    Button {
                        onSelectDate(nil)
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                            .padding(6)
                    }
                    .buttonStyle(.plain)
                }
            }

            DatePicker(
                "Due Date",
                selection: $selectedDate,
                displayedComponents: [.date]
            )
            .datePickerStyle(.graphical)
            .tint(accent)
            .onChange(of: selectedDate) { _, newDate in
                onSelectDate(newDate)
            }
        }
        .padding(14)
        .frame(width: 320)
    }

    private func presetChip(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(accent)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(accent.opacity(0.12), in: Capsule())
        }
        .buttonStyle(.plain)
    }
}

private struct SegmentedQuickPill: View {
    let icon: String
    let isActive: Bool
    let activeTint: Color
    let accessibility: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(isActive ? activeTint : .primary)
                .frame(width: 36, height: 36)
                .background(
                    isActive ? activeTint.opacity(0.14) : Color(uiColor: .secondarySystemFill),
                    in: Circle()
                )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibility)
    }
}

// MARK: - Backspace-Aware Checklist Title Field

private final class BackspaceAwareUITextField: UITextField {
    var onDeleteWhenEmpty: (() -> Void)?

    override func deleteBackward() {
        if (text ?? "").isEmpty {
            onDeleteWhenEmpty?()
            return
        }
        super.deleteBackward()
    }
}

private struct ChecklistTitleTextField: UIViewRepresentable {
    @Binding var text: String
    let placeholder: String
    let isChecked: Bool
    let isEditable: Bool
    let focusToken: Int
    let onBeginEditing: () -> Void
    let onReturn: () -> Void
    let onBackspaceWhenEmpty: () -> Void
    let onToolbarHeading: (SegmentedHeadingLevel) -> Void
    let onToolbarToggleChecklist: () -> Void
    let onToolbarToggleBullet: () -> Void
    let onToolbarCreatePage: () -> Void
    let onToolbarInsertPhoto: () -> Void
    let onToolbarDismiss: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeUIView(context: Context) -> UITextField {
        let tf = BackspaceAwareUITextField()
        tf.delegate = context.coordinator
        tf.placeholder = placeholder
        tf.font = .preferredFont(forTextStyle: .body)
        tf.adjustsFontForContentSizeCategory = true
        tf.returnKeyType = .next
        tf.borderStyle = .none
        tf.backgroundColor = .clear
        tf.isEnabled = isEditable
        tf.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        tf.addTarget(context.coordinator, action: #selector(Coordinator.textDidChange(_:)), for: .editingChanged)
        tf.onDeleteWhenEmpty = { [weak coord = context.coordinator] in
            coord?.parent.onBackspaceWhenEmpty()
        }
        #if !targetEnvironment(macCatalyst)
        tf.inputAccessoryView = context.coordinator.makeNativeKeyboardToolbar()
        #endif
        context.coordinator.textField = tf
        context.coordinator.lastFocusToken = focusToken
        applyStyle(to: tf)
        return tf
    }

    func updateUIView(_ uiView: UITextField, context: Context) {
        context.coordinator.parent = self
        uiView.isEnabled = isEditable
        if !uiView.isFirstResponder && uiView.text != text {
            applyStyle(to: uiView)
        } else if context.coordinator.lastChecked != isChecked {
            applyStyle(to: uiView)
        }
        context.coordinator.lastChecked = isChecked

        if focusToken != context.coordinator.lastFocusToken {
            context.coordinator.lastFocusToken = focusToken
            if isEditable {
                DispatchQueue.main.async {
                    uiView.becomeFirstResponder()
                }
            }
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextField, context: Context) -> CGSize? {
        let width = proposal.width ?? 300
        let height = max(24, uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height)
        return CGSize(width: width, height: height)
    }

    private func applyStyle(to tf: UITextField) {
        let font = UIFont.preferredFont(forTextStyle: .body)
        var attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: isChecked ? UIColor.secondaryLabel : UIColor.label
        ]
        if isChecked {
            attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
            attrs[.strikethroughColor] = UIColor.secondaryLabel
        }
        let sel = tf.selectedTextRange
        tf.attributedText = NSAttributedString(string: text, attributes: attrs)
        if tf.isFirstResponder, let sel {
            tf.selectedTextRange = sel
        }
    }

    final class Coordinator: NSObject, UITextFieldDelegate {
        var parent: ChecklistTitleTextField
        weak var textField: UITextField?
        var lastFocusToken: Int = 0
        var lastChecked: Bool = false

        init(_ parent: ChecklistTitleTextField) {
            self.parent = parent
            self.lastChecked = parent.isChecked
        }

        #if !targetEnvironment(macCatalyst)
        func makeNativeKeyboardToolbar() -> UIToolbar {
            let toolbar = UIToolbar(frame: CGRect(x: 0, y: 0, width: 390, height: 44))
            toolbar.sizeToFit()

            let headingMenu = UIMenu(title: "", children: [
                UIAction(title: "Heading 1") { [weak self] _ in self?.parent.onToolbarHeading(.h1) },
                UIAction(title: "Heading 2") { [weak self] _ in self?.parent.onToolbarHeading(.h2) },
                UIAction(title: "Heading 3") { [weak self] _ in self?.parent.onToolbarHeading(.h3) },
                UIAction(title: "Body") { [weak self] _ in self?.parent.onToolbarHeading(.body) }
            ])
            let aaButton = UIBarButtonItem(title: "Aa", menu: headingMenu)
            let checklistButton = UIBarButtonItem(
                image: UIImage(systemName: "checklist.checked"),
                style: .plain,
                target: self,
                action: #selector(toolbarToggleChecklist)
            )
            let bulletButton = UIBarButtonItem(
                image: UIImage(systemName: "list.bullet"),
                style: .plain,
                target: self,
                action: #selector(toolbarToggleBullet)
            )
            let pageButton = UIBarButtonItem(
                image: UIImage(systemName: "doc.badge.plus"),
                style: .plain,
                target: self,
                action: #selector(toolbarCreatePage)
            )
            let photoButton = UIBarButtonItem(
                image: UIImage(systemName: "photo"),
                style: .plain,
                target: self,
                action: #selector(toolbarInsertPhoto)
            )
            let spacer = UIBarButtonItem(barButtonSystemItem: .flexibleSpace, target: nil, action: nil)
            let doneButton = UIBarButtonItem(
                barButtonSystemItem: .done,
                target: self,
                action: #selector(toolbarDismiss)
            )

            toolbar.items = [aaButton, checklistButton, bulletButton, pageButton, photoButton, spacer, doneButton]
            return toolbar
        }

        @objc private func toolbarToggleChecklist() {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            parent.onToolbarToggleChecklist()
        }

        @objc private func toolbarToggleBullet() {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            parent.onToolbarToggleBullet()
        }

        @objc private func toolbarCreatePage() {
            parent.onToolbarCreatePage()
        }

        @objc private func toolbarInsertPhoto() {
            parent.onToolbarInsertPhoto()
        }

        @objc private func toolbarDismiss() {
            textField?.resignFirstResponder()
            parent.onToolbarDismiss()
        }
        #endif

        func textFieldDidBeginEditing(_ textField: UITextField) {
            parent.onBeginEditing()
        }

        @objc func textDidChange(_ textField: UITextField) {
            parent.text = textField.text ?? ""
        }

        func textFieldShouldReturn(_ textField: UITextField) -> Bool {
            parent.onReturn()
            return false
        }
    }
}
