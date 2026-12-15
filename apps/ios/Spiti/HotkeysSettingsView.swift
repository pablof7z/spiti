import SwiftUI
import UIKit

struct HotkeysSettingsView: View {
    @ObservedObject var hotkeys: HotkeysStore

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var searchText = ""
    @State private var recordingAction: HotkeyAction? = nil
    @State private var recordingHint: String? = nil
    @State private var numberedTabsExpanded = false
    @State private var pendingConflict: PendingHotkeyConflict? = nil
    @State private var confirmingResetAll = false

    private struct PendingHotkeyConflict: Identifiable {
        let id = UUID()
        let action: HotkeyAction
        let binding: HotkeyBinding
        let conflictingAction: HotkeyAction
    }

    private var trimmedQuery: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var isSearching: Bool {
        !trimmedQuery.isEmpty
    }

    private var visibleCategories: [HotkeyCategory] {
        hotkeys.availableCategories.filter { category in
            !filteredPrimaryActions(in: category).isEmpty ||
            (category == .tabs && !filteredNumberedTabActions().isEmpty)
        }
    }

    private func matchesSearch(_ action: HotkeyAction) -> Bool {
        guard isSearching else { return true }
        let query = trimmedQuery
        if action.title.localizedCaseInsensitiveContains(query) { return true }
        if let subtitle = action.subtitle, subtitle.localizedCaseInsensitiveContains(query) { return true }
        if action.category.title.localizedCaseInsensitiveContains(query) { return true }
        if let binding = hotkeys.binding(for: action) {
            if binding.displayString.localizedCaseInsensitiveContains(query) { return true }
            if binding.accessibilityLabel.localizedCaseInsensitiveContains(query) { return true }
        }
        return false
    }

    private func filteredPrimaryActions(in category: HotkeyCategory) -> [HotkeyAction] {
        hotkeys.primaryActions(in: category).filter(matchesSearch)
    }

    private func filteredNumberedTabActions() -> [HotkeyAction] {
        guard hotkeys.availableCategories.contains(.tabs) else { return [] }
        return HotkeyAction.numberedTabActions.filter(matchesSearch)
    }

    var body: some View {
        List {
            ForEach(visibleCategories) { category in
                Section(category.title) {
                    ForEach(filteredPrimaryActions(in: category)) { action in
                        hotkeyRow(for: action)
                    }

                    if category == .tabs {
                        let tabActions = filteredNumberedTabActions()
                        if isSearching {
                            ForEach(tabActions) { action in
                                hotkeyRow(for: action)
                            }
                        } else if !tabActions.isEmpty {
                            DisclosureGroup(isExpanded: $numberedTabsExpanded) {
                                ForEach(tabActions) { action in
                                    hotkeyRow(for: action)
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
            if visibleCategories.isEmpty && isSearching {
                ContentUnavailableView.search(text: trimmedQuery)
            }
        }
        .background {
            if let activeAction = recordingAction {
                HotkeyCaptureView(
                    isActive: true,
                    onCapture: { result in
                        handleCapture(result, for: activeAction)
                    },
                    onResign: {
                        if recordingAction == activeAction {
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
                .disabled(!hotkeys.hasCustomizations)
                .accessibilityIdentifier("hotkeys-reset-all-button")
            }
        }
        .alert(
            "Reset All Hotkeys?",
            isPresented: $confirmingResetAll
        ) {
            Button("Reset All", role: .destructive) {
                hotkeys.resetAll()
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
            Button("Replace", role: .destructive) {
                hotkeys.replaceBinding(conflict.binding, for: conflict.action)
                pendingConflict = nil
            }
            Button("Cancel", role: .cancel) {
                pendingConflict = nil
            }
        } message: { conflict in
            Text("\(conflict.binding.displayString) is currently assigned to \(conflict.conflictingAction.title). Replacing it will clear the shortcut from \(conflict.conflictingAction.title).")
        }
        .onChange(of: recordingAction) { _, newValue in
            hotkeys.isRecording = (newValue != nil)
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
            Text(hotkeys.hasCustomizedNumberedTabs() ? "Customized" : "⌘1 – ⌘9")
                .font(.footnote.monospaced())
                .foregroundStyle(hotkeys.hasCustomizedNumberedTabs() ? Color.accentColor : HighContrastTint.secondaryText)
        }
    }

    @ViewBuilder
    private func hotkeyRow(for action: HotkeyAction) -> some View {
        let isRecordingThis = (recordingAction == action)
        let binding = hotkeys.binding(for: action)
        let isCustomized = hotkeys.isCustomized(action)

        Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 8) {
                    rowTitle(for: action, isRecording: isRecordingThis, isCustomized: isCustomized)
                    rowControls(for: action, binding: binding, isRecording: isRecordingThis, isCustomized: isCustomized)
                }
                .padding(.vertical, 4)
            } else {
                HStack(spacing: 12) {
                    rowTitle(for: action, isRecording: isRecordingThis, isCustomized: isCustomized)
                    Spacer(minLength: 8)
                    rowControls(for: action, binding: binding, isRecording: isRecordingThis, isCustomized: isCustomized)
                }
                .padding(.vertical, 2)
            }
        }
        .contextMenu {
            Button {
                startRecording(for: action)
            } label: {
                Label("Record Shortcut", systemImage: "keyboard")
            }

            if binding != nil {
                Button(role: .destructive) {
                    if isRecordingThis { stopRecording() }
                    hotkeys.setBinding(nil, for: action)
                } label: {
                    Label("Clear Shortcut", systemImage: "xmark.circle")
                }
            }

            if isCustomized {
                Button {
                    if isRecordingThis { stopRecording() }
                    hotkeys.reset(action)
                } label: {
                    Label("Reset to Default", systemImage: "arrow.counterclockwise")
                }
            }
        }
        .accessibilityIdentifier("hotkey-row-\(action.rawValue)")
    }

    private func rowTitle(for action: HotkeyAction, isRecording: Bool, isCustomized: Bool) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Text(action.title)
                    .foregroundStyle(.primary)
                if isCustomized && !isRecording {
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
            } else if let subtitle = action.subtitle {
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(HighContrastTint.secondaryText)
            }
        }
    }

    private func rowControls(
        for action: HotkeyAction,
        binding: HotkeyBinding?,
        isRecording: Bool,
        isCustomized: Bool
    ) -> some View {
        HStack(spacing: 6) {
            if isCustomized && !isRecording {
                Button {
                    hotkeys.reset(action)
                } label: {
                    Image(systemName: "arrow.counterclockwise")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(HighContrastTint.secondaryText)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Reset to default")
                .accessibilityLabel("Reset \(action.title) to default")
                .accessibilityIdentifier("hotkey-reset-\(action.rawValue)")
            }

            Button {
                if isRecording {
                    stopRecording()
                } else {
                    startRecording(for: action)
                }
            } label: {
                HStack(spacing: 5) {
                    if isRecording {
                        Text("Type shortcut…")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(Color.accentColor)
                        Image(systemName: "xmark.circle.fill")
                            .font(.caption)
                            .foregroundStyle(Color.accentColor.opacity(0.75))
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
                                ? Color.accentColor.opacity(0.12)
                                : Color(uiColor: .tertiarySystemFill)
                        )
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(
                            isRecording ? Color.accentColor : Color(uiColor: .separator).opacity(0.6),
                            lineWidth: isRecording ? 1.5 : 0.5
                        )
                )
            }
            .buttonStyle(.plain)
            .accessibilityLabel(action.title)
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
            .accessibilityIdentifier("hotkey-recorder-\(action.rawValue)")
        }
    }

    private func startRecording(for action: HotkeyAction) {
        recordingHint = nil
        recordingAction = action
    }

    private func stopRecording() {
        recordingHint = nil
        recordingAction = nil
        hotkeys.isRecording = false
    }

    private func handleCapture(_ result: HotkeyCaptureResult, for action: HotkeyAction) {
        switch result {
        case .cancel:
            stopRecording()
        case .clear:
            hotkeys.setBinding(nil, for: action)
            stopRecording()
        case .missingModifier:
            recordingHint = "Include ⌘, ⌥, or ⌃"
        case .captured(let binding):
            stopRecording()
            if let conflict = hotkeys.conflictingAction(for: binding, excluding: action) {
                pendingConflict = PendingHotkeyConflict(
                    action: action,
                    binding: binding,
                    conflictingAction: conflict
                )
            } else {
                hotkeys.setBinding(binding, for: action)
            }
        }
    }
}

private enum HotkeyCaptureResult {
    case captured(HotkeyBinding)
    case clear
    case cancel
    case missingModifier
}

private struct HotkeyCaptureView: UIViewRepresentable {
    let isActive: Bool
    let onCapture: (HotkeyCaptureResult) -> Void
    let onResign: () -> Void

    func makeUIView(context: Context) -> CaptureResponderView {
        let view = CaptureResponderView()
        view.onCapture = onCapture
        view.onResign = onResign
        return view
    }

    func updateUIView(_ uiView: CaptureResponderView, context: Context) {
        uiView.onCapture = onCapture
        uiView.onResign = onResign
        if isActive, uiView.window != nil, !uiView.isFirstResponder {
            DispatchQueue.main.async {
                uiView.becomeFirstResponder()
            }
        } else if !isActive, uiView.isFirstResponder {
            uiView.resignFirstResponder()
        }
    }

    final class CaptureResponderView: UIView {
        var onCapture: ((HotkeyCaptureResult) -> Void)?
        var onResign: (() -> Void)?

        override var canBecomeFirstResponder: Bool { true }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window != nil {
                DispatchQueue.main.async { [weak self] in
                    self?.becomeFirstResponder()
                }
            }
        }

        override func resignFirstResponder() -> Bool {
            let resigned = super.resignFirstResponder()
            if resigned {
                onResign?()
            }
            return resigned
        }

        override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
            for press in presses {
                guard let key = press.key else { continue }
                let modifiers = HotkeyModifiers(uiFlags: key.modifierFlags)

                if key.keyCode == .keyboardEscape {
                    onCapture?(.cancel)
                    return
                }

                if (key.keyCode == .keyboardDeleteOrBackspace || key.keyCode == .keyboardDeleteForward) && modifiers.isEmpty {
                    onCapture?(.clear)
                    return
                }

                guard let hotkeyKey = HotkeyKey.from(uiKey: key) else {
                    // Ignore bare modifier keys while the user is holding them down.
                    continue
                }

                let candidate = HotkeyBinding(key: hotkeyKey, modifiers: modifiers)
                if candidate.isValidForAssignment {
                    onCapture?(.captured(candidate))
                } else {
                    onCapture?(.missingModifier)
                }
                return
            }
            super.pressesBegan(presses, with: event)
        }
    }
}
