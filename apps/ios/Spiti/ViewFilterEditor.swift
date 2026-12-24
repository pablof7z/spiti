import SwiftUI

/// Helper extensions for editing top-level rules and nested groups in `FilterBuilderPopover`
/// and `ActiveFilterPillsBar`.
extension FilterGroup {
    var visibleEditorNodes: [FilterNode] {
        children.filter { node in
            switch node {
            case .rule:
                return true
            case .group(let sub):
                return !sub.visibleEditorNodes.isEmpty
            }
        }
    }

    func childGroup(id: String) -> FilterGroup? {
        for node in children {
            if case .group(let sub) = node, sub.id == id {
                return sub
            }
        }
        return nil
    }

    mutating func updateChildGroup(id: String, to updated: FilterGroup) {
        if let idx = children.firstIndex(where: {
            if case .group(let sub) = $0 { return sub.id == id }
            return false
        }) {
            if updated.visibleEditorNodes.isEmpty {
                children.remove(at: idx)
            } else {
                children[idx] = .group(updated)
            }
        } else if !updated.visibleEditorNodes.isEmpty {
            children.append(.group(updated))
        }
    }

    mutating func removeNode(id: String) {
        children.removeAll { $0.id == id }
    }
}

/// Filterable entries surfaced in the unified filter builder, driven by `FilterFieldDescriptor`.
enum FilterBuilderEntry: Identifiable, Hashable {
    case field(FilterField)
    case properties

    static let allCases: [FilterBuilderEntry] = [
        .field(.tags),
        .properties,
        .field(.mentions),
        .field(.status),
        .field(.type),
        .field(.path),
        .field(.createdAt),
        .field(.updatedAt),
        .field(.presence),
        .field(.lastPresence),
        .field(.text),
    ]

    var accessibilitySlug: String {
        switch self {
        case .properties: return "properties"
        case .field(let field): return field.accessibilitySlug
        }
    }

    var id: String { accessibilitySlug }

    var title: String {
        switch self {
        case .properties: return "Properties"
        case .field(let field): return field.builderTitle
        }
    }

    var systemImage: String {
        switch self {
        case .properties: return "list.bullet.rectangle"
        case .field(let field): return field.systemImage
        }
    }

    var criterion: FilterBuilderCriterion {
        switch self {
        case .properties: return .propertyKeyPicker
        case .field(let field): return .new(field)
        }
    }
}

/// Neutral, scrolling natural-language filter pills rendered inline (never in a sticky chrome box).
/// Tapping any pill opens a live-updating popover anchored directly to that pill (or medium sheet on iPhone).
struct ActiveFilterPillsBar: View {
    @ObservedObject var store: WorkspaceStore
    @Binding var filter: FilterGroup
    let openCompactCriterion: (FilterRule) -> Void
    var openCompactGroup: ((String) -> Void)? = nil
    var onFilterChanged: (() -> Void)? = nil

    private var visibleNodes: [FilterNode] {
        filter.visibleEditorNodes
    }

    var body: some View {
        if !visibleNodes.isEmpty {
            TagFlowLayout(spacing: 6) {
                ForEach(Array(visibleNodes.enumerated()), id: \.element.id) { position, node in
                    if position > 0 {
                        Button {
                            filter.match = (filter.match == .all) ? .any : .all
                            onFilterChanged?()
                        } label: {
                            Text(filter.match == .all ? "and" : "or")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 4)
                                .padding(.vertical, 4)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Switch filter connector, currently \(filter.match == .all ? "and" : "or")")
                        .accessibilityIdentifier("filter-connector-\(position)")
                    }

                    switch node {
                    case .rule(let rule):
                        FilterCriterionPill(
                            store: store,
                            filter: $filter,
                            rule: rule,
                            openCompactCriterion: openCompactCriterion,
                            onFilterChanged: onFilterChanged
                        )
                    case .group(let subGroup):
                        FilterGroupPill(
                            store: store,
                            parentFilter: $filter,
                            group: subGroup,
                            openCompactGroup: openCompactGroup,
                            onFilterChanged: onFilterChanged
                        )
                    }
                }
            }
        }
    }
}

private struct FilterGroupPill: View {
    @ObservedObject var store: WorkspaceStore
    @Binding var parentFilter: FilterGroup
    let group: FilterGroup
    var openCompactGroup: ((String) -> Void)? = nil
    var onFilterChanged: (() -> Void)? = nil

    @State private var isEditingPopover = false
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    private var phrase: String {
        let summary = ViewRuleFormatter.englishSummary(for: group, roster: store.roster)
        return summary.isEmpty ? "Group" : summary
    }

    private var groupBinding: Binding<FilterGroup> {
        Binding(
            get: { parentFilter.childGroup(id: group.id) ?? group },
            set: { updated in
                parentFilter.updateChildGroup(id: group.id, to: updated)
                onFilterChanged?()
            }
        )
    }

    var body: some View {
        HStack(spacing: 4) {
            Button {
                if horizontalSizeClass == .compact, let openCompactGroup {
                    openCompactGroup(group.id)
                } else {
                    isEditingPopover = true
                }
            } label: {
                Text(phrase)
                    .font(.subheadline)
                    .foregroundStyle(Color.primary)
                    .lineLimit(1)
            }
            .buttonStyle(.plain)

            Button {
                parentFilter.removeNode(id: group.id)
                onFilterChanged?()
            } label: {
                Image(systemName: "xmark")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(2)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Remove \(phrase)")
        }
        .padding(.leading, 10)
        .padding(.trailing, 7)
        .padding(.vertical, 5)
        .background(Color(.secondarySystemFill), in: Capsule())
        .accessibilityElement(children: .contain)
        .popover(isPresented: $isEditingPopover) {
            FilterBuilderPopover(
                store: store,
                filter: groupBinding,
                onFilterChanged: onFilterChanged
            )
        }
    }
}

private struct FilterCriterionPill: View {
    @ObservedObject var store: WorkspaceStore
    @Binding var filter: FilterGroup
    let rule: FilterRule
    let openCompactCriterion: (FilterRule) -> Void
    var onFilterChanged: (() -> Void)? = nil

    @State private var isEditingPopover = false
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    private var phrase: String {
        ViewRuleFormatter.englishPhrase(for: rule, roster: store.roster)
    }

    private var isNegated: Bool {
        rule.op.isNegated
    }

    var body: some View {
        HStack(spacing: 4) {
            Button {
                if horizontalSizeClass == .compact {
                    openCompactCriterion(rule)
                } else {
                    isEditingPopover = true
                }
            } label: {
                Text(phrase)
                    .font(.subheadline)
                    .foregroundStyle(isNegated ? Color.red : Color.primary)
                    .lineLimit(1)
            }
            .buttonStyle(.plain)

            Button {
                removeRule()
            } label: {
                Image(systemName: "xmark")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(2)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Remove \(phrase)")
        }
        .padding(.leading, 10)
        .padding(.trailing, 7)
        .padding(.vertical, 5)
        .background(
            isNegated ? Color.red.opacity(0.10) : Color(.secondarySystemFill),
            in: Capsule()
        )
        .accessibilityElement(children: .contain)
        .popover(isPresented: $isEditingPopover) {
            StandaloneFilterCriterionEditor(
                store: store,
                filter: $filter,
                rule: rule,
                onFilterChanged: onFilterChanged
            )
        }
    }

    private func removeRule() {
        filter.children.removeAll { node in
            if case .rule(let r) = node { return r.id == rule.id }
            return false
        }
        onFilterChanged?()
    }
}

enum CompactFilterEditor: Identifiable {
    case builder
    case criterion(FilterRule)
    case group(String)

    var id: String {
        switch self {
        case .builder: "builder"
        case .criterion(let rule): "criterion-\(rule.id)"
        case .group(let groupID): "group-\(groupID)"
        }
    }
}

extension View {
    /// Keep the compact sheet attached to the screen while the toolbar and result rows update.
    func compactFilterSheet(
        item: Binding<CompactFilterEditor?>,
        store: WorkspaceStore,
        filter: Binding<FilterGroup>,
        onFilterChanged: (() -> Void)? = nil
    ) -> some View {
        sheet(item: item) { editor in
            switch editor {
            case .builder:
                FilterBuilderPopover(store: store, filter: filter, onFilterChanged: onFilterChanged)
            case .criterion(let rule):
                StandaloneFilterCriterionEditor(
                    store: store,
                    filter: filter,
                    rule: rule,
                    onFilterChanged: onFilterChanged
                )
            case .group(let groupID):
                let groupBinding = Binding<FilterGroup>(
                    get: { filter.wrappedValue.childGroup(id: groupID) ?? FilterGroup(id: groupID) },
                    set: { updated in
                        filter.wrappedValue.updateChildGroup(id: groupID, to: updated)
                        onFilterChanged?()
                    }
                )
                FilterBuilderPopover(store: store, filter: groupBinding, onFilterChanged: onFilterChanged)
            }
        }
    }
}

private struct StandaloneFilterCriterionEditor: View {
    let store: WorkspaceStore
    @Binding var filter: FilterGroup
    let rule: FilterRule
    var onFilterChanged: (() -> Void)? = nil

    var body: some View {
        NavigationStack {
            FilterCriterionEditorView(
                store: store,
                filter: $filter,
                existingRuleID: rule.id,
                field: rule.field,
                initialRule: rule,
                isStandalone: true,
                onFilterChanged: onFilterChanged
            )
        }
        .frame(minWidth: 320, idealWidth: 360, minHeight: 360, idealHeight: 460)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}

/// Unified live-updating Filter popover (iPad / Mac) & medium-detent sheet (iPhone).
/// Lets users browse active filters, drill into any category, and toggle multiple criteria
/// in one continuous NavigationStack without stacking modal sheets.
extension EnvironmentValues {
    @Entry var permitsRelativeViewPaths = false
    @Entry var filterPresentation: ViewPresentation = .notes
}

struct FilterBuilderPopover: View {
    @ObservedObject var store: WorkspaceStore
    @Binding var filter: FilterGroup
    var permitsRelativePaths = false
    var onFilterChanged: (() -> Void)? = nil

    @State private var navigationPath = NavigationPath()

    var body: some View {
        NavigationStack(path: $navigationPath) {
            FilterGroupBuilderList(
                store: store,
                filter: $filter,
                navigationPath: $navigationPath,
                title: "Filters",
                isRoot: true,
                onFilterChanged: onFilterChanged
            )
        }
        .environment(\.permitsRelativeViewPaths, permitsRelativePaths)
        .frame(minWidth: 320, idealWidth: 360, minHeight: 380, idealHeight: 500)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}

enum FilterBuilderCriterion: Hashable {
    case new(FilterField)
    case propertyKeyPicker
    case existing(FilterRule)
    case group(String)
}

/// Shared active-filter rows rendered by both `FilterGroupBuilderList` (board/view filters)
/// and `KanbanColumnRuleEditorView` (column matching rules).
struct FilterBuilderActiveRows: View {
    @ObservedObject var store: WorkspaceStore
    @Binding var filter: FilterGroup
    var onFilterChanged: (() -> Void)? = nil

    private var visibleNodes: [FilterNode] {
        filter.visibleEditorNodes
    }

    var body: some View {
        ForEach(visibleNodes) { node in
            switch node {
            case .rule(let rule):
                NavigationLink(value: FilterBuilderCriterion.existing(rule)) {
                    Text(ViewRuleFormatter.englishPhrase(for: rule, roster: store.roster))
                        .foregroundStyle(rule.op.isNegated ? Color.red : Color.primary)
                        .lineLimit(2)
                }
                .swipeActions(edge: .trailing) {
                    Button(role: .destructive) {
                        filter.removeNode(id: rule.id)
                        onFilterChanged?()
                    } label: {
                        Label("Remove", systemImage: "trash")
                    }
                }
            case .group(let subGroup):
                NavigationLink(value: FilterBuilderCriterion.group(subGroup.id)) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(ViewRuleFormatter.englishSummary(for: subGroup, roster: store.roster))
                            .foregroundStyle(.primary)
                            .lineLimit(2)
                        Text(subGroup.match == .any ? "Match any" : "Match all")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .swipeActions(edge: .trailing) {
                    Button(role: .destructive) {
                        filter.removeNode(id: subGroup.id)
                        onFilterChanged?()
                    } label: {
                        Label("Remove", systemImage: "trash")
                    }
                }
            }
        }

        if visibleNodes.count > 1 {
            Toggle(
                "Match any filter",
                isOn: Binding(
                    get: { filter.match == .any },
                    set: { isAny in
                        filter.match = isAny ? .any : .all
                        onFilterChanged?()
                    }
                )
            )
            .toggleStyle(.switch)
            .accessibilityIdentifier("filter-match-any-toggle")
        }
    }
}

/// Shared "Add Filter" category rows rendered by both `FilterGroupBuilderList` and `KanbanColumnRuleEditorView`.
struct FilterBuilderCategoryRows: View {
    var body: some View {
        ForEach(FilterBuilderEntry.allCases) { entry in
            NavigationLink(value: entry.criterion) {
                Label(entry.title, systemImage: entry.systemImage)
                    .foregroundStyle(.primary)
            }
            .accessibilityIdentifier("filter-category-\(entry.accessibilitySlug)")
        }
    }
}

extension View {
    /// Attaches the shared `.navigationDestination(for: FilterBuilderCriterion.self)` routes
    /// used by both `FilterGroupBuilderList` (board/view filters) and `KanbanColumnRuleEditorView`.
    func filterBuilderNavigationDestinations(
        store: WorkspaceStore,
        filter: Binding<FilterGroup>,
        navigationPath: Binding<NavigationPath>? = nil,
        onFilterChanged: (() -> Void)? = nil
    ) -> some View {
        navigationDestination(for: FilterBuilderCriterion.self) { criterion in
            switch criterion {
            case .new(let field):
                FilterCriterionEditorView(
                    store: store,
                    filter: filter,
                    existingRuleID: nil,
                    field: field,
                    initialRule: nil,
                    onFilterChanged: onFilterChanged
                )
            case .propertyKeyPicker:
                PropertyKeyPickerView(
                    store: store,
                    onSubmitKey: { key in
                        navigationPath?.wrappedValue.append(FilterBuilderCriterion.new(.property(key)))
                    }
                )
            case .existing(let rule):
                FilterCriterionEditorView(
                    store: store,
                    filter: filter,
                    existingRuleID: rule.id,
                    field: rule.field,
                    initialRule: rule,
                    onFilterChanged: onFilterChanged
                )
            case .group(let groupID):
                if let navigationPath {
                    let childBinding = Binding<FilterGroup>(
                        get: { filter.wrappedValue.childGroup(id: groupID) ?? FilterGroup(id: groupID) },
                        set: { updated in
                            filter.wrappedValue.updateChildGroup(id: groupID, to: updated)
                            onFilterChanged?()
                        }
                    )
                    FilterGroupBuilderList(
                        store: store,
                        filter: childBinding,
                        navigationPath: navigationPath,
                        title: "Filter Group",
                        isRoot: false,
                        onFilterChanged: onFilterChanged
                    )
                }
            }
        }
    }
}

/// Embedded View Filters settings pane contributed to the unified `PathSettingsSheet`.
struct ViewFiltersSettingsContentView: View {
    @ObservedObject var store: WorkspaceStore
    @Binding var filter: FilterGroup
    @Binding var navigationPath: NavigationPath
    var onFilterChanged: (() -> Void)? = nil

    var body: some View {
        FilterGroupBuilderList(
            store: store,
            filter: $filter,
            navigationPath: $navigationPath,
            title: "Filters",
            isRoot: true,
            showsDoneButton: false,
            onFilterChanged: onFilterChanged
        )
    }
}

private struct FilterGroupBuilderList: View {
    @ObservedObject var store: WorkspaceStore
    @Binding var filter: FilterGroup
    @Binding var navigationPath: NavigationPath
    let title: String
    let isRoot: Bool
    var showsDoneButton: Bool = true
    var onFilterChanged: (() -> Void)? = nil

    @Environment(\.dismiss) private var dismiss

    private var visibleNodes: [FilterNode] {
        filter.visibleEditorNodes
    }

    private var hasActiveFilters: Bool {
        !visibleNodes.isEmpty
    }

    var body: some View {
        List {
            if hasActiveFilters {
                Section("Active") {
                    FilterBuilderActiveRows(
                        store: store,
                        filter: $filter,
                        onFilterChanged: onFilterChanged
                    )
                }
            }

            Section(hasActiveFilters ? "Add Filter" : "Filter By") {
                FilterBuilderCategoryRows()
            }
        }
        .listStyle(.insetGrouped)
        .accessibilityIdentifier("filter-builder-list")
        .filterBuilderNavigationDestinations(
            store: store,
            filter: $filter,
            navigationPath: $navigationPath,
            onFilterChanged: onFilterChanged
        )
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if hasActiveFilters {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Clear") {
                        filter.children.removeAll()
                        onFilterChanged?()
                    }
                    .accessibilityIdentifier("filter-builder-clear")
                }
            }
            if isRoot && showsDoneButton {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        dismiss()
                    }
                    .buttonStyle(.glassProminent)
                    .tint(Color.spitiAccent)
                    .accessibilityIdentifier("filter-builder-done")
                }
            }
        }
    }
}
