import SwiftUI
import UIKit

struct HotkeysSettingsView: View {
    @ObservedObject var keymap: KeymapStore

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ObservedObject private var commandRouter = WorkspaceCommandRouter.shared
    @State private var searchText = ""
    @State private var recordingTarget: CommandTarget? = nil
    @State private var recordingTitle: String = ""
    @State private var recordingHint: String? = nil
    @State private var numberedTabsExpanded = false
    @State private var pendingConflict: HotkeyConflictPrompt? = nil
    @State private var confirmingResetAll = false
    @State private var renamingPreset: LauncherPreset? = nil
    @State private var renameDraft: String = ""

    private var trimmedQuery: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var isSearching: Bool {
        !trimmedQuery.isEmpty
    }

    private var filteredPresets: [LauncherPreset] {
        guard isSearching else { return keymap.presets }
        let query = trimmedQuery
        return keymap.presets.filter { preset in
            if preset.title.localizedCaseInsensitiveContains(query) { return true }
            if preset.spec.tab.title.localizedCaseInsensitiveContains(query) { return true }
            if preset.spec.query.localizedCaseInsensitiveContains(query) { return true }
            if let scope = preset.spec.scopePath?.rawValue, scope.localizedCaseInsensitiveContains(query) { return true }
            if let binding = keymap.binding(for: .launcherPreset(id: preset.id)) {
                if binding.displayString.localizedCaseInsensitiveContains(query) { return true }
                if binding.accessibilityLabel.localizedCaseInsensitiveContains(query) { return true }
            }
            return false
        }
    }

    private var filteredLayoutCommands: [DynamicLayoutCommand] {
        guard !keymap.dynamicLayoutCommands.isEmpty else { return [] }
        guard isSearching else { return keymap.dynamicLayoutCommands }
        let query = trimmedQuery
        return keymap.dynamicLayoutCommands.filter { cmd in
            if cmd.title.localizedCaseInsensitiveContains(query) { return true }
            if let binding = keymap.binding(for: cmd.target) {
                if binding.displayString.localizedCaseInsensitiveContains(query) { return true }
                if binding.accessibilityLabel.localizedCaseInsensitiveContains(query) { return true }
            }
            return false
        }
    }

    private var nonPresetCustomEntries: [CustomShortcutEntry] {
        let layoutTargets = Set(keymap.dynamicLayoutCommands.map(\.target))
        return keymap.customShortcutEntries.filter { entry in
            if case .launcherPreset = entry.target { return false }
            if layoutTargets.contains(entry.target) { return false }
            return true
        }
    }

    private var filteredCustomEntries: [CustomShortcutEntry] {
        guard isSearching else { return nonPresetCustomEntries }
        let query = trimmedQuery
        return nonPresetCustomEntries.filter { entry in
            let info = resolvedInfo(for: entry.target)
            if info.title.localizedCaseInsensitiveContains(query) { return true }
            if let subtitle = info.subtitle, subtitle.localizedCaseInsensitiveContains(query) { return true }
            if entry.binding.displayString.localizedCaseInsensitiveContains(query) { return true }
            if entry.binding.accessibilityLabel.localizedCaseInsensitiveContains(query) { return true }
            return false
        }
    }

    #if targetEnvironment(macCatalyst)
    private static let navigationModifierChordChoices: [NavigationModifiers?] = [
        nil,
        [.command],
        [.shift],
        [.option],
        [.control],
        [.command, .shift],
        [.command, .option],
        [.shift, .option],
        [.control, .shift],
        [.control, .option],
    ]

    private var filteredNavigationModifierActions: [NavigationModifierAction] {
        guard isSearching else { return NavigationModifierAction.allCases }
        let query = trimmedQuery
        if "Navigation Modifiers".localizedCaseInsensitiveContains(query) {
            return NavigationModifierAction.allCases
        }
        return NavigationModifierAction.allCases.filter { action in
            if action.title.localizedCaseInsensitiveContains(query) { return true }
            if action.feedforwardSuffix.localizedCaseInsensitiveContains(query) { return true }
            if let mods = keymap.navigationModifiers.modifiers(for: action) {
                if mods.displaySymbols.localizedCaseInsensitiveContains(query) { return true }
                if mods.accessibilityNames.joined(separator: " ").localizedCaseInsensitiveContains(query) { return true }
            }
            return false
        }
    }
    #endif

    private var visibleCategories: [HotkeyCategory] {
        keymap.availableCategories.filter { category in
            !filteredPrimaryBuiltIns(in: category).isEmpty ||
            (category == .tabs && !filteredNumberedTabBuiltIns().isEmpty)
        }
    }

    private func matchesSearch(_ def: BuiltInCommandDefinition) -> Bool {
        guard isSearching else { return true }
        let query = trimmedQuery
        if def.title.localizedCaseInsensitiveContains(query) { return true }
        if let subtitle = def.subtitle, subtitle.localizedCaseInsensitiveContains(query) { return true }
        if def.category.title.localizedCaseInsensitiveContains(query) { return true }
        if let binding = keymap.binding(for: def.target) {
            if binding.displayString.localizedCaseInsensitiveContains(query) { return true }
            if binding.accessibilityLabel.localizedCaseInsensitiveContains(query) { return true }
        }
        return false
    }

    private func filteredPrimaryBuiltIns(in category: HotkeyCategory) -> [BuiltInCommandDefinition] {
        keymap.primaryBuiltIns(in: category).filter(matchesSearch)
    }

    private func filteredNumberedTabBuiltIns() -> [BuiltInCommandDefinition] {
        guard keymap.availableCategories.contains(.tabs) else { return [] }
        return keymap.numberedTabBuiltIns.filter(matchesSearch)
    }

    private func resolvedInfo(for target: CommandTarget) -> ResolvedCommandTargetInfo {
        if let catalog = commandRouter.activeCatalog {
            return catalog.resolveInfo(for: target)
        }
        return ResolvedCommandTargetInfo(
            title: keymap.title(for: target),
            subtitle: nil,
            systemImage: "command",
            isStale: false
        )
    }

    var body: some View {
        List {
            #if targetEnvironment(macCatalyst)
            if !filteredNavigationModifierActions.isEmpty {
                Section {
                    ForEach(filteredNavigationModifierActions) { action in
                        navigationModifierRow(for: action)
                    }
                    if keymap.hasCustomizedNavigationModifiers {
                        Button("Reset Navigation Modifiers") {
                            keymap.resetNavigationModifiers()
                        }
                        .accessibilityIdentifier("hotkeys-reset-navigation-modifiers")
                    }
                } header: {
                    Text("Navigation Modifiers")
                } footer: {
                    Text("Hold a modifier while clicking links, notes, groups, or pressing Return in the Launcher to choose where they open.")
                }
            }
            #endif

            if !filteredPresets.isEmpty {
                Section("Saved Launcher Commands") {
                    ForEach(filteredPresets) { preset in
                        presetRow(for: preset)
                    }
                }
            }

            if !filteredLayoutCommands.isEmpty {
                Section("Layouts") {
                    ForEach(filteredLayoutCommands) { cmd in
                        layoutCommandRow(for: cmd)
                    }
                }
            }

            if !filteredCustomEntries.isEmpty {
                Section("Custom Shortcuts") {
                    ForEach(filteredCustomEntries) { entry in
                        customShortcutRow(for: entry)
                    }
                }
            }

            ForEach(visibleCategories) { category in
                Section(category.title) {
                    ForEach(filteredPrimaryBuiltIns(in: category)) { def in
                        builtInRow(for: def)
                    }

                    if category == .tabs {
                        let tabDefs = filteredNumberedTabBuiltIns()
                        if isSearching {
                            ForEach(tabDefs) { def in
                                builtInRow(for: def)
                            }
                        } else if !tabDefs.isEmpty {
                            DisclosureGroup(isExpanded: $numberedTabsExpanded) {
                                ForEach(tabDefs) { def in
                                    builtInRow(for: def)
                                }
                            } label: {
                                numberedTabsHeader
                            }
                            .accessibilityIdentifier("hotkeys-numbered-tabs-group")
                        }
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .overlay {
            #if targetEnvironment(macCatalyst)
            let hasNavMatches = !filteredNavigationModifierActions.isEmpty
            #else
            let hasNavMatches = false
            #endif
            if !hasNavMatches && visibleCategories.isEmpty && filteredCustomEntries.isEmpty && filteredPresets.isEmpty && isSearching {
                ContentUnavailableView.search(text: trimmedQuery)
            }
        }
        .background {
            if let activeTarget = recordingTarget {
                HotkeyCaptureView(
                    isActive: true,
                    onCapture: { result in
                        handleCapture(result, for: activeTarget)
                    },
                    onResign: {
                        if recordingTarget == activeTarget {
                            stopRecording()
                        }
                    }
                )
                .frame(width: 1, height: 1)
                .opacity(0.01)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
        }
        .searchable(text: $searchText, prompt: "Search hotkeys")
        .navigationTitle("Hotkeys")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Reset All") {
                    stopRecording()
                    confirmingResetAll = true
                }
                .disabled(!keymap.hasCustomizations)
                .accessibilityIdentifier("hotkeys-reset-all-button")
            }
        }
        .alert("Reset All Hotkeys?", isPresented: $confirmingResetAll) {
            Button("Reset All", role: .destructive) {
                keymap.resetAll()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("All customized keyboard shortcuts will be restored to their defaults.")
        }
        .alert(
            "Shortcut Already in Use",
            isPresented: Binding(
                get: { pendingConflict != nil },
                set: { if !$0 { pendingConflict = nil } }
            ),
            presenting: pendingConflict
        ) { conflict in
            if conflict.conflict.canReplace {
                Button("Replace", role: .destructive) {
                    keymap.replaceBinding(conflict.binding, for: conflict.target, title: conflict.targetTitle)
                    pendingConflict = nil
                }
            }
            Button("Cancel", role: .cancel) {
                pendingConflict = nil
            }
        } message: { conflict in
            Text(conflict.message)
        }
        .alert(
            "Rename Launcher Command",
            isPresented: Binding(
                get: { renamingPreset != nil },
                set: { if !$0 { renamingPreset = nil } }
            )
        ) {
            TextField("Command name", text: $renameDraft)
            Button("Save") {
                if var preset = renamingPreset {
                    let trimmed = renameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty {
                        preset.title = trimmed
                        keymap.savePreset(preset)
                    }
                }
                renamingPreset = nil
            }
            Button("Cancel", role: .cancel) {
                renamingPreset = nil
            }
        }
        .onChange(of: recordingTarget) { _, newValue in
            keymap.isRecording = (newValue != nil)
        }
        .onDisappear {
            stopRecording()
        }
    }

    private var numberedTabsHeader: some View {
        HStack(spacing: 8) {
            Text("Switch to Tab 1–9")
                .foregroundStyle(.primary)
            Spacer(minLength: 8)
            Text(keymap.hasCustomizedNumberedTabs() ? "Customized" : "⌘1 – ⌘9")
                .font(.footnote.monospaced())
                .foregroundStyle(keymap.hasCustomizedNumberedTabs() ? Color.accentColor : HighContrastTint.secondaryText)
        }
    }

    // MARK: - Rows

    #if targetEnvironment(macCatalyst)
    @ViewBuilder
    private func navigationModifierRow(for action: NavigationModifierAction) -> some View {
        let current = keymap.navigationModifiers.modifiers(for: action)
        let choices: [NavigationModifiers?] = {
            if let current, !Self.navigationModifierChordChoices.contains(current) {
                return Self.navigationModifierChordChoices + [current]
            }
            return Self.navigationModifierChordChoices
        }()
        let selection = Binding<NavigationModifiers?>(
            get: { keymap.navigationModifiers.modifiers(for: action) },
            set: { keymap.setNavigationModifiers($0, for: action) }
        )

        Picker(selection: selection) {
            ForEach(choices, id: \.self) { choice in
                if let choice {
                    Text(choice.displaySymbols)
                        .tag(Optional(choice))
                } else {
                    Text("None")
                        .tag(Optional<NavigationModifiers>.none)
                }
            }
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(action.title)
                    if current != action.defaultModifiers {
                        Circle()
                            .fill(Color.accentColor)
                            .frame(width: 6, height: 6)
                            .accessibilityLabel("Customized")
                    }
                }
                Text("Open \(action.feedforwardSuffix)")
                    .font(.caption)
                    .foregroundStyle(HighContrastTint.secondaryText)
            }
        }
        .pickerStyle(.menu)
        .accessibilityIdentifier("hotkey-nav-modifier-\(action.rawValue)")
    }
    #endif

    @ViewBuilder
    private func layoutCommandRow(for cmd: DynamicLayoutCommand) -> some View {
        let target = cmd.target
        let isRecordingThis = (recordingTarget == target)
        let binding = keymap.binding(for: target)

        hotkeyRowContainer(
            title: cmd.title,
            subtitle: nil,
            isStale: false,
            isCustomized: binding != nil,
            isRecording: isRecordingThis,
            binding: binding,
            canResetToDefault: false,
            accessibilityID: "hotkey-row-\(cmd.id)",
            onReset: {},
            onToggleRecord: {
                if isRecordingThis { stopRecording() } else { startRecording(for: target, title: cmd.title) }
            }
        )
        .contextMenu {
            Button {
                startRecording(for: target, title: cmd.title)
            } label: {
                Label("Record Shortcut", systemImage: "keyboard")
            }
            if binding != nil {
                Button(role: .destructive) {
                    if isRecordingThis { stopRecording() }
                    keymap.setBinding(nil, for: target)
                } label: {
                    Label("Clear Shortcut", systemImage: "xmark.circle")
                }
            }
        }
    }

    @ViewBuilder
    private func presetRow(for preset: LauncherPreset) -> some View {
        let target = CommandTarget.launcherPreset(id: preset.id)
        let isRecordingThis = (recordingTarget == target)
        let binding = keymap.binding(for: target)

        hotkeyRowContainer(
            title: preset.title,
            subtitle: preset.spec.summarySubtitle,
            isStale: false,
            isCustomized: binding != nil,
            isRecording: isRecordingThis,
            binding: binding,
            canResetToDefault: false,
            accessibilityID: "hotkey-preset-\(preset.id.uuidString.lowercased())",
            onReset: {},
            onToggleRecord: {
                if isRecordingThis { stopRecording() } else { startRecording(for: target, title: preset.title) }
            }
        )
        .contextMenu {
            Button {
                startRecording(for: target, title: preset.title)
            } label: {
                Label("Record Shortcut", systemImage: "keyboard")
            }

            Button {
                renameDraft = preset.title
                renamingPreset = preset
            } label: {
                Label("Rename", systemImage: "pencil")
            }

            if binding != nil {
                Button(role: .destructive) {
                    if isRecordingThis { stopRecording() }
                    keymap.setBinding(nil, for: target)
                } label: {
                    Label("Clear Shortcut", systemImage: "xmark.circle")
                }
            }

            Divider()

            Button(role: .destructive) {
                if isRecordingThis { stopRecording() }
                keymap.deletePreset(id: preset.id)
            } label: {
                Label("Delete Command", systemImage: "trash")
            }
        }
        .swipeActions(edge: .trailing) {
            Button(role: .destructive) {
                if isRecordingThis { stopRecording() }
                keymap.deletePreset(id: preset.id)
            } label: {
                Label("Delete", systemImage: "trash")
            }
        }
    }

    @ViewBuilder
    private func customShortcutRow(for entry: CustomShortcutEntry) -> some View {
        let info = resolvedInfo(for: entry.target)
        let isRecordingThis = (recordingTarget == entry.target)

        hotkeyRowContainer(
            title: info.title,
            subtitle: info.subtitle,
            isStale: info.isStale,
            isCustomized: true,
            isRecording: isRecordingThis,
            binding: entry.binding,
            canResetToDefault: false,
            accessibilityID: "hotkey-custom-\(entry.target.storageID)",
            onReset: {},
            onToggleRecord: {
                if isRecordingThis { stopRecording() } else { startRecording(for: entry.target, title: info.title) }
            }
        )
        .contextMenu {
            Button {
                startRecording(for: entry.target, title: info.title)
            } label: {
                Label("Record Shortcut", systemImage: "keyboard")
            }

            Button(role: .destructive) {
                if isRecordingThis { stopRecording() }
                keymap.setBinding(nil, for: entry.target)
            } label: {
                Label(info.isStale ? "Remove Stale Shortcut" : "Clear Shortcut", systemImage: "trash")
            }
        }
        .swipeActions(edge: .trailing) {
            Button(role: .destructive) {
                if isRecordingThis { stopRecording() }
                keymap.setBinding(nil, for: entry.target)
            } label: {
                Label(info.isStale ? "Remove" : "Clear", systemImage: "trash")
            }
        }
    }

    @ViewBuilder
    private func builtInRow(for def: BuiltInCommandDefinition) -> some View {
        let target = def.target
        let isRecordingThis = (recordingTarget == target)
        let binding = keymap.binding(for: target)
        let isCustomized = keymap.isCustomized(target)

        hotkeyRowContainer(
            title: def.title,
            subtitle: def.subtitle,
            isStale: false,
            isCustomized: isCustomized,
            isRecording: isRecordingThis,
            binding: binding,
            canResetToDefault: isCustomized,
            accessibilityID: "hotkey-row-\(def.id)",
            onReset: {
                keymap.reset(target)
            },
            onToggleRecord: {
                if isRecordingThis { stopRecording() } else { startRecording(for: target, title: def.title) }
            }
        )
        .contextMenu {
            Button {
                startRecording(for: target, title: def.title)
            } label: {
                Label("Record Shortcut", systemImage: "keyboard")
            }

            if binding != nil {
                Button(role: .destructive) {
                    if isRecordingThis { stopRecording() }
                    keymap.setBinding(nil, for: target)
                } label: {
                    Label("Clear Shortcut", systemImage: "xmark.circle")
                }
            }

            if isCustomized {
                Button {
                    if isRecordingThis { stopRecording() }
                    keymap.reset(target)
                } label: {
                    Label("Reset to Default", systemImage: "arrow.counterclockwise")
                }
            }
        }
    }

    @ViewBuilder
    private func hotkeyRowContainer(
        title: String,
        subtitle: String?,
        isStale: Bool,
        isCustomized: Bool,
        isRecording: Bool,
        binding: HotkeyBinding?,
        canResetToDefault: Bool,
        accessibilityID: String,
        onReset: @escaping () -> Void,
        onToggleRecord: @escaping () -> Void
    ) -> some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 8) {
                    rowTitle(title: title, subtitle: subtitle, isStale: isStale, isRecording: isRecording, isCustomized: isCustomized)
                    rowControls(
                        title: title,
                        binding: binding,
                        isRecording: isRecording,
                        canResetToDefault: canResetToDefault,
                        accessibilityID: accessibilityID,
                        onReset: onReset,
                        onToggleRecord: onToggleRecord
                    )
                }
                .padding(.vertical, 4)
            } else {
                HStack(spacing: 12) {
                    rowTitle(title: title, subtitle: subtitle, isStale: isStale, isRecording: isRecording, isCustomized: isCustomized)
                    Spacer(minLength: 8)
                    rowControls(
                        title: title,
                        binding: binding,
                        isRecording: isRecording,
                        canResetToDefault: canResetToDefault,
                        accessibilityID: accessibilityID,
                        onReset: onReset,
                        onToggleRecord: onToggleRecord
                    )
                }
                .padding(.vertical, 2)
            }
        }
        .accessibilityIdentifier(accessibilityID)
    }

    private func rowTitle(
        title: String,
        subtitle: String?,
        isStale: Bool,
        isRecording: Bool,
        isCustomized: Bool
    ) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Text(title)
                    .foregroundStyle(isStale ? .secondary : .primary)
                if isStale {
                    Text("Not found")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(Color.orange)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(
                            Capsule()
                                .fill(Color.orange.opacity(0.14))
                        )
                } else if isCustomized && !isRecording {
                    Circle()
                        .fill(Color.accentColor)
                        .frame(width: 6, height: 6)
                        .accessibilityLabel("Customized")
                }
            }

            if isRecording, let hint = recordingHint {
                Text(hint)
                    .font(.caption)
                    .foregroundStyle(Color.orange)
            } else if let subtitle, !subtitle.isEmpty {
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(HighContrastTint.secondaryText)
            }
        }
    }

    private func rowControls(
        title: String,
        binding: HotkeyBinding?,
        isRecording: Bool,
        canResetToDefault: Bool,
        accessibilityID: String,
        onReset: @escaping () -> Void,
        onToggleRecord: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 6) {
            if canResetToDefault && !isRecording {
                Button(action: onReset) {
                    Image(systemName: "arrow.counterclockwise")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(HighContrastTint.secondaryText)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Reset to default")
                .accessibilityLabel("Reset \(title) to default")
            }

            Button(action: onToggleRecord) {
                HStack(spacing: 5) {
                    if isRecording {
                        Text("Type shortcut…")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.primary)
                        Image(systemName: "xmark.circle.fill")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else if let binding {
                        Text(binding.displayString)
                            .font(.subheadline.weight(.medium).monospaced())
                            .foregroundStyle(.primary)
                    } else {
                        Text("None")
                            .font(.subheadline)
                            .foregroundStyle(HighContrastTint.secondaryText)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .frame(minWidth: 64)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(
                            isRecording
                                ? Color(uiColor: .secondarySystemFill)
                                : Color(uiColor: .tertiarySystemFill)
                        )
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(
                            isRecording ? Color.clear : Color(uiColor: .separator).opacity(0.6),
                            lineWidth: 0.5
                        )
                )
            }
            .buttonStyle(.plain)
            .accessibilityLabel(title)
            .accessibilityValue(
                isRecording
                    ? "Recording shortcut"
                    : (binding?.accessibilityLabel ?? "Not set")
            )
            .accessibilityHint(
                isRecording
                    ? "Press a key combination, Delete to clear, or Escape to cancel"
                    : "Activate to record a new keyboard shortcut"
            )
            .accessibilityIdentifier("\(accessibilityID)-recorder")
        }
    }

    private func startRecording(for target: CommandTarget, title: String) {
        recordingHint = nil
        recordingTitle = title
        recordingTarget = target
    }

    private func stopRecording() {
        recordingHint = nil
        recordingTarget = nil
        keymap.isRecording = false
    }

    private func handleCapture(_ result: HotkeyCaptureResult, for target: CommandTarget) {
        switch result {
        case .cancel:
            stopRecording()
        case .clear:
            keymap.setBinding(nil, for: target)
            stopRecording()
        case .missingModifier:
            recordingHint = "Include ⌘, ⌥, or ⌃"
        case .captured(let binding):
            let capturedTitle = recordingTitle
            stopRecording()
            if let conflict = keymap.conflict(for: binding, assigningTo: target) {
                pendingConflict = HotkeyConflictPrompt(
                    target: target,
                    targetTitle: capturedTitle,
                    binding: binding,
                    conflict: conflict
                )
            } else {
                keymap.setBinding(binding, for: target, title: capturedTitle)
            }
        }
    }
}
