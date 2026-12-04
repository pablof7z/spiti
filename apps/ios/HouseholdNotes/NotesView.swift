import SwiftUI

struct NotesView: View {
    @ObservedObject var store: NoteStore
    @ObservedObject var sync: SyncCoordinator
    let credential: InstallationCredential
    let showsApproval: Bool
    @State private var path: [UUID] = []
    @State private var settings = false
    @State private var reviewNote: UUID?

    var body: some View {
        NavigationStack(path: $path) {
            List(store.notes) { note in
                NavigationLink(value: note.id) {
                    VStack(alignment: .leading) {
                        Text(store.text(for: note.id).split(whereSeparator: \.isNewline).first.map(String.init) ?? "Untitled")
                            .lineLimit(1)
                        if !note.reviews.isEmpty {
                            Label("Review edits", systemImage: "exclamationmark.bubble")
                                .font(.caption).foregroundStyle(.secondary)
                        } else if note.pending && showsApproval {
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
                VStack(spacing: 0) {
                    if store.didFailSave(id) {
                        Button("Couldn't save. Retry") { store.retrySave(id) }.padding()
                    }
                    if let note = store.note(id), !note.reviews.isEmpty {
                        Button("Review edits") { reviewNote = id }.padding()
                    }
                    TextEditor(text: Binding(get: { store.text(for: id) }, set: { store.edit(id, text: $0) }))
                        .accessibilityLabel("Note text")
                        .padding(.horizontal)
                }
                .navigationTitle("Note")
                .navigationBarTitleDisplayMode(.inline)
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
            SettingsView(store: store, sync: sync, credential: credential, showsApproval: showsApproval)
        }
        .sheet(isPresented: Binding(get: { reviewNote != nil }, set: { if !$0 { reviewNote = nil } })) {
            if let id = reviewNote { ReviewView(store: store, noteID: id) }
        }
    }
}
