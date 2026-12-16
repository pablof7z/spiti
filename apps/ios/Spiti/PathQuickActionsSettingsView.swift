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

/// Manages path-specific Quick Actions declared directly on a path (declared-only view).
struct PathQuickActionsManagerView: View {
    @ObservedObject var store: WorkspaceStore
    @ObservedObject var sync: WorkspaceSyncCoordinator
    let target: SettingsPathTarget

    @State private var editingTarget: EditingTarget?
    @State private var errorMessage: String?

    private enum EditingTarget: Identifiable, Hashable {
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
        target: SettingsPathTarget
    ) {
        self.store = store
        self.sync = sync
        self.target = target
    }

    private var canEditShared: Bool {
        if sync.isLinked {
            return sync.canRenameGroup
        }
        return store.folder != nil
    }

    private var configuredActions: [PathQuickAction] {
        store.definedQuickActions(forScopePath: target.scopePath, scope: .everyoneInGroup)
    }

    private var existingIDs: Set<String> {
        Set(configuredActions.map(\.id))
    }

    var body: some View {
        List {
            if configuredActions.isEmpty {
                ContentUnavailableView {
                    Label("No Quick Actions", systemImage: "bolt")
                } description: {
                    Text("Add a one-tap action to create notes in a folder with optional templates and properties.")
                } actions: {
                    Button("Add Quick Action") {
                        editingTarget = .create
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Color.spitiAccent)
                    .disabled(!canEditShared)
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
                .disabled(!canEditShared)
                .accessibilityIdentifier("path-settings-add-quick-action-button")
            }
        }
        .navigationDestination(item: $editingTarget) { editTarget in
            let existing: PathQuickAction? = {
                if case .edit(let action) = editTarget { return action }
                return nil
            }()
            PathQuickActionEditorView(
                store: store,
                scopePath: target.scopePath,
                existing: existing,
                existingIDs: existingIDs,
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
        var parts: [String] = []
        if !action.targetPath.isEmpty {
            parts.append(action.targetPath)
        }
        parts.append(action.openMode.displayName)
        if action.scope != .thisPath {
            parts.append(action.scope.displayName)
        }
        if !action.properties.isEmpty {
            let count = action.properties.count
            parts.append(count == 1 ? "1 property" : "\(count) properties")
        }
        return parts.joined(separator: " · ")
    }

    private func saveActions(_ actions: [PathQuickAction]) {
        errorMessage = nil
        do {
            try sync.setSharedPathQuickActions(actions, for: target)
            UISelectionFeedbackGenerator().selectionChanged()
        } catch {
            UINotificationFeedbackGenerator().notificationOccurred(.error)
            errorMessage = error.localizedDescription
        }
    }
}

/// Pushed editor for a single Path Quick Action using progressive disclosure and inline property editing (zero modal stacking).
struct PathQuickActionEditorView: View {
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
    @State private var propertyDrafts: [PropertyDraft]

    @State private var showsIconPicker = false
    @State private var showsTemplateOptions: Bool
    @State private var showsPropertiesSection: Bool
    @State private var showsScopeSection: Bool

    private struct PropertyDraft: Identifiable, Equatable {
        let id = UUID()
        var key: String
        var defaultValue: String
        var allowedValuesText: String

        var trimmedKey: String {
            key.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        var parsedChoices: [String] {
            QuickActionPropertySpec.parseAllowedValuesCSV(allowedValuesText)
        }

        var isReservedSystemKey: Bool {
            !trimmedKey.isEmpty && !QuickActionPropertySpec.isSupportedKey(trimmedKey) && NoteDocument.isValidKey(trimmedKey)
        }

        var isInvalidKeySyntax: Bool {
            !trimmedKey.isEmpty && !NoteDocument.isValidKey(trimmedKey)
        }

        var spec: QuickActionPropertySpec? {
            guard !trimmedKey.isEmpty, QuickActionPropertySpec.isSupportedKey(trimmedKey) else { return nil }
            let trimmedDefault = defaultValue.trimmingCharacters(in: .whitespacesAndNewlines)
            let choices = parsedChoices
            let resolvedDefault: String? = {
                guard !trimmedDefault.isEmpty else { return nil }
                if !choices.isEmpty {
                    return choices.first(where: { $0.caseInsensitiveCompare(trimmedDefault) == .orderedSame })
                }
                return trimmedDefault
            }()
            return QuickActionPropertySpec(
                key: trimmedKey,
                defaultValue: resolvedDefault,
                allowedValues: choices
            )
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

        let initialTemplatePath = existing?.templatePath ?? ""
        let initialDefaultTitle = existing?.defaultTitle ?? ""
        let initialBodyTemplate = existing?.bodyTemplate ?? ""
        let initialScope = existing?.scope ?? .thisPath
        let initialProps: [PropertyDraft] = (existing?.properties ?? []).map { prop in
            PropertyDraft(
                key: prop.key,
                defaultValue: prop.defaultValue ?? "",
                allowedValuesText: prop.allowedValues.joined(separator: ", ")
            )
        }

        _name = State(initialValue: existing?.name ?? "")
        _icon = State(initialValue: existing?.icon ?? PathQuickAction.defaultIcon)
        _actionScope = State(initialValue: initialScope)
        _targetPath = State(initialValue: existing?.targetPath ?? "")
        _templatePath = State(initialValue: initialTemplatePath)
        _defaultTitle = State(initialValue: initialDefaultTitle)
        _bodyTemplate = State(initialValue: initialBodyTemplate)
        _openMode = State(initialValue: existing?.openMode ?? .splitRight)
        _propertyDrafts = State(initialValue: initialProps)

        _showsTemplateOptions = State(initialValue: !initialTemplatePath.isEmpty || !initialDefaultTitle.isEmpty || !initialBodyTemplate.isEmpty)
        _showsPropertiesSection = State(initialValue: !initialProps.isEmpty)
        _showsScopeSection = State(initialValue: initialScope != .thisPath)
    }

    private var trimmedName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var targetPathIsValid: Bool {
        PathQuickActionResolver.isValidTargetPath(targetPath)
    }

    private var hasInvalidPropertyDraft: Bool {
        var seen: Set<String> = []
        for draft in propertyDrafts {
            let trimmed = draft.trimmedKey
            if trimmed.isEmpty { continue }
            if !QuickActionPropertySpec.isSupportedKey(trimmed) { return true }
            let norm = NoteDocument.normalizedKey(trimmed)
            if !seen.insert(norm).inserted { return true }
        }
        return false
    }

    private var canSave: Bool {
        !trimmedName.isEmpty && targetPathIsValid && !hasInvalidPropertyDraft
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
        Form {
            Section {
                HStack(spacing: 12) {
                    Button {
                        showsIconPicker = true
                    } label: {
                        ZStack {
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(Color(uiColor: .tertiarySystemFill))
                                .frame(width: 36, height: 36)
                            Image(systemName: icon)
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(.primary)
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Choose Icon")
                    .accessibilityIdentifier("quick-action-icon-picker")
                    .popover(isPresented: $showsIconPicker, arrowEdge: .bottom) {
                        iconGridPopover
                    }

                    TextField("Action name", text: $name, prompt: Text("e.g. New bug"))
                        .font(.body)
                        .accessibilityIdentifier("quick-action-name-field")
                }

                VStack(alignment: .leading, spacing: 4) {
                    TextField("Folder", text: $targetPath, prompt: Text("Same folder, or e.g. bugs"))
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
                }

                Picker("Open in", selection: $openMode) {
                    ForEach(QuickActionOpenMode.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .accessibilityIdentifier("quick-action-open-mode-picker")
            }

            Section {
                DisclosureGroup("Template", isExpanded: $showsTemplateOptions) {
                    Picker("Note", selection: $templatePath) {
                        Text("None").tag("")
                        if hasUnlistedTemplatePath {
                            Text(templatePath).tag(templatePath)
                        }
                        ForEach(availableTemplateNotes, id: \.path) { item in
                            Text(item.title).tag(item.path)
                        }
                    }
                    .accessibilityIdentifier("quick-action-template-picker")

                    TextField("Default title", text: $defaultTitle, prompt: Text("Leave blank to type on create"))
                        .accessibilityIdentifier("quick-action-default-title-field")

                    if templatePath.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Body")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            TextEditor(text: $bodyTemplate)
                                .frame(minHeight: 72)
                                .font(.body)
                                .accessibilityIdentifier("quick-action-body-template-field")
                            Text("Variables: {{date}}, {{parent}}, {{user}}")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }
                    }
                }

                DisclosureGroup("Properties", isExpanded: $showsPropertiesSection) {
                    ForEach($propertyDrafts) { $draft in
                        let choices = draft.parsedChoices
                        let isDuplicate: Bool = {
                            let norm = NoteDocument.normalizedKey(draft.trimmedKey)
                            guard !norm.isEmpty else { return false }
                            return propertyDrafts.filter { NoteDocument.normalizedKey($0.trimmedKey) == norm }.count > 1
                        }()
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 8) {
                                TextField("Key", text: $draft.key, prompt: Text("e.g. status"))
                                    .textInputAutocapitalization(.never)
                                    .autocorrectionDisabled()
                                    .font(.subheadline.weight(.medium))
                                if choices.isEmpty {
                                    TextField("Default", text: $draft.defaultValue, prompt: Text("Optional default"))
                                        .textInputAutocapitalization(.never)
                                        .autocorrectionDisabled()
                                        .font(.subheadline)
                                } else {
                                    Picker("Default", selection: $draft.defaultValue) {
                                        Text("None").tag("")
                                        ForEach(choices, id: \.self) { choice in
                                            Text(choice).tag(choice)
                                        }
                                    }
                                    .labelsHidden()
                                }
                                Button(role: .destructive) {
                                    propertyDrafts.removeAll { $0.id == draft.id }
                                } label: {
                                    Image(systemName: "minus.circle.fill")
                                        .foregroundStyle(.secondary)
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("Remove property")
                            }

                            TextField(
                                "Choices",
                                text: $draft.allowedValuesText,
                                prompt: Text("Optional choices (comma-separated)")
                            )
                            .font(.caption)
                            .foregroundStyle(.secondary)

                            if draft.isReservedSystemKey {
                                Text("“\(draft.trimmedKey)” is managed automatically by Spiti+.")
                                    .font(.caption2)
                                    .foregroundStyle(.red)
                            } else if draft.isInvalidKeySyntax {
                                Text("Use letters, numbers, hyphens, or underscores.")
                                    .font(.caption2)
                                    .foregroundStyle(.red)
                            } else if isDuplicate {
                                Text("Duplicate property key.")
                                    .font(.caption2)
                                    .foregroundStyle(.red)
                            }
                        }
                        .padding(.vertical, 2)
                    }

                    Button {
                        propertyDrafts.append(PropertyDraft(key: "", defaultValue: "", allowedValuesText: ""))
                    } label: {
                        Label("Add Property", systemImage: "plus")
                    }
                    .accessibilityIdentifier("quick-action-add-property-button")
                }

                DisclosureGroup("Scope", isExpanded: $showsScopeSection) {
                    Picker("Applies to", selection: $actionScope) {
                        ForEach(QuickActionScope.allCases) { scopeCase in
                            Text(scopeCase.displayName).tag(scopeCase)
                        }
                    }
                    .accessibilityIdentifier("quick-action-scope-picker")

                    Text(actionScope.description(forScopePath: scopePath))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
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
        .formStyle(.grouped)
        .navigationTitle(existing == nil ? "New Quick Action" : "Quick Action")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") {
                    let resolvedID = existing?.id ?? PathQuickAction.makeID(
                        from: trimmedName,
                        existingIDs: existingIDs
                    )
                    let resolvedProperties = propertyDrafts.compactMap(\.spec)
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
                        properties: resolvedProperties,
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
    }

    private var iconGridPopover: some View {
        let columns = Array(repeating: GridItem(.fixed(36), spacing: 8), count: 5)
        return VStack(alignment: .leading, spacing: 8) {
            LazyVGrid(columns: columns, spacing: 8) {
                ForEach(iconChoices, id: \.self) { symbol in
                    let selected = symbol == icon
                    Button {
                        icon = symbol
                        showsIconPicker = false
                    } label: {
                        Image(systemName: symbol)
                            .font(.system(size: 16, weight: selected ? .semibold : .regular))
                            .foregroundStyle(.primary)
                            .frame(width: 36, height: 36)
                            .background(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(selected ? Color(uiColor: .secondarySystemFill) : Color.clear)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .strokeBorder(selected ? Color.primary.opacity(0.35) : Color.clear, lineWidth: 1)
                            )
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(symbol)
                }
            }
        }
        .padding(12)
        .presentationCompactAdaptation(.popover)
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
