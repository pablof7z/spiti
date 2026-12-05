import SwiftUI

struct NotesView: View {
    @ObservedObject var store: NoteStore
    @ObservedObject var sync: SyncCoordinator
    let credential: InstallationCredential
    let showsApproval: Bool
    let reviewLive: Bool
    var reviewPeerCount: Int = 1
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var path: [UUID] = []
    @State private var selectedNoteID: UUID?
    @State private var autoFocusNoteID: UUID?
    @State private var searchQuery = ""
    @State private var settings = false
    @State private var errorFeedbackTrigger = 0

    private var filteredNotes: [LocalNote] {
        let query = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return store.notes }
        return store.notes.filter { note in
            let body = NoteDocument(store.text(for: note.id)).body
            return NoteSummary.plainText(from: body).localizedCaseInsensitiveContains(query)
        }
    }

    private var showsListSyncError: Bool {
        guard showsApproval else { return false }
        switch sync.status {
        case .requestTooLarge, .invalidRequest, .incompatibleState:
            return true
        case .waiting, .synced, .approvalRequired, .localOnly:
            return false
        }
    }

    var body: some View {
        Group {
            if horizontalSizeClass == .regular {
                splitLayout
            } else {
                stackLayout
            }
        }
        .sheet(isPresented: $settings) {
            SettingsView(store: store, credential: credential, showsApproval: showsApproval)
        }
        .sensoryFeedback(.error, trigger: errorFeedbackTrigger)
    }

    private var stackLayout: some View {
        NavigationStack(path: $path) {
            notesListContent(useSelection: false)
                .navigationDestination(for: UUID.self) { id in
                    detailView(for: id)
                }
        }
    }

    private var splitLayout: some View {
        NavigationSplitView {
            notesListContent(useSelection: true)
        } detail: {
            if let selectedNoteID, store.note(selectedNoteID) != nil {
                NavigationStack {
                    detailView(for: selectedNoteID)
                }
                .id(selectedNoteID)
            } else {
                ContentUnavailableView(
                    "Select a note",
                    systemImage: "note.text",
                    description: Text("Choose a note from the list or create a new one.")
                        .foregroundStyle(.primary)
                )
            }
        }
    }

    @ViewBuilder
    private func detailView(for id: UUID) -> some View {
        NoteDetail(
            id: id,
            store: store,
            sync: sync,
            credential: credential,
            liveEnabled: showsApproval,
            reviewLive: reviewLive,
            reviewPeerCount: reviewPeerCount,
            shouldAutoFocus: autoFocusNoteID == id
        )
    }

    private func notesListContent(useSelection: Bool) -> some View {
        Group {
            if useSelection {
                List(filteredNotes) { note in
                    let isSelected = selectedNoteID == note.id
                    Button {
                        selectedNoteID = note.id
                    } label: {
                        HStack(spacing: 10) {
                            if isSelected {
                                Capsule()
                                    .fill(HighContrastTint.accent)
                                    .frame(width: 4)
                                    .padding(.vertical, 2)
                                    .accessibilityHidden(true)
                            }
                            noteRow(for: note)
                            Spacer(minLength: 0)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .listRowBackground(Color(.systemBackground))
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                }
                .listStyle(.plain)
            } else {
                List(filteredNotes) { note in
                    NavigationLink(value: note.id) {
                        noteRow(for: note)
                    }
                }
                .listStyle(.plain)
            }
        }
        .refreshable {
            if showsApproval {
                sync.kick()
            }
        }
        .navigationTitle("Notes")
        .modifier(ConditionalSearchModifier(enabled: !store.notes.isEmpty || !searchQuery.isEmpty, text: $searchQuery))
        .overlay {
            if store.notes.isEmpty {
                ScrollView {
                    VStack(spacing: 14) {
                        Image(systemName: "note.text")
                            .font(.system(.largeTitle))
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                        Text("No notes")
                            .font(.title2.weight(.bold))
                            .foregroundStyle(.primary)
                            .fixedSize(horizontal: false, vertical: true)
                        Text("Create a note to start writing. Notes stay saved on this device even while offline.")
                            .font(.subheadline)
                            .foregroundStyle(.primary)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                        Button(action: createAndOpenNote) {
                            Label("Create note", systemImage: "square.and.pencil")
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(HighContrastTint.accent)
                        .padding(.top, 4)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, 28)
                    .padding(.vertical, 64)
                }
            } else if filteredNotes.isEmpty {
                ContentUnavailableView.search(text: searchQuery)
            }
        }
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button { settings = true } label: {
                    Label("Settings", systemImage: "gearshape")
                }
                .keyboardShortcut(",", modifiers: .command)
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button(action: createAndOpenNote) {
                    Label("New note", systemImage: "square.and.pencil")
                }
                .keyboardShortcut("n", modifiers: .command)
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            if store.creationFailed {
                HStack(spacing: 12) {
                    Label("Couldn’t create the note.", systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(.primary)
                    Spacer(minLength: 8)
                    Button("Retry", action: createAndOpenNote)
                        .buttonStyle(.borderedProminent)
                        .tint(HighContrastTint.accent)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(Color(.systemBackground))
                .overlay(alignment: .bottom) { Divider() }
                .accessibilityIdentifier("sync-status")
            } else if showsListSyncError {
                Label(sync.status.label, systemImage: "exclamationmark.triangle.fill")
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
    }

    private func noteRow(for note: LocalNote) -> some View {
        let summary = NoteSummary(
            text: NoteDocument(store.text(for: note.id)).body,
            pending: note.pending,
            blocked: note.blocked,
            showsApproval: showsApproval
        )
        return VStack(alignment: .leading, spacing: 3) {
            Text(summary.title)
                .font(.headline)
                .foregroundStyle(summary.isUntitled ? HighContrastTint.secondaryText : Color(.label))
                .lineLimit(typeSize.isAccessibilitySize ? 2 : 1)
                .fixedSize(horizontal: false, vertical: true)
            if let preview = summary.preview {
                Text(preview)
                    .font(.subheadline)
                    .foregroundStyle(HighContrastTint.secondaryText)
                    .lineLimit(typeSize.isAccessibilitySize ? 2 : 1)
            }
            if let label = summary.syncIndicator.label, let symbol = summary.syncIndicator.systemImage {
                Label(label, systemImage: symbol)
                    .font(.caption)
                    .foregroundStyle(summary.syncIndicator == .needsAttention ? Color.red : HighContrastTint.secondaryText)
            }
        }
        .padding(.vertical, 2)
    }

    private func createAndOpenNote() {
        if let id = store.createNote() {
            autoFocusNoteID = id
            if horizontalSizeClass == .regular {
                selectedNoteID = id
            } else {
                path.append(id)
            }
        } else {
            errorFeedbackTrigger += 1
        }
    }
}

private struct NoteDetail: View {
    let id: UUID
    @ObservedObject var store: NoteStore
    @ObservedObject var sync: SyncCoordinator
    let credential: InstallationCredential
    let liveEnabled: Bool
    let reviewLive: Bool
    let reviewPeerCount: Int
    let shouldAutoFocus: Bool
    @StateObject private var live = LiveNoteSession()
    @State private var displayedHighlights: HighlightSnapshot?
    @State private var isEditorFocused = false
    @State private var dismissFocusTrigger = 0
    @State private var focusTitleTrigger = 0
    @State private var saveErrorTrigger = 0
    @State private var saveRecoveredTrigger = 0
    @State private var showsProperties = false
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    #if DEBUG && targetEnvironment(simulator)
    @State private var reviewTypingUntil: ContinuousClock.Instant?
    #endif
    @Environment(\.scenePhase) private var phase
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var typeSize

    private struct HighlightSnapshot {
        let body: String
        let ranges: [AuthoredRange]
    }

    private var canSubscribe: Bool {
        liveEnabled && phase == .active && sync.status != .approvalRequired && store.note(id)?.revision != nil
    }

    private var showsActionableSyncProblem: Bool {
        guard liveEnabled else { return false }
        switch sync.status {
        case .requestTooLarge, .invalidRequest, .incompatibleState:
            return true
        case .waiting, .synced, .approvalRequired, .localOnly:
            return false
        }
    }

    private var peers: [Collaborator] {
        guard phase == .active else { return [] }
        #if DEBUG && targetEnvironment(simulator)
        if reviewLive, store.text(for: id).utf16.count > 30 {
            let now = ContinuousClock.now
            let end = store.text(for: id).utf16.count
            let expires = now.advanced(by: .seconds(6))
            let marina = LivePeer(
                peerID: id,
                name: "Marina",
                editing: true,
                range: LiveRange(revision: 1, start: end - 30, end: end - 5),
                leaseMS: 6000
            )
            var result = [
                Collaborator(peer: marina, showNameUntil: reviewTypingUntil ?? now, expiresAt: expires),
            ]
            if reviewPeerCount >= 2 {
                let diegoID = UUID(uuidString: "00000000-0000-0000-0000-000000000002")!
                result.append(Collaborator(
                    peer: LivePeer(peerID: diegoID, name: "Diego", editing: false, range: nil, leaseMS: 6000),
                    showNameUntil: now,
                    expiresAt: expires
                ))
            }
            if reviewPeerCount >= 3 {
                let sofiaID = UUID(uuidString: "00000000-0000-0000-0000-000000000003")!
                result.append(Collaborator(
                    peer: LivePeer(peerID: sofiaID, name: "Sofia", editing: false, range: nil, leaseMS: 6000),
                    showNameUntil: now,
                    expiresAt: expires
                ))
            }
            return result
        }
        #endif
        return live.peers
    }

    private var localName: String {
        LiveJoin.presentationName(reviewLive ? "Pablo" : store.displayName)
    }

    private func navTitleDisplay(for summary: NoteSummary) -> String {
        let title = summary.title
        if title.count > 24 {
            return String(title.prefix(23)) + "…"
        }
        return title
    }

    var body: some View {
        let displayed = NoteDocument(store.text(for: id))
        let noteSummary = NoteSummary(text: displayed.body, pending: false, blocked: false, showsApproval: false)
        let note = store.note(id)
        let shared = NoteDocument(note?.sharedBody ?? "")
        let peers = peers
        let saveFailed = store.didFailSave(id)
        let markers = peers.compactMap { peer -> EditorMarker? in
            guard let range = peer.peer.range,
                  let visible = LiveCursor.visibleBodyRange(range, revision: reviewLive ? 1 : note?.revision,
                                                            shared: reviewLive ? displayed : shared,
                                                            displayed: displayed) else { return nil }
            return EditorMarker(peer: peer, range: visible)
        }

        let highlights = visibleHighlights(displayed: displayed, note: note)
        let showsPrincipalTitle = peers.isEmpty || horizontalSizeClass == .regular

        CollaborativeNoteEditor(
            text: displayed.body,
            markers: markers,
            highlights: highlights,
            localColor: CollaboratorColor.forName(localName),
            autoFocus: shouldAutoFocus,
            dismissFocusTrigger: dismissFocusTrigger,
            focusTitleTrigger: focusTitleTrigger,
            onEdit: edit,
            onComposition: { sync.setComposing($0, noteID: id) },
            onSelection: publishSelection,
            onFocusChange: { isEditorFocused = $0 },
            roster: store.roster
        )
        .safeAreaInset(edge: .top, spacing: 0) {
            if saveFailed {
                saveFailureBanner
            }
        }
        .safeAreaInset(edge: .bottom) {
            if showsActionableSyncProblem {
                Label(sync.status.label, systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote)
                    .foregroundStyle(.primary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(.bar)
                    .accessibilityIdentifier("sync-status")
            }
        }
        .navigationTitle(showsPrincipalTitle ? navTitleDisplay(for: noteSummary) : "")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if showsPrincipalTitle {
                ToolbarItem(placement: .principal) {
                    Button {
                        focusTitleTrigger += 1
                    } label: {
                        Text(navTitleDisplay(for: noteSummary))
                            .font(.headline)
                            .foregroundStyle(noteSummary.isUntitled ? HighContrastTint.secondaryText : Color(.label))
                            .lineLimit(1)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(noteSummary.title)
                    .accessibilityHint("Edits the note title")
                    .accessibilityIdentifier("note-title-button")
                }
            }
            ToolbarItemGroup(placement: .topBarTrailing) {
                if !peers.isEmpty {
                    peopleMenu(peers: peers)
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button { showsProperties = true } label: {
                    Label("Properties", systemImage: "list.bullet.rectangle")
                }
                .accessibilityIdentifier("note-properties")
            }
        }
        .navigationDestination(isPresented: $showsProperties) {
            NotePropertiesView(source: store.text(for: id), roster: store.roster) { change in
                let current = store.text(for: id)
                let updated = try change.applying(to: current)
                if !updated.utf8.elementsEqual(current.utf8) { store.edit(id, text: updated) }
            }
            .safeAreaInset(edge: .bottom) {
                if store.didFailSave(id) {
                    HStack {
                        Text("Couldn’t save changes.")
                        Button("Retry") { store.retrySave(id) }
                    }
                    .padding()
                    .frame(maxWidth: .infinity)
                    .background(.bar)
                } else if liveEnabled && store.isPending(id) {
                    Text(sync.status == .synced ? "Waiting to sync" : sync.status.label)
                        .font(.footnote)
                        .padding(8)
                        .frame(maxWidth: .infinity)
                        .background(.bar)
                }
            }
        }
        .onChange(of: saveFailed) { oldValue, newValue in
            if newValue && !oldValue {
                saveErrorTrigger += 1
            } else if !newValue && oldValue {
                saveRecoveredTrigger += 1
            }
        }
        .onChange(of: note?.revision, initial: true) { _, _ in
            rememberHighlights(for: store.note(id))
        }
        .onChange(of: live.highlights.revision) { _, _ in
            rememberHighlights(for: store.note(id))
        }
        .task(id: canSubscribe) {
            guard canSubscribe, let token = try? credential.read() else { return }
            await live.run(origin: NotesInvite.stagingOrigin, noteID: id, name: localName, token: token,
                           onWriteID: { sync.setLiveWriter($0, for: id) }) { revision, joined in
                sync.requireRevision(revision, noteID: id)
                if joined { sync.kick() }
            }
        }
        .onDisappear { sync.endLiveEditing(id) }
        .sensoryFeedback(.error, trigger: saveErrorTrigger)
        .sensoryFeedback(.success, trigger: saveRecoveredTrigger)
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
            store.retrySave(id)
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

    private func peopleMenu(peers: [Collaborator]) -> some View {
        let visibleNames = [localName] + peers.prefix(2).map { $0.peer.name }
        let overflowCount = max(0, peers.count - 2)
        return Menu {
            Button {} label: {
                Label {
                    Text("\(localName) (you)")
                } icon: {
                    Image(uiImage: CollaboratorColor.swatchImage(for: localName, colorScheme: colorScheme))
                }
            }
            ForEach(peers) { peer in
                Button {} label: {
                    Label {
                        Text(peer.peer.name)
                    } icon: {
                        Image(uiImage: CollaboratorColor.swatchImage(for: peer.peer.name, colorScheme: colorScheme))
                    }
                }
            }
        } label: {
            Image(uiImage: CollaboratorColor.avatarStripImage(
                names: visibleNames,
                overflow: overflowCount,
                colorScheme: colorScheme
            ))
            .accessibilityHidden(true)
        }
        .accessibilityLabel("People in note")
        .accessibilityValue((["\(localName), you"] + peers.map { $0.peer.name }).joined(separator: ". "))
    }

    private func edit(_ text: String) {
        #if DEBUG && targetEnvironment(simulator)
        if reviewLive, reviewTypingUntil == nil, text.utf16.count > 30 {
            reviewTypingUntil = ContinuousClock.now.advanced(by: .seconds(5))
        }
        #endif
        live.typed()
        let document = NoteDocument(store.text(for: id))
        store.edit(id, text: document.replacingBody(with: text))
    }

    private func visibleHighlights(displayed: NoteDocument, note: LocalNote?) -> [AuthoredRange] {
        #if DEBUG && targetEnvironment(simulator)
        if reviewLive, displayed.body.utf16.count > 30 {
            return [AuthoredRange(author: "Marina", range: 5..<16)]
        }
        #endif
        guard phase == .active, let snapshot = highlightSnapshot(for: note) ?? displayedHighlights else { return [] }
        return LiveCursor.visibleBodyHighlights(snapshot.ranges, shared: NoteDocument(snapshot.body),
                                                displayed: displayed)
    }

    private func highlightSnapshot(for note: LocalNote?) -> HighlightSnapshot? {
        guard let note, let revision = note.revision, let authored = live.highlights(at: revision) else { return nil }
        return HighlightSnapshot(body: note.sharedBody, ranges: authored.ranges)
    }

    private func rememberHighlights(for note: LocalNote?) {
        // The socket can announce a revision before the matching body arrives over HTTPS.
        if let snapshot = highlightSnapshot(for: note) {
            displayedHighlights = snapshot
        }
    }

    private func publishSelection(text: String, editing: Bool, selection: Range<Int>?) {
        guard let selection, let note = store.note(id), let revision = note.revision,
              let range = LiveCursor.sharedDocumentRange(selection, displayedBody: text,
                                                         shared: NoteDocument(note.sharedBody)) else {
            live.update(LivePresence(editing: editing))
            return
        }
        live.update(LivePresence(editing: editing, range: LiveRange(revision: revision,
                                                                 start: range.lowerBound, end: range.upperBound)))
    }
}

private struct ConditionalSearchModifier: ViewModifier {
    let enabled: Bool
    @Binding var text: String

    func body(content: Content) -> some View {
        if enabled {
            content.searchable(text: $text, prompt: "Search notes")
        } else {
            content
        }
    }
}
