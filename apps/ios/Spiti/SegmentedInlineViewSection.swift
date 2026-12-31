import SpitiExtensionPoints
import SpitiDesignSystem
import SwiftUI
import UIKit
import SpitiCore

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
        guard rule.field == .path, rule.value.maxPathDepth == nil else { return false }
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
    let store: WorkspaceStore
    let sync: WorkspaceSyncCoordinator?
    let parentPath: String
    let appearance: AppearanceSettings
    let accentColor: Color
    let allowsEditing: Bool
    var isSelected: Bool = false

    let onOpenPage: (String) -> Void
    let onOpenSubNote: ((PendingSubNote) -> Void)?
    let onUpdateRawCode: (_ expected: String, _ updated: String) -> Bool
    let onDelete: () -> Bool
    var onSelect: (() -> Void)? = nil

    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.openURL) private var openURL
    @Environment(\.extensionNavigation) private var pluginNavigation
    @Environment(\.activeWorkspaceLayoutScope) private var layoutScope
    #if targetEnvironment(macCatalyst)
    @Environment(\.workspaceOpenLinkInSplit) private var openLinkInSplit
    @Environment(\.workspaceOpenResolvedNote) private var openResolvedNote
    @Environment(\.workspaceOpenWebLink) private var openWebLink
    #endif

    @State private var sessionCompletedIDs: Set<String> = []
    @State private var failedSaves: [String: WorkspaceStore.TodoBranchEdit] = [:]
    @State private var staleAction = false
    @State private var showsEditorSheet = false
    @State private var cache = EvaluationCache()
    @State private var liveSignalRevision: UInt64 = 0

    private struct ResolutionKey: Equatable {
        let rawCode: String
        let hostPath: String
        let directory: CanonicalLogicalPath?
        let viewsRevision: Int
    }

    private struct PreparedState {
        let spec: InlineViewBlockSpec?
        let resolution: InlineViewResolution?
        let pathError: String?
    }

    private final class EvaluationCache {
        var resolutionKey: ResolutionKey?
        var prepared: PreparedState?
        var key: WorkspaceStore.ViewEvaluationKey?
        var evaluation: ViewEvaluationResult?
        var outlineIDs: Set<String> = []
        var outline: WorkspaceTodoOutline?
    }

    private func cachedState() -> PreparedState {
        let directory = store.pathCatalog.containingDirectory(forStorage: parentPath)
        let key = ResolutionKey(
            rawCode: rawCode, hostPath: parentPath, directory: directory,
            viewsRevision: store.viewsDefinitionRevisionTick
        )
        if cache.resolutionKey == key, let state = cache.prepared { return state }

        let spec = InlineViewBlockParser.parse(rawCode)
        let prepared: PreparedState
        do {
            let resolved = try store.evaluateInlineView(
                hostPath: parentPath,
                blockJSON: rawCode,
                candidatePath: "__resolve_only__"
            )
            prepared = PreparedState(
                spec: spec,
                resolution: .resolved(
                    view: resolved.resolvedView,
                    baseViewPath: resolved.baseViewPath,
                    hasInlineOverrides: resolved.hasInlineOverrides
                ),
                pathError: nil
            )
        } catch ViewQueryError.missingBase(_, let missingPath) {
            prepared = PreparedState(
                spec: spec,
                resolution: .unresolvedBase(missingPath: missingPath),
                pathError: nil
            )
        } catch ViewQueryError.chainedBase(_, let basePath) {
            prepared = PreparedState(
                spec: spec,
                resolution: .chainedExtensionNotAllowed(basePath: basePath),
                pathError: nil
            )
        } catch {
            prepared = PreparedState(spec: spec, resolution: nil, pathError: error.localizedDescription)
        }
        cache.resolutionKey = key
        cache.prepared = prepared
        return prepared
    }

    private func evaluated(_ view: WorkspaceView) -> ViewEvaluationResult {
        let key = store.viewEvaluationKey(for: view, liveSignalRevision: liveSignalRevision)
        if cache.key == key, let evaluation = cache.evaluation { return evaluation }
        let evaluation: ViewEvaluationResult
        do {
            evaluation = try store.evaluateInlineView(
                hostPath: parentPath,
                blockJSON: rawCode
            ).result
        } catch {
            evaluation = ViewEvaluationResult(
                entries: [],
                todoGroups: [],
                calendarItems: [],
                matchingNotePaths: [],
                matchingCount: 0,
                hasUnread: false,
                executionError: error.localizedDescription
            )
        }
        cache.key = key
        cache.evaluation = evaluation
        cache.outline = nil
        return evaluation
    }

    private func todoOutline(for view: WorkspaceView, evaluation: ViewEvaluationResult) -> WorkspaceTodoOutline {
        if let outline = cache.outline, cache.outlineIDs == sessionCompletedIDs { return outline }
        var allowed = Set(evaluation.todoGroups.flatMap(\.items).map(\.id))
        allowed.formUnion(sessionCompletedIDs)
        let outline = store.index.todoOutline(
            sort: view.sort,
            sortContext: store.currentItemSortContext,
            scope: .home,
            sessionCompletedIDs: sessionCompletedIDs,
            includeHiddenCompleted: false,
            allowedItemIDs: allowed,
            nonMatchingItemIDs: [],
            includeMatchedCompletedInSections: evaluation.todoGroups.contains { $0.items.contains(where: \.isChecked) }
        )
        cache.outline = outline
        cache.outlineIDs = sessionCompletedIDs
        return outline
    }

    var body: some View {
        let _ = store.todosRevisionTick
        let _ = store.viewsDefinitionRevisionTick
        let prepared = cachedState()
        let liveDependency: ViewLiveDependency = {
            if case .resolved(let view, _, _) = prepared.resolution {
                return ViewLiveDependency.extract(from: view)
            }
            return .none
        }()

        VStack(alignment: .leading, spacing: 0) {
            if let resolution = prepared.resolution {
                switch resolution {
                case .resolved(let view, _, _):
                    if allowsEditing && isSelected {
                        optionsMenuRow(view: view, spec: prepared.spec)
                    }
                    if view.viewAs == .todos || view.viewAs == .notes {
                        let evaluation = evaluated(view)
                        if let error = evaluation.executionError {
                            errorCardBody(title: "Invalid Inline View", message: error)
                        } else if view.viewAs == .todos {
                            let outline = todoOutline(for: view, evaluation: evaluation)
                            failedSaveBannerIfNeeded
                            todoBody(view: view, outline: outline)
                        } else {
                            notesBody(view: view, entries: evaluation.entries)
                        }
                    } else {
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
                    title: prepared.pathError == nil ? "Invalid Inline View" : "Invalid View Path",
                    message: prepared.pathError ?? "This view block couldn’t be parsed."
                )
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("segmented-inline-view")
        .onChange(of: rawCode) { _, _ in
            sessionCompletedIDs.removeAll()
            failedSaves.removeAll()
        }
        .onChange(of: parentPath) { _, _ in
            sessionCompletedIDs.removeAll()
            failedSaves.removeAll()
        }
        .alert("Checklist changed", isPresented: $staleAction) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Review the current checklist and try again.")
        }
        .onReceive(store.livePropertySignalBus.publisher(for: liveDependency)) {
            liveSignalRevision &+= 1
        }
        .sheet(isPresented: $showsEditorSheet) {
            InlineViewBlockEditorSheet(
                store: store,
                parentPath: parentPath,
                initialRawCode: rawCode,
                mode: .edit,
                onSave: { expected, updated in
                    guard let expected else { return false }
                    return onUpdateRawCode(expected, updated)
                }
            )
        }
    }

    @ViewBuilder
    private func notesBody(view: WorkspaceView, entries: [WorkspaceEntrySummary]) -> some View {
        if entries.isEmpty {
            HStack(spacing: 8) {
                Text("No matching notes.")
                    .foregroundStyle(.secondary)
                Spacer(minLength: 8)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            .contentShape(Rectangle())
            .onTapGesture {
                if allowsEditing {
                    onSelect?()
                }
            }
            .accessibilityIdentifier("inline-view-no-matching-notes")
        } else if view.notesLayout == .cards {
            NotesCardGridView(entries: entries, nonMatchingPaths: [], onSelectPath: onOpenPage)
        } else {
            NotesResultList(
                entries: entries, store: store, sync: sync, view: view,
                hostPath: parentPath, rowAccessibilityIDPrefix: "inline-view-note-",
                onOpenPage: onOpenPage
            )
        }
    }

    // MARK: - Options Menu

    private func optionsMenuRow(
        view: WorkspaceView,
        spec: InlineViewBlockSpec?
    ) -> some View {
        HStack(spacing: 0) {
            Spacer(minLength: 0)
            Menu {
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
                                _ = onUpdateRawCode(rawCode, InlineViewBlockParser.serialize(updated))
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
                    _ = onDelete()
                } label: {
                    Label("Remove View", systemImage: "trash")
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 32, minHeight: 32)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Inline view options")
            .accessibilityIdentifier("inline-view-menu-button")
        }
        .padding(.horizontal, 20)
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
            .padding(.horizontal, 20)
            .padding(.vertical, 8)
            Divider()
                .overlay(Color(uiColor: .separator).opacity(0.35))
        }
    }

    // MARK: - Todo Body

    @ViewBuilder
    private func todoBody(
        view: WorkspaceView,
        outline: WorkspaceTodoOutline
    ) -> some View {
        let visibleSections = view.todoLayout == .list
            ? outline.sections
            : outline.sections.filter { !$0.rows.isEmpty || !$0.recentlyCompletedRows.isEmpty }

        if visibleSections.isEmpty {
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
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
            .accessibilityIdentifier("inline-view-empty-state")
        } else if view.todoLayout == .list {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(visibleSections.enumerated()), id: \.element.id) { idx, section in
                    if idx > 0 {
                        Divider()
                            .padding(.leading, 20)
                            .overlay(Color(uiColor: .separator).opacity(0.25))
                    }
                    inlineListRow(section: section)
                }
            }
        } else {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(visibleSections.enumerated()), id: \.element.id) { idx, section in
                    VStack(alignment: .leading, spacing: 0) {
                        TodoSectionHeaderRow(
                            section: section,
                            activeScope: .home,
                            index: store.index,
                            onOpenPage: onOpenPage
                        )
                        .padding(.horizontal, 20)
                        .padding(.top, idx == 0 ? 10 : 12)
                        .padding(.bottom, 2)

                        ForEach(section.rows) { row in
                            inlineTodoRow(
                                row: row,
                                sectionTitle: section.page.title,
                                todoLayout: view.todoLayout
                            )
                        }

                        ForEach(section.recentlyCompletedRows) { row in
                            inlineTodoRow(
                                row: row,
                                sectionTitle: section.page.title,
                                todoLayout: view.todoLayout
                            )
                        }
                    }
                    .padding(.bottom, 2)
                }
            }
        }
    }

    private func inlineListRow(section: WorkspaceTodoOutline.Section) -> some View {
        let group = section.page
        let breadcrumb = layoutScope.relativeBreadcrumbString(forStoragePath: group.pagePath, in: store.index)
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
                    if let breadcrumb {
                        Text(breadcrumb)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(typeSize.isAccessibilitySize ? nil : 1)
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
            .padding(.horizontal, 20)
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
                    linkPresentationRevision: store.pluginHost.linkPresentationInvalidator.revision,
                    resolveLinkPresentation: { store.linkPresentation(for: $0, from: item.pagePath) },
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
                OpenDispositionContextMenuButtons(
                    dispositions: [.splitRight, .splitDown, .newTab, .newWindow],
                    surface: .note,
                    capabilities: .allPaneTargets()
                ) { disposition in
                    openLinkInSplit(rootTarget, disposition)
                }
            }
            #endif
        }
    }

    // MARK: - Fallback / Error States

    private func unsupportedPresentationBody(view: WorkspaceView) -> some View {
        HStack(alignment: .center, spacing: 10) {
            Text("Inline views currently support Notes and Todos (\(view.viewAs.label.lowercased()) is not supported inline).")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
        }
        .padding(.horizontal, 20)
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
        .background(
            Color(uiColor: .secondarySystemBackground).opacity(0.75),
            in: RoundedRectangle(cornerRadius: 14, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color(uiColor: .separator).opacity(0.35), lineWidth: 0.5)
        )
        .padding(.horizontal, 20)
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
        let webLinkHandler: ((URL, Disposition) -> Void)? = nil
        #endif
        WorkspaceNavigator.openWorkspaceLink(
            target,
            from: sourcePath,
            store: store,
            surface: .note,
            pluginNavigation: pluginNavigation,
            openURL: openURL,
            openWebLink: webLinkHandler,
            onOpenNote: { resolved, disposition in
                #if targetEnvironment(macCatalyst)
                if disposition != .currentPane, let openResolvedNote {
                    openResolvedNote(WorkspaceResolvedNoteTarget(path: resolved), disposition)
                    return
                }
                #endif
                onOpenPage(resolved)
            }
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
}

// MARK: - Structured Inline View Block Editor Sheet
