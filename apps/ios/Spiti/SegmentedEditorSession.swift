import Foundation
import Observation
import SwiftUI
import UIKit

struct SegmentedToolbarState: Equatable {
    var allowsDocumentEditing: Bool = true
    var heading: SegmentedHeadingLevel = .body
    var isInChecklist: Bool = false
    var isBullet: Bool = false
    var canFormatProse: Bool = false
}

/// Single owner of a segmented note's editing state, focus, scoped saves,
/// quick-note conflict detection, and companion-page synchronization.
@MainActor
@Observable
final class SegmentedEditorSession {
    enum PersistenceScope {
        case document
        case checklist
    }

    struct QuickNoteBaseline {
        let itemID: UUID
        let childPath: String?
        let text: String
    }

    enum FocusTarget: Equatable {
        case title
        case prose(UUID)
        case checklistItem(UUID)
        case table(UUID)
        case linkList(UUID)
        case selectedBlock(UUID)
    }

    enum UndoSelection: Equatable {
        case none
        case title
        case prose(blockIndex: Int, range: NSRange)
        case selectedBlock(blockIndex: Int)
    }

    struct ScrollToBlockRequest: Equatable {
        let id: UUID
        let token: Int
    }

    static func isAtomicBlock(_ block: SegmentedBlock) -> Bool {
        switch block {
        case .attachment, .cards, .inlineView, .kanbanColumn, .mermaid, .pluginBlock:
            return true
        case .prose, .checklist, .linkList, .table:
            return false
        }
    }

    enum LinkListFocusTarget: Equatable {
        case item(UUID)
        case newItem
    }

    struct LinkListFocusRequest: Equatable {
        let blockID: UUID
        let target: LinkListFocusTarget
        let token: Int
    }

    private enum InsertionAnchor: Equatable {
        case startOfDocument
        case prose(blockID: UUID, selection: NSRange)
        case checklistItem(blockID: UUID, itemID: UUID)
        case afterBlock(UUID)
        case atBlockIndex(Int)
    }

    var activeFocus: FocusTarget? = nil
    var linkListFocusRequest: LinkListFocusRequest? = nil
    @ObservationIgnored private var linkListFocusCounter: Int = 0
    var responderFocusToken: Int = 0
    var scrollToBlockRequest: ScrollToBlockRequest? = nil
    @ObservationIgnored private var scrollToBlockCounter: Int = 0
    @ObservationIgnored private var isTransitioningToSelectedBlock: Bool = false
    @ObservationIgnored var onAttach: ((EditorAttachmentAction) -> Void)? = nil
    @ObservationIgnored var canTakePhoto: Bool = false
    @ObservationIgnored var ensureNotePathForAttachment: (() -> String?)? = nil
    @ObservationIgnored var onAttachmentRejected: (() -> Void)? = nil

    var selectedBlockID: UUID? {
        if case .selectedBlock(let id) = activeFocus {
            return id
        }
        return nil
    }

    var isAnyBlockFocused: Bool {
        activeFocus != nil || focusedProseID != nil || focusedItemID != nil
    }

    func setWidgetFocus(_ target: FocusTarget?) {
        activeFocus = target
        switch target {
        case .table(let id), .linkList(let id), .selectedBlock(let id):
            lastInsertionAnchor = .afterBlock(id)
            focusedProseID = nil
            focusedItemID = nil
            onRequestActiveField?(nil)
        case .title:
            lastInsertionAnchor = .startOfDocument
            focusedProseID = nil
            focusedItemID = nil
        case .prose(let id):
            let selection = lastProseSelectionByBlockID[id] ?? defaultProseSelection(for: id)
            lastInsertionAnchor = .prose(blockID: id, selection: selection)
            focusedProseID = id
            focusedItemID = nil
        case .checklistItem(let id):
            if let idx = blockIndex(containing: id) {
                lastInsertionAnchor = .checklistItem(blockID: parsed.blocks[idx].id, itemID: id)
            }
            focusedProseID = nil
            focusedItemID = id
        case nil:
            break
        }
    }

    var parsed = SegmentedDocument(title: "", hasLeadingTitle: true, blocks: [])
    var persistedBody = ""
    var persistedDocument = SegmentedDocument(title: "", hasLeadingTitle: false, blocks: [])
    /// Lowercased workspace storage paths linked inside `persistedBody`.
    /// Populated on `loadFromBody` and updated on `persist` / `applyUndoStep`
    /// only when the edit diff touches link syntax (`[`, `]`, `.md`, or inside an existing link span).

    var focusedItemID: UUID? {
        didSet {
            if focusedItemID != oldValue {
                refreshToolbarState()
            }
        }
    }
    /// Tracks checklist rows currently edited as raw inline Markdown so keystrokes that temporarily
    /// or permanently match a note link never overwrite the target note's `# H1` title mid-edit.
    @ObservationIgnored private var rawInlineEditingItemID: UUID?
    var focusedProseID: UUID? {
        didSet {
            if focusedProseID != oldValue {
                refreshToolbarState()
            }
        }
    }
    var proseAction: SegmentedProseAction = .none
    @ObservationIgnored var proseActiveState = SegmentedProseActiveState() {
        didSet {
            if proseActiveState != oldValue {
                refreshToolbarState()
            }
        }
    }
    var toolbarState = SegmentedToolbarState()
    var proseFocusOffset: Int?
    var proseFocusSelection: NSRange?
    var proseFocusTokens: [UUID: Int] = [:]
    var itemFocusTokens: [UUID: Int] = [:]
    @ObservationIgnored private var lastProseSelectionByBlockID: [UUID: NSRange] = [:]
    /// Remembers the last cursor/focus location within the current note so modal pickers
    /// (Command Palette, Insert Kanban Column, attachment sheets) that blur the editor
    /// still insert at the user's cursor instead of appending.
    @ObservationIgnored private var lastInsertionAnchor: InsertionAnchor? = nil

    /// Single document-level undo manager owned exclusively by `SegmentedEditorSession`.
    /// `groupsByEvent` is disabled so structural block mutations never nest inside UIKit runloop groups.
    @ObservationIgnored let undoManager: UndoManager = {
        let manager = UndoManager()
        manager.groupsByEvent = false
        manager.levelsOfUndo = 100
        return manager
    }()
    @ObservationIgnored private var isApplyingUndoRedo = false
    @ObservationIgnored private var isTypingUndoGroupOpen = false
    @ObservationIgnored private var lastTypingUndoTime: CFAbsoluteTime = 0
    @ObservationIgnored private var lastTypingUndoBlockIndex: Int? = nil
    @ObservationIgnored private var pendingSelectionBeforeTyping: UndoSelection? = nil
    @ObservationIgnored var typingUndoCoalesceInterval: CFTimeInterval = 0.5

    var quickNoteDraft: String = ""
    var quickNoteBaseline: QuickNoteBaseline?
    var quickNoteConflicts: [UUID: String] = [:]
    var showsQuickNoteConflict = false
    var duePickerItemID: UUID?
    var duePickerDate: Date = Date()

    // Bound context updated by the hosting view
    @ObservationIgnored var store: WorkspaceStore?
    @ObservationIgnored var path: String = ""
    @ObservationIgnored var allowsEditing: Bool = true {
        didSet {
            if allowsEditing != oldValue {
                refreshToolbarState()
            }
        }
    }
    @ObservationIgnored var showsProperties: Bool = false
    @ObservationIgnored var liveMarkers: [LiveCollaboratorMarker] = []
    @ObservationIgnored var liveHighlights: [AuthoredRange] = []

    /// Debounce interval for high-frequency typing edits (`updateProse`, `updateTitle`, unlinked `updateItemTitle`).
    /// Set to `0` in tests that want synchronous persistence.
    @ObservationIgnored var persistDebounceNanoseconds: UInt64 = 350_000_000
    @ObservationIgnored private var pendingPersistTask: Task<Void, Never>?
    @ObservationIgnored private var pendingPersistScope: PersistenceScope?

    var hasPendingPersist: Bool {
        pendingPersistScope != nil
    }

    @ObservationIgnored var onEdit: ((_ original: String, _ updated: String) -> Bool)?
    @ObservationIgnored var onHideProperties: (() -> Void)?
    @ObservationIgnored var onOpenLinkedTarget: ((String) -> Void)?
    @ObservationIgnored var onOpenPendingSubNote: ((MarkdownBlock) -> Void)?
    @ObservationIgnored var onDismissKeyboard: (() -> Void)?
    @ObservationIgnored var onRequestActiveField: ((SegmentedNoteEditor.ActiveField?) -> Void)?

    var isInChecklist: Bool {
        focusedItemID != nil
    }

    func updateProseActiveState(_ state: SegmentedProseActiveState) {
        if proseActiveState != state {
            proseActiveState = state
        }
    }

    private func refreshToolbarState() {
        let next = SegmentedToolbarState(
            allowsDocumentEditing: allowsEditing,
            heading: proseActiveState.heading,
            isInChecklist: focusedItemID != nil,
            isBullet: focusedItemID == nil && proseActiveState.isBullet,
            canFormatProse: focusedItemID == nil && focusedProseID != nil
        )
        if toolbarState != next {
            toolbarState = next
        }
    }

    private var pluginFenceLanguages: Set<String> {
        store?.pluginHost.registeredFenceLanguages ?? []
    }

    // MARK: - Loading & Scoped Persistence

    func loadFromBody(
        _ text: String,
        preserveBlockIDs: Bool = true,
        pluginFenceLanguages overrideFenceLanguages: Set<String>? = nil
    ) {
        pendingPersistTask?.cancel()
        pendingPersistTask = nil
        pendingPersistScope = nil
        if !preserveBlockIDs {
            closeOpenTypingUndoGroupIfNeeded()
            undoManager.removeAllActions()
            pendingSelectionBeforeTyping = nil
            lastProseSelectionByBlockID.removeAll()
            lastInsertionAnchor = nil
            activeFocus = nil
            focusedProseID = nil
            focusedItemID = nil
        }
        let fenceLanguages = overrideFenceLanguages ?? pluginFenceLanguages
        parsed = preserveBlockIDs
            ? SegmentedDocumentCodec.parse(text, preservingIDsFrom: parsed.blocks, pluginFenceLanguages: fenceLanguages)
            : SegmentedDocumentCodec.parse(text, pluginFenceLanguages: fenceLanguages)
        persistedBody = text
        persistedDocument = parsed
    }

    func updateProseSelection(blockID: UUID, selection: NSRange) {
        lastProseSelectionByBlockID[blockID] = selection
        lastInsertionAnchor = .prose(blockID: blockID, selection: selection)
    }

    private func defaultProseSelection(for blockID: UUID) -> NSRange {
        if let block = parsed.blocks.first(where: { $0.id == blockID }),
           case .prose(_, let text) = block {
            return NSRange(location: (text as NSString).length, length: 0)
        }
        return NSRange(location: 0, length: 0)
    }

    func captureCurrentSelection() -> UndoSelection {
        if activeFocus == .title {
            return .title
        }
        if case .selectedBlock(let id) = activeFocus,
           let idx = parsed.blocks.firstIndex(where: { $0.id == id }) {
            return .selectedBlock(blockIndex: idx)
        }
        if let id = focusedProseID,
           let idx = parsed.blocks.firstIndex(where: { $0.id == id }) {
            let range = lastProseSelectionByBlockID[id] ?? NSRange(location: 0, length: 0)
            return .prose(blockIndex: idx, range: range)
        }
        return .none
    }

    private func closeOpenTypingUndoGroupIfNeeded() {
        guard isTypingUndoGroupOpen else { return }
        isTypingUndoGroupOpen = false
        lastTypingUndoBlockIndex = nil
        if undoManager.groupingLevel > 0 {
            undoManager.endUndoGrouping()
        }
    }

    private func requestScrollToBlock(_ id: UUID) {
        scrollToBlockCounter &+= 1
        scrollToBlockRequest = ScrollToBlockRequest(id: id, token: scrollToBlockCounter)
    }

    private func restoreSelection(_ selection: UndoSelection) {
        switch selection {
        case .title:
            focusedProseID = nil
            focusedItemID = nil
            activeFocus = .title
            onRequestActiveField?(.title)
        case .selectedBlock(let idx):
            guard idx >= 0, idx < parsed.blocks.count else {
                responderFocusToken &+= 1
                return
            }
            let block = parsed.blocks[idx]
            if Self.isAtomicBlock(block) {
                selectAtomicBlock(block.id)
                requestScrollToBlock(block.id)
            } else if case .prose(let id, _) = block {
                focusProseBlock(id, at: 0)
                requestScrollToBlock(id)
            }
        case .prose(let idx, let range):
            guard idx >= 0, idx < parsed.blocks.count else {
                responderFocusToken &+= 1
                return
            }
            if case .prose(let id, let text) = parsed.blocks[idx] {
                let maxLen = (text as NSString).length
                let loc = max(0, min(range.location, maxLen))
                let len = max(0, min(range.length, maxLen - loc))
                focusProseBlock(id, selection: NSRange(location: loc, length: len))
                requestScrollToBlock(id)
            } else {
                focusEndOfBlock(at: idx)
            }
        case .none:
            responderFocusToken &+= 1
        }
    }

    private func recordUndo(
        from oldBody: String,
        to newBody: String,
        actionName: String?,
        isStructural: Bool,
        selectionBefore: UndoSelection,
        selectionAfter: UndoSelection
    ) {
        guard !isApplyingUndoRedo, oldBody != newBody else { return }
        let diff = SourceDifference(from: oldBody, to: newBody)
        guard !diff.isEmpty else { return }
        let inverseRange = NSRange(location: diff.range.location, length: (diff.replacement as NSString).length)
        let originalSlice = (oldBody as NSString).substring(with: diff.range)

        if isStructural {
            closeOpenTypingUndoGroupIfNeeded()
            undoManager.beginUndoGrouping()
            undoManager.registerUndo(withTarget: self) { target in
                target.applyUndoStep(
                    inverseRange: inverseRange,
                    expectedBody: newBody,
                    replacement: originalSlice,
                    selectionToRestore: selectionBefore,
                    selectionBeforeUndo: selectionAfter,
                    actionName: actionName
                )
            }
            if let actionName, !actionName.isEmpty {
                undoManager.setActionName(actionName)
            }
            undoManager.endUndoGrouping()
        } else {
            let now = CFAbsoluteTimeGetCurrent()
            let currentBlockIdx: Int? = {
                if case .prose(let idx, _) = selectionAfter { return idx }
                return nil
            }()
            let shouldCoalesce = isTypingUndoGroupOpen
                && currentBlockIdx != nil
                && currentBlockIdx == lastTypingUndoBlockIndex
                && (now - lastTypingUndoTime) <= typingUndoCoalesceInterval
            if !shouldCoalesce {
                closeOpenTypingUndoGroupIfNeeded()
                undoManager.beginUndoGrouping()
                isTypingUndoGroupOpen = true
                lastTypingUndoBlockIndex = currentBlockIdx
            }
            lastTypingUndoTime = now
            undoManager.registerUndo(withTarget: self) { target in
                target.applyUndoStep(
                    inverseRange: inverseRange,
                    expectedBody: newBody,
                    replacement: originalSlice,
                    selectionToRestore: selectionBefore,
                    selectionBeforeUndo: selectionAfter,
                    actionName: actionName
                )
            }
            if let actionName, !actionName.isEmpty {
                undoManager.setActionName(actionName)
            }
        }
    }

    private func applyUndoStep(
        inverseRange: NSRange,
        expectedBody: String,
        replacement: String,
        selectionToRestore: UndoSelection,
        selectionBeforeUndo: UndoSelection,
        actionName: String?
    ) {
        guard allowsEditing else { return }
        let currentBody = persistedBody
        let shift = SourceDifference(from: expectedBody, to: currentBody)
        guard let relocated = shift.rebase(inverseRange) else { return }
        let currentNS = currentBody as NSString
        guard relocated.location >= 0, NSMaxRange(relocated) <= currentNS.length else { return }

        let restoredBody = currentNS.replacingCharacters(in: relocated, with: replacement)
        guard restoredBody != currentBody else {
            restoreSelection(selectionToRestore)
            return
        }

        let redoRange = NSRange(location: relocated.location, length: (replacement as NSString).length)
        let redoReplacement = currentNS.substring(with: relocated)

        isApplyingUndoRedo = true
        let saved = onEdit?(currentBody, restoredBody) ?? true
        isApplyingUndoRedo = false
        guard saved else { return }

        undoManager.beginUndoGrouping()
        undoManager.registerUndo(withTarget: self) { target in
            target.applyUndoStep(
                inverseRange: redoRange,
                expectedBody: restoredBody,
                replacement: redoReplacement,
                selectionToRestore: selectionBeforeUndo,
                selectionBeforeUndo: selectionToRestore,
                actionName: actionName
            )
        }
        if let actionName, !actionName.isEmpty {
            undoManager.setActionName(actionName)
        }
        undoManager.endUndoGrouping()

        persistedBody = restoredBody
        parsed = SegmentedDocumentCodec.parse(
            restoredBody,
            preservingIDsFrom: parsed.blocks,
            pluginFenceLanguages: pluginFenceLanguages
        )
        persistedDocument = parsed
        restoreSelection(selectionToRestore)
    }

    func undo() {
        guard allowsEditing else { return }
        flushPendingPersist()
        closeOpenTypingUndoGroupIfNeeded()
        guard undoManager.canUndo else { return }
        undoManager.undo()
    }

    func redo() {
        guard allowsEditing else { return }
        flushPendingPersist()
        closeOpenTypingUndoGroupIfNeeded()
        guard undoManager.canRedo else { return }
        undoManager.redo()
    }

    func schedulePersist(scope: PersistenceScope = .document) {
        if persistDebounceNanoseconds == 0 {
            persist(scope: scope)
            return
        }
        if pendingPersistScope != .document {
            pendingPersistScope = scope
        }
        pendingPersistTask?.cancel()
        let delay = persistDebounceNanoseconds
        pendingPersistTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: delay)
            guard !Task.isCancelled else { return }
            self?.flushPendingPersist()
        }
    }

    func flushPendingPersist() {
        pendingPersistTask?.cancel()
        pendingPersistTask = nil
        guard let scope = pendingPersistScope else { return }
        pendingPersistScope = nil
        persist(scope: scope)
    }

    func persist(
        scope: PersistenceScope = .document,
        undoActionName: String? = nil,
        isStructural: Bool = false,
        selectionBefore: UndoSelection? = nil,
        selectionAfter: UndoSelection? = nil
    ) {
        pendingPersistTask?.cancel()
        pendingPersistTask = nil
        let effectiveScope: PersistenceScope = (pendingPersistScope == .document || scope == .document) ? .document : .checklist
        pendingPersistScope = nil
        _ = effectiveScope

        commitParsedDocument(
            parsed, undoActionName: undoActionName, isStructural: isStructural,
            selectionBefore: selectionBefore, selectionAfter: selectionAfter
        )
    }

    @discardableResult
    private func commitParsedDocument(
        _ document: SegmentedDocument,
        undoActionName: String?,
        isStructural: Bool,
        selectionBefore: UndoSelection?,
        selectionAfter: UndoSelection?
    ) -> Bool {
        guard allowsEditing else { return false }
        let oldBody = persistedBody
        let updated = SegmentedDocumentCodec.applyingChanges(
            from: persistedDocument,
            to: document,
            in: oldBody,
            pluginFenceLanguages: pluginFenceLanguages
        )
        guard updated != oldBody else {
            pendingSelectionBeforeTyping = nil
            return true
        }
        guard onEdit?(oldBody, updated) == true else { return false }
        let beforeSel = selectionBefore ?? pendingSelectionBeforeTyping ?? captureCurrentSelection()
        let afterSel = selectionAfter ?? captureCurrentSelection()
        pendingSelectionBeforeTyping = nil

        if parsed != document { parsed = document }
        persistedBody = updated
        persistedDocument = SegmentedDocumentCodec.parse(
            updated,
            preservingIDsFrom: document.blocks,
            pluginFenceLanguages: pluginFenceLanguages
        )
        recordUndo(
            from: oldBody,
            to: updated,
            actionName: undoActionName,
            isStructural: isStructural,
            selectionBefore: beforeSel,
            selectionAfter: afterSel
        )
        return true
    }

    func updateTitle(_ value: String) {
        guard allowsEditing else { return }
        let lines = value.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
        parsed.title = lines.first.map(String.init) ?? ""
        parsed.hasLeadingTitle = true
        if lines.count > 1 {
            jumpFromTitleIntoBody(carrying: String(lines[1]))
        } else {
            schedulePersist(scope: .document)
        }
    }

    func updateProse(blockID: UUID, text: String) {
        guard allowsEditing,
              let index = parsed.blocks.firstIndex(where: { $0.id == blockID }) else { return }
        if pendingPersistScope == nil && pendingSelectionBeforeTyping == nil {
            pendingSelectionBeforeTyping = captureCurrentSelection()
        }
        parsed.blocks[index] = .prose(id: blockID, text: text)
        schedulePersist(scope: .document)
    }

    func insertExternalSnippet(_ snippet: String, undoActionName: String? = nil) {
        guard allowsEditing else { return }
        flushPendingPersist()
        insertSnippet(snippet, undoActionName: undoActionName, capturedAnchor: nil)
    }

    @discardableResult
    private func insertSnippet(
        _ markdown: String, undoActionName: String?, capturedAnchor: InsertionAnchor?
    ) -> Bool {
        let trimmed = markdown.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let blocks = SegmentedDocumentCodec.parse(trimmed, pluginFenceLanguages: pluginFenceLanguages).blocks
        return insertBlocksAtCurrentCursor(
            blocks, undoActionName: undoActionName, isStructural: undoActionName != nil,
            capturedAnchor: capturedAnchor
        )
    }

    private func resolveInsertionAnchor() -> InsertionAnchor? {
        if activeFocus == .title {
            return .startOfDocument
        }
        if let selectedBlockID {
            return .afterBlock(selectedBlockID)
        }
        if let focusedProseID {
            let selection = lastProseSelectionByBlockID[focusedProseID]
                ?? defaultProseSelection(for: focusedProseID)
            return .prose(blockID: focusedProseID, selection: selection)
        }
        if let focusedItemID, let idx = blockIndex(containing: focusedItemID) {
            return .checklistItem(blockID: parsed.blocks[idx].id, itemID: focusedItemID)
        }
        if case .table(let id) = activeFocus {
            return .afterBlock(id)
        }
        if case .linkList(let id) = activeFocus {
            return .afterBlock(id)
        }
        return lastInsertionAnchor
    }

    typealias CapturedBlockInsertion = (String, String) -> Bool

    func captureBlockInsertion() -> CapturedBlockInsertion? {
        guard allowsEditing else { return nil }
        flushPendingPersist()
        guard SegmentedDocumentCodec.applyingChanges(
            from: persistedDocument, to: parsed, in: persistedBody, pluginFenceLanguages: pluginFenceLanguages
        ) == persistedBody else { return nil }
        let sourcePath = path
        let source = parsed
        let sourceBody = persistedBody
        let anchor = resolveInsertionAnchor() ?? .atBlockIndex(source.blocks.count)
        var consumed = false
        return { [weak self] markdown, undoName in
            guard !consumed else { return false }
            consumed = true
            guard let self, self.allowsEditing, self.path == sourcePath,
                  self.parsed == source, self.persistedBody == sourceBody else {
                return false
            }
            return self.insertSnippet(markdown, undoActionName: undoName, capturedAnchor: anchor)
        }
    }

    @discardableResult
    private func insertBlocksAtCurrentCursor(
        _ blocks: [SegmentedBlock],
        undoActionName: String?,
        isStructural: Bool,
        capturedAnchor: InsertionAnchor? = nil
    ) -> Bool {
        guard allowsEditing, !blocks.isEmpty else { return false }
        var document = parsed
        let anchor = capturedAnchor ?? resolveInsertionAnchor()
        var beforeSelection = captureCurrentSelection()
        var insertedFirstIndex = document.blocks.count

        switch anchor {
        case .startOfDocument:
            beforeSelection = .title
            insertedFirstIndex = 0
            document.blocks.insert(contentsOf: blocks, at: 0)

        case .prose(let blockID, let selection):
            if let blockIndex = document.blocks.firstIndex(where: { $0.id == blockID }),
               case .prose(_, let proseText) = document.blocks[blockIndex] {
                let maxLen = (proseText as NSString).length
                let clampedLoc = max(0, min(selection.location, maxLen))
                let clampedLen = max(0, min(selection.length, maxLen - clampedLoc))
                beforeSelection = .prose(
                    blockIndex: blockIndex,
                    range: NSRange(location: clampedLoc, length: clampedLen)
                )
                let split = SegmentedDocumentCodec.splitProseForBlockInsertion(
                    proseText,
                    atUTF16Offset: clampedLoc
                )
                let cleanBefore = split.before.trimmingCharacters(in: .newlines)
                let cleanAfter = split.after.trimmingCharacters(in: .newlines)
                var replacement: [SegmentedBlock] = []
                if !cleanBefore.isEmpty {
                    replacement.append(.prose(id: blockID, text: cleanBefore))
                    insertedFirstIndex = blockIndex + 1
                    replacement.append(contentsOf: blocks)
                    if !cleanAfter.isEmpty {
                        replacement.append(.prose(text: cleanAfter))
                    }
                } else {
                    insertedFirstIndex = blockIndex
                    replacement.append(contentsOf: blocks)
                    if !cleanAfter.isEmpty {
                        replacement.append(.prose(id: blockID, text: cleanAfter))
                    }
                }
                document.blocks.replaceSubrange(blockIndex...blockIndex, with: replacement)
            } else {
                insertedFirstIndex = document.blocks.count
                document.blocks.append(contentsOf: blocks)
            }

        case .checklistItem(let blockID, let itemID):
            if let blockIndex = document.blocks.firstIndex(where: { $0.id == blockID }),
               case .checklist(_, let items) = document.blocks[blockIndex] {
                if let itemIdx = items.firstIndex(where: { $0.id == itemID }),
                   itemIdx + 1 < items.count {
                    let beforeItems = Array(items[...itemIdx])
                    let afterItems = Array(items[(itemIdx + 1)...])
                    var replacement: [SegmentedBlock] = [.checklist(id: blockID, items: beforeItems)]
                    insertedFirstIndex = blockIndex + 1
                    replacement.append(contentsOf: blocks)
                    replacement.append(.checklist(items: afterItems))
                    document.blocks.replaceSubrange(blockIndex...blockIndex, with: replacement)
                } else {
                    insertedFirstIndex = blockIndex + 1
                    document.blocks.insert(contentsOf: blocks, at: insertedFirstIndex)
                }
            } else {
                insertedFirstIndex = document.blocks.count
                document.blocks.append(contentsOf: blocks)
            }

        case .afterBlock(let blockID):
            if let blockIndex = document.blocks.firstIndex(where: { $0.id == blockID }) {
                if Self.isAtomicBlock(document.blocks[blockIndex]) {
                    beforeSelection = .selectedBlock(blockIndex: blockIndex)
                }
                insertedFirstIndex = blockIndex + 1
                document.blocks.insert(contentsOf: blocks, at: insertedFirstIndex)
            } else {
                insertedFirstIndex = document.blocks.count
                document.blocks.append(contentsOf: blocks)
            }

        case .atBlockIndex(let rawIndex):
            insertedFirstIndex = max(0, min(rawIndex, document.blocks.count))
            document.blocks.insert(contentsOf: blocks, at: insertedFirstIndex)

        case nil:
            insertedFirstIndex = document.blocks.count
            document.blocks.append(contentsOf: blocks)
        }

        if blocks.contains(where: { if case .prose = $0 { return true }; return false }) {
            Self.mergeAdjacentProseBlocks(&document.blocks)
        }

        let singleInsertedAtomic: (id: UUID, index: Int)? = {
            guard blocks.count == 1, Self.isAtomicBlock(blocks[0]),
                  let idx = document.blocks.firstIndex(where: { $0.id == blocks[0].id }) else {
                return nil
            }
            return (blocks[0].id, idx)
        }()

        let afterSelection: UndoSelection = singleInsertedAtomic.map { .selectedBlock(blockIndex: $0.index) }
            ?? captureCurrentSelection()

        guard commitParsedDocument(
            document, undoActionName: undoActionName, isStructural: isStructural,
            selectionBefore: beforeSelection, selectionAfter: afterSelection
        ) else { return false }

        if let lastInserted = blocks.last,
           document.blocks.contains(where: { $0.id == lastInserted.id }) {
            lastInsertionAnchor = .afterBlock(lastInserted.id)
        } else {
            lastInsertionAnchor = .atBlockIndex(min(insertedFirstIndex + blocks.count, document.blocks.count))
        }

        if let inserted = singleInsertedAtomic {
            selectAtomicBlock(inserted.id)
            requestScrollToBlock(inserted.id)
        }
        return true
    }

    enum AttachmentInsertionTarget {
        case atBlockIndex(Int)
        case splittingProse(blockID: UUID, before: String, after: String)
    }

    func insertAttachments(
        _ result: WorkspaceMedia.AttachmentExtractionResult,
        at target: AttachmentInsertionTarget
    ) {
        defer {
            for item in result.attachments {
                item.cleanupIfTemporary()
            }
        }
        if result.rejectedMarkdownOrDirectory {
            onAttachmentRejected?()
        }
        guard allowsEditing, let store, !result.attachments.isEmpty else { return }
        flushPendingPersist()
        let notePath = ensureNotePathForAttachment?() ?? path
        var blocks: [SegmentedBlock] = []
        for item in result.attachments {
            guard let imported = store.importAttachment(
                fromFileURL: item.fileURL,
                originalFilename: item.originalFilename,
                forNotePath: notePath
            ) else { continue }
            blocks.append(contentsOf: SegmentedDocumentCodec.parse(
                imported.markdown,
                pluginFenceLanguages: pluginFenceLanguages
            ).blocks)
        }
        guard !blocks.isEmpty else { return }
        let beforeSelection = captureCurrentSelection()

        withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
            switch target {
            case .atBlockIndex(let rawIndex):
                let insertIdx = max(0, min(rawIndex, parsed.blocks.count))
                parsed.blocks.insert(contentsOf: blocks, at: insertIdx)
            case .splittingProse(let blockID, let before, let after):
                let cleanBefore = before.trimmingCharacters(in: .newlines)
                let cleanAfter = after.trimmingCharacters(in: .newlines)
                var replacement: [SegmentedBlock] = []
                if !cleanBefore.isEmpty {
                    replacement.append(.prose(id: blockID, text: cleanBefore))
                }
                replacement.append(contentsOf: blocks)
                if !cleanAfter.isEmpty {
                    replacement.append(.prose(text: cleanAfter))
                }
                if let blockIndex = parsed.blocks.firstIndex(where: { $0.id == blockID }) {
                    parsed.blocks.replaceSubrange(blockIndex...blockIndex, with: replacement)
                } else {
                    parsed.blocks.append(contentsOf: blocks)
                }
            }
        }
        persist(
            scope: .document,
            undoActionName: blocks.count == 1 ? "Insert Attachment" : "Insert Attachments",
            isStructural: true,
            selectionBefore: beforeSelection,
            selectionAfter: captureCurrentSelection()
        )
    }

    func dismissEditing() {
        flushPendingPersist()
        commitQuickNoteIfNeeded()
        pruneEmptyChecklistItems(keeping: nil)
        pruneEmptyProseBlocks(keeping: nil)
        withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
            activeFocus = nil
            focusedItemID = nil
            rawInlineEditingItemID = nil
            focusedProseID = nil
            duePickerItemID = nil
            linkListFocusRequest = nil
        }
        onRequestActiveField?(nil)
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        onDismissKeyboard?()
    }

    private func removeEmptyProseBlock(at blockIndex: Int) {
        guard parsed.blocks.indices.contains(blockIndex),
              case .prose(let blockID, _) = parsed.blocks[blockIndex] else { return }
        let wasAnchor: Bool = {
            if case .prose(let anchorID, _) = lastInsertionAnchor {
                return anchorID == blockID
            }
            return false
        }()
        let surroundingProse: (prevID: UUID, prevLength: Int)? = {
            guard blockIndex > 0,
                  blockIndex + 1 < parsed.blocks.count,
                  case .prose(let prevID, let prevText) = parsed.blocks[blockIndex - 1],
                  case .prose(_, let nextText) = parsed.blocks[blockIndex + 1],
                  !prevText.isEmpty, !nextText.isEmpty else {
                return nil
            }
            return (prevID, (prevText as NSString).length)
        }()
        parsed.blocks.remove(at: blockIndex)
        mergeAdjacentProseBlocks()
        if wasAnchor {
            if let surrounding = surroundingProse {
                // mergeAdjacentProseBlocks joins prevText + "\n\n" + nextText;
                // offset prevLength + 1 sits on the blank separator line between them.
                let sel = NSRange(location: surrounding.prevLength + 1, length: 0)
                lastProseSelectionByBlockID[surrounding.prevID] = sel
                lastInsertionAnchor = .prose(blockID: surrounding.prevID, selection: sel)
            } else {
                lastInsertionAnchor = .atBlockIndex(blockIndex)
            }
        }
    }

    func pruneEmptyProseBlocks(keeping keptBlockID: UUID? = nil) {
        guard allowsEditing else { return }
        var idx = parsed.blocks.count - 1
        while idx >= 0 {
            if case .prose(let id, let text) = parsed.blocks[idx],
               id != keptBlockID,
               text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                removeEmptyProseBlock(at: idx)
            }
            idx -= 1
        }
    }

    func pruneEmptyChecklistItems(keeping keptItemID: UUID? = nil) {
        guard allowsEditing else { return }
        var changed = false
        var idx = parsed.blocks.count - 1
        while idx >= 0 {
            if case .checklist(let id, var items) = parsed.blocks[idx] {
                let beforeCount = items.count
                items.removeAll { item in
                    item.id != keptItemID
                        && item.linkTarget == nil
                        && item.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                }
                if items.count != beforeCount {
                    changed = true
                    if items.isEmpty {
                        let wasAnchoredHere: Bool = {
                            switch lastInsertionAnchor {
                            case .checklistItem(let anchorBlockID, _), .afterBlock(let anchorBlockID):
                                return anchorBlockID == id
                            default:
                                return false
                            }
                        }()
                        parsed.blocks.remove(at: idx)
                        mergeAdjacentProseBlocks()
                        if wasAnchoredHere {
                            lastInsertionAnchor = .atBlockIndex(idx)
                        }
                    } else {
                        parsed.blocks[idx] = .checklist(id: id, items: items)
                        if case .checklistItem(let anchorBlockID, let anchorItemID) = lastInsertionAnchor,
                           anchorBlockID == id,
                           !items.contains(where: { $0.id == anchorItemID }) {
                            lastInsertionAnchor = .afterBlock(id)
                        }
                    }
                }
            }
            idx -= 1
        }
        if changed {
            persist(scope: .checklist)
        }
    }

    func assignMentionedMember(_ member: HouseholdMember, blockIndex: Int, itemID: UUID) {
        guard allowsEditing,
              let store,
              store.roster != nil,
              blockIndex < parsed.blocks.count,
              case .checklist(_, let items) = parsed.blocks[blockIndex],
              let item = items.first(where: { $0.id == itemID }) else { return }

        let currentTitle = displayTitle(for: item)
        let stripped = currentTitle
            .replacingOccurrences(of: #"(?:^|\s)@[^\s@#]*$"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\s{2,}"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if stripped != currentTitle {
            updateItemTitle(blockIndex: blockIndex, itemID: itemID, newTitle: stripped)
        }
        guard !stripped.isEmpty else { return }
        setAssignee(member, blockIndex: blockIndex, itemID: itemID)
    }

    func setAssignee(_ member: HouseholdMember?, blockIndex: Int, itemID: UUID) {
        guard allowsEditing, let store else { return }
        let reference = store.roster.flatMap { roster in member?.reference(in: roster) }
        guard let childPath = ensureLinkedChildPath(
            blockIndex: blockIndex, itemID: itemID, assignedToReference: reference
        ), store.exists(childPath) else { return }
        let source = store.text(for: childPath)
        let document = NoteDocument(source)
        guard let updated = try? document.settingProperty(key: "assigned_to", value: reference, propertyType: .entityMember),
              updated != source else { return }
        store.edit(childPath, text: updated)
    }

    // MARK: - Frontmatter-Only Metadata & Single-Source-of-Truth Title Sync

    func resolvedChildPath(for item: SegmentedChecklistItem) -> String? {
        guard let target = item.linkTarget, !target.isEmpty else { return nil }
        let catalog = store?.pathCatalog ?? .empty
        guard let resolved = catalog.resolveNoteLink(target, from: path),
              resolved != path else { return nil }
        return resolved
    }

    func displayTitle(for item: SegmentedChecklistItem) -> String {
        if let target = item.linkTarget,
           let linked = store?.linkedNoteSummary(target, from: path) {
            return linked.title
        }
        return item.title
    }

    func dueDate(for item: SegmentedChecklistItem) -> Date? {
        guard let store, let childPath = resolvedChildPath(for: item), store.exists(childPath) else { return nil }
        let doc = NoteDocument(store.text(for: childPath))
        for prop in doc.typedProperties(registry: store.propertyRegistry) {
            if case .date(_, let d) = prop.parsed { return d }
            if case .datetime(_, let d, _) = prop.parsed { return d }
        }
        return nil
    }

    func assignedMemberReference(for item: SegmentedChecklistItem) -> String? {
        guard let store, let childPath = resolvedChildPath(for: item), store.exists(childPath) else { return nil }
        let doc = NoteDocument(store.text(for: childPath))
        for prop in doc.typedProperties(registry: store.propertyRegistry) where prop.type == .entityMember {
            let trimmed = prop.property.value.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
        }
        return nil
    }

    func notePreview(for item: SegmentedChecklistItem) -> String? {
        guard let target = item.linkTarget,
              let linked = store?.linkedNoteSummary(target, from: path) else { return nil }
        var enriched = linked
        if enriched.checklistPreview == nil {
            enriched.checklistPreview = store?.checklistPreview(forPath: linked.path)
        }
        return WorkspaceIndex.checklistPreview(for: enriched, itemTitle: displayTitle(for: item))
    }

    func createCompanionPage(title: String, initialNote: String?, dueISODate: String?) -> String? {
        guard let store else { return nil }
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanTitle.isEmpty else { return nil }

        let companionDir = store.pathCatalog.companionDirectory(forStorage: path)
        let slug = WorkspacePath.slugify(cleanTitle)
        let childPath = store.availablePath(inDirectory: companionDir, slug: slug)

        var source = "# \(cleanTitle)\n"
        if let note = initialNote?.trimmingCharacters(in: .whitespacesAndNewlines), !note.isEmpty {
            source += "\n\(note)\n"
        }
        if let dueISODate, let withDue = try? NoteDocument(source).settingProperty(key: "due", value: dueISODate, propertyType: .date) {
            source = withDue
        }

        store.edit(childPath, text: source)
        return WorkspacePath.relativeLink(from: path, to: childPath)
    }

    func sourceChecklistBlock(for itemID: UUID) -> MarkdownBlock? {
        flushPendingPersist()
        return SegmentedDocumentCodec.sourceChecklistBlock(
            in: persistedBody,
            persistedDocument: persistedDocument,
            itemID: itemID,
            pluginFenceLanguages: pluginFenceLanguages
        )
    }

    func ensureLinkedChildPath(
        blockIndex: Int,
        itemID: UUID,
        initialNote: String? = nil,
        dueISODate: String? = nil,
        assignedToReference: String? = nil
    ) -> String? {
        guard allowsEditing,
              let store,
              blockIndex < parsed.blocks.count,
              case .checklist(_, let items) = parsed.blocks[blockIndex],
              let item = items.first(where: { $0.id == itemID }) else { return nil }

        if let existing = resolvedChildPath(for: item), store.exists(existing) { return existing }
        guard initialNote != nil || dueISODate != nil || assignedToReference != nil,
              let block = sourceChecklistBlock(for: itemID), block.linkTarget == nil else { return nil }
        let parent = NoteDocument(store.text(for: path))
        guard parent.body.utf16.elementsEqual(persistedBody.utf16) else { return nil }
        let draft = PendingSubNote(parentPath: path, block: block)
        guard !draft.title.isEmpty else { return nil }
        let childPath = store.proposedSubNotePath(for: draft)
        var source = draft.initialBody
        if let initialNote {
            source += "\n\(initialNote)\n"
        }
        if let dueISODate, let updated = try? NoteDocument(source).settingProperty(key: "due", value: dueISODate, propertyType: .date) {
            source = updated
        }
        if let assignedToReference, let updated = try? NoteDocument(source).settingProperty(key: "assigned_to", value: assignedToReference, propertyType: .entityMember) {
            source = updated
        }
        store.promotePendingSubNote(parentPath: path, block: block, targetPath: childPath, initialText: source)
        if store.didFailSave(childPath) {
            onOpenLinkedTarget?(WorkspacePath.relativeLink(from: path, to: childPath))
            return nil
        }
        loadFromBody(NoteDocument(store.text(for: path)).body)
        return childPath
    }

    func commitMentionAssignmentIfNeeded(blockIndex: Int, itemID: UUID) {
        guard allowsEditing,
              let store,
              let roster = store.roster,
              blockIndex < parsed.blocks.count,
              case .checklist(_, let items) = parsed.blocks[blockIndex],
              let item = items.first(where: { $0.id == itemID }) else { return }

        if item.linkTarget != nil && resolvedChildPath(for: item) == nil { return }

        let currentTitle = displayTitle(for: item)
        guard let extracted = SegmentedDocumentCodec.extractingMemberMention(from: currentTitle, roster: roster),
              !extracted.cleanedText.isEmpty else { return }

        // First strip @mention from the item title and persist so the companion file gets the clean title
        updateItemTitle(blockIndex: blockIndex, itemID: itemID, newTitle: extracted.cleanedText)
        let ref = extracted.member.reference(in: roster)
        guard let childPath = ensureLinkedChildPath(blockIndex: blockIndex, itemID: itemID, assignedToReference: ref),
              store.exists(childPath) else { return }

        let currentSource = store.text(for: childPath)
        let childDoc = NoteDocument(currentSource)
        if let updated = try? childDoc.settingProperty(key: "assigned_to", value: ref, propertyType: .entityMember),
           updated != currentSource {
            store.edit(childPath, text: updated)
        }
    }

    func commitQuickNoteIfNeeded() {
        guard allowsEditing,
              let store,
              let itemID = focusedItemID,
              let blockIdx = blockIndex(containing: itemID) else { return }

        commitMentionAssignmentIfNeeded(blockIndex: blockIdx, itemID: itemID)

        guard blockIdx < parsed.blocks.count,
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
            let currentSource = store.text(for: childPath)
            switch SegmentedDocumentCodec.leadNoteEdit(
                in: currentSource,
                baseline: baseline.text,
                draft: trimmedNote,
                titleFallback: displayTitle(for: item)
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

    func blockIndex(containing itemID: UUID) -> Int? {
        parsed.blocks.firstIndex { block in
            if case .checklist(_, let items) = block {
                return items.contains(where: { $0.id == itemID })
            }
            return false
        }
    }

    func activateChecklistFocus(itemID: UUID, proxy: ScrollViewProxy? = nil) {
        guard allowsEditing else { return }
        if focusedItemID != itemID {
            commitQuickNoteIfNeeded()
            pruneEmptyChecklistItems(keeping: itemID)
        }
        if showsProperties {
            withAnimation(.easeOut(duration: 0.2)) {
                onHideProperties?()
            }
        }
        let entering = focusedItemID != itemID || quickNoteBaseline?.itemID != itemID
        if let blockIdx = blockIndex(containing: itemID) {
            lastInsertionAnchor = .checklistItem(blockID: parsed.blocks[blockIdx].id, itemID: itemID)
        }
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
            rawInlineEditingItemID = (childPath == nil) ? itemID : nil
            let baseline = childPath.flatMap { path in
                store.map { SegmentedDocumentCodec.extractLeadNoteText(from: $0.text(for: path)) }
            } ?? ""
            quickNoteBaseline = QuickNoteBaseline(itemID: itemID, childPath: childPath, text: baseline)
            quickNoteDraft = quickNoteConflicts[itemID] ?? baseline
        }
        if let proxy {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) {
                withAnimation(.easeOut(duration: 0.25)) {
                    proxy.scrollTo(itemID, anchor: .center)
                }
            }
        }
    }

    func sourceRange(for blockID: UUID) -> NSRange? {
        guard let index = persistedDocument.blocks.firstIndex(where: { $0.id == blockID }),
              persistedDocument.blockRanges.indices.contains(index) else { return nil }
        return persistedDocument.blockRanges[index]
    }

    func markers(for blockID: UUID) -> [LiveCollaboratorMarker] {
        guard !liveMarkers.isEmpty, let source = sourceRange(for: blockID) else { return [] }
        return liveMarkers.compactMap { marker in
            guard marker.range.lowerBound >= source.location, marker.range.lowerBound <= NSMaxRange(source) else { return nil }
            return LiveCollaboratorMarker(
                endpoint: marker.endpoint,
                name: marker.name,
                editing: marker.editing,
                range: (marker.range.lowerBound - source.location)..<(min(NSMaxRange(source), marker.range.upperBound) - source.location),
                showNameUntil: marker.showNameUntil
            )
        }
    }

    func highlights(for blockID: UUID) -> [AuthoredRange] {
        guard !liveHighlights.isEmpty, let source = sourceRange(for: blockID) else { return [] }
        return liveHighlights.compactMap { highlight in
            let lower = max(source.location, highlight.range.lowerBound)
            let upper = min(NSMaxRange(source), highlight.range.upperBound)
            guard lower < upper else { return nil }
            return AuthoredRange(author: highlight.author, range: (lower - source.location)..<(upper - source.location))
        }
    }

    func jumpFromTitleIntoBody(carrying remainder: String) {
        guard allowsEditing else { return }
        if let first = parsed.blocks.first, case .prose(let firstID, let existing) = first {
            if !remainder.isEmpty {
                let updated = existing.isEmpty ? remainder : "\(remainder)\n\(existing)"
                parsed.blocks[0] = .prose(id: firstID, text: updated)
            }
            persist(scope: .document)
            focusProseBlock(firstID)
        } else {
            let newID = UUID()
            parsed.blocks.insert(.prose(id: newID, text: remainder), at: 0)
            persist(scope: .document)
            focusProseBlock(newID)
        }
    }

    func focusProseBlock(_ blockID: UUID, at offset: Int? = nil) {
        proseFocusOffset = offset
        proseFocusSelection = offset.map { NSRange(location: $0, length: 0) }
        let resolvedSelection = proseFocusSelection ?? defaultProseSelection(for: blockID)
        lastProseSelectionByBlockID[blockID] = resolvedSelection
        lastInsertionAnchor = .prose(blockID: blockID, selection: resolvedSelection)
        focusedItemID = nil
        onRequestActiveField?(nil)
        activeFocus = .prose(blockID)
        focusedProseID = blockID
        proseFocusTokens[blockID, default: 0] += 1
    }

    func focusProseBlock(_ blockID: UUID, selection: NSRange) {
        proseFocusOffset = selection.location
        proseFocusSelection = selection
        lastProseSelectionByBlockID[blockID] = selection
        lastInsertionAnchor = .prose(blockID: blockID, selection: selection)
        focusedItemID = nil
        onRequestActiveField?(nil)
        activeFocus = .prose(blockID)
        focusedProseID = blockID
        proseFocusTokens[blockID, default: 0] += 1
    }

    func selectAtomicBlock(_ blockID: UUID) {
        guard allowsEditing,
              let block = parsed.blocks.first(where: { $0.id == blockID }),
              Self.isAtomicBlock(block) else { return }
        flushPendingPersist()
        commitQuickNoteIfNeeded()
        isTransitioningToSelectedBlock = true
        lastInsertionAnchor = .afterBlock(blockID)
        activeFocus = .selectedBlock(blockID)
        focusedProseID = nil
        focusedItemID = nil
        onRequestActiveField?(nil)
        responderFocusToken &+= 1
        DispatchQueue.main.async { [weak self] in
            self?.isTransitioningToSelectedBlock = false
        }
    }

    func clearSelectedBlock() {
        guard selectedBlockID != nil else { return }
        activeFocus = nil
    }

    func deleteSelectedBlock() -> Bool {
        guard let blockID = selectedBlockID else { return false }
        return deleteAtomicBlock(blockID: blockID)
    }

    @discardableResult
    func deleteAtomicBlock(blockID: UUID) -> Bool {
        guard allowsEditing,
              let blockIndex = parsed.blocks.firstIndex(where: { $0.id == blockID }),
              Self.isAtomicBlock(parsed.blocks[blockIndex]) else { return false }
        flushPendingPersist()

        let block = parsed.blocks[blockIndex]
        let actionName: String
        switch block {
        case .attachment: actionName = "Delete Attachment"
        case .cards: actionName = "Delete Cards"
        case .inlineView: actionName = "Delete View"
        case .kanbanColumn: actionName = "Delete Kanban Column"
        case .mermaid: actionName = "Delete Diagram"
        case .pluginBlock: actionName = "Delete Block"
        default: actionName = "Delete Block"
        }

        let beforeSelection: UndoSelection = .selectedBlock(blockIndex: blockIndex)
        let hadPrevProse: (id: UUID, length: Int)? = {
            guard blockIndex > 0, case .prose(let prevID, let prevText) = parsed.blocks[blockIndex - 1] else { return nil }
            return (prevID, (prevText as NSString).length)
        }()
        let hadNextProse: Bool = {
            guard blockIndex + 1 < parsed.blocks.count, case .prose = parsed.blocks[blockIndex + 1] else { return false }
            return true
        }()

        parsed.blocks.remove(at: blockIndex)

        let afterSelection: UndoSelection
        if let prev = hadPrevProse, hadNextProse {
            mergeAdjacentProseBlocks()
            afterSelection = .prose(blockIndex: blockIndex - 1, range: NSRange(location: prev.length, length: 0))
            persist(
                scope: .document,
                undoActionName: actionName,
                isStructural: true,
                selectionBefore: beforeSelection,
                selectionAfter: afterSelection
            )
            focusProseBlock(prev.id, at: prev.length)
        } else if blockIndex < parsed.blocks.count, case .prose(let nextID, _) = parsed.blocks[blockIndex] {
            afterSelection = .prose(blockIndex: blockIndex, range: NSRange(location: 0, length: 0))
            persist(
                scope: .document,
                undoActionName: actionName,
                isStructural: true,
                selectionBefore: beforeSelection,
                selectionAfter: afterSelection
            )
            focusProseBlock(nextID, at: 0)
        } else if let prev = hadPrevProse {
            afterSelection = .prose(blockIndex: blockIndex - 1, range: NSRange(location: prev.length, length: 0))
            persist(
                scope: .document,
                undoActionName: actionName,
                isStructural: true,
                selectionBefore: beforeSelection,
                selectionAfter: afterSelection
            )
            focusProseBlock(prev.id, at: prev.length)
        } else if !parsed.blocks.isEmpty {
            // Avoid silently arming an adjacent atomic block (e.g. [imageA, imageB]) for accidental deletion.
            let gapID = UUID()
            let insertIdx = min(blockIndex, parsed.blocks.count)
            parsed.blocks.insert(.prose(id: gapID, text: ""), at: insertIdx)
            afterSelection = .prose(blockIndex: insertIdx, range: NSRange(location: 0, length: 0))
            persist(
                scope: .document,
                undoActionName: actionName,
                isStructural: true,
                selectionBefore: beforeSelection,
                selectionAfter: afterSelection
            )
            focusProseBlock(gapID, at: 0)
        } else {
            activeFocus = nil
            focusedProseID = nil
            focusedItemID = nil
            afterSelection = .none
            persist(
                scope: .document,
                undoActionName: actionName,
                isStructural: true,
                selectionBefore: beforeSelection,
                selectionAfter: afterSelection
            )
            responderFocusToken &+= 1
        }
        return true
    }

    func moveFocusFromSelectedBlock(direction: Int) -> Bool {
        guard allowsEditing,
              let blockID = selectedBlockID,
              let blockIndex = parsed.blocks.firstIndex(where: { $0.id == blockID }) else { return false }
        if direction < 0 {
            if blockIndex == 0 {
                activeFocus = .title
                focusedProseID = nil
                focusedItemID = nil
                onRequestActiveField?(.title)
                return true
            }
            focusEndOfBlock(at: blockIndex - 1)
            return true
        } else if direction > 0 {
            let nextIdx = blockIndex + 1
            if nextIdx < parsed.blocks.count {
                focusStartOfBlock(at: nextIdx)
                return true
            }
            let newID = UUID()
            parsed.blocks.append(.prose(id: newID, text: ""))
            persist(scope: .document)
            focusProseBlock(newID, at: 0)
            return true
        }
        return false
    }

    func insertProseAfterSelectedBlock() -> Bool {
        guard allowsEditing,
              let blockID = selectedBlockID,
              let blockIndex = parsed.blocks.firstIndex(where: { $0.id == blockID }) else { return false }
        let nextIdx = blockIndex + 1
        if nextIdx < parsed.blocks.count, case .prose(let nextID, _) = parsed.blocks[nextIdx] {
            focusProseBlock(nextID, at: 0)
            return true
        }
        let newID = UUID()
        parsed.blocks.insert(.prose(id: newID, text: ""), at: nextIdx)
        persist(scope: .document)
        focusProseBlock(newID, at: 0)
        return true
    }

    func focusStartOfBlock(at index: Int) {
        guard index >= 0, index < parsed.blocks.count else {
            let newID = UUID()
            parsed.blocks.append(.prose(id: newID, text: ""))
            persist(scope: .document)
            focusProseBlock(newID, at: 0)
            return
        }
        switch parsed.blocks[index] {
        case .prose(let id, _):
            focusProseBlock(id, at: 0)
        case .checklist(_, let items):
            if let first = items.first {
                focusChecklistItem(first.id)
            } else {
                focusStartOfBlock(at: index + 1)
            }
        case .linkList(let listID, let items):
            if allowsEditing, let first = visibleLinkListItems(in: items).first {
                focusLinkList(blockID: listID, target: .item(first.id))
            } else {
                focusStartOfBlock(at: index + 1)
            }
        case .attachment(let id, _, _), .cards(let id, _, _), .inlineView(let id, _, _), .kanbanColumn(let id, _, _), .mermaid(let id, _, _), .pluginBlock(let id, _, _, _):
            selectAtomicBlock(id)
        case .table:
            focusStartOfBlock(at: index + 1)
        }
    }

    func focusChecklistItem(_ itemID: UUID) {
        if let blockIdx = blockIndex(containing: itemID) {
            lastInsertionAnchor = .checklistItem(blockID: parsed.blocks[blockIdx].id, itemID: itemID)
        }
        focusedProseID = nil
        focusedItemID = itemID
        onRequestActiveField?(.checklistItem(itemID))
        itemFocusTokens[itemID, default: 0] += 1
    }

    func visibleLinkListItems(in items: [SegmentedLinkListItem]) -> [SegmentedLinkListItem] {
        guard let store else { return items }
        return items.filter { item in
            guard let resolved = store.linkedNoteSummary(item.target, from: path) else {
                return true
            }
            return !resolved.isArchived
        }
    }

    func focusLinkList(blockID: UUID, target: LinkListFocusTarget) {
        guard allowsEditing else { return }
        lastInsertionAnchor = .afterBlock(blockID)
        focusedProseID = nil
        focusedItemID = nil
        onRequestActiveField?(nil)
        activeFocus = .linkList(blockID)
        linkListFocusCounter += 1
        linkListFocusRequest = LinkListFocusRequest(
            blockID: blockID,
            target: target,
            token: linkListFocusCounter
        )
    }

    func moveFocusOutOfLinkList(blockID: UUID, delta: Int) -> Bool {
        guard allowsEditing,
              let blockIndex = parsed.blocks.firstIndex(where: { $0.id == blockID }) else { return false }
        if activeFocus == .linkList(blockID) {
            activeFocus = nil
        }
        if delta < 0 {
            if blockIndex == 0 {
                focusedProseID = nil
                focusedItemID = nil
                onRequestActiveField?(.title)
                return true
            }
            focusEndOfBlock(at: blockIndex - 1)
            return true
        } else if delta > 0 {
            var nextIdx = blockIndex + 1
            while nextIdx < parsed.blocks.count {
                switch parsed.blocks[nextIdx] {
                case .prose(let id, _):
                    focusProseBlock(id, at: 0)
                    return true
                case .checklist(_, let items):
                    if let first = items.first {
                        focusChecklistItem(first.id)
                        return true
                    }
                    nextIdx += 1
                case .linkList(let nextListID, let items):
                    if let first = visibleLinkListItems(in: items).first {
                        focusLinkList(blockID: nextListID, target: .item(first.id))
                        return true
                    }
                    nextIdx += 1
                case .attachment, .table, .cards, .inlineView, .kanbanColumn, .mermaid, .pluginBlock:
                    nextIdx += 1
                }
            }
            let newID = UUID()
            parsed.blocks.append(.prose(id: newID, text: ""))
            persist(scope: .document)
            focusProseBlock(newID, at: 0)
            return true
        }
        return false
    }

    func focusEndOfBlock(at index: Int) {
        guard index >= 0, index < parsed.blocks.count else {
            focusedItemID = nil
            focusedProseID = nil
            onRequestActiveField?(.title)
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
        case .linkList(let listID, let items):
            if allowsEditing,
               let last = visibleLinkListItems(in: items).last {
                focusLinkList(blockID: listID, target: .item(last.id))
            } else {
                focusEndOfBlock(at: index - 1)
            }
        case .attachment(let id, _, _), .cards(let id, _, _), .inlineView(let id, _, _), .kanbanColumn(let id, _, _), .mermaid(let id, _, _), .pluginBlock(let id, _, _, _):
            selectAtomicBlock(id)
        case .table:
            focusEndOfBlock(at: index - 1)
        }
    }

    private func mergeAdjacentProseBlocks() {
        Self.mergeAdjacentProseBlocks(&parsed.blocks)
    }

    private static func mergeAdjacentProseBlocks(_ blocks: inout [SegmentedBlock]) {
        var i = 0
        while i + 1 < blocks.count {
            if case .prose(let idA, let textA) = blocks[i],
               case .prose(_, let textB) = blocks[i + 1] {
                let merged = textA.isEmpty ? textB : (textB.isEmpty ? textA : "\(textA)\n\n\(textB)")
                blocks[i] = .prose(id: idA, text: merged)
                blocks.remove(at: i + 1)
            } else {
                i += 1
            }
        }
    }

    func resegmentAfterProseBlur(blockID: UUID) {
        flushPendingPersist()
        guard let blockIndex = parsed.blocks.firstIndex(where: { $0.id == blockID }),
              case .prose(_, let text) = parsed.blocks[blockIndex] else { return }
        let expectedBody = SegmentedDocumentCodec.applyingChanges(
            from: persistedDocument,
            to: parsed,
            in: persistedBody,
            pluginFenceLanguages: pluginFenceLanguages
        )
        // Only reload from persistedBody when persistence actually succeeded (don't wipe unsaved edits on failure).
        guard expectedBody == persistedBody else { return }

        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            if isTransitioningToSelectedBlock || selectedBlockID != nil {
                return
            }
            removeEmptyProseBlock(at: blockIndex)
            return
        }

        let fenceLanguages = pluginFenceLanguages
        let reparsed = SegmentedDocumentCodec.parse(text, pluginFenceLanguages: fenceLanguages).blocks
        let promotedWidget = reparsed.contains { block in
            switch block {
            case .prose: return false
            default: return true
            }
        }
        if promotedWidget {
            let wasAnchoredHere: Bool = {
                if case .prose(let anchorID, _) = lastInsertionAnchor {
                    return anchorID == blockID
                }
                return false
            }()
            parsed = SegmentedDocumentCodec.parse(
                persistedBody,
                preservingIDsFrom: parsed.blocks,
                pluginFenceLanguages: fenceLanguages
            )
            persistedDocument = parsed
            if wasAnchoredHere && !parsed.blocks.contains(where: { $0.id == blockID }) {
                lastInsertionAnchor = .atBlockIndex(min(blockIndex + 1, parsed.blocks.count))
            }
        } else {
            mergeAdjacentProseBlocks()
        }
    }

    func moveFocusAcrossBlocks(fromProseID blockID: UUID, delta: Int) -> Bool {
        guard allowsEditing,
              let blockIndex = parsed.blocks.firstIndex(where: { $0.id == blockID }) else { return false }
        if delta < 0 {
            if blockIndex == 0 {
                focusedProseID = nil
                onRequestActiveField?(.title)
                return true
            }
            focusEndOfBlock(at: blockIndex - 1)
            return true
        } else if delta > 0 {
            var nextIdx = blockIndex + 1
            while nextIdx < parsed.blocks.count {
                switch parsed.blocks[nextIdx] {
                case .prose(let id, _):
                    focusProseBlock(id, at: 0)
                    return true
                case .checklist(_, let items):
                    if let first = items.first {
                        focusChecklistItem(first.id)
                        return true
                    }
                    nextIdx += 1
                case .linkList(let listID, let items):
                    if let first = visibleLinkListItems(in: items).first {
                        focusLinkList(blockID: listID, target: .item(first.id))
                        return true
                    }
                    nextIdx += 1
                case .attachment(let id, _, _), .cards(let id, _, _), .inlineView(let id, _, _), .kanbanColumn(let id, _, _), .mermaid(let id, _, _), .pluginBlock(let id, _, _, _):
                    selectAtomicBlock(id)
                    return true
                case .table:
                    nextIdx += 1
                }
            }
            // If we stepped over a trailing widget (so there's no prose below), create a trailing prose block.
            if blockIndex < parsed.blocks.count - 1 {
                let newID = UUID()
                parsed.blocks.append(.prose(id: newID, text: ""))
                persist(scope: .document)
                focusProseBlock(newID, at: 0)
                return true
            }
            return false
        }
        return false
    }

    func handleProseBackspaceAtStart(blockID: UUID) -> Bool {
        guard let blockIndex = parsed.blocks.firstIndex(where: { $0.id == blockID }) else { return false }
        return handleProseBackspaceAtStart(blockIndex: blockIndex)
    }

    func handleProseBackspaceAtStart(blockIndex: Int) -> Bool {
        guard allowsEditing,
              blockIndex < parsed.blocks.count,
              case .prose(_, let text) = parsed.blocks[blockIndex] else { return false }

        let isEmpty = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if blockIndex == 0 {
            if isEmpty {
                parsed.blocks.remove(at: 0)
                persist(scope: .document)
                focusedProseID = nil
                onRequestActiveField?(.title)
                return true
            }
            return false
        }

        if case .prose(let prevID, let prevText) = parsed.blocks[blockIndex - 1] {
            let beforeSel = UndoSelection.prose(blockIndex: blockIndex, range: NSRange(location: 0, length: 0))
            let joinOffset = (prevText as NSString).length
            let merged = isEmpty ? prevText : (prevText.isEmpty ? text : "\(prevText)\n\(text)")
            parsed.blocks[blockIndex - 1] = .prose(id: prevID, text: merged)
            parsed.blocks.remove(at: blockIndex)
            mergeAdjacentProseBlocks()
            persist(
                scope: .document,
                undoActionName: "Delete",
                isStructural: true,
                selectionBefore: beforeSel,
                selectionAfter: .prose(blockIndex: blockIndex - 1, range: NSRange(location: joinOffset, length: 0))
            )
            focusProseBlock(prevID, at: joinOffset)
            return true
        }

        // Two-step atomic block deletion: first Backspace selects the preceding atomic block instead of deleting it.
        if Self.isAtomicBlock(parsed.blocks[blockIndex - 1]) {
            selectAtomicBlock(parsed.blocks[blockIndex - 1].id)
            return true
        }

        if isEmpty {
            parsed.blocks.remove(at: blockIndex)
            mergeAdjacentProseBlocks()
            persist(scope: .document, undoActionName: "Delete", isStructural: true)
            focusEndOfBlock(at: min(blockIndex - 1, parsed.blocks.count - 1))
            return true
        }

        focusEndOfBlock(at: blockIndex - 1)
        return true
    }

    func handleProseForwardDeleteAtEnd(blockID: UUID) -> Bool {
        guard allowsEditing,
              let blockIndex = parsed.blocks.firstIndex(where: { $0.id == blockID }),
              case .prose(_, let text) = parsed.blocks[blockIndex] else { return false }
        let nextIndex = blockIndex + 1
        if nextIndex < parsed.blocks.count {
            if Self.isAtomicBlock(parsed.blocks[nextIndex]) {
                selectAtomicBlock(parsed.blocks[nextIndex].id)
                return true
            }
            if case .prose(_, let nextText) = parsed.blocks[nextIndex] {
                let joinOffset = (text as NSString).length
                let beforeSel = UndoSelection.prose(blockIndex: blockIndex, range: NSRange(location: joinOffset, length: 0))
                let merged = text.isEmpty ? nextText : (nextText.isEmpty ? text : "\(text)\n\(nextText)")
                parsed.blocks[blockIndex] = .prose(id: blockID, text: merged)
                parsed.blocks.remove(at: nextIndex)
                mergeAdjacentProseBlocks()
                persist(
                    scope: .document,
                    undoActionName: "Delete",
                    isStructural: true,
                    selectionBefore: beforeSel,
                    selectionAfter: beforeSel
                )
                focusProseBlock(blockID, at: joinOffset)
                return true
            }
        }
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return handleProseForwardDeleteWhenEmpty(blockIndex: blockIndex)
        }
        return false
    }

    func handleProseForwardDeleteWhenEmpty(blockID: UUID) -> Bool {
        guard let blockIndex = parsed.blocks.firstIndex(where: { $0.id == blockID }) else { return false }
        return handleProseForwardDeleteWhenEmpty(blockIndex: blockIndex)
    }

    func handleProseForwardDeleteWhenEmpty(blockIndex: Int) -> Bool {
        guard allowsEditing,
              blockIndex < parsed.blocks.count,
              case .prose(_, let text) = parsed.blocks[blockIndex],
              text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }

        parsed.blocks.remove(at: blockIndex)
        mergeAdjacentProseBlocks()
        persist(scope: .document)
        focusedProseID = nil
        if blockIndex < parsed.blocks.count {
            switch parsed.blocks[blockIndex] {
            case .prose(let id, _):
                focusProseBlock(id, at: 0)
            case .checklist(_, let items):
                if let first = items.first {
                    focusChecklistItem(first.id)
                } else {
                    focusEndOfBlock(at: blockIndex - 1)
                }
            case .attachment, .linkList, .table, .cards, .inlineView, .kanbanColumn, .mermaid, .pluginBlock:
                focusEndOfBlock(at: blockIndex - 1)
            }
        } else {
            focusEndOfBlock(at: blockIndex - 1)
        }
        return true
    }

    func handleChecklistBackspaceWhenEmpty(blockIndex: Int, itemID: UUID, proxy: ScrollViewProxy? = nil) {
        guard allowsEditing,
              blockIndex < parsed.blocks.count,
              case .checklist(let id, var items) = parsed.blocks[blockIndex],
              let idx = items.firstIndex(where: { $0.id == itemID }) else { return }

        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        items.remove(at: idx)

        if idx > 0 {
            let prevID = items[idx - 1].id
            withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                parsed.blocks[blockIndex] = .checklist(id: id, items: items)
            }
            persist(scope: .checklist)
            activateChecklistFocus(itemID: prevID, proxy: proxy)
            focusChecklistItem(prevID)
        } else {
            withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                if items.isEmpty {
                    parsed.blocks.remove(at: blockIndex)
                    mergeAdjacentProseBlocks()
                } else {
                    parsed.blocks[blockIndex] = .checklist(id: id, items: items)
                }
            }
            persist(scope: .checklist)
            if allowsEditing {
                focusEndOfBlock(at: blockIndex - 1)
            } else {
                dismissEditing()
            }
        }
    }

    func handleBottomCanvasTap() {
        guard allowsEditing else {
            if focusedItemID != nil {
                dismissEditing()
            }
            return
        }
        if focusedItemID != nil {
            commitQuickNoteIfNeeded()
            withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                focusedItemID = nil
            }
            onRequestActiveField?(nil)
        }
        if case .prose(let lastID, let lastText) = parsed.blocks.last {
            let lastLen = (lastText as NSString).length
            if let lastFence = SegmentedDocumentCodec.fencedCodeBlocks(in: lastText).last,
               lastFence.isClosed,
               NSMaxRange(lastFence.fullRange) == lastLen {
                let updated = lastText + "\n"
                parsed.blocks[parsed.blocks.count - 1] = .prose(id: lastID, text: updated)
                persist(scope: .document)
                focusProseBlock(lastID, at: (updated as NSString).length)
            } else {
                focusProseBlock(lastID, at: lastLen)
            }
        } else {
            let newID = UUID()
            parsed.blocks.append(.prose(id: newID, text: ""))
            persist(scope: .document)
            focusProseBlock(newID)
        }
    }

    // MARK: - Unified Editor Action System

    /// True when prose formatting commands (e.g. Toggle Bold) have either a live focused prose
    /// block or a restorable prose selection snapshot (e.g. while the Command Palette is open).
    var canPerformProseFormatting: Bool {
        guard allowsEditing else { return false }
        if focusedItemID != nil { return false }
        if focusedProseID != nil { return true }
        if case .prose(let blockID, _) = lastInsertionAnchor {
            return hasProseBlock(id: blockID)
        }
        return false
    }

    private func hasProseBlock(id: UUID) -> Bool {
        parsed.blocks.contains { block in
            if case .prose(let blockID, _) = block {
                return blockID == id
            }
            return false
        }
    }

    /// Restores the last active prose block + selection (or checklist item) if focus was
    /// temporarily stolen by a modal overlay such as the Command Palette.
    private func restoreLastEditableFocusIfNeeded() {
        guard focusedProseID == nil, focusedItemID == nil else { return }
        switch lastInsertionAnchor {
        case .prose(let blockID, let selection) where hasProseBlock(id: blockID):
            focusProseBlock(blockID, selection: selection)
        case .checklistItem(_, let itemID) where blockIndex(containing: itemID) != nil:
            focusedItemID = itemID
            activeFocus = .checklistItem(itemID)
        default:
            break
        }
    }

    @discardableResult
    func performEditorCommand(_ action: EditorCommandAction) -> Bool {
        guard allowsEditing else { return false }
        switch action {
        case .attach(let attachmentAction):
            guard let onAttach else { return false }
            onAttach(attachmentAction)
            return true
        case .heading(let level):
            restoreLastEditableFocusIfNeeded()
            applyHeading(level)
            return true
        case .toggleBold:
            restoreLastEditableFocusIfNeeded()
            guard focusedProseID != nil else { return false }
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            proseAction = .toggleBold
            return true
        case .toggleChecklist:
            restoreLastEditableFocusIfNeeded()
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            toggleChecklistMode()
            return true
        case .toggleBullet:
            restoreLastEditableFocusIfNeeded()
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            if isInChecklist {
                breakOutOfChecklistIntoProse(asBullet: true)
            } else if focusedProseID != nil {
                proseAction = .toggleBullet
            } else {
                let newID = UUID()
                parsed.blocks.append(.prose(id: newID, text: "- "))
                persist(scope: .document)
                focusProseBlock(newID)
            }
            return true
        case .createPageFromSelection:
            restoreLastEditableFocusIfNeeded()
            guard focusedItemID != nil || focusedProseID != nil else { return false }
            createPageFromCurrentContext()
            return true
        }
    }

    // MARK: - Toolbar Actions

    func applyHeading(_ level: SegmentedHeadingLevel) {
        guard allowsEditing else { return }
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
            persist(scope: .document)
            focusProseBlock(newID)
        }
    }

    func toggleChecklistMode() {
        guard allowsEditing else { return }
        if isInChecklist {
            breakOutOfChecklistIntoProse()
        } else if focusedProseID != nil {
            proseAction = .convertLineToChecklist
        } else {
            // Reuse trailing empty checklist item instead of stacking blank rows
            if case .checklist(_, let items) = parsed.blocks.last,
               let existingEmpty = items.last,
               existingEmpty.linkTarget == nil,
               existingEmpty.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                focusedItemID = existingEmpty.id
                quickNoteDraft = ""
                onRequestActiveField?(.checklistItem(existingEmpty.id))
                itemFocusTokens[existingEmpty.id, default: 0] += 1
                return
            }
            let newItem = SegmentedChecklistItem(isChecked: false, title: "")
            withAnimation(.spring(response: 0.28, dampingFraction: 0.82)) {
                if case .checklist(let id, var items) = parsed.blocks.last {
                    items.append(newItem)
                    parsed.blocks[parsed.blocks.count - 1] = .checklist(id: id, items: items)
                } else {
                    parsed.blocks.append(.checklist(items: [newItem]))
                }
                focusedItemID = newItem.id
                quickNoteBaseline = QuickNoteBaseline(itemID: newItem.id, childPath: nil, text: "")
                quickNoteDraft = ""
                itemFocusTokens[newItem.id, default: 0] += 1
            }
            onRequestActiveField?(.checklistItem(newItem.id))
            persist(scope: .document)
        }
    }

    func breakOutOfChecklistIntoProse(heading: SegmentedHeadingLevel? = nil, asBullet: Bool = false) {
        guard allowsEditing else { return }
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
        persist(scope: .document)
        focusProseBlock(newProseID)
    }

    func createPageFromCurrentContext() {
        if let itemID = focusedItemID, let blockIdx = blockIndex(containing: itemID) {
            openOrCreateItemPage(blockIndex: blockIdx, itemID: itemID)
        } else if focusedProseID != nil, allowsEditing {
            proseAction = .createPageFromSelection
        }
    }

    // MARK: - Prose -> Checklist Spawn

    func spawnChecklistFromProse(blockIndex: Int, before: String, initialTitle: String, after: String) {
        guard allowsEditing, blockIndex < parsed.blocks.count else { return }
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
            itemFocusTokens[newItem.id, default: 0] += 1
        }
        onRequestActiveField?(.checklistItem(newItem.id))
        persist(scope: .document)
    }

    // MARK: - Checklist Operations

    private func mutateChecklist(blockIndex: Int, _ body: (inout [SegmentedChecklistItem]) -> Void) {
        guard allowsEditing,
              blockIndex < parsed.blocks.count,
              case .checklist(let id, var items) = parsed.blocks[blockIndex] else { return }
        body(&items)
        if items.isEmpty {
            parsed.blocks.remove(at: blockIndex)
            mergeAdjacentProseBlocks()
        } else {
            parsed.blocks[blockIndex] = .checklist(id: id, items: items)
        }
        persist(scope: .checklist)
    }

    func toggleItem(blockIndex: Int, itemID: UUID) {
        guard allowsEditing, parsed.blocks.indices.contains(blockIndex) else { return }
        flushPendingPersist()
        if let sorted = SegmentedDocumentCodec.togglingAndSortingChecklist(
            in: persistedBody,
            persistedDocument: persistedDocument,
            itemID: itemID,
            pluginFenceLanguages: pluginFenceLanguages
        ), onEdit?(persistedBody, sorted) == true {
            withAnimation(.spring(response: 0.28, dampingFraction: 0.84)) {
                loadFromBody(sorted)
            }
            return
        }
        guard case .checklist(let id, var items) = parsed.blocks[blockIndex],
              let index = items.firstIndex(where: { $0.id == itemID }) else { return }
        items[index].isChecked.toggle()
        parsed.blocks[blockIndex] = .checklist(id: id, items: items)
        persist(scope: .checklist)
    }

    func updateItemTitle(blockIndex: Int, itemID: UUID, newTitle: String) {
        guard allowsEditing,
              blockIndex < parsed.blocks.count,
              case .checklist(let id, var items) = parsed.blocks[blockIndex],
              let idx = items.firstIndex(where: { $0.id == itemID }) else { return }

        let existing = items[idx]
        let hasRawLinkDelimiters = newTitle.contains("](") || newTitle.contains("[[")
        if rawInlineEditingItemID != itemID,
           !hasRawLinkDelimiters,
           let store,
           let childPath = resolvedChildPath(for: existing),
           store.exists(childPath) {
            let currentSource = store.text(for: childPath)
            let updatedSource = SegmentedDocumentCodec.updatingLeadingTitle(in: currentSource, to: newTitle)
            store.edit(childPath, text: updatedSource)
            items[idx].title = newTitle
            parsed.blocks[blockIndex] = .checklist(id: id, items: items)
            if !items[idx].usesWikilink {
                persist(scope: .checklist)
            }
        } else {
            rawInlineEditingItemID = itemID
            let sanitized = newTitle
                .replacingOccurrences(of: "\r\n", with: " ")
                .replacingOccurrences(of: "\n", with: " ")
                .replacingOccurrences(of: "\r", with: " ")
            if var reparsed = SegmentedDocumentCodec.parseChecklistLine("- [ ] " + sanitized) {
                reparsed.id = existing.id
                reparsed.isChecked = existing.isChecked
                reparsed.indentLevel = existing.indentLevel
                items[idx] = reparsed
            } else {
                items[idx].title = sanitized
                items[idx].linkTarget = nil
                items[idx].wikilinkAlias = nil
                items[idx].usesBareFileLink = false
                items[idx].usesWikilink = true
            }
            parsed.blocks[blockIndex] = .checklist(id: id, items: items)
            schedulePersist(scope: .checklist)
        }
    }

    func handleChecklistReturn(blockIndex: Int, itemID: UUID) {
        guard allowsEditing else { return }
        commitQuickNoteIfNeeded()
        guard blockIndex < parsed.blocks.count,
              case .checklist(let id, var items) = parsed.blocks[blockIndex],
              let idx = items.firstIndex(where: { $0.id == itemID }) else { return }

        if displayTitle(for: items[idx]).trimmingCharacters(in: .whitespaces).isEmpty {
            if allowsEditing {
                breakOutOfChecklistIntoProse()
            } else {
                items.remove(at: idx)
                withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                    if items.isEmpty {
                        parsed.blocks.remove(at: blockIndex)
                        mergeAdjacentProseBlocks()
                    } else {
                        parsed.blocks[blockIndex] = .checklist(id: id, items: items)
                    }
                }
                persist(scope: .checklist)
                dismissEditing()
            }
            return
        }

        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        let next = SegmentedChecklistItem(isChecked: false, title: "", indentLevel: items[idx].indentLevel)
        withAnimation(.spring(response: 0.28, dampingFraction: 0.82)) {
            items.insert(next, at: idx + 1)
            parsed.blocks[blockIndex] = .checklist(id: id, items: items)
            focusedItemID = next.id
            rawInlineEditingItemID = next.id
            quickNoteBaseline = QuickNoteBaseline(itemID: next.id, childPath: nil, text: "")
            quickNoteDraft = ""
            itemFocusTokens[next.id, default: 0] += 1
        }
        onRequestActiveField?(.checklistItem(next.id))
        persist(scope: .checklist)
    }

    func setDueDate(blockIndex: Int, itemID: UUID, date: Date?) {
        guard allowsEditing else { return }
        UISelectionFeedbackGenerator().selectionChanged()
        let iso = date.map { NoteDocument.formatISODate($0) }

        guard let store,
              let childPath = ensureLinkedChildPath(blockIndex: blockIndex, itemID: itemID, dueISODate: iso),
              store.exists(childPath) else { return }

        let currentSource = store.text(for: childPath)
        let childDoc = NoteDocument(currentSource)
        if let updated = try? childDoc.settingProperty(key: "due", value: iso, propertyType: .date) {
            store.edit(childPath, text: updated)
        }
    }

    func indentItem(blockIndex: Int, itemID: UUID, delta: Int) {
        UISelectionFeedbackGenerator().selectionChanged()
        mutateChecklist(blockIndex: blockIndex) { items in
            guard let idx = items.firstIndex(where: { $0.id == itemID }) else { return }
            items[idx].indentLevel = max(0, min(max(2, items[idx].indentLevel), items[idx].indentLevel + delta))
        }
    }

    func reorderItem(blockIndex: Int, draggedID: UUID, targetID: UUID) {
        guard draggedID != targetID, allowsEditing,
              let source = sourceChecklistBlock(for: draggedID),
              let target = sourceChecklistBlock(for: targetID) else { return }
        applyChecklistBranchEdit(from: source, to: target)
    }

    func removeBullet(blockID: UUID, source: String, lines: Range<Int>) {
        guard allowsEditing else { return }
        flushPendingPersist()
        guard let range = sourceRange(for: blockID),
              let updated = SegmentedDocumentCodec.removingProseLines(
                  from: persistedBody, blockRange: range, expectedSource: source, lines: lines
              ), onEdit?(persistedBody, updated) == true else { return }
        loadFromBody(updated)
    }

    func deleteItem(blockIndex: Int, itemID: UUID) {
        guard allowsEditing, let source = sourceChecklistBlock(for: itemID) else { return }
        applyChecklistBranchEdit(from: source, to: nil)
    }

    private func applyChecklistBranchEdit(from source: MarkdownBlock, to target: MarkdownBlock?) {
        guard allowsEditing,
              let updated = SegmentedDocumentCodec.applyingChecklistBranchEdit(
            in: persistedBody,
            from: source,
            to: target
        ), onEdit?(persistedBody, updated) == true else { return }
        loadFromBody(updated)
        if let focusedItemID, blockIndex(containing: focusedItemID) == nil {
            dismissEditing()
        }
    }

    func openOrCreateItemPage(blockIndex: Int, itemID: UUID) {
        commitQuickNoteIfNeeded()
        guard blockIndex < parsed.blocks.count,
              case .checklist(_, let items) = parsed.blocks[blockIndex],
              let item = items.first(where: { $0.id == itemID }) else { return }

        if let target = item.linkTarget, !target.isEmpty {
            dismissEditing()
            onOpenLinkedTarget?(target)
            return
        }

        guard allowsEditing, let block = sourceChecklistBlock(for: itemID) else { return }
        dismissEditing()
        onOpenPendingSubNote?(block)
    }

    func moveChecklistFocus(blockIndex: Int, itemID: UUID, delta: Int, proxy: ScrollViewProxy? = nil) {
        guard allowsEditing,
              blockIndex < parsed.blocks.count,
              case .checklist(_, let items) = parsed.blocks[blockIndex],
              let idx = items.firstIndex(where: { $0.id == itemID }) else { return }

        let targetIdx = idx + delta
        if items.indices.contains(targetIdx) {
            let nextID = items[targetIdx].id
            activateChecklistFocus(itemID: nextID, proxy: proxy)
            focusChecklistItem(nextID)
        } else if delta < 0 {
            guard allowsEditing else { return }
            commitQuickNoteIfNeeded()
            pruneEmptyChecklistItems(keeping: nil)
            focusEndOfBlock(at: blockIndex - 1)
        } else if delta > 0 {
            var nextBlockIdx = blockIndex + 1
            while nextBlockIdx < parsed.blocks.count {
                switch parsed.blocks[nextBlockIdx] {
                case .prose(let id, _):
                    guard allowsEditing else { return }
                    commitQuickNoteIfNeeded()
                    pruneEmptyChecklistItems(keeping: nil)
                    focusProseBlock(id, at: 0)
                    return
                case .checklist(_, let nextItems):
                    if let first = nextItems.first {
                        commitQuickNoteIfNeeded()
                        pruneEmptyChecklistItems(keeping: nil)
                        activateChecklistFocus(itemID: first.id, proxy: proxy)
                        focusChecklistItem(first.id)
                        return
                    }
                    nextBlockIdx += 1
                case .linkList(let listID, let nextItems):
                    if allowsEditing,
                       let first = visibleLinkListItems(in: nextItems).first {
                        commitQuickNoteIfNeeded()
                        pruneEmptyChecklistItems(keeping: nil)
                        focusLinkList(blockID: listID, target: .item(first.id))
                        return
                    }
                    nextBlockIdx += 1
                case .attachment, .table, .cards, .inlineView, .kanbanColumn, .mermaid, .pluginBlock:
                    nextBlockIdx += 1
                }
            }
            // Always allow pressing Down past a trailing checklist into a new prose block.
            if allowsEditing {
                commitQuickNoteIfNeeded()
                pruneEmptyChecklistItems(keeping: nil)
                let newID = UUID()
                parsed.blocks.append(.prose(id: newID, text: ""))
                persist(scope: .document)
                focusProseBlock(newID, at: 0)
            }
        }
    }

    func appendNewItem(blockIndex: Int) {
        guard allowsEditing else { return }
        if blockIndex < parsed.blocks.count,
           case .checklist(_, let items) = parsed.blocks[blockIndex],
           let existingEmpty = items.last,
           existingEmpty.linkTarget == nil,
           existingEmpty.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            focusedItemID = existingEmpty.id
            quickNoteDraft = ""
            itemFocusTokens[existingEmpty.id, default: 0] += 1
            onRequestActiveField?(.checklistItem(existingEmpty.id))
            return
        }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        let newItem = SegmentedChecklistItem(isChecked: false, title: "")
        withAnimation(.spring(response: 0.28, dampingFraction: 0.82)) {
            mutateChecklist(blockIndex: blockIndex) { items in
                items.append(newItem)
            }
            focusedItemID = newItem.id
            quickNoteBaseline = QuickNoteBaseline(itemID: newItem.id, childPath: nil, text: "")
            quickNoteDraft = ""
            itemFocusTokens[newItem.id, default: 0] += 1
        }
        onRequestActiveField?(.checklistItem(newItem.id))
    }

    // MARK: - Link List Widget Mutations

    func addLinkListItem(blockID: UUID, item: SegmentedLinkListItem) {
        guard allowsEditing,
              let blockIndex = parsed.blocks.firstIndex(where: { $0.id == blockID }),
              case .linkList(let id, var items) = parsed.blocks[blockIndex] else { return }
        items.append(item)
        parsed.blocks[blockIndex] = .linkList(id: id, items: items)
        persist(scope: .document)
    }

    func updateLinkListItem(blockID: UUID, item: SegmentedLinkListItem) {
        guard allowsEditing,
              let blockIndex = parsed.blocks.firstIndex(where: { $0.id == blockID }),
              case .linkList(let id, var items) = parsed.blocks[blockIndex],
              let itemIndex = items.firstIndex(where: { $0.id == item.id }) else { return }
        items[itemIndex] = item
        parsed.blocks[blockIndex] = .linkList(id: id, items: items)
        persist(scope: .document)
    }

    func removeLinkListItem(blockID: UUID, itemID: UUID) {
        guard allowsEditing,
              let blockIndex = parsed.blocks.firstIndex(where: { $0.id == blockID }),
              case .linkList(let id, var items) = parsed.blocks[blockIndex],
              let itemIndex = items.firstIndex(where: { $0.id == itemID }) else { return }
        items.remove(at: itemIndex)
        if items.isEmpty {
            parsed.blocks.remove(at: blockIndex)
            mergeAdjacentProseBlocks()
        } else {
            parsed.blocks[blockIndex] = .linkList(id: id, items: items)
        }
        persist(scope: .document)
    }

    func reorderLinkListItem(blockID: UUID, draggedID: UUID, targetID: UUID) {
        guard allowsEditing,
              draggedID != targetID,
              let blockIndex = parsed.blocks.firstIndex(where: { $0.id == blockID }),
              case .linkList(let id, var items) = parsed.blocks[blockIndex],
              let fromIndex = items.firstIndex(where: { $0.id == draggedID }),
              let toIndex = items.firstIndex(where: { $0.id == targetID }) else { return }
        let moved = items.remove(at: fromIndex)
        items.insert(moved, at: toIndex)
        parsed.blocks[blockIndex] = .linkList(id: id, items: items)
        persist(scope: .document)
    }

    func moveLinkListItem(blockID: UUID, itemID: UUID, delta: Int) {
        guard allowsEditing,
              delta != 0,
              let blockIndex = parsed.blocks.firstIndex(where: { $0.id == blockID }),
              case .linkList(let id, var items) = parsed.blocks[blockIndex] else { return }
        let visible = visibleLinkListItems(in: items)
        guard let fromVisibleIndex = visible.firstIndex(where: { $0.id == itemID }) else { return }
        let toVisibleIndex = fromVisibleIndex + delta
        guard visible.indices.contains(toVisibleIndex) else { return }
        let targetID = visible[toVisibleIndex].id
        guard let fromIndex = items.firstIndex(where: { $0.id == itemID }),
              let toIndex = items.firstIndex(where: { $0.id == targetID }) else { return }
        let moved = items.remove(at: fromIndex)
        items.insert(moved, at: toIndex)
        parsed.blocks[blockIndex] = .linkList(id: id, items: items)
        persist(scope: .document)
    }

    // MARK: - Table Widget Mutations

    func updateTable(blockID: UUID, table: SegmentedTable, debounced: Bool = true) {
        guard allowsEditing,
              let blockIndex = parsed.blocks.firstIndex(where: { $0.id == blockID }),
              case .table(let id, _) = parsed.blocks[blockIndex] else { return }
        parsed.blocks[blockIndex] = .table(id: id, table: table)
        if debounced {
            schedulePersist(scope: .document)
        } else {
            persist(scope: .document)
        }
    }

    func deleteTable(blockID: UUID) {
        guard allowsEditing,
              let blockIndex = parsed.blocks.firstIndex(where: { $0.id == blockID }),
              case .table = parsed.blocks[blockIndex] else { return }
        flushPendingPersist()
        parsed.blocks.remove(at: blockIndex)
        mergeAdjacentProseBlocks()
        persist(scope: .document, undoActionName: "Delete Table", isStructural: true)
    }

    // MARK: - Cards Widget Mutations

    func updateCardsBlock(blockID: UUID, rawCode: String) {
        guard allowsEditing,
              let blockIndex = parsed.blocks.firstIndex(where: { $0.id == blockID }),
              case .cards(let id, _, let fence) = parsed.blocks[blockIndex] else { return }
        let trimmed = rawCode.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || CardsBlockParser.parse(rawCode) == nil {
            parsed.blocks.remove(at: blockIndex)
            mergeAdjacentProseBlocks()
        } else {
            parsed.blocks[blockIndex] = .cards(id: id, rawCode: rawCode, fence: fence)
        }
        persist(scope: .document)
    }

    // MARK: - Inline View Widget Mutations

    @discardableResult
    func updateInlineViewBlock(blockID: UUID, rawCode: String, expectedRawCode: String? = nil) -> Bool {
        editInlineViewBlock(blockID: blockID, rawCode: rawCode, expectedRawCode: expectedRawCode, undoName: "Edit View")
    }

    @discardableResult
    func deleteInlineViewBlock(blockID: UUID) -> Bool {
        editInlineViewBlock(blockID: blockID, rawCode: "", expectedRawCode: nil, undoName: "Delete View")
    }

    private func editInlineViewBlock(
        blockID: UUID, rawCode: String, expectedRawCode: String?, undoName: String
    ) -> Bool {
        guard allowsEditing else { return false }
        flushPendingPersist()
        var document = parsed
        guard let blockIndex = document.blocks.firstIndex(where: { $0.id == blockID }),
              case .inlineView(let id, let currentCode, let fence) = document.blocks[blockIndex],
              expectedRawCode == nil || expectedRawCode == currentCode else { return false }
        let trimmed = rawCode.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            document.blocks.remove(at: blockIndex)
            Self.mergeAdjacentProseBlocks(&document.blocks)
        } else if InlineViewBlockParser.parse(rawCode) != nil {
            document.blocks[blockIndex] = .inlineView(id: id, rawCode: rawCode, fence: fence)
        } else {
            // Keep invalid raw JSON in the same fence as an ordinary code block.
            let fenced = SegmentedDocumentCodec.formatFencedBlock(
                language: ViewDocument.fenceLanguage, rawCode: rawCode, preferredFence: fence
            )
            document.blocks[blockIndex] = .prose(id: id, text: fenced)
            Self.mergeAdjacentProseBlocks(&document.blocks)
        }
        let selection = captureCurrentSelection()
        return commitParsedDocument(
            document, undoActionName: undoName, isStructural: true,
            selectionBefore: selection, selectionAfter: selection
        )
    }

    // MARK: - Kanban Column Widget Mutations

    func insertKanbanColumnBlock(rawCode: String) {
        guard allowsEditing else { return }
        let trimmed = rawCode.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        flushPendingPersist()
        insertBlocksAtCurrentCursor(
            [.kanbanColumn(rawCode: trimmed)],
            undoActionName: "Insert Kanban Column",
            isStructural: true
        )
    }

    func updateKanbanColumnBlock(blockID: UUID, rawCode: String) {
        guard allowsEditing,
              let blockIndex = parsed.blocks.firstIndex(where: { $0.id == blockID }),
              case .kanbanColumn(let id, _, let fence) = parsed.blocks[blockIndex] else { return }
        flushPendingPersist()
        let trimmed = rawCode.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            parsed.blocks.remove(at: blockIndex)
            mergeAdjacentProseBlocks()
        } else {
            parsed.blocks[blockIndex] = .kanbanColumn(id: id, rawCode: trimmed, fence: fence)
        }
        persist(scope: .document, undoActionName: "Update Kanban Column", isStructural: true)
    }

    func deleteKanbanColumnBlock(blockID: UUID) {
        guard allowsEditing,
              let blockIndex = parsed.blocks.firstIndex(where: { $0.id == blockID }),
              case .kanbanColumn = parsed.blocks[blockIndex] else { return }
        flushPendingPersist()
        parsed.blocks.remove(at: blockIndex)
        mergeAdjacentProseBlocks()
        persist(scope: .document, undoActionName: "Delete Kanban Column", isStructural: true)
    }

    // MARK: - Mermaid Flowchart Widget Mutations

    func updateMermaidBlock(blockID: UUID, rawCode: String) {
        guard allowsEditing,
              let blockIndex = parsed.blocks.firstIndex(where: { $0.id == blockID }),
              case .mermaid(let id, _, let fence) = parsed.blocks[blockIndex] else { return }
        let trimmed = rawCode.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            parsed.blocks.remove(at: blockIndex)
            mergeAdjacentProseBlocks()
        } else if MermaidFlowchartParser.parse(rawCode) != nil {
            parsed.blocks[blockIndex] = .mermaid(id: id, rawCode: rawCode, fence: fence)
        } else {
            // Preserve non-flowchart or incomplete Mermaid as a fenced prose block so the user never loses edits.
            let fenced = SegmentedDocumentCodec.formatFencedBlock(
                language: "mermaid",
                rawCode: rawCode,
                preferredFence: fence
            )
            parsed.blocks[blockIndex] = .prose(id: id, text: fenced)
            mergeAdjacentProseBlocks()
        }
        persist(scope: .document)
    }
}
