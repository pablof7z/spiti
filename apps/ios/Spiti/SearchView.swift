import SwiftUI

struct WorkspaceSearchView: View {
    @ObservedObject var store: WorkspaceStore
    @Binding var query: String
    @Binding var selectedTags: Set<String>
    @Binding var pendingFocus: Bool
    var usesBottomSearchTabPlacement: Bool = false
    let onSelectPath: (String) -> Void
    let onOpenCalendar: (() -> Void)?
    let onOpenTodos: (() -> Void)?

    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var isSearchFieldPresented = false
    @State private var showingTagFilter = false

    init(
        store: WorkspaceStore,
        query: Binding<String>,
        selectedTags: Binding<Set<String>>,
        pendingFocus: Binding<Bool> = .constant(false),
        usesBottomSearchTabPlacement: Bool = false,
        onSelectPath: @escaping (String) -> Void,
        onOpenCalendar: (() -> Void)? = nil,
        onOpenTodos: (() -> Void)? = nil
    ) {
        self.store = store
        self._query = query
        self._selectedTags = selectedTags
        self._pendingFocus = pendingFocus
        self.usesBottomSearchTabPlacement = usesBottomSearchTabPlacement
        self.onSelectPath = onSelectPath
        self.onOpenCalendar = onOpenCalendar
        self.onOpenTodos = onOpenTodos
    }

    var body: some View {
        let _ = store.revisionTick
        let index = store.index
        let results = index.search(query: query, selectedTags: selectedTags, contactsOnly: false) {
            store.text(for: $0)
        }
        let hasActiveFilter = !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !selectedTags.isEmpty
        let sortedSelectedTags = selectedTags.sorted()

        List {
            if !sortedSelectedTags.isEmpty {
                Section {
                    EmptyView()
                } header: {
                    TagFlowLayout(spacing: 8) {
                        ForEach(sortedSelectedTags, id: \.self) { tag in
                            ActiveFilterChip(
                                title: "#\(tag)",
                                accessibilityID: "search-active-tag-\(tag)"
                            ) {
                                selectedTags.remove(tag)
                            }
                        }

                        Button {
                            selectedTags.removeAll()
                        } label: {
                            Text("Clear")
                                .font(.footnote.weight(.medium))
                                .foregroundStyle(HighContrastTint.accent)
                                .frame(minWidth: 44, minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Clear tag filters")
                        .accessibilityIdentifier("search-active-clear")
                    }
                    .textCase(nil)
                    .padding(.vertical, 2)
                }
            }

            if !hasActiveFilter, (onOpenCalendar != nil || onOpenTodos != nil) {
                Section {
                    if let onOpenCalendar {
                        let scheduledCount = index.calendar.totalItemCount
                        quickViewShortcutRow(
                            title: "Calendar",
                            systemImage: "calendar",
                            count: scheduledCount,
                            accessibilityCountSuffix: "scheduled",
                            accessibilityID: "search-quick-calendar",
                            action: onOpenCalendar
                        )
                    }
                    if let onOpenTodos {
                        let openCount = index.todos.totalOpenCount
                        quickViewShortcutRow(
                            title: "Todos",
                            systemImage: "checklist",
                            count: openCount,
                            accessibilityCountSuffix: "open",
                            accessibilityID: "search-quick-todos",
                            action: onOpenTodos
                        )
                    }
                }
            }

            if hasActiveFilter {
                Section {
                    if results.isEmpty {
                        let tagPrefix = sortedSelectedTags.map { "#\($0)" }.joined(separator: " ")
                        let searchSummary = [tagPrefix, query]
                            .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
                            .joined(separator: " ")
                        ContentUnavailableView.search(text: searchSummary)
                            .listRowBackground(Color.clear)
                    } else {
                        ForEach(results) { entry in
                            Button {
                                onSelectPath(entry.path)
                            } label: {
                                WorkspaceEntryRow(entry: entry)
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("search-result-\(entry.path)")
                        }
                    }
                } header: {
                    Text(results.isEmpty ? "Results" : "Results (\(results.count))")
                        .foregroundStyle(HighContrastTint.secondaryText)
                }
            } else {
                Section {
                    ForEach(index.recentItems(limit: 12)) { entry in
                        Button {
                            onSelectPath(entry.path)
                        } label: {
                            WorkspaceEntryRow(entry: entry)
                        }
                        .buttonStyle(.plain)
                    }
                } header: {
                    Text("Recent")
                        .foregroundStyle(HighContrastTint.secondaryText)
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Search")
        .modifier(SearchTitleAndFieldModifier(
            query: $query,
            isSearchFieldPresented: $isSearchFieldPresented,
            usesBottomSearchTabPlacement: usesBottomSearchTabPlacement
        ))
        .toolbar {
            if !index.allTags.isEmpty || !selectedTags.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showingTagFilter = true
                    } label: {
                        Label(
                            "Filter",
                            systemImage: selectedTags.isEmpty
                                ? "line.3.horizontal.decrease.circle"
                                : "line.3.horizontal.decrease.circle.fill"
                        )
                    }
                    .tint(selectedTags.isEmpty ? nil : HighContrastTint.accent)
                    .accessibilityValue(selectedTags.isEmpty ? "None" : "\(selectedTags.count) selected")
                    .accessibilityIdentifier("search-filter-button")
                }
            }
        }
        .sheet(isPresented: $showingTagFilter) {
            TagFilterSheet(
                title: "Filter by Tags",
                tags: index.allTags,
                selectedTags: $selectedTags,
                tagAccessibilityIDPrefix: "search-tag-",
                clearAccessibilityID: "search-filter-clear"
            )
        }
        .onAppear {
            if pendingFocus {
                pendingFocus = false
                isSearchFieldPresented = true
            }
        }
        .onChange(of: pendingFocus) { _, shouldFocus in
            if shouldFocus {
                pendingFocus = false
                isSearchFieldPresented = true
            }
        }
    }

    private func quickViewShortcutRow(
        title: String,
        systemImage: String,
        count: Int,
        accessibilityCountSuffix: String,
        accessibilityID: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Group {
                if typeSize.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 10) {
                            Image(systemName: systemImage)
                                .font(.body)
                                .foregroundStyle(Color.spitiAccent)
                                .accessibilityHidden(true)
                            Text(title)
                                .font(.headline)
                                .foregroundStyle(.primary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Text("\(count) \(accessibilityCountSuffix)")
                            .font(.subheadline)
                            .foregroundStyle(HighContrastTint.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                } else {
                    HStack(spacing: 12) {
                        Image(systemName: systemImage)
                            .font(.body)
                            .foregroundStyle(Color.spitiAccent)
                            .accessibilityHidden(true)
                        Text(title)
                            .font(.headline)
                            .foregroundStyle(.primary)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 8)
                        Text("\(count)")
                            .font(.subheadline)
                            .foregroundStyle(HighContrastTint.secondaryText)
                            .fixedSize(horizontal: true, vertical: true)
                    }
                }
            }
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(accessibilityID)
    }
}

struct TagCheckboxRow: View {
    let tagSummary: WorkspaceTagSummary
    let isSelected: Bool
    let accessibilityID: String
    let onToggle: () -> Void

    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        Button(action: onToggle) {
            Group {
                if typeSize.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            checkboxImage
                            Text(tagSummary.display)
                                .font(.body.weight(isSelected ? .semibold : .regular))
                                .foregroundStyle(.primary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Text("\(tagSummary.count) \(tagSummary.count == 1 ? "item" : "items")")
                            .font(.subheadline)
                            .foregroundStyle(HighContrastTint.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                } else {
                    HStack(spacing: 12) {
                        checkboxImage
                        Text(tagSummary.display)
                            .font(.body.weight(isSelected ? .semibold : .regular))
                            .foregroundStyle(.primary)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 8)
                        Text("\(tagSummary.count)")
                            .font(.subheadline)
                            .monospacedDigit()
                            .foregroundStyle(HighContrastTint.secondaryText)
                            .fixedSize(horizontal: true, vertical: true)
                    }
                }
            }
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(tagSummary.display)
        .accessibilityValue("\(isSelected ? "Selected" : "Not selected"), \(tagSummary.count) \(tagSummary.count == 1 ? "item" : "items")")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier(accessibilityID)
    }

    private var checkboxImage: some View {
        Image(systemName: isSelected ? "checkmark.square.fill" : "square")
            .font(.title3)
            .foregroundStyle(isSelected ? HighContrastTint.accent : HighContrastTint.secondaryText)
            .accessibilityHidden(true)
    }
}

struct TagFilterSheet: View {
    let title: String
    let tags: [WorkspaceTagSummary]
    @Binding var selectedTags: Set<String>
    let tagAccessibilityIDPrefix: String
    let clearAccessibilityID: String

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                if tags.isEmpty {
                    ContentUnavailableView(
                        "No Tags",
                        systemImage: "tag",
                        description: Text("Add #tags to filter items here.")
                    )
                } else {
                    List {
                        Section {
                            ForEach(tags) { tagSummary in
                                let isSelected = selectedTags.contains(tagSummary.tag)
                                TagCheckboxRow(
                                    tagSummary: tagSummary,
                                    isSelected: isSelected,
                                    accessibilityID: "\(tagAccessibilityIDPrefix)\(tagSummary.tag)"
                                ) {
                                    if isSelected {
                                        selectedTags.remove(tagSummary.tag)
                                    } else {
                                        selectedTags.insert(tagSummary.tag)
                                    }
                                }
                            }
                        }
                    }
                    .listStyle(.insetGrouped)
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Clear") {
                        selectedTags.removeAll()
                    }
                    .disabled(selectedTags.isEmpty)
                    .accessibilityIdentifier(clearAccessibilityID)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        dismiss()
                    }
                    .fontWeight(.semibold)
                    .accessibilityIdentifier("filter-sheet-done")
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}

struct ActiveFilterChip: View {
    let title: String
    let accessibilityID: String
    let onRemove: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button {
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.16)) {
                onRemove()
            }
        } label: {
            HStack(spacing: 4) {
                Text(title)
                Image(systemName: "xmark")
                    .font(.caption2.weight(.bold))
            }
            .font(.footnote.weight(.semibold))
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Capsule().fill(HighContrastTint.accent))
            .foregroundStyle(Color.white)
        }
        .buttonStyle(.borderless)
        .frame(minHeight: 44)
        .contentShape(Capsule())
        .accessibilityLabel("Remove \(title) filter")
        .accessibilityIdentifier(accessibilityID)
    }
}

private struct SearchTitleAndFieldModifier: ViewModifier {
    @Binding var query: String
    @Binding var isSearchFieldPresented: Bool
    let usesBottomSearchTabPlacement: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if usesBottomSearchTabPlacement {
            content
                .searchable(
                    text: $query,
                    isPresented: $isSearchFieldPresented,
                    placement: .automatic,
                    prompt: "Notes, contacts, or #tags"
                )
        } else {
            content
                .navigationBarTitleDisplayMode(.inline)
                .searchable(
                    text: $query,
                    isPresented: $isSearchFieldPresented,
                    placement: .navigationBarDrawer(displayMode: .always),
                    prompt: "Notes, contacts, or #tags"
                )
        }
    }
}

struct WorkspaceEntryRow: View {
    let entry: WorkspaceEntrySummary
    var showRelativeDate: Bool = true
    var showsDueBadge: Bool = true
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        leadingIcon
                        Text(entry.title)
                            .font(.body.weight(.semibold))
                            .foregroundStyle(.primary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if showRelativeDate && entry.updatedAt > .distantPast {
                        Text(Self.relativeTimestamp(for: entry.updatedAt))
                            .font(.caption)
                            .foregroundStyle(HighContrastTint.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            } else {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    leadingIcon
                    Text(entry.title)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    if showRelativeDate && entry.updatedAt > .distantPast {
                        Text(Self.relativeTimestamp(for: entry.updatedAt))
                            .font(.caption)
                            .foregroundStyle(HighContrastTint.secondaryText)
                            .fixedSize(horizontal: true, vertical: true)
                    }
                }
            }

            if let subtitle = primarySubtitle {
                Text(subtitle)
                    .font(.subheadline)
                    .foregroundStyle(HighContrastTint.secondaryText)
                    .lineLimit(typeSize >= .xLarge ? nil : 3)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if showsDueBadge || !entry.tags.isEmpty || entry.directoryLabel != nil {
                VStack(alignment: .leading, spacing: 4) {
                    if showsDueBadge, let due = entry.dueLabel() {
                        HStack(spacing: 4) {
                            Image(systemName: due.isOverdue ? "exclamationmark.circle.fill" : "calendar")
                            Text(due.text)
                        }
                        .font(.caption.weight(.medium))
                        .foregroundStyle(due.isOverdue ? HighContrastTint.overdueText : (due.isToday ? HighContrastTint.todayText : HighContrastTint.linkText))
                        .fixedSize(horizontal: false, vertical: true)
                    }
                    if let dir = entry.directoryLabel, !entry.isContact {
                        Text(dir)
                            .font(.caption)
                            .foregroundStyle(HighContrastTint.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if !entry.tags.isEmpty {
                        Text(entry.tags.prefix(3).map { "#\($0)" }.joined(separator: " "))
                            .font(.caption.weight(.medium))
                            .foregroundStyle(Color(MarkdownPresentation.hashtagColor))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private var leadingIcon: some View {
        if let icon = entry.icon {
            Text(icon).accessibilityHidden(true)
        } else if entry.isContact {
            Image(systemName: "person.crop.circle.fill")
                .font(.subheadline)
                .foregroundStyle(Color(CollaboratorColor.forName(entry.title)))
                .accessibilityHidden(true)
        }
    }

    private var primarySubtitle: String? {
        if entry.isContact {
            let parts = [entry.role, entry.phone, entry.email].compactMap { value -> String? in
                guard let value, !value.isEmpty else { return nil }
                return value
            }
            if !parts.isEmpty {
                return parts.joined(separator: " · ")
            }
        }
        return entry.preview
    }

    static func relativeTimestamp(for date: Date, now: Date = Date()) -> String {
        let interval = now.timeIntervalSince(date)
        if interval < 60 { return "Just now" }
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .abbreviated
        return formatter.localizedString(for: date, relativeTo: now)
    }
}

struct TagFlowLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? 320
        let itemProposal = ProposedViewSize(width: maxWidth, height: nil)
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(itemProposal)
            let width = min(size.width, maxWidth)
            if x > 0 && x + width > maxWidth {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            x += width + spacing
            rowHeight = max(rowHeight, size.height)
        }
        return CGSize(width: maxWidth, height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let maxWidth = bounds.width
        let itemProposal = ProposedViewSize(width: maxWidth, height: nil)
        var x = bounds.minX
        var y = bounds.minY
        var rowHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(itemProposal)
            let width = min(size.width, maxWidth)
            if x > bounds.minX && x + width > bounds.maxX {
                x = bounds.minX
                y += rowHeight + spacing
                rowHeight = 0
            }
            subview.place(
                at: CGPoint(x: x, y: y),
                proposal: ProposedViewSize(width: width, height: size.height)
            )
            x += width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}
