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
    var defaultDestinationDirectory: String = ""

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isActiveWorkspacePane) private var isActiveWorkspacePane
    @ObservedObject private var hotkeys = HotkeysStore.shared

    @State private var selectedDate = Calendar.current.startOfDay(for: Date())
    @State private var todayRequest = 0
    @State private var showingDayInspector = false
    @State private var popoverDraft: CalendarEventDraft?
    @State private var sheetDraft: CalendarEventDraft?
    @State private var popoverAnchorRect: CGRect?
    @State private var rootContainerSize: CGSize = .zero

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
                        onSave: { handleSaveDraft($0, calendar: calendar) }
                    )
                }
        }
        .sheet(item: $sheetDraft) { draft in
            CalendarEventCreationView(
                draft: draft,
                treeOptions: CalendarDestinationPickerModel.buildTreeOptions(from: store.sidebarTree),
                isCompactSheet: true,
                onCancel: { sheetDraft = nil },
                onSave: { handleSaveDraft($0, calendar: calendar) }
            )
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
        .onChange(of: newEventTrigger) { _, _ in
            presentDefaultEventDraft(calendar: calendar)
        }
        .toolbar {
            if isActiveWorkspacePane {
                ToolbarItem(placement: .bottomBar) {
                    Button("Today") {
                        jumpToDate(Date(), calendar: calendar)
                        todayRequest += 1
                    }
                    .hotkeyShortcut(hotkeys.activeShortcut(for: .calendarToday))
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
                calendarWithInspector(now: now, calendar: calendar) {
                    VStack(spacing: 0) {
                        periodHeader(nearest: nearest, calendar: calendar)
                        CalendarRegularMonthGridView(
                            days: days,
                            buckets: buckets,
                            selectedDate: selectedDate,
                            showingDayInspector: showingDayInspector,
                            nonMatchingItemIDs: nonMatchingItemIDs,
                            isDragEnabled: !store.folderUnavailable,
                            now: now,
                            calendar: calendar,
                            onSelectDayForInspector: { selectDayForInspector($0, calendar: calendar) },
                            onOpenPage: onOpenPage,
                            onCreateDayRangeEvent: { startDay, endDay, anchor in
                                presentDayRangeDraft(startDay: startDay, endDay: endDay, anchorRect: anchor)
                            }
                        )
                    }
                }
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
                            isDragEnabled: !store.folderUnavailable,
                            now: now,
                            calendar: calendar,
                            onSelectDate: { jumpToDate($0, calendar: calendar) },
                            onStepDay: { stepInspectorDay(by: $0, calendar: calendar) },
                            onOpenPage: onOpenPage,
                            onCreateDayRangeEvent: { startDay, endDay, anchor in
                                presentDayRangeDraft(startDay: startDay, endDay: endDay, anchorRect: anchor)
                            }
                        )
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
                CalendarWeekView(
                    weekDays: week,
                    columns: columns,
                    buckets: buckets,
                    selectedDate: selectedDate,
                    todayRequest: todayRequest,
                    usesRegularGrid: usesRegularGrid,
                    nonMatchingItemIDs: nonMatchingItemIDs,
                    isDragEnabled: !store.folderUnavailable,
                    rootContainerSize: rootContainerSize,
                    now: now,
                    calendar: calendar,
                    onSelectDate: { jumpToDate($0, calendar: calendar) },
                    onSelectDayForInspector: { selectDayForInspector($0, calendar: calendar) },
                    onStepDay: { stepInspectorDay(by: $0, calendar: calendar) },
                    onOpenPage: onOpenPage,
                    onCreateTimedEvent: { start, end, anchor in
                        presentTimedDraft(start: start, end: end, anchorRect: anchor)
                    },
                    onCreateDayRangeEvent: { startDay, endDay, anchor in
                        presentDayRangeDraft(startDay: startDay, endDay: endDay, anchorRect: anchor)
                    }
                ) {
                    periodHeader(nearest: nearest, calendar: calendar)
                }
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
                CalendarDayInspectorView(
                    day: selectedDate,
                    allFilteredItems: items,
                    nonMatchingItemIDs: nonMatchingItemIDs,
                    layout: layout,
                    now: now,
                    calendar: calendar,
                    onStepDay: { stepInspectorDay(by: $0, calendar: calendar) },
                    onClose: {
                        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                            showingDayInspector = false
                        }
                    },
                    onOpenWeek: {
                        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.16)) {
                            layout = .week
                        }
                    },
                    onOpenPage: onOpenPage
                )
                .frame(width: 310)
                .transition(reduceMotion ? .opacity : .move(edge: .trailing))
            }
        }
        .background(Color(.systemBackground))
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

    // MARK: - Navigation & Event Creation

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

    private func presentTimedDraft(start: Date, end: Date, anchorRect: CGRect?) {
        guard !store.folderUnavailable else { return }
        let draft = CalendarEventDraft(
            kind: .event,
            startDate: start,
            endDate: end,
            isAllDay: false,
            destinationDirectory: defaultDestinationDirectory,
            startsExpandedDateControls: false
        )
        presentDraft(draft, anchorRect: anchorRect)
    }

    private func presentDayRangeDraft(startDay: Date, endDay: Date, anchorRect: CGRect?) {
        guard !store.folderUnavailable else { return }
        let draft = CalendarEventDraft(
            kind: .event,
            startDate: startDay,
            endDate: endDay,
            isAllDay: true,
            destinationDirectory: defaultDestinationDirectory,
            startsExpandedDateControls: false
        )
        presentDraft(draft, anchorRect: anchorRect)
    }

    private func presentDefaultEventDraft(calendar: Calendar) {
        guard !store.folderUnavailable else { return }
        let draft = CalendarEventDraft.defaultNewEvent(
            on: selectedDate,
            mode: layout,
            destinationDirectory: defaultDestinationDirectory,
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

    private func handleSaveDraft(_ draft: CalendarEventDraft, calendar: Calendar) -> String? {
        switch draft.save(to: store, calendar: calendar) {
        case .saved:
            jumpToDate(draft.startDate, calendar: calendar)
            popoverDraft = nil
            sheetDraft = nil
            return nil
        case .failure(let message):
            return message
        }
    }
}
