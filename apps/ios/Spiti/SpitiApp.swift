import NotesPeer
import SwiftUI

private enum AppLoadState {
    case loading
    case ready(WorkspaceSyncCoordinator)
    case failed
}

#if DEBUG && (targetEnvironment(simulator) || targetEnvironment(macCatalyst))
private enum UIReviewScenario: String {
    case inviteWelcome = "invite-welcome"
    case shareInvite = "share-invite"
    case saveFailure = "save-failure"
    case sampleWorkspace = "sample-workspace"
    case sidebarShowcase = "sidebar-showcase"
    case onboarding = "onboarding"
    case linkedSettings = "linked-settings"
    case todosShowcase = "todos-showcase"
    case fileCardsShowcase = "file-cards-showcase"
    case unifiedHomeShowcase = "unified-home-showcase"
    case changesShowcase = "changes-showcase"
    case calendarShowcase = "calendar-showcase"
    case noteImageDisplay = "note-image-display"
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
struct SpitiApp: App {
    @Environment(\.scenePhase) private var phase
    @State private var loadState: AppLoadState = .loading
    @State private var incomingURL: URL?
    @State private var folderError: String?
    private let bookmarkKey = "notes-folder-bookmark"

    private var preferences: UserDefaults {
        #if DEBUG && (targetEnvironment(simulator) || targetEnvironment(macCatalyst))
        if let id = ProcessInfo.processInfo.environment["SPITI_UI_REVIEW_ID"],
           let defaults = UserDefaults(suiteName: "SpitiUIReview.\(id)") {
            return defaults
        }
        #endif
        return .standard
    }

    private let sharingEnabled = true

    #if DEBUG && (targetEnvironment(simulator) || targetEnvironment(macCatalyst))
    private var reviewScenario: UIReviewScenario? {
        ProcessInfo.processInfo.environment["SPITI_UI_REVIEW_SCENARIO"]
            .flatMap(UIReviewScenario.init(rawValue:))
    }
    #endif

    var body: some Scene {
        WindowGroup {
            Group {
                #if DEBUG && (targetEnvironment(simulator) || targetEnvironment(macCatalyst))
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
        #if targetEnvironment(macCatalyst)
        .defaultSize(width: 1080, height: 740)
        #endif
        .commands {
            SpitiCommands()
        }
    }

    @ViewBuilder
    private var mainContent: some View {
        switch loadState {
        case .loading:
            ProgressView("Opening notes…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .ready(let sync):
            SpitiRoot(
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
                if DevicePlatform.isMac {
                    ChooseNotesFolderButton { result in
                        recoverFolder(result)
                    }
                }
                if hasFolder {
                    Button("Use app storage") { recoverFolder(.success(nil)) }
                }
            }
        }
    }

    private var storageDirectory: URL {
        var directory = URL.applicationSupportDirectory
            .appendingPathComponent("Spiti", isDirectory: true)
        #if DEBUG && (targetEnvironment(simulator) || targetEnvironment(macCatalyst))
        if let value = ProcessInfo.processInfo.environment["SPITI_UI_REVIEW_ID"],
           let reviewID = UUID(uuidString: value) {
            directory = URL.temporaryDirectory
                .appendingPathComponent("SpitiUIReview", isDirectory: true)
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
        #if DEBUG && (targetEnvironment(simulator) || targetEnvironment(macCatalyst))
        if folder == nil {
            let store: WorkspaceStore
            if reviewScenario == .saveFailure {
                let fault = SimulatedWorkspaceSaveFault()
                store = try WorkspaceStore(rootDirectory: directory, beforeSave: fault.check)
            } else {
                store = try WorkspaceStore(rootDirectory: directory)
            }
            if let scenario = reviewScenario,
               scenario == .sampleWorkspace
                || scenario == .sidebarShowcase
                || scenario == .saveFailure
                || scenario == .linkedSettings
                || scenario == .todosShowcase
                || scenario == .fileCardsShowcase
                || scenario == .unifiedHomeShowcase
                || scenario == .changesShowcase
                || scenario == .calendarShowcase
                || scenario == .noteImageDisplay,
               store.groupName == nil,
               let notes = store.notes {
                try? store.setDisplayName("Alex")
                try? notes.createGroup(name: "Household", displayName: "Alex", localFixture: true)
                if scenario == .linkedSettings {
                    _ = try? notes.issueInvite(name: "Casey")
                }
                try? store.reload()
            }
            if ProcessInfo.processInfo.environment["SPITI_UI_REVIEW_ROSTER"] == "1" {
                store.setReviewRoster(Self.reviewRoster)
            }
            if reviewScenario == .todosShowcase, store.paths.isEmpty {
                let calendar = Calendar.current
                let now = Date()
                let tomorrow = NoteDocument.formatISODate(calendar.date(byAdding: .day, value: 1, to: now) ?? now)
                let yesterday = NoteDocument.formatISODate(calendar.date(byAdding: .day, value: -1, to: now) ?? now)

                store.edit("README.md", text: """
                ---
                icon: "🏡"
                ---
                # Household Home
                Weekly checklist #home
                [[todo:|Open TODO view]]
                [[todo:path=^/projects/kitchen,status=blocked|Blocked Kitchen Todos]]
                - [ ] Book summer ferry
                - [x] Pay electricity bill
                ```
                - [ ] Ignore code block item
                ```
                """)
                store.edit("projects/kitchen.md", text: """
                ---
                due: \(yesterday)
                "status": "blocked"
                ---
                # Kitchen Remodel
                Renovation list #home
                - [ ] Confirm tile delivery
                - [ ] Pick up grout #errands
                """)
                store.edit("crm/maria-garcia.md", text: """
                ---
                due: \(tomorrow)
                "phone": "+1-555-0142"
                "role": "Plumber"
                ---
                # Maria Garcia
                Sink follow-up #plumber
                - [ ] Send sink photo
                """)

                // Distinct recency timestamps: Maria (newest) > README (middle) > Kitchen (oldest)
                store.setReviewModifiedAt(now.addingTimeInterval(-3600 * 48), for: "projects/kitchen.md")
                store.setReviewModifiedAt(now.addingTimeInterval(-3600 * 6), for: "README.md")
                store.setReviewModifiedAt(now.addingTimeInterval(-120), for: "crm/maria-garcia.md")
            }
            if reviewScenario == .sidebarShowcase, store.paths.isEmpty {
                let calendar = Calendar.current
                let tomorrow = NoteDocument.formatISODate(calendar.date(byAdding: .day, value: 1, to: Date()) ?? Date())
                store.edit("README.md", text: """
                Household Home
                Welcome to Spiti+ on Mac. #home
                - [ ] Book summer ferry
                - [ ] Review kitchen quote
                """)
                store.edit("projects/README.md", text: """
                # Projects
                Active household projects. #projects
                """)
                store.edit("projects/project-1.md", text: """
                ---
                due: \(tomorrow)
                ---
                # Project 1
                Kitchen renovation timeline and budget notes. #home
                - [ ] Confirm tile delivery
                - [ ] Call Maria
                """)
                store.edit("something-else.md", text: """
                # Something else
                Parent note with nested companion sub-notes.
                """)
                store.edit("something-else/child-1.md", text: """
                # Child 1
                First-level child note.
                """)
                store.edit("something-else/child-1/child-1-1.md", text: """
                # Child 1.1
                Deep nested child note in the sidebar tree.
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
            }
            if reviewScenario == .noteImageDisplay, store.paths.isEmpty {
                for (name, size) in [("tall", CGSize(width: 320, height: 560)), ("wide", CGSize(width: 480, height: 120))] {
                    if let data = Self.makeEdgeMarkedPhotoJPEG(size: size) {
                        try? store.saveAsset(path: "assets/\(name).jpg", data: data)
                    }
                }
                store.edit("README.md", text: """
                # Photo review

                ![Tall photo](assets/tall.jpg)

                After the tall photo

                ![Wide photo](assets/wide.jpg)

                ![Missing photo](assets/missing.jpg)
                """)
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
            if reviewScenario == .fileCardsShowcase, store.paths.isEmpty {
                let calendar = Calendar.current
                let now = Date()
                let inTenDays = NoteDocument.formatISODate(calendar.date(byAdding: .day, value: 10, to: now) ?? now)

                store.edit("README.md", text: """
                # Household
                - [Deliveries and errands](deliveries-and-errands.md) · current pickups and shopping

                Use Contacts for the people connected to these notes.
                """)
                store.edit("family.md", text: """
                # Family
                Alana
                - [Buy a white dress for the play.](family/buy-a-white-dress.md)
                #family
                """)
                store.edit("move-to-platy-gialos.md", text: """
                ---
                due: \(inTenDays)
                ---
                # Move to Platy Gialos
                Move date: **January 15, 2027**. #move
                [Pantelis](crm/pantelis.md) offered to help with the van.
                """)
                store.edit("deliveries-and-errands.md", text: """
                # Deliveries and errands
                - [ ] Ask _Eleni_ about `package` at [Post Office](https://example.com)
                - See [crm/pantelis.md] for gate code
                #errands
                """)
                store.edit("crm/pantelis.md", text: """
                ---
                "role": "Mover"
                ---
                # Pantelis
                Has a cargo van available on weekends.
                """)

                store.setReviewModifiedAt(now.addingTimeInterval(-3600), for: "deliveries-and-errands.md")
                store.setReviewModifiedAt(now.addingTimeInterval(-1800), for: "move-to-platy-gialos.md")
                store.setReviewModifiedAt(now.addingTimeInterval(-20), for: "family.md")
            }
            if reviewScenario == .unifiedHomeShowcase, store.paths.isEmpty {
                let calendar = Calendar.current
                let now = Date()
                let tomorrow = NoteDocument.formatISODate(calendar.date(byAdding: .day, value: 1, to: now) ?? now)
                let inThreeDays = NoteDocument.formatISODate(calendar.date(byAdding: .day, value: 3, to: now) ?? now)

                store.edit("README.md", text: """
                # Household Home
                Quick hub #home
                [[todo:|Open TODO view]]
                * [Linked note](3.md)

                ```pinned
                ```

                ```recent
                limit: 5
                ```

                ```due
                days: 7
                ```
                """)
                store.edit("3.md", text: """
                ---
                due: \(inThreeDays)
                ---
                # Linked note
                Opens directly from README. #errands
                """)
                store.edit("projects/project1.md", text: """
                ---
                "status": "blocked"
                ---
                # Project 1
                [[todo:path=^/projects/project1,status=blocked|Blocked TODO items]]
                - [ ] Waiting on permit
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

                store.setReviewModifiedAt(now.addingTimeInterval(-3600), for: "3.md")
                store.setReviewModifiedAt(now.addingTimeInterval(-600), for: "projects/project1.md")
                store.setReviewModifiedAt(now.addingTimeInterval(-60), for: "crm/maria-garcia.md")
            }
            if reviewScenario == .calendarShowcase, store.paths.isEmpty {
                let calendar = Calendar.current
                let now = Date()
                let todayISO = NoteDocument.formatISODate(now, calendar: calendar)
                let yesterdayISO = NoteDocument.formatISODate(calendar.date(byAdding: .day, value: -1, to: now) ?? now, calendar: calendar)
                let tomorrowISO = NoteDocument.formatISODate(calendar.date(byAdding: .day, value: 1, to: now) ?? now, calendar: calendar)
                let inThreeDaysISO = NoteDocument.formatISODate(calendar.date(byAdding: .day, value: 3, to: now) ?? now, calendar: calendar)

                store.edit("README.md", text: """
                # Household Home
                [[calendar:|Open Calendar]] · [[todo:|Open Todos]]
                """)
                store.edit("events/family-dinner.md", text: """
                ---
                date: \(todayISO)
                icon: "🍝"
                ---
                # Family Dinner
                Cooking pasta together #family
                """)
                store.edit("meetings/plumber-visit.md", text: """
                ---
                date-range: \(todayISO) 10:00 to \(todayISO) 11:30
                ---
                # Plumber Visit
                Check kitchen faucet #home
                """)
                store.edit("bills/water-bill.md", text: """
                ---
                due: \(yesterdayISO)
                ---
                # Water Bill
                Pay utility invoice #bills
                """)
                store.edit("trips/island-weekend.md", text: """
                ---
                date-range: \(tomorrowISO) to \(inThreeDaysISO)
                icon: "⛴️"
                ---
                # Island Weekend
                Ferry and cabin stay #travel #family
                """)
                store.edit("crm/maria-garcia.md", text: """
                ---
                due: \(todayISO)
                "role": "Plumber"
                ---
                # Maria Garcia
                Confirm faucet gasket #home
                """)
            }
            if reviewScenario == .changesShowcase, store.paths.isEmpty {
                let now = Date()
                let v1 = """
                ---
                icon: "🏡"
                ---
                # Household Home
                Weekly household checklist #home
                - [ ] Book summer ferry
                - [ ] Pay electricity bill
                - [ ] Call Maria about the kitchen sink
                """
                let v2 = """
                ---
                icon: "🏡"
                ---
                # Household Home
                Weekly household checklist #home
                - [x] Book summer ferry
                - [ ] Pay electricity bill
                - [ ] Call Maria about the kitchen sink
                - [ ] Pick up extra coffee beans
                """
                let v3 = """
                ---
                icon: "🏡"
                ---
                # Household Home
                Weekly household checklist #home
                - [x] Book summer ferry
                - [x] Pay electricity bill
                - [ ] Confirm Maria for Thursday at 10am
                - [ ] Pick up extra coffee beans
                """
                store.edit("README.md", text: v3)
                let alexID = UUID(uuidString: "11111111-1111-1111-1111-111111111111")!
                let caseyID = UUID(uuidString: "33333333-3333-3333-3333-333333333333")!
                store.setReviewChanges([
                    NoteChangeEntry(
                        id: "rev-3",
                        timestamp: now.addingTimeInterval(-60 * 18),
                        authorID: caseyID,
                        authorName: "Casey",
                        isLocalDevice: false,
                        isFolderSync: false,
                        isRestore: false,
                        isCurrent: true,
                        markdown: v3,
                        previousMarkdown: v2,
                        addedLines: 2,
                        removedLines: 2
                    ),
                    NoteChangeEntry(
                        id: "rev-2",
                        timestamp: now.addingTimeInterval(-60 * 60 * 3),
                        authorID: alexID,
                        authorName: "Alex",
                        isLocalDevice: true,
                        isFolderSync: false,
                        isRestore: false,
                        isCurrent: false,
                        markdown: v2,
                        previousMarkdown: v1,
                        addedLines: 2,
                        removedLines: 1
                    ),
                    NoteChangeEntry(
                        id: "rev-1",
                        timestamp: now.addingTimeInterval(-60 * 60 * 28),
                        authorID: nil,
                        authorName: "Folder sync",
                        isLocalDevice: false,
                        isFolderSync: true,
                        isRestore: false,
                        isCurrent: false,
                        markdown: v1,
                        previousMarkdown: nil,
                        addedLines: 8,
                        removedLines: 0
                    ),
                ], for: "README.md")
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
        #if DEBUG && (targetEnvironment(simulator) || targetEnvironment(macCatalyst))
        if ProcessInfo.processInfo.environment["SPITI_UI_REVIEW_COLLABORATOR"] == "1" {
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
        store.seedStarterHomeIfEmpty(groupName: name)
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

    #if DEBUG && (targetEnvironment(simulator) || targetEnvironment(macCatalyst))
    private static func makeEdgeMarkedPhotoJPEG(size: CGSize) -> Data? {
        let image = UIGraphicsImageRenderer(size: size).image { context in
            UIColor(white: 0.94, alpha: 1).setFill()
            context.fill(CGRect(origin: .zero, size: size))
            let attributes: [NSAttributedString.Key: Any] = [
                .font: UIFont.boldSystemFont(ofSize: 24),
                .foregroundColor: UIColor.black,
            ]
            for (text, color, y) in [("Top edge", UIColor.systemYellow, CGFloat.zero),
                                     ("Bottom edge", UIColor.systemMint, size.height - 44)] {
                color.setFill()
                context.fill(CGRect(x: 0, y: y, width: size.width, height: 44))
                (text as NSString).draw(at: CGPoint(x: 12, y: y + 7), withAttributes: attributes)
            }
        }
        return WorkspaceMedia.prepareJPEGData(from: image)
    }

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

private struct SpitiRoot: View {
    @ObservedObject var sync: WorkspaceSyncCoordinator
    @Binding var incomingURL: URL?
    let changeFolder: (URL?) throws -> Void
    let join: (NotesInvite) async throws -> Void
    let create: (String, String) throws -> Void
    let unlink: () async throws -> Void
    @State private var joining = false
    @State private var message: String?

    private var needsOnboarding: Bool {
        sync.sharingEnabled && !sync.isLinked && sync.store.folder == nil
    }

    var body: some View {
        Group {
            if needsOnboarding {
                OnboardingView(
                    defaultDisplayName: sync.store.displayName,
                    joining: joining,
                    acceptInvite: accept,
                    onInvalidPaste: {
                        message = "Clipboard doesn’t contain a Spiti+ invite link."
                    },
                    createGroup: create,
                    openLocalFolder: DevicePlatform.isMac ? openLocalFolder : nil
                )
            } else {
                WorkspaceRootView(
                    store: sync.store,
                    sync: sync,
                    changeFolder: changeFolder,
                    unlink: unlink
                )
            }
        }
        .onChange(of: incomingURL, initial: true) { _, url in
            guard let url else { return }
            incomingURL = nil
            _ = accept(url)
        }
        .alert("Spiti+ invite", isPresented: Binding(
            get: { message != nil }, set: { if !$0 { message = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(message ?? "")
        }
    }

    private func openLocalFolder(_ result: Result<URL?, Error>) {
        do {
            try changeFolder(result.get())
        } catch {
            message = (error as? NotesFolderError)?.errorDescription
                ?? NotesFolderError.unavailable.errorDescription
        }
    }

    @discardableResult
    private func accept(_ url: URL) -> Bool {
        guard !joining else { return false }
        guard sync.sharingEnabled, let invite = NotesInvite(url: url) else {
            message = "This code or link isn’t a Spiti+ invite."
            return false
        }
        guard !sync.isLinked else {
            message = "Unlink this \(DevicePlatform.deviceName) in Settings before joining another group."
            return false
        }
        joining = true
        Task {
            defer { joining = false }
            do {
                try await join(invite)
            } catch WorkspaceError.InvalidInvite {
                message = "This invite is for a different workspace."
            } catch WorkspaceError.ApprovalRequired {
                message = "This invite may have been removed from the group. Try again when a group member is online."
            } catch {
                message = "Couldn’t reach a peer in this group. Try again when a member has Spiti+ open."
            }
        }
        return true
    }
}

#if DEBUG && (targetEnvironment(simulator) || targetEnvironment(macCatalyst))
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
