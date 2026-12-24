import SpitiPluginKit
import SwiftUI

struct CommandStepEditorView: View {
    let commands: [ExecutableCommandDescriptor]
    let selectedCommandID: String
    let upstreamFields: [PipelineUpstreamField]
    let onSelectCommand: (String) -> Void
    let argumentBinding: (String) -> CommandStepArgument?
    let onChangeArgument: (String, CommandStepArgument?) -> Void
    let completeArgument: (String, String, String, [String: CommandValue]) async -> [PluginCommandCompletion]
    let dynamicParameters: (String, [String: CommandValue]) async -> [PluginCommandParameter]

    private struct StepInputs: Equatable {
        let commandID: String
        let arguments: [String: CommandValue]
    }

    @State private var dynamicParams: [PluginCommandParameter] = []
    @State private var completionsByParam: [String: [PluginCommandCompletion]] = [:]

    private var selectedCommand: ExecutableCommandDescriptor? {
        let norm = CommandID.normalize(selectedCommandID)
        return commands.first { $0.id == norm }
    }

    private var allParameters: [PluginCommandParameter] {
        (selectedCommand?.parameters ?? []) + dynamicParams
    }

    private var literalArguments: [String: CommandValue] {
        var result: [String: CommandValue] = [:]
        for param in selectedCommand?.parameters ?? [] {
            if case .literal(let value) = argumentBinding(param.id), value.isBoundValue {
                result[param.id] = value
            }
        }
        return result
    }

    var body: some View {
        Group {
            Picker("Command", selection: Binding(
                get: { CommandID.normalize(selectedCommandID) },
                set: { onSelectCommand($0) }
            )) {
                if selectedCommand == nil {
                    Text(selectedCommandID.isEmpty ? "Choose Command…" : selectedCommandID)
                        .tag(CommandID.normalize(selectedCommandID))
                }
                ForEach(commands) { cmd in
                    Text(cmd.title).tag(cmd.id)
                }
            }
            .pickerStyle(.menu)
            .accessibilityIdentifier("pipeline-command-picker")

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

            ForEach(allParameters) { param in
                parameterRow(param)
            }
        }
        .task(id: StepInputs(commandID: selectedCommandID, arguments: literalArguments)) {
            dynamicParams = []
            completionsByParam = [:]
            guard let cmd = selectedCommand else { return }
            let literal = literalArguments
            let dynamic = await dynamicParameters(cmd.id, literal)
            guard !Task.isCancelled else { return }
            dynamicParams = dynamic
            for param in (cmd.parameters + dynamic) where param.kind == .entity {
                let items = await completeArgument(cmd.id, param.id, "", literal)
                guard !Task.isCancelled else { return }
                completionsByParam[param.id] = items
            }
        }
    }

    @ViewBuilder
    private func parameterRow(_ param: PluginCommandParameter) -> some View {
        let current = argumentBinding(param.id)
        LabeledContent {
            HStack {
                switch current {
                case .literal(let value):
                    literalEditor(for: param, value: value.displayText)
                case nil:
                    literalEditor(for: param, value: "")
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
                if case .literal = current { return }
                onChangeArgument(param.id, .literal(.string("")))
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
        .accessibilityIdentifier("pipeline-source-\(param.id)")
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
        if param.kind == .entity, !completions.isEmpty {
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
            .accessibilityIdentifier("pipeline-value-\(param.id)")
        } else {
            TextField(param.placeholder, text: Binding(
                get: { value },
                set: { newVal in
                    onChangeArgument(param.id, newVal.isEmpty ? nil : .literal(.string(newVal)))
                }
            ))
            .textFieldStyle(.roundedBorder)
            .accessibilityIdentifier("pipeline-value-\(param.id)")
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
