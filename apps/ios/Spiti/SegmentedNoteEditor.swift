import NotesPeer
import SpitiPluginKit
import SwiftUI
import UniformTypeIdentifiers
import UIKit

final class EditorFlushHandle {
    var flush: (() -> Void)?
    var dismissEditing: (() -> Void)?
    var captureBlockInsertion: (() -> SegmentedEditorSession.CapturedBlockInsertion?)?
    var promoteDraftPath: ((String) -> Void)?
}

struct SegmentedNoteEditor: View {
    let store: WorkspaceStore
    var sync: WorkspaceSyncCoordinator? = nil
    let path: String?
    var movedFromPath: String? = nil
    let bodyText: String
    var bodySourceOffsetUTF16: Int = 0
    let allowsEditing: Bool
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
    var isDraft: Bool = false

    let onTapIcon: () -> Void
    let onShowProperties: () -> Void
    let onHideProperties: () -> Void
    let onPropertyChange: (WorkspacePropertyMutation) throws -> Void
    let imageProvider: (String) -> UIImage?

    let onEdit: (_ original: String, _ updated: String, _ snapshot: PeerNoteEditSnapshot?) -> Bool
    let onOpenLinkedTarget: (String, OpenDisposition?) -> Void
    var onOpenWorkspacePage: ((String) -> Void)? = nil
    let onOpenCreatedPage: (String) -> Void
    let onOpenPendingSubNote: (MarkdownBlock) -> Void
    var onOpenSubNote: ((PendingSubNote) -> Void)? = nil
    let onOpenTag: (String) -> Void
    var onArchiveLink: ((String) -> Void)? = nil
    var folderSort: SortSpec = .defaultFolder
    var collapseWindow: FolderCollapseWindow = .default
    var onChangeFolderSort: ((SortSpec) -> Void)? = nil
    var onChangeCollapseWindow: ((FolderCollapseWindow) -> Void)? = nil
    let onOpenLightbox: (LightboxContent) -> Void
    let onTapAttachmentFile: (URL) -> Void
    let onAttach: (EditorAttachmentAction) -> Void
    var canTakePhoto: Bool = false
    var ensureNotePathForAttachment: (() -> String?)? = nil
    var onAttachmentRejected: (() -> Void)? = nil
    let onDismissKeyboard: () -> Void
    let onFocusChange: (Bool) -> Void
    let onSelectionChange: (Range<Int>?) -> Void

    private func openInlineViewResult(_ target: String) {
        if let onOpenWorkspacePage {
            onOpenWorkspacePage(target)
        } else {
            onOpenLinkedTarget(target.hasPrefix("/") ? target : "/" + target, nil)
        }
    }

    private final class InitialLoadTracker {
        var hasLoaded = false; var loadedPath: String?; var inPlaceTransitionTarget: String?
    }

    private var resolvedStoragePath: String {
        path ?? ""
    }

    @MainActor
    private final class PluginSelectionBox {
        let registrationID = UUID()
        let overlayDismiss = EditorOverlayDismissTracker()
        var latest: PluginEditorSelection?
        var bodyOffset: Int = 0
        var logicalPath: String = ""
    }

    @Environment(\.isActiveWorkspacePane) private var isActiveWorkspacePane
    @Environment(\.activeEditorTarget) private var activeEditorTarget
    @Environment(\.workspaceWindowSceneID) private var workspaceWindowSceneID
    @State private var revealedSwipeRow: UUID?
    @State private var session = SegmentedEditorSession()
    @State private var deletionCandidates: (storeID: ObjectIdentifier, path: String, targets: Set<String>)?
    @State private var initialLoadTracker = InitialLoadTracker()
    @State private var pluginSelectionBox = PluginSelectionBox()
    @State private var toolbarModeState = EditorToolbarModeState()
    @State private var lastInsertToken: Int = 0
    @State private var lastFocusTitleTrigger: Int = 0
    @State private var imageDropInsertionIndex: Int?
    @State private var pluginBlockBoxRegistry = PluginBlockBoxRegistry()
    @State private var blockHeights: [UUID: CGFloat] = [:]
    @State private var tileWidths: [UUID: CGFloat] = [:]
    @State private var audioCoordinator = AudioPlaybackCoordinator()
    @State private var observedPluginDecorationsRevision: Int = 0
    @State private var observedBlockHostRevision: Int = 0
    @State private var observedPluginFenceLanguages: Set<String>? = nil
    @State private var annotationFocus: EditorAnnotationFocus = .none
    @State private var proseBlockFrames: [UUID: CGRect] = [:]
    @State private var proseLocalAnchorRects: [UUID: [EditorAnchorKey: CGRect]] = [:]
    @State private var activeField: ActiveField?

    enum ActiveField: Hashable {
        case title
        case checklistItem(UUID)
        case quickNote(UUID)
    }

    private var accent: Color {
        Color.spitiAccent
    }

    private var imageDropIndicator: some View {
        RoundedRectangle(cornerRadius: 1.5, style: .continuous)
            .fill(accent)
            .frame(height: 3)
            .padding(.horizontal, 20)
            .transition(.opacity)
    }

    private func handleProseSelectionChanged(
        blockID: UUID,
        fallbackText: String,
        logicalNotePath: String,
        range: NSRange
    ) {
        session.updateProseSelection(blockID: blockID, selection: range)
        guard let span = session.sourceRange(for: blockID) else { return }
        let currentText: String
        if let currentBlock = session.parsed.blocks.first(where: { $0.id == blockID }),
           case .prose(_, let current) = currentBlock {
            currentText = current
        } else {
            currentText = fallbackText
        }
        let ns = currentText as NSString
        let loc = max(0, min(range.location, ns.length))
        let len = max(0, min(range.length, ns.length - loc))
        let selectedText = len > 0 ? ns.substring(with: NSRange(location: loc, length: len)) : ""
        let fullStart = bodySourceOffsetUTF16 + span.location + loc
        pluginSelectionBox.latest = PluginEditorSelection(
            logicalPath: logicalNotePath,
            utf16SourceRange: fullStart..<(fullStart + len),
            selectedText: selectedText
        )
        if toolbarModeState.activeMode != nil {
            let hasSel = (len > 0)
            if toolbarModeState.hasSelection != hasSel {
                toolbarModeState.hasSelection = hasSel
            }
        }
    }

    private func handleProseSourceSelection(
        blockID: UUID,
        fallbackText: String,
        logicalNotePath: String,
        selection: Range<Int>?
    ) {
        guard (session.focusedProseID == blockID || !allowsEditing),
              let span = session.sourceRange(for: blockID) else { return }
        if session.focusedProseID == blockID {
            onSelectionChange(selection.map { ($0.lowerBound + span.location)..<($0.upperBound + span.location) })
        }
        guard !isDraft,
              let selection,
              !selection.isEmpty,
              let activeMode = toolbarModeState.activeMode else { return }
        let currentText: String
        if let currentBlock = session.parsed.blocks.first(where: { $0.id == blockID }),
           case .prose(_, let current) = currentBlock {
            currentText = current
        } else {
            currentText = fallbackText
        }
        let ns = currentText as NSString
        let loc = max(0, min(selection.lowerBound, ns.length))
        let len = max(0, min(selection.count, ns.length - loc))
        let selectedText = len > 0 ? ns.substring(with: NSRange(location: loc, length: len)) : ""
        let fullStart = bodySourceOffsetUTF16 + span.location + loc
        let settled = PluginEditorSelection(
            logicalPath: logicalNotePath,
            utf16SourceRange: fullStart..<(fullStart + len),
            selectedText: selectedText
        )
        pluginSelectionBox.latest = settled
        store.pluginHost.notifyEditorSelectionSettled(settled, mode: activeMode)
    }

    private func handlePluginSelectionActions(
        blockID: UUID,
        logicalNotePath: String,
        blockRange: NSRange,
        selectedText: String
    ) -> [PluginEditorSelectionAction] {
        guard !isDraft, let span = session.sourceRange(for: blockID) else { return [] }
        let fullStart = bodySourceOffsetUTF16 + span.location + blockRange.location
        let selection = PluginEditorSelection(
            logicalPath: logicalNotePath,
            utf16SourceRange: fullStart..<(fullStart + blockRange.length),
            selectedText: selectedText
        )
        pluginSelectionBox.latest = selection
        return store.pluginHost.editorSelectionActions(for: selection)
    }

    private func handleLinkListInlineFocusChanged(blockID: UUID, focused: Bool) {
        if focused {
            session.flushPendingPersist()
            session.setSelection(.linkListEdit(blockID: blockID))
            activeField = nil
            onFocusChange(true)
        } else {
            session.clearSelectionIfMatches(.linkListEdit(blockID: blockID))
            session.flushPendingPersist()
            if !session.isAnyBlockFocused && activeField == nil {
                onFocusChange(false)
            }
        }
    }

    private func handleTableFocusChanged(blockID: UUID, focused: Bool, proxy: ScrollViewProxy) {
        if focused {
            session.flushPendingPersist()
            session.setSelection(.table(blockID: blockID))
            activeField = nil
            onFocusChange(true)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) {
                withAnimation(.easeOut(duration: 0.25)) {
                    proxy.scrollTo(blockID, anchor: UnitPoint(x: 0.5, y: 0.35))
                }
            }
        } else {
            session.clearSelectionIfMatches(.table(blockID: blockID))
            session.flushPendingPersist()
            if !session.isAnyBlockFocused && activeField == nil {
                onFocusChange(false)
            }
        }
    }

    private func mergedAnchorRects() -> [EditorAnchorKey: CGRect] {
        var merged: [EditorAnchorKey: CGRect] = [:]
        for (blockID, localRects) in proseLocalAnchorRects {
            guard let blockFrame = proseBlockFrames[blockID] else { continue }
            for (key, localRect) in localRects {
                let globalRect = CGRect(
                    x: blockFrame.minX + localRect.minX,
                    y: blockFrame.minY + localRect.minY,
                    width: localRect.width,
                    height: localRect.height
                )
                if let existing = merged[key] {
                    if globalRect.minY < existing.minY {
                        merged[key] = globalRect
                    }
                } else {
                    merged[key] = globalRect
                }
            }
        }
        return merged
    }

    private func setPluginToolbarMode(_ nextMode: PluginScopedID?, logicalNotePath: String) {
        let effectiveNext = isDraft ? nil : nextMode
        let previous = toolbarModeState.activeMode
        if previous == effectiveNext {
            if effectiveNext != nil {
                toolbarModeState.revision &+= 1
            }
            return
        }
        toolbarModeState.activeMode = effectiveNext
        toolbarModeState.revision &+= 1
        if effectiveNext == nil {
            toolbarModeState.hasSelection = false
        } else {
            toolbarModeState.hasSelection = (pluginSelectionBox.latest?.isCollapsed == false)
        }
        session.setKeyboardEditingToolbarSuppressed(effectiveNext != nil)
        if let previous {
            store.pluginHost.notifyEditorToolbarModeDismissed(previous, logicalPath: logicalNotePath)
        }
    }

    private func registerPluginEditorHandlers(logicalNotePath: String, isActivePane: Bool, proxy: ScrollViewProxy) {
        let selectionBox = pluginSelectionBox; let currentSession = session; let modeState = toolbarModeState
        selectionBox.logicalPath = logicalNotePath; selectionBox.bodyOffset = bodySourceOffsetUTF16
        store.pluginHost.registerEditorPane(
            id: selectionBox.registrationID,
            binding: SpitiPluginHost.EditorPaneBinding(
                sceneID: ActiveSceneTracker.registrationID(for: workspaceWindowSceneID),
                logicalPath: logicalNotePath, isActivePane: isActivePane,
                selectionProvider: { selectionBox.latest }, toolbarModeProvider: { modeState.activeMode },
                handleCommand: { command in
                    switch command {
                    case .scrollToSourceRange(let fullRange, _):
                        let targetBodyOffset = max(0, fullRange.lowerBound - selectionBox.bodyOffset)
                        for block in currentSession.parsed.blocks {
                            guard case .prose(let blockID, _) = block, let span = currentSession.sourceRange(for: blockID),
                                  targetBodyOffset >= span.location && targetBodyOffset <= NSMaxRange(span) else { continue }
                            let localStart = max(0, targetBodyOffset - span.location)
                            let localEnd = max(localStart, min(span.length, (fullRange.upperBound - selectionBox.bodyOffset) - span.location))
                            proxy.scrollTo(blockID, anchor: .center)
                            currentSession.focusProseBlock(blockID, selection: NSRange(location: localStart, length: localEnd - localStart))
                            return true
                        }
                        return false
                    case .focusDecoration(let scopedID):
                        selectionBox.overlayDismiss.fireIfNeeded(); annotationFocus = .decoration(scopedID); return true
                    case .presentOverlay(let overlay, let onDismiss):
                        guard allowsEditing, !isDraft else { return false }
                        selectionBox.overlayDismiss.track(invocationID: overlay.invocationID, onDismiss: onDismiss)
                        annotationFocus = .overlay(overlay); return true
                    case .setToolbarMode(let mode):
                        setPluginToolbarMode(mode, logicalNotePath: logicalNotePath); return true
                    case .invalidateToolbar:
                        if modeState.activeMode != nil { modeState.revision &+= 1 }; return true
                    }
                }
            )
        )
    }

    private enum AtomicBlockOpenAction {
        case lightbox(LightboxContent)
        case quickLook(URL)
    }

    private func atomicBlockOpenAction(for blockID: UUID) -> AtomicBlockOpenAction? {
        guard let block = session.parsed.blocks.first(where: { $0.id == blockID }) else { return nil }
        switch block {
        case .attachment(_, _, let target):
            let resolved = store.resolveAssetPath(target, relativeTo: resolvedStoragePath) ?? target
            let kind = WorkspacePath.attachmentKind(for: resolved)
            if kind == .image {
                guard let gallery = session.imageGallerySession(
                    startingAt: blockID,
                    resolveAssetPath: { store.resolveAssetPath($0, relativeTo: resolvedStoragePath) }
                ) else {
                    return nil
                }
                return .lightbox(.photos(gallery, store: store))
            }
            if let localURL = store.localAssetURL(for: resolved) {
                return .quickLook(localURL)
            }
            return nil
        case .mermaid(_, let rawCode, _):
            guard MermaidFlowchartParser.parse(rawCode) != nil else { return nil }
            return .lightbox(.mermaid(
                code: rawCode,
                allowsEditing: allowsEditing,
                onRequestEdit: allowsEditing ? { [weak session] in
                    session?.editingMermaidBlockID = blockID
                } : nil
            ))
        default:
            return nil
        }
    }

    @discardableResult
    private func openAtomicBlock(_ blockID: UUID) -> Bool {
        guard let action = atomicBlockOpenAction(for: blockID) else { return false }
        switch action {
        case .lightbox(let content):
            onOpenLightbox(content)
        case .quickLook(let url):
            onTapAttachmentFile(url)
        }
        return true
    }

    @ViewBuilder
    private func mermaidBlockView(blockID: UUID, rawCode: String, blockIndex: Int) -> some View {
        SegmentedMermaidSection(
            rawCode: rawCode,
            appearance: appearance,
            allowsEditing: allowsEditing,
            isEditingSheetPresented: Binding(
                get: { session.editingMermaidBlockID == blockID },
                set: { presented in
                    if presented {
                        session.editingMermaidBlockID = blockID
                    } else if session.editingMermaidBlockID == blockID {
                        session.editingMermaidBlockID = nil
                    }
                }
            ),
            onUpdateRawCode: { updatedRaw in
                session.updateMermaidBlock(blockID: blockID, rawCode: updatedRaw)
            },
            onExpand: {
                _ = openAtomicBlock(blockID)
            },
            onDelete: {
                session.deleteAtomicBlock(blockID: blockID)
            }
        )
        .overlay {
            if session.selectedBlockID == blockID {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(Color.primary.opacity(0.65), lineWidth: 2.5)
                    .allowsHitTesting(false)
            }
        }
        .id(blockID)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { blockHeights[blockID] = $0 }
        .onDrop(
            of: WorkspaceMedia.acceptedDropTypes,
            delegate: EditorImageBlockDropDelegate(
                allowsEditing: allowsEditing,
                blockIndex: blockIndex,
                extent: blockHeights[blockID] ?? 160,
                insertionIndex: $imageDropInsertionIndex,
                onDropAttachments: { result, targetIndex in
                    session.insertAttachments(result, at: .atBlockIndex(targetIndex))
                }
            )
        )
    }

    @ViewBuilder
    private func imageGalleryView(galleryID: UUID, entries: [ImageGalleryEntry]) -> some View {
        let columnCount = max(1, min(session.galleryColumnCount, entries.count))
        let columns = Array(repeating: GridItem(.flexible(), spacing: 8), count: columnCount)
        let lastBlockID = entries.last?.blockID
        LazyVGrid(columns: columns, spacing: 8) {
            ForEach(entries) { entry in
                imageGalleryTile(entry: entry, isLastInGallery: entry.blockID == lastBlockID)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 4)
        .id(galleryID)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("inline-image-gallery")
    }

    @ViewBuilder
    private func imageGalleryTile(entry: ImageGalleryEntry, isLastInGallery: Bool) -> some View {
        let isSelected = session.selectedBlockID == entry.blockID
        let isCursorPlaced = session.isAnyBlockFocused || activeField != nil
        let resolvedAssetPath = store.resolveAssetPath(entry.target, relativeTo: resolvedStoragePath)
        let assetMeta = resolvedAssetPath.flatMap { store.assetMeta(for: $0) }
        let localURL = resolvedAssetPath.flatMap { store.localAssetURL(for: $0) }
        let uiImage = imageProvider(entry.target)
        let displayFilename: String = {
            if let name = (resolvedAssetPath ?? entry.target).split(separator: "/").last, !name.isEmpty {
                return String(name)
            }
            return entry.label.isEmpty ? "Photo" : entry.label
        }()
        let handleTap = {
            if allowsEditing && isCursorPlaced && !isSelected {
                session.selectAtomicBlock(entry.blockID)
                onFocusChange(true)
            } else {
                _ = openAtomicBlock(entry.blockID)
            }
        }

        Group {
            if localURL == nil && assetMeta != nil {
                VStack(spacing: 6) {
                    ProgressView()
                    Text(displayFilename)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Text("Downloading…")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
                .padding(10)
            } else if let uiImage {
                Image(uiImage: uiImage)
                    .resizable()
                    .scaledToFit()
                    .padding(4)
            } else {
                VStack(spacing: 6) {
                    Image(systemName: "photo")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                    Text(entry.label.isEmpty ? "Photo unavailable" : entry.label)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                }
                .padding(10)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: 200)
        .background(
            Color(uiColor: .secondarySystemGroupedBackground),
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(
                    isSelected ? Color.primary.opacity(0.7) : Color.primary.opacity(0.08),
                    lineWidth: isSelected ? 2.5 : 1
                )
                .allowsHitTesting(false)
        }
        .overlay(alignment: .leading) {
            if imageDropInsertionIndex == entry.blockIndex {
                RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                    .fill(accent)
                    .frame(width: 3)
                    .padding(.vertical, 6)
                    .offset(x: -5.5)
                    .allowsHitTesting(false)
            }
        }
        .overlay(alignment: .trailing) {
            if isLastInGallery && imageDropInsertionIndex == entry.blockIndex + 1 {
                RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                    .fill(accent)
                    .frame(width: 3)
                    .padding(.vertical, 6)
                    .offset(x: 5.5)
                    .allowsHitTesting(false)
            }
        }
        .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .onTapGesture(perform: handleTap)
        .contextMenu {
            Button {
                _ = openAtomicBlock(entry.blockID)
            } label: {
                Label("View Full Size", systemImage: "arrow.up.left.and.arrow.down.right")
            }
            if allowsEditing {
                Button(role: .destructive) {
                    session.deleteAtomicBlock(blockID: entry.blockID)
                } label: {
                    Label("Delete Attachment", systemImage: "trash")
                }
            }
        }
        .id(entry.blockID)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { tileWidths[entry.blockID] = $0 }
        .onDrop(
            of: WorkspaceMedia.acceptedDropTypes,
            delegate: EditorImageBlockDropDelegate(
                allowsEditing: allowsEditing,
                blockIndex: entry.blockIndex,
                extent: tileWidths[entry.blockID] ?? 180,
                axis: .horizontal,
                insertionIndex: $imageDropInsertionIndex,
                onDropAttachments: { result, targetIndex in
                    session.insertAttachments(result, at: .atBlockIndex(targetIndex))
                }
            )
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(entry.label.isEmpty ? "Photo" : entry.label)
        .accessibilityValue(isSelected ? "Selected" : "")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { handleTap() }
        .accessibilityIdentifier("inline-gallery-tile")
    }

    private func acknowledgeAgentSelection() {
        guard let path,
              liveMarkers.contains(where: { $0.actorID != nil }),
              session.path == path, session.flushPendingPersist() else { return }
        store.notes.acknowledgeEditPreview(path: path, markdown: store.text(for: path))
    }

    private func isInPlacePathTransition(from previousPath: String?, to newPath: String?) -> Bool {
        (previousPath == nil && newPath != nil && session.path == newPath)
            || (previousPath != nil && newPath != nil && movedFromPath == previousPath && previousPath != newPath)
    }

    private func syncSessionContext() {
        let isInitialLoad = !initialLoadTracker.hasLoaded
        let previousPath = initialLoadTracker.loadedPath
        let isPathSwitch = (!isInitialLoad && previousPath != path)
        let inPlaceTransition = isPathSwitch && isInPlacePathTransition(from: previousPath, to: path)
        if isPathSwitch { initialLoadTracker.inPlaceTransitionTarget = inPlaceTransition ? path : nil }
        if isPathSwitch && !inPlaceTransition {
            // Flush any pending debounced edit on the outgoing note before switching session context.
            session.flushPendingPersist()
            audioCoordinator.pause()
        }
        session.store = store
        session.path = resolvedStoragePath
        session.showsProperties = showsProperties
        session.syncLinkListDisplayOptions(LinkListDisplayOptions(
            folderSort: folderSort,
            collapseWindow: collapseWindow,
            allowsFolderSortControls: onChangeFolderSort != nil
        ))
        session.liveMarkers = liveMarkers
        session.onAttach = onAttach
        session.canTakePhoto = canTakePhoto
        session.ensureNotePathForAttachment = ensureNotePathForAttachment
        session.onAttachmentRejected = onAttachmentRejected
        session.liveHighlights = liveHighlights
        session.onEdit = { [weak session] original, updated in
            onEdit(original, updated, session?.snapshotForEdit())
        }
        session.onHideProperties = onHideProperties
        session.onOpenLinkedTarget = { target in onOpenLinkedTarget(target, nil) }
        session.onOpenPendingSubNote = onOpenPendingSubNote
        session.onDismissKeyboard = onDismissKeyboard
        session.onRequestActiveField = { field in
            activeField = field
        }
        if isInitialLoad || isPathSwitch {
            initialLoadTracker.hasLoaded = true
            initialLoadTracker.loadedPath = path
            session.allowsEditing = allowsEditing
            if isInitialLoad || (!inPlaceTransition || session.persistedBody != bodyText) {
                session.loadFromBody(bodyText, preserveBlockIDs: !isPathSwitch || inPlaceTransition)
            }
        }
        flushHandle?.flush = { [weak session] in
            session?.flushPendingPersist()
        }
        flushHandle?.promoteDraftPath = { [weak session] newPath in
            session?.promoteDraftPath(newPath)
        }
        flushHandle?.captureBlockInsertion = { [weak session] in session?.captureBlockInsertion() }
        flushHandle?.dismissEditing = { [weak session] in
            session?.flushPendingPersist()
            session?.dismissEditing()
            activeField = nil
            onFocusChange(false)
        }
    }

    var body: some View {
        let _ = syncSessionContext()
        let _ = store.assetRevisionTick
        let _ = observedPluginDecorationsRevision
        let logicalNotePath = path.map { store.pathCatalog.logicalPath(forStorage: $0) } ?? ""
        let _ = {
            pluginSelectionBox.bodyOffset = bodySourceOffsetUTF16
            pluginSelectionBox.logicalPath = logicalNotePath
        }()
        let noteDecorations = isDraft ? [] : store.pluginHost.editorDecorations(for: logicalNotePath)
        let activeOverlay: PluginEditorOverlay? = {
            guard !isDraft,
                  let overlay = annotationFocus.activeOverlay,
                  overlay.logicalPath == logicalNotePath else { return nil }
            return overlay
        }()
        let resolvedAnchorRects = mergedAnchorRects()
        let deletionStoreID = ObjectIdentifier(store)
        let deletionSource = allowsEditing && session.parsed.blocks.contains {
            if case .linkList = $0 { return true }
            return false
        } ? path : nil
        GeometryReader { geo in
            let presentationMode = EditorMarginLayout.presentationMode(viewportWidth: geo.size.width)
            let hasAnnotations = noteDecorations.contains(where: \.showsPreview) || annotationFocus.anchorKey != nil
            let showsMarginRail: Bool = {
                if case .marginRail = presentationMode, hasAnnotations {
                    return true
                }
                return false
            }()
            let railWidth: CGFloat = {
                if case .marginRail(let width) = presentationMode {
                    return width
                }
                return 0
            }()
            let availableContentWidth = min(
                max(0, geo.size.width - (showsMarginRail ? railWidth + EditorMarginLayout.defaultRailSpacing : 0)),
                EditorMarginLayout.defaultContentMaxWidth
            )
            let galleryColumnCount = availableContentWidth < 560 ? 2 : 3
            let displayLayout = session.displayLayout
            let galleryEndIndices: Set<Int> = Set(displayLayout.items.compactMap { item in
                if case .imageGallery(_, let entries) = item {
                    return entries.last.map { $0.blockIndex + 1 }
                }
                return nil
            })
            ScrollViewReader { proxy in
                ScrollView {
                    HStack(alignment: .top, spacing: showsMarginRail ? EditorMarginLayout.defaultRailSpacing : 0) {
                        LazyVStack(alignment: .leading, spacing: 10) {
                        Color.clear
                            .frame(height: 0)
                            .id("segmented-editor-top")
                        // Document Title (+ inline page icon button)
                        if showsDocumentTitle {
                            HStack(alignment: .center, spacing: 10) {
                                let iconText = pageIcon.flatMap {
                                    $0.isEmpty || WorkspacePath.attachmentKind(for: $0) == .image ? nil : $0
                                }
                                if pageIconImage != nil || iconText != nil || (isContact && showsProperties && allowsEditing) {
                                    PageIconButton(
                                        text: iconText,
                                        image: pageIconImage,
                                        allowsEditing: allowsEditing,
                                        action: onTapIcon
                                    )
                                }

                                if allowsEditing {
                                    NoteTitleTextView(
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
                                        ),
                                        documentUndoManager: session.undoManager,
                                        onMoveDown: {
                                            if session.moveFocusFromTitleDown() {
                                                activeField = nil
                                            }
                                        }
                                    )
                                    .accessibilityIdentifier("segmented-note-title")
                                } else {
                                    let readTitle = WorkspaceArchiveDisplay.titled(session.parsed.title, isArchived: isArchived)
                                    Text(readTitle.isEmpty ? "Title" : readTitle)
                                        .font(AppearanceTypography.titleSwiftUIFont(for: appearance))
                                        .foregroundStyle(readTitle.isEmpty ? .tertiary : .primary)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .accessibilityIdentifier("segmented-note-title")
                                }
                            }
                            .padding(.horizontal, 20)
                            .padding(.top, 8)
                            .onDrop(
                                of: WorkspaceMedia.acceptedDropTypes,
                                delegate: EditorImageSlotDropDelegate(
                                    allowsEditing: allowsEditing,
                                    targetIndex: 0,
                                    insertionIndex: $imageDropInsertionIndex,
                                    onDropAttachments: { result, targetIndex in
                                        session.insertAttachments(result, at: .atBlockIndex(targetIndex))
                                    }
                                )
                            )
                        }

                        // Inline contact properties stay below the title while editing a Contact;
                        // regular note properties live in the trailing inspector sidebar (Mac/iPad) or sheet (iPhone).
                        if isContact && canShowProperties && showsProperties {
                            InlinePropertiesPanel(
                                source: propertiesSource,
                                roster: roster,
                                isContact: isContact,
                                isReadOnly: !allowsEditing,
                                allowsArchiving: true,
                                workspacePropertyKeys: workspacePropertyKeys,
                                hiddenEditablePropertyKeys: store.pluginHost.pluginOwnedPropertyKeys,
                                propertyRegistry: store.propertyRegistry,
                                workspacePaths: store.allLogicalPaths,
                                onChangePropertyType: { key, type in
                                    try? store.setPropertyType(type, forKey: key)
                                },
                                onOpenPath: onOpenWorkspacePage,
                                onChange: onPropertyChange,
                                onHide: onHideProperties
                            )
                            .padding(.horizontal, 20)
                            .padding(.bottom, 4)
                        }

                        // Alternating Rich Prose, Native Checklist, Image, and Gallery Blocks
                        ForEach(displayLayout.items) { displayItem in
                            switch displayItem {
                            case .imageGallery(let galleryID, let entries):
                                let firstIndex = entries[0].blockIndex
                                if allowsEditing, session.isGapBoundary(at: firstIndex) {
                                    let anchor = GapAnchor.before(blockID: entries[0].blockID)
                                    EditorGapSlotView(
                                        isActive: session.gapCursorAnchor == anchor,
                                        accessibilityID: "editor-gap-slot-\(firstIndex)",
                                        onTap: {
                                            activeField = nil
                                            session.selectGapCursor(anchor)
                                            onFocusChange(true)
                                        }
                                    )
                                }
                                imageGalleryView(galleryID: galleryID, entries: entries)

                            case .block(let blockIndex, let block):
                            if imageDropInsertionIndex == blockIndex,
                               !galleryEndIndices.contains(blockIndex) {
                                imageDropIndicator
                            }
                            if allowsEditing, session.isGapBoundary(at: blockIndex) {
                                let anchor = GapAnchor.before(blockID: block.id)
                                EditorGapSlotView(
                                    isActive: session.gapCursorAnchor == anchor,
                                    accessibilityID: "editor-gap-slot-\(blockIndex)",
                                    onTap: {
                                        activeField = nil
                                        session.selectGapCursor(anchor)
                                        onFocusChange(true)
                                    }
                                )
                            }
                            switch block {
                            case .prose(let blockID, let text):
                                let blockSpan = session.sourceRange(for: blockID)
                                let blockDecorations: [PluginEditorDecoration] = {
                                    guard !noteDecorations.isEmpty, let span = blockSpan else { return [] }
                                    let blockStartFull = bodySourceOffsetUTF16 + span.location
                                    let blockEndFull = blockStartFull + span.length
                                    return noteDecorations.compactMap { deco in
                                        let r = deco.utf16SourceRange
                                        switch deco.style {
                                        case .caretMarker:
                                            guard r.lowerBound >= blockStartFull && r.lowerBound <= blockEndFull else { return nil }
                                            let localPos = r.lowerBound - blockStartFull
                                            return PluginEditorDecoration(
                                                id: deco.id,
                                                pluginID: deco.pluginID,
                                                utf16SourceRange: localPos..<localPos,
                                                style: deco.style,
                                                accessibilityLabel: deco.accessibilityLabel
                                            )
                                        case .highlight:
                                            let clampedLower = max(r.lowerBound, blockStartFull)
                                            let clampedUpper = min(r.upperBound, blockEndFull)
                                            guard clampedLower < clampedUpper else { return nil }
                                            return PluginEditorDecoration(
                                                id: deco.id,
                                                pluginID: deco.pluginID,
                                                utf16SourceRange: (clampedLower - blockStartFull)..<(clampedUpper - blockStartFull),
                                                style: deco.style,
                                                accessibilityLabel: deco.accessibilityLabel
                                            )
                                        }
                                    }
                                }()
                                let blockAnchorRanges: [EditorAnchorKey: Range<Int>] = {
                                    var ranges: [EditorAnchorKey: Range<Int>] = [:]
                                    for deco in blockDecorations {
                                        let key = EditorAnchorKey.decoration(
                                            PluginScopedID(pluginID: deco.pluginID, id: deco.id)
                                        )
                                        ranges[key] = deco.utf16SourceRange
                                    }
                                    if let overlay = activeOverlay, let span = blockSpan {
                                        let blockStartFull = bodySourceOffsetUTF16 + span.location
                                        let blockEndFull = blockStartFull + span.length
                                        let r = overlay.anchorRange
                                        if r.isEmpty {
                                            if r.lowerBound >= blockStartFull && r.lowerBound <= blockEndFull {
                                                let localPos = r.lowerBound - blockStartFull
                                                ranges[.overlay(overlay.scopedID)] = localPos..<localPos
                                            }
                                        } else {
                                            let clampedLower = max(r.lowerBound, blockStartFull)
                                            let clampedUpper = min(r.upperBound, blockEndFull)
                                            if clampedLower < clampedUpper {
                                                ranges[.overlay(overlay.scopedID)] =
                                                    (clampedLower - blockStartFull)..<(clampedUpper - blockStartFull)
                                            }
                                        }
                                    }
                                    return ranges
                                }()
                                let proseMarkdownBinding = Binding<String>(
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
                                )
                                let proseActionBinding = Binding<SegmentedProseAction>(
                                    get: { session.focusedProseID == blockID ? session.proseAction : .none },
                                    set: { newAction in
                                        if session.focusedProseID == blockID { session.proseAction = newAction }
                                    }
                                )
                                let proseUndoManager: UndoManager? = session.undoManager
                                SegmentedProseTextView(
                                    markdown: proseMarkdownBinding,
                                    actionTrigger: proseActionBinding,
                                    isEditable: allowsEditing,
                                    accentUIColor: UIColor(accent),
                                    appearance: appearance,
                                    requestFocusToken: session.proseFocusTokens[blockID] ?? 0,
                                    workspaceRevisionTick: store.linkMetadataTick,
                                    linkPresentationRevision: store.pluginHost.linkPresentationInvalidator.revision,
                                    resolveLinkPresentation: { target in
                                        store.linkPresentation(for: target, from: resolvedStoragePath)
                                    },
                                    onFocusChanged: { focused in
                                        if focused {
                                            session.commitQuickNoteIfNeeded()
                                            session.pruneEmptyChecklistItems(keeping: nil)
                                            session.setSelection(.prose(blockID: blockID))
                                            onFocusChange(true)
                                        } else {
                                            session.resegmentAfterProseBlur(blockID: blockID)
                                            session.clearSelectionIfMatches(.prose(blockID: blockID))
                                            if !session.isAnyBlockFocused && activeField == nil {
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
                                        onOpenLinkedTarget(target, nil)
                                    },
                                    onOpenTag: onOpenTag,
                                    onPromoteLine: { title in
                                        session.createCompanionPage(title: title, initialNote: nil, dueISODate: nil)
                                    },
                                    onOpenCreatedPage: { target in
                                        session.flushPendingPersist()
                                        onOpenCreatedPage(target)
                                    },
                                    onCreatePageResult: { target in
                                        if let target, let resolved = store.pathCatalog.resolveNoteLink(target, from: resolvedStoragePath) {
                                            activeEditorTarget?.resolveCreatePage(resolved)
                                        } else {
                                            activeEditorTarget?.resolveCreatePage(nil)
                                        }
                                    },
                                    onSpawnChecklist: { before, itemTitle, after in
                                        session.spawnChecklistFromProse(
                                            blockIndex: blockIndex,
                                            before: before,
                                            initialTitle: itemTitle,
                                            after: after
                                        )
                                    },
                                    onAttach: onAttach,
                                    canTakePhoto: canTakePhoto,
                                    onInsertAttachments: { result, before, after in
                                        session.insertAttachments(
                                            result,
                                            at: .splittingProse(blockID: blockID, before: before, after: after)
                                        )
                                    },
                                    onBackspaceAtStart: {
                                        session.handleProseBackspaceAtStart(blockID: blockID)
                                    },
                                    onForwardDeleteWhenEmpty: {
                                        session.handleProseForwardDeleteWhenEmpty(blockID: blockID)
                                    },
                                    onForwardDeleteAtEnd: {
                                        session.handleProseForwardDeleteAtEnd(blockID: blockID)
                                    },
                                    documentUndoManager: proseUndoManager,
                                    onSelectionChanged: { range in
                                        handleProseSelectionChanged(
                                            blockID: blockID,
                                            fallbackText: text,
                                            logicalNotePath: logicalNotePath,
                                            range: range
                                        )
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
                                    requestedSourceSelection: session.focusedProseID == blockID ? session.proseFocusSelection : nil,
                                    roster: store.roster,
                                    onSourceSelection: { selection in
                                        handleProseSourceSelection(
                                            blockID: blockID,
                                            fallbackText: text,
                                            logicalNotePath: logicalNotePath,
                                            selection: selection
                                        )
                                    },
                                    autocompleteItems: { trigger in
                                        SegmentedAutocompleteItem.items(for: trigger, store: store, currentPath: resolvedStoragePath)
                                    },
                                    pluginDecorations: blockDecorations,
                                    onTapPluginDecoration: { pluginID, decorationID in
                                        store.pluginHost.handleEditorDecorationTap(
                                            pluginID: pluginID,
                                            decorationID: decorationID,
                                            logicalPath: logicalNotePath
                                        )
                                    },
                                    pluginSelectionActions: { blockRange, selectedText in
                                        handlePluginSelectionActions(
                                            blockID: blockID,
                                            logicalNotePath: logicalNotePath,
                                            blockRange: blockRange,
                                            selectedText: selectedText
                                        )
                                    },
                                    anchorMeasurementRanges: blockAnchorRanges,
                                    onAnchorRectsChanged: { rects in
                                        if rects.isEmpty {
                                            if proseLocalAnchorRects[blockID] != nil {
                                                proseLocalAnchorRects.removeValue(forKey: blockID)
                                            }
                                        } else if proseLocalAnchorRects[blockID] != rects {
                                            proseLocalAnchorRects[blockID] = rects
                                        }
                                    },
                                    toolbarSuppressionSession: session,
                                    resolveHoverTarget: { hoverID, rawTarget in
                                        NavigationHoverTarget.workspaceLink(
                                            id: hoverID,
                                            rawTarget: rawTarget,
                                            from: resolvedStoragePath,
                                            store: store,
                                            surface: .note,
                                            visibility: .always
                                        )
                                    }
                                )
                                .onGeometryChange(for: CGRect.self) { proxy in
                                    let frame = proxy.frame(in: .named("segmented-editor-content"))
                                    return CGRect(
                                        x: (frame.origin.x * 2).rounded() / 2,
                                        y: (frame.origin.y * 2).rounded() / 2,
                                        width: (frame.size.width * 2).rounded() / 2,
                                        height: (frame.size.height * 2).rounded() / 2
                                    )
                                } action: { frame in
                                    if proseBlockFrames[blockID] != frame {
                                        proseBlockFrames[blockID] = frame
                                    }
                                }
                                .padding(.horizontal, 20)
                                .id(blockID)
                                .onDisappear {
                                    proseBlockFrames.removeValue(forKey: blockID)
                                    proseLocalAnchorRects.removeValue(forKey: blockID)
                                }

                            case .linkList(let blockID, let items):
                                let projection = session.linkListProjection(for: blockID)
                                let selectedRowIDs = session.selectedLinkListRowIDs(for: blockID)
                                SegmentedLinkListSection(
                                    items: items,
                                    projection: projection,
                                    store: store,
                                    parentPath: resolvedStoragePath,
                                    appearance: appearance,
                                    allowsEditing: allowsEditing,
                                    isNoteActivelyEditing: allowsEditing && (session.isAnyBlockFocused || activeField != nil),
                                    focusRequest: session.linkListFocusRequest?.blockID == blockID ? session.linkListFocusRequest : nil,
                                    selectedRowIDs: selectedRowIDs,
                                    folderSort: folderSort,
                                    collapseWindow: collapseWindow,
                                    onChangeFolderSort: onChangeFolderSort,
                                    onChangeCollapseWindow: onChangeCollapseWindow,
                                    onToggleExpanded: {
                                        session.toggleLinkListExpanded(blockID: blockID)
                                    },
                                    onOpenLink: { target, disposition in
                                        onOpenLinkedTarget(target, disposition)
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
                                    onRemoveItems: { itemIDs in
                                        session.removeLinkListItems(blockID: blockID, itemIDs: itemIDs)
                                    },
                                    deletionCandidates: deletionCandidates?.storeID == deletionStoreID && deletionCandidates?.path == resolvedStoragePath
                                        ? (deletionCandidates?.targets ?? []) : [],
                                    onDeleteLinkedNote: { item, target in
                                        let saved = try await session.deleteLinkedNote(blockID: blockID, item: item, target: target)
                                        if deletionCandidates?.storeID == deletionStoreID, deletionCandidates?.path == resolvedStoragePath {
                                            deletionCandidates?.targets.remove(target.path)
                                        }
                                        return saved
                                    },
                                    onSelectRow: { itemID in
                                        activeField = nil
                                        session.selectLinkRow(blockID: blockID, itemID: itemID)
                                        onFocusChange(true)
                                    },
                                    onExtendRowSelection: { itemID in
                                        activeField = nil
                                        session.extendLinkRowSelection(blockID: blockID, to: itemID)
                                        onFocusChange(true)
                                    },
                                    onToggleRowSelection: { itemID in
                                        activeField = nil
                                        session.toggleLinkRowSelection(blockID: blockID, itemID: itemID)
                                        if session.isAnyBlockFocused {
                                            onFocusChange(true)
                                        }
                                    },
                                    onSelectAllRows: { preferredFocus in
                                        activeField = nil
                                        session.selectAllLinkRows(blockID: blockID, preferredFocus: preferredFocus)
                                        onFocusChange(true)
                                    },
                                    onClearRowSelection: {
                                        session.clearNonTextSelection()
                                    },
                                    onArchiveLink: allowsEditing ? onArchiveLink : nil,
                                    canArchiveLink: { store.canArchive(path: $0) },
                                    onReorder: { draggedID, targetID in
                                        session.reorderLinkListItem(blockID: blockID, draggedID: draggedID, targetID: targetID)
                                    },
                                    onMoveItem: { itemID, delta in
                                        session.moveLinkListItem(blockID: blockID, itemID: itemID, delta: delta)
                                    },
                                    onMoveFocusOut: { delta in
                                        _ = session.moveFocusOutOfLinkList(blockID: blockID, delta: delta)
                                    },
                                    onFocusChange: { focused in
                                        handleLinkListInlineFocusChanged(blockID: blockID, focused: focused)
                                    },
                                    onRequestScrollTo: { targetID in
                                        withAnimation(.easeOut(duration: 0.25)) {
                                            proxy.scrollTo(targetID, anchor: UnitPoint(x: 0.5, y: 0.35))
                                        }
                                    },
                                    blockID: blockID
                                )
                                .id(blockID)
                                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { blockHeights[blockID] = $0 }
                                .onDrop(
                                    of: WorkspaceMedia.acceptedDropTypes,
                                    delegate: EditorImageBlockDropDelegate(
                                        allowsEditing: allowsEditing,
                                        blockIndex: blockIndex,
                                        extent: blockHeights[blockID] ?? 60,
                                        insertionIndex: $imageDropInsertionIndex,
                                        onDropAttachments: { result, targetIndex in
                                            session.insertAttachments(result, at: .atBlockIndex(targetIndex))
                                        }
                                    )
                                )

                            case .table(let blockID, let table):
                                SegmentedTableSection(
                                    table: table,
                                    appearance: appearance,
                                    accentColor: accent,
                                    roster: store.roster,
                                    storeID: ObjectIdentifier(store),
                                    workspaceRevisionTick: store.linkMetadataTick,
                                    linkPresentationRevision: store.pluginHost.linkPresentationInvalidator.revision,
                                    allowsEditing: allowsEditing,
                                    sourcePath: resolvedStoragePath,
                                    documentUndoManager: session.undoManager,
                                    resolveLinkPresentation: { target in
                                        store.linkPresentation(for: target, from: resolvedStoragePath)
                                    },
                                    onOpenLink: { target in
                                        onOpenLinkedTarget(target, nil)
                                    },
                                    onOpenTag: onOpenTag,
                                    onUpdate: { updatedTable, debounced in
                                        session.updateTable(blockID: blockID, table: updatedTable, debounced: debounced)
                                    },
                                    onDelete: {
                                        session.deleteTable(blockID: blockID)
                                    },
                                    onFocusChange: { focused in
                                        handleTableFocusChanged(blockID: blockID, focused: focused, proxy: proxy)
                                    }
                                )
                                .id(blockID)
                                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { blockHeights[blockID] = $0 }
                                .onDrop(
                                    of: WorkspaceMedia.acceptedDropTypes,
                                    delegate: EditorImageBlockDropDelegate(
                                        allowsEditing: allowsEditing,
                                        blockIndex: blockIndex,
                                        extent: blockHeights[blockID] ?? 120,
                                        insertionIndex: $imageDropInsertionIndex,
                                        onDropAttachments: { result, targetIndex in
                                            session.insertAttachments(result, at: .atBlockIndex(targetIndex))
                                        }
                                    )
                                )

                            case .cards(let blockID, let rawCode, _):
                                SegmentedCardsSection(
                                    rawCode: rawCode,
                                    store: store,
                                    parentPath: resolvedStoragePath,
                                    appearance: appearance,
                                    accentColor: accent,
                                    allowsEditing: allowsEditing,
                                    onOpenLink: { target, disposition in
                                        onOpenLinkedTarget(target, disposition)
                                    },
                                    onUpdateRawCode: { updatedRaw in
                                        session.updateCardsBlock(blockID: blockID, rawCode: updatedRaw)
                                    },
                                    onDelete: {
                                        session.deleteAtomicBlock(blockID: blockID)
                                    }
                                )
                                .overlay {
                                    if session.selectedBlockID == blockID {
                                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                                            .stroke(Color.primary.opacity(0.65), lineWidth: 2.5)
                                            .allowsHitTesting(false)
                                    }
                                }
                                .id(blockID)
                                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { blockHeights[blockID] = $0 }
                                .onDrop(
                                    of: WorkspaceMedia.acceptedDropTypes,
                                    delegate: EditorImageBlockDropDelegate(
                                        allowsEditing: allowsEditing,
                                        blockIndex: blockIndex,
                                        extent: blockHeights[blockID] ?? 120,
                                        insertionIndex: $imageDropInsertionIndex,
                                        onDropAttachments: { result, targetIndex in
                                            session.insertAttachments(result, at: .atBlockIndex(targetIndex))
                                        }
                                    )
                                )

                            case .pluginBlock(let blockID, let language, let rawCode, _):
                                let logical = store.pathCatalog.logicalPath(forStorage: resolvedStoragePath)
                                let box = pluginBlockBoxRegistry.box(for: blockID)
                                let _ = {
                                    box.onUpdateSource = { newSource, undoActionName in
                                        session.updatePluginBlockSource(
                                            blockID: blockID,
                                            newSource: newSource,
                                            undoActionName: undoActionName
                                        )
                                    }
                                    box.onClaimFocus = {
                                        session.claimPluginBlockFocus(blockID: blockID)
                                        onFocusChange(true)
                                    }
                                    box.onReleaseFocus = {
                                        session.releasePluginBlockFocus(blockID: blockID)
                                        if session.selection == nil {
                                            onFocusChange(false)
                                        }
                                    }
                                    box.onExitFocus = { direction in
                                        session.exitPluginBlockFocus(blockID: blockID, direction: direction)
                                    }
                                    box.onRequestBlockSelection = {
                                        session.selectAtomicBlock(blockID)
                                        onFocusChange(true)
                                    }
                                    box.onUndo = {
                                        session.undo()
                                    }
                                    box.onRedo = {
                                        session.redo()
                                    }
                                }()
                                let blockInput = PluginBlockInput(
                                    language: language,
                                    source: rawCode,
                                    noteLogicalPath: logical,
                                    isSelected: session.selectedBlockID == blockID,
                                    isFocused: session.focusedPluginBlockID == blockID,
                                    allowsEditing: allowsEditing,
                                    focusRequest: session.pluginBlockFocusRequest(for: blockID)
                                )
                                PluginBlockShell(
                                    input: blockInput,
                                    hostRevision: observedBlockHostRevision,
                                    callbackBox: box,
                                    pluginHost: store.pluginHost
                                )
                                .equatable()
                                .id(blockID)
                                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { blockHeights[blockID] = $0 }
                                .onDrop(
                                    of: WorkspaceMedia.acceptedDropTypes,
                                    delegate: EditorImageBlockDropDelegate(
                                        allowsEditing: allowsEditing,
                                        blockIndex: blockIndex,
                                        extent: blockHeights[blockID] ?? 120,
                                        insertionIndex: $imageDropInsertionIndex,
                                        onDropAttachments: { result, targetIndex in
                                            session.insertAttachments(result, at: .atBlockIndex(targetIndex))
                                        }
                                    )
                                )

                            case .mermaid(let blockID, let rawCode, _):
                                mermaidBlockView(blockID: blockID, rawCode: rawCode, blockIndex: blockIndex)

                            case .inlineView(let blockID, let rawCode, _):
                                SegmentedInlineViewSection(
                                    rawCode: rawCode,
                                    store: store,
                                    sync: sync,
                                    parentPath: resolvedStoragePath,
                                    appearance: appearance,
                                    accentColor: accent,
                                    allowsEditing: allowsEditing,
                                    isSelected: session.selectedBlockID == blockID,
                                    onOpenPage: openInlineViewResult,
                                    onOpenSubNote: onOpenSubNote,
                                    onUpdateRawCode: { expected, updated in
                                        session.updateInlineViewBlock(blockID: blockID, rawCode: updated, expectedRawCode: expected)
                                    },
                                    onDelete: {
                                        session.deleteInlineViewBlock(blockID: blockID)
                                    },
                                    onSelect: {
                                        session.selectAtomicBlock(blockID)
                                        onFocusChange(true)
                                    }
                                )
                                .overlay {
                                    if session.selectedBlockID == blockID {
                                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                                            .stroke(Color.primary.opacity(0.65), lineWidth: 2.5)
                                            .allowsHitTesting(false)
                                    }
                                }
                                .id(blockID)
                                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { blockHeights[blockID] = $0 }
                                .onDrop(
                                    of: WorkspaceMedia.acceptedDropTypes,
                                    delegate: EditorImageBlockDropDelegate(
                                        allowsEditing: allowsEditing,
                                        blockIndex: blockIndex,
                                        extent: blockHeights[blockID] ?? 180,
                                        insertionIndex: $imageDropInsertionIndex,
                                        onDropAttachments: { result, targetIndex in
                                            session.insertAttachments(result, at: .atBlockIndex(targetIndex))
                                        }
                                    )
                                )

                            case .kanbanColumn(let blockID, let rawCode, _):
                                SegmentedKanbanColumnSection(
                                    rawCode: rawCode,
                                    store: store,
                                    parentPath: resolvedStoragePath,
                                    allowsEditing: allowsEditing,
                                    onOpenPage: { targetPath in
                                        if let onOpenWorkspacePage {
                                            onOpenWorkspacePage(targetPath)
                                        } else {
                                            let rootTarget = targetPath.hasPrefix("/") ? targetPath : "/\(targetPath)"
                                            onOpenLinkedTarget(rootTarget, nil)
                                        }
                                    },
                                    onUpdateRawCode: { updatedRaw in
                                        session.updateKanbanColumnBlock(blockID: blockID, rawCode: updatedRaw)
                                    },
                                    onDelete: {
                                        session.deleteKanbanColumnBlock(blockID: blockID)
                                    }
                                )
                                .overlay {
                                    if session.selectedBlockID == blockID {
                                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                                            .stroke(Color.primary.opacity(0.65), lineWidth: 2.5)
                                            .allowsHitTesting(false)
                                    }
                                }
                                .id(blockID)
                                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { blockHeights[blockID] = $0 }
                                .onDrop(
                                    of: WorkspaceMedia.acceptedDropTypes,
                                    delegate: EditorImageBlockDropDelegate(
                                        allowsEditing: allowsEditing,
                                        blockIndex: blockIndex,
                                        extent: blockHeights[blockID] ?? 180,
                                        insertionIndex: $imageDropInsertionIndex,
                                        onDropAttachments: { result, targetIndex in
                                            session.insertAttachments(result, at: .atBlockIndex(targetIndex))
                                        }
                                    )
                                )

                            case .checklist(let blockID, let items):
                                SegmentedChecklistSection(
                                    items: items,
                                    store: store,
                                    parentPath: resolvedStoragePath,
                                    accent: accent,
                                    appearance: appearance,
                                    allowsChecklistEditing: allowsEditing,
                                    allowsDocumentEditing: allowsEditing,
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
                                    toolbarActions: SegmentedEditorToolbarActions.forSession(
                                        session,
                                        canTakePhoto: canTakePhoto,
                                        onAttach: onAttach
                                    ),
                                    toolbarSuppressionSession: session,
                                    documentUndoManager: session.undoManager,
                                    onSetDueDate: { session.setDueDate(blockIndex: blockIndex, itemID: $0, date: $1) },
                                    onSelectMention: { session.assignMentionedMember($1, blockIndex: blockIndex, itemID: $0) },
                                    onSetAssignee: { session.setAssignee($1, blockIndex: blockIndex, itemID: $0) },
                                    onIndent: { session.indentItem(blockIndex: blockIndex, itemID: $0, delta: $1) },
                                    onReorder: { session.reorderItem(blockIndex: blockIndex, draggedID: $0, targetID: $1) },
                                    onDelete: { session.deleteItem(blockIndex: blockIndex, itemID: $0) },
                                    onOpenItemPage: { session.openOrCreateItemPage(blockIndex: blockIndex, itemID: $0) },
                                    onOpenLink: { target in
                                        onOpenLinkedTarget(target, nil)
                                    }
                                )
                                .id(blockID)
                                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { blockHeights[blockID] = $0 }
                                .onDrop(
                                    of: WorkspaceMedia.acceptedDropTypes,
                                    delegate: EditorImageBlockDropDelegate(
                                        allowsEditing: allowsEditing,
                                        blockIndex: blockIndex,
                                        extent: blockHeights[blockID] ?? 60,
                                        insertionIndex: $imageDropInsertionIndex,
                                        onDropAttachments: { result, targetIndex in
                                            session.insertAttachments(result, at: .atBlockIndex(targetIndex))
                                        }
                                    )
                                )

                            case .attachment(let blockID, let label, let target):
                                let isSelected = session.selectedBlockID == blockID
                                let isCursorPlaced = session.isAnyBlockFocused || activeField != nil
                                let resolvedAssetPath = store.resolveAssetPath(target, relativeTo: resolvedStoragePath)
                                let kind = WorkspacePath.attachmentKind(for: resolvedAssetPath ?? target)
                                let assetMeta = resolvedAssetPath.flatMap { store.assetMeta(for: $0) }
                                let localURL = resolvedAssetPath.flatMap { store.localAssetURL(for: $0) }
                                let displayFilename: String = {
                                    if let name = (resolvedAssetPath ?? target).split(separator: "/").last, !name.isEmpty {
                                        return String(name)
                                    }
                                    return label.isEmpty ? "Attachment" : label
                                }()
                                Group {
                                    if localURL == nil && assetMeta != nil {
                                        AttachmentDownloadingView(
                                            filename: displayFilename,
                                            isSelected: isSelected,
                                            onSelect: {
                                                if allowsEditing {
                                                    session.selectAtomicBlock(blockID)
                                                    onFocusChange(true)
                                                }
                                            }
                                        )
                                        .padding(.horizontal, 20)
                                        .padding(.vertical, 4)
                                    } else if kind == .image, let uiImage = imageProvider(target) {
                                        let handleTap = {
                                            if allowsEditing && isCursorPlaced && !isSelected {
                                                session.selectAtomicBlock(blockID)
                                                onFocusChange(true)
                                            } else {
                                                _ = openAtomicBlock(blockID)
                                            }
                                        }
                                        Image(uiImage: uiImage)
                                            .resizable()
                                            .scaledToFit()
                                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                            .overlay {
                                                if isSelected {
                                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                                        .stroke(Color.primary.opacity(0.7), lineWidth: 2.5)
                                                        .allowsHitTesting(false)
                                                }
                                            }
                                            .frame(maxHeight: 360)
                                            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                            .onTapGesture(perform: handleTap)
                                            .contextMenu {
                                                Button {
                                                    _ = openAtomicBlock(blockID)
                                                } label: {
                                                    Label("View Full Size", systemImage: "arrow.up.left.and.arrow.down.right")
                                                }
                                                if allowsEditing {
                                                    Button(role: .destructive) {
                                                        session.deleteAtomicBlock(blockID: blockID)
                                                    } label: {
                                                        Label("Delete Attachment", systemImage: "trash")
                                                    }
                                                }
                                            }
                                            .accessibilityElement(children: .ignore)
                                            .accessibilityLabel(label.isEmpty ? "Photo" : label)
                                            .accessibilityValue(isSelected ? "Selected" : "")
                                            .accessibilityAddTraits(.isButton)
                                            .accessibilityAction { handleTap() }
                                            .accessibilityIdentifier("inline-photo-card")
                                            .padding(.horizontal, 20)
                                            .padding(.vertical, 4)
                                    } else if kind == .audio, let localURL {
                                        InlineAudioAttachmentView(
                                            url: localURL,
                                            filename: displayFilename,
                                            isSelected: isSelected,
                                            coordinator: audioCoordinator,
                                            onSelect: {
                                                if allowsEditing {
                                                    session.selectAtomicBlock(blockID)
                                                    onFocusChange(true)
                                                }
                                            }
                                        )
                                        .contextMenu {
                                            Button {
                                                onTapAttachmentFile(localURL)
                                            } label: {
                                                Label("Quick Look", systemImage: "eye")
                                            }
                                            if allowsEditing {
                                                Button(role: .destructive) {
                                                    audioCoordinator.pause()
                                                    session.deleteAtomicBlock(blockID: blockID)
                                                } label: {
                                                    Label("Delete Attachment", systemImage: "trash")
                                                }
                                            }
                                        }
                                        .padding(.horizontal, 20)
                                        .padding(.vertical, 4)
                                    } else if let localURL {
                                        FileAttachmentChipView(
                                            filename: displayFilename,
                                            byteSize: assetMeta?.byteLen,
                                            isSelected: isSelected,
                                            onOpen: {
                                                if allowsEditing && isCursorPlaced && !isSelected {
                                                    session.selectAtomicBlock(blockID)
                                                    onFocusChange(true)
                                                } else {
                                                    onTapAttachmentFile(localURL)
                                                }
                                            }
                                        )
                                        .contextMenu {
                                            Button {
                                                onTapAttachmentFile(localURL)
                                            } label: {
                                                Label("Open", systemImage: "eye")
                                            }
                                            if allowsEditing {
                                                Button(role: .destructive) {
                                                    session.deleteAtomicBlock(blockID: blockID)
                                                } label: {
                                                    Label("Delete Attachment", systemImage: "trash")
                                                }
                                            }
                                        }
                                        .padding(.horizontal, 20)
                                        .padding(.vertical, 4)
                                    } else {
                                        Button {
                                            if allowsEditing {
                                                session.selectAtomicBlock(blockID)
                                                onFocusChange(true)
                                            }
                                        } label: {
                                            HStack(spacing: 10) {
                                                Image(systemName: kind == .image ? "photo" : "doc")
                                                    .foregroundStyle(.secondary)
                                                Text(label.isEmpty ? "Attachment unavailable" : label)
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
                                            .overlay {
                                                if isSelected {
                                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                                        .stroke(Color.primary.opacity(0.7), lineWidth: 2.5)
                                                        .allowsHitTesting(false)
                                                }
                                            }
                                        }
                                        .buttonStyle(.plain)
                                        .contextMenu {
                                            if allowsEditing {
                                                Button(role: .destructive) {
                                                    session.deleteAtomicBlock(blockID: blockID)
                                                } label: {
                                                    Label("Delete Attachment", systemImage: "trash")
                                                }
                                            }
                                        }
                                        .padding(.horizontal, 20)
                                        .padding(.vertical, 4)
                                        .accessibilityElement(children: .combine)
                                        .accessibilityLabel(label.isEmpty ? "Attachment unavailable" : label)
                                        .accessibilityValue(isSelected ? "Selected" : "")
                                    }
                                }
                                .id(blockID)
                                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { blockHeights[blockID] = $0 }
                                .onDrop(
                                    of: WorkspaceMedia.acceptedDropTypes,
                                    delegate: EditorImageBlockDropDelegate(
                                        allowsEditing: allowsEditing,
                                        blockIndex: blockIndex,
                                        extent: blockHeights[blockID] ?? 120,
                                        insertionIndex: $imageDropInsertionIndex,
                                        onDropAttachments: { result, targetIndex in
                                            session.insertAttachments(result, at: .atBlockIndex(targetIndex))
                                        }
                                    )
                                )
                            }
                            }
                        }

                        if imageDropInsertionIndex == session.parsed.blocks.count,
                           !galleryEndIndices.contains(session.parsed.blocks.count) {
                            imageDropIndicator
                        }

                        if allowsEditing, session.isGapBoundary(at: session.parsed.blocks.count) {
                            EditorGapSlotView(
                                isActive: session.gapCursorAnchor == .trailing,
                                accessibilityID: "editor-gap-slot-trailing",
                                onTap: {
                                    activeField = nil
                                    session.selectGapCursor(.trailing)
                                    onFocusChange(true)
                                }
                            )
                        }

                        // Full-screen tappable empty canvas below content so tapping anywhere opens/focuses editor
                        Spacer(minLength: 0)
                            .frame(maxWidth: .infinity, minHeight: max(360, geo.size.height * 0.65))
                            .contentShape(Rectangle())
                            .accessibilityIdentifier("note-body-canvas")
                            .onTapGesture {
                                session.handleBottomCanvasTap()
                            }
                            .onDrop(
                                of: WorkspaceMedia.acceptedDropTypes,
                                delegate: EditorImageSlotDropDelegate(
                                    allowsEditing: allowsEditing,
                                    targetIndex: session.parsed.blocks.count,
                                    insertionIndex: $imageDropInsertionIndex,
                                    onDropAttachments: { result, targetIndex in
                                        session.insertAttachments(result, at: .atBlockIndex(targetIndex))
                                    }
                                )
                            )
                        }
                        .frame(maxWidth: EditorMarginLayout.defaultContentMaxWidth, minHeight: geo.size.height, alignment: .topLeading)
                        .coordinateSpace(name: "segmented-editor-content")
                        .overlay(alignment: .topLeading) {
                            if !showsMarginRail {
                                EditorAnchoredPopoverHostView(
                                    logicalPath: logicalNotePath,
                                    contentWidth: min(geo.size.width, EditorMarginLayout.defaultContentMaxWidth),
                                    annotationFocus: annotationFocus,
                                    anchorRects: resolvedAnchorRects,
                                    decorationsRevision: observedPluginDecorationsRevision,
                                    pluginHost: store.pluginHost,
                                    onDismissAnnotation: {
                                        annotationFocus = .none
                                        pluginSelectionBox.overlayDismiss.fireIfNeeded()
                                    }
                                )
                            }
                        }

                        if showsMarginRail {
                            EditorMarginRailView(
                                logicalPath: logicalNotePath,
                                railWidth: railWidth,
                                decorations: noteDecorations,
                                activeOverlay: activeOverlay,
                                annotationFocus: annotationFocus,
                                anchorRects: resolvedAnchorRects,
                                decorationsRevision: observedPluginDecorationsRevision,
                                pluginHost: store.pluginHost,
                                onFocusDecoration: { scopedID in
                                    pluginSelectionBox.overlayDismiss.fireIfNeeded()
                                    annotationFocus = .decoration(scopedID)
                                },
                                onDismissAnnotation: {
                                    annotationFocus = .none
                                    pluginSelectionBox.overlayDismiss.fireIfNeeded()
                                }
                            )
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .center)
                }
                .scrollDismissesKeyboard(.interactively)
                .modifier(PullDownQuickOpenModifier(isEnabled: activeField == nil))
                .background(
                    EditorCommandResponderView(
                        isActive: allowsEditing && isActiveWorkspacePane && !session.pluginClaimedFocus,
                        shouldMaintainFirstResponder: allowsEditing && isActiveWorkspacePane && session.selectionRequiresCommandResponder,
                        canOpenSelectedAtomicBlock: session.selectedBlockID.flatMap { atomicBlockOpenAction(for: $0) } != nil,
                        focusToken: session.responderFocusToken,
                        needsSoftwareKeyboard: session.responderNeedsSoftwareKeyboard,
                        sessionUndoManager: session.undoManager,
                        onInsertText: { session.handleResponderInsertText($0) },
                        onDeleteBackward: { session.handleResponderDeleteBackward() },
                        onDeleteForward: { session.handleResponderDeleteForward() },
                        onMoveUp: { extending in session.handleResponderMove(direction: .up, extendingSelection: extending) },
                        onMoveDown: { extending in session.handleResponderMove(direction: .down, extendingSelection: extending) },
                        onMoveLeft: { session.handleResponderMove(direction: .left, extendingSelection: false) },
                        onMoveRight: { session.handleResponderMove(direction: .right, extendingSelection: false) },
                        onReturn: { session.handleResponderReturn() },
                        onOpenAtomicBlock: {
                            if let blockID = session.selectedBlockID {
                                return openAtomicBlock(blockID)
                            }
                            return false
                        },
                        onSelectAll: { session.handleResponderSelectAll() },
                        onEscape: { session.handleResponderEscape() }
                    )
                    .frame(width: 1, height: 1)
                    .allowsHitTesting(false)
                )
                .onChange(of: galleryColumnCount, initial: true) { _, columns in
                    session.setGalleryColumnCount(columns)
                }
                .background(Color(uiColor: .systemBackground))
                .task(id: deletionSource.map { "\(store.cacheNamespace)|\($0)|\(store.revisionTick)" }) {
                    guard let deletionSource else { return }
                    if deletionCandidates?.storeID == deletionStoreID, deletionCandidates?.path == deletionSource {
                        try? await Task.sleep(for: .milliseconds(300))
                        guard !Task.isCancelled else { return }
                    }
                    let eligible = await store.solelyLinkedNotes(from: deletionSource)
                    guard !Task.isCancelled else { return }
                    deletionCandidates = (deletionStoreID, deletionSource, eligible)
                }
                .onChange(of: session.scrollToBlockRequest?.token) { _, _ in
                    if let req = session.scrollToBlockRequest {
                        proxy.scrollTo(req.id, anchor: .center)
                    }
                }
                .onAppear {
                    observedPluginDecorationsRevision = store.pluginHost.editorDecorationRevision(for: logicalNotePath)
                    observedBlockHostRevision = store.pluginHost.blockHostRevision
                    observedPluginFenceLanguages = store.pluginHost.registeredFenceLanguages
                    registerPluginEditorHandlers(
                        logicalNotePath: logicalNotePath,
                        isActivePane: isActiveWorkspacePane,
                        proxy: proxy
                    )
                }
                .onChange(of: isActiveWorkspacePane) { _, active in
                    registerPluginEditorHandlers(
                        logicalNotePath: logicalNotePath,
                        isActivePane: active,
                        proxy: proxy
                    )
                }
                .onChange(of: logicalNotePath) { oldLogical, nextLogical in
                    observedPluginDecorationsRevision = store.pluginHost.editorDecorationRevision(for: nextLogical)
                    setPluginToolbarMode(nil, logicalNotePath: oldLogical)
                    registerPluginEditorHandlers(
                        logicalNotePath: nextLogical,
                        isActivePane: isActiveWorkspacePane,
                        proxy: proxy
                    )
                }
                .onReceive(store.pluginHost.editorDecorationsInvalidatedSubject) { invalidatedPath in
                    guard invalidatedPath == nil || invalidatedPath == CanonicalLogicalPath(logicalNotePath).rawValue else { return }
                    let next = store.pluginHost.editorDecorationRevision(for: logicalNotePath)
                    if observedPluginDecorationsRevision != next { observedPluginDecorationsRevision = next }
                }
                .onReceive(store.pluginHost.blockHostInvalidatedSubject) { _ in
                    if observedBlockHostRevision != store.pluginHost.blockHostRevision { observedBlockHostRevision = store.pluginHost.blockHostRevision }
                }
                .onChange(of: noteDecorations.map { PluginScopedID(pluginID: $0.pluginID, id: $0.id) }) { oldIDs, newIDs in
                    if case .decoration(let focusedID) = annotationFocus,
                       oldIDs.contains(focusedID),
                       !newIDs.contains(focusedID) {
                        annotationFocus = .none
                    }
                }
                .onChange(of: workspaceWindowSceneID) { _, _ in
                    registerPluginEditorHandlers(logicalNotePath: logicalNotePath, isActivePane: isActiveWorkspacePane, proxy: proxy)
                }
                .onDisappear {
                    pluginSelectionBox.overlayDismiss.fireIfNeeded()
                    store.pluginHost.unregisterEditorPane(id: pluginSelectionBox.registrationID)
                }
                .onChange(of: path) { oldPath, newPath in
                    guard oldPath != newPath else { return }
                    pluginSelectionBox.latest = nil
                    let nextLogical = newPath.map { store.pathCatalog.logicalPath(forStorage: $0) } ?? ""
                    registerPluginEditorHandlers(
                        logicalNotePath: nextLogical,
                        isActivePane: isActiveWorkspacePane,
                        proxy: proxy
                    )
                    let inPlaceTransition = (newPath != nil && initialLoadTracker.inPlaceTransitionTarget == newPath)
                        || (oldPath != nil && newPath != nil && movedFromPath == oldPath && oldPath != newPath)
                    if !inPlaceTransition {
                        annotationFocus = .none
                        pluginSelectionBox.overlayDismiss.fireIfNeeded()
                        proseBlockFrames.removeAll()
                        proseLocalAnchorRects.removeAll()
                        revealedSwipeRow = nil
                        session.dismissEditing()
                        activeField = nil
                        proxy.scrollTo("segmented-editor-top", anchor: .top)
                    }
                    if session.persistedBody != bodyText {
                        session.loadFromBody(bodyText, preserveBlockIDs: inPlaceTransition)
                    }
                    session.path = newPath ?? ""
                }
                .onChange(of: focusEditorTrigger) { _, _ in
                    guard allowsEditing, isActiveWorkspacePane else { return }
                    session.commitQuickNoteIfNeeded()
                    session.pruneEmptyChecklistItems(keeping: nil)
                    if showsProperties
                        || session.parsed.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        || session.parsed.blocks.isEmpty {
                        DispatchQueue.main.async {
                            activeField = .title
                        }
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
                        if session.focusedItemID != itemID {
                            session.activateChecklistFocus(itemID: itemID, proxy: proxy)
                        }
                        onFocusChange(true)
                    case .title:
                        session.commitQuickNoteIfNeeded()
                        session.pruneEmptyChecklistItems(keeping: nil)
                        session.setSelection(.title)
                        onFocusChange(true)
                    case nil:
                        session.flushPendingPersist()
                        session.clearSelectionIfMatches(.title)
                        if !session.isAnyBlockFocused {
                            session.commitQuickNoteIfNeeded()
                            session.pruneEmptyChecklistItems(keeping: nil)
                            onFocusChange(false)
                        }
                    }
                }
            }
        }
        .modifier(
            SegmentedEditorToolbarModifier(
                session: session,
                pluginHost: store.pluginHost,
                toolbarModeState: toolbarModeState,
                logicalNotePath: logicalNotePath,
                onDismissPluginToolbarMode: {
                    setPluginToolbarMode(nil, logicalNotePath: logicalNotePath)
                },
                onEscapePluginToolbarMode: {
                    if annotationFocus != .none {
                        annotationFocus = .none
                        pluginSelectionBox.overlayDismiss.fireIfNeeded()
                    } else {
                        setPluginToolbarMode(nil, logicalNotePath: logicalNotePath)
                    }
                }
            )
        )
        .onAppear {
            if isActiveWorkspacePane { activeEditorTarget?.register(session: session, logicalPath: path.map { store.pathCatalog.logicalPath(forStorage: $0) }) }
            syncSessionContext()
            session.allowsEditing = allowsEditing
            if session.persistedBody != bodyText {
                session.loadFromBody(bodyText)
            }
            lastInsertToken = pendingInsertToken
            lastFocusTitleTrigger = focusTitleTrigger
            if autoFocus && allowsEditing && isActiveWorkspacePane {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                    guard allowsEditing, isActiveWorkspacePane else { return }
                    if showsProperties
                        || session.parsed.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        || session.parsed.blocks.isEmpty {
                        activeField = .title
                    } else if let firstProse = session.parsed.blocks.first(where: { if case .prose = $0 { return true }; return false }) {
                        session.focusProseBlock(firstProse.id)
                    } else {
                        session.handleBottomCanvasTap()
                    }
                }
            }
        }
        .onChange(of: allowsEditing) { _, newValue in
            if !newValue {
                session.flushPendingPersist()
            }
            session.allowsEditing = newValue
            if !newValue {
                session.dismissEditing()
            }
        }
        .onChange(of: isActiveWorkspacePane) { _, active in
            if active {
                activeEditorTarget?.register(session: session, logicalPath: path.map { store.pathCatalog.logicalPath(forStorage: $0) })
                if session.selectionRequiresCommandResponder { session.responderFocusToken &+= 1 }
            } else {
                activeEditorTarget?.unregister(session: session)
                activeField = nil; session.dismissEditing()
                if case .pluginBlockFocus = session.selection { session.setSelection(nil); onFocusChange(false) }
            }
        }
        .onChange(of: path) { _, newPath in
            pluginBlockBoxRegistry.prune(keeping: []); tileWidths.removeAll()
            if isActiveWorkspacePane { activeEditorTarget?.updateLogicalPath(newPath.map { store.pathCatalog.logicalPath(forStorage: $0) }, for: session) }
        }
        .onChange(of: session.toolbarState) { _, _ in
            if isActiveWorkspacePane {
                activeEditorTarget?.notifyStateChanged(from: session)
            }
        }
        .onDisappear {
            setPluginToolbarMode(nil, logicalNotePath: logicalNotePath)
            activeEditorTarget?.unregister(session: session)
            flushHandle?.captureBlockInsertion = nil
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
        .onChange(of: liveMarkers, initial: true) { _, _ in
            acknowledgeAgentSelection()
        }
        .onChange(of: bodyText) { _, newValue in
            session.receiveExternalBody(newValue)
            acknowledgeAgentSelection()
        }
        .onChange(of: focusTitleTrigger) { _, newVal in
            guard newVal != lastFocusTitleTrigger, allowsEditing else { return }
            lastFocusTitleTrigger = newVal
            activeField = .title
        }
        .onChange(of: pendingInsertToken) { _, newVal in
            guard newVal != lastInsertToken, let inserted = pendingInsertText, !inserted.isEmpty else { return }
            lastInsertToken = newVal
            session.insertExternalSnippet(inserted)
        }
        .onChange(of: store.linkMetadataTick) { _, _ in
            session.reconcileSelection()
        }
        .onChange(of: folderSort) { _, _ in
            session.syncLinkListDisplayOptions(LinkListDisplayOptions(
                folderSort: folderSort,
                collapseWindow: collapseWindow,
                allowsFolderSortControls: onChangeFolderSort != nil
            ))
        }
        .onChange(of: collapseWindow) { _, _ in
            session.syncLinkListDisplayOptions(LinkListDisplayOptions(
                folderSort: folderSort,
                collapseWindow: collapseWindow,
                allowsFolderSortControls: onChangeFolderSort != nil
            ))
        }
    }
}

// MARK: - Isolated Native System Editing & Plugin Toolbar

/// Pane-local observable state for an active plugin editor toolbar mode (e.g. Pad annotations).
/// Observed ONLY inside `SegmentedEditorToolbarModifier` so typing in prose blocks never
/// re-evaluates `SegmentedNoteEditor.body`.
@MainActor
@Observable
final class EditorToolbarModeState {
    var activeMode: PluginScopedID? = nil
    var hasSelection: Bool = false
    var revision: Int = 0
}

/// Observes only `session.toolbarState`, `toolbarModeState` (and on Mac, `EditorPreferencesStore.shared`)
/// so typing in prose blocks does not re-evaluate the toolbar or trigger Mac Catalyst `NSToolbar` / `NSMenu` rebuilds.
struct SegmentedEditorToolbarModifier: ViewModifier {
    let session: SegmentedEditorSession
    let pluginHost: SpitiPluginHost?
    let toolbarModeState: EditorToolbarModeState?
    let logicalNotePath: String
    let onDismissPluginToolbarMode: () -> Void
    let onEscapePluginToolbarMode: () -> Void
    @Environment(\.isActiveWorkspacePane) private var isActiveWorkspacePane
    @State private var presentedPopoverItemID: String? = nil
    #if targetEnvironment(macCatalyst)
    @ObservedObject private var editorPrefs: EditorPreferencesStore
    @State private var paneWidth: CGFloat = 0
    private let onFloatingRailVisibilityChanged: ((Bool) -> Void)?

    init(
        session: SegmentedEditorSession,
        pluginHost: SpitiPluginHost? = nil,
        toolbarModeState: EditorToolbarModeState? = nil,
        logicalNotePath: String = "",
        onDismissPluginToolbarMode: @escaping () -> Void = {},
        onEscapePluginToolbarMode: (() -> Void)? = nil,
        editorPrefs: EditorPreferencesStore = .shared,
        onFloatingRailVisibilityChanged: ((Bool) -> Void)? = nil
    ) {
        self.session = session
        self.pluginHost = pluginHost
        self.toolbarModeState = toolbarModeState
        self.logicalNotePath = logicalNotePath
        self.onDismissPluginToolbarMode = onDismissPluginToolbarMode
        self.onEscapePluginToolbarMode = onEscapePluginToolbarMode ?? onDismissPluginToolbarMode
        self._editorPrefs = ObservedObject(wrappedValue: editorPrefs)
        self.onFloatingRailVisibilityChanged = onFloatingRailVisibilityChanged
    }
    #else
    init(
        session: SegmentedEditorSession,
        pluginHost: SpitiPluginHost? = nil,
        toolbarModeState: EditorToolbarModeState? = nil,
        logicalNotePath: String = "",
        onDismissPluginToolbarMode: @escaping () -> Void = {},
        onEscapePluginToolbarMode: (() -> Void)? = nil
    ) {
        self.session = session
        self.pluginHost = pluginHost
        self.toolbarModeState = toolbarModeState
        self.logicalNotePath = logicalNotePath
        self.onDismissPluginToolbarMode = onDismissPluginToolbarMode
        self.onEscapePluginToolbarMode = onEscapePluginToolbarMode ?? onDismissPluginToolbarMode
    }
    #endif

    func body(content: Content) -> some View {
        let state = session.toolbarState
        let activePluginMode = toolbarModeState?.activeMode
        let pluginHasSelection = toolbarModeState?.hasSelection ?? false
        let _ = toolbarModeState?.revision ?? 0
        let activeDescriptor: PluginEditorToolbarDescriptor? = {
            guard let mode = activePluginMode, let pluginHost else { return nil }
            return pluginHost.editorToolbarDescriptor(
                for: mode,
                logicalPath: logicalNotePath,
                hasSelection: pluginHasSelection
            )
        }()
        #if targetEnvironment(macCatalyst)
        let placement = editorPrefs.toolbarPlacement
        let resolvedSlot = placement.resolvedSlot(
            isActiveWorkspacePane: isActiveWorkspacePane,
            toolbarState: state,
            hasPluginToolbarMode: activeDescriptor != nil,
            paneWidth: paneWidth
        )
        let showsTopBar = (resolvedSlot == .topBar)
        let showsFloatingRail = (resolvedSlot == .floatingLeftRail)
        #endif

        content
            .onChange(of: activePluginMode) { _, _ in
                presentedPopoverItemID = nil
            }
            #if targetEnvironment(macCatalyst)
            .modifier(MacActiveEditorToolbarRoleModifier(showsEditorRole: showsTopBar))
            .onGeometryChange(for: CGFloat.self) { proxy in
                proxy.size.width
            } action: { newWidth in
                if abs(paneWidth - newWidth) > 1 {
                    paneWidth = newWidth
                }
            }
            .overlay(alignment: .leading) {
                if showsFloatingRail {
                    Group {
                        if let descriptor = activeDescriptor {
                            pluginFloatingLeftRail(descriptor: descriptor)
                        } else {
                            floatingLeftRail(state: state)
                        }
                    }
                    .padding(.leading, 12)
                    .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .leading)))
                    .onAppear { onFloatingRailVisibilityChanged?(true) }
                    .onDisappear { onFloatingRailVisibilityChanged?(false) }
                }
            }
            #endif
            .toolbar {
                #if targetEnvironment(macCatalyst)
                if showsTopBar {
                    if let descriptor = activeDescriptor {
                        ToolbarItemGroup(placement: .secondaryAction) {
                            pluginToolbarItemButtons(descriptor: descriptor)
                        }
                        ToolbarSpacer(.fixed, placement: .secondaryAction)
                        ToolbarItem(placement: .secondaryAction) {
                            pluginToolbarCloseButton(descriptor: descriptor)
                        }
                    } else {
                        ToolbarItemGroup(placement: .secondaryAction) {
                            editingToolbarControls(state: state)
                        }
                    }
                }
                #else
                if let descriptor = activeDescriptor {
                    ToolbarItemGroup(placement: .bottomBar) {
                        pluginToolbarItemButtons(descriptor: descriptor)
                    }
                    ToolbarSpacer(.fixed, placement: .bottomBar)
                    ToolbarItem(placement: .bottomBar) {
                        pluginToolbarCloseButton(descriptor: descriptor)
                    }
                } else if state.allowsDocumentEditing {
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
    private func pluginToolbarItemButtons(descriptor: PluginEditorToolbarDescriptor) -> some View {
        ForEach(descriptor.items) { item in
            switch item.kind {
            case .action(let perform):
                Button {
                    perform()
                } label: {
                    pluginToolbarItemLabel(item)
                }
                .disabled(item.isDisabled)
                .accessibilityLabel(item.title)
                .help(item.title)
            case .popover(let makeView):
                Button {
                    presentedPopoverItemID = (presentedPopoverItemID == item.id) ? nil : item.id
                } label: {
                    pluginToolbarItemLabel(item)
                }
                .disabled(item.isDisabled)
                .accessibilityLabel(item.title)
                .help(item.title)
                .popover(
                    isPresented: Binding(
                        get: { presentedPopoverItemID == item.id },
                        set: { if !$0 && presentedPopoverItemID == item.id { presentedPopoverItemID = nil } }
                    ),
                    arrowEdge: .top
                ) {
                    makeView()
                }
            }
        }
    }

    private func pluginToolbarCloseButton(descriptor: PluginEditorToolbarDescriptor) -> some View {
        Button {
            presentedPopoverItemID = nil
            onDismissPluginToolbarMode()
        } label: {
            Label("Close \(descriptor.title)", systemImage: "xmark")
        }
        .accessibilityLabel("Close \(descriptor.title)")
        .help("Close \(descriptor.title) (Esc)")
        .background {
            Button("") {
                if presentedPopoverItemID != nil {
                    presentedPopoverItemID = nil
                } else {
                    onEscapePluginToolbarMode()
                }
            }
            .keyboardShortcut(.cancelAction)
            .hidden()
        }
    }

    @ViewBuilder
    private func pluginToolbarItemLabel(_ item: PluginEditorToolbarItem) -> some View {
        HStack(spacing: 4) {
            Image(systemName: item.systemImage)
                .symbolVariant(item.isSelected ? .fill : .none)
            if let badge = item.badgeText, !badge.isEmpty {
                Text(badge)
                    .font(.caption2.monospacedDigit().weight(.semibold))
            }
        }
        .padding(.horizontal, item.isSelected ? 6 : 0)
        .padding(.vertical, item.isSelected ? 3 : 0)
        .background(
            Capsule()
                .fill(item.isSelected ? Color(.secondarySystemFill) : .clear)
        )
    }

    #if targetEnvironment(macCatalyst)
    private func pluginFloatingLeftRail(descriptor: PluginEditorToolbarDescriptor) -> some View {
        VStack(spacing: 4) {
            ForEach(descriptor.items) { item in
                switch item.kind {
                case .action(let perform):
                    railIconButton(
                        systemImage: item.systemImage,
                        accessibilityLabel: item.title,
                        isSelected: item.isSelected,
                        isDisabled: item.isDisabled,
                        badgeText: item.badgeText,
                        action: perform
                    )
                case .popover(let makeView):
                    railIconButton(
                        systemImage: item.systemImage,
                        accessibilityLabel: item.title,
                        isSelected: presentedPopoverItemID == item.id,
                        isDisabled: item.isDisabled,
                        badgeText: item.badgeText
                    ) {
                        presentedPopoverItemID = (presentedPopoverItemID == item.id) ? nil : item.id
                    }
                    .popover(
                        isPresented: Binding(
                            get: { presentedPopoverItemID == item.id },
                            set: { if !$0 && presentedPopoverItemID == item.id { presentedPopoverItemID = nil } }
                        ),
                        arrowEdge: .leading
                    ) {
                        makeView()
                    }
                }
            }

            Divider()
                .frame(width: 18)
                .padding(.vertical, 2)

            railIconButton(
                systemImage: "xmark",
                accessibilityLabel: "Close \(descriptor.title)"
            ) {
                presentedPopoverItemID = nil
                onDismissPluginToolbarMode()
            }
            .background {
                Button("") {
                    if presentedPopoverItemID != nil {
                        presentedPopoverItemID = nil
                    } else {
                        onEscapePluginToolbarMode()
                    }
                }
                .keyboardShortcut(.cancelAction)
                .hidden()
            }
        }
        .buttonStyle(.plain)
        .padding(.vertical, 8)
        .padding(.horizontal, 4)
        .glassEffect(.regular, in: Capsule())
        .accessibilityElement(children: .contain)
        .accessibilityLabel(descriptor.title)
        .accessibilityIdentifier("mac-editor-plugin-floating-toolbar")
    }
    private func floatingLeftRail(state: SegmentedToolbarState) -> some View {
        let actions = SegmentedEditorToolbarActions.forSession(
            session,
            canTakePhoto: session.canTakePhoto,
            onAttach: { session.onAttach?($0) }
        )

        return VStack(spacing: 4) {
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
                Text(SegmentedEditorToolbarSpec.textStyleTitle)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color(.label))
                    .frame(width: 32, height: 32)
                    .contentShape(Circle())
            }
            .menuIndicator(.hidden)
            .accessibilityLabel(SegmentedEditorToolbarSpec.textStyleAccessibilityLabel)
            .help(SegmentedEditorToolbarSpec.textStyleAccessibilityLabel)

            railIconButton(
                systemImage: SegmentedEditorToolbarSpec.boldSymbol,
                accessibilityLabel: SegmentedEditorToolbarSpec.boldAccessibilityLabel,
                isDisabled: !state.canFormatProse,
                action: actions.onToggleBold
            )

            railIconButton(
                systemImage: SegmentedEditorToolbarSpec.checklistSymbol(for: state),
                accessibilityLabel: SegmentedEditorToolbarSpec.checklistAccessibilityLabel(for: state),
                isSelected: state.isInChecklist,
                action: actions.onToggleChecklist
            )

            railIconButton(
                systemImage: SegmentedEditorToolbarSpec.bulletSymbol,
                accessibilityLabel: SegmentedEditorToolbarSpec.bulletAccessibilityLabel,
                isSelected: SegmentedEditorToolbarSpec.isBulletActive(in: state),
                action: actions.onToggleBullet
            )

            Divider()
                .frame(width: 18)
                .padding(.vertical, 2)

            railIconButton(
                systemImage: SegmentedEditorToolbarSpec.createPageSymbol,
                accessibilityLabel: SegmentedEditorToolbarSpec.createPageAccessibilityLabel,
                action: actions.onCreatePage
            )

            Menu {
                Button {
                    actions.onAttach(.photoLibrary)
                } label: {
                    Label("Photo Library", systemImage: "photo.on.rectangle")
                }
                if actions.canTakePhoto {
                    Button {
                        actions.onAttach(.takePhoto)
                    } label: {
                        Label("Take Photo", systemImage: "camera")
                    }
                }
                Button {
                    actions.onAttach(.recordVoiceNote)
                } label: {
                    Label("Record Voice Note", systemImage: "mic")
                }
                Button {
                    actions.onAttach(.chooseFile)
                } label: {
                    Label("Choose File", systemImage: "doc")
                }
            } label: {
                Image(systemName: SegmentedEditorToolbarSpec.attachSymbol)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Color(.label))
                    .frame(width: 32, height: 32)
                    .contentShape(Circle())
            }
            .menuIndicator(.hidden)
            .accessibilityLabel(SegmentedEditorToolbarSpec.attachAccessibilityLabel)
            .help(SegmentedEditorToolbarSpec.attachAccessibilityLabel)
        }
        .buttonStyle(.plain)
        .padding(.vertical, 8)
        .padding(.horizontal, 4)
        .glassEffect(.regular, in: Capsule())
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("mac-editor-floating-toolbar")
    }

    private func railIconButton(
        systemImage: String,
        accessibilityLabel: String,
        isSelected: Bool = false,
        isDisabled: Bool = false,
        badgeText: String? = nil,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            ZStack(alignment: .topTrailing) {
                Image(systemName: systemImage)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(isDisabled ? Color(.tertiaryLabel) : Color(.label))
                    .frame(width: 32, height: 32)
                    .background(
                        Circle()
                            .fill(isSelected ? Color(.secondarySystemFill) : .clear)
                    )
                    .contentShape(Circle())
                if let badgeText, !badgeText.isEmpty {
                    Text(badgeText)
                        .font(.system(size: 9, weight: .semibold).monospacedDigit())
                        .foregroundStyle(Color(.label))
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(Color(.tertiarySystemFill)))
                        .offset(x: 4, y: -2)
                }
            }
        }
        .disabled(isDisabled)
        .accessibilityLabel(accessibilityLabel)
        .help(accessibilityLabel)
    }
    #endif

    @ViewBuilder
    private func editingToolbarControls(state: SegmentedToolbarState) -> some View {
        let actions = SegmentedEditorToolbarActions.forSession(
            session,
            canTakePhoto: session.canTakePhoto,
            onAttach: { session.onAttach?($0) }
        )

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
            toolbarTextLabel(SegmentedEditorToolbarSpec.textStyleTitle)
        }
        .accessibilityLabel(SegmentedEditorToolbarSpec.textStyleAccessibilityLabel)

        Button {
            actions.onToggleBold()
        } label: {
            toolbarLabel(
                SegmentedEditorToolbarSpec.boldAccessibilityLabel,
                systemImage: SegmentedEditorToolbarSpec.boldSymbol
            )
        }
        .accessibilityLabel(SegmentedEditorToolbarSpec.boldAccessibilityLabel)
        .disabled(!state.canFormatProse)

        Button {
            actions.onToggleChecklist()
        } label: {
            toolbarLabel(
                SegmentedEditorToolbarSpec.checklistAccessibilityLabel(for: state),
                systemImage: SegmentedEditorToolbarSpec.checklistSymbol(for: state)
            )
        }
        .accessibilityLabel(SegmentedEditorToolbarSpec.checklistAccessibilityLabel(for: state))

        Button {
            actions.onToggleBullet()
        } label: {
            toolbarLabel(
                SegmentedEditorToolbarSpec.bulletAccessibilityLabel,
                systemImage: SegmentedEditorToolbarSpec.bulletSymbol
            )
        }
        .accessibilityLabel(SegmentedEditorToolbarSpec.bulletAccessibilityLabel)

        Button {
            actions.onCreatePage()
        } label: {
            toolbarLabel(
                SegmentedEditorToolbarSpec.createPageAccessibilityLabel,
                systemImage: SegmentedEditorToolbarSpec.createPageSymbol
            )
        }
        .accessibilityLabel(SegmentedEditorToolbarSpec.createPageAccessibilityLabel)

        Menu {
            Button {
                actions.onAttach(.photoLibrary)
            } label: {
                Label("Photo Library", systemImage: "photo.on.rectangle")
            }
            if actions.canTakePhoto {
                Button {
                    actions.onAttach(.takePhoto)
                } label: {
                    Label("Take Photo", systemImage: "camera")
                }
            }
            Button {
                actions.onAttach(.recordVoiceNote)
            } label: {
                Label("Record Voice Note", systemImage: "mic")
            }
            Button {
                actions.onAttach(.chooseFile)
            } label: {
                Label("Choose File", systemImage: "doc")
            }
        } label: {
            toolbarLabel(
                SegmentedEditorToolbarSpec.attachAccessibilityLabel,
                systemImage: SegmentedEditorToolbarSpec.attachSymbol
            )
        }
        .accessibilityLabel(SegmentedEditorToolbarSpec.attachAccessibilityLabel)
    }

    private func toolbarLabel(_ title: String, systemImage: String) -> some View {
        #if targetEnvironment(macCatalyst)
        Label(title, systemImage: systemImage)
        #else
        Label(title, systemImage: systemImage)
            .labelStyle(.iconOnly)
            .frame(minWidth: 60, minHeight: 44)
            .contentShape(Rectangle())
        #endif
    }

    private func toolbarTextLabel(_ title: String) -> some View {
        #if targetEnvironment(macCatalyst)
        Text(title)
        #else
        Text(title)
            .frame(minWidth: 60, minHeight: 44)
            .contentShape(Rectangle())
        #endif
    }
}

private final class NoteTitleInputView: DocumentUndoUITextView {
    var onMoveDown: (() -> Void)?

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if presses.count == 1,
           let key = presses.first?.key,
           key.keyCode == .keyboardDownArrow,
           key.modifierFlags.intersection([.command, .control, .alternate, .shift]).isEmpty,
           let selectedRange = selectedTextRange,
           selectedRange.isEmpty {
            let currentCaretRect = self.caretRect(for: selectedRange.end)
            let endRect = self.caretRect(for: endOfDocument)
            if abs(currentCaretRect.midY - endRect.midY) < max(4, (font?.lineHeight ?? 20) * 0.5) {
                onMoveDown?()
                return
            }
        }
        super.pressesBegan(presses, with: event)
    }
}

/// Native multi-line title input shared across iOS and Mac Catalyst, delegating undo to the document session.
private struct NoteTitleTextView: UIViewRepresentable {
    @Binding var text: String
    let placeholder: String
    let font: UIFont
    @Binding var isFocused: Bool
    var documentUndoManager: UndoManager? = nil
    var onMoveDown: (() -> Void)? = nil

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeUIView(context: Context) -> UITextView {
        let tv = NoteTitleInputView()
        tv.documentUndoManager = documentUndoManager
        tv.onMoveDown = { [weak coord = context.coordinator] in
            coord?.parent.onMoveDown?()
        }
        tv.delegate = context.coordinator
        tv.isScrollEnabled = false
        tv.backgroundColor = .clear
        tv.textContainerInset = .zero
        tv.textContainer.lineFragmentPadding = 0
        tv.font = font
        tv.textColor = .label
        tv.adjustsFontForContentSizeCategory = true
        tv.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        tv.configurePlainMacCatalystTyping()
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
        if let titleView = uiView as? NoteTitleInputView {
            titleView.documentUndoManager = documentUndoManager
        }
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
        let height = context.coordinator.heightCache.height(
            for: uiView,
            width: width,
            text: uiView.text ?? "",
            style: font,
            minHeight: ceil(font.lineHeight)
        )
        return CGSize(width: width, height: height)
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: NoteTitleTextView
        weak var placeholderLabel: UILabel?
        var isSyncing = false
        var heightCache = TextKitWrappedHeightCache<UIFont>()

        init(_ parent: NoteTitleTextView) {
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
            let width = textView.bounds.width
            if width > 1 {
                let nextHeight = heightCache.height(
                    for: textView,
                    width: width,
                    text: value,
                    style: parent.font,
                    minHeight: ceil(parent.font.lineHeight)
                )
                if abs(nextHeight - textView.bounds.height) > 0.5 {
                    textView.invalidateIntrinsicContentSize()
                }
            }
            isSyncing = true
            parent.text = value
            isSyncing = false
        }
    }
}

private struct EditorImageSlotDropDelegate: DropDelegate {
    let allowsEditing: Bool
    let targetIndex: Int
    @Binding var insertionIndex: Int?
    let onDropAttachments: (WorkspaceMedia.AttachmentExtractionResult, Int) -> Void

    func validateDrop(info: DropInfo) -> Bool {
        allowsEditing && WorkspaceMedia.canAcceptAttachmentDrop(info.itemProviders(for: WorkspaceMedia.acceptedDropTypes))
    }

    func dropEntered(info: DropInfo) {
        guard validateDrop(info: info) else { return }
        insertionIndex = targetIndex
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        guard validateDrop(info: info) else { return DropProposal(operation: .forbidden) }
        insertionIndex = targetIndex
        return DropProposal(operation: .copy)
    }

    func dropExited(info: DropInfo) {
        if insertionIndex == targetIndex {
            insertionIndex = nil
        }
    }

    func performDrop(info: DropInfo) -> Bool {
        insertionIndex = nil
        let providers = info.itemProviders(for: WorkspaceMedia.acceptedDropTypes)
        guard allowsEditing, WorkspaceMedia.canAcceptAttachmentDrop(providers) else { return false }
        let slot = targetIndex
        WorkspaceMedia.loadAttachments(from: providers) { result in
            guard !result.attachments.isEmpty || result.rejectedMarkdownOrDirectory else { return }
            onDropAttachments(result, slot)
        }
        return true
    }
}

private struct EditorImageBlockDropDelegate: DropDelegate {
    let allowsEditing: Bool
    let blockIndex: Int
    let extent: CGFloat
    var axis: Axis = .vertical
    @Binding var insertionIndex: Int?
    let onDropAttachments: (WorkspaceMedia.AttachmentExtractionResult, Int) -> Void

    private func resolvedTargetIndex(for info: DropInfo) -> Int {
        let midpoint = max(1, extent) * 0.5
        let coordinate = axis == .horizontal ? info.location.x : info.location.y
        return coordinate < midpoint ? blockIndex : blockIndex + 1
    }

    func validateDrop(info: DropInfo) -> Bool {
        allowsEditing && WorkspaceMedia.canAcceptAttachmentDrop(info.itemProviders(for: WorkspaceMedia.acceptedDropTypes))
    }

    func dropEntered(info: DropInfo) {
        guard validateDrop(info: info) else { return }
        insertionIndex = resolvedTargetIndex(for: info)
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        guard validateDrop(info: info) else { return DropProposal(operation: .forbidden) }
        insertionIndex = resolvedTargetIndex(for: info)
        return DropProposal(operation: .copy)
    }

    func dropExited(info: DropInfo) {
        if insertionIndex == blockIndex || insertionIndex == blockIndex + 1 {
            insertionIndex = nil
        }
    }

    func performDrop(info: DropInfo) -> Bool {
        let slot = resolvedTargetIndex(for: info)
        insertionIndex = nil
        let providers = info.itemProviders(for: WorkspaceMedia.acceptedDropTypes)
        guard allowsEditing, WorkspaceMedia.canAcceptAttachmentDrop(providers) else { return false }
        WorkspaceMedia.loadAttachments(from: providers) { result in
            guard !result.attachments.isEmpty || result.rejectedMarkdownOrDirectory else { return }
            onDropAttachments(result, slot)
        }
        return true
    }
}

/// Tappable inter-block gap strip and blinking `GapCursor` caret rendered before,
/// between, and after non-prose blocks (e.g. adjacent `spiti-view` inline views).
private struct EditorGapSlotView: View {
    let isActive: Bool
    let accessibilityID: String
    let onTap: () -> Void

    @State private var caretVisible = true

    var body: some View {
        ZStack(alignment: .leading) {
            Color.clear
                .frame(maxWidth: .infinity)
                .frame(height: isActive ? 20 : 12)
                .contentShape(Rectangle())

            if isActive {
                HStack(spacing: 6) {
                    RoundedRectangle(cornerRadius: 1, style: .continuous)
                        .fill(Color.primary)
                        .frame(width: 2, height: 18)
                        .opacity(caretVisible ? 1 : 0.15)
                    Rectangle()
                        .fill(Color.primary.opacity(0.18))
                        .frame(height: 1)
                }
                .padding(.horizontal, 20)
                .allowsHitTesting(false)
                .task(id: isActive) {
                    caretVisible = true
                    while !Task.isCancelled {
                        try? await Task.sleep(nanoseconds: 530_000_000)
                        caretVisible.toggle()
                    }
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityIdentifier(accessibilityID)
        .accessibilityLabel(isActive ? "Insertion cursor between blocks" : "Insert line here")
        .accessibilityAddTraits(.isButton)
        .onTapGesture {
            onTap()
        }
    }
}

/// Stable per-block callback box so `PluginBlockActions` never changes identity across prose keystrokes.
@MainActor
private final class PluginBlockCallbackBox {
    var onUpdateSource: ((String, String?) -> Void)?
    var onClaimFocus: (() -> Void)?
    var onReleaseFocus: (() -> Void)?
    var onExitFocus: ((PluginBlockVerticalDirection) -> Void)?
    var onRequestBlockSelection: (() -> Void)?
    var onUndo: (() -> Void)?
    var onRedo: (() -> Void)?

    lazy var actions: PluginBlockActions = PluginBlockActions(
        updateSource: { [weak self] newSource, undoActionName in
            self?.onUpdateSource?(newSource, undoActionName)
        },
        claimFocus: { [weak self] in
            self?.onClaimFocus?()
        },
        releaseFocus: { [weak self] in
            self?.onReleaseFocus?()
        },
        exitFocus: { [weak self] direction in
            self?.onExitFocus?(direction)
        },
        requestBlockSelection: { [weak self] in
            self?.onRequestBlockSelection?()
        }
    )
}

@MainActor
private final class PluginBlockBoxRegistry {
    private var boxes: [UUID: PluginBlockCallbackBox] = [:]

    func box(for blockID: UUID) -> PluginBlockCallbackBox {
        if let existing = boxes[blockID] {
            return existing
        }
        let created = PluginBlockCallbackBox()
        boxes[blockID] = created
        return created
    }

    func prune(keeping activeIDs: Set<UUID>) {
        boxes = boxes.filter { activeIDs.contains($0.key) }
    }
}

/// Equatable host shell around a plugin-provided block view.
/// Insulates plugin blocks from unrelated prose keystrokes, draws the native node-selection
/// ring when selected, and provides automatic host Up/Down/Escape/Cmd+Z safety for SwiftUI focusable controls.
private struct PluginBlockShell: View, Equatable {
    let input: PluginBlockInput
    let hostRevision: Int
    let callbackBox: PluginBlockCallbackBox
    let pluginHost: SpitiPluginHost

    static func == (lhs: PluginBlockShell, rhs: PluginBlockShell) -> Bool {
        lhs.input == rhs.input
            && lhs.hostRevision == rhs.hostRevision
            && ObjectIdentifier(lhs.pluginHost) == ObjectIdentifier(rhs.pluginHost)
    }

    var body: some View {
        if let pluginView = pluginHost.makeBlockView(input: input, actions: callbackBox.actions) {
            pluginView
                .padding(.vertical, 6)
                .overlay {
                    if input.isSelected {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .stroke(Color.primary.opacity(0.65), lineWidth: 2.5)
                            .allowsHitTesting(false)
                    }
                }
                .onKeyPress(keys: [.upArrow, .downArrow, .escape]) { press in
                    guard input.allowsEditing else { return .ignored }
                    let modifiers = press.modifiers.intersection([.command, .control, .option, .shift])
                    guard modifiers.isEmpty else { return .ignored }
                    switch press.key {
                    case .upArrow:
                        callbackBox.onExitFocus?(.up)
                        return .handled
                    case .downArrow:
                        callbackBox.onExitFocus?(.down)
                        return .handled
                    case .escape:
                        callbackBox.onRequestBlockSelection?()
                        return .handled
                    default:
                        return .ignored
                    }
                }
                .onKeyPress(characters: CharacterSet(charactersIn: "zZ")) { press in
                    guard input.allowsEditing else { return .ignored }
                    let mods = press.modifiers.intersection([.command, .control, .option, .shift])
                    if mods == [.command] {
                        callbackBox.onUndo?()
                        return .handled
                    }
                    if mods == [.command, .shift] {
                        callbackBox.onRedo?()
                        return .handled
                    }
                    return .ignored
                }
        }
    }
}

/// Persistent invisible first-responder host that handles keyboard navigation, `GapCursor` typing,
/// atomic block selection, link-list multi-row selection, and document-level Undo/Redo.
private struct EditorCommandResponderView: UIViewRepresentable {
    let isActive: Bool
    let shouldMaintainFirstResponder: Bool
    let canOpenSelectedAtomicBlock: Bool
    let focusToken: Int
    let needsSoftwareKeyboard: Bool
    let sessionUndoManager: UndoManager
    let onInsertText: (String) -> Bool
    let onDeleteBackward: () -> Bool
    let onDeleteForward: () -> Bool
    let onMoveUp: (Bool) -> Bool
    let onMoveDown: (Bool) -> Bool
    let onMoveLeft: () -> Bool
    let onMoveRight: () -> Bool
    let onReturn: () -> Bool
    let onOpenAtomicBlock: () -> Bool
    let onSelectAll: () -> Bool
    let onEscape: () -> Void

    final class Coordinator {
        var lastFocusToken: Int = 0
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> EditorCommandResponderUIView {
        let view = EditorCommandResponderUIView()
        view.backgroundColor = .clear
        view.isUserInteractionEnabled = false
        sync(view)
        return view
    }

    func updateUIView(_ uiView: EditorCommandResponderUIView, context: Context) {
        let keyboardModeChanged = uiView.needsSoftwareKeyboard != needsSoftwareKeyboard
        sync(uiView)
        if keyboardModeChanged, uiView.isFirstResponder {
            uiView.reloadInputViews()
        }
        let tokenChanged = focusToken != context.coordinator.lastFocusToken
        context.coordinator.lastFocusToken = focusToken
        guard isActive else {
            if uiView.isFirstResponder {
                uiView.resignFirstResponder()
            }
            return
        }
        if tokenChanged {
            if uiView.window != nil, !uiView.isFirstResponder {
                uiView.becomeFirstResponder()
            } else if uiView.window == nil {
                DispatchQueue.main.async { [weak uiView] in
                    guard let uiView, uiView.isActive, uiView.window != nil, !uiView.isFirstResponder else { return }
                    uiView.becomeFirstResponder()
                }
            }
        }
    }

    private func sync(_ view: EditorCommandResponderUIView) {
        view.isActive = isActive
        view.shouldMaintainFirstResponder = shouldMaintainFirstResponder
        view.canOpenSelectedAtomicBlock = canOpenSelectedAtomicBlock
        view.needsSoftwareKeyboard = needsSoftwareKeyboard
        view.sessionUndoManager = sessionUndoManager
        view.onInsertText = onInsertText
        view.onDeleteBackward = onDeleteBackward
        view.onDeleteForward = onDeleteForward
        view.onMoveUp = onMoveUp
        view.onMoveDown = onMoveDown
        view.onMoveLeft = onMoveLeft
        view.onMoveRight = onMoveRight
        view.onReturn = onReturn
        view.onOpenAtomicBlock = onOpenAtomicBlock
        view.onSelectAll = onSelectAll
        view.onEscape = onEscape
    }
}

private final class EditorCommandResponderUIView: UIView, UIKeyInput {
    var isActive: Bool = true
    var shouldMaintainFirstResponder: Bool = false
    var canOpenSelectedAtomicBlock: Bool = false
    var needsSoftwareKeyboard: Bool = false
    private let emptyInputView = UIView(frame: .zero)
    weak var sessionUndoManager: UndoManager?
    var onInsertText: ((String) -> Bool)?
    var onDeleteBackward: (() -> Bool)?
    var onDeleteForward: (() -> Bool)?
    var onMoveUp: ((Bool) -> Bool)?
    var onMoveDown: ((Bool) -> Bool)?
    var onMoveLeft: (() -> Bool)?
    var onMoveRight: (() -> Bool)?
    var onReturn: (() -> Bool)?
    var onOpenAtomicBlock: (() -> Bool)?
    var onSelectAll: (() -> Bool)?
    var onEscape: (() -> Void)?

    override var canBecomeFirstResponder: Bool { isActive }
    override var undoManager: UndoManager? { sessionUndoManager }
    override var inputView: UIView? {
        needsSoftwareKeyboard ? nil : emptyInputView
    }

    var hasText: Bool { true }

    func insertText(_ text: String) {
        _ = onInsertText?(text)
    }

    func deleteBackward() {
        _ = onDeleteBackward?()
    }

    override func selectAll(_ sender: Any?) {
        _ = onSelectAll?()
    }

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        if action == #selector(UIResponderStandardEditActions.selectAll(_:)) {
            return isActive
        }
        return super.canPerformAction(action, withSender: sender)
    }

    override var keyCommands: [UIKeyCommand]? {
        guard isActive else { return super.keyCommands }
        var commands: [UIKeyCommand] = []
        let selectAllCmd = UIKeyCommand(input: "a", modifierFlags: .command, action: #selector(handleSelectAll))
        selectAllCmd.wantsPriorityOverSystemBehavior = true
        let esc = UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(handleEscape))
        esc.wantsPriorityOverSystemBehavior = true
        commands.append(contentsOf: [selectAllCmd, esc])

        if shouldMaintainFirstResponder {
            let navCommands: [(String, UIKeyModifierFlags, Selector)] = [
                (UIKeyCommand.inputUpArrow, [], #selector(handleMoveUp)),
                (UIKeyCommand.inputDownArrow, [], #selector(handleMoveDown)),
                (UIKeyCommand.inputLeftArrow, [], #selector(handleMoveLeft)),
                (UIKeyCommand.inputRightArrow, [], #selector(handleMoveRight)),
                (UIKeyCommand.inputUpArrow, .shift, #selector(handleShiftMoveUp)),
                (UIKeyCommand.inputDownArrow, .shift, #selector(handleShiftMoveDown)),
                ("\r", [], #selector(handleReturn)),
                (UIKeyCommand.inputDelete, [], #selector(handleDeleteBackward)),
                ("\u{7f}", [], #selector(handleDeleteForward))
            ]
            for (input, modifiers, action) in navCommands {
                let cmd = UIKeyCommand(input: input, modifierFlags: modifiers, action: action)
                cmd.wantsPriorityOverSystemBehavior = true
                commands.append(cmd)
            }
            if canOpenSelectedAtomicBlock {
                let space = UIKeyCommand(input: " ", modifierFlags: [], action: #selector(handleOpenAtomicBlock))
                space.wantsPriorityOverSystemBehavior = true
                commands.append(space)
            }
        }
        return commands + (super.keyCommands ?? [])
    }

    @objc private func handleSelectAll() { _ = onSelectAll?() }
    @objc private func handleEscape() { onEscape?() }
    @objc private func handleMoveUp() { _ = onMoveUp?(false) }
    @objc private func handleMoveDown() { _ = onMoveDown?(false) }
    @objc private func handleMoveLeft() { _ = onMoveLeft?() }
    @objc private func handleMoveRight() { _ = onMoveRight?() }
    @objc private func handleShiftMoveUp() { _ = onMoveUp?(true) }
    @objc private func handleShiftMoveDown() { _ = onMoveDown?(true) }
    @objc private func handleReturn() { _ = onReturn?() }
    @objc private func handleDeleteBackward() { _ = onDeleteBackward?() }
    @objc private func handleDeleteForward() { _ = onDeleteForward?() }
    @objc private func handleOpenAtomicBlock() { _ = onOpenAtomicBlock?() }
}
