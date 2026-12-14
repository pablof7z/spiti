import SwiftUI

struct CalendarEventCreationView: View {
    @State var draft: CalendarEventDraft
    let treeOptions: [CalendarDestinationOption]
    let isCompactSheet: Bool
    let onCancel: () -> Void
    /// Returns an optional error message when saving fails; `nil` means saved cleanly.
    let onSave: (CalendarEventDraft) -> String?

    @State private var isEditingDates: Bool
    @State private var isPickingDestination = false
    @State private var destinationQuery = ""
    @State private var saveErrorMessage: String?

    @FocusState private var titleFocused: Bool
    @FocusState private var destinationSearchFocused: Bool

    init(
        draft: CalendarEventDraft,
        treeOptions: [CalendarDestinationOption],
        isCompactSheet: Bool,
        onCancel: @escaping () -> Void,
        onSave: @escaping (CalendarEventDraft) -> String?
    ) {
        _draft = State(initialValue: draft)
        self.treeOptions = treeOptions
        self.isCompactSheet = isCompactSheet
        self.onCancel = onCancel
        self.onSave = onSave
        _isEditingDates = State(initialValue: draft.startsExpandedDateControls)
    }

    private var selectedDestination: CalendarDestinationOption {
        CalendarDestinationPickerModel.resolvedOption(for: draft.destinationDirectory, in: treeOptions)
    }

    private var filteredDestinations: [CalendarDestinationOption] {
        CalendarDestinationPickerModel.filterOptions(treeOptions, query: destinationQuery)
    }

    var body: some View {
        let content = VStack(alignment: .leading, spacing: 12) {
            Picker("Kind", selection: Binding(
                get: { draft.kind },
                set: { draft.setKind($0) }
            )) {
                ForEach(CalendarEventCreationKind.allCases) { kind in
                    Text(kind.label).tag(kind)
                }
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("calendar-event-kind-picker")

            // Title + Date summary grouped with accent bar (matching Apple Calendar popover hierarchy)
            HStack(alignment: .top, spacing: 10) {
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .fill(draft.kind == .due ? Color.orange : Color.spitiAccent)
                    .frame(width: 4)
                    .padding(.vertical, 2)

                VStack(alignment: .leading, spacing: 8) {
                    TextField(
                        draft.kind == .due ? "Title" : "New Event",
                        text: $draft.title
                    )
                    .font(.headline)
                    .textFieldStyle(.plain)
                    .focused($titleFocused)
                    .submitLabel(.done)
                    .onSubmit {
                        if draft.canSave && !isPickingDestination {
                            attemptSave()
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(Color(.secondarySystemGroupedBackground))
                    )
                    .accessibilityIdentifier("calendar-event-title-field")

                    dateSection
                }
            }

            destinationSection

            TextField("Add Notes", text: $draft.notes, axis: .vertical)
                .font(.subheadline)
                .lineLimit(2...4)
                .textFieldStyle(.plain)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color(.secondarySystemGroupedBackground))
                )
                .accessibilityIdentifier("calendar-event-notes-field")

            if let saveErrorMessage {
                Label(saveErrorMessage, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.red)
                    .accessibilityIdentifier("calendar-event-save-error")
            }

            HStack(spacing: 10) {
                Button("Cancel", role: .cancel, action: onCancel)
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("calendar-event-cancel-button")

                Spacer(minLength: 0)

                Button("Save") {
                    attemptSave()
                }
                .buttonStyle(.borderedProminent)
                .disabled(!draft.canSave)
                .accessibilityIdentifier("calendar-event-save-button")
            }
            .padding(.top, 2)
        }
        .padding(16)
        .accessibilityIdentifier("calendar-event-creation-sheet")
        .onAppear {
            titleFocused = true
        }

        if isCompactSheet {
            NavigationStack {
                ScrollView {
                    content
                }
                .background(Color(.systemGroupedBackground))
                .navigationTitle(draft.kind == .due ? "New Due Item" : "New Event")
                .navigationBarTitleDisplayMode(.inline)
            }
        } else {
            ScrollView {
                content
            }
            .frame(width: 340)
            .frame(maxHeight: isPickingDestination ? 560 : 460)
            .fixedSize(horizontal: false, vertical: true)
            .background(Color(.systemGroupedBackground))
        }
    }

    // MARK: - Date & Time Section

    private var dateSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                withAnimation(.easeInOut(duration: 0.16)) {
                    isEditingDates.toggle()
                }
            } label: {
                HStack(spacing: 6) {
                    Text(draft.summaryDateText())
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(Color(.label))
                        .multilineTextAlignment(.leading)
                    Spacer(minLength: 4)
                    Image(systemName: isEditingDates ? "chevron.up" : "chevron.down")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("calendar-event-date-summary")

            if isEditingDates {
                Divider()

                if draft.kind == .due {
                    DatePicker(
                        "Due Date",
                        selection: Binding(
                            get: { draft.startDate },
                            set: { draft.setStartDate($0) }
                        ),
                        displayedComponents: [.date]
                    )
                    .font(.subheadline)
                } else {
                    Toggle("All-day", isOn: Binding(
                        get: { draft.isAllDay },
                        set: { draft.setAllDay($0) }
                    ))
                    .font(.subheadline)
                    .accessibilityIdentifier("calendar-event-all-day-toggle")

                    DatePicker(
                        "Starts",
                        selection: Binding(
                            get: { draft.startDate },
                            set: { draft.setStartDate($0) }
                        ),
                        displayedComponents: draft.isAllDay ? [.date] : [.date, .hourAndMinute]
                    )
                    .font(.subheadline)

                    DatePicker(
                        "Ends",
                        selection: Binding(
                            get: { draft.endDate },
                            set: { draft.setEndDate($0) }
                        ),
                        in: draft.startDate...,
                        displayedComponents: draft.isAllDay ? [.date] : [.date, .hourAndMinute]
                    )
                    .font(.subheadline)
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color(.secondarySystemGroupedBackground))
        )
    }

    // MARK: - Workspace Tree Destination Selector

    private var destinationSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                withAnimation(.easeInOut(duration: 0.16)) {
                    isPickingDestination.toggle()
                    if isPickingDestination {
                        destinationSearchFocused = true
                    } else {
                        destinationQuery = ""
                    }
                }
            } label: {
                HStack(spacing: 8) {
                    destinationIcon(for: selectedDestination)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(selectedDestination.displaySummary)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(Color(.label))
                            .lineLimit(1)
                        Text(draft.previewRelativePath())
                            .font(.caption2.monospaced())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color(.secondarySystemGroupedBackground))
                )
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Destination folder, \(selectedDestination.displaySummary)")
            .accessibilityIdentifier("calendar-event-destination-button")

            if isPickingDestination {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        TextField("Search tree or type path…", text: $destinationQuery)
                            .font(.subheadline)
                            .textFieldStyle(.plain)
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                            .focused($destinationSearchFocused)
                            .submitLabel(.done)
                            .onSubmit {
                                if let first = filteredDestinations.first {
                                    draft.destinationDirectory = first.directory
                                    withAnimation(.easeInOut(duration: 0.14)) {
                                        isPickingDestination = false
                                        destinationQuery = ""
                                    }
                                }
                            }
                            .accessibilityIdentifier("calendar-event-destination-search")
                        if !destinationQuery.isEmpty {
                            Button {
                                destinationQuery = ""
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(Color(.tertiarySystemGroupedBackground))
                    )

                    let matches = filteredDestinations
                    if matches.isEmpty {
                        Text("No matching locations")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .padding(.vertical, 8)
                            .frame(maxWidth: .infinity, alignment: .center)
                    } else {
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 2) {
                                ForEach(matches) { option in
                                    destinationRow(option: option, isSearching: !destinationQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                                }
                            }
                        }
                        .frame(maxHeight: 190)
                    }
                }
                .padding(8)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color(.secondarySystemGroupedBackground))
                )
            }
        }
    }

    private func destinationRow(option: CalendarDestinationOption, isSearching: Bool) -> some View {
        let isSelected = !option.isNewPath
            && option.directory.caseInsensitiveCompare(draft.destinationDirectory) == .orderedSame
        let indent = isSearching ? 0 : CGFloat(option.depth) * 14

        return Button {
            draft.destinationDirectory = option.directory
            withAnimation(.easeInOut(duration: 0.14)) {
                isPickingDestination = false
                destinationQuery = ""
            }
        } label: {
            HStack(spacing: 7) {
                if indent > 0 {
                    Color.clear.frame(width: indent, height: 1)
                }
                if option.isNewPath {
                    Image(systemName: "folder.badge.plus")
                        .font(.caption)
                        .foregroundStyle(Color.spitiAccent)
                        .frame(width: 16)
                } else {
                    destinationIcon(for: option)
                }

                VStack(alignment: .leading, spacing: 1) {
                    Text(option.isNewPath ? "Create in \(option.directory)/" : option.title)
                        .font(.subheadline)
                        .foregroundStyle(option.isNewPath ? Color.spitiAccent : Color(.label))
                        .lineLimit(1)
                    if isSearching, !option.isNewPath, let breadcrumb = option.breadcrumb {
                        Text(breadcrumb)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 4)

                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.spitiAccent)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(isSelected ? Color.spitiAccent.opacity(0.12) : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("calendar-destination-option-\(option.directory.isEmpty ? "home" : option.directory)")
    }

    @ViewBuilder
    private func destinationIcon(for option: CalendarDestinationOption) -> some View {
        if let emoji = option.icon, !emoji.isEmpty {
            Text(emoji)
                .font(.caption)
                .frame(width: 16)
        } else if option.directory.isEmpty {
            Image(systemName: "house")
                .font(.caption)
                .foregroundStyle(Color.spitiAccent)
                .frame(width: 16)
        } else if option.isDirectory {
            Image(systemName: "folder")
                .font(.caption)
                .foregroundStyle(Color.spitiAccent)
                .frame(width: 16)
        } else {
            Image(systemName: "doc.text")
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(width: 16)
        }
    }

    private func attemptSave() {
        saveErrorMessage = nil
        if isPickingDestination,
           !destinationQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           let topMatch = filteredDestinations.first {
            draft.destinationDirectory = topMatch.directory
            isPickingDestination = false
            destinationQuery = ""
        }
        if let error = onSave(draft) {
            saveErrorMessage = error
        }
    }
}
