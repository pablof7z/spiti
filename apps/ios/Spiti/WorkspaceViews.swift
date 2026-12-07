import NotesPeer
import PhotosUI
import SwiftUI

enum WorkspaceDestination: Hashable {
    case file(path: String, autoFocus: Bool)
    case newDraft(directory: String)
}

enum WorkspaceTab: Hashable {
    case home
    case notes
    case contacts
}

struct WorkspaceRootView: View {
    @ObservedObject var store: WorkspaceStore
    @ObservedObject var sync: WorkspaceSyncCoordinator
    let changeFolder: (URL?) throws -> Void
    let unlink: () async throws -> Void

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    @State private var selectedTab: WorkspaceTab = .home
    @State private var notesNavPath: [WorkspaceDestination] = []
    @State private var contactsNavPath: [WorkspaceDestination] = []
    @State private var sidebarSelection: WorkspaceSidebarSelection? = .home
    @State private var sidebarHistory: [WorkspaceSidebarSelection] = [.home]
    @State private var sidebarHistoryIndex = 0
    @State private var isNavigatingSidebarHistory = false
    @State private var pendingAutoFocusPath: String?
    @State private var showingSettings = false
    @State private var searchSheet: SearchSheetRequest?

    private struct SearchSheetRequest: Identifiable {
        let id = UUID()
        let initialTag: String?
    }

    private var usesSidebarNavigation: Bool {
        #if targetEnvironment(macCatalyst)
        true
        #else
        horizontalSizeClass == .regular
        #endif
    }

    private var canGoBack: Bool {
        usesSidebarNavigation && sidebarHistoryIndex > 0
    }

    private var canGoForward: Bool {
        usesSidebarNavigation && sidebarHistoryIndex < sidebarHistory.count - 1
    }

    private var activeNewNoteDirectory: String {
        if usesSidebarNavigation {
            switch sidebarSelection ?? .home {
            case .note(let path):
                return WorkspacePath.companionDirectory(for: path)
            case .newDraft(let directory):
                return directory
            case .home, .notesRoot, .contacts:
                return ""
            }
        }
        if selectedTab == .notes, let last = notesNavPath.last {
            switch last {
            case .file(let path, _):
                return WorkspacePath.companionDirectory(for: path)
            case .newDraft(let directory):
                return directory
            }
        }
        return ""
    }

    var body: some View {
        Group {
            if usesSidebarNavigation {
                WorkspaceSplitView(
                    store: store,
                    sync: sync,
                    selection: $sidebarSelection,
                    contactsNavPath: $contactsNavPath,
                    pendingAutoFocusPath: $pendingAutoFocusPath,
                    onShowSettings: { showingSettings = true },
                    onShowSearch: { tag in searchSheet = SearchSheetRequest(initialTag: tag) },
                    onOpenEntry: openEntry,
                    onCreateNote: createNewNote(inDirectory:),
                    onSelectHistoryTarget: navigateSidebar(to:),
                    canGoBack: canGoBack,
                    canGoForward: canGoForward,
                    onGoBack: goBackInSidebar,
                    onGoForward: goForwardInSidebar
                )
            } else {
                compactTabView
            }
        }
        .onChange(of: sidebarSelection) { _, newValue in
            guard let newValue else { return }
            recordSidebarHistoryIfNeeded(newValue)
            syncCompactState(from: newValue)
        }
        .onChange(of: usesSidebarNavigation) { _, isSidebar in
            if isSidebar {
                syncSidebarStateFromCompact()
            }
        }
        .focusedSceneValue(\.workspaceActions, WorkspaceCommandActions(
            showHome: {
                if usesSidebarNavigation {
                    navigateSidebar(to: .home)
                } else {
                    selectedTab = .home
                }
            },
            showNotes: {
                if usesSidebarNavigation {
                    navigateSidebar(to: .notesRoot)
                } else {
                    notesNavPath = []
                    selectedTab = .notes
                }
            },
            showContacts: {
                if usesSidebarNavigation {
                    navigateSidebar(to: .contacts)
                } else {
                    selectedTab = .contacts
                }
            },
            newNote: {
                createNewNote(inDirectory: activeNewNoteDirectory)
            },
            showSearch: {
                searchSheet = SearchSheetRequest(initialTag: nil)
            },
            showSettings: {
                showingSettings = true
            },
            goBack: canGoBack ? goBackInSidebar : nil,
            goForward: canGoForward ? goForwardInSidebar : nil
        ))
        .sheet(isPresented: $showingSettings) {
            SettingsView(
                store: store,
                sync: sync,
                changeFolder: changeFolder,
                unlink: unlink
            )
        }
        .sheet(item: $searchSheet) { request in
            WorkspaceSearchSheet(store: store, initialTag: request.initialTag, onSelectPath: openEntry)
        }
    }

    private var compactTabView: some View {
        TabView(selection: $selectedTab) {
            HomeTabView(
                store: store,
                sync: sync,
                onShowSettings: { showingSettings = true },
                onShowSearch: { tag in searchSheet = SearchSheetRequest(initialTag: tag) },
                onJumpToNotes: {
                    notesNavPath = []
                    selectedTab = .notes
                },
                onOpenEntry: openEntry
            )
            .tabItem {
                Label("Home", systemImage: "house")
            }
            .tag(WorkspaceTab.home)

            NavigationStack(path: $notesNavPath) {
                WorkspaceDocumentScreen(
                    path: WorkspacePath.rootReadme,
                    isRoot: true,
                    autoFocus: false,
                    store: store,
                    sync: sync,
                    onNavigate: { notesNavPath.append($0) },
                    onNavigateBack: {},
                    onJumpToHierarchy: handleJumpToHierarchy,
                    onOpenTagSearch: { tag in searchSheet = SearchSheetRequest(initialTag: tag) }
                )
                .navigationDestination(for: WorkspaceDestination.self) { destination in
                    WorkspaceDestinationRouter(
                        destination: destination,
                        store: store,
                        sync: sync,
                        onNavigate: { notesNavPath.append($0) },
                        onNavigateBack: {
                            if !notesNavPath.isEmpty { notesNavPath.removeLast() }
                        },
                        onReplaceTop: { replacement in
                            if !notesNavPath.isEmpty {
                                notesNavPath[notesNavPath.count - 1] = replacement
                            } else {
                                notesNavPath.append(replacement)
                            }
                        },
                        onJumpToHierarchy: handleJumpToHierarchy,
                        onOpenTagSearch: { tag in searchSheet = SearchSheetRequest(initialTag: tag) }
                    )
                }
            }
            .tabItem {
                Label("Notes", systemImage: "doc.text")
            }
            .tag(WorkspaceTab.notes)

            ContactsTabView(
                store: store,
                sync: sync,
                navPath: $contactsNavPath,
                onOpenTagSearch: { tag in searchSheet = SearchSheetRequest(initialTag: tag) }
            )
            .tabItem {
                Label("Contacts", systemImage: "person.crop.circle")
            }
            .tag(WorkspaceTab.contacts)
        }
    }

    private func openEntry(_ selectedPath: String) {
        if usesSidebarNavigation {
            pendingAutoFocusPath = nil
            if WorkspacePath.isCRMPath(selectedPath) {
                contactsNavPath = [.file(path: selectedPath, autoFocus: false)]
                navigateSidebar(to: .contacts)
            } else if selectedPath.caseInsensitiveCompare(WorkspacePath.rootReadme) == .orderedSame {
                navigateSidebar(to: .notesRoot)
            } else {
                navigateSidebar(to: .note(path: selectedPath))
            }
            return
        }
        if WorkspacePath.isCRMPath(selectedPath) {
            contactsNavPath = [.file(path: selectedPath, autoFocus: false)]
            selectedTab = .contacts
            return
        }
        let trail = WorkspacePath.navigationTrail(to: selectedPath, existingPaths: Set(store.paths))
        notesNavPath = trail.map { .file(path: $0, autoFocus: false) }
        selectedTab = .notes
    }

    private func handleJumpToHierarchy(_ target: WorkspaceHierarchyTarget) {
        switch target {
        case .note(let path):
            openEntry(path)
        case .contactsRoot:
            contactsNavPath = []
            if usesSidebarNavigation {
                navigateSidebar(to: .contacts)
            } else {
                selectedTab = .contacts
            }
        }
    }

    private func createNewNote(inDirectory directory: String) {
        if usesSidebarNavigation {
            navigateSidebar(to: .newDraft(directory: directory))
        } else {
            selectedTab = .notes
            notesNavPath.append(.newDraft(directory: directory))
        }
    }

    private func navigateSidebar(to target: WorkspaceSidebarSelection) {
        sidebarSelection = target
    }

    private func recordSidebarHistoryIfNeeded(_ target: WorkspaceSidebarSelection) {
        guard !isNavigatingSidebarHistory else { return }
        if case .newDraft = target { return }
        if sidebarHistoryIndex < sidebarHistory.count, sidebarHistory[sidebarHistoryIndex] == target {
            return
        }
        if sidebarHistoryIndex < sidebarHistory.count - 1 {
            sidebarHistory.removeSubrange((sidebarHistoryIndex + 1)...)
        }
        sidebarHistory.append(target)
        sidebarHistoryIndex = sidebarHistory.count - 1
    }

    private func goBackInSidebar() {
        guard sidebarHistoryIndex > 0 else { return }
        isNavigatingSidebarHistory = true
        sidebarHistoryIndex -= 1
        sidebarSelection = sidebarHistory[sidebarHistoryIndex]
        isNavigatingSidebarHistory = false
    }

    private func goForwardInSidebar() {
        guard sidebarHistoryIndex < sidebarHistory.count - 1 else { return }
        isNavigatingSidebarHistory = true
        sidebarHistoryIndex += 1
        sidebarSelection = sidebarHistory[sidebarHistoryIndex]
        isNavigatingSidebarHistory = false
    }

    private func syncCompactState(from selection: WorkspaceSidebarSelection) {
        switch selection {
        case .home:
            selectedTab = .home
        case .notesRoot:
            selectedTab = .notes
            notesNavPath = []
        case .contacts:
            selectedTab = .contacts
        case .note(let path):
            let trail = WorkspacePath.navigationTrail(to: path, existingPaths: Set(store.paths))
            notesNavPath = trail.map { .file(path: $0, autoFocus: false) }
            selectedTab = .notes
        case .newDraft(let directory):
            selectedTab = .notes
            notesNavPath = [.newDraft(directory: directory)]
        }
    }

    private func syncSidebarStateFromCompact() {
        switch selectedTab {
        case .home:
            sidebarSelection = .home
        case .contacts:
            sidebarSelection = .contacts
        case .notes:
            if let last = notesNavPath.last {
                switch last {
                case .file(let path, _):
                    sidebarSelection = path.caseInsensitiveCompare(WorkspacePath.rootReadme) == .orderedSame
                        ? .notesRoot
                        : .note(path: path)
                case .newDraft(let directory):
                    sidebarSelection = .newDraft(directory: directory)
                }
            } else {
                sidebarSelection = .notesRoot
            }
        }
    }
}

struct WorkspaceDestinationRouter: View {
    let destination: WorkspaceDestination
    @ObservedObject var store: WorkspaceStore
    @ObservedObject var sync: WorkspaceSyncCoordinator
    let onNavigate: (WorkspaceDestination) -> Void
    let onNavigateBack: () -> Void
    let onReplaceTop: (WorkspaceDestination) -> Void
    let onJumpToHierarchy: (WorkspaceHierarchyTarget) -> Void
    let onOpenTagSearch: (String) -> Void

    var body: some View {
        switch destination {
        case .file(let path, let autoFocus):
            WorkspaceDocumentScreen(
                path: path,
                isRoot: false,
                autoFocus: autoFocus,
                store: store,
                sync: sync,
                onNavigate: onNavigate,
                onNavigateBack: onNavigateBack,
                onJumpToHierarchy: onJumpToHierarchy,
                onOpenTagSearch: onOpenTagSearch
            )
            .id(destination)
        case .newDraft(let directory):
            WorkspaceDocumentScreen(
                path: nil,
                draftDirectory: directory,
                isRoot: false,
                autoFocus: true,
                store: store,
                sync: sync,
                onNavigate: onNavigate,
                onNavigateBack: onNavigateBack,
                onJumpToHierarchy: onJumpToHierarchy,
                onOpenTagSearch: onOpenTagSearch
            )
            .id(destination)
        }
    }
}

struct WorkspaceDocumentScreen: View {
    let initialPath: String?
    let draftDirectory: String?
    let isRoot: Bool
    let autoFocus: Bool
    let showsBackButton: Bool
    @ObservedObject var store: WorkspaceStore
    @ObservedObject var sync: WorkspaceSyncCoordinator
    let onNavigate: (WorkspaceDestination) -> Void
    let onNavigateBack: () -> Void
    let onJumpToHierarchy: (WorkspaceHierarchyTarget) -> Void
    let onOpenTagSearch: (String) -> Void
    let onDraftCommitted: ((String) -> Void)?

    @State private var activePath: String?
    @State private var draftBody = ""
    @State private var pendingDraftSaveTask: Task<Void, Never>?
    @State private var focusTitleTrigger = 0
    @State private var isEditorFocused = false
    @State private var showsProperties = false
    @State private var confirmsDelete = false
    @State private var noteActionIssue: String?
    @State private var saveErrorTrigger = 0
    @State private var saveRecoveredTrigger = 0

    // Photo capture & insertion state
    @State private var showingPhotoOptions = false
    @State private var showingPhotosPicker = false
    @State private var showingCamera = false
    @State private var selectedPhotoItem: PhotosPickerItem?
    @State private var pendingInsertToken = 0
    @State private var pendingInsertText: String?
    @State private var lightboxItem: PhotoLightboxItem?

    @Environment(\.openURL) private var openURL
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var typeSize

    init(
        path: String?,
        draftDirectory: String? = nil,
        isRoot: Bool,
        autoFocus: Bool,
        showsBackButton: Bool = true,
        store: WorkspaceStore,
        sync: WorkspaceSyncCoordinator,
        onNavigate: @escaping (WorkspaceDestination) -> Void,
        onNavigateBack: @escaping () -> Void,
        onJumpToHierarchy: @escaping (WorkspaceHierarchyTarget) -> Void,
        onOpenTagSearch: @escaping (String) -> Void,
        onDraftCommitted: ((String) -> Void)? = nil
    ) {
        self.initialPath = path
        self.draftDirectory = draftDirectory
        self.isRoot = isRoot
        self.autoFocus = autoFocus
        self.showsBackButton = showsBackButton
        self.store = store
        self.sync = sync
        self.onNavigate = onNavigate
        self.onNavigateBack = onNavigateBack
        self.onJumpToHierarchy = onJumpToHierarchy
        self.onOpenTagSearch = onOpenTagSearch
        self.onDraftCommitted = onDraftCommitted
        _activePath = State(initialValue: path)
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
        let dir = draftDirectory ?? ""
        return dir.isEmpty ? "__draft__.md" : "\(dir)/__draft__.md"
    }

    private var isDraft: Bool {
        activePath == nil
    }

    private var currentSource: String {
        guard let activePath else { return draftBody }
        return store.text(for: activePath)
    }

    private var isContact: Bool {
        guard let activePath else { return false }
        return WorkspacePath.isCRMPath(activePath)
    }

    private var currentDirectory: String {
        if let activePath {
            return WorkspacePath.companionDirectory(for: activePath)
        }
        return draftDirectory ?? ""
    }

    private func navTitle(for summary: NoteSummary) -> String {
        guard let activePath else { return "New Note" }
        if isRoot || isContact {
            if !summary.isUntitled {
                return summary.title.count > 24 ? String(summary.title.prefix(23)) + "…" : summary.title
            }
            return WorkspacePath.displayName(for: activePath)
        }
        let stem = WorkspacePath.fileStem(for: activePath)
        return stem.count > 24 ? String(stem.prefix(23)) + "…" : stem
    }

    private var firstPathSubtitle: String? {
        guard !isRoot, !isContact, let activePath else { return nil }
        return WorkspacePath.firstPathSegment(for: activePath)
    }

    var body: some View {
        let _ = store.revisionTick
        let assetTick = store.assetRevisionTick
        let document = NoteDocument(currentSource)
        let summary = NoteSummary(text: document.body, pending: false, blocked: false, showsApproval: false)
        let titleText = navTitle(for: summary)
        let saveFailed = activePath.map { store.didFailSave($0) } ?? false
        let hasSavedDocument = activePath.map { store.exists($0) } ?? false
        let directoryCards = activePath.map { store.index.directoryCards(forDocumentPath: $0) } ?? []
        let navigationHierarchy = WorkspaceSidebarTree.navigationHierarchy(
            forPath: activePath,
            draftDirectory: draftDirectory,
            in: store.index,
            textForPath: { store.text(for: $0) }
        )

        BlockNoteEditor(
            path: effectivePath,
            body: document.body,
            autoFocus: autoFocus,
            focusTitleTrigger: focusTitleTrigger,
            assetRevisionTick: assetTick,
            pendingInsertToken: pendingInsertToken,
            pendingInsertText: pendingInsertText,
            liveMarkers: isDraft ? [] : sync.liveMarkers,
            liveHighlights: isDraft ? [] : sync.liveHighlights,
            localCollaboratorColor: CollaboratorColor.forName(store.displayName.isEmpty ? "Me" : store.displayName),
            directoryCards: directoryCards,
            linkIcons: store.index.iconsByPath,
            imageProvider: { store.image(for: $0) },
            onEdit: { body in
                if hasSavedDocument && !store.exists(effectivePath) { return }
                handleBodyEdit(body)
            },
            onCreateOrOpenSubNote: handleCreateOrOpenSubNote,
            onOpenLinkedTarget: handleOpenLinkedTarget,
            onOpenTag: onOpenTagSearch,
            onTapImage: { assetPath, alt in
                lightboxItem = PhotoLightboxItem(assetPath: assetPath, alt: alt)
            },
            onInsertPhoto: {
                commitDraftIfReady(force: true)
                if canCapturePhotoWithCamera {
                    showingPhotoOptions = true
                } else {
                    showingPhotosPicker = true
                }
            },
            onOpenDirectoryCard: { targetPath in
                onNavigate(.file(path: targetPath, autoFocus: false))
            },
            onFocusChange: { focused in
                isEditorFocused = focused
                if !focused && isDraft {
                    commitDraftIfReady(force: true)
                }
                if let activePath {
                    sync.showNote(activePath, editing: focused)
                }
            },
            onSelectionChange: { selection in
                if let activePath {
                    sync.updateLocalSelection(selection, for: activePath)
                }
            }
        )
        .safeAreaInset(edge: .top, spacing: 0) {
            VStack(spacing: 0) {
                if saveFailed {
                    saveFailureBanner
                } else if isRoot && (store.folderUnavailable || sync.status == .approvalRequired) {
                    Label(store.folderUnavailable
                          ? "Notes folder unavailable. Reconnect it or choose a folder in Settings."
                          : "Sharing paused. Unlink this \(deviceLabel) in Settings to join again.",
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
                if isContact {
                    ContactHeaderCard(source: currentSource)
                }
            }
        }
        .navigationTitle(titleText)
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(!isRoot && showsBackButton)
        .modifier(NavigationTitleHierarchyModifier(
            title: titleText,
            subtitle: firstPathSubtitle,
            hasHierarchyMenu: !navigationHierarchy.isEmpty,
            onFocusTitle: { focusTitleTrigger += 1 }
        ) {
            hierarchyMenuContent(navigationHierarchy)
        })
        .toolbar {
            if !isRoot && showsBackButton {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        if isDraft { commitDraftIfReady(force: true) }
                        onNavigateBack()
                    } label: {
                        Image(systemName: "chevron.backward")
                            .font(.body.weight(.semibold))
                    }
                    .accessibilityLabel("Back")
                    .accessibilityIdentifier("nav-back-button")
                }
            }
            ToolbarItemGroup(placement: .topBarTrailing) {
                if !isDraft && !sync.collaborators.isEmpty {
                    peopleMenu
                }
                if let path = activePath {
                    Menu {
                        Button {
                            performNoteAction {
                                try saveMetadata(NoteDocument(currentSource).settingPinned(!document.isPinned), at: path)
                            }
                        } label: {
                            Label(document.isPinned ? "Unpin" : "Pin", systemImage: document.isPinned ? "pin.slash" : "pin")
                        }
                        Button { showsProperties = true } label: {
                            Label("Properties", systemImage: "list.bullet.rectangle")
                        }
                        .accessibilityIdentifier("note-properties")
                        if hasSavedDocument {
                            Divider()
                            Button(role: .destructive) { confirmsDelete = true } label: {
                                Label("Delete", systemImage: "trash")
                            }
                        }
                    } label: {
                        Label("Note Actions", systemImage: "ellipsis")
                    }
                    .accessibilityIdentifier("note-actions")
                }
                if !isContact && !isDraft {
                    Button {
                        onNavigate(.newDraft(directory: currentDirectory))
                    } label: {
                        Label("New note", systemImage: "plus")
                    }
                    .keyboardShortcut("n", modifiers: .command)
                    .accessibilityIdentifier("new-note-button")
                }
            }
        }
        .navigationDestination(isPresented: $showsProperties) {
            NotePropertiesView(source: currentSource, roster: store.roster) { change in
                guard let activePath else { return }
                try saveMetadata(change.applying(to: currentSource), at: activePath)
            }
        }
        .confirmationDialog("Delete this note?", isPresented: $confirmsDelete, titleVisibility: .visible) {
            Button("Delete Note", role: .destructive) {
                guard let activePath else { return }
                performNoteAction { try store.softDelete(activePath) }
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
        .confirmationDialog("Insert Photo", isPresented: $showingPhotoOptions, titleVisibility: .visible) {
            Button("Choose from Library") { showingPhotosPicker = true }
            if canCapturePhotoWithCamera {
                Button("Take Photo") { showingCamera = true }
            }
            Button("Cancel", role: .cancel) {}
        }
        .photosPicker(isPresented: $showingPhotosPicker, selection: $selectedPhotoItem, matching: .images)
        .onChange(of: selectedPhotoItem) { _, item in
            guard let item else { return }
            selectedPhotoItem = nil
            Task {
                if let data = try? await item.loadTransferable(type: Data.self),
                   let image = UIImage(data: data) {
                    await MainActor.run {
                        attachImage(image)
                    }
                }
            }
        }
        #if !targetEnvironment(macCatalyst)
        .fullScreenCover(isPresented: $showingCamera) {
            CameraPhotoPicker { image in
                attachImage(image)
            }
            .ignoresSafeArea()
        }
        #endif
        .sheet(item: $lightboxItem) { item in
            PhotoLightboxView(image: store.image(for: item.assetPath), title: item.alt)
        }
        .onAppear {
            if let activePath {
                sync.showNote(activePath, editing: isEditorFocused)
            }
        }
        .onDisappear {
            pendingDraftSaveTask?.cancel()
            if isDraft { commitDraftIfReady(force: true) }
            if let activePath {
                sync.hideNote(activePath)
            }
        }
        .onChange(of: saveFailed) { oldValue, newValue in
            if newValue && !oldValue { saveErrorTrigger += 1 }
            else if !newValue && oldValue { saveRecoveredTrigger += 1 }
        }
        .onChange(of: hasSavedDocument) { hadDocument, hasDocument in
            if hadDocument && !hasDocument {
                if let activePath { sync.hideNote(activePath) }
                if !isRoot { onNavigateBack() }
            }
        }
        .sensoryFeedback(.error, trigger: saveErrorTrigger)
        .sensoryFeedback(.success, trigger: saveRecoveredTrigger)
    }

    private func saveMetadata(_ source: String, at path: String) throws {
        store.edit(path, text: source)
        if store.didFailSave(path) { throw WorkspaceError.Save }
    }

    private func performNoteAction(_ action: () throws -> Void) {
        do { try action() }
        catch { noteActionIssue = error.localizedDescription }
    }

    private func attachImage(_ image: UIImage) {
        if isDraft {
            commitDraftIfReady(force: true)
            if activePath == nil {
                activePath = store.createNote(inDirectory: currentDirectory, title: "Photo", body: draftBody)
            }
        }
        guard let activePath, let markdown = store.savePhoto(image, forNotePath: activePath) else { return }
        pendingInsertText = markdown
        pendingInsertToken += 1
    }

    private func handleBodyEdit(_ newBody: String) {
        if let activePath {
            let doc = NoteDocument(currentSource)
            sync.recordLocalBodyEdit(from: doc.body, to: newBody, for: activePath)
            store.edit(activePath, text: doc.replacingBody(with: newBody))
            return
        }
        // Deferred draft mode: save to `<currentDirectory>/<sluggified-title>.md` as soon as the title line is finished.
        draftBody = newBody
        if newBody.contains("\n") {
            pendingDraftSaveTask?.cancel()
            commitDraftIfReady(force: false)
            return
        }
        pendingDraftSaveTask?.cancel()
        let title = extractedDraftTitle(from: newBody)
        guard !title.isEmpty else { return }
        pendingDraftSaveTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(750))
            guard !Task.isCancelled else { return }
            commitDraftIfReady(force: false)
        }
    }

    private func commitDraftIfReady(force: Bool) {
        guard activePath == nil else { return }
        let title = extractedDraftTitle(from: draftBody)
        guard !title.isEmpty else { return }
        if !force && title.count < 2 && !draftBody.contains("\n") { return }
        let created = store.createNote(inDirectory: currentDirectory, title: title, body: draftBody)
        activePath = created
        sync.showNote(created, editing: isEditorFocused)
        onDraftCommitted?(created)
    }

    private func extractedDraftTitle(from text: String) -> String {
        let summary = NoteSummary(text: text, pending: false, blocked: false, showsApproval: false)
        if !summary.isUntitled { return summary.title }
        return text
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first(where: { !$0.isEmpty }) ?? ""
    }

    private func handleCreateOrOpenSubNote(_ block: MarkdownBlock) {
        if isDraft { commitDraftIfReady(force: true) }
        guard let activePath else { return }
        let label = block.displayText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !label.isEmpty else { return }
        let target = WorkspacePath.proposeChildPath(
            for: label,
            from: activePath,
            existingPaths: Set(store.paths)
        )
        store.promotePendingSubNote(
            parentPath: activePath,
            block: block,
            targetPath: target,
            initialText: "# \(label)\n"
        )
        onNavigate(.file(path: target, autoFocus: true))
    }

    private func handleOpenLinkedTarget(_ target: String, _ isExternal: Bool) {
        if isExternal, let url = URL(string: target) {
            openURL(url)
            return
        }
        guard let resolved = WorkspacePath.resolveLink(target, from: effectivePath) else { return }
        onNavigate(.file(path: resolved, autoFocus: !store.exists(resolved)))
    }

    private var saveFailureBanner: some View {
        let fileConflict = activePath.map { store.hasFileConflict($0) } ?? false
        let showDetailLine = !(typeSize.isAccessibilitySize && isEditorFocused)
        let message = VStack(alignment: .leading, spacing: 4) {
            Label("Couldn’t save changes", systemImage: "exclamationmark.triangle.fill")
                .font(typeSize.isAccessibilitySize ? .footnote.weight(.semibold) : .subheadline.weight(.semibold))
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
            if showDetailLine || fileConflict {
                Text(fileConflict
                     ? "This file changed outside Spiti+. Save your edits in a copy."
                     : "Your text is still here. Retry to save it to this device.")
                    .font(.footnote)
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        let retryButton = Button(fileConflict ? "Save a copy" : "Retry") {
            guard let activePath else { return }
            if fileConflict { store.saveDraftCopy(activePath) } else { store.retrySave(activePath) }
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

    @ViewBuilder
    private func hierarchyMenuContent(_ hierarchy: WorkspaceNavigationHierarchy) -> some View {
        if !hierarchy.parents.isEmpty {
            Section("Parents") {
                ForEach(hierarchy.parents) { item in
                    Button {
                        if isDraft { commitDraftIfReady(force: true) }
                        onJumpToHierarchy(item.target)
                    } label: {
                        hierarchyLabel(item)
                    }
                }
            }
        }
        if hierarchy.showsSiblings {
            Section("Siblings") {
                ForEach(hierarchy.siblings) { item in
                    if item.isCurrent {
                        Button {} label: {
                            Label(item.title, systemImage: "checkmark")
                        }
                    } else {
                        Button {
                            if isDraft { commitDraftIfReady(force: true) }
                            onJumpToHierarchy(item.target)
                        } label: {
                            hierarchyLabel(item)
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func hierarchyLabel(_ item: WorkspaceHierarchyItem) -> some View {
        if let icon = item.icon {
            Text("\(icon) \(item.title)")
        } else {
            Label(item.title, systemImage: item.systemImage)
        }
    }

    private var peopleMenu: some View {
        let peers = sync.collaborators
        let names = peers.prefix(2).map(\.name)
        return Menu {
            ForEach(peers, id: \.endpoint) { peer in
                Label {
                    Text(peer.editing ? "\(peer.name), editing" : peer.name)
                } icon: {
                    Image(uiImage: CollaboratorColor.swatchImage(for: peer.name, colorScheme: colorScheme))
                }
            }
        } label: {
            Image(uiImage: CollaboratorColor.avatarStripImage(
                names: names, overflow: max(0, peers.count - names.count), colorScheme: colorScheme
            ))
        }
        .accessibilityLabel("People in this note")
    }
}

private struct NavigationTitleHierarchyModifier<MenuContent: View>: ViewModifier {
    let title: String
    let subtitle: String?
    let hasHierarchyMenu: Bool
    let onFocusTitle: () -> Void
    @ViewBuilder let menuContent: () -> MenuContent

    @ViewBuilder
    func body(content: Content) -> some View {
        if hasHierarchyMenu {
            #if targetEnvironment(macCatalyst)
            if let subtitle {
                content
                    .navigationSubtitle(subtitle)
                    .toolbarTitleMenu { menuContent() }
            } else {
                content
                    .toolbarTitleMenu { menuContent() }
            }
            #else
            if #available(iOS 26.0, *) {
                if let subtitle {
                    content
                        .navigationSubtitle(subtitle)
                        .toolbarTitleMenu { menuContent() }
                } else {
                    content
                        .toolbarTitleMenu { menuContent() }
                }
            } else if let subtitle {
                content.toolbar {
                    ToolbarItem(placement: .principal) {
                        Menu {
                            menuContent()
                        } label: {
                            VStack(spacing: 0) {
                                HStack(spacing: 4) {
                                    Text(title)
                                        .font(.headline)
                                        .foregroundStyle(Color(.label))
                                        .lineLimit(1)
                                    Image(systemName: "chevron.down")
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(.secondary)
                                }
                                Text(subtitle)
                                    .font(.caption)
                                    .foregroundStyle(Color(MarkdownPresentation.secondaryTextColor))
                                    .lineLimit(1)
                            }
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                        }
                        .accessibilityLabel(title)
                        .accessibilityHint("Navigate to parents and siblings")
                        .accessibilityIdentifier("note-title-menu")
                    }
                }
            } else {
                content
                    .toolbarTitleMenu { menuContent() }
            }
            #endif
        } else {
            #if !targetEnvironment(macCatalyst)
            content.toolbar {
                ToolbarItem(placement: .principal) {
                    Button(action: onFocusTitle) {
                        Text(title)
                            .font(.headline)
                            .foregroundStyle(Color(.label))
                            .lineLimit(1)
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(title)
                    .accessibilityHint("Edits the note title")
                    .accessibilityIdentifier("note-title-button")
                }
            }
            #else
            content
            #endif
        }
    }
}
