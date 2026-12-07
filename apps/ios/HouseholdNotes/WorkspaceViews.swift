import SwiftUI

enum WorkspaceDestination: Hashable {
    case file(path: String, autoFocus: Bool)
}

struct WorkspaceRootView: View {
    @ObservedObject var store: WorkspaceStore
    @ObservedObject var sync: WorkspaceSyncCoordinator
    let changeFolder: (URL?) throws -> Void
    let joinGroup: () -> Void
    let createGroup: (String, String) throws -> Void
    let unlink: () async throws -> Void

    @State private var navPath: [WorkspaceDestination] = []
    @State private var showingSettings = false
    @State private var reopenInviteAfterSettings = false

    var body: some View {
        NavigationStack(path: $navPath) {
            WorkspaceDocumentScreen(
                path: WorkspacePath.rootReadme,
                isRoot: true,
                autoFocus: false,
                store: store,
                sync: sync,
                onNavigate: { navPath.append($0) },
                onNavigateBack: {},
                onShowSettings: { showingSettings = true }
            )
            .navigationDestination(for: WorkspaceDestination.self) { destination in
                switch destination {
                case .file(let path, let autoFocus):
                    WorkspaceDocumentScreen(
                        path: path,
                        isRoot: false,
                        autoFocus: autoFocus,
                        store: store,
                        sync: sync,
                        onNavigate: { navPath.append($0) },
                        onNavigateBack: {
                            if !navPath.isEmpty { navPath.removeLast() }
                        },
                        onShowSettings: { showingSettings = true }
                    )
                }
            }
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
    }
}

private struct WorkspaceDocumentScreen: View {
    let path: String
    let isRoot: Bool
    let autoFocus: Bool
    @ObservedObject var store: WorkspaceStore
    @ObservedObject var sync: WorkspaceSyncCoordinator
    let onNavigate: (WorkspaceDestination) -> Void
    let onNavigateBack: () -> Void
    let onShowSettings: () -> Void

    @State private var focusTitleTrigger = 0
    @State private var isEditorFocused = false
    @State private var showsProperties = false
    @State private var saveErrorTrigger = 0
    @State private var saveRecoveredTrigger = 0
    @Environment(\.openURL) private var openURL
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var typeSize

    private var currentSource: String {
        store.text(for: path)
    }

    private func navTitle(for summary: NoteSummary) -> String {
        if isRoot {
            if !summary.isUntitled {
                return summary.title.count > 24 ? String(summary.title.prefix(23)) + "…" : summary.title
            }
            return WorkspacePath.displayName(for: path)
        }
        let stem = WorkspacePath.fileStem(for: path)
        return stem.count > 24 ? String(stem.prefix(23)) + "…" : stem
    }

    private var backButtonLabel: String {
        if let parentDir = WorkspacePath.parentDirectoryName(for: path) {
            return parentDir.count > 16 ? String(parentDir.prefix(15)) + "…" : parentDir
        }
        let rootDoc = NoteDocument(store.text(for: WorkspacePath.rootReadme))
        let rootSummary = NoteSummary(text: rootDoc.body, pending: false, blocked: false, showsApproval: false)
        let rootName = rootSummary.isUntitled ? "Notes" : rootSummary.title
        return rootName.count > 16 ? String(rootName.prefix(15)) + "…" : rootName
    }

    private var firstPathSubtitle: String? {
        guard !isRoot else { return nil }
        return WorkspacePath.firstPathSegment(for: path)
    }

    var body: some View {
        let _ = store.revisionTick
        let document = NoteDocument(currentSource)
        let summary = NoteSummary(text: document.body, pending: false, blocked: false, showsApproval: false)
        let titleText = navTitle(for: summary)
        let saveFailed = store.didFailSave(path)

        BlockNoteEditor(
            path: path,
            body: document.body,
            autoFocus: autoFocus,
            focusTitleTrigger: focusTitleTrigger,
            onEdit: handleBodyEdit,
            onCreateOrOpenSubNote: handleCreateOrOpenSubNote,
            onOpenLinkedTarget: handleOpenLinkedTarget,
            onFocusChange: {
                isEditorFocused = $0
                sync.showNote(path, editing: $0)
            }
        )
        .safeAreaInset(edge: .top, spacing: 0) {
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
        }
        .navigationTitle(titleText)
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(!isRoot)
        .modifier(NavigationSubtitleModifier(title: titleText, subtitle: firstPathSubtitle))
        .toolbar {
            if isRoot {
                ToolbarItem(placement: .topBarLeading) {
                    Button(action: onShowSettings) {
                        Label("Settings", systemImage: "gearshape")
                    }
                    .keyboardShortcut(",", modifiers: .command)
                }
            } else {
                ToolbarItem(placement: .topBarLeading) {
                    Button(action: onNavigateBack) {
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
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(titleText)
                    .accessibilityHint("Edits the note title")
                    .accessibilityIdentifier("note-title-button")
                }
            }
            if !isRoot || !sync.collaborators.isEmpty {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if !sync.collaborators.isEmpty {
                        peopleMenu
                    }
                    if !isRoot {
                        Button { showsProperties = true } label: {
                            Label("Properties", systemImage: "list.bullet.rectangle")
                        }
                        .accessibilityIdentifier("note-properties")
                    }
                }
            }
        }
        .navigationDestination(isPresented: $showsProperties) {
            NotePropertiesView(source: currentSource, roster: store.roster) { change in
                let current = currentSource
                let updated = try change.applying(to: current)
                if updated != current {
                    store.edit(path, text: updated)
                }
            }
        }
        .onAppear {
            sync.showNote(path, editing: isEditorFocused)
        }
        .onDisappear { sync.hideNote(path) }
        .onChange(of: saveFailed) { oldValue, newValue in
            if newValue && !oldValue { saveErrorTrigger += 1 }
            else if !newValue && oldValue { saveRecoveredTrigger += 1 }
        }
        .sensoryFeedback(.error, trigger: saveErrorTrigger)
        .sensoryFeedback(.success, trigger: saveRecoveredTrigger)
    }

    private func handleBodyEdit(_ newBody: String) {
        let doc = NoteDocument(currentSource)
        store.edit(path, text: doc.replacingBody(with: newBody))
    }

    private func handleCreateOrOpenSubNote(_ block: MarkdownBlock) {
        let label = block.displayText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !label.isEmpty else { return }
        let target = WorkspacePath.proposeChildPath(
            for: label,
            from: path,
            existingPaths: Set(store.paths)
        )
        store.promotePendingSubNote(
            parentPath: path,
            block: block,
            targetPath: target,
            initialText: ""
        )
        onNavigate(.file(path: target, autoFocus: true))
    }

    private func handleOpenLinkedTarget(_ target: String, _ isExternal: Bool) {
        if isExternal, let url = URL(string: target) {
            openURL(url)
            return
        }
        guard let resolved = WorkspacePath.resolveLink(target, from: path) else { return }
        onNavigate(.file(path: resolved, autoFocus: !store.exists(resolved)))
    }

    private var saveFailureBanner: some View {
        let fileConflict = store.hasFileConflict(path)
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
            if fileConflict { store.saveDraftCopy(path) } else { store.retrySave(path) }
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
