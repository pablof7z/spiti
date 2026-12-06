import SwiftUI

struct PendingSubNote: Hashable {
    let parentPath: String
    let blockRawLocation: Int
    let blockRawLength: Int
    let blockRawText: String
    let blockDisplayText: String
    let targetPath: String
    let initialTitle: String
}

enum WorkspaceDestination: Hashable {
    case file(path: String, autoFocus: Bool)
    case pendingSubNote(PendingSubNote)
}

struct WorkspaceRootView: View {
    @ObservedObject var store: WorkspaceStore
    @ObservedObject var sync: WorkspaceSyncCoordinator
    @ObservedObject var expansionStore: ExpansionStateStore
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
                pendingSubNote: nil,
                store: store,
                sync: sync,
                expansionStore: expansionStore,
                onNavigate: { navPath.append($0) },
                onShowSettings: { showingSettings = true }
            )
            .navigationDestination(for: WorkspaceDestination.self) { destination in
                switch destination {
                case .file(let path, let autoFocus):
                    WorkspaceDocumentScreen(
                        path: path,
                        isRoot: false,
                        autoFocus: autoFocus,
                        pendingSubNote: nil,
                        store: store,
                        sync: sync,
                        expansionStore: expansionStore,
                        onNavigate: { navPath.append($0) },
                        onShowSettings: { showingSettings = true }
                    )
                case .pendingSubNote(let pending):
                    WorkspaceDocumentScreen(
                        path: pending.targetPath,
                        isRoot: false,
                        autoFocus: true,
                        pendingSubNote: pending,
                        store: store,
                        sync: sync,
                        expansionStore: expansionStore,
                        onNavigate: { navPath.append($0) },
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
    let pendingSubNote: PendingSubNote?
    @ObservedObject var store: WorkspaceStore
    @ObservedObject var sync: WorkspaceSyncCoordinator
    @ObservedObject var expansionStore: ExpansionStateStore
    let onNavigate: (WorkspaceDestination) -> Void
    let onShowSettings: () -> Void

    @State private var promoted = false
    @State private var ephemeralBody = ""
    @State private var focusTitleTrigger = 0
    @State private var isEditorFocused = false
    @State private var showsProperties = false
    @State private var saveErrorTrigger = 0
    @State private var saveRecoveredTrigger = 0
    @State private var visiblePaths: [String] = []
    @Environment(\.openURL) private var openURL
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var typeSize

    private var isPendingUnpromoted: Bool {
        pendingSubNote != nil && !promoted && !store.exists(path)
    }

    private var currentSource: String {
        isPendingUnpromoted ? ephemeralBody : store.text(for: path)
    }

    private func navTitle(for summary: NoteSummary) -> String {
        if !summary.isUntitled {
            return summary.title.count > 24 ? String(summary.title.prefix(23)) + "…" : summary.title
        }
        if let pendingSubNote, !pendingSubNote.initialTitle.isEmpty {
            return pendingSubNote.initialTitle
        }
        return WorkspacePath.displayName(for: path)
    }

    var body: some View {
        let rev = store.revisionTick
        let _ = expansionStore.revision
        let document = NoteDocument(currentSource)
        let summary = NoteSummary(text: document.body, pending: false, blocked: false, showsApproval: false)
        let titleText = navTitle(for: summary)
        let monitoredPaths = visiblePaths.isEmpty ? [path] : visiblePaths
        let failedPath = monitoredPaths.first(where: { store.didFailSave($0) })
        let saveFailed = failedPath != nil

        BlockNoteEditor(
            rootPath: path,
            revision: rev,
            bodyForPath: { targetPath in
                if targetPath.caseInsensitiveCompare(path) == .orderedSame {
                    return NoteDocument(currentSource).body
                }
                return NoteDocument(store.text(for: targetPath)).body
            },
            expansionStore: expansionStore,
            roster: store.roster,
            autoFocus: autoFocus,
            focusTitleTrigger: focusTitleTrigger,
            onEditFile: handleFileBodyEdit,
            onOpenSubNote: handleOpenSubNote,
            onPromoteInlineSubNote: handlePromoteInlineSubNote,
            onProposeChildPath: { parentPath, label in
                WorkspacePath.proposeChildPath(for: label, from: parentPath, existingPaths: Set(store.paths))
            },
            onOpenLinkedTarget: handleOpenLinkedTarget,
            onVisiblePathsChange: { visiblePaths = $0 },
            onFocusChange: {
                isEditorFocused = $0
                if !isPendingUnpromoted { sync.showNote(path, editing: $0) }
            }
        )
        .safeAreaInset(edge: .top, spacing: 0) {
            if let failedPath {
                saveFailureBanner(for: failedPath)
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
        .toolbar {
            if isRoot {
                ToolbarItem(placement: .topBarLeading) {
                    Button(action: onShowSettings) {
                        Label("Settings", systemImage: "gearshape")
                    }
                    .keyboardShortcut(",", modifiers: .command)
                }
            }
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
            if !isRoot || (!sync.collaborators.isEmpty && !isPendingUnpromoted) {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if !sync.collaborators.isEmpty && !isPendingUnpromoted {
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
                    if isPendingUnpromoted, let pending = pendingSubNote {
                        promotePending(pending, withFullSource: updated)
                    } else {
                        store.edit(path, text: updated)
                    }
                }
            }
        }
        .onAppear {
            if !isPendingUnpromoted {
                store.reconcileDirectoryLinks(for: path)
                sync.showNote(path, editing: isEditorFocused)
            }
        }
        .onChange(of: store.paths) { _, _ in
            if !isPendingUnpromoted {
                store.reconcileDirectoryLinks(for: path)
            }
        }
        .onDisappear { sync.hideNote(path) }
        .onChange(of: saveFailed) { oldValue, newValue in
            if newValue && !oldValue { saveErrorTrigger += 1 }
            else if !newValue && oldValue { saveRecoveredTrigger += 1 }
        }
        .sensoryFeedback(.error, trigger: saveErrorTrigger)
        .sensoryFeedback(.success, trigger: saveRecoveredTrigger)
    }

    private func handleFileBodyEdit(_ targetPath: String, _ newBody: String) {
        if targetPath.caseInsensitiveCompare(path) == .orderedSame,
           let pending = pendingSubNote, !promoted && !store.exists(path) {
            ephemeralBody = newBody
            guard !newBody.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            promotePending(pending, withFullSource: newBody)
            return
        }
        let doc = NoteDocument(store.text(for: targetPath))
        store.edit(targetPath, text: doc.replacingBody(with: newBody))
    }

    private func handlePromoteInlineSubNote(
        _ parentPath: String,
        _ block: MarkdownBlock,
        _ targetPath: String,
        _ initialText: String
    ) {
        store.promotePendingSubNote(
            parentPath: parentPath,
            block: block,
            targetPath: targetPath,
            initialText: initialText
        )
    }

    private func promotePending(_ pending: PendingSubNote, withFullSource source: String) {
        promoted = true
        let placeholderBlock = MarkdownBlock(
            id: "pending",
            kind: .bullet(indentLevel: 0, marker: "*"),
            rawRange: NSRange(location: pending.blockRawLocation, length: pending.blockRawLength),
            lineRange: NSRange(location: pending.blockRawLocation, length: pending.blockRawLength),
            prefixRange: NSRange(location: pending.blockRawLocation, length: 0),
            contentRange: NSRange(location: pending.blockRawLocation, length: pending.blockRawLength),
            rawText: pending.blockRawText,
            displayText: pending.blockDisplayText,
            linkTarget: nil,
            isExternalLink: false
        )
        store.promotePendingSubNote(
            parentPath: pending.parentPath,
            block: placeholderBlock,
            targetPath: pending.targetPath,
            initialText: source
        )
        if store.exists(path) { sync.showNote(path, editing: true) }
    }

    private func handleOpenSubNote(_ parentPath: String, _ block: MarkdownBlock) {
        let label = block.displayText.trimmingCharacters(in: .whitespacesAndNewlines)
        let target = WorkspacePath.proposeChildPath(
            for: label.isEmpty ? "note" : label,
            from: parentPath,
            existingPaths: Set(store.paths)
        )
        let pending = PendingSubNote(
            parentPath: parentPath,
            blockRawLocation: block.rawRange.location,
            blockRawLength: block.rawRange.length,
            blockRawText: block.rawText,
            blockDisplayText: block.displayText,
            targetPath: target,
            initialTitle: label.isEmpty ? WorkspacePath.displayName(for: target) : label
        )
        onNavigate(.pendingSubNote(pending))
    }

    private func handleOpenLinkedTarget(_ sourcePath: String, _ target: String, _ isExternal: Bool) {
        if isExternal, let url = URL(string: target) {
            openURL(url)
            return
        }
        guard let resolved = WorkspacePath.resolveLink(target, from: sourcePath) else { return }
        onNavigate(.file(path: resolved, autoFocus: !store.exists(resolved)))
    }

    private func saveFailureBanner(for failedPath: String) -> some View {
        let fileConflict = store.hasFileConflict(failedPath)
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
            if fileConflict { store.saveDraftCopy(failedPath) } else { store.retrySave(failedPath) }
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
