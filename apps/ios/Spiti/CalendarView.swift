import SwiftUI
import UIKit

struct CalendarView: View {
    @ObservedObject var store: WorkspaceStore
    @ObservedObject var sync: WorkspaceSyncCoordinator
    let launch: CalendarViewLaunch
    let onOpenPage: (String) -> Void
    let onJumpToHome: () -> Void

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var filter: WorkspaceFilterState
    @State private var viewMode: CalendarViewMode
    @State private var focusedDate: Date
    @State private var selectedDate: Date
    @State private var showingFilterSheet = false
    @State private var didResolveLaunchPerson = false
    @State private var overflowDay: OverflowDaySelection?

    private struct OverflowDaySelection: Identifiable {
        let day: Date
        let items: [WorkspaceCalendarItem]
        var id: Date { day }
    }

    init(
        store: WorkspaceStore,
        sync: WorkspaceSyncCoordinator,
        launch: CalendarViewLaunch = .unfiltered,
        onOpenPage: @escaping (String) -> Void,
        onJumpToHome: @escaping () -> Void
    ) {
        self.store = store
        self.sync = sync
        self.launch = launch
        self.onOpenPage = onOpenPage
        self.onJumpToHome = onJumpToHome
        let today = Calendar.current.startOfDay(for: Date())
        _filter = State(initialValue: launch.initialFilter)
        _viewMode = State(initialValue: launch.initialViewMode ?? Self.loadInitialViewMode())
        _focusedDate = State(initialValue: today)
        _selectedDate = State(initialValue: today)
    }

    private static var viewPreferences: UserDefaults {
        #if DEBUG && (targetEnvironment(simulator) || targetEnvironment(macCatalyst))
        if let id = ProcessInfo.processInfo.environment["SPITI_UI_REVIEW_ID"],
           let defaults = UserDefaults(suiteName: "SpitiUIReview.\(id)") {
            return defaults
        }
        #endif
        return .standard
    }

    private static func loadInitialViewMode() -> CalendarViewMode {
        guard let raw = viewPreferences.string(forKey: CalendarViewMode.storageKey),
              let mode = CalendarViewMode(rawValue: raw) else {
            return .month
        }
        return mode
    }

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
        let _ = store.revisionTick
        let calendar = Calendar.current
        let now = Date()
        let snapshot = store.index.calendar
        let filteredItems = snapshot.filtered(by: filter, now: now, calendar: calendar)
        let currentMember = store.roster?.currentMember
        let personChoices = WorkspaceFilterHelpers.availablePersonChoices(
            roster: store.roster,
            facets: snapshot.facets
        )
        let showsPersonFilter = store.roster != nil || !snapshot.facets.mentionedMemberIDs.isEmpty

        Group {
            if snapshot.totalItemCount == 0 {
                ContentUnavailableView {
                    Label("No Scheduled Items", systemImage: "calendar")
                } description: {
                    Text("Notes with a date, due, or date-range property will appear here.")
                } actions: {
                    Button("Open Home", action: onJumpToHome)
                        .buttonStyle(.borderedProminent)
                        .accessibilityIdentifier("calendar-empty-open-home")
                }
            } else if usesRegularGrid {
                VStack(spacing: 0) {
                    if store.folderUnavailable || sync.status == .approvalRequired {
                        statusBanner
                    }

                    if filter.hasFacetFilters {
                        WorkspaceActiveFilterChips(
                            filter: $filter,
                            facets: snapshot.facets,
                            personChoices: personChoices,
                            accessibilityIDPrefix: "calendar"
                        )
                        .padding(.horizontal, 16)
                        .padding(.vertical, 6)
                        .background(Color(.systemGroupedBackground))
                    }

                    calendarHeader(
                        calendar: calendar,
                        summaryText: nil
                    )
                    Divider()

                    if filteredItems.isEmpty && filter.hasAnyFilter {
                        noMatchingItemsView
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        switch viewMode {
                        case .month:
                            let days = CalendarDateGrid.monthGridDays(containing: focusedDate, calendar: calendar)
                            let buckets = WorkspaceCalendarSnapshot.dayBuckets(for: days, from: filteredItems, calendar: calendar)
                            let visibleCount = visiblePeriodItemCount(days: days, items: filteredItems, calendar: calendar)
                            regularMonthGrid(
                                days: days,
                                buckets: buckets,
                                visibleCount: visibleCount,
                                allFilteredItems: filteredItems,
                                now: now,
                                calendar: calendar
                            )
                        case .week:
                            let days = CalendarDateGrid.weekDays(containing: focusedDate, calendar: calendar)
                            let buckets = WorkspaceCalendarSnapshot.dayBuckets(for: days, from: filteredItems, calendar: calendar)
                            let visibleCount = visiblePeriodItemCount(days: days, items: filteredItems, calendar: calendar)
                            regularWeekGrid(
                                days: days,
                                buckets: buckets,
                                visibleCount: visibleCount,
                                allFilteredItems: filteredItems,
                                now: now,
                                calendar: calendar
                            )
                        }
                    }
                }
                .background(Color(.systemBackground))
                .animation(nil, value: typeSize)
            } else {
                compactCalendarList(
                    snapshot: snapshot,
                    filteredItems: filteredItems,
                    personChoices: personChoices,
                    now: now,
                    calendar: calendar
                )
            }
        }
        .navigationTitle(launch.resolvedTitle)
        .navigationBarTitleDisplayMode(usesRegularGrid ? .inline : .large)
        .onAppear {
            if !didResolveLaunchPerson {
                didResolveLaunchPerson = true
                WorkspaceFilterHelpers.resolveLaunchPersonFilter(
                    pendingPersonQuery: launch.pendingPersonQuery,
                    roster: store.roster,
                    facets: snapshot.facets,
                    filter: &filter
                )
            }
        }
        .searchable(
            text: $filter.searchQuery,
            placement: .navigationBarDrawer(displayMode: .always),
            prompt: "Search calendar"
        )
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    jumpToDate(Date(), calendar: calendar)
                } label: {
                    Label("Today", systemImage: "calendar.circle")
                }
                .accessibilityLabel("Today")
                .accessibilityIdentifier("calendar-today-button")

                WorkspaceFilterButton(
                    filter: filter,
                    accessibilityID: "calendar-filter-button"
                ) {
                    showingFilterSheet = true
                }
            }
        }
        .sheet(isPresented: $showingFilterSheet) {
            WorkspaceFilterSheet(
                title: "Filter Calendar",
                filter: $filter,
                facets: snapshot.facets,
                currentMember: currentMember,
                personChoices: personChoices,
                showsPersonFilter: showsPersonFilter,
                accessibilityIDPrefix: "calendar"
            )
        }
        .sheet(item: $overflowDay) { overflow in
            NavigationStack {
                List {
                    ForEach(overflow.items) { item in
                        agendaRow(item: item, day: overflow.day, now: now, calendar: calendar) {
                            overflowDay = nil
                            onOpenPage(item.pagePath)
                        }
                    }
                }
                .listStyle(.insetGrouped)
                .navigationTitle(overflow.day.formatted(.dateTime.weekday(.wide).month(.abbreviated).day()))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { overflowDay = nil }
                    }
                }
            }
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
        .onChange(of: viewMode) { _, next in
            Self.viewPreferences.set(next.rawValue, forKey: CalendarViewMode.storageKey)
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

    private func calendarHeader(
        calendar: Calendar,
        summaryText: String? = nil,
        horizontalPadding: CGFloat = 16,
        verticalPadding: CGFloat = 4
    ) -> some View {
        let title = CalendarDateGrid.periodTitle(for: viewMode, focusedDate: focusedDate, calendar: calendar)
        let prevLabel = viewMode == .week ? "Previous week" : "Previous month"
        let nextLabel = viewMode == .week ? "Next week" : "Next month"

        let stackVertically = typeSize >= .accessibility4
        let modeLayout = stackVertically
            ? AnyLayout(VStackLayout(spacing: 4))
            : AnyLayout(HStackLayout(spacing: 2))
        let modeToggle = modeLayout {
            ForEach(CalendarViewMode.allCases) { mode in
                calendarModeButton(mode)
            }
        }
        .padding(2)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color(.secondarySystemFill))
        )
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("calendar-view-mode-picker")

        let prevButton = Button {
            stepPeriod(by: -1, calendar: calendar)
        } label: {
            Image(systemName: "chevron.left")
                .font(.body.weight(.semibold))
                .foregroundStyle(Color.spitiAccent)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(prevLabel)
        .accessibilityIdentifier("calendar-prev-period")

        let nextButton = Button {
            stepPeriod(by: 1, calendar: calendar)
        } label: {
            Image(systemName: "chevron.right")
                .font(.body.weight(.semibold))
                .foregroundStyle(Color.spitiAccent)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(nextLabel)
        .accessibilityIdentifier("calendar-next-period")

        return VStack(spacing: 4) {
            modeToggle

            if stackVertically {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.headline)
                        .foregroundStyle(Color(.label))
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityIdentifier("calendar-period-title")

                    HStack {
                        prevButton
                        Spacer(minLength: 8)
                        nextButton
                    }
                }
            } else {
                HStack(spacing: 8) {
                    prevButton
                    Spacer(minLength: 4)
                    Text(title)
                        .font(.headline)
                        .foregroundStyle(Color(.label))
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("calendar-period-title")
                    Spacer(minLength: 4)
                    nextButton
                }
            }

            if let summaryText {
                Text(summaryText)
                    .font(.footnote)
                    .foregroundStyle(HighContrastTint.secondaryText)
                    .multilineTextAlignment(stackVertically ? .leading : .center)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: stackVertically ? .leading : .center)
                    .accessibilityIdentifier("calendar-summary-footer")
            }
        }
        .padding(.horizontal, horizontalPadding)
        .padding(.vertical, verticalPadding)
    }

    private func calendarModeButton(_ mode: CalendarViewMode) -> some View {
        let isSelected = (viewMode == mode)
        return Button {
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.16)) {
                viewMode = mode
            }
        } label: {
            Text(mode.label)
                .font(.subheadline.weight(isSelected ? .semibold : .regular))
                .foregroundStyle(Color(.label))
                .fixedSize(horizontal: false, vertical: true)
                .padding(.vertical, typeSize.isAccessibilitySize ? 4 : 6)
                .padding(.horizontal, 10)
                .frame(maxWidth: .infinity, minHeight: typeSize.isAccessibilitySize ? 44 : 32)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(isSelected ? Color(.systemBackground) : Color.clear)
                        .shadow(color: isSelected ? Color.black.opacity(0.08) : .clear, radius: 1.5, y: 1)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(mode.label)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("calendar-mode-\(mode.rawValue)")
    }

    private func stepPeriod(by delta: Int, calendar: Calendar) {
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.16)) {
            let next = CalendarDateGrid.shifted(focusedDate, mode: viewMode, delta: delta, calendar: calendar)
            focusedDate = next
            selectedDate = next
        }
    }

    private func jumpToDate(_ date: Date, calendar: Calendar) {
        let day = calendar.startOfDay(for: date)
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.16)) {
            focusedDate = day
            selectedDate = day
        }
    }

    private var noMatchingItemsView: some View {
        ContentUnavailableView {
            Label("No Matching Items", systemImage: "line.3.horizontal.decrease.circle")
        } description: {
            Text("Try clearing a filter or changing your search.")
        } actions: {
            Button("Reset Filters") {
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.16)) {
                    filter.reset()
                }
            }
            .buttonStyle(.borderedProminent)
            .accessibilityIdentifier("calendar-reset-filters-button")
        }
    }

    private func compactCalendarList(
        snapshot: WorkspaceCalendarSnapshot,
        filteredItems: [WorkspaceCalendarItem],
        personChoices: [(id: UUID, label: String)],
        now: Date,
        calendar: Calendar
    ) -> some View {
        let selectedKey = calendar.startOfDay(for: selectedDate)
        let monthDays = CalendarDateGrid.monthGridDays(containing: focusedDate, calendar: calendar)
        let weekDays = CalendarDateGrid.weekDays(containing: focusedDate, calendar: calendar)
        let activeDays = viewMode == .month ? monthDays : weekDays
        let buckets = WorkspaceCalendarSnapshot.dayBuckets(for: activeDays, from: filteredItems, calendar: calendar)
        let visibleCount = visiblePeriodItemCount(days: activeDays, items: filteredItems, calendar: calendar)

        return ScrollViewReader { proxy in
            List {
                if store.folderUnavailable || sync.status == .approvalRequired {
                    Section {
                        Label(
                            store.folderUnavailable
                                ? "Notes folder unavailable. Reconnect it or choose a folder in Settings."
                                : "Sharing paused. Unlink this \(deviceLabel) in Settings to join again.",
                            systemImage: "exclamationmark.triangle.fill"
                        )
                        .font(.footnote)
                        .foregroundStyle(.primary)
                        .accessibilityIdentifier("calendar-sync-status")
                    }
                }

                if filteredItems.isEmpty && filter.hasAnyFilter {
                    Section {
                        calendarHeader(
                            calendar: calendar,
                            summaryText: nil,
                            horizontalPadding: 0,
                            verticalPadding: 2
                        )
                    } header: {
                        if filter.hasFacetFilters {
                            WorkspaceActiveFilterChips(
                                filter: $filter,
                                facets: snapshot.facets,
                                personChoices: personChoices,
                                accessibilityIDPrefix: "calendar"
                            )
                            .textCase(nil)
                            .padding(.bottom, 6)
                        }
                    }
                    Section {
                        noMatchingItemsView
                            .listRowBackground(Color.clear)
                    }
                } else if viewMode == .month {
                    compactMonthSections(
                        snapshot: snapshot,
                        personChoices: personChoices,
                        days: monthDays,
                        buckets: buckets,
                        visibleCount: visibleCount,
                        allFilteredItems: filteredItems,
                        selectedKey: selectedKey,
                        now: now,
                        calendar: calendar
                    )
                } else {
                    compactWeekSections(
                        snapshot: snapshot,
                        personChoices: personChoices,
                        days: weekDays,
                        buckets: buckets,
                        visibleCount: visibleCount,
                        allFilteredItems: filteredItems,
                        selectedKey: selectedKey,
                        now: now,
                        calendar: calendar,
                        proxy: proxy
                    )
                }
            }
            .listStyle(.insetGrouped)
            .animation(nil, value: typeSize)
        }
    }

    private func daySectionHeaderRow(day: Date, itemCount: Int, isToday: Bool) -> some View {
        let baseTitle = day.formatted(.dateTime.weekday(.wide).month(.abbreviated).day())
        let displayTitle = isToday ? "\(baseTitle) · Today" : baseTitle
        let countLabel = itemCount == 1 ? "1 item" : "\(itemCount) items"
        return HStack(spacing: 8) {
            Text(displayTitle)
                .font(.headline)
                .foregroundStyle(isToday ? HighContrastTint.todayText : HighContrastTint.secondaryText)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            if itemCount > 0 {
                Text("\(itemCount)")
                    .font(.subheadline)
                    .foregroundStyle(HighContrastTint.secondaryText)
                    .fixedSize(horizontal: true, vertical: true)
                    .accessibilityHidden(true)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(displayTitle)
        .accessibilityValue(countLabel)
        .accessibilityAddTraits(.isHeader)
    }

    // MARK: - Month View

    private func regularMonthGrid(
        days: [Date],
        buckets: [Date: [WorkspaceCalendarItem]],
        visibleCount: Int,
        allFilteredItems: [WorkspaceCalendarItem],
        now: Date,
        calendar: Calendar
    ) -> some View {
        let weekdays = CalendarDateGrid.weekdaySymbols(calendar: calendar)
        let rows = stride(from: 0, to: days.count, by: 7).map { idx in
            Array(days[idx..<min(idx + 7, days.count)])
        }

        return VStack(spacing: 0) {
            if visibleCount == 0, let nearest = WorkspaceCalendarSnapshot.nearestItemDate(to: focusedDate, in: allFilteredItems, calendar: calendar) {
                emptyPeriodHint(periodName: "this month", nearestDate: nearest, calendar: calendar)
            }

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
                let rowHeight = max(108, geo.size.height / CGFloat(max(1, rows.count)))
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(Array(rows.enumerated()), id: \.offset) { rowIndex, weekRow in
                            HStack(spacing: 0) {
                                ForEach(Array(weekRow.enumerated()), id: \.offset) { colIndex, day in
                                    regularMonthCell(
                                        day: day,
                                        items: buckets[calendar.startOfDay(for: day)] ?? [],
                                        now: now,
                                        calendar: calendar
                                    )
                                    .frame(maxWidth: .infinity, minHeight: rowHeight, alignment: .topLeading)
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
        items: [WorkspaceCalendarItem],
        now: Date,
        calendar: Calendar
    ) -> some View {
        let isInMonth = calendar.isDate(day, equalTo: focusedDate, toGranularity: .month)
        let isToday = calendar.isDate(day, inSameDayAs: now)
        let isSelected = calendar.isDate(day, inSameDayAs: selectedDate)
        let dayNum = calendar.component(.day, from: day)
        let maxVisible = 3
        let visibleItems = Array(items.prefix(maxVisible))
        let overflowCount = max(0, items.count - maxVisible)

        return VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text("\(dayNum)")
                    .font(.caption.weight(isToday ? .bold : .semibold))
                    .foregroundStyle(
                        isToday
                            ? Color.white
                            : (isInMonth ? Color(.label) : HighContrastTint.secondaryText.opacity(0.6))
                    )
                    .frame(width: 24, height: 24)
                    .background(
                        Circle()
                            .fill(isToday ? Color.spitiAccent : Color.clear)
                    )
                Spacer(minLength: 0)
            }
            .padding(.bottom, 1)

            ForEach(visibleItems) { item in
                monthEventPill(item: item, day: day, now: now, calendar: calendar)
            }

            if overflowCount > 0 {
                Button {
                    overflowDay = OverflowDaySelection(day: day, items: items)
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
            isSelected && !isToday
                ? Color.spitiAccent.opacity(0.06)
                : (isInMonth ? Color(.systemBackground) : Color(.secondarySystemBackground).opacity(0.45))
        )
        .contentShape(Rectangle())
        .onTapGesture {
            selectedDate = calendar.startOfDay(for: day)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("calendar-day-\(NoteDocument.formatISODate(day, calendar: calendar))")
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
                        .fixedSize(horizontal: true, vertical: false)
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
        }
        .buttonStyle(.plain)
        .accessibilityLabel(item.accessibilityDescription(for: day, relativeTo: now, calendar: calendar))
        .accessibilityHint("Opens page")
        .accessibilityIdentifier("calendar-event-\(item.id)")
    }

    @ViewBuilder
    private func compactMonthSections(
        snapshot: WorkspaceCalendarSnapshot,
        personChoices: [(id: UUID, label: String)],
        days: [Date],
        buckets: [Date: [WorkspaceCalendarItem]],
        visibleCount: Int,
        allFilteredItems: [WorkspaceCalendarItem],
        selectedKey: Date,
        now: Date,
        calendar: Calendar
    ) -> some View {
        let weekdays = CalendarDateGrid.veryShortWeekdaySymbols(calendar: calendar)
        let selectedItems = buckets[selectedKey]
            ?? allFilteredItems.filter { $0.spansDay(selectedKey, calendar: calendar) }
        let weekRows = stride(from: 0, to: days.count, by: 7).map { idx in
            Array(days[idx..<min(idx + 7, days.count)])
        }

        Section {
            VStack(spacing: 8) {
                if filter.hasFacetFilters {
                    WorkspaceActiveFilterChips(
                        filter: $filter,
                        facets: snapshot.facets,
                        personChoices: personChoices,
                        accessibilityIDPrefix: "calendar"
                    )
                }

                calendarHeader(
                    calendar: calendar,
                    summaryText: calendarSummaryText(
                        visibleCount: visibleCount,
                        totalFilteredCount: allFilteredItems.count,
                        periodWord: "this month"
                    ),
                    horizontalPadding: 0,
                    verticalPadding: 2
                )

                if typeSize.isAccessibilitySize {
                    HStack(spacing: 8) {
                        Button {
                            if let prev = calendar.date(byAdding: .day, value: -1, to: selectedKey) {
                                jumpToDate(prev, calendar: calendar)
                            }
                        } label: {
                            Image(systemName: "chevron.left")
                                .font(.body.weight(.semibold))
                                .foregroundStyle(Color.spitiAccent)
                                .frame(minWidth: 44, minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Previous day")
                        .accessibilityIdentifier("calendar-prev-day")

                        Text(selectedKey.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day()))
                            .font(.body.weight(.semibold))
                            .foregroundStyle(Color(.label))
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity)
                            .accessibilityIdentifier("calendar-day-\(NoteDocument.formatISODate(selectedKey, calendar: calendar))")

                        Button {
                            if let next = calendar.date(byAdding: .day, value: 1, to: selectedKey) {
                                jumpToDate(next, calendar: calendar)
                            }
                        } label: {
                            Image(systemName: "chevron.right")
                                .font(.body.weight(.semibold))
                                .foregroundStyle(Color.spitiAccent)
                                .frame(minWidth: 44, minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Next day")
                        .accessibilityIdentifier("calendar-next-day")
                    }
                } else {
                    HStack(spacing: 2) {
                        ForEach(Array(weekdays.enumerated()), id: \.offset) { _, symbol in
                            Text(symbol)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(HighContrastTint.secondaryText)
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity)
                                .accessibilityHidden(true)
                        }
                    }

                    VStack(spacing: 2) {
                        ForEach(Array(weekRows.enumerated()), id: \.offset) { _, row in
                            HStack(spacing: 2) {
                                ForEach(row, id: \.self) { day in
                                    let dayKey = calendar.startOfDay(for: day)
                                    let dayItems = buckets[dayKey] ?? []
                                    compactDayCell(
                                        day: dayKey,
                                        items: dayItems,
                                        isInMonth: calendar.isDate(dayKey, equalTo: focusedDate, toGranularity: .month),
                                        isToday: calendar.isDate(dayKey, inSameDayAs: now),
                                        isSelected: calendar.isDate(dayKey, inSameDayAs: selectedKey),
                                        now: now,
                                        calendar: calendar
                                    )
                                }
                            }
                        }
                    }
                }
            }
            .padding(.vertical, 4)
            .listRowInsets(EdgeInsets(top: 6, leading: 10, bottom: 6, trailing: 10))
        }

        if visibleCount == 0, let nearest = WorkspaceCalendarSnapshot.nearestItemDate(to: focusedDate, in: allFilteredItems, calendar: calendar) {
            Section {
                emptyPeriodRow(periodName: "this month", nearestDate: nearest, calendar: calendar)
            }
        }

        Section {
            daySectionHeaderRow(day: selectedKey, itemCount: selectedItems.count, isToday: calendar.isDate(selectedKey, inSameDayAs: now))
            if selectedItems.isEmpty {
                Text("No items on \(selectedKey.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())).")
                    .font(.subheadline)
                    .foregroundStyle(HighContrastTint.secondaryText)
                    .padding(.vertical, 4)
            } else {
                ForEach(selectedItems) { item in
                    agendaRow(item: item, day: selectedKey, now: now, calendar: calendar) {
                        onOpenPage(item.pagePath)
                    }
                }
            }
        }
    }

    private func compactDayCell(
        day: Date,
        items: [WorkspaceCalendarItem],
        isInMonth: Bool,
        isToday: Bool,
        isSelected: Bool,
        now: Date,
        calendar: Calendar
    ) -> some View {
        let dayNum = calendar.component(.day, from: day)
        let dotItems = Array(items.prefix(3))
        let iso = NoteDocument.formatISODate(day, calendar: calendar)

        return Button {
            selectedDate = day
            if !calendar.isDate(day, equalTo: focusedDate, toGranularity: .month) {
                focusedDate = day
            }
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
                    .padding(.horizontal, typeSize.isAccessibilitySize ? 10 : 2)
                    .padding(.vertical, typeSize.isAccessibilitySize ? 6 : 3)
                    .frame(minWidth: typeSize.isAccessibilitySize ? 44 : 28, minHeight: typeSize.isAccessibilitySize ? 44 : 28)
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
            .frame(maxWidth: typeSize.isAccessibilitySize ? nil : .infinity, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(day.formatted(.dateTime.weekday(.wide).month(.wide).day()))
        .accessibilityValue(items.isEmpty ? "No items" : "\(items.count) \(items.count == 1 ? "item" : "items")")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("calendar-day-\(iso)")
    }

    // MARK: - Week View

    private func regularWeekGrid(
        days: [Date],
        buckets: [Date: [WorkspaceCalendarItem]],
        visibleCount: Int,
        allFilteredItems: [WorkspaceCalendarItem],
        now: Date,
        calendar: Calendar
    ) -> some View {
        let timeGutterWidth: CGFloat = 56
        let hourHeight: CGFloat = 54
        let totalGridHeight = hourHeight * 24

        let allDayByDay: [Date: [WorkspaceCalendarItem]] = Dictionary(uniqueKeysWithValues: days.map { day in
            let key = calendar.startOfDay(for: day)
            let dayItems = (buckets[key] ?? []).filter { item in
                if item.isAllDay { return true }
                if let seg = item.timedSegment(on: key, calendar: calendar),
                   seg.startMinute == 0 && seg.endMinute == 1440 {
                    return true
                }
                return false
            }
            return (key, dayItems)
        })

        let timedByDay: [Date: [CalendarTimedBlockLayout]] = Dictionary(uniqueKeysWithValues: days.map { day in
            let key = calendar.startOfDay(for: day)
            let timedItems = (buckets[key] ?? []).filter { item in
                guard !item.isAllDay else { return false }
                if let seg = item.timedSegment(on: key, calendar: calendar),
                   seg.startMinute == 0 && seg.endMinute == 1440 {
                    return false
                }
                return true
            }
            return (key, WorkspaceCalendarSnapshot.overlapLayout(for: timedItems, on: key, calendar: calendar))
        })

        let hasAnyAllDay = allDayByDay.values.contains { !$0.isEmpty }
        let earliestHour: Int = {
            let earliestMinute = timedByDay.values
                .flatMap { $0 }
                .map(\.startMinute)
                .min()
            if let earliestMinute {
                return max(0, (earliestMinute / 60) - 1)
            }
            return 8
        }()

        return VStack(spacing: 0) {
            if visibleCount == 0, let nearest = WorkspaceCalendarSnapshot.nearestItemDate(to: focusedDate, in: allFilteredItems, calendar: calendar) {
                emptyPeriodHint(periodName: "this week", nearestDate: nearest, calendar: calendar)
            }

            // 7-column day headers
            HStack(spacing: 0) {
                Color.clear
                    .frame(width: timeGutterWidth, height: 1)
                ForEach(days, id: \.self) { day in
                    let isToday = calendar.isDate(day, inSameDayAs: now)
                    VStack(spacing: 2) {
                        Text(day.formatted(.dateTime.weekday(.abbreviated)))
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(isToday ? HighContrastTint.todayText : HighContrastTint.secondaryText)
                        Text("\(calendar.component(.day, from: day))")
                            .font(.subheadline.weight(isToday ? .bold : .medium))
                            .foregroundStyle(isToday ? Color.white : Color(.label))
                            .frame(width: 28, height: 28)
                            .background(Circle().fill(isToday ? Color.spitiAccent : Color.clear))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("calendar-day-\(NoteDocument.formatISODate(day, calendar: calendar))")
                }
            }
            .background(Color(.secondarySystemGroupedBackground))

            Divider()

            // Pinned All-Day & Due strip
            if hasAnyAllDay {
                HStack(alignment: .top, spacing: 0) {
                    Text("All-day")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(HighContrastTint.secondaryText)
                        .frame(width: timeGutterWidth, alignment: .trailing)
                        .padding(.trailing, 6)
                        .padding(.top, 6)

                    ForEach(Array(days.enumerated()), id: \.offset) { idx, day in
                        let key = calendar.startOfDay(for: day)
                        let dayAllDay = allDayByDay[key] ?? []
                        VStack(alignment: .leading, spacing: 3) {
                            ForEach(dayAllDay) { item in
                                monthEventPill(item: item, day: key, now: now, calendar: calendar)
                            }
                        }
                        .padding(4)
                        .frame(maxWidth: .infinity, alignment: .topLeading)

                        if idx < days.count - 1 {
                            Divider()
                        }
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .background(Color(.systemBackground))

                Divider()
            }

            // Scrollable 24-hour timed grid
            ScrollViewReader { proxy in
                ScrollView {
                    HStack(alignment: .top, spacing: 0) {
                        // Hour labels gutter
                        VStack(spacing: 0) {
                            ForEach(0..<24, id: \.self) { hour in
                                Text(hourLabel(hour, calendar: calendar))
                                    .font(.caption2)
                                    .monospacedDigit()
                                    .foregroundStyle(HighContrastTint.secondaryText)
                                    .frame(width: timeGutterWidth - 6, height: hourHeight, alignment: .topTrailing)
                                    .padding(.trailing, 6)
                                    .id("hour-\(hour)")
                            }
                        }
                        .frame(width: timeGutterWidth)

                        // 7 day columns
                        HStack(spacing: 0) {
                            ForEach(Array(days.enumerated()), id: \.offset) { idx, day in
                                let key = calendar.startOfDay(for: day)
                                let blocks = timedByDay[key] ?? []
                                let isToday = calendar.isDate(key, inSameDayAs: now)
                                regularWeekTimedColumn(
                                    day: key,
                                    blocks: blocks,
                                    isToday: isToday,
                                    hourHeight: hourHeight,
                                    now: now,
                                    calendar: calendar
                                )
                                .frame(maxWidth: .infinity, minHeight: totalGridHeight, maxHeight: totalGridHeight)

                                if idx < days.count - 1 {
                                    Divider()
                                }
                            }
                        }
                    }
                }
                .onAppear {
                    proxy.scrollTo("hour-\(earliestHour)", anchor: .top)
                }
            }
        }
    }

    private func regularWeekTimedColumn(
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

                // Timed blocks
                ForEach(blocks) { layout in
                    let colWidth = max(24, (geo.size.width - 4) / CGFloat(layout.columnCount))
                    let x = 2 + CGFloat(layout.column) * colWidth
                    let y = (CGFloat(layout.startMinute) / 60.0) * hourHeight
                    let rawHeight = (CGFloat(max(20, layout.endMinute - layout.startMinute)) / 60.0) * hourHeight
                    let height = max(24, rawHeight)

                    Button {
                        onOpenPage(layout.item.pagePath)
                    } label: {
                        VStack(alignment: .leading, spacing: 1) {
                            if let timeStr = layout.item.shortTimeLabel(for: day, calendar: calendar) {
                                Text(timeStr)
                                    .font(.caption2.weight(.semibold))
                                    .monospacedDigit()
                                    .foregroundStyle(Color.spitiAccent)
                            }
                            Text(layout.item.title)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(Color(.label))
                                .lineLimit(height > 44 ? 2 : 1)
                        }
                        .padding(.horizontal, 5)
                        .padding(.vertical, 3)
                        .frame(width: max(20, colWidth - 3), height: height, alignment: .topLeading)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(Color.spitiAccent.opacity(0.14))
                        )
                        .overlay(alignment: .leading) {
                            RoundedRectangle(cornerRadius: 2, style: .continuous)
                                .fill(Color.spitiAccent)
                                .frame(width: 3)
                                .padding(.vertical, 2)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .offset(x: x, y: y)
                    .accessibilityLabel(layout.item.accessibilityDescription(for: day, relativeTo: now, calendar: calendar))
                    .accessibilityHint("Opens page")
                    .accessibilityIdentifier("calendar-event-\(layout.item.id)")
                }
            }
        }
    }

    @ViewBuilder
    private func compactWeekSections(
        snapshot: WorkspaceCalendarSnapshot,
        personChoices: [(id: UUID, label: String)],
        days: [Date],
        buckets: [Date: [WorkspaceCalendarItem]],
        visibleCount: Int,
        allFilteredItems: [WorkspaceCalendarItem],
        selectedKey: Date,
        now: Date,
        calendar: Calendar,
        proxy: ScrollViewProxy
    ) -> some View {
        Section {
            VStack(spacing: 6) {
                if filter.hasFacetFilters {
                    WorkspaceActiveFilterChips(
                        filter: $filter,
                        facets: snapshot.facets,
                        personChoices: personChoices,
                        accessibilityIDPrefix: "calendar"
                    )
                }

                calendarHeader(
                    calendar: calendar,
                    summaryText: calendarSummaryText(
                        visibleCount: visibleCount,
                        totalFilteredCount: allFilteredItems.count,
                        periodWord: "this week"
                    ),
                    horizontalPadding: 0,
                    verticalPadding: 2
                )

                if !typeSize.isAccessibilitySize {
                    // 7-day interactive week strip (at Accessibility sizes, the grouped day sections below provide full navigation without horizontal clipping)
                    HStack(spacing: 2) {
                        ForEach(days, id: \.self) { day in
                            let dayKey = calendar.startOfDay(for: day)
                            let dayItems = buckets[dayKey] ?? []
                            let isToday = calendar.isDate(dayKey, inSameDayAs: now)
                            let isSelected = calendar.isDate(dayKey, inSameDayAs: selectedKey)
                            let iso = NoteDocument.formatISODate(dayKey, calendar: calendar)

                            Button {
                                selectedDate = dayKey
                                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.16)) {
                                    proxy.scrollTo("week-day-\(iso)", anchor: .top)
                                }
                            } label: {
                                VStack(spacing: 3) {
                                    Text(dayKey.formatted(.dateTime.weekday(.narrow)))
                                        .font(.caption.weight(.semibold))
                                        .fixedSize(horizontal: false, vertical: true)
                                        .foregroundStyle(isToday ? HighContrastTint.todayText : HighContrastTint.secondaryText)

                                    Text("\(calendar.component(.day, from: dayKey))")
                                        .font(.subheadline.weight(isToday || isSelected ? .bold : .regular))
                                        .monospacedDigit()
                                        .fixedSize(horizontal: false, vertical: true)
                                        .foregroundStyle(
                                            isSelected
                                                ? Color.white
                                                : (isToday ? HighContrastTint.todayText : Color(.label))
                                        )
                                        .padding(.horizontal, 2)
                                        .padding(.vertical, 3)
                                        .frame(minWidth: 28, minHeight: 28)
                                        .background(Capsule().fill(isSelected ? Color.spitiAccent : Color.clear))
                                        .overlay(
                                            Capsule()
                                                .stroke(isToday && !isSelected ? Color.spitiAccent : Color.clear, lineWidth: 1.5)
                                        )

                                    HStack(spacing: 3) {
                                        if dayItems.isEmpty {
                                            Color.clear.frame(width: 5, height: 5)
                                        } else {
                                            ForEach(Array(dayItems.prefix(3))) { item in
                                                Circle()
                                                    .fill(dotColor(for: item, isOverdue: item.isOverdue(relativeTo: now, calendar: calendar)))
                                                    .frame(width: 5, height: 5)
                                            }
                                        }
                                    }
                                }
                                .frame(maxWidth: .infinity, minHeight: 56)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(dayKey.formatted(.dateTime.weekday(.wide).month(.wide).day()))
                            .accessibilityValue(dayItems.isEmpty ? "No items" : "\(dayItems.count) \(dayItems.count == 1 ? "item" : "items")")
                            .accessibilityAddTraits(isSelected ? .isSelected : [])
                            .accessibilityIdentifier("calendar-day-\(iso)")
                        }
                    }
                }
            }
            .padding(.vertical, 4)
            .listRowInsets(EdgeInsets(top: 6, leading: 10, bottom: 6, trailing: 10))

            if visibleCount == 0, let nearest = WorkspaceCalendarSnapshot.nearestItemDate(to: focusedDate, in: allFilteredItems, calendar: calendar) {
                emptyPeriodRow(periodName: "this week", nearestDate: nearest, calendar: calendar)
            }
        }

        ForEach(days, id: \.self) { day in
            let dayKey = calendar.startOfDay(for: day)
            let dayItems = buckets[dayKey] ?? []
            let isToday = calendar.isDate(dayKey, inSameDayAs: now)
            let isSelected = calendar.isDate(dayKey, inSameDayAs: selectedKey)
            let iso = NoteDocument.formatISODate(dayKey, calendar: calendar)

            if !dayItems.isEmpty || isSelected || isToday {
                Section {
                    daySectionHeaderRow(day: dayKey, itemCount: dayItems.count, isToday: isToday)
                        .id("week-day-\(iso)")
                    if dayItems.isEmpty {
                        Text("No scheduled items")
                            .font(.subheadline)
                            .foregroundStyle(HighContrastTint.secondaryText)
                            .padding(.vertical, 2)
                    } else {
                        ForEach(dayItems) { item in
                            agendaRow(item: item, day: dayKey, now: now, calendar: calendar) {
                                onOpenPage(item.pagePath)
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: - Shared Row & Helpers

    private func agendaRow(
        item: WorkspaceCalendarItem,
        day: Date,
        now: Date,
        calendar: Calendar,
        action: @escaping () -> Void
    ) -> some View {
        let isOverdue = item.isOverdue(relativeTo: now, calendar: calendar)
        let subtitle = item.timeSubtitle(for: day, relativeTo: now, calendar: calendar)

        return Button(action: action) {
            HStack(alignment: .top, spacing: 10) {
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .fill(dotColor(for: item, isOverdue: isOverdue))
                    .frame(width: 4)
                    .padding(.vertical, 2)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .center, spacing: 6) {
                        if let emoji = item.icon {
                            Text(emoji)
                                .font(.body)
                                .accessibilityHidden(true)
                        } else {
                            itemKindSymbol(for: item, isOverdue: isOverdue)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(dotColor(for: item, isOverdue: isOverdue))
                                .accessibilityHidden(true)
                        }
                        Text(item.title)
                            .font(.body.weight(.semibold))
                            .foregroundStyle(Color(.label))
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    HStack(spacing: 6) {
                        if item.icon != nil {
                            itemKindSymbol(for: item, isOverdue: isOverdue)
                                .font(.footnote)
                                .accessibilityHidden(true)
                        }
                        Text(subtitle)
                            .font(.footnote.weight(.medium))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .foregroundStyle(subtitleColor(for: item, isOverdue: isOverdue, isToday: item.isDueToday(relativeTo: now, calendar: calendar)))

                    let contextParts = itemContextParts(for: item)
                    if !contextParts.isEmpty {
                        Text(contextParts.joined(separator: " · "))
                            .font(.caption)
                            .foregroundStyle(HighContrastTint.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    if !item.effectiveTags.isEmpty {
                        Text(item.effectiveTags.sorted().prefix(4).map { "#\($0)" }.joined(separator: " "))
                            .font(.caption.weight(.medium))
                            .foregroundStyle(Color(MarkdownPresentation.hashtagColor))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                Spacer(minLength: 8)

                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(HighContrastTint.secondaryText)
                    .padding(.top, 4)
                    .accessibilityHidden(true)
            }
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(item.accessibilityDescription(for: day, relativeTo: now, calendar: calendar))
        .accessibilityHint("Opens page")
        .accessibilityIdentifier("calendar-event-\(item.id)")
    }

    private func itemContextParts(for item: WorkspaceCalendarItem) -> [String] {
        var parts: [String] = []
        if item.isContact {
            parts.append("Contact")
        } else if let dir = item.directoryLabel {
            parts.append(dir)
        }
        return parts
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

    private func emptyPeriodRow(periodName: String, nearestDate: Date, calendar: Calendar) -> some View {
        HStack(spacing: 12) {
            Text("No items \(periodName).")
                .font(.subheadline)
                .foregroundStyle(HighContrastTint.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Button("Jump to \(nearestDate.formatted(.dateTime.month(.abbreviated).day()))") {
                jumpToDate(nearestDate, calendar: calendar)
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(Color.spitiAccent)
            .frame(minHeight: 44)
            .accessibilityIdentifier("calendar-jump-nearest-button")
        }
    }

    private func calendarSummaryText(
        visibleCount: Int,
        totalFilteredCount: Int,
        periodWord: String
    ) -> String {
        filter.hasAnyFilter
            ? "\(visibleCount) \(periodWord) · \(totalFilteredCount) matching"
            : "\(visibleCount) \(periodWord) · \(totalFilteredCount) total"
    }

    private func visiblePeriodItemCount(
        days: [Date],
        items: [WorkspaceCalendarItem],
        calendar: Calendar
    ) -> Int {
        guard let first = days.first,
              let last = days.last,
              let endExclusive = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: last)) else {
            return 0
        }
        return WorkspaceCalendarSnapshot.items(
            overlapping: calendar.startOfDay(for: first),
            to: endExclusive,
            from: items,
            calendar: calendar
        ).count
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
}
