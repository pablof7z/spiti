import SwiftUI

struct CalendarRegularMonthGridView: View {
    let days: [Date]
    let buckets: [Date: [WorkspaceCalendarItem]]
    let selectedDate: Date
    let showingDayInspector: Bool
    let nonMatchingItemIDs: Set<String>
    let now: Date
    let calendar: Calendar
    let onSelectDayForInspector: (Date) -> Void
    let onOpenPage: (String) -> Void

    var body: some View {
        let weekdays = CalendarDateGrid.weekdaySymbols(calendar: calendar)
        let rows = stride(from: 0, to: days.count, by: 7).map { idx in
            Array(days[idx..<min(idx + 7, days.count)])
        }

        VStack(spacing: 0) {
            HStack(spacing: 0) {
                ForEach(Array(weekdays.enumerated()), id: \.offset) { _, symbol in
                    Text(symbol)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(HighContrastTint.secondaryText)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                }
            }
            .background(Color(.secondarySystemGroupedBackground))

            Divider()

            GeometryReader { geo in
                let colWidth = max(30, (geo.size.width - 6) / 7)
                let rowHeight = max(108, geo.size.height / CGFloat(max(1, rows.count)))
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(Array(rows.enumerated()), id: \.offset) { rowIndex, weekRow in
                            HStack(spacing: 0) {
                                ForEach(Array(weekRow.enumerated()), id: \.offset) { colIndex, day in
                                    let dayKey = calendar.startOfDay(for: day)
                                    regularMonthCell(
                                        day: day,
                                        items: buckets[dayKey] ?? []
                                    )
                                    .frame(width: colWidth, alignment: .topLeading)
                                    .frame(minHeight: rowHeight, alignment: .topLeading)
                                    .id(dayKey)
                                    if colIndex < weekRow.count - 1 {
                                        Divider()
                                    }
                                }
                            }
                            if rowIndex < rows.count - 1 {
                                Divider()
                            }
                        }
                    }
                }
            }
        }
    }

    private func regularMonthCell(
        day: Date,
        items: [WorkspaceCalendarItem]
    ) -> some View {
        let isInMonth = calendar.isDate(day, equalTo: selectedDate, toGranularity: .month)
        let isToday = calendar.isDate(day, inSameDayAs: now)
        let isSelected = calendar.isDate(day, inSameDayAs: selectedDate)
        let isWeekend = calendar.isDateInWeekend(day)
        let dayNum = calendar.component(.day, from: day)
        let maxVisible = 3
        let visibleItems = Array(items.prefix(maxVisible))
        let overflowCount = max(0, items.count - maxVisible)
        let iso = NoteDocument.formatISODate(day, calendar: calendar)

        return VStack(alignment: .leading, spacing: 3) {
            Button {
                onSelectDayForInspector(day)
            } label: {
                HStack {
                    Text("\(dayNum)")
                        .font(.caption.weight(isToday || (isSelected && showingDayInspector) ? .bold : .semibold))
                        .foregroundStyle(
                            isToday
                                ? Color.white
                                : (isSelected && showingDayInspector
                                    ? HighContrastTint.accent
                                    : (isInMonth ? Color(.label) : HighContrastTint.secondaryText.opacity(0.6)))
                        )
                        .frame(width: 24, height: 24)
                        .background(
                            Circle()
                                .fill(isToday ? Color.spitiAccent : Color.clear)
                        )
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(day.formatted(.dateTime.weekday(.wide).month(.wide).day()))
            .accessibilityValue(items.isEmpty ? "No items" : "\(items.count) \(items.count == 1 ? "item" : "items")")
            .accessibilityIdentifier("calendar-day-select-\(iso)")
            .padding(.bottom, 1)

            ForEach(visibleItems) { item in
                CalendarEventPillView(
                    item: item,
                    day: day,
                    now: now,
                    calendar: calendar,
                    nonMatchingItemIDs: nonMatchingItemIDs,
                    onOpenPage: onOpenPage
                )
            }

            if overflowCount > 0 {
                Button {
                    onSelectDayForInspector(day)
                } label: {
                    Text("+\(overflowCount) more")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(HighContrastTint.accent)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Show \(overflowCount) more items on \(day.formatted(.dateTime.month().day()))")
                .accessibilityIdentifier("calendar-overflow-\(iso)")
            }

            Spacer(minLength: 0)
        }
        .padding(5)
        .background(
            isSelected && showingDayInspector
                ? Color.spitiAccent.opacity(0.08)
                : (!isInMonth
                    ? Color(.secondarySystemBackground).opacity(0.55)
                    : (isWeekend ? Color(.secondarySystemBackground).opacity(0.32) : Color(.systemBackground)))
        )
        .overlay(
            Rectangle()
                .stroke(
                    isSelected && showingDayInspector ? Color.spitiAccent.opacity(0.55) : Color.clear,
                    lineWidth: 1.5
                )
        )
        .contentShape(Rectangle())
        .onTapGesture {
            onSelectDayForInspector(day)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("calendar-day-\(iso)")
    }
}

struct CalendarCompactMonthView: View {
    let days: [Date]
    let buckets: [Date: [WorkspaceCalendarItem]]
    let allItemsEmpty: Bool
    let selectedDate: Date
    let nonMatchingItemIDs: Set<String>
    let now: Date
    let calendar: Calendar
    let onSelectDate: (Date) -> Void
    let onStepDay: (Int) -> Void
    let onOpenPage: (String) -> Void

    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let selectedDayKey = calendar.startOfDay(for: selectedDate)
        let selectedItems = buckets[selectedDayKey] ?? []
        let weekdays = CalendarDateGrid.veryShortWeekdaySymbols(calendar: calendar)
        let rows = stride(from: 0, to: days.count, by: 7).map { days[$0..<min($0 + 7, days.count)] }

        VStack(alignment: .leading, spacing: 12) {
            if typeSize.isAccessibilitySize {
                CalendarAccessibleDayStepper(
                    selectedDate: selectedDate,
                    calendar: calendar,
                    onStepDay: onStepDay
                )
            } else {
                VStack(spacing: 2) {
                    HStack(spacing: 0) {
                        ForEach(Array(weekdays.enumerated()), id: \.offset) { _, symbol in
                            Text(symbol)
                                .font(.caption.weight(.medium))
                                .foregroundStyle(HighContrastTint.secondaryText)
                                .frame(maxWidth: .infinity)
                                .accessibilityHidden(true)
                        }
                    }
                    ForEach(rows, id: \.startIndex) { row in
                        HStack(spacing: 0) {
                            ForEach(row, id: \.self) { day in
                                let dayKey = calendar.startOfDay(for: day)
                                compactDayCell(
                                    day: day,
                                    items: buckets[dayKey] ?? [],
                                    isInMonth: calendar.isDate(day, equalTo: selectedDate, toGranularity: .month),
                                    isToday: calendar.isDate(day, inSameDayAs: now),
                                    isSelected: calendar.isDate(day, inSameDayAs: selectedDate)
                                )
                            }
                        }
                    }
                }
                .padding(.horizontal, 8)
            }

            Divider()
            VStack(alignment: .leading, spacing: 6) {
                CalendarAgendaHeading(day: selectedDate, now: now, calendar: calendar)
                if selectedItems.isEmpty && !allItemsEmpty {
                    Text("No items on this day")
                        .font(.subheadline)
                        .foregroundStyle(HighContrastTint.secondaryText)
                }
                ForEach(selectedItems) { item in
                    CalendarAgendaRow(
                        item: item,
                        day: selectedDate,
                        now: now,
                        calendar: calendar,
                        nonMatchingItemIDs: nonMatchingItemIDs,
                        onOpenPage: onOpenPage
                    )
                }
            }
            .padding(.horizontal, 16)
        }
        .padding(.bottom, 16)
    }

    private func compactDayCell(
        day: Date,
        items: [WorkspaceCalendarItem],
        isInMonth: Bool,
        isToday: Bool,
        isSelected: Bool
    ) -> some View {
        let dayNum = calendar.component(.day, from: day)
        let dotItems = Array(items.prefix(3))
        let iso = NoteDocument.formatISODate(day, calendar: calendar)

        return Button {
            onSelectDate(day)
        } label: {
            VStack(spacing: 3) {
                Text("\(dayNum)")
                    .font(.subheadline.weight(isToday || isSelected ? .bold : .regular))
                    .monospacedDigit()
                    .fixedSize(horizontal: false, vertical: true)
                    .foregroundStyle(
                        isSelected
                            ? Color.white
                            : (isToday ? HighContrastTint.todayText : (isInMonth ? Color(.label) : HighContrastTint.secondaryText.opacity(0.5)))
                    )
                    .frame(minWidth: 30, minHeight: 30)
                    .background(
                        Capsule()
                            .fill(isSelected ? Color.spitiAccent : Color.clear)
                    )
                    .overlay(
                        Capsule()
                            .stroke(isToday && !isSelected ? Color.spitiAccent : Color.clear, lineWidth: 1.5)
                    )

                HStack(spacing: 3) {
                    if dotItems.isEmpty {
                        Color.clear.frame(width: 5, height: 5)
                    } else {
                        ForEach(dotItems) { item in
                            Circle()
                                .fill(CalendarItemStyling.dotColor(for: item, isOverdue: item.isOverdue(relativeTo: now, calendar: calendar)))
                                .frame(width: 5, height: 5)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(day.formatted(.dateTime.weekday(.wide).month(.wide).day()))
        .accessibilityValue(items.isEmpty ? "No items" : "\(items.count) \(items.count == 1 ? "item" : "items")")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("calendar-day-\(iso)")
    }
}

struct CalendarAccessibleDayStepper: View {
    let selectedDate: Date
    let calendar: Calendar
    let onStepDay: (Int) -> Void

    var body: some View {
        HStack(spacing: 0) {
            dayStepButton(-1)
            Text(selectedDate.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day()))
                .font(.body.weight(.semibold))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity)
                .accessibilityIdentifier("calendar-day-\(NoteDocument.formatISODate(selectedDate, calendar: calendar))")
            dayStepButton(1)
        }
        .padding(.horizontal, 8)
    }

    private func dayStepButton(_ delta: Int) -> some View {
        Button {
            onStepDay(delta)
        } label: {
            Image(systemName: delta < 0 ? "chevron.backward" : "chevron.forward")
                .foregroundStyle(.primary)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(delta < 0 ? "Previous day" : "Next day")
        .accessibilityIdentifier(delta < 0 ? "calendar-prev-day" : "calendar-next-day")
    }
}

struct CalendarEventPillView: View {
    let item: WorkspaceCalendarItem
    let day: Date
    let now: Date
    let calendar: Calendar
    let nonMatchingItemIDs: Set<String>
    let onOpenPage: (String) -> Void

    var body: some View {
        let isOverdue = item.isOverdue(relativeTo: now, calendar: calendar)
        let tintColor = CalendarItemStyling.pillBackgroundColor(for: item, isOverdue: isOverdue)
        let textColor = CalendarItemStyling.pillForegroundColor(for: item, isOverdue: isOverdue)

        Button {
            onOpenPage(item.pagePath)
        } label: {
            HStack(spacing: 4) {
                CalendarItemStyling.itemKindSymbol(for: item, isOverdue: isOverdue)
                    .font(.caption2)
                if let timeStr = item.shortTimeLabel(for: day, calendar: calendar), !item.isAllDay {
                    Text(timeStr)
                        .font(.caption2.weight(.semibold))
                        .monospacedDigit()
                        .lineLimit(1)
                }
                Text(item.title)
                    .font(.caption2.weight(.medium))
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 0)
            }
            .foregroundStyle(textColor)
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(tintColor)
            )
            .contentShape(Rectangle())
            .opacity(nonMatchingItemIDs.contains(item.id) ? ViewStickyRetention.nonMatchingOpacity : 1.0)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(item.accessibilityDescription(for: day, relativeTo: now, calendar: calendar))
        .accessibilityHint("Opens page")
        .accessibilityIdentifier("calendar-event-\(item.id)")
    }
}
