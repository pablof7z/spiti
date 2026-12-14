import SwiftUI

struct CalendarWeekView<Header: View>: View {
    let weekDays: [Date]
    let columns: [Date]
    let buckets: [Date: [WorkspaceCalendarItem]]
    let selectedDate: Date
    let todayRequest: Int
    let usesRegularGrid: Bool
    let nonMatchingItemIDs: Set<String>
    let isDragEnabled: Bool
    let rootContainerSize: CGSize
    let now: Date
    let calendar: Calendar
    let onSelectDate: (Date) -> Void
    let onSelectDayForInspector: (Date) -> Void
    let onStepDay: (Int) -> Void
    let onOpenPage: (String) -> Void
    let onCreateTimedEvent: (_ start: Date, _ end: Date, _ anchorRect: CGRect?) -> Void
    let onCreateDayRangeEvent: (_ startDay: Date, _ endDay: Date, _ anchorRect: CGRect?) -> Void
    @ViewBuilder let header: () -> Header

    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let timeGutterWidth: CGFloat = typeSize.isAccessibilitySize ? 94 : 48
        let hourHeight: CGFloat = typeSize.isAccessibilitySize ? 100 : 52
        let totalGridHeight = hourHeight * 24
        let allDayByDay = Dictionary(uniqueKeysWithValues: columns.map { day in
            let key = calendar.startOfDay(for: day)
            let dayItems = (buckets[key] ?? []).filter { $0.isEffectivelyAllDay(on: key, calendar: calendar) }
            return (key, dayItems)
        })
        let timedByDay = Dictionary(uniqueKeysWithValues: columns.map { day in
            let key = calendar.startOfDay(for: day)
            let allDayIDs = Set((allDayByDay[key] ?? []).map(\.id))
            let timedItems = (buckets[key] ?? []).filter { !allDayIDs.contains($0.id) }
            return (key, WorkspaceCalendarSnapshot.overlapLayout(for: timedItems, on: key, calendar: calendar))
        })
        let selectedDayKey = calendar.startOfDay(for: selectedDate)
        let firstMinute = timedByDay[selectedDayKey]?.first?.startMinute
            ?? timedByDay.values.flatMap { $0 }.map(\.startMinute).min()
        let startHour = max(0, (firstMinute ?? (9 * 60)) / 60 - 1)
        let weekScrollAnchor = CalendarDateGrid.startOfWeek(containing: selectedDate, calendar: calendar)

        let periodHeader = header()

        ScrollViewReader { proxy in
            ScrollView {
                HStack(alignment: .top, spacing: 0) {
                    CalendarHourGutterView(
                        hours: 0..<24,
                        hourHeight: hourHeight,
                        width: timeGutterWidth,
                        showsAccessibilityIDs: true,
                        calendar: calendar
                    )

                    HStack(spacing: 0) {
                        ForEach(Array(columns.enumerated()), id: \.offset) { idx, day in
                            let key = calendar.startOfDay(for: day)
                            let blocks = timedByDay[key] ?? []
                            let isToday = calendar.isDate(key, inSameDayAs: now)
                            let isWeekend = calendar.isDateInWeekend(key)
                            CalendarTimedColumnView(
                                day: key,
                                blocks: blocks,
                                hours: 0..<24,
                                hourHeight: hourHeight,
                                isToday: isToday,
                                now: now,
                                calendar: calendar,
                                nonMatchingItemIDs: nonMatchingItemIDs,
                                style: .week,
                                isDragEnabled: isDragEnabled,
                                rootContainerSize: rootContainerSize,
                                onOpenPage: onOpenPage,
                                onCreateTimedEvent: onCreateTimedEvent
                            )
                            .background(isWeekend ? Color(.secondarySystemBackground).opacity(0.28) : Color.clear)
                            .frame(maxWidth: .infinity, minHeight: totalGridHeight, maxHeight: totalGridHeight)
                            .id(key)

                            if idx < columns.count - 1 {
                                Divider()
                            }
                        }
                    }
                }
            }
            .safeAreaInset(edge: .top, spacing: 0) {
                VStack(spacing: 0) {
                    periodHeader
                    if !usesRegularGrid {
                        compactWeekStrip
                    }
                    weekColumnHeadings(gutterWidth: timeGutterWidth)
                    CalendarWeekAllDayBandView(
                        days: columns,
                        itemsByDay: allDayByDay,
                        gutterWidth: timeGutterWidth,
                        nonMatchingItemIDs: nonMatchingItemIDs,
                        isDragEnabled: isDragEnabled,
                        now: now,
                        calendar: calendar,
                        onOpenPage: onOpenPage,
                        onCreateDayRangeEvent: onCreateDayRangeEvent
                    )
                }
                .background(Color(.systemBackground))
            }
            .onChange(of: weekScrollAnchor, initial: true) {
                proxy.scrollTo(startHour, anchor: .top)
            }
            .onChange(of: todayRequest) {
                proxy.scrollTo(startHour, anchor: .top)
            }
        }
    }

    @ViewBuilder
    private var compactWeekStrip: some View {
        if typeSize.isAccessibilitySize {
            CalendarAccessibleDayStepper(
                selectedDate: selectedDate,
                calendar: calendar,
                onStepDay: onStepDay
            )
        } else {
            HStack(spacing: 0) {
                ForEach(weekDays, id: \.self) { day in
                    let isSelected = calendar.isDate(day, inSameDayAs: selectedDate)
                    let isToday = calendar.isDate(day, inSameDayAs: now)
                    Button {
                        onSelectDate(day)
                    } label: {
                        VStack(spacing: 4) {
                            Text(day.formatted(.dateTime.weekday(.narrow)))
                                .font(.caption.weight(.medium))
                                .foregroundStyle(HighContrastTint.secondaryText)
                            Text(day.formatted(.dateTime.day()))
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(isSelected ? .white : (isToday ? HighContrastTint.todayText : .primary))
                                .frame(width: 30, height: 30)
                                .background(isSelected ? Color.spitiAccent : Color.clear, in: Circle())
                        }
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .padding(.bottom, 4)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(day.formatted(.dateTime.weekday(.wide).month(.wide).day()))
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                    .accessibilityIdentifier("calendar-day-\(NoteDocument.formatISODate(day, calendar: calendar))")
                }
            }
            .padding(.horizontal, 8)
        }
    }

    private func weekColumnHeadings(gutterWidth: CGFloat) -> some View {
        HStack(spacing: 0) {
            Color.clear.frame(width: gutterWidth, height: 1)
            ForEach(columns, id: \.self) { day in
                let dateLabel = day.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())
                if usesRegularGrid {
                    Button {
                        onSelectDayForInspector(day)
                    } label: {
                        Text(dateLabel)
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("calendar-day-\(NoteDocument.formatISODate(day, calendar: calendar))")
                } else {
                    Text(dateLabel)
                        .foregroundStyle(calendar.isDate(day, inSameDayAs: now) ? HighContrastTint.todayText : .primary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .accessibilityAddTraits(.isHeader)
                }
            }
        }
        .font(.subheadline.weight(.semibold))
        .multilineTextAlignment(.center)
    }
}

private struct CalendarWeekAllDayBandView: View {
    let days: [Date]
    let itemsByDay: [Date: [WorkspaceCalendarItem]]
    let gutterWidth: CGFloat
    let nonMatchingItemIDs: Set<String>
    let isDragEnabled: Bool
    let now: Date
    let calendar: Calendar
    let onOpenPage: (String) -> Void
    let onCreateDayRangeEvent: (_ startDay: Date, _ endDay: Date, _ anchorRect: CGRect?) -> Void

    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var cellFrames: [Date: CGRect] = [:]
    @State private var cellRootFrames: [Date: CGRect] = [:]
    @GestureState private var activeDrag: CalendarEventDragSelection?

    var body: some View {
        let hasAnyAllDay = itemsByDay.values.contains { !$0.isEmpty }
        let visibleFrames = CalendarEventDragMath.prunedFrames(cellFrames, keeping: days, calendar: calendar)
        let band = HStack(alignment: .top, spacing: 0) {
            Text("All-day")
                .font(.caption2.weight(.medium))
                .foregroundStyle(HighContrastTint.secondaryText)
                .frame(width: gutterWidth - 6, alignment: .trailing)
                .padding(.trailing, 6)
                .padding(.top, 6)

            HStack(alignment: .top, spacing: 0) {
                ForEach(Array(days.enumerated()), id: \.offset) { idx, day in
                    let key = calendar.startOfDay(for: day)
                    let dayAllDay = itemsByDay[key] ?? []
                    let isHighlighted = CalendarEventDragMath.isDayHighlighted(key, in: activeDrag, calendar: calendar)
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(dayAllDay) { item in
                            CalendarEventPillView(
                                item: item,
                                day: key,
                                now: now,
                                calendar: calendar,
                                nonMatchingItemIDs: nonMatchingItemIDs,
                                onOpenPage: onOpenPage
                            )
                        }
                    }
                    .padding(4)
                    .frame(maxWidth: .infinity, minHeight: hasAnyAllDay ? 32 : 28, alignment: .topLeading)
                    .background(isHighlighted ? Color.spitiAccent.opacity(0.18) : Color.clear)
                    .contentShape(Rectangle())
                    .id(key)
                    .onGeometryChange(for: CGRect.self) { proxy in
                        proxy.frame(in: .named("regular-allday-strip"))
                    } action: { rect in
                        cellFrames[key] = rect
                    }
                    .onGeometryChange(for: CGRect.self) { proxy in
                        proxy.frame(in: .named("calendar-root-space"))
                    } action: { rect in
                        cellRootFrames[key] = rect
                    }

                    if idx < days.count - 1 {
                        Divider()
                    }
                }
            }
            .coordinateSpace(name: "regular-allday-strip")
            .calendarDragToCreate(
                in: .named("regular-allday-strip"),
                isEnabled: isDragEnabled,
                updating: $activeDrag,
                selection: { startLocation, location in
                    guard let startDay = CalendarEventDragMath.dayContaining(point: startLocation, in: visibleFrames),
                          let currentDay = CalendarEventDragMath.dayContaining(point: location, in: visibleFrames) else {
                        return nil
                    }
                    return .days(anchorDay: startDay, currentDay: currentDay)
                },
                onEnded: { startLocation, location in
                    guard let anchorDay = CalendarEventDragMath.dayContaining(point: startLocation, in: visibleFrames),
                          let currentDay = CalendarEventDragMath.dayContaining(point: location, in: visibleFrames) else {
                        return
                    }
                    let normalized = CalendarEventDragMath.normalizedDayRange(
                        anchorDay: anchorDay,
                        currentDay: currentDay,
                        calendar: calendar
                    )
                    let anchor = cellRootFrames[normalized.endDay] ?? cellRootFrames[normalized.startDay]
                    onCreateDayRangeEvent(normalized.startDay, normalized.endDay, anchor)
                }
            )
        }
        .fixedSize(horizontal: false, vertical: true)

        VStack(spacing: 0) {
            Divider()
            if itemsByDay.values.contains(where: { $0.count > 2 }) {
                ScrollView {
                    band
                }
                .frame(height: typeSize.isAccessibilitySize ? 110 : 82)
            } else {
                band
            }
            Divider()
        }
        .onChange(of: days) { _, visibleDays in
            cellFrames = CalendarEventDragMath.prunedFrames(cellFrames, keeping: visibleDays, calendar: calendar)
            cellRootFrames = CalendarEventDragMath.prunedFrames(cellRootFrames, keeping: visibleDays, calendar: calendar)
        }
    }
}
