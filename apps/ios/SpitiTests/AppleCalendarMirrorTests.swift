import Foundation
import XCTest
@testable import Spiti

private final class MockEventKitCalendarClient: EventKitCalendarClient, @unchecked Sendable {
    private let lock = NSLock()
    var authState: AppleCalendarAuthState = .fullAccess
    var requestAccessResult: Bool = true
    var calendars: [String: ManagedCalendarRecord] = [:]
    var eventsByCalendar: [String: [ManagedCalendarEventRecord]] = [:]
    var nextID = 1
    var normalizeAllDayEndLikeEventKit = false
    var createCalendarError: Error?
    var saveEventError: Error?
    var fetchCallCount = 0
    var commitCallCount = 0
    var batchedSaveCount = 0
    var batchedDeleteCount = 0
    var fetchRanOffMainThread = false
    var onFetchEventsStarted: (@Sendable () -> Void)?
    var fetchGate: DispatchSemaphore?

    func authorizationState() -> AppleCalendarAuthState {
        lock.withLock { authState }
    }

    func requestFullAccess() async throws -> Bool {
        lock.withLock {
            if requestAccessResult {
                authState = .fullAccess
                return true
            } else {
                authState = .denied
                return false
            }
        }
    }

    func findCalendar(
        identifier: String?,
        fallbackTitle: String,
        excludingIdentifiers: Set<String>
    ) -> ManagedCalendarRecord? {
        lock.withLock {
            if let identifier, !excludingIdentifiers.contains(identifier), let cal = calendars[identifier] {
                return cal
            }
            return calendars.values.first(where: {
                !excludingIdentifiers.contains($0.identifier) && $0.title == fallbackTitle
            })
        }
    }

    func createCalendar(title: String) throws -> ManagedCalendarRecord {
        try lock.withLock {
            if let createCalendarError { throw createCalendarError }
            let id = "cal-\(nextID)"
            nextID += 1
            let record = ManagedCalendarRecord(identifier: id, title: title)
            calendars[id] = record
            eventsByCalendar[id] = []
            return record
        }
    }

    func renameCalendar(identifier: String, title: String) throws {
        lock.withLock {
            guard var cal = calendars[identifier] else { return }
            cal.title = title
            calendars[identifier] = cal
        }
    }

    func removeCalendar(identifier: String) throws {
        lock.withLock {
            calendars.removeValue(forKey: identifier)
            eventsByCalendar.removeValue(forKey: identifier)
        }
    }

    func fetchEvents(inCalendar identifier: String, from start: Date, to end: Date) -> [ManagedCalendarEventRecord] {
        let (callback, gate) = lock.withLock { () -> ((@Sendable () -> Void)?, DispatchSemaphore?) in
            fetchCallCount += 1
            fetchRanOffMainThread = !Thread.isMainThread
            return (onFetchEventsStarted, fetchGate)
        }
        callback?()
        gate?.wait()
        return lock.withLock {
            (eventsByCalendar[identifier] ?? []).filter { event in
                event.startDate < end && event.endDate >= start
            }
        }
    }

    func saveEvent(_ event: ManagedCalendarEventRecord, inCalendar identifier: String, commit: Bool) throws {
        try lock.withLock {
            if let saveEventError { throw saveEventError }
            if !commit { batchedSaveCount += 1 }
            var normalized = event
            if normalizeAllDayEndLikeEventKit && event.isAllDay {
                let endDayStart = Calendar.current.startOfDay(for: event.endDate)
                normalized.endDate = endDayStart.addingTimeInterval(86_399)
            }
            var list = eventsByCalendar[identifier] ?? []
            if let existingID = normalized.eventIdentifier,
               let idx = list.firstIndex(where: { $0.eventIdentifier == existingID }) {
                list[idx] = normalized
            } else {
                let assignedID = "evt-\(nextID)"
                nextID += 1
                let saved = ManagedCalendarEventRecord(
                    eventIdentifier: assignedID,
                    title: normalized.title,
                    startDate: normalized.startDate,
                    endDate: normalized.endDate,
                    isAllDay: normalized.isAllDay,
                    url: normalized.url,
                    notes: normalized.notes
                )
                list.append(saved)
            }
            eventsByCalendar[identifier] = list
        }
    }

    func deleteEvent(identifier: String, commit: Bool) throws {
        lock.withLock {
            if !commit { batchedDeleteCount += 1 }
            for (calID, var list) in eventsByCalendar {
                list.removeAll { $0.eventIdentifier == identifier }
                eventsByCalendar[calID] = list
            }
        }
    }

    func commit() throws {
        lock.withLock {
            commitCallCount += 1
        }
    }
}

final class AppleCalendarMirrorTests: XCTestCase {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("spiti-apple-cal-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    private func makeCalendarView(id: String = "views/calendar.md", title: String = "Calendar") -> WorkspaceView {
        WorkspaceView(
            id: id,
            title: title,
            icon: "calendar",
            filter: FilterGroup(),
            sort: .defaultRecent,
            viewAs: .calendar,
            calendarLayout: .month,
            showMatchingCount: false,
            showUnreadIndicator: false
        )
    }

    private func makeItem(
        id: String,
        path: String,
        title: String,
        propertyKey: String = "date",
        propertyType: PropertyType = .date,
        start: Date,
        end: Date? = nil,
        isAllDay: Bool = true
    ) -> WorkspaceCalendarItem {
        WorkspaceCalendarItem(
            id: id,
            pagePath: path,
            title: title,
            icon: nil,
            documentKind: .note,
            directoryLabel: nil,
            topLevelFolder: nil,
            updatedAt: start,
            propertyKey: propertyKey,
            propertyType: propertyType,
            startDate: start,
            endDate: end ?? start,
            isAllDay: isAllDay,
            effectiveTags: [],
            memberEntityIDs: [],
            mentionedMemberIDs: [],
            mentionedFallbackNames: [],
            frontmatterProperties: [:]
        )
    }

    // MARK: - SpitiNoteDeepLink

    func testNoteDeepLinkRoundTripWithGroupAndItem() {
        let groupID = UUID()
        let link = SpitiNoteDeepLink(groupID: groupID, path: "trips/crete summer.md", itemID: "due:trips/crete summer.md")
        XCTAssertNotNil(link)

        let url = link!.url
        XCTAssertEqual(url.scheme, "spiti")
        XCTAssertEqual(url.host, "note")
        XCTAssertTrue(SpitiNoteDeepLink.isSpitiNoteURL(url))

        let parsed = SpitiNoteDeepLink(url: url)
        XCTAssertEqual(parsed, link)
    }

    func testNoteDeepLinkLocalGroupAndInvalidURLRejection() {
        let link = SpitiNoteDeepLink(groupID: nil, path: "README.md")
        XCTAssertNotNil(link)
        let parsed = SpitiNoteDeepLink(url: link!.url)
        XCTAssertEqual(parsed?.groupID, nil)
        XCTAssertEqual(parsed?.path, "README.md")

        XCTAssertNil(SpitiNoteDeepLink(url: URL(string: "spiti://pair#abc")!))
        XCTAssertNil(SpitiNoteDeepLink(url: URL(string: "https://example.com/note?path=README.md")!))
        XCTAssertNil(SpitiNoteDeepLink(url: URL(string: "spiti://note?group=not-a-uuid&path=README.md")!))
        XCTAssertNil(SpitiNoteDeepLink(url: URL(string: "spiti://note?group=local&path=../secret.md")!))
        XCTAssertNil(SpitiNoteDeepLink(url: URL(string: "spiti://note?group=local&path=/../secret")!))
        XCTAssertNil(SpitiNoteDeepLink(url: URL(string: "spiti://note?group=local&path=/a&disposition=bogus")!))
    }

    func testNoteDeepLinkSupportsOpaqueLogicalPathsAndDispositions() throws {
        let groupID = UUID()
        let rootURL = try XCTUnwrap(URL(string: "spiti://note?group=\(groupID.uuidString.lowercased())&path=/&disposition=new-window"))
        let rootLink = try XCTUnwrap(SpitiNoteDeepLink(url: rootURL))
        XCTAssertEqual(rootLink.groupID, groupID)
        XCTAssertEqual(rootLink.path, "/")
        XCTAssertEqual(rootLink.disposition, .newWindow)
        XCTAssertEqual(SpitiNoteDeepLink(url: rootLink.url), rootLink)

        let viewURL = try XCTUnwrap(URL(string: "spiti://note?group=\(groupID.uuidString.lowercased())&path=/views/todos&disposition=split-right"))
        let viewLink = try XCTUnwrap(SpitiNoteDeepLink(url: viewURL))
        XCTAssertEqual(viewLink.path, "/views/todos")
        XCTAssertEqual(viewLink.disposition, .split(.right))
        XCTAssertEqual(SpitiNoteDeepLink(url: viewLink.url), viewLink)

        let draftURL = try XCTUnwrap(URL(string: "spiti://note?group=\(groupID.uuidString.lowercased())&path=/path1/non-existent&disposition=background-tab"))
        let draftLink = try XCTUnwrap(SpitiNoteDeepLink(url: draftURL))
        XCTAssertEqual(draftLink.path, "/path1/non-existent")
        XCTAssertEqual(draftLink.disposition, .backgroundTab)
    }

    func testGroupNameURIRoundTripAndRegistryResolution() throws {
        let link = try XCTUnwrap(SpitiNoteDeepLink(groupName: "Personal", path: "/projects/spiti/work/uri"))
        XCTAssertEqual(link.uri.absoluteString, "spiti://personal/projects/spiti/work/uri")
        XCTAssertEqual(link.url.absoluteString, "spiti://personal/projects/spiti/work/uri")
        XCTAssertTrue(SpitiNoteDeepLink.isSpitiNoteURL(link.uri))
        XCTAssertFalse(SpitiNoteDeepLink.isSpitiNoteURL(URL(string: "spiti://invite#peer.abc")))
        XCTAssertFalse(SpitiNoteDeepLink.isSpitiNoteURL(URL(string: "spiti://pair#pair.abc")))
        XCTAssertFalse(SpitiNoteDeepLink.isSpitiNoteURL(URL(string: "spiti://folder?path=/tmp")))

        let parsed = try XCTUnwrap(SpitiNoteDeepLink(url: link.uri))
        XCTAssertEqual(parsed, link)
        XCTAssertNil(parsed.groupID)
        XCTAssertEqual(parsed.groupName, "personal")
        XCTAssertEqual(parsed.path, "/projects/spiti/work/uri")

        let spacedURL = try XCTUnwrap(URL(string: "spiti://family-notes/trips/crete%20summer?disposition=split-right"))
        let spacedLink = try XCTUnwrap(SpitiNoteDeepLink(url: spacedURL))
        XCTAssertEqual(spacedLink.groupName, "family-notes")
        XCTAssertEqual(spacedLink.path, "/trips/crete summer")
        XCTAssertEqual(spacedLink.disposition, .split(.right))

        let familyID = UUID()
        let personalID = UUID()
        let registry = GroupRegistry(groups: [
            JoinedGroupEntry(location: .workspace(personalID), groupID: personalID, name: "Personal"),
            JoinedGroupEntry(location: .workspace(familyID), groupID: familyID, name: "Family Notes"),
        ])
        XCTAssertEqual(registry.entry(matching: parsed)?.groupID, personalID)
        XCTAssertEqual(registry.entry(matching: spacedLink)?.groupID, familyID)
    }

    @MainActor
    func testLayoutControllerRevealSelectionIfOpenFocusesExistingTabAndPane() {
        let controller = WorkspaceLayoutController(initialSelection: .note(path: "home.md"))
        let secondTabID = controller.createTab(opening: .note(path: "views/todos.md"))
        _ = controller.splitActivePane(axis: .vertical, opening: .note(path: "projects/spiti.md"))
        let targetPaneID = controller.activePaneID
        _ = controller.createTab(opening: .note(path: "inbox/other.md"))

        XCTAssertNotEqual(controller.activeTabID, secondTabID)
        XCTAssertTrue(controller.revealSelectionIfOpen(.note(path: "PROJECTS/SPITI.MD")))
        XCTAssertEqual(controller.activeTabID, secondTabID)
        XCTAssertEqual(controller.activePaneID, targetPaneID)
        XCTAssertFalse(controller.revealSelectionIfOpen(.note(path: "does/not/exist.md")))
    }

    @MainActor
    func testResolveSelectionForDeepLinkResolvesLogicalAndCreatesEmptyLazyDraft() throws {
        let dir = try makeTempDir()
        let store = try WorkspaceStore(rootDirectory: dir)
        store.edit("views/todos.md", text: "---\ntitle: Todos\n---\n")
        store.edit("projects/spiti/README.md", text: "# Spiti\n")

        XCTAssertEqual(store.resolveSelection(forDeepLinkPath: "/"), store.startPageSelection())
        XCTAssertEqual(
            store.resolveSelection(forDeepLinkPath: "/views/todos"),
            WorkspaceSidebarSelection.note(path: "views/todos.md")
        )
        XCTAssertEqual(
            store.resolveSelection(forDeepLinkPath: "/projects/spiti"),
            WorkspaceSidebarSelection.note(path: "projects/spiti/README.md")
        )

        // Non-existent path opens an empty unpersisted draft buffer without creating a file.
        let countBefore = store.paths.count
        let selection = store.resolveSelection(forDeepLinkPath: "/path1/non-existent")
        XCTAssertEqual(store.paths.count, countBefore)
        guard case .newDraft(let draft) = selection else {
            return XCTFail("expected .newDraft for non-existent path, got \(String(describing: selection))")
        }
        XCTAssertEqual(draft.explicitPath, "path1/non-existent.md")
        XCTAssertEqual(draft.initialMarkdown, "")
        XCTAssertFalse(NewNoteDraft.shouldCommit(initialMarkdown: draft.initialMarkdown, currentMarkdown: ""))
        XCTAssertTrue(NewNoteDraft.shouldCommit(initialMarkdown: draft.initialMarkdown, currentMarkdown: "Hello"))

        // Solo folder README collision: /projects/spiti/README opens existing projects/spiti/README.md instead of forking.
        XCTAssertEqual(
            store.resolveSelection(forDeepLinkPath: "/projects/spiti/README"),
            WorkspaceSidebarSelection.note(path: "projects/spiti/README.md")
        )

        // Unprefixed legacy storage path resolves to exact storage file even when literal .md sibling exists.
        store.edit("projects/workout.md", text: "# Workout\n")
        store.edit("projects/workout.md.md", text: "# Literal\n")
        XCTAssertEqual(
            store.resolveSelection(forDeepLinkPath: "projects/workout.md"),
            WorkspaceSidebarSelection.note(path: "projects/workout.md")
        )
        XCTAssertEqual(
            store.resolveSelection(forDeepLinkPath: "/projects/workout.md"),
            WorkspaceSidebarSelection.note(path: "projects/workout.md.md")
        )
    }

    @MainActor
    func testRevealSelectionIfOpenClearsDetailNavPath() {
        let controller = WorkspaceLayoutController(initialSelection: .note(path: "projects/spiti.md"))
        let paneID = controller.activePaneID
        controller.updatePane(id: paneID) { pane in
            pane.detailNavPath = [.file(path: "projects/spiti/sub.md", autoFocus: false)]
        }
        XCTAssertEqual(controller.activePane.detailNavPath.count, 1)
        XCTAssertTrue(controller.revealSelectionIfOpen(.note(path: "projects/spiti.md")))
        XCTAssertTrue(controller.activePane.detailNavPath.isEmpty)
    }

    #if targetEnvironment(macCatalyst)
    @MainActor
    func testWorkspacePoolCommandRoutingRejectsMistypedParamsAndNeverRoutesToDetached() async throws {
        let dir = try makeTempDir()
        let pool = WorkspacePool(storageDirectory: dir, sharingEnabled: false)
        let primaryID = UUID()
        let detachedID = UUID()
        pool.registerWindow(primaryID, location: .legacyRoot, isActive: false, isDetached: false)
        pool.registerWindow(detachedID, location: .legacyRoot, isActive: true, isDetached: true)

        // Mistyped params are rejected at the IPC decode boundary instead of silently ignored.
        XCTAssertThrowsError(try JSONDecoder().decode(
            MacAppCommand.self,
            from: Data(#"{"command":"navigate","params":{"path":"/","activate":"false"}}"#.utf8)
        ))
        XCTAssertThrowsError(try JSONDecoder().decode(
            MacAppCommand.self,
            from: Data(#"{"command":"navigate","params":{"path":"/","disposition":123}}"#.utf8)
        ))

        // With detached window focused, navigate still routes to the primary window.
        let nav = await pool.handleCommand(.navigate(MacAppNavigateCommand(
            path: "/views/todos",
            activate: false
        )))
        XCTAssertTrue(nav.ok)
        XCTAssertEqual(pool.pendingDeepLinkDelivery?.windowID, primaryID)

        // With detached window focused, --new-window still targets the primary window to open the detached scene.
        let newWin = await pool.handleCommand(.navigate(MacAppNavigateCommand(
            path: "/",
            disposition: .newWindow,
            activate: false
        )))
        XCTAssertTrue(newWin.ok)
        XCTAssertEqual(pool.pendingDetachedOpen?.windowID, primaryID)
    }
    #endif

    #if targetEnvironment(macCatalyst)
    func testMacAppCommandServerRoundTripOverUnixSocket() async throws {
        let sockPath = URL(fileURLWithPath: NSHomeDirectory())
            .appendingPathComponent("tmp/spiti-cmd-test-\(UUID().uuidString.prefix(8)).sock")
            .path
        let server = MacAppCommandServer()
        defer { server.stop() }

        let started = server.start(socketPath: sockPath) { command in
            if case .navigate(let nav) = command,
               nav.path == "/views/todos",
               nav.disposition == .newTab,
               nav.activate == false {
                return .success
            }
            return .failure("unexpected command: \(command)")
        }
        XCTAssertTrue(started)

        let response: MacAppCommandResponse = try await Task.detached {
            let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
            guard fd >= 0 else {
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
            }
            defer { Darwin.close(fd) }

            var addr = sockaddr_un()
            addr.sun_family = sa_family_t(AF_UNIX)
            withUnsafeMutableBytes(of: &addr.sun_path) { raw in
                raw.initializeMemory(as: UInt8.self, repeating: 0)
                for (idx, byte) in sockPath.utf8.enumerated() {
                    raw[idx] = byte
                }
            }
            let connected = withUnsafePointer(to: &addr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                    Darwin.connect(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
                }
            }
            guard connected == 0 else {
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
            }

            let payload = "{\"command\":\"navigate\",\"params\":{\"path\":\"/views/todos\",\"disposition\":\"new-tab\",\"activate\":false}}\n"
            _ = payload.withCString { cstr in
                Darwin.write(fd, cstr, strlen(cstr))
            }

            var buf = [UInt8](repeating: 0, count: 1024)
            let n = Darwin.read(fd, &buf, buf.count)
            guard n > 0 else {
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
            }
            return try JSONDecoder().decode(MacAppCommandResponse.self, from: Data(buf[0..<n]))
        }.value

        XCTAssertEqual(response, .success)
    }

    func testMacAppRunCommandDecodingAndRegistry() throws {
        let decoded = try JSONDecoder().decode(
            MacAppCommand.self,
            from: Data(#"{"command":"run","params":{"id":"  App.Add-Device ","activate":false}}"#.utf8)
        )
        XCTAssertEqual(decoded, .run(MacAppRunCommand(id: CommandID.addDevice, activate: false)))

        XCTAssertThrowsError(try JSONDecoder().decode(
            MacAppCommand.self,
            from: Data(#"{"command":"run","params":{"id":"   "}}"#.utf8)
        ))

        let encoded = try JSONEncoder().encode(MacAppCommandResponse.success(result: "spiti://pair/abc"))
        let roundTripped = try JSONDecoder().decode(MacAppCommandResponse.self, from: encoded)
        XCTAssertEqual(roundTripped, .success(result: "spiti://pair/abc"))

        XCTAssertTrue(CommandRegistry.builtIns.contains(where: { $0.id == CommandID.addDevice }))
    }
    #endif

    // MARK: - Reconciliation

    @MainActor
    func testEnableAndIdempotentReconcileAndUpdateAndDelete() async throws {
        let dir = try makeTempDir()
        let client = MockEventKitCalendarClient()
        let coordinator = AppleCalendarMirrorCoordinator(rootDirectory: dir, client: client)

        let groupID = UUID()
        let view = makeCalendarView(title: "Family Calendar")
        let baseDate = Date(timeIntervalSince1970: 1_800_000_000)

        let item1 = makeItem(id: "date:trips/crete.md", path: "trips/crete.md", title: "Ferry to Chania", propertyKey: "date", propertyType: .date, start: baseDate)
        let item2 = makeItem(id: "due:bills/rent.md", path: "bills/rent.md", title: "Pay Rent", propertyKey: "due", propertyType: .date, start: baseDate.addingTimeInterval(86_400))

        let firstStats = try await coordinator.enable(
            view: view,
            items: [item1, item2],
            groupID: groupID,
            groupName: "Home",
            now: baseDate
        )
        XCTAssertEqual(firstStats, AppleCalendarReconcileStats(inserted: 2, updated: 0, deleted: 0, unchanged: 0))
        XCTAssertTrue(coordinator.isEnabled(for: view.id))

        let calID = try XCTUnwrap(coordinator.config(for: view.id)?.calendarIdentifier)
        XCTAssertEqual(client.calendars[calID]?.title, "Spiti+ · Home · Family Calendar")
        let savedEvents = client.eventsByCalendar[calID] ?? []
        XCTAssertEqual(savedEvents.count, 2)
        XCTAssertTrue(savedEvents.contains(where: { $0.title == "Pay Rent" }))
        XCTAssertTrue(savedEvents.allSatisfy { SpitiNoteDeepLink.isSpitiNoteURL($0.url) })

        // Unrelated non-Spiti event must never be touched
        try client.saveEvent(
            ManagedCalendarEventRecord(
                eventIdentifier: nil,
                title: "Personal Dentist",
                startDate: baseDate,
                endDate: baseDate.addingTimeInterval(3600),
                isAllDay: false,
                url: URL(string: "https://dentist.example.com"),
                notes: nil
            ),
            inCalendar: calID
        )

        let secondStats = try await coordinator.reconcile(
            view: view,
            items: [item1, item2],
            groupID: groupID,
            groupName: "Home",
            now: baseDate
        )
        XCTAssertEqual(secondStats, AppleCalendarReconcileStats(inserted: 0, updated: 0, deleted: 0, unchanged: 2))

        let item1Updated = makeItem(id: "date:trips/crete.md", path: "trips/crete.md", title: "Overnight Ferry to Chania", propertyKey: "date", propertyType: .date, start: baseDate)
        let thirdStats = try await coordinator.reconcile(
            view: view,
            items: [item1Updated],
            groupID: groupID,
            groupName: "Home",
            now: baseDate
        )
        XCTAssertEqual(thirdStats, AppleCalendarReconcileStats(inserted: 0, updated: 1, deleted: 1, unchanged: 0))
        let remaining = client.eventsByCalendar[calID] ?? []
        XCTAssertEqual(remaining.count, 2)
        XCTAssertTrue(remaining.contains(where: { $0.title == "Overnight Ferry to Chania" }))
        XCTAssertTrue(remaining.contains(where: { $0.title == "Personal Dentist" }))
    }

    @MainActor
    func testAllDayEventsCompareEqualAfterEventKitEndOfDayNormalization() async throws {
        let dir = try makeTempDir()
        let client = MockEventKitCalendarClient()
        client.normalizeAllDayEndLikeEventKit = true
        let coordinator = AppleCalendarMirrorCoordinator(rootDirectory: dir, client: client)

        let view = makeCalendarView(title: "Calendar")
        let dayStart = Calendar.current.startOfDay(for: Date(timeIntervalSince1970: 1_800_000_000))
        let multiEnd = Calendar.current.date(byAdding: .day, value: 2, to: dayStart)!
        let single = makeItem(id: "date:a.md", path: "a.md", title: "Single Day", propertyKey: "date", propertyType: .date, start: dayStart, end: dayStart, isAllDay: true)
        let multi = makeItem(id: "range:b.md", path: "b.md", title: "Multi Day", propertyKey: "date-range", propertyType: .dateRange, start: dayStart, end: multiEnd, isAllDay: true)

        _ = try await coordinator.enable(view: view, items: [single, multi], groupID: nil, groupName: nil, now: dayStart)
        let second = try await coordinator.reconcile(view: view, items: [single, multi], groupID: nil, groupName: nil, now: dayStart)
        XCTAssertEqual(second, AppleCalendarReconcileStats(inserted: 0, updated: 0, deleted: 0, unchanged: 2))
    }

    @MainActor
    func testFarFutureOrPastItemsDoNotDuplicateAcrossReconciles() async throws {
        let dir = try makeTempDir()
        let client = MockEventKitCalendarClient()
        let coordinator = AppleCalendarMirrorCoordinator(rootDirectory: dir, client: client)

        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let farFuture = Calendar.current.date(byAdding: .year, value: 8, to: now)!
        let farPast = Calendar.current.date(byAdding: .year, value: -5, to: now)!
        let view = makeCalendarView(title: "Long Range")
        let items = [
            makeItem(id: "date:past.md", path: "past.md", title: "Past Milestone", start: farPast),
            makeItem(id: "date:future.md", path: "future.md", title: "Passport Renewal", start: farFuture),
        ]

        let s1 = try await coordinator.enable(view: view, items: items, groupID: nil, groupName: nil, now: now)
        XCTAssertEqual(s1, AppleCalendarReconcileStats(inserted: 2, updated: 0, deleted: 0, unchanged: 0))

        let s2 = try await coordinator.reconcile(view: view, items: items, groupID: nil, groupName: nil, now: now)
        XCTAssertEqual(s2, AppleCalendarReconcileStats(inserted: 0, updated: 0, deleted: 0, unchanged: 2))
        let calID = try XCTUnwrap(coordinator.config(for: view.id)?.calendarIdentifier)
        XCTAssertEqual(client.eventsByCalendar[calID]?.count, 2)
    }

    @MainActor
    func testTwoViewsWithSameTitleUseDistinctCalendarsWithoutWipingEvents() async throws {
        let dir = try makeTempDir()
        let client = MockEventKitCalendarClient()
        let coordinator = AppleCalendarMirrorCoordinator(rootDirectory: dir, client: client)

        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let viewA = makeCalendarView(id: "view-a", title: "Trips")
        let viewB = makeCalendarView(id: "view-b", title: "Trips")
        let itemA = makeItem(id: "date:a.md", path: "a.md", title: "Crete", start: now)
        let itemB = makeItem(id: "date:b.md", path: "b.md", title: "Alps", start: now)

        _ = try await coordinator.enable(view: viewA, items: [itemA], groupID: nil, groupName: "Home", now: now)
        let statsB = try await coordinator.enable(view: viewB, items: [itemB], groupID: nil, groupName: "Home", now: now)

        let calA = try XCTUnwrap(coordinator.config(for: viewA.id)?.calendarIdentifier)
        let calB = try XCTUnwrap(coordinator.config(for: viewB.id)?.calendarIdentifier)
        XCTAssertNotEqual(calA, calB)
        XCTAssertEqual(client.calendars.count, 2)
        XCTAssertEqual(statsB.deleted, 0)
        XCTAssertEqual(client.eventsByCalendar[calA]?.map(\.title), ["Crete"])
        XCTAssertEqual(client.eventsByCalendar[calB]?.map(\.title), ["Alps"])
    }

    @MainActor
    func testFailedEnableRollsBackEnabledStateAndRecordsError() async throws {
        let dir = try makeTempDir()
        let client = MockEventKitCalendarClient()
        client.createCalendarError = AppleCalendarMirrorError.noWritableCalendarSource
        let coordinator = AppleCalendarMirrorCoordinator(rootDirectory: dir, client: client)
        let view = makeCalendarView(title: "Calendar")

        do {
            _ = try await coordinator.enable(view: view, items: [], groupID: nil, groupName: nil)
            XCTFail("Expected noWritableCalendarSource error")
        } catch let error as AppleCalendarMirrorError {
            XCTAssertEqual(error, .noWritableCalendarSource)
        }
        XCTAssertFalse(coordinator.isEnabled(for: view.id))
        XCTAssertNil(coordinator.statusSubtitle(for: view.id))
        XCTAssertNotNil(coordinator.config(for: view.id)?.lastError)
    }

    @MainActor
    func testReconcileAllEnabledRecordsErrorInsteadOfClaimingSynced() async throws {
        let dir = try makeTempDir()
        let client = MockEventKitCalendarClient()
        let coordinator = AppleCalendarMirrorCoordinator(rootDirectory: dir, client: client)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let view = makeCalendarView(title: "Calendar")

        _ = try await coordinator.enable(view: view, items: [], groupID: nil, groupName: nil, now: now)
        XCTAssertEqual(coordinator.statusSubtitle(for: view.id), "Synced to Spiti+ · Calendar")

        client.saveEventError = AppleCalendarMirrorError.saveFailed("disk full")
        let newItem = makeItem(id: "date:x.md", path: "x.md", title: "Trip", start: now)
        await coordinator.reconcileAllEnabled(views: [view], evaluate: { _ in [newItem] }, groupID: nil, groupName: nil, now: now)

        XCTAssertNotEqual(coordinator.statusSubtitle(for: view.id), "Synced to Spiti+ · Calendar")
        XCTAssertTrue(coordinator.statusSubtitle(for: view.id)?.contains("disk full") == true)
    }

    @MainActor
    func testWorkspaceStoreLocalMutationsReconcileMirror() async throws {
        let dir = try makeTempDir()
        let client = MockEventKitCalendarClient()
        let store = try WorkspaceStore(rootDirectory: dir)
        let mirror = AppleCalendarMirrorController(store: store, rootDirectory: dir, client: client)
        mirror.debounceMilliseconds = 0

        let calendarView = makeCalendarView(id: "views/my-cal.md", title: "My Cal")
        try store.saveViewNote(calendarView, at: calendarView.id)
        _ = try await mirror.enable(
            view: calendarView,
            items: store.evaluateView(calendarView).calendarItems
        )

        let before = client.fetchCallCount
        store.edit("trip.md", text: "---\ndate: 2026-07-10\n---\n# Summer Trip\n")
        await mirror.waitForPendingReconcile()
        XCTAssertGreaterThan(client.fetchCallCount, before)
        let calID = try XCTUnwrap(mirror.config(for: calendarView.id)?.calendarIdentifier)
        XCTAssertEqual(client.eventsByCalendar[calID]?.map(\.title), ["Summer Trip"])

        let afterEdit = client.fetchCallCount
        try store.softDelete("trip.md")
        await mirror.waitForPendingReconcile()
        XCTAssertGreaterThan(client.fetchCallCount, afterEdit)
        XCTAssertTrue(client.eventsByCalendar[calID]?.isEmpty == true)
    }

    @MainActor
    func testPermissionDeniedThrowsAndDoesNotEnable() async throws {
        let dir = try makeTempDir()
        let client = MockEventKitCalendarClient()
        client.authState = .notDetermined
        client.requestAccessResult = false
        let coordinator = AppleCalendarMirrorCoordinator(rootDirectory: dir, client: client)

        let view = makeCalendarView()
        do {
            _ = try await coordinator.enable(view: view, items: [], groupID: nil, groupName: nil)
            XCTFail("Expected permissionDenied error")
        } catch let error as AppleCalendarMirrorError {
            XCTAssertEqual(error, .permissionDenied)
        }
        XCTAssertFalse(coordinator.isEnabled(for: view.id))
        XCTAssertTrue(client.calendars.isEmpty)
    }

    @MainActor
    func testDisableRemovesOrKeepsManagedCalendar() async throws {
        let dir = try makeTempDir()
        let client = MockEventKitCalendarClient()
        let coordinator = AppleCalendarMirrorCoordinator(rootDirectory: dir, client: client)
        let view = makeCalendarView()

        _ = try await coordinator.enable(view: view, items: [], groupID: nil, groupName: nil)
        let calID = try XCTUnwrap(coordinator.config(for: view.id)?.calendarIdentifier)
        XCTAssertNotNil(client.calendars[calID])

        coordinator.disable(viewID: view.id, removeCalendar: true)
        await coordinator.waitForPendingBackgroundWork()
        XCTAssertFalse(coordinator.isEnabled(for: view.id))
        XCTAssertNil(client.calendars[calID])

        _ = try await coordinator.enable(view: view, items: [], groupID: nil, groupName: nil)
        let calID2 = try XCTUnwrap(coordinator.config(for: view.id)?.calendarIdentifier)
        coordinator.disable(viewID: view.id, removeCalendar: false)
        await coordinator.waitForPendingBackgroundWork()
        XCTAssertFalse(coordinator.isEnabled(for: view.id))
        XCTAssertNotNil(client.calendars[calID2])
    }

    @MainActor
    func testReconcileRunsOffMainThreadBatchesCommitsAndExposesSyncingViewIDs() async throws {
        let dir = try makeTempDir()
        let client = MockEventKitCalendarClient()
        let coordinator = AppleCalendarMirrorCoordinator(rootDirectory: dir, client: client)
        let view = makeCalendarView(title: "Family")
        let baseDate = Date(timeIntervalSince1970: 1_800_000_000)
        let items = [
            makeItem(id: "date:a.md", path: "a.md", title: "Event A", start: baseDate),
            makeItem(id: "date:b.md", path: "b.md", title: "Event B", start: baseDate.addingTimeInterval(86_400)),
        ]

        let fetchStarted = expectation(description: "fetchEvents started off main thread")
        let gate = DispatchSemaphore(value: 0)
        client.fetchGate = gate
        client.onFetchEventsStarted = {
            fetchStarted.fulfill()
        }

        let enableTask = Task { @MainActor in
            try await coordinator.enable(view: view, items: items, groupID: nil, groupName: nil, now: baseDate)
        }

        await fulfillment(of: [fetchStarted], timeout: 2.0)
        XCTAssertTrue(coordinator.syncingViewIDs.contains(view.id))
        XCTAssertEqual(coordinator.statusSubtitle(for: view.id), "Syncing…")
        XCTAssertTrue(client.fetchRanOffMainThread)

        gate.signal()
        let stats = try await enableTask.value
        XCTAssertEqual(stats.inserted, 2)
        XCTAssertFalse(coordinator.syncingViewIDs.contains(view.id))
        XCTAssertEqual(client.batchedSaveCount, 2)
        XCTAssertEqual(client.commitCallCount, 1)
    }

    // MARK: - RFC 5545 .ics Export

    func testICalendarExporterProducesValidAllDayAndTimedEvents() throws {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(secondsFromGMT: 0)!
        let start = utc.date(from: DateComponents(year: 2026, month: 7, day: 10, hour: 14, minute: 30))!
        let end = utc.date(from: DateComponents(year: 2026, month: 7, day: 10, hour: 16, minute: 0))!

        let allDay = makeItem(id: "date:trips/crete.md", path: "trips/crete.md", title: "Arrival, Crete; Day 1\rBonus", propertyKey: "date", propertyType: .date, start: start, end: start, isAllDay: true)
        let timed = makeItem(id: "range:trips/dinner.md", path: "trips/dinner.md", title: "Dinner", propertyKey: "date-range", propertyType: .dateRange, start: start, end: end, isAllDay: false)

        let data = try XCTUnwrap(ICalendarExporter.export(
            items: [allDay, timed],
            viewTitle: "Summer\rTrip",
            groupID: nil,
            now: start,
            calendar: utc
        ))
        let text = try XCTUnwrap(String(data: data, encoding: .utf8))

        XCTAssertTrue(text.contains("BEGIN:VCALENDAR\r\n"))
        XCTAssertTrue(text.contains("END:VCALENDAR\r\n"))
        XCTAssertTrue(text.contains("DTSTART;VALUE=DATE:20260710\r\n"))
        XCTAssertTrue(text.contains("DTEND;VALUE=DATE:20260711\r\n"))
        XCTAssertTrue(text.contains("SUMMARY:Arrival\\, Crete\\; Day 1\\nBonus\r\n"))
        XCTAssertTrue(text.contains("X-WR-CALNAME:Summer\\nTrip\r\n"))
        XCTAssertFalse(text.replacingOccurrences(of: "\r\n", with: "").contains("\r"))
        XCTAssertTrue(text.contains("DTSTART:20260710T143000Z\r\n"))
        XCTAssertTrue(text.contains("DTEND:20260710T160000Z\r\n"))
        XCTAssertTrue(text.contains("URL:spiti://note?"))
        XCTAssertEqual(ICalendarExporter.suggestedFilename(for: "Summer Trip"), "summer-trip.ics")
    }

    func testICalendarExporterUsesGregorianDatesEvenUnderNonGregorianCalendarAndReturnsNilWhenEmpty() throws {
        var buddhist = Calendar(identifier: .buddhist)
        buddhist.timeZone = TimeZone(secondsFromGMT: 0)!
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = TimeZone(secondsFromGMT: 0)!
        let start = gregorian.date(from: DateComponents(year: 2026, month: 7, day: 10))!
        let item = makeItem(id: "date:a.md", path: "a.md", title: "Trip", start: start, end: start, isAllDay: true)

        let data = try XCTUnwrap(ICalendarExporter.export(
            items: [item],
            viewTitle: "Calendar",
            groupID: nil,
            now: start,
            calendar: buddhist
        ))
        let text = try XCTUnwrap(String(data: data, encoding: .utf8))
        XCTAssertTrue(text.contains("DTSTART;VALUE=DATE:20260710\r\n"))
        XCTAssertTrue(text.contains("DTEND;VALUE=DATE:20260711\r\n"))

        XCTAssertNil(ICalendarExporter.export(items: [], viewTitle: "Empty", groupID: nil, now: start))
    }

    func testTimedSegmentUsesWallClockMinutesAcrossSpringForwardDST() throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        // 2026-03-08 is US spring-forward day (02:00 -> 03:00, 23-hour day).
        let start = try XCTUnwrap(cal.date(from: DateComponents(year: 2026, month: 3, day: 8, hour: 9, minute: 0)))
        let end = try XCTUnwrap(cal.date(from: DateComponents(year: 2026, month: 3, day: 8, hour: 10, minute: 30)))
        let item = makeItem(id: "range:dst.md", path: "dst.md", title: "Breakfast", start: start, end: end, isAllDay: false)

        let segment = try XCTUnwrap(item.timedSegment(on: start, calendar: cal))
        XCTAssertEqual(segment.startMinute, 9 * 60)
        XCTAssertEqual(segment.endMinute, 10 * 60 + 30)
    }

    func testICalendarExporterFoldsLongLinesAndSanitizesUID() throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        let start = try XCTUnwrap(cal.date(from: DateComponents(year: 2026, month: 7, day: 10)))
        let longPath = "projects/summer-vacation-2026/crete-itinerary/very-long-note-filename-exceeding-seventy-five-octets.md"
        let item = makeItem(id: "date:\(longPath)", path: longPath, title: "Trip", start: start, end: start, isAllDay: true)
        let groupID = UUID()

        let data = try XCTUnwrap(ICalendarExporter.export(
            items: [item],
            viewTitle: "Calendar",
            groupID: groupID,
            now: start,
            calendar: cal
        ))
        let text = try XCTUnwrap(String(data: data, encoding: .utf8))
        for rawLine in text.components(separatedBy: "\r\n") where !rawLine.isEmpty {
            XCTAssertLessThanOrEqual(rawLine.utf8.count, 75, "Line exceeded 75 octets: \(rawLine)")
        }
        let unfolded = text.replacingOccurrences(of: "\r\n ", with: "")
        XCTAssertTrue(unfolded.contains("URL:spiti://note?"))
        let uidLine = try XCTUnwrap(unfolded.components(separatedBy: "\r\n").first { $0.hasPrefix("UID:") })
        XCTAssertFalse(uidLine.contains("/"))
        XCTAssertFalse(uidLine.contains(" "))
    }

    @MainActor
    func testMirrorReconcileResolvesExtendsAndMoveRemapsMirrorKey() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let client = MockEventKitCalendarClient()
        let store = try WorkspaceStore(rootDirectory: dir)
        let mirror = AppleCalendarMirrorController(store: store, rootDirectory: dir, client: client)
        mirror.debounceMilliseconds = 0

        let todayISO = NoteDocument.formatISODate(Date())
        store.edit("trips/flight.md", text: "---\ndate: \(todayISO)\n---\n# Flight to Athens\n")
        store.edit("work/standup.md", text: "---\ndate: \(todayISO)\n---\n# Daily Standup\n")

        let baseCalendar = WorkspaceView(
            id: "views/base-calendar.md",
            title: "Base Calendar",
            filter: FilterGroup(match: .all, children: [
                .rule(FilterRule(field: .path, op: .startsWith, value: .string("trips")))
            ]),
            viewAs: .calendar
        )
        try store.saveViewNote(baseCalendar, at: baseCalendar.id)

        let extendedCalendar = WorkspaceView(
            id: "views/trips-calendar.md",
            title: "Trips Calendar",
            extendsPath: baseCalendar.id,
            viewAs: .calendar
        )
        try store.saveViewNote(extendedCalendar, at: extendedCalendar.id)

        let resolved = try XCTUnwrap(store.resolveView(at: extendedCalendar.id)?.resolvedView)
        let initialItems = store.evaluateView(resolved).calendarItems
        XCTAssertEqual(initialItems.map(\.pagePath), ["trips/flight.md"])

        try await mirror.enable(
            view: resolved,
            items: initialItems
        )
        let calID = try XCTUnwrap(mirror.config(for: extendedCalendar.id)?.calendarIdentifier)
        XCTAssertEqual((client.eventsByCalendar[calID] ?? []).map(\.title), ["Flight to Athens"])

        // Reconciling via AppleCalendarMirrorController must resolve `extends` (not evaluate raw view without base filter).
        mirror.reconcileIfNeeded()
        await mirror.waitForPendingReconcile()
        XCTAssertEqual(
            (client.eventsByCalendar[calID] ?? []).map(\.title),
            ["Flight to Athens"],
            "Reconcile must honor base view's path filter via resolveView"
        )

        // Moving the mirrored view note to another directory must remap its mirror key instead of deleting the calendar.
        let viewNode = WorkspaceSidebarNode(
            id: extendedCalendar.id,
            title: extendedCalendar.title,
            notePath: extendedCalendar.id,
            logicalPath: "/views/trips-calendar",
            childDirectory: "views/trips-calendar",
            isDirectory: false,
            iconKind: .document,
            icon: nil,
            children: nil
        )
        let moveResult = try XCTUnwrap(store.moveNode(viewNode, toDirectory: "trips"))
        let movedPath = moveResult.primaryNewPath
        await mirror.waitForPendingReconcile()

        XCTAssertNil(mirror.config(for: extendedCalendar.id))
        XCTAssertTrue(mirror.isEnabled(for: movedPath))
        XCTAssertEqual(mirror.config(for: movedPath)?.calendarIdentifier, calID)
        XCTAssertEqual((client.eventsByCalendar[calID] ?? []).map(\.title), ["Flight to Athens"])
    }
}
