import SwiftUI
import UIKit

/// Unified Path Property Sheet (Settings modal) shared across all path types:
/// notes, views (Kanban, Calendar, Todos, Notes), folders, and plugin mounts.
/// Uses an Apple Settings-style `NavigationSplitView` on Mac/iPad and a `NavigationStack` on iPhone.
/// Host-owned path sections (General/Changes, Appearance, Quick Actions, Advanced/Hide Path) are
/// always composed with view- or plugin-contributed sections via `contributedSections`.
struct PathSettingsSheet: View {
    @ObservedObject var store: WorkspaceStore
    @ObservedObject var sync: WorkspaceSyncCoordinator
    let target: SettingsPathTarget
    let notePath: String?
    let noteTitle: String
    let capabilities: PathCapabilities
    let contributedSections: [PathSettingsSectionItem]
    let onRestoredVersion: (() -> Void)?
    let onOpenPath: ((String) -> Void)?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var selectedSectionID: String?
    @State private var detailNavPath = NavigationPath()
    @State private var compactNavPath = NavigationPath()

    init(
        store: WorkspaceStore,
        sync: WorkspaceSyncCoordinator,
        target: SettingsPathTarget,
        notePath: String? = nil,
        noteTitle: String? = nil,
        capabilities: PathCapabilities? = nil,
        contributedSections: [PathSettingsSectionItem] = [],
        onRestoredVersion: (() -> Void)? = nil,
        onOpenPath: ((String) -> Void)? = nil
    ) {
        self.store = store
        self.sync = sync
        self.target = target
        self.notePath = notePath
        self.noteTitle = noteTitle ?? target.displayTitle
        if let capabilities {
            self.capabilities = capabilities
        } else if let notePath {
            let resolvedTarget = PathActionPolicy.target(for: notePath, in: store)
            self.capabilities = PathActionPolicy.capabilities(for: resolvedTarget, in: store)
        } else {
            var caps: PathCapabilities = [.settings]
            if LayeredSettingsResolver.normalizePath(target.scopePath) != "/" {
                caps.insert(.hide)
            }
            self.capabilities = caps
        }
        self.contributedSections = contributedSections
        self.onRestoredVersion = onRestoredVersion
        self.onOpenPath = onOpenPath
    }

    private var usesSplitLayout: Bool {
        DevicePlatform.isMac || horizontalSizeClass == .regular
    }

    private var quickActionsCount: Int {
        store.definedQuickActions(forScopePath: target.scopePath, scope: .everyoneInGroup).count
    }

    private var showsTitleProperties: Bool {
        let hasRule = LayeredSettingsResolver.folderTitleProperties(
            at: target.scopePath, rules: store.folderTitleRules, inherited: false
        ) != nil
        return target.isDirectory || hasRule || store.pathCatalog.hasDescendant(of: target.scopePath)
    }

    private var showsGeneralSection: Bool {
        let history = notePath.map { store.exists($0) && store.supportsChangeHistory } ?? false
        let archive = capabilities.contains(.archive) && notePath != nil
        let pin = capabilities.contains(.pin) && notePath != nil
        let delete = capabilities.contains(.delete) && notePath != nil
        return history || archive || pin || delete || showsTitleProperties
    }

    private var showsAdvancedSection: Bool {
        capabilities.contains(.hide) && LayeredSettingsResolver.normalizePath(target.scopePath) != "/"
    }

    private var hostSections: [PathSettingsSectionItem] {
        var sections: [PathSettingsSectionItem] = []
        if showsGeneralSection, let notePath {
            sections.append(
                PathSettingsSectionItem(
                    id: "general",
                    title: "General",
                    systemImage: "gearshape.fill",
                    iconColor: .gray,
                    accessibilityIdentifier: "path-settings-general-row"
                ) {
                    PathGeneralChangesContentView(
                        store: store,
                        sync: sync,
                        target: target,
                        notePath: notePath,
                        title: noteTitle,
                        capabilities: capabilities,
                        showsTitleProperties: showsTitleProperties,
                        onRestoredVersion: {
                            onRestoredVersion?()
                            dismiss()
                        },
                        onOpenPath: onOpenPath
                    )
                }
            )
        }
        sections.append(
            PathSettingsSectionItem(
                id: "appearance",
                title: "Appearance",
                systemImage: "textformat.size",
                iconColor: .purple,
                accessibilityIdentifier: "path-settings-appearance-row"
            ) {
                PathAppearanceContentView(store: store, sync: sync, target: target)
            }
        )
        sections.append(
            PathSettingsSectionItem(
                id: "quick-actions",
                title: "Quick Actions",
                systemImage: "bolt.fill",
                iconColor: .orange,
                badgeText: quickActionsCount > 0 ? "\(quickActionsCount)" : nil,
                accessibilityIdentifier: "path-settings-quick-actions-row"
            ) {
                PathQuickActionsManagerView(store: store, sync: sync, target: target)
            }
        )
        if showsAdvancedSection {
            sections.append(
                PathSettingsSectionItem(
                    id: "advanced",
                    title: "Advanced",
                    systemImage: "gearshape.2.fill",
                    iconColor: .gray,
                    badgeText: store.isHidden(scopePath: target.scopePath) ? "Hidden" : nil,
                    accessibilityIdentifier: "path-settings-advanced-row"
                ) {
                    PathAdvancedContentView(store: store, sync: sync, target: target)
                }
            )
        }
        return sections
    }

    private var allSections: [PathSettingsSectionItem] {
        contributedSections + hostSections
    }

    private var activeSection: PathSettingsSectionItem? {
        if let selectedSectionID,
           let match = allSections.first(where: { $0.id == selectedSectionID }) {
            return match
        }
        return allSections.first
    }

    var body: some View {
        #if DEBUG && targetEnvironment(simulator)
        let _ = IdleRenderReview.record("page-settings")
        #endif
        let validIDs = allSections.map(\.id)
        Group {
            if usesSplitLayout {
                splitBody
            } else {
                compactBody
            }
        }
        .onAppear {
            if selectedSectionID == nil || !validIDs.contains(selectedSectionID ?? "") {
                selectedSectionID = validIDs.first
            }
        }
        .onChange(of: validIDs) { _, updatedIDs in
            if let current = selectedSectionID, !updatedIDs.contains(current) {
                selectedSectionID = updatedIDs.first
            }
        }
    }

    // MARK: - Mac & iPad Split (Apple Settings Style)

    private var splitBody: some View {
        NavigationSplitView {
            List(selection: $selectedSectionID) {
                if !contributedSections.isEmpty {
                    Section {
                        ForEach(contributedSections) { section in
                            NavigationLink(value: section.id) {
                                sidebarRowLabel(for: section, badgeSize: 24)
                            }
                            .accessibilityIdentifier(section.accessibilityIdentifier)
                        }
                    }
                }
                Section {
                    ForEach(hostSections) { section in
                        NavigationLink(value: section.id) {
                            sidebarRowLabel(for: section, badgeSize: 24)
                        }
                        .accessibilityIdentifier(section.accessibilityIdentifier)
                    }
                }
            }
            .listStyle(.sidebar)
            .tint(Color(.secondarySystemFill))
            .toolbar(removing: .sidebarToggle)
            .navigationSplitViewColumnWidth(min: 210, ideal: 230, max: 270)
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
        } detail: {
            NavigationStack(path: $detailNavPath) {
                Group {
                    if let activeSection {
                        activeSection.content($detailNavPath)
                            .id(activeSection.id)
                    } else {
                        ContentUnavailableView("No Settings", systemImage: "gearshape")
                    }
                }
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
        .onChange(of: selectedSectionID) { _, _ in
            detailNavPath = NavigationPath()
        }
    }

    // MARK: - Compact iPhone Stack

    private var compactBody: some View {
        NavigationStack(path: $compactNavPath) {
            List {
                if !contributedSections.isEmpty {
                    Section {
                        ForEach(contributedSections) { section in
                            NavigationLink(value: section.id) {
                                compactRowLabel(for: section)
                            }
                            .accessibilityIdentifier(section.accessibilityIdentifier)
                        }
                    }
                }
                Section {
                    ForEach(hostSections) { section in
                        NavigationLink(value: section.id) {
                            compactRowLabel(for: section)
                        }
                        .accessibilityIdentifier(section.accessibilityIdentifier)
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationDestination(for: String.self) { sectionID in
                if let section = allSections.first(where: { $0.id == sectionID }) {
                    section.content($compactNavPath)
                        .id(section.id)
                } else {
                    ContentUnavailableView("No Settings", systemImage: "gearshape")
                }
            }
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

    private func sidebarRowLabel(for section: PathSettingsSectionItem, badgeSize: CGFloat) -> some View {
        HStack(spacing: 10) {
            SettingsIconBadge(systemImage: section.systemImage, color: section.iconColor, size: badgeSize)
            Text(section.title)
                .foregroundStyle(Color(.label))
            Spacer(minLength: 8)
            if let badge = section.badgeText, !badge.isEmpty {
                Text(badge)
                    .font(.subheadline)
                    .foregroundStyle(Color(.secondaryLabel))
            }
        }
    }

    private func compactRowLabel(for section: PathSettingsSectionItem) -> some View {
        HStack(spacing: 12) {
            SettingsIconBadge(systemImage: section.systemImage, color: section.iconColor, size: 26)
            Text(section.title)
                .foregroundStyle(.primary)
            Spacer(minLength: 8)
            if let badge = section.badgeText, !badge.isEmpty {
                Text(badge)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

/// Host General section: changes, pin, archive, subtitle keys, and delete.
private struct PathGeneralChangesContentView: View {
    @ObservedObject var store: WorkspaceStore
    @ObservedObject var sync: WorkspaceSyncCoordinator
    let target: SettingsPathTarget
    let notePath: String?
    let title: String
    let capabilities: PathCapabilities
    let showsTitleProperties: Bool
    let onRestoredVersion: () -> Void
    let onOpenPath: ((String) -> Void)?

    @Environment(\.dismiss) private var dismiss
    @State private var failure: String?
    @State private var confirmDelete = false

    var body: some View {
        Form {
            if let notePath, store.exists(notePath), store.supportsChangeHistory {
                Section {
                    NavigationLink {
                        NoteChangesView(store: store, path: notePath, noteTitle: title) { restored in
                            try store.restoreVersion(of: notePath, markdown: restored)
                            onRestoredVersion()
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
            if let notePath, capabilities.contains(.pin) || capabilities.contains(.archive) {
                Section {
                    if capabilities.contains(.pin) {
                        Toggle("Pinned", isOn: Binding(
                            get: { store.isPinned(path: notePath) },
                            set: { setPinned($0, path: notePath) }
                        ))
                        .toggleStyle(.switch)
                        .accessibilityIdentifier("note-pin-action")
                    }
                    if capabilities.contains(.archive) {
                        Toggle("Archived", isOn: Binding(
                            get: { store.isDirectlyArchived(path: notePath) },
                            set: { setArchived($0, path: notePath) }
                        ))
                        .toggleStyle(.switch)
                        .accessibilityIdentifier("note-archive-action")
                        if let ancestor = store.archivedAncestorPath(for: notePath) {
                            Button("Show archived parent") {
                                onOpenPath?(ancestor)
                            }
                            .accessibilityIdentifier("note-open-archived-parent-action")
                        }
                    }
                }
            }
            if showsTitleProperties {
                Section {
                    FolderTitleKeysEditor(store: store, sync: sync, target: target)
                } header: {
                    Text("Subtitle")
                } footer: {
                    Text("Keys included in the subtitle for notes in this folder.")
                }
            }
            if let notePath, capabilities.contains(.delete) {
                Section {
                    Button("Delete", role: .destructive) {
                        confirmDelete = true
                    }
                    .accessibilityIdentifier("note-delete-action")
                }
            }
        }
        .formStyle(.grouped)
        .confirmationDialog(
            "Delete this note?",
            isPresented: $confirmDelete,
            titleVisibility: .visible
        ) {
            Button("Delete Note", role: .destructive) {
                if let notePath {
                    deleteNote(notePath)
                }
            }
        } message: {
            Text("Linked notes will stay in the workspace.")
        }
        .navigationTitle("General")
        .navigationBarTitleDisplayMode(.inline)
        .alert("Couldn't update", isPresented: Binding(
            get: { failure != nil },
            set: { if !$0 { failure = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(failure ?? "")
        }
    }

    private func setPinned(_ pinned: Bool, path: String) {
        let shellTarget = PathActionPolicy.target(for: path, in: store)
        guard PathActionPolicy.authorize(.pin, for: shellTarget, in: store) else { return }
        do {
            try sync.setPinned(pinned, path: path)
        } catch {
            failure = error.localizedDescription
        }
    }

    private func deleteNote(_ path: String) {
        let shellTarget = PathActionPolicy.target(for: path, in: store)
        guard PathActionPolicy.authorize(.delete, for: shellTarget, in: store) else { return }
        do {
            try store.softDelete(path)
            dismiss()
        } catch {
            failure = error.localizedDescription
        }
    }

    private func setArchived(_ archived: Bool, path: String) {
        let shellTarget = PathActionPolicy.target(for: path, in: store)
        guard PathActionPolicy.authorize(.archive, for: shellTarget, in: store) else { return }
        do {
            try sync.setArchived(archived, path: path)
        } catch {
            failure = error.localizedDescription
        }
    }
}

extension PathSettingsSectionItem {
    /// Sidebar Sort / Collapse / Show Archived section contributed only for folder targets.
    /// Returns `nil` for leaf notes so per-folder sidebar sort controls never appear on leaf note settings.
    @MainActor
    static func folderSidebarSortSection(
        store: WorkspaceStore,
        sync: WorkspaceSyncCoordinator,
        target: SettingsPathTarget
    ) -> PathSettingsSectionItem? {
        guard target.isDirectory else { return nil }
        return PathSettingsSectionItem(
            id: "sort",
            title: "Sort",
            systemImage: "arrow.up.arrow.down",
            iconColor: .indigo,
            badgeText: store.folderSort(forScopePath: target.scopePath).shortSummary,
            accessibilityIdentifier: "path-settings-sort-row"
        ) {
            PathSortContentView(store: store, sync: sync, target: target)
        }
    }

    /// Settings contributed by Markdown notes and folders.
    @MainActor
    static func noteSections(
        store: WorkspaceStore,
        sync: WorkspaceSyncCoordinator,
        target: SettingsPathTarget
    ) -> [PathSettingsSectionItem] {
        return [folderSidebarSortSection(store: store, sync: sync, target: target)].compactMap { $0 }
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



/// Subtle icon-only dropdown button hinting at the current folder sort and archived visibility.
struct FolderSortMenuButton: View {
    let sort: SortSpec
    var collapseWindow: FolderCollapseWindow = .default
    let showArchived: Bool
    var propertyOptions: [CustomSortKeyOption] = []
    let onSelectSort: (SortSpec) -> Void
    var onSelectCollapseWindow: ((FolderCollapseWindow) -> Void)? = nil
    let onToggleShowArchived: () -> Void

    var body: some View {
        Menu {
            Section("Sort By") {
                ForEach(SortKey.standardFolderKeys) { key in
                    Button {
                        if sort.primary.key == key && !sort.isCompound {
                            onSelectSort(SortSpec(key: key, direction: sort.direction.toggled))
                        } else {
                            onSelectSort(SortSpec(key: key, direction: key.defaultDirection))
                        }
                    } label: {
                        if sort.primary.key == key && !sort.isCompound {
                            Label(key.folderDisplayName, systemImage: "checkmark")
                        } else {
                            Text(key.folderDisplayName)
                        }
                    }
                }
            }

            Section("Order") {
                ForEach(SortDirection.allCases) { direction in
                    Button {
                        var updated = sort
                        updated.direction = direction
                        onSelectSort(updated)
                    } label: {
                        if sort.direction == direction {
                            Label(sort.primary.key.directionDisplayName(direction), systemImage: "checkmark")
                        } else {
                            Text(sort.primary.key.directionDisplayName(direction))
                        }
                    }
                }
            }

            CustomSortSubmenu(
                currentSort: sort,
                standardKeys: SortKey.standardFolderKeys,
                propertyOptions: propertyOptions,
                onSelectSort: onSelectSort
            )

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
                Image(systemName: sort.primary.key.systemImage)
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

/// Per-folder sort and archived visibility settings view contributed to `PathSettingsSheet`.
struct PathSortContentView: View {
    @ObservedObject var store: WorkspaceStore
    @ObservedObject var sync: WorkspaceSyncCoordinator
    let target: SettingsPathTarget

    @State private var errorMessage: String?

    private var currentSort: SortSpec {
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
                ForEach(SortKey.standardFolderKeys) { key in
                    Button {
                        let nextDirection = (currentSort.primary.key == key) ? currentSort.direction : key.defaultDirection
                        applySort(SortSpec(key: key, direction: nextDirection))
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: key.systemImage)
                                .foregroundStyle(.secondary)
                                .frame(width: 20)
                            Text(key.folderDisplayName)
                                .foregroundStyle(.primary)
                            Spacer(minLength: 8)
                            if currentSort.primary.key == key && !currentSort.isCompound {
                                Image(systemName: "checkmark")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.tint)
                            }
                        }
                    }
                    .accessibilityIdentifier("path-sort-field-\(key.wireKey)")
                }

                CustomSortSubmenu(
                    currentSort: currentSort,
                    standardKeys: SortKey.standardFolderKeys,
                    propertyOptions: store.availableCustomSortOptions,
                    onSelectSort: applySort
                )
            } header: {
                Text("Sort By")
            } footer: {
                Text("Sets the order of this folder's items in the sidebar.")
            }

            Section("Order") {
                ForEach(SortDirection.allCases) { direction in
                    Button {
                        var updated = currentSort
                        updated.direction = direction
                        applySort(updated)
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: direction.systemImage)
                                .foregroundStyle(.secondary)
                                .frame(width: 20)
                            Text(currentSort.primary.key.directionDisplayName(direction))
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
                Text("When a folder has more than 5 items, hides inactive items in the sidebar behind a subtle expand row.")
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
                Text("Temporarily reveals archived items in this folder's sidebar.")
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

    private func applySort(_ sort: SortSpec) {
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
