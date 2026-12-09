import XCTest
@testable import Spiti

final class CalendarTests: XCTestCase {
    private var calendar: Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone.current
        cal.firstWeekday = 2 // Monday
        return cal
    }

    private func date(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 0, _ min: Int = 0) -> Date {
        var comps = DateComponents(year: y, month: m, day: d, hour: h, minute: min)
        comps.calendar = calendar
        return calendar.date(from: comps)!
    }

    // MARK: - Frontmatter Date & Date-Range Extraction

    func testExtractsDateDueAndDateRangeItemsIncludingMultipleOnSamePage() {
        let index = WorkspaceIndex.build(
            paths: [
                "README.md",
                "events/school-play.md",
                "bills/electric.md",
                "trips/kalymnos.md",
                "meetings/plumber.md",
                "contacts/maria.md",
                "notes/undated.md",
                "notes/malformed.md",
            ],
            textForPath: { path in
                switch path {
                case "README.md":
                    return "# Home\nPlain note without dates."
                case "events/school-play.md":
                    return """
                    ---
                    date: 2026-12-15
                    icon: "🎭"
                    ---
                    # School Play
                    Bring camera #family
                    """
                case "bills/electric.md":
                    return """
                    ---
                    due: 2026-12-10
                    "status": "open"
                    ---
                    # Pay Electricity
                    Monthly bill #bills
                    """
                case "trips/kalymnos.md":
                    return """
                    ---
                    due: 2026-12-12
                    date-range: 2026-12-20 to 2026-12-24
                    ---
                    # Kalymnos Trip
                    Pack climbing gear #travel #family
                    """
                case "meetings/plumber.md":
                    return """
                    ---
                    date-range: 2026-12-15 09:30 - 11:00
                    ---
                    # Plumber Visit
                    Kitchen sink inspection #home
                    """
                case "contacts/maria.md":
                    return """
                    ---
                    type: contact
                    due: 2026-12-16
                    "role": "Plumber"
                    ---
                    # Maria
                    Follow up #home
                    """
                case "notes/undated.md":
                    return "# Just Ideas\nNo frontmatter dates."
                case "notes/malformed.md":
                    return """
                    ---
                    date: 2026-02-30
                    date-range: 2026-12-24 to 2026-12-20
                    ---
                    # Malformed
                    Should be safely ignored.
                    """
                default:
                    return ""
                }
            },
            modifiedAtForPath: { _ in Date() }
        )

        let items = index.calendar.items
        // Expected: school-play (date), electric (due), kalymnos (due + date-range), plumber (date-range), maria (due) = 6
        XCTAssertEqual(items.count, 6)
        XCTAssertEqual(Set(items.map(\.id)), Set([
            "events/school-play.md#date",
            "bills/electric.md#due",
            "trips/kalymnos.md#due",
            "trips/kalymnos.md#date-range",
            "meetings/plumber.md#date-range",
            "contacts/maria.md#due",
        ]))

        let play = items.first { $0.id == "events/school-play.md#date" }!
        XCTAssertEqual(play.kind, .date)
        XCTAssertTrue(play.isAllDay)
        XCTAssertEqual(play.icon, "🎭")
        XCTAssertTrue(play.spansDay(date(2026, 12, 15), calendar: calendar))
        XCTAssertFalse(play.spansDay(date(2026, 12, 16), calendar: calendar))

        let trip = items.first { $0.id == "trips/kalymnos.md#date-range" }!
        XCTAssertEqual(trip.kind, .dateRange)
        XCTAssertTrue(trip.isAllDay)
        XCTAssertTrue(trip.isMultiDay(calendar: calendar))
        for d in 20...24 {
            XCTAssertTrue(trip.spansDay(date(2026, 12, d), calendar: calendar), "Trip should span Dec \(d)")
        }
        XCTAssertFalse(trip.spansDay(date(2026, 12, 19), calendar: calendar))
        XCTAssertFalse(trip.spansDay(date(2026, 12, 25), calendar: calendar))

        let visit = items.first { $0.id == "meetings/plumber.md#date-range" }!
        XCTAssertEqual(visit.kind, .dateRange)
        XCTAssertFalse(visit.isAllDay)
        let seg = visit.timedSegment(on: date(2026, 12, 15), calendar: calendar)
        XCTAssertEqual(seg?.startMinute, 9 * 60 + 30)
        XCTAssertEqual(seg?.endMinute, 11 * 60)
    }

    func testMultiDayTimedDateRangeSpansPartialAndFullDays() {
        let range = WorkspaceDateRange.parse("2026-12-15 14:00 to 2026-12-17 16:00", calendar: calendar)
        XCTAssertNotNil(range)
        XCTAssertEqual(range?.hasTime, true)

        let item = WorkspaceCalendarItem(
            id: "trip.md#date-range",
            pagePath: "trip.md",
            title: "Retreat",
            icon: nil,
            isContact: false,
            directoryLabel: nil,
            topLevelFolder: nil,
            updatedAt: Date(),
            dueDate: nil,
            kind: .dateRange,
            startDate: range!.start,
            endDate: range!.end,
            isAllDay: false,
            effectiveTags: [],
            effectiveMemberIDs: [],
            mentionedFallbackNames: [],
            frontmatterProperties: [:]
        )

        let seg15 = item.timedSegment(on: date(2026, 12, 15), calendar: calendar)
        XCTAssertEqual(seg15?.startMinute, 14 * 60)
        XCTAssertEqual(seg15?.endMinute, 24 * 60)

        let seg16 = item.timedSegment(on: date(2026, 12, 16), calendar: calendar)
        XCTAssertEqual(seg16?.startMinute, 0)
        XCTAssertEqual(seg16?.endMinute, 24 * 60)

        let seg17 = item.timedSegment(on: date(2026, 12, 17), calendar: calendar)
        XCTAssertEqual(seg17?.startMinute, 0)
        XCTAssertEqual(seg17?.endMinute, 16 * 60)

        XCTAssertNil(item.timedSegment(on: date(2026, 12, 18), calendar: calendar))
    }

    func testMultiDayRangeCrossingMonthAndYearBoundaries() {
        let range = WorkspaceDateRange.parse("2026-12-29 .. 2027-01-03", calendar: calendar)!
        let item = WorkspaceCalendarItem(
            id: "nye.md#date-range",
            pagePath: "nye.md",
            title: "New Year Holiday",
            icon: nil,
            isContact: false,
            directoryLabel: nil,
            topLevelFolder: nil,
            updatedAt: Date(),
            dueDate: nil,
            kind: .dateRange,
            startDate: range.start,
            endDate: range.end,
            isAllDay: true,
            effectiveTags: [],
            effectiveMemberIDs: [],
            mentionedFallbackNames: [],
            frontmatterProperties: [:]
        )

        XCTAssertTrue(item.overlaps(rangeStart: date(2026, 12, 1), rangeEndExclusive: date(2027, 1, 1), calendar: calendar))
        XCTAssertTrue(item.overlaps(rangeStart: date(2027, 1, 1), rangeEndExclusive: date(2027, 2, 1), calendar: calendar))
        XCTAssertFalse(item.overlaps(rangeStart: date(2027, 2, 1), rangeEndExclusive: date(2027, 3, 1), calendar: calendar))
    }

    // MARK: - Overlap Layout

    func testOverlapLayoutAssignsSideBySideColumns() {
        func timedItem(_ id: String, _ startH: Int, _ endH: Int) -> WorkspaceCalendarItem {
            WorkspaceCalendarItem(
                id: id,
                pagePath: "\(id).md",
                title: id,
                icon: nil,
                isContact: false,
                directoryLabel: nil,
                topLevelFolder: nil,
                updatedAt: Date(),
                dueDate: nil,
                kind: .dateRange,
                startDate: date(2026, 12, 15, startH, 0),
                endDate: date(2026, 12, 15, endH, 0),
                isAllDay: false,
                effectiveTags: [],
                effectiveMemberIDs: [],
                mentionedFallbackNames: [],
                frontmatterProperties: [:]
            )
        }

        let day = date(2026, 12, 15)
        let layouts = WorkspaceCalendarSnapshot.overlapLayout(
            for: [
                timedItem("a", 9, 11),
                timedItem("b", 10, 12),
                timedItem("c", 14, 15),
            ],
            on: day,
            calendar: calendar
        )

        XCTAssertEqual(layouts.count, 3)
        let a = layouts.first { $0.id == "a" }!
        let b = layouts.first { $0.id == "b" }!
        let c = layouts.first { $0.id == "c" }!
        XCTAssertEqual(a.columnCount, 2)
        XCTAssertEqual(b.columnCount, 2)
        XCTAssertNotEqual(a.column, b.column)
        XCTAssertEqual(c.columnCount, 1)
        XCTAssertEqual(c.column, 0)
    }

    // MARK: - Shared Filter Parity with Todos

    func testSharedFilterStateFiltersCalendarIdenticallyToTodos() {
        let pabloID = UUID(uuidString: "5f922f49-763b-4b9b-99d5-3eb404136e84")!
        let marinaID = UUID(uuidString: "47a8121f-609a-4602-8cf0-5d92880ede85")!
        let now = date(2026, 12, 12)

        let index = WorkspaceIndex.build(
            paths: ["projects/kitchen.md", "trips/ferry.md", "people/maria.md", "crm/regular-note.md"],
            textForPath: { path in
                switch path {
                case "projects/kitchen.md":
                    return """
                    ---
                    due: 2026-12-10
                    "Assigned to": "[@Pablo](household-member:\(pabloID.uuidString))"
                    "status": "blocked"
                    ---
                    # Kitchen Remodel
                    - [ ] Order tiles #home #urgent
                    """
                case "trips/ferry.md":
                    return """
                    ---
                    date: 2026-12-15
                    "Assigned to": "[@Marina](household-member:\(marinaID.uuidString))"
                    ---
                    # Ferry Booking
                    - [ ] Print tickets #travel
                    """
                case "people/maria.md":
                    return """
                    ---
                    type: contact
                    due: 2026-12-14
                    ---
                    # Maria Plumber
                    - [ ] Confirm pipe quote #home
                    """
                case "crm/regular-note.md":
                    return """
                    ---
                    date: 2026-12-18
                    ---
                    # Regular CRM Folder Note
                    - [ ] Review binder
                    """
                default:
                    return ""
                }
            },
            modifiedAtForPath: { _ in now }
        )

        // Overdue filter
        var overdueFilter = WorkspaceFilterState(due: .overdue)
        XCTAssertEqual(index.calendar.filtered(by: overdueFilter, now: now, calendar: calendar).map(\.pagePath), ["projects/kitchen.md"])
        XCTAssertEqual(index.todos.filteredAndSorted(filter: overdueFilter, sort: .mostRecent, now: now, calendar: calendar).map(\.pagePath), ["projects/kitchen.md"])

        // Multi-tag + Person + Scope + Frontmatter property + Path regex
        overdueFilter = WorkspaceFilterState(
            due: .hasDueDate,
            selectedTags: ["home"],
            person: .member(pabloID),
            scope: .folder("projects"),
            pathPattern: WorkspacePathPatternFilter("^/projects/"),
            propertyFilters: [WorkspacePropertyFilter(key: "status", value: "blocked")!]
        )
        XCTAssertEqual(index.calendar.filtered(by: overdueFilter, now: now, calendar: calendar).map(\.pagePath), ["projects/kitchen.md"])
        XCTAssertEqual(index.todos.filteredAndSorted(filter: overdueFilter, sort: .mostRecent, now: now, calendar: calendar).map(\.pagePath), ["projects/kitchen.md"])

        // Contacts only scope matches type: contact anywhere and ignores non-contact files under crm/
        let contactsFilter = WorkspaceFilterState(scope: .contactsOnly)
        XCTAssertEqual(index.calendar.filtered(by: contactsFilter, now: now, calendar: calendar).map(\.pagePath), ["people/maria.md"])
        XCTAssertEqual(index.todos.filteredAndSorted(filter: contactsFilter, sort: .mostRecent, now: now, calendar: calendar).map(\.pagePath), ["people/maria.md"])

        // Folder facets omit contact-only folders and include non-contact crm/ folder
        XCTAssertEqual(index.calendar.facets.folders, ["crm", "projects", "trips"])
        XCTAssertEqual(index.todos.facets.folders, ["crm", "projects", "trips"])

        // Typo-tolerant search
        let typoFilter = WorkspaceFilterState(searchQuery: "kitchn")
        XCTAssertEqual(index.calendar.filtered(by: typoFilter, now: now, calendar: calendar).map(\.pagePath), ["projects/kitchen.md"])
    }

    // MARK: - CalendarLinkParser & Grid Helpers

    func testCalendarLinkParserReusesFilterQueryAndParsesViewMode() {
        let body = """
        See [[calendar:path=^/trips,tag=family,view=week,status=confirmed|Family Trips]] and `[[calendar:|code]]`.
        """
        let codeRange = (body as NSString).range(of: "`[[calendar:|code]]`")
        let spans = CalendarLinkParser.spans(in: body, excluding: [codeRange])
        XCTAssertEqual(spans.count, 1)
        let span = spans[0]
        XCTAssertEqual(span.displayLabel, "Family Trips")
        XCTAssertEqual(span.launch.initialViewMode, .week)
        XCTAssertEqual(span.launch.initialFilter.selectedTags, ["family"])
        XCTAssertEqual(span.launch.initialFilter.pathPattern?.rawPattern, "^/trips")
        XCTAssertEqual(span.launch.initialFilter.propertyFilters.first?.normalizedKey, "status")
        XCTAssertEqual(span.launch.initialFilter.propertyFilters.first?.value, "confirmed")

        let url = CalendarLinkParser.makeURL(rawQuery: span.rawQuery, label: span.displayLabel)!
        let roundTripped = CalendarLinkParser.parseURL(url)
        XCTAssertEqual(roundTripped, span.launch)
    }

    func testMonthAndWeekGridRespectFirstWeekday() {
        let dec15 = date(2026, 12, 15) // Tuesday
        let week = CalendarDateGrid.weekDays(containing: dec15, calendar: calendar)
        XCTAssertEqual(week.count, 7)
        XCTAssertEqual(calendar.component(.weekday, from: week.first!), 2) // Monday
        XCTAssertEqual(calendar.component(.day, from: week.first!), 14)
        XCTAssertEqual(calendar.component(.day, from: week.last!), 20)

        let monthGrid = CalendarDateGrid.monthGridDays(containing: dec15, calendar: calendar)
        XCTAssertEqual(monthGrid.count % 7, 0)
        XCTAssertGreaterThanOrEqual(monthGrid.count, 35)
        XCTAssertEqual(calendar.component(.weekday, from: monthGrid.first!), 2)
    }
}
