import SwiftUI
import UIKit

struct CalendarView: View {
    @ObservedObject var store: WorkspaceStore
    @ObservedObject var sync: WorkspaceSyncCoordinator
    let items: [WorkspaceCalendarItem]
    let nonMatchingItemIDs: Set<String>
    let hasFilters: Bool
    @Binding var layout: CalendarViewLayout
    let onOpenPage: (String) -> Void
    let newEventTrigger: Int

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var selectedDate = Calendar.current.startOfDay(for: Date())
    @State private var todayRequest = 0
    @State private var showingDayInspector = false
    @State private var popoverDraft: CalendarEventDraft?
    @State private var sheetDraft: CalendarEventDraft?
    @State private var popoverAnchorRect: CGRect?
    @State private var rootContainerSize: CGSize = .zero
    @State private var regularMonthCellFrames: [Date: CGRect] = [:]
    @State private var regularMonthCellRootFrames: [Date: CGRect] = [:]
    @State private var compactMonthCellFrames: [Date: CGRect] = [:]
    @State private var regularAllDayCellFrames: [Date: CGRect] = [:]
    @State private var regularAllDayCellRootFrames: [Date: CGRect] = [:]
    @State private var regularTimedColumnRootFrames: [Date: CGRect] = [:]
    @GestureState private var activeTimedDrag: CalendarEventDragSelection?
    @GestureState private var activeAllDayDrag: CalendarEventDragSelection?
    @GestureState private var activeMonthDrag: CalendarEventDragSelection?
    @GestureState private var activeCompactMonthDrag: CalendarEventDragSelection?

    private var usesRegularGrid: Bool {
        #if targetEnvironment(macCatalyst)
        return !typeSize.isAccessibilitySize
        #else
        return horizontalSizeClass == .regular && !typeSize.isAccessibilitySize
        #endif
    }

    private var deviceLabel: String {
        DevicePlatform.deviceName
    }

    var body: some View {
        let calendar = Calendar.current

        TimelineView(.everyMinute) { context in
            calendarContent(now: context.date, calendar: calendar)
        }
        .coordinateSpace(name: "calendar-root-space")
            .onGeometryChange(for: CGSize.self) { proxy in
                proxy.size
            } action: { newSize in
                rootContainerSize = newSize
            }
            .overlay(alignment: .topLeading) {
                let fallbackAnchor = CGRect(
                    x: max(16, rootContainerSize.width - 48),
                    y: 12,
                    width: 32,
                    height: 32
                )
                let anchor = popoverAnchorRect ?? fallbackAnchor
                Color.clear
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .allowsHitTesting(false)
                    .popover(item: $popoverDraft, attachmentAnchor: .rect(.rect(anchor))) { draft in
                        CalendarEventCreationView(
                            draft: draft,
                            treeOptions: CalendarDestinationPickerModel.buildTreeOptions(from: store.sidebarTree),
                            isCompactSheet: false,
                            onCancel: { popoverDraft = nil },
                            onSave: { saveEventDraft($0, calendar: calendar) }
                        )
                    }
            }
            .sheet(item: $sheetDraft) { draft in
                CalendarEventCreationView(
                    draft: draft,
                    treeOptions: CalendarDestinationPickerModel.buildTreeOptions(from: store.sidebarTree),
                    isCompactSheet: true,
                    onCancel: { sheetDraft = nil },
                    onSave: { saveEventDraft($0, calendar: calendar) }
                )
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
            }
            .onChange(of: newEventTrigger) { _, _ in
                presentDefaultEventDraft(calendar: calendar)
            }
            .toolbar {
                ToolbarItem(placement: .bottomBar) {
                    Button("Today") {
                        jumpToDate(Date(), calendar: calendar)
                        todayRequest += 1
                    }
                    .keyboardShortcut("t", modifiers: .command)
                    .accessibilityIdentifier("calendar-today-button")
                }
            }
    }

    @ViewBuilder
    private func calendarContent(now: Date, calendar: Calendar) -> some View {
        switch layout {
        case .month:
            let days = CalendarDateGrid.monthGridDays(containing: selectedDate, calendar: calendar)
            let buckets = WorkspaceCalendarSnapshot.dayBuckets(for: days, from: items, calendar: calendar)
            let nearest = nearestItemOutside(days: days, calendar: calendar)
            if usesRegularGrid {
                calendarWithInspector(now: now, calendar: calendar) {
                    VStack(spacing: 0) {
                        periodHeader(nearest: nearest, calendar: calendar)
                        regularMonthGrid(days: days, buckets: buckets, now: now, calendar: calendar)
                    }
                }
            } else {
                ScrollView {
                    VStack(spacing: 0) {
                        periodHeader(nearest: nearest, calendar: calendar)
                        compactMonth(days: days, buckets: buckets, now: now, calendar: calendar)
                    }
                }
                .scrollBounceBehavior(.always)
            }
        case .week:
            let week = CalendarDateGrid.weekDays(containing: selectedDate, calendar: calendar)
            let columns = weekColumns(in: week, calendar: calendar)
            let buckets = WorkspaceCalendarSnapshot.dayBuckets(for: columns, from: items, calendar: calendar)
            let nearest = nearestItemOutside(days: week, calendar: calendar)
            calendarWithInspector(now: now, calendar: calendar) {
                weekTimeline(
                    days: columns,
                    buckets: buckets,
                    now: now,
                    calendar: calendar
                ) {
                    periodHeader(nearest: nearest, calendar: calendar)
                    if !usesRegularGrid {
                        compactWeekStrip(week, now: now, calendar: calendar)
                    }
                }
            }
        case .agenda:
            agenda(now: now, calendar: calendar)
        }
    }

    private func weekColumns(in days: [Date], calendar: Calendar) -> [Date] {
        if usesRegularGrid { return days }
        if typeSize.isAccessibilitySize { return [calendar.startOfDay(for: selectedDate)] }
        let index = days.firstIndex(where: { calendar.isDate($0, inSameDayAs: selectedDate) }) ?? 0
        return Array(days.dropFirst(max(0, min(index, days.count - 2))).prefix(2))
    }

    private func calendarWithInspector<Content: View>(
        now: Date,
        calendar: Calendar,
        @ViewBuilder content: () -> Content
    ) -> some View {
        HStack(spacing: 0) {
            content()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            if usesRegularGrid && showingDayInspector {
                Divider()
                calendarDayInspector(day: selectedDate, allFilteredItems: items, now: now, calendar: calendar)
                    .frame(width: 310)
                    .transition(reduceMotion ? .opacity : .move(edge: .trailing))
            }
        }
        .background(Color(.systemBackground))
    }

    @ViewBuilder
    private var calendarStatus: some View {
        if store.folderUnavailable || sync.status == .approvalRequired {
            statusBanner
        }
        if items.isEmpty && !store.folderUnavailable {
            Text(hasFilters ? "No matching items" : "No scheduled items")
                .font(.footnote)
                .foregroundStyle(HighContrastTint.secondaryText)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.vertical, 6)
                .accessibilityIdentifier("calendar-empty-status")
        }
    }

    // MARK: - Status Banner & Header Controls

    private var statusBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(HighContrastTint.overdueText)
                .accessibilityHidden(true)
            Text(
                store.folderUnavailable
                    ? "Notes folder unavailable. Reconnect it or choose a folder in Settings."
                    : "Sharing paused. Unlink this \(deviceLabel) in Settings to join again."
            )
            .font(.footnote)
            .foregroundStyle(.primary)
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(Color(.secondarySystemGroupedBackground))
        .accessibilityIdentifier("calendar-sync-status")
    }

    private func periodHeader(nearest: Date?, calendar: Calendar) -> some View {
        let range = layout == .week ? "week" : "month"

        return VStack(spacing: 0) {
            calendarStatus
            HStack(spacing: 0) {
                Text(CalendarDateGrid.periodTitle(for: layout, focusedDate: selectedDate, calendar: calendar))
                    .font(.title3.bold())
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("calendar-period-title")
                Spacer(minLength: 4)
                periodStepButton(-1, label: "Previous " + range, id: "calendar-prev-period", calendar: calendar)
                periodStepButton(1, label: "Next " + range, id: "calendar-next-period", calendar: calendar)
            }
            .padding(.leading, 16)
            .padding(.trailing, 8)

            if let nearest {
                emptyPeriodHint(periodName: "this " + range, nearestDate: nearest, calendar: calendar)
            }
        }
        .background(Color(.systemBackground))
    }

    private func periodStepButton(_ delta: Int, label: String, id: String, calendar: Calendar) -> some View {
        Button {
            jumpToDate(CalendarDateGrid.shifted(selectedDate, mode: layout, delta: delta, calendar: calendar), calendar: calendar)
        } label: {
            Image(systemName: delta < 0 ? "chevron.backward" : "chevron.forward")
                .font(.body.weight(.medium))
                .foregroundStyle(HighContrastTint.accent)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityIdentifier(id)
    }

    // MARK: - Day Inspector Sidebar

    private func calendarDayInspector(
        day: Date,
        allFilteredItems: [WorkspaceCalendarItem],
        now: Date,
        calendar: Calendar
    ) -> some View {
        let dayKey = calendar.startOfDay(for: day)
        let buckets = WorkspaceCalendarSnapshot.dayBuckets(for: [dayKey], from: allFilteredItems, calendar: calendar)
        let dayItems = buckets[dayKey] ?? []
        let isToday = calendar.isDate(dayKey, inSameDayAs: now)
        let allDayItems = dayItems.filter { item in
            if item.isAllDay { return true }
            if let seg = item.timedSegment(on: dayKey, calendar: calendar),
               seg.startMinute == 0 && seg.endMinute == 1440 {
                return true
            }
            return false
        }
        let timedItems = dayItems.filter { item in
            guard !item.isAllDay else { return false }
            if let seg = item.timedSegment(on: dayKey, calendar: calendar),
               seg.startMinute == 0 && seg.endMinute == 1440 {
                return false
            }
            return true
        }
        let timedBlocks = WorkspaceCalendarSnapshot.overlapLayout(for: timedItems, on: dayKey, calendar: calendar)

        return VStack(spacing: 0) {
            // Day Inspector Header
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .center, spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(dayKey.formatted(.dateTime.weekday(.wide)))
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(isToday ? HighContrastTint.todayText : HighContrastTint.secondaryText)
                            if isToday {
                                Text("Today")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(Color.white)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 1.5)
                                    .background(Capsule().fill(Color.spitiAccent))
                            }
                        }
                        Text(dayKey.formatted(.dateTime.month(.wide).day().year()))
                            .font(.title3.bold())
                            .foregroundStyle(Color(.label))
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("calendar-inspector-title")
                    }

                    Spacer(minLength: 4)

                    HStack(spacing: 2) {
                        Button {
                            stepInspectorDay(by: -1, calendar: calendar)
                        } label: {
                            Image(systemName: "chevron.left")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(Color(.label))
                                .frame(width: 28, height: 28)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Previous day")
                        .accessibilityIdentifier("calendar-inspector-prev-day")

                        Button {
                            stepInspectorDay(by: 1, calendar: calendar)
                        } label: {
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(Color(.label))
                                .frame(width: 28, height: 28)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Next day")
                        .accessibilityIdentifier("calendar-inspector-next-day")
                    }
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(Color(.secondarySystemFill))
                    )

                    Button {
                        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                            showingDayInspector = false
                        }
                    } label: {
                        Image(systemName: "xmark")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(HighContrastTint.secondaryText)
                            .frame(width: 28, height: 28)
                            .background(Circle().fill(Color(.secondarySystemFill)))
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Close day sidebar")
                    .accessibilityIdentifier("calendar-inspector-close")
                }

                HStack(spacing: 8) {
                    Text(dayItems.isEmpty ? "No scheduled items" : "\(dayItems.count) \(dayItems.count == 1 ? "item" : "items")")
                        .font(.footnote)
                        .foregroundStyle(HighContrastTint.secondaryText)
                    Spacer(minLength: 4)
                    if layout == .month {
                        Button {
                            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.16)) {
                                layout = .week
                            }
                        } label: {
                            Label("Open Week", systemImage: "calendar.day.timeline.left")
                                .font(.footnote.weight(.medium))
                                .foregroundStyle(HighContrastTint.accent)
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("calendar-inspector-open-week")
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background(Color(.secondarySystemGroupedBackground))

            Divider()

            if dayItems.isEmpty {
                VStack(spacing: 12) {
                    Spacer(minLength: 24)
                    Image(systemName: "calendar")
                        .font(.system(size: 32, weight: .light))
                        .foregroundStyle(HighContrastTint.secondaryText)
                        .accessibilityHidden(true)
                    Text("No Events")
                        .font(.headline)
                        .foregroundStyle(Color(.label))
                    Text("Nothing scheduled for \(dayKey.formatted(.dateTime.month(.abbreviated).day())).")
                        .font(.subheadline)
                        .foregroundStyle(HighContrastTint.secondaryText)
                        .multilineTextAlignment(.center)
                    Spacer(minLength: 24)
                }
                .padding(.horizontal, 20)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        if !allDayItems.isEmpty {
                            VStack(alignment: .leading, spacing: 8) {
                                Text("All-Day & Due")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(HighContrastTint.secondaryText)
                                    .textCase(.uppercase)

                                VStack(spacing: 8) {
                                    ForEach(allDayItems) { item in
                                        dayInspectorItemCard(item: item, day: dayKey, now: now, calendar: calendar)
                                    }
                                }
                            }
                        }

                        if !timedBlocks.isEmpty {
                            VStack(alignment: .leading, spacing: 8) {
                                Text("Schedule")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(HighContrastTint.secondaryText)
                                    .textCase(.uppercase)

                                dayInspectorTimeline(
                                    day: dayKey,
                                    blocks: timedBlocks,
                                    isToday: isToday,
                                    now: now,
                                    calendar: calendar
                                )
                            }
                        }
                    }
                    .padding(16)
                }
            }
        }
        .background(Color(.systemGroupedBackground))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("calendar-day-inspector")
    }

    private func dayInspectorItemCard(
        item: WorkspaceCalendarItem,
        day: Date,
        now: Date,
        calendar: Calendar
    ) -> some View {
        let isOverdue = item.isOverdue(relativeTo: now, calendar: calendar)
        let accentBarColor = dotColor(for: item, isOverdue: isOverdue)

        return Button {
            onOpenPage(item.pagePath)
        } label: {
            HStack(alignment: .top, spacing: 10) {
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .fill(accentBarColor)
                    .frame(width: 3.5)

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 5) {
                        itemKindSymbol(for: item, isOverdue: isOverdue)
                            .font(.caption)
                            .foregroundStyle(pillForegroundColor(for: item, isOverdue: isOverdue))
                        Text(item.title)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Color(.label))
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    HStack(spacing: 6) {
                        Text(item.timeSubtitle(for: day, relativeTo: now, calendar: calendar))
                            .font(.caption.weight(isOverdue ? .semibold : .regular))
                            .foregroundStyle(isOverdue ? HighContrastTint.overdueText : HighContrastTint.secondaryText)
                        Text("·")
                            .font(.caption)
                            .foregroundStyle(HighContrastTint.secondaryText)
                            .accessibilityHidden(true)
                        Text(item.sourceLabel)
                            .font(.caption)
                            .foregroundStyle(HighContrastTint.secondaryText)
                            .lineLimit(1)
                    }

                    if !item.effectiveTags.isEmpty {
                        HStack(spacing: 4) {
                            ForEach(item.effectiveTags.sorted().prefix(3), id: \.self) { tag in
                                Text("#\(tag)")
                                    .font(.caption2.weight(.medium))
                                    .foregroundStyle(HashtagColor.color(for: tag))
                            }
                        }
                    }
                }

                Spacer(minLength: 4)

                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(Color(.tertiaryLabel))
                    .padding(.top, 3)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color(.secondarySystemGroupedBackground))
            )
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .opacity(nonMatchingItemIDs.contains(item.id) ? SavedViewStickyRetention.nonMatchingOpacity : 1.0)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(item.accessibilityDescription(for: day, relativeTo: now, calendar: calendar))
        .accessibilityHint("Opens \(item.title)")
        .accessibilityIdentifier("calendar-inspector-event-\(item.id)")
    }

    private func dayInspectorTimeline(
        day: Date,
        blocks: [CalendarTimedBlockLayout],
        isToday: Bool,
        now: Date,
        calendar: Calendar
    ) -> some View {
        let hourHeight: CGFloat = 56
        let timeGutterWidth: CGFloat = 46
        let minMinute = blocks.map(\.startMinute).min() ?? (8 * 60)
        let maxMinute = blocks.map(\.endMinute).max() ?? (18 * 60)
        let startHour = max(0, (minMinute / 60) - 1)
        let endHour = min(24, max((maxMinute + 59) / 60 + 1, startHour + 6))
        let hourCount = max(1, endHour - startHour)
        let timelineHeight = CGFloat(hourCount) * hourHeight
        let startOffsetMinutes = CGFloat(startHour * 60)

        return HStack(alignment: .top, spacing: 0) {
            VStack(spacing: 0) {
                ForEach(startHour..<endHour, id: \.self) { hour in
                    Text(hourLabel(hour, calendar: calendar))
                        .font(.caption2)
                        .monospacedDigit()
                        .foregroundStyle(HighContrastTint.secondaryText)
                        .frame(width: timeGutterWidth - 6, height: hourHeight, alignment: .topTrailing)
                        .padding(.trailing, 6)
                }
            }
            .frame(width: timeGutterWidth)

            GeometryReader { geo in
                ZStack(alignment: .topLeading) {
                    VStack(spacing: 0) {
                        ForEach(startHour..<endHour, id: \.self) { _ in
                            VStack(spacing: 0) {
                                Divider().opacity(0.45)
                                Spacer(minLength: 0)
                            }
                            .frame(height: hourHeight)
                        }
                    }

                    if isToday {
                        let comps = calendar.dateComponents([.hour, .minute], from: now)
                        let minutes = CGFloat((comps.hour ?? 0) * 60 + (comps.minute ?? 0)) - startOffsetMinutes
                        if minutes >= 0 && minutes <= CGFloat(hourCount * 60) {
                            let y = minutes / 60.0 * hourHeight
                            HStack(spacing: 0) {
                                Circle()
                                    .fill(Color.spitiAccent)
                                    .frame(width: 6, height: 6)
                                Rectangle()
                                    .fill(Color.spitiAccent)
                                    .frame(height: 1.5)
                            }
                            .offset(x: -3, y: y - 3)
                            .allowsHitTesting(false)
                        }
                    }

                    ForEach(blocks) { block in
                        let colCount = CGFloat(max(1, block.columnCount))
                        let colWidth = max(40, (geo.size.width - 4) / colCount)
                        let xOffset = 2 + CGFloat(block.column) * colWidth
                        let yOffset = max(0, (CGFloat(block.startMinute) - startOffsetMinutes) / 60.0 * hourHeight)
                        let durationMinutes = max(30, block.endMinute - block.startMinute)
                        let rawHeight = CGFloat(durationMinutes) / 60.0 * hourHeight
                        let blockHeight = min(timelineHeight - yOffset, max(36, rawHeight - 2))
                        let isOverdue = block.item.isOverdue(relativeTo: now, calendar: calendar)

                        Button {
                            onOpenPage(block.item.pagePath)
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(block.item.timeSubtitle(for: day, relativeTo: now, calendar: calendar))
                                    .font(.caption2.weight(.semibold))
                                    .monospacedDigit()
                                    .foregroundStyle(pillForegroundColor(for: block.item, isOverdue: isOverdue))
                                    .lineLimit(1)
                                Text(block.item.title)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(Color(.label))
                                    .lineLimit(2)
                                if blockHeight >= 56 {
                                    Text(block.item.sourceLabel)
                                        .font(.caption2)
                                        .foregroundStyle(HighContrastTint.secondaryText)
                                        .lineLimit(1)
                                }
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .frame(width: max(36, colWidth - 4), height: blockHeight, alignment: .topLeading)
                            .background(
                                ZStack {
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .fill(Color(.secondarySystemGroupedBackground))
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .fill(pillBackgroundColor(for: block.item, isOverdue: isOverdue))
                                }
                            )
                            .overlay(alignment: .leading) {
                                RoundedRectangle(cornerRadius: 2, style: .continuous)
                                    .fill(dotColor(for: block.item, isOverdue: isOverdue))
                                    .frame(width: 3.5)
                                    .padding(.vertical, 3)
                            }
                            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .opacity(nonMatchingItemIDs.contains(block.item.id) ? SavedViewStickyRetention.nonMatchingOpacity : 1.0)
                        }
                        .buttonStyle(.plain)
                        .offset(x: xOffset, y: yOffset)
                        .accessibilityLabel(block.item.accessibilityDescription(for: day, relativeTo: now, calendar: calendar))
                        .accessibilityHint("Opens \(block.item.title)")
                        .accessibilityIdentifier("calendar-inspector-event-\(block.item.id)")
                    }
                }
            }
            .frame(maxWidth: .infinity, minHeight: timelineHeight, maxHeight: timelineHeight)
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 6)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color(.secondarySystemGroupedBackground))
        )
    }

    private func stepInspectorDay(by delta: Int, calendar: Calendar) {
        if let next = calendar.date(byAdding: .day, value: delta, to: selectedDate) {
            jumpToDate(next, calendar: calendar)
        }
    }

    private func jumpToDate(_ date: Date, calendar: Calendar) {
        selectedDate = calendar.startOfDay(for: date)
    }

    private func nearestItemOutside(days: [Date], calendar: Calendar) -> Date? {
        guard let first = days.first, let last = days.last,
              let end = calendar.date(byAdding: .day, value: 1, to: last),
              !items.contains(where: { $0.overlaps(rangeStart: first, rangeEndExclusive: end, calendar: calendar) })
        else { return nil }
        return WorkspaceCalendarSnapshot.nearestItemDate(to: selectedDate, in: items, calendar: calendar)
    }

    // MARK: - Month View

    private func regularMonthGrid(
        days: [Date],
        buckets: [Date: [WorkspaceCalendarItem]],
        now: Date,
        calendar: Calendar
    ) -> some View {
        let weekdays = CalendarDateGrid.weekdaySymbols(calendar: calendar)
        let rows = stride(from: 0, to: days.count, by: 7).map { idx in
            Array(days[idx..<min(idx + 7, days.count)])
        }

        return VStack(spacing: 0) {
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
                                        items: buckets[dayKey] ?? [],
                                        isDragHighlighted: isDayHighlighted(dayKey, in: activeMonthDrag, calendar: calendar),
                                        now: now,
                                        calendar: calendar
                                    )
                                    .frame(width: colWidth, alignment: .topLeading)
                                    .frame(minHeight: rowHeight, alignment: .topLeading)
                                    .id(dayKey)
                                    .onGeometryChange(for: CGRect.self) { proxy in
                                        proxy.frame(in: .named("regular-month-grid"))
                                    } action: { rect in
                                        regularMonthCellFrames[dayKey] = rect
                                    }
                                    .onGeometryChange(for: CGRect.self) { proxy in
                                        proxy.frame(in: .named("calendar-root-space"))
                                    } action: { rect in
                                        regularMonthCellRootFrames[dayKey] = rect
                                    }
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
                    .coordinateSpace(name: "regular-month-grid")
                    .simultaneousGesture(regularMonthDragGesture(days: days, calendar: calendar))
                }
            }
        }
    }

    private func regularMonthCell(
        day: Date,
        items: [WorkspaceCalendarItem],
        isDragHighlighted: Bool,
        now: Date,
        calendar: Calendar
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
                selectDayForInspector(day, calendar: calendar)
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
                monthEventPill(item: item, day: day, now: now, calendar: calendar)
            }

            if overflowCount > 0 {
                Button {
                    selectDayForInspector(day, calendar: calendar)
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
                .accessibilityIdentifier("calendar-overflow-\(NoteDocument.formatISODate(day, calendar: calendar))")
            }

            Spacer(minLength: 0)
        }
        .padding(5)
        .background(
            isDragHighlighted
                ? Color.spitiAccent.opacity(0.18)
                : (isSelected && showingDayInspector
                    ? Color.spitiAccent.opacity(0.08)
                    : (!isInMonth
                        ? Color(.secondarySystemBackground).opacity(0.55)
                        : (isWeekend ? Color(.secondarySystemBackground).opacity(0.32) : Color(.systemBackground))))
        )
        .overlay(
            Rectangle()
                .stroke(
                    isDragHighlighted
                        ? Color.spitiAccent
                        : (isSelected && showingDayInspector ? Color.spitiAccent.opacity(0.55) : Color.clear),
                    lineWidth: 1.5
                )
        )
        .contentShape(Rectangle())
        .onTapGesture {
            selectDayForInspector(day, calendar: calendar)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("calendar-day-\(NoteDocument.formatISODate(day, calendar: calendar))")
    }

    private func selectDayForInspector(_ day: Date, calendar: Calendar) {
        jumpToDate(day, calendar: calendar)
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
            showingDayInspector = true
        }
    }

    private func monthEventPill(
        item: WorkspaceCalendarItem,
        day: Date,
        now: Date,
        calendar: Calendar
    ) -> some View {
        let isOverdue = item.isOverdue(relativeTo: now, calendar: calendar)
        let tintColor = pillBackgroundColor(for: item, isOverdue: isOverdue)
        let textColor = pillForegroundColor(for: item, isOverdue: isOverdue)

        return Button {
            onOpenPage(item.pagePath)
        } label: {
            HStack(spacing: 4) {
                itemKindSymbol(for: item, isOverdue: isOverdue)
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
            .opacity(nonMatchingItemIDs.contains(item.id) ? SavedViewStickyRetention.nonMatchingOpacity : 1.0)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(item.accessibilityDescription(for: day, relativeTo: now, calendar: calendar))
        .accessibilityHint("Opens page")
        .accessibilityIdentifier("calendar-event-\(item.id)")
    }

    private func compactMonth(
        days: [Date],
        buckets: [Date: [WorkspaceCalendarItem]],
        now: Date,
        calendar: Calendar
    ) -> some View {
        let selectedDayKey = calendar.startOfDay(for: selectedDate)
        let selectedItems = buckets[selectedDayKey] ?? []
        let weekdays = CalendarDateGrid.veryShortWeekdaySymbols(calendar: calendar)
        let rows = stride(from: 0, to: days.count, by: 7).map { days[$0..<min($0 + 7, days.count)] }

        return VStack(alignment: .leading, spacing: 12) {
            if typeSize.isAccessibilitySize {
                accessibleDayStepper(calendar: calendar)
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
                                compactDayCell(
                                    day: day,
                                    items: buckets[calendar.startOfDay(for: day)] ?? [],
                                    isInMonth: calendar.isDate(day, equalTo: selectedDate, toGranularity: .month),
                                    isToday: calendar.isDate(day, inSameDayAs: now),
                                    isSelected: calendar.isDate(day, inSameDayAs: selectedDate),
                                    isDragHighlighted: isDayHighlighted(day, in: activeCompactMonthDrag, calendar: calendar),
                                    now: now,
                                    calendar: calendar
                                )
                                .onGeometryChange(for: CGRect.self) { proxy in
                                    proxy.frame(in: .named("compact-month-grid"))
                                } action: { rect in
                                    compactMonthCellFrames[day] = rect
                                }
                            }
                        }
                    }
                }
                .coordinateSpace(name: "compact-month-grid")
                .simultaneousGesture(compactMonthDragGesture(days: days, calendar: calendar))
                .padding(.horizontal, 8)
            }

            Divider()
            VStack(alignment: .leading, spacing: 6) {
                agendaHeading(selectedDate, now: now, calendar: calendar)
                if selectedItems.isEmpty && !items.isEmpty {
                    Text("No items on this day")
                        .font(.subheadline)
                        .foregroundStyle(HighContrastTint.secondaryText)
                }
                ForEach(selectedItems) { item in
                    agendaRow(item: item, day: selectedDate, now: now, calendar: calendar)
                }
            }
            .padding(.horizontal, 16)
        }
        .padding(.bottom, 16)
    }

    private func accessibleDayStepper(calendar: Calendar) -> some View {
        HStack(spacing: 0) {
            dayStepButton(-1, calendar: calendar)
            Text(selectedDate.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day()))
                .font(.body.weight(.semibold))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity)
                .accessibilityIdentifier("calendar-day-\(NoteDocument.formatISODate(selectedDate, calendar: calendar))")
            dayStepButton(1, calendar: calendar)
        }
        .padding(.horizontal, 8)
    }

    private func dayStepButton(_ delta: Int, calendar: Calendar) -> some View {
        Button {
            stepInspectorDay(by: delta, calendar: calendar)
        } label: {
            Image(systemName: delta < 0 ? "chevron.backward" : "chevron.forward")
                .foregroundStyle(HighContrastTint.accent)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(delta < 0 ? "Previous day" : "Next day")
        .accessibilityIdentifier(delta < 0 ? "calendar-prev-day" : "calendar-next-day")
    }

    private func compactDayCell(
        day: Date,
        items: [WorkspaceCalendarItem],
        isInMonth: Bool,
        isToday: Bool,
        isSelected: Bool,
        isDragHighlighted: Bool,
        now: Date,
        calendar: Calendar
    ) -> some View {
        let dayNum = calendar.component(.day, from: day)
        let dotItems = Array(items.prefix(3))
        let iso = NoteDocument.formatISODate(day, calendar: calendar)

        return Button {
            jumpToDate(day, calendar: calendar)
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
                                .fill(dotColor(for: item, isOverdue: item.isOverdue(relativeTo: now, calendar: calendar)))
                                .frame(width: 5, height: 5)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isDragHighlighted ? Color.spitiAccent.opacity(0.18) : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(day.formatted(.dateTime.weekday(.wide).month(.wide).day()))
        .accessibilityValue(items.isEmpty ? "No items" : "\(items.count) \(items.count == 1 ? "item" : "items")")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("calendar-day-\(iso)")
    }

    // MARK: - Week View

    private func weekTimeline<Header: View>(
        days: [Date],
        buckets: [Date: [WorkspaceCalendarItem]],
        now: Date,
        calendar: Calendar,
        @ViewBuilder header: () -> Header
    ) -> some View {
        let timeGutterWidth: CGFloat = typeSize.isAccessibilitySize ? 94 : 48
        let hourHeight: CGFloat = typeSize.isAccessibilitySize ? 100 : 52
        let totalGridHeight = hourHeight * 24
        let allDayByDay = Dictionary(uniqueKeysWithValues: days.map { day in
            let key = calendar.startOfDay(for: day)
            let dayItems = (buckets[key] ?? []).filter { item in
                if item.isAllDay { return true }
                guard let segment = item.timedSegment(on: key, calendar: calendar) else { return false }
                return segment.startMinute == 0 && segment.endMinute == 1440
            }
            return (key, dayItems)
        })
        let timedByDay = Dictionary(uniqueKeysWithValues: days.map { day in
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

        return ScrollViewReader { proxy in
            ScrollView {
                HStack(alignment: .top, spacing: 0) {
                    VStack(spacing: 0) {
                        ForEach(0..<24, id: \.self) { hour in
                            Text(hourLabel(hour, calendar: calendar))
                                .font(.caption2)
                                .monospacedDigit()
                                .foregroundStyle(HighContrastTint.secondaryText)
                                .frame(width: timeGutterWidth - 6, height: hourHeight, alignment: .topTrailing)
                                .padding(.trailing, 6)
                                .accessibilityIdentifier("calendar-hour-\(hour)")
                                .id(hour)
                        }
                    }
                    .frame(width: timeGutterWidth)

                    HStack(spacing: 0) {
                        ForEach(Array(days.enumerated()), id: \.offset) { idx, day in
                            let key = calendar.startOfDay(for: day)
                            let blocks = timedByDay[key] ?? []
                            let isToday = calendar.isDate(key, inSameDayAs: now)
                            let isWeekend = calendar.isDateInWeekend(key)
                            weekTimedColumn(
                                day: key,
                                blocks: blocks,
                                isToday: isToday,
                                hourHeight: hourHeight,
                                now: now,
                                calendar: calendar
                            )
                            .background(isWeekend ? Color(.secondarySystemBackground).opacity(0.28) : Color.clear)
                            .frame(maxWidth: .infinity, minHeight: totalGridHeight, maxHeight: totalGridHeight)
                            .id(key)

                            if idx < days.count - 1 {
                                Divider()
                            }
                        }
                    }
                }
            }
            .safeAreaInset(edge: .top, spacing: 0) {
                VStack(spacing: 0) {
                    periodHeader
                    weekColumnHeadings(days, gutterWidth: timeGutterWidth, now: now, calendar: calendar)
                    weekAllDayBand(
                        days: days,
                        itemsByDay: allDayByDay,
                        gutterWidth: timeGutterWidth,
                        now: now,
                        calendar: calendar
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
    private func compactWeekStrip(_ days: [Date], now: Date, calendar: Calendar) -> some View {
        if typeSize.isAccessibilitySize {
            accessibleDayStepper(calendar: calendar)
        } else {
            HStack(spacing: 0) {
                ForEach(days, id: \.self) { day in
                    let isSelected = calendar.isDate(day, inSameDayAs: selectedDate)
                    let isToday = calendar.isDate(day, inSameDayAs: now)
                    Button {
                        jumpToDate(day, calendar: calendar)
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

    private func weekColumnHeadings(_ days: [Date], gutterWidth: CGFloat, now: Date, calendar: Calendar) -> some View {
        HStack(spacing: 0) {
            Color.clear.frame(width: gutterWidth, height: 1)
            ForEach(days, id: \.self) { day in
                let dateLabel = day.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())
                if usesRegularGrid {
                    Button {
                        selectDayForInspector(day, calendar: calendar)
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

    private func weekAllDayBand(
        days: [Date],
        itemsByDay: [Date: [WorkspaceCalendarItem]],
        gutterWidth: CGFloat,
        now: Date,
        calendar: Calendar
    ) -> some View {
        let hasAnyAllDay = itemsByDay.values.contains { !$0.isEmpty }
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
                    let isHighlighted = isDayHighlighted(key, in: activeAllDayDrag, calendar: calendar)
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(dayAllDay) { item in
                            monthEventPill(item: item, day: key, now: now, calendar: calendar)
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
                        regularAllDayCellFrames[key] = rect
                    }
                    .onGeometryChange(for: CGRect.self) { proxy in
                        proxy.frame(in: .named("calendar-root-space"))
                    } action: { rect in
                        regularAllDayCellRootFrames[key] = rect
                    }

                    if idx < days.count - 1 {
                        Divider()
                    }
                }
            }
            .coordinateSpace(name: "regular-allday-strip")
            .simultaneousGesture(regularAllDayDragGesture(days: days, calendar: calendar))
        }
        .fixedSize(horizontal: false, vertical: true)

        return VStack(spacing: 0) {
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
    }

    private func weekTimedColumn(
        day: Date,
        blocks: [CalendarTimedBlockLayout],
        isToday: Bool,
        hourHeight: CGFloat,
        now: Date,
        calendar: Calendar
    ) -> some View {
        GeometryReader { geo in
            ZStack(alignment: .topLeading) {
                // Horizontal hour dividers
                VStack(spacing: 0) {
                    ForEach(0..<24, id: \.self) { _ in
                        VStack(spacing: 0) {
                            Divider().opacity(0.45)
                            Spacer(minLength: 0)
                        }
                        .frame(height: hourHeight)
                    }
                }

                // Current time line on today
                if isToday {
                    let comps = calendar.dateComponents([.hour, .minute], from: now)
                    let minutes = CGFloat((comps.hour ?? 0) * 60 + (comps.minute ?? 0))
                    let y = (minutes / 60.0) * hourHeight
                    HStack(spacing: 0) {
                        Circle()
                            .fill(Color.spitiAccent)
                            .frame(width: 6, height: 6)
                        Rectangle()
                            .fill(Color.spitiAccent)
                            .frame(height: 1.5)
                    }
                    .offset(x: -3, y: y - 3)
                    .accessibilityHidden(true)
                }

                ForEach(blocks) { layout in
                    let columnWidth = max(0, geo.size.width - 4) / CGFloat(layout.columnCount)
                    let x = 2 + CGFloat(layout.column) * columnWidth
                    let y = (CGFloat(layout.startMinute) / 60) * hourHeight
                    let rawHeight = (CGFloat(layout.endMinute - layout.startMinute) / 60) * hourHeight
                    let height = min(24 * hourHeight - y, max(24, rawHeight))

                    Button {
                        onOpenPage(layout.item.pagePath)
                    } label: {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(layout.item.title)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            if height >= hourHeight {
                                Text(layout.item.timeSubtitle(for: day, relativeTo: now, calendar: calendar))
                                    .font(.caption2)
                                    .monospacedDigit()
                                    .foregroundStyle(HighContrastTint.secondaryText)
                                    .lineLimit(1)
                            }
                        }
                        .padding(.horizontal, 5)
                        .padding(.vertical, 3)
                        .frame(width: max(0, columnWidth - 2), height: height, alignment: .topLeading)
                        .background(
                            ZStack {
                                RoundedRectangle(cornerRadius: 6)
                                    .fill(Color(.systemBackground))
                                RoundedRectangle(cornerRadius: 6)
                                    .fill(Color.spitiAccent.opacity(0.14))
                            }
                        )
                        .overlay(alignment: .leading) {
                            RoundedRectangle(cornerRadius: 2, style: .continuous)
                                .fill(Color.spitiAccent)
                                .frame(width: 3)
                                .padding(.vertical, 2)
                        }
                        .clipped()
                        .contentShape(Rectangle())
                        .opacity(nonMatchingItemIDs.contains(layout.item.id) ? SavedViewStickyRetention.nonMatchingOpacity : 1.0)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(layout.item.accessibilityDescription(for: day, relativeTo: now, calendar: calendar))
                    .accessibilityHint("Opens page")
                    .accessibilityIdentifier("calendar-event-\(layout.item.id)")
                    .offset(x: x, y: y)
                }

                // Live drag-to-create selection preview
                if case let .timed(dragDay, anchorMin, currentMin) = activeTimedDrag,
                   calendar.isDate(dragDay, inSameDayAs: day) {
                    let normalized = CalendarEventDragMath.normalizedTimedRange(
                        day: day,
                        anchorMinute: anchorMin,
                        currentMinute: currentMin,
                        calendar: calendar
                    )
                    let y = (CGFloat(normalized.startMinute) / 60.0) * hourHeight
                    let height = max(22, (CGFloat(normalized.endMinute - normalized.startMinute) / 60.0) * hourHeight)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(CalendarEventDragMath.formattedMinuteRange(
                            day: day,
                            startMinute: normalized.startMinute,
                            endMinute: normalized.endMinute,
                            calendar: calendar
                        ))
                        .font(.caption2.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(.white)
                        Text("New Event")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.92))
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .frame(width: max(20, geo.size.width - 4), height: height, alignment: .topLeading)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(Color.spitiAccent.opacity(0.82))
                    )
                    .offset(x: 2, y: y)
                    .allowsHitTesting(false)
                }
            }
            .contentShape(Rectangle())
            .accessibilityElement(children: .contain)
            .accessibilityLabel(day.formatted(.dateTime.weekday(.wide).month(.wide).day()))
            .onGeometryChange(for: CGRect.self) { proxy in
                proxy.frame(in: .named("calendar-root-space"))
            } action: { rect in
                regularTimedColumnRootFrames[day] = rect
            }
            .simultaneousGesture(regularTimedDragGesture(day: day, hourHeight: hourHeight, calendar: calendar))
        }
    }

    private func agenda(now: Date, calendar: Calendar) -> some View {
        let sections = WorkspaceCalendarSnapshot.agendaSections(from: items, calendar: calendar)
        let selectedDay = calendar.startOfDay(for: selectedDate)
        let anchor = sections.first { $0.day >= selectedDay }?.day ?? sections.last?.day

        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if sections.isEmpty {
                        agendaHeading(selectedDate, now: now, calendar: calendar)
                            .padding(.horizontal, 16)
                            .padding(.top, 16)
                            .accessibilityIdentifier("calendar-empty-agenda-date")
                    }
                    calendarStatus
                    ForEach(sections) { section in
                        VStack(alignment: .leading, spacing: 0) {
                            agendaHeading(section.day, now: now, calendar: calendar)
                                .padding(.bottom, 6)
                            Divider()
                            ForEach(section.items) { item in
                                agendaRow(item: item, day: section.day, now: now, calendar: calendar, showsFullRange: true)
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.top, 16)
                        .padding(.bottom, 8)
                        .id(section.day)
                    }
                }
            }
            .scrollBounceBehavior(.always)
            .onChange(of: selectedDate, initial: true) {
                if let anchor, anchor != sections.first?.day {
                    proxy.scrollTo(anchor, anchor: .top)
                }
            }
            .onChange(of: todayRequest) {
                if let anchor {
                    withAnimation(reduceMotion ? nil : .default) {
                        proxy.scrollTo(anchor, anchor: .top)
                    }
                }
            }
        }
    }

    private func agendaHeading(_ day: Date, now: Date, calendar: Calendar) -> some View {
        let isToday = calendar.isDate(day, inSameDayAs: now)
        let format = Date.FormatStyle.dateTime.weekday(.wide).month(.abbreviated).day()
        let title = calendar.isDate(day, equalTo: now, toGranularity: .year)
            ? day.formatted(format)
            : day.formatted(format.year())

        return Text(isToday ? "\(title) · Today" : title)
            .font(.headline)
            .foregroundStyle(isToday ? HighContrastTint.todayText : .primary)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
    }

    private func agendaRow(
        item: WorkspaceCalendarItem,
        day: Date,
        now: Date,
        calendar: Calendar,
        showsFullRange: Bool = false
    ) -> some View {
        let fullRange = showsFullRange && !item.isAllDay && item.isMultiDay(calendar: calendar)
            ? "\(item.startDate.formatted(date: .abbreviated, time: .shortened)) – \(item.endDate.formatted(date: .abbreviated, time: .shortened))"
            : nil
        let isOverdue = item.isOverdue(relativeTo: now, calendar: calendar)
        let isDueToday = item.isDueToday(relativeTo: now, calendar: calendar)
        let timeColor = subtitleColor(for: item, isOverdue: isOverdue, isToday: isDueToday)
        let textLayout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(alignment: .top, spacing: 12))

        return Button {
            onOpenPage(item.pagePath)
        } label: {
            textLayout {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    if let icon = item.icon {
                        Text(icon).accessibilityHidden(true)
                    }
                    Text(item.title)
                        .font(.body.weight(.medium))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                agendaTime(item, day: day, now: now, calendar: calendar, fullRange: fullRange)
                    .font(.subheadline)
                    .monospacedDigit()
                    .multilineTextAlignment(typeSize.isAccessibilitySize ? .leading : .trailing)
                    .foregroundStyle(timeColor)
            }
            .padding(.leading, 14)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .overlay(alignment: .leading) {
                RoundedRectangle(cornerRadius: 2)
                    .fill(dotColor(for: item, isOverdue: isOverdue))
                    .frame(width: 4)
                    .padding(.vertical, 8)
                    .accessibilityHidden(true)
            }
            .contentShape(Rectangle())
            .opacity(nonMatchingItemIDs.contains(item.id) ? SavedViewStickyRetention.nonMatchingOpacity : 1)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(fullRange.map { "\(item.title), \($0), \(item.sourceLabel)" }
            ?? item.accessibilityDescription(for: day, relativeTo: now, calendar: calendar))
        .accessibilityValue(nonMatchingItemIDs.contains(item.id) ? "No longer matches filter" : "")
        .accessibilityHint("Opens page")
        .accessibilityIdentifier("calendar-event-\(item.id)")
    }

    @ViewBuilder
    private func agendaTime(
        _ item: WorkspaceCalendarItem,
        day: Date,
        now: Date,
        calendar: Calendar,
        fullRange: String?
    ) -> some View {
        if let fullRange {
            Text(fullRange)
                .fixedSize(horizontal: false, vertical: true)
        } else if !item.isAllDay && !item.isMultiDay(calendar: calendar)
            && calendar.isDate(item.startDate, inSameDayAs: day) {
            VStack(alignment: typeSize.isAccessibilitySize ? .leading : .trailing, spacing: 2) {
                Text(item.startDate.formatted(date: .omitted, time: .shortened))
                    .foregroundStyle(.primary)
                if item.endDate > item.startDate {
                    Text(item.endDate.formatted(date: .omitted, time: .shortened))
                }
            }
            .fixedSize(horizontal: true, vertical: true)
        } else {
            Text(item.timeSubtitle(for: day, relativeTo: now, calendar: calendar))
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func emptyPeriodHint(periodName: String, nearestDate: Date, calendar: Calendar) -> some View {
        HStack(spacing: 12) {
            Text("No items \(periodName).")
                .font(.footnote)
                .foregroundStyle(HighContrastTint.secondaryText)
            Spacer(minLength: 8)
            Button("Jump to \(nearestDate.formatted(.dateTime.month(.abbreviated).day()))") {
                jumpToDate(nearestDate, calendar: calendar)
            }
            .font(.footnote.weight(.semibold))
            .foregroundStyle(Color.spitiAccent)
            .frame(minHeight: 36)
            .accessibilityIdentifier("calendar-jump-nearest-button")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
        .background(Color(.secondarySystemGroupedBackground))
    }

    @ViewBuilder
    private func itemKindSymbol(for item: WorkspaceCalendarItem, isOverdue: Bool) -> some View {
        switch item.kind {
        case .date:
            Image(systemName: "calendar")
        case .due:
            Image(systemName: isOverdue ? "exclamationmark.circle.fill" : "flag.fill")
        case .dateRange:
            Image(systemName: item.isAllDay ? "calendar" : "clock")
        }
    }

    private func dotColor(for item: WorkspaceCalendarItem, isOverdue: Bool) -> Color {
        switch item.kind {
        case .due:
            return isOverdue ? HighContrastTint.overdueText : HighContrastTint.linkText
        case .date, .dateRange:
            return Color.spitiAccent
        }
    }

    private func subtitleColor(for item: WorkspaceCalendarItem, isOverdue: Bool, isToday: Bool) -> Color {
        switch item.kind {
        case .due:
            if isOverdue { return HighContrastTint.overdueText }
            if isToday { return HighContrastTint.todayText }
            return HighContrastTint.linkText
        case .date, .dateRange:
            return HighContrastTint.secondaryText
        }
    }

    private func pillBackgroundColor(for item: WorkspaceCalendarItem, isOverdue: Bool) -> Color {
        switch item.kind {
        case .due:
            return isOverdue
                ? HighContrastTint.overdueText.opacity(0.15)
                : HighContrastTint.linkText.opacity(0.14)
        case .date, .dateRange:
            return Color.spitiAccent.opacity(0.15)
        }
    }

    private func pillForegroundColor(for item: WorkspaceCalendarItem, isOverdue: Bool) -> Color {
        switch item.kind {
        case .due:
            return isOverdue ? HighContrastTint.overdueText : Color(.label)
        case .date, .dateRange:
            return Color(.label)
        }
    }

    private func hourLabel(_ hour: Int, calendar: Calendar) -> String {
        var comps = DateComponents(year: 2026, month: 1, day: 1, hour: hour, minute: 0)
        comps.calendar = calendar
        let date = calendar.date(from: comps) ?? Date()
        return date.formatted(.dateTime.hour())
    }

    // MARK: - Drag-to-Create Events

    private func isDayHighlighted(
        _ day: Date,
        in selection: CalendarEventDragSelection?,
        calendar: Calendar
    ) -> Bool {
        guard case let .days(anchorDay, currentDay) = selection else { return false }
        let normalized = CalendarEventDragMath.normalizedDayRange(
            anchorDay: anchorDay,
            currentDay: currentDay,
            calendar: calendar
        )
        let key = calendar.startOfDay(for: day)
        return normalized.startDay <= key && key <= normalized.endDay
    }

    private func regularTimedDragGesture(
        day: Date,
        hourHeight: CGFloat,
        calendar: Calendar
    ) -> some Gesture {
        #if targetEnvironment(macCatalyst)
        DragGesture(minimumDistance: 8, coordinateSpace: .local)
            .updating($activeTimedDrag) { value, state, _ in
                guard !store.folderUnavailable else { return }
                let anchorMin = CalendarEventDragMath.snappedMinute(forY: value.startLocation.y, hourHeight: hourHeight)
                let currentMin = CalendarEventDragMath.snappedMinute(forY: value.location.y, hourHeight: hourHeight)
                state = .timed(day: day, anchorMinute: anchorMin, currentMinute: currentMin)
            }
            .onEnded { value in
                finishTimedDrag(day: day, startY: value.startLocation.y, endY: value.location.y, hourHeight: hourHeight, calendar: calendar)
            }
        #else
        LongPressGesture(minimumDuration: 0.2)
            .sequenced(before: DragGesture(minimumDistance: 0, coordinateSpace: .local))
            .updating($activeTimedDrag) { value, state, _ in
                guard !store.folderUnavailable else { return }
                guard case .second(true, let drag?) = value else { return }
                let anchorMin = CalendarEventDragMath.snappedMinute(forY: drag.startLocation.y, hourHeight: hourHeight)
                let currentMin = CalendarEventDragMath.snappedMinute(forY: drag.location.y, hourHeight: hourHeight)
                state = .timed(day: day, anchorMinute: anchorMin, currentMinute: currentMin)
            }
            .onEnded { value in
                guard case .second(true, let drag?) = value else { return }
                finishTimedDrag(day: day, startY: drag.startLocation.y, endY: drag.location.y, hourHeight: hourHeight, calendar: calendar)
            }
        #endif
    }

    private func finishTimedDrag(
        day: Date,
        startY: CGFloat,
        endY: CGFloat,
        hourHeight: CGFloat,
        calendar: Calendar
    ) {
        guard !store.folderUnavailable else { return }
        let anchorMin = CalendarEventDragMath.snappedMinute(forY: startY, hourHeight: hourHeight)
        let currentMin = CalendarEventDragMath.snappedMinute(forY: endY, hourHeight: hourHeight)
        let normalized = CalendarEventDragMath.normalizedTimedRange(
            day: day,
            anchorMinute: anchorMin,
            currentMinute: currentMin,
            calendar: calendar
        )
        let draft = CalendarEventDraft(
            kind: .event,
            startDate: normalized.start,
            endDate: normalized.end,
            isAllDay: false,
            destinationDirectory: "",
            startsExpandedDateControls: false
        )
        var anchor: CGRect?
        if let colRect = regularTimedColumnRootFrames[day] {
            let yOffset = (CGFloat(normalized.startMinute) / 60.0) * hourHeight
            let blockHeight = max(24, (CGFloat(normalized.endMinute - normalized.startMinute) / 60.0) * hourHeight)
            let clampedY = max(0, min(rootContainerSize.height - 24, colRect.minY + yOffset))
            anchor = CGRect(x: colRect.minX, y: clampedY, width: colRect.width, height: min(blockHeight, max(24, rootContainerSize.height - clampedY)))
        }
        presentDraft(draft, anchorRect: anchor)
    }

    private func regularAllDayDragGesture(days: [Date], calendar: Calendar) -> some Gesture {
        let visibleDays = Set(days)
        let cellFrames = regularAllDayCellFrames.filter { visibleDays.contains($0.key) }
        #if targetEnvironment(macCatalyst)
        return DragGesture(minimumDistance: 8, coordinateSpace: .named("regular-allday-strip"))
            .updating($activeAllDayDrag) { value, state, _ in
                guard !store.folderUnavailable else { return }
                guard let startDay = CalendarEventDragMath.dayContaining(point: value.startLocation, in: cellFrames),
                      let currentDay = CalendarEventDragMath.dayContaining(point: value.location, in: cellFrames) else {
                    return
                }
                state = .days(anchorDay: startDay, currentDay: currentDay)
            }
            .onEnded { value in
                finishDayRangeDrag(
                    startPoint: value.startLocation,
                    endPoint: value.location,
                    cellFrames: cellFrames,
                    rootFrames: regularAllDayCellRootFrames,
                    calendar: calendar
                )
            }
        #else
        return LongPressGesture(minimumDuration: 0.2)
            .sequenced(before: DragGesture(minimumDistance: 0, coordinateSpace: .named("regular-allday-strip")))
            .updating($activeAllDayDrag) { value, state, _ in
                guard !store.folderUnavailable else { return }
                guard case .second(true, let drag?) = value,
                      let startDay = CalendarEventDragMath.dayContaining(point: drag.startLocation, in: cellFrames),
                      let currentDay = CalendarEventDragMath.dayContaining(point: drag.location, in: cellFrames) else {
                    return
                }
                state = .days(anchorDay: startDay, currentDay: currentDay)
            }
            .onEnded { value in
                guard case .second(true, let drag?) = value else { return }
                finishDayRangeDrag(
                    startPoint: drag.startLocation,
                    endPoint: drag.location,
                    cellFrames: cellFrames,
                    rootFrames: regularAllDayCellRootFrames,
                    calendar: calendar
                )
            }
        #endif
    }

    private func regularMonthDragGesture(days: [Date], calendar: Calendar) -> some Gesture {
        let visibleDays = Set(days)
        let cellFrames = regularMonthCellFrames.filter { visibleDays.contains($0.key) }
        #if targetEnvironment(macCatalyst)
        return DragGesture(minimumDistance: 8, coordinateSpace: .named("regular-month-grid"))
            .updating($activeMonthDrag) { value, state, _ in
                guard !store.folderUnavailable else { return }
                guard let startDay = CalendarEventDragMath.dayContaining(point: value.startLocation, in: cellFrames),
                      let currentDay = CalendarEventDragMath.dayContaining(point: value.location, in: cellFrames) else {
                    return
                }
                state = .days(anchorDay: startDay, currentDay: currentDay)
            }
            .onEnded { value in
                finishDayRangeDrag(
                    startPoint: value.startLocation,
                    endPoint: value.location,
                    cellFrames: cellFrames,
                    rootFrames: regularMonthCellRootFrames,
                    calendar: calendar
                )
            }
        #else
        return LongPressGesture(minimumDuration: 0.2)
            .sequenced(before: DragGesture(minimumDistance: 0, coordinateSpace: .named("regular-month-grid")))
            .updating($activeMonthDrag) { value, state, _ in
                guard !store.folderUnavailable else { return }
                guard case .second(true, let drag?) = value,
                      let startDay = CalendarEventDragMath.dayContaining(point: drag.startLocation, in: cellFrames),
                      let currentDay = CalendarEventDragMath.dayContaining(point: drag.location, in: cellFrames) else {
                    return
                }
                state = .days(anchorDay: startDay, currentDay: currentDay)
            }
            .onEnded { value in
                guard case .second(true, let drag?) = value else { return }
                finishDayRangeDrag(
                    startPoint: drag.startLocation,
                    endPoint: drag.location,
                    cellFrames: cellFrames,
                    rootFrames: regularMonthCellRootFrames,
                    calendar: calendar
                )
            }
        #endif
    }

    private func compactMonthDragGesture(days: [Date], calendar: Calendar) -> some Gesture {
        let visibleDays = Set(days)
        let cellFrames = compactMonthCellFrames.filter { visibleDays.contains($0.key) }
        return LongPressGesture(minimumDuration: 0.22)
            .sequenced(before: DragGesture(minimumDistance: 0, coordinateSpace: .named("compact-month-grid")))
            .updating($activeCompactMonthDrag) { value, state, _ in
                guard !store.folderUnavailable else { return }
                guard case .second(true, let drag?) = value,
                      let startDay = CalendarEventDragMath.dayContaining(point: drag.startLocation, in: cellFrames),
                      let currentDay = CalendarEventDragMath.dayContaining(point: drag.location, in: cellFrames) else {
                    return
                }
                state = .days(anchorDay: startDay, currentDay: currentDay)
            }
            .onEnded { value in
                guard case .second(true, let drag?) = value else { return }
                finishDayRangeDrag(
                    startPoint: drag.startLocation,
                    endPoint: drag.location,
                    cellFrames: cellFrames,
                    rootFrames: [:],
                    calendar: calendar
                )
            }
    }

    private func finishDayRangeDrag(
        startPoint: CGPoint,
        endPoint: CGPoint,
        cellFrames: [Date: CGRect],
        rootFrames: [Date: CGRect],
        calendar: Calendar
    ) {
        guard !store.folderUnavailable else { return }
        guard let anchorDay = CalendarEventDragMath.dayContaining(point: startPoint, in: cellFrames),
              let currentDay = CalendarEventDragMath.dayContaining(point: endPoint, in: cellFrames) else {
            return
        }
        let normalized = CalendarEventDragMath.normalizedDayRange(
            anchorDay: anchorDay,
            currentDay: currentDay,
            calendar: calendar
        )
        let draft = CalendarEventDraft(
            kind: .event,
            startDate: normalized.startDay,
            endDate: normalized.endDay,
            isAllDay: true,
            destinationDirectory: "",
            startsExpandedDateControls: false
        )
        let anchor = rootFrames[normalized.endDay] ?? rootFrames[normalized.startDay]
        presentDraft(draft, anchorRect: anchor)
    }

    private func presentDefaultEventDraft(calendar: Calendar) {
        guard !store.folderUnavailable else { return }
        let draft = CalendarEventDraft.defaultNewEvent(
            on: selectedDate,
            mode: layout,
            destinationDirectory: "",
            calendar: calendar
        )
        presentDraft(draft, anchorRect: nil)
    }

    private func presentDraft(_ draft: CalendarEventDraft, anchorRect: CGRect?) {
        if usesRegularGrid {
            popoverAnchorRect = anchorRect
            popoverDraft = draft
        } else {
            sheetDraft = draft
        }
    }

    private func saveEventDraft(_ draft: CalendarEventDraft, calendar: Calendar) -> String? {
        guard !store.folderUnavailable else {
            return "Workspace folder is unavailable."
        }
        let trimmedTitle = draft.trimmedTitle
        guard !trimmedTitle.isEmpty else {
            return "Enter an event title."
        }

        let existingDirs = CalendarDestinationPickerModel
            .buildTreeOptions(from: store.sidebarTree)
            .map(\.directory)
            .filter { !$0.isEmpty }
        let rawDir = draft.destinationDirectory.trimmingCharacters(in: .whitespacesAndNewlines)
        let destinationDir: String
        if rawDir.isEmpty {
            destinationDir = ""
        } else if let normalized = CalendarDestinationPickerModel.normalizeDestinationDirectory(rawDir, existingDirectories: existingDirs) {
            destinationDir = normalized
        } else {
            return "Destination folder path is not valid."
        }

        let markdown: String
        do {
            markdown = try draft.buildMarkdown(calendar: calendar)
        } catch {
            return "Couldn’t save the event. Try again."
        }

        let titleForSlug = WorkspacePath.normalize("\(WorkspacePath.slugify(trimmedTitle)).md") != nil
            ? trimmedTitle
            : draft.safeFileSlug()
        let createdPath = store.createNote(
            inDirectory: destinationDir,
            title: titleForSlug,
            body: markdown
        )
        guard store.exists(createdPath), !store.didFailSave(createdPath) else {
            return "Couldn’t save the event. Try again."
        }

        jumpToDate(draft.startDate, calendar: calendar)
        popoverDraft = nil
        sheetDraft = nil
        return nil
    }
}
