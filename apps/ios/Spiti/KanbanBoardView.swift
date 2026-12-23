import SwiftUI
import UniformTypeIdentifiers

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
    var pathCatalog: LogicalPathCatalog = .empty
    let editableTitle: ViewInlineTitle?
    let showsFilterBar: Bool
    let hasActiveFilters: Bool
    let assigneeLabel: (WorkspaceEntrySummary) -> String?
    let onOpenPage: (String) -> Void
    let onMoveCard: (String, KanbanColumn) -> Void
    var onCreateCard: ((KanbanColumn, String, String, Bool) -> Void)? = nil
    var openTarget: KanbanNoteOpenTarget = .currentPane
    var supportsSplitOpen: Bool = false
    var columnValidationIssues: [String: String] = [:]
    var onToggleColumnFolded: ((String, Bool) -> Void)? = nil
    var onEditColumn: ((String) -> Void)? = nil
    var onReorderColumns: (([String]) -> Void)? = nil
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
                    pathCatalog: pathCatalog,
                    editableTitle: editableTitle,
                    showsFilterBar: showsFilterBar,
                    assigneeLabel: assigneeLabel,
                    onOpenPage: onOpenPage,
                    onMoveCard: onMoveCard,
                    onCreateCard: onCreateCard,
                    openTarget: openTarget,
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
                    pathCatalog: pathCatalog,
                    editableTitle: editableTitle,
                    showsFilterBar: showsFilterBar,
                    assigneeLabel: assigneeLabel,
                    onOpenPage: onOpenPage,
                    onMoveCard: onMoveCard,
                    onCreateCard: onCreateCard,
                    openTarget: openTarget,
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
    var pathCatalog: LogicalPathCatalog = .empty
    let editableTitle: ViewInlineTitle?
    let showsFilterBar: Bool
    let assigneeLabel: (WorkspaceEntrySummary) -> String?
    let onOpenPage: (String) -> Void
    let onMoveCard: (String, KanbanColumn) -> Void
    var onCreateCard: ((KanbanColumn, String, String, Bool) -> Void)? = nil
    var openTarget: KanbanNoteOpenTarget = .currentPane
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
                            openTarget: openTarget,
                            supportsSplitOpen: supportsSplitOpen,
                            pathCatalog: pathCatalog,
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
    var pathCatalog: LogicalPathCatalog = .empty
    let editableTitle: ViewInlineTitle?
    let showsFilterBar: Bool
    let assigneeLabel: (WorkspaceEntrySummary) -> String?
    let onOpenPage: (String) -> Void
    let onMoveCard: (String, KanbanColumn) -> Void
    var onCreateCard: ((KanbanColumn, String, String, Bool) -> Void)? = nil
    var openTarget: KanbanNoteOpenTarget = .currentPane
    var supportsSplitOpen: Bool = false
    var columnValidationIssues: [String: String] = [:]
    var onToggleColumnFolded: ((String, Bool) -> Void)? = nil
    var onEditColumn: ((String) -> Void)? = nil
    var onReorderColumns: (([String]) -> Void)? = nil
    @Binding var interaction: KanbanBoardInteractionState
    @ViewBuilder let filterBar: () -> FilterBar

    @State private var targetedCardDropColumnID: String?
    @State private var draggingColumnID: String?
    @State private var liveColumnOrder: [String]?

    private var displayedBuckets: [KanbanColumnBucket] {
        guard let liveColumnOrder else { return board.buckets }
        let byID = Dictionary(uniqueKeysWithValues: board.buckets.map { ($0.id, $0) })
        var seen: Set<String> = []
        var ordered: [KanbanColumnBucket] = []
        ordered.reserveCapacity(board.buckets.count)
        for id in liveColumnOrder where seen.insert(id).inserted {
            if let bucket = byID[id] {
                ordered.append(bucket)
            }
        }
        for bucket in board.buckets where !seen.contains(bucket.id) {
            ordered.append(bucket)
        }
        return ordered
    }

    private func beginColumnDrag(columnID: String) -> NSItemProvider {
        targetedCardDropColumnID = nil
        draggingColumnID = columnID
        if liveColumnOrder == nil {
            liveColumnOrder = board.buckets.map(\.id)
        }
        return NSItemProvider(object: KanbanColumnDragPayload.encode(columnID: columnID) as NSString)
    }

    private func commitLiveColumnOrder() {
        let finalOrder = liveColumnOrder
        draggingColumnID = nil
        liveColumnOrder = nil
        if let finalOrder, finalOrder != board.buckets.map(\.id) {
            onReorderColumns?(finalOrder)
        }
    }

    private func cancelStaleColumnDragIfNeeded() {
        guard draggingColumnID != nil else { return }
        withAnimation(.snappy(duration: 0.2)) {
            draggingColumnID = nil
            liveColumnOrder = nil
        }
    }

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
                    ForEach(displayedBuckets) { bucket in
                        if interaction.isFolded(bucket) {
                            foldedColumnStrip(for: bucket)
                        } else {
                            expandedColumnView(for: bucket)
                        }
                    }
                }
                .animation(.snappy(duration: 0.24), value: displayedBuckets.map(\.id))
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .frame(maxHeight: .infinity, alignment: .topLeading)
            }
            .onDrop(
                of: [.utf8PlainText, .plainText, .text],
                delegate: KanbanBoardBackgroundDropDelegate(
                    draggingColumnID: $draggingColumnID,
                    onCommitColumnOrder: commitLiveColumnOrder
                )
            )
            .onContinuousHover { phase in
                if case .active = phase {
                    cancelStaleColumnDragIfNeeded()
                }
            }
        }
    }

    @ViewBuilder
    private func foldedColumnStrip(for bucket: KanbanColumnBucket) -> some View {
        let isDraggingThis = draggingColumnID == bucket.id
        let isCardTargeted = (draggingColumnID == nil) && (targetedCardDropColumnID == bucket.id)
        Button {
            withAnimation(.snappy(duration: 0.2)) {
                interaction.foldedByBucketID[bucket.id] = false
            }
            onToggleColumnFolded?(bucket.id, false)
        } label: {
            foldedColumnStripContent(for: bucket, isCardTargeted: isCardTargeted, isDraggingPlaceholder: isDraggingThis)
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
        .modifier(KanbanColumnDragModifier(
            enabled: onReorderColumns != nil,
            onBeginDrag: { beginColumnDrag(columnID: bucket.id) },
            preview: { foldedColumnDragPreview(for: bucket) }
        ))
        .onDrop(
            of: [.utf8PlainText, .plainText, .text],
            delegate: KanbanColumnDropDelegate(
                bucketID: bucket.id,
                column: bucket.column,
                currentBucketIDs: board.buckets.map(\.id),
                draggingColumnID: $draggingColumnID,
                liveColumnOrder: $liveColumnOrder,
                targetedCardDropColumnID: $targetedCardDropColumnID,
                onMoveCard: onMoveCard,
                onCommitColumnOrder: commitLiveColumnOrder
            )
        )
    }

    private func foldedColumnStripContent(
        for bucket: KanbanColumnBucket,
        isCardTargeted: Bool,
        isDraggingPlaceholder: Bool
    ) -> some View {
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
        .opacity(isDraggingPlaceholder ? 0.18 : 1)
        .padding(.vertical, 14)
        .frame(width: 48)
        .frame(maxHeight: .infinity)
        .background(
            bucket.color.swiftUIColor.opacity(isDraggingPlaceholder ? 0.05 : (isCardTargeted ? 0.22 : 0.09)),
            in: RoundedRectangle(cornerRadius: 14, style: .continuous)
        )
        .overlay {
            if isDraggingPlaceholder {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(
                        bucket.color.swiftUIColor.opacity(0.45),
                        style: StrokeStyle(lineWidth: 1.5, dash: [6, 5])
                    )
            } else {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(
                        isCardTargeted ? bucket.color.swiftUIColor : bucket.color.swiftUIColor.opacity(0.28),
                        lineWidth: isCardTargeted ? 2 : 1
                    )
            }
        }
    }

    private func foldedColumnDragPreview(for bucket: KanbanColumnBucket) -> some View {
        foldedColumnStripContent(for: bucket, isCardTargeted: false, isDraggingPlaceholder: false)
            .frame(height: 260)
    }

    @ViewBuilder
    private func expandedColumnView(for bucket: KanbanColumnBucket) -> some View {
        let isDraggingThis = draggingColumnID == bucket.id
        let isCardTargeted = (draggingColumnID == nil) && (targetedCardDropColumnID == bucket.id)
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
            .modifier(KanbanColumnDragModifier(
                enabled: onReorderColumns != nil,
                onBeginDrag: { beginColumnDrag(columnID: bucket.id) },
                preview: { expandedColumnDragPreview(for: bucket) }
            ))

            Divider()

            List {
                KanbanColumnCardsContent(
                    bucket: bucket,
                    explicitColumns: explicitColumns,
                    isCompact: false,
                    openTarget: openTarget,
                    supportsSplitOpen: supportsSplitOpen,
                    pathCatalog: pathCatalog,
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
        .opacity(isDraggingThis ? 0.18 : 1)
        .frame(width: 300)
        .frame(maxHeight: .infinity)
        .background(
            Color(.secondarySystemBackground).opacity(isDraggingThis ? 0.45 : 1),
            in: RoundedRectangle(cornerRadius: 14, style: .continuous)
        )
        .overlay {
            if isDraggingThis {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(
                        bucket.color.swiftUIColor.opacity(0.45),
                        style: StrokeStyle(lineWidth: 1.5, dash: [6, 5])
                    )
            } else {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(
                        isCardTargeted ? bucket.color.swiftUIColor : Color(.separator).opacity(0.35),
                        lineWidth: isCardTargeted ? 2 : 0.5
                    )
            }
        }
        .accessibilityIdentifier("kanban-expanded-column-\(bucket.id)")
        .onDrop(
            of: [.utf8PlainText, .plainText, .text],
            delegate: KanbanColumnDropDelegate(
                bucketID: bucket.id,
                column: bucket.column,
                currentBucketIDs: board.buckets.map(\.id),
                draggingColumnID: $draggingColumnID,
                liveColumnOrder: $liveColumnOrder,
                targetedCardDropColumnID: $targetedCardDropColumnID,
                onMoveCard: onMoveCard,
                onCommitColumnOrder: commitLiveColumnOrder
            )
        )
    }

    private func expandedColumnDragPreview(for bucket: KanbanColumnBucket) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Circle()
                    .fill(bucket.color.swiftUIColor)
                    .frame(width: 10, height: 10)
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
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)

            Divider()

            VStack(alignment: .leading, spacing: 8) {
                if bucket.cards.isEmpty {
                    Text("No cards")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 8)
                } else {
                    ForEach(bucket.cards.prefix(4)) { card in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(card.entry.title)
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(.primary)
                                .lineLimit(2)
                            if let shortDesc = card.entry.shortDescription, !shortDesc.isEmpty {
                                Text(shortDesc)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            Color(.secondarySystemGroupedBackground),
                            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                        )
                    }
                    if bucket.cards.count > 4 {
                        Text("+\(bucket.cards.count - 4) more")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                            .padding(.leading, 4)
                    }
                }
            }
            .padding(10)
        }
        .frame(width: 280)
        .background(
            Color(.secondarySystemBackground),
            in: RoundedRectangle(cornerRadius: 14, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(bucket.color.swiftUIColor.opacity(0.45), lineWidth: 1)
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
    var openTarget: KanbanNoteOpenTarget = .currentPane
    let supportsSplitOpen: Bool
    let pathCatalog: LogicalPathCatalog
    let assigneeLabel: (WorkspaceEntrySummary) -> String?
    let onOpenPage: (String) -> Void
    let onMoveCard: (String, KanbanColumn) -> Void
    let onCreateCard: ((KanbanColumn, String, String, Bool) -> Void)?
    @Binding var expandedCardChildrenIDs: Set<String>
    @Binding var composingColumnID: String?
    #if targetEnvironment(macCatalyst)
    @Environment(\.workspaceOpenLinkInSplit) private var openLinkInSplit
    #endif

    private func openCardNote(_ path: String, disposition: OpenDisposition) {
        #if targetEnvironment(macCatalyst)
        WorkspaceNavigator.openKanbanCardNote(
            path: path,
            disposition: disposition,
            openLinkInSplit: openLinkInSplit,
            onOpenPage: onOpenPage
        )
        #else
        WorkspaceNavigator.openKanbanCardNote(
            path: path,
            disposition: disposition,
            onOpenPage: onOpenPage
        )
        #endif
    }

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
            hoverTarget: .note(
                id: "kanban-card-\(bucket.id)-\(card.entry.path)",
                storagePath: card.entry.path,
                catalog: pathCatalog,
                surface: .kanban,
                defaultDisposition: openTarget.openDisposition,
                visibility: .modifiersOnly
            ),
            onOpen: { disposition in openCardNote(card.entry.path, disposition: disposition) },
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
                hoverTarget: .note(
                    id: "kanban-child-\(card.entry.path)-\(child.entry.path)",
                    storagePath: child.entry.path,
                    catalog: pathCatalog,
                    surface: .kanban,
                    defaultDisposition: openTarget.openDisposition,
                    visibility: .modifiersOnly
                ),
                onOpen: { disposition in openCardNote(child.entry.path, disposition: disposition) }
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

private struct KanbanColumnDragModifier<Preview: View>: ViewModifier {
    let enabled: Bool
    let onBeginDrag: () -> NSItemProvider
    @ViewBuilder let preview: () -> Preview

    func body(content: Content) -> some View {
        if enabled {
            content.onDrag(onBeginDrag, preview: preview)
        } else {
            content
        }
    }
}

private struct KanbanColumnDropDelegate: DropDelegate {
    let bucketID: String
    let column: KanbanColumn?
    let currentBucketIDs: [String]
    @Binding var draggingColumnID: String?
    @Binding var liveColumnOrder: [String]?
    @Binding var targetedCardDropColumnID: String?
    let onMoveCard: (String, KanbanColumn) -> Void
    let onCommitColumnOrder: () -> Void

    private var acceptsCardDrop: Bool {
        guard let column else { return false }
        return column.acceptsCardDrop
    }

    func validateDrop(info: DropInfo) -> Bool {
        if draggingColumnID != nil {
            return true
        }
        return acceptsCardDrop && info.hasItemsConforming(to: [.utf8PlainText, .plainText, .text])
    }

    func dropEntered(info: DropInfo) {
        if let sourceID = draggingColumnID {
            targetedCardDropColumnID = nil
            guard sourceID != bucketID else { return }
            var order = liveColumnOrder ?? currentBucketIDs
            guard let fromIndex = order.firstIndex(of: sourceID),
                  let toIndex = order.firstIndex(of: bucketID),
                  fromIndex != toIndex else {
                return
            }
            withAnimation(.snappy(duration: 0.24)) {
                let moved = order.remove(at: fromIndex)
                order.insert(moved, at: toIndex)
                liveColumnOrder = order
            }
            return
        }

        if acceptsCardDrop {
            targetedCardDropColumnID = bucketID
        }
    }

    func dropExited(info: DropInfo) {
        if draggingColumnID == nil, targetedCardDropColumnID == bucketID {
            targetedCardDropColumnID = nil
        }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        if draggingColumnID != nil {
            return DropProposal(operation: .move)
        }
        return DropProposal(operation: acceptsCardDrop ? .move : .forbidden)
    }

    func performDrop(info: DropInfo) -> Bool {
        if draggingColumnID != nil {
            onCommitColumnOrder()
            return true
        }

        targetedCardDropColumnID = nil
        guard let column, column.acceptsCardDrop else { return false }
        let providers = info.itemProviders(for: [.utf8PlainText, .plainText, .text])
        guard let provider = providers.first else { return false }
        provider.loadObject(ofClass: NSString.self) { object, _ in
            guard let raw = object as? String,
                  !raw.isEmpty,
                  KanbanColumnDragPayload.decode(raw) == nil else {
                return
            }
            DispatchQueue.main.async {
                onMoveCard(raw, column)
            }
        }
        return true
    }
}

private struct KanbanBoardBackgroundDropDelegate: DropDelegate {
    @Binding var draggingColumnID: String?
    let onCommitColumnOrder: () -> Void

    func validateDrop(info: DropInfo) -> Bool {
        draggingColumnID != nil
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: draggingColumnID != nil ? .move : .cancel)
    }

    func performDrop(info: DropInfo) -> Bool {
        guard draggingColumnID != nil else { return false }
        onCommitColumnOrder()
        return true
    }
}

private struct KanbanInlineCardComposer: View {
    let columnTitle: String
    let accentColor: Color
    let supportsSplitOpen: Bool
    let onSubmit: (_ title: String, _ description: String, _ openInSplit: Bool) -> Void
    let onCancel: () -> Void

    @Environment(\.isActiveWorkspacePane) private var isActiveWorkspacePane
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
                .keyboardShortcut(isActiveWorkspacePane ? KeyboardShortcut(.escape, modifiers: []) : nil)
                .accessibilityIdentifier("kanban-inline-composer-cancel")

                Spacer(minLength: 4)

                Button { submit(openInSplit: true) } label: {
                    Label(supportsSplitOpen ? "Split" : "Open", systemImage: supportsSplitOpen ? "rectangle.split.2x1" : "square.and.pencil")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(!canSubmit)
                .keyboardShortcut(isActiveWorkspacePane ? KeyboardShortcut(.return, modifiers: .command) : nil)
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
