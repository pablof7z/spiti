import SwiftUI

enum WorkspaceFilterHelpers {
    static func availablePersonChoices(
        roster: HouseholdRoster?,
        facets: WorkspaceFilterFacets
    ) -> [(id: UUID, label: String)] {
        var choicesByID: [UUID: String] = [:]
        if let roster {
            for member in roster.choices {
                choicesByID[member.id] = member.choiceLabel(in: roster)
            }
        }
        for id in facets.mentionedMemberIDs where choicesByID[id] == nil {
            if let member = roster?.members.first(where: { $0.id == id }) {
                let name = roster.map { member.choiceLabel(in: $0) } ?? member.name
                choicesByID[id] = member.active ? name : "\(name) (former)"
            } else if let fallback = facets.fallbackNamesByMemberID[id] {
                choicesByID[id] = fallback
            }
        }
        return choicesByID
            .map { (id: $0.key, label: $0.value) }
            .sorted { lhs, rhs in
                let order = lhs.label.localizedCaseInsensitiveCompare(rhs.label)
                return order == .orderedSame ? lhs.id.uuidString < rhs.id.uuidString : order == .orderedAscending
            }
    }

    static func resolveLaunchPersonFilter(
        pendingPersonQuery: String?,
        roster: HouseholdRoster?,
        facets: WorkspaceFilterFacets,
        filter: inout WorkspaceFilterState
    ) {
        guard let rawQuery = pendingPersonQuery?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawQuery.isEmpty else { return }
        let lower = rawQuery.lowercased()
        if lower == "me" || lower == "mine" {
            if let me = roster?.currentMember {
                filter.person = .member(me.id)
            }
            return
        }
        if let member = roster?.members.first(where: { $0.name.lowercased() == lower }) {
            filter.person = .member(member.id)
            return
        }
        if let match = facets.fallbackNamesByMemberID.first(where: { $0.value.lowercased() == lower }) {
            filter.person = .member(match.key)
        }
    }

    static func scopeLabel(_ scope: WorkspaceScopeFilter, facets: WorkspaceFilterFacets) -> String {
        switch scope {
        case .all:
            return "All Pages"
        case .notesOnly:
            return "Notes"
        case .contactsOnly:
            return "Contacts"
        case .folder(let folder):
            return folder
        case .page(let path):
            return facets.pages.first(where: { $0.path.caseInsensitiveCompare(path) == .orderedSame })?.title
                ?? WorkspacePath.displayName(for: path)
        }
    }
}

struct WorkspaceFilterMenu: View {
    @Binding var filter: WorkspaceFilterState
    let facets: WorkspaceFilterFacets
    let currentMember: HouseholdMember?
    let personChoices: [(id: UUID, label: String)]
    let showsPersonFilter: Bool
    let accessibilityIDPrefix: String

    private var tagsSubtitle: String? {
        guard !filter.selectedTags.isEmpty else { return nil }
        if filter.selectedTags.count == 1, let only = filter.sortedSelectedTags.first {
            return "#\(only)"
        }
        return "\(filter.selectedTags.count) selected"
    }

    private var personLabel: String? {
        switch filter.person {
        case .all:
            return nil
        case .unassigned:
            return "Unassigned"
        case .member(let id):
            if id == currentMember?.id {
                return "Mine"
            }
            return personChoices.first(where: { $0.id == id })?.label ?? "Person"
        }
    }

    var body: some View {
        Menu {
            if !facets.tags.isEmpty {
                if facets.tags.count <= 6 {
                    Section("Tags") {
                        ForEach(facets.tags) { tag in
                            tagToggleRow(tag)
                        }
                    }
                } else {
                    Menu {
                        ForEach(facets.tags) { tag in
                            tagToggleRow(tag)
                        }
                        if !filter.selectedTags.isEmpty {
                            Divider()
                            Button(role: .destructive) {
                                filter.selectedTags.removeAll()
                            } label: {
                                Label("Clear Tags", systemImage: "xmark.circle")
                            }
                        }
                    } label: {
                        if let subtitle = tagsSubtitle {
                            Label("Tags: \(subtitle)", systemImage: "tag")
                        } else {
                            Label("Tags", systemImage: "tag")
                        }
                    }
                    .accessibilityIdentifier("\(accessibilityIDPrefix)-filter-menu-tags")
                }
            }

            Menu {
                Picker("Due", selection: $filter.due) {
                    ForEach(WorkspaceDueFilter.allCases) { option in
                        Text(option.label)
                            .tag(option)
                            .accessibilityIdentifier("\(accessibilityIDPrefix)-filter-due-\(option.rawValue)")
                    }
                }
            } label: {
                if filter.due != .all {
                    Label("Due: \(filter.due.chipLabel)", systemImage: "calendar.badge.clock")
                } else {
                    Label("Due", systemImage: "calendar.badge.clock")
                }
            }
            .accessibilityIdentifier("\(accessibilityIDPrefix)-filter-menu-due")

            if showsPersonFilter {
                Menu {
                    personMenuItem(
                        title: "Anyone",
                        isSelected: filter.person == .all,
                        accessibilityID: "\(accessibilityIDPrefix)-filter-person-all"
                    ) {
                        filter.person = .all
                    }

                    if let me = currentMember {
                        personMenuItem(
                            title: "Mine (\(me.name))",
                            isSelected: filter.person == .member(me.id),
                            accessibilityID: "\(accessibilityIDPrefix)-filter-person-mine"
                        ) {
                            filter.person = .member(me.id)
                        }
                    }

                    ForEach(personChoices.filter { $0.id != currentMember?.id }, id: \.id) { choice in
                        personMenuItem(
                            title: choice.label,
                            isSelected: filter.person == .member(choice.id),
                            accessibilityID: "\(accessibilityIDPrefix)-filter-person-\(choice.id.uuidString)"
                        ) {
                            filter.person = .member(choice.id)
                        }
                    }

                    personMenuItem(
                        title: "Unassigned",
                        isSelected: filter.person == .unassigned,
                        accessibilityID: "\(accessibilityIDPrefix)-filter-person-unassigned"
                    ) {
                        filter.person = .unassigned
                    }
                } label: {
                    if let personLabel {
                        Label("Person: \(personLabel)", systemImage: "person")
                    } else {
                        Label("Person", systemImage: "person")
                    }
                }
                .accessibilityIdentifier("\(accessibilityIDPrefix)-filter-menu-person")
            }

            Menu {
                scopeMenuItem(
                    title: "All Pages",
                    isSelected: filter.scope == .all,
                    accessibilityID: "\(accessibilityIDPrefix)-filter-scope-all"
                ) {
                    filter.scope = .all
                }
                scopeMenuItem(
                    title: "Notes Only",
                    isSelected: filter.scope == .notesOnly,
                    accessibilityID: "\(accessibilityIDPrefix)-filter-scope-notes"
                ) {
                    filter.scope = .notesOnly
                }
                scopeMenuItem(
                    title: "Contacts Only",
                    isSelected: filter.scope == .contactsOnly,
                    accessibilityID: "\(accessibilityIDPrefix)-filter-scope-contacts"
                ) {
                    filter.scope = .contactsOnly
                }

                if !facets.folders.isEmpty {
                    Section("Folders") {
                        ForEach(facets.folders, id: \.self) { folder in
                            scopeMenuItem(
                                title: folder,
                                isSelected: filter.scope == .folder(folder),
                                accessibilityID: "\(accessibilityIDPrefix)-filter-scope-folder-\(folder)"
                            ) {
                                filter.scope = .folder(folder)
                            }
                        }
                    }
                }

                if !facets.pages.isEmpty {
                    Menu {
                        ForEach(facets.pages) { page in
                            scopeMenuItem(
                                title: "\(page.title) (\(page.count))",
                                isSelected: filter.scope == .page(page.path),
                                accessibilityID: "\(accessibilityIDPrefix)-filter-scope-page-\(page.path)"
                            ) {
                                filter.scope = .page(page.path)
                            }
                        }
                    } label: {
                        Label("Page", systemImage: "doc.text")
                    }
                }
            } label: {
                if filter.scope != .all {
                    Label("Scope: \(WorkspaceFilterHelpers.scopeLabel(filter.scope, facets: facets))", systemImage: "folder")
                } else {
                    Label("Scope", systemImage: "folder")
                }
            }
            .accessibilityIdentifier("\(accessibilityIDPrefix)-filter-menu-scope")

            if filter.hasFacetFilters {
                Divider()
                Button(role: .destructive) {
                    filter.resetFacets()
                } label: {
                    Label("Clear Filters", systemImage: "xmark.circle")
                }
                .accessibilityIdentifier("\(accessibilityIDPrefix)-filter-reset")
            }
        } label: {
            Label(
                "Filter",
                systemImage: filter.hasFacetFilters
                    ? "line.3.horizontal.decrease.circle.fill"
                    : "line.3.horizontal.decrease.circle"
            )
        }
        .menuIndicator(.hidden)
        .tint(filter.hasFacetFilters ? HighContrastTint.accent : nil)
        .accessibilityLabel("Filter")
        .accessibilityValue(filter.hasFacetFilters ? "\(filter.activeFacetCount) active" : "None")
        .accessibilityIdentifier("\(accessibilityIDPrefix)-filter-button")
    }

    @ViewBuilder
    private func tagToggleRow(_ tag: WorkspaceTagSummary) -> some View {
        Toggle(
            "#\(tag.tag) (\(tag.count))",
            isOn: Binding(
                get: { filter.selectedTags.contains(tag.tag) },
                set: { selected in
                    if selected {
                        filter.selectedTags.insert(tag.tag)
                    } else {
                        filter.selectedTags.remove(tag.tag)
                    }
                }
            )
        )
        .accessibilityIdentifier("\(accessibilityIDPrefix)-filter-tag-\(tag.tag)")
    }

    @ViewBuilder
    private func personMenuItem(
        title: String,
        isSelected: Bool,
        accessibilityID: String,
        action: @escaping () -> Void
    ) -> some View {
        Toggle(
            title,
            isOn: Binding(
                get: { isSelected },
                set: { _ in action() }
            )
        )
        .accessibilityIdentifier(accessibilityID)
    }

    @ViewBuilder
    private func scopeMenuItem(
        title: String,
        isSelected: Bool,
        accessibilityID: String,
        action: @escaping () -> Void
    ) -> some View {
        Toggle(
            title,
            isOn: Binding(
                get: { isSelected },
                set: { _ in action() }
            )
        )
        .accessibilityIdentifier(accessibilityID)
    }
}

struct WorkspaceActiveFilterChips: View {
    @Binding var filter: WorkspaceFilterState
    let facets: WorkspaceFilterFacets
    let personChoices: [(id: UUID, label: String)]
    let accessibilityIDPrefix: String

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TagFlowLayout(spacing: 8) {
            if filter.due != .all {
                ActiveFilterChip(
                    title: filter.due.chipLabel,
                    accessibilityID: "\(accessibilityIDPrefix)-active-due"
                ) {
                    filter.due = .all
                }
            }

            ForEach(filter.sortedSelectedTags, id: \.self) { tag in
                ActiveFilterChip(
                    title: "#\(tag)",
                    accessibilityID: "\(accessibilityIDPrefix)-active-tag-\(tag)"
                ) {
                    filter.selectedTags.remove(tag)
                }
            }

            if case .unassigned = filter.person {
                ActiveFilterChip(
                    title: "Unassigned",
                    accessibilityID: "\(accessibilityIDPrefix)-active-person"
                ) {
                    filter.person = .all
                }
            } else if case .member(let id) = filter.person {
                let name = personChoices.first(where: { $0.id == id })?.label ?? "Person"
                ActiveFilterChip(
                    title: "@\(name)",
                    accessibilityID: "\(accessibilityIDPrefix)-active-person"
                ) {
                    filter.person = .all
                }
            }

            if filter.scope != .all {
                ActiveFilterChip(
                    title: WorkspaceFilterHelpers.scopeLabel(filter.scope, facets: facets),
                    accessibilityID: "\(accessibilityIDPrefix)-active-scope"
                ) {
                    filter.scope = .all
                }
            }

            if let pathPattern = filter.pathPattern {
                ActiveFilterChip(
                    title: pathPattern.chipLabel,
                    accessibilityID: "\(accessibilityIDPrefix)-active-path"
                ) {
                    filter.pathPattern = nil
                }
            }

            ForEach(filter.propertyFilters) { prop in
                ActiveFilterChip(
                    title: prop.chipLabel,
                    accessibilityID: "\(accessibilityIDPrefix)-active-prop-\(prop.normalizedKey)"
                ) {
                    filter.propertyFilters.removeAll { $0.normalizedKey == prop.normalizedKey }
                }
            }

            Button {
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.16)) {
                    filter.reset()
                }
            } label: {
                Text("Clear")
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(HighContrastTint.accent)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Clear all filters")
            .accessibilityIdentifier("\(accessibilityIDPrefix)-active-clear")
        }
    }
}
