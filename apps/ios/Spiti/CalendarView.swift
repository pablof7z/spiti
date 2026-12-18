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

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isActiveWorkspacePane) private var isActiveWorkspacePane
    @ObservedObject private var keymap = KeymapStore.shared
    @ObservedObject private var commandRouter = WorkspaceCommandRouter.shared

    @State private var selectedDate = Calendar.current.startOfDay(for: Date())
    @State private var todayRequest = 0
    @State private var showingDayInspector = false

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
        .toolbar {
            if isActiveWorkspacePane {
                ToolbarItem(placement: .bottomBar) {
                    Button("Today") {
                        jumpToDate(Date(), calendar: calendar)
                        todayRequest += 1
                    }
                    .hotkeyShortcut(
                        keymap.activeShortcut(
                            forCommandID: CommandID.calendarToday,
                            isLauncherOpen: commandRouter.menuCapabilities.isLauncherOpen
                        )
                    )
                    .accessibilityIdentifier("calendar-today-button")
                }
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
                HStack(spacing: 0) {
                    VStack(spacing: 0) {
                        periodHeader(nearest: nearest, calendar: calendar)
                        CalendarRegularMonthGridView(
                            days: days,
                            buckets: buckets,
                            selectedDate: selectedDate,
                            showingDayInspector: showingDayInspector,
                            nonMatchingItemIDs: nonMatchingItemIDs,
                            now: now,
                            calendar: calendar,
                            onSelectDayForInspector: { selectDayForInspector($0, calendar: calendar) },
                            onOpenPage: onOpenPage
                        )
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    if showingDayInspector {
                        Divider()
                        dayDetailSidebar(now: now, calendar: calendar)
                            .frame(width: 310)
                            .transition(reduceMotion ? .opacity : .move(edge: .trailing))
                    }
                }
                .background(Color(.systemBackground))
            } else {
                ScrollView {
                    VStack(spacing: 0) {
                        periodHeader(nearest: nearest, calendar: calendar)
                        CalendarCompactMonthView(
                            days: days,
                            buckets: buckets,
                            allItemsEmpty: items.isEmpty,
                            selectedDate: selectedDate,
                            nonMatchingItemIDs: nonMatchingItemIDs,
                            now: now,
                            calendar: calendar,
                            onSelectDate: { jumpToDate($0, calendar: calendar) },
                            onStepDay: { stepInspectorDay(by: $0, calendar: calendar) },
                            onOpenPage: onOpenPage
                        )
                    }
                }
                .scrollBounceBehavior(.always)
            }
        case .agenda:
            CalendarAgendaView(
                items: items,
                nonMatchingItemIDs: nonMatchingItemIDs,
                selectedDate: selectedDate,
                todayRequest: todayRequest,
                now: now,
                calendar: calendar,
                onOpenPage: onOpenPage
            ) {
                calendarStatus
            }
        }
    }

    // MARK: - Regular-Width Selected Day Sidebar

    private func dayDetailSidebar(now: Date, calendar: Calendar) -> some View {
        let dayKey = calendar.startOfDay(for: selectedDate)
        let dayItems = WorkspaceCalendarSnapshot.dayBuckets(for: [dayKey], from: items, calendar: calendar)[dayKey] ?? []

        return VStack(spacing: 0) {
            HStack(alignment: .center, spacing: 8) {
                CalendarAgendaHeading(day: dayKey, now: now, calendar: calendar)
                    .accessibilityIdentifier("calendar-inspector-title")
                Spacer(minLength: 4)
                HStack(spacing: 2) {
                    Button { stepInspectorDay(by: -1, calendar: calendar) } label: {
                        Image(systemName: "chevron.left")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Color(.label))
                            .frame(width: 28, height: 28)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Previous day")
                    .accessibilityIdentifier("calendar-inspector-prev-day")

                    Button { stepInspectorDay(by: 1, calendar: calendar) } label: {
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
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background(Color(.secondarySystemGroupedBackground))

            Divider()

            if dayItems.isEmpty {
                ContentUnavailableView(
                    "No Events",
                    systemImage: "calendar",
                    description: Text("Nothing scheduled for \(dayKey.formatted(.dateTime.month(.abbreviated).day())).")
                )
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(dayItems) { item in
                            CalendarAgendaRow(
                                item: item,
                                day: dayKey,
                                now: now,
                                calendar: calendar,
                                nonMatchingItemIDs: nonMatchingItemIDs,
                                onOpenPage: onOpenPage
                            )
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                }
            }
        }
        .background(Color(.systemGroupedBackground))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("calendar-day-inspector")
    }

    // MARK: - Status Banner & Header Controls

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
        VStack(spacing: 0) {
            calendarStatus
            HStack(spacing: 0) {
                Text(CalendarDateGrid.periodTitle(for: layout, focusedDate: selectedDate, calendar: calendar))
                    .font(.title3.bold())
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("calendar-period-title")
                Spacer(minLength: 4)
                periodStepButton(-1, label: "Previous month", id: "calendar-prev-period", calendar: calendar)
                periodStepButton(1, label: "Next month", id: "calendar-next-period", calendar: calendar)
            }
            .padding(.leading, 16)
            .padding(.trailing, 8)

            if let nearest {
                emptyPeriodHint(periodName: "this month", nearestDate: nearest, calendar: calendar)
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
                .foregroundStyle(.primary)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityIdentifier(id)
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

    // MARK: - Navigation

    private func selectDayForInspector(_ day: Date, calendar: Calendar) {
        jumpToDate(day, calendar: calendar)
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
            showingDayInspector = true
        }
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
}

enum CalendarItemStyling {
    @ViewBuilder
    static func itemKindSymbol(for item: WorkspaceCalendarItem, isOverdue: Bool) -> some View {
        switch item.kind {
        case .date:
            Image(systemName: "calendar")
        case .due:
            Image(systemName: isOverdue ? "exclamationmark.circle.fill" : "flag.fill")
        case .dateRange:
            Image(systemName: item.isAllDay ? "calendar" : "clock")
        }
    }

    static func dotColor(for item: WorkspaceCalendarItem, isOverdue: Bool) -> Color {
        switch item.kind {
        case .due:
            return isOverdue ? HighContrastTint.overdueText : HighContrastTint.linkText
        case .date, .dateRange:
            return Color.spitiAccent
        }
    }

    static func subtitleColor(for item: WorkspaceCalendarItem, isOverdue: Bool, isToday: Bool) -> Color {
        switch item.kind {
        case .due:
            if isOverdue { return HighContrastTint.overdueText }
            if isToday { return HighContrastTint.todayText }
            return HighContrastTint.linkText
        case .date, .dateRange:
            return HighContrastTint.secondaryText
        }
    }

    static func pillBackgroundColor(for item: WorkspaceCalendarItem, isOverdue: Bool) -> Color {
        switch item.kind {
        case .due:
            return isOverdue
                ? HighContrastTint.overdueText.opacity(0.15)
                : HighContrastTint.linkText.opacity(0.14)
        case .date, .dateRange:
            return Color.spitiAccent.opacity(0.15)
        }
    }

    static func pillForegroundColor(for item: WorkspaceCalendarItem, isOverdue: Bool) -> Color {
        switch item.kind {
        case .due:
            return isOverdue ? HighContrastTint.overdueText : Color(.label)
        case .date, .dateRange:
            return Color(.label)
        }
    }
}
