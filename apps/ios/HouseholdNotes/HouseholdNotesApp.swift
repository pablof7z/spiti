import SwiftUI

@main
struct HouseholdNotesApp: App {
    @Environment(\.scenePhase) private var phase
    @State private var sync: SyncCoordinator?
    @State private var incomingURL: URL?
    private let credential = InstallationCredential()

    private var origin: URL? {
        #if HOUSEHOLD_STAGING
        NotesInvite.stagingOrigin
        #else
        nil
        #endif
    }

    var body: some Scene {
        WindowGroup {
            Group {
                if let sync {
                    HouseholdNotesRoot(sync: sync, credential: credential,
                                       inviteEnabled: origin != nil, incomingURL: $incomingURL)
                } else {
                    ContentUnavailableView("Notes unavailable", systemImage: "exclamationmark.triangle")
                }
            }
            .task {
                if sync == nil { openNotes() }
            }
            .onOpenURL { incomingURL = $0 }
            .onChange(of: phase) { _, phase in
                sync?.setActive(phase == .active)
            }
        }
    }

    private func openNotes() {
        var directory = URL.applicationSupportDirectory
            .appendingPathComponent("HouseholdNotes", isDirectory: true)
        #if DEBUG && targetEnvironment(simulator)
        if let value = ProcessInfo.processInfo.environment["HOUSEHOLD_NOTES_UI_REVIEW_ID"],
           let reviewID = UUID(uuidString: value) {
            directory = URL.temporaryDirectory
                .appendingPathComponent("HouseholdNotesUIReview", isDirectory: true)
                .appendingPathComponent(reviewID.uuidString, isDirectory: true)
        }
        #endif
        guard let store = try? NoteStore(checkpointURL: directory.appendingPathComponent("notes.json")) else { return }
        #if DEBUG && targetEnvironment(simulator)
        if ProcessInfo.processInfo.environment["HOUSEHOLD_NOTES_UI_REVIEW_ROSTER"] == "1",
           ProcessInfo.processInfo.environment["HOUSEHOLD_NOTES_UI_REVIEW_ID"].flatMap(UUID.init(uuidString:)) != nil {
            let alex = HouseholdMember(id: UUID(uuidString: "17A2429F-A460-4EF9-9908-AAF1EE86B6D1")!,
                                       name: "Alex", detail: "Kitchen", active: true)
            let otherAlex = HouseholdMember(id: UUID(uuidString: "8777C45D-ECE7-4499-ABDD-25642FBE89FD")!,
                                            name: "Alex", detail: "Garden", active: true)
            let roster = HouseholdRoster(currentMemberID: alex.id, members: [alex, otherAlex])
            try? store.apply(Exchange(receipt: nil, notes: [], roster: roster), confirming: nil)
        }
        #endif
        let client = origin.map(SyncClient.init)
        let coordinator = SyncCoordinator(store: store, enabled: client != nil) { mutation, liveWriteID in
            guard let client, let token = try credential.read() else { throw SyncFailure.approvalRequired }
            return try await client.exchange(mutation, token: token, liveWriteID: liveWriteID)
        }
        sync = coordinator
        coordinator.setActive(phase == .active)
    }
}

private struct HouseholdNotesRoot: View {
    @ObservedObject var sync: SyncCoordinator
    let credential: InstallationCredential
    let inviteEnabled: Bool
    @Binding var incomingURL: URL?
    @State private var hasCredential: Bool
    @State private var message: String?

    init(sync: SyncCoordinator, credential: InstallationCredential, inviteEnabled: Bool,
         incomingURL: Binding<URL?>) {
        self.sync = sync
        self.credential = credential
        self.inviteEnabled = inviteEnabled
        _incomingURL = incomingURL
        _hasCredential = State(initialValue: inviteEnabled && (try? credential.read()) != nil)
    }

    var body: some View {
        Group {
            if needsInvite {
                InviteWelcomeView(rejected: hasCredential, accept: accept)
            } else {
                NotesView(store: sync.store, sync: sync, credential: credential, showsApproval: inviteEnabled,
                          reviewLive: reviewLive)
            }
        }
        .onChange(of: incomingURL, initial: true) { _, url in
            guard let url else { return }
            incomingURL = nil
            _ = accept(url)
        }
        .alert("Household Notes invite", isPresented: Binding(
            get: { message != nil }, set: { if !$0 { message = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(message ?? "")
        }
    }

    private var reviewLive: Bool {
        #if DEBUG && targetEnvironment(simulator)
        ProcessInfo.processInfo.environment["HOUSEHOLD_NOTES_UI_REVIEW_LIVE"] == "1"
        #else
        false
        #endif
    }

    private var needsInvite: Bool {
        inviteEnabled && (!hasCredential || sync.status == .approvalRequired)
    }

    @discardableResult
    private func accept(_ url: URL) -> Bool {
        guard inviteEnabled, let invite = NotesInvite(url: url) else {
            message = "This code or link isn’t a Household Notes invite."
            return false
        }
        guard needsInvite else {
            message = "This iPhone is already set up."
            return false
        }
        do {
            try sync.store.setDisplayName(invite.name, replacingCredential: true)
            try credential.save(invite.credential)
            hasCredential = true
            sync.credentialChanged()
            return true
        } catch {
            message = "Couldn’t save the invite. Try opening it again."
            return false
        }
    }
}
