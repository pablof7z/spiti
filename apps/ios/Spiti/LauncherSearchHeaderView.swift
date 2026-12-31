import SpitiExtensionPoints
import SpitiDesignSystem
import SwiftUI
import SpitiCore

/// Renders the active `defaultTarget` pill in Row 1 (e.g. `⌘T` -> New Tab).
struct LauncherDefaultTargetPill: View {
    let target: Disposition
    let onClear: () -> Void

    var body: some View {
        let title = target.shortLabel()
        Button(action: onClear) {
            Label(title, systemImage: target.presentation(surface: .launcher).systemImage)
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.capsule)
        .controlSize(.mini)
        .accessibilityLabel("\(title) target")
        .accessibilityIdentifier("launcher-default-target")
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

/// Unified Omnibar search header with fixed primary chrome height (`54pt`) across root search
/// and live command preview, plus a single persistent `QuickOpenTextField` identity so first
/// responder never drops across root <-> `.parameterList` <-> `.parameterValue` transitions.
struct LauncherSearchHeaderView<Row1Content: View>: View {
    static var primaryBarHeight: CGFloat { 54 }
    static var secondaryInputRowHeight: CGFloat { 42 }

    let hasActiveHeaderContext: Bool
    let isCommandSessionHeader: Bool
    let isImplicitFilterHidden: Bool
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
    var onSpaceWhenEmpty: (() -> Bool)? = nil
    var onPipe: (() -> Bool)? = nil
    let onSubmit: () -> Void
    var onCommandSubmit: (() -> Void)? = nil
    let onShiftSubmit: () -> Void
    let onDispositionSubmit: (DispositionKind) -> Void
    let onLauncherCommand: (String) -> Void
    let onClearQuery: () -> Void
    let onTapBack: () -> Void
    let onClearContext: () -> Void
    var onEscape: (() -> Void)? = nil
    let onCancel: () -> Void
    @ViewBuilder let row1Content: () -> Row1Content

    private var showsSecondaryInputRow: Bool {
        hasActiveHeaderContext && !isImplicitFilterHidden && !isEditingCompositionText
    }

    private var isQuickOpenInputVisible: Bool {
        !hasActiveHeaderContext || showsSecondaryInputRow
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            VStack(alignment: .leading, spacing: 0) {
                if hasActiveHeaderContext {
                    if isCommandSessionHeader {
                        row1Content()
                            .padding(.horizontal, 16)
                            .frame(height: Self.primaryBarHeight)
                    } else {
                        LauncherContextHeaderBar(
                            showsBackButton: showsBackButton,
                            scrollAnchorTrigger: scrollAnchorTrigger,
                            onTapBack: onTapBack,
                            onClear: onClearContext,
                            content: row1Content
                        )
                        .padding(.horizontal, 16)
                        .padding(.top, 9)
                        .padding(.bottom, 2)
                    }
                } else {
                    Color.clear
                        .frame(height: Self.primaryBarHeight)
                }

                if showsSecondaryInputRow {
                    Color.clear
                        .frame(height: Self.secondaryInputRowHeight)
                }
            }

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

                if isCommandSessionHeader && showsSecondaryInputRow && !query.isEmpty {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.tertiary)
                        .accessibilityHidden(true)
                }

                QuickOpenTextField(
                    text: $query,
                    placeholder: placeholder,
                    isFocused: $isSearchFocused,
                    querySelection: querySelection,
                    selectionToken: selectionToken,
                    isCommandSessionActive: isCommandSessionHeader,
                    isVisuallyHidden: !isQuickOpenInputVisible,
                    accessibilityIdentifier: "launcher-input",
                    accessibilityLabel: "Search notes, commands, or actions",
                    onMoveUp: onMoveUp,
                    onMoveDown: onMoveDown,
                    onTab: onTab,
                    onShiftTab: onShiftTab,
                    onMoveRightAtEnd: onMoveRightAtEnd,
                    onMoveLeftAtStart: onMoveLeftAtStart,
                    onBackspaceWhenEmpty: onBackspaceWhenEmpty,
                    onSpaceWhenEmpty: onSpaceWhenEmpty,
                    onPipe: onPipe,
                    onSubmit: onSubmit,
                    onCommandSubmit: onCommandSubmit,
                    onShiftSubmit: onShiftSubmit,
                    onDispositionSubmit: onDispositionSubmit,
                    onLauncherCommand: onLauncherCommand,
                    onSelectTab: onSelectTab,
                    onCancel: onEscape ?? onCancel
                )
                .frame(minWidth: 140, maxWidth: .infinity)
                .layoutPriority(1)
                .fixedSize(horizontal: false, vertical: true)

                if isQuickOpenInputVisible, !query.isEmpty {
                    Button(action: onClearQuery) {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear search")
                }

                if isCompact && isQuickOpenInputVisible {
                    Button("Cancel", action: onCancel)
                        .font(.body)
                        .accessibilityIdentifier("launcher-compact-cancel")
                }
            }
            .padding(.horizontal, 16)
            .frame(height: showsSecondaryInputRow ? Self.secondaryInputRowHeight : Self.primaryBarHeight)
            .opacity(isQuickOpenInputVisible ? 1 : 0.01)
            .allowsHitTesting(isQuickOpenInputVisible)
            .accessibilityHidden(isEditingCompositionText)
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("launcher-search-header")
    }
}
