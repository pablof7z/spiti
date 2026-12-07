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

    private let sharingEnabled = true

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
            HouseholdNotesRoot(
                sync: sync,
                incomingURL: $incomingURL,
                changeFolder: changeFolder,
                join: { invite in try await join(invite, from: sync) },
                create: { name, displayName in
                    try createGroup(name: name, displayName: displayName)
                },
                unlink: { try await unlink(sync) }
            )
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

    private var storageDirectory: URL {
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

        return directory
    }

    private var selectionFile: URL {
        storageDirectory.appendingPathComponent("active-workspace")
    }

    private func workspaceDirectory(_ id: UUID) -> URL {
        storageDirectory.appendingPathComponent("workspaces", isDirectory: true)
            .appendingPathComponent(id.uuidString, isDirectory: true)
    }

    private func selectedDirectory() throws -> URL {
        do {
            let selection = try String(contentsOf: selectionFile, encoding: .utf8)
            guard let id = UUID(uuidString: selection) else { throw CocoaError(.fileReadCorruptFile) }
            return workspaceDirectory(id)
        } catch CocoaError.fileReadNoSuchFile {
            return storageDirectory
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
            activate(WorkspaceSyncCoordinator(store: store, sharingEnabled: sharingEnabled))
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
        activate(WorkspaceSyncCoordinator(store: store, sharingEnabled: sharingEnabled))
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
        let directory = try selectedDirectory()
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
                let sampleAssetPath = "assets/sample-kitchen.jpg"
                if let sampleJPEG = Self.makeSamplePhotoJPEG() {
                    try? store.saveAsset(path: sampleAssetPath, data: sampleJPEG)
                }
                let calendar = Calendar.current
                let tomorrow = NoteDocument.formatISODate(calendar.date(byAdding: .day, value: 1, to: Date()) ?? Date())
                let inThreeDays = NoteDocument.formatISODate(calendar.date(byAdding: .day, value: 3, to: Date()) ?? Date())

                store.edit("README.md", text: """
                Household Home
                Need to buy: #home
                - [ ] Shampoo
                - [ ] Flight ticket

                * item1
                * [Linked note](3.md)
                """)
                store.edit("3.md", text: """
                ---
                due: \(inThreeDays)
                ---
                Linked note
                Opens directly from README. #errands

                ![Kitchen renovation](assets/sample-kitchen.jpg)
                """)
                store.edit("crm/maria-garcia.md", text: """
                ---
                due: \(tomorrow)
                "phone": "+1-555-0142"
                "email": "maria@example.com"
                "role": "Plumber"
                ---
                # Maria Garcia

                Fixed the kitchen sink quickly. #plumber #home
                """)
                store.edit("crm/dr-patel.md", text: """
                ---
                "phone": "+1-555-0188"
                "role": "Pediatrician"
                ---
                # Dr. Patel

                Main clinic on Oak Ave. #doctor #family
                """)
            }
            return store
        }
        #endif
        return try WorkspaceStore(rootDirectory: directory, folder: folder)
    }

    private func activeWorkspace(_ coordinator: WorkspaceSyncCoordinator, id: UUID) throws {
        try Data(id.uuidString.utf8).write(to: selectionFile, options: [.atomic, .completeFileProtection])
        preferences.removeObject(forKey: bookmarkKey)
        activate(coordinator)
    }

    private func activate(_ coordinator: WorkspaceSyncCoordinator) {
        if case .ready(let previous) = loadState { previous.setActive(false) }
        #if DEBUG && targetEnvironment(simulator)
        if ProcessInfo.processInfo.environment["HOUSEHOLD_NOTES_UI_REVIEW_COLLABORATOR"] == "1" {
            let body = NoteDocument(coordinator.store.text(for: WorkspacePath.rootReadme)).body
            let ns = body as NSString
            let target = ns.range(of: "Flight ticket")
            let range = target.location != NSNotFound
                ? target.location..<NSMaxRange(target)
                : 0..<min(6, ns.length)
            coordinator.setReviewLivePresence(
                path: WorkspacePath.rootReadme,
                markers: [
                    LiveCollaboratorMarker(
                        endpoint: "review-marina",
                        name: "Marina",
                        editing: true,
                        range: range.upperBound..<range.upperBound,
                        showNameUntil: ContinuousClock().now + .seconds(30)
                    )
                ],
                highlights: [
                    AuthoredRange(author: "Marina", range: range)
                ]
            )
        }
        #endif
        loadState = .ready(coordinator)
        coordinator.setActive(phase == .active)
    }

    private func createGroup(name: String, displayName: String) throws {
        let id = UUID()
        let store = try WorkspaceStore(rootDirectory: workspaceDirectory(id))
        let coordinator = WorkspaceSyncCoordinator(store: store, sharingEnabled: sharingEnabled)
        try coordinator.createGroup(name: name, displayName: displayName)
        try activeWorkspace(coordinator, id: id)
    }

    private func join(_ invite: NotesInvite, from current: WorkspaceSyncCoordinator) async throws {
        let id = UUID()
        let store = try WorkspaceStore(rootDirectory: workspaceDirectory(id))
        let coordinator = WorkspaceSyncCoordinator(store: store, sharingEnabled: sharingEnabled)
        try await coordinator.enroll(invite)
        await current.stopSharing()
        do {
            try activeWorkspace(coordinator, id: id)
        } catch {
            current.setActive(phase == .active)
            throw error
        }
    }

    private func unlink(_ current: WorkspaceSyncCoordinator) async throws {
        let id = UUID()
        let store = try WorkspaceStore(rootDirectory: workspaceDirectory(id))
        await current.stopSharing()
        do {
            try current.store.copyNotesForOfflineUse(to: store)
            try activeWorkspace(WorkspaceSyncCoordinator(store: store, sharingEnabled: sharingEnabled), id: id)
        } catch {
            current.setActive(phase == .active)
            throw error
        }
    }

    #if DEBUG && targetEnvironment(simulator)
    private static func makeSamplePhotoJPEG() -> Data? {
        let size = CGSize(width: 640, height: 420)
        let renderer = UIGraphicsImageRenderer(size: size)
        let image = renderer.image { ctx in
            UIColor.systemTeal.withAlphaComponent(0.25).setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
            UIColor.systemTeal.setFill()
            UIBezierPath(roundedRect: CGRect(x: 48, y: 48, width: 544, height: 324), cornerRadius: 28).fill()
            let attrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 44, weight: .bold),
                .foregroundColor: UIColor.white,
            ]
            ("Kitchen Sample" as NSString).draw(at: CGPoint(x: 150, y: 180), withAttributes: attrs)
        }
        return WorkspaceMedia.prepareJPEGData(from: image)
    }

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
    let join: (NotesInvite) async throws -> Void
    let create: (String, String) throws -> Void
    let unlink: () async throws -> Void
    @State private var showingNewInvite = false
    @State private var joining = false
    @State private var message: String?

    var body: some View {
        WorkspaceRootView(
            store: sync.store,
            sync: sync,
            changeFolder: changeFolder,
            joinGroup: { showingNewInvite = true },
            createGroup: create,
            unlink: unlink
        )
        .sheet(isPresented: $showingNewInvite) {
            NavigationStack {
                inviteScreen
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

    private var inviteScreen: some View {
        InviteWelcomeView(accept: accept, onInvalidPaste: {
            message = "Clipboard doesn’t contain a Household Notes invite link."
        })
        .disabled(joining)
        .safeAreaInset(edge: .bottom) {
            if joining {
                ProgressView("Joining group…")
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
        guard !sync.isLinked else {
            message = "Unlink this iPhone in Settings before joining another group."
            return false
        }
        showingNewInvite = true
        joining = true
        Task {
            defer { joining = false }
            do {
                try await join(invite)
                showingNewInvite = false
            } catch WorkspaceError.InvalidInvite {
                message = "This invite is for a different workspace."
            } catch WorkspaceError.ApprovalRequired {
                message = "This invite may have been removed from the group. Try again when a group member is online."
            } catch {
                message = "Couldn’t reach a peer in this group. Try again when a member has Household Notes open."
            }
        }
        return true
    }
}

#if DEBUG && targetEnvironment(simulator)
private struct ReviewInviteWelcomeHost: View {
    var body: some View {
        NavigationStack {
            InviteWelcomeView(accept: { NotesInvite(url: $0) != nil })
        }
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
