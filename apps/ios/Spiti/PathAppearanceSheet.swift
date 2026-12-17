import SwiftUI
import UIKit

/// Path Settings sheet opened from `... > Settings` or sidebar context menu `Settings`.
struct PathAppearanceSheet<AdditionalRows: View>: View {
    @ObservedObject var store: WorkspaceStore
    @ObservedObject var sync: WorkspaceSyncCoordinator
    let target: SettingsPathTarget
    let additionalRows: () -> AdditionalRows
    @Environment(\.dismiss) private var dismiss

    init(
        store: WorkspaceStore,
        sync: WorkspaceSyncCoordinator,
        target: SettingsPathTarget,
        @ViewBuilder additionalRows: @escaping () -> AdditionalRows = { EmptyView() }
    ) {
        self.store = store
        self.sync = sync
        self.target = target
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
                            target: target
                        )
                    } label: {
                        HStack(spacing: 12) {
                            SettingsIconBadge(systemImage: "textformat.size", color: .purple, size: 26)
                            Text("Appearance")
                                .foregroundStyle(.primary)
                        }
                    }
                    .accessibilityIdentifier("path-settings-appearance-row")

                    NavigationLink {
                        PathQuickActionsManagerView(
                            store: store,
                            sync: sync,
                            target: target
                        )
                    } label: {
                        HStack(spacing: 12) {
                            SettingsIconBadge(systemImage: "bolt.fill", color: .orange, size: 26)
                            Text("Quick Actions")
                                .foregroundStyle(.primary)
                            Spacer(minLength: 8)
                            let count = store.definedQuickActions(forScopePath: target.scopePath, scope: .everyoneInGroup).count
                            if count > 0 {
                                Text("\(count)")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .accessibilityIdentifier("path-settings-quick-actions-row")

                    if LayeredSettingsResolver.normalizePath(target.scopePath) != "/" {
                        NavigationLink {
                            PathAdvancedContentView(
                                store: store,
                                sync: sync,
                                target: target
                            )
                        } label: {
                            HStack(spacing: 12) {
                                SettingsIconBadge(systemImage: "gearshape.2.fill", color: .gray, size: 26)
                                Text("Advanced")
                                    .foregroundStyle(.primary)
                                Spacer(minLength: 8)
                                if store.isHidden(scopePath: target.scopePath) {
                                    Text("Hidden")
                                        .font(.subheadline)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                        .accessibilityIdentifier("path-settings-advanced-row")
                    }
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
                        Label("Close", systemImage: "xmark")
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

    @State private var errorMessage: String?

    init(
        store: WorkspaceStore,
        sync: WorkspaceSyncCoordinator,
        target: SettingsPathTarget
    ) {
        self.store = store
        self.sync = sync
        self.target = target
    }

    private var canEditShared: Bool {
        if sync.isLinked {
            return sync.canRenameGroup
        }
        return store.folder != nil
    }

    private var resolved: ResolvedAppearance {
        store.resolvedAppearance(forScopePath: target.scopePath)
    }

    private var selectedBodyFont: FontSetting {
        resolved.bodyFont.explicitShared ?? resolved.bodyFont.inheritedForShared
    }

    private var selectedHeadingFont: HeadingFontSetting {
        resolved.headingFont.explicitShared ?? resolved.headingFont.inheritedForShared
    }

    private var selectedFontSize: FontSizeSetting {
        resolved.fontSize.explicitShared ?? resolved.fontSize.inheritedForShared
    }

    private var previewAppearance: AppearanceSettings {
        AppearanceSettings(
            bodyFont: selectedBodyFont,
            headingFont: selectedHeadingFont,
            fontSize: selectedFontSize
        )
    }

    var body: some View {
        List {
            Section {
                NavigationLink {
                    FontPickerView(title: "Body Font", selectedFont: selectedBodyFont) { font in
                        applyFont(font)
                    }
                } label: {
                    LabeledContent("Body Font", value: selectedBodyFont.displayName)
                }
                .disabled(!canEditShared)
                .accessibilityIdentifier("appearance-font-picker")

                NavigationLink {
                    HeadingFontPickerView(
                        selectedFont: selectedHeadingFont,
                        bodyFont: selectedBodyFont
                    ) { headingFont in
                        applyHeadingFont(headingFont)
                    }
                } label: {
                    LabeledContent("Heading Font", value: selectedHeadingFont.displayName)
                }
                .disabled(!canEditShared)
                .accessibilityIdentifier("appearance-heading-font-picker")

                FontSizeMenuRow(selection: Binding(
                    get: { selectedFontSize },
                    set: { applyFontSize($0) }
                ))
                .disabled(!canEditShared)
            }

            AppearancePreviewSection(appearance: previewAppearance)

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
        guard canEditShared else { return }
        errorMessage = nil
        do {
            try sync.setSharedPathFont(font, for: target)
            UISelectionFeedbackGenerator().selectionChanged()
        } catch {
            UINotificationFeedbackGenerator().notificationOccurred(.error)
            errorMessage = "Couldn’t save font."
        }
    }

    private func applyHeadingFont(_ font: HeadingFontSetting) {
        guard canEditShared else { return }
        errorMessage = nil
        do {
            try sync.setSharedPathHeadingFont(font, for: target)
            UISelectionFeedbackGenerator().selectionChanged()
        } catch {
            UINotificationFeedbackGenerator().notificationOccurred(.error)
            errorMessage = "Couldn’t save heading font."
        }
    }

    private func applyFontSize(_ size: FontSizeSetting) {
        guard canEditShared else { return }
        errorMessage = nil
        do {
            try sync.setSharedPathFontSize(size, for: target)
            UISelectionFeedbackGenerator().selectionChanged()
        } catch {
            UINotificationFeedbackGenerator().notificationOccurred(.error)
            errorMessage = "Couldn’t save font size."
        }
    }
}

enum PageSettingsSection: Hashable {
    case general
    case appearance
    case quickActions
    case advanced
}

struct PathAdvancedContentView: View {
    @ObservedObject var store: WorkspaceStore
    @ObservedObject var sync: WorkspaceSyncCoordinator
    let target: SettingsPathTarget

    @State private var errorMessage: String?

    init(
        store: WorkspaceStore,
        sync: WorkspaceSyncCoordinator,
        target: SettingsPathTarget
    ) {
        self.store = store
        self.sync = sync
        self.target = target
    }

    private var normalizedScopePath: String {
        LayeredSettingsResolver.normalizePath(target.scopePath)
    }

    private var isRootPath: Bool {
        normalizedScopePath == "/"
    }

    private var canEditShared: Bool {
        if sync.isLinked {
            return sync.canRenameGroup
        }
        return store.folder != nil
    }

    private var resolved: ResolvedSetting<Bool> {
        store.resolvedHidden(forScopePath: target.scopePath)
    }

    private var selectedHidden: Bool {
        resolved.explicitShared ?? resolved.inheritedForShared
    }

    private var inheritedFromPath: String? {
        guard resolved.explicitShared == nil, resolved.inheritedForShared else { return nil }
        switch resolved.source {
        case .sharedPath(let p), .personalPath(let p):
            return p.caseInsensitiveCompare(normalizedScopePath) == .orderedSame ? nil : p
        case .systemDefault, .appPersonal:
            return nil
        }
    }

    var body: some View {
        List {
            Section {
                Toggle(isOn: Binding(
                    get: { selectedHidden },
                    set: { newValue in
                        guard newValue != selectedHidden else { return }
                        applyHidden(newValue)
                    }
                )) {
                    HStack(spacing: 12) {
                        SettingsIconBadge(
                            systemImage: selectedHidden ? "eye.slash.fill" : "eye",
                            color: .gray,
                            size: 24
                        )
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Hide Path")
                                .foregroundStyle(.primary)
                            if let inherited = inheritedFromPath {
                                Text("Inherited from \(inherited)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                .toggleStyle(.switch)
                .disabled(isRootPath || !canEditShared)
                .accessibilityIdentifier("path-advanced-hidden-toggle")
            } footer: {
                Text("Hides this path and its subpaths from the sidebar, Quick Open, and search unless Show Hidden Paths is enabled.")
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
        .navigationTitle("Advanced")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func applyHidden(_ hidden: Bool) {
        guard !isRootPath, canEditShared else { return }
        errorMessage = nil
        do {
            try sync.setSharedPathHidden(hidden, for: target)
            UISelectionFeedbackGenerator().selectionChanged()
        } catch {
            UINotificationFeedbackGenerator().notificationOccurred(.error)
            errorMessage = "Couldn’t update path visibility."
        }
    }
}

/// System-Settings-style Page Settings modal matching App Settings (`SettingsView`),
/// with General (Changes), Appearance, Quick Actions, and Advanced settings.
struct PageSettingsSheet: View {
    @ObservedObject var store: WorkspaceStore
    @ObservedObject var sync: WorkspaceSyncCoordinator
    let path: String
    let title: String
    let currentDirectory: String
    let onRestoredVersion: () -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var selection: PageSettingsSection? = .general

    private var useSplitLayout: Bool {
        DevicePlatform.isMac || horizontalSizeClass == .regular
    }

    var body: some View {
        Group {
            if useSplitLayout {
                splitBody
            } else {
                compactBody
            }
        }
    }

    private var splitBody: some View {
        NavigationSplitView {
            List(selection: $selection) {
                Section {
                    NavigationLink(value: PageSettingsSection.general) {
                        HStack(spacing: 10) {
                            SettingsIconBadge(systemImage: "gearshape.fill", color: .gray, size: 24)
                            Text("General")
                                .foregroundStyle(Color(.label))
                        }
                    }
                    .accessibilityIdentifier("page-settings-general-row")

                    NavigationLink(value: PageSettingsSection.appearance) {
                        HStack(spacing: 10) {
                            SettingsIconBadge(systemImage: "textformat.size", color: .purple, size: 24)
                            Text("Appearance")
                                .foregroundStyle(Color(.label))
                        }
                    }
                    .accessibilityIdentifier("page-settings-appearance-row")

                    NavigationLink(value: PageSettingsSection.quickActions) {
                        HStack(spacing: 10) {
                            SettingsIconBadge(systemImage: "bolt.fill", color: .orange, size: 24)
                            Text("Quick Actions")
                                .foregroundStyle(Color(.label))
                            Spacer(minLength: 8)
                            let count = quickActionsCount
                            if count > 0 {
                                Text("\(count)")
                                    .font(.subheadline)
                                    .foregroundStyle(Color(.secondaryLabel))
                            }
                        }
                    }
                    .accessibilityIdentifier("page-settings-quick-actions-row")

                    if LayeredSettingsResolver.normalizePath(pathTarget.scopePath) != "/" {
                        NavigationLink(value: PageSettingsSection.advanced) {
                            HStack(spacing: 10) {
                                SettingsIconBadge(systemImage: "gearshape.2.fill", color: .gray, size: 24)
                                Text("Advanced")
                                    .foregroundStyle(Color(.label))
                                Spacer(minLength: 8)
                                if store.isHidden(scopePath: pathTarget.scopePath) {
                                    Text("Hidden")
                                        .font(.subheadline)
                                        .foregroundStyle(Color(.secondaryLabel))
                                }
                            }
                        }
                        .accessibilityIdentifier("page-settings-advanced-row")
                    }
                }
            }
            .listStyle(.sidebar)
            .tint(Color(.secondarySystemFill))
            .toolbar(removing: .sidebarToggle)
            .navigationSplitViewColumnWidth(min: 200, ideal: 220, max: 260)
            .navigationTitle("Page Settings")
            .navigationBarTitleDisplayMode(.inline)
        } detail: {
            NavigationStack {
                detailContent(for: selection ?? .general)
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button {
                                dismiss()
                            } label: {
                                Label("Close", systemImage: "xmark")
                            }
                            .accessibilityLabel("Close")
                            .accessibilityIdentifier("path-settings-close")
                        }
                    }
            }
        }
        .navigationSplitViewStyle(.balanced)
        .frame(minWidth: 640, idealWidth: 740, minHeight: 440, idealHeight: 520)
    }

    private var compactBody: some View {
        NavigationStack {
            List {
                Section {
                    NavigationLink {
                        generalDetail
                    } label: {
                        HStack(spacing: 12) {
                            SettingsIconBadge(systemImage: "gearshape.fill", color: .gray, size: 26)
                            Text("General")
                                .foregroundStyle(.primary)
                        }
                    }
                    .accessibilityIdentifier("page-settings-general-row")

                    NavigationLink {
                        appearanceDetail
                    } label: {
                        HStack(spacing: 12) {
                            SettingsIconBadge(systemImage: "textformat.size", color: .purple, size: 26)
                            Text("Appearance")
                                .foregroundStyle(.primary)
                        }
                    }
                    .accessibilityIdentifier("page-settings-appearance-row")

                    NavigationLink {
                        quickActionsDetail
                    } label: {
                        HStack(spacing: 12) {
                            SettingsIconBadge(systemImage: "bolt.fill", color: .orange, size: 26)
                            Text("Quick Actions")
                                .foregroundStyle(.primary)
                            Spacer(minLength: 8)
                            let count = quickActionsCount
                            if count > 0 {
                                Text("\(count)")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .accessibilityIdentifier("page-settings-quick-actions-row")

                    if LayeredSettingsResolver.normalizePath(pathTarget.scopePath) != "/" {
                        NavigationLink {
                            advancedDetail
                        } label: {
                            HStack(spacing: 12) {
                                SettingsIconBadge(systemImage: "gearshape.2.fill", color: .gray, size: 26)
                                Text("Advanced")
                                    .foregroundStyle(.primary)
                                Spacer(minLength: 8)
                                if store.isHidden(scopePath: pathTarget.scopePath) {
                                    Text("Hidden")
                                        .font(.subheadline)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                        .accessibilityIdentifier("page-settings-advanced-row")
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("Page Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        dismiss()
                    } label: {
                        Label("Close", systemImage: "xmark")
                    }
                    .accessibilityLabel("Close")
                    .accessibilityIdentifier("path-settings-close")
                }
            }
        }
    }

    @ViewBuilder
    private func detailContent(for section: PageSettingsSection) -> some View {
        switch section {
        case .general:
            generalDetail
        case .appearance:
            appearanceDetail
        case .quickActions:
            quickActionsDetail
        case .advanced:
            advancedDetail
        }
    }

    private var pathTarget: SettingsPathTarget {
        LayeredSettingsResolver.target(forNotePath: path, title: title, in: store.index.pathCatalog)
    }

    private var quickActionsCount: Int {
        store.definedQuickActions(forScopePath: pathTarget.scopePath, scope: .everyoneInGroup).count
    }

    private var generalDetail: some View {
        Form {
            if store.exists(path) && store.supportsChangeHistory {
                Section {
                    NavigationLink {
                        NoteChangesView(store: store, path: path, noteTitle: title) { restored in
                            try store.restoreVersion(of: path, markdown: restored)
                            onRestoredVersion()
                            dismiss()
                        }
                    } label: {
                        HStack(spacing: 12) {
                            SettingsIconBadge(systemImage: "clock.arrow.circlepath", color: Color(.secondaryLabel), size: 24)
                            Text("Changes")
                                .foregroundStyle(.primary)
                        }
                    }
                    .accessibilityIdentifier("note-changes")
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("General")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var appearanceDetail: some View {
        PathAppearanceContentView(
            store: store,
            sync: sync,
            target: pathTarget
        )
    }

    private var quickActionsDetail: some View {
        PathQuickActionsManagerView(
            store: store,
            sync: sync,
            target: pathTarget
        )
    }

    private var advancedDetail: some View {
        PathAdvancedContentView(
            store: store,
            sync: sync,
            target: pathTarget
        )
    }
}
