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
                    date-range: 2026-12-15 09:30 to 11:00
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
        XCTAssertEqual(play.propertyType, .date)
        XCTAssertTrue(play.isAllDay)
        XCTAssertEqual(play.icon, "🎭")
        XCTAssertTrue(play.spansDay(date(2026, 12, 15), calendar: calendar))
        XCTAssertFalse(play.spansDay(date(2026, 12, 16), calendar: calendar))

        let trip = items.first { $0.id == "trips/kalymnos.md#date-range" }!
        XCTAssertEqual(trip.propertyType, .dateRange)
        XCTAssertTrue(trip.isAllDay)
        XCTAssertTrue(trip.isMultiDay(calendar: calendar))
        for d in 20...24 {
            XCTAssertTrue(trip.spansDay(date(2026, 12, d), calendar: calendar), "Trip should span Dec \(d)")
        }
        XCTAssertFalse(trip.spansDay(date(2026, 12, 19), calendar: calendar))
        XCTAssertFalse(trip.spansDay(date(2026, 12, 25), calendar: calendar))

        let visit = items.first { $0.id == "meetings/plumber.md#date-range" }!
        XCTAssertEqual(visit.propertyType, .dateRange)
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
            documentKind: .note,
            directoryLabel: nil,
            topLevelFolder: nil,
            updatedAt: Date(),
            propertyKey: "date-range",
            propertyType: .dateRange,
            startDate: range!.start,
            endDate: range!.end,
            isAllDay: false,
            effectiveTags: [],
            memberEntityIDs: [],
            mentionedMemberIDs: [],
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
            documentKind: .note,
            directoryLabel: nil,
            topLevelFolder: nil,
            updatedAt: Date(),
            propertyKey: "date-range",
            propertyType: .dateRange,
            startDate: range.start,
            endDate: range.end,
            isAllDay: true,
            effectiveTags: [],
            memberEntityIDs: [],
            mentionedMemberIDs: [],
            mentionedFallbackNames: [],
            frontmatterProperties: [:]
        )

        XCTAssertTrue(item.overlaps(rangeStart: date(2026, 12, 1), rangeEndExclusive: date(2027, 1, 1), calendar: calendar))
        XCTAssertTrue(item.overlaps(rangeStart: date(2027, 1, 1), rangeEndExclusive: date(2027, 2, 1), calendar: calendar))
        XCTAssertFalse(item.overlaps(rangeStart: date(2027, 2, 1), rangeEndExclusive: date(2027, 3, 1), calendar: calendar))
    }

    // MARK: - Grid Helpers

    func testMonthGridRespectsFirstWeekday() {
        let dec15 = date(2026, 12, 15) // Tuesday
        let monthGrid = CalendarDateGrid.monthGridDays(containing: dec15, calendar: calendar)
        XCTAssertEqual(monthGrid.count % 7, 0)
        XCTAssertGreaterThanOrEqual(monthGrid.count, 35)
        XCTAssertEqual(calendar.component(.weekday, from: monthGrid.first!), 2)
    }
}
