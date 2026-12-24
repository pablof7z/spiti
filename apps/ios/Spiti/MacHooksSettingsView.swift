#if targetEnvironment(macCatalyst)
import SpitiPluginKit
import SwiftUI

struct MacHooksSettingsView: View {
    @StateObject private var viewModel: MacHooksSettingsViewModel
    let defaultGroup: String?
    let pluginHost: SpitiPluginHost?

    @MainActor
    init(
        viewModel: MacHooksSettingsViewModel? = nil,
        defaultGroup: String? = nil,
        pluginHost: SpitiPluginHost? = nil
    ) {
        _viewModel = StateObject(wrappedValue: viewModel ?? MacHooksSettingsViewModel())
        self.defaultGroup = defaultGroup
        self.pluginHost = pluginHost
    }

    var body: some View {
        Form {
            hostSection
            feedbackSection
            hooksListSection
        }
        .formStyle(.grouped)
        .navigationTitle("Hooks")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    Task { await viewModel.refresh() }
                } label: {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }
                .disabled(viewModel.isLoading || viewModel.isApplying)
                .accessibilityIdentifier("hooks-refresh-button")
            }
        }
        .task {
            await viewModel.refresh()
        }
    }

    @ViewBuilder
    private var hostSection: some View {
        Section("Status") {
            if let status = viewModel.status {
                LabeledContent("Active Revision") {
                    Text(status.shortActiveRevision)
                        .font(.footnote.monospaced())
                        .foregroundStyle(.secondary)
                }
                if status.savedRevision != status.activeRevision {
                    LabeledContent("Saved Revision") {
                        Text("\(status.shortSavedRevision) (not yet active)")
                            .font(.footnote.monospaced())
                            .foregroundStyle(.orange)
                    }
                }
                if status.diskChanged {
                    HStack {
                        Label("Configuration on disk differs from active rules.", systemImage: "exclamationmark.triangle")
                            .font(.footnote)
                            .foregroundStyle(.orange)
                        Spacer()
                        Button("Reload") {
                            Task { await viewModel.reloadFromDisk() }
                        }
                        .buttonStyle(.bordered)
                        .accessibilityIdentifier("hooks-reload-disk-button")
                    }
                }

                Toggle(
                    isOn: Binding(
                        get: { status.hooksEnabled },
                        set: { next in
                            Task { await viewModel.setGlobalEnabled(next) }
                        }
                    )
                ) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Run Hooks")
                        Text(status.hooksEnabled ? "Matching rules run automatically." : "All hooks are paused globally.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                .disabled(viewModel.isApplying)
                .accessibilityIdentifier("hooks-global-toggle")
            } else if viewModel.isLoading {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("Loading hooks…")
                        .foregroundStyle(.secondary)
                }
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    Label("Hooks Unavailable", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .font(.subheadline.weight(.semibold))
                    Text(viewModel.errorMessage ?? "Spiti+ could not load the local hooks store.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Button("Retry") {
                        Task { await viewModel.refresh() }
                    }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("hooks-retry-button")
                }
                .padding(.vertical, 4)
            }
        }
    }

    @ViewBuilder
    private var feedbackSection: some View {
        if let banner = viewModel.statusBanner {
            Section {
                Label(banner, systemImage: "checkmark.circle.fill")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        if let err = viewModel.errorMessage, viewModel.status != nil {
            Section {
                VStack(alignment: .leading, spacing: 6) {
                    Label(err, systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote)
                        .foregroundStyle(.red)
                    if viewModel.conflictDetected {
                        Button("Reload from Disk") {
                            Task { await viewModel.reloadFromDisk() }
                        }
                        .buttonStyle(.bordered)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var hooksListSection: some View {
        if let status = viewModel.status {
            Section("Configured Hooks") {
                if status.hooks.isEmpty {
                    Text("No hooks configured in config.json or hooks.json.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(status.hooks) { item in
                        NavigationLink {
                            MacHookRuleEditorView(
                                viewModel: viewModel,
                                item: item,
                                globalEnabled: status.hooksEnabled,
                                defaultGroup: defaultGroup,
                                pluginHost: pluginHost
                            )
                        } label: {
                            hookRow(item: item, globalEnabled: status.hooksEnabled)
                        }
                        .accessibilityIdentifier("hooks-row-\(item.id)")
                    }
                }
            }
        }
    }

    private func hookRow(item: ManagedHookRecord, globalEnabled: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text(item.config.id)
                    .font(.body.weight(.medium))
                Spacer()
                Text(effectiveStateLabel(item: item, globalEnabled: globalEnabled))
                    .font(.caption.weight(.medium))
                    .foregroundStyle(item.effectiveEnabled ? Color.green : Color.secondary)
            }

            HStack(spacing: 8) {
                Text(item.config.group ?? "All spaces")
                Text("·")
                Text(item.config.events.map(\.rawValue).joined(separator: ", "))
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
            .lineLimit(1)

            if let appCommand = item.config.appCommand, !appCommand.commandId.isEmpty {
                Text(appCommand.commandId)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            } else if let executable = item.config.command.first, !executable.isEmpty {
                Text(item.config.command.joined(separator: " "))
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            if let err = item.lastError {
                Label("\(err.path): \(err.error)", systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.red)
                    .lineLimit(2)
            } else if let run = item.lastRun {
                Text("Last run: \(run.status) on \(run.path) (\(run.durationMs) ms)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(.vertical, 2)
    }

    private func effectiveStateLabel(item: ManagedHookRecord, globalEnabled: Bool) -> String {
        if item.effectiveEnabled {
            return "Active"
        }
        if !globalEnabled && item.config.enabled {
            return "Paused (Global)"
        }
        return "Paused"
    }
}

struct MacHookRuleEditorView: View {
    @ObservedObject var viewModel: MacHooksSettingsViewModel
    let originalID: String
    let source: HookConfigSourceKind
    let globalEnabled: Bool
    let pluginHost: SpitiPluginHost?

    @State private var draft: HookConfigModel
    @State private var pathsText: String
    @State private var frontmatterText: String
    @State private var newArgKey: String = ""
    @State private var isCommandPickerPresented = false
    @State private var resolvedParameters: [PluginCommandParameter]?
    @State private var paramCompletions: [String: [PluginCommandCompletion]] = [:]
    @State private var testPath: String = ""
    @State private var testGroup: String
    @State private var testEvent: HookEventKind = .noteSaved
    @State private var testOrigin: HookTestOrigin = .humanUI

    init(
        viewModel: MacHooksSettingsViewModel,
        item: ManagedHookRecord,
        globalEnabled: Bool,
        defaultGroup: String?,
        pluginHost: SpitiPluginHost? = nil
    ) {
        self.viewModel = viewModel
        self.originalID = item.config.id
        self.source = item.source
        self.globalEnabled = globalEnabled
        self.pluginHost = pluginHost
        _draft = State(initialValue: item.config)
        _pathsText = State(initialValue: item.config.paths.joined(separator: "\n"))
        let fmLines = item.config.frontmatter
            .sorted { $0.key < $1.key }
            .map { "\($0.key)=\($0.value)" }
            .joined(separator: "\n")
        _frontmatterText = State(initialValue: fmLines)
        _testGroup = State(initialValue: item.config.group ?? defaultGroup ?? "personal")
        if let firstEvent = item.config.events.first {
            _testEvent = State(initialValue: firstEvent)
        }
    }

    private var selectedCommandDescriptor: AppCommandDescriptor? {
        guard let id = draft.appCommand?.commandId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !id.isEmpty else { return nil }
        return viewModel.availableCommands.first { $0.id.lowercased() == id }
    }

    private var commandParameters: [PluginCommandParameter] {
        guard let id = draft.appCommand?.commandId else { return [] }
        return ParameterizedCommandCatalog.commandParameters(id: id, pluginHost: pluginHost)
    }

    private var allDeclaredParameters: [PluginCommandParameter] {
        resolvedParameters ?? commandParameters
    }

    var body: some View {
        Form {
            Section("Rule") {
                LabeledContent("Source", value: source.displayName)
                TextField("Hook ID", text: $draft.id)
                    .accessibilityIdentifier("hook-editor-id-field")
                Toggle("Rule Enabled", isOn: $draft.enabled)
                    .accessibilityIdentifier("hook-editor-enabled-toggle")
                if !globalEnabled && draft.enabled {
                    Text("Hooks are paused globally, so this rule stays paused until global hooks resume.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                TextField(
                    "Space (empty = all spaces)",
                    text: Binding(
                        get: { draft.group ?? "" },
                        set: { draft.group = $0.isEmpty ? nil : $0 }
                    )
                )
                .accessibilityIdentifier("hook-editor-group-field")
            }

            Section("Trigger Events") {
                ForEach(HookEventKind.allCases) { event in
                    Toggle(
                        event.displayName,
                        isOn: Binding(
                            get: { draft.events.contains(event) },
                            set: { included in
                                if included {
                                    if !draft.events.contains(event) {
                                        draft.events.append(event)
                                    }
                                } else {
                                    draft.events.removeAll { $0 == event }
                                }
                            }
                        )
                    )
                    .accessibilityIdentifier("hook-editor-event-\(event.rawValue)")
                }
            }

            Section("Match Conditions") {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Path Globs (one per line)")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    TextEditor(text: $pathsText)
                        .font(.footnote.monospaced())
                        .frame(minHeight: 54)
                        .accessibilityIdentifier("hook-editor-paths-field")
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("Frontmatter Rules (key=value, one per line)")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    TextEditor(text: $frontmatterText)
                        .font(.footnote.monospaced())
                        .frame(minHeight: 54)
                        .accessibilityIdentifier("hook-editor-frontmatter-field")
                }

                TextField(
                    "View Path (optional, e.g. /views/work-board)",
                    text: Binding(
                        get: { draft.viewPath ?? "" },
                        set: { draft.viewPath = $0.isEmpty ? nil : $0 }
                    )
                )
                .accessibilityIdentifier("hook-editor-view-path-field")

                VStack(alignment: .leading, spacing: 4) {
                    Text("Where JSON (optional, mutually exclusive with View Path)")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    TextEditor(
                        text: Binding(
                            get: { draft.whereClauseJSON ?? "" },
                            set: { draft.whereClauseJSON = $0.isEmpty ? nil : $0 }
                        )
                    )
                    .font(.footnote.monospaced())
                    .frame(minHeight: 68)
                    .accessibilityIdentifier("hook-editor-where-field")
                }
            }

            Section("Action") {
                Picker(
                    "Run",
                    selection: Binding(
                        get: { draft.executionMode },
                        set: { mode in
                            switch mode {
                            case .shell:
                                draft.appCommand = nil
                                if draft.command.isEmpty { draft.command = [""] }
                            case .appCommand:
                                if draft.appCommand == nil {
                                    draft.appCommand = HookAppCommandModel()
                                }
                                draft.includeBody = false
                                draft.includeDiff = false
                            }
                        }
                    )
                ) {
                    ForEach(HookExecutionModeKind.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("hook-editor-execution-mode-picker")

                if draft.appCommand != nil {
                    HStack {
                        TextField(
                            "Command ID (e.g. plugin.<id>.<action>)",
                            text: Binding(
                                get: { draft.appCommand?.commandId ?? "" },
                                set: { draft.appCommand?.commandId = $0 }
                            )
                        )
                        .font(.body.monospaced())
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("hook-editor-command-id-field")

                        Button("Choose…") {
                            isCommandPickerPresented = true
                        }
                        .accessibilityIdentifier("hook-editor-choose-command-button")
                    }

                    if let desc = selectedCommandDescriptor {
                        LabeledContent("Mode", value: desc.executionMode == "headless" ? "Headless" : "UI (Mac App)")
                    }

                    if selectedCommandDescriptor?.executionMode == "ui" {
                        Toggle(
                            "Activate App When Running",
                            isOn: Binding(
                                get: { draft.appCommand?.activate ?? false },
                                set: { draft.appCommand?.activate = $0 }
                            )
                        )
                        .accessibilityIdentifier("hook-editor-activate-app-toggle")
                    }

                    ForEach(allDeclaredParameters) { param in
                        let currentVal = draft.appCommand?.arguments[param.id] ?? ""
                        let completions = paramCompletions[param.id] ?? []
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(param.placeholder)
                                    .font(.footnote.weight(.medium))
                                Spacer()
                                if !completions.isEmpty {
                                    Menu("Pick") {
                                        ForEach(completions) { option in
                                            Button(option.title) {
                                                draft.appCommand?.arguments[param.id] = option.id
                                            }
                                        }
                                    }
                                    .accessibilityIdentifier("hook-editor-param-menu-\(param.id)")
                                }
                            }
                            TextField(
                                "Value or {event.path} / {event.frontmatter.<key>}",
                                text: Binding(
                                    get: { currentVal },
                                    set: { draft.appCommand?.arguments[param.id] = $0 }
                                )
                            )
                            .font(.body.monospaced())
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .accessibilityIdentifier("hook-editor-app-arg-\(param.id)")
                        }
                    }

                    let declaredIDs = Set(allDeclaredParameters.map(\.id))
                    let extraKeys = (draft.appCommand?.arguments.keys.sorted() ?? [])
                        .filter { !declaredIDs.contains($0) }
                    ForEach(extraKeys, id: \.self) { key in
                        HStack {
                            Text(key)
                                .font(.footnote.monospaced())
                                .foregroundStyle(.secondary)
                            TextField(
                                "Value or {event.*}",
                                text: Binding(
                                    get: { draft.appCommand?.arguments[key] ?? "" },
                                    set: { draft.appCommand?.arguments[key] = $0 }
                                )
                            )
                            .font(.body.monospaced())
                            .accessibilityIdentifier("hook-editor-app-arg-\(key)")

                            Button(role: .destructive) {
                                draft.appCommand?.arguments.removeValue(forKey: key)
                            } label: {
                                Label("Remove \(key)", systemImage: "minus.circle")
                                    .labelStyle(.iconOnly)
                            }
                            .buttonStyle(.borderless)
                        }
                    }

                    HStack(spacing: 8) {
                        TextField("Add argument key", text: $newArgKey)
                            .font(.body.monospaced())
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .accessibilityIdentifier("hook-editor-app-new-arg-key")

                        Button("Add") {
                            let key = newArgKey.trimmingCharacters(in: .whitespacesAndNewlines)
                            guard !key.isEmpty else { return }
                            draft.appCommand?.arguments[key] = draft.appCommand?.arguments[key] ?? ""
                            newArgKey = ""
                        }
                        .disabled(newArgKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .accessibilityIdentifier("hook-editor-app-add-arg-button")
                    }
                } else {
                    TextField(
                        "Executable",
                        text: Binding(
                            get: { draft.command.first ?? "" },
                            set: { newExec in
                                if draft.command.isEmpty {
                                    draft.command = [newExec]
                                } else {
                                    draft.command[0] = newExec
                                }
                            }
                        )
                    )
                    .font(.body.monospaced())
                    .accessibilityIdentifier("hook-editor-executable-field")

                    ForEach(Array(draft.command.dropFirst().enumerated()), id: \.offset) { idx, _ in
                        HStack {
                            TextField(
                                "Argument \(idx + 1)",
                                text: Binding(
                                    get: {
                                        let target = idx + 1
                                        return target < draft.command.count ? draft.command[target] : ""
                                    },
                                    set: { newVal in
                                        let target = idx + 1
                                        if target < draft.command.count {
                                            draft.command[target] = newVal
                                        }
                                    }
                                )
                            )
                            .font(.body.monospaced())
                            .accessibilityIdentifier("hook-editor-arg-\(idx)")

                            Button(role: .destructive) {
                                let target = idx + 1
                                if target < draft.command.count {
                                    draft.command.remove(at: target)
                                }
                            } label: {
                                Label("Remove Argument", systemImage: "minus.circle")
                                    .labelStyle(.iconOnly)
                            }
                            .buttonStyle(.borderless)
                        }
                    }

                    Button("Add Argument") {
                        if draft.command.isEmpty {
                            draft.command = ["", ""]
                        } else {
                            draft.command.append("")
                        }
                    }
                    .accessibilityIdentifier("hook-editor-add-arg-button")
                }
            }

            if draft.appCommand != nil {
                Section("Event Context Sent to Command") {
                    ForEach(HookContextFieldKind.allCases) { field in
                        Toggle(
                            field.displayName,
                            isOn: Binding(
                                get: { draft.appCommand?.context.contains(field) ?? false },
                                set: { included in
                                    guard var cmd = draft.appCommand else { return }
                                    if included {
                                        if !cmd.context.contains(field) {
                                            cmd.context.append(field)
                                        }
                                    } else {
                                        cmd.context.removeAll { $0 == field }
                                    }
                                    draft.appCommand = cmd
                                }
                            )
                        )
                        .accessibilityIdentifier("hook-editor-context-\(field.rawValue)")
                    }
                }
            }

            Section("Timing & Origins") {
                Stepper(
                    "Debounce: \(draft.debounceSecs)s",
                    value: $draft.debounceSecs,
                    in: 0...3600
                )
                Stepper(
                    "Timeout: \(draft.timeoutSecs)s",
                    value: $draft.timeoutSecs,
                    in: 1...600
                )
                Toggle("Ignore Local CLI Edits", isOn: $draft.ignoreLocal)
                Toggle("Ignore Agent Edits", isOn: $draft.ignoreAgentEdits)
                if draft.appCommand == nil {
                    Toggle("Include Diff in Payload", isOn: $draft.includeDiff)
                    Toggle("Include Body in Payload", isOn: $draft.includeBody)
                }
            }

            Section("Test Match (Uses Unsaved Draft — Never Runs Command)") {
                TextField("Space", text: $testGroup)
                    .accessibilityIdentifier("hook-test-group-field")
                TextField("Sample Note Path (e.g. /notes/sample)", text: $testPath)
                    .accessibilityIdentifier("hook-test-path-field")
                Picker("Event", selection: $testEvent) {
                    ForEach(HookEventKind.allCases) { ev in
                        Text(ev.displayName).tag(ev)
                    }
                }
                Picker("Origin", selection: $testOrigin) {
                    ForEach(HookTestOrigin.allCases) { orig in
                        Text(orig.displayName).tag(orig)
                    }
                }
                Button {
                    let current = materializedDraft()
                    Task {
                        await viewModel.testMatch(
                            draft: current,
                            group: testGroup,
                            path: testPath,
                            event: testEvent,
                            origin: testOrigin
                        )
                    }
                } label: {
                    if viewModel.isTestingMatch {
                        ProgressView()
                    } else {
                        Label("Test Match", systemImage: "checkmark.seal")
                    }
                }
                .disabled(viewModel.isTestingMatch || testPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .accessibilityIdentifier("hook-test-match-button")

                if let result = viewModel.lastTestResult {
                    Label(
                        result.matched ? "Matched: \(result.reason)" : "Not matched: \(result.reason)",
                        systemImage: result.matched ? "checkmark.circle.fill" : "xmark.circle"
                    )
                    .font(.footnote)
                    .foregroundStyle(result.matched ? Color.green : Color.secondary)
                    .accessibilityIdentifier("hook-test-match-result")
                }
            }

            if let err = viewModel.errorMessage {
                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        Label(err, systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote)
                            .foregroundStyle(.red)
                            .accessibilityIdentifier("hook-editor-error-label")
                        if viewModel.conflictDetected {
                            Button("Reload from Disk") {
                                Task { await viewModel.reloadFromDisk() }
                            }
                            .buttonStyle(.bordered)
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle(originalID)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Apply") {
                    let current = materializedDraft()
                    Task {
                        _ = await viewModel.saveHook(originalID: originalID, draft: current)
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(Color.spitiAccent)
                .disabled(viewModel.isApplying)
                .accessibilityIdentifier("hook-editor-apply-button")
            }
        }
        .sheet(isPresented: $isCommandPickerPresented) {
            MacHookCommandPickerSheet(
                commands: viewModel.availableCommands,
                selectedCommandID: draft.appCommand?.commandId ?? ""
            ) { chosen in
                if draft.appCommand == nil {
                    draft.appCommand = HookAppCommandModel(commandId: chosen.id)
                } else {
                    draft.appCommand?.commandId = chosen.id
                }
                isCommandPickerPresented = false
            }
        }
        .task {
            await viewModel.refreshAvailableCommands()
            await reloadCommandParameters()
        }
        .task(id: "\(draft.appCommand?.commandId ?? "")|\(draft.appCommand?.arguments.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: "&") ?? "")") {
            await reloadCommandParameters()
        }
    }

    private func reloadCommandParameters() async {
        guard let host = pluginHost,
              let commandID = draft.appCommand?.commandId.trimmingCharacters(in: .whitespacesAndNewlines),
              !commandID.isEmpty else {
            resolvedParameters = nil
            paramCompletions = [:]
            return
        }
        let bound = (draft.appCommand?.arguments ?? [:]).mapValues(CommandValue.string)
        let allParams = await ParameterizedCommandCatalog.resolvedCommandParameters(
            id: commandID, pluginHost: host, boundArguments: bound
        )
        guard !Task.isCancelled else { return }
        resolvedParameters = allParams
        var nextCompletions: [String: [PluginCommandCompletion]] = [:]
        for param in allParams where param.kind == .entity {
            nextCompletions[param.id] = await ParameterizedCommandCatalog.completeCommandArgument(
                pluginHost: host,
                canonicalCommandID: commandID,
                parameterID: param.id,
                query: "",
                boundArguments: bound
            )
        }
        guard !Task.isCancelled else { return }
        paramCompletions = nextCompletions
    }

    private func materializedDraft() -> HookConfigModel {
        var copy = draft
        if copy.appCommand != nil {
            copy.includeBody = false
            copy.includeDiff = false
        }
        copy.paths = pathsText
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        var fm: [String: String] = [:]
        for line in frontmatterText.split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty, let eq = trimmed.firstIndex(of: "=") else { continue }
            let key = String(trimmed[..<eq]).trimmingCharacters(in: .whitespaces)
            let val = String(trimmed[trimmed.index(after: eq)...]).trimmingCharacters(in: .whitespaces)
            if !key.isEmpty {
                fm[key] = val
            }
        }
        copy.frontmatter = fm
        return copy
    }
}

struct MacHookCommandPickerSheet: View {
    let commands: [AppCommandDescriptor]
    let selectedCommandID: String
    let onSelect: (AppCommandDescriptor) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var searchText = ""

    private var filteredCommands: [AppCommandDescriptor] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return commands }
        return commands.filter {
            $0.title.lowercased().contains(q)
                || $0.id.lowercased().contains(q)
                || $0.description.lowercased().contains(q)
        }
    }

    private var headlessCommands: [AppCommandDescriptor] {
        filteredCommands.filter { $0.executionMode == "headless" }
    }

    private var uiCommands: [AppCommandDescriptor] {
        filteredCommands.filter { $0.executionMode != "headless" }
    }

    var body: some View {
        NavigationStack {
            List {
                if !headlessCommands.isEmpty {
                    Section("Headless Commands (Daemon & Mac)") {
                        ForEach(headlessCommands, id: \.id) { cmd in
                            commandRow(cmd)
                        }
                    }
                }
                if !uiCommands.isEmpty {
                    Section("UI Commands (Mac App)") {
                        ForEach(uiCommands, id: \.id) { cmd in
                            commandRow(cmd)
                        }
                    }
                }
            }
            .searchable(text: $searchText, prompt: "Search commands")
            .navigationTitle("Choose Command")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
    }

    private func commandRow(_ cmd: AppCommandDescriptor) -> some View {
        Button {
            onSelect(cmd)
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(cmd.title)
                        .font(.body)
                        .foregroundStyle(.primary)
                    Text(cmd.id)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if cmd.id.caseInsensitiveCompare(selectedCommandID) == .orderedSame {
                    Image(systemName: "checkmark")
                        .foregroundStyle(Color.spitiAccent)
                }
            }
        }
    }
}
#endif
