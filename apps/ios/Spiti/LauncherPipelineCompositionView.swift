import SpitiPluginKit
import SwiftUI

/// Extracted Omnibar pipeline composition header, `|` pipe picker, and ready-state actions.
/// Keeps `LauncherView.swift` under its line ceiling while unifying single-command and multi-step piping.
struct LauncherPipelineHeaderView: View {
    let composition: LauncherPipelineComposition
    let pluginHost: SpitiPluginHost
    let onFocusSlot: (_ stepIndex: Int, _ parameterIndex: Int) -> Void
    let onTapPipe: () -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                if let logicalPath = composition.contextLogicalPath, !logicalPath.isEmpty {
                    let displayName = URL(fileURLWithPath: logicalPath).lastPathComponent
                    HStack(spacing: 4) {
                        Image(systemName: "doc.text")
                            .font(.system(size: 11, weight: .medium))
                        Text(displayName.isEmpty ? logicalPath : displayName)
                            .font(.system(size: 12.5, weight: .medium))
                            .lineLimit(1)
                    }
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(Color(uiColor: .secondarySystemFill))
                    )
                    .accessibilityIdentifier("launcher-composition-context-badge")
                }

                ForEach(Array(composition.steps.enumerated()), id: \.element.id) { stepIndex, step in
                    if stepIndex > 0 {
                        Text("|")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 3)
                            .background(Color.spitiAccent, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                    }

                    stepPills(stepIndex: stepIndex, step: step)
                }

                if composition.isPickingNextPipeCommand {
                    Text("|")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(Color.spitiAccent, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                } else if composition.canPipeNextStep {
                    Button("+ |", action: onTapPipe)
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .accessibilityLabel("Add Pipeline Step")
                    .accessibilityIdentifier("launcher-composition-pipe-button")
                }
            }
        }
        .frame(maxWidth: 460)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("launcher-composition-header")
    }

    @ViewBuilder
    private func stepPills(stepIndex: Int, step: LauncherCompositionStep) -> some View {
        let isActiveStep = (stepIndex == composition.activeStepIndex) && !composition.isPickingNextPipeCommand
        Text(step.title)
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(isActiveStep ? .primary : .secondary)

        ForEach(Array(step.allParameters.enumerated()), id: \.element.id) { idx, param in
            let isActive = isActiveStep && (idx == step.activeParameterIndex)
            if param.kind == .text && isActive {
                EmptyView()
            } else if let binding = step.boundArguments[param.id] {
                let label: String = {
                    switch binding {
                    case .literal(let v):
                        return WorkspaceCommandRouter.shared.displayArgument(
                            pluginHost: pluginHost,
                            for: step.canonicalCommandID,
                            parameterID: param.id,
                            value: v
                        )
                    case .output(let srcIdx, let field):
                        return PipelineUpstreamField.bindingLabel(
                            stepIndex: srcIdx, fieldID: field, in: composition.upstreamFields(before: stepIndex)
                        )
                    case .ask:
                        return "Ask"
                    }
                }()
                Button {
                    onFocusSlot(stepIndex, idx)
                } label: {
                    Text(label)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.primary)
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.roundedRectangle)
                .controlSize(.small)
                .accessibilityIdentifier("launcher-composition-pill-\(param.id)")
            } else if isActive {
                Text(param.placeholder)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(Color.spitiAccent.opacity(0.10))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .stroke(Color.spitiAccent.opacity(0.65), lineWidth: 1.25)
                    )
                    .accessibilityIdentifier("launcher-composition-pill-active-\(param.id)")
            } else if !param.isOptional {
                Text(param.placeholder)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.tertiary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .overlay(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [3, 2]))
                            .foregroundStyle(Color(uiColor: .separator))
                    )
            }
        }
        let optionalSlots = Array(step.allParameters.enumerated()).filter { index, parameter in
            parameter.isOptional && step.boundArguments[parameter.id] == nil
                && !(isActiveStep && index == step.activeParameterIndex)
        }
        if !optionalSlots.isEmpty {
            Menu {
                ForEach(optionalSlots, id: \.element.id) { index, parameter in
                    Button(parameter.placeholder) { onFocusSlot(stepIndex, index) }
                }
            } label: {
                Label("Arguments", systemImage: "slider.horizontal.3")
                    .labelStyle(.iconOnly)
            }
            .accessibilityIdentifier("launcher-composition-options-\(stepIndex)")
        }
    }
}

/// Ranked downstream command picker shown after pressing `|` in Omnibar composition.
struct LauncherPipePickerListView: View {
    let composition: LauncherPipelineComposition
    let candidates: [ExecutableCommandDescriptor]
    let query: String
    let onSelectCommand: (ExecutableCommandDescriptor) -> Void

    var body: some View {
        let upstream = composition.upstreamFields(before: composition.steps.count)
        let ranked = LauncherPipelineComposition.rankPipeCandidates(
            candidates,
            upstreamFields: upstream,
            query: query
        )
        List {
            ForEach(ranked, id: \.descriptor.id) { entry in
                Button {
                    onSelectCommand(entry.descriptor)
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: entry.descriptor.systemImage)
                            .font(.system(size: 14, weight: .medium))
                            .frame(width: 22)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(entry.descriptor.title)
                                .font(.system(size: 13.5, weight: .semibold))
                                .foregroundStyle(.primary)
                            if let subtitle = entry.descriptor.subtitle {
                                Text(subtitle)
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        if entry.autoMatchCount > 0 {
                            Text("Auto-binds")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(Color.spitiAccent)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.spitiAccent.opacity(0.12), in: Capsule())
                        }
                    }
                    .padding(.vertical, 4)
                }
                .buttonStyle(.plain)
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
                .accessibilityIdentifier("launcher-pipe-candidate-\(entry.descriptor.id)")
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .accessibilityIdentifier("launcher-pipe-picker-list")
    }
}
