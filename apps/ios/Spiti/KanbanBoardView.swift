import SwiftUI

/// Adaptive Fizzy-style Kanban board view.
/// - Wide screens (Mac / iPad): horizontal `ScrollView` with Fizzy-style folded vertical strips
///   and per-column native `SwiftUI.List` containers supporting drag-and-drop.
/// - Compact screens (iPhone): full-width native `SwiftUI.List` (`.insetGrouped`) with collapsible
///   `SwiftUI.Section(isExpanded:)` sections and one-tap "Move to…" actions.
struct KanbanBoardView<FilterBar: View>: View {
    let board: KanbanBoardResult
    let explicitColumns: [KanbanColumn]
    let editableTitle: SavedViewInlineTitle?
    let showsFilterBar: Bool
    let hasActiveFilters: Bool
    let isNoteLocked: (String) -> Bool
    let assigneeLabel: (WorkspaceEntrySummary) -> String?
    let onOpenPage: (String) -> Void
    let onMoveCard: (String, KanbanColumn) -> Void
    var onCreateCard: ((KanbanColumn) -> Void)? = nil
    let onEditColumns: (() -> Void)?
    let onEnableMaybeColumn: (() -> Void)?
    let onEditFilters: (() -> Void)?
    @ViewBuilder let filterBar: () -> FilterBar

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    var body: some View {
        if board.buckets.isEmpty {
            emptyStateContainer {
                zeroColumnsEmptyView
            }
        } else if board.totalVisibleCount == 0 {
            emptyStateContainer {
                zeroMatchingNotesEmptyView
            }
        } else if horizontalSizeClass == .compact {
            KanbanCompactBoardView(
                board: board,
                explicitColumns: explicitColumns,
                editableTitle: editableTitle,
                showsFilterBar: showsFilterBar,
                isNoteLocked: isNoteLocked,
                assigneeLabel: assigneeLabel,
                onOpenPage: onOpenPage,
                onMoveCard: onMoveCard,
                onCreateCard: onCreateCard,
                filterBar: filterBar
            )
        } else {
            KanbanWideBoardView(
                board: board,
                explicitColumns: explicitColumns,
                editableTitle: editableTitle,
                showsFilterBar: showsFilterBar,
                isNoteLocked: isNoteLocked,
                assigneeLabel: assigneeLabel,
                onOpenPage: onOpenPage,
                onMoveCard: onMoveCard,
                onCreateCard: onCreateCard,
                filterBar: filterBar
            )
        }
    }

    private func emptyStateContainer<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if let editableTitle {
                editableTitle
                    .padding(.horizontal, 20)
                    .padding(.top, 4)
                    .padding(.bottom, 6)
            }
            if showsFilterBar {
                filterBar()
                    .padding(.horizontal, 20)
                    .padding(.bottom, 8)
            }
            content()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var zeroColumnsEmptyView: some View {
        ContentUnavailableView {
            Label("No Columns Configured", systemImage: "rectangle.split.3x1")
        } description: {
            Text("Add a column or show the \"Maybe?\" catch-all column to display cards on this board.")
        } actions: {
            if let onEditColumns {
                Button("Add Column", action: onEditColumns)
                    .buttonStyle(.borderedProminent)
            }
            if let onEnableMaybeColumn {
                Button("Show \"Maybe?\" Column", action: onEnableMaybeColumn)
                    .buttonStyle(.bordered)
            }
        }
        .accessibilityIdentifier("kanban-empty-no-columns")
    }

    private var zeroMatchingNotesEmptyView: some View {
        ContentUnavailableView {
            Label("No Matching Notes", systemImage: "rectangle.split.3x1")
        } description: {
            Text(hasActiveFilters
                ? "No notes match this board's current filters or search."
                : "Notes matching this view's criteria will appear here as cards.")
        } actions: {
            if let onEditFilters {
                Button("Adjust Filters", action: onEditFilters)
                    .buttonStyle(.borderedProminent)
            }
            if let onEditColumns {
                Button("Edit Columns", action: onEditColumns)
                    .buttonStyle(.bordered)
            }
        }
        .accessibilityIdentifier("kanban-empty-no-notes")
    }
}

/// Compact iPhone Kanban layout backed by a real `SwiftUI.List` (`.insetGrouped`) with native
/// collapsible `SwiftUI.Section(isExpanded:)` headers.
struct KanbanCompactBoardView<FilterBar: View>: View {
    let board: KanbanBoardResult
    let explicitColumns: [KanbanColumn]
    let editableTitle: SavedViewInlineTitle?
    let showsFilterBar: Bool
    let isNoteLocked: (String) -> Bool
    let assigneeLabel: (WorkspaceEntrySummary) -> String?
    let onOpenPage: (String) -> Void
    let onMoveCard: (String, KanbanColumn) -> Void
    var onCreateCard: ((KanbanColumn) -> Void)? = nil
    @ViewBuilder let filterBar: () -> FilterBar

    @State private var expandedByBucketID: [String: Bool] = [:]
    @State private var lastDefaultStartsFolded: [String: Bool] = [:]

    var body: some View {
        List {
            if editableTitle != nil || showsFilterBar {
                Section {
                    if let editableTitle {
                        editableTitle
                            .listRowInsets(EdgeInsets(top: 4, leading: 4, bottom: 4, trailing: 4))
                            .listRowBackground(Color.clear)
                    }
                    if showsFilterBar {
                        filterBar()
                            .listRowInsets(EdgeInsets(top: 4, leading: 4, bottom: 4, trailing: 4))
                            .listRowBackground(Color.clear)
                    }
                }
            }

            ForEach(board.buckets) { bucket in
                Section(isExpanded: expansionBinding(for: bucket)) {
                    if bucket.entries.isEmpty {
                        Text("No cards")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(bucket.entries) { entry in
                            KanbanCardView(
                                entry: entry,
                                currentColumnID: bucket.id,
                                moveTargets: explicitColumns,
                                isLocked: isNoteLocked(entry.path),
                                assigneeLabel: assigneeLabel(entry),
                                onOpen: { onOpenPage(entry.path) },
                                onMove: { target in onMoveCard(entry.path, target) }
                            )
                        }
                    }
                } header: {
                    HStack(spacing: 8) {
                        Circle()
                            .fill(bucket.color.swiftUIColor)
                            .frame(width: 9, height: 9)
                            .accessibilityHidden(true)
                        Text(bucket.title)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                        Spacer()
                        Text("\(bucket.entries.count)")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                    .accessibilityIdentifier("kanban-compact-section-\(bucket.id)")
                }
            }
        }
        .listStyle(.insetGrouped)
        .onAppear {
            seedCompactExpansionIfNeeded()
        }
        .onChange(of: board.buckets.map { "\($0.id):\($0.startsFolded)" }) { _, _ in
            seedCompactExpansionIfNeeded()
        }
    }

    private func expansionBinding(for bucket: KanbanColumnBucket) -> Binding<Bool> {
        Binding(
            get: { expandedByBucketID[bucket.id] ?? !bucket.startsFolded },
            set: { expandedByBucketID[bucket.id] = $0 }
        )
    }

    private func seedCompactExpansionIfNeeded() {
        guard !board.buckets.isEmpty else { return }
        let isInitialSeed = expandedByBucketID.isEmpty

        var expandedOne = false
        var next: [String: Bool] = [:]
        var nextDefaults: [String: Bool] = [:]
        for bucket in board.buckets {
            nextDefaults[bucket.id] = bucket.startsFolded
            let defaultChanged = lastDefaultStartsFolded[bucket.id] != nil
                && lastDefaultStartsFolded[bucket.id] != bucket.startsFolded
            if defaultChanged {
                next[bucket.id] = !bucket.startsFolded
                if !bucket.startsFolded { expandedOne = true }
            } else if let existing = expandedByBucketID[bucket.id] {
                next[bucket.id] = existing
                if existing { expandedOne = true }
            } else if isInitialSeed && !expandedOne && !bucket.startsFolded {
                next[bucket.id] = true
                expandedOne = true
            } else if !isInitialSeed {
                next[bucket.id] = !bucket.startsFolded
                if !bucket.startsFolded { expandedOne = true }
            } else {
                next[bucket.id] = false
            }
        }
        if isInitialSeed && !expandedOne, let first = board.buckets.first {
            next[first.id] = true
        }
        expandedByBucketID = next
        lastDefaultStartsFolded = nextDefaults
    }
}

/// Regular-width Mac/iPad Kanban layout with a horizontal `ScrollView`, Fizzy-style folded
/// vertical strips (`Button`), and expanded columns backed by real `SwiftUI.List` containers.
struct KanbanWideBoardView<FilterBar: View>: View {
    let board: KanbanBoardResult
    let explicitColumns: [KanbanColumn]
    let editableTitle: SavedViewInlineTitle?
    let showsFilterBar: Bool
    let isNoteLocked: (String) -> Bool
    let assigneeLabel: (WorkspaceEntrySummary) -> String?
    let onOpenPage: (String) -> Void
    let onMoveCard: (String, KanbanColumn) -> Void
    var onCreateCard: ((KanbanColumn) -> Void)? = nil
    @ViewBuilder let filterBar: () -> FilterBar

    @State private var foldedByBucketID: [String: Bool] = [:]
    @State private var lastDefaultStartsFolded: [String: Bool] = [:]
    @State private var targetedDropColumnID: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let editableTitle {
                editableTitle
                    .padding(.horizontal, 20)
                    .padding(.top, 4)
                    .padding(.bottom, 6)
            }
            if showsFilterBar {
                filterBar()
                    .padding(.horizontal, 20)
                    .padding(.bottom, 8)
            }

            ScrollView(.horizontal) {
                HStack(alignment: .top, spacing: 12) {
                    ForEach(board.buckets) { bucket in
                        if isFolded(bucket) {
                            foldedColumnStrip(for: bucket)
                        } else {
                            expandedColumnView(for: bucket)
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .frame(maxHeight: .infinity, alignment: .topLeading)
            }
        }
        .onAppear {
            syncFoldedDefaults()
        }
        .onChange(of: board.buckets.map { "\($0.id):\($0.startsFolded)" }) { _, _ in
            syncFoldedDefaults()
        }
    }

    private func isFolded(_ bucket: KanbanColumnBucket) -> Bool {
        foldedByBucketID[bucket.id] ?? bucket.startsFolded
    }

    private func syncFoldedDefaults() {
        var next = foldedByBucketID
        var nextDefaults: [String: Bool] = [:]
        let validIDs = Set(board.buckets.map(\.id))
        next = next.filter { validIDs.contains($0.key) }
        for bucket in board.buckets {
            nextDefaults[bucket.id] = bucket.startsFolded
            let defaultChanged = lastDefaultStartsFolded[bucket.id] != nil
                && lastDefaultStartsFolded[bucket.id] != bucket.startsFolded
            if next[bucket.id] == nil || defaultChanged {
                next[bucket.id] = bucket.startsFolded
            }
        }
        foldedByBucketID = next
        lastDefaultStartsFolded = nextDefaults
    }

    @ViewBuilder
    private func foldedColumnStrip(for bucket: KanbanColumnBucket) -> some View {
        let isTargeted = targetedDropColumnID == bucket.id
        Button {
            withAnimation(.snappy(duration: 0.2)) {
                foldedByBucketID[bucket.id] = false
            }
        } label: {
            VStack(spacing: 12) {
                Circle()
                    .fill(bucket.color.swiftUIColor)
                    .frame(width: 10, height: 10)
                    .accessibilityHidden(true)

                Text("\(bucket.entries.count)")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(bucket.color.swiftUIColor)
                    .monospacedDigit()
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(bucket.color.swiftUIColor.opacity(0.15), in: Capsule())

                Text(bucket.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(width: 140, alignment: .trailing)
                    .rotationEffect(.degrees(-90))
                    .frame(width: 24, height: 140)
                    .clipped()

                Spacer(minLength: 0)
            }
            .padding(.vertical, 14)
            .frame(width: 48)
            .frame(maxHeight: .infinity)
            .background(
                bucket.color.swiftUIColor.opacity(isTargeted ? 0.22 : 0.09),
                in: RoundedRectangle(cornerRadius: 14, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(
                        isTargeted ? bucket.color.swiftUIColor : bucket.color.swiftUIColor.opacity(0.28),
                        lineWidth: isTargeted ? 2 : 1
                    )
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(bucket.title), \(bucket.entries.count) cards, folded")
        .accessibilityHint("Expand column")
        .accessibilityIdentifier("kanban-folded-strip-\(bucket.id)")
        .modifier(KanbanDropModifier(
            column: bucket.column,
            isTargeted: Binding(
                get: { targetedDropColumnID == bucket.id },
                set: { active in
                    if active {
                        targetedDropColumnID = bucket.id
                    } else if targetedDropColumnID == bucket.id {
                        targetedDropColumnID = nil
                    }
                }
            ),
            onDropPath: { path, target in onMoveCard(path, target) }
        ))
    }

    @ViewBuilder
    private func expandedColumnView(for bucket: KanbanColumnBucket) -> some View {
        let isTargeted = targetedDropColumnID == bucket.id
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Circle()
                    .fill(bucket.color.swiftUIColor)
                    .frame(width: 10, height: 10)
                    .accessibilityHidden(true)

                Text(bucket.title)
                    .font(.headline)
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                Text("\(bucket.entries.count)")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(bucket.color.swiftUIColor)
                    .monospacedDigit()
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(bucket.color.swiftUIColor.opacity(0.14), in: Capsule())

                Spacer(minLength: 4)

                if let column = bucket.column, let onCreateCard {
                    Button {
                        onCreateCard(column)
                    } label: {
                        Image(systemName: "plus")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .frame(minWidth: 24, minHeight: 24)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .tint(.secondary)
                    .accessibilityLabel("New card in \(bucket.title)")
                    .accessibilityIdentifier("kanban-new-card-\(bucket.id)")
                }

                Button {
                    withAnimation(.snappy(duration: 0.2)) {
                        foldedByBucketID[bucket.id] = true
                    }
                } label: {
                    Image(systemName: "arrow.right.to.line.compact")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(minWidth: 24, minHeight: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .tint(.secondary)
                .accessibilityLabel("Fold \(bucket.title)")
                .accessibilityIdentifier("kanban-fold-button-\(bucket.id)")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)

            Divider()

            List {
                if bucket.entries.isEmpty {
                    Text(bucket.isCatchAll ? "No untriaged cards" : "Drop a card here")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.vertical, 24)
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                } else {
                    ForEach(bucket.entries) { entry in
                        KanbanCardView(
                            entry: entry,
                            currentColumnID: bucket.id,
                            moveTargets: explicitColumns,
                            isLocked: isNoteLocked(entry.path),
                            assigneeLabel: assigneeLabel(entry),
                            onOpen: { onOpenPage(entry.path) },
                            onMove: { target in onMoveCard(entry.path, target) }
                        )
                        .listRowBackground(Color(.secondarySystemGroupedBackground))
                    }
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
        }
        .frame(width: 300)
        .frame(maxHeight: .infinity)
        .background(
            Color(.tertiarySystemGroupedBackground),
            in: RoundedRectangle(cornerRadius: 14, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(
                    isTargeted ? bucket.color.swiftUIColor : Color(.separator).opacity(0.35),
                    lineWidth: isTargeted ? 2 : 0.5
                )
        )
        .accessibilityIdentifier("kanban-expanded-column-\(bucket.id)")
        .modifier(KanbanDropModifier(
            column: bucket.column,
            isTargeted: Binding(
                get: { targetedDropColumnID == bucket.id },
                set: { active in
                    if active {
                        targetedDropColumnID = bucket.id
                    } else if targetedDropColumnID == bucket.id {
                        targetedDropColumnID = nil
                    }
                }
            ),
            onDropPath: { path, target in onMoveCard(path, target) }
        ))
    }
}

private struct KanbanDropModifier: ViewModifier {
    let column: KanbanColumn?
    @Binding var isTargeted: Bool
    let onDropPath: (String, KanbanColumn) -> Void

    func body(content: Content) -> some View {
        if let column, !column.rules.isEmpty {
            content.dropDestination(for: String.self) { items, _ in
                guard let path = items.first, !path.isEmpty else { return false }
                onDropPath(path, column)
                return true
            } isTargeted: { targeted in
                isTargeted = targeted
            }
        } else {
            content
        }
    }
}
