#if DEBUG && (targetEnvironment(simulator) || targetEnvironment(macCatalyst))
import NotesPeer
import SwiftUI

enum UIReviewScenario: String {
    case inviteWelcome = "invite-welcome"
    case shareInvite = "share-invite"
    case saveFailure = "save-failure"
    case sampleWorkspace = "sample-workspace"
    case checklistQuickAdd = "checklist-quick-add"
    case checklistInlineLinks = "checklist-inline-links"
    case sidebarShowcase = "sidebar-showcase"
    case templates = "templates"
    case pinnedHoistShowcase = "pinned-hoist-showcase"
    case sidebarTitleLayout = "sidebar-title-layout"
    case onboarding = "onboarding"
    case linkedSettings = "linked-settings"
    case todosShowcase = "todos-showcase"
    case todoHierarchy = "todo-hierarchy"
    case fileCardsShowcase = "file-cards-showcase"
    case unifiedHomeShowcase = "unified-home-showcase"
    case titleProperties = "title-properties"
    case changesShowcase = "changes-showcase"
    case calendarShowcase = "calendar-showcase"
    case noteImageDisplay = "note-image-display"
    case linkedNoteRendering = "linked-note-rendering"
    case multiHouseholdShowcase = "multi-household-showcase"
    case gfmShowcase = "gfm-showcase"
    case wysiwygMarkdown = "wysiwyg-markdown"
    case linkListShowcase = "link-list-showcase"
    case inlinedViewsShowcase = "inlined-views-showcase"
    case inlineNotesViewShowcase = "inline-notes-view-showcase"
    case typingPerfLarge = "typing-perf-large"
    case typingPerfLinklist = "typing-perf-linklist"
    case padShowcase = "pad-showcase"

    static var current: UIReviewScenario? {
        ProcessInfo.processInfo.environment["SPITI_UI_REVIEW_SCENARIO"]
            .flatMap(UIReviewScenario.init(rawValue:))
    }
}

enum SpitiReviewFixtures {
    static var downloadStatus: WorkspaceDownload.Status? {
        guard reviewStorageDirectory() != nil,
              UIReviewScenario.current == .sampleWorkspace,
              let state = ProcessInfo.processInfo.environment["SPITI_UI_REVIEW_DOWNLOAD"],
              state == "receiving" || state == "waiting" else { return nil }
        return WorkspaceDownload.Status(
            isReceiving: state == "receiving",
            notes: PeerNoteDownload(received: 3, total: 8)
        )
    }

    @MainActor
    static func configurePool(_ pool: WorkspacePool) {
        if reviewStorageDirectory() != nil, UIReviewScenario.current == .sampleWorkspace,
           ProcessInfo.processInfo.environment["SPITI_UI_REVIEW_AGENT_EDITS"] == "1" {
            pool.onSessionCreated = { session in
                Task { @MainActor in
                    let store = session.store
                    let path = "home.md"
                    for _ in 0..<120 {
                        if store.viewedNoteForChanges?() == path { break }
                        try? await Task.sleep(for: .milliseconds(250))
                    }
                    guard store.viewedNoteForChanges?() == path else { return }
                    for paragraph in [
                        "The lighthouse keeper set a blue cup on the table and opened the window. Across the harbor, a small boat sounded its horn twice.",
                        "At dusk the same boat returned carrying a single wooden chair and a basket of lemons."
                    ] {
                        try? await Task.sleep(for: .seconds(5))
                        let previous = store.text(for: path)
                        let next = previous.replacingOccurrences(of: "Need to buy:", with: paragraph + "\n\nNeed to buy:")
                        guard next != previous else { return }
                        _ = try? store.notes.saveNoteWithAgentSession(path: path, markdown: next,
                            sessionId: "review-session", sessionTitle: "@sable")
                        try? store.reload()
                    }
                }
            }
            return
        }
        if ProcessInfo.processInfo.environment["SPITI_PERF_LIVE_PRESENCE"] == "1" {
            pool.onSessionCreated = { session in
                let coordinator = session.coordinator
                let store = session.store
                // Mirror a live agent viewing/previewing the active note plus periodic group-presence
                // heartbeats so typing benchmarks catch debounce bypasses and presence-driven toolbar storms.
                coordinator.setReviewLivePresence(
                    path: "home.md",
                    markers: [
                        LiveCollaboratorMarker(
                            endpoint: "perf-agent",
                            name: "Agent",
                            editing: true,
                            range: 0..<0,
                            showNameUntil: ContinuousClock().now + .seconds(120),
                            actorID: "agent:perf"
                        )
                    ],
                    highlights: []
                )
                Task { @MainActor [weak store] in
                    while !Task.isCancelled {
                        try? await Task.sleep(for: .milliseconds(250))
                        guard let store else { return }
                        store.updateGroupPresence(
                            infoByPath: [
                                "home.md": NotePresenceInfo(activeCount: 1, lastSeenAt: Date())
                            ],
                            activeByPath: [:]
                        )
                    }
                }
            }
            return
        }
        if ProcessInfo.processInfo.environment["SPITI_UI_REVIEW_COLLABORATOR"] == "1" {
            pool.onSessionCreated = { session in
                let coordinator = session.coordinator
                let body = NoteDocument(coordinator.store.text(for: "home.md")).body
                let ns = body as NSString
                let target = ns.range(of: "Flight ticket")
                let range = target.location != NSNotFound
                    ? target.location..<NSMaxRange(target)
                    : 0..<min(6, ns.length)
                coordinator.setReviewLivePresence(
                    path: "home.md",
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
        }
    }

    static func reviewPreferences() -> UserDefaults? {
        guard let id = ProcessInfo.processInfo.environment["SPITI_UI_REVIEW_ID"] else { return nil }
        return UserDefaults(suiteName: "SpitiUIReview.\(id)")
    }

    static func reviewStorageDirectory() -> URL? {
        guard let value = ProcessInfo.processInfo.environment["SPITI_UI_REVIEW_ID"],
              let reviewID = UUID(uuidString: value) else {
            return nil
        }
        return URL.temporaryDirectory
            .appendingPathComponent("SpitiUIReview", isDirectory: true)
            .appendingPathComponent(reviewID.uuidString, isDirectory: true)
    }

    @MainActor
    static func makeReviewStore(
        scenario: UIReviewScenario,
        folder: NotesFolder?,
        location: WorkspaceLocation,
        storageDirectory: URL,
        profileStore: UserProfileStore
    ) throws -> WorkspaceStore {
        let directory = location.directory(in: storageDirectory)
        let namespace = folder == nil ? location.storageIdentifier : nil
        guard folder == nil else {
            return try WorkspaceStore(
                rootDirectory: directory,
                folder: folder,
                cacheNamespace: namespace,
                profileStore: profileStore
            )
        }

        let store: WorkspaceStore
        if scenario == .saveFailure {
            let fault = SimulatedWorkspaceSaveFault()
            store = try WorkspaceStore(
                rootDirectory: directory,
                cacheNamespace: namespace,
                profileStore: profileStore,
                beforeSave: fault.check
            )
        } else {
            store = try WorkspaceStore(
                rootDirectory: directory,
                cacheNamespace: namespace,
                profileStore: profileStore
            )
        }

        if scenario == .sampleWorkspace
            || scenario == .checklistQuickAdd
            || scenario == .checklistInlineLinks
            || scenario == .gfmShowcase
            || scenario == .wysiwygMarkdown
            || scenario == .sidebarShowcase
            || scenario == .templates
            || scenario == .pinnedHoistShowcase
            || scenario == .sidebarTitleLayout
            || scenario == .saveFailure
            || scenario == .linkedSettings
            || scenario == .todosShowcase
            || scenario == .todoHierarchy
            || scenario == .fileCardsShowcase
            || scenario == .unifiedHomeShowcase
            || scenario == .changesShowcase
            || scenario == .titleProperties
            || scenario == .calendarShowcase
            || scenario == .noteImageDisplay
            || scenario == .linkedNoteRendering
            || scenario == .linkListShowcase
            || scenario == .inlinedViewsShowcase
            || scenario == .inlineNotesViewShowcase
            || scenario == .typingPerfLarge
            || scenario == .typingPerfLinklist
            || scenario == .padShowcase,
           store.groupName == nil {
            let notes = store.notes
            try? store.setDisplayName("Alex")
            try? notes.createGroup(name: "Household", displayName: "Alex", localFixture: true)
            if ProcessInfo.processInfo.environment["SPITI_UI_REVIEW_AVATAR"] == "1",
               let avatar = makeSampleAvatarJPEG() {
                try? store.setAvatarData(avatar)
                try? notes.setAvatar(bytes: avatar)
            }
            if scenario == .linkedSettings {
                _ = try? notes.issueInvite(name: "Casey")
            }
            try? store.reload()
        }

        if ProcessInfo.processInfo.environment["SPITI_UI_REVIEW_ROSTER"] == "1" {
            store.setReviewRoster(reviewRoster)
        }

        seedScenarioContent(scenario, into: store)
        return store
    }

    @MainActor
    static func seedMultiHouseholdShowcase(pool: WorkspacePool) throws -> WorkspaceLocation {
        let storageDirectory = pool.storageDirectory
        let profileStore = pool.profileStore
        let sampleAvatar = ProcessInfo.processInfo.environment["SPITI_UI_REVIEW_AVATAR"] == "1"
            ? makeSampleAvatarJPEG()
            : nil
        let athensID = UUID()
        let athensLocation = WorkspaceLocation.workspace(athensID)
        let athensStore = try WorkspaceStore(
            rootDirectory: athensLocation.directory(in: storageDirectory),
            cacheNamespace: athensLocation.storageIdentifier,
            profileStore: profileStore
        )
        try athensStore.setProfile(displayName: "Alex", avatarData: sampleAvatar)
        try athensStore.notes.createGroup(name: "Athens Home", displayName: "Alex", localFixture: true)
        if let sampleAvatar {
            try? athensStore.notes.setAvatar(bytes: sampleAvatar)
        }
        _ = try? athensStore.notes.issueInvite(name: "Casey")
        try athensStore.reload()
        if let photo = makeEdgeMarkedPhotoJPEG(size: CGSize(width: 320, height: 240)) {
            seedAsset(photo, at: "assets/shared-photo.jpg", in: athensStore)
        }
        athensStore.edit("home.md", text: """
        # Athens Home Hub
        Main family workspace. #athens
        - [ ] Water balcony plants

        ![Athens photo](assets/shared-photo.jpg)
        """)

        let cabinID = UUID()
        let cabinLocation = WorkspaceLocation.workspace(cabinID)
        let cabinStore = try WorkspaceStore(
            rootDirectory: cabinLocation.directory(in: storageDirectory),
            cacheNamespace: cabinLocation.storageIdentifier,
            profileStore: profileStore
        )
        try cabinStore.notes.createGroup(name: "Island Cabin", displayName: "Alex", localFixture: true)
        if let sampleAvatar {
            try? cabinStore.notes.setAvatar(bytes: sampleAvatar)
        }
        try cabinStore.reload()
        if let photo = makeSamplePhotoJPEG() {
            seedAsset(photo, at: "assets/shared-photo.jpg", in: cabinStore)
        }
        cabinStore.edit("home.md", text: """
        # Island Cabin Hub
        Summer retreat notes. #cabin
        - [ ] Book ferry tickets

        ![Cabin photo](assets/shared-photo.jpg)
        """)

        var registry = GroupRegistry()
        if let gid = cabinStore.groupID, let gname = cabinStore.groupName {
            registry.upsert(
                location: cabinLocation,
                groupID: gid,
                name: gname,
                memberCount: cabinStore.roster?.choices.count ?? 1,
                activatedAt: Date().addingTimeInterval(-3600)
            )
        }
        if let gid = athensStore.groupID, let gname = athensStore.groupName {
            registry.upsert(
                location: athensLocation,
                groupID: gid,
                name: gname,
                memberCount: athensStore.roster?.choices.count ?? 2,
                activatedAt: Date()
            )
        }
        try pool.persistRegistry(registry)
        try pool.writeSelectedLocation(athensLocation)
        return athensLocation
    }

    @MainActor
    private static func seedScenarioContent(_ scenario: UIReviewScenario, into store: WorkspaceStore) {
        guard store.paths.isEmpty else { return }

        switch scenario {
        case .wysiwygMarkdown:
            store.edit("home.md", text: """
            # Move to Platy Gialos

            ## Moving day

            Check the **keys**.

            [Pantelis](contacts/pantelis.md)
            """)
            store.edit("contacts/pantelis.md", text: "# Pantelis\n\nMoving day contact.\n")

        case .typingPerfLarge:
            let richDoc = (0..<65).map { idx in
                """
                ## Section \(idx)

                Household notes for **item \(idx)** with [Ref \(idx)](projects/ref-\(idx).md), [[daily/page-\(idx).md|Page \(idx)]], and #tag\(idx % 7) in normal prose.
                """
            }.joined(separator: "\n\n")
            store.edit("home.md", text: "# Household Perf Workspace\n\n" + richDoc + "\n")
            let seedCount = Int(ProcessInfo.processInfo.environment["SPITI_PERF_SEED_NOTES"] ?? "200") ?? 200
            let folders = ["projects", "daily", "trips", "contacts"]
            for i in 0..<max(0, seedCount) {
                let folder = folders[i % folders.count]
                let path = "\(folder)/note-\(i).md"
                let body = "# Note \(i)\n\nSynthetic note \(i) in #\(folder) for realistic folder-watcher and catalog load.\n\n- [ ] Task \(i)\n"
                store.edit(path, text: body)
            }
            // Mirror real workspaces that pin body/updatedAt-dependent Views so typing
            // benchmarks catch any synchronous WorkspaceStore.objectWillChange or index-rebuild storms.
            let pinnedBodyViewPath = "views/recent-mentions.md"
            let pinnedBodyView = WorkspaceView(
                id: pinnedBodyViewPath,
                title: "Recent Mentions",
                filter: FilterGroup(match: .all, children: [
                    .rule(FilterRule(field: .text, op: .contains, value: .string("Household")))
                ]),
                viewAs: .notes
            )
            try? store.saveViewNote(pinnedBodyView, at: pinnedBodyViewPath)
            try? store.setPinned(true, path: pinnedBodyViewPath, in: .default)

        case .typingPerfLinklist:
            let leadSections = (0..<3).map { idx in
                """
                ## Overview \(idx)

                Household planning for **workstream \(idx)** with [Ref \(idx)](projects/note-\(idx).md), [[linked-\(idx % 10).md|Linked \(idx % 10)]], and #tag\(idx % 7) in normal prose.
                """
            }.joined(separator: "\n\n")

            let linkedIndices = 0..<10
            let statuses = ["planning", "in-progress", "needs-decision", "done"]
            let icons = ["🏡", "🧰", "🪴", "✈️", "🍳", "📚", "🧾", "🎵", "🧭", "🛠️"]
            for idx in linkedIndices {
                let status = statuses[idx % statuses.count]
                let icon = icons[idx % icons.count]
                store.edit("linked-\(idx).md", text: """
                ---
                icon: "\(icon)"
                status: \(status)
                short-description: Active workstream \(idx) with shared household milestones
                ---
                # Linked Workstream \(idx)

                Notes and status updates for linked workstream \(idx). #workstream\(idx % 4)
                """)
            }

            store.edit("projects.md", text: """
            ---
            icon: "📁"
            status: in-progress
            short-description: Shared workspace folder with seeded child notes
            ---
            # Projects Hub

            Central folder for active household notes.
            """)

            let linkListLines = linkedIndices.map { idx in
                "- [[linked-\(idx).md|Linked Workstream \(idx)]]"
            } + [
                "- [[projects.md|Projects Hub]]",
                "- [Apple HIG](https://developer.apple.com/design/human-interface-guidelines/)"
            ]

            let trailingSections = (3..<65).map { idx in
                """
                ## Section \(idx)

                Household notes for **item \(idx)** with [Ref \(idx)](projects/note-\(idx).md), [[linked-\(idx % 10).md|Workstream \(idx % 10)]], and #tag\(idx % 7) in normal prose.
                """
            }.joined(separator: "\n\n")

            store.edit(
                "home.md",
                text: """
                # Household Link-List Perf Workspace

                \(leadSections)

                ## Linked Workstreams

                \(linkListLines.joined(separator: "\n"))

                \(trailingSections)
                """
            )

            for idx in 0..<8 {
                let status = statuses[(idx + 1) % statuses.count]
                let icon = icons[(idx + 3) % icons.count]
                store.edit("unlinked-\(idx).md", text: """
                ---
                icon: "\(icon)"
                status: \(status)
                short-description: Unlinked child note \(idx) waiting in companion folder
                ---
                # Unlinked Child \(idx)

                Direct child note \(idx) that is intentionally not linked in the root body. #unlinked
                """)
            }

            let seedCount = Int(ProcessInfo.processInfo.environment["SPITI_PERF_SEED_NOTES"] ?? "200") ?? 200
            for i in 0..<max(0, seedCount) {
                let path = "projects/note-\(i).md"
                let body = "# Note \(i)\n\nSynthetic note \(i) in #projects for realistic folder-watcher and catalog load.\n\n- [ ] Task \(i)\n"
                store.edit(path, text: body)
            }

        case .gfmShowcase:
            store.edit("home.md", text: """
            # Weekly Kitchen Plan

            Check **bold**, *italic*, ***bold italic***, `inline code`, ~~old~~, [[pantry.md|Pantry List]], and #kitchen.

            > Always check the freezer before ordering groceries.

            #### Grocery Budget

            | Item | Qty | Notes |
            | :--- | :---: | ---: |
            | [[pantry.md|Organic Milk]] | **2** | €4.50 |
            | Espresso Beans | 1 | €14.00 |

            ```swift
            let budget = 18.50
            print("Total: \\(budget)")
            ```

            ---

            - [ ] Restock oat milk
            - [x] Clean coffee grinder
            """)
            store.edit("pantry.md", text: "# Pantry List\n\nDry goods and dairy inventory.\n")

        case .checklistQuickAdd:
            store.edit("home.md", text: """
            # Household Home
            [Packing list](packing.md)
            - [ ] Check the weather
            """)
            store.edit("packing.md", text: """
            # Packing list

            - [x] Pack shirts
            - [ ] Pack socks
              - [ ] Find wool socks
            """)

        case .checklistInlineLinks:
            store.edit("home.md", text: """
            # Action Items (Priority Order)

            - [ ] [Decouple Store from Nip29View & Split Domain Repos](projects/mosaico/audit/decouple-store.md) — P0 refactor
            - [ ] [Typed Daemon RPC Seam & Unified Client](projects/mosaico/audit/typed-daemon-rpc.md)
            - [ ] Review [External Spec](https://example.com/spec) and [[projects/mosaico/audit/decouple-store.md|Decouple Notes]]
            - [x] [Completed Cleanup Item](projects/mosaico/audit/decouple-store.md) — shipped
            """)
            store.edit("projects/mosaico/audit/decouple-store.md", text: """
            # Decouple Store from Nip29View & Split Domain Repos

            Target audit note reached via inline checklist link.
            """)

        case .todoHierarchy:
            store.edit("home.md", text: """
            # Projects
            - [ ] [Research](research.md)
            - [ ] Another task
            - [x] Already done
            """)
            store.edit("research.md", text: """
            # Research
            Compare **three** options first.
            - [ ] Thing 1.2
            """)

        case .todosShowcase:
            let calendar = Calendar.current
            let now = Date()
            let tomorrow = NoteDocument.formatISODate(calendar.date(byAdding: .day, value: 1, to: now) ?? now)
            let yesterday = NoteDocument.formatISODate(calendar.date(byAdding: .day, value: -1, to: now) ?? now)

            store.edit("home.md", text: """
            ---
            icon: "🏡"
            ---
            # Household Home
            Weekly checklist #home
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
            store.edit("contacts/maria-garcia.md", text: """
            ---
            type: contact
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
            store.setReviewModifiedAt(now.addingTimeInterval(-3600 * 6), for: "home.md")
            store.setReviewModifiedAt(now.addingTimeInterval(-120), for: "contacts/maria-garcia.md")

        case .templates:
            store.edit("home.md", text: "# Home\n\nTemplate review workspace.\n")
            store.edit("templates/meeting.md", text: """
            ---
            type: template
            note_type: meeting
            vars:
              - name: topic
                label: Topic
              - name: host
                label: Host
                default: "{{user}}"
            ---
            # Planning Session

            Agenda: {{topic}}
            Hosted by {{host}}.
            - [ ] Template-only placeholder
            """)

        case .sidebarShowcase:
            let calendar = Calendar.current
            let tomorrow = NoteDocument.formatISODate(calendar.date(byAdding: .day, value: 1, to: Date()) ?? Date())
            store.edit("home.md", text: """
            Household Home
            Welcome to Spiti+ on Mac. #home
            - [ ] Book summer ferry
            - [ ] Review kitchen quote
            """)
            store.edit("projects.md", text: """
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
            store.edit("projects/project-1/confirm-tile-delivery.md", text: """
            # Confirm tile delivery
            Check delivery window with the supplier.
            """)
            store.edit("projects/project-1/tile-samples.md", text: """
            ---
            icon: 🎨
            ---
            # Tile samples
            Compare matte vs glossy finish.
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
            store.edit("contacts/maria-garcia.md", text: """
            ---
            type: contact
            due: \(tomorrow)
            "phone": "+1-555-0142"
            "email": "maria@example.com"
            "role": "Plumber"
            ---
            # Maria Garcia

            Fixed the kitchen sink quickly. #plumber #home
            """)

        case .pinnedHoistShowcase:
            store.edit("home.md", text: """
            ---
            icon: 🧭
            ---
            # Personal
            Welcome to Personal workspace.
            """)
            store.edit("projects.md", text: """
            ---
            icon: 🛠️
            ---
            # Projects
            All active projects.
            """)
            let pinnedProject = "projects/spiti.md"
            let outsideNote = "personal-notes.md"
            let outsideLink = WorkspacePath.relativeLink(from: pinnedProject, to: outsideNote)
            store.edit(pinnedProject, text: """
            ---
            icon: 🏠
            ---
            # Spiti+
            Household notes app overview.

            - [[\(outsideLink)|Personal Notes]]
            """)
            store.edit(outsideNote, text: "# Personal Notes\nOutside the pinned projects.\n")
            store.edit("projects/spiti/browser-command-missing.md", text: "# Browser command missing\nDetails here.\n")
            store.edit("projects/spiti/work.md", text: """
            ---
            icon: 🛠️
            ---
            # Work
            Spiti+ work items.
            """)
            store.edit("projects/spiti/work/editor.md", text: """
            ---
            icon: ✍️
            ---
            # Editor
            Editor subsystem work.
            """)
            store.edit("projects/spiti/work/editor/mac-editor-toolbar.md", text: """
            # Mac editor toolbar

            Configurable editor toolbar notes for Mac Catalyst verification.
            """)
            store.edit("projects/spiti-archive.md", text: """
            ---
            icon: 📦
            ---
            # Spiti Archive
            Archived notes with a similar path prefix.
            """)
            store.edit("projects/spiti-archive/old-note.md", text: "# Old archive note\nMust not be elided.\n")
            try? store.setPinned(true, path: "projects.md", in: .default)
            try? store.setPinned(true, path: pinnedProject, in: .default)

        case .sidebarTitleLayout:
            store.edit("a-long-note.md", text: "# A detailed list of supplies and measurements for the upstairs renovation")
            store.edit("b-short-note.md", text: "# Supplies")
            try? store.saveViewNote(WorkspaceView(
                id: "views/long-title.md",
                title: "All supplies and measurements for the upstairs renovation"
            ), at: "views/long-title.md")
            try? store.setPinned(true, path: "views/long-title.md", in: .default)
            try? store.saveViewNote(WorkspaceView(id: "views/short-title.md", title: "Supplies"), at: "views/short-title.md")
            try? store.setPinned(true, path: "views/short-title.md", in: .default)

        case .linkedNoteRendering:
            store.edit("home.md", text: """
            # Renovation

            #hashtag1 #hashtag2 #hashtag1
            #status/plan #status/needs-decision

            - [[rooms/kitchen.md|Kitchen]]
            - [Guest room](rooms/guest.md)
            - [[rooms/missing.md|Missing note]]

            Back hall
            """)
            store.edit("rooms/kitchen.md", text: """
            ---
            short-description: Paint samples
            description: |-
              Compare matte finishes.
              Keep the oak trim.
            ---
            # Kitchen details
            """)
            store.edit("rooms/guest.md", text: """
            ---
            short-description: 'Measure the window'
            ---
            # Guest room details
            """)

        case .linkListShowcase:
            if let iconData = makeSampleAvatarJPEG() {
                seedAsset(iconData, at: "projects/spiti/icon.jpg", in: store)
            }
            store.edit("home.md", text: """
            # Projects

            Browse active projects, tools and infrastructure.

            ## All Projects

            - [[projects/spiti|Spiti+]]
            - [[projects/pod0|Pod0]]
            - [[projects/kalymnos|Kalymnos guidebook]]
            - [[projects/cut-tracker|Cut Tracker]]
            - [Apple HIG](https://developer.apple.com/design/human-interface-guidelines/)
            - [TTS29 walkthrough](tts29://transport-first)

            ## Mixed Notes

            - [[projects/spiti|Spiti+]] — stays a normal bullet when mixed
            - Plain bullet item without a link
            """)
            store.edit("projects/spiti.md", text: """
            ---
            short-description: Shared Markdown workspace for household notes and peer sync
            ---
            # Spiti+

            Shared household notes app.
            """)
            store.edit("projects/pod0.md", text: """
            ---
            icon: 🎙️
            short-description: Podcast player with transcripts and conversational playback
            description: Podcast player with transcripts and conversational playback
            ---
            # Pod0

            Podcast player.
            """)
            store.edit("projects/kalymnos.md", text: """
            ---
            icon: 🧗
            short-description: Offline climbing guide with topos, logbook and Watch timer
            ---
            # Kalymnos guidebook

            Climbing guide.
            """)
            store.edit("projects/cut-tracker.md", text: """
            ---
            short-description: iPhone and Apple Watch weight tracker
            ---
            # Cut Tracker

            Weight tracker.
            """)

        case .inlinedViewsShowcase:
            store.seedDefaultViewNotesIfNeeded()
            store.edit("home.md", text: """
            # Weekly Hub

            Active household tasks stay live right inside our weekly note.

            ```spiti-view
            {
              "extends": "views/todos",
              "limit": 4
            }
            ```

            Quick folder summary for ongoing project checklists:

            ```spiti-view
            {
              "title": "Project Lists",
              "viewAs": "todos",
              "todoLayout": "list",
              "limit": 5,
              "where": {
                "all": [
                  ["type", "=", "todo"],
                  ["status", "!=", "done"],
                  ["path", "under", "projects"]
                ]
              }
            }
            ```
            """)
            store.edit("projects/kitchen.md", text: """
            ---
            icon: 🍳
            due: 2026-12-20
            ---
            # Kitchen Refresh

            - [ ] Compare porcelain tiles #renovation
              - [ ] Request matte cream sample
            - [ ] Order brushed brass pulls #renovation
            """)
            store.edit("projects/errands.md", text: """
            ---
            icon: 🛍️
            ---
            # Weekend Errands

            - [ ] Pick up espresso beans #weekend
            - [ ] Drop off library books
            """)
            store.edit("travel/ferry.md", text: """
            ---
            icon: ⛴️
            ---
            # Island Ferry

            - [ ] Confirm car deck boarding time #travel
            """)

        case .inlineNotesViewShowcase:
            store.edit("home.md", text: """
            # Project Overview

            Notes for the current workstream.

            ```spiti-view
            {
              "title": "Project Work",
              "viewAs": "notes",
              "where": ["path", "under", "./work"],
              "sort": "title",
              "limit": 1,
              "rowProperties": ["status", "updated_at", "unread"]
            }
            ```
            """)
            store.edit("work/decision.md", text: "---\nstatus: in-progress\n---\n# Decision")
            store.edit("work/review.md", text: "# Review")
            store.edit("workshop.md", text: "# Workshop")

        case .noteImageDisplay:
            for (name, size) in [("tall", CGSize(width: 320, height: 560)), ("wide", CGSize(width: 480, height: 120))] {
                if let data = makeEdgeMarkedPhotoJPEG(size: size) {
                    seedAsset(data, at: "assets/\(name).jpg", in: store)
                }
            }
            store.edit("home.md", text: """
            # Photo review

            ![Tall photo](assets/tall.jpg)

            After the tall photo

            ![Wide photo](assets/wide.jpg)

            ![Missing photo](assets/missing.jpg)
            """)

        case .sampleWorkspace:
            let sampleAssetPath = "assets/sample-kitchen.jpg"
            if let sampleJPEG = makeSamplePhotoJPEG() {
                seedAsset(sampleJPEG, at: sampleAssetPath, in: store)
            }
            let calendar = Calendar.current
            let tomorrow = NoteDocument.formatISODate(calendar.date(byAdding: .day, value: 1, to: Date()) ?? Date())
            let inThreeDays = NoteDocument.formatISODate(calendar.date(byAdding: .day, value: 3, to: Date()) ?? Date())

            store.edit("home.md", text: """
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
            store.edit("contacts/maria-garcia.md", text: """
            ---
            type: contact
            due: \(tomorrow)
            "phone": "+1-555-0142"
            "email": "maria@example.com"
            "role": "Plumber"
            ---
            # Maria Garcia

            Fixed the kitchen sink quickly. #plumber #home
            """)
            store.edit("contacts/dr-patel.md", text: """
            ---
            type: contact
            "phone": "+1-555-0188"
            "role": "Pediatrician"
            ---
            # Dr. Patel

            Main clinic on Oak Ave. #doctor #family
            """)

        case .fileCardsShowcase:
            let calendar = Calendar.current
            let now = Date()
            let inTenDays = NoteDocument.formatISODate(calendar.date(byAdding: .day, value: 10, to: now) ?? now)

            store.edit("home.md", text: """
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
            [Pantelis](contacts/pantelis.md) offered to help with the van.
            """)
            store.edit("deliveries-and-errands.md", text: """
            # Deliveries and errands
            - [ ] Ask _Eleni_ about `package` at [Post Office](https://example.com)
            - See [contacts/pantelis.md] for gate code
            #errands
            """)
            store.edit("contacts/pantelis.md", text: """
            ---
            type: contact
            "role": "Mover"
            ---
            # Pantelis
            Has a cargo van available on weekends.
            """)

            store.setReviewModifiedAt(now.addingTimeInterval(-3600), for: "deliveries-and-errands.md")
            store.setReviewModifiedAt(now.addingTimeInterval(-1800), for: "move-to-platy-gialos.md")
            store.setReviewModifiedAt(now.addingTimeInterval(-20), for: "family.md")

        case .unifiedHomeShowcase:
            let calendar = Calendar.current
            let now = Date()
            let tomorrow = NoteDocument.formatISODate(calendar.date(byAdding: .day, value: 1, to: now) ?? now)
            let inThreeDays = NoteDocument.formatISODate(calendar.date(byAdding: .day, value: 3, to: now) ?? now)

            store.edit("home.md", text: """
            # Household Home
            Quick hub #home
            * [Linked note](3.md)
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
            - [ ] Waiting on permit
            """)
            store.edit("contacts/maria-garcia.md", text: """
            ---
            type: contact
            due: \(tomorrow)
            "phone": "+1-555-0142"
            "email": "maria@example.com"
            "role": "Plumber"
            created by: Pablo
            aliases: [Maria]
            ---
            # Maria Garcia

            Fixed the kitchen sink quickly. #plumber #home
            """)
            store.edit("contacts/dr-patel.md", text: """
            ---
            type: contact
            "phone": "+1-555-0188"
            "role": "Pediatrician"
            ---
            # Dr. Patel

            Main clinic on Oak Ave. #doctor #family
            """)

            store.setReviewModifiedAt(now.addingTimeInterval(-3600), for: "3.md")
            store.setReviewModifiedAt(now.addingTimeInterval(-600), for: "projects/project1.md")
            store.setReviewModifiedAt(now.addingTimeInterval(-60), for: "contacts/maria-garcia.md")

        case .calendarShowcase:
            let calendar = Calendar.current
            let now = Date()
            let todayISO = NoteDocument.formatISODate(now, calendar: calendar)
            let yesterdayISO = NoteDocument.formatISODate(calendar.date(byAdding: .day, value: -1, to: now) ?? now, calendar: calendar)
            let tomorrowISO = NoteDocument.formatISODate(calendar.date(byAdding: .day, value: 1, to: now) ?? now, calendar: calendar)
            let inThreeDaysISO = NoteDocument.formatISODate(calendar.date(byAdding: .day, value: 3, to: now) ?? now, calendar: calendar)

            store.edit("home.md", text: """
            # Household Home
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
            store.edit("contacts/maria-garcia.md", text: """
            ---
            type: contact
            due: \(todayISO)
            "role": "Plumber"
            ---
            # Maria Garcia
            Confirm faucet gasket #home
            """)

        case .titleProperties:
            store.edit("home.md", text: """
            ---
            Phase: implementation
            status: open
            internal-note: hidden
            ---
            # Title properties example

            [Review task](work/task.md)
            """)
            store.edit("work/task.md", text: "---\nPhase: review\nstatus: ready\n---\n# Review task\n")
            try? store.notes.setFolderTitleProperties(scopePath: "/", keys: ["phase", "status", "updated_at", "updated_by"])
            try? store.reload()

        case .changesShowcase:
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
            store.edit("home.md", text: v3)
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
            ], for: "home.md")

        case .padShowcase:
            let homeMarkdown = """
            # Home

            - [Test 1](tests/pad-tests/test-1.md)
            """
            let testMarkdown = """
            ---
            mosaico: "true"
            ---
            # Test 1

            Lorem ipsum dolor sit amet, consectetur adipiscing elit, sed do eiusmod tempor incididunt ut labore et dolore magna aliqua. Ut enim ad minim veniam, quis nostrud exercitation ullamco laboris nisi ut aliquip ex ea commodo consequat.

            Duis aute irure dolor in reprehenderit in voluptate velit esse cillum dolore eu fugiat nulla pariatur. Excepteur sint occaecat cupidatat non proident, sunt in culpa qui officia deserunt mollit anim id est laborum.

            Sed ut perspiciatis unde omnis iste natus error sit voluptatem accusantium doloremque laudantium, totam rem aperiam, eaque ipsa quae ab illo inventore veritatis et quasi architecto beatae vitae dicta sunt explicabo.

            Filler paragraph four for scroll testing in Pad annotations on compact iPhone screens.

            Filler paragraph five for scroll testing in Pad annotations on compact iPhone screens.

            Filler paragraph six for scroll testing in Pad annotations on compact iPhone screens.

            Filler paragraph seven for scroll testing in Pad annotations on compact iPhone screens.

            Filler paragraph eight for scroll testing in Pad annotations on compact iPhone screens.

            Filler paragraph nine for scroll testing in Pad annotations on compact iPhone screens.

            Below the fold highlighted target passage for scrolled tap testing.
            """
            store.edit("home.md", text: homeMarkdown)
            try? store.notes.saveNote(path: "tests/pad-tests/test-1.md", markdown: testMarkdown)
            try? store.reload()
            let ns = testMarkdown as NSString
            let r1 = ns.range(of: "Lorem ipsum dolor sit amet")
            if r1.location != NSNotFound {
                let p1 = #"{"body":"Inline comment demo. This thread is anchored to paragraph one.","utf16_start":\#(r1.location),"utf16_end":\#(NSMaxRange(r1))}"#
                _ = try? store.notes.invokePluginNoteAction(
                    logicalPath: "/tests/pad-tests/test-1",
                    pluginId: "pad",
                    actionId: "create",
                    payloadJson: p1,
                    author: "Codex",
                    role: "agent"
                )
            }
            let r2 = ns.range(of: "voluptate velit esse cillum dolore")
            if r2.location != NSNotFound {
                let p2 = #"{"utf16_start":\#(r2.location),"utf16_end":\#(NSMaxRange(r2))}"#
                _ = try? store.notes.invokePluginNoteAction(
                    logicalPath: "/tests/pad-tests/test-1",
                    pluginId: "pad",
                    actionId: "create",
                    payloadJson: p2,
                    author: "Codex",
                    role: "agent"
                )
            }
            let r3 = ns.range(of: "Sed ut perspiciatis")
            if r3.location != NSNotFound {
                let p3 = #"{"body":"This is a comment on paragraph three.","utf16_start":\#(r3.location),"utf16_end":\#(NSMaxRange(r3))}"#
                _ = try? store.notes.invokePluginNoteAction(
                    logicalPath: "/tests/pad-tests/test-1",
                    pluginId: "pad",
                    actionId: "create",
                    payloadJson: p3,
                    author: "Pablo",
                    role: "human"
                )
            }
            let r4 = ns.range(of: "Below the fold highlighted target")
            if r4.location != NSNotFound {
                let p4 = #"{"body":"Scrolled comment below the fold.","utf16_start":\#(r4.location),"utf16_end":\#(NSMaxRange(r4))}"#
                _ = try? store.notes.invokePluginNoteAction(
                    logicalPath: "/tests/pad-tests/test-1",
                    pluginId: "pad",
                    actionId: "create",
                    payloadJson: p4,
                    author: "Pablo",
                    role: "human"
                )
            }
            store.pluginHost.bumpEditorDecorationsRevision()

        case .inviteWelcome, .shareInvite, .saveFailure, .onboarding, .linkedSettings, .multiHouseholdShowcase:
            break
        }
    }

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

    @MainActor
    private static func seedAsset(_ data: Data, at path: String, in store: WorkspaceStore) {
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("spiti-seed-\(UUID().uuidString).bin")
        do {
            try data.write(to: tempURL, options: .atomic)
            defer { try? FileManager.default.removeItem(at: tempURL) }
            _ = try store.importAsset(fromFileURL: tempURL, atAssetPath: path)
        } catch {}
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

    private static func makeSampleAvatarJPEG() -> Data? {
        let size = CGSize(width: 256, height: 256)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let image = UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            UIColor.systemIndigo.setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
            UIColor.systemTeal.setFill()
            UIBezierPath(ovalIn: CGRect(x: 28, y: 28, width: 200, height: 200)).fill()
            UIColor.white.setFill()
            UIBezierPath(ovalIn: CGRect(x: 92, y: 66, width: 72, height: 72)).fill()
            UIBezierPath(ovalIn: CGRect(x: 56, y: 150, width: 144, height: 96)).fill()
        }
        return WorkspaceMedia.prepareAvatarJPEGData(from: image)
    }

    private static let reviewRoster: HouseholdRoster = {
        let kitchen = UUID(uuidString: "11111111-1111-1111-1111-111111111111")!
        let garden = UUID(uuidString: "22222222-2222-2222-2222-222222222222")!
        return HouseholdRoster(currentMemberID: kitchen, members: [
            HouseholdMember(id: kitchen, name: "Alex", detail: "Kitchen", active: true),
            HouseholdMember(id: garden, name: "Alex", detail: "Garden", active: true),
        ])
    }()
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

struct ReviewInviteWelcomeHost: View {
    var body: some View {
        NavigationStack {
            InviteWelcomeView(accept: { NotesInvite(url: $0) != nil })
        }
    }
}

struct ReviewShareInviteHost: View {
    var body: some View {
        NavigationStack {
            ShareInviteView(issue: { _ in try NotesInvite(token: "synthetic-peer-invite").link })
        }
    }
}
#endif
