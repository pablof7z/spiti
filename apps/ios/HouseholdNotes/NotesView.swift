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
                        Text(store.text(for: note.id).split(whereSeparator: \.isNewline).first.map(String.init) ?? "Untitled")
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
    @Environment(\.scenePhase) private var phase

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
            return [Collaborator(peer: peer, colorIndex: 0, showNameUntil: now.advanced(by: .seconds(2)),
                                 expiresAt: now.advanced(by: .seconds(6)))]
        }
        #endif
        return live.peers.filter { $0.peer.editing }
    }

    var body: some View {
        let displayed = store.text(for: id)
        let note = store.note(id)
        let peers = peers
        let markers = peers.compactMap { peer -> EditorMarker? in
            guard let range = peer.peer.range,
                  let visible = LiveCursor.visibleRange(range, revision: reviewLive ? 1 : note?.revision,
                                                        shared: reviewLive ? displayed : note?.sharedBody ?? "",
                                                        displayed: displayed) else { return nil }
            return EditorMarker(peer: peer, range: visible)
        }

        VStack(spacing: 0) {
            if store.didFailSave(id) {
                Button("Couldn't save. Retry") { store.retrySave(id) }.padding()
            }
            CollaborativeNoteEditor(text: displayed, markers: markers,
                                    onEdit: { store.edit(id, text: $0) },
                                    onComposition: { sync.setComposing($0, noteID: id) },
                                    onSelection: publishSelection)
                .padding(.horizontal)
        }
        .navigationTitle("Note")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let peer = peers.first {
                ToolbarItem(placement: .topBarTrailing) {
                    let initials = peer.peer.name.split(whereSeparator: \.isWhitespace).prefix(2)
                        .compactMap(\.first).map(String.init).joined().uppercased()
                    Text(initials)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.primary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Color(uiColor: peer.uiColor).opacity(0.18), in: Capsule())
                        .accessibilityLabel(peers.map { "\($0.peer.name), editing" }.joined(separator: ". "))
                }
            }
        }
        .task(id: canSubscribe) {
            guard canSubscribe, let token = try? credential.read() else { return }
            await live.run(origin: NotesInvite.stagingOrigin, noteID: id, name: store.displayName,
                           token: token) { revision, joined in
                sync.requireRevision(revision, noteID: id)
                if joined { sync.kick() }
            }
        }
        .onDisappear { sync.endLiveEditing(id) }
    }

    private func publishSelection(text: String, editing: Bool, selection: Range<Int>?) {
        guard editing, let selection, let note = store.note(id), let revision = note.revision,
              let range = LiveCursor.project(selection, from: text, to: note.sharedBody,
                                             collapseInsertedCaret: true) else {
            live.update(LivePresence(editing: editing))
            return
        }
        live.update(LivePresence(editing: true, range: LiveRange(revision: revision,
                                                                 start: range.lowerBound, end: range.upperBound)))
    }
}
