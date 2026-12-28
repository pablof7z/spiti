import SpitiPluginKit
import SwiftUI

/// Renders generic `defaultParameterOverrides` pills in Row 1 using `ParameterTypeRegistry.displayTitle`.
struct LauncherDefaultParameterOverridePills: View {
    let overrides: [CommandSemanticType: CommandValue]
    let onClear: (CommandSemanticType) -> Void

    private var orderedOverrides: [(type: CommandSemanticType, value: CommandValue)] {
        overrides.keys.sorted { $0.rawValue < $1.rawValue }.compactMap { type in
            overrides[type].map { (type, $0) }
        }
    }

    var body: some View {
        ForEach(orderedOverrides, id: \.type) { entry in
            let title = displayTitle(for: entry.type, value: entry.value)
            Button {
                onClear(entry.type)
            } label: {
                Label(title, systemImage: icon(for: entry.type, value: entry.value))
            }
            .buttonStyle(.bordered)
            .buttonBorderShape(.capsule)
            .controlSize(.mini)
            .accessibilityLabel("\(title) override")
            .accessibilityIdentifier("launcher-default-override-\(entry.type.rawValue)")
        }
    }

    private func displayTitle(for type: CommandSemanticType, value: CommandValue) -> String {
        ParameterTypeRegistry.shared.displayTitle(for: type, value: value)
            ?? value.displayText
    }

    private func icon(for type: CommandSemanticType, value: CommandValue) -> String {
        if type == .disposition,
           let disp = OpenDisposition(wireValue: value.stringValue) {
            return disp.presentation(surface: .launcher).systemImage
        }
        return "slider.horizontal.3"
    }
}

/// Single shared Row 1 context strip rendered above the full-width Omnibar input.
/// Owns horizontal scrolling, scroll-to-tail anchoring, optional back control, and trailing clear control.
struct LauncherContextHeaderBar<Content: View>: View {
    let showsBackButton: Bool
    let scrollAnchorTrigger: Int
    let onTapBack: () -> Void
    let onClear: () -> Void
    @ViewBuilder let content: () -> Content

    private let tailAnchorID = "launcher-context-bar-tail"

    var body: some View {
        HStack(spacing: 6) {
            if showsBackButton {
                Button(action: onTapBack) {
                    Image(systemName: "chevron.backward")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("Go back (⇧Tab)")
                .accessibilityLabel("Go back")
                .accessibilityIdentifier("launcher-context-back")
            }

            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        content()
                        Color.clear
                            .frame(width: 1, height: 1)
                            .id(tailAnchorID)
                    }
                    .padding(.vertical, 1)
                }
                .onAppear {
                    proxy.scrollTo(tailAnchorID, anchor: .trailing)
                }
                .onChange(of: scrollAnchorTrigger) { _, _ in
                    proxy.scrollTo(tailAnchorID, anchor: .trailing)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Button(role: .cancel, action: onClear) {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.tertiary)
            }
            .buttonStyle(.plain)
            .help("Clear context")
            .accessibilityLabel("Clear context")
            .accessibilityIdentifier("launcher-context-clear")
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("launcher-context-header-bar")
    }
}

/// Unified 2-tier Omnibar search header: Row 1 shared context strip above Row 2 full-width native input.
struct LauncherSearchHeaderView<Row1Content: View>: View {
    let hasActiveHeaderContext: Bool
    let showsBackButton: Bool
    let scrollAnchorTrigger: Int
    let selectedTab: LauncherTab
    @Binding var query: String
    let placeholder: String
    @Binding var isSearchFocused: Bool
    let querySelection: LauncherQuerySelection
    let selectionToken: UUID
    let isEditingCompositionText: Bool
    let isCompact: Bool
    let onSelectTab: (LauncherTab) -> Void
    let onMoveUp: () -> Void
    let onMoveDown: () -> Void
    let onTab: () -> Void
    let onShiftTab: () -> Void
    let onMoveRightAtEnd: () -> Void
    let onMoveLeftAtStart: () -> Void
    let onBackspaceWhenEmpty: () -> Void
    var onPipe: (() -> Bool)? = nil
    let onSubmit: () -> Void
    let onShiftSubmit: () -> Void
    let onDispositionSubmit: (OpenDisposition) -> Void
    let onLauncherCommand: (String) -> Void
    let onClearQuery: () -> Void
    let onTapBack: () -> Void
    let onClearContext: () -> Void
    let onCancel: () -> Void
    @ViewBuilder let row1Content: () -> Row1Content

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if hasActiveHeaderContext {
                LauncherContextHeaderBar(
                    showsBackButton: showsBackButton,
                    scrollAnchorTrigger: scrollAnchorTrigger,
                    onTapBack: onTapBack,
                    onClear: onClearContext,
                    content: row1Content
                )
            }

            if !isEditingCompositionText || isCompact {
                HStack(spacing: 8) {
                    if !hasActiveHeaderContext {
                        Menu {
                            Picker("Launcher View", selection: Binding(
                                get: { selectedTab },
                                set: { newTab in
                                    onSelectTab(newTab)
                                    isSearchFocused = true
                                }
                            )) {
                                ForEach(LauncherTab.allCases) { tab in
                                    Label("\(tab.title) (\(tab.shortcutHint))", systemImage: tab.systemImage)
                                        .tag(tab)
                                }
                            }
                        } label: {
                            HStack(spacing: 3) {
                                Image(systemName: selectedTab.selectedSystemImage)
                                    .font(.system(size: 14, weight: .medium))
                                Image(systemName: "chevron.up.chevron.down")
                                    .font(.system(size: 9, weight: .semibold))
                                    .foregroundStyle(.tertiary)
                            }
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 5)
                            .background(
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .fill(Color(uiColor: .secondarySystemFill))
                            )
                            .contentShape(Rectangle())
                        }
                        .menuStyle(.button)
                        .buttonStyle(.plain)
                        .help("Switch Launcher view (\(selectedTab.title), \(selectedTab.shortcutHint))")
                        .accessibilityLabel("Launcher view: \(selectedTab.title)")
                        .accessibilityIdentifier("launcher-view-switcher")
                    }

                    if isEditingCompositionText {
                        Spacer(minLength: 0)
                    } else {
                        QuickOpenTextField(
                            text: $query,
                            placeholder: placeholder,
                            isFocused: $isSearchFocused,
                            querySelection: querySelection,
                            selectionToken: selectionToken,
                            accessibilityIdentifier: "launcher-input",
                            accessibilityLabel: "Search notes, commands, or actions",
                            onMoveUp: onMoveUp,
                            onMoveDown: onMoveDown,
                            onTab: onTab,
                            onShiftTab: onShiftTab,
                            onMoveRightAtEnd: onMoveRightAtEnd,
                            onMoveLeftAtStart: onMoveLeftAtStart,
                            onBackspaceWhenEmpty: onBackspaceWhenEmpty,
                            onPipe: onPipe,
                            onSubmit: onSubmit,
                            onShiftSubmit: onShiftSubmit,
                            onDispositionSubmit: onDispositionSubmit,
                            onLauncherCommand: onLauncherCommand,
                            onSelectTab: onSelectTab,
                            onCancel: onCancel
                        )
                        .frame(minWidth: 140, maxWidth: .infinity)
                        .layoutPriority(1)
                        .fixedSize(horizontal: false, vertical: true)
                    }

                    if !isEditingCompositionText, !query.isEmpty {
                        Button(action: onClearQuery) {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Clear search")
                    }

                    if isCompact {
                        Button("Cancel", action: onCancel)
                            .font(.body)
                    }
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, hasActiveHeaderContext ? 9 : 12)
        .padding(.bottom, 12)
        .fixedSize(horizontal: false, vertical: true)
    }
}
