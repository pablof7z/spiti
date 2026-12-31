import SpitiExtensionPoints
import SpitiMarkdown
import SpitiDesignSystem
import SwiftUI
import SpitiCore

/// Unified live spec-driven command preview bar with clickable primary Run/Open affordance.
/// Replaces the folder breadcrumb bar for both single-step options and multi-step `|` pipelines.
struct LauncherCommandPreviewBar: View {
    let session: LauncherCommandSession
    let commandCatalog: ParameterizedCommandCatalog
    let liveTargets: LauncherLiveTargetsSnapshot
    let scrollAnchorTrigger: Int
    let canPipe: Bool
    let showsKeyboardHints: Bool
    let isCompact: Bool
    let isRefreshing: Bool
    let resolvePathIcon: ((CanonicalLogicalPath) -> LauncherResolvedIcon?)?
    let onTapBack: () -> Void
    let onFocusSlot: (_ stepIndex: Int, _ parameterID: String) -> Void
    let onBindOutput: (_ stepIndex: Int, _ parameterID: String, _ binding: CommandStepArgument) -> Void
    let onBeginPipe: () -> Void
    let onRun: () -> Void
    let onCancel: () -> Void

    private let tailAnchorID = "launcher-command-preview-tail"
    private static let boundPillMaxWidth: CGFloat = 200

    init(
        session: LauncherCommandSession,
        commandCatalog: ParameterizedCommandCatalog,
        liveTargets: LauncherLiveTargetsSnapshot = .empty,
        scrollAnchorTrigger: Int = 0,
        canPipe: Bool = false,
        showsKeyboardHints: Bool = DevicePlatform.supportsHotkeysUI,
        isCompact: Bool = false,
        isRefreshing: Bool = false,
        resolvePathIcon: ((CanonicalLogicalPath) -> LauncherResolvedIcon?)? = nil,
        onTapBack: @escaping () -> Void,
        onFocusSlot: @escaping (_ stepIndex: Int, _ parameterID: String) -> Void = { _, _ in },
        onBindOutput: @escaping (_ stepIndex: Int, _ parameterID: String, _ binding: CommandStepArgument) -> Void = { _, _, _ in },
        onBeginPipe: @escaping () -> Void = {},
        onRun: @escaping () -> Void = {},
        onCancel: @escaping () -> Void = {}
    ) {
        self.session = session
        self.commandCatalog = commandCatalog
        self.liveTargets = liveTargets
        self.scrollAnchorTrigger = scrollAnchorTrigger
        self.canPipe = canPipe
        self.showsKeyboardHints = showsKeyboardHints
        self.isCompact = isCompact
        self.isRefreshing = isRefreshing
        self.resolvePathIcon = resolvePathIcon
        self.onTapBack = onTapBack
        self.onFocusSlot = onFocusSlot
        self.onBindOutput = onBindOutput
        self.onBeginPipe = onBeginPipe
        self.onRun = onRun
        self.onCancel = onCancel
    }

    var body: some View {
        HStack(spacing: 8) {
            Button(action: onTapBack) {
                Image(systemName: "chevron.backward")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Go back (← or Esc)")
            .accessibilityLabel("Go back")
            .accessibilityIdentifier("launcher-context-back")

            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 5) {
                        if session.steps.count == 1 {
                            Image(systemName: session.systemImage)
                                .font(.system(size: 13.5, weight: .medium))
                                .foregroundStyle(.secondary)
                                .accessibilityHidden(true)
                        } else if let logicalPath = session.contextLogicalPath, !logicalPath.isEmpty {
                            let displayName = CanonicalLogicalPath(logicalPath).leaf ?? logicalPath
                            Label(displayName.isEmpty ? logicalPath : displayName, systemImage: "doc.text")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                                .accessibilityIdentifier("launcher-composition-context-badge")
                        }

                        ForEach(Array(session.steps.enumerated()), id: \.element.id) { stepIndex, step in
                            if stepIndex > 0 {
                                Text("|")
                                    .font(.system(size: 13, weight: .bold, design: .monospaced))
                                    .foregroundStyle(.tertiary)
                                    .padding(.horizontal, 2)
                                    .accessibilityHidden(true)
                            }
                            stepPreviewView(stepIndex: stepIndex, step: step)
                        }

                        if session.isPickingNextPipeCommand {
                            Text("|")
                                .font(.system(size: 13, weight: .bold, design: .monospaced))
                                .foregroundStyle(Color.spitiAccent)
                                .accessibilityLabel("Piping to next command")
                                .accessibilityIdentifier("launcher-composition-pipe-active")
                        } else if canPipe {
                            Button(action: onBeginPipe) {
                                Text("+ |")
                                    .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(
                                        Capsule(style: .continuous)
                                            .fill(Color(uiColor: .secondarySystemFill))
                                    )
                            }
                            .buttonStyle(.plain)
                            .help("Pipe output to next command (|)")
                            .accessibilityLabel("Pipe to next command")
                            .accessibilityIdentifier("launcher-composition-pipe-button")
                        }

                        Color.clear
                            .frame(width: 1, height: 1)
                            .id(tailAnchorID)
                    }
                    .padding(.vertical, 2)
                }
                .onAppear {
                    if session.steps.count > 1 || session.isPickingNextPipeCommand {
                        proxy.scrollTo(tailAnchorID, anchor: .trailing)
                    }
                }
                .onChange(of: scrollAnchorTrigger) { _, _ in
                    if session.steps.count > 1 || session.isPickingNextPipeCommand {
                        proxy.scrollTo(tailAnchorID, anchor: .trailing)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityIdentifier("launcher-command-preview")

            if !session.isPickingNextPipeCommand && !session.isEditingSaveTitle {
                runButton
            }

            if isCompact && session.mode == .parameterList {
                Button("Cancel", action: onCancel)
                    .font(.subheadline)
                    .fixedSize()
                    .accessibilityIdentifier("launcher-compact-cancel")
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("launcher-command-preview-bar")
    }

    private var runButton: some View {
        let isReady = session.isFullyBound && !isRefreshing
        return Button(action: onRun) {
            Image(systemName: "return")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(isReady ? Color.primary : Color.secondary.opacity(0.4))
                .frame(width: 28, height: 26)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(
                            isReady
                                ? Color(uiColor: .secondarySystemFill)
                                : Color(uiColor: .tertiarySystemFill).opacity(0.45)
                        )
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isRefreshing)
        .fixedSize()
        .help(
            session.isFullyBound
                ? "\(session.primaryActionTitle) (⌘↩)"
                : "Fill required options to \(session.footerVerb) (⌘↩)"
        )
        .accessibilityLabel(session.primaryActionTitle)
        .accessibilityIdentifier("launcher-command-run-button")
    }

    private func boundValueIcon(
        for parameterID: String,
        in step: CommandBindingStep,
        isOutput: Bool
    ) -> LauncherResolvedIcon? {
        guard !isOutput,
              let param = step.resolvedSchema.parameter(id: parameterID),
              case .literal(let value) = step.arguments[parameterID],
              let raw = value.nonEmptyTrimmedString else {
            return nil
        }
        if param.kind == .path || param.semanticType == .path {
            let canonical = CanonicalLogicalPath(raw)
            return resolvePathIcon?(canonical) ?? .system(canonical.isRoot ? "house" : "doc.text")
        }
        if param.semanticType == .uri {
            if let canonical = CanonicalLogicalPath(absoluteReference: raw) {
                return resolvePathIcon?(canonical) ?? .system(canonical.isRoot ? "house" : "doc.text")
            }
            if WorkspacePath.webURL(from: raw) != nil {
                return .system("globe")
            }
        }
        return nil
    }

    @ViewBuilder
    private func stepPreviewView(stepIndex: Int, step: CommandBindingStep) -> some View {
        let isActiveStep = (stepIndex == session.activeStepIndex) && !session.isPickingNextPipeCommand
        let activeParamID = isActiveStep ? session.mode.activeParameterID : nil
        let preview = session.stepPreview(
            at: stepIndex,
            catalog: commandCatalog,
            liveTargets: liveTargets,
            includeUnboundRequiredPlaceholders: true
        )

        HStack(spacing: 4) {
            ForEach(Array(preview.segments.enumerated()), id: \.offset) { _, segment in
                switch segment {
                case .literal(let text):
                    Text(text)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(isActiveStep ? .primary : .secondary)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .layoutPriority(1)

                case .unboundRequired(let parameterID, let placeholder):
                    let isActive = activeParamID == parameterID
                    Button {
                        onFocusSlot(stepIndex, parameterID)
                    } label: {
                        Text(placeholder)
                            .font(.system(size: 13.5, weight: isActive ? .semibold : .medium))
                            .foregroundStyle(isActive ? Color.spitiAccent : Color.secondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(
                                RoundedRectangle(cornerRadius: 5, style: .continuous)
                                    .fill(isActive ? Color.spitiAccent.opacity(0.12) : Color.clear)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 5, style: .continuous)
                                    .strokeBorder(
                                        isActive ? Color.spitiAccent : Color(uiColor: .separator),
                                        style: StrokeStyle(lineWidth: 1, dash: isActive ? [] : [3, 2])
                                    )
                            )
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("launcher-preview-placeholder-\(parameterID)")

                case .boundValue(let parameterID, let text, let isOutput):
                    let isActive = activeParamID == parameterID
                    let pillIcon = boundValueIcon(for: parameterID, in: step, isOutput: isOutput)
                    Button {
                        onFocusSlot(stepIndex, parameterID)
                    } label: {
                        HStack(spacing: 4) {
                            if let pillIcon {
                                LauncherIconView(icon: pillIcon, size: 13)
                            }
                            Text(text)
                                .font(.system(size: 13.5, weight: .semibold))
                                .foregroundStyle(isActive ? Color.spitiAccent : .primary)
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .frame(maxWidth: Self.boundPillMaxWidth)
                        .background(
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .fill(
                                    isActive
                                        ? Color.spitiAccent.opacity(0.14)
                                        : (isOutput ? Color.spitiAccent.opacity(0.08) : Color(uiColor: .secondarySystemFill))
                                )
                        )
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("launcher-preview-value-\(parameterID)")
                }
            }

            ForEach(preview.chips) { chip in
                let isActive = activeParamID == chip.parameterID
                Button {
                    onFocusSlot(stepIndex, chip.parameterID)
                } label: {
                    HStack(spacing: 3) {
                        if let icon = chip.systemImage {
                            Image(systemName: icon)
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(isActive ? Color.spitiAccent : .secondary)
                        }
                        Text(chip.text)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(isActive ? Color.spitiAccent : .secondary)
                    }
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(
                        Capsule(style: .continuous)
                            .fill(isActive ? Color.spitiAccent.opacity(0.14) : Color(uiColor: .secondarySystemFill))
                    )
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("launcher-preview-chip-\(chip.id)")
            }

            if isActiveStep, case .dispositionSplitSize(let paramID, let direction, _) = session.mode {
                let boundDisp = Disposition(wireValue: step.literalArguments[paramID]?.stringValue)
                if boundDisp?.splitDirection != direction {
                    HStack(spacing: 3) {
                        Image(systemName: direction.dispositionKind.defaultSystemImage)
                            .font(.system(size: 10.5, weight: .medium))
                        Text(direction.dispositionKind.shortLabel())
                            .font(.system(size: 12, weight: .semibold))
                        Text("› \(direction.splitAxis == .vertical ? "Width" : "Height")")
                            .font(.system(size: 11.5, weight: .medium))
                            .opacity(0.8)
                    }
                    .foregroundStyle(Color.spitiAccent)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(
                        Capsule(style: .continuous)
                            .fill(Color.spitiAccent.opacity(0.14))
                    )
                    .fixedSize(horizontal: true, vertical: false)
                    .accessibilityIdentifier("launcher-preview-split-size-chip")
                }
            }

            if session.steps.count > 1 {
                let upstream = session.upstreamFields(before: stepIndex)
                let outputs = { (parameter: CommandParameter) in
                    upstream.filter { $0.field.semanticType == parameter.semanticType }
                }
                let menuSlots = step.parameters.filter { parameter in
                    !outputs(parameter).isEmpty || (parameter.isOptional && step.arguments[parameter.id] == nil
                        && activeParamID != parameter.id)
                }
                if !menuSlots.isEmpty {
                    Menu {
                        ForEach(menuSlots) { parameter in
                            let fields = outputs(parameter)
                            if fields.isEmpty {
                                Button(parameter.placeholder) { onFocusSlot(stepIndex, parameter.id) }
                            } else {
                                Menu(parameter.placeholder) {
                                    Button("Enter Value") { onFocusSlot(stepIndex, parameter.id) }
                                    PipelineOutputBindingActions(fields: fields) { binding in
                                        onBindOutput(stepIndex, parameter.id, binding)
                                    }
                                }
                            }
                        }
                    } label: {
                        Label("Arguments", systemImage: "slider.horizontal.3")
                            .labelStyle(.iconOnly)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                    .accessibilityIdentifier("launcher-composition-options-\(stepIndex)")
                }
            }
        }
    }
}

/// Native `SwiftUI.List(selection:)`-backed command options and flat option-picker view rendered inside the Omnibar.
struct LauncherCommandOptionsListView: View {
    let session: LauncherCommandSession
    let rows: [LauncherOptionRow]
    let selectedRowID: String?
    let isLoadingCompletions: Bool
    var resolvePathIcon: ((LauncherItem) -> LauncherResolvedIcon?)? = nil
    var resolveBreadcrumbs: (([QuickOpenBreadcrumb]) -> [LauncherResolvedBreadcrumb])? = nil
    let onSelectRow: (LauncherOptionRow) -> Void
    var onToggleRow: ((LauncherOptionRow) -> Void)? = nil
    var onDrillInRow: ((LauncherOptionRow) -> Void)? = nil

    private var effectiveSelectedID: String? {
        if let selectedRowID, rows.contains(where: { $0.id == selectedRowID }) {
            return selectedRowID
        }
        return rows.first?.id
    }

    var body: some View {
        if session.isEditingSaveTitle {
            VStack(alignment: .leading, spacing: 6) {
                Label("Name this saved command and press ↩ to save, or Esc to go back.", systemImage: "star.circle")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 14)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .accessibilityIdentifier("launcher-options-save-title-prompt")
        } else if session.isEditingTextParameter, let param = session.activeParameter {
            VStack(alignment: .leading, spacing: 6) {
                Label("Type \(param.placeholder) and press ↩ to apply, or Esc to go back.", systemImage: "text.cursor")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 14)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .accessibilityIdentifier("launcher-options-text-prompt")
        } else if isLoadingCompletions && rows.isEmpty {
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text("Loading options…")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 18)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        } else if rows.isEmpty {
            ContentUnavailableView(
                "No Matching Options",
                systemImage: "magnifyingglass",
                description: Text("Try a different filter term.")
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            let activeSelectedID = effectiveSelectedID
            ScrollViewReader { proxy in
                List(selection: Binding(
                    get: { activeSelectedID },
                    set: { nextID in
                        guard let nextID, let row = rows.first(where: { $0.id == nextID }) else { return }
                        if row.isMultiSelectChecked != nil, let onToggleRow {
                            onToggleRow(row)
                        } else {
                            onSelectRow(row)
                        }
                    }
                )) {
                    ForEach(rows) { row in
                        HStack(spacing: 8) {
                            Button {
                                if row.isMultiSelectChecked != nil, let onToggleRow {
                                    onToggleRow(row)
                                } else {
                                    onSelectRow(row)
                                }
                            } label: {
                                HStack(spacing: 10) {
                                    if let isChecked = row.isMultiSelectChecked {
                                        Image(systemName: isChecked ? "checkmark.circle.fill" : "circle")
                                            .font(.system(size: 15, weight: .medium))
                                            .foregroundStyle(isChecked ? Color.spitiAccent : Color.secondary.opacity(0.6))
                                            .frame(width: 20)
                                    }
                                    if let pathItem = row.pathItem {
                                        let resolvedIcon = resolvePathIcon?(pathItem) ?? .system("doc.text")
                                        let resolvedCrumbs = resolveBreadcrumbs?(pathItem.breadcrumbs)
                                            ?? pathItem.breadcrumbs.map { LauncherResolvedBreadcrumb(title: $0.title, icon: nil) }
                                        PathRowView(
                                            title: pathItem.displayTitle,
                                            icon: resolvedIcon,
                                            breadcrumbs: resolvedCrumbs,
                                            matchedTitleIndices: pathItem.matchedTitleIndices,
                                            isHidden: pathItem.isHidden
                                        )
                                    } else {
                                        LauncherIconView(
                                            icon: .commandIcon(emojiIcon: nil, systemImage: row.systemImage),
                                            size: 18
                                        )
                                        .frame(width: 22)

                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(row.title)
                                                .font(.system(size: 14, weight: .medium))
                                                .foregroundStyle(.primary)
                                                .lineLimit(1)
                                            if let subtitle = row.subtitle, !subtitle.isEmpty {
                                                Text(subtitle)
                                                    .font(.system(size: 11.5))
                                                    .foregroundStyle(.secondary)
                                                    .lineLimit(1)
                                            }
                                        }

                                        Spacer(minLength: 8)
                                    }

                                    if let badge = row.valueBadge, !badge.isEmpty {
                                        Text(badge)
                                            .font(.system(size: 12, weight: .medium))
                                            .foregroundStyle(.secondary)
                                            .padding(.horizontal, 7)
                                            .padding(.vertical, 2)
                                            .background(
                                                RoundedRectangle(cornerRadius: 5, style: .continuous)
                                                    .fill(Color(uiColor: .secondarySystemFill))
                                            )
                                    }
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)

                            if row.hasChildren {
                                if case .parameterCompletion = row.kind, let onDrillInRow {
                                    Button {
                                        onDrillInRow(row)
                                    } label: {
                                        Image(systemName: "chevron.forward")
                                            .font(.system(size: 11, weight: .semibold))
                                            .foregroundStyle(.tertiary)
                                            .frame(width: 24, height: 24)
                                            .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                    .help("Choose split size (→)")
                                    .accessibilityLabel("Choose split size")
                                    .accessibilityIdentifier("launcher-option-drill-\(row.id)")
                                } else {
                                    Image(systemName: "chevron.forward")
                                        .font(.system(size: 11, weight: .semibold))
                                        .foregroundStyle(.tertiary)
                                        .accessibilityHidden(true)
                                }
                            }
                        }
                        .tag(row.id)
                        .accessibilityElement(children: .contain)
                        .accessibilityAddTraits(row.id == activeSelectedID ? [.isSelected] : [])
                        .accessibilityValue(
                            row.isMultiSelectChecked.map { $0 ? "checked" : "unchecked" } ?? ""
                        )
                        .accessibilityIdentifier("launcher-option-row-\(row.id)")
                        .id(row.id)
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .onChange(of: activeSelectedID) { _, next in
                    guard let next else { return }
                    proxy.scrollTo(next)
                }
            }
            .accessibilityIdentifier("launcher-options-list")
        }
    }
}
