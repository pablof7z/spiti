import Foundation
import XCTest
@testable import Spiti

private final class MockEventKitCalendarClient: EventKitCalendarClient {
    var authState: AppleCalendarAuthState = .fullAccess
    var requestAccessResult: Bool = true
    var calendars: [String: ManagedCalendarRecord] = [:]
    var eventsByCalendar: [String: [ManagedCalendarEventRecord]] = [:]
    var nextID = 1

    func authorizationState() -> AppleCalendarAuthState {
        authState
    }

    func requestFullAccess() async throws -> Bool {
        if requestAccessResult {
            authState = .fullAccess
            return true
        } else {
            authState = .denied
            return false
        }
    }

    func findCalendar(identifier: String?, fallbackTitle: String) -> ManagedCalendarRecord? {
        if let identifier, let cal = calendars[identifier] {
            return cal
        }
        return calendars.values.first(where: { $0.title == fallbackTitle })
    }

    func createCalendar(title: String) throws -> ManagedCalendarRecord {
        let id = "cal-\(nextID)"
        nextID += 1
        let record = ManagedCalendarRecord(identifier: id, title: title)
        calendars[id] = record
        eventsByCalendar[id] = []
        return record
    }

    func renameCalendar(identifier: String, title: String) throws {
        guard var cal = calendars[identifier] else { return }
        cal.title = title
        calendars[identifier] = cal
    }

    func removeCalendar(identifier: String) throws {
        calendars.removeValue(forKey: identifier)
        eventsByCalendar.removeValue(forKey: identifier)
    }

    func fetchEvents(inCalendar identifier: String, from start: Date, to end: Date) -> [ManagedCalendarEventRecord] {
        eventsByCalendar[identifier] ?? []
    }

    func saveEvent(_ event: ManagedCalendarEventRecord, inCalendar identifier: String) throws {
        var list = eventsByCalendar[identifier] ?? []
        if let existingID = event.eventIdentifier,
           let idx = list.firstIndex(where: { $0.eventIdentifier == existingID }) {
            list[idx] = event
        } else {
            let assignedID = "evt-\(nextID)"
            nextID += 1
            let saved = ManagedCalendarEventRecord(
                eventIdentifier: assignedID,
                title: event.title,
                startDate: event.startDate,
                endDate: event.endDate,
                isAllDay: event.isAllDay,
                url: event.url,
                notes: event.notes
            )
            list.append(saved)
        }
        eventsByCalendar[identifier] = list
    }

    func deleteEvent(identifier: String) throws {
        for (calID, var list) in eventsByCalendar {
            list.removeAll { $0.eventIdentifier == identifier }
            eventsByCalendar[calID] = list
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

    private func makeCalendarView(id: String = "default-calendar", title: String = "Calendar") -> SavedView {
        SavedView(
            id: id,
            title: title,
            icon: "calendar",
            scope: .household,
            isPinned: true,
            filter: FilterGroup(),
            sort: .defaultDueAscending,
            viewAs: .calendar,
            calendarLayout: .month,
            showMatchingCount: false,
            showUnreadIndicator: false,
            order: 0
        )
    }

    private func makeItem(
        id: String,
        path: String,
        title: String,
        kind: WorkspaceCalendarItemKind = .date,
        start: Date,
        end: Date? = nil,
        isAllDay: Bool = true
    ) -> WorkspaceCalendarItem {
        WorkspaceCalendarItem(
            id: id,
            pagePath: path,
            title: title,
            icon: nil,
            isContact: false,
            directoryLabel: nil,
            topLevelFolder: nil,
            updatedAt: start,
            dueDate: kind == .due ? start : nil,
            kind: kind,
            startDate: start,
            endDate: end ?? start,
            isAllDay: isAllDay,
            effectiveTags: [],
            effectiveMemberIDs: [],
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
    }

    // MARK: - Reconciliation

    @MainActor
    func testEnableAndIdempotentReconcileAndUpdateAndDelete() async throws {
        let dir = try makeTempDir()
        let client = MockEventKitCalendarClient()
        let coordinator = AppleCalendarMirrorCoordinator(rootDirectory: dir, client: client)

        let groupID = UUID()
        let view = makeCalendarView(title: "Family Calendar")
        let baseDate = Date(timeIntervalSince1970: 1_800_000_000)

        let item1 = makeItem(id: "date:trips/crete.md", path: "trips/crete.md", title: "Ferry to Chania", kind: .date, start: baseDate)
        let item2 = makeItem(id: "due:bills/rent.md", path: "bills/rent.md", title: "Pay Rent", kind: .due, start: baseDate.addingTimeInterval(86_400))

        // 1. Enable inserts both items into a newly created managed calendar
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
        XCTAssertTrue(savedEvents.contains(where: { $0.title == "Due: Pay Rent" }))
        XCTAssertTrue(savedEvents.allSatisfy { SpitiNoteDeepLink.isSpitiNoteURL($0.url) })

        // Add an unrelated non-Spiti event to verify reconciliation never touches it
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

        // 2. Re-running with identical items is completely idempotent
        let secondStats = try coordinator.reconcile(
            view: view,
            items: [item1, item2],
            groupID: groupID,
            groupName: "Home",
            now: baseDate
        )
        XCTAssertEqual(secondStats, AppleCalendarReconcileStats(inserted: 0, updated: 0, deleted: 0, unchanged: 2))

        // 3. Updating item1 title and removing item2 updates in place, deletes item2, keeps non-Spiti event
        let item1Updated = makeItem(id: "date:trips/crete.md", path: "trips/crete.md", title: "Overnight Ferry to Chania", kind: .date, start: baseDate)
        let thirdStats = try coordinator.reconcile(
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
        XCTAssertFalse(coordinator.isEnabled(for: view.id))
        XCTAssertNil(client.calendars[calID])

        // Re-enable and disable with removeCalendar: false
        _ = try await coordinator.enable(view: view, items: [], groupID: nil, groupName: nil)
        let calID2 = try XCTUnwrap(coordinator.config(for: view.id)?.calendarIdentifier)
        coordinator.disable(viewID: view.id, removeCalendar: false)
        XCTAssertFalse(coordinator.isEnabled(for: view.id))
        XCTAssertNotNil(client.calendars[calID2])
    }

    // MARK: - RFC 5545 .ics Export

    func testICalendarExporterProducesValidAllDayAndTimedEvents() throws {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(secondsFromGMT: 0)!
        let start = utc.date(from: DateComponents(year: 2026, month: 7, day: 10, hour: 14, minute: 30))!
        let end = utc.date(from: DateComponents(year: 2026, month: 7, day: 10, hour: 16, minute: 0))!

        let allDay = makeItem(id: "date:trips/crete.md", path: "trips/crete.md", title: "Arrival, Crete; Day 1", kind: .date, start: start, end: start, isAllDay: true)
        let timed = makeItem(id: "range:trips/dinner.md", path: "trips/dinner.md", title: "Dinner", kind: .dateRange, start: start, end: end, isAllDay: false)

        let data = ICalendarExporter.export(
            items: [allDay, timed],
            viewTitle: "Summer Trip",
            groupID: nil,
            now: start,
            calendar: utc
        )
        let text = try XCTUnwrap(String(data: data, encoding: .utf8))

        XCTAssertTrue(text.contains("BEGIN:VCALENDAR\r\n"))
        XCTAssertTrue(text.contains("END:VCALENDAR\r\n"))
        XCTAssertTrue(text.contains("DTSTART;VALUE=DATE:20260710\r\n"))
        XCTAssertTrue(text.contains("DTEND;VALUE=DATE:20260711\r\n"))
        XCTAssertTrue(text.contains("SUMMARY:Arrival\\, Crete\\; Day 1\r\n"))
        XCTAssertTrue(text.contains("DTSTART:20260710T143000Z\r\n"))
        XCTAssertTrue(text.contains("DTEND:20260710T160000Z\r\n"))
        XCTAssertTrue(text.contains("URL:spiti://note?"))
        XCTAssertEqual(ICalendarExporter.suggestedFilename(for: "Summer Trip"), "summer-trip.ics")
    }
}
