import SpitiPluginKit
import SwiftUI

struct CommandStepEditorView: View {
    let commands: [ExecutableCommandDescriptor]
    let step: CommandPipelineStep
    let stepIndex: Int
    let upstreamFields: [PipelineUpstreamField]
    let onSelectCommand: (String) -> Void
    let onChangeArgument: (String, CommandStepArgument?) -> Void
    let onChangeDisposition: (OpenDisposition?) -> Void
    let completeArgument: (String, String, String, [String: CommandValue]) async -> [PluginCommandCompletion]
    let dynamicParameters: [PluginCommandParameter]

    private struct CompletionTaskKey: Equatable {
        let schemaInput: CommandPipelineStep.SchemaInput
        let dynamicParameters: [PluginCommandParameter]
    }

    @State private var completionsByParam: [String: [PluginCommandCompletion]] = [:]
    @State private var isEditingCustomSplitSize: Bool = false
    @State private var customSplitSizeText: String = ""
    @FocusState private var fixedInput: String?

    private var selectedCommand: ExecutableCommandDescriptor? {
        let norm = CommandID.normalize(step.commandID)
        return commands.first { $0.id == norm }
    }

    private var allParameters: [PluginCommandParameter] {
        (selectedCommand?.parameters ?? []) + dynamicParameters
    }

    private var completionTaskKey: CompletionTaskKey {
        CompletionTaskKey(
            schemaInput: step.schemaInput(for: selectedCommand?.parameters ?? []),
            dynamicParameters: dynamicParameters
        )
    }

    var body: some View {
        Group {
            Picker("Command", selection: Binding(
                get: { CommandID.normalize(step.commandID) },
                set: { onSelectCommand($0) }
            )) {
                if selectedCommand == nil {
                    Text(step.commandID.isEmpty ? "Choose Command…" : "Unavailable Command")
                        .tag(CommandID.normalize(step.commandID))
                }
                ForEach(commands) { cmd in
                    Text(cmd.title).tag(cmd.id)
                }
            }
            .pickerStyle(.menu)
            .accessibilityIdentifier("pipeline-step-\(stepIndex)-command-picker")

            if let cmd = selectedCommand, !cmd.outputFields.isEmpty {
                HStack(spacing: 6) {
                    Text("Outputs:")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    ForEach(cmd.outputFields) { field in
                        Text(field.label)
                            .font(.caption.monospaced())
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color(.secondarySystemFill), in: Capsule())
                    }
                }
            }

            if let support = selectedCommand?.dispositionSupport, case .navigable(_, let supported) = support {
                dispositionEditor(support: support, supported: supported)
            }

            ForEach(allParameters) { param in
                parameterRow(param)
            }
        }
        .task(id: completionTaskKey) {
            guard let cmd = selectedCommand else {
                completionsByParam = [:]
                return
            }
            let literal = step.literalArguments
            var next: [String: [PluginCommandCompletion]] = [:]
            for param in allParameters where param.kind == .entity || param.kind == .path {
                let items = await completeArgument(cmd.id, param.id, "", literal)
                guard !Task.isCancelled else { return }
                next[param.id] = items
            }
            completionsByParam = next
        }
        .onAppear {
            syncCustomSplitSizeText()
        }
        .onChange(of: step.disposition) { _, _ in
            syncCustomSplitSizeText()
        }
    }

    private func syncCustomSplitSizeText() {
        guard let size = step.disposition?.splitSize else {
            if !isEditingCustomSplitSize {
                customSplitSizeText = ""
            }
            return
        }
        let isPreset = SplitPaneSize.presets.contains { $0.size == size }
        if !isPreset {
            isEditingCustomSplitSize = true
        }
        if isEditingCustomSplitSize {
            if SplitPaneSize.parse(customSplitSizeText) != size {
                customSplitSizeText = size.shortLabel
            }
        } else {
            customSplitSizeText = ""
        }
    }

    @ViewBuilder
    private func dispositionEditor(support: DispositionSupport, supported: Set<OpenDisposition>) -> some View {
        let baseOptions = OpenDisposition.pickerOrder.filter { supported.contains($0) }
        Picker("Target", selection: Binding<OpenDisposition?>(
            get: { step.disposition?.baseDisposition },
            set: { nextBase in
                guard let nextBase else {
                    isEditingCustomSplitSize = false
                    customSplitSizeText = ""
                    onChangeDisposition(nil)
                    return
                }
                if let existingDir = step.disposition?.splitDirection,
                   let nextDir = nextBase.splitDirection,
                   existingDir.splitAxis == nextDir.splitAxis {
                    onChangeDisposition(nextBase.withSplitSize(step.disposition?.splitSize))
                } else {
                    isEditingCustomSplitSize = false
                    customSplitSizeText = ""
                    onChangeDisposition(nextBase)
                }
            }
        )) {
            Text("Default").tag(Optional<OpenDisposition>.none)
            ForEach(baseOptions, id: \.stableID) { option in
                Text(option.shortLabel(support: support)).tag(Optional(option))
            }
        }
        .pickerStyle(.menu)
        .accessibilityIdentifier("pipeline-step-\(stepIndex)-target-picker")

        if let current = step.disposition, let direction = current.splitDirection {
            let axis = direction.splitAxis
            let currentSize = current.splitSize
            let isPreset = currentSize.map { size in SplitPaneSize.presets.contains { $0.size == size } } ?? true
            let sizeTag = isEditingCustomSplitSize
                ? "__custom__"
                : (currentSize.map { isPreset ? $0.wireValue : "__custom__" } ?? "__default__")

            Picker(axis.splitSizeTitle, selection: Binding<String>(
                get: { sizeTag },
                set: { selected in
                    if selected == "__default__" {
                        isEditingCustomSplitSize = false
                        customSplitSizeText = ""
                        onChangeDisposition(current.withSplitSize(nil))
                    } else if selected == "__custom__" {
                        isEditingCustomSplitSize = true
                        if customSplitSizeText.isEmpty {
                            customSplitSizeText = currentSize?.shortLabel ?? "300px"
                        }
                        if let parsed = SplitPaneSize.parse(customSplitSizeText) {
                            onChangeDisposition(current.withSplitSize(parsed))
                        }
                    } else if let preset = SplitPaneSize.presets.first(where: { $0.size.wireValue == selected }) {
                        isEditingCustomSplitSize = false
                        customSplitSizeText = ""
                        onChangeDisposition(current.withSplitSize(preset.size))
                    }
                }
            )) {
                Text("Default (50%)").tag("__default__")
                ForEach(SplitPaneSize.presets, id: \.size.wireValue) { preset in
                    Text(preset.label).tag(preset.size.wireValue)
                }
                Text("Custom…").tag("__custom__")
            }
            .pickerStyle(.menu)
            .accessibilityIdentifier("pipeline-step-\(stepIndex)-split-size-picker")

            if sizeTag == "__custom__" {
                LabeledContent("Custom \(axis.splitSizeTitle)") {
                    TextField("e.g. 100px or 40%", text: Binding(
                        get: { customSplitSizeText },
                        set: { raw in
                            customSplitSizeText = raw
                            if let parsed = SplitPaneSize.parse(raw) {
                                onChangeDisposition(current.withSplitSize(parsed))
                            }
                        }
                    ))
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 160)
                    .accessibilityIdentifier("pipeline-step-\(stepIndex)-split-size-custom")
                }
            }
        }
    }

    @ViewBuilder
    private func parameterRow(_ param: PluginCommandParameter) -> some View {
        let current = step.arguments[param.id]
        LabeledContent {
            HStack {
                switch current {
                case .literal, nil:
                    let text = switch current {
                    case .literal(let value): value.displayText
                    default: ""
                    }
                    literalEditor(for: param, value: text)
                case .ask, .output:
                    EmptyView()
                }
                sourceMenu(for: param, current: current)
            }
        } label: {
            Text(param.isOptional ? "\(param.placeholder) (optional)" : param.placeholder)
        }
    }

    private func sourceMenu(
        for param: PluginCommandParameter,
        current: CommandStepArgument?
    ) -> some View {
        Menu {
            Button("Fixed value") {
                switch current {
                case .ask, .output:
                    onChangeArgument(param.id, .literal(.string("")))
                case .literal, nil:
                    break
                }
                if param.kind != .entity || (completionsByParam[param.id] ?? []).isEmpty {
                    fixedInput = param.id
                }
            }
            Button("Ask when run") {
                onChangeArgument(param.id, .ask)
            }
            if !upstreamFields.isEmpty {
                Divider()
                PipelineOutputBindingActions(fields: upstreamFields) { binding in
                    onChangeArgument(param.id, binding)
                }
            }
            if param.isOptional {
                Divider()
                Button("Unset", role: .destructive) {
                    onChangeArgument(param.id, nil)
                }
            }
        } label: {
            Text(sourceLabel(current))
                .font(.caption.weight(.medium))
        }
        .accessibilityIdentifier("pipeline-step-\(stepIndex)-source-\(param.id)")
    }

    private func sourceLabel(_ arg: CommandStepArgument?) -> String {
        switch arg {
        case .ask: return "Ask"
        case .output(let index, let field):
            return PipelineUpstreamField.bindingLabel(stepIndex: index, fieldID: field, in: upstreamFields)
        case .literal(let v) where v.isBoundValue: return "Fixed"
        default: return "Unset"
        }
    }

    @ViewBuilder
    private func literalEditor(for param: PluginCommandParameter, value: String) -> some View {
        let completions = completionsByParam[param.id] ?? []
        if param.kind == .entity || (param.kind == .path && !param.allowsFreeformPath), !completions.isEmpty {
            Picker(param.placeholder, selection: Binding(
                get: { value },
                set: { newVal in
                    onChangeArgument(param.id, newVal.isEmpty ? nil : .literal(.string(newVal)))
                }
            )) {
                Text("None").tag("")
                ForEach(completions) { option in
                    Text(option.title).tag(option.id)
                }
            }
            .pickerStyle(.menu)
            .labelsHidden()
            .accessibilityIdentifier("pipeline-step-\(stepIndex)-value-\(param.id)")
        } else if param.kind == .path {
            HStack(spacing: 6) {
                TextField(param.placeholder, text: Binding(
                    get: { value },
                    set: { newVal in
                        onChangeArgument(param.id, newVal.isEmpty ? nil : .literal(.string(newVal)))
                    }
                ))
                .textFieldStyle(.roundedBorder)
                .focused($fixedInput, equals: param.id)
                .accessibilityIdentifier("pipeline-step-\(stepIndex)-value-\(param.id)")

                if !completions.isEmpty {
                    Menu {
                        ForEach(completions) { option in
                            Button(option.title) {
                                onChangeArgument(param.id, .literal(.string(option.id)))
                            }
                        }
                    } label: {
                        Image(systemName: "folder")
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                }
            }
        } else {
            TextField(param.placeholder, text: Binding(
                get: { value },
                set: { newVal in
                    onChangeArgument(param.id, newVal.isEmpty ? nil : .literal(.string(newVal)))
                }
            ))
            .textFieldStyle(.roundedBorder)
            .focused($fixedInput, equals: param.id)
            .accessibilityIdentifier("pipeline-step-\(stepIndex)-value-\(param.id)")
        }
    }
}

struct PipelineOutputBindingActions: View {
    let fields: [PipelineUpstreamField]
    let onSelect: (CommandStepArgument) -> Void

    var body: some View {
        ForEach(fields) { field in
            Button(field.displayLabel) {
                onSelect(.output(stepIndex: field.stepIndex, field: field.field.id))
            }
        }
    }
}
