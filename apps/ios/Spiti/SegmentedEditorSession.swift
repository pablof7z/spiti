import Foundation
import NotesPeer
import Observation
import SpitiPluginKit
import SwiftUI
import UIKit

struct SegmentedToolbarState: Equatable {
    var allowsDocumentEditing: Bool = true
    var hasEditingFocus: Bool = false
    var heading: SegmentedHeadingLevel = .body
    var isInChecklist: Bool = false
    var isBullet: Bool = false
    var canFormatProse: Bool = false
}

/// Document-scoped `UndoManager` owned by `SegmentedEditorSession`.
/// Sealed against external UIKit text-storage registrations and teardown wipes so every
/// responder inside a note can return `session.undoManager` directly via `UIResponder.undoManager`.
final class SessionUndoManager: UndoManager {
    private var sessionMutationDepth = 0
    private var isSessionMutating: Bool { sessionMutationDepth > 0 }

    var allowsEditing: (() -> Bool)?
    var hasPendingUndoableEdit: (() -> Bool)?
    var onWillUndoOrRedo: (() -> Bool)?

    override init() {
        super.init()
        groupsByEvent = false
        levelsOfUndo = 100
        super.disableUndoRegistration()
    }

    override var canUndo: Bool {
        guard allowsEditing?() ?? true else { return false }
        return (hasPendingUndoableEdit?() ?? false) || super.canUndo
    }

    override var canRedo: Bool {
        guard allowsEditing?() ?? true else { return false }
        guard hasPendingUndoableEdit?() != true else { return false }
        return super.canRedo
    }

    override func beginUndoGrouping() {
        guard isSessionMutating else { return }
        super.beginUndoGrouping()
    }

    override func endUndoGrouping() {
        guard isSessionMutating else { return }
        super.endUndoGrouping()
    }

    override func disableUndoRegistration() {
        guard isSessionMutating else { return }
        super.disableUndoRegistration()
    }

    override func enableUndoRegistration() {
        guard isSessionMutating else { return }
        super.enableUndoRegistration()
    }

    override func removeAllActions() {
        guard isSessionMutating else { return }
        super.removeAllActions()
    }

    override func removeAllActions(withTarget target: Any) {
        guard isSessionMutating else { return }
        super.removeAllActions(withTarget: target)
    }

    override func setActionName(_ actionName: String) {
        guard isSessionMutating else { return }
        super.setActionName(actionName)
    }

    override func undo() {
        guard allowsEditing?() ?? true else { return }
        if let onWillUndoOrRedo, !onWillUndoOrRedo() {
            return
        }
        guard super.canUndo else { return }
        super.undo()
    }

    override func redo() {
        guard allowsEditing?() ?? true else { return }
        if let onWillUndoOrRedo, !onWillUndoOrRedo() {
            return
        }
        guard super.canRedo else { return }
        super.redo()
    }

    func recordSessionUndo(actionName: String?, _ body: () -> Void) {
        if sessionMutationDepth == 0 && !super.isUndoRegistrationEnabled {
            super.enableUndoRegistration()
        }
        sessionMutationDepth += 1
        defer {
            sessionMutationDepth -= 1
            if sessionMutationDepth == 0 && super.isUndoRegistrationEnabled {
                super.disableUndoRegistration()
            }
        }
        super.beginUndoGrouping()
        body()
        if let actionName, !actionName.isEmpty {
            super.setActionName(actionName)
        }
        super.endUndoGrouping()
    }

    func resetSessionHistory() {
        sessionMutationDepth += 1
        defer {
            sessionMutationDepth -= 1
            if sessionMutationDepth == 0 && super.isUndoRegistrationEnabled {
                super.disableUndoRegistration()
            }
        }
        super.removeAllActions()
    }

    /// Pops the top undo group when its handler is a known no-op (e.g. a coalesced
    /// typing burst that backspaced back to its starting body), without mutating state.
    func discardTopNoOpGroup() {
        guard super.canUndo else { return }
        super.undo()
    }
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

    enum UndoSelection: Equatable {
        case none
        case title
        case prose(blockIndex: Int, range: NSRange)
        case checklistItem(blockIndex: Int, itemIndex: Int)
        case table(blockIndex: Int)
        case selectedBlock(blockIndex: Int)
        case pluginBlockFocus(blockIndex: Int)
        case gapCursor(GapAnchor)
        case linkListRows(blockIndex: Int, selectedTargets: [String], anchorTarget: String, focusTarget: String)
    }

    private final class CoalescedTypingEntry {
        let initialBody: String
        var expectedBody: String
        var inverseRange: NSRange
        var replacement: String
        let selectionBefore: UndoSelection
        var selectionAfter: UndoSelection
        var actionName: String?
        var timestamp: CFAbsoluteTime
        let blockIndex: Int
        var isNoOp: Bool = false

        init(
            initialBody: String,
            expectedBody: String,
            inverseRange: NSRange,
            replacement: String,
            selectionBefore: UndoSelection,
            selectionAfter: UndoSelection,
            actionName: String?,
            timestamp: CFAbsoluteTime,
            blockIndex: Int
        ) {
            self.initialBody = initialBody
            self.expectedBody = expectedBody
            self.inverseRange = inverseRange
            self.replacement = replacement
            self.selectionBefore = selectionBefore
            self.selectionAfter = selectionAfter
            self.actionName = actionName
            self.timestamp = timestamp
            self.blockIndex = blockIndex
        }
    }

    struct SessionPluginBlockFocusRequest: Equatable {
        let blockID: UUID
        let request: PluginBlockFocusRequest
    }

    struct ScrollToBlockRequest: Equatable {
        let id: UUID
        let token: Int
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
        case gapCursor(GapAnchor)
        case atBlockIndex(Int)
    }

    /// Single source of truth for active selection/focus in this editor session.
    var selection: EditorSelection? = nil {
        didSet {
            if selection != oldValue {
                refreshToolbarState()
            }
        }
    }

    var linkListDisplayOptions = LinkListDisplayOptions()
    var expandedLinkListBlockIDs: Set<UUID> = []
    var galleryColumnCount: Int = 3
    var editingMermaidBlockID: UUID? = nil

    var linkListFocusRequest: LinkListFocusRequest? = nil
    @ObservationIgnored private var linkListFocusCounter: Int = 0
    var pluginBlockFocusRequest: SessionPluginBlockFocusRequest? = nil
    @ObservationIgnored private var pluginBlockFocusCounter: Int = 0
    var pluginClaimedFocus: Bool = false
    var responderFocusToken: Int = 0
    var scrollToBlockRequest: ScrollToBlockRequest? = nil
    @ObservationIgnored private var scrollToBlockCounter: Int = 0
    @ObservationIgnored var onAttach: ((EditorAttachmentAction) -> Void)? = nil
    @ObservationIgnored var canTakePhoto: Bool = false
    @ObservationIgnored var ensureNotePathForAttachment: (() -> String?)? = nil
    @ObservationIgnored var onAttachmentRejected: (() -> Void)? = nil

    var focusedProseID: UUID? {
        if case .prose(let id) = selection { return id }
        return nil
    }

    var focusedItemID: UUID? {
        if case .checklistItem(_, let itemID) = selection { return itemID }
        return nil
    }

    var selectedBlockID: UUID? {
        if case .atomicBlock(let id) = selection { return id }
        return nil
    }

    var focusedPluginBlockID: UUID? {
        if case .pluginBlockFocus(let id) = selection { return id }
        return nil
    }

    func pluginBlockFocusRequest(for blockID: UUID) -> PluginBlockFocusRequest? {
        guard let req = pluginBlockFocusRequest, req.blockID == blockID else { return nil }
        return req.request
    }

    private func acceptsPluginBlockFocus(language: String, source: String) -> Bool {
        allowsEditing && (store?.pluginHost.acceptsBlockFocus(
            language: language,
            source: source,
            allowsEditing: allowsEditing
        ) ?? false)
    }

    var gapCursorAnchor: GapAnchor? {
        if case .gapCursor(let anchor) = selection { return anchor }
        return nil
    }

    var responderNeedsSoftwareKeyboard: Bool {
        if case .gapCursor = selection { return true }
        return false
    }

    var selectionRequiresCommandResponder: Bool {
        guard !pluginClaimedFocus else { return false }
        switch selection {
        case .atomicBlock, .gapCursor, .linkListRows, .pluginBlockFocus:
            return true
        default:
            return false
        }
    }

    func setGalleryColumnCount(_ count: Int) {
        let clamped = max(1, count)
        if galleryColumnCount != clamped {
            galleryColumnCount = clamped
        }
    }

    var displayLayout: EditorDisplayLayout {
        EditorDisplayProjection.project(
            blocks: parsed.blocks,
            columnCount: galleryColumnCount,
            resolveAssetPath: { target in
                self.store?.resolveAssetPath(target, relativeTo: self.path)
            }
        )
    }

    func imageGallerySession(
        startingAt blockID: UUID,
        resolveAssetPath: (String) -> String?
    ) -> PhotoLightboxSession? {
        var items: [PhotoLightboxItem] = []
        var initialIndex: Int?
        for block in parsed.blocks {
            guard case .attachment(let id, let label, let target) = block else { continue }
            let resolved = resolveAssetPath(target) ?? target
            guard WorkspacePath.attachmentKind(for: resolved) == .image else { continue }
            if id == blockID {
                initialIndex = items.count
            }
            items.append(PhotoLightboxItem(assetPath: resolved, alt: label))
        }
        guard !items.isEmpty, let initialIndex else { return nil }
        return PhotoLightboxSession(items: items, initialIndex: initialIndex)
    }

    func selectedLinkListRowIDs(for blockID: UUID) -> Set<UUID> {
        if case .linkListRows(let activeID, let rows) = selection, activeID == blockID {
            return rows.selectedIDs
        }
        return []
    }

    var activeLinkListRowSelection: (blockID: UUID, rows: LinkRowSelection)? {
        if case .linkListRows(let blockID, let rows) = selection {
            return (blockID, rows)
        }
        return nil
    }

    var isAnyBlockFocused: Bool {
        selection != nil
    }

    func linkListProjection(for blockID: UUID, now: Date = Date()) -> LinkListProjection {
        guard let block = parsed.blocks.first(where: { $0.id == blockID }),
              case .linkList(_, let items) = block else {
            return LinkListProjection(displayed: [], collapsedCount: 0, showsFolderSortControls: false)
        }
        return LinkListDisplayProjection.project(
            items: items,
            store: store,
            parentPath: path,
            options: linkListDisplayOptions,
            isExpanded: expandedLinkListBlockIDs.contains(blockID),
            now: now
        )
    }

    func displayedLinkItemIDs(for blockID: UUID) -> [UUID] {
        linkListProjection(for: blockID).displayed.map(\.id)
    }

    func syncLinkListDisplayOptions(_ options: LinkListDisplayOptions) {
        guard linkListDisplayOptions != options else { return }
        linkListDisplayOptions = options
        reconcileSelection()
    }

    func toggleLinkListExpanded(blockID: UUID) {
        if expandedLinkListBlockIDs.contains(blockID) {
            expandedLinkListBlockIDs.remove(blockID)
        } else {
            expandedLinkListBlockIDs.insert(blockID)
        }
        reconcileSelection()
    }

    func isGapBoundary(at index: Int) -> Bool {
        SegmentedEditorNavigation.isGapBoundary(
            at: index,
            in: parsed.blocks,
            gridGroups: displayLayout.gridGroups,
            displayedLinkItemIDs: { self.displayedLinkItemIDs(for: $0) }
        )
    }

    /// Synchronously prunes an unpersisted empty `.prose` block when leaving it, returning
    /// the gap anchor at its former position if it was removed.
    @discardableResult
    private func pruneUnpersistedEmptyProseIfNeeded(leaving blockID: UUID) -> GapAnchor? {
        guard let blockIndex = parsed.blocks.firstIndex(where: { $0.id == blockID }),
              case .prose(_, let text) = parsed.blocks[blockIndex],
              text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        let persistedHasBlock = persistedDocument.blocks.contains(where: { $0.id == blockID })
        guard !persistedHasBlock else { return nil }
        parsed.blocks.remove(at: blockIndex)
        mergeAdjacentProseBlocks()
        let anchor = SegmentedEditorNavigation.gapAnchor(forBoundaryIndex: blockIndex, in: parsed.blocks)
        return anchor
    }

    func setSelection(_ next: EditorSelection?, pruneEmptyProse: Bool = true) {
        let previous = selection
        if pruneEmptyProse,
           case .prose(let prevID) = previous,
           next != .prose(blockID: prevID) {
            if let prunedAnchor = pruneUnpersistedEmptyProseIfNeeded(leaving: prevID), next == nil {
                lastInsertionAnchor = .gapCursor(prunedAnchor)
            }
        }
        selection = next
        if case .pluginBlockFocus = next {
            // Keep plugin focus state managed by focusPluginBlock / claimPluginBlockFocus.
        } else {
            pluginClaimedFocus = false
            pluginBlockFocusRequest = nil
        }
        switch next {
        case .table(let id), .linkListEdit(let id):
            lastInsertionAnchor = .afterBlock(id)
            onRequestActiveField?(nil)
        case .atomicBlock(let id):
            lastInsertionAnchor = .afterBlock(id)
            onRequestActiveField?(nil)
            responderFocusToken &+= 1
        case .pluginBlockFocus(let id):
            lastInsertionAnchor = .afterBlock(id)
            onRequestActiveField?(nil)
            responderFocusToken &+= 1
        case .linkListRows(let id, _):
            lastInsertionAnchor = .afterBlock(id)
            onRequestActiveField?(nil)
            responderFocusToken &+= 1
        case .gapCursor(let anchor):
            lastInsertionAnchor = .gapCursor(anchor)
            onRequestActiveField?(nil)
            responderFocusToken &+= 1
        case .title:
            lastInsertionAnchor = .startOfDocument
        case .prose(let id):
            let sel = lastProseSelectionByBlockID[id] ?? defaultProseSelection(for: id)
            lastInsertionAnchor = .prose(blockID: id, selection: sel)
        case .checklistItem(let blockID, let itemID):
            lastInsertionAnchor = .checklistItem(blockID: blockID, itemID: itemID)
        case nil:
            break
        }
    }

    func clearSelectionIfMatches(_ expected: EditorSelection) {
        if selection == expected {
            setSelection(nil)
        }
    }

    func reconcileSelection() {
        guard let current = selection else { return }
        switch current {
        case .linkListRows(let blockID, let rows):
            let displayed = displayedLinkItemIDs(for: blockID)
            if let reconciled = rows.reconciled(with: displayed) {
                if reconciled != rows {
                    selection = .linkListRows(blockID: blockID, rows: reconciled)
                }
            } else if let idx = parsed.blocks.firstIndex(where: { $0.id == blockID }) {
                let anchor = SegmentedEditorNavigation.gapAnchor(forBoundaryIndex: idx, in: parsed.blocks)
                selection = isGapBoundary(at: idx) ? .gapCursor(anchor) : nil
            } else {
                selection = nil
            }
        case .gapCursor(let anchor):
            if let idx = SegmentedEditorNavigation.boundaryIndex(for: anchor, in: parsed.blocks) {
                if !isGapBoundary(at: idx) {
                    selection = nil
                }
            } else if isGapBoundary(at: parsed.blocks.count) {
                selection = .gapCursor(.trailing)
            } else {
                selection = nil
            }
        case .atomicBlock(let blockID):
            if !parsed.blocks.contains(where: { $0.id == blockID && $0.isAtomicBlock }) {
                selection = nil
            }
        case .pluginBlockFocus(let blockID):
            if !parsed.blocks.contains(where: { $0.id == blockID && $0.isAtomicBlock }) {
                selection = nil
                pluginClaimedFocus = false
                pluginBlockFocusRequest = nil
            }
        default:
            break
        }
    }

    @ObservationIgnored private var _parsed = SegmentedDocument(title: "", hasLeadingTitle: true, blocks: [])
    /// Bumped only on structural document changes (block add/remove/reorder, reload, undo/redo,
    /// non-prose block edits) so high-frequency in-place typing in `updateProse` / `updateTitle`
    /// never invalidates `SegmentedNoteEditor.body` or sibling blocks on every keystroke.
    private var parsedStructureRevision: Int = 0
    var parsed: SegmentedDocument {
        get {
            _ = parsedStructureRevision
            return _parsed
        }
        set {
            _parsed = newValue
            parsedStructureRevision &+= 1
        }
    }
    @ObservationIgnored var persistedBody = ""
    @ObservationIgnored var persistedDocument = SegmentedDocument(title: "", hasLeadingTitle: false, blocks: [])
    /// Lowercased workspace storage paths linked inside `persistedBody`.
    /// Populated on `loadFromBody` and updated on `persist` / `applyUndoStep`
    /// only when the edit diff touches link syntax (`[`, `]`, `.md`, or inside an existing link span).

    /// Tracks checklist rows currently edited as raw inline Markdown so keystrokes that temporarily
    /// or permanently match a note link never overwrite the target note's `# H1` title mid-edit.
    @ObservationIgnored private var rawInlineEditingItemID: UUID?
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
    /// Sealed against external UIKit text-storage registrations so every editor responder can delegate to it.
    @ObservationIgnored let undoManager = SessionUndoManager()
    @ObservationIgnored private var isApplyingUndoRedo = false
    @ObservationIgnored private var activeCoalescedTypingEntry: CoalescedTypingEntry? = nil
    @ObservationIgnored private var pendingSelectionBeforeTyping: UndoSelection? = nil
    @ObservationIgnored var typingUndoCoalesceInterval: CFTimeInterval = 0.5

    init() {
        undoManager.allowsEditing = { [weak self] in
            self?.allowsEditing ?? false
        }
        undoManager.hasPendingUndoableEdit = { [weak self] in
            self?.hasPendingUndoableEdit ?? false
        }
        undoManager.onWillUndoOrRedo = { [weak self] in
            guard let self else { return false }
            return self.flushPendingPersist()
        }
    }

    private var hasPendingUndoableEdit: Bool {
        guard pendingPersistScope != nil else { return false }
        let updated = SegmentedDocumentCodec.applyingChanges(
            from: persistedDocument,
            to: parsed,
            in: persistedBody,
            pluginFenceLanguages: pluginFenceLanguages
        )
        return updated != persistedBody
    }

    var quickNoteDraft: String = ""
    var quickNoteBaseline: QuickNoteBaseline?
    var quickNoteConflicts: [UUID: String] = [:]
    var showsQuickNoteConflict = false
    var duePickerItemID: UUID?
    var duePickerDate: Date = Date()

    // Bound context updated by the hosting view
    @ObservationIgnored var store: WorkspaceStore? {
        didSet {
            if oldValue !== store { editSnapshot = nil }
        }
    }
    @ObservationIgnored var path: String = "" {
        didSet {
            if oldValue != path { editSnapshot = nil }
        }
    }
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
    @ObservationIgnored private var isPersistingBody: Bool = false

    var hasPendingPersist: Bool {
        pendingPersistScope != nil
    }

    @ObservationIgnored var onEdit: ((_ original: String, _ updated: String) -> Bool)?
    @ObservationIgnored private var editSnapshot: PeerNoteEditSnapshot?
    @ObservationIgnored var onHideProperties: (() -> Void)?
    @ObservationIgnored var onOpenLinkedTarget: ((String) -> Void)?
    @ObservationIgnored var onOpenPendingSubNote: ((MarkdownBlock) -> Void)?
    @ObservationIgnored var onDismissKeyboard: (() -> Void)?
    @ObservationIgnored var onRequestActiveField: ((SegmentedNoteEditor.ActiveField?) -> Void)?
    @ObservationIgnored private(set) var suppressesKeyboardEditingToolbar: Bool = false
    @ObservationIgnored private var keyboardToolbarSuppressionObservers: [UUID: (Bool) -> Void] = [:]

    func setKeyboardEditingToolbarSuppressed(_ suppressed: Bool) {
        guard suppressesKeyboardEditingToolbar != suppressed else { return }
        suppressesKeyboardEditingToolbar = suppressed
        for observer in keyboardToolbarSuppressionObservers.values {
            observer(suppressed)
        }
    }

    @discardableResult
    func registerKeyboardToolbarSuppressionObserver(_ observer: @escaping (Bool) -> Void) -> UUID {
        let id = UUID()
        keyboardToolbarSuppressionObservers[id] = observer
        return id
    }

    func unregisterKeyboardToolbarSuppressionObserver(_ id: UUID) {
        keyboardToolbarSuppressionObservers.removeValue(forKey: id)
    }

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
            hasEditingFocus: allowsEditing && isAnyBlockFocused,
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
        activeCoalescedTypingEntry = nil
        if !preserveBlockIDs {
            undoManager.resetSessionHistory()
            pendingSelectionBeforeTyping = nil
            lastProseSelectionByBlockID.removeAll()
            lastInsertionAnchor = nil
            expandedLinkListBlockIDs.removeAll()
            selection = nil
        }
        let fenceLanguages = overrideFenceLanguages ?? pluginFenceLanguages
        parsed = preserveBlockIDs
            ? SegmentedDocumentCodec.parse(text, preservingIDsFrom: parsed.blocks, pluginFenceLanguages: fenceLanguages)
            : SegmentedDocumentCodec.parse(text, pluginFenceLanguages: fenceLanguages)
        persistedBody = text
        persistedDocument = parsed
        refreshEditSnapshot()
        reconcileSelection()
    }

    func snapshotForEdit() -> PeerNoteEditSnapshot? {
        if (!isPersistingBody && pendingPersistScope == nil) || editSnapshot == nil {
            refreshEditSnapshot()
        }
        return editSnapshot
    }

    func promoteDraftPath(_ newPath: String) {
        guard path != newPath else { return }
        path = newPath
        if !isPersistingBody {
            refreshEditSnapshot()
        }
    }

    private func refreshEditSnapshot() {
        if let snapshot = store?.editorSnapshot(for: path, displaying: persistedBody) {
            editSnapshot = snapshot
        }
    }

    /// Keep a pending edit based on the text the user saw. The save may
    /// return a newer merged body than the SwiftUI update that triggered it.
    func receiveExternalBody(_ body: String) {
        guard persistedBody != (storedEditorBody ?? body) else { return }
        if pendingPersistScope != nil, !flushPendingPersist() {
            return
        }
        let latest = storedEditorBody ?? body
        if latest != persistedBody {
            loadFromBody(latest)
        }
    }

    private var storedEditorBody: String? {
        guard let store, store.exists(path) else { return nil }
        return NoteDocument(store.text(for: path)).body
    }

    private func adoptSavedEditorBody() {
        if let body = storedEditorBody, body != persistedBody {
            loadFromBody(body)
        } else {
            refreshEditSnapshot()
        }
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
        switch selection {
        case .title:
            return .title
        case .atomicBlock(let id):
            if let idx = parsed.blocks.firstIndex(where: { $0.id == id }) {
                return .selectedBlock(blockIndex: idx)
            }
            return .none
        case .pluginBlockFocus(let id):
            if let idx = parsed.blocks.firstIndex(where: { $0.id == id }) {
                return .pluginBlockFocus(blockIndex: idx)
            }
            return .none
        case .gapCursor(let anchor):
            return .gapCursor(anchor)
        case .linkListRows(let blockID, let rows):
            if let idx = parsed.blocks.firstIndex(where: { $0.id == blockID }),
               case .linkList(_, let items) = parsed.blocks[idx] {
                let targetByID = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0.target) })
                let selectedTargets = items.filter { rows.selectedIDs.contains($0.id) }.map(\.target)
                if let anchorTarget = targetByID[rows.anchorID],
                   let focusTarget = targetByID[rows.focusID],
                   !selectedTargets.isEmpty {
                    return .linkListRows(
                        blockIndex: idx,
                        selectedTargets: selectedTargets,
                        anchorTarget: anchorTarget,
                        focusTarget: focusTarget
                    )
                }
            }
            return .none
        case .prose(let id):
            if let idx = parsed.blocks.firstIndex(where: { $0.id == id }) {
                let range = lastProseSelectionByBlockID[id] ?? NSRange(location: 0, length: 0)
                return .prose(blockIndex: idx, range: range)
            }
            return .none
        case .checklistItem(let blockID, let itemID):
            if let blockIdx = parsed.blocks.firstIndex(where: { $0.id == blockID }),
               case .checklist(_, let items) = parsed.blocks[blockIdx],
               let itemIdx = items.firstIndex(where: { $0.id == itemID }) {
                return .checklistItem(blockIndex: blockIdx, itemIndex: itemIdx)
            }
            return .none
        case .table(let blockID):
            if let blockIdx = parsed.blocks.firstIndex(where: { $0.id == blockID }) {
                return .table(blockIndex: blockIdx)
            }
            return .none
        case .linkListEdit, nil:
            return .none
        }
    }

    func claimEditorResponderIfUnfocused() {
        guard !isAnyBlockFocused, !pluginClaimedFocus else { return }
        responderFocusToken &+= 1
    }

    private func requestScrollToBlock(_ id: UUID) {
        scrollToBlockCounter &+= 1
        scrollToBlockRequest = ScrollToBlockRequest(id: id, token: scrollToBlockCounter)
    }

    private func restoreSelection(_ undoSel: UndoSelection) {
        switch undoSel {
        case .title:
            setSelection(.title, pruneEmptyProse: false)
            onRequestActiveField?(.title)
        case .selectedBlock(let idx):
            guard idx >= 0, idx < parsed.blocks.count else {
                responderFocusToken &+= 1
                return
            }
            let block = parsed.blocks[idx]
            if block.isAtomicBlock {
                selectAtomicBlock(block.id)
                requestScrollToBlock(block.id)
            } else if case .prose(let id, _) = block {
                focusProseBlock(id, at: 0)
                requestScrollToBlock(id)
            }
        case .pluginBlockFocus(let idx):
            guard idx >= 0, idx < parsed.blocks.count else {
                responderFocusToken &+= 1
                return
            }
            let block = parsed.blocks[idx]
            if case .pluginBlock(let id, let language, let rawCode, _) = block,
               acceptsPluginBlockFocus(language: language, source: rawCode) {
                if selection == .pluginBlockFocus(blockID: id), pluginClaimedFocus {
                    // Preserve active plugin focus across Undo/Redo without stealing first responder.
                    requestScrollToBlock(id)
                } else {
                    focusPluginBlock(blockID: id, edge: .start)
                    requestScrollToBlock(id)
                }
            } else if block.isAtomicBlock {
                selectAtomicBlock(block.id)
                requestScrollToBlock(block.id)
            } else if case .prose(let id, _) = block {
                focusProseBlock(id, at: 0)
                requestScrollToBlock(id)
            }
        case .gapCursor(let anchor):
            if let idx = SegmentedEditorNavigation.boundaryIndex(for: anchor, in: parsed.blocks),
               isGapBoundary(at: idx) {
                selectGapCursor(anchor)
            } else if isGapBoundary(at: parsed.blocks.count) {
                selectGapCursor(.trailing)
            } else {
                responderFocusToken &+= 1
            }
        case .linkListRows(let blockIdx, let selectedTargets, let anchorTarget, let focusTarget):
            guard blockIdx >= 0, blockIdx < parsed.blocks.count,
                  case .linkList(let blockID, _) = parsed.blocks[blockIdx] else {
                responderFocusToken &+= 1
                return
            }
            let displayed = linkListProjection(for: blockID).displayed
            let displayedIDs = displayed.map(\.id)
            let selectedTargetSet = Set(selectedTargets)
            let matchedIDs = Set(displayed.filter { selectedTargetSet.contains($0.target) }.map(\.id))
            let anchorID = displayed.first(where: { $0.target == anchorTarget })?.id
                ?? displayed.first(where: { matchedIDs.contains($0.id) })?.id
            let focusID = displayed.first(where: { $0.target == focusTarget })?.id
                ?? anchorID
            if let anchorID, let focusID,
               let rows = LinkRowSelection(anchorID: anchorID, focusID: focusID, selectedIDs: matchedIDs, in: displayedIDs) {
                setSelection(.linkListRows(blockID: blockID, rows: rows), pruneEmptyProse: false)
                requestScrollToBlock(blockID)
            } else {
                responderFocusToken &+= 1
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
                enterBlock(at: idx, edge: .end)
            }
        case .checklistItem(let blockIdx, let itemIdx):
            if blockIdx >= 0, blockIdx < parsed.blocks.count,
               case .checklist(let blockID, let items) = parsed.blocks[blockIdx],
               !items.isEmpty {
                let clampedIdx = max(0, min(itemIdx, items.count - 1))
                let item = items[clampedIdx]
                setSelection(.checklistItem(blockID: blockID, itemID: item.id), pruneEmptyProse: false)
                itemFocusTokens[item.id, default: 0] += 1
                onRequestActiveField?(.checklistItem(item.id))
                requestScrollToBlock(blockID)
            } else if !isAnyBlockFocused {
                responderFocusToken &+= 1
            }
        case .table(let blockIdx):
            if blockIdx >= 0, blockIdx < parsed.blocks.count,
               case .table(let blockID, _) = parsed.blocks[blockIdx] {
                setSelection(.table(blockID: blockID), pruneEmptyProse: false)
                requestScrollToBlock(blockID)
            } else if !isAnyBlockFocused {
                responderFocusToken &+= 1
            }
        case .none:
            if !isAnyBlockFocused && !pluginClaimedFocus {
                responderFocusToken &+= 1
            }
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
            activeCoalescedTypingEntry = nil
            undoManager.recordSessionUndo(actionName: actionName) {
                self.undoManager.registerUndo(withTarget: self) { target in
                    target.applyUndoStep(
                        inverseRange: inverseRange,
                        expectedBody: newBody,
                        replacement: originalSlice,
                        selectionToRestore: selectionBefore,
                        selectionBeforeUndo: selectionAfter,
                        actionName: actionName
                    )
                }
            }
        } else {
            let now = CFAbsoluteTimeGetCurrent()
            let currentBlockIdx: Int? = {
                switch selectionAfter {
                case .prose(let idx, _): return idx
                case .checklistItem(let idx, _): return idx
                case .table(let idx): return idx
                case .title: return -1
                default: return nil
                }
            }()
            if let entry = activeCoalescedTypingEntry,
               let currentBlockIdx,
               currentBlockIdx == entry.blockIndex,
               (now - entry.timestamp) <= typingUndoCoalesceInterval {
                let combined = SourceDifference(from: entry.initialBody, to: newBody)
                if combined.isEmpty {
                    entry.isNoOp = true
                    activeCoalescedTypingEntry = nil
                    undoManager.discardTopNoOpGroup()
                    return
                }
                entry.expectedBody = newBody
                entry.inverseRange = NSRange(
                    location: combined.range.location,
                    length: (combined.replacement as NSString).length
                )
                entry.replacement = (entry.initialBody as NSString).substring(with: combined.range)
                entry.selectionAfter = selectionAfter
                entry.timestamp = now
                if let actionName, !actionName.isEmpty {
                    entry.actionName = actionName
                }
                return
            }

            activeCoalescedTypingEntry = nil
            if let currentBlockIdx {
                let entry = CoalescedTypingEntry(
                    initialBody: oldBody,
                    expectedBody: newBody,
                    inverseRange: inverseRange,
                    replacement: originalSlice,
                    selectionBefore: selectionBefore,
                    selectionAfter: selectionAfter,
                    actionName: actionName,
                    timestamp: now,
                    blockIndex: currentBlockIdx
                )
                activeCoalescedTypingEntry = entry
                undoManager.recordSessionUndo(actionName: actionName) {
                    self.undoManager.registerUndo(withTarget: self) { target in
                        guard !entry.isNoOp else { return }
                        target.applyUndoStep(
                            inverseRange: entry.inverseRange,
                            expectedBody: entry.expectedBody,
                            replacement: entry.replacement,
                            selectionToRestore: entry.selectionBefore,
                            selectionBeforeUndo: entry.selectionAfter,
                            actionName: entry.actionName
                        )
                    }
                }
            } else {
                undoManager.recordSessionUndo(actionName: actionName) {
                    self.undoManager.registerUndo(withTarget: self) { target in
                        target.applyUndoStep(
                            inverseRange: inverseRange,
                            expectedBody: newBody,
                            replacement: originalSlice,
                            selectionToRestore: selectionBefore,
                            selectionBeforeUndo: selectionAfter,
                            actionName: actionName
                        )
                    }
                }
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
        activeCoalescedTypingEntry = nil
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
        guard saved else {
            // Preserve the popped step on transient save conflict so it is not silently lost.
            undoManager.recordSessionUndo(actionName: actionName) {
                self.undoManager.registerUndo(withTarget: self) { target in
                    target.applyUndoStep(
                        inverseRange: inverseRange,
                        expectedBody: expectedBody,
                        replacement: replacement,
                        selectionToRestore: selectionToRestore,
                        selectionBeforeUndo: selectionBeforeUndo,
                        actionName: actionName
                    )
                }
            }
            return
        }

        undoManager.recordSessionUndo(actionName: actionName) {
            self.undoManager.registerUndo(withTarget: self) { target in
                target.applyUndoStep(
                    inverseRange: redoRange,
                    expectedBody: restoredBody,
                    replacement: redoReplacement,
                    selectionToRestore: selectionBeforeUndo,
                    selectionBeforeUndo: selectionToRestore,
                    actionName: actionName
                )
            }
        }

        persistedBody = restoredBody
        parsed = SegmentedDocumentCodec.parse(
            restoredBody,
            preservingIDsFrom: parsed.blocks,
            pluginFenceLanguages: pluginFenceLanguages
        )
        persistedDocument = parsed
        restoreSelection(selectionToRestore)
        adoptSavedEditorBody()
    }

    private func recordLinkedChildUndo(
        childPath: String,
        previous: String,
        updated: String,
        actionName: String
    ) {
        guard !isApplyingUndoRedo, previous != updated else { return }
        activeCoalescedTypingEntry = nil
        undoManager.recordSessionUndo(actionName: actionName) {
            self.undoManager.registerUndo(withTarget: self) { target in
                target.applyLinkedChildUndoStep(
                    childPath: childPath,
                    expected: updated,
                    restored: previous,
                    actionName: actionName
                )
            }
        }
    }

    private func applyLinkedChildUndoStep(
        childPath: String,
        expected: String,
        restored: String,
        actionName: String
    ) {
        guard allowsEditing, let store, store.exists(childPath) else { return }
        activeCoalescedTypingEntry = nil
        let current = store.text(for: childPath)
        let diff = SourceDifference(from: expected, to: restored)
        guard !diff.isEmpty else { return }
        let shift = SourceDifference(from: expected, to: current)
        guard let relocated = shift.rebase(diff.range) else { return }
        let currentNS = current as NSString
        guard relocated.location >= 0, NSMaxRange(relocated) <= currentNS.length else { return }
        let next = currentNS.replacingCharacters(in: relocated, with: diff.replacement)
        guard next != current else { return }

        isApplyingUndoRedo = true
        store.edit(childPath, text: next)
        isApplyingUndoRedo = false

        undoManager.recordSessionUndo(actionName: actionName) {
            self.undoManager.registerUndo(withTarget: self) { target in
                target.applyLinkedChildUndoStep(
                    childPath: childPath,
                    expected: next,
                    restored: current,
                    actionName: actionName
                )
            }
        }
    }

    func undo() {
        undoManager.undo()
    }

    func redo() {
        undoManager.redo()
    }

    func schedulePersist(scope: PersistenceScope = .document) {
        if pendingPersistScope == nil {
            refreshEditSnapshot()
        }
        if pendingPersistScope != .document {
            pendingPersistScope = scope
        }
        if persistDebounceNanoseconds == 0 {
            _ = flushPendingPersist()
            return
        }
        pendingPersistTask?.cancel()
        let delay = persistDebounceNanoseconds
        pendingPersistTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: delay)
            guard !Task.isCancelled else { return }
            _ = self?.flushPendingPersist()
        }
    }

    @discardableResult
    func flushPendingPersist() -> Bool {
        guard !isPersistingBody else { return true }
        pendingPersistTask?.cancel()
        pendingPersistTask = nil
        guard let scope = pendingPersistScope else { return true }
        return persist(scope: scope, isStructural: false)
    }

    @discardableResult
    func persist(
        scope: PersistenceScope = .document,
        undoActionName: String? = nil,
        isStructural: Bool = true,
        selectionBefore: UndoSelection? = nil,
        selectionAfter: UndoSelection? = nil
    ) -> Bool {
        guard !isPersistingBody else { return true }
        pendingPersistTask?.cancel()
        pendingPersistTask = nil
        let effectiveScope: PersistenceScope = (pendingPersistScope == .document || scope == .document) ? .document : .checklist
        pendingPersistScope = nil
        isPersistingBody = true
        let saved = commitParsedDocument(
            parsed, undoActionName: undoActionName, isStructural: isStructural,
            selectionBefore: selectionBefore, selectionAfter: selectionAfter
        )
        isPersistingBody = false
        if !saved && pendingPersistScope == nil {
            pendingPersistScope = effectiveScope
        }
        return saved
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
        let updated = SegmentedDocumentCodec.applyingChanges(
            from: persistedDocument,
            to: document,
            in: persistedBody,
            pluginFenceLanguages: pluginFenceLanguages
        )
        return commitBody(
            updated,
            document: document,
            undoActionName: undoActionName,
            isStructural: isStructural,
            selectionBefore: selectionBefore,
            selectionAfter: selectionAfter
        )
    }

    @discardableResult
    private func commitBody(
        _ updated: String,
        document: SegmentedDocument? = nil,
        undoActionName: String?,
        isStructural: Bool = true,
        selectionBefore: UndoSelection? = nil,
        selectionAfter: UndoSelection? = nil,
        animateParse: Bool = false
    ) -> Bool {
        guard allowsEditing else { return false }
        let oldBody = persistedBody
        guard updated != oldBody else {
            pendingSelectionBeforeTyping = nil
            return true
        }
        guard onEdit?(oldBody, updated) == true else { return false }
        let beforeSel = selectionBefore ?? pendingSelectionBeforeTyping ?? captureCurrentSelection()
        let afterSel = selectionAfter ?? captureCurrentSelection()
        pendingSelectionBeforeTyping = nil

        let preservedBlocks = document?.blocks ?? parsed.blocks
        let reparsed = SegmentedDocumentCodec.parse(
            updated,
            preservingIDsFrom: preservedBlocks,
            pluginFenceLanguages: pluginFenceLanguages
        )
        persistedBody = updated
        persistedDocument = reparsed
        let applyParsed = {
            if let document {
                if self._parsed != document { self.parsed = document }
            } else {
                self.parsed = reparsed
            }
        }
        if animateParse {
            withAnimation(.spring(response: 0.28, dampingFraction: 0.84)) {
                applyParsed()
            }
        } else {
            applyParsed()
        }
        recordUndo(
            from: oldBody,
            to: updated,
            actionName: undoActionName,
            isStructural: isStructural,
            selectionBefore: beforeSel,
            selectionAfter: afterSel
        )
        adoptSavedEditorBody()
        return true
    }

    func updateTitle(_ value: String) {
        guard allowsEditing else { return }
        let lines = value.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
        _parsed.title = lines.first.map(String.init) ?? ""
        _parsed.hasLeadingTitle = true
        if lines.count > 1 {
            jumpFromTitleIntoBody(carrying: String(lines[1]))
        } else {
            schedulePersist(scope: .document)
        }
    }

    func updateProse(blockID: UUID, text: String) {
        guard allowsEditing,
              let index = _parsed.blocks.firstIndex(where: { $0.id == blockID }) else { return }
        if pendingPersistScope == nil && pendingSelectionBeforeTyping == nil {
            pendingSelectionBeforeTyping = captureCurrentSelection()
        }
        _parsed.blocks[index] = .prose(id: blockID, text: text)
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
        switch selection {
        case .title:
            return .startOfDocument
        case .atomicBlock(let id), .pluginBlockFocus(let id), .table(let id), .linkListEdit(let id), .linkListRows(let id, _):
            return .afterBlock(id)
        case .gapCursor(let anchor):
            return .gapCursor(anchor)
        case .prose(let id):
            let sel = lastProseSelectionByBlockID[id] ?? defaultProseSelection(for: id)
            return .prose(blockID: id, selection: sel)
        case .checklistItem(let blockID, let itemID):
            return .checklistItem(blockID: blockID, itemID: itemID)
        case nil:
            return lastInsertionAnchor
        }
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
                if document.blocks[blockIndex].isAtomicBlock {
                    beforeSelection = .selectedBlock(blockIndex: blockIndex)
                }
                insertedFirstIndex = blockIndex + 1
                document.blocks.insert(contentsOf: blocks, at: insertedFirstIndex)
            } else {
                insertedFirstIndex = document.blocks.count
                document.blocks.append(contentsOf: blocks)
            }

        case .gapCursor(let anchor):
            beforeSelection = .gapCursor(anchor)
            insertedFirstIndex = SegmentedEditorNavigation.boundaryIndex(for: anchor, in: document.blocks)
                ?? document.blocks.count
            document.blocks.insert(contentsOf: blocks, at: insertedFirstIndex)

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
            guard blocks.count == 1, blocks[0].isAtomicBlock,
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
            selection = nil
            pluginClaimedFocus = false
            pluginBlockFocusRequest = nil
            rawInlineEditingItemID = nil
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
        _ = try? store.setNoteProperty(
            atStoragePath: childPath,
            key: "assigned_to",
            value: reference,
            propertyType: .entityMember
        )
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

        _ = try? store.setNoteProperty(
            atStoragePath: childPath,
            key: "assigned_to",
            value: ref,
            propertyType: .entityMember
        )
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
            withAnimation(.spring(response: 0.3, dampingFraction: 0.82)) {
                setSelection(.checklistItem(blockID: parsed.blocks[blockIdx].id, itemID: itemID))
            }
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
            let lower = max(source.location, marker.range.lowerBound)
            let upper = min(NSMaxRange(source), marker.range.upperBound)
            guard lower < upper || (marker.range.isEmpty && lower == upper) else { return nil }
            return LiveCollaboratorMarker(
                endpoint: marker.endpoint,
                name: marker.name,
                editing: marker.editing,
                range: (lower - source.location)..<(upper - source.location),
                showNameUntil: marker.showNameUntil,
                actorID: marker.actorID,
                selectionOnly: marker.selectionOnly || upper < marker.range.upperBound
            )
        }
    }

    func highlights(for blockID: UUID) -> [AuthoredRange] {
        guard !liveHighlights.isEmpty, let source = sourceRange(for: blockID) else { return [] }
        return liveHighlights.compactMap { highlight in
            // The sync event can arrive one view update before the editor adopts its body.
            if let step = highlight.step, step.committedBody != persistedBody { return nil }
            if highlight.range.isEmpty {
                // Paragraph separators may disappear with a deleted block. Attach its
                // author to the closest surviving prose boundary in that case.
                let offset = highlight.range.lowerBound
                let closest = zip(persistedDocument.blocks, persistedDocument.blockRanges)
                    .lazy.compactMap { block, range -> (block: UUID, local: Int, distance: Int)? in
                        guard case .prose = block else { return nil }
                        let anchor = min(max(offset, range.location), NSMaxRange(range))
                        return (block.id, anchor - range.location, abs(anchor - offset))
                    }
                    .min { $0.distance < $1.distance }
                guard let closest, closest.block == blockID else { return nil }
                return highlight.mapped(to: closest.local..<closest.local)
            }
            let lower = max(source.location, highlight.range.lowerBound)
            let upper = min(NSMaxRange(source), highlight.range.upperBound)
            guard lower < upper else { return nil }
            var mark = highlight.mapped(to: (lower - source.location)..<(upper - source.location))
            if lower != highlight.range.lowerBound || upper != highlight.range.upperBound {
                // A structural change spanning multiple widgets has no single local text layout.
                mark.step = nil
                mark.started = nil
                mark.showsActor = upper == highlight.range.upperBound
            }
            return mark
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
        onRequestActiveField?(nil)
        setSelection(.prose(blockID: blockID))
        lastInsertionAnchor = .prose(blockID: blockID, selection: resolvedSelection)
        proseFocusTokens[blockID, default: 0] += 1
    }

    func focusProseBlock(_ blockID: UUID, selection range: NSRange) {
        proseFocusOffset = range.location
        proseFocusSelection = range
        lastProseSelectionByBlockID[blockID] = range
        onRequestActiveField?(nil)
        setSelection(.prose(blockID: blockID))
        lastInsertionAnchor = .prose(blockID: blockID, selection: range)
        proseFocusTokens[blockID, default: 0] += 1
    }

    func selectAtomicBlock(_ blockID: UUID) {
        guard allowsEditing,
              let block = parsed.blocks.first(where: { $0.id == blockID }),
              block.isAtomicBlock else { return }
        flushPendingPersist()
        commitQuickNoteIfNeeded()
        setSelection(.atomicBlock(blockID: blockID))
    }

    func selectGapCursor(_ anchor: GapAnchor) {
        guard allowsEditing else { return }
        flushPendingPersist()
        commitQuickNoteIfNeeded()
        setSelection(.gapCursor(anchor))
        reconcileSelection()
    }

    func selectGapCursor(at boundaryIndex: Int) {
        let anchor = SegmentedEditorNavigation.gapAnchor(forBoundaryIndex: boundaryIndex, in: parsed.blocks)
        selectGapCursor(anchor)
    }

    func clearNonTextSelection() {
        switch selection {
        case .atomicBlock, .gapCursor, .linkListRows:
            setSelection(nil)
        default:
            break
        }
    }

    /// Single prose-materialization primitive used by GapCursor Return/typing,
    /// atomic-block Return, and trailing bottom-canvas tap.
    /// Empty or whitespace-only text is kept unpersisted so navigation/Return never dirties Markdown.
    @discardableResult
    func materializeProse(at anchor: GapAnchor, initialText: String = "") -> Bool {
        guard allowsEditing else { return false }
        let insertIndex = SegmentedEditorNavigation.boundaryIndex(for: anchor, in: parsed.blocks)
            ?? parsed.blocks.count
        let newID = UUID()
        let utf16Len = (initialText as NSString).length
        let hasSubstantiveText = !initialText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        parsed.blocks.insert(.prose(id: newID, text: initialText), at: insertIndex)
        if hasSubstantiveText {
            let afterRange = NSRange(location: utf16Len, length: 0)
            persist(
                scope: .document,
                undoActionName: "Typing",
                isStructural: false,
                selectionBefore: .gapCursor(anchor),
                selectionAfter: .prose(blockIndex: insertIndex, range: afterRange)
            )
        }
        focusProseBlock(newID, at: utf16Len)
        return true
    }

    // MARK: - Unified EditorCommandResponder Handlers

    @discardableResult
    func handleResponderInsertText(_ text: String) -> Bool {
        guard allowsEditing, !text.isEmpty else { return false }
        if text == "\n" || text == "\r" {
            return handleResponderReturn()
        }
        if case .gapCursor(let anchor) = selection {
            return materializeProse(at: anchor, initialText: text)
        }
        // Forward rapid keystrokes arriving before the newly materialized UITextView takes first responder.
        if case .prose(let proseID) = selection,
           let blockIndex = parsed.blocks.firstIndex(where: { $0.id == proseID }),
           case .prose(_, let existing) = parsed.blocks[blockIndex] {
            let updated = existing + text
            updateProse(blockID: proseID, text: updated)
            let newOffset = (updated as NSString).length
            proseFocusOffset = newOffset
            proseFocusSelection = NSRange(location: newOffset, length: 0)
            lastProseSelectionByBlockID[proseID] = NSRange(location: newOffset, length: 0)
            proseFocusTokens[proseID, default: 0] += 1
            return true
        }
        return false
    }

    @discardableResult
    func handleResponderReturn() -> Bool {
        guard allowsEditing else { return false }
        switch selection {
        case .gapCursor(let anchor):
            return materializeProse(at: anchor, initialText: "")
        case .atomicBlock(let blockID):
            guard let blockIndex = parsed.blocks.firstIndex(where: { $0.id == blockID }) else { return false }
            let nextIdx = blockIndex + 1
            if nextIdx < parsed.blocks.count, case .prose(let nextID, _) = parsed.blocks[nextIdx] {
                focusProseBlock(nextID, at: 0)
                return true
            }
            let anchor = SegmentedEditorNavigation.gapAnchor(forBoundaryIndex: nextIdx, in: parsed.blocks)
            return materializeProse(at: anchor, initialText: "")
        case .linkListRows(let blockID, let rows):
            focusLinkList(blockID: blockID, target: .item(rows.focusID))
            return true
        default:
            return false
        }
    }

    @discardableResult
    func handleResponderDeleteBackward() -> Bool {
        guard allowsEditing else { return false }
        switch selection {
        case .atomicBlock(let blockID):
            return deleteAtomicBlock(blockID: blockID)
        case .linkListRows(let blockID, let rows):
            removeLinkListItems(blockID: blockID, itemIDs: rows.selectedIDs)
            return true
        case .gapCursor(let anchor):
            guard let idx = SegmentedEditorNavigation.boundaryIndex(for: anchor, in: parsed.blocks),
                  idx > 0 else { return false }
            let prev = parsed.blocks[idx - 1]
            if prev.isAtomicBlock {
                selectAtomicBlock(prev.id)
                return true
            }
            if case .linkList(let listID, _) = prev, let lastID = displayedLinkItemIDs(for: listID).last {
                selectLinkRow(blockID: listID, itemID: lastID)
                return true
            }
            return navigate(direction: .up)
        default:
            return false
        }
    }

    @discardableResult
    func handleResponderDeleteForward() -> Bool {
        guard allowsEditing else { return false }
        switch selection {
        case .atomicBlock(let blockID):
            return deleteAtomicBlock(blockID: blockID)
        case .linkListRows(let blockID, let rows):
            removeLinkListItems(blockID: blockID, itemIDs: rows.selectedIDs)
            return true
        case .gapCursor(let anchor):
            guard let idx = SegmentedEditorNavigation.boundaryIndex(for: anchor, in: parsed.blocks),
                  idx < parsed.blocks.count else { return false }
            let next = parsed.blocks[idx]
            if next.isAtomicBlock {
                selectAtomicBlock(next.id)
                return true
            }
            if case .linkList(let listID, _) = next, let firstID = displayedLinkItemIDs(for: listID).first {
                selectLinkRow(blockID: listID, itemID: firstID)
                return true
            }
            return navigate(direction: .down)
        default:
            return false
        }
    }

    @discardableResult
    func handleResponderMove(
        direction: NavigationDirection,
        extendingSelection: Bool
    ) -> Bool {
        guard allowsEditing else { return false }
        if direction.isHorizontal, case .pluginBlockFocus = selection {
            return false
        }
        return navigate(direction: direction, extendingSelection: extendingSelection)
    }

    func handleResponderEscape() {
        if case .pluginBlockFocus(let blockID) = selection {
            selectAtomicBlock(blockID)
            return
        }
        clearNonTextSelection()
    }

    // MARK: - Plugin Block Interactive Focus & Source Updates

    func focusPluginBlock(blockID: UUID, edge: BlockEdge) {
        guard allowsEditing else { return }
        flushPendingPersist()
        commitQuickNoteIfNeeded()
        pluginClaimedFocus = false
        pluginBlockFocusCounter &+= 1
        let pluginEdge: PluginBlockEdge = (edge == .start) ? .start : .end
        pluginBlockFocusRequest = SessionPluginBlockFocusRequest(
            blockID: blockID,
            request: PluginBlockFocusRequest(edge: pluginEdge, token: pluginBlockFocusCounter)
        )
        setSelection(.pluginBlockFocus(blockID: blockID))
    }

    func claimPluginBlockFocus(blockID: UUID) {
        guard allowsEditing else { return }
        guard parsed.blocks.contains(where: {
            if case .pluginBlock(let id, _, _, _) = $0 { return id == blockID }
            return false
        }) else { return }
        pluginClaimedFocus = true
        if selection != .pluginBlockFocus(blockID: blockID) {
            setSelection(.pluginBlockFocus(blockID: blockID))
        }
    }

    func releasePluginBlockFocus(blockID: UUID) {
        if case .pluginBlockFocus(let activeID) = selection, activeID == blockID {
            pluginClaimedFocus = false
            pluginBlockFocusRequest = nil
            setSelection(nil)
        }
    }

    func exitPluginBlockFocus(blockID: UUID, direction: PluginBlockVerticalDirection) {
        guard allowsEditing,
              let blockIndex = parsed.blocks.firstIndex(where: { $0.id == blockID }) else {
            return
        }
        let direction: NavigationDirection = (direction == .up) ? .up : .down
        guard let destination = SegmentedEditorNavigation.exitBlock(
            at: blockIndex,
            direction: direction,
            in: parsed.blocks,
            gridGroups: displayLayout.gridGroups,
            displayedLinkItemIDs: { self.displayedLinkItemIDs(for: $0) },
            acceptsPluginBlockFocus: { self.acceptsPluginBlockFocus(language: $0, source: $1) }
        ) else {
            return
        }
        pluginClaimedFocus = false
        pluginBlockFocusRequest = nil
        applyNavigationDestination(destination)
    }

    func updatePluginBlockSource(blockID: UUID, newSource: String, undoActionName: String? = nil) {
        guard allowsEditing else { return }
        flushPendingPersist()
        guard let idx = parsed.blocks.firstIndex(where: { $0.id == blockID }),
              case .pluginBlock(_, let language, let existingSource, let fence) = parsed.blocks[idx],
              existingSource != newSource else {
            return
        }
        let beforeSelection = captureCurrentSelection()
        var updated = parsed
        updated.blocks[idx] = .pluginBlock(id: blockID, language: language, rawCode: newSource, fence: fence)
        _ = commitParsedDocument(
            updated,
            undoActionName: undoActionName ?? "Edit Block",
            isStructural: true,
            selectionBefore: beforeSelection,
            selectionAfter: beforeSelection
        )
    }

    @discardableResult
    func handleResponderSelectAll() -> Bool {
        guard allowsEditing else { return false }
        if case .linkListRows(let blockID, _) = selection {
            selectAllLinkRows(blockID: blockID)
            return true
        }
        return false
    }

    // MARK: - Link-List Row Selection Intents

    func selectLinkRow(blockID: UUID, itemID: UUID) {
        guard allowsEditing else { return }
        let displayed = displayedLinkItemIDs(for: blockID)
        guard displayed.contains(itemID) else { return }
        flushPendingPersist()
        commitQuickNoteIfNeeded()
        setSelection(.linkListRows(blockID: blockID, rows: LinkRowSelection(single: itemID)))
    }

    func extendLinkRowSelection(blockID: UUID, to targetID: UUID) {
        guard allowsEditing else { return }
        let displayed = displayedLinkItemIDs(for: blockID)
        guard displayed.contains(targetID) else { return }
        if case .linkListRows(let activeID, let rows) = selection, activeID == blockID,
           let extended = rows.extending(to: targetID, in: displayed) {
            setSelection(.linkListRows(blockID: blockID, rows: extended))
        } else {
            selectLinkRow(blockID: blockID, itemID: targetID)
        }
    }

    func toggleLinkRowSelection(blockID: UUID, itemID: UUID) {
        guard allowsEditing else { return }
        let displayed = displayedLinkItemIDs(for: blockID)
        guard displayed.contains(itemID) else { return }
        if case .linkListRows(let activeID, let rows) = selection, activeID == blockID {
            if let toggled = rows.toggling(itemID, in: displayed) {
                setSelection(.linkListRows(blockID: blockID, rows: toggled))
            } else {
                setSelection(nil)
            }
        } else {
            selectLinkRow(blockID: blockID, itemID: itemID)
        }
    }

    func selectAllLinkRows(blockID: UUID, preferredFocus: UUID? = nil) {
        guard allowsEditing else { return }
        let displayed = displayedLinkItemIDs(for: blockID)
        guard let allRows = LinkRowSelection(all: displayed, preferredFocus: preferredFocus) else { return }
        flushPendingPersist()
        commitQuickNoteIfNeeded()
        setSelection(.linkListRows(blockID: blockID, rows: allRows))
    }

    @discardableResult
    func deleteAtomicBlock(blockID: UUID) -> Bool {
        guard allowsEditing,
              let blockIndex = parsed.blocks.firstIndex(where: { $0.id == blockID }),
              parsed.blocks[blockIndex].isAtomicBlock else { return false }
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
            let insertIdx = min(blockIndex, parsed.blocks.count)
            if isGapBoundary(at: insertIdx) {
                // Land on an ephemeral GapCursor instead of arming an adjacent atomic block or persisting blank prose.
                let anchor = SegmentedEditorNavigation.gapAnchor(forBoundaryIndex: insertIdx, in: parsed.blocks)
                afterSelection = .gapCursor(anchor)
                persist(
                    scope: .document,
                    undoActionName: actionName,
                    isStructural: true,
                    selectionBefore: beforeSelection,
                    selectionAfter: afterSelection
                )
                selectGapCursor(anchor)
            } else {
                let targetIdx = min(insertIdx, parsed.blocks.count - 1)
                let targetBlock = parsed.blocks[targetIdx]
                if SegmentedEditorNavigation.isInsideGridGroup(
                    boundaryIndex: insertIdx,
                    in: parsed.blocks,
                    gridGroups: displayLayout.gridGroups
                ), targetBlock.isAtomicBlock {
                    afterSelection = .selectedBlock(blockIndex: targetIdx)
                    persist(
                        scope: .document,
                        undoActionName: actionName,
                        isStructural: true,
                        selectionBefore: beforeSelection,
                        selectionAfter: afterSelection
                    )
                    selectAtomicBlock(targetBlock.id)
                } else {
                    setSelection(nil, pruneEmptyProse: false)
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
            }
        } else {
            setSelection(nil, pruneEmptyProse: false)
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

    // MARK: - Unified Navigation

    @discardableResult
    func navigate(direction: NavigationDirection, extendingSelection: Bool = false) -> Bool {
        guard allowsEditing, let current = selection else { return false }
        if extendingSelection, case .linkListRows(let blockID, let rows) = current {
            let displayed = displayedLinkItemIDs(for: blockID)
            if let nextRows = rows.steppingFocus(direction: direction, in: displayed) {
                setSelection(.linkListRows(blockID: blockID, rows: nextRows))
                return true
            }
            return false
        }

        // If leaving an unpersisted empty prose block, prune first and navigate from its former gap boundary.
        var effectiveCurrent = current
        if case .prose(let proseID) = current,
           let prunedAnchor = pruneUnpersistedEmptyProseIfNeeded(leaving: proseID) {
            effectiveCurrent = .gapCursor(prunedAnchor)
            selection = effectiveCurrent
        }

        guard let destination = SegmentedEditorNavigation.step(
            from: effectiveCurrent,
            direction: direction,
            blocks: parsed.blocks,
            gridGroups: displayLayout.gridGroups,
            displayedLinkItemIDs: { self.displayedLinkItemIDs(for: $0) },
            acceptsPluginBlockFocus: { self.acceptsPluginBlockFocus(language: $0, source: $1) }
        ) else { return false }
        applyNavigationDestination(destination)
        return true
    }

    func enterBlock(at index: Int, edge: BlockEdge) {
        guard let destination = SegmentedEditorNavigation.enterBlock(
            at: index,
            edge: edge,
            in: parsed.blocks,
            gridGroups: displayLayout.gridGroups,
            displayedLinkItemIDs: { self.displayedLinkItemIDs(for: $0) },
            acceptsPluginBlockFocus: { self.acceptsPluginBlockFocus(language: $0, source: $1) }
        ) else { return }
        applyNavigationDestination(destination)
    }

    private func applyNavigationDestination(_ destination: NavigationDestination) {
        switch destination {
        case .title:
            setSelection(.title)
            onRequestActiveField?(.title)
        case .prose(let blockID, let atEnd):
            if atEnd {
                focusProseBlock(blockID)
            } else {
                focusProseBlock(blockID, at: 0)
            }
        case .checklistItem(_, let itemID):
            focusChecklistItem(itemID)
        case .linkListEdit(let blockID, let itemID):
            focusLinkList(blockID: blockID, target: .item(itemID))
        case .linkListRow(let blockID, let itemID):
            selectLinkRow(blockID: blockID, itemID: itemID)
        case .atomicBlock(let blockID):
            selectAtomicBlock(blockID)
            requestScrollToBlock(blockID)
        case .pluginBlockFocus(let blockID, let edge):
            focusPluginBlock(blockID: blockID, edge: edge)
            requestScrollToBlock(blockID)
        case .gapCursor(let anchor):
            selectGapCursor(anchor)
        }
    }

    func focusChecklistItem(_ itemID: UUID) {
        guard let blockIdx = blockIndex(containing: itemID) else { return }
        setSelection(.checklistItem(blockID: parsed.blocks[blockIdx].id, itemID: itemID))
        onRequestActiveField?(.checklistItem(itemID))
        itemFocusTokens[itemID, default: 0] += 1
    }

    func focusLinkList(blockID: UUID, target: LinkListFocusTarget) {
        guard allowsEditing else { return }
        onRequestActiveField?(nil)
        setSelection(.linkListEdit(blockID: blockID))
        linkListFocusCounter += 1
        linkListFocusRequest = LinkListFocusRequest(
            blockID: blockID,
            target: target,
            token: linkListFocusCounter
        )
    }

    @discardableResult
    func moveFocusOutOfLinkList(blockID: UUID, delta: Int) -> Bool {
        guard allowsEditing else { return false }
        let direction: NavigationDirection = delta < 0 ? .up : .down
        guard let destination = SegmentedEditorNavigation.step(
            from: .linkListEdit(blockID: blockID),
            direction: direction,
            blocks: parsed.blocks,
            gridGroups: displayLayout.gridGroups,
            displayedLinkItemIDs: { self.displayedLinkItemIDs(for: $0) },
            acceptsPluginBlockFocus: { self.acceptsPluginBlockFocus(language: $0, source: $1) }
        ) else { return false }
        applyNavigationDestination(destination)
        return true
    }

    @discardableResult
    func moveFocusFromTitleDown() -> Bool {
        guard allowsEditing else { return false }
        guard let destination = SegmentedEditorNavigation.step(
            from: .title,
            direction: .down,
            blocks: parsed.blocks,
            gridGroups: displayLayout.gridGroups,
            displayedLinkItemIDs: { self.displayedLinkItemIDs(for: $0) },
            acceptsPluginBlockFocus: { self.acceptsPluginBlockFocus(language: $0, source: $1) }
        ) else { return false }
        applyNavigationDestination(destination)
        return true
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
        guard allowsEditing else { return false }
        let direction: NavigationDirection = delta < 0 ? .up : .down
        if selection != .prose(blockID: blockID) {
            selection = .prose(blockID: blockID)
        }
        return navigate(direction: direction)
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
                setSelection(.title, pruneEmptyProse: false)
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
        if parsed.blocks[blockIndex - 1].isAtomicBlock {
            selectAtomicBlock(parsed.blocks[blockIndex - 1].id)
            return true
        }

        if isEmpty {
            parsed.blocks.remove(at: blockIndex)
            mergeAdjacentProseBlocks()
            persist(scope: .document, undoActionName: "Delete", isStructural: true)
            enterBlock(at: min(blockIndex - 1, parsed.blocks.count - 1), edge: .end)
            return true
        }

        enterBlock(at: blockIndex - 1, edge: .end)
        return true
    }

    func handleProseForwardDeleteAtEnd(blockID: UUID) -> Bool {
        guard allowsEditing,
              let blockIndex = parsed.blocks.firstIndex(where: { $0.id == blockID }),
              case .prose(_, let text) = parsed.blocks[blockIndex] else { return false }
        let nextIndex = blockIndex + 1
        if nextIndex < parsed.blocks.count {
            if parsed.blocks[nextIndex].isAtomicBlock {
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
        setSelection(nil, pruneEmptyProse: false)
        if blockIndex < parsed.blocks.count {
            switch parsed.blocks[blockIndex] {
            case .prose(let id, _):
                focusProseBlock(id, at: 0)
            case .checklist(_, let items):
                if let first = items.first {
                    focusChecklistItem(first.id)
                } else {
                    enterBlock(at: blockIndex - 1, edge: .end)
                }
            case .attachment, .linkList, .table, .cards, .inlineView, .kanbanColumn, .mermaid, .pluginBlock:
                enterBlock(at: blockIndex - 1, edge: .end)
            }
        } else {
            enterBlock(at: blockIndex - 1, edge: .end)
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
                enterBlock(at: blockIndex - 1, edge: .end)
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
                setSelection(nil, pruneEmptyProse: false)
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
            _ = materializeProse(at: .trailing, initialText: "")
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

    private func activeGapAnchorForFormatting() -> GapAnchor? {
        if case .gapCursor(let anchor) = selection {
            return anchor
        }
        if selection == nil, case .gapCursor(let anchor) = lastInsertionAnchor {
            return anchor
        }
        return nil
    }

    /// Restores the last active prose block + selection (or checklist item / gap cursor) if focus was
    /// temporarily stolen by a modal overlay such as the Command Palette.
    private func restoreLastEditableFocusIfNeeded() {
        guard focusedProseID == nil, focusedItemID == nil, gapCursorAnchor == nil else { return }
        switch lastInsertionAnchor {
        case .prose(let blockID, let sel) where hasProseBlock(id: blockID):
            focusProseBlock(blockID, selection: sel)
        case .checklistItem(let blockID, let itemID) where blockIndex(containing: itemID) != nil:
            setSelection(.checklistItem(blockID: blockID, itemID: itemID), pruneEmptyProse: false)
        case .gapCursor(let anchor):
            selectGapCursor(anchor)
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
            } else if let anchor = activeGapAnchorForFormatting() {
                _ = materializeProse(at: anchor, initialText: "- ")
            } else {
                _ = materializeProse(at: .trailing, initialText: "- ")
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
            let targetAnchor = activeGapAnchorForFormatting() ?? .trailing
            _ = materializeProse(at: targetAnchor, initialText: prefix)
        }
    }

    func toggleChecklistMode() {
        guard allowsEditing else { return }
        if isInChecklist {
            breakOutOfChecklistIntoProse()
        } else if focusedProseID != nil {
            proseAction = .convertLineToChecklist
        } else if let anchor = activeGapAnchorForFormatting(),
                  let insertIndex = SegmentedEditorNavigation.boundaryIndex(for: anchor, in: parsed.blocks) {
            let newItem = SegmentedChecklistItem(isChecked: false, title: "")
            let checklistID = UUID()
            withAnimation(.spring(response: 0.28, dampingFraction: 0.82)) {
                parsed.blocks.insert(.checklist(id: checklistID, items: [newItem]), at: insertIndex)
                setSelection(.checklistItem(blockID: checklistID, itemID: newItem.id), pruneEmptyProse: false)
                quickNoteBaseline = QuickNoteBaseline(itemID: newItem.id, childPath: nil, text: "")
                quickNoteDraft = ""
                itemFocusTokens[newItem.id, default: 0] += 1
            }
            onRequestActiveField?(.checklistItem(newItem.id))
            persist(scope: .document)
        } else {
            // Reuse trailing empty checklist item instead of stacking blank rows
            if case .checklist(let checklistID, let items) = parsed.blocks.last,
               let existingEmpty = items.last,
               existingEmpty.linkTarget == nil,
               existingEmpty.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                setSelection(.checklistItem(blockID: checklistID, itemID: existingEmpty.id), pruneEmptyProse: false)
                quickNoteDraft = ""
                onRequestActiveField?(.checklistItem(existingEmpty.id))
                itemFocusTokens[existingEmpty.id, default: 0] += 1
                return
            }
            let newItem = SegmentedChecklistItem(isChecked: false, title: "")
            withAnimation(.spring(response: 0.28, dampingFraction: 0.82)) {
                let targetChecklistID: UUID
                if case .checklist(let id, var items) = parsed.blocks.last {
                    items.append(newItem)
                    parsed.blocks[parsed.blocks.count - 1] = .checklist(id: id, items: items)
                    targetChecklistID = id
                } else {
                    let id = UUID()
                    parsed.blocks.append(.checklist(id: id, items: [newItem]))
                    targetChecklistID = id
                }
                setSelection(.checklistItem(blockID: targetChecklistID, itemID: newItem.id), pruneEmptyProse: false)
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
        let checklistID = UUID()
        var replacement: [SegmentedBlock] = []
        if !cleanBefore.isEmpty { replacement.append(.prose(text: cleanBefore)) }
        replacement.append(.checklist(id: checklistID, items: [newItem]))
        if !cleanAfter.isEmpty { replacement.append(.prose(text: cleanAfter)) }

        withAnimation(.spring(response: 0.3, dampingFraction: 0.82)) {
            parsed.blocks.replaceSubrange(blockIndex...blockIndex, with: replacement)
            setSelection(.checklistItem(blockID: checklistID, itemID: newItem.id), pruneEmptyProse: false)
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
        _ = flushPendingPersist()
        if case .checklist(_, let items) = parsed.blocks[blockIndex],
           let item = items.first(where: { $0.id == itemID }),
           let target = item.linkTarget, !target.isEmpty,
           let store,
           let linkedEdit = store.toggleLinkedChecklistNote(target: target, from: path, lineIsChecked: item.isChecked) {
            recordLinkedChildUndo(
                childPath: linkedEdit.path,
                previous: linkedEdit.previous,
                updated: linkedEdit.updated,
                actionName: "Toggle Checklist Item"
            )
            claimEditorResponderIfUnfocused()
            return
        }
        if let sorted = SegmentedDocumentCodec.togglingAndSortingChecklist(
            in: persistedBody,
            persistedDocument: persistedDocument,
            itemID: itemID,
            pluginFenceLanguages: pluginFenceLanguages
        ), commitBody(sorted, undoActionName: "Toggle Checklist Item", isStructural: true, animateParse: true) {
            claimEditorResponderIfUnfocused()
            return
        }
        guard case .checklist(let id, var items) = parsed.blocks[blockIndex],
              let index = items.firstIndex(where: { $0.id == itemID }) else { return }
        items[index].isChecked.toggle()
        parsed.blocks[blockIndex] = .checklist(id: id, items: items)
        persist(scope: .checklist, undoActionName: "Toggle Checklist Item", isStructural: true)
        claimEditorResponderIfUnfocused()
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
            if updatedSource != currentSource {
                store.edit(childPath, text: updatedSource)
                recordLinkedChildUndo(
                    childPath: childPath,
                    previous: currentSource,
                    updated: updatedSource,
                    actionName: "Rename Checklist Item"
                )
            }
            items[idx].title = newTitle
            parsed.blocks[blockIndex] = .checklist(id: id, items: items)
            if !items[idx].usesWikilink {
                persist(scope: .checklist, undoActionName: "Rename Checklist Item", isStructural: true)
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
            setSelection(.checklistItem(blockID: id, itemID: next.id), pruneEmptyProse: false)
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

        let before = store.text(for: childPath)
        _ = try? store.setNoteProperty(
            atStoragePath: childPath,
            key: "due",
            value: iso,
            propertyType: .date
        )
        let after = store.text(for: childPath)
        recordLinkedChildUndo(
            childPath: childPath,
            previous: before,
            updated: after,
            actionName: "Change Due Date"
        )
        claimEditorResponderIfUnfocused()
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
        _ = flushPendingPersist()
        guard let range = sourceRange(for: blockID),
              let updated = SegmentedDocumentCodec.removingProseLines(
                  from: persistedBody, blockRange: range, expectedSource: source, lines: lines
              ) else { return }
        if commitBody(updated, undoActionName: "Remove Bullet", isStructural: true) {
            claimEditorResponderIfUnfocused()
        }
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
        ) else { return }
        let actionName = target == nil ? "Delete Checklist Item" : "Reorder Checklist Item"
        guard commitBody(updated, undoActionName: actionName, isStructural: true) else { return }
        if let focusedItemID, blockIndex(containing: focusedItemID) == nil {
            dismissEditing()
        }
        claimEditorResponderIfUnfocused()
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
              case .checklist(let blockID, let items) = parsed.blocks[blockIndex],
              let idx = items.firstIndex(where: { $0.id == itemID }) else { return }

        let targetIdx = idx + delta
        if items.indices.contains(targetIdx) {
            let nextID = items[targetIdx].id
            activateChecklistFocus(itemID: nextID, proxy: proxy)
            focusChecklistItem(nextID)
            return
        }

        commitQuickNoteIfNeeded()
        pruneEmptyChecklistItems(keeping: nil)
        let direction: NavigationDirection = delta < 0 ? .up : .down
        if let destination = SegmentedEditorNavigation.step(
            from: .checklistItem(blockID: blockID, itemID: itemID),
            direction: direction,
            blocks: parsed.blocks,
            gridGroups: displayLayout.gridGroups,
            displayedLinkItemIDs: { self.displayedLinkItemIDs(for: $0) },
            acceptsPluginBlockFocus: { self.acceptsPluginBlockFocus(language: $0, source: $1) }
        ) {
            if case .checklistItem(_, let nextID) = destination {
                activateChecklistFocus(itemID: nextID, proxy: proxy)
            }
            applyNavigationDestination(destination)
        }
    }

    func appendNewItem(blockIndex: Int) {
        guard allowsEditing else { return }
        if blockIndex < parsed.blocks.count,
           case .checklist(let checklistID, let items) = parsed.blocks[blockIndex],
           let existingEmpty = items.last,
           existingEmpty.linkTarget == nil,
           existingEmpty.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            setSelection(.checklistItem(blockID: checklistID, itemID: existingEmpty.id), pruneEmptyProse: false)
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
            if blockIndex < parsed.blocks.count {
                setSelection(.checklistItem(blockID: parsed.blocks[blockIndex].id, itemID: newItem.id), pruneEmptyProse: false)
            }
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

    /// Remove rows from the document while preserving the identities of surviving blocks.
    private static func removeLinkRows(
        _ ids: Set<UUID>, at index: Int, in document: inout SegmentedDocument
    ) -> Bool {
        guard case .linkList(let blockID, var items) = document.blocks[index] else { return false }
        items.removeAll { ids.contains($0.id) }
        if items.isEmpty {
            document.blocks.remove(at: index)
            mergeAdjacentProseBlocks(&document.blocks)
            return true
        }
        document.blocks[index] = .linkList(id: blockID, items: items)
        return false
    }

    func deleteLinkedNote(
        blockID: UUID, item: SegmentedLinkListItem, target: WorkspaceStore.LinkedNoteDeletion
    ) async throws -> Bool {
        flushPendingPersist()
        guard allowsEditing, pendingPersistScope == nil,
              let store, let base = editSnapshot,
              NoteDocument(base.markdown).body.utf16.elementsEqual(persistedBody.utf16),
              store.pathCatalog.resolveNoteLink(item.target, from: path) == target.path,
              linkListProjection(for: blockID).displayed.contains(item),
              let index = parsed.blocks.firstIndex(where: { $0.id == blockID }) else { return false }
        var document = parsed
        _ = Self.removeLinkRows([item.id], at: index, in: &document)
        let body = SegmentedDocumentCodec.applyingChanges(
            from: persistedDocument, to: document, in: persistedBody, pluginFenceLanguages: pluginFenceLanguages
        )
        let source = path
        guard let saved = try await store.deleteLinkedNote(target, from: source, base: base, body: body)
        else { return false }

        if path == source, self.store === store {
            // Text undo cannot restore a deleted destination.
            activeCoalescedTypingEntry = nil
            undoManager.resetSessionHistory()
            if pendingPersistScope == nil {
                loadFromBody(saved)
            } else {
                receiveExternalBody(saved)
            }
        }
        return true
    }

    func removeLinkListItems(blockID: UUID, itemIDs: Set<UUID>) {
        guard allowsEditing,
              !itemIDs.isEmpty,
              let blockIndex = parsed.blocks.firstIndex(where: { $0.id == blockID }),
              case .linkList(_, let items) = parsed.blocks[blockIndex] else { return }
        flushPendingPersist()

        // Reconcile against currently displayed items so hidden/archived rows are never silently deleted.
        let displayedBefore = linkListProjection(for: blockID).displayed
        let allowedIDs = Set(displayedBefore.map(\.id))
        let targetIDs = itemIDs.intersection(allowedIDs)
        guard !targetIDs.isEmpty else {
            reconcileSelection()
            return
        }

        let targetByID = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0.target) })
        let selectedTargets = displayedBefore.filter { targetIDs.contains($0.id) }.map(\.target)
        let beforeSelection: UndoSelection = {
            if case .linkListRows(let activeID, let rows) = selection,
               activeID == blockID,
               let anchorTarget = targetByID[rows.anchorID],
               let focusTarget = targetByID[rows.focusID],
               !selectedTargets.isEmpty {
                return .linkListRows(
                    blockIndex: blockIndex,
                    selectedTargets: selectedTargets,
                    anchorTarget: anchorTarget,
                    focusTarget: focusTarget
                )
            }
            let firstTarget = selectedTargets.first ?? ""
            let lastTarget = selectedTargets.last ?? firstTarget
            return .linkListRows(
                blockIndex: blockIndex,
                selectedTargets: selectedTargets,
                anchorTarget: firstTarget,
                focusTarget: lastTarget
            )
        }()

        let firstRemovedDisplayedIdx = displayedBefore.firstIndex(where: { targetIDs.contains($0.id) }) ?? 0

        let hadPrevProse: (id: UUID, length: Int)? = {
            guard blockIndex > 0, case .prose(let prevID, let prevText) = parsed.blocks[blockIndex - 1] else { return nil }
            return (prevID, (prevText as NSString).length)
        }()
        let actionName = targetIDs.count == 1 ? "Remove Link" : "Remove \(targetIDs.count) Links"

        if Self.removeLinkRows(targetIDs, at: blockIndex, in: &parsed) {
            if let prev = hadPrevProse {
                let afterSel = UndoSelection.prose(blockIndex: blockIndex - 1, range: NSRange(location: prev.length, length: 0))
                persist(scope: .document, undoActionName: actionName, isStructural: true, selectionBefore: beforeSelection, selectionAfter: afterSel)
                focusProseBlock(prev.id, at: prev.length)
            } else if blockIndex < parsed.blocks.count, case .prose(let nextID, _) = parsed.blocks[blockIndex] {
                let afterSel = UndoSelection.prose(blockIndex: blockIndex, range: NSRange(location: 0, length: 0))
                persist(scope: .document, undoActionName: actionName, isStructural: true, selectionBefore: beforeSelection, selectionAfter: afterSel)
                focusProseBlock(nextID, at: 0)
            } else if !parsed.blocks.isEmpty {
                let insertIdx = min(blockIndex, parsed.blocks.count)
                let anchor = SegmentedEditorNavigation.gapAnchor(forBoundaryIndex: insertIdx, in: parsed.blocks)
                let afterSel = UndoSelection.gapCursor(anchor)
                persist(scope: .document, undoActionName: actionName, isStructural: true, selectionBefore: beforeSelection, selectionAfter: afterSel)
                selectGapCursor(anchor)
            } else {
                setSelection(nil, pruneEmptyProse: false)
                persist(scope: .document, undoActionName: actionName, isStructural: true, selectionBefore: beforeSelection, selectionAfter: .none)
                responderFocusToken &+= 1
            }
            return
        }

        let remainingDisplayed = linkListProjection(for: blockID).displayed
        let afterSelection: UndoSelection
        let nextRowSelection: LinkRowSelection?
        if !remainingDisplayed.isEmpty {
            let nextIdx = min(firstRemovedDisplayedIdx, remainingDisplayed.count - 1)
            let nextItem = remainingDisplayed[nextIdx]
            nextRowSelection = LinkRowSelection(single: nextItem.id)
            afterSelection = .linkListRows(
                blockIndex: blockIndex,
                selectedTargets: [nextItem.target],
                anchorTarget: nextItem.target,
                focusTarget: nextItem.target
            )
        } else {
            nextRowSelection = nil
            let anchor = SegmentedEditorNavigation.gapAnchor(forBoundaryIndex: blockIndex, in: parsed.blocks)
            afterSelection = .gapCursor(anchor)
        }

        persist(
            scope: .document,
            undoActionName: actionName,
            isStructural: true,
            selectionBefore: beforeSelection,
            selectionAfter: afterSelection
        )

        // If removing rows caused the codec to demote a remaining 1-item link list into an adjacent plain bullet list,
        // keep `parsed` synchronized with `persistedDocument`.
        if persistedDocument.blocks.count != parsed.blocks.count {
            parsed = persistedDocument
            reconcileSelection()
            return
        }

        if let nextRowSelection {
            setSelection(.linkListRows(blockID: blockID, rows: nextRowSelection), pruneEmptyProse: false)
        } else {
            let anchor = SegmentedEditorNavigation.gapAnchor(forBoundaryIndex: blockIndex, in: parsed.blocks)
            if isGapBoundary(at: blockIndex) {
                selectGapCursor(anchor)
            } else {
                setSelection(nil, pruneEmptyProse: false)
            }
        }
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
        let visible = linkListProjection(for: blockID).displayed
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
