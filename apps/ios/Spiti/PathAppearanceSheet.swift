import SwiftUI
import UIKit

/// Path Settings sheet opened from `... > Settings` or sidebar context menu `Settings`.
struct PathAppearanceSheet: View {
    @ObservedObject var store: WorkspaceStore
    @ObservedObject var sync: WorkspaceSyncCoordinator
    let target: SettingsPathTarget
    let defaultScope: SettingsWriteScope
    @Environment(\.dismiss) private var dismiss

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
        let forcePersonal = (!sync.isLinked && store.folder == nil)
        _onlyForMe = State(initialValue: forcePersonal || defaultScope == .onlyForMe)
    }

    private var canEditShared: Bool {
        if sync.isLinked {
            return sync.canRenameGroup
        }
        return store.folder != nil
    }

    private var scope: SettingsWriteScope {
        onlyForMe ? .onlyForMe : .everyoneInGroup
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

    var body: some View {
        List {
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
}
