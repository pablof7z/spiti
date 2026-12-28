import Combine
import NotesPeer
import SpitiPluginKit
import SwiftUI

struct NewNoteDraft: Codable, Hashable, Sendable {
    let id: UUID
    let directory: String
    /// Optional explicit target path (e.g., from Quick Open "Create `projects/foo.md`").
    /// When nil, the path is derived on commit from the typed title or `fallbackSlug`.
    let explicitPath: String?
    /// Fallback filename slug when no explicit title is present (e.g., `"item"` or `"note"`).
    let fallbackSlug: String
    /// Initial full markdown (frontmatter + optional template body).
    let initialMarkdown: String
    /// Display title for pane/tab/breadcrumb chrome before the draft is committed.
    let displayTitle: String

    init(
        id: UUID = UUID(),
        directory: String,
        explicitPath: String? = nil,
        fallbackSlug: String = "note",
        initialMarkdown: String = "",
        displayTitle: String = "New Note"
    ) {
        self.id = id
        self.directory = directory
        self.explicitPath = explicitPath
        self.fallbackSlug = fallbackSlug
        self.initialMarkdown = initialMarkdown
        self.displayTitle = displayTitle
    }

    static func blank(inDirectory directory: String) -> NewNoteDraft {
        NewNoteDraft(directory: directory)
    }

    static func normalizedComparableBody(_ body: String) -> String {
        if let heading = NoteSummary.leadingTitle(in: body), heading.source.isEmpty {
            return heading.rest.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return body.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func normalizedComparableProperties(_ propertiesSource: String) -> String {
        propertiesSource.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func shouldCommit(initialMarkdown: String, currentMarkdown: String) -> Bool {
        if currentMarkdown == initialMarkdown {
            return false
        }
        let initialDoc = NoteDocument(initialMarkdown)
        let currentDoc = NoteDocument(currentMarkdown)
        if normalizedComparableProperties(currentDoc.propertiesSource) != normalizedComparableProperties(initialDoc.propertiesSource) {
            return true
        }
        let normalizedInitialBody = normalizedComparableBody(initialDoc.body)
        let normalizedCurrentBody = normalizedComparableBody(currentDoc.body)
        guard !normalizedCurrentBody.isEmpty else {
            return false
        }
        return normalizedCurrentBody != normalizedInitialBody
    }

    /// True once the user has written body content below the title line or edited properties.
    /// Keeps single-line title edits in memory until the user finishes the title or leaves,
    /// avoiding premature half-typed slugs and orphan files when the user clears the title.
    static func shouldAutoCommitWhileEditing(initialMarkdown: String, currentMarkdown: String) -> Bool {
        guard shouldCommit(initialMarkdown: initialMarkdown, currentMarkdown: currentMarkdown) else {
            return false
        }
        let initialDoc = NoteDocument(initialMarkdown)
        let currentDoc = NoteDocument(currentMarkdown)
        if normalizedComparableProperties(currentDoc.propertiesSource) != normalizedComparableProperties(initialDoc.propertiesSource) {
            return true
        }
        return normalizedComparableBody(currentDoc.body).contains("\n")
    }
}

struct WorkspaceDownloadIndicator: View {
    @ObservedObject var download: WorkspaceDownload

    var body: some View {
        Color.clear
            .frame(width: 24, height: 18)
            .overlay {
                if let status = download.status {
                    indicator(for: status)
                }
            }
    }

    private func indicator(for status: WorkspaceDownload.Status) -> some View {
        let label = status.isReceiving ? "Syncing group" : "Waiting to sync"
        let count = status.notes.map { "\($0.received) of \($0.total) notes downloaded" } ?? ""

        return Group {
            if !status.isReceiving {
                Image(systemName: "clock")
                    .font(.footnote)
            } else {
                ProgressView()
                    .controlSize(.small)
            }
        }
        .foregroundStyle(.secondary)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(count)
        .accessibilityIdentifier("sync-download-status")
        #if targetEnvironment(macCatalyst)
        .help(count.isEmpty ? label : "\(label). \(count)")
        #endif
    }
}

enum NoteArchiveMenuAction: Equatable {
    case none
    case archive
    case unarchive
    case openArchivedParent(String)

    static func resolve(
        path: String,
        hasSavedDocument: Bool,
        isDirectlyArchived: Bool,
        archivedAncestorPath: String?
    ) -> NoteArchiveMenuAction {
        guard hasSavedDocument else {
            return .none
        }
        if isDirectlyArchived {
            return .unarchive
        }
        if let ancestor = archivedAncestorPath {
            return .openArchivedParent(ancestor)
        }
        return .archive
    }
}

struct WorkspaceDocumentScreen: View {
    let initialPath: String?
    let draft: NewNoteDraft?
    let pendingSubNote: PendingSubNote?
    let autoFocus: Bool
    let showsBackButton: Bool
    @ObservedObject var store: WorkspaceStore
    @ObservedObject var sync: WorkspaceSyncCoordinator
    let onNavigate: (WorkspaceDestination) -> Void
    let onNavigateBack: () -> Void
    let onJumpToHierarchy: (WorkspaceHierarchyTarget) -> Void
    let onOpenTagSearch: (String) -> Void
    let onDraftCommitted: ((String) -> Void)?
    let onOpenTreeSheet: (() -> Void)?
    let isActivePane: Bool
    let onRegisterFlush: ((UUID, @escaping () -> Void) -> Void)?
    let onUnregisterFlush: ((UUID) -> Void)?
    let shouldKeepPresenceOpen: ((String) -> Bool)?
    let onRequestFocusPane: (() -> Void)?
    let onOpenInSplit: ((String, Bool) -> Void)?

    @State private var activePath: String?
    @State private var activeDraft: NewNoteDraft?
    @State private var uncreatedBody: String?
    @State private var pendingBeginViewingTask: Task<Void, Never>?
    @State private var focusTitleTrigger = 0
    @State private var focusEditorTrigger = 0
    @State private var editorFlushHandle = EditorFlushHandle()
    @State private var blockInsertion: BlockInsertionPresentation?
    @State private var documentIsVisible = false
    @State private var moveObserverID: UUID?
    @State private var movedDocumentFrom: String?
    @Environment(\.documentBlockRequests) private var blockRequests

    private struct BlockInsertionPresentation: Identifiable {
        let id = UUID()
        let kind: DocumentBlockKind
        let hostPath: String
        let commit: SegmentedEditorSession.CapturedBlockInsertion
    }

    private var canInsertDocumentBlock: Bool {
        let document = NoteDocument(currentSource)
        return documentIsVisible && isActivePane && !document.isContact && !document.isView
    }

    @discardableResult
    private func beginBlockInsertion(_ kind: DocumentBlockKind) -> Bool {
        guard canInsertDocumentBlock, blockInsertion == nil,
              let commit = editorFlushHandle.captureBlockInsertion?() else { return false }
        blockInsertion = BlockInsertionPresentation(kind: kind, hostPath: effectivePath, commit: commit)
        return true
    }

    @discardableResult
    private func commitBlockInsertion(_ request: BlockInsertionPresentation, markdown: String, undoName: String) -> Bool {
        guard canInsertDocumentBlock, request.hostPath == effectivePath, blockInsertion?.id == request.id,
              request.commit(markdown, undoName) else { return false }
        blockInsertion = nil
        return true
    }

    @State private var toolbarActions = DocumentToolbarActionsBox()
    @State private var hasEditedSinceLastExplicitSave = false
    @State private var isEditing: Bool
    @State private var viewVisibilityToken = UUID()
    @State private var flushRegistrationToken = UUID()
    @State private var inspectorRegistrationToken = UUID()
    @State private var isEditorFocused = false
    @State private var localPropertiesOpen = false
    @State private var compactInspectorTabID = "info"
    @Environment(WorkspacePropertiesInspectorController.self) private var workspaceInspectorController: WorkspacePropertiesInspectorController?
    @State private var showsIconEditor = false
    @State private var showsPageSettings = false
    @State private var pendingDeletePath: String?
    @State private var noteActionIssue: String?
    @State private var saveErrorTrigger = 0
    @State private var saveRecoveredTrigger = 0

    // Attachment capture & insertion state
    @State private var showingCamera = false
    @State private var showingVoiceRecorder = false
    @State private var pendingAttachmentAction: SingleShotAction<[String]>?
    @State private var pendingInsertToken = 0
    @State private var pendingInsertText: String?
    @State private var activeLightbox: LightboxContent?
    @State private var pendingLightboxDismissAction: (() -> Void)?
    @State private var quickLookItem: QuickLookPreviewItem?

    @Environment(\.workspaceRunPinnedCommand) private var runPinnedCommand
    @Environment(\.workspaceConsumeAutoFocus) private var consumeAutoFocus

    @Environment(\.openURL) private var openURL
    @Environment(\.pluginNavigation) private var pluginNavigation
    @Environment(\.activeWorkspaceLayoutID) private var activeWorkspaceLayoutID
    @Environment(\.workspaceWindowSceneID) private var windowSceneID
    @Environment(\.activeEditorTarget) private var activeEditorTarget
    #if targetEnvironment(macCatalyst)
    @Environment(\.openWindow) private var openWindow
    @Environment(\.workspaceOpenInNewWindow) private var openInNewWindow
    @Environment(\.workspaceOpenWebLink) private var openWebLink
    @Environment(\.workspaceOpenResolvedNote) private var openResolvedNote
    #endif
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(
        path: String?,
        draft: NewNoteDraft? = nil,
        pendingSubNote: PendingSubNote? = nil,
        autoFocus: Bool,
        showsBackButton: Bool = true,
        store: WorkspaceStore,
        sync: WorkspaceSyncCoordinator,
        onNavigate: @escaping (WorkspaceDestination) -> Void,
        onNavigateBack: @escaping () -> Void,
        onJumpToHierarchy: @escaping (WorkspaceHierarchyTarget) -> Void,
        onOpenTagSearch: @escaping (String) -> Void,
        onDraftCommitted: ((String) -> Void)? = nil,
        onOpenTreeSheet: (() -> Void)? = nil,
        isActivePane: Bool = true,
        onRegisterFlush: ((UUID, @escaping () -> Void) -> Void)? = nil,
        onUnregisterFlush: ((UUID) -> Void)? = nil,
        shouldKeepPresenceOpen: ((String) -> Bool)? = nil,
        onRequestFocusPane: (() -> Void)? = nil,
        onOpenInSplit: ((String, Bool) -> Void)? = nil
    ) {
        self.initialPath = path
        self.draft = draft
        self.pendingSubNote = pendingSubNote
        #if DEBUG
        let effectiveAutoFocus = autoFocus || (ProcessInfo.processInfo.environment["SPITI_UI_REVIEW_SCENARIO"] == "typing-perf-large" && path == store.resolvedStartPageStoragePath)
        #else
        let effectiveAutoFocus = autoFocus
        #endif
        self.autoFocus = effectiveAutoFocus
        self.showsBackButton = showsBackButton
        self.store = store
        self.sync = sync
        self.onNavigate = onNavigate
        self.onNavigateBack = onNavigateBack
        self.onJumpToHierarchy = onJumpToHierarchy
        self.onOpenTagSearch = onOpenTagSearch
        self.onDraftCommitted = onDraftCommitted
        self.onOpenTreeSheet = onOpenTreeSheet
        self.isActivePane = isActivePane
        self.onRegisterFlush = onRegisterFlush
        self.onUnregisterFlush = onUnregisterFlush
        self.shouldKeepPresenceOpen = shouldKeepPresenceOpen
        self.onRequestFocusPane = onRequestFocusPane
        self.onOpenInSplit = onOpenInSplit
        let isUnwrittenSubNote = pendingSubNote != nil
            && !(path.map { store.exists($0) || store.didFailSave($0) } ?? false)
        let resolvedInitialPath = isUnwrittenSubNote ? nil : path
        _activePath = State(initialValue: resolvedInitialPath)
        _activeDraft = State(initialValue: draft)
        _isEditing = State(initialValue: effectiveAutoFocus || path == nil || isUnwrittenSubNote)
    }

    private var usesInspectorSidebar: Bool {
        #if targetEnvironment(macCatalyst)
        return true
        #else
        return horizontalSizeClass == .regular
        #endif
    }

    private var usesNativeWindowInspector: Bool {
        workspaceInspectorController != nil && usesInspectorSidebar
    }

    private var isPropertiesPresented: Bool {
        if usesNativeWindowInspector, let workspaceInspectorController {
            return workspaceInspectorController.isPresented
        }
        return localPropertiesOpen
    }

    private func setPropertiesPresented(_ presented: Bool) {
        if usesNativeWindowInspector, let workspaceInspectorController {
            workspaceInspectorController.setPresented(presented)
        } else {
            localPropertiesOpen = presented
        }
    }

    private func metadataBaseSource(for path: String) -> String {
        let existing = store.text(for: path)
        guard !store.exists(path),
              !store.didFailSave(path),
              existing.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return existing
        }
        let descendants = store.directoryCards(
            forDocumentPath: path,
            includeHidden: store.showHiddenPaths,
            sort: store.folderSort(forNotePath: path)
        )
        return descendants.isEmpty
            ? existing
            : NoteMarkdown.synthesizedDirectoryBody(forDocumentPath: path, descendants: descendants)
    }

    private func handlePropertyChange(_ change: WorkspacePropertyMutation) throws -> NotePropertiesView.ChangeReceipt {
        if let activePath {
            editorFlushHandle.flush?()
            if store.exists(activePath) {
                try store.updateNoteProperties(atStoragePath: activePath, mutations: [change])
            } else {
                let baseSource = metadataBaseSource(for: activePath)
                let updated = try store.applyingPropertyMutations(
                    [change],
                    to: baseSource,
                    targetDescription: activePath
                )
                try saveMetadata(updated, at: activePath)
            }
            return change.receipt(for: store.text(for: activePath))
        } else if let currentDraft = activeDraft ?? draft {
            let initial = currentSource
            let updated = try store.applyingPropertyMutations(
                [change],
                to: initial,
                targetDescription: currentDraft.displayTitle
            )
            let created = try store.createDraft(currentDraft, initialMarkdown: updated)
            uncreatedBody = nil
            activePath = created
            isEditing = true
            editorFlushHandle.promoteDraftPath?(created)
            sync.showNote(created, editing: isEditorFocused)
            hasEditedSinceLastExplicitSave = true
            publishDraftIfReady(path: created, markdown: updated, force: false)
            return change.receipt(for: store.text(for: activePath ?? created))
        }
        throw NoteDocument.EditError.unavailable
    }

    private func handleIconSave(_ icon: String?) throws {
        _ = try handlePropertyChange(.setIcon(icon))
    }

    private var draftDirectory: String? {
        draft?.directory
    }

    private var canCapturePhotoWithCamera: Bool {
        #if !targetEnvironment(macCatalyst)
        UIImagePickerController.isSourceTypeAvailable(.camera)
        #else
        false
        #endif
    }

    private var deviceLabel: String {
        (ProcessInfo.processInfo.isiOSAppOnMac || ProcessInfo.processInfo.isMacCatalystApp) ? "Mac" : "iPhone"
    }

    private var effectivePath: String {
        if let activePath { return activePath }
        if let initialPath { return initialPath }
        if let explicit = draft?.explicitPath { return explicit }
        return draftDirectory ?? ""
    }

    private var isDraft: Bool {
        if let activePath {
            return store.isDraft(path: activePath)
        }
        return true
    }

    private var currentSource: String {
        if let activePath { return store.text(for: activePath) }
        let base = pendingSubNote?.initialBody ?? (activeDraft ?? draft)?.initialMarkdown ?? ""
        return uncreatedBody.map { NoteDocument(base).replacingBody(with: $0) } ?? base
    }

    private var isContact: Bool {
        guard activePath != nil else { return false }
        return NoteDocument(currentSource).isContact
    }

    private var currentDirectory: String {
        if let path = activePath ?? initialPath {
            return store.pathCatalog.companionDirectory(forStorage: path)
        }
        return draftDirectory ?? ""
    }

    private struct DocumentRouteKey: Equatable {
        let initialPath: String?
        let draftID: UUID?
        let pendingSubNoteParentPath: String?
        let pendingSubNoteTitle: String?
    }

    struct SavedDocumentPresence: Equatable {
        let activePath: String?
        let hasSavedDocument: Bool

        enum Transition: Equatable {
            case none
            case created(path: String)
            case deleted(path: String)
        }

        static func transition(from previous: Self, to current: Self) -> Transition {
            if !previous.hasSavedDocument, current.hasSavedDocument, let path = current.activePath {
                return .created(path: path)
            }
            if previous.hasSavedDocument,
               !current.hasSavedDocument,
               let previousPath = previous.activePath,
               let currentPath = current.activePath,
               previousPath.caseInsensitiveCompare(currentPath) == .orderedSame {
                return .deleted(path: currentPath)
            }
            return .none
        }
    }

    private var documentRouteKey: DocumentRouteKey {
        DocumentRouteKey(
            initialPath: initialPath,
            draftID: draft?.id,
            pendingSubNoteParentPath: pendingSubNote?.parentPath,
            pendingSubNoteTitle: pendingSubNote?.title
        )
    }

    private func documentScopeHeader(for summary: NoteSummary) -> (title: String, isFilenameFallback: Bool) {
        if let activePath {
            let scope = WorkspaceScope(rootPath: activePath)
            if scope.isHome {
                return (summary.isUntitled ? "Home" : summary.title, false)
            }
            if !summary.isUntitled {
                return (summary.title, false)
            }
            let fallback = store.linkMetadataEntry(forPath: scope.rootPath)?.title
                ?? WorkspacePath.displayName(for: scope.rootPath)
            return (fallback, false)
        }
        if let pendingSubNote {
            let fallback = pendingSubNote.title.isEmpty ? "New Note" : pendingSubNote.title
            return (summary.isUntitled ? fallback : summary.title, false)
        }
        let fallback = draft?.displayTitle ?? "New Note"
        return (summary.isUntitled ? fallback : summary.title, false)
    }

    private func navTitle(for summary: NoteSummary, isContact: Bool) -> String {
        guard let path = activePath ?? initialPath else { return draft?.displayTitle ?? "New Note" }
        if isContact {
            if !summary.isUntitled {
                return summary.title.count > 24 ? String(summary.title.prefix(23)) + "…" : summary.title
            }
            return WorkspacePath.displayName(for: path)
        }
        let stem = WorkspacePath.fileStem(for: path, in: store.pathCatalog)
        return stem.count > 24 ? String(stem.prefix(23)) + "…" : stem
    }

    private func scheduleBeginViewing(path: String) {
        pendingBeginViewingTask?.cancel()
        let token = viewVisibilityToken
        pendingBeginViewingTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
            store.beginViewing(token: token, path: path)
        }
    }

    private func cancelPendingBeginViewing() {
        pendingBeginViewingTask?.cancel()
        pendingBeginViewingTask = nil
    }

    private func togglePropertiesInspector() {
        if usesInspectorSidebar {
            setPropertiesPresented(!isPropertiesPresented)
        } else {
            withAnimation {
                setPropertiesPresented(!isPropertiesPresented)
            }
        }
    }

    var body: some View {
        #if DEBUG && targetEnvironment(simulator)
        let _ = IdleRenderReview.record("note")
        #endif
        let _ = store.revisionTick
        let assetTick = store.assetRevisionTick
        let document = NoteDocument(currentSource)
        let documentIsContact = document.isContact
        let pageIconImage = store.noteIconImage(forPath: effectivePath, frontmatterIcon: document.icon)
        let canShowPropertiesInspector = activePath != nil || draft != nil
        let compactPropertiesSheetBinding = Binding<Bool>(
            get: { !usesNativeWindowInspector && canShowPropertiesInspector && isPropertiesPresented },
            set: { newValue in
                if !usesNativeWindowInspector {
                    setPropertiesPresented(newValue)
                }
            }
        )
        let inspectorSyncKey = WorkspacePropertiesInspectorSyncKey(
            isActivePane: isActivePane,
            canShow: usesNativeWindowInspector && canShowPropertiesInspector,
            path: effectivePath,
            source: document.propertiesSource,
            icon: document.icon,
            isContact: documentIsContact
        )
        let publishInspectorTarget: () -> Void = {
            guard let workspaceInspectorController else { return }
            if inspectorSyncKey.isActivePane && inspectorSyncKey.canShow {
                workspaceInspectorController.update(
                    target: WorkspacePropertiesInspectorController.Target(
                        token: inspectorRegistrationToken,
                        path: effectivePath,
                        source: document.propertiesSource,
                        isContact: documentIsContact,
                        allowsArchiving: true,
                        pageIcon: document.icon,
                        pageIconImage: pageIconImage,
                        onSaveIcon: handleIconSave,
                        onChange: handlePropertyChange
                    )
                )
            } else {
                workspaceInspectorController.clear(token: inspectorRegistrationToken)
            }
        }
        Group {
            if let activePath, document.isView {
                ViewDetailView(
                    store: store,
                    sync: sync,
                    path: activePath,
                    onOpenPage: { targetPath in
                        onNavigate(.file(path: targetPath, autoFocus: false))
                    },
                    onOpenPageInEditMode: { targetPath in
                        onNavigate(.file(path: targetPath, autoFocus: true))
                    },
                    onOpenPageInSplit: onOpenInSplit,
                    onOpenSubNote: { draft in
                        onNavigate(.file(
                            path: store.proposedSubNotePath(for: draft),
                            autoFocus: true,
                            pendingSubNote: draft
                        ))
                    },
                    onJumpToHome: {
                        if let startPath = store.resolvedStartPageStoragePath {
                            onJumpToHierarchy(.note(path: startPath))
                        }
                    },
                    onOpenTagSearch: onOpenTagSearch,
                    onOpenTreeSheet: !showsBackButton ? onOpenTreeSheet : nil,
                    onNavigate: onNavigate,
                    usesInspectorSidebar: usesInspectorSidebar,
                    onToggleProperties: togglePropertiesInspector,
                    onRequestDelete: { targetPath in
                        pendingDeletePath = targetPath
                    }
                )
                .id(activePath)
            } else {
                regularDocumentBody(document: document, assetTick: assetTick)
            }
        }
        .sheet(isPresented: compactPropertiesSheetBinding) {
            let logicalPath = store.pathCatalog.logicalPath(forStorage: effectivePath)
            InspectorTabHostView(
                store: store,
                logicalPath: logicalPath,
                storagePath: effectivePath,
                source: document.propertiesSource,
                isContact: documentIsContact,
                allowsArchiving: true,
                pageIcon: document.icon,
                pageIconImage: pageIconImage,
                isSheetPresentation: true,
                selectedTabID: Binding(
                    get: { workspaceInspectorController?.selectedTabID ?? compactInspectorTabID },
                    set: { next in
                        compactInspectorTabID = next
                        workspaceInspectorController?.selectedTabID = next
                    }
                ),
                onSaveIcon: handleIconSave,
                onChange: handlePropertyChange,
                onDismiss: {
                    setPropertiesPresented(false)
                }
            )
        }
        .onAppear {
            documentIsVisible = true
            if moveObserverID == nil {
                moveObserverID = store.addChangeObserver { event in
                    guard case .pathsMoved(let mapping, _) = event, let oldPath = activePath,
                          let newPath = mapping[oldPath], newPath != oldPath else { return }
                    blockInsertion = nil
                    movedDocumentFrom = oldPath
                    activePath = newPath
                }
            }
            publishInspectorTarget()
        }
        .onChange(of: inspectorSyncKey) { _, _ in
            publishInspectorTarget()
        }
        .onDisappear {
            documentIsVisible = false
            blockInsertion = nil
            if let moveObserverID {
                store.removeChangeObserver(moveObserverID)
                self.moveObserverID = nil
            }
            workspaceInspectorController?.clear(token: inspectorRegistrationToken)
        }
        .onReceive(NotificationCenter.default.publisher(for: .spitiToggleProperties)) { notification in
            #if targetEnvironment(macCatalyst)
            if let targetSceneID = notification.object as? String,
               let windowSceneID,
               targetSceneID != windowSceneID {
                return
            }
            #endif
            guard isActivePane, canShowPropertiesInspector else { return }
            setPropertiesPresented(!isPropertiesPresented)
        }
        .confirmationDialog(
            "Delete this note?",
            isPresented: Binding(
                get: { pendingDeletePath != nil },
                set: { if !$0 { pendingDeletePath = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Delete Note", role: .destructive) {
                guard let targetPath = pendingDeletePath else { return }
                pendingDeletePath = nil
                let target = PathActionPolicy.target(for: targetPath, in: store)
                guard PathActionPolicy.authorize(.delete, for: target, in: store) else { return }
                performNoteAction { try store.softDelete(targetPath) }
                if targetPath == activePath {
                    onNavigateBack()
                }
            }
        } message: {
            Text("Linked notes will stay in the workspace.")
        }
        .alert("Couldn’t change note", isPresented: Binding(
            get: { noteActionIssue != nil },
            set: { if !$0 { noteActionIssue = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(noteActionIssue ?? "")
        }
        .onChange(of: documentRouteKey) { _, _ in
            handleDocumentRouteChange()
        }
        .onReceive(NotificationCenter.default.publisher(for: .spitiSaveActiveNote)) { notification in
            if let senderStore = notification.object as? WorkspaceStore, senderStore !== store {
                return
            }
            #if targetEnvironment(macCatalyst)
            guard isActivePane else { return }
            #endif
            let requestedPath = notification.userInfo?["path"] as? String
            if let requestedPath {
                guard activePath == requestedPath else { return }
            } else if !isDraft {
                return
            }
            flushAndCommitDraftIfNeeded()
            if let activePath {
                markExplicitSave(for: activePath, force: true)
            }
        }
        .preference(key: CanInsertDocumentBlock.self, value: canInsertDocumentBlock)
        .onReceive(blockRequests?.eraseToAnyPublisher() ?? Empty().eraseToAnyPublisher()) { request in
            guard !request.accepted else { return }
            request.accepted = beginBlockInsertion(request.kind)
        }
        .sheet(item: $blockInsertion) { request in
            switch request.kind {
            case .inlineView:
                InlineViewBlockEditorSheet(
                    store: store, parentPath: request.hostPath, initialRawCode: nil, mode: .insert
                ) { _, code in
                    commitBlockInsertion(
                        request,
                        markdown: SegmentedDocumentCodec.formatFencedBlock(language: ViewDocument.fenceLanguage, rawCode: code),
                        undoName: "Insert Inline View"
                    )
                }
            case .kanbanColumn:
                KanbanColumnPickerSheet(
                    store: store, initialBoardPath: nil, initialColumnID: nil, mode: .insert
                ) { spec in
                    if !commitBlockInsertion(
                        request,
                        markdown: KanbanColumnBlockParser.formatFencedBlock(spec),
                        undoName: "Insert Kanban Column"
                    ) {
                        blockInsertion = nil
                        noteActionIssue = "The note changed. Move the cursor and try inserting again."
                    }
                }
            }
        }
    }

    private func flushAndCommitDraftIfNeeded(notifyRoute: Bool = true) {
        editorFlushHandle.flush?()
        if let activePath, store.isDraft(path: activePath) {
            publishDraftIfReady(path: activePath, markdown: store.text(for: activePath), force: true, notifyRoute: notifyRoute)
        }
    }

    private func preferredDraftSlug(for path: String, markdown: String) -> String? {
        guard let currentDraft = activeDraft ?? draft else { return nil }
        if currentDraft.explicitPath != nil { return nil }
        return editedDraftSlug(
            explicitPath: false,
            initialMarkdown: currentDraft.initialMarkdown,
            currentMarkdown: markdown,
            fallbackSlug: currentDraft.fallbackSlug
        )
    }

    private func finalizeLeavingDocument(path oldPath: String, isCompactDraftHandoff: Bool) {
        let keptOpenElsewhere = shouldKeepPresenceOpen?(oldPath) == true
        let prunedEmptyDraft = (!isCompactDraftHandoff && !keptOpenElsewhere)
            ? store.finalizeDraftOnLeave(
                at: oldPath,
                preferredSlug: preferredDraftSlug(for: oldPath, markdown: store.text(for: oldPath))
            )
            : false
        if !prunedEmptyDraft {
            markExplicitSave(for: oldPath, force: false)
        }
        if !keptOpenElsewhere {
            sync.hideNote(oldPath)
        }
    }

    private func markExplicitSave(for path: String, force: Bool) {
        guard force || hasEditedSinceLastExplicitSave else { return }
        flushAndCommitDraftIfNeeded()
        store.markNoteSaved(path)
        hasEditedSinceLastExplicitSave = false
    }

    private func handleDocumentRouteChange() {
        // If we just committed a draft to `initialPath`, `activePath` already matches it.
        if let targetPath = initialPath, activePath == targetPath {
            activeDraft = draft
            return
        }
        blockInsertion = nil
        movedDocumentFrom = nil
        pendingAttachmentAction?.finish(nil); pendingAttachmentAction = nil
        flushAndCommitDraftIfNeeded(notifyRoute: false)
        if let oldPath = activePath {
            finalizeLeavingDocument(path: oldPath, isCompactDraftHandoff: false)
        }
        localPropertiesOpen = false
        showsIconEditor = false
        showsPageSettings = false
        pendingDeletePath = nil

        let isUnwrittenSubNote = pendingSubNote != nil
            && !(initialPath.map { store.exists($0) || store.didFailSave($0) } ?? false)
        let nextActivePath = isUnwrittenSubNote ? nil : initialPath
        let nextDocument: NoteDocument? = {
            if let nextActivePath {
                return NoteDocument(store.text(for: nextActivePath))
            }
            if let draft {
                return NoteDocument(draft.initialMarkdown)
            }
            return nil
        }()
        let nextIsView = nextDocument?.isView ?? false
        let nextIsEditing = !nextIsView && (autoFocus || initialPath == nil || isUnwrittenSubNote)

        activePath = nextActivePath
        activeDraft = draft
        uncreatedBody = nil
        isEditing = nextIsEditing
        hasEditedSinceLastExplicitSave = false
        if let nextActivePath, isActivePane, !nextIsView {
            sync.showNote(nextActivePath, editing: false)
        }
        if autoFocus && !nextIsView {
            if let nextActivePath {
                focusEditorTrigger += 1
                consumeAutoFocus?(nextActivePath)
            } else {
                focusTitleTrigger += 1
            }
        }
        if !nextIsView {
            onRegisterFlush?(flushRegistrationToken) {
                flushAndCommitDraftIfNeeded()
            }
        }
    }

    @ViewBuilder
    private func regularDocumentBody(document: NoteDocument, assetTick: Int) -> some View {
        let pagePinnedCommands: [ResolvedPinnedCommand] = {
            guard let activePath, !isDraft else { return [] }
            return store.resolvedPinnedCommands(forNotePath: activePath)
        }()
        let documentIsContact = activePath != nil && document.isContact
        let summary = NoteSummary(text: document.body, pending: false, blocked: false, showsApproval: false)
        let titleText = navTitle(for: summary, isContact: documentIsContact)
        let saveFailed = activePath.map { store.didFailSave($0) } ?? false
        let hasSavedDocument = activePath.map { store.exists($0) } ?? false
        let unlinkedForMissingFile: [WorkspaceEntrySummary] = {
            guard let activePath,
                  !hasSavedDocument,
                  !saveFailed,
                  !documentIsContact else {
                return []
            }
            return store.directoryCards(
                forDocumentPath: activePath,
                includeHidden: store.showHiddenPaths,
                sort: store.folderSort(forNotePath: activePath)
            )
        }()
        let editorBody: String = {
            if let activePath, !unlinkedForMissingFile.isEmpty {
                return NoteMarkdown.synthesizedDirectoryBody(
                    forDocumentPath: activePath,
                    descendants: unlinkedForMissingFile
                )
            }
            return document.body
        }()
        let showsContactRenderer = documentIsContact && !isEditing && !isDraft
        let usesNativeLargeTitle = false
        let scopeHeader = documentScopeHeader(for: summary)
        let pageIconImage = store.noteIconImage(forPath: effectivePath, frontmatterIcon: document.icon)
        let resolvedAppearance = store.resolvedAppearance(forNotePath: activePath ?? effectivePath).effective

        let resolvedPluginOverflowActions: [PluginPathOverflowAction] = {
            guard isActivePane, let path = activePath else { return [] }
            let logicalPath = store.pathCatalog.logicalPath(forStorage: path)
            return store.pluginHost.pathOverflowActions(
                for: PluginResourceKind.note,
                logicalPath: logicalPath
            )
        }()
        let toolbarState: DocumentToolbarState = {
            guard isActivePane else {
                return DocumentToolbarState.inactive
            }
            let hierarchy: WorkspaceNavigationHierarchy? = showsBackButton
                ? WorkspaceSidebarTree.navigationHierarchy(
                    forPath: activePath,
                    draftDirectory: draftDirectory,
                    isContact: documentIsContact,
                    contacts: store.linkMetadataContacts,
                    pathCatalog: store.pathCatalog,
                    entriesForFallback: store.linkMetadata.entries,
                    sidebarTree: store.sidebarTree
                )
                : nil
            let collaborators: [DocumentToolbarCollaborator] = isDraft ? [] : sync.collaborators.map { peer in
                let label: String
                let isExternal: Bool
                switch peer.presentity {
                case .member:
                    isExternal = false
                    label = peer.editing ? "\(peer.name), editing" : peer.name
                case .external(let system, _, let name):
                    isExternal = true
                    switch peer.activity {
                    case .working(let status):
                        if let status, !status.isEmpty {
                            label = "@\(name) (\(system)) — \(status)"
                        } else {
                            label = "@\(name) (\(system)), working"
                        }
                    case .editing:
                        label = "@\(name) (\(system)), editing"
                    case .viewing:
                        label = "@\(name) (\(system))"
                    }
                }
                let avatarByteCount = isExternal
                    ? 0
                    : (store.roster?.avatarData(forPeerEndpoint: peer.endpoint, fallbackName: peer.name)?.count ?? 0)
                return DocumentToolbarCollaborator(
                    endpoint: peer.endpoint,
                    name: peer.name,
                    colorKey: peer.externalActorID ?? peer.name,
                    label: label,
                    isExternal: isExternal,
                    avatarByteCount: avatarByteCount
                )
            }
            let overflowTarget: PathShellTarget?
            let overflowCapabilities: PathCapabilities
            let isPinned: Bool
            let isDirectlyArchived: Bool
            let archivedAncestorPath: String?
            let showsContactEdit: Bool
            if let path = activePath {
                let shellTarget: PathShellTarget = .note(path: path, hasSavedDocument: hasSavedDocument)
                overflowTarget = shellTarget
                overflowCapabilities = PathActionPolicy.capabilities(for: shellTarget, in: store)
                isPinned = store.isPinned(path: path, in: activeWorkspaceLayoutID)
                isDirectlyArchived = store.isDirectlyArchived(path: path)
                archivedAncestorPath = store.archivedAncestorPath(for: path)
                showsContactEdit = documentIsContact && !isDraft && !isEditing
            } else if draft != nil {
                overflowTarget = .draft
                overflowCapabilities = PathActionPolicy.capabilities(for: .draft, in: store)
                isPinned = false
                isDirectlyArchived = false
                archivedAncestorPath = nil
                showsContactEdit = false
            } else {
                overflowTarget = nil
                overflowCapabilities = .none
                isPinned = false
                isDirectlyArchived = false
                archivedAncestorPath = nil
                showsContactEdit = false
            }
            return DocumentToolbarState(
                isActivePane: true,
                showsBackHierarchyButton: showsBackButton,
                showsTreeSheetButton: !showsBackButton && onOpenTreeSheet != nil,
                showsBackButton: showsBackButton,
                hierarchy: hierarchy,
                pagePinnedCommands: runPinnedCommand != nil ? pagePinnedCommands : [],
                collaborators: collaborators,
                colorScheme: colorScheme,
                showsDoneButton: !isDraft && (isEditorFocused || (documentIsContact && isEditing)),
                overflowTarget: overflowTarget,
                overflowCapabilities: overflowCapabilities,
                isPinned: isPinned,
                isDirectlyArchived: isDirectlyArchived,
                archivedAncestorPath: archivedAncestorPath,
                usesInspectorSidebar: usesInspectorSidebar,
                showsContactEdit: showsContactEdit,
                pluginOverflowActions: resolvedPluginOverflowActions.map {
                    DocumentPluginOverflowActionDescriptor(
                        id: $0.id,
                        title: $0.title,
                        systemImage: $0.systemImage,
                        isSelected: $0.isSelected
                    )
                }
            )
        }()
        let _ = {
            toolbarActions.onBack = {
                flushAndCommitDraftIfNeeded(notifyRoute: false)
                onNavigateBack()
            }
            toolbarActions.onSelectHierarchy = { target in
                flushAndCommitDraftIfNeeded(notifyRoute: false)
                onJumpToHierarchy(target)
            }
            toolbarActions.onOpenTreeSheet = onOpenTreeSheet
            toolbarActions.onRunPinnedCommand = runPinnedCommand.map { handler in { resolved in handler(resolved, activePath) } }
            toolbarActions.labelForPinnedCommand = { store.commandCatalog.displayTitle(for: $0.pin) }
            toolbarActions.iconForPinnedCommand = { store.commandCatalog.displayIcon(for: $0.pin) }
            toolbarActions.avatarForCollaborator = { endpoint, name in
                let data = store.roster?.avatarData(forPeerEndpoint: endpoint, fallbackName: name)
                return WorkspaceMedia.avatarImage(for: data)
            }
            toolbarActions.onDone = {
                editorFlushHandle.flush?()
                if let activePath {
                    markExplicitSave(for: activePath, force: true)
                }
                editorFlushHandle.dismissEditing?()
                isEditing = false
            }
            toolbarActions.onToggleProperties = togglePropertiesInspector
            toolbarActions.onTogglePinned = { capturedPath, nextPinned in
                let capturedTarget = PathActionPolicy.target(for: capturedPath, in: store)
                guard PathActionPolicy.authorize(.pin, for: capturedTarget, in: store) else { return }
                performNoteAction {
                    try store.setPinned(nextPinned, path: capturedPath, in: activeWorkspaceLayoutID)
                }
            }
            toolbarActions.onSetArchived = { capturedPath, archived in
                let capturedTarget = PathActionPolicy.target(for: capturedPath, in: store)
                guard PathActionPolicy.authorize(.archive, for: capturedTarget, in: store) else { return }
                performNoteAction {
                    try store.setArchived(archived, path: capturedPath)
                }
            }
            toolbarActions.onOpenArchivedParent = { ancestor in
                onNavigate(.file(path: ancestor, autoFocus: false))
            }
            toolbarActions.onOpenSettings = {
                showsPageSettings = true
            }
            toolbarActions.onRequestDelete = { capturedPath in
                pendingDeletePath = capturedPath
            }
            toolbarActions.onStartContactEdit = {
                isEditing = true
                focusEditorTrigger += 1
            }
            toolbarActions.pluginOverflowPerformByID = Dictionary(
                uniqueKeysWithValues: resolvedPluginOverflowActions.map { ($0.id, $0.perform) }
            )
        }()

        Group {
            if showsContactRenderer {
                ContactDetailView(
                    store: store,
                    path: effectivePath,
                    document: document,
                    appearance: resolvedAppearance,
                    pageIconImage: pageIconImage,
                    liveMarkers: effectivePath == sync.openPath ? sync.liveMarkers : [],
                    liveHighlights: effectivePath == sync.openPath ? sync.liveHighlights : [],
                    onOpenLinkedTarget: { handleOpenLinkedTarget($0, disposition: nil) },
                    onOpenTag: onOpenTagSearch,
                    onRequestEdit: {
                        isEditing = true
                        focusEditorTrigger += 1
                    }
                )
            } else {
                segmentedEditor(
                    body: editorBody, document: document,
                    hasSavedDocument: hasSavedDocument, hasSyntheticBody: !unlinkedForMissingFile.isEmpty,
                    showsDocumentTitle: !usesNativeLargeTitle
                )
                .ignoresSafeArea(.container, edges: .bottom)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .safeAreaInset(edge: .top, spacing: 0) {
            VStack(spacing: 0) {
                if saveFailed {
                    saveFailureBanner
                } else if store.folderUnavailable || sync.status == .approvalRequired {
                    Label(store.folderUnavailable
                          ? "Notes folder unavailable. Reconnect it or choose a folder in Settings."
                          : "Sharing paused. Leave this group in Settings to join again.",
                          systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote)
                        .foregroundStyle(.primary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .background(Color(.systemBackground))
                        .overlay(alignment: .bottom) { Divider() }
                        .accessibilityIdentifier("sync-status")
                }
                if let path = activePath, store.isArchived(path: path) {
                    let isDirect = store.isDirectlyArchived(path: path)
                    let ancestorPath = store.archivedAncestorPath(for: path)
                    let ancestorTitle = ancestorPath.map {
                        store.linkMetadataEntry(forPath: $0)?.title ?? WorkspacePath.displayName(for: $0)
                    }
                    ArchivedNoteStatusBar(
                        isDirectlyArchived: isDirect,
                        ancestorTitle: ancestorTitle,
                        canUnarchive: true,
                        onUnarchive: {
                            performNoteAction {
                                try store.setArchived(false, path: path)
                            }
                        },
                        onOpenAncestor: ancestorPath.map { target in
                            { onNavigate(.file(path: target, autoFocus: false)) }
                        }
                    )
                }
            }
        }
        .navigationTitle(usesNativeLargeTitle
            ? WorkspaceArchiveDisplay.titled(
                scopeHeader.title,
                isArchived: activePath.map { store.isArchived(path: $0) } ?? false
            )
            : "")
        .navigationBarTitleDisplayMode(usesNativeLargeTitle ? .large : .inline)
        .navigationBarBackButtonHidden(showsBackButton)
        #if !targetEnvironment(macCatalyst)
        .background {
            if showsBackButton {
                WorkspaceInteractiveBack()
            }
        }
        #endif
        .modifier(DocumentToolbarModifier(state: toolbarState, actions: toolbarActions))
        .compactPageHeader(
            title: scopeHeader.title,
            icon: document.icon,
            iconImage: pageIconImage,
            focusPath: activePath,
            isActivePane: isActivePane,
            store: store,
            onWillOpen: { flushAndCommitDraftIfNeeded(notifyRoute: false) },
            onNavigate: onNavigate
        )
        .sheet(isPresented: $showsIconEditor) {
            NoteIconEditor(icon: document.icon, onSave: handleIconSave)
        }
        .sheet(isPresented: $showsPageSettings) {
            if let activePath {
                pageSettings(for: activePath, title: titleText)
            }
        }
        .sheet(isPresented: $showingVoiceRecorder, onDismiss: {
            let pending = pendingAttachmentAction
            pendingAttachmentAction = nil
            pending?.finish(nil)
        }) {
            VoiceNoteRecorderSheet { url, filename in
                let assetPath = attachFile(from: url, originalFilename: filename, cleanupAfter: true)
                let pending = pendingAttachmentAction
                pendingAttachmentAction = nil
                pending?.finish(assetPath.map { [$0] })
            }
        }
        #if !targetEnvironment(macCatalyst)
        .fullScreenCover(isPresented: $showingCamera, onDismiss: {
            let pending = pendingAttachmentAction
            pendingAttachmentAction = nil
            pending?.finish(nil)
        }) {
            CameraPhotoPicker { image in
                let assetPath = attachImage(image)
                let pending = pendingAttachmentAction
                pendingAttachmentAction = nil
                pending?.finish(assetPath.map { [$0] })
            }
            .ignoresSafeArea()
        }
        #endif
        #if !targetEnvironment(macCatalyst)
        .fullScreenCover(
            item: $activeLightbox,
            onDismiss: {
                let action = pendingLightboxDismissAction
                pendingLightboxDismissAction = nil
                action?()
            }
        ) { content in
            LightboxContentView(
                content: content,
                onDismissWithAction: { action in
                    pendingLightboxDismissAction = action
                    activeLightbox = nil
                }
            )
        }
        #endif
        .sheet(item: $quickLookItem) { item in
            QuickLookPreview(url: item.url)
                .ignoresSafeArea()
        }
        .onReceive(NotificationCenter.default.publisher(for: .spitiFlushBeforeRestart)) { _ in
            flushAndCommitDraftIfNeeded()
        }
        .onAppear {
            onRegisterFlush?(flushRegistrationToken) { flushAndCommitDraftIfNeeded() }
            if isActivePane {
                activeEditorTarget?.registerAttachmentHandler(token: flushRegistrationToken) { await performAttachmentFlow($0) }
            }
            if let activePath {
                if isActivePane { scheduleBeginViewing(path: activePath); sync.showNote(activePath, editing: isEditorFocused) }
                if autoFocus, let consumeAutoFocus {
                    let pathToConsume = activePath
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { consumeAutoFocus(pathToConsume) }
                }
            }
        }
        .onChange(of: windowSceneID) { _, _ in
            if isActivePane {
                activeEditorTarget?.registerAttachmentHandler(token: flushRegistrationToken) { await performAttachmentFlow($0) }
            }
        }
        .onChange(of: isActivePane) { _, active in
            if active {
                activeEditorTarget?.registerAttachmentHandler(token: flushRegistrationToken) { await performAttachmentFlow($0) }
                if let activePath { scheduleBeginViewing(path: activePath); sync.showNote(activePath, editing: isEditorFocused) }
            } else {
                activeEditorTarget?.unregisterAttachmentHandler(token: flushRegistrationToken)
                cancelPendingBeginViewing(); store.endViewing(token: viewVisibilityToken); flushAndCommitDraftIfNeeded()
                if let activePath {
                    markExplicitSave(for: activePath, force: false)
                    if shouldKeepPresenceOpen?(activePath) != true { sync.hideNote(activePath) }
                }
            }
        }
        .onChange(of: activePath) { oldPath, newPath in
            if isActivePane {
                activeEditorTarget?.registerAttachmentHandler(token: flushRegistrationToken) { await performAttachmentFlow($0) }
            }
            let isInPlaceMove = movedDocumentFrom != nil && movedDocumentFrom == oldPath
            if oldPath != nil && newPath != nil && oldPath != newPath && !autoFocus && !isInPlaceMove {
                isEditing = false
            }
            if let newPath, isActivePane {
                scheduleBeginViewing(path: newPath)
            } else {
                cancelPendingBeginViewing()
                store.endViewing(token: viewVisibilityToken)
            }
        }
        .onChange(of: autoFocus) { _, shouldFocus in
            if shouldFocus {
                isEditing = true
                focusEditorTrigger += 1
            }
        }
        .onDisappear {
            pendingAttachmentAction?.finish(nil); pendingAttachmentAction = nil
            activeEditorTarget?.unregisterAttachmentHandler(token: flushRegistrationToken)
            onUnregisterFlush?(flushRegistrationToken)
            cancelPendingBeginViewing()
            store.endViewing(token: viewVisibilityToken)
            isEditing = false
            let wasDraftBeforeDisappear = isDraft
            flushAndCommitDraftIfNeeded(notifyRoute: false)
            if let activePath {
                let isCompactDraftHandoff = !wasDraftBeforeDisappear && initialPath == nil && onDraftCommitted != nil
                finalizeLeavingDocument(path: activePath, isCompactDraftHandoff: isCompactDraftHandoff)
            }
        }
        .onChange(of: saveFailed) { oldValue, newValue in
            if newValue && !oldValue { saveErrorTrigger += 1 }
            else if !newValue && oldValue { saveRecoveredTrigger += 1 }
        }
        .onChange(of: SavedDocumentPresence(activePath: activePath, hasSavedDocument: hasSavedDocument)) { previous, current in
            switch SavedDocumentPresence.transition(from: previous, to: current) {
            case .created(let path):
                if pendingSubNote != nil {
                    sync.showNote(path, editing: isEditorFocused)
                }
            case .deleted(let path):
                sync.hideNote(path)
                onNavigateBack()
            case .none:
                break
            }
        }
        .sensoryFeedback(.error, trigger: saveErrorTrigger)
        .sensoryFeedback(.success, trigger: saveRecoveredTrigger)
    }

    private func performAttachmentFlow(_ action: EditorAttachmentAction) async -> [String]? {
        _ = ensureNotePathForAttachment()
        switch action {
        case .photoLibrary:
            guard let data = await PhotoPickerPresenter.shared.pickImageData(preferredSceneID: windowSceneID),
                  let image = UIImage(data: data),
                  let assetPath = attachImage(image) else { return nil }
            return [assetPath]
        case .takePhoto:
            if canCapturePhotoWithCamera {
                let singleShot = SingleShotAction<[String]>()
                pendingAttachmentAction?.finish(nil); pendingAttachmentAction = singleShot
                showingCamera = true
                return await singleShot.wait()
            }
            guard let data = await PhotoPickerPresenter.shared.pickImageData(preferredSceneID: windowSceneID),
                  let image = UIImage(data: data), let assetPath = attachImage(image) else { return nil }
            return [assetPath]
        case .recordVoiceNote:
            let singleShot = SingleShotAction<[String]>()
            pendingAttachmentAction?.finish(nil); pendingAttachmentAction = singleShot
            showingVoiceRecorder = true
            return await singleShot.wait()
        case .chooseFile:
            guard let urls = await DocumentPickerPresenter.shared.pickFiles(contentTypes: [.item], allowsMultipleSelection: true, preferredSceneID: windowSceneID) else { return nil }
            var rejectedAny = false; var attached: [String] = []
            for url in urls {
                if WorkspaceMedia.isRejectedAttachmentFileURL(url) { rejectedAny = true; continue }
                let accessed = url.startAccessingSecurityScopedResource()
                defer { if accessed { url.stopAccessingSecurityScopedResource() } }
                if let assetPath = attachFile(from: url, originalFilename: url.lastPathComponent, cleanupAfter: false) { attached.append(assetPath) }
            }
            if rejectedAny { noteActionIssue = "Markdown files and folders cannot be attached to a note." }
            return attached.isEmpty ? nil : attached
        }
    }

    private func segmentedEditor(
        body editorBody: String,
        document: NoteDocument,
        hasSavedDocument: Bool,
        hasSyntheticBody: Bool,
        showsDocumentTitle: Bool = true
    ) -> some View {
        let isArchivedNote = activePath.map { store.isArchived(path: $0) } ?? false
        let supportsProperties = activePath != nil || draft != nil
        let showsInlineProperties = supportsProperties && document.isContact
        return SegmentedNoteEditor(
            store: store,
            sync: sync,
            path: activePath,
            movedFromPath: movedDocumentFrom,
            bodyText: editorBody,
            bodySourceOffsetUTF16: document.bodyOffset,
            allowsEditing: true,
            autoFocus: autoFocus,
            focusTitleTrigger: focusTitleTrigger,
            focusEditorTrigger: focusEditorTrigger,
            liveMarkers: effectivePath == sync.openPath && !isDraft ? sync.liveMarkers : [],
            liveHighlights: effectivePath == sync.openPath && !isDraft ? sync.liveHighlights : [],
            pendingInsertToken: pendingInsertToken,
            pendingInsertText: pendingInsertText,
            flushHandle: editorFlushHandle,
            showsProperties: showsInlineProperties,
            canShowProperties: supportsProperties && document.isContact,
            propertiesSource: document.propertiesSource,
            workspacePropertyKeys: showsInlineProperties ? store.linkMetadataAllPropertyKeys : [],
            autoHiddenPropertyKeys: store.autoHidePropertyKeys,
            appearance: store.resolvedAppearance(forNotePath: activePath ?? effectivePath).effective,
            roster: store.roster,
            isContact: document.isContact,
            pageIcon: document.icon,
            pageIconImage: store.noteIconImage(forPath: effectivePath, frontmatterIcon: document.icon),
            showsDocumentTitle: showsDocumentTitle,
            isArchived: isArchivedNote,
            isDraft: isDraft,
            onTapIcon: {
                showsIconEditor = true
            },
            onShowProperties: {
                withAnimation {
                    setPropertiesPresented(true)
                }
            },
            onHideProperties: {},
            onPropertyChange: { _ = try handlePropertyChange($0) },
            imageProvider: { store.image(for: $0, relativeTo: effectivePath) },
            onEdit: { original, body, snapshot in
                let baseSource: String
                if hasSavedDocument || (activePath != nil && store.exists(effectivePath)) {
                    guard store.exists(effectivePath), let snapshot,
                          let source = store.editorSource(for: effectivePath, snapshot: snapshot, displaying: original) else {
                        noteActionIssue = "This note changed during editing. Please try that edit again."
                        return false
                    }
                    baseSource = source
                } else {
                    baseSource = currentSource
                }
                let base = NoteDocument(baseSource)
                guard base.body.utf16.elementsEqual(original.utf16) ||
                    (!hasSavedDocument && hasSyntheticBody && editorBody.utf16.elementsEqual(original.utf16)) else {
                    noteActionIssue = "This note changed during editing. Please try that edit again."
                    return false
                }
                handleBodyEdit(body, base: base, snapshot: snapshot)
                return true
            },
            onOpenLinkedTarget: { handleOpenLinkedTarget($0, disposition: $1) },
            onOpenWorkspacePage: { targetPath in
                onNavigate(.file(path: targetPath, autoFocus: false))
            },
            onOpenCreatedPage: { target in
                guard let resolved = store.pathCatalog.resolveNoteLink(target, from: effectivePath) else { return }
                onNavigate(.file(path: resolved, autoFocus: true))
            },
            onOpenPendingSubNote: handleCreateOrOpenSubNote,
            onOpenSubNote: { draft in
                onNavigate(.file(
                    path: store.proposedSubNotePath(for: draft),
                    autoFocus: true,
                    pendingSubNote: draft
                ))
            },
            onOpenTag: onOpenTagSearch,
            onArchiveLink: { targetPath in
                performNoteAction {
                    try store.setArchived(true, path: targetPath)
                }
            },
            folderSort: store.folderSort(forNotePath: effectivePath),
            collapseWindow: store.folderCollapseWindow(forNotePath: effectivePath),
            onChangeFolderSort: { newSort in
                performNoteAction {
                    let noteTitle = store.linkMetadataEntry(forPath: effectivePath)?.title
                        ?? WorkspacePath.displayName(for: effectivePath)
                    let target = LayeredSettingsResolver.target(
                        forNotePath: effectivePath,
                        title: noteTitle,
                        in: store.pathCatalog
                    )
                    let canEditShared = sync.isLinked ? sync.canRenameGroup : (store.folder != nil)
                    if canEditShared {
                        try sync.setSharedPathFolderSort(newSort, for: target)
                    } else {
                        try store.setPersonalPathFolderSort(newSort, forScopePath: target.scopePath)
                    }
                }
            },
            onChangeCollapseWindow: { newWindow in
                performNoteAction {
                    let noteTitle = store.linkMetadataEntry(forPath: effectivePath)?.title
                        ?? WorkspacePath.displayName(for: effectivePath)
                    let target = LayeredSettingsResolver.target(
                        forNotePath: effectivePath,
                        title: noteTitle,
                        in: store.pathCatalog
                    )
                    let canEditShared = sync.isLinked ? sync.canRenameGroup : (store.folder != nil)
                    if canEditShared {
                        try sync.setSharedPathFolderCollapseWindow(newWindow, for: target)
                    } else {
                        try store.setPersonalPathFolderCollapseWindow(newWindow, forScopePath: target.scopePath)
                    }
                }
            },
            onOpenLightbox: { content in
                #if targetEnvironment(macCatalyst)
                MacLightboxPresenter.shared.present(content)
                MacSceneActivator.activateOrOpen(sceneID: "lightbox", openWindow: openWindow)
                #else
                activeLightbox = content
                #endif
            },
            onTapAttachmentFile: { url in
                quickLookItem = QuickLookPreviewItem(url: url)
            },
            onAttach: { action in
                Task { @MainActor in
                    _ = await performAttachmentFlow(action)
                }
            },
            canTakePhoto: canCapturePhotoWithCamera,
            ensureNotePathForAttachment: {
                ensureNotePathForAttachment()
            },
            onAttachmentRejected: {
                noteActionIssue = "Markdown files and folders cannot be attached to a note."
            },
            onDismissKeyboard: {
                if isEditing {
                    isEditing = false
                }
            },
            onFocusChange: { focused in
                isEditorFocused = focused
                if focused {
                    onRequestFocusPane?()
                }
                if !focused && isDraft {
                    flushAndCommitDraftIfNeeded()
                }
                if let activePath, isActivePane {
                    sync.showNote(activePath, editing: focused)
                }
            },
            onSelectionChange: { selection in
                if let activePath {
                    sync.updateLocalSelection(selection, for: activePath)
                }
            }
        )
    }

    private func pageSettings(for path: String, title: String) -> some View {
        let target = LayeredSettingsResolver.target(forNotePath: path, title: title, in: store.pathCatalog)
        let shellTarget = PathActionPolicy.target(for: path, in: store)
        let capabilities = PathActionPolicy.capabilities(for: shellTarget, in: store)
        return PathSettingsSheet(
            store: store,
            sync: sync,
            target: target,
            notePath: path,
            noteTitle: title,
            capabilities: capabilities,
            contributedSections: PathSettingsSectionItem.noteSections(store: store, sync: sync, target: target),
            onRestoredVersion: {
                showsPageSettings = false
            },
            onOpenPath: { ancestor in
                showsPageSettings = false
                onNavigate(.file(path: ancestor, autoFocus: false))
            }
        )
    }

    private func saveMetadata(_ source: String, at path: String) throws {
        store.edit(path, text: source)
        if store.didFailSave(path) { throw WorkspaceError.Save }
        hasEditedSinceLastExplicitSave = true
    }

    private func performNoteAction(_ action: () throws -> Void) {
        do { try action() }
        catch { noteActionIssue = error.localizedDescription }
    }

    private func ensureNotePathForAttachment() -> String {
        if let pendingSubNote, activePath == nil {
            let target = store.proposedSubNotePath(for: pendingSubNote)
            activePath = target
            isEditing = true
            store.promotePendingSubNote(
                parentPath: pendingSubNote.parentPath,
                block: pendingSubNote.block,
                targetPath: target,
                initialText: pendingSubNote.initialBody
            )
            editorFlushHandle.promoteDraftPath?(target)
            hasEditedSinceLastExplicitSave = true
            return target
        }
        if activePath == nil && pendingSubNote == nil {
            if let currentDraft = activeDraft ?? draft,
               let created = try? store.createDraft(currentDraft, initialMarkdown: currentSource) {
                uncreatedBody = nil
                activePath = created
                isEditing = true
                editorFlushHandle.promoteDraftPath?(created)
                sync.showNote(created, editing: isEditorFocused)
            } else {
                let created = store.createNote(inDirectory: currentDirectory, title: "Attachment", body: "")
                activePath = created
                editorFlushHandle.promoteDraftPath?(created)
            }
        }
        if let path = activePath, store.isDraft(path: path) {
            publishDraftIfReady(path: path, markdown: store.text(for: path), force: true)
        }
        return effectivePath
    }

    @discardableResult
    private func attachImage(_ image: UIImage) -> String? {
        let targetPath = ensureNotePathForAttachment()
        guard let imported = store.importPhoto(image, forNotePath: targetPath) else { return nil }
        pendingInsertText = imported.markdown
        pendingInsertToken += 1
        return imported.assetPath
    }

    @discardableResult
    private func attachFile(from url: URL, originalFilename: String, cleanupAfter: Bool) -> String? {
        defer {
            if cleanupAfter {
                try? FileManager.default.removeItem(at: url)
            }
        }
        let targetPath = ensureNotePathForAttachment()
        guard let imported = store.importAttachment(
            fromFileURL: url,
            originalFilename: originalFilename,
            forNotePath: targetPath
        ) else { return nil }
        pendingInsertText = imported.markdown
        pendingInsertToken += 1
        return imported.assetPath
    }

    private func handleBodyEdit(_ newBody: String, base: NoteDocument, snapshot: PeerNoteEditSnapshot?) {
        if let pendingSubNote, activePath == nil {
            let content = newBody.trimmingCharacters(in: .whitespacesAndNewlines)
            let prefilledTitle = pendingSubNote.initialBody.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !content.isEmpty, content != prefilledTitle else { uncreatedBody = newBody; return }
            let target = store.proposedSubNotePath(for: pendingSubNote)
            uncreatedBody = nil; activePath = target; isEditing = true
            store.promotePendingSubNote(parentPath: pendingSubNote.parentPath, block: pendingSubNote.block, targetPath: target, initialText: newBody)
            editorFlushHandle.promoteDraftPath?(target); hasEditedSinceLastExplicitSave = true
            return
        }
        let promoted = base.promotingLeadingInlineProperty(
            in: newBody, previousBody: base.body, isContact: base.isContact,
            roster: store.roster, registry: store.propertyRegistry
        )
        let updated = promoted?.source ?? base.replacingBody(with: newBody)
        if let activePath {
            sync.recordLocalBodyEdit(from: base.body, to: NoteDocument(updated).body, for: activePath)
            if let snapshot { store.applyEditorEdit(activePath, from: snapshot, markdown: updated) } else { store.edit(activePath, text: updated) }
            hasEditedSinceLastExplicitSave = true
            if store.isDraft(path: activePath) { publishDraftIfReady(path: activePath, markdown: updated, force: false) }
            return
        }
        guard let currentDraft = activeDraft ?? draft else { return }
        guard NewNoteDraft.shouldCommit(initialMarkdown: currentDraft.initialMarkdown, currentMarkdown: updated) else {
            uncreatedBody = NoteDocument(updated).body; return
        }
        guard let created = try? store.createDraft(currentDraft, initialMarkdown: updated) else { return }
        uncreatedBody = nil; activePath = created; isEditing = true
        editorFlushHandle.promoteDraftPath?(created)
        sync.showNote(created, editing: isEditorFocused)
        hasEditedSinceLastExplicitSave = true
        publishDraftIfReady(path: created, markdown: updated, force: false)
    }

    private func publishDraftIfReady(path: String, markdown: String, force: Bool, notifyRoute: Bool = true) {
        guard store.isDraft(path: path), pendingSubNote == nil else { return }
        let initialMarkdown = (activeDraft ?? draft)?.initialMarkdown ?? ""
        let ready = force
            ? NewNoteDraft.shouldCommit(initialMarkdown: initialMarkdown, currentMarkdown: markdown)
            : NewNoteDraft.shouldAutoCommitWhileEditing(initialMarkdown: initialMarkdown, currentMarkdown: markdown)
        guard ready, let published = try? store.publishDraft(at: path, preferredSlug: preferredDraftSlug(for: path, markdown: markdown)) else { return }
        if published != path {
            movedDocumentFrom = path; activePath = published
            editorFlushHandle.promoteDraftPath?(published)
            sync.showNote(published, editing: isEditorFocused)
        }
        if notifyRoute { onDraftCommitted?(published) }
        activeDraft = nil
    }

    private func handleCreateOrOpenSubNote(_ block: MarkdownBlock) {
        flushAndCommitDraftIfNeeded()
        guard let activePath else {
            activeEditorTarget?.resolveCreatePage(nil)
            return
        }
        let draft = PendingSubNote(parentPath: activePath, block: block)
        guard !draft.title.isEmpty else {
            activeEditorTarget?.resolveCreatePage(nil)
            return
        }
        let proposed = store.proposedSubNotePath(for: draft)
        activeEditorTarget?.resolveCreatePage(proposed)
        onNavigate(.file(path: proposed, autoFocus: true, pendingSubNote: draft))
    }

    private func handleOpenLinkedTarget(_ target: String, disposition: OpenDisposition? = nil) {
        #if targetEnvironment(macCatalyst)
        let webHandler = openWebLink
        #else
        let webHandler: ((URL, OpenDisposition) -> Void)? = nil
        #endif
        WorkspaceNavigator.openWorkspaceLink(
            target,
            from: effectivePath,
            store: store,
            surface: .note,
            placement: disposition.map { PanePlacement(disposition: $0) },
            pluginNavigation: pluginNavigation,
            openURL: openURL,
            openWebLink: webHandler,
            onOpenNote: { resolved, resolvedPlacement in
                activeEditorTarget?.resolveCreatePage(resolved)
                #if targetEnvironment(macCatalyst)
                if resolvedPlacement.disposition != .currentPane, let openResolvedNote {
                    openResolvedNote(WorkspaceResolvedNoteTarget(path: resolved), resolvedPlacement)
                    return
                }
                #endif
                let exists = store.exists(resolved)
                let isSynthesizedDirectory = !exists && !store.directoryCards(
                    forDocumentPath: resolved,
                    includeHidden: store.showHiddenPaths
                ).isEmpty
                onNavigate(.file(path: resolved, autoFocus: !exists && !isSynthesizedDirectory))
            },
            onOpenAttachment: { localURL in
                quickLookItem = QuickLookPreviewItem(url: localURL)
            },
            onMissingAttachment: {
                noteActionIssue = "This attachment is still downloading."
            }
        )
    }

    private var saveFailureBanner: some View {
        let showDetailLine = !(typeSize.isAccessibilitySize && isEditorFocused)
        let message = VStack(alignment: .leading, spacing: 4) {
            Label("Couldn’t save changes", systemImage: "exclamationmark.triangle.fill")
                .font(typeSize.isAccessibilitySize ? .footnote.weight(.semibold) : .subheadline.weight(.semibold))
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
            if showDetailLine {
                Text("Your text is still here. Retry to save it to this device.")
                    .font(.footnote)
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        let retryButton = Button("Retry") {
            guard let activePath else { return }
            editorFlushHandle.flush?()
            store.retrySave(activePath)
        }
        .buttonStyle(.borderedProminent)
        .tint(HighContrastTint.accent)

        return Group {
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 10) {
                    message
                    retryButton
                }
            } else {
                HStack(alignment: .center, spacing: 12) {
                    message
                    Spacer(minLength: 8)
                    retryButton
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(Color(.systemBackground))
        .overlay(alignment: .bottom) { Divider() }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("save-failure-banner")
    }
}

private struct DocumentToolbarCollaborator: Equatable, Identifiable {
    let endpoint: String
    let name: String
    let colorKey: String
    let label: String
    let isExternal: Bool
    let avatarByteCount: Int

    var id: String { endpoint }
}

private struct DocumentPluginOverflowActionDescriptor: Identifiable, Equatable {
    let id: String
    let title: String
    let systemImage: String
    let isSelected: Bool
}

private struct DocumentToolbarState: Equatable {
    let isActivePane: Bool
    let showsBackHierarchyButton: Bool
    let showsTreeSheetButton: Bool
    let showsBackButton: Bool
    let hierarchy: WorkspaceNavigationHierarchy?
    let pagePinnedCommands: [ResolvedPinnedCommand]
    let collaborators: [DocumentToolbarCollaborator]
    let colorScheme: ColorScheme
    let showsDoneButton: Bool
    let overflowTarget: PathShellTarget?
    let overflowCapabilities: PathCapabilities
    let isPinned: Bool
    let isDirectlyArchived: Bool
    let archivedAncestorPath: String?
    let usesInspectorSidebar: Bool
    let showsContactEdit: Bool
    let pluginOverflowActions: [DocumentPluginOverflowActionDescriptor]

    static let inactive = DocumentToolbarState(
        isActivePane: false,
        showsBackHierarchyButton: false,
        showsTreeSheetButton: false,
        showsBackButton: false,
        hierarchy: nil,
        pagePinnedCommands: [],
        collaborators: [],
        colorScheme: .light,
        showsDoneButton: false,
        overflowTarget: nil,
        overflowCapabilities: .none,
        isPinned: false,
        isDirectlyArchived: false,
        archivedAncestorPath: nil,
        usesInspectorSidebar: false,
        showsContactEdit: false,
        pluginOverflowActions: []
    )
}

/// Stable reference box updated in-place by `WorkspaceDocumentScreen` so plain body saves
/// do not pass fresh closures into `DocumentToolbarModifier` and trigger Mac Catalyst
/// `ToolbarBridge.preferencesDidChange` / `UIBarButtonItem.setMenu:` rebuilds.
@MainActor
private final class DocumentToolbarActionsBox {
    var onBack: () -> Void = {}
    var onSelectHierarchy: (WorkspaceHierarchyTarget) -> Void = { _ in }
    var onOpenTreeSheet: (() -> Void)?
    var onRunPinnedCommand: ((ResolvedPinnedCommand) -> Void)?
    var labelForPinnedCommand: (ResolvedPinnedCommand) -> String = { $0.pin.label ?? $0.pin.id }
    var iconForPinnedCommand: (ResolvedPinnedCommand) -> String = { $0.pin.icon ?? "pin.fill" }
    var avatarForCollaborator: (String, String) -> UIImage? = { _, _ in nil }
    var onDone: () -> Void = {}
    var onToggleProperties: () -> Void = {}
    var onTogglePinned: (String, Bool) -> Void = { _, _ in }
    var onSetArchived: (String, Bool) -> Void = { _, _ in }
    var onOpenArchivedParent: (String) -> Void = { _ in }
    var onOpenSettings: () -> Void = {}
    var onRequestDelete: (String) -> Void = { _ in }
    var onStartContactEdit: () -> Void = {}
    var pluginOverflowPerformByID: [String: @MainActor () -> Void] = [:]
}

private struct DocumentToolbarModifier: ViewModifier {
    let state: DocumentToolbarState
    let actions: DocumentToolbarActionsBox

    func body(content: Content) -> some View {
        content.toolbar {
            if state.isActivePane {
                if state.showsBackHierarchyButton {
                    ToolbarItem(placement: .topBarLeading) {
                        BackHierarchyButton(
                            hierarchy: state.hierarchy.flatMap { $0.isEmpty ? nil : $0 },
                            onBack: { actions.onBack() },
                            onSelectHierarchy: { actions.onSelectHierarchy($0) }
                        )
                    }
                } else if state.showsTreeSheetButton {
                    ToolbarItem(placement: .topBarLeading) {
                        WorkspaceSidebarDrawerButton(action: { actions.onOpenTreeSheet?() })
                    }
                }
                if !state.pagePinnedCommands.isEmpty {
                    ToolbarItem(placement: .topBarTrailing) {
                        PinnedCommandsToolbarControl(
                            pins: state.pagePinnedCommands,
                            labelForPin: actions.labelForPinnedCommand,
                            iconForPin: actions.iconForPinnedCommand,
                            compactStyle: false,
                            onRun: { actions.onRunPinnedCommand?($0) }
                        )
                    }
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if !state.collaborators.isEmpty {
                        peopleMenu
                    }
                    if state.showsDoneButton {
                        Button("Done") {
                            actions.onDone()
                        }
                        .buttonStyle(.glassProminent)
                        .tint(Color.spitiAccent)
                        .accessibilityIdentifier("note-edit-toggle")
                    }
                    if let target = state.overflowTarget {
                        let pluginMenuActions = state.pluginOverflowActions.map { descriptor in
                            PluginPathOverflowAction(
                                id: descriptor.id,
                                title: descriptor.title,
                                systemImage: descriptor.systemImage,
                                isSelected: descriptor.isSelected
                            ) {
                                actions.pluginOverflowPerformByID[descriptor.id]?()
                            }
                        }
                        PathOverflowMenu(
                            target: target,
                            capabilities: state.overflowCapabilities,
                            isPinned: state.isPinned,
                            isDirectlyArchived: state.isDirectlyArchived,
                            archivedAncestorPath: state.archivedAncestorPath,
                            usesInspectorSidebar: state.usesInspectorSidebar,
                            hasViewContributions: state.showsContactEdit,
                            pluginActions: pluginMenuActions,
                            onToggleProperties: { actions.onToggleProperties() },
                            onTogglePinned: { path, pinned in actions.onTogglePinned(path, pinned) },
                            onSetArchived: { path, archived in actions.onSetArchived(path, archived) },
                            onOpenArchivedParent: { ancestor in actions.onOpenArchivedParent(ancestor) },
                            onOpenSettings: { actions.onOpenSettings() },
                            onRequestDelete: { path in actions.onRequestDelete(path) }
                        ) {
                            if state.showsContactEdit {
                                Button {
                                    actions.onStartContactEdit()
                                } label: {
                                    Label("Edit", systemImage: "pencil")
                                }
                                .accessibilityIdentifier("note-edit-toggle")
                            }
                        }
                    }
                }
            }
        }
    }

    private var peopleMenu: some View {
        let participants = state.collaborators.prefix(2).map { peer in
            (
                name: peer.name,
                colorKey: peer.colorKey,
                avatar: peer.isExternal ? nil : actions.avatarForCollaborator(peer.endpoint, peer.name)
            )
        }
        return Menu {
            ForEach(state.collaborators) { peer in
                Label {
                    Text(peer.label)
                } icon: {
                    if peer.isExternal {
                        Image(systemName: "sparkles")
                    } else {
                        Image(uiImage: CollaboratorColor.swatchImage(
                            for: peer.name,
                            avatar: actions.avatarForCollaborator(peer.endpoint, peer.name)
                        ))
                    }
                }
            }
        } label: {
            Image(uiImage: CollaboratorColor.avatarStripImage(
                participants: participants,
                overflow: max(0, state.collaborators.count - participants.count),
                colorScheme: state.colorScheme
            ))
        }
        .accessibilityLabel("People in this note")
    }
}

#if !targetEnvironment(macCatalyst)
private struct WorkspaceInteractiveBack: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> Controller { Controller() }

    func updateUIViewController(_ controller: Controller, context: Context) {}

    final class Controller: UIViewController, UIGestureRecognizerDelegate {
        private weak var edgeSwipe: UIGestureRecognizer?
        private weak var originalDelegate: (any UIGestureRecognizerDelegate)?

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            guard let gesture = navigationController?.interactivePopGestureRecognizer,
                  gesture.delegate !== self else { return }
            // UIKit disables swipe-to-pop when SwiftUI hides the system Back button.
            // The workspace supplies its own Back button with a page hierarchy menu.
            edgeSwipe = gesture
            originalDelegate = gesture.delegate
            gesture.delegate = self
        }

        override func viewDidDisappear(_ animated: Bool) {
            super.viewDidDisappear(animated)
            if edgeSwipe?.delegate === self {
                edgeSwipe?.delegate = originalDelegate
            }
            edgeSwipe = nil
            originalDelegate = nil
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let navigationController, let topViewController = navigationController.topViewController,
                  navigationController.viewControllers.count > 1,
                  navigationController.transitionCoordinator == nil else { return false }
            return view.isDescendant(of: topViewController.view)
        }
    }
}
#endif

private struct BackHierarchyButton: View {
    let hierarchy: WorkspaceNavigationHierarchy?
    let onBack: () -> Void
    let onSelectHierarchy: (WorkspaceHierarchyTarget) -> Void

    @State private var showingHierarchy = false
    @State private var didTriggerLongPress = false

    var body: some View {
        Button {
            if showingHierarchy || didTriggerLongPress {
                didTriggerLongPress = false
                return
            }
            onBack()
        } label: {
            Image(systemName: "chevron.backward")
                .font(.body.weight(.semibold))
        }
        .simultaneousGesture(
            LongPressGesture(minimumDuration: 0.4)
                .onEnded { _ in
                    guard hierarchy != nil else { return }
                    didTriggerLongPress = true
                    showingHierarchy = true
                }
        )
        .sensoryFeedback(.selection, trigger: showingHierarchy) { _, isPresented in
            isPresented
        }
        .onChange(of: showingHierarchy) { _, isPresented in
            if !isPresented {
                didTriggerLongPress = false
            }
        }
        .accessibilityLabel("Back")
        .accessibilityHint(hierarchy == nil ? "" : "Long press to view page hierarchy")
        .accessibilityIdentifier("nav-back-button")
        .accessibilityActions {
            if hierarchy != nil {
                Button("Show page hierarchy") {
                    showingHierarchy = true
                }
            }
        }
        .popover(isPresented: $showingHierarchy, arrowEdge: .top) {
            if let hierarchy {
                HierarchyTreePopover(hierarchy: hierarchy) { target in
                    showingHierarchy = false
                    if let target {
                        onSelectHierarchy(target)
                    }
                }
                .presentationCompactAdaptation(.popover)
            }
        }
    }
}

private struct HierarchyTreePopover: View {
    let hierarchy: WorkspaceNavigationHierarchy
    let onFinish: (WorkspaceHierarchyTarget?) -> Void

    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .subheadline) private var iconWidth: CGFloat = 20

    private struct TreeRow: Identifiable {
        let id: String
        let item: WorkspaceHierarchyItem
        let depth: Int
    }

    private var rows: [TreeRow] {
        var result: [TreeRow] = []
        for (index, parent) in hierarchy.parents.enumerated() {
            result.append(TreeRow(id: "parent-\(index)-\(parent.title)", item: parent, depth: index))
        }
        let siblingDepth = hierarchy.parents.count
        for (index, sibling) in hierarchy.siblings.enumerated() {
            result.append(TreeRow(id: "sibling-\(index)-\(sibling.title)", item: sibling, depth: siblingDepth))
        }
        return result
    }

    var body: some View {
        let indentStep: CGFloat = typeSize.isAccessibilitySize ? 14 : 18
        let maxHeight: CGFloat = typeSize.isAccessibilitySize ? 420 : 340

        ScrollView {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(rows) { row in
                    let indent = CGFloat(min(row.depth, 5)) * indentStep
                    Button {
                        onFinish(row.item.isCurrent ? nil : row.item.target)
                    } label: {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            rowIcon(for: row.item)
                            Text(row.item.title)
                                .font(.body.weight(row.item.isCurrent ? .semibold : .regular))
                                .foregroundStyle(Color(.label))
                                .multilineTextAlignment(.leading)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 8)
                            if row.item.isCurrent {
                                Image(systemName: "checkmark")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                    .accessibilityHidden(true)
                            }
                        }
                        .padding(.leading, 12 + indent)
                        .padding(.trailing, 12)
                        .padding(.vertical, 8)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(row.item.isCurrent ? Color(.secondarySystemFill) : Color.clear)
                        )
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(row.item.title)
                    .accessibilityValue(row.item.isCurrent ? "Current page, level \(row.depth + 1)" : "Level \(row.depth + 1)")
                    .accessibilityAddTraits(row.item.isCurrent ? .isSelected : [])
                }
            }
            .padding(8)
        }
        .frame(
            minWidth: typeSize.isAccessibilitySize ? 280 : 250,
            idealWidth: typeSize.isAccessibilitySize ? 320 : 280,
            maxWidth: 360
        )
        .frame(maxHeight: maxHeight)
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    private func rowIcon(for item: WorkspaceHierarchyItem) -> some View {
        if let icon = item.icon {
            Text(icon)
                .font(.body)
                .accessibilityHidden(true)
        } else {
            Image(systemName: item.systemImage)
                .font(.subheadline)
                .foregroundStyle(item.isCurrent ? Color(.label) : .secondary)
                .frame(minWidth: iconWidth, alignment: .center)
                .accessibilityHidden(true)
        }
    }
}
