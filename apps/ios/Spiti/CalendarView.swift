import SwiftUI
import UIKit

struct CalendarView: View {
    @ObservedObject var store: WorkspaceStore
    @ObservedObject var sync: WorkspaceSyncCoordinator
    let activeScope: WorkspaceScope
    let onOpenPage: (String) -> Void
    let onJumpToHome: () -> Void
    let onOpenTreeSheet: (() -> Void)?
    let scopeHeaderTitle: (title: String, isFilenameFallback: Bool)?
    let customTitle: String?
    let overrideItems: [WorkspaceCalendarItem]?
    let nonMatchingItemIDs: Set<String>
    let initialCalendarLayout: CalendarViewLayout?
    let embeddedInSavedView: Bool
    let editableTitle: Binding<String>?
    let onOpenSearch: (() -> Void)?
    let onEditView: (() -> Void)?
    let newEventTrigger: Int
    let onViewModeChanged: ((CalendarViewMode) -> Void)?

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var filter: WorkspaceFilterState
    @State private var viewMode: CalendarViewMode
    @State private var focusedDate: Date
    @State private var selectedDate: Date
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

    init(
        store: WorkspaceStore,
        sync: WorkspaceSyncCoordinator,
        activeScope: WorkspaceScope = .home,
        onOpenPage: @escaping (String) -> Void,
        onJumpToHome: @escaping () -> Void,
        onOpenTreeSheet: (() -> Void)? = nil,
        scopeHeaderTitle: (title: String, isFilenameFallback: Bool)? = nil,
        customTitle: String? = nil,
        overrideItems: [WorkspaceCalendarItem]? = nil,
        nonMatchingItemIDs: Set<String> = [],
        initialCalendarLayout: CalendarViewLayout? = nil,
        embeddedInSavedView: Bool = false,
        editableTitle: Binding<String>? = nil,
        onOpenSearch: (() -> Void)? = nil,
        onEditView: (() -> Void)? = nil,
        newEventTrigger: Int = 0,
        onViewModeChanged: ((CalendarViewMode) -> Void)? = nil
    ) {
        self.store = store
        self.sync = sync
        self.activeScope = activeScope
        self.onOpenPage = onOpenPage
        self.onJumpToHome = onJumpToHome
        self.onOpenTreeSheet = onOpenTreeSheet
        self.scopeHeaderTitle = scopeHeaderTitle
        self.customTitle = customTitle
        self.overrideItems = overrideItems
        self.nonMatchingItemIDs = nonMatchingItemIDs
        self.initialCalendarLayout = initialCalendarLayout
        self.embeddedInSavedView = embeddedInSavedView
        self.editableTitle = editableTitle
        self.onOpenSearch = onOpenSearch
        self.onEditView = onEditView
        self.newEventTrigger = newEventTrigger
        self.onViewModeChanged = onViewModeChanged
        let today = Calendar.current.startOfDay(for: Date())
        _filter = State(initialValue: WorkspaceFilterState())
        let defaultMode: CalendarViewMode = {
            switch initialCalendarLayout {
            case .week: return .week
            case .month: return .month
            case .agenda, nil: return Self.loadInitialViewMode()
            }
        }()
        _viewMode = State(initialValue: defaultMode)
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
        let filteredItems: [WorkspaceCalendarItem] = {
            if let overrideItems {
                let allowedIDs = Set(overrideItems.map(\.id))
                return snapshot.filtered(by: filter, scope: activeScope, now: now, calendar: calendar)
                    .filter { allowedIDs.contains($0.id) }
            }
            return snapshot.filtered(by: filter, scope: activeScope, now: now, calendar: calendar)
        }()
        let scopedTotalItemCount = overrideItems?.count ?? (activeScope.isHome
            ? snapshot.totalItemCount
            : snapshot.items.filter { activeScope.contains(path: $0.pagePath) }.count)
        let resolvedScopeHeader = scopeHeaderTitle ?? activeScope.headerTitle(
            in: store.index,
            textForPath: { store.text(for: $0) }
        )
        let currentMember = store.roster?.currentMember
        let personChoices = WorkspaceFilterHelpers.availablePersonChoices(
            roster: store.roster,
            facets: snapshot.facets
        )
        let showsPersonFilter = store.roster != nil || !snapshot.facets.mentionedMemberIDs.isEmpty

        let baseContent = VStack(spacing: 0) {
            if let editableTitle {
                SavedViewInlineTitleField(title: editableTitle)
                    .padding(.horizontal, 20)
                    .padding(.top, 4)
                    .padding(.bottom, 6)
            }
            Group {
            if scopedTotalItemCount == 0 {
                ContentUnavailableView {
                    Label("No Scheduled Items", systemImage: "calendar")
                } description: {
                    Text(
                        activeScope.isHome
                            ? "Notes with a date, due, or date-range property will appear here."
                            : "Notes with a date, due, or date-range property in this section will appear here."
                    )
                } actions: {
                    Button("New Event") {
                        presentDefaultEventDraft(calendar: calendar)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(store.folderUnavailable)
                    .accessibilityIdentifier("calendar-empty-new-event")

                    Button("Open Notes", action: onJumpToHome)
                        .buttonStyle(.bordered)
                        .accessibilityIdentifier("calendar-empty-open-home")
                }
            } else if usesRegularGrid {
                HStack(spacing: 0) {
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

                        regularPeriodBar(calendar: calendar)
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
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                    if showingDayInspector {
                        Divider()
                        calendarDayInspector(
                            day: calendar.startOfDay(for: selectedDate),
                            allFilteredItems: filteredItems,
                            now: now,
                            calendar: calendar
                        )
                        .frame(width: 310)
                        .transition(reduceMotion ? .opacity : .move(edge: .trailing))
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
        }
        let presentedBaseContent = baseContent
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
            .onChange(of: initialCalendarLayout) { _, next in
                switch next {
                case .week:
                    viewMode = .week
                case .month:
                    viewMode = .month
                case .agenda, nil:
                    break
                }
            }

        Group {
            if embeddedInSavedView {
                presentedBaseContent
            } else {
                presentedBaseContent
                    .navigationTitle(customTitle ?? ((!usesRegularGrid && onOpenTreeSheet != nil) ? resolvedScopeHeader.title : "Calendar"))
                    .navigationBarTitleDisplayMode(usesRegularGrid ? .inline : .large)
                    .searchable(
                        text: $filter.searchQuery,
                        placement: usesRegularGrid ? .toolbar : .automatic,
                        prompt: "Search calendar"
                    )
                    .toolbar {
                        if usesRegularGrid {
                            ToolbarItem(placement: .principal) {
                                Picker("Calendar View", selection: $viewMode) {
                                    ForEach(CalendarViewMode.allCases) { mode in
                                        Text(mode.label)
                                            .tag(mode)
                                            .accessibilityIdentifier("calendar-mode-\(mode.rawValue)")
                                    }
                                }
                                .pickerStyle(.segmented)
                                .frame(width: 156)
                                .accessibilityIdentifier("calendar-view-mode-picker")
                            }

                            ToolbarItemGroup(placement: .topBarTrailing) {
                                Button {
                                    presentDefaultEventDraft(calendar: calendar)
                                } label: {
                                    Label("New Event", systemImage: "plus")
                                }
                                .disabled(store.folderUnavailable)
                                .accessibilityIdentifier("calendar-new-event-button")

                                if let onEditView {
                                    Button(action: onEditView) {
                                        Label("Edit View", systemImage: "slider.horizontal.3")
                                    }
                                    .accessibilityIdentifier("saved-view-edit-button")
                                }
                                WorkspaceFilterMenu(
                                    filter: $filter,
                                    facets: snapshot.facets,
                                    currentMember: currentMember,
                                    personChoices: personChoices,
                                    showsPersonFilter: showsPersonFilter,
                                    accessibilityIDPrefix: "calendar"
                                )

                                Button {
                                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                                        showingDayInspector.toggle()
                                    }
                                } label: {
                                    Label(
                                        showingDayInspector ? "Hide Day Sidebar" : "Show Day Sidebar",
                                        systemImage: "sidebar.right"
                                    )
                                }
                                .tint(showingDayInspector ? HighContrastTint.accent : nil)
                                .accessibilityLabel(showingDayInspector ? "Hide Day Sidebar" : "Show Day Sidebar")
                                .accessibilityIdentifier("calendar-day-inspector-toggle")
                            }
                        } else {
                            if let onOpenTreeSheet {
                                ToolbarItem(placement: .topBarLeading) {
                                    WorkspaceSidebarDrawerButton(action: onOpenTreeSheet)
                                }
                            }
                            ToolbarItemGroup(placement: .topBarTrailing) {
                                Button {
                                    presentDefaultEventDraft(calendar: calendar)
                                } label: {
                                    Label("New Event", systemImage: "plus")
                                }
                                .disabled(store.folderUnavailable)
                                .accessibilityIdentifier("calendar-new-event-button")

                                if let onOpenSearch {
                                    Button(action: onOpenSearch) {
                                        Label("Search", systemImage: "magnifyingglass")
                                    }
                                    .accessibilityIdentifier("open-search-button")
                                }
                                if let onEditView {
                                    Button(action: onEditView) {
                                        Label("Edit View", systemImage: "slider.horizontal.3")
                                    }
                                    .accessibilityIdentifier("saved-view-edit-button")
                                }
                                Button {
                                    jumpToDate(Date(), calendar: calendar)
                                } label: {
                                    Label("Today", systemImage: "calendar.circle")
                                }
                                .accessibilityLabel("Today")
                                .accessibilityIdentifier("calendar-today-button")

                                WorkspaceFilterMenu(
                                    filter: $filter,
                                    facets: snapshot.facets,
                                    currentMember: currentMember,
                                    personChoices: personChoices,
                                    showsPersonFilter: showsPersonFilter,
                                    accessibilityIDPrefix: "calendar"
                                )
                            }
                        }
                    }
            }
        }
        .onChange(of: viewMode) { _, next in
            Self.viewPreferences.set(next.rawValue, forKey: CalendarViewMode.storageKey)
            onViewModeChanged?(next)
            regularMonthCellFrames = [:]
            regularMonthCellRootFrames = [:]
            compactMonthCellFrames = [:]
            regularAllDayCellFrames = [:]
            regularAllDayCellRootFrames = [:]
            regularTimedColumnRootFrames = [:]
        }
        .onChange(of: focusedDate) { _, _ in
            regularMonthCellFrames = [:]
            regularMonthCellRootFrames = [:]
            compactMonthCellFrames = [:]
            regularAllDayCellFrames = [:]
            regularAllDayCellRootFrames = [:]
            regularTimedColumnRootFrames = [:]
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

    private func regularPeriodBar(calendar: Calendar) -> some View {
        let title = CalendarDateGrid.periodTitle(for: viewMode, focusedDate: focusedDate, calendar: calendar)
        let prevLabel = viewMode == .week ? "Previous week" : "Previous month"
        let nextLabel = viewMode == .week ? "Next week" : "Next month"

        return HStack(spacing: 12) {
            Text(title)
                .font(.title2.bold())
                .foregroundStyle(Color(.label))
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .accessibilityIdentifier("calendar-period-title")

            Spacer(minLength: 8)

            HStack(spacing: 0) {
                Button {
                    stepPeriod(by: -1, calendar: calendar)
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color(.label))
                        .frame(width: 30, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(prevLabel)
                .accessibilityIdentifier("calendar-prev-period")

                Divider()
                    .frame(height: 16)

                Button {
                    jumpToDate(Date(), calendar: calendar)
                } label: {
                    Text("Today")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(Color(.label))
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, 10)
                        .frame(height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .keyboardShortcut("t", modifiers: .command)
                .accessibilityLabel("Today")
                .accessibilityIdentifier("calendar-today-button")

                Divider()
                    .frame(height: 16)

                Button {
                    stepPeriod(by: 1, calendar: calendar)
                } label: {
                    Image(systemName: "chevron.right")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color(.label))
                        .frame(width: 30, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(nextLabel)
                .accessibilityIdentifier("calendar-next-period")
            }
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color(.secondarySystemFill))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(Color(.separator).opacity(0.45), lineWidth: 0.5)
            )
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Color(.systemBackground))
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
                    if viewMode == .month {
                        Button {
                            focusedDate = dayKey
                            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.16)) {
                                viewMode = .week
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
                    if filter.hasAnyFilter {
                        Button("Clear Filters") {
                            filter.reset()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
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
        guard let next = calendar.date(byAdding: .day, value: delta, to: selectedDate) else { return }
        let nextStart = calendar.startOfDay(for: next)
        selectedDate = nextStart
        switch viewMode {
        case .month:
            if !calendar.isDate(nextStart, equalTo: focusedDate, toGranularity: .month) {
                focusedDate = nextStart
            }
        case .week:
            if !calendar.isDate(nextStart, equalTo: focusedDate, toGranularity: .weekOfYear) {
                focusedDate = nextStart
            }
        }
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
                    .simultaneousGesture(regularMonthDragGesture(calendar: calendar))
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
        let isInMonth = calendar.isDate(day, equalTo: focusedDate, toGranularity: .month)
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
        let dayStart = calendar.startOfDay(for: day)
        selectedDate = dayStart
        if viewMode == .month && !calendar.isDate(dayStart, equalTo: focusedDate, toGranularity: .month) {
            focusedDate = dayStart
        }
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
                    summaryText: nil,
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
                                        isDragHighlighted: isDayHighlighted(dayKey, in: activeCompactMonthDrag, calendar: calendar),
                                        now: now,
                                        calendar: calendar
                                    )
                                    .onGeometryChange(for: CGRect.self) { proxy in
                                        proxy.frame(in: .named("compact-month-grid"))
                                    } action: { rect in
                                        compactMonthCellFrames[dayKey] = rect
                                    }
                                }
                            }
                        }
                    }
                    .coordinateSpace(name: "compact-month-grid")
                    .simultaneousGesture(compactMonthDragGesture(calendar: calendar))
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
                    .fixedSize(horizontal: false, vertical: true)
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
        isDragHighlighted: Bool,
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
                    let isSelected = calendar.isDate(day, inSameDayAs: selectedDate) && showingDayInspector
                    Button {
                        selectDayForInspector(day, calendar: calendar)
                    } label: {
                        VStack(spacing: 2) {
                            Text(day.formatted(.dateTime.weekday(.abbreviated)))
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(isToday ? HighContrastTint.todayText : HighContrastTint.secondaryText)
                            Text("\(calendar.component(.day, from: day))")
                                .font(.subheadline.weight(isToday || isSelected ? .bold : .medium))
                                .foregroundStyle(isToday ? Color.white : (isSelected ? HighContrastTint.accent : Color(.label)))
                                .frame(width: 28, height: 28)
                                .background(
                                    Circle()
                                        .fill(isToday ? Color.spitiAccent : (isSelected ? Color.spitiAccent.opacity(0.14) : Color.clear))
                                )
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("calendar-day-\(NoteDocument.formatISODate(day, calendar: calendar))")
                }
            }
            .background(Color(.secondarySystemGroupedBackground))

            Divider()

            // Pinned All-Day & Due strip (always visible so users can drag across days to create all-day events)
            HStack(alignment: .top, spacing: 0) {
                Text("All-day")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(HighContrastTint.secondaryText)
                    .frame(width: timeGutterWidth - 6, alignment: .trailing)
                    .padding(.trailing, 6)
                    .padding(.top, 6)

                HStack(alignment: .top, spacing: 0) {
                    ForEach(Array(days.enumerated()), id: \.offset) { idx, day in
                        let key = calendar.startOfDay(for: day)
                        let dayAllDay = allDayByDay[key] ?? []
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
                .simultaneousGesture(regularAllDayDragGesture(calendar: calendar))
            }
            .fixedSize(horizontal: false, vertical: true)
            .background(Color(.systemBackground))

            Divider()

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
                                let isWeekend = calendar.isDateInWeekend(key)
                                regularWeekTimedColumn(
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
                        .opacity(nonMatchingItemIDs.contains(layout.item.id) ? SavedViewStickyRetention.nonMatchingOpacity : 1.0)
                    }
                    .buttonStyle(.plain)
                    .offset(x: x, y: y)
                    .accessibilityLabel(layout.item.accessibilityDescription(for: day, relativeTo: now, calendar: calendar))
                    .accessibilityHint("Opens page")
                    .accessibilityIdentifier("calendar-event-\(layout.item.id)")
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
            .onGeometryChange(for: CGRect.self) { proxy in
                proxy.frame(in: .named("calendar-root-space"))
            } action: { rect in
                regularTimedColumnRootFrames[day] = rect
            }
            .simultaneousGesture(regularTimedDragGesture(day: day, hourHeight: hourHeight, calendar: calendar))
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
                    summaryText: nil,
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
                        Text(HashtagColor.attributedList(Array(item.effectiveTags.sorted().prefix(4))))
                            .font(.caption.weight(.medium))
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
            .opacity(nonMatchingItemIDs.contains(item.id) ? SavedViewStickyRetention.nonMatchingOpacity : 1.0)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(item.accessibilityDescription(for: day, relativeTo: now, calendar: calendar))
        .accessibilityValue(nonMatchingItemIDs.contains(item.id) ? "No longer matches filter" : "")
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
            destinationDirectory: activeScope.companionDirectory,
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

    private func regularAllDayDragGesture(calendar: Calendar) -> some Gesture {
        #if targetEnvironment(macCatalyst)
        DragGesture(minimumDistance: 8, coordinateSpace: .named("regular-allday-strip"))
            .updating($activeAllDayDrag) { value, state, _ in
                guard !store.folderUnavailable else { return }
                guard let startDay = CalendarEventDragMath.dayContaining(point: value.startLocation, in: regularAllDayCellFrames),
                      let currentDay = CalendarEventDragMath.dayContaining(point: value.location, in: regularAllDayCellFrames) else {
                    return
                }
                state = .days(anchorDay: startDay, currentDay: currentDay)
            }
            .onEnded { value in
                finishDayRangeDrag(
                    startPoint: value.startLocation,
                    endPoint: value.location,
                    cellFrames: regularAllDayCellFrames,
                    rootFrames: regularAllDayCellRootFrames,
                    calendar: calendar
                )
            }
        #else
        LongPressGesture(minimumDuration: 0.2)
            .sequenced(before: DragGesture(minimumDistance: 0, coordinateSpace: .named("regular-allday-strip")))
            .updating($activeAllDayDrag) { value, state, _ in
                guard !store.folderUnavailable else { return }
                guard case .second(true, let drag?) = value,
                      let startDay = CalendarEventDragMath.dayContaining(point: drag.startLocation, in: regularAllDayCellFrames),
                      let currentDay = CalendarEventDragMath.dayContaining(point: drag.location, in: regularAllDayCellFrames) else {
                    return
                }
                state = .days(anchorDay: startDay, currentDay: currentDay)
            }
            .onEnded { value in
                guard case .second(true, let drag?) = value else { return }
                finishDayRangeDrag(
                    startPoint: drag.startLocation,
                    endPoint: drag.location,
                    cellFrames: regularAllDayCellFrames,
                    rootFrames: regularAllDayCellRootFrames,
                    calendar: calendar
                )
            }
        #endif
    }

    private func regularMonthDragGesture(calendar: Calendar) -> some Gesture {
        #if targetEnvironment(macCatalyst)
        DragGesture(minimumDistance: 8, coordinateSpace: .named("regular-month-grid"))
            .updating($activeMonthDrag) { value, state, _ in
                guard !store.folderUnavailable else { return }
                guard let startDay = CalendarEventDragMath.dayContaining(point: value.startLocation, in: regularMonthCellFrames),
                      let currentDay = CalendarEventDragMath.dayContaining(point: value.location, in: regularMonthCellFrames) else {
                    return
                }
                state = .days(anchorDay: startDay, currentDay: currentDay)
            }
            .onEnded { value in
                finishDayRangeDrag(
                    startPoint: value.startLocation,
                    endPoint: value.location,
                    cellFrames: regularMonthCellFrames,
                    rootFrames: regularMonthCellRootFrames,
                    calendar: calendar
                )
            }
        #else
        LongPressGesture(minimumDuration: 0.2)
            .sequenced(before: DragGesture(minimumDistance: 0, coordinateSpace: .named("regular-month-grid")))
            .updating($activeMonthDrag) { value, state, _ in
                guard !store.folderUnavailable else { return }
                guard case .second(true, let drag?) = value,
                      let startDay = CalendarEventDragMath.dayContaining(point: drag.startLocation, in: regularMonthCellFrames),
                      let currentDay = CalendarEventDragMath.dayContaining(point: drag.location, in: regularMonthCellFrames) else {
                    return
                }
                state = .days(anchorDay: startDay, currentDay: currentDay)
            }
            .onEnded { value in
                guard case .second(true, let drag?) = value else { return }
                finishDayRangeDrag(
                    startPoint: drag.startLocation,
                    endPoint: drag.location,
                    cellFrames: regularMonthCellFrames,
                    rootFrames: regularMonthCellRootFrames,
                    calendar: calendar
                )
            }
        #endif
    }

    private func compactMonthDragGesture(calendar: Calendar) -> some Gesture {
        LongPressGesture(minimumDuration: 0.22)
            .sequenced(before: DragGesture(minimumDistance: 0, coordinateSpace: .named("compact-month-grid")))
            .updating($activeCompactMonthDrag) { value, state, _ in
                guard !store.folderUnavailable else { return }
                guard case .second(true, let drag?) = value,
                      let startDay = CalendarEventDragMath.dayContaining(point: drag.startLocation, in: compactMonthCellFrames),
                      let currentDay = CalendarEventDragMath.dayContaining(point: drag.location, in: compactMonthCellFrames) else {
                    return
                }
                state = .days(anchorDay: startDay, currentDay: currentDay)
            }
            .onEnded { value in
                guard case .second(true, let drag?) = value else { return }
                finishDayRangeDrag(
                    startPoint: drag.startLocation,
                    endPoint: drag.location,
                    cellFrames: compactMonthCellFrames,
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
            destinationDirectory: activeScope.companionDirectory,
            startsExpandedDateControls: false
        )
        let anchor = rootFrames[normalized.endDay] ?? rootFrames[normalized.startDay]
        presentDraft(draft, anchorRect: anchor)
    }

    private func presentDefaultEventDraft(calendar: Calendar) {
        guard !store.folderUnavailable else { return }
        let draft = CalendarEventDraft.defaultNewEvent(
            on: selectedDate,
            mode: viewMode,
            destinationDirectory: activeScope.companionDirectory,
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
            return "Could not format event frontmatter."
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
            return "Could not save event note. Please try again."
        }

        let createdDay = calendar.startOfDay(for: draft.startDate)
        selectedDate = createdDay
        let visibleDays: [Date] = viewMode == .week
            ? CalendarDateGrid.weekDays(containing: focusedDate, calendar: calendar)
            : CalendarDateGrid.monthGridDays(containing: focusedDate, calendar: calendar)
        if !visibleDays.contains(where: { calendar.isDate($0, inSameDayAs: createdDay) }) {
            focusedDate = createdDay
        }
        popoverDraft = nil
        sheetDraft = nil
        return nil
    }
}
