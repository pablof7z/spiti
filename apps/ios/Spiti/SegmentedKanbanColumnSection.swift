import SwiftUI
import UIKit

// MARK: - Kanban Column Block Spec, Parser & Resolution

enum KanbanColumnBlockParseResult: Equatable, Sendable {
    case valid(KanbanColumnBlockSpec)
    case invalid(reason: String)
}

enum KanbanColumnBlockParser {
    /// Parses a `` ```kanban-column `` fenced block body (`path: ...` / `column: ...`).
    static func parse(_ rawCode: String) -> KanbanColumnBlockParseResult {
        var pathValue: String?
        var columnValue: String?

        for rawLine in rawCode.components(separatedBy: .newlines) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty || trimmed.hasPrefix("#") {
                continue
            }
            guard let colonIndex = trimmed.firstIndex(of: ":") else {
                return .invalid(reason: "Expected `path:` and `column:` lines.")
            }
            let key = trimmed[..<colonIndex]
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            let rawValue = trimmed[trimmed.index(after: colonIndex)...]
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let value = unquote(rawValue)
            switch key {
            case "path":
                pathValue = value
            case "column":
                columnValue = value
            default:
                continue
            }
        }

        let cleanPath = pathValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let cleanColumn = columnValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        if cleanPath.isEmpty && cleanColumn.isEmpty {
            return .invalid(reason: "Specify both `path:` and `column:` to embed a Kanban column.")
        }
        if cleanPath.isEmpty {
            return .invalid(reason: "Missing `path:` for the Kanban board.")
        }
        if cleanColumn.isEmpty {
            return .invalid(reason: "Missing `column:` for the Kanban column.")
        }
        return .valid(KanbanColumnBlockSpec(path: cleanPath, column: cleanColumn))
    }

    static func serialize(_ spec: KanbanColumnBlockSpec) -> String {
        let normalizedPath = spec.path.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedColumn = spec.column.trimmingCharacters(in: .whitespacesAndNewlines)
        return "path: \(normalizedPath)\ncolumn: \(normalizedColumn)"
    }

    static func formatFencedBlock(_ spec: KanbanColumnBlockSpec, preferredFence: String = "```") -> String {
        SegmentedDocumentCodec.formatFencedBlock(
            language: KanbanColumnBlockSpec.fenceLanguage,
            rawCode: serialize(spec),
            preferredFence: preferredFence
        )
    }

    private static func unquote(_ raw: String) -> String {
        guard raw.count >= 2 else { return raw }
        if (raw.hasPrefix("\"") && raw.hasSuffix("\""))
            || (raw.hasPrefix("'") && raw.hasSuffix("'")) {
            return String(raw.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return raw
    }
}

enum KanbanColumnBlockResolution: Equatable {
    case resolved(
        view: WorkspaceView,
        boardStoragePath: String,
        boardLogicalPath: String,
        bucket: KanbanColumnBucket,
        explicitColumns: [KanbanColumn],
        openTarget: KanbanNoteOpenTarget
    )
    case boardNotFound(path: String)
    case unresolvedBase(boardPath: String, missingBasePath: String)
    case chainedExtensionNotAllowed(boardPath: String, basePath: String)
    case notAKanbanBoard(boardStoragePath: String, boardTitle: String)
    case columnNotFound(
        boardStoragePath: String,
        boardLogicalPath: String,
        boardTitle: String,
        requestedColumn: String,
        availableColumns: [KanbanColumn]
    )
    case invalidBlock(reason: String)
}

extension KanbanColumnBlockSpec {
    @MainActor
    func resolve(in store: WorkspaceStore, hostPath: String) -> KanbanColumnBlockResolution {
        guard let storagePath = resolveBoardStoragePath(in: store, hostPath: hostPath),
              let viewResolution = store.resolveView(at: storagePath) else {
            return .boardNotFound(path: path)
        }

        let logicalPath = store.pathCatalog.logicalPath(forStorage: storagePath)

        switch viewResolution {
        case .unresolvedBase(let missingPath):
            return .unresolvedBase(boardPath: logicalPath, missingBasePath: missingPath)
        case .chainedExtensionNotAllowed(let basePath):
            return .chainedExtensionNotAllowed(boardPath: logicalPath, basePath: basePath)
        case .invalidDefinition(let message):
            return .invalidBlock(reason: message)
        case .resolved(let resolvedView, _):
            guard resolvedView.viewAs == .kanban else {
                return .notAKanbanBoard(boardStoragePath: storagePath, boardTitle: resolvedView.title)
            }
            let evaluation = store.evaluateView(resolvedView)
            let board = evaluation.kanbanBoard ?? .empty
            let config = resolvedView.effectiveKanbanConfig

            guard let bucket = Self.matchBucket(named: column, in: board.buckets) else {
                return .columnNotFound(
                    boardStoragePath: storagePath,
                    boardLogicalPath: logicalPath,
                    boardTitle: resolvedView.title,
                    requestedColumn: column,
                    availableColumns: config.columns
                )
            }

            return .resolved(
                view: resolvedView,
                boardStoragePath: storagePath,
                boardLogicalPath: logicalPath,
                bucket: bucket,
                explicitColumns: config.columns.filter { !$0.isFallback },
                openTarget: config.openTarget
            )
        }
    }

    @MainActor
    private func resolveBoardStoragePath(in store: WorkspaceStore, hostPath: String) -> String? {
        let raw = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return nil }

        if let view = store.view(at: raw) {
            return view.id
        }

        let withLeadingSlash = raw.hasPrefix("/") ? raw : "/\(raw)"
        if let view = store.view(at: withLeadingSlash) {
            return view.id
        }

        if !raw.hasPrefix("/") {
            let parentDir = WorkspacePath.parentDirectory(of: hostPath)
            let combined = parentDir.isEmpty ? "/\(raw)" : "/\(parentDir)/\(raw)"
            if let view = store.view(at: combined) {
                return view.id
            }
        }

        return nil
    }

    static func matchBucket(named query: String, in buckets: [KanbanColumnBucket]) -> KanbanColumnBucket? {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        // 1. Exact stable ID match
        if let exact = buckets.first(where: { $0.id == trimmed }) {
            return exact
        }
        // 2. Case-insensitive ID match
        if let ciID = buckets.first(where: { $0.id.caseInsensitiveCompare(trimmed) == .orderedSame }) {
            return ciID
        }
        // 3. Case-insensitive column title match (for hand-authored blocks)
        if let ciTitle = buckets.first(where: {
            $0.title.trimmingCharacters(in: .whitespacesAndNewlines).caseInsensitiveCompare(trimmed) == .orderedSame
        }) {
            return ciTitle
        }
        return nil
    }
}

// MARK: - Segmented Kanban Column Section

/// Native embedded `` ```kanban-column `` widget rendered inside `SegmentedNoteEditor`.
/// Evaluates the referenced Kanban board (including `extends`, filters, sort, first-match-wins
/// bucketing, and nested children), displays the single targeted column, and opens cards and
/// nested child rows using the board's configured `openTarget`.
struct SegmentedKanbanColumnSection: View {
    let rawCode: String
    @ObservedObject var store: WorkspaceStore
    let parentPath: String
    let allowsEditing: Bool

    let onOpenPage: (String) -> Void
    let onUpdateRawCode: (String) -> Void
    let onDelete: () -> Void

    #if targetEnvironment(macCatalyst)
    @Environment(\.workspaceOpenLinkInSplit) private var openLinkInSplit
    #endif

    @State private var expandedCardChildrenIDs: Set<String> = []
    @State private var showsPickerSheet = false
    @State private var liveSignalRevision: UInt64 = 0

    private func resolveBlock() -> KanbanColumnBlockResolution {
        switch KanbanColumnBlockParser.parse(rawCode) {
        case .invalid(let reason):
            return .invalidBlock(reason: reason)
        case .valid(let spec):
            return spec.resolve(in: store, hostPath: parentPath)
        }
    }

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
        let _ = store.revisionTick
        let _ = store.viewsDefinitionRevisionTick
        let _ = liveSignalRevision
        let resolution = resolveBlock()
        let liveDependency: ViewLiveDependency = {
            if case .resolved(let view, _, _, _, _, _) = resolution {
                return ViewLiveDependency.extract(from: view)
            }
            return .none
        }()

        VStack(alignment: .leading, spacing: 0) {
            switch resolution {
            case .resolved(let view, let boardStoragePath, _, let bucket, let explicitColumns, let openTarget):
                headerBar(
                    view: view,
                    boardStoragePath: boardStoragePath,
                    bucket: bucket
                )
                Divider()
                    .overlay(Color(uiColor: .separator).opacity(0.35))
                columnCardsBody(
                    view: view,
                    bucket: bucket,
                    explicitColumns: explicitColumns,
                    openTarget: openTarget
                )

            case .boardNotFound(let missingPath):
                errorCardBody(
                    title: "Kanban Board Not Found",
                    message: "No Kanban board exists at “\(missingPath)”."
                )

            case .unresolvedBase(let boardPath, let missingBasePath):
                errorCardBody(
                    title: "Base View Not Found",
                    message: "“\(boardPath)” extends “\(missingBasePath)”, which doesn’t exist."
                )

            case .chainedExtensionNotAllowed(let boardPath, let basePath):
                errorCardBody(
                    title: "Nested View Extension",
                    message: "“\(boardPath)” extends “\(basePath)”, which already extends another view."
                )

            case .notAKanbanBoard(_, let boardTitle):
                errorCardBody(
                    title: "Not a Kanban Board",
                    message: "“\(boardTitle)” is not configured as a Kanban view."
                )

            case .columnNotFound(_, _, let boardTitle, let requestedColumn, _):
                errorCardBody(
                    title: "Column Not Found",
                    message: "“\(boardTitle)” has no column matching “\(requestedColumn)”."
                )

            case .invalidBlock(let reason):
                errorCardBody(
                    title: "Invalid Kanban Column",
                    message: reason
                )
            }
        }
        .background(
            Color(uiColor: .secondarySystemBackground).opacity(0.75),
            in: RoundedRectangle(cornerRadius: 14, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color(uiColor: .separator).opacity(0.35), lineWidth: 0.5)
        )
        .padding(.horizontal, 20)
        .padding(.vertical, 4)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("segmented-kanban-column")
        .onReceive(store.livePropertySignalBus.publisher(for: liveDependency)) {
            liveSignalRevision &+= 1
        }
        .sheet(isPresented: $showsPickerSheet) {
            let initialSpec: KanbanColumnBlockSpec? = {
                if case .valid(let spec) = KanbanColumnBlockParser.parse(rawCode) {
                    return spec
                }
                return nil
            }()
            KanbanColumnPickerSheet(
                store: store,
                initialBoardPath: initialSpec?.path,
                initialColumnID: initialSpec?.column,
                mode: .edit
            ) { updatedSpec in
                onUpdateRawCode(KanbanColumnBlockParser.serialize(updatedSpec))
            }
        }
    }

    @ViewBuilder
    private func headerBar(
        view: WorkspaceView,
        boardStoragePath: String,
        bucket: KanbanColumnBucket
    ) -> some View {
        HStack(spacing: 8) {
            Circle()
                .fill(bucket.color.swiftUIColor)
                .frame(width: 9, height: 9)
                .accessibilityHidden(true)

            Text(bucket.title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)
                .lineLimit(1)

            Text("\(bucket.cards.count)")
                .font(.caption.weight(.semibold).monospacedDigit())
                .foregroundStyle(.secondary)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Color(.tertiarySystemFill), in: Capsule())

            Spacer(minLength: 8)

            Button {
                onOpenPage(boardStoragePath)
            } label: {
                HStack(spacing: 3) {
                    Text(view.title)
                        .lineLimit(1)
                    Image(systemName: "arrow.up.right")
                        .font(.caption2.weight(.semibold))
                }
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Open \(view.title) board")
            .accessibilityIdentifier("inline-kanban-open-board")

            if allowsEditing {
                Menu {
                    Button {
                        showsPickerSheet = true
                    } label: {
                        Label("Change Column…", systemImage: "rectangle.split.3x1")
                    }

                    Button {
                        onOpenPage(boardStoragePath)
                    } label: {
                        Label("Open Board", systemImage: "arrow.up.right.square")
                    }

                    Divider()

                    Button(role: .destructive) {
                        onDelete()
                    } label: {
                        Label("Remove Block", systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Kanban column options")
                .accessibilityIdentifier("inline-kanban-options-menu")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    @ViewBuilder
    private func columnCardsBody(
        view: WorkspaceView,
        bucket: KanbanColumnBucket,
        explicitColumns: [KanbanColumn],
        openTarget: KanbanNoteOpenTarget
    ) -> some View {
        if bucket.cards.isEmpty {
            Text("No cards in \(bucket.title)")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.horizontal, 14)
                .padding(.vertical, 18)
                .accessibilityIdentifier("inline-kanban-empty-state")
        } else {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(bucket.cards.enumerated()), id: \.element.id) { index, card in
                    if index > 0 {
                        Divider()
                            .overlay(Color(uiColor: .separator).opacity(0.35))
                            .padding(.leading, 14)
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        KanbanCardView(
                            entry: card.entry,
                            currentColumnID: bucket.id,
                            moveTargets: explicitColumns,
                            assigneeLabel: ViewResultsView<EmptyView>.kanbanAssigneeLabel(
                                for: card.entry,
                                roster: store.roster,
                                registry: store.propertyRegistry
                            ),
                            hoverTarget: .note(
                                id: "segmented-kanban-card-\(bucket.id)-\(card.entry.path)",
                                storagePath: card.entry.path,
                                catalog: store.pathCatalog,
                                surface: .kanban,
                                defaultDisposition: openTarget.openDisposition,
                                visibility: .modifiersOnly
                            ),
                            onOpen: { disposition in
                                openCardNote(card.entry.path, disposition: disposition)
                            },
                            onMove: { targetColumn in
                                _ = store.applyKanbanMove(
                                    path: card.entry.path,
                                    to: targetColumn,
                                    in: view
                                )
                            }
                        )

                        if !card.children.isEmpty {
                            let isShowingAll = expandedCardChildrenIDs.contains(card.id)
                            let visibleChildren = isShowingAll
                                ? card.children[...]
                                : card.children.prefix(KanbanCardView.maxCollapsedChildCount)
                            let hiddenCount = max(0, card.children.count - KanbanCardView.maxCollapsedChildCount)

                            VStack(alignment: .leading, spacing: 2) {
                                ForEach(visibleChildren) { child in
                                    KanbanChildRowView(
                                        child: child,
                                        parentPath: card.entry.path,
                                        isCompactIndented: true,
                                        hoverTarget: .note(
                                            id: "segmented-kanban-child-\(card.entry.path)-\(child.entry.path)",
                                            storagePath: child.entry.path,
                                            catalog: store.pathCatalog,
                                            surface: .kanban,
                                            defaultDisposition: openTarget.openDisposition,
                                            visibility: .modifiersOnly
                                        ),
                                        onOpen: { disposition in
                                            openCardNote(child.entry.path, disposition: disposition)
                                        }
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
                                    .accessibilityIdentifier("inline-kanban-children-toggle-\(card.entry.path)")
                                }
                            }
                            .padding(.top, 2)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 6)
                }
            }
        }
    }

    @ViewBuilder
    private func errorCardBody(title: String, message: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                Spacer()
                if allowsEditing {
                    Menu {
                        Button {
                            showsPickerSheet = true
                        } label: {
                            Label("Choose Column…", systemImage: "rectangle.split.3x1")
                        }
                        Divider()
                        Button(role: .destructive) {
                            onDelete()
                        } label: {
                            Label("Remove Block", systemImage: "trash")
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }

            Text(message)
                .font(.caption)
                .foregroundStyle(.secondary)

            if allowsEditing {
                Button {
                    showsPickerSheet = true
                } label: {
                    Label("Choose Column…", systemImage: "rectangle.split.3x1")
                        .font(.caption.weight(.medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .accessibilityIdentifier("inline-kanban-fix-reference")
            }
        }
        .padding(14)
        .accessibilityIdentifier("inline-kanban-error-state")
    }
}

// MARK: - Kanban Column Picker Sheet

/// Native searchable picker for selecting a Kanban board and one of its columns
/// to embed as a `` ```kanban-column `` block.
struct KanbanColumnPickerSheet: View {
    enum Mode {
        case insert
        case edit

        var navigationTitle: String {
            switch self {
            case .insert: return "Insert Kanban Column"
            case .edit: return "Change Kanban Column"
            }
        }
    }

    struct BoardCandidate: Identifiable, Hashable {
        let storagePath: String
        let logicalPath: String
        let title: String
        let icon: String?
        let columns: [KanbanColumn]
        let countsByColumnID: [String: Int]

        var id: String { storagePath }
    }

    @ObservedObject var store: WorkspaceStore
    let initialBoardPath: String?
    let initialColumnID: String?
    let mode: Mode
    let onSelect: (KanbanColumnBlockSpec) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var searchText = ""
    @State private var navigationPath: [BoardCandidate] = []
    @State private var didApplyInitialSelection = false

    private var boards: [BoardCandidate] {
        store.allViews.compactMap { rawView -> BoardCandidate? in
            guard let resolution = store.resolveView(at: rawView.id),
                  case .resolved(let resolved, _) = resolution,
                  resolved.viewAs == .kanban else {
                return nil
            }
            let evaluation = store.evaluateView(resolved)
            let buckets = evaluation.kanbanBoard?.buckets ?? []
            let counts = Dictionary(uniqueKeysWithValues: buckets.map { ($0.id, $0.cards.count) })
            let logical = store.pathCatalog.logicalPath(forStorage: rawView.id)
            return BoardCandidate(
                storagePath: rawView.id,
                logicalPath: logical,
                title: resolved.title,
                icon: resolved.icon,
                columns: resolved.effectiveKanbanConfig.columns,
                countsByColumnID: counts
            )
        }
    }

    private var filteredBoards: [BoardCandidate] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return boards }
        return boards.filter { board in
            board.title.localizedCaseInsensitiveContains(query)
                || board.logicalPath.localizedCaseInsensitiveContains(query)
        }
    }

    var body: some View {
        NavigationStack(path: $navigationPath) {
            Group {
                if boards.isEmpty {
                    ContentUnavailableView(
                        "No Kanban Boards",
                        systemImage: "rectangle.split.3x1",
                        description: Text("Create a Kanban view first, then embed any of its columns in a note.")
                    )
                } else if filteredBoards.isEmpty {
                    ContentUnavailableView.search(text: searchText)
                } else {
                    List(filteredBoards) { board in
                        NavigationLink(value: board) {
                            HStack(spacing: 10) {
                                if let icon = board.icon,
                                   !icon.isEmpty,
                                   WorkspacePath.attachmentKind(for: icon) != .image {
                                    Text(icon)
                                        .font(.title3)
                                        .frame(width: 26)
                                } else {
                                    Image(systemName: "rectangle.split.3x1")
                                        .font(.body)
                                        .foregroundStyle(.secondary)
                                        .frame(width: 26)
                                }

                                VStack(alignment: .leading, spacing: 2) {
                                    Text(board.title)
                                        .font(.body)
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                    Text(board.logicalPath)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }

                                Spacer(minLength: 8)

                                Text("\(board.columns.count)")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.vertical, 2)
                        }
                        .accessibilityIdentifier("kanban-picker-board-\(board.logicalPath)")
                    }
                    .listStyle(.insetGrouped)
                    .searchable(text: $searchText, prompt: "Search Kanban boards")
                }
            }
            .navigationTitle(mode.navigationTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        dismiss()
                    }
                    .accessibilityIdentifier("kanban-picker-cancel")
                }
            }
            .navigationDestination(for: BoardCandidate.self) { board in
                columnSelectionView(for: board)
            }
        }
        .presentationDetents([.medium, .large])
        .onAppear {
            guard !didApplyInitialSelection else { return }
            didApplyInitialSelection = true
            let candidates = boards
            if let initialBoardPath {
                let normalized = initialBoardPath.trimmingCharacters(in: .whitespacesAndNewlines)
                if let match = candidates.first(where: {
                    $0.logicalPath.caseInsensitiveCompare(normalized) == .orderedSame
                        || $0.storagePath.caseInsensitiveCompare(normalized) == .orderedSame
                }) {
                    navigationPath = [match]
                    return
                }
            }
            if candidates.count == 1, let only = candidates.first {
                navigationPath = [only]
            }
        }
    }

    @ViewBuilder
    private func columnSelectionView(for board: BoardCandidate) -> some View {
        List {
            Section {
                if board.columns.isEmpty {
                    Text("This board has no columns.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(board.columns) { column in
                        let isCurrent = initialColumnID == column.id
                            || (initialColumnID?.caseInsensitiveCompare(column.trimmedTitle) == .orderedSame)
                        Button {
                            let spec = KanbanColumnBlockSpec(
                                path: board.logicalPath,
                                column: column.id
                            )
                            onSelect(spec)
                            dismiss()
                        } label: {
                            HStack(spacing: 10) {
                                Circle()
                                    .fill(column.color.swiftUIColor)
                                    .frame(width: 10, height: 10)

                                Text(column.trimmedTitle)
                                    .foregroundStyle(.primary)

                                Spacer(minLength: 8)

                                Text("\(board.countsByColumnID[column.id] ?? 0)")
                                    .font(.caption.weight(.medium).monospacedDigit())
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(Color(.tertiarySystemFill), in: Capsule())

                                if isCurrent {
                                    Image(systemName: "checkmark")
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.primary)
                                }
                            }
                        }
                        .accessibilityIdentifier("kanban-picker-column-\(column.id)")
                    }
                }
            } header: {
                Text("Choose a Column")
            } footer: {
                Text(board.logicalPath)
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(board.title)
        .navigationBarTitleDisplayMode(.inline)
    }
}
