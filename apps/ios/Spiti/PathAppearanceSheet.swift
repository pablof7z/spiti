import SwiftUI
import UIKit

/// Native sheet for configuring Appearance settings on a group root or any note/folder path.
/// Lets the user choose whether the change applies to **Everyone in Group** (synced `.settings.json`)
/// or **Only for Me** (local personal override), and auto-prunes redundant overrides on write.
struct PathAppearanceSheet: View {
    @ObservedObject var store: WorkspaceStore
    @ObservedObject var sync: WorkspaceSyncCoordinator
    let target: SettingsPathTarget
    let defaultScope: SettingsWriteScope

    @Environment(\.dismiss) private var dismiss
    @State private var scope: SettingsWriteScope
    @State private var searchText = ""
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

    /// The active font shown as checked in the picker for the currently selected scope.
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

    private var installedFamilies: [String] {
        let all = AppearanceTypography.installedFontFamilies()
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return all }
        return all.filter { $0.localizedCaseInsensitiveContains(query) }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(target.displayTitle)
                            .font(.headline)
                        Text(scopeSummaryText)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 2)

                    Picker("Applies To", selection: $scope) {
                        ForEach(SettingsWriteScope.allCases) { option in
                            Text(option.title).tag(option)
                        }
                    }
                    .pickerStyle(.segmented)
                    .disabled(!canEditShared)
                    .accessibilityIdentifier("path-appearance-scope-picker")
                } footer: {
                    Text(provenanceFooterText)
                }

                Section("Preview") {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Heading Preview")
                            .font(AppearanceTypography.swiftUIFont(for: selectedFontForScope, textStyle: .title3, weight: .bold))
                        Text("The quick brown fox jumps over the lazy dog. 0123456789")
                            .font(AppearanceTypography.swiftUIFont(for: selectedFontForScope, textStyle: .body))
                    }
                    .padding(.vertical, 4)
                }

                Section("Font Presets") {
                    ForEach(FontSetting.presets, id: \.self) { preset in
                        fontRow(preset)
                    }
                }

                if hasExplicitOverrideForScope {
                    Section {
                        Button("Reset to Inherited (\(inheritedFontForScope.displayName))") {
                            applyFont(inheritedFontForScope)
                        }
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

                Section("Installed Fonts") {
                    ForEach(installedFamilies, id: \.self) { family in
                        fontRow(.custom(family))
                    }
                }
            }
            .listStyle(.insetGrouped)
            .searchable(text: $searchText, prompt: "Search fonts (e.g. PT Mono)")
            .navigationTitle("Appearance")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    private var scopeSummaryText: String {
        if target.scopePath == "/" {
            return "Applies to all notes in this group unless a deeper path overrides it."
        }
        return "Applies to \(target.scopePath) and all descendant notes."
    }

    private var provenanceFooterText: String {
        if hasExplicitOverrideForScope {
            return "Overridden here (\(scope.title)). Choosing \(inheritedFontForScope.displayName) removes this override."
        }
        return "Currently inheriting \(resolved.value.displayName) from \(resolved.source.description)."
    }

    private func fontRow(_ font: FontSetting) -> some View {
        let isSelected = (selectedFontForScope == font)
        return Button {
            applyFont(font)
        } label: {
            HStack(spacing: 12) {
                Text(font.displayName)
                    .font(AppearanceTypography.swiftUIFont(for: font, textStyle: .body))
                    .foregroundStyle(.primary)
                Spacer()
                if font == inheritedFontForScope && !hasExplicitOverrideForScope {
                    Text("Inherited")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(Color.accentColor)
                }
            }
        }
        .accessibilityIdentifier("path-font-option-\(font.rawValue)")
    }

    private func applyFont(_ font: FontSetting) {
        errorMessage = nil
        do {
            switch scope {
            case .everyoneInGroup:
                try sync.setSharedPathFont(font, for: target)
            case .onlyForMe:
                try store.setPersonalPathFont(font, forScopePath: target.scopePath)
            }
        } catch {
            errorMessage = "Couldn’t save appearance setting."
        }
    }
}
