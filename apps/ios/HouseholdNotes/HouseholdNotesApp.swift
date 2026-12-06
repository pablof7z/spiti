import NotesPeer
import SwiftUI

private enum AppLoadState {
    case loading
    case ready(WorkspaceSyncCoordinator)
    case failed
}

#if DEBUG && targetEnvironment(simulator)
private enum UIReviewScenario: String {
    case inviteWelcome = "invite-welcome"
    case shareInvite = "share-invite"
    case saveFailure = "save-failure"
    case sampleWorkspace = "sample-workspace"
}

private final class SimulatedWorkspaceSaveFault {
    private var lastFailedContent: String?
    private var recovered = false

    func check(_ text: String) throws {
        guard !recovered, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        if text == lastFailedContent {
            recovered = true
        } else {
            lastFailedContent = text
            throw CocoaError(.fileWriteOutOfSpace)
        }
    }
}
#endif

@main
struct HouseholdNotesApp: App {
    @Environment(\.scenePhase) private var phase
    @State private var loadState: AppLoadState = .loading
    @State private var incomingURL: URL?
    @State private var folderError: String?
    private let bookmarkKey = "notes-folder-bookmark"

    private var preferences: UserDefaults {
        #if DEBUG && targetEnvironment(simulator)
        if let id = ProcessInfo.processInfo.environment["HOUSEHOLD_NOTES_UI_REVIEW_ID"],
           let defaults = UserDefaults(suiteName: "HouseholdNotesUIReview.\(id)") {
            return defaults
        }
        #endif
        return .standard
    }

    private var sharingEnabled: Bool {
        #if HOUSEHOLD_STAGING
        true
        #elseif DEBUG && targetEnvironment(simulator)
        ProcessInfo.processInfo.environment["HOUSEHOLD_NOTES_PEER_REVIEW"] == "1"
        #else
        false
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
                    if phase == .active { sync.store.refreshFolder() }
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
            HouseholdNotesRoot(sync: sync, incomingURL: $incomingURL, changeFolder: changeFolder)
                .id(ObjectIdentifier(sync))
        case .failed:
            let hasFolder = preferences.data(forKey: bookmarkKey) != nil
            ContentUnavailableView {
                Label(hasFolder ? "Notes folder unavailable" : "Notes unavailable",
                      systemImage: "exclamationmark.triangle")
            } description: {
                Text(folderError ?? (hasFolder
                    ? "Reconnect the folder or choose another one."
                    : "Couldn’t open local notes storage on this device."))
            } actions: {
                Button("Try again", action: openNotes)
                    .buttonStyle(.borderedProminent)
                ChooseNotesFolderButton { result in
                    recoverFolder(result)
                }
                if hasFolder {
                    Button("Use app storage") { recoverFolder(.success(nil)) }
                }
            }
        }
    }

    private func openNotes() {
        folderError = nil
        do {
            let data = preferences.data(forKey: bookmarkKey)
            var stale = false
            let folder = try data.map {
                let url = try URL(resolvingBookmarkData: $0, options: [.withoutUI],
                                  relativeTo: nil, bookmarkDataIsStale: &stale)
                return try NotesFolder(url: url)
            }
            let store = try makeStore(folder: folder)
            if stale, let folder, let updated = try? folder.bookmark() {
                preferences.set(updated, forKey: bookmarkKey)
            }
            show(store)
        } catch {
            loadState = .failed
        }
    }

    private func changeFolder(_ url: URL?) throws {
        if case .ready(let sync) = loadState, sync.store.hasUnsavedDrafts {
            throw NotesFolderError.unsavedDraft
        }
        let folder = try url.map { try NotesFolder(url: $0) }
        let bookmark = try folder?.bookmark()
        let store = try makeStore(folder: folder)
        preferences.set(bookmark, forKey: bookmarkKey)
        show(store)
    }

    private func recoverFolder(_ result: Result<URL?, Error>) {
        do {
            try changeFolder(result.get())
        } catch {
            folderError = (error as? NotesFolderError)?.errorDescription
                ?? NotesFolderError.unavailable.errorDescription
        }
    }

    private func makeStore(folder: NotesFolder?) throws -> WorkspaceStore {
        var directory = URL.applicationSupportDirectory
            .appendingPathComponent("HouseholdNotesPeer", isDirectory: true)
        #if DEBUG && targetEnvironment(simulator)
        if let value = ProcessInfo.processInfo.environment["HOUSEHOLD_NOTES_UI_REVIEW_ID"],
           let reviewID = UUID(uuidString: value) {
            directory = URL.temporaryDirectory
                .appendingPathComponent("HouseholdNotesUIReview", isDirectory: true)
                .appendingPathComponent(reviewID.uuidString, isDirectory: true)
        }
        #endif

        #if DEBUG && targetEnvironment(simulator)
        if folder == nil {
            let store: WorkspaceStore
            if reviewScenario == .saveFailure {
                let fault = SimulatedWorkspaceSaveFault()
                store = try WorkspaceStore(rootDirectory: directory, beforeSave: fault.check)
            } else {
                store = try WorkspaceStore(rootDirectory: directory)
            }
            if ProcessInfo.processInfo.environment["HOUSEHOLD_NOTES_UI_REVIEW_ROSTER"] == "1" {
                store.setReviewRoster(Self.reviewRoster)
            }
            if reviewScenario == .sampleWorkspace, store.paths.isEmpty {
                store.edit("README.md", text: """
                Household Home
                Need to buy:
                - [ ] Shampoo
                - [ ] Flight ticket

                * project1
                * project2
                """)
                store.edit("3.md", text: "Loose note dropped in folder\nAppears automatically below README.")
            }
            return store
        }
        #endif
        return try WorkspaceStore(rootDirectory: directory, folder: folder)
    }

    private func show(_ store: WorkspaceStore) {
        if case .ready(let previous) = loadState { previous.setActive(false) }
        let coordinator = WorkspaceSyncCoordinator(store: store, sharingEnabled: sharingEnabled)
        loadState = .ready(coordinator)
        coordinator.setActive(phase == .active)
    }

    #if DEBUG && targetEnvironment(simulator)
    private static let reviewRoster: HouseholdRoster = {
        let kitchen = UUID(uuidString: "11111111-1111-1111-1111-111111111111")!
        let garden = UUID(uuidString: "22222222-2222-2222-2222-222222222222")!
        return HouseholdRoster(currentMemberID: kitchen, members: [
            HouseholdMember(id: kitchen, name: "Alex", detail: "Kitchen", active: true),
            HouseholdMember(id: garden, name: "Alex", detail: "Garden", active: true),
        ])
    }()
    #endif
}

private struct HouseholdNotesRoot: View {
    @ObservedObject var sync: WorkspaceSyncCoordinator
    @Binding var incomingURL: URL?
    let changeFolder: (URL?) throws -> Void
    @State private var needsFirstInvite = true
    @State private var showingNewInvite = false
    @State private var joining = false
    @State private var message: String?

    var body: some View {
        Group {
            if sync.sharingEnabled && needsFirstInvite {
                inviteScreen(rejected: false)
            } else {
                WorkspaceRootView(store: sync.store, sync: sync, changeFolder: changeFolder) {
                    showingNewInvite = true
                }
            }
        }
        .onAppear { needsFirstInvite = sync.store.roster?.currentMember == nil }
        .sheet(isPresented: $showingNewInvite) {
            NavigationStack {
                inviteScreen(rejected: true)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Cancel") { showingNewInvite = false }
                                .disabled(joining)
                        }
                    }
            }
            .interactiveDismissDisabled(joining)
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

    private func inviteScreen(rejected: Bool) -> some View {
        InviteWelcomeView(rejected: rejected, accept: accept, onInvalidPaste: {
            message = "Clipboard doesn’t contain a Household Notes invite link."
        })
        .disabled(joining)
        .safeAreaInset(edge: .bottom) {
            if joining {
                ProgressView("Joining household…")
                    .padding()
            }
        }
    }

    @discardableResult
    private func accept(_ url: URL) -> Bool {
        guard !joining else { return false }
        guard sync.sharingEnabled, let invite = NotesInvite(url: url) else {
            message = "This code or link isn’t a Household Notes invite."
            return false
        }
        guard needsFirstInvite || sync.status == .approvalRequired else {
            message = "This device is already set up."
            return false
        }
        joining = true
        Task {
            defer { joining = false }
            do {
                try await sync.enroll(invite)
                needsFirstInvite = false
                showingNewInvite = false
            } catch WorkspaceError.InvalidInvite {
                message = "This invite is for a different workspace."
            } catch WorkspaceError.ApprovalRequired {
                message = "This invite may have expired or already been used. Ask for a new invite."
            } catch {
                message = "Couldn’t reach the household. Check your connection and open the invite again."
            }
        }
        return true
    }
}

#if DEBUG && targetEnvironment(simulator)
private struct ReviewInviteWelcomeHost: View {
    var body: some View {
        InviteWelcomeView(rejected: false, accept: { NotesInvite(url: $0) != nil })
    }
}

private struct ReviewShareInviteHost: View {
    var body: some View {
        NavigationStack {
            ShareInviteView(issue: { _ in try NotesInvite(token: "synthetic-peer-invite").link })
        }
    }
}
#endif
