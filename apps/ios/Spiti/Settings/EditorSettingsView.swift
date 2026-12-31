import SpitiExtensionPoints
import SpitiDesignSystem
import SwiftUI
import UIKit
import SpitiCore

struct EditorSettingsView: View {
    let store: WorkspaceStore
    let sync: WorkspaceSyncCoordinator
    @ObservedObject var preferences: EditorPreferencesStore
    @ObservedObject var keymap: KeymapStore
    @State private var errorMessage: String?

    #if targetEnvironment(macCatalyst)
    private static let navigationModifierChordChoices: [NavigationModifiers?] = [
        nil,
        [.command],
        [.shift],
        [.option],
        [.control],
        [.command, .shift],
        [.command, .option],
        [.shift, .option],
        [.control, .shift],
        [.control, .option],
    ]
    #endif

    private var currentAppFont: FontSetting {
        store.appFontSetting
    }

    private var currentAppHeadingFont: HeadingFontSetting {
        store.appHeadingFontSetting
    }

    private var currentAppFontSize: FontSizeSetting {
        store.appFontSizeSetting
    }

    private var currentAppContentWidth: ContentWidthSetting {
        store.appContentWidthSetting
    }

    private struct PathOverrideEntry: Identifiable {
        let scopePath: String
        let resolved: ResolvedAppearance
        var id: String { scopePath }
    }

    private var activePathOverrideScopes: [PathOverrideEntry] {
        var scopes = Set<String>()
        for (dirPath, node) in store.sharedPathSettings {
            let normDir = LayeredSettingsResolver.normalizePath(dirPath)
            if node.hasAppearanceOverrides {
                scopes.insert(normDir)
            }
            for (stem, child) in node.childrenMap where child.hasAppearanceOverrides {
                let childPath = normDir == "/" ? "/\(stem)" : "\(normDir)/\(stem)"
                scopes.insert(LayeredSettingsResolver.normalizePath(childPath))
            }
        }
        return scopes.sorted().map { scope in
            PathOverrideEntry(scopePath: scope, resolved: store.resolvedAppearance(forScopePath: scope))
        }
    }

    var body: some View {
        List {
            Section {
                NavigationLink {
                    AppearanceFontPickerView.bodyFont(
                        title: "Body Font",
                        selectedFont: currentAppFont
                    ) { font in
                        errorMessage = nil
                        do {
                            try store.setAppFont(font)
                        } catch {
                            errorMessage = "Couldn’t save font."
                        }
                    }
                } label: {
                    LabeledContent("Body Font", value: currentAppFont.displayName)
                }
                .accessibilityIdentifier("appearance-font-picker")

                NavigationLink {
                    AppearanceFontPickerView.headingFont(
                        selectedFont: currentAppHeadingFont,
                        bodyFont: currentAppFont
                    ) { headingFont in
                        errorMessage = nil
                        do {
                            try store.setAppHeadingFont(headingFont)
                        } catch {
                            errorMessage = "Couldn’t save heading font."
                        }
                    }
                } label: {
                    LabeledContent("Heading Font", value: currentAppHeadingFont.displayName)
                }
                .accessibilityIdentifier("appearance-heading-font-picker")

                FontSizeMenuRow(selection: Binding(
                    get: { currentAppFontSize },
                    set: { newSize in
                        errorMessage = nil
                        do {
                            try store.setAppFontSize(newSize)
                            UISelectionFeedbackGenerator().selectionChanged()
                        } catch {
                            errorMessage = "Couldn’t save font size."
                        }
                    }
                ))

                ContentWidthMenuRow(selection: Binding(
                    get: { currentAppContentWidth },
                    set: { newWidth in
                        errorMessage = nil
                        do {
                            try store.setAppContentWidth(newWidth)
                            UISelectionFeedbackGenerator().selectionChanged()
                        } catch {
                            errorMessage = "Couldn’t save content width."
                        }
                    }
                ))
            }

            AppearancePreviewSection(appearance: store.appAppearanceSettings)

            if !activePathOverrideScopes.isEmpty {
                Section("Overrides") {
                    ForEach(activePathOverrideScopes) { entry in
                        let isDir = store.isScopePathDirectory(entry.scopePath)
                        NavigationLink {
                            PathAppearanceContentView(
                                store: store,
                                sync: sync,
                                target: SettingsPathTarget(
                                    scopePath: entry.scopePath,
                                    isDirectory: isDir,
                                    displayTitle: entry.scopePath == "/" ? (store.groupName ?? "Workspace") : entry.scopePath
                                )
                            )
                        } label: {
                            HStack(spacing: 12) {
                                Text(entry.scopePath == "/" ? (store.groupName ?? "Workspace") : entry.scopePath)
                                    .foregroundStyle(.primary)
                                Spacer(minLength: 8)
                                Text(overrideSummary(for: entry.resolved))
                                    .foregroundStyle(HighContrastTint.secondaryText)
                                    .lineLimit(1)
                            }
                        }
                    }
                }
            }

            #if targetEnvironment(macCatalyst)
            Section("Toolbar") {
                Picker("Mac Editor Toolbar", selection: $preferences.toolbarPlacement) {
                    ForEach(MacEditorToolbarPlacement.allCases) { placement in
                        Text(placement.displayName).tag(placement)
                    }
                }
                .accessibilityIdentifier("settings-editor-toolbar-picker")
            }

            Section("Navigation Modifiers") {
                ForEach(DispositionKind.configurableModifierDispositions) { disposition in
                    navigationModifierRow(for: disposition)
                }
                if keymap.hasCustomizedNavigationModifiers {
                    Button("Reset Navigation Modifiers") {
                        keymap.resetNavigationModifiers()
                    }
                    .accessibilityIdentifier("hotkeys-reset-navigation-modifiers")
                }
            }
            #endif

            if let errorMessage {
                Section {
                    Text(errorMessage)
                        .font(.footnote)
                        .foregroundStyle(.red)
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Editor")
        .navigationBarTitleDisplayMode(.inline)
    }

    #if targetEnvironment(macCatalyst)
    @ViewBuilder
    private func navigationModifierRow(for disposition: DispositionKind) -> some View {
        let current = keymap.navigationModifiers.modifiers(for: disposition)
        let choices: [NavigationModifiers?] = {
            if let current, !Self.navigationModifierChordChoices.contains(current) {
                return Self.navigationModifierChordChoices + [current]
            }
            return Self.navigationModifierChordChoices
        }()
        let selection = Binding<NavigationModifiers?>(
            get: { keymap.navigationModifiers.modifiers(for: disposition) },
            set: { keymap.setNavigationModifiers($0, for: disposition) }
        )

        Picker(selection: selection) {
            ForEach(choices, id: \.self) { choice in
                if let choice {
                    Text(choice.displaySymbols)
                        .tag(Optional(choice))
                } else {
                    Text("None")
                        .tag(Optional<NavigationModifiers>.none)
                }
            }
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(disposition.modifierSettingsTitle)
                    if current != disposition.defaultNavigationModifiers {
                        Circle()
                            .fill(Color.accentColor)
                            .frame(width: 6, height: 6)
                            .accessibilityLabel("Customized")
                    }
                }
                Text("Open \(disposition.presentation(surface: .note).feedforwardSuffix)")
                    .font(.caption)
                    .foregroundStyle(HighContrastTint.secondaryText)
            }
        }
        .pickerStyle(.menu)
        .accessibilityIdentifier("hotkey-nav-modifier-\(disposition.rawValue)")
    }
    #endif

    private func overrideSummary(for resolved: ResolvedAppearance) -> String {
        var parts: [String] = []
        if let body = resolved.bodyFont.explicitShared {
            parts.append(body.displayName)
        }
        if let heading = resolved.headingFont.explicitShared {
            parts.append("Headings: \(heading.displayName)")
        }
        if let size = resolved.fontSize.explicitShared {
            parts.append(size.displayName)
        }
        if let width = resolved.contentWidth.explicitShared {
            parts.append(width.displayName)
        }
        return parts.joined(separator: " · ")
    }
}

struct FontSizeMenuRow: View {
    @Binding var selection: FontSizeSetting

    var body: some View {
        Menu {
            Picker("Font Size", selection: $selection) {
                ForEach(FontSizeSetting.allCases) { size in
                    Text(size.displayName).tag(size)
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            LabeledContent {
                HStack(spacing: 4) {
                    Text(selection.displayName)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.footnote.weight(.semibold))
                }
                .foregroundStyle(HighContrastTint.secondaryText)
            } label: {
                Text("Font Size")
                    .foregroundStyle(.primary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Font Size")
        .accessibilityValue(selection.displayName)
        .accessibilityIdentifier("appearance-font-size-picker")
    }
}

struct ContentWidthMenuRow: View {
    @Binding var selection: ContentWidthSetting

    var body: some View {
        Menu {
            Picker("Content Width", selection: $selection) {
                ForEach(ContentWidthSetting.allCases) { width in
                    Text(width.displayName).tag(width)
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            LabeledContent {
                HStack(spacing: 4) {
                    Text(selection.displayName)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.footnote.weight(.semibold))
                }
                .foregroundStyle(HighContrastTint.secondaryText)
            } label: {
                Text("Content Width")
                    .foregroundStyle(.primary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Content Width")
        .accessibilityValue(selection.displayName)
        .accessibilityIdentifier("appearance-content-width-picker")
    }
}

struct AppearancePreviewSection: View {
    let appearance: AppearanceSettings

    var body: some View {
        Section("Preview") {
            VStack(alignment: .leading, spacing: 6) {
                Text("Heading")
                    .font(Font(AppearanceTypography.headingUIFont(for: appearance, level: 2)))
                    .foregroundStyle(.primary)
                Text("The quick brown fox jumps over the lazy dog.")
                    .font(AppearanceTypography.swiftUIFont(
                        for: appearance.bodyFont,
                        textStyle: .body,
                        fontSize: appearance.fontSize
                    ))
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 4)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("appearance-preview")
        }
    }
}

struct AppearanceFontPickerView<Option: Hashable>: View {
    struct FilteredCatalog {
        let pinned: (option: Option, previewFont: FontSetting)?
        let presets: [FontSetting]
        let families: [String]
    }

    let title: String
    let selected: Option
    let pinnedOption: (option: Option, previewFont: FontSetting)?
    let previewWeight: UIFont.Weight
    let optionForFont: (FontSetting) -> Option
    let displayName: (Option) -> String
    let accessibilityID: (Option) -> String
    let onSelect: (Option) -> Void

    @State private var searchText = ""
    @State private var allInstalledFamilies: [String]

    init(
        title: String,
        selected: Option,
        pinnedOption: (option: Option, previewFont: FontSetting)? = nil,
        previewWeight: UIFont.Weight = .regular,
        installedFamilies: [String] = AppearanceTypography.installedFontFamilies(),
        optionForFont: @escaping (FontSetting) -> Option,
        displayName: @escaping (Option) -> String,
        accessibilityID: @escaping (Option) -> String,
        onSelect: @escaping (Option) -> Void
    ) {
        self.title = title
        self.selected = selected
        self.pinnedOption = pinnedOption
        self.previewWeight = previewWeight
        self.optionForFont = optionForFont
        self.displayName = displayName
        self.accessibilityID = accessibilityID
        self.onSelect = onSelect
        _allInstalledFamilies = State(initialValue: installedFamilies)
    }

    func filteredCatalog(query: String, installedFamilies: [String]? = nil) -> FilteredCatalog {
        let familiesSource = installedFamilies ?? allInstalledFamilies
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return FilteredCatalog(
                pinned: pinnedOption,
                presets: FontSetting.presets,
                families: familiesSource
            )
        }
        let matchingPinned: (option: Option, previewFont: FontSetting)? = {
            guard let pinnedOption else { return nil }
            return displayName(pinnedOption.option).localizedCaseInsensitiveContains(trimmed)
                ? pinnedOption
                : nil
        }()
        let presets = FontSetting.presets.filter {
            $0.displayName.localizedCaseInsensitiveContains(trimmed)
        }
        let families = familiesSource.filter {
            $0.localizedCaseInsensitiveContains(trimmed)
        }
        return FilteredCatalog(pinned: matchingPinned, presets: presets, families: families)
    }

    var body: some View {
        let catalog = filteredCatalog(query: searchText)
        List {
            if let pinned = catalog.pinned {
                Section {
                    optionRow(pinned.option, previewFont: pinned.previewFont)
                }
            }
            Section {
                ForEach(catalog.presets, id: \.self) { font in
                    optionRow(optionForFont(font), previewFont: font)
                }
                ForEach(catalog.families, id: \.self) { family in
                    let font = FontSetting.custom(family)
                    optionRow(optionForFont(font), previewFont: font)
                }
            }
        }
        .listStyle(.insetGrouped)
        .searchable(text: $searchText, prompt: "Search")
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
    }

    private func optionRow(_ option: Option, previewFont: FontSetting) -> some View {
        let isSelected = (selected == option)
        return Button {
            onSelect(option)
        } label: {
            HStack(spacing: 12) {
                Text(displayName(option))
                    .font(AppearanceTypography.swiftUIFont(
                        for: previewFont,
                        textStyle: .body,
                        weight: previewWeight
                    ))
                    .foregroundStyle(.primary)
                Spacer()
                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(Color.accentColor)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(accessibilityID(option))
    }
}

extension AppearanceFontPickerView where Option == FontSetting {
    static func bodyFont(
        title: String = "Body Font",
        selectedFont: FontSetting,
        installedFamilies: [String] = AppearanceTypography.installedFontFamilies(),
        onSelect: @escaping (FontSetting) -> Void
    ) -> AppearanceFontPickerView<FontSetting> {
        AppearanceFontPickerView(
            title: title,
            selected: selectedFont,
            pinnedOption: nil,
            previewWeight: .regular,
            installedFamilies: installedFamilies,
            optionForFont: { $0 },
            displayName: \.displayName,
            accessibilityID: { "app-font-option-\($0.rawValue)" },
            onSelect: onSelect
        )
    }
}

extension AppearanceFontPickerView where Option == HeadingFontSetting {
    static func headingFont(
        selectedFont: HeadingFontSetting,
        bodyFont: FontSetting,
        installedFamilies: [String] = AppearanceTypography.installedFontFamilies(),
        onSelect: @escaping (HeadingFontSetting) -> Void
    ) -> AppearanceFontPickerView<HeadingFontSetting> {
        AppearanceFontPickerView(
            title: "Heading Font",
            selected: selectedFont,
            pinnedOption: (.sameAsBody, bodyFont),
            previewWeight: .semibold,
            installedFamilies: installedFamilies,
            optionForFont: { .font($0) },
            displayName: \.displayName,
            accessibilityID: { "heading-font-option-\($0.rawValue)" },
            onSelect: onSelect
        )
    }
}
