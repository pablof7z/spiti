import CoreGraphics
import Foundation
import XCTest
@testable import Spiti

final class CalendarEventCreationTests: XCTestCase {
    private var fixedCalendar: Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        cal.firstWeekday = 2
        return cal
    }

    private func date(_ year: Int, _ month: Int, _ day: Int, hour: Int = 0, minute: Int = 0) -> Date {
        var comps = DateComponents()
        comps.calendar = fixedCalendar
        comps.timeZone = fixedCalendar.timeZone
        comps.year = year
        comps.month = month
        comps.day = day
        comps.hour = hour
        comps.minute = minute
        return fixedCalendar.date(from: comps)!
    }

    // MARK: - Drag Math

    func testSnappedMinuteSnapsTo15MinutesAndClamps() {
        XCTAssertEqual(CalendarEventDragMath.snappedMinute(forY: -40, hourHeight: 60), 0)
        XCTAssertEqual(CalendarEventDragMath.snappedMinute(forY: 0, hourHeight: 60), 0)
        XCTAssertEqual(CalendarEventDragMath.snappedMinute(forY: 14, hourHeight: 60), 15)
        XCTAssertEqual(CalendarEventDragMath.snappedMinute(forY: 90, hourHeight: 60), 90)
        XCTAssertEqual(CalendarEventDragMath.snappedMinute(forY: 1500, hourHeight: 60), 1440)
    }

    func testNormalizedTimedRangeHandlesUpwardDragAndMinimumDuration() {
        let day = date(2026, 12, 14)

        // Upward drag from 15:30 to 14:00
        let upward = CalendarEventDragMath.normalizedTimedRange(
            day: day,
            anchorMinute: 15 * 60 + 30,
            currentMinute: 14 * 60,
            calendar: fixedCalendar
        )
        XCTAssertEqual(upward.startMinute, 14 * 60)
        XCTAssertEqual(upward.endMinute, 15 * 60 + 30)
        XCTAssertEqual(upward.start, date(2026, 12, 14, hour: 14, minute: 0))
        XCTAssertEqual(upward.end, date(2026, 12, 14, hour: 15, minute: 30))

        // Drag anchored at midnight end (1440, 1440) clamps to 23:45–24:00 on the same day
        let midnight = CalendarEventDragMath.normalizedTimedRange(
            day: day,
            anchorMinute: 1440,
            currentMinute: 1440,
            calendar: fixedCalendar
        )
        XCTAssertEqual(midnight.startMinute, 1425)
        XCTAssertEqual(midnight.endMinute, 1440)
        XCTAssertEqual(midnight.start, date(2026, 12, 14, hour: 23, minute: 45))
        XCTAssertEqual(midnight.end, date(2026, 12, 15, hour: 0, minute: 0))
    }

    func testDayContainingHitsExactAndDividerGaps() {
        let d1 = date(2026, 12, 14)
        let d2 = date(2026, 12, 15)
        let frames: [Date: CGRect] = [
            d1: CGRect(x: 0, y: 0, width: 100, height: 100),
            d2: CGRect(x: 101, y: 0, width: 100, height: 100),
        ]

        XCTAssertEqual(CalendarEventDragMath.dayContaining(point: CGPoint(x: 50, y: 50), in: frames), d1)
        XCTAssertEqual(CalendarEventDragMath.dayContaining(point: CGPoint(x: 150, y: 50), in: frames), d2)
        // Divider gap at x = 100.2 resolves cleanly to nearest cell (d1)
        XCTAssertEqual(CalendarEventDragMath.dayContaining(point: CGPoint(x: 100.2, y: 50), in: frames), d1)
    }

    // MARK: - Draft Serialization & Round-Trip

    func testBuildMarkdownSingleAllDayEventWritesDateFrontmatter() throws {
        let day = date(2026, 12, 14)
        let draft = CalendarEventDraft(
            kind: .event,
            title: "Dentist Appointment",
            startDate: day,
            endDate: day,
            isAllDay: true,
            destinationDirectory: "health",
            notes: "Bring insurance card."
        )

        let markdown = try draft.buildMarkdown(calendar: fixedCalendar)
        XCTAssertTrue(markdown.contains("date: 2026-12-14"))
        XCTAssertFalse(markdown.contains("date-range:"))
        XCTAssertTrue(markdown.contains("# Dentist Appointment"))
        XCTAssertTrue(markdown.contains("Bring insurance card."))

        let index = WorkspaceIndex.build(
            paths: ["health/dentist-appointment.md"],
            textForPath: { _ in markdown },
            modifiedAtForPath: { _ in day }
        )
        let items = index.calendar.items
        XCTAssertEqual(items.count, 1)
        XCTAssertEqual(items[0].kind, .date)
        XCTAssertTrue(items[0].isAllDay)
        XCTAssertEqual(items[0].title, "Dentist Appointment")
    }

    func testBuildMarkdownMultiDayAllDayEventWritesDateRangeFrontmatter() throws {
        let start = date(2026, 12, 14)
        let end = date(2026, 12, 16)
        let draft = CalendarEventDraft(
            kind: .event,
            title: "Athens Trip",
            startDate: start,
            endDate: end,
            isAllDay: true
        )

        let markdown = try draft.buildMarkdown(calendar: fixedCalendar)
        XCTAssertTrue(markdown.contains("date-range: 2026-12-14 to 2026-12-16"))
        XCTAssertFalse(markdown.contains("\ndate:"))
    }

    func testBuildMarkdownTimedEventWritesTimedDateRangeFrontmatter() throws {
        let start = date(2026, 12, 14, hour: 14, minute: 0)
        let end = date(2026, 12, 14, hour: 15, minute: 30)
        let draft = CalendarEventDraft(
            kind: .event,
            title: "Design Review",
            startDate: start,
            endDate: end,
            isAllDay: false
        )

        let markdown = try draft.buildMarkdown(calendar: fixedCalendar)
        XCTAssertTrue(markdown.contains("date-range: 2026-12-14 14:00 to 2026-12-14 15:30"))
    }

    func testBuildMarkdownDueWritesDueFrontmatter() throws {
        let day = date(2026, 12, 20)
        let draft = CalendarEventDraft(
            kind: .due,
            title: "Pay Electricity Bill",
            startDate: day,
            endDate: day,
            isAllDay: true
        )

        let markdown = try draft.buildMarkdown(calendar: fixedCalendar)
        XCTAssertTrue(markdown.contains("due: 2026-12-20"))
    }

    func testSetAllDayHandlesMidnightEndAndPreservesMultiDayTimedToggle() {
        // 22:00 – 24:00 (next day 00:00) toggling to All-day stays single day Dec 14
        var timedMidnight = CalendarEventDraft(
            kind: .event,
            title: "Late Call",
            startDate: date(2026, 12, 14, hour: 22, minute: 0),
            endDate: date(2026, 12, 15, hour: 0, minute: 0),
            isAllDay: false
        )
        timedMidnight.setAllDay(true, calendar: fixedCalendar)
        XCTAssertEqual(timedMidnight.startDate, date(2026, 12, 14))
        XCTAssertEqual(timedMidnight.endDate, date(2026, 12, 14))

        // Multi-day all-day Dec 14 – Dec 16 toggling to timed preserves Dec 16 (17:00)
        var multiDay = CalendarEventDraft(
            kind: .event,
            title: "Conference",
            startDate: date(2026, 12, 14),
            endDate: date(2026, 12, 16),
            isAllDay: true
        )
        multiDay.setAllDay(false, calendar: fixedCalendar)
        XCTAssertEqual(multiDay.startDate, date(2026, 12, 14, hour: 9, minute: 0))
        XCTAssertEqual(multiDay.endDate, date(2026, 12, 16, hour: 17, minute: 0))
    }

    // MARK: - Destination Tree & Fuzzy Picker

    func testBuildTreeOptionsDeduplicatesCompanionDirectoriesAndPreservesOrder() {
        let nodes: [WorkspaceSidebarNode] = [
            WorkspaceSidebarNode(
                id: "trips.md",
                title: "Trips",
                notePath: "trips.md",
                logicalPath: "/trips",
                childDirectory: "trips",
                isDirectory: true,
                iconKind: .folder,
                icon: "✈️",
                isInsideChecklist: false,
                children: [
                    // Duplicate childDirectory "trips" from extra trips/README.md
                    WorkspaceSidebarNode(
                        id: "trips/README.md",
                        title: "Trips",
                        notePath: "trips/README.md",
                        logicalPath: "/trips/README",
                        childDirectory: "trips",
                        isDirectory: false,
                        iconKind: .document,
                        icon: nil,
                        isInsideChecklist: false,
                        children: nil
                    ),
                    WorkspaceSidebarNode(
                        id: "trips/athens.md",
                        title: "Athens",
                        notePath: "trips/athens",
                        logicalPath: "/trips/athens",
                        childDirectory: "trips/athens",
                        isDirectory: false,
                        iconKind: .document,
                        icon: nil,
                        isInsideChecklist: false,
                        children: nil
                    ),
                ]
            ),
            WorkspaceSidebarNode(
                id: "health/README.md",
                title: "Health",
                notePath: "health/README.md",
                logicalPath: "/health",
                childDirectory: "health",
                isDirectory: true,
                iconKind: .folder,
                icon: nil,
                isInsideChecklist: false,
                children: nil
            ),
        ]

        let options = CalendarDestinationPickerModel.buildTreeOptions(from: nodes)
        XCTAssertEqual(options.map(\.directory), ["", "trips", "trips/athens", "health"])
        XCTAssertEqual(Set(options.map(\.id)).count, options.count)
        XCTAssertEqual(options[1].depth, 1)
        XCTAssertEqual(options[2].depth, 2)
    }

    func testFilterOptionsMatchesMultiTokenFuzzyQueryAndOffersValidatedNewPath() {
        let options: [CalendarDestinationOption] = [
            .home,
            CalendarDestinationOption(id: "dir:trips", directory: "trips", title: "Trips", breadcrumb: nil, depth: 1, icon: nil, isDirectory: true, isNewPath: false),
            CalendarDestinationOption(id: "dir:trips/athens", directory: "trips/athens", title: "Athens", breadcrumb: "trips", depth: 2, icon: nil, isDirectory: false, isNewPath: false),
            CalendarDestinationOption(id: "dir:health", directory: "health", title: "Health", breadcrumb: nil, depth: 1, icon: nil, isDirectory: true, isNewPath: false),
        ]

        // Multi-token fuzzy query "tr ath" matches trips/athens
        let fuzzy = CalendarDestinationPickerModel.filterOptions(options, query: "tr ath")
        XCTAssertEqual(fuzzy.first?.directory, "trips/athens")

        // New folder path with '>' separator and uppercase parent resolves existing casing "trips/rome"
        let newPathMatches = CalendarDestinationPickerModel.filterOptions(options, query: "TRIPS > rome")
        let createOption = newPathMatches.first(where: \.isNewPath)
        XCTAssertEqual(createOption?.directory, "trips/rome")

        // Invalid portable paths (traversal / reserved device names) are NOT offered
        XCTAssertNil(CalendarDestinationPickerModel.normalizeDestinationDirectory("../secret"))
        XCTAssertNil(CalendarDestinationPickerModel.normalizeDestinationDirectory("trips/CON"))
        XCTAssertNil(CalendarDestinationPickerModel.normalizeDestinationDirectory("trips/v1."))
    }

    func testNormalizedTimedRangeAndDefaultNewEventStayOnWallClockAcrossDST() {
        var athens = Calendar(identifier: .gregorian)
        athens.timeZone = TimeZone(identifier: "Europe/Athens")!
        // Spring forward day: 2026-03-29 (clocks jump 03:00 -> 04:00)
        let springDay = athens.date(from: DateComponents(year: 2026, month: 3, day: 29))!
        let afternoon = CalendarEventDragMath.normalizedTimedRange(
            day: springDay,
            anchorMinute: 14 * 60,
            currentMinute: 15 * 60 + 30,
            calendar: athens
        )
        XCTAssertEqual(athens.component(.hour, from: afternoon.start), 14)
        XCTAssertEqual(athens.component(.minute, from: afternoon.start), 0)
        XCTAssertEqual(athens.component(.hour, from: afternoon.end), 15)
        XCTAssertEqual(athens.component(.minute, from: afternoon.end), 30)

        let lateNight = CalendarEventDragMath.normalizedTimedRange(
            day: springDay,
            anchorMinute: 23 * 60,
            currentMinute: 24 * 60,
            calendar: athens
        )
        XCTAssertEqual(athens.component(.day, from: lateNight.start), 29)
        XCTAssertEqual(athens.component(.hour, from: lateNight.start), 23)
        XCTAssertEqual(athens.component(.day, from: lateNight.end), 30)
        XCTAssertEqual(athens.component(.hour, from: lateNight.end), 0)

        let now2215 = athens.date(from: DateComponents(year: 2026, month: 3, day: 29, hour: 22, minute: 15))!
        let defaultDraft = CalendarEventDraft.defaultNewEvent(
            on: springDay,
            mode: .week,
            destinationDirectory: "",
            now: now2215,
            calendar: athens
        )
        XCTAssertEqual(athens.component(.day, from: defaultDraft.startDate), 29)
        XCTAssertEqual(athens.component(.hour, from: defaultDraft.startDate), 23)
        XCTAssertEqual(athens.component(.day, from: defaultDraft.endDate), 30)
        XCTAssertEqual(athens.component(.hour, from: defaultDraft.endDate), 0)
    }

    func testSetStartDateEnforcesMinimum15MinuteDurationToMatchSerialization() throws {
        var draft = CalendarEventDraft(
            kind: .event,
            title: "Sync",
            startDate: date(2026, 12, 14, hour: 14, minute: 0),
            endDate: date(2026, 12, 14, hour: 15, minute: 0),
            isAllDay: false
        )
        draft.setStartDate(date(2026, 12, 14, hour: 14, minute: 55), calendar: fixedCalendar)
        XCTAssertEqual(draft.endDate.timeIntervalSince(draft.startDate), 3600, accuracy: 1)
        let markdown = try draft.buildMarkdown(calendar: fixedCalendar)
        XCTAssertTrue(markdown.contains("date-range: 2026-12-14 14:55 to 2026-12-14 15:55"))
    }

    func testPrunedFramesDropsStaleDaysOutsideVisiblePeriod() {
        let nov30 = date(2026, 11, 30)
        let dec14 = date(2026, 12, 14)
        let dec15 = date(2026, 12, 15)
        let frames: [Date: CGRect] = [
            nov30: CGRect(x: 0, y: 0, width: 100, height: 100),
            dec14: CGRect(x: 100, y: 0, width: 100, height: 100),
            dec15: CGRect(x: 200, y: 0, width: 100, height: 100),
        ]

        let pruned = CalendarEventDragMath.prunedFrames(frames, keeping: [dec14, dec15], calendar: fixedCalendar)
        XCTAssertNil(pruned[nov30])
        XCTAssertEqual(pruned.count, 2)
        XCTAssertEqual(pruned[dec14], frames[dec14])
        XCTAssertEqual(pruned[dec15], frames[dec15])
    }

    func testIsDayHighlightedCoversForwardAndBackwardDayRanges() {
        let dec14 = date(2026, 12, 14)
        let dec15 = date(2026, 12, 15)
        let dec16 = date(2026, 12, 16)
        let dec17 = date(2026, 12, 17)

        let backward: CalendarEventDragSelection = .days(anchorDay: dec16, currentDay: dec14)
        XCTAssertTrue(CalendarEventDragMath.isDayHighlighted(dec14, in: backward, calendar: fixedCalendar))
        XCTAssertTrue(CalendarEventDragMath.isDayHighlighted(dec15, in: backward, calendar: fixedCalendar))
        XCTAssertTrue(CalendarEventDragMath.isDayHighlighted(dec16, in: backward, calendar: fixedCalendar))
        XCTAssertFalse(CalendarEventDragMath.isDayHighlighted(dec17, in: backward, calendar: fixedCalendar))
        XCTAssertFalse(CalendarEventDragMath.isDayHighlighted(dec14, in: nil, calendar: fixedCalendar))
    }

    @MainActor
    func testSaveDraftValidatesAndPersistsToDefaultOrCustomDestination() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("spiti-calendar-save-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = try WorkspaceStore(rootDirectory: tempDir)
        let day = date(2026, 12, 14)

        let emptyTitleDraft = CalendarEventDraft(
            kind: .event,
            title: "   ",
            startDate: day,
            endDate: day,
            isAllDay: true
        )
        XCTAssertEqual(emptyTitleDraft.save(to: store, calendar: fixedCalendar), .failure("Enter an event title."))

        let invalidDirDraft = CalendarEventDraft(
            kind: .event,
            title: "Bad Path Event",
            startDate: day,
            endDate: day,
            isAllDay: true,
            destinationDirectory: "../outside"
        )
        XCTAssertEqual(
            invalidDirDraft.save(to: store, calendar: fixedCalendar),
            .failure("Destination folder path is not valid.")
        )

        let scopedDraft = CalendarEventDraft(
            kind: .event,
            title: "Dentist Visit",
            startDate: day,
            endDate: day,
            isAllDay: true,
            destinationDirectory: "health",
            notes: "Bring card"
        )
        let result = scopedDraft.save(to: store, calendar: fixedCalendar)
        guard case .saved(let createdPath) = result else {
            return XCTFail("Expected saved result, got \(result)")
        }
        XCTAssertEqual(createdPath, "health/dentist-visit.md")
        XCTAssertTrue(store.exists(createdPath))
        let content = store.text(for: createdPath)
        XCTAssertTrue(content.contains("date: 2026-12-14"))
        XCTAssertTrue(content.contains("# Dentist Visit"))
        XCTAssertTrue(content.contains("Bring card"))
    }
}
