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

    func write(_ data: Data, to url: URL) throws {
        if url.pathExtension == "md", !recovered,
           let text = String(data: data, encoding: .utf8),
           !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            if text == lastFailedContent {
                recovered = true
            } else {
                lastFailedContent = text
                throw CocoaError(.fileWriteOutOfSpace)
            }
        }
        var directory = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var properties = URLResourceValues()
        properties.isExcludedFromBackup = true
        try? directory.setResourceValues(properties)
        try data.write(to: url, options: [.atomic, .completeFileProtection])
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
            .appendingPathComponent("HouseholdNotesWorkspace", isDirectory: true)
        #if DEBUG && targetEnvironment(simulator)
        if let value = ProcessInfo.processInfo.environment["HOUSEHOLD_NOTES_UI_REVIEW_ID"],
           let reviewID = UUID(uuidString: value) {
            directory = URL.temporaryDirectory
                .appendingPathComponent("HouseholdNotesUIReview", isDirectory: true)
                .appendingPathComponent(reviewID.uuidString, isDirectory: true)
        }
        #endif

        let store: WorkspaceStore
        do {
            #if DEBUG && targetEnvironment(simulator)
            if reviewScenario == .saveFailure {
                let fault = SimulatedWorkspaceSaveFault()
                store = try WorkspaceStore(rootDirectory: directory) { data, url in
                    try fault.write(data, to: url)
                }
            } else {
                store = try WorkspaceStore(rootDirectory: directory)
            }
            if ProcessInfo.processInfo.environment["HOUSEHOLD_NOTES_UI_REVIEW_ROSTER"] == "1" {
                store.setRoster(Self.reviewRoster)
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
            #else
            store = try WorkspaceStore(rootDirectory: directory)
            #endif
        } catch {
            loadState = .failed
            return
        }

        let coordinator = WorkspaceSyncCoordinator(store: store, origin: origin, credential: credential)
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
    let credential: InstallationCredential
    let inviteEnabled: Bool
    @Binding var incomingURL: URL?
    @State private var hasCredential: Bool
    @State private var message: String?

    init(sync: WorkspaceSyncCoordinator, credential: InstallationCredential, inviteEnabled: Bool,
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
                WorkspaceRootView(store: sync.store, sync: sync, credential: credential, showsApproval: inviteEnabled)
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
