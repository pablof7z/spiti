import SpitiPluginKit
import SwiftUI

/// Binding mode for `CommandStepEditorView` so Pipelines and Hooks share one native
/// command picker and parameter editor without duplicating UI.
enum CommandStepBindingMode: Equatable {
    case pipelineUpstream([PipelineUpstreamField])
    case hookEventTemplates
}

/// Shared native SwiftUI command picker + parameter editor for composite pipelines and hooks.
struct CommandStepEditorView: View {
    let commands: [ExecutableCommandDescriptor]
    let selectedCommandID: String
    let bindingMode: CommandStepBindingMode
    let onSelectCommand: (String) -> Void
    let argumentBinding: (String) -> CommandStepArgument?
    let onChangeArgument: (String, CommandStepArgument?) -> Void
    let completeArgument: (String, String, String, [String: CommandValue]) async -> [PluginCommandCompletion]
    let dynamicParameters: (String, [String: CommandValue]) async -> [PluginCommandParameter]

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
        VStack(alignment: .leading, spacing: 10) {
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

            if let cmd = selectedCommand, !cmd.outputFields.isEmpty {
                HStack(spacing: 6) {
                    Text("Outputs:")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    ForEach(cmd.outputFields) { field in
                        Text(field.id)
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
        .task(id: "\(selectedCommandID)|\(literalArguments.count)") {
            guard let cmd = selectedCommand else {
                dynamicParams = []
                completionsByParam = [:]
                return
            }
            let literal = literalArguments
            dynamicParams = await dynamicParameters(cmd.id, literal)
            for param in cmd.parameters where param.kind == .entity {
                let items = await completeArgument(cmd.id, param.id, "", literal)
                completionsByParam[param.id] = items
            }
        }
    }

    @ViewBuilder
    private func parameterRow(_ param: PluginCommandParameter) -> some View {
        let current = argumentBinding(param.id)
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(param.id)
                    .font(.subheadline.weight(.medium))
                if param.isOptional {
                    Text("Optional")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                sourceMenu(for: param, current: current)
            }

            switch current {
            case .ask:
                Text("Prompts in Omnibar when run")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            case .output(let stepIndex, let field):
                Text("Bound to Step \(stepIndex + 1) → \(field)")
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
            case .literal(let value):
                literalEditor(for: param, value: value.displayText)
            case nil:
                literalEditor(for: param, value: "")
            }
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private func sourceMenu(
        for param: PluginCommandParameter,
        current: CommandStepArgument?
    ) -> some View {
        switch bindingMode {
        case .pipelineUpstream(let upstream):
            Menu {
                Button("Fixed value") {
                    if case .literal = current { return }
                    onChangeArgument(param.id, .literal(.string("")))
                }
                Button("Ask when run") {
                    onChangeArgument(param.id, .ask)
                }
                if !upstream.isEmpty {
                    Divider()
                    ForEach(upstream) { up in
                        Button(up.displayLabel) {
                            onChangeArgument(param.id, .output(stepIndex: up.stepIndex, field: up.field.id))
                        }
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
        case .hookEventTemplates:
            EmptyView()
        }
    }

    private func sourceLabel(_ arg: CommandStepArgument?) -> String {
        switch arg {
        case .ask: return "Ask"
        case .output(let idx, let field): return "Step \(idx + 1) → \(field)"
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
        } else {
            TextField(param.placeholder, text: Binding(
                get: { value },
                set: { newVal in
                    onChangeArgument(param.id, newVal.isEmpty ? nil : .literal(.string(newVal)))
                }
            ))
            .textFieldStyle(.roundedBorder)
        }
    }
}
