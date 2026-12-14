import SwiftUI
import UIKit

/// Path Settings sheet opened from `... > Settings` or sidebar context menu `Settings`.
struct PathAppearanceSheet<AdditionalRows: View>: View {
    @ObservedObject var store: WorkspaceStore
    @ObservedObject var sync: WorkspaceSyncCoordinator
    let target: SettingsPathTarget
    let defaultScope: SettingsWriteScope
    let additionalRows: () -> AdditionalRows
    @Environment(\.dismiss) private var dismiss

    init(
        store: WorkspaceStore,
        sync: WorkspaceSyncCoordinator,
        target: SettingsPathTarget,
        defaultScope: SettingsWriteScope,
        @ViewBuilder additionalRows: @escaping () -> AdditionalRows = { EmptyView() }
    ) {
        self.store = store
        self.sync = sync
        self.target = target
        self.defaultScope = defaultScope
        self.additionalRows = additionalRows
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    NavigationLink {
                        PathAppearanceContentView(
                            store: store,
                            sync: sync,
                            target: target,
                            defaultScope: defaultScope
                        )
                    } label: {
                        HStack(spacing: 12) {
                            SettingsIconBadge(systemImage: "textformat.size", color: .purple, size: 26)
                            Text("Appearance")
                                .foregroundStyle(.primary)
                        }
                    }
                    .accessibilityIdentifier("path-settings-appearance-row")
                    additionalRows()
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                    }
                    .accessibilityLabel("Close")
                    .accessibilityIdentifier("path-settings-close")
                }
            }
        }
    }
}

struct PathAppearanceContentView: View {
    @ObservedObject var store: WorkspaceStore
    @ObservedObject var sync: WorkspaceSyncCoordinator
    let target: SettingsPathTarget
    let defaultScope: SettingsWriteScope

    @State private var onlyForMe: Bool
    @State private var errorMessage: String?

    init(
        store: WorkspaceStore,
        sync: WorkspaceSyncCoordinator,
        target: SettingsPathTarget,
        defaultScope: SettingsWriteScope = .everyoneInGroup
    ) {
        self.store = store
        self.sync = sync
        self.target = target
        self.defaultScope = defaultScope
        let canEditSharedInitial = sync.isLinked ? sync.canRenameGroup : (store.folder != nil)
        _onlyForMe = State(initialValue: !canEditSharedInitial || defaultScope == .onlyForMe)
    }

    private var canEditShared: Bool {
        if sync.isLinked {
            return sync.canRenameGroup
        }
        return store.folder != nil
    }

    private var scope: SettingsWriteScope {
        (onlyForMe || !canEditShared) ? .onlyForMe : .everyoneInGroup
    }

    private var resolved: ResolvedAppearance {
        store.resolvedAppearance(forScopePath: target.scopePath)
    }

    private var selectedBodyFontForScope: FontSetting {
        switch scope {
        case .everyoneInGroup:
            return resolved.bodyFont.explicitShared ?? resolved.bodyFont.inheritedForShared
        case .onlyForMe:
            return resolved.bodyFont.explicitPersonal ?? resolved.bodyFont.inheritedForPersonal
        }
    }

    private var selectedHeadingFontForScope: HeadingFontSetting {
        switch scope {
        case .everyoneInGroup:
            return resolved.headingFont.explicitShared ?? resolved.headingFont.inheritedForShared
        case .onlyForMe:
            return resolved.headingFont.explicitPersonal ?? resolved.headingFont.inheritedForPersonal
        }
    }

    private var selectedFontSizeForScope: FontSizeSetting {
        switch scope {
        case .everyoneInGroup:
            return resolved.fontSize.explicitShared ?? resolved.fontSize.inheritedForShared
        case .onlyForMe:
            return resolved.fontSize.explicitPersonal ?? resolved.fontSize.inheritedForPersonal
        }
    }

    private var previewAppearanceForScope: AppearanceSettings {
        AppearanceSettings(
            bodyFont: selectedBodyFontForScope,
            headingFont: selectedHeadingFontForScope,
            fontSize: selectedFontSizeForScope
        )
    }

    var body: some View {
        List {
            Section {
                NavigationLink {
                    FontPickerView(title: "Body Font", selectedFont: selectedBodyFontForScope) { font in
                        applyFont(font)
                    }
                } label: {
                    LabeledContent("Body Font", value: selectedBodyFontForScope.displayName)
                }
                .accessibilityIdentifier("appearance-font-picker")

                NavigationLink {
                    HeadingFontPickerView(
                        selectedFont: selectedHeadingFontForScope,
                        bodyFont: selectedBodyFontForScope
                    ) { headingFont in
                        applyHeadingFont(headingFont)
                    }
                } label: {
                    LabeledContent("Heading Font", value: selectedHeadingFontForScope.displayName)
                }
                .accessibilityIdentifier("appearance-heading-font-picker")

                FontSizeMenuRow(selection: Binding(
                    get: { selectedFontSizeForScope },
                    set: { applyFontSize($0) }
                ))
            }

            AppearancePreviewSection(appearance: previewAppearanceForScope)

            if canEditShared {
                Section {
                    Toggle("Change only for me", isOn: $onlyForMe)
                        .toggleStyle(.switch)
                        .accessibilityIdentifier("path-appearance-scope-toggle")
                }
            }

            if let errorMessage {
                Section {
                    Text(errorMessage)
                        .font(.footnote)
                        .foregroundStyle(.red)
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Appearance")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func applyFont(_ font: FontSetting) {
        errorMessage = nil
        do {
            switch scope {
            case .onlyForMe:
                try store.setPersonalPathFont(font, forScopePath: target.scopePath)
            case .everyoneInGroup:
                try sync.setSharedPathFont(font, for: target)
            }
            UISelectionFeedbackGenerator().selectionChanged()
        } catch {
            UINotificationFeedbackGenerator().notificationOccurred(.error)
            errorMessage = "Couldn’t save font."
        }
    }

    private func applyHeadingFont(_ font: HeadingFontSetting) {
        errorMessage = nil
        do {
            switch scope {
            case .onlyForMe:
                try store.setPersonalPathHeadingFont(font, forScopePath: target.scopePath)
            case .everyoneInGroup:
                try sync.setSharedPathHeadingFont(font, for: target)
            }
            UISelectionFeedbackGenerator().selectionChanged()
        } catch {
            UINotificationFeedbackGenerator().notificationOccurred(.error)
            errorMessage = "Couldn’t save heading font."
        }
    }

    private func applyFontSize(_ size: FontSizeSetting) {
        errorMessage = nil
        do {
            switch scope {
            case .onlyForMe:
                try store.setPersonalPathFontSize(size, forScopePath: target.scopePath)
            case .everyoneInGroup:
                try sync.setSharedPathFontSize(size, for: target)
            }
            UISelectionFeedbackGenerator().selectionChanged()
        } catch {
            UINotificationFeedbackGenerator().notificationOccurred(.error)
            errorMessage = "Couldn’t save font size."
        }
    }
}
