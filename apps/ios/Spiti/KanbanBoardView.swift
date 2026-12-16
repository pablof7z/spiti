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
    var onCreateCard: ((KanbanColumn, String, String, Bool) -> Void)? = nil
    var supportsSplitOpen: Bool = false
    var columnValidationIssues: [String: String] = [:]
    var onToggleColumnFolded: ((String, Bool) -> Void)? = nil
    let onEditColumns: (() -> Void)?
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
                supportsSplitOpen: supportsSplitOpen,
                columnValidationIssues: columnValidationIssues,
                onToggleColumnFolded: onToggleColumnFolded,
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
                supportsSplitOpen: supportsSplitOpen,
                columnValidationIssues: columnValidationIssues,
                onToggleColumnFolded: onToggleColumnFolded,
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
            Text("Add a column to display cards on this board.")
        } actions: {
            if let onEditColumns {
                Button("Add Column", action: onEditColumns)
                    .buttonStyle(.borderedProminent)
                    .tint(Color.spitiAccent)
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
                    .tint(Color.spitiAccent)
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
    var onCreateCard: ((KanbanColumn, String, String, Bool) -> Void)? = nil
    var supportsSplitOpen: Bool = false
    var columnValidationIssues: [String: String] = [:]
    var onToggleColumnFolded: ((String, Bool) -> Void)? = nil
    @ViewBuilder let filterBar: () -> FilterBar

    @State private var expandedByBucketID: [String: Bool] = [:]
    @State private var lastDefaultStartsFolded: [String: Bool] = [:]
    @State private var expandedCardChildrenIDs: Set<String> = []
    @State private var composingColumnID: String? = nil
    @State private var activeIssueAlert: (title: String, message: String)? = nil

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
                let isExpanded = expandedByBucketID[bucket.id] ?? !bucket.startsFolded
                Section {
                    HStack(spacing: 8) {
                        Button {
                            let nextExpanded = !isExpanded
                            withAnimation(.snappy(duration: 0.2)) {
                                expandedByBucketID[bucket.id] = nextExpanded
                            }
                            onToggleColumnFolded?(bucket.id, !nextExpanded)
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                    .frame(width: 12)
                                    .accessibilityHidden(true)
                                Circle()
                                    .fill(bucket.color.swiftUIColor)
                                    .frame(width: 9, height: 9)
                                    .accessibilityHidden(true)
                                Text(bucket.title)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.primary)
                                Spacer(minLength: 4)
                                Text("\(bucket.cards.count)")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                    .monospacedDigit()
                            }
                            .frame(minHeight: 28)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("\(bucket.title), \(bucket.cards.count) cards, \(isExpanded ? "expanded" : "collapsed")")
                        .accessibilityHint(isExpanded ? "Collapse column" : "Expand column")
                        .accessibilityIdentifier("kanban-compact-toggle-\(bucket.id)")

                        if let issue = columnValidationIssues[bucket.id] {
                            Button {
                                activeIssueAlert = (bucket.title, issue)
                            } label: {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.orange)
                                    .frame(minWidth: 24, minHeight: 24)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .help(issue)
                            .accessibilityLabel("\(bucket.title) filter conflict")
                            .accessibilityIdentifier("kanban-column-conflict-\(bucket.id)")
                        } else if bucket.column != nil, onCreateCard != nil {
                            Button {
                                let wasCollapsed = !(expandedByBucketID[bucket.id] ?? !bucket.startsFolded)
                                expandedByBucketID[bucket.id] = true
                                if wasCollapsed {
                                    onToggleColumnFolded?(bucket.id, false)
                                }
                                composingColumnID = bucket.id
                            } label: {
                                Image(systemName: "plus")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                    .frame(minWidth: 24, minHeight: 24)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("New card in \(bucket.title)")
                            .accessibilityIdentifier("kanban-new-card-\(bucket.id)")
                        }
                    }

                    if isExpanded {
                        if let column = bucket.column, composingColumnID == bucket.id, let onCreateCard {
                            KanbanInlineCardComposer(
                                columnTitle: bucket.title,
                                accentColor: bucket.color.swiftUIColor,
                                supportsSplitOpen: supportsSplitOpen,
                                onSubmit: { title, description, openInSplit in
                                    composingColumnID = nil
                                    onCreateCard(column, title, description, openInSplit)
                                },
                                onCancel: {
                                    composingColumnID = nil
                                }
                            )
                        }
                        if bucket.cards.isEmpty && composingColumnID != bucket.id {
                            Text("No cards")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        } else {
                            ForEach(bucket.cards) { card in
                                KanbanCardView(
                                    entry: card.entry,
                                    currentColumnID: bucket.id,
                                    moveTargets: explicitColumns,
                                    isLocked: isNoteLocked(card.entry.path),
                                    assigneeLabel: assigneeLabel(card.entry),
                                    onOpen: { onOpenPage(card.entry.path) },
                                    onMove: { target in onMoveCard(card.entry.path, target) }
                                )

                                let isShowingAll = expandedCardChildrenIDs.contains(card.id)
                                let visibleChildren = isShowingAll
                                    ? card.children[...]
                                    : card.children.prefix(KanbanCardView.maxCollapsedChildCount)
                                let hiddenCount = max(0, card.children.count - KanbanCardView.maxCollapsedChildCount)

                                ForEach(visibleChildren) { child in
                                    KanbanChildRowView(
                                        child: child,
                                        parentPath: card.entry.path,
                                        isCompactIndented: true,
                                        onOpen: { onOpenPage(child.entry.path) }
                                    )
                                }

                                if hiddenCount > 0 {
                                    Button {
                                        withAnimation(.snappy(duration: 0.18)) {
                                            if isShowingAll {
                                                expandedCardChildrenIDs.remove(card.id)
                                            } else {
                                                expandedCardChildrenIDs.insert(card.id)
                                            }
                                        }
                                    } label: {
                                        Text(isShowingAll ? "Show less" : "Show \(hiddenCount) more")
                                            .font(.caption.weight(.medium))
                                            .foregroundStyle(.secondary)
                                            .padding(.leading, 12)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                            .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityIdentifier("kanban-card-children-toggle-\(card.entry.path)")
                                }
                            }
                        }
                    }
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
        .alert(
            activeIssueAlert?.title ?? "Column Conflict",
            isPresented: Binding(
                get: { activeIssueAlert != nil },
                set: { if !$0 { activeIssueAlert = nil } }
            )
        ) {
            Button("OK", role: .cancel) { activeIssueAlert = nil }
        } message: {
            Text(activeIssueAlert?.message ?? "")
        }
    }

    private func seedCompactExpansionIfNeeded() {
        guard !board.buckets.isEmpty else { return }
        var next: [String: Bool] = [:]
        var nextDefaults: [String: Bool] = [:]
        for bucket in board.buckets {
            nextDefaults[bucket.id] = bucket.startsFolded
            let defaultChanged = lastDefaultStartsFolded[bucket.id] != nil
                && lastDefaultStartsFolded[bucket.id] != bucket.startsFolded
            if defaultChanged {
                next[bucket.id] = !bucket.startsFolded
            } else if let existing = expandedByBucketID[bucket.id] {
                next[bucket.id] = existing
            } else {
                next[bucket.id] = !bucket.startsFolded
            }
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
    var onCreateCard: ((KanbanColumn, String, String, Bool) -> Void)? = nil
    var supportsSplitOpen: Bool = false
    var columnValidationIssues: [String: String] = [:]
    var onToggleColumnFolded: ((String, Bool) -> Void)? = nil
    @ViewBuilder let filterBar: () -> FilterBar

    @State private var foldedByBucketID: [String: Bool] = [:]
    @State private var lastDefaultStartsFolded: [String: Bool] = [:]
    @State private var expandedCardChildrenIDs: Set<String> = []
    @State private var targetedDropColumnID: String?
    @State private var composingColumnID: String? = nil
    @State private var activeIssueAlert: (title: String, message: String)? = nil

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
        .alert(
            activeIssueAlert?.title ?? "Column Conflict",
            isPresented: Binding(
                get: { activeIssueAlert != nil },
                set: { if !$0 { activeIssueAlert = nil } }
            )
        ) {
            Button("OK", role: .cancel) { activeIssueAlert = nil }
        } message: {
            Text(activeIssueAlert?.message ?? "")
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
            onToggleColumnFolded?(bucket.id, false)
        } label: {
            VStack(spacing: 12) {
                Circle()
                    .fill(bucket.color.swiftUIColor)
                    .frame(width: 10, height: 10)
                    .accessibilityHidden(true)

                Text("\(bucket.cards.count)")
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
        .accessibilityLabel("\(bucket.title), \(bucket.cards.count) cards, folded")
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

                Text("\(bucket.cards.count)")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(bucket.color.swiftUIColor)
                    .monospacedDigit()
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(bucket.color.swiftUIColor.opacity(0.14), in: Capsule())

                Spacer(minLength: 4)

                if let issue = columnValidationIssues[bucket.id] {
                    Button {
                        activeIssueAlert = (bucket.title, issue)
                    } label: {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.orange)
                            .frame(minWidth: 24, minHeight: 24)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(issue)
                    .accessibilityLabel("\(bucket.title) filter conflict")
                    .accessibilityIdentifier("kanban-column-conflict-\(bucket.id)")
                } else if bucket.column != nil, onCreateCard != nil {
                    Button {
                        withAnimation(.snappy(duration: 0.18)) {
                            composingColumnID = bucket.id
                        }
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
                    onToggleColumnFolded?(bucket.id, true)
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
                if let column = bucket.column, composingColumnID == bucket.id, let onCreateCard {
                    Section {
                        KanbanInlineCardComposer(
                            columnTitle: bucket.title,
                            accentColor: bucket.color.swiftUIColor,
                            supportsSplitOpen: supportsSplitOpen,
                            onSubmit: { title, description, openInSplit in
                                composingColumnID = nil
                                onCreateCard(column, title, description, openInSplit)
                            },
                            onCancel: {
                                composingColumnID = nil
                            }
                        )
                    }
                    .listRowBackground(Color(.secondarySystemGroupedBackground))
                }
                if bucket.cards.isEmpty && composingColumnID != bucket.id {
                    Text(bucket.isCatchAll ? "No untriaged cards" : "Drop a card here")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.vertical, 24)
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                } else {
                    ForEach(bucket.cards) { card in
                        Section {
                            KanbanCardView(
                                entry: card.entry,
                                currentColumnID: bucket.id,
                                moveTargets: explicitColumns,
                                isLocked: isNoteLocked(card.entry.path),
                                assigneeLabel: assigneeLabel(card.entry),
                                onOpen: { onOpenPage(card.entry.path) },
                                onMove: { target in onMoveCard(card.entry.path, target) }
                            )

                            let isShowingAll = expandedCardChildrenIDs.contains(card.id)
                            let visibleChildren = isShowingAll
                                ? card.children[...]
                                : card.children.prefix(KanbanCardView.maxCollapsedChildCount)
                            let hiddenCount = max(0, card.children.count - KanbanCardView.maxCollapsedChildCount)

                            ForEach(visibleChildren) { child in
                                KanbanChildRowView(
                                    child: child,
                                    parentPath: card.entry.path,
                                    isCompactIndented: false,
                                    onOpen: { onOpenPage(child.entry.path) }
                                )
                            }

                            if hiddenCount > 0 {
                                Button {
                                    withAnimation(.snappy(duration: 0.18)) {
                                        if isShowingAll {
                                            expandedCardChildrenIDs.remove(card.id)
                                        } else {
                                            expandedCardChildrenIDs.insert(card.id)
                                        }
                                    }
                                } label: {
                                    Text(isShowingAll ? "Show less" : "Show \(hiddenCount) more")
                                        .font(.caption.weight(.medium))
                                        .foregroundStyle(.secondary)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityIdentifier("kanban-card-children-toggle-\(card.entry.path)")
                            }
                        }
                        .listRowBackground(Color(.secondarySystemGroupedBackground))
                    }
                }
            }
            .listStyle(.insetGrouped)
            .listSectionSpacing(8)
            .contentMargins(.horizontal, 8, for: .scrollContent)
            .contentMargins(.vertical, 8, for: .scrollContent)
            .scrollContentBackground(.hidden)
        }
        .frame(width: 300)
        .frame(maxHeight: .infinity)
        .background(
            Color(.secondarySystemBackground),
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

private struct KanbanInlineCardComposer: View {
    let columnTitle: String
    let accentColor: Color
    let supportsSplitOpen: Bool
    let onSubmit: (_ title: String, _ description: String, _ openInSplit: Bool) -> Void
    let onCancel: () -> Void

    @State private var title: String = ""
    @State private var description: String = ""
    @FocusState private var focusedField: Field?

    private enum Field: Hashable {
        case title
        case description
    }

    private var canSubmit: Bool {
        !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !description.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("Card title", text: $title)
                .font(.subheadline.weight(.semibold))
                .textFieldStyle(.plain)
                .focused($focusedField, equals: .title)
                .submitLabel(.next)
                .onSubmit {
                    focusedField = .description
                }
                #if targetEnvironment(macCatalyst)
                .autocorrectionDisabled(true)
                #endif
                .accessibilityIdentifier("kanban-inline-composer-title")

            TextField("Description (optional)", text: $description, axis: .vertical)
                .font(.caption)
                .foregroundStyle(.secondary)
                .textFieldStyle(.plain)
                .lineLimit(2...6)
                .focused($focusedField, equals: .description)
                #if targetEnvironment(macCatalyst)
                .autocorrectionDisabled(true)
                #endif
                .accessibilityIdentifier("kanban-inline-composer-description")

            HStack(spacing: 8) {
                Button("Cancel", role: .cancel) {
                    onCancel()
                }
                .buttonStyle(.borderless)
                .controlSize(.small)
                .foregroundStyle(.secondary)
                .keyboardShortcut(.escape, modifiers: [])
                .accessibilityIdentifier("kanban-inline-composer-cancel")

                Spacer(minLength: 4)

                Button {
                    submit(openInSplit: true)
                } label: {
                    if supportsSplitOpen {
                        Label("Split", systemImage: "rectangle.split.2x1")
                    } else {
                        Label("Open", systemImage: "square.and.pencil")
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(!canSubmit)
                .keyboardShortcut(.return, modifiers: .command)
                .help(supportsSplitOpen ? "Save and open in split pane on right (⌘↩)" : "Save and open in editor (⌘↩)")
                .accessibilityIdentifier("kanban-inline-composer-split")

                Button("Add") {
                    submit(openInSplit: false)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .tint(accentColor)
                .disabled(!canSubmit)
                .accessibilityIdentifier("kanban-inline-composer-add")
            }
            .padding(.top, 2)
        }
        .padding(.vertical, 6)
        .onAppear {
            DispatchQueue.main.async {
                focusedField = .title
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("New card in \(columnTitle)")
        .accessibilityIdentifier("kanban-inline-composer")
    }

    private func submit(openInSplit: Bool) {
        guard canSubmit else { return }
        onSubmit(title, description, openInSplit)
    }
}
