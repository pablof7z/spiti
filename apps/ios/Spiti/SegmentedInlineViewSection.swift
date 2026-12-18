import SwiftUI
import UIKit

// MARK: - Bounded Todo Slice Helper

/// Pure bounded slicer for inline Todo Views so embedded blocks stay compact inside notes
/// while keeping newly completed in-session items visible until collapsed or left.
struct InlineTodoViewSlice {
    struct SectionSlice: Identifiable {
        let section: WorkspaceTodoOutline.Section
        let rows: [WorkspaceTodoOutline.Row]
        let recentlyCompletedRows: [WorkspaceTodoOutline.Row]

        var id: String { section.id }
    }

    let sections: [SectionSlice]
    let totalCount: Int
    let shownCount: Int

    var remainingCount: Int {
        max(0, totalCount - shownCount)
    }

    static func slice(
        outline: WorkspaceTodoOutline,
        todoLayout: TodoViewLayout,
        limit: Int,
        isExpanded: Bool
    ) -> InlineTodoViewSlice {
        let boundedLimit = InlineViewBlockSpec.clampedLimit(limit)
        if todoLayout == .list {
            let total = outline.sections.count
            let visible = isExpanded ? outline.sections : Array(outline.sections.prefix(boundedLimit))
            return InlineTodoViewSlice(
                sections: visible.map { SectionSlice(section: $0, rows: $0.rows, recentlyCompletedRows: []) },
                totalCount: total,
                shownCount: visible.count
            )
        }

        let total = outline.sections.reduce(0) { $0 + $1.rows.count }
        if isExpanded {
            let slices = outline.sections.compactMap { section -> SectionSlice? in
                guard !section.rows.isEmpty || !section.recentlyCompletedRows.isEmpty else { return nil }
                return SectionSlice(
                    section: section,
                    rows: section.rows,
                    recentlyCompletedRows: section.recentlyCompletedRows
                )
            }
            return InlineTodoViewSlice(sections: slices, totalCount: total, shownCount: total)
        }

        var remaining = boundedLimit
        var slices: [SectionSlice] = []
        var shown = 0
        for section in outline.sections {
            let visibleRows: [WorkspaceTodoOutline.Row]
            if remaining > 0 {
                visibleRows = Array(section.rows.prefix(remaining))
                remaining -= visibleRows.count
                shown += visibleRows.count
            } else {
                visibleRows = []
            }
            // Keep recently completed items visible when their section is shown (or only has recently completed items).
            let visibleRecent: [WorkspaceTodoOutline.Row] = (!visibleRows.isEmpty || (section.rows.isEmpty && !section.recentlyCompletedRows.isEmpty))
                ? section.recentlyCompletedRows
                : []
            if !visibleRows.isEmpty || !visibleRecent.isEmpty {
                slices.append(SectionSlice(
                    section: section,
                    rows: visibleRows,
                    recentlyCompletedRows: visibleRecent
                ))
            }
        }
        return InlineTodoViewSlice(sections: slices, totalCount: total, shownCount: shown)
    }
}

// MARK: - Inline Directory Scope Helpers

enum InlineViewFilterHelpers {
    /// Default filter for a standalone custom Todo query so inline cards show open todos instead of historical completed items.
    static func defaultCustomTodoFilter() -> FilterGroup {
        FilterGroup(
            id: "where",
            match: .all,
            children: [
                .rule(FilterRule(field: .status, op: .notEquals, value: .string("done")))
            ]
        )
    }

    static func matchesDirectoryRule(_ rule: FilterRule, normalizedDirectory: String) -> Bool {
        guard rule.field == .path else { return false }
        switch rule.op {
        case .startsWith:
            return LayeredSettingsResolver.normalizePath(rule.value.stringValue) == normalizedDirectory
        case .inList:
            let list = rule.value.listValue
            guard list.count == 1 else { return false }
            return LayeredSettingsResolver.normalizePath(list[0]) == normalizedDirectory
        default:
            return false
        }
    }

    static func isScopedToDirectory(_ filter: FilterGroup, directory: String) -> Bool {
        guard filter.match == .all else { return false }
        let normalizedDir = LayeredSettingsResolver.normalizePath(directory)
        return filter.children.contains { node in
            guard case .rule(let rule) = node else { return false }
            return matchesDirectoryRule(rule, normalizedDirectory: normalizedDir)
        }
    }

    static func settingDirectoryScope(
        in filter: FilterGroup,
        enabled: Bool,
        directory: String
    ) -> FilterGroup {
        let normalizedDir = LayeredSettingsResolver.normalizePath(directory)
        var working = filter
        if enabled {
            if working.match == .any && !working.children.isEmpty {
                working = FilterGroup(id: "where", match: .all, children: [.group(working)])
            } else {
                working.match = .all
            }
            working.children.removeAll { node in
                guard case .rule(let rule) = node else { return false }
                return matchesDirectoryRule(rule, normalizedDirectory: normalizedDir)
            }
            working.children.append(.rule(FilterRule(
                field: .path,
                op: .startsWith,
                value: .string(directory)
            )))
            return working
        } else {
            working.children.removeAll { node in
                guard case .rule(let rule) = node else { return false }
                return matchesDirectoryRule(rule, normalizedDirectory: normalizedDir)
            }
            return working
        }
    }

    /// Produces a standalone `WorkspaceView` snapshot suitable for saving as a new `type: view` note
    /// without duplicating base rules through `extends`.
    static func standaloneViewForSaving(_ resolved: WorkspaceView, title: String) -> WorkspaceView {
        var copy = resolved
        copy.title = title
        copy.extendsPath = nil
        return copy
    }
}

// MARK: - Segmented Inline View Section

/// Native embedded ` ```spiti-view ` widget rendered inside `SegmentedNoteEditor`.
/// Uses a non-scrolling `VStack` surface so it embeds cleanly inside the note's `ScrollView`
/// without nested `List` collapse, reusing `TodosView` section headers and `ChecklistItemRow`.
struct SegmentedInlineViewSection: View {
    let rawCode: String
    @ObservedObject var store: WorkspaceStore
    let sync: WorkspaceSyncCoordinator?
    let parentPath: String
    let appearance: AppearanceSettings
    let accentColor: Color
    let allowsEditing: Bool

    let onOpenPage: (String) -> Void
    let onOpenSubNote: ((PendingSubNote) -> Void)?
    let onUpdateRawCode: (String) -> Void
    let onDelete: () -> Void

    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.openURL) private var openURL
    #if targetEnvironment(macCatalyst)
    @Environment(\.workspaceOpenLinkInSplit) private var openLinkInSplit
    @Environment(\.workspaceOpenWebLink) private var openWebLink
    #endif

    @State private var isExpanded = false
    @State private var sessionCompletedIDs: Set<String> = []
    @State private var failedSaves: [String: WorkspaceStore.TodoBranchEdit] = [:]
    @State private var staleAction = false
    @State private var showsEditorSheet = false
    @State private var fullViewSheetState: FullViewSheetPayload?
    @State private var cache = EvaluationCache()

    private struct FullViewSheetPayload: Identifiable {
        let id = UUID()
        let view: WorkspaceView
        let baseViewPath: String?
    }

    private struct CacheKey: Equatable {
        let todosRevisionTick: Int
        let viewsDefinitionRevisionTick: Int
        let pathMetadataTick: UInt64
        let bodyDependentRevisionTick: Int
        let rawCode: String
        let parentPath: String
        let sessionCompletedIDs: Set<String>
        let showHiddenPaths: Bool
        let currentMemberID: UUID?
        let currentMemberNames: Set<String>
        let rosterSignature: WorkspaceMentions.RosterSignature
        let todayStart: Date
    }

    private struct PreparedState {
        let spec: InlineViewBlockSpec?
        let resolution: InlineViewResolution?
        let outline: WorkspaceTodoOutline?
        let includesCompleted: Bool
        let dependsOnBodyOrUpdatedAt: Bool
    }

    private final class EvaluationCache {
        var key: CacheKey?
        var state: PreparedState?
    }

    private func cachedState() -> PreparedState {
        let previousDependsOnBody = cache.state?.dependsOnBodyOrUpdatedAt ?? false
        let todayStart = Calendar.current.startOfDay(for: Date())
        let rosterSig = WorkspaceMentions.RosterSignature(roster: store.roster)
        let key = CacheKey(
            todosRevisionTick: store.todosRevisionTick,
            viewsDefinitionRevisionTick: store.viewsDefinitionRevisionTick,
            pathMetadataTick: store.pathMetadataTick,
            bodyDependentRevisionTick: previousDependsOnBody ? store.revisionTick : 0,
            rawCode: rawCode,
            parentPath: parentPath,
            sessionCompletedIDs: sessionCompletedIDs,
            showHiddenPaths: store.showHiddenPaths,
            currentMemberID: store.roster?.currentMember?.id,
            currentMemberNames: store.currentMemberMatchNames,
            rosterSignature: rosterSig,
            todayStart: todayStart
        )
        if cache.key == key, let existing = cache.state {
            return existing
        }

        let spec = InlineViewBlockParser.parse(rawCode)
        let resolution = spec?.resolve(in: store, hostPath: parentPath)
        var outline: WorkspaceTodoOutline?
        var includesCompleted = false
        var dependsOnBodyOrUpdatedAt = false

        if case .resolved(let view, _, _, _) = resolution, view.viewAs == .todos {
            dependsOnBodyOrUpdatedAt = view.filter.dependsOnBodyOrUpdatedAt
            let evaluation = store.evaluateView(view)
            var allowedIDs = Set(evaluation.todoGroups.flatMap(\.items).map(\.id))
            allowedIDs.formUnion(sessionCompletedIDs)
            includesCompleted = evaluation.todoGroups.contains { $0.items.contains(where: \.isChecked) }
            let sortOption = ViewResultsView<EmptyView>.todoSortOption(for: view.sort)
            let computed = store.index.todoOutline(
                sort: sortOption,
                scope: .home,
                sessionCompletedIDs: sessionCompletedIDs,
                includeHiddenCompleted: false,
                allowedItemIDs: allowedIDs,
                nonMatchingItemIDs: [],
                includeMatchedCompletedInSections: includesCompleted
            )
            outline = computed
        }

        let prepared = PreparedState(
            spec: spec,
            resolution: resolution,
            outline: outline,
            includesCompleted: includesCompleted,
            dependsOnBodyOrUpdatedAt: dependsOnBodyOrUpdatedAt
        )
        let storedKey = CacheKey(
            todosRevisionTick: key.todosRevisionTick,
            viewsDefinitionRevisionTick: key.viewsDefinitionRevisionTick,
            pathMetadataTick: key.pathMetadataTick,
            bodyDependentRevisionTick: dependsOnBodyOrUpdatedAt ? store.revisionTick : 0,
            rawCode: key.rawCode,
            parentPath: key.parentPath,
            sessionCompletedIDs: key.sessionCompletedIDs,
            showHiddenPaths: key.showHiddenPaths,
            currentMemberID: key.currentMemberID,
            currentMemberNames: key.currentMemberNames,
            rosterSignature: key.rosterSignature,
            todayStart: key.todayStart
        )
        cache.key = storedKey
        cache.state = prepared
        return prepared
    }

    var body: some View {
        let _ = store.todosRevisionTick
        let _ = store.viewsDefinitionRevisionTick
        let prepared = cachedState()

        VStack(alignment: .leading, spacing: 0) {
            if let resolution = prepared.resolution {
                switch resolution {
                case .resolved(let view, let baseViewPath, let limit, let hasInlineOverrides):
                    if view.viewAs == .todos, let outline = prepared.outline {
                        let slice = InlineTodoViewSlice.slice(
                            outline: outline,
                            todoLayout: view.todoLayout,
                            limit: limit,
                            isExpanded: isExpanded
                        )
                        headerBar(
                            view: view,
                            count: slice.totalCount,
                            includesCompleted: prepared.includesCompleted,
                            baseViewPath: baseViewPath,
                            hasInlineOverrides: hasInlineOverrides,
                            spec: prepared.spec
                        )
                        Divider()
                            .overlay(Color(uiColor: .separator).opacity(0.35))
                        failedSaveBannerIfNeeded
                        todoBody(
                            view: view,
                            slice: slice,
                            limit: limit
                        )
                    } else {
                        headerBar(
                            view: view,
                            count: nil,
                            includesCompleted: false,
                            baseViewPath: baseViewPath,
                            hasInlineOverrides: hasInlineOverrides,
                            spec: prepared.spec
                        )
                        Divider()
                            .overlay(Color(uiColor: .separator).opacity(0.35))
                        unsupportedPresentationBody(view: view)
                    }

                case .unresolvedBase(let missingPath):
                    errorCardBody(
                        title: "Base View Not Found",
                        message: "This inline view extends “\(missingPath)”, which doesn’t exist."
                    )

                case .chainedExtensionNotAllowed(let basePath):
                    errorCardBody(
                        title: "Nested View Extension",
                        message: "“\(basePath)” already extends another view. Only one level of extension is supported."
                    )
                }
            } else {
                errorCardBody(
                    title: "Invalid Inline View",
                    message: "This view block couldn’t be parsed."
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
        .accessibilityIdentifier("segmented-inline-view")
        .onChange(of: rawCode) { _, _ in
            sessionCompletedIDs.removeAll()
            isExpanded = false
            failedSaves.removeAll()
        }
        .onChange(of: parentPath) { _, _ in
            sessionCompletedIDs.removeAll()
            isExpanded = false
            failedSaves.removeAll()
        }
        .alert("Checklist changed", isPresented: $staleAction) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Review the current checklist and try again.")
        }
        .sheet(isPresented: $showsEditorSheet) {
            InlineViewBlockEditorSheet(
                store: store,
                parentPath: parentPath,
                initialRawCode: rawCode,
                mode: .edit,
                onSave: onUpdateRawCode
            )
        }
        .sheet(item: $fullViewSheetState) { payload in
            InlineViewSheet(
                store: store,
                sync: sync,
                view: payload.view,
                baseViewPath: payload.baseViewPath,
                onOpenPage: { target in
                    fullViewSheetState = nil
                    onOpenPage(target)
                },
                onOpenSubNote: onOpenSubNote.map { handler in
                    { draft in
                        fullViewSheetState = nil
                        handler(draft)
                    }
                }
            )
        }
    }

    // MARK: - Header

    @ViewBuilder
    private func headerBar(
        view: WorkspaceView,
        count: Int?,
        includesCompleted: Bool,
        baseViewPath: String?,
        hasInlineOverrides: Bool,
        spec: InlineViewBlockSpec?
    ) -> some View {
        let countAccessibilityLabel: String? = count.map { value in
            if view.todoLayout == .list {
                return "\(value) \(value == 1 ? "note" : "notes")"
            }
            return includesCompleted ? "\(value) matching" : "\(value) open"
        }

        let titleContent = HStack(spacing: 6) {
            if let emoji = view.emojiIcon {
                Text(emoji)
                    .font(.subheadline)
                    .accessibilityHidden(true)
            } else {
                Image(systemName: view.systemIcon)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
            Text(view.title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)
                .lineLimit(typeSize.isAccessibilitySize ? 2 : 1)
            if let count, let countAccessibilityLabel {
                Text("\(count)")
                    .font(.caption.weight(.medium).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color(uiColor: .tertiarySystemFill), in: Capsule())
                    .accessibilityLabel(countAccessibilityLabel)
            }
        }

        let controls = HStack(spacing: 2) {
            Button {
                openFullView(view: view, baseViewPath: baseViewPath, hasInlineOverrides: hasInlineOverrides)
            } label: {
                HStack(spacing: 3) {
                    Text("Full View")
                        .font(.caption.weight(.medium))
                        .lineLimit(1)
                    Image(systemName: "arrow.up.right")
                        .font(.caption2.weight(.semibold))
                }
                .fixedSize(horizontal: true, vertical: false)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 6)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Open Full View")
            .accessibilityIdentifier("inline-view-open-full-button")

            if allowsEditing {
                Menu {
                    Button {
                        openFullView(view: view, baseViewPath: baseViewPath, hasInlineOverrides: hasInlineOverrides)
                    } label: {
                        Label("Open Full View", systemImage: "arrow.up.right.square")
                    }

                    Button {
                        showsEditorSheet = true
                    } label: {
                        Label("Edit View…", systemImage: "slider.horizontal.3")
                    }

                    if view.viewAs == .todos, let spec {
                        Menu("Layout") {
                            ForEach(TodoViewLayout.allCases) { layout in
                                Button {
                                    var updated = spec
                                    updated.todoLayout = layout
                                    onUpdateRawCode(InlineViewBlockParser.serialize(updated))
                                } label: {
                                    if view.todoLayout == layout {
                                        Label(layout.label, systemImage: "checkmark")
                                    } else {
                                        Text(layout.label)
                                    }
                                }
                            }
                        }
                    }

                    Divider()

                    Button(role: .destructive) {
                        onDelete()
                    } label: {
                        Label("Remove View", systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Inline view options")
                .accessibilityIdentifier("inline-view-menu-button")
            }
        }

        Group {
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 4) {
                    titleContent
                    controls
                }
            } else {
                HStack(alignment: .center, spacing: 8) {
                    titleContent
                    Spacer(minLength: 8)
                    controls
                }
            }
        }
        .padding(.leading, 14)
        .padding(.trailing, allowsEditing ? 4 : 10)
        .padding(.vertical, 2)
    }

    // MARK: - Save Failure Banner

    @ViewBuilder
    private var failedSaveBannerIfNeeded: some View {
        if let path = failedSaves.keys.sorted().first(where: store.didFailSave),
           let edit = failedSaves[path] {
            HStack(spacing: 10) {
                Label("Couldn’t save checklist change.", systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(HighContrastTint.overdueText)
                Spacer(minLength: 8)
                Button("Retry") {
                    guard store.retryTodoBranch(edit) else {
                        staleAction = true
                        return
                    }
                    if !store.didFailSave(edit.path) {
                        failedSaves.removeValue(forKey: path)
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(Color.spitiAccent)
                .controlSize(.small)
                .accessibilityIdentifier("inline-view-retry-save-button")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            Divider()
                .overlay(Color(uiColor: .separator).opacity(0.35))
        }
    }

    // MARK: - Todo Body

    @ViewBuilder
    private func todoBody(
        view: WorkspaceView,
        slice: InlineTodoViewSlice,
        limit: Int
    ) -> some View {
        if slice.sections.isEmpty {
            HStack(spacing: 8) {
                Image(systemName: "checkmark.circle")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Text("All caught up")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 14)
            .accessibilityIdentifier("inline-view-empty-state")
        } else if view.todoLayout == .list {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(slice.sections.enumerated()), id: \.element.id) { idx, sectionSlice in
                    let section = sectionSlice.section
                    if idx > 0 {
                        Divider()
                            .padding(.leading, 14)
                            .overlay(Color(uiColor: .separator).opacity(0.25))
                    }
                    inlineListRow(section: section)
                }
            }
            footerBarIfNeeded(view: view, slice: slice, limit: limit)
        } else {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(slice.sections.enumerated()), id: \.element.id) { idx, sectionSlice in
                    VStack(alignment: .leading, spacing: 0) {
                        TodoSectionHeaderRow(
                            section: sectionSlice.section,
                            activeScope: .home,
                            index: store.index,
                            onOpenPage: onOpenPage
                        )
                        .padding(.horizontal, 14)
                        .padding(.top, idx == 0 ? 10 : 12)
                        .padding(.bottom, 2)

                        ForEach(sectionSlice.rows) { row in
                            inlineTodoRow(
                                row: row,
                                sectionTitle: sectionSlice.section.page.title,
                                todoLayout: view.todoLayout
                            )
                        }

                        ForEach(sectionSlice.recentlyCompletedRows) { row in
                            inlineTodoRow(
                                row: row,
                                sectionTitle: sectionSlice.section.page.title,
                                todoLayout: view.todoLayout
                            )
                        }
                    }
                    .padding(.bottom, 2)
                }
            }
            footerBarIfNeeded(view: view, slice: slice, limit: limit)
        }
    }

    private func inlineListRow(section: WorkspaceTodoOutline.Section) -> some View {
        let group = section.page
        let breadcrumb = WorkspaceScope.home.relativeBreadcrumb(for: group.pagePath, in: store.index)
        let dueLabel = group.dueLabel()
        return Button {
            onOpenPage(group.pagePath)
        } label: {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 5) {
                        if let emoji = group.icon, !emoji.isEmpty {
                            Text(emoji)
                                .font(.subheadline)
                                .accessibilityHidden(true)
                        }
                        Text(WorkspaceArchiveDisplay.titled(group.title, isArchived: store.isArchived(path: group.pagePath)))
                            .font(.body)
                            .foregroundStyle(.primary)
                            .lineLimit(typeSize.isAccessibilitySize ? 2 : 1)
                    }
                    if breadcrumb != nil || dueLabel != nil {
                        if typeSize.isAccessibilitySize {
                            VStack(alignment: .leading, spacing: 2) {
                                if let breadcrumb {
                                    Text(breadcrumb)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                if let dueLabel {
                                    Text(dueLabel.text)
                                        .font(.caption.weight(.medium))
                                        .foregroundStyle(
                                            dueLabel.isOverdue
                                                ? HighContrastTint.overdueText
                                                : (dueLabel.isToday ? HighContrastTint.todayText : .secondary)
                                        )
                                }
                            }
                        } else {
                            HStack(spacing: 6) {
                                if let breadcrumb {
                                    Text(breadcrumb)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                if let dueLabel {
                                    Text(dueLabel.text)
                                        .font(.caption.weight(.medium))
                                        .foregroundStyle(
                                            dueLabel.isOverdue
                                                ? HighContrastTint.overdueText
                                                : (dueLabel.isToday ? HighContrastTint.todayText : .secondary)
                                        )
                                        .lineLimit(1)
                                }
                            }
                        }
                    }
                }
                Spacer(minLength: 8)
                Text("\(section.openCount)")
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue("\(section.openCount) open")
        .accessibilityIdentifier("inline-view-list-row-\(group.pagePath)")
    }

    private func inlineTodoRow(
        row: WorkspaceTodoOutline.Row,
        sectionTitle: String,
        todoLayout: TodoViewLayout
    ) -> some View {
        let item = row.item
        let editable = !store.folderUnavailable && !store.didFailSave(item.pagePath)
        let preview = WorkspaceIndex.checklistPreview(for: row.linkedNote, itemTitle: row.displayTitle)
        let rowID = item.isChecked ? "completed-\(item.occurrenceIndex)" : "\(item.occurrenceIndex)"
        let sourceTitle = store.index.entry(forPath: item.pagePath)?.displayTitle ?? sectionTitle
        let itemDueLabel = row.linkedNote?.dueLabel()
        let effectiveDepth = todoLayout == .grouped ? 0 : row.depth

        return ChecklistItemRow(
            isChecked: item.isChecked,
            indentLevel: effectiveDepth,
            accent: accentColor,
            isEditable: editable,
            isFocused: false,
            hasLinkedNote: row.linkedNote != nil,
            openAccessibilityLabel: "Open \(row.linkedNote?.title ?? sourceTitle)",
            checkboxAccessibilityLabel: item.isChecked ? "Reopen \(row.displayTitle)" : "Complete \(row.displayTitle)",
            checkboxAccessibilityID: "inline-view-checkbox-\(item.pagePath)-\(rowID)",
            detailsAccessibilityID: "inline-view-details-\(item.pagePath)-\(rowID)",
            onToggle: { toggleTodoItem(item) },
            onOpenDetails: { openTodoRow(row) }
        ) {
            VStack(alignment: .leading, spacing: 3) {
                ChecklistRowTextView(
                    content: row.content,
                    isStrikethrough: item.isChecked,
                    appearance: appearance,
                    accentColor: accentColor,
                    roster: store.roster,
                    storeID: ObjectIdentifier(store),
                    sourcePath: item.pagePath,
                    linkMetadataTick: store.linkMetadataTick,
                    resolveLinkedEntry: { store.linkedNoteSummary($0, from: item.pagePath) },
                    onOpenLink: { openInlineLink($0, from: item.pagePath) },
                    onTapNonLink: { openTodoRow(row) }
                )
                .padding(.top, 10)
                if let preview {
                    Text(preview)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                        .onTapGesture { openTodoRow(row) }
                }
                if let itemDueLabel {
                    ChecklistItemMetadataRow(
                        dueText: itemDueLabel.text,
                        isDueEmphasized: itemDueLabel.isOverdue || itemDueLabel.isToday
                    )
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                    .onTapGesture { openTodoRow(row) }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .accessibilityElement(children: row.content.mayContainInlineLinks ? .contain : .combine)
            .accessibilityAddTraits(row.content.mayContainInlineLinks ? [] : .isButton)
            .accessibilityHint("Opens \(row.linkedNote?.title ?? sourceTitle)")
            .accessibilityIdentifier("inline-view-row-\(item.pagePath)-\(rowID)")
        } focusedContent: {
            EmptyView()
        }
        .padding(.horizontal, 4)
        .contextMenu {
            Button {
                openTodoRow(row)
            } label: {
                Label("Open Note", systemImage: "doc.text")
            }
            if editable {
                Button {
                    toggleTodoItem(item)
                } label: {
                    Label(
                        item.isChecked ? "Reopen" : "Complete",
                        systemImage: item.isChecked ? "circle" : "checkmark.circle"
                    )
                }
            }
            #if targetEnvironment(macCatalyst)
            if let openLinkInSplit {
                let targetPath = row.linkedNote?.path ?? item.pagePath
                let rootTarget = targetPath.hasPrefix("/") ? targetPath : "/\(targetPath)"
                Divider()
                Button("Open in Split Right", systemImage: "rectangle.split.2x1") {
                    openLinkInSplit(rootTarget, .split(.right))
                }
                Button("Open in Split Below", systemImage: "rectangle.split.1x2") {
                    openLinkInSplit(rootTarget, .split(.down))
                }
                Button("Open in New Tab", systemImage: "plus.rectangle.on.rectangle") {
                    openLinkInSplit(rootTarget, .newTab)
                }
                Button("Open in New Window", systemImage: "macwindow.badge.plus") {
                    openLinkInSplit(rootTarget, .newWindow)
                }
            }
            #endif
        }
    }

    @ViewBuilder
    private func footerBarIfNeeded(
        view: WorkspaceView,
        slice: InlineTodoViewSlice,
        limit: Int
    ) -> some View {
        let canToggleMore = slice.remainingCount > 0 || (isExpanded && slice.totalCount > limit)
        if canToggleMore {
            if view.todoLayout == .list {
                Divider()
                    .overlay(Color(uiColor: .separator).opacity(0.35))
            }
            HStack(spacing: 12) {
                Button {
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                        isExpanded.toggle()
                    }
                } label: {
                    HStack(alignment: .center, spacing: 5) {
                        Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                            .font(.caption.weight(.semibold))
                            .accessibilityHidden(true)
                        Text(isExpanded ? "Show less" : "Show \(slice.remainingCount) more")
                            .font(.subheadline.weight(.medium))
                    }
                    .foregroundStyle(.secondary)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("inline-view-show-more-button")

                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14)
        }
    }

    // MARK: - Fallback / Error States

    private func unsupportedPresentationBody(view: WorkspaceView) -> some View {
        HStack(alignment: .center, spacing: 10) {
            Text("Inline preview currently supports Todo views. Open full view to browse \(view.viewAs.label.lowercased()).")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .accessibilityIdentifier("inline-view-unsupported-state")
    }

    private func errorCardBody(title: String, message: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .padding(.top, 2)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            if allowsEditing {
                Button("Edit") {
                    showsEditorSheet = true
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .accessibilityIdentifier("inline-view-error-edit-button")
            }
        }
        .padding(14)
        .accessibilityIdentifier("inline-view-error-state")
    }

    // MARK: - Actions

    private func toggleTodoItem(_ item: WorkspaceTodoItem) {
        let source = store.text(for: item.pagePath)
        guard let edit = store.editTodoBranch(item, action: .toggle, expectedSource: source) else {
            staleAction = store.text(for: item.pagePath) != source
            return
        }
        if store.didFailSave(edit.path) {
            failedSaves[edit.path] = edit
        } else {
            failedSaves.removeValue(forKey: edit.path)
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                if item.isChecked {
                    sessionCompletedIDs.remove(item.id)
                } else {
                    sessionCompletedIDs.insert(item.id)
                }
            }
        }
    }

    private func openInlineLink(_ target: String, from sourcePath: String) {
        #if targetEnvironment(macCatalyst)
        let webLinkHandler = openWebLink
        #else
        let webLinkHandler: ((URL, OpenDisposition) -> Void)? = nil
        #endif
        WorkspaceNavigator.openWorkspaceLink(
            target,
            from: sourcePath,
            store: store,
            surface: .note,
            openURL: openURL,
            openWebLink: webLinkHandler,
            onOpenNote: onOpenPage
        )
    }

    private func openTodoRow(_ row: WorkspaceTodoOutline.Row) {
        if let linked = row.linkedNote {
            onOpenPage(linked.path)
        } else if let onOpenSubNote, let draft = store.pendingSubNote(for: row.item) {
            onOpenSubNote(draft)
        } else {
            onOpenPage(row.item.pagePath)
        }
    }

    private func openFullView(
        view: WorkspaceView,
        baseViewPath: String?,
        hasInlineOverrides: Bool
    ) {
        if let baseViewPath, !hasInlineOverrides {
            onOpenPage(baseViewPath)
        } else {
            fullViewSheetState = FullViewSheetPayload(view: view, baseViewPath: baseViewPath)
        }
    }
}

// MARK: - Full-Screen Inline View Sheet

private struct InlineViewSheet: View {
    @ObservedObject var store: WorkspaceStore
    let sync: WorkspaceSyncCoordinator?
    let view: WorkspaceView
    let baseViewPath: String?
    let onOpenPage: (String) -> Void
    let onOpenSubNote: ((PendingSubNote) -> Void)?

    @Environment(\.dismiss) private var dismiss
    @State private var calendarLayout: CalendarViewLayout
    @State private var stickyRetention = ViewStickyRetention()
    @State private var showingSaveViewSheet = false
    @State private var saveErrorMessage: String?

    init(
        store: WorkspaceStore,
        sync: WorkspaceSyncCoordinator?,
        view: WorkspaceView,
        baseViewPath: String?,
        onOpenPage: @escaping (String) -> Void,
        onOpenSubNote: ((PendingSubNote) -> Void)?
    ) {
        self.store = store
        self.sync = sync
        self.view = view
        self.baseViewPath = baseViewPath
        self.onOpenPage = onOpenPage
        self.onOpenSubNote = onOpenSubNote
        _calendarLayout = State(initialValue: view.calendarLayout)
    }

    private var retentionKey: ViewStickyRetention.ResetKey {
        ViewStickyRetention.ResetKey(
            viewID: view.id,
            filter: view.filter,
            archived: view.archived,
            viewAs: view.viewAs,
            searchQuery: "",
            kanbanConfig: view.viewAs == .kanban ? view.effectiveKanbanConfig : nil
        )
    }

    var body: some View {
        let _ = store.todosRevisionTick
        let _ = store.viewsDefinitionRevisionTick
        let _ = store.pathMetadataTick
        let evaluation = store.evaluateView(view)
        let currentKey = retentionKey
        let resolved = stickyRetention.resolved(
            against: evaluation,
            key: currentKey,
            view: view,
            index: store.index
        )

        NavigationStack {
            ViewResultsView(
                store: store,
                sync: sync,
                activeView: view,
                evaluation: evaluation,
                resolved: resolved,
                hasActiveFilters: !view.filter.isEmpty,
                calendarLayout: $calendarLayout,
                onOpenPage: onOpenPage,
                onOpenSubNote: onOpenSubNote,
                onJumpToHome: { onOpenPage(WorkspacePath.rootStoragePath) }
            ) {
                EmptyView()
            }
            .navigationTitle(view.title)
            .navigationBarTitleDisplayMode(.inline)
            .onAppear {
                stickyRetention.sync(with: evaluation, key: currentKey, index: store.index)
            }
            .onChange(of: currentKey) { _, nextKey in
                let nextEval = store.evaluateView(view)
                stickyRetention.sync(with: nextEval, key: nextKey, index: store.index)
            }
            .onChange(of: store.revisionTick) { _, _ in
                let nextEval = store.evaluateView(view)
                stickyRetention.sync(with: nextEval, key: currentKey, index: store.index)
            }
            .onChange(of: store.pathMetadataTick) { _, _ in
                let nextEval = store.evaluateView(view)
                stickyRetention.sync(with: nextEval, key: currentKey, index: store.index)
            }
            .onDisappear {
                stickyRetention.clear()
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                        .accessibilityIdentifier("inline-full-view-done-button")
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if let baseViewPath {
                        Button("Base View") {
                            onOpenPage(baseViewPath)
                        }
                        .accessibilityIdentifier("inline-full-view-base-button")
                    }
                    if sync != nil {
                        Button("Save View") {
                            showingSaveViewSheet = true
                        }
                        .accessibilityIdentifier("inline-full-view-save-button")
                    }
                }
            }
            .sheet(isPresented: $showingSaveViewSheet) {
                SaveViewNameSheet(initialTitle: view.title) { chosenTitle, pinToSidebar in
                    do {
                        let standalone = InlineViewFilterHelpers.standaloneViewForSaving(view, title: chosenTitle)
                        let createdPath = try store.createViewNote(standalone, pinForMe: pinToSidebar)
                        if sync?.isLinked == true {
                            try? store.notes.nudgeSync()
                        }
                        onOpenPage(createdPath)
                    } catch {
                        saveErrorMessage = error.localizedDescription
                    }
                }
            }
            .alert("Couldn’t Save View", isPresented: Binding(
                get: { saveErrorMessage != nil },
                set: { if !$0 { saveErrorMessage = nil } }
            )) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(saveErrorMessage ?? "")
            }
        }
    }
}

// MARK: - Structured Inline View Block Editor Sheet

struct InlineViewBlockEditorSheet: View {
    enum Mode {
        case insert
        case edit

        var navigationTitle: String {
            switch self {
            case .insert: return "Insert Todo View"
            case .edit: return "Edit Inline View"
            }
        }

        var confirmTitle: String {
            switch self {
            case .insert: return "Insert"
            case .edit: return "Save"
            }
        }
    }

    @ObservedObject var store: WorkspaceStore
    let parentPath: String
    let mode: Mode
    let onSave: (String) -> Void

    @Environment(\.dismiss) private var dismiss

    @State private var selectedBasePath: String
    @State private var unresolvedInitialBasePath: String?
    @State private var customTitle: String
    @State private var todoLayout: TodoViewLayout
    @State private var sortOption: TodoSortOption
    @State private var didEditSort = false
    @State private var limit: Int
    @State private var filter: FilterGroup
    @State private var archived: ArchiveFilterMode
    @State private var preservedSpec: InlineViewBlockSpec
    @State private var showingFiltersSheet = false
    @State private var isRawJSONExpanded = false
    @State private var rawJSONText: String
    @State private var lastSyncedJSON: String
    @State private var rawJSONModified = false
    @State private var rawJSONError: String?
    @State private var cachedPreviewCount: Int?

    private static let customSourceTag = "__custom__"

    init(
        store: WorkspaceStore,
        parentPath: String,
        initialRawCode: String?,
        mode: Mode,
        onSave: @escaping (String) -> Void
    ) {
        self.store = store
        self.parentPath = parentPath
        self.mode = mode
        self.onSave = onSave

        let parsed: InlineViewBlockSpec
        if let initialRawCode, let existing = InlineViewBlockParser.parse(initialRawCode) {
            parsed = existing
        } else {
            let defaultBase = store.allViews.first(where: { $0.viewAs == .todos && $0.extendsPath == nil })?.id
            parsed = InlineViewBlockSpec(
                extendsPath: defaultBase,
                filter: defaultBase == nil ? InlineViewFilterHelpers.defaultCustomTodoFilter() : nil,
                viewAs: defaultBase == nil ? .todos : nil,
                todoLayout: .nested,
                limit: InlineViewBlockSpec.defaultLimit
            )
        }

        // Resolve existing extendsPath through the exact same canonical + relative path lookup as runtime rendering.
        let resolvedBaseView: WorkspaceView?
        let initialBaseTag: String
        let missingOrChainedBase: String?
        if let rawExtends = parsed.extendsPath?.trimmingCharacters(in: .whitespacesAndNewlines),
           !rawExtends.isEmpty {
            let normalizedExtends = WorkspacePath.normalize(rawExtends) ?? rawExtends
            if let direct = store.view(at: rawExtends) {
                resolvedBaseView = direct
                initialBaseTag = direct.id
                missingOrChainedBase = (direct.extendsPath != nil || (direct.viewAs != .todos && parsed.viewAs != .todos))
                    ? direct.id
                    : nil
            } else if let rel = store.pathCatalog.resolveNoteLink(rawExtends, from: parentPath),
                      let relView = store.view(at: rel) {
                resolvedBaseView = relView
                initialBaseTag = relView.id
                missingOrChainedBase = (relView.extendsPath != nil || (relView.viewAs != .todos && parsed.viewAs != .todos))
                    ? relView.id
                    : nil
            } else {
                resolvedBaseView = nil
                initialBaseTag = normalizedExtends
                missingOrChainedBase = normalizedExtends
            }
        } else {
            resolvedBaseView = nil
            initialBaseTag = Self.customSourceTag
            missingOrChainedBase = nil
        }

        let effectiveSort = parsed.sort ?? resolvedBaseView?.sort ?? .defaultRecent
        let effectiveLayout = parsed.todoLayout ?? resolvedBaseView?.todoLayout ?? .nested
        let initialJSON = initialRawCode ?? InlineViewBlockParser.serialize(parsed)

        _preservedSpec = State(initialValue: parsed)
        _selectedBasePath = State(initialValue: initialBaseTag)
        _unresolvedInitialBasePath = State(initialValue: missingOrChainedBase)
        _customTitle = State(initialValue: parsed.title ?? "")
        _todoLayout = State(initialValue: effectiveLayout)
        _sortOption = State(initialValue: ViewResultsView<EmptyView>.todoSortOption(for: effectiveSort))
        _limit = State(initialValue: parsed.effectiveLimit)
        _filter = State(initialValue: parsed.filter ?? FilterGroup(id: "where"))
        _archived = State(initialValue: parsed.archived ?? resolvedBaseView?.archived ?? .exclude)
        _rawJSONText = State(initialValue: initialJSON)
        _lastSyncedJSON = State(initialValue: initialJSON)
    }

    private var availableBaseViews: [WorkspaceView] {
        store.allViews.filter { $0.extendsPath == nil && $0.viewAs == .todos }
    }

    private var isEditingNonTodoBlock: Bool {
        if let explicit = preservedSpec.viewAs, explicit != .todos {
            return true
        }
        if let base = store.view(at: selectedBasePath), base.viewAs != .todos, preservedSpec.viewAs == nil {
            return true
        }
        return false
    }

    private var hostDirectory: String? {
        let dir = WorkspacePath.parentDirectory(of: parentPath)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return dir.isEmpty ? nil : dir
    }

    private var isScopedToHostDirectory: Bool {
        guard let hostDirectory else { return false }
        return InlineViewFilterHelpers.isScopedToDirectory(filter, directory: hostDirectory)
    }

    private func buildSpecFromForm() -> InlineViewBlockSpec {
        let basePath = selectedBasePath == Self.customSourceTag ? nil : selectedBasePath
        let baseView = basePath.flatMap { store.view(at: $0) }
        let trimmedTitle = customTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let savedSort = Self.viewSort(for: sortOption)

        var spec = preservedSpec
        spec.extendsPath = basePath
        spec.title = trimmedTitle.isEmpty ? nil : trimmedTitle
        spec.filter = filter.children.isEmpty ? nil : filter
        spec.limit = limit

        if let baseView {
            // Preserve existing non-todo presentation instead of silently converting it to todos.
            if !isEditingNonTodoBlock {
                spec.viewAs = (baseView.viewAs == .todos) ? nil : .todos
                spec.todoLayout = (todoLayout == baseView.todoLayout) ? nil : todoLayout
            }
            if didEditSort {
                spec.sort = (savedSort == baseView.sort) ? nil : savedSort
            }
            spec.archived = (archived == baseView.archived) ? nil : archived
        } else if basePath == nil {
            if !isEditingNonTodoBlock {
                spec.viewAs = .todos
                spec.todoLayout = todoLayout
            }
            if didEditSort {
                spec.sort = (savedSort == .defaultRecent) ? nil : savedSort
            }
            spec.archived = (archived == .exclude) ? nil : archived
        }
        return spec
    }

    private struct PreviewQueryKey: Equatable {
        let selectedBasePath: String
        let filter: FilterGroup
        let archived: ArchiveFilterMode
        let rawJSONModified: Bool
        let rawSpec: InlineViewBlockSpec?
        let todosRevisionTick: Int
        let viewsDefinitionRevisionTick: Int
    }

    private var previewQueryKey: PreviewQueryKey {
        PreviewQueryKey(
            selectedBasePath: selectedBasePath,
            filter: filter,
            archived: archived,
            rawJSONModified: rawJSONModified,
            rawSpec: rawJSONModified ? InlineViewBlockParser.parse(rawJSONText) : nil,
            todosRevisionTick: store.todosRevisionTick,
            viewsDefinitionRevisionTick: store.viewsDefinitionRevisionTick
        )
    }

    private func recomputePreviewCount() {
        let spec: InlineViewBlockSpec?
        if rawJSONModified {
            spec = InlineViewBlockParser.parse(rawJSONText)
        } else {
            spec = buildSpecFromForm()
        }
        guard let spec,
              case .resolved(let view, _, _, _) = spec.resolve(in: store, hostPath: parentPath) else {
            cachedPreviewCount = nil
            return
        }
        cachedPreviewCount = store.evaluateView(view).matchingCount
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Source") {
                    Picker("View", selection: $selectedBasePath) {
                        Text("Custom Todo Query").tag(Self.customSourceTag)
                        if let unresolvedInitialBasePath,
                           !availableBaseViews.contains(where: { $0.id == unresolvedInitialBasePath }) {
                            Text("Current (\(unresolvedInitialBasePath))").tag(unresolvedInitialBasePath)
                        }
                        ForEach(availableBaseViews) { candidate in
                            Text(candidate.title).tag(candidate.id)
                        }
                    }
                    .onChange(of: selectedBasePath) { _, newValue in
                        if newValue == Self.customSourceTag {
                            if filter.children.isEmpty {
                                filter = InlineViewFilterHelpers.defaultCustomTodoFilter()
                            }
                            if preservedSpec.viewAs != nil && preservedSpec.viewAs != .todos {
                                preservedSpec.viewAs = .todos
                            }
                        } else if let base = store.view(at: newValue) {
                            todoLayout = base.todoLayout
                            sortOption = ViewResultsView<EmptyView>.todoSortOption(for: base.sort)
                            didEditSort = false
                            archived = base.archived
                        }
                        syncRawJSONFromForm()
                    }

                    TextField(
                        selectedBasePath == Self.customSourceTag
                            ? "Title (optional, defaults to Todos)"
                            : "Title override (optional)",
                        text: $customTitle
                    )
                    .onChange(of: customTitle) { _, _ in syncRawJSONFromForm() }
                }

                if !isEditingNonTodoBlock {
                    Section("Display") {
                        Picker("Layout", selection: $todoLayout) {
                            ForEach(TodoViewLayout.allCases) { layout in
                                Text(layout.label).tag(layout)
                            }
                        }
                        .pickerStyle(.segmented)
                        .onChange(of: todoLayout) { _, _ in syncRawJSONFromForm() }

                        Picker("Sort", selection: $sortOption) {
                            ForEach(TodoSortOption.allCases) { option in
                                Text(option.label).tag(option)
                            }
                        }
                        .onChange(of: sortOption) { _, _ in
                            didEditSort = true
                            syncRawJSONFromForm()
                        }

                        Stepper(value: $limit, in: InlineViewBlockSpec.minLimit...InlineViewBlockSpec.maxLimit) {
                            HStack {
                                Text("Show up to")
                                Spacer()
                                Text("\(limit) \(limit == 1 ? "item" : "items")")
                                    .foregroundStyle(.secondary)
                                    .monospacedDigit()
                            }
                        }
                        .onChange(of: limit) { _, _ in syncRawJSONFromForm() }
                    }
                }

                Section("Filters") {
                    if let hostDirectory {
                        Toggle("Only in \(hostDirectory)", isOn: Binding(
                            get: { isScopedToHostDirectory },
                            set: { enabled in
                                filter = InlineViewFilterHelpers.settingDirectoryScope(
                                    in: filter,
                                    enabled: enabled,
                                    directory: hostDirectory
                                )
                                syncRawJSONFromForm()
                            }
                        ))
                    }

                    Button {
                        showingFiltersSheet = true
                    } label: {
                        HStack {
                            Label("Filter Rules", systemImage: "line.3.horizontal.decrease.circle")
                            Spacer()
                            Text(filter.visibleEditorNodes.isEmpty ? "None" : "\(filter.visibleEditorNodes.count) active")
                                .foregroundStyle(.secondary)
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        }
                    }
                    .foregroundStyle(.primary)

                    if let count = cachedPreviewCount {
                        HStack {
                            Text(isEditingNonTodoBlock ? "Matching items" : "Matching todos")
                                .foregroundStyle(.secondary)
                            Spacer()
                            Text("\(count)")
                                .font(.subheadline.weight(.medium).monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                Section {
                    DisclosureGroup("Raw JSON", isExpanded: $isRawJSONExpanded) {
                        TextEditor(text: $rawJSONText)
                            .font(.system(.footnote, design: .monospaced))
                            .frame(minHeight: 120)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .onChange(of: rawJSONText) { _, newValue in
                                guard newValue != lastSyncedJSON else { return }
                                rawJSONModified = true
                                rawJSONError = InlineViewBlockParser.parse(newValue) == nil
                                    ? "Must be a valid spiti-view JSON object."
                                    : nil
                            }
                    }
                    if let rawJSONError {
                        Text(rawJSONError)
                            .font(.caption)
                            .foregroundStyle(HighContrastTint.overdueText)
                    }
                }
            }
            .navigationTitle(mode.navigationTitle)
            .navigationBarTitleDisplayMode(.inline)
            .onAppear { recomputePreviewCount() }
            .onChange(of: previewQueryKey) { _, _ in recomputePreviewCount() }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(mode.confirmTitle) {
                        let output: String
                        if rawJSONModified {
                            output = rawJSONText.trimmingCharacters(in: .whitespacesAndNewlines)
                        } else {
                            output = InlineViewBlockParser.serialize(buildSpecFromForm())
                        }
                        onSave(output)
                        dismiss()
                    }
                    .disabled(rawJSONModified && rawJSONError != nil)
                    .accessibilityIdentifier("inline-view-editor-save-button")
                }
            }
            .sheet(isPresented: $showingFiltersSheet) {
                FilterBuilderPopover(
                    store: store,
                    filter: $filter,
                    archived: $archived,
                    onFilterChanged: { syncRawJSONFromForm() }
                )
            }
        }
    }

    private func syncRawJSONFromForm() {
        rawJSONModified = false
        rawJSONError = nil
        let serialized = InlineViewBlockParser.serialize(buildSpecFromForm())
        lastSyncedJSON = serialized
        rawJSONText = serialized
    }

    private static func viewSort(for option: TodoSortOption) -> ViewSort {
        switch option {
        case .mostRecent: return ViewSort(field: .updatedAt, direction: .descending)
        case .oldestFirst: return ViewSort(field: .updatedAt, direction: .ascending)
        case .dueDate: return ViewSort(field: .due, direction: .ascending)
        case .pageName: return ViewSort(field: .title, direction: .ascending)
        case .mostTodos: return ViewSort(field: .matchingCount, direction: .descending)
        }
    }
}
