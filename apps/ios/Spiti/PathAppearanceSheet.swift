import SwiftUI
import UIKit

struct PathAppearanceSheet: View {
    @ObservedObject var store: WorkspaceStore
    @ObservedObject var sync: WorkspaceSyncCoordinator
    let target: SettingsPathTarget
    let defaultScope: SettingsWriteScope
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            PathAppearanceContentView(
                store: store,
                sync: sync,
                target: target,
                defaultScope: defaultScope
            )
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                    }
                    .accessibilityLabel("Close")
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

    @State private var scope: SettingsWriteScope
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
        let initialScope: SettingsWriteScope = (defaultScope == .everyoneInGroup && !sync.isLinked && store.folder == nil)
            ? .onlyForMe
            : defaultScope
        _scope = State(initialValue: initialScope)
    }

    private var canEditShared: Bool {
        if sync.isLinked {
            return sync.canRenameGroup
        }
        return store.folder != nil
    }

    private var resolved: ResolvedFont {
        store.resolvedFont(forScopePath: target.scopePath)
    }

    private var selectedFontForScope: FontSetting {
        switch scope {
        case .everyoneInGroup:
            return resolved.explicitShared ?? resolved.inheritedForShared
        case .onlyForMe:
            return resolved.explicitPersonal ?? resolved.inheritedForPersonal
        }
    }

    private var inheritedFontForScope: FontSetting {
        switch scope {
        case .everyoneInGroup:
            return resolved.inheritedForShared
        case .onlyForMe:
            return resolved.inheritedForPersonal
        }
    }

    private var hasExplicitOverrideForScope: Bool {
        switch scope {
        case .everyoneInGroup:
            return resolved.explicitShared != nil
        case .onlyForMe:
            return resolved.explicitPersonal != nil
        }
    }

    var body: some View {
        List {
            Section {
                Picker("Applies To", selection: $scope) {
                    ForEach(SettingsWriteScope.allCases) { option in
                        Text(option.title).tag(option)
                    }
                }
                .pickerStyle(.segmented)
                .disabled(!canEditShared)
                .accessibilityIdentifier("path-appearance-scope-picker")
            }

            Section {
                NavigationLink {
                    FontPickerView(selectedFont: selectedFontForScope) { font in
                        applyFont(font)
                    }
                } label: {
                    HStack(spacing: 12) {
                        Text("Font")
                            .foregroundStyle(.primary)
                        Spacer(minLength: 8)
                        Text(selectedFontForScope.displayName)
                            .foregroundStyle(HighContrastTint.secondaryText)
                            .lineLimit(1)
                    }
                }
            }

            if hasExplicitOverrideForScope {
                Section {
                    Button("Reset to \(inheritedFontForScope.displayName)") {
                        applyFont(inheritedFontForScope)
                    }
                    .foregroundStyle(.primary)
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("path-appearance-reset-button")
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
}
