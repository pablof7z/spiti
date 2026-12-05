import SwiftUI

struct NotesView: View {
    @ObservedObject var store: NoteStore
    @ObservedObject var sync: SyncCoordinator
    let credential: InstallationCredential
    let showsApproval: Bool
    let reviewLive: Bool
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var path: [UUID] = []
    @State private var settings = false

    var body: some View {
        NavigationStack(path: $path) {
            List(store.notes) { note in
                NavigationLink(value: note.id) {
                    VStack(alignment: .leading) {
                        Text(NoteDocument(store.text(for: note.id)).body.split(whereSeparator: \.isNewline).first.map(String.init) ?? "Untitled")
                            .lineLimit(typeSize.isAccessibilitySize ? nil : 2)
                        if note.pending && showsApproval {
                            Text("Waiting to sync").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .navigationTitle("Notes")
            .overlay {
                if store.notes.isEmpty {
                    ContentUnavailableView("No notes", systemImage: "note.text")
                }
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { settings = true } label: { Label("Settings", systemImage: "gearshape") }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        if let id = store.createNote() { path.append(id) }
                    } label: {
                        Label("New note", systemImage: "square.and.pencil")
                    }
                }
            }
            .navigationDestination(for: UUID.self) { id in
                NoteDetail(id: id, store: store, sync: sync, credential: credential,
                           liveEnabled: showsApproval, reviewLive: reviewLive)
            }
        }
        .safeAreaInset(edge: .bottom) {
            if showsApproval || store.creationFailed {
                Text(store.creationFailed ? "Couldn't create the note. Try again." : sync.status.label)
                    .font(.footnote)
                    .frame(maxWidth: .infinity)
                    .padding(8)
                    .background(.bar)
                    .accessibilityIdentifier("sync-status")
            }
        }
        .sheet(isPresented: $settings) {
            SettingsView(store: store, credential: credential, showsApproval: showsApproval)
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
    @StateObject private var live = LiveNoteSession()
    @State private var displayedHighlights: HighlightSnapshot?
    @State private var showsProperties = false
    #if DEBUG && targetEnvironment(simulator)
    @State private var reviewTypingUntil: ContinuousClock.Instant?
    #endif
    @Environment(\.scenePhase) private var phase
    @ScaledMetric(relativeTo: .caption) private var avatarSize = 24.0

    private struct HighlightSnapshot {
        let body: String
        let ranges: [AuthoredRange]
    }

    private var canSubscribe: Bool {
        liveEnabled && phase == .active && sync.status != .approvalRequired && store.note(id)?.revision != nil
    }

    private var peers: [Collaborator] {
        guard phase == .active else { return [] }
        #if DEBUG && targetEnvironment(simulator)
        if reviewLive, store.text(for: id).utf16.count > 30 {
            let now = ContinuousClock.now
            let end = store.text(for: id).utf16.count
            let peer = LivePeer(peerID: id, name: "Marina", editing: true,
                                range: LiveRange(revision: 1, start: end - 30, end: end - 5), leaseMS: 6000)
            return [Collaborator(peer: peer, showNameUntil: reviewTypingUntil ?? now,
                                 expiresAt: now.advanced(by: .seconds(6)))]
        }
        #endif
        return live.peers
    }

    private var localName: String {
        LiveJoin.presentationName(reviewLive ? "Pablo" : store.displayName)
    }

    var body: some View {
        let displayed = NoteDocument(store.text(for: id))
        let note = store.note(id)
        let shared = NoteDocument(note?.sharedBody ?? "")
        let peers = peers
        let markers = peers.compactMap { peer -> EditorMarker? in
            guard let range = peer.peer.range,
                      let visible = LiveCursor.visibleBodyRange(range, revision: reviewLive ? 1 : note?.revision,
                                                            shared: reviewLive ? displayed : shared,
                                                            displayed: displayed) else { return nil }
            return EditorMarker(peer: peer, range: visible)
        }

        let highlights = visibleHighlights(displayed: displayed, note: note)

        VStack(spacing: 0) {
            if store.didFailSave(id) {
                Button("Couldn't save. Retry") { store.retrySave(id) }.padding()
            }
            CollaborativeNoteEditor(text: displayed.body, markers: markers, highlights: highlights,
                                    localColor: CollaboratorColor.forName(localName),
                                    onEdit: edit,
                                    onComposition: { sync.setComposing($0, noteID: id) },
                                    onSelection: publishSelection,
                                    roster: store.roster)
                .padding(.horizontal)
        }
        .navigationTitle("Note")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !peers.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Text("\(localName) (you)")
                        ForEach(peers) { peer in Text(peer.peer.name) }
                    } label: {
                        HStack(spacing: 4) {
                            avatar(for: localName)
                            ForEach(peers.prefix(2)) { peer in
                                avatar(for: peer.peer.name)
                            }
                        }
                    }
                    .accessibilityLabel("People in note")
                    .accessibilityValue((["\(localName), you"] + peers.map { $0.peer.name }).joined(separator: ". "))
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

    private func avatar(for name: String) -> some View {
        Text(String(name.uppercased().prefix(1)))
            .font(.caption.weight(.semibold))
            .foregroundStyle(.primary)
            .lineLimit(1)
            .frame(width: avatarSize, height: avatarSize)
            .background(Color(uiColor: CollaboratorColor.forName(name)).opacity(0.24), in: Circle())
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
