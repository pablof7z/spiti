import SwiftUI

/// Shared Sort + Limit menu used by Search (`ViewDisplayToolbarControls`) and Views (`ViewDetailView`).
struct ViewSortMenu: View {
    @Binding var sort: SortSpec
    var propertyOptions: [CustomSortKeyOption] = []
    var onRequestCustomLimit: (() -> Void)? = nil

    var body: some View {
        Menu {
            ForEach(SortKey.standardViewKeys) { key in
                Button {
                    if sort.primary.key == key && !sort.isCompound {
                        sort.direction = sort.direction.toggled
                    } else {
                        sort = sort.withPrimary(key, direction: key.defaultDirection)
                    }
                } label: {
                    if sort.primary.key == key && !sort.isCompound {
                        Label(
                            key.label,
                            systemImage: sort.direction.systemImage
                        )
                    } else {
                        Text(key.label)
                    }
                }
            }

            Divider()

            CustomSortSubmenu(
                currentSort: sort,
                standardKeys: SortKey.standardViewKeys,
                propertyOptions: propertyOptions,
                onSelectSort: { sort = $0 }
            )

            Divider()

            Menu {
                Button {
                    sort = sort.withLimit(nil)
                } label: {
                    if sort.limit == nil {
                        Label("No Limit", systemImage: "checkmark")
                    } else {
                        Text("No Limit")
                    }
                }
                .accessibilityIdentifier("sort-limit-none")

                Divider()

                ForEach(SortSpec.presetLimits, id: \.self) { value in
                    Button {
                        sort = sort.withLimit(value)
                    } label: {
                        if sort.limit == value {
                            Label("Top \(value)", systemImage: "checkmark")
                        } else {
                            Text("Top \(value)")
                        }
                    }
                    .accessibilityIdentifier("sort-limit-\(value)")
                }

                if let currentLimit = sort.limit, !SortSpec.presetLimits.contains(currentLimit) {
                    Divider()
                    Button {
                        sort = sort.withLimit(currentLimit)
                    } label: {
                        Label("Top \(currentLimit)", systemImage: "checkmark")
                    }
                }

                if let onRequestCustomLimit {
                    Divider()
                    Button("Custom…", action: onRequestCustomLimit)
                        .accessibilityIdentifier("sort-limit-custom")
                }
            } label: {
                if let limit = sort.limit {
                    Label("Limit: Top \(limit)", systemImage: "number.circle.fill")
                } else {
                    Label("Limit: None", systemImage: "number.circle")
                }
            }
            .accessibilityIdentifier("sort-limit-menu")
        } label: {
            Label(
                "Sort: \(sort.shortSummary)",
                systemImage: sort.direction.systemImage
            )
        }
    }
}

private struct CustomSortLimitAlertModifier: ViewModifier {
    @Binding var isPresented: Bool
    @Binding var sort: SortSpec
    @State private var limitText = ""

    func body(content: Content) -> some View {
        content
            .onChange(of: isPresented) { _, presented in
                if presented {
                    limitText = sort.limit.map(String.init) ?? ""
                }
            }
            .alert("Result Limit", isPresented: $isPresented) {
                TextField("Max results (blank for no limit)", text: $limitText)
                    .keyboardType(.numberPad)
                Button("Apply") {
                    let trimmed = limitText.trimmingCharacters(in: .whitespacesAndNewlines)
                    if trimmed.isEmpty {
                        sort = sort.withLimit(nil)
                    } else if let value = Int(trimmed), value > 0 {
                        sort = sort.withLimit(value)
                    }
                }
                if sort.limit != nil {
                    Button("Remove Limit", role: .destructive) {
                        sort = sort.withLimit(nil)
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Show at most this many sorted results.")
            }
    }
}

extension View {
    func customSortLimitAlert(isPresented: Binding<Bool>, sort: Binding<SortSpec>) -> some View {
        modifier(CustomSortLimitAlertModifier(isPresented: isPresented, sort: sort))
    }
}

/// Single clean native toolbar menu consolidating Sort (with direction flip and limit), View As, Layout, and Sidebar options.
struct ViewDisplayToolbarControls: View {
    @Binding var sort: SortSpec
    @Binding var viewAs: ViewPresentation
    @Binding var notesLayout: NotesViewLayout
    @Binding var todoLayout: TodoViewLayout
    @Binding var calendarLayout: CalendarViewLayout
    var propertyOptions: [CustomSortKeyOption] = []
    var onRequestCustomLimit: (() -> Void)? = nil
    var showSidebarToggles: Bool = false
    @Binding var showMatchingCount: Bool
    @Binding var showUnreadIndicator: Bool
    var showFilterPillsToggle: Bool = false
    @Binding var isShowingFilterPills: Bool
    var onRenameCalendar: (() -> Void)?
    var onEditCalendarIcon: (() -> Void)?
    var isAppleCalendarMirrored: Bool = false
    var appleCalendarStatus: String? = nil
    var onToggleAppleCalendarMirror: (() -> Void)? = nil
    var icsExportItem: ICalendarExportItem? = nil
    var onEditKanbanColumns: (() -> Void)? = nil
    var showHiddenPathsToggle: Bool = false
    @Binding var showHiddenPaths: Bool

    init(
        sort: Binding<SortSpec>,
        viewAs: Binding<ViewPresentation>,
        notesLayout: Binding<NotesViewLayout>,
        todoLayout: Binding<TodoViewLayout>,
        calendarLayout: Binding<CalendarViewLayout>,
        propertyOptions: [CustomSortKeyOption] = [],
        onRequestCustomLimit: (() -> Void)? = nil,
        showSidebarToggles: Bool = false,
        showMatchingCount: Binding<Bool> = .constant(true),
        showUnreadIndicator: Binding<Bool> = .constant(false),
        showFilterPillsToggle: Bool = false,
        isShowingFilterPills: Binding<Bool> = .constant(false),
        onRenameCalendar: (() -> Void)? = nil,
        onEditCalendarIcon: (() -> Void)? = nil,
        isAppleCalendarMirrored: Bool = false,
        appleCalendarStatus: String? = nil,
        onToggleAppleCalendarMirror: (() -> Void)? = nil,
        icsExportItem: ICalendarExportItem? = nil,
        onEditKanbanColumns: (() -> Void)? = nil,
        showHiddenPathsToggle: Bool = false,
        showHiddenPaths: Binding<Bool> = .constant(false)
    ) {
        self._sort = sort
        self._viewAs = viewAs
        self._notesLayout = notesLayout
        self._todoLayout = todoLayout
        self._calendarLayout = calendarLayout
        self.propertyOptions = propertyOptions
        self.onRequestCustomLimit = onRequestCustomLimit
        self.showSidebarToggles = showSidebarToggles
        self._showMatchingCount = showMatchingCount
        self._showUnreadIndicator = showUnreadIndicator
        self.showFilterPillsToggle = showFilterPillsToggle
        self._isShowingFilterPills = isShowingFilterPills
        self.onRenameCalendar = onRenameCalendar
        self.onEditCalendarIcon = onEditCalendarIcon
        self.isAppleCalendarMirrored = isAppleCalendarMirrored
        self.appleCalendarStatus = appleCalendarStatus
        self.onToggleAppleCalendarMirror = onToggleAppleCalendarMirror
        self.icsExportItem = icsExportItem
        self.onEditKanbanColumns = onEditKanbanColumns
        self.showHiddenPathsToggle = showHiddenPathsToggle
        self._showHiddenPaths = showHiddenPaths
    }

    var body: some View {
        Menu {
            if showFilterPillsToggle {
                Toggle(isOn: $isShowingFilterPills) {
                    Label("Show Filter Bar", systemImage: "slider.horizontal.3")
                }
                Divider()
            }

            if showHiddenPathsToggle {
                Toggle(isOn: $showHiddenPaths) {
                    Label("Show Hidden Paths", systemImage: showHiddenPaths ? "eye" : "eye.slash")
                }
                Divider()
            }

            ViewSortMenu(
                sort: $sort,
                propertyOptions: propertyOptions,
                onRequestCustomLimit: onRequestCustomLimit
            )

            Menu {
                ForEach(ViewPresentation.allCases) { mode in
                    Button {
                        viewAs = mode
                    } label: {
                        if viewAs == mode {
                            Label(mode.label, systemImage: "checkmark")
                        } else {
                            Label(mode.label, systemImage: mode.defaultIcon)
                        }
                    }
                }
            } label: {
                Label("View as: \(viewAs.label)", systemImage: viewAs.defaultIcon)
            }

            switch viewAs {
            case .notes:
                Menu {
                    ForEach(NotesViewLayout.allCases) { layout in
                        Button {
                            notesLayout = layout
                        } label: {
                            if notesLayout == layout {
                                Label(layout.label, systemImage: "checkmark")
                            } else {
                                Label(layout.label, systemImage: layout.systemImage)
                            }
                        }
                    }
                } label: {
                    Label("Layout: \(notesLayout.label)", systemImage: notesLayout.systemImage)
                }
            case .todos:
                Menu {
                    ForEach(TodoViewLayout.allCases) { layout in
                        Button {
                            todoLayout = layout
                        } label: {
                            if todoLayout == layout {
                                Label(layout.label, systemImage: "checkmark")
                            } else {
                                Label(layout.label, systemImage: layout.systemImage)
                            }
                        }
                    }
                } label: {
                    Label("Layout: \(todoLayout.label)", systemImage: todoLayout.systemImage)
                }
            case .calendar:
                Menu {
                    ForEach(CalendarViewLayout.allCases) { layout in
                        Button {
                            calendarLayout = layout
                        } label: {
                            if calendarLayout == layout {
                                Label(layout.label, systemImage: "checkmark")
                            } else {
                                Text(layout.label)
                            }
                        }
                    }
                } label: {
                    Label("Layout: \(calendarLayout.label)", systemImage: "calendar")
                }

                if let onRenameCalendar {
                    Button(action: onRenameCalendar) {
                        Label("Rename View", systemImage: "pencil")
                    }
                }
                if let onEditCalendarIcon {
                    Button(action: onEditCalendarIcon) {
                        Label("Change View Icon", systemImage: "face.smiling")
                    }
                }
                if onToggleAppleCalendarMirror != nil || icsExportItem != nil {
                    Divider()
                }
                if let onToggleAppleCalendarMirror {
                    Button(action: onToggleAppleCalendarMirror) {
                        Label(
                            isAppleCalendarMirrored ? "Shown in Apple Calendar" : "Show in Apple Calendar",
                            systemImage: isAppleCalendarMirrored ? "checkmark.circle.fill" : "calendar.badge.plus"
                        )
                    }
                    .accessibilityIdentifier("apple-calendar-mirror-toggle")
                    if let appleCalendarStatus, !appleCalendarStatus.isEmpty {
                        Text(appleCalendarStatus)
                    }
                }
                if let icsExportItem {
                    ShareLink(
                        item: icsExportItem,
                        preview: SharePreview(icsExportItem.filename, image: Image(systemName: "calendar"))
                    ) {
                        Label("Export .ics…", systemImage: "square.and.arrow.up")
                    }
                    .accessibilityIdentifier("apple-calendar-export-ics")
                }
            case .contacts:
                EmptyView()
            case .kanban:
                if let onEditKanbanColumns {
                    Button(action: onEditKanbanColumns) {
                        Label("Columns…", systemImage: "rectangle.split.3x1")
                    }
                    .accessibilityIdentifier("kanban-edit-columns-button")
                }
            }

            if showSidebarToggles {
                Divider()
                Toggle("Show Count", isOn: $showMatchingCount)
                Toggle("Unread Dot", isOn: $showUnreadIndicator)
            }
        } label: {
            Label("View Options", systemImage: "ellipsis.circle")
        }
        .accessibilityIdentifier("view-options-menu-button")
    }
}

struct SaveViewNameSheet: View {
    let onSave: (_ title: String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var title: String

    init(initialTitle: String, onSave: @escaping (_ title: String) -> Void) {
        self.onSave = onSave
        _title = State(initialValue: initialTitle)
    }

    private var trimmedTitle: String {
        title.split(whereSeparator: \.isNewline)
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Name", text: $title, axis: .vertical)
                        .lineLimit(1...3)
                        .accessibilityIdentifier("save-view-title-field")
                }
            }
            .navigationTitle("Save View")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        onSave(trimmedTitle)
                        dismiss()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Color.spitiAccent)
                    .disabled(trimmedTitle.isEmpty)
                    .fontWeight(.semibold)
                    .accessibilityIdentifier("save-view-confirm-button")
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}

struct NewViewSheet: View {
    let directory: String
    let onCreate: (_ view: WorkspaceView) -> Void

    @Environment(\.dismiss) private var dismiss
    @FocusState private var isTitleFocused: Bool
    @State private var title: String
    @State private var viewAs: ViewPresentation = .notes
    @State private var scopeToDirectory: Bool = true

    init(
        directory: String,
        initialTitle: String = "",
        onCreate: @escaping (_ view: WorkspaceView) -> Void
    ) {
        self.directory = directory
        self.onCreate = onCreate
        _title = State(initialValue: initialTitle)
    }

    private var cleanDirectory: String {
        directory.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
    }

    private var trimmedTitle: String {
        title.split(whereSeparator: \.isNewline)
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Name", text: $title)
                        .focused($isTitleFocused)
                        .accessibilityIdentifier("new-view-title-field")

                    Picker("Layout", selection: $viewAs) {
                        ForEach(ViewPresentation.allCases) { presentation in
                            Label(presentation.label, systemImage: presentation.defaultIcon)
                                .tag(presentation)
                        }
                    }
                    .accessibilityIdentifier("new-view-layout-picker")
                }

                if !cleanDirectory.isEmpty {
                    Section {
                        Toggle("Filter to \(cleanDirectory)", isOn: $scopeToDirectory)
                            .toggleStyle(.switch)
                            .accessibilityIdentifier("new-view-scope-toggle")
                    }
                }
            }
            .navigationTitle("New View")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Create") {
                        let view = WorkspaceView.makeNew(
                            title: trimmedTitle,
                            viewAs: viewAs,
                            directory: cleanDirectory,
                            scopeToDirectory: scopeToDirectory
                        )
                        onCreate(view)
                        dismiss()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Color.spitiAccent)
                    .disabled(trimmedTitle.isEmpty)
                    .fontWeight(.semibold)
                    .accessibilityIdentifier("new-view-confirm-button")
                }
            }
            .onAppear {
                isTitleFocused = true
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}
