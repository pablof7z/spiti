import SwiftUI

struct WorkspaceSearchView: View {
    @ObservedObject var store: WorkspaceStore
    @Binding var query: String
    @Binding var selectedTag: String?
    @Binding var pendingFocus: Bool
    var usesBottomSearchTabPlacement: Bool = false
    let onSelectPath: (String) -> Void
    let onOpenTodos: (() -> Void)?

    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var isSearchFieldPresented = false

    init(
        store: WorkspaceStore,
        query: Binding<String>,
        selectedTag: Binding<String?>,
        pendingFocus: Binding<Bool> = .constant(false),
        usesBottomSearchTabPlacement: Bool = false,
        onSelectPath: @escaping (String) -> Void,
        onOpenTodos: (() -> Void)? = nil
    ) {
        self.store = store
        self._query = query
        self._selectedTag = selectedTag
        self._pendingFocus = pendingFocus
        self.usesBottomSearchTabPlacement = usesBottomSearchTabPlacement
        self.onSelectPath = onSelectPath
        self.onOpenTodos = onOpenTodos
    }

    var body: some View {
        let _ = store.revisionTick
        let index = store.index
        let results = index.search(query: query, selectedTag: selectedTag, contactsOnly: false) {
            store.text(for: $0)
        }
        let hasActiveFilter = !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || selectedTag != nil

        List {
            if !hasActiveFilter, let onOpenTodos {
                let openCount = index.todos.totalOpenCount
                Section {
                    Button {
                        onOpenTodos()
                    } label: {
                        Group {
                            if typeSize.isAccessibilitySize {
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack(spacing: 10) {
                                        Image(systemName: "checklist")
                                            .font(.body)
                                            .foregroundStyle(Color.spitiAccent)
                                            .accessibilityHidden(true)
                                        Text("Todos")
                                            .font(.headline)
                                            .foregroundStyle(.primary)
                                            .fixedSize(horizontal: false, vertical: true)
                                    }
                                    Text("\(openCount) open")
                                        .font(.subheadline)
                                        .foregroundStyle(HighContrastTint.secondaryText)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            } else {
                                HStack(spacing: 12) {
                                    Image(systemName: "checklist")
                                        .font(.body)
                                        .foregroundStyle(Color.spitiAccent)
                                        .accessibilityHidden(true)
                                    Text("Todos")
                                        .font(.headline)
                                        .foregroundStyle(.primary)
                                        .fixedSize(horizontal: false, vertical: true)
                                    Spacer(minLength: 8)
                                    Text("\(openCount)")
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
                    .accessibilityIdentifier("search-quick-todos")
                }
            }

            if !index.allTags.isEmpty {
                Section {
                    TagFlowLayout(spacing: 8) {
                        ForEach(index.allTags) { tagSummary in
                            let isSelected = selectedTag == tagSummary.tag
                            Button {
                                withAnimation(.easeInOut(duration: 0.16)) {
                                    selectedTag = isSelected ? nil : tagSummary.tag
                                }
                            } label: {
                                Text("\(tagSummary.display) \(tagSummary.count)")
                                    .font(.subheadline.weight(isSelected ? .semibold : .regular))
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 8)
                                    .background(
                                        Capsule()
                                            .fill(isSelected ? HighContrastTint.accent : Color(.secondarySystemFill))
                                    )
                                    .foregroundStyle(isSelected ? Color.white : Color(.label))
                            }
                            .buttonStyle(.plain)
                            .frame(minHeight: 44)
                            .accessibilityLabel(tagSummary.display)
                            .accessibilityValue("\(tagSummary.count) \(tagSummary.count == 1 ? "entry" : "entries")")
                            .accessibilityAddTraits(isSelected ? .isSelected : [])
                            .accessibilityIdentifier("search-tag-\(tagSummary.tag)")
                        }
                    }
                    .padding(.vertical, 2)
                    .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
                } header: {
                    Text("Tags")
                        .foregroundStyle(HighContrastTint.secondaryText)
                }
            }

            if hasActiveFilter {
                Section {
                    if results.isEmpty {
                        ContentUnavailableView.search(text: selectedTag.map { "#\($0) \(query)".trimmingCharacters(in: .whitespaces) } ?? query)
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
            if selectedTag != nil {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        selectedTag = nil
                    } label: {
                        Label("Clear tag", systemImage: "xmark.circle")
                    }
                    .accessibilityIdentifier("search-clear-tag")
                }
            }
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
