import SwiftUI

private enum AppLoadState {
    case loading
    case ready(SyncCoordinator)
    case failed
}

#if DEBUG && targetEnvironment(simulator)
private enum UIReviewScenario: String {
    case inviteWelcome = "invite-welcome"
    case shareInvite = "share-invite"
    case saveFailure = "save-failure"
}

private final class SimulatedSaveFault {
    private var lastFailedDraft: String?
    private var recovered = false

    func write(_ data: Data, to url: URL) throws {
        if !recovered, let draft = firstNonEmptyDraft(in: data) {
            if draft == lastFailedDraft {
                recovered = true
            } else {
                lastFailedDraft = draft
                throw CocoaError(.fileWriteOutOfSpace)
            }
        }
        var directory = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var properties = URLResourceValues()
        properties.isExcludedFromBackup = true
        try directory.setResourceValues(properties)
        try data.write(to: url, options: [.atomic, .completeFileProtection])
    }

    private struct SavedCheckpoint: Decodable {
        struct SavedNote: Decodable {
            let draft: String
        }
        let notes: [UUID: SavedNote]
    }

    private func firstNonEmptyDraft(in data: Data) -> String? {
        guard let decoded = try? JSONDecoder().decode(SavedCheckpoint.self, from: data) else { return nil }
        return decoded.notes.values.first(where: { !$0.draft.isEmpty })?.draft
    }
}
#endif

@main
struct HouseholdNotesApp: App {
    @Environment(\.scenePhase) private var phase
    @State private var loadState: AppLoadState = .loading
    @State private var incomingURL: URL?
    private let credential = InstallationCredential()

    private var origin: URL? {
        #if HOUSEHOLD_STAGING
        NotesInvite.stagingOrigin
        #else
        nil
        #endif
    }

    #if DEBUG && targetEnvironment(simulator)
    private var reviewScenario: UIReviewScenario? {
        ProcessInfo.processInfo.environment["HOUSEHOLD_NOTES_UI_REVIEW_SCENARIO"]
            .flatMap(UIReviewScenario.init(rawValue:))
    }
    #endif

    var body: some Scene {
        WindowGroup {
            Group {
                #if DEBUG && targetEnvironment(simulator)
                if reviewScenario == .inviteWelcome {
                    ReviewInviteWelcomeHost()
                } else if reviewScenario == .shareInvite {
                    ReviewShareInviteHost()
                } else {
                    mainContent
                }
                #else
                mainContent
                #endif
            }
            .task {
                if case .loading = loadState { openNotes() }
            }
            .onOpenURL { incomingURL = $0 }
            .onChange(of: phase) { _, phase in
                if case .ready(let sync) = loadState {
                    sync.setActive(phase == .active)
                }
            }
        }
    }

    @ViewBuilder
    private var mainContent: some View {
        switch loadState {
        case .loading:
            ProgressView("Opening notes…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .ready(let sync):
            HouseholdNotesRoot(sync: sync, credential: credential,
                               inviteEnabled: origin != nil, incomingURL: $incomingURL)
        case .failed:
            ContentUnavailableView {
                Label("Notes unavailable", systemImage: "exclamationmark.triangle")
            } description: {
                Text("Couldn’t open local notes storage on this device.")
            } actions: {
                Button("Try again") {
                    loadState = .loading
                    openNotes()
                }
                .buttonStyle(.borderedProminent)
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
        let checkpointURL = directory.appendingPathComponent("notes.json")
        let store: NoteStore
        do {
            #if DEBUG && targetEnvironment(simulator)
            if reviewScenario == .saveFailure {
                let fault = SimulatedSaveFault()
                store = try NoteStore(read: {
                    do {
                        return try Data(contentsOf: checkpointURL)
                    } catch CocoaError.fileReadNoSuchFile {
                        return nil
                    }
                }, write: { data in
                    try fault.write(data, to: checkpointURL)
                })
            } else {
                store = try NoteStore(checkpointURL: checkpointURL)
            }
            #else
            store = try NoteStore(checkpointURL: checkpointURL)
            #endif
        } catch {
            loadState = .failed
            return
        }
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
        loadState = .ready(coordinator)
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
                InviteWelcomeView(rejected: hasCredential, accept: accept, onInvalidPaste: invalidPaste)
            } else {
                NotesView(store: sync.store, sync: sync, credential: credential, showsApproval: inviteEnabled,
                          reviewLive: reviewLive, reviewPeerCount: reviewPeerCount)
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

    private var reviewPeerCount: Int {
        #if DEBUG && targetEnvironment(simulator)
        Int(ProcessInfo.processInfo.environment["HOUSEHOLD_NOTES_UI_REVIEW_PEERS"] ?? "") ?? 1
        #else
        1
        #endif
    }

    private var needsInvite: Bool {
        inviteEnabled && (!hasCredential || sync.status == .approvalRequired)
    }

    private func invalidPaste() {
        message = "Clipboard doesn’t contain a Household Notes invite link. Copy an invite link and try again."
    }

    @discardableResult
    private func accept(_ url: URL) -> Bool {
        guard inviteEnabled, let invite = NotesInvite(url: url) else {
            message = "This code or link isn’t a Household Notes invite."
            return false
        }
        guard needsInvite else {
            message = "This device is already set up."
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

#if DEBUG && targetEnvironment(simulator)
private struct ReviewInviteWelcomeHost: View {
    @State private var message: String?

    var body: some View {
        InviteWelcomeView(rejected: false, accept: { url in
            if let invite = NotesInvite(url: url) {
                message = "Accepted invite for \(invite.name)."
                return true
            }
            message = "This code or link isn’t a Household Notes invite."
            return false
        }, onInvalidPaste: {
            message = "Clipboard doesn’t contain a Household Notes invite link. Copy an invite link and try again."
        })
        .alert("Household Notes invite", isPresented: Binding(
            get: { message != nil }, set: { if !$0 { message = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(message ?? "")
        }
    }
}

private struct ReviewShareInviteHost: View {
    private let syntheticToken = String(repeating: "A", count: 43)

    var body: some View {
        NavigationStack {
            ShareInviteView(credential: InstallationCredential(service: "HouseholdNotesUIReview.Synthetic"),
                            overrideToken: syntheticToken)
        }
    }
}
#endif
