import SwiftUI

@main
struct HouseholdNotesApp: App {
    @Environment(\.scenePhase) private var phase
    @State private var sync: SyncCoordinator?
    private let credential = InstallationCredential()

    private var origin: URL? {
        #if HOUSEHOLD_STAGING
        URL(string: "https://notes-staging.f7z.io")
        #else
        nil
        #endif
    }

    var body: some Scene {
        WindowGroup {
            Group {
                if let sync {
                    NotesView(store: sync.store, sync: sync, credential: credential, showsApproval: origin != nil)
                } else {
                    ContentUnavailableView("Notes unavailable", systemImage: "exclamationmark.triangle")
                }
            }
            .task {
                if sync == nil { openNotes() }
            }
            .onChange(of: phase) { _, phase in
                sync?.setActive(phase == .active)
            }
        }
    }

    private func openNotes() {
        let file = URL.applicationSupportDirectory
            .appendingPathComponent("HouseholdNotes", isDirectory: true)
            .appendingPathComponent("notes.json")
        guard let store = try? NoteStore(checkpointURL: file) else { return }
        let client = origin.map(SyncClient.init)
        let coordinator = SyncCoordinator(store: store, enabled: client != nil) { mutation in
            guard let client, let token = try credential.read() else { throw SyncFailure.approvalRequired }
            return try await client.exchange(mutation, token: token)
        }
        sync = coordinator
        coordinator.setActive(phase == .active)
    }
}
