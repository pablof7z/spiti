import SpitiPluginKit
import SwiftUI

struct CommandStepEditorView: View {
    let commands: [ExecutableCommandDescriptor]
    let step: CommandPipelineStep
    let stepIndex: Int
    let upstreamFields: [PipelineUpstreamField]
    let onSelectCommand: (String) -> Void
    let onChangeArgument: (String, CommandStepArgument?) -> Void
    let completeArgument: (String, String, String, [String: CommandValue]) async -> [PluginCommandCompletion]
    let dynamicParameters: [PluginCommandParameter]

    private struct StepInputs: Equatable {
        let commandID: String
        let arguments: [String: CommandValue]
        let parameters: [PluginCommandParameter]
    }

    @State private var completionsByParam: [String: [PluginCommandCompletion]] = [:]
    @FocusState private var fixedInput: String?

    private var selectedCommand: ExecutableCommandDescriptor? {
        let norm = CommandID.normalize(step.commandID)
        return commands.first { $0.id == norm }
    }

    private var allParameters: [PluginCommandParameter] {
        (selectedCommand?.parameters ?? []) + dynamicParameters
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

            ForEach(allParameters) { param in
                parameterRow(param)
            }
        }
        .task(id: StepInputs(commandID: step.commandID, arguments: step.literalArguments, parameters: dynamicParameters)) {
            completionsByParam = [:]
            guard let cmd = selectedCommand else { return }
            let literal = step.literalArguments
            for param in allParameters where param.kind == .entity {
                let items = await completeArgument(cmd.id, param.id, "", literal)
                guard !Task.isCancelled else { return }
                completionsByParam[param.id] = items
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
            .accessibilityIdentifier("pipeline-step-\(stepIndex)-value-\(param.id)")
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
