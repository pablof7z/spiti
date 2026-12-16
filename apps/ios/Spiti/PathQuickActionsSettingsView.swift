import SwiftUI
import UIKit

private struct WorkspaceRunQuickActionKey: EnvironmentKey {
    static let defaultValue: ((ResolvedPathQuickAction) -> Void)? = nil
}

private struct WorkspaceConsumeAutoFocusKey: EnvironmentKey {
    static let defaultValue: ((String) -> Void)? = nil
}

extension EnvironmentValues {
    var workspaceRunQuickAction: ((ResolvedPathQuickAction) -> Void)? {
        get { self[WorkspaceRunQuickActionKey.self] }
        set { self[WorkspaceRunQuickActionKey.self] = newValue }
    }

    var workspaceConsumeAutoFocus: ((String) -> Void)? {
        get { self[WorkspaceConsumeAutoFocusKey.self] }
        set { self[WorkspaceConsumeAutoFocusKey.self] = newValue }
    }
}

/// Manages path-specific Quick Actions inside Path Settings and Page Settings.
struct PathQuickActionsManagerView: View {
    @ObservedObject var store: WorkspaceStore
    @ObservedObject var sync: WorkspaceSyncCoordinator
    let target: SettingsPathTarget
    let defaultScope: SettingsWriteScope

    @State private var onlyForMe: Bool
    @State private var editingTarget: EditingTarget?
    @State private var errorMessage: String?

    private enum EditingTarget: Identifiable {
        case create
        case edit(PathQuickAction)

        var id: String {
            switch self {
            case .create: return "__create__"
            case .edit(let action): return action.id
            }
        }
    }

    init(
        store: WorkspaceStore,
        sync: WorkspaceSyncCoordinator,
        target: SettingsPathTarget,
        defaultScope: SettingsWriteScope = .everyoneInGroup
    ) {
        self.store = store
        self.sync = sync
        self.target = target
        self.defaultScope = defaultScope
        let canEditSharedInitial = sync.isLinked ? sync.canRenameGroup : (store.folder != nil)
        let sharedExisting = store.definedQuickActions(forScopePath: target.scopePath, scope: .everyoneInGroup)
        let personalExisting = store.definedQuickActions(forScopePath: target.scopePath, scope: .onlyForMe)
        let initialPersonal = !canEditSharedInitial
            || defaultScope == .onlyForMe
            || (sharedExisting.isEmpty && !personalExisting.isEmpty)
        _onlyForMe = State(initialValue: initialPersonal)
    }

    private var canEditShared: Bool {
        if sync.isLinked {
            return sync.canRenameGroup
        }
        return store.folder != nil
    }

    private var scope: SettingsWriteScope {
        (onlyForMe || !canEditShared) ? .onlyForMe : .everyoneInGroup
    }

    private var configuredActions: [PathQuickAction] {
        store.definedQuickActions(forScopePath: target.scopePath, scope: scope)
    }

    private var samePathSharedActionsWhenPersonal: [PathQuickAction] {
        guard scope == .onlyForMe else { return [] }
        return store.definedQuickActions(forScopePath: target.scopePath, scope: .everyoneInGroup)
    }

    private var combinedExistingIDs: Set<String> {
        let sharedIDs = store.definedQuickActions(forScopePath: target.scopePath, scope: .everyoneInGroup).map(\.id)
        let personalIDs = store.definedQuickActions(forScopePath: target.scopePath, scope: .onlyForMe).map(\.id)
        return Set(sharedIDs + personalIDs)
    }

    private var inheritedActions: [ResolvedPathQuickAction] {
        store.inheritedQuickActions(forScopePath: target.scopePath)
    }

    var body: some View {
        List {
            if configuredActions.isEmpty {
                ContentUnavailableView {
                    Label("No Quick Actions", systemImage: "bolt")
                } description: {
                    Text("Create one-tap note actions with relative folders, templates, split-pane opening, and preconfigured properties.")
                } actions: {
                    Button("Add Quick Action") {
                        editingTarget = .create
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Color.spitiAccent)
                    .accessibilityIdentifier("quick-actions-empty-add-button")
                }
                .listRowBackground(Color.clear)
            } else {
                Section {
                    ForEach(configuredActions) { action in
                        Button {
                            editingTarget = .edit(action)
                        } label: {
                            HStack(spacing: 12) {
                                SettingsIconBadge(systemImage: action.icon, color: .orange, size: 24)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(action.name)
                                        .foregroundStyle(.primary)
                                    Text(summary(for: action))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.tertiary)
                            }
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("quick-action-row-\(action.id)")
                    }
                    .onDelete { offsets in
                        var updated = configuredActions
                        updated.remove(atOffsets: offsets)
                        saveActions(updated)
                    }
                    .onMove { from, to in
                        var updated = configuredActions
                        updated.move(fromOffsets: from, toOffset: to)
                        saveActions(updated)
                    }
                }
            }

            if !samePathSharedActionsWhenPersonal.isEmpty {
                Section("Shared on This Path") {
                    ForEach(samePathSharedActionsWhenPersonal) { action in
                        HStack(spacing: 12) {
                            Image(systemName: action.icon)
                                .font(.body)
                                .foregroundStyle(.secondary)
                                .frame(width: 24)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(action.name)
                                    .foregroundStyle(.primary)
                                Text(summary(for: action))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                    }
                }
            }

            if !inheritedActions.isEmpty {
                Section("Inherited") {
                    ForEach(inheritedActions) { resolved in
                        HStack(spacing: 12) {
                            Image(systemName: resolved.action.icon)
                                .font(.body)
                                .foregroundStyle(.secondary)
                                .frame(width: 24)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(resolved.action.name)
                                    .foregroundStyle(.primary)
                                Text("From \(resolved.definedAtScopePath) → \(resolved.displayTargetPath)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                    }
                }
            }

            if canEditShared {
                Section {
                    Toggle("Change only for me", isOn: $onlyForMe)
                        .toggleStyle(.switch)
                        .accessibilityIdentifier("path-quick-actions-scope-toggle")
                }
            }

            if let errorMessage {
                Section {
                    Text(errorMessage)
                        .font(.footnote)
                        .foregroundStyle(.red)
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Quick Actions")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    editingTarget = .create
                } label: {
                    Label("Add Quick Action", systemImage: "plus")
                }
                .accessibilityIdentifier("path-settings-add-quick-action-button")
            }
        }
        .sheet(item: $editingTarget) { editTarget in
            let existing: PathQuickAction? = {
                if case .edit(let action) = editTarget { return action }
                return nil
            }()
            PathQuickActionEditorSheet(
                store: store,
                scopePath: target.scopePath,
                existing: existing,
                existingIDs: combinedExistingIDs,
                onSave: { newAction in
                    var updated = configuredActions
                    if case .edit(let old) = editTarget,
                       let idx = updated.firstIndex(where: { $0.id == old.id }) {
                        updated[idx] = newAction
                    } else {
                        updated.append(newAction)
                    }
                    saveActions(updated)
                },
                onDelete: {
                    if case .edit(let old) = editTarget {
                        var updated = configuredActions
                        updated.removeAll { $0.id == old.id }
                        saveActions(updated)
                    }
                }
            )
        }
    }

    private func summary(for action: PathQuickAction) -> String {
        var parts: [String] = [action.scope.displayName]
        if !action.targetPath.isEmpty {
            parts.append(action.targetPath)
        }
        parts.append(action.openMode.displayName)
        if !action.properties.isEmpty {
            let count = action.properties.count
            parts.append(count == 1 ? "1 property" : "\(count) properties")
        }
        return parts.joined(separator: " · ")
    }

    private func saveActions(_ actions: [PathQuickAction]) {
        errorMessage = nil
        do {
            switch scope {
            case .onlyForMe:
                try store.setPersonalPathQuickActions(actions, forScopePath: target.scopePath)
            case .everyoneInGroup:
                try sync.setSharedPathQuickActions(actions, for: target)
            }
            UISelectionFeedbackGenerator().selectionChanged()
        } catch {
            UINotificationFeedbackGenerator().notificationOccurred(.error)
            errorMessage = error.localizedDescription
        }
    }
}

/// Native Form sheet for creating or editing a single Path Quick Action.
struct PathQuickActionEditorSheet: View {
    @ObservedObject var store: WorkspaceStore
    let scopePath: String
    let existing: PathQuickAction?
    let existingIDs: Set<String>
    let onSave: (PathQuickAction) -> Void
    let onDelete: () -> Void

    @Environment(\.dismiss) private var dismiss

    @State private var name: String
    @State private var icon: String
    @State private var actionScope: QuickActionScope
    @State private var targetPath: String
    @State private var templatePath: String
    @State private var defaultTitle: String
    @State private var bodyTemplate: String
    @State private var openMode: QuickActionOpenMode
    @State private var openInEditMode: Bool
    @State private var properties: [QuickActionPropertySpec]
    @State private var propertyEditTarget: PropertyEditTarget?

    private enum PropertyEditTarget: Identifiable {
        case create
        case edit(index: Int, spec: QuickActionPropertySpec)

        var id: String {
            switch self {
            case .create: return "__new_prop__"
            case .edit(let index, let spec): return "\(index)::\(spec.id)"
            }
        }
    }

    init(
        store: WorkspaceStore,
        scopePath: String,
        existing: PathQuickAction?,
        existingIDs: Set<String>,
        onSave: @escaping (PathQuickAction) -> Void,
        onDelete: @escaping () -> Void
    ) {
        self.store = store
        self.scopePath = scopePath
        self.existing = existing
        self.existingIDs = existingIDs
        self.onSave = onSave
        self.onDelete = onDelete

        _name = State(initialValue: existing?.name ?? "")
        _icon = State(initialValue: existing?.icon ?? PathQuickAction.defaultIcon)
        _actionScope = State(initialValue: existing?.scope ?? .thisPath)
        _targetPath = State(initialValue: existing?.targetPath ?? "")
        _templatePath = State(initialValue: existing?.templatePath ?? "")
        _defaultTitle = State(initialValue: existing?.defaultTitle ?? "")
        _bodyTemplate = State(initialValue: existing?.bodyTemplate ?? "")
        _openMode = State(initialValue: existing?.openMode ?? .splitRight)
        _openInEditMode = State(initialValue: existing?.openInEditMode ?? true)
        _properties = State(initialValue: existing?.properties ?? [])
    }

    private var trimmedName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var targetPathIsValid: Bool {
        PathQuickActionResolver.isValidTargetPath(targetPath)
    }

    private var canSave: Bool {
        !trimmedName.isEmpty && targetPathIsValid
    }

    private var availableTemplateNotes: [(path: String, title: String)] {
        store.paths
            .filter { !$0.hasSuffix(".settings.json") }
            .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
            .map { path in
                let explicit = NoteSummary.explicitTitle(from: NoteDocument(store.text(for: path)).body)
                let title = (explicit?.isEmpty == false) ? explicit! : WorkspacePath.displayName(for: path)
                return (path: path, title: title)
            }
    }

    private var iconChoices: [String] {
        if PathQuickAction.curatedIcons.contains(icon) {
            return PathQuickAction.curatedIcons
        }
        return [icon] + PathQuickAction.curatedIcons
    }

    private var hasUnlistedTemplatePath: Bool {
        !templatePath.isEmpty && !availableTemplateNotes.contains(where: { $0.path == templatePath })
    }

    private var resolvedExamplePath: String {
        let normalizedScope = LayeredSettingsResolver.normalizePath(scopePath)
        let sampleAnchor: String = {
            switch actionScope {
            case .thisPath:
                return normalizedScope
            case .directChildren:
                return normalizedScope == "/" ? "/child" : "\(normalizedScope)/<child>"
            case .descendants:
                return normalizedScope == "/" ? "/<path>" : "\(normalizedScope)/<subpath>"
            }
        }()
        let dir = PathQuickActionResolver.resolveTargetDirectory(
            targetPath: targetPath,
            anchorScopePath: sampleAnchor
        )
        let slug = PathQuickActionResolver.suggestedSlug(
            actionName: trimmedName.isEmpty ? "note" : trimmedName,
            renderedTitle: defaultTitle
        )
        return dir.isEmpty ? "\(slug).md" : "\(dir)/\(slug).md"
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Action") {
                    TextField("Name", text: $name, prompt: Text("e.g. New bug"))
                        .accessibilityIdentifier("quick-action-name-field")

                    Picker("Icon", selection: $icon) {
                        ForEach(iconChoices, id: \.self) { symbol in
                            Label(symbol, systemImage: symbol).tag(symbol)
                        }
                    }

                    Picker("Applies To", selection: $actionScope) {
                        ForEach(QuickActionScope.allCases) { scopeCase in
                            Text(scopeCase.displayName).tag(scopeCase)
                        }
                    }
                    .accessibilityIdentifier("quick-action-scope-picker")

                    Text(actionScope.description(forScopePath: scopePath))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Section("Destination & Template") {
                    TextField("Relative Path", text: $targetPath, prompt: Text("e.g. work-items"))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("quick-action-target-path-field")

                    if !targetPathIsValid {
                        Text("Path cannot contain “..” or control characters.")
                            .font(.caption)
                            .foregroundStyle(.red)
                    } else {
                        Text("Creates \(resolvedExamplePath)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Picker("Template Note", selection: $templatePath) {
                        Text("None").tag("")
                        if hasUnlistedTemplatePath {
                            Text(templatePath).tag(templatePath)
                        }
                        ForEach(availableTemplateNotes, id: \.path) { item in
                            Text("\(item.title) (\(item.path))").tag(item.path)
                        }
                    }
                    .accessibilityIdentifier("quick-action-template-picker")

                    TextField("Default Title", text: $defaultTitle, prompt: Text("Blank to type on create"))
                        .accessibilityIdentifier("quick-action-default-title-field")

                    if templatePath.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Template Body")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            TextEditor(text: $bodyTemplate)
                                .frame(minHeight: 88)
                                .font(.body)
                                .accessibilityIdentifier("quick-action-body-template-field")
                            Text("Supports {{date}}, {{parent}}, and {{user}}.")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }
                    }
                }

                Section("Open Behavior") {
                    Picker("Open In", selection: $openMode) {
                        ForEach(QuickActionOpenMode.allCases) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }
                    .accessibilityIdentifier("quick-action-open-mode-picker")

                    Toggle("Open in Edit Mode", isOn: $openInEditMode)
                        .toggleStyle(.switch)
                        .accessibilityIdentifier("quick-action-edit-mode-toggle")
                }

                Section("Properties") {
                    ForEach(Array(properties.enumerated()), id: \.element.id) { index, prop in
                        Button {
                            propertyEditTarget = .edit(index: index, spec: prop)
                        } label: {
                            HStack(spacing: 8) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(prop.key)
                                        .foregroundStyle(.primary)
                                    Text(propertySummary(for: prop))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(2)
                                }
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.tertiary)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                    .onDelete { offsets in
                        properties.remove(atOffsets: offsets)
                    }

                    Button {
                        propertyEditTarget = .create
                    } label: {
                        Label("Add Property", systemImage: "plus")
                    }
                    .accessibilityIdentifier("quick-action-add-property-button")
                }

                if existing != nil {
                    Section {
                        Button("Delete Quick Action", role: .destructive) {
                            onDelete()
                            dismiss()
                        }
                    }
                }
            }
            .navigationTitle(existing == nil ? "New Quick Action" : "Edit Quick Action")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        let resolvedID = existing?.id ?? PathQuickAction.makeID(
                            from: trimmedName,
                            existingIDs: existingIDs
                        )
                        let action = PathQuickAction(
                            id: resolvedID,
                            name: trimmedName,
                            icon: icon,
                            scope: actionScope,
                            targetPath: targetPath,
                            templatePath: templatePath.isEmpty ? nil : templatePath,
                            bodyTemplate: templatePath.isEmpty ? bodyTemplate : nil,
                            defaultTitle: defaultTitle.isEmpty ? nil : defaultTitle,
                            openMode: openMode,
                            openInEditMode: openInEditMode,
                            properties: properties,
                            order: existing?.order ?? existingIDs.count
                        )
                        onSave(action)
                        dismiss()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Color.spitiAccent)
                    .disabled(!canSave)
                    .accessibilityIdentifier("quick-action-save-button")
                }
            }
            .sheet(item: $propertyEditTarget) { propTarget in
                let existingSpec: QuickActionPropertySpec? = {
                    if case .edit(_, let spec) = propTarget { return spec }
                    return nil
                }()
                QuickActionPropertyEditorSheet(
                    existing: existingSpec,
                    existingKeys: Set(properties.map(\.id)),
                    onSave: { newSpec in
                        if case .edit(let idx, _) = propTarget, properties.indices.contains(idx) {
                            properties[idx] = newSpec
                        } else {
                            properties.removeAll { $0.id == newSpec.id }
                            properties.append(newSpec)
                        }
                    },
                    onDelete: {
                        if case .edit(let idx, _) = propTarget, properties.indices.contains(idx) {
                            properties.remove(at: idx)
                        }
                    }
                )
            }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
    }

    private func propertySummary(for prop: QuickActionPropertySpec) -> String {
        var parts: [String] = []
        if let value = prop.defaultValue, !value.isEmpty {
            parts.append("Default: \(value)")
        } else {
            parts.append("No default")
        }
        if !prop.allowedValues.isEmpty {
            parts.append("Choices: \(prop.allowedValues.joined(separator: ", "))")
        }
        return parts.joined(separator: " · ")
    }
}

/// Native Form sheet to configure a Quick Action's frontmatter property key, default value, and allowed choices.
struct QuickActionPropertyEditorSheet: View {
    let existing: QuickActionPropertySpec?
    let existingKeys: Set<String>
    let onSave: (QuickActionPropertySpec) -> Void
    let onDelete: () -> Void

    @Environment(\.dismiss) private var dismiss

    @State private var key: String
    @State private var defaultValue: String
    @State private var allowedValuesText: String

    init(
        existing: QuickActionPropertySpec?,
        existingKeys: Set<String>,
        onSave: @escaping (QuickActionPropertySpec) -> Void,
        onDelete: @escaping () -> Void
    ) {
        self.existing = existing
        self.existingKeys = existingKeys
        self.onSave = onSave
        self.onDelete = onDelete

        _key = State(initialValue: existing?.key ?? "")
        let initialChoices = existing?.allowedValues ?? []
        let rawDefault = existing?.defaultValue ?? ""
        let normalizedInitialDefault: String = {
            guard !initialChoices.isEmpty, !rawDefault.isEmpty else { return rawDefault }
            return initialChoices.first(where: { $0.caseInsensitiveCompare(rawDefault) == .orderedSame }) ?? ""
        }()
        _defaultValue = State(initialValue: normalizedInitialDefault)
        _allowedValuesText = State(initialValue: initialChoices.joined(separator: ", "))
    }

    private var trimmedKey: String {
        key.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var parsedChoices: [String] {
        QuickActionPropertySpec.parseAllowedValuesCSV(allowedValuesText)
    }

    private var isDuplicateKey: Bool {
        let norm = NoteDocument.normalizedKey(trimmedKey)
        guard !norm.isEmpty else { return false }
        if let existing, existing.id == norm { return false }
        return existingKeys.contains(norm)
    }

    private var isReservedSystemKey: Bool {
        !trimmedKey.isEmpty && !QuickActionPropertySpec.isSupportedKey(trimmedKey) && NoteDocument.isValidKey(trimmedKey)
    }

    private var canSave: Bool {
        !trimmedKey.isEmpty && QuickActionPropertySpec.isSupportedKey(trimmedKey) && !isDuplicateKey
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Property") {
                    TextField("Key", text: $key, prompt: Text("e.g. type, severity"))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("quick-action-property-key-field")

                    if isDuplicateKey {
                        Text("This property is already configured on this action.")
                            .font(.caption)
                            .foregroundStyle(.red)
                    } else if isReservedSystemKey {
                        Text("This property name is managed automatically by Spiti+.")
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                }

                Section("Allowed Choices") {
                    TextField(
                        "Comma-separated choices",
                        text: $allowedValuesText,
                        prompt: Text("e.g. low, medium, high, critical")
                    )
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .onChange(of: allowedValuesText) { _, _ in
                        let choices = parsedChoices
                        guard !choices.isEmpty, !defaultValue.isEmpty else { return }
                        if let exactMatch = choices.first(where: { $0.caseInsensitiveCompare(defaultValue) == .orderedSame }) {
                            if defaultValue != exactMatch {
                                defaultValue = exactMatch
                            }
                        } else {
                            defaultValue = ""
                        }
                    }
                    .accessibilityIdentifier("quick-action-property-choices-field")

                    Text("Leave blank for free text. When set, notes show a picker with these choices.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Section("Default Value") {
                    if !parsedChoices.isEmpty {
                        Picker("Default", selection: $defaultValue) {
                            Text("None (pick later)").tag("")
                            ForEach(parsedChoices, id: \.self) { choice in
                                Text(choice).tag(choice)
                            }
                        }
                        .accessibilityIdentifier("quick-action-property-default-picker")
                    } else {
                        TextField("Value", text: $defaultValue, prompt: Text("e.g. bug"))
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .accessibilityIdentifier("quick-action-property-default-field")
                    }
                }

                if existing != nil {
                    Section {
                        Button("Remove Property", role: .destructive) {
                            onDelete()
                            dismiss()
                        }
                    }
                }
            }
            .navigationTitle(existing == nil ? "Add Property" : "Edit Property")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        let choices = parsedChoices
                        let trimmedDefault = defaultValue.trimmingCharacters(in: .whitespacesAndNewlines)
                        let effectiveDefault: String? = {
                            if trimmedDefault.isEmpty { return nil }
                            if !choices.isEmpty, !choices.contains(where: { $0.caseInsensitiveCompare(trimmedDefault) == .orderedSame }) {
                                return nil
                            }
                            return trimmedDefault
                        }()
                        let spec = QuickActionPropertySpec(
                            key: trimmedKey,
                            defaultValue: effectiveDefault,
                            allowedValues: choices
                        )
                        onSave(spec)
                        dismiss()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Color.spitiAccent)
                    .disabled(!canSave)
                    .accessibilityIdentifier("quick-action-property-save-button")
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}

/// Native toolbar/header button or menu for executing resolved Quick Actions on a page.
struct QuickActionsToolbarControl: View {
    let actions: [ResolvedPathQuickAction]
    let compactStyle: Bool
    let onRun: (ResolvedPathQuickAction) -> Void

    var body: some View {
        if actions.count == 1, let single = actions.first {
            Button {
                onRun(single)
            } label: {
                if compactStyle {
                    HStack(spacing: 4) {
                        Image(systemName: single.action.icon)
                            .font(.system(size: 12, weight: .medium))
                        Text(single.action.name)
                            .font(.system(size: 12, weight: .medium))
                            .lineLimit(1)
                    }
                    .foregroundStyle(.primary)
                } else {
                    Label(single.action.name, systemImage: single.action.icon)
                }
            }
            .accessibilityLabel(single.action.name)
            .accessibilityIdentifier("page-quick-action-\(single.action.id)")
            .help("\(single.action.name) (\(single.displayTargetPath))")
        } else if actions.count > 1 {
            Menu {
                ForEach(actions) { resolved in
                    Button {
                        onRun(resolved)
                    } label: {
                        Label(resolved.action.name, systemImage: resolved.action.icon)
                    }
                    .accessibilityIdentifier("page-quick-action-\(resolved.action.id)")
                }
            } label: {
                if compactStyle {
                    HStack(spacing: 4) {
                        Image(systemName: "bolt")
                            .font(.system(size: 12, weight: .medium))
                        Text("Actions")
                            .font(.system(size: 12, weight: .medium))
                    }
                    .foregroundStyle(.primary)
                } else {
                    Label("Quick Actions", systemImage: "bolt")
                }
            }
            .accessibilityLabel("Quick Actions")
            .accessibilityIdentifier("page-quick-actions-menu")
        }
    }
}
