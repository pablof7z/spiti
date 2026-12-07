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
    let joinGroup: () -> Void
    let createGroup: (String, String) throws -> Void
    let unlink: () async throws -> Void

    @State private var selectedTab: WorkspaceTab = .home
    @State private var notesNavPath: [WorkspaceDestination] = []
    @State private var showingSettings = false
    @State private var reopenInviteAfterSettings = false
    @State private var searchSheet: SearchSheetRequest?

    private struct SearchSheetRequest: Identifiable {
        let id = UUID()
        let initialTag: String?
    }

    var body: some View {
        TabView(selection: $selectedTab) {
            HomeTabView(
                store: store,
                sync: sync,
                onShowSettings: { showingSettings = true },
                onShowSearch: { tag in searchSheet = SearchSheetRequest(initialTag: tag) },
                onJumpToNotes: { selectedTab = .notes }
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
                onOpenTagSearch: { tag in searchSheet = SearchSheetRequest(initialTag: tag) }
            )
            .tabItem {
                Label("Contacts", systemImage: "person.crop.circle")
            }
            .tag(WorkspaceTab.contacts)
        }
        .sheet(isPresented: $showingSettings, onDismiss: {
            if reopenInviteAfterSettings {
                reopenInviteAfterSettings = false
                joinGroup()
            }
        }) {
            SettingsView(
                store: store,
                sync: sync,
                changeFolder: changeFolder,
                joinGroup: { reopenInviteAfterSettings = true },
                createGroup: createGroup,
                unlink: unlink
            )
        }
        .sheet(item: $searchSheet) { request in
            WorkspaceSearchSheet(store: store, initialTag: request.initialTag) { selectedPath in
                selectedTab = .notes
                if selectedPath.caseInsensitiveCompare(WorkspacePath.rootReadme) == .orderedSame {
                    notesNavPath = []
                } else {
                    notesNavPath = [.file(path: selectedPath, autoFocus: false)]
                }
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
                onOpenTagSearch: onOpenTagSearch
            )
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
                onOpenTagSearch: onOpenTagSearch
            )
        }
    }
}

struct WorkspaceDocumentScreen: View {
    let initialPath: String?
    let draftDirectory: String?
    let isRoot: Bool
    let autoFocus: Bool
    @ObservedObject var store: WorkspaceStore
    @ObservedObject var sync: WorkspaceSyncCoordinator
    let onNavigate: (WorkspaceDestination) -> Void
    let onNavigateBack: () -> Void
    let onOpenTagSearch: (String) -> Void

    @State private var activePath: String?
    @State private var draftBody = ""
    @State private var pendingDraftSaveTask: Task<Void, Never>?
    @State private var focusTitleTrigger = 0
    @State private var isEditorFocused = false
    @State private var showsProperties = false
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
        store: WorkspaceStore,
        sync: WorkspaceSyncCoordinator,
        onNavigate: @escaping (WorkspaceDestination) -> Void,
        onNavigateBack: @escaping () -> Void,
        onOpenTagSearch: @escaping (String) -> Void
    ) {
        self.initialPath = path
        self.draftDirectory = draftDirectory
        self.isRoot = isRoot
        self.autoFocus = autoFocus
        self.store = store
        self.sync = sync
        self.onNavigate = onNavigate
        self.onNavigateBack = onNavigateBack
        self.onOpenTagSearch = onOpenTagSearch
        _activePath = State(initialValue: path)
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
            return WorkspacePath.parentDirectory(of: activePath)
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

    private var backButtonLabel: String {
        if isContact {
            return "Contacts"
        }
        if let activePath, let parentDir = WorkspacePath.parentDirectoryName(for: activePath) {
            return parentDir.count > 16 ? String(parentDir.prefix(15)) + "…" : parentDir
        }
        if isDraft, let dir = draftDirectory, !dir.isEmpty {
            let last = dir.split(separator: "/").last.map(String.init) ?? dir
            return last.count > 16 ? String(last.prefix(15)) + "…" : last
        }
        let rootDoc = NoteDocument(store.text(for: WorkspacePath.rootReadme))
        let rootSummary = NoteSummary(text: rootDoc.body, pending: false, blocked: false, showsApproval: false)
        let rootName = rootSummary.isUntitled ? "Notes" : rootSummary.title
        return rootName.count > 16 ? String(rootName.prefix(15)) + "…" : rootName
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
        let directoryCards = activePath.map { WorkspacePath.isReadme($0) ? store.index.directoryCards(forReadmePath: $0) : [] } ?? []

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
            imageProvider: { store.image(for: $0) },
            onEdit: handleBodyEdit,
            onCreateOrOpenSubNote: handleCreateOrOpenSubNote,
            onOpenLinkedTarget: handleOpenLinkedTarget,
            onOpenTag: onOpenTagSearch,
            onTapImage: { assetPath, alt in
                lightboxItem = PhotoLightboxItem(assetPath: assetPath, alt: alt)
            },
            onInsertPhoto: {
                commitDraftIfReady(force: true)
                if UIImagePickerController.isSourceTypeAvailable(.camera) {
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
                          : "Sharing paused. Unlink this iPhone in Settings to join again.",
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
                    ContactHeaderCard(source: currentSource) {
                        showsProperties = true
                    }
                }
            }
        }
        .navigationTitle(titleText)
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(!isRoot)
        .modifier(NavigationSubtitleModifier(title: titleText, subtitle: firstPathSubtitle))
        .toolbar {
            if !isRoot {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        if isDraft { commitDraftIfReady(force: true) }
                        onNavigateBack()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "chevron.backward")
                                .font(.body.weight(.semibold))
                            Text(backButtonLabel)
                                .font(.body)
                                .lineLimit(1)
                        }
                        .accessibilityElement(children: .ignore)
                    }
                    .accessibilityLabel(backButtonLabel)
                    .accessibilityIdentifier("nav-back-button")
                }
            }
            if isRoot || firstPathSubtitle == nil {
                ToolbarItem(placement: .principal) {
                    Button {
                        focusTitleTrigger += 1
                    } label: {
                        Text(titleText)
                            .font(.headline)
                            .foregroundStyle(Color(.label))
                            .lineLimit(1)
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(titleText)
                    .accessibilityHint("Edits the note title")
                    .accessibilityIdentifier("note-title-button")
                }
            }
            ToolbarItemGroup(placement: .topBarTrailing) {
                if !isDraft && !sync.collaborators.isEmpty {
                    peopleMenu
                }
                if !isRoot && !isDraft {
                    Button { showsProperties = true } label: {
                        Label("Properties", systemImage: "list.bullet.rectangle")
                    }
                    .accessibilityIdentifier("note-properties")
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
                let current = currentSource
                let updated = try change.applying(to: current)
                if updated != current {
                    store.edit(activePath, text: updated)
                }
            }
        }
        .confirmationDialog("Insert Photo", isPresented: $showingPhotoOptions, titleVisibility: .visible) {
            Button("Choose from Library") { showingPhotosPicker = true }
            if UIImagePickerController.isSourceTypeAvailable(.camera) {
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
        .fullScreenCover(isPresented: $showingCamera) {
            CameraPhotoPicker { image in
                attachImage(image)
            }
            .ignoresSafeArea()
        }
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
        .sensoryFeedback(.error, trigger: saveErrorTrigger)
        .sensoryFeedback(.success, trigger: saveRecoveredTrigger)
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
                     ? "This file changed outside Household Notes. Save your edits in a copy."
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

private struct NavigationSubtitleModifier: ViewModifier {
    let title: String
    let subtitle: String?

    @ViewBuilder
    func body(content: Content) -> some View {
        if let subtitle {
            if #available(iOS 26.0, *) {
                content.navigationSubtitle(subtitle)
            } else {
                content.toolbar {
                    ToolbarItem(placement: .principal) {
                        VStack(spacing: 0) {
                            Text(title)
                                .font(.headline)
                                .foregroundStyle(Color(.label))
                                .lineLimit(1)
                            Text(subtitle)
                                .font(.caption)
                                .foregroundStyle(Color(MarkdownPresentation.secondaryTextColor))
                                .lineLimit(1)
                        }
                    }
                }
            }
        } else {
            content
        }
    }
}
