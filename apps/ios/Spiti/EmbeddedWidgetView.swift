import SwiftUI

struct EmbeddedWidgetCardView: View {
    let block: EmbeddedWidgetBlock
    let content: EmbeddedWidgetContent
    let onSelectEntry: (String) -> Void
    let onToggleTodo: ((EmbeddedWidgetTodoRow) -> Void)?
    let onConfigure: (() -> Void)?
    let onEditSource: (() -> Void)?

    @Environment(\.dynamicTypeSize) private var typeSize

    private var headerTitle: String {
        if let custom = block.config.title?.trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty {
            return custom
        }
        if block.kind == .recent {
            return block.config.resolvedItemType.defaultTitle
        }
        return block.kind.title
    }

    private var headerIcon: String {
        if block.kind == .recent {
            return block.config.resolvedItemType.systemImage
        }
        return block.kind.systemImage
    }

    private var emptyMessage: String {
        if block.kind == .recent {
            return block.config.resolvedItemType.emptyMessage
        }
        return block.kind.emptyMessage
    }

    private var scopeSummary: String? {
        var parts: [String] = []
        if let raw = block.config.pathPattern?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
            parts.append(TodoPathPatternFilter(raw)?.chipLabel ?? raw)
        }
        if !block.config.tags.isEmpty {
            parts.append(block.config.tags.map { "#\($0)" }.joined(separator: " "))
        }
        if let person = block.config.person?.trimmingCharacters(in: .whitespacesAndNewlines), !person.isEmpty {
            parts.append("@\(person)")
        }
        if block.kind == .recent, block.config.resolvedGroupBy != .none {
            parts.append("by \(block.config.resolvedGroupBy.label.lowercased())")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            headerView

            Divider()
                .opacity(0.6)
                .accessibilityHidden(true)

            if content.isEmpty {
                Text(emptyMessage)
                    .font(.subheadline)
                    .foregroundStyle(HighContrastTint.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                    .accessibilityIdentifier("widget-\(block.kind.rawValue)-empty")
            } else {
                contentBody
            }

            if block.config.hasInvalidPattern {
                Divider()
                    .opacity(0.5)
                    .accessibilityHidden(true)
                Label("Invalid path regex — using prefix match.", systemImage: "info.circle")
                    .font(.caption)
                    .foregroundStyle(HighContrastTint.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
            }
        }
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color(.secondarySystemBackground))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Color(.separator).opacity(0.45), lineWidth: 0.5)
        )
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("embedded-widget-\(block.kind.rawValue)")
    }

    @ViewBuilder
    private var contentBody: some View {
        switch content {
        case .entries(let entries):
            VStack(spacing: 0) {
                ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                    entryRowButton(entry)
                    if index < entries.count - 1 {
                        Divider()
                            .padding(.leading, 14)
                            .opacity(0.55)
                            .accessibilityHidden(true)
                    }
                }
            }
            .padding(.vertical, 2)

        case .groupedEntries(let groups):
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(groups.enumerated()), id: \.element.id) { groupIndex, group in
                    groupHeaderRow(
                        title: group.title,
                        subtitle: nil,
                        systemImage: group.systemImage,
                        icon: nil,
                        count: group.entries.count,
                        targetPath: nil
                    )
                    ForEach(Array(group.entries.enumerated()), id: \.element.id) { index, entry in
                        entryRowButton(entry)
                        if index < group.entries.count - 1 {
                            Divider()
                                .padding(.leading, 14)
                                .opacity(0.45)
                                .accessibilityHidden(true)
                        }
                    }
                    if groupIndex < groups.count - 1 {
                        Divider()
                            .opacity(0.65)
                            .accessibilityHidden(true)
                    }
                }
            }
            .padding(.vertical, 2)

        case .todos(let rows):
            VStack(spacing: 0) {
                ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                    todoRowView(row, showPageSubtitle: true, showAssignee: !row.assigneeLabels.isEmpty)
                    if index < rows.count - 1 {
                        Divider()
                            .padding(.leading, 48)
                            .opacity(0.55)
                            .accessibilityHidden(true)
                    }
                }
            }
            .padding(.vertical, 2)

        case .groupedTodos(let groups):
            let groupedByPage = block.config.resolvedGroupBy == .page
            let groupedByPerson = block.config.resolvedGroupBy == .person
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(groups.enumerated()), id: \.element.id) { groupIndex, group in
                    groupHeaderRow(
                        title: group.title,
                        subtitle: group.subtitle,
                        systemImage: group.systemImage,
                        icon: group.icon,
                        count: group.items.count,
                        targetPath: group.targetPath
                    )
                    ForEach(Array(group.items.enumerated()), id: \.element.id) { index, row in
                        todoRowView(
                            row,
                            showPageSubtitle: !groupedByPage,
                            showAssignee: !groupedByPerson && !row.assigneeLabels.isEmpty
                        )
                        if index < group.items.count - 1 {
                            Divider()
                                .padding(.leading, 48)
                                .opacity(0.45)
                                .accessibilityHidden(true)
                        }
                    }
                    if groupIndex < groups.count - 1 {
                        Divider()
                            .opacity(0.65)
                            .accessibilityHidden(true)
                    }
                }
            }
            .padding(.vertical, 2)
        }
    }

    private func entryRowButton(_ entry: WorkspaceEntrySummary) -> some View {
        Button {
            onSelectEntry(entry.path)
        } label: {
            WorkspaceEntryRow(
                entry: entry,
                showRelativeDate: block.kind == .recent,
                showsDueBadge: true
            )
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("widget-\(block.kind.rawValue)-\(entry.path)")
    }

    @ViewBuilder
    private func groupHeaderRow(
        title: String,
        subtitle: String?,
        systemImage: String,
        icon: String?,
        count: Int,
        targetPath: String?
    ) -> some View {
        let label = HStack(spacing: 6) {
            if let icon {
                Text(icon)
                    .font(.caption)
                    .accessibilityHidden(true)
            } else {
                Image(systemName: systemImage)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.spitiAccent)
                    .accessibilityHidden(true)
            }
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
            if let subtitle {
                Text("· \(subtitle)")
                    .font(.caption)
                    .foregroundStyle(HighContrastTint.secondaryText)
            }
            Spacer(minLength: 8)
            Text("\(count)")
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(HighContrastTint.secondaryText)
            if targetPath != nil {
                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(HighContrastTint.secondaryText)
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 10)
        .padding(.bottom, 4)
        .frame(maxWidth: .infinity, minHeight: targetPath != nil ? 44 : 28, alignment: .leading)
        .contentShape(Rectangle())

        if let targetPath {
            Button {
                onSelectEntry(targetPath)
            } label: {
                label
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("widget-group-\(targetPath)")
        } else {
            label
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isHeader)
        }
    }

    private func todoRowView(
        _ row: EmbeddedWidgetTodoRow,
        showPageSubtitle: Bool,
        showAssignee: Bool
    ) -> some View {
        #if targetEnvironment(macCatalyst)
        let checkboxSize: CGFloat = 26
        let textVerticalPadding: CGFloat = 5
        let rowMinHeight: CGFloat = 28
        let checkboxFont: Font = .body
        let leadingPad: CGFloat = 8
        #else
        let checkboxSize: CGFloat = 44
        let textVerticalPadding: CGFloat = 10
        let rowMinHeight: CGFloat = 44
        let checkboxFont: Font = .title3
        let leadingPad: CGFloat = 4
        #endif

        return HStack(alignment: .top, spacing: 4) {
            Button {
                onToggleTodo?(row)
            } label: {
                Image(systemName: "circle")
                    .font(checkboxFont)
                    .foregroundStyle(HighContrastTint.secondaryText)
                    .frame(width: checkboxSize, height: checkboxSize)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(onToggleTodo == nil)
            .accessibilityLabel("Complete \(row.item.displayText)")
            .accessibilityIdentifier("widget-todo-checkbox-\(row.id)")

            Button {
                onSelectEntry(row.pagePath)
            } label: {
                VStack(alignment: .leading, spacing: 3) {
                    Text(row.item.displayText)
                        .font(.body)
                        .foregroundStyle(.primary)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)

                    let subtitleParts: [String] = [
                        showPageSubtitle ? row.pageTitle : nil,
                        showAssignee ? row.assigneeLabels.map { "@\($0)" }.joined(separator: ", ") : nil,
                    ].compactMap { $0 }

                    if !subtitleParts.isEmpty {
                        Text(subtitleParts.joined(separator: " · "))
                            .font(.caption)
                            .foregroundStyle(HighContrastTint.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.vertical, textVerticalPadding)
                .padding(.trailing, 14)
                .frame(maxWidth: .infinity, minHeight: rowMinHeight, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("widget-todo-row-\(row.id)")
        }
        .padding(.leading, leadingPad)
    }

    private var headerView: some View {
        HStack(alignment: .center, spacing: 8) {
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 2) {
                    headerTitleLabel
                    if let scope = scopeSummary {
                        Text(scope)
                            .font(.caption)
                            .foregroundStyle(HighContrastTint.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            } else {
                headerTitleLabel
                if let scope = scopeSummary {
                    Text(scope)
                        .font(.caption)
                        .foregroundStyle(HighContrastTint.secondaryText)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }

            Spacer(minLength: 4)

            if block.kind == .recent, let onConfigure {
                Button(action: onConfigure) {
                    Image(systemName: "slider.horizontal.3")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(HighContrastTint.secondaryText)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Configure \(headerTitle) widget")
                .accessibilityIdentifier("widget-configure-\(block.kind.rawValue)")
            }

            if let onEditSource {
                Button(action: onEditSource) {
                    Image(systemName: "pencil")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(HighContrastTint.secondaryText)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Edit \(headerTitle) widget")
                .accessibilityHint("Shows the Markdown block so you can edit or remove it")
                .accessibilityIdentifier("widget-edit-\(block.kind.rawValue)")
            }
        }
        .padding(.leading, 14)
        .padding(.trailing, 4)
        .frame(minHeight: 44)
    }

    private var headerTitleLabel: some View {
        HStack(spacing: 6) {
            Image(systemName: headerIcon)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Color.spitiAccent)
                .accessibilityHidden(true)

            Text(headerTitle)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct RecentWidgetConfigSheet: View {
    let block: EmbeddedWidgetBlock
    let availableTags: [WorkspaceTagSummary]
    let roster: HouseholdRoster?
    let onSave: (EmbeddedWidgetConfig) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var title: String
    @State private var itemType: EmbeddedWidgetItemType
    @State private var groupBy: EmbeddedWidgetGroupBy
    @State private var pathPattern: String
    @State private var selectedTags: Set<String>
    @State private var person: String
    @State private var limit: Int
    @State private var includeContacts: Bool

    init(
        block: EmbeddedWidgetBlock,
        availableTags: [WorkspaceTagSummary],
        roster: HouseholdRoster?,
        onSave: @escaping (EmbeddedWidgetConfig) -> Void
    ) {
        self.block = block
        self.availableTags = availableTags
        self.roster = roster
        self.onSave = onSave
        let cfg = block.config
        _title = State(initialValue: cfg.title ?? "")
        _itemType = State(initialValue: cfg.resolvedItemType)
        _groupBy = State(initialValue: cfg.resolvedGroupBy)
        _pathPattern = State(initialValue: cfg.pathPattern ?? "")
        _selectedTags = State(initialValue: Set(cfg.tags))
        _person = State(initialValue: cfg.person ?? "")
        _limit = State(initialValue: cfg.limit ?? 10)
        _includeContacts = State(initialValue: cfg.includeContacts ?? (cfg.resolvedItemType != .notes))
    }

    private var availableGroupings: [EmbeddedWidgetGroupBy] {
        switch itemType {
        case .todos:
            return [.none, .page, .person, .folder]
        case .notes, .all:
            return [.none, .folder, .person]
        case .contacts:
            return [.none, .person]
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Display") {
                    Picker("Item Type", selection: $itemType) {
                        ForEach(EmbeddedWidgetItemType.allCases) { option in
                            Text(option.label).tag(option)
                        }
                    }
                    .accessibilityIdentifier("widget-config-type")

                    Picker("Group By", selection: $groupBy) {
                        ForEach(availableGroupings) { option in
                            Text(option.label).tag(option)
                        }
                    }
                    .accessibilityIdentifier("widget-config-groupby")

                    Stepper("Limit: \(limit)", value: $limit, in: 1...50)
                        .accessibilityIdentifier("widget-config-limit")

                    TextField("Custom Title (Optional)", text: $title)
                        .accessibilityIdentifier("widget-config-title")
                }

                Section("Filters") {
                    TextField("Path filter (e.g. ^/projects)", text: $pathPattern)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .accessibilityIdentifier("widget-config-path")

                    if itemType == .todos {
                        Picker("Person", selection: $person) {
                            Text("Anyone").tag("")
                            Text("Mine").tag("me")
                            if let roster {
                                ForEach(roster.choices) { member in
                                    Text(member.choiceLabel(in: roster)).tag(member.name)
                                }
                            }
                        }
                        .accessibilityIdentifier("widget-config-person")
                    }

                    if itemType == .notes || itemType == .todos {
                        Toggle("Include Contacts", isOn: $includeContacts)
                            .accessibilityIdentifier("widget-config-contacts")
                    }
                }

                if !availableTags.isEmpty {
                    Section("Tags") {
                        ForEach(availableTags) { tagSummary in
                            let isSelected = selectedTags.contains(tagSummary.tag)
                            TagCheckboxRow(
                                tagSummary: tagSummary,
                                isSelected: isSelected,
                                accessibilityID: "widget-config-tag-\(tagSummary.tag)"
                            ) {
                                if isSelected {
                                    selectedTags.remove(tagSummary.tag)
                                } else {
                                    selectedTags.insert(tagSummary.tag)
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("Configure Widget")
            .navigationBarTitleDisplayMode(.inline)
            .onChange(of: itemType) { _, newType in
                if !availableGroupings.contains(groupBy) {
                    groupBy = .none
                }
                if newType == .todos && block.config.includeContacts == nil {
                    includeContacts = true
                } else if newType == .notes && block.config.includeContacts == nil {
                    includeContacts = false
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        var updated = block.config
                        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
                        updated.title = cleanTitle.isEmpty ? nil : cleanTitle
                        updated.itemType = (itemType == .notes) ? nil : itemType
                        updated.groupBy = (groupBy == .none) ? nil : groupBy
                        let cleanPath = pathPattern.trimmingCharacters(in: .whitespacesAndNewlines)
                        updated.pathPattern = cleanPath.isEmpty ? nil : cleanPath
                        updated.tags = selectedTags.sorted()
                        let cleanPerson = person.trimmingCharacters(in: .whitespacesAndNewlines)
                        updated.person = (itemType == .todos && !cleanPerson.isEmpty) ? cleanPerson : nil
                        updated.limit = limit
                        let defaultContacts = (itemType != .notes)
                        updated.includeContacts = (includeContacts == defaultContacts) ? nil : includeContacts
                        onSave(updated)
                        dismiss()
                    }
                    .fontWeight(.semibold)
                    .accessibilityIdentifier("widget-config-save")
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}
