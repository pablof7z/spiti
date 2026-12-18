import SwiftUI

struct KanbanColumnIssueAlert: Equatable {
    let title: String
    let message: String
}

struct KanbanBoardInteractionState {
    var foldedByBucketID: [String: Bool] = [:]
    var lastDefaultStartsFolded: [String: Bool] = [:]
    var expandedCardChildrenIDs: Set<String> = []
    var composingColumnID: String? = nil
    var activeIssueAlert: KanbanColumnIssueAlert? = nil

    func isFolded(_ bucket: KanbanColumnBucket) -> Bool {
        foldedByBucketID[bucket.id] ?? bucket.startsFolded
    }

    mutating func syncDefaults(for buckets: [KanbanColumnBucket]) {
        guard !buckets.isEmpty else { return }
        let validIDs = Set(buckets.map(\.id))
        var next = foldedByBucketID.filter { validIDs.contains($0.key) }
        var nextDefaults: [String: Bool] = [:]
        for bucket in buckets {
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
}

/// Adaptive Fizzy-style Kanban board view.
/// - Wide screens (Mac / iPad): horizontal `ScrollView` with Fizzy-style folded vertical strips
///   and per-column native `SwiftUI.List` containers supporting drag-and-drop.
/// - Compact screens (iPhone): full-width native `SwiftUI.List` (`.insetGrouped`) with collapsible
///   `SwiftUI.Section` headers and one-tap "Move to…" actions.
/// Encodes/decodes column-reorder drag payloads as prefixed strings so each Kanban column can use
/// a single `.dropDestination(for: String.self)` handler for both card moves and column reorders.
enum KanbanColumnDragPayload {
    static let prefix = "spiti-kanban-column://"

    static func encode(columnID: String) -> String {
        prefix + columnID
    }

    static func decode(_ raw: String) -> String? {
        guard raw.hasPrefix(prefix) else { return nil }
        let id = String(raw.dropFirst(prefix.count))
        return id.isEmpty ? nil : id
    }
}

struct KanbanBoardView<FilterBar: View>: View {
    let board: KanbanBoardResult
    let explicitColumns: [KanbanColumn]
    let editableTitle: ViewInlineTitle?
    let showsFilterBar: Bool
    let hasActiveFilters: Bool
    let assigneeLabel: (WorkspaceEntrySummary) -> String?
    let onOpenPage: (String) -> Void
    let onMoveCard: (String, KanbanColumn) -> Void
    var onCreateCard: ((KanbanColumn, String, String, Bool) -> Void)? = nil
    var supportsSplitOpen: Bool = false
    var columnValidationIssues: [String: String] = [:]
    var onToggleColumnFolded: ((String, Bool) -> Void)? = nil
    var onEditColumn: ((String) -> Void)? = nil
    var onReorderColumns: ((String, String) -> Void)? = nil
    let onEditColumns: (() -> Void)?
    let onEditFilters: (() -> Void)?
    @ViewBuilder let filterBar: () -> FilterBar

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var interaction = KanbanBoardInteractionState()

    var body: some View {
        Group {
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
                    assigneeLabel: assigneeLabel,
                    onOpenPage: onOpenPage,
                    onMoveCard: onMoveCard,
                    onCreateCard: onCreateCard,
                    supportsSplitOpen: supportsSplitOpen,
                    columnValidationIssues: columnValidationIssues,
                    onToggleColumnFolded: onToggleColumnFolded,
                    onEditColumn: onEditColumn,
                    interaction: $interaction,
                    filterBar: filterBar
                )
            } else {
                KanbanWideBoardView(
                    board: board,
                    explicitColumns: explicitColumns,
                    editableTitle: editableTitle,
                    showsFilterBar: showsFilterBar,
                    assigneeLabel: assigneeLabel,
                    onOpenPage: onOpenPage,
                    onMoveCard: onMoveCard,
                    onCreateCard: onCreateCard,
                    supportsSplitOpen: supportsSplitOpen,
                    columnValidationIssues: columnValidationIssues,
                    onToggleColumnFolded: onToggleColumnFolded,
                    onEditColumn: onEditColumn,
                    onReorderColumns: onReorderColumns,
                    interaction: $interaction,
                    filterBar: filterBar
                )
            }
        }
        .onAppear {
            interaction.syncDefaults(for: board.buckets)
        }
        .onChange(of: board.buckets.map { "\($0.id):\($0.startsFolded)" }) { _, _ in
            interaction.syncDefaults(for: board.buckets)
        }
        .alert(
            interaction.activeIssueAlert?.title ?? "Column Conflict",
            isPresented: Binding(
                get: { interaction.activeIssueAlert != nil },
                set: { if !$0 { interaction.activeIssueAlert = nil } }
            )
        ) {
            Button("OK", role: .cancel) { interaction.activeIssueAlert = nil }
        } message: {
            Text(interaction.activeIssueAlert?.message ?? "")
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
/// collapsible `SwiftUI.Section` headers.
struct KanbanCompactBoardView<FilterBar: View>: View {
    let board: KanbanBoardResult
    let explicitColumns: [KanbanColumn]
    let editableTitle: ViewInlineTitle?
    let showsFilterBar: Bool
    let assigneeLabel: (WorkspaceEntrySummary) -> String?
    let onOpenPage: (String) -> Void
    let onMoveCard: (String, KanbanColumn) -> Void
    var onCreateCard: ((KanbanColumn, String, String, Bool) -> Void)? = nil
    var supportsSplitOpen: Bool = false
    var columnValidationIssues: [String: String] = [:]
    var onToggleColumnFolded: ((String, Bool) -> Void)? = nil
    var onEditColumn: ((String) -> Void)? = nil
    @Binding var interaction: KanbanBoardInteractionState
    @ViewBuilder let filterBar: () -> FilterBar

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
                let isExpanded = !interaction.isFolded(bucket)
                Section {
                    HStack(spacing: 8) {
                        Button {
                            let nextFolded = isExpanded
                            withAnimation(.snappy(duration: 0.2)) {
                                interaction.foldedByBucketID[bucket.id] = nextFolded
                            }
                            onToggleColumnFolded?(bucket.id, nextFolded)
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

                        if let onEditColumn {
                            Button {
                                onEditColumn(bucket.id)
                            } label: {
                                Image(systemName: "slider.horizontal.3")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                    .frame(minWidth: 28, minHeight: 28)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Edit \(bucket.title)")
                            .accessibilityIdentifier("kanban-compact-edit-\(bucket.id)")
                        }

                        KanbanColumnHeaderActionButton(
                            bucket: bucket,
                            validationIssue: columnValidationIssues[bucket.id],
                            canCreateCard: onCreateCard != nil,
                            onShowIssue: { issue in
                                interaction.activeIssueAlert = KanbanColumnIssueAlert(title: bucket.title, message: issue)
                            },
                            onStartComposing: {
                                let wasFolded = interaction.isFolded(bucket)
                                interaction.foldedByBucketID[bucket.id] = false
                                if wasFolded {
                                    onToggleColumnFolded?(bucket.id, false)
                                }
                                interaction.composingColumnID = bucket.id
                            }
                        )
                    }

                    if isExpanded {
                        KanbanColumnCardsContent(
                            bucket: bucket,
                            explicitColumns: explicitColumns,
                            isCompact: true,
                            supportsSplitOpen: supportsSplitOpen,
                            assigneeLabel: assigneeLabel,
                            onOpenPage: onOpenPage,
                            onMoveCard: onMoveCard,
                            onCreateCard: onCreateCard,
                            expandedCardChildrenIDs: $interaction.expandedCardChildrenIDs,
                            composingColumnID: $interaction.composingColumnID
                        )
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
    }
}

/// Regular-width Mac/iPad Kanban layout with a horizontal `ScrollView`, Fizzy-style folded
/// vertical strips (`Button`), and expanded columns backed by real `SwiftUI.List` containers.
struct KanbanWideBoardView<FilterBar: View>: View {
    let board: KanbanBoardResult
    let explicitColumns: [KanbanColumn]
    let editableTitle: ViewInlineTitle?
    let showsFilterBar: Bool
    let assigneeLabel: (WorkspaceEntrySummary) -> String?
    let onOpenPage: (String) -> Void
    let onMoveCard: (String, KanbanColumn) -> Void
    var onCreateCard: ((KanbanColumn, String, String, Bool) -> Void)? = nil
    var supportsSplitOpen: Bool = false
    var columnValidationIssues: [String: String] = [:]
    var onToggleColumnFolded: ((String, Bool) -> Void)? = nil
    var onEditColumn: ((String) -> Void)? = nil
    var onReorderColumns: ((String, String) -> Void)? = nil
    @Binding var interaction: KanbanBoardInteractionState
    @ViewBuilder let filterBar: () -> FilterBar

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
                        if interaction.isFolded(bucket) {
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
    }

    @ViewBuilder
    private func foldedColumnStrip(for bucket: KanbanColumnBucket) -> some View {
        let isTargeted = targetedDropColumnID == bucket.id
        Button {
            withAnimation(.snappy(duration: 0.2)) {
                interaction.foldedByBucketID[bucket.id] = false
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
        .contextMenu {
            if let onEditColumn {
                Button {
                    onEditColumn(bucket.id)
                } label: {
                    Label("Edit Column", systemImage: "slider.horizontal.3")
                }
            }
        }
        .modifier(KanbanColumnDraggableModifier(
            columnID: bucket.id,
            enabled: onReorderColumns != nil
        ))
        .modifier(KanbanDropModifier(
            bucketID: bucket.id,
            column: bucket.column,
            isTargeted: dropTargetBinding(for: bucket.id),
            onDropPath: { path, target in onMoveCard(path, target) },
            onDropColumn: onReorderColumns
        ))
    }

    @ViewBuilder
    private func expandedColumnView(for bucket: KanbanColumnBucket) -> some View {
        let isTargeted = targetedDropColumnID == bucket.id
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Button {
                    onEditColumn?(bucket.id)
                } label: {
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
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(onEditColumn == nil)
                .help("Edit \(bucket.title) column")
                .accessibilityLabel("Edit \(bucket.title) column")
                .accessibilityIdentifier("kanban-column-header-\(bucket.id)")

                Spacer(minLength: 4)

                KanbanColumnHeaderActionButton(
                    bucket: bucket,
                    validationIssue: columnValidationIssues[bucket.id],
                    canCreateCard: onCreateCard != nil,
                    onShowIssue: { issue in
                        interaction.activeIssueAlert = KanbanColumnIssueAlert(title: bucket.title, message: issue)
                    },
                    onStartComposing: {
                        withAnimation(.snappy(duration: 0.18)) {
                            interaction.composingColumnID = bucket.id
                        }
                    }
                )

                Button {
                    withAnimation(.snappy(duration: 0.2)) {
                        interaction.foldedByBucketID[bucket.id] = true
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
            .contentShape(Rectangle())
            .modifier(KanbanColumnDraggableModifier(
                columnID: bucket.id,
                enabled: onReorderColumns != nil
            ))

            Divider()

            List {
                KanbanColumnCardsContent(
                    bucket: bucket,
                    explicitColumns: explicitColumns,
                    isCompact: false,
                    supportsSplitOpen: supportsSplitOpen,
                    assigneeLabel: assigneeLabel,
                    onOpenPage: onOpenPage,
                    onMoveCard: onMoveCard,
                    onCreateCard: onCreateCard,
                    expandedCardChildrenIDs: $interaction.expandedCardChildrenIDs,
                    composingColumnID: $interaction.composingColumnID
                )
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
            bucketID: bucket.id,
            column: bucket.column,
            isTargeted: dropTargetBinding(for: bucket.id),
            onDropPath: { path, target in onMoveCard(path, target) },
            onDropColumn: onReorderColumns
        ))
    }

    private func dropTargetBinding(for bucketID: String) -> Binding<Bool> {
        Binding(
            get: { targetedDropColumnID == bucketID },
            set: { active in
                if active {
                    targetedDropColumnID = bucketID
                } else if targetedDropColumnID == bucketID {
                    targetedDropColumnID = nil
                }
            }
        )
    }
}

private struct KanbanColumnHeaderActionButton: View {
    let bucket: KanbanColumnBucket
    let validationIssue: String?
    let canCreateCard: Bool
    let onShowIssue: (String) -> Void
    let onStartComposing: () -> Void

    var body: some View {
        if let issue = validationIssue {
            Button {
                onShowIssue(issue)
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
        } else if bucket.column != nil, canCreateCard {
            Button(action: onStartComposing) {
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
    }
}

private struct KanbanColumnCardsContent: View {
    let bucket: KanbanColumnBucket
    let explicitColumns: [KanbanColumn]
    let isCompact: Bool
    let supportsSplitOpen: Bool
    let assigneeLabel: (WorkspaceEntrySummary) -> String?
    let onOpenPage: (String) -> Void
    let onMoveCard: (String, KanbanColumn) -> Void
    let onCreateCard: ((KanbanColumn, String, String, Bool) -> Void)?
    @Binding var expandedCardChildrenIDs: Set<String>
    @Binding var composingColumnID: String?

    var body: some View {
        if let column = bucket.column, composingColumnID == bucket.id, let onCreateCard {
            let composer = KanbanInlineCardComposer(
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
            if isCompact {
                composer
            } else {
                Section { composer }
                    .listRowBackground(Color(.secondarySystemGroupedBackground))
            }
        }

        if bucket.cards.isEmpty && composingColumnID != bucket.id {
            if isCompact {
                Text("No cards")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                Text(bucket.isCatchAll ? "No untriaged cards" : "Drop a card here")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 24)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            }
        } else {
            ForEach(bucket.cards) { card in
                if isCompact {
                    cardAndChildrenRows(for: card)
                } else {
                    Section {
                        cardAndChildrenRows(for: card)
                    }
                    .listRowBackground(Color(.secondarySystemGroupedBackground))
                }
            }
        }
    }

    @ViewBuilder
    private func cardAndChildrenRows(for card: KanbanCardItem) -> some View {
        KanbanCardView(
            entry: card.entry,
            currentColumnID: bucket.id,
            moveTargets: explicitColumns,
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
                isCompactIndented: isCompact,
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
                    .padding(.leading, isCompact ? 12 : 0)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("kanban-card-children-toggle-\(card.entry.path)")
        }
    }
}

private struct KanbanColumnDraggableModifier: ViewModifier {
    let columnID: String
    let enabled: Bool

    func body(content: Content) -> some View {
        if enabled {
            content.draggable(KanbanColumnDragPayload.encode(columnID: columnID))
        } else {
            content
        }
    }
}

private struct KanbanDropModifier: ViewModifier {
    let bucketID: String
    let column: KanbanColumn?
    @Binding var isTargeted: Bool
    let onDropPath: (String, KanbanColumn) -> Void
    let onDropColumn: ((String, String) -> Void)?

    private var acceptsCardDrop: Bool {
        guard let column else { return false }
        return !column.rules.isEmpty
    }

    func body(content: Content) -> some View {
        if acceptsCardDrop || onDropColumn != nil {
            content.dropDestination(for: String.self) { items, _ in
                guard let payload = items.first, !payload.isEmpty else { return false }
                if let sourceColumnID = KanbanColumnDragPayload.decode(payload) {
                    guard let onDropColumn, sourceColumnID != bucketID else { return false }
                    withAnimation(.snappy(duration: 0.2)) {
                        onDropColumn(sourceColumnID, bucketID)
                    }
                    return true
                }
                guard let column, !column.rules.isEmpty else { return false }
                onDropPath(payload, column)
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
