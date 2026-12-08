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

struct WorkspaceFilterButton: View {
    let filter: WorkspaceFilterState
    let accessibilityID: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(
                "Filter",
                systemImage: filter.hasFacetFilters
                    ? "line.3.horizontal.decrease.circle.fill"
                    : "line.3.horizontal.decrease.circle"
            )
        }
        .tint(filter.hasFacetFilters ? HighContrastTint.accent : nil)
        .accessibilityValue(filter.hasFacetFilters ? "\(filter.activeFacetCount) active" : "None")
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

struct WorkspaceFilterSheet: View {
    let title: String
    @Binding var filter: WorkspaceFilterState
    let facets: WorkspaceFilterFacets
    let currentMember: HouseholdMember?
    let personChoices: [(id: UUID, label: String)]
    let showsPersonFilter: Bool
    let accessibilityIDPrefix: String

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                if !facets.tags.isEmpty {
                    Section("Tags") {
                        ForEach(facets.tags) { tag in
                            let isSelected = filter.selectedTags.contains(tag.tag)
                            TagCheckboxRow(
                                tagSummary: tag,
                                isSelected: isSelected,
                                accessibilityID: "\(accessibilityIDPrefix)-filter-tag-\(tag.tag)"
                            ) {
                                if isSelected {
                                    filter.selectedTags.remove(tag.tag)
                                } else {
                                    filter.selectedTags.insert(tag.tag)
                                }
                            }
                        }
                    }
                }

                Section("Due") {
                    ForEach(WorkspaceDueFilter.allCases) { option in
                        checkmarkRow(
                            title: option.label,
                            isSelected: filter.due == option,
                            accessibilityID: "\(accessibilityIDPrefix)-filter-due-\(option.rawValue)"
                        ) {
                            filter.due = option
                        }
                    }
                }

                if showsPersonFilter {
                    Section("Person") {
                        checkmarkRow(
                            title: "Anyone",
                            isSelected: filter.person == .all,
                            accessibilityID: "\(accessibilityIDPrefix)-filter-person-all"
                        ) {
                            filter.person = .all
                        }

                        if let me = currentMember {
                            checkmarkRow(
                                title: "Mine (\(me.name))",
                                isSelected: filter.person == .member(me.id),
                                accessibilityID: "\(accessibilityIDPrefix)-filter-person-mine"
                            ) {
                                filter.person = .member(me.id)
                            }
                        }

                        ForEach(personChoices.filter { $0.id != currentMember?.id }, id: \.id) { choice in
                            checkmarkRow(
                                title: choice.label,
                                isSelected: filter.person == .member(choice.id),
                                accessibilityID: "\(accessibilityIDPrefix)-filter-person-\(choice.id.uuidString)"
                            ) {
                                filter.person = .member(choice.id)
                            }
                        }

                        checkmarkRow(
                            title: "Unassigned",
                            isSelected: filter.person == .unassigned,
                            accessibilityID: "\(accessibilityIDPrefix)-filter-person-unassigned"
                        ) {
                            filter.person = .unassigned
                        }
                    }
                }

                Section("Scope") {
                    checkmarkRow(
                        title: "All Pages",
                        isSelected: filter.scope == .all,
                        accessibilityID: "\(accessibilityIDPrefix)-filter-scope-all"
                    ) {
                        filter.scope = .all
                    }
                    checkmarkRow(
                        title: "Notes Only",
                        isSelected: filter.scope == .notesOnly,
                        accessibilityID: "\(accessibilityIDPrefix)-filter-scope-notes"
                    ) {
                        filter.scope = .notesOnly
                    }
                    checkmarkRow(
                        title: "Contacts Only",
                        isSelected: filter.scope == .contactsOnly,
                        accessibilityID: "\(accessibilityIDPrefix)-filter-scope-contacts"
                    ) {
                        filter.scope = .contactsOnly
                    }

                    ForEach(facets.folders, id: \.self) { folder in
                        checkmarkRow(
                            title: "Folder: \(folder)",
                            isSelected: filter.scope == .folder(folder),
                            accessibilityID: "\(accessibilityIDPrefix)-filter-scope-folder-\(folder)"
                        ) {
                            filter.scope = .folder(folder)
                        }
                    }

                    if !facets.pages.isEmpty {
                        NavigationLink {
                            List {
                                ForEach(facets.pages) { page in
                                    checkmarkRow(
                                        title: "\(page.title) (\(page.count))",
                                        isSelected: filter.scope == .page(page.path),
                                        accessibilityID: "\(accessibilityIDPrefix)-filter-scope-page-\(page.path)"
                                    ) {
                                        filter.scope = .page(page.path)
                                    }
                                }
                            }
                            .listStyle(.insetGrouped)
                            .navigationTitle("Page")
                            .navigationBarTitleDisplayMode(.inline)
                        } label: {
                            HStack {
                                Text("Page")
                                    .foregroundStyle(.primary)
                                Spacer(minLength: 8)
                                if case .page = filter.scope {
                                    Text(WorkspaceFilterHelpers.scopeLabel(filter.scope, facets: facets))
                                        .foregroundStyle(HighContrastTint.secondaryText)
                                        .lineLimit(1)
                                }
                            }
                            .frame(minHeight: 44)
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Reset") {
                        filter.resetFacets()
                    }
                    .disabled(!filter.hasFacetFilters)
                    .accessibilityIdentifier("\(accessibilityIDPrefix)-filter-reset")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        dismiss()
                    }
                    .fontWeight(.semibold)
                    .accessibilityIdentifier("filter-sheet-done")
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private func checkmarkRow(
        title: String,
        isSelected: Bool,
        accessibilityID: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Text(title)
                    .font(.body.weight(isSelected ? .semibold : .regular))
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(HighContrastTint.accent)
                        .accessibilityHidden(true)
                }
            }
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier(accessibilityID)
    }
}
