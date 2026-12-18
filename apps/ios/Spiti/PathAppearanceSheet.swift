import SwiftUI
import UIKit

private enum PathSettingsSection: Hashable {
    case sort
    case appearance
    case quickActions
    case advanced
}

/// Path Settings sheet opened from `... > Settings` or sidebar context menu `Settings`.
/// Uses an Apple Settings-style `NavigationSplitView` on Mac/iPad and a `NavigationStack` on iPhone.
struct PathAppearanceSheet<AdditionalRows: View>: View {
    @ObservedObject var store: WorkspaceStore
    @ObservedObject var sync: WorkspaceSyncCoordinator
    let target: SettingsPathTarget
    let additionalRows: () -> AdditionalRows
    @Environment(\.dismiss) private var dismiss
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var selection: PathSettingsSection? = .sort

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

    private var usesSplitLayout: Bool {
        DevicePlatform.isMac || horizontalSizeClass == .regular
    }

    private var showsAdvancedSection: Bool {
        LayeredSettingsResolver.normalizePath(target.scopePath) != "/"
    }

    private var quickActionsCount: Int {
        store.definedQuickActions(forScopePath: target.scopePath, scope: .everyoneInGroup).count
    }

    var body: some View {
        Group {
            if usesSplitLayout {
                splitBody
            } else {
                compactBody
            }
        }
    }

    // MARK: - Mac & iPad Split (Apple Settings Style)

    private var splitBody: some View {
        NavigationSplitView {
            List(selection: $selection) {
                Section {
                    NavigationLink(value: PathSettingsSection.sort) {
                        HStack(spacing: 10) {
                            SettingsIconBadge(systemImage: "arrow.up.arrow.down", color: .indigo, size: 24)
                            Text("Sort")
                                .foregroundStyle(Color(.label))
                            Spacer(minLength: 8)
                            Text(store.folderSort(forScopePath: target.scopePath).shortSummary)
                                .font(.subheadline)
                                .foregroundStyle(Color(.secondaryLabel))
                        }
                    }
                    .accessibilityIdentifier("path-settings-sort-row")

                    NavigationLink(value: PathSettingsSection.appearance) {
                        HStack(spacing: 10) {
                            SettingsIconBadge(systemImage: "textformat.size", color: .purple, size: 24)
                            Text("Appearance")
                                .foregroundStyle(Color(.label))
                        }
                    }
                    .accessibilityIdentifier("path-settings-appearance-row")

                    NavigationLink(value: PathSettingsSection.quickActions) {
                        HStack(spacing: 10) {
                            SettingsIconBadge(systemImage: "bolt.fill", color: .orange, size: 24)
                            Text("Quick Actions")
                                .foregroundStyle(Color(.label))
                            Spacer(minLength: 8)
                            if quickActionsCount > 0 {
                                Text("\(quickActionsCount)")
                                    .font(.subheadline)
                                    .foregroundStyle(Color(.secondaryLabel))
                            }
                        }
                    }
                    .accessibilityIdentifier("path-settings-quick-actions-row")

                    if showsAdvancedSection {
                        NavigationLink(value: PathSettingsSection.advanced) {
                            HStack(spacing: 10) {
                                SettingsIconBadge(systemImage: "gearshape.2.fill", color: .gray, size: 24)
                                Text("Advanced")
                                    .foregroundStyle(Color(.label))
                                Spacer(minLength: 8)
                                if store.isHidden(scopePath: target.scopePath) {
                                    Text("Hidden")
                                        .font(.subheadline)
                                        .foregroundStyle(Color(.secondaryLabel))
                                }
                            }
                        }
                        .accessibilityIdentifier("path-settings-advanced-row")
                    }

                    additionalRows()
                }
            }
            .listStyle(.sidebar)
            .tint(Color(.secondarySystemFill))
            .toolbar(removing: .sidebarToggle)
            .navigationSplitViewColumnWidth(min: 210, ideal: 230, max: 270)
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
        } detail: {
            NavigationStack {
                splitDetailContent(for: selection ?? .sort)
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
        .frame(minWidth: 740, idealWidth: 820, minHeight: 540, idealHeight: 680)
        .presentationSizing(.fitted)
    }

    @ViewBuilder
    private func splitDetailContent(for section: PathSettingsSection) -> some View {
        switch section {
        case .sort:
            PathSortContentView(store: store, sync: sync, target: target)
        case .appearance:
            PathAppearanceContentView(store: store, sync: sync, target: target)
        case .quickActions:
            PathQuickActionsManagerView(store: store, sync: sync, target: target)
        case .advanced:
            if showsAdvancedSection {
                PathAdvancedContentView(store: store, sync: sync, target: target)
            } else {
                PathSortContentView(store: store, sync: sync, target: target)
            }
        }
    }

    // MARK: - Compact iPhone Stack

    private var compactBody: some View {
        NavigationStack {
            List {
                Section {
                    NavigationLink {
                        PathSortContentView(
                            store: store,
                            sync: sync,
                            target: target
                        )
                    } label: {
                        HStack(spacing: 12) {
                            SettingsIconBadge(systemImage: "arrow.up.arrow.down", color: .indigo, size: 26)
                            Text("Sort")
                                .foregroundStyle(.primary)
                            Spacer(minLength: 8)
                            Text(store.folderSort(forScopePath: target.scopePath).shortSummary)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .accessibilityIdentifier("path-settings-sort-row")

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
                            if quickActionsCount > 0 {
                                Text("\(quickActionsCount)")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .accessibilityIdentifier("path-settings-quick-actions-row")

                    if showsAdvancedSection {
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
    case sort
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
                Text("Hides this path and its subpaths from the sidebar, Launcher, and search unless Show Hidden Paths is enabled.")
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

                    NavigationLink(value: PageSettingsSection.sort) {
                        HStack(spacing: 10) {
                            SettingsIconBadge(systemImage: "arrow.up.arrow.down", color: .indigo, size: 24)
                            Text("Sort")
                                .foregroundStyle(Color(.label))
                            Spacer(minLength: 8)
                            Text(store.folderSort(forScopePath: pathTarget.scopePath).shortSummary)
                                .font(.subheadline)
                                .foregroundStyle(Color(.secondaryLabel))
                        }
                    }
                    .accessibilityIdentifier("page-settings-sort-row")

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
        .frame(minWidth: 740, idealWidth: 820, minHeight: 540, idealHeight: 680)
        .presentationSizing(.fitted)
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
                        sortDetail
                    } label: {
                        HStack(spacing: 12) {
                            SettingsIconBadge(systemImage: "arrow.up.arrow.down", color: .indigo, size: 26)
                            Text("Sort")
                                .foregroundStyle(.primary)
                            Spacer(minLength: 8)
                            Text(store.folderSort(forScopePath: pathTarget.scopePath).shortSummary)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .accessibilityIdentifier("page-settings-sort-row")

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
        case .sort:
            sortDetail
        case .appearance:
            appearanceDetail
        case .quickActions:
            quickActionsDetail
        case .advanced:
            advancedDetail
        }
    }

    private var pathTarget: SettingsPathTarget {
        LayeredSettingsResolver.target(forNotePath: path, title: title, in: store.pathCatalog)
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

    private var sortDetail: some View {
        PathSortContentView(
            store: store,
            sync: sync,
            target: pathTarget
        )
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

/// Subtle icon-only dropdown button hinting at the current folder sort and archived visibility.
struct FolderSortMenuButton: View {
    let sort: FolderSortSetting
    var collapseWindow: FolderCollapseWindow = .default
    let showArchived: Bool
    let onSelectSort: (FolderSortSetting) -> Void
    var onSelectCollapseWindow: ((FolderCollapseWindow) -> Void)? = nil
    let onToggleShowArchived: () -> Void

    var body: some View {
        Menu {
            Section("Sort By") {
                ForEach(FolderSortField.allCases) { field in
                    Button {
                        if sort.field == field {
                            let toggled: FolderSortDirection = sort.direction == .ascending ? .descending : .ascending
                            onSelectSort(FolderSortSetting(field: field, direction: toggled))
                        } else {
                            onSelectSort(FolderSortSetting(field: field, direction: field.defaultDirection))
                        }
                    } label: {
                        if sort.field == field {
                            Label(field.displayName, systemImage: "checkmark")
                        } else {
                            Text(field.displayName)
                        }
                    }
                }
            }

            Section("Order") {
                ForEach(FolderSortDirection.allCases) { direction in
                    Button {
                        onSelectSort(FolderSortSetting(field: sort.field, direction: direction))
                    } label: {
                        if sort.direction == direction {
                            Label(sort.field.directionDisplayName(direction), systemImage: "checkmark")
                        } else {
                            Text(sort.field.directionDisplayName(direction))
                        }
                    }
                }
            }

            if let onSelectCollapseWindow {
                Menu("Collapse Inactive") {
                    ForEach(FolderCollapseWindow.allCases) { window in
                        Button {
                            onSelectCollapseWindow(window)
                        } label: {
                            if collapseWindow == window {
                                Label(window.displayName, systemImage: "checkmark")
                            } else {
                                Text(window.displayName)
                            }
                        }
                    }
                }
            }

            Divider()

            Button {
                onToggleShowArchived()
            } label: {
                if showArchived {
                    Label("Archived", systemImage: "checkmark")
                } else {
                    Text("Archived")
                }
            }
        } label: {
            HStack(spacing: 2) {
                Image(systemName: sort.field.systemImage)
                    .font(.system(size: 11, weight: .regular))
                Image(systemName: sort.direction.systemImage)
                    .font(.system(size: 9, weight: .medium))
                if showArchived {
                    Image(systemName: "archivebox")
                        .font(.system(size: 10, weight: .regular))
                        .padding(.leading, 2)
                }
            }
            .foregroundStyle(showArchived ? Color.secondary : Color(.tertiaryLabel))
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(showArchived ? "Sort: \(sort.accessibilityDescription), showing archived" : "Sort: \(sort.accessibilityDescription)")
        .accessibilityIdentifier("folder-sort-menu")
    }
}

/// Per-folder sort and archived visibility settings view (shared by `PathAppearanceSheet` and `PageSettingsSheet`).
struct PathSortContentView: View {
    @ObservedObject var store: WorkspaceStore
    @ObservedObject var sync: WorkspaceSyncCoordinator
    let target: SettingsPathTarget

    @State private var errorMessage: String?

    private var currentSort: FolderSortSetting {
        store.folderSort(forScopePath: target.scopePath)
    }

    private var currentCollapseWindow: FolderCollapseWindow {
        store.folderCollapseWindow(forScopePath: target.scopePath)
    }

    private var showArchived: Bool {
        store.isShowingArchived(forScopePath: target.scopePath)
    }

    private var canEditShared: Bool {
        if sync.isLinked {
            return sync.canRenameGroup
        }
        return store.folder != nil
    }

    var body: some View {
        List {
            Section {
                ForEach(FolderSortField.allCases) { field in
                    Button {
                        let nextDirection = (currentSort.field == field) ? currentSort.direction : field.defaultDirection
                        applySort(FolderSortSetting(field: field, direction: nextDirection))
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: field.systemImage)
                                .foregroundStyle(.secondary)
                                .frame(width: 20)
                            Text(field.displayName)
                                .foregroundStyle(.primary)
                            Spacer(minLength: 8)
                            if currentSort.field == field {
                                Image(systemName: "checkmark")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.tint)
                            }
                        }
                    }
                    .accessibilityIdentifier("path-sort-field-\(field.rawValue)")
                }
            } header: {
                Text("Sort By")
            } footer: {
                Text("Keeps this folder's sidebar items and link list in the same order.")
            }

            Section("Order") {
                ForEach(FolderSortDirection.allCases) { direction in
                    Button {
                        applySort(FolderSortSetting(field: currentSort.field, direction: direction))
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: direction.systemImage)
                                .foregroundStyle(.secondary)
                                .frame(width: 20)
                            Text(currentSort.field.directionDisplayName(direction))
                                .foregroundStyle(.primary)
                            Spacer(minLength: 8)
                            if currentSort.direction == direction {
                                Image(systemName: "checkmark")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.tint)
                            }
                        }
                    }
                    .accessibilityIdentifier("path-sort-direction-\(direction.rawValue)")
                }
            }

            Section {
                ForEach(FolderCollapseWindow.allCases) { window in
                    Button {
                        applyCollapseWindow(window)
                    } label: {
                        HStack(spacing: 12) {
                            Text(window.displayName)
                                .foregroundStyle(.primary)
                            Spacer(minLength: 8)
                            if currentCollapseWindow == window {
                                Image(systemName: "checkmark")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.tint)
                            }
                        }
                    }
                    .accessibilityIdentifier("path-sort-collapse-\(window.rawValue)")
                }
            } header: {
                Text("Collapse Inactive")
            } footer: {
                Text("When a folder has more than 5 items, hides inactive items in the sidebar and link list behind a subtle expand row.")
            }

            Section {
                Toggle(isOn: Binding(
                    get: { showArchived },
                    set: { newValue in
                        store.setShowArchived(newValue, forScopePath: target.scopePath)
                    }
                )) {
                    HStack(spacing: 12) {
                        SettingsIconBadge(systemImage: "archivebox.fill", color: .gray, size: 24)
                        Text("Show Archived")
                            .foregroundStyle(.primary)
                    }
                }
                .toggleStyle(.switch)
                .accessibilityIdentifier("path-sort-show-archived-toggle")
            } footer: {
                Text("Temporarily reveals archived items in this folder's sidebar and link list.")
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
        .navigationTitle("Sort")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func applySort(_ sort: FolderSortSetting) {
        guard sort != currentSort else { return }
        errorMessage = nil
        do {
            if canEditShared {
                try sync.setSharedPathFolderSort(sort, for: target)
            } else {
                try store.setPersonalPathFolderSort(sort, forScopePath: target.scopePath)
            }
            UISelectionFeedbackGenerator().selectionChanged()
        } catch {
            UINotificationFeedbackGenerator().notificationOccurred(.error)
            errorMessage = "Couldn’t update folder sort."
        }
    }

    private func applyCollapseWindow(_ window: FolderCollapseWindow) {
        guard window != currentCollapseWindow else { return }
        errorMessage = nil
        do {
            if canEditShared {
                try sync.setSharedPathFolderCollapseWindow(window, for: target)
            } else {
                try store.setPersonalPathFolderCollapseWindow(window, forScopePath: target.scopePath)
            }
            UISelectionFeedbackGenerator().selectionChanged()
        } catch {
            UINotificationFeedbackGenerator().notificationOccurred(.error)
            errorMessage = "Couldn’t update collapse setting."
        }
    }
}
