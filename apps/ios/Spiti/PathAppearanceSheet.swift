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
                                target: target,
                                defaultScope: defaultScope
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

enum PageSettingsSection: Hashable {
    case general
    case appearance
    case views
    case quickActions
    case advanced
}

struct PathAdvancedContentView: View {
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

    private var scope: SettingsWriteScope {
        (onlyForMe || !canEditShared) ? .onlyForMe : .everyoneInGroup
    }

    private var resolved: ResolvedSetting<Bool> {
        store.resolvedHidden(forScopePath: target.scopePath)
    }

    private var selectedHiddenForScope: Bool {
        switch scope {
        case .everyoneInGroup:
            return resolved.explicitShared ?? resolved.inheritedForShared
        case .onlyForMe:
            return resolved.explicitPersonal ?? resolved.inheritedForPersonal
        }
    }

    private var inheritedFromPath: String? {
        switch scope {
        case .everyoneInGroup:
            guard resolved.explicitShared == nil, resolved.inheritedForShared else { return nil }
        case .onlyForMe:
            guard resolved.explicitPersonal == nil, resolved.inheritedForPersonal else { return nil }
        }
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
                    get: { selectedHiddenForScope },
                    set: { newValue in
                        guard newValue != selectedHiddenForScope else { return }
                        applyHidden(newValue)
                    }
                )) {
                    HStack(spacing: 12) {
                        SettingsIconBadge(
                            systemImage: selectedHiddenForScope ? "eye.slash.fill" : "eye",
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
                .disabled(isRootPath)
                .accessibilityIdentifier("path-advanced-hidden-toggle")
            } footer: {
                Text("Hides this path and its subpaths from the sidebar, Quick Open, and search unless Show Hidden Paths is enabled.")
            }

            if canEditShared && !isRootPath {
                Section {
                    Toggle("Change only for me", isOn: $onlyForMe)
                        .toggleStyle(.switch)
                        .accessibilityIdentifier("path-advanced-scope-toggle")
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
        .navigationTitle("Advanced")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func applyHidden(_ hidden: Bool) {
        guard !isRootPath else { return }
        errorMessage = nil
        do {
            switch scope {
            case .onlyForMe:
                try store.setPersonalPathHidden(hidden, forScopePath: target.scopePath)
            case .everyoneInGroup:
                try sync.setSharedPathHidden(hidden, for: target)
            }
            UISelectionFeedbackGenerator().selectionChanged()
        } catch {
            UINotificationFeedbackGenerator().notificationOccurred(.error)
            errorMessage = "Couldn’t update path visibility."
        }
    }
}

/// System-Settings-style Page Settings modal matching App Settings (`SettingsView`),
/// with General (Lock switch + Changes), Appearance, and Views CRUD.
struct PageSettingsSheet: View {
    @ObservedObject var store: WorkspaceStore
    @ObservedObject var sync: WorkspaceSyncCoordinator
    let path: String
    let title: String
    let currentDirectory: String
    let onToggleLock: () -> Void
    let onSaveAttachedViews: ([AttachedViewSpec]) throws -> Void
    let onRestoredVersion: () -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var selection: PageSettingsSection? = .general
    @State private var viewsErrorMessage: String?

    private var useSplitLayout: Bool {
        DevicePlatform.isMac || horizontalSizeClass == .regular
    }

    private var document: NoteDocument {
        NoteDocument(store.text(for: path))
    }

    var body: some View {
        Group {
            if useSplitLayout {
                splitBody
            } else {
                compactBody
            }
        }
        .alert("Couldn’t update views", isPresented: Binding(
            get: { viewsErrorMessage != nil },
            set: { if !$0 { viewsErrorMessage = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(viewsErrorMessage ?? "")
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

                    NavigationLink(value: PageSettingsSection.views) {
                        HStack(spacing: 10) {
                            SettingsIconBadge(systemImage: "rectangle.stack.fill", color: .indigo, size: 24)
                            Text("Views")
                                .foregroundStyle(Color(.label))
                            Spacer(minLength: 8)
                            let count = document.attachedViews.count
                            if count > 0 {
                                Text("\(count)")
                                    .font(.subheadline)
                                    .foregroundStyle(Color(.secondaryLabel))
                            }
                        }
                    }
                    .accessibilityIdentifier("page-settings-views-row")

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
                                Image(systemName: "xmark")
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
                        viewsDetail
                    } label: {
                        HStack(spacing: 12) {
                            SettingsIconBadge(systemImage: "rectangle.stack.fill", color: .indigo, size: 26)
                            Text("Views")
                                .foregroundStyle(.primary)
                            Spacer(minLength: 8)
                            let count = document.attachedViews.count
                            if count > 0 {
                                Text("\(count)")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .accessibilityIdentifier("page-settings-views-row")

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
                        Image(systemName: "xmark")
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
        case .views:
            viewsDetail
        case .quickActions:
            quickActionsDetail
        case .advanced:
            advancedDetail
        }
    }

    private var pathTarget: SettingsPathTarget {
        LayeredSettingsResolver.target(forNotePath: path, title: title)
    }

    private var quickActionsCount: Int {
        store.definedQuickActions(forScopePath: pathTarget.scopePath, scope: .everyoneInGroup).count
    }

    private var generalDetail: some View {
        let doc = document
        let canToggleLock = doc.canBeUnlocked(by: store.roster, displayName: store.displayName)
        return Form {
            Section {
                Toggle(isOn: Binding(
                    get: { doc.isLocked },
                    set: { newValue in
                        guard newValue != doc.isLocked else { return }
                        onToggleLock()
                    }
                )) {
                    HStack(spacing: 12) {
                        SettingsIconBadge(systemImage: doc.isLocked ? "lock.fill" : "lock.open.fill", color: .orange, size: 24)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Lock Page")
                                .foregroundStyle(.primary)
                            if doc.isLocked, let lockedBy = doc.lockedBy, !lockedBy.isEmpty {
                                Text("Locked by \(NotePropertiesView.personLabel(lockedBy, roster: store.roster))")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                .toggleStyle(.switch)
                .disabled(!canToggleLock)
                .accessibilityIdentifier("note-lock-toggle")
            }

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
            target: LayeredSettingsResolver.target(forNotePath: path, title: title),
            defaultScope: .everyoneInGroup
        )
    }

    private var viewsDetail: some View {
        PageAttachedViewsManagerView(
            store: store,
            attachedViews: document.attachedViews,
            defaultScopeDirectory: currentDirectory,
            isLocked: document.isLocked,
            onSave: { updated in
                do {
                    try onSaveAttachedViews(updated)
                } catch {
                    viewsErrorMessage = error.localizedDescription
                }
            }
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
            target: pathTarget,
            defaultScope: .everyoneInGroup
        )
    }
}

private struct PageAttachedViewsManagerView: View {
    @ObservedObject var store: WorkspaceStore
    let attachedViews: [AttachedViewSpec]
    let defaultScopeDirectory: String
    let isLocked: Bool
    let onSave: ([AttachedViewSpec]) -> Void

    @State private var editingTarget: EditingTarget?

    private enum EditingTarget: Identifiable {
        case create
        case edit(AttachedViewSpec)

        var id: String {
            switch self {
            case .create: return "__create__"
            case .edit(let spec): return spec.id
            }
        }
    }

    var body: some View {
        List {
            if attachedViews.isEmpty {
                ContentUnavailableView {
                    Label("No Attached Views", systemImage: "rectangle.stack")
                } description: {
                    Text("Attach a view to switch between this note and a scoped board, todo list, or calendar from the toolbar.")
                } actions: {
                    if !isLocked {
                        Button("Add View") {
                            editingTarget = .create
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(Color.spitiAccent)
                    }
                }
                .listRowBackground(Color.clear)
            } else {
                Section {
                    ForEach(attachedViews) { spec in
                        Button {
                            if !isLocked {
                                editingTarget = .edit(spec)
                            }
                        } label: {
                            HStack(spacing: 12) {
                                SettingsIconBadge(systemImage: "rectangle.stack", color: .indigo, size: 24)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(spec.displayName)
                                        .foregroundStyle(.primary)
                                    if let subtitle = subtitle(for: spec) {
                                        Text(subtitle)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                }
                                Spacer()
                                if !isLocked {
                                    Image(systemName: "chevron.right")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.tertiary)
                                }
                            }
                        }
                        .buttonStyle(.plain)
                    }
                    .onDelete { offsets in
                        guard !isLocked else { return }
                        var updated = attachedViews
                        updated.remove(atOffsets: offsets)
                        onSave(updated)
                    }
                    .onMove { from, to in
                        guard !isLocked else { return }
                        var updated = attachedViews
                        updated.move(fromOffsets: from, toOffset: to)
                        onSave(updated)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Views")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !isLocked {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        editingTarget = .create
                    } label: {
                        Label("Add View", systemImage: "plus")
                    }
                    .accessibilityIdentifier("page-settings-add-view-button")
                }
            }
        }
        .sheet(item: $editingTarget) { target in
            PageAttachedViewEditorSheet(
                store: store,
                existing: {
                    if case .edit(let spec) = target { return spec }
                    return nil
                }(),
                defaultScopeDirectory: defaultScopeDirectory,
                onSave: { newSpec in
                    var updated = attachedViews
                    if case .edit(let oldSpec) = target,
                       let idx = updated.firstIndex(where: { $0.id == oldSpec.id }) {
                        updated[idx] = newSpec
                    } else {
                        updated.append(newSpec)
                    }
                    onSave(updated)
                },
                onDelete: {
                    if case .edit(let oldSpec) = target {
                        var updated = attachedViews
                        updated.removeAll { $0.id == oldSpec.id }
                        onSave(updated)
                    }
                }
            )
        }
    }

    private func subtitle(for spec: AttachedViewSpec) -> String? {
        switch spec {
        case .viewNote(let path):
            return path
        case .overlay(let overlay):
            var parts: [String] = []
            if let base = overlay.extendsPath, !base.isEmpty {
                let baseTitle = store.savedView(at: base)?.title ?? base
                parts.append("Extends \(baseTitle)")
            }
            if !overlay.filter.children.isEmpty {
                let ruleCount = overlay.filter.children.count
                parts.append(ruleCount == 1 ? "1 filter" : "\(ruleCount) filters")
            }
            return parts.isEmpty ? nil : parts.joined(separator: " · ")
        }
    }
}

private struct PageAttachedViewEditorSheet: View {
    @ObservedObject var store: WorkspaceStore
    let existing: AttachedViewSpec?
    let defaultScopeDirectory: String
    let onSave: (AttachedViewSpec) -> Void
    let onDelete: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var selectedBasePath: String?
    @State private var scopeToFolder: Bool

    init(
        store: WorkspaceStore,
        existing: AttachedViewSpec?,
        defaultScopeDirectory: String,
        onSave: @escaping (AttachedViewSpec) -> Void,
        onDelete: @escaping () -> Void
    ) {
        self.store = store
        self.existing = existing
        self.defaultScopeDirectory = defaultScopeDirectory
        self.onSave = onSave
        self.onDelete = onDelete

        switch existing {
        case .viewNote(let path):
            _name = State(initialValue: "")
            _selectedBasePath = State(initialValue: path)
            _scopeToFolder = State(initialValue: false)
        case .overlay(let overlay):
            _name = State(initialValue: overlay.name)
            _selectedBasePath = State(initialValue: overlay.extendsPath)
            let hasPathRule = overlay.filter.children.contains { child in
                if case .rule(let r) = child, r.field == .path { return true }
                return false
            }
            _scopeToFolder = State(initialValue: hasPathRule)
        case nil:
            _name = State(initialValue: "")
            _selectedBasePath = State(initialValue: nil)
            _scopeToFolder = State(initialValue: !defaultScopeDirectory.isEmpty)
        }
    }

    private var candidateBaseViews: [SavedView] {
        store.allSavedViews.filter { $0.extendsPath == nil }
    }

    private var trimmedName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Base View") {
                    if candidateBaseViews.isEmpty {
                        Text("No reusable views yet. Create a view from Search first.")
                            .foregroundStyle(.secondary)
                    } else {
                        Picker("View", selection: $selectedBasePath) {
                            Text("Select a view…").tag(String?.none)
                            ForEach(candidateBaseViews) { view in
                                Text(view.title).tag(Optional(view.id))
                            }
                        }
                    }
                }

                if let basePath = selectedBasePath {
                    Section("Options") {
                        TextField(
                            "Name",
                            text: $name,
                            prompt: Text(store.savedView(at: basePath)?.title ?? "Board")
                        )
                        if !defaultScopeDirectory.isEmpty {
                            Toggle("Scope to /\(defaultScopeDirectory)", isOn: $scopeToFolder)
                                .toggleStyle(.switch)
                        }
                    }
                }

                if existing != nil {
                    Section {
                        Button("Remove View", role: .destructive) {
                            onDelete()
                            dismiss()
                        }
                    }
                }
            }
            .navigationTitle(existing == nil ? "Add View" : "Edit View")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        guard let basePath = selectedBasePath else { return }
                        let baseTitle = store.savedView(at: basePath)?.title ?? WorkspacePath.displayName(for: basePath)
                        let finalName = trimmedName.isEmpty ? baseTitle : trimmedName
                        if !scopeToFolder && trimmedName.isEmpty {
                            onSave(.viewNote(path: basePath))
                        } else {
                            var existingFilter: FilterGroup
                            if case .overlay(let old) = existing {
                                existingFilter = old.filter
                                existingFilter.children.removeAll { child in
                                    if case .rule(let r) = child, r.field == .path { return true }
                                    return false
                                }
                            } else {
                                existingFilter = FilterGroup(id: "where", match: .all, children: [])
                            }
                            if scopeToFolder && !defaultScopeDirectory.isEmpty {
                                existingFilter.children.insert(
                                    .rule(FilterRule(
                                        id: "scope-path",
                                        field: .path,
                                        op: .startsWith,
                                        value: .string(defaultScopeDirectory)
                                    )),
                                    at: 0
                                )
                            }
                            let overlayID: String = {
                                if case .overlay(let old) = existing { return old.id }
                                return UUID().uuidString
                            }()
                            var overlay: SavedViewOverlay
                            if case .overlay(var old) = existing {
                                old.name = finalName
                                old.extendsPath = basePath
                                old.filter = existingFilter
                                overlay = old
                            } else {
                                overlay = SavedViewOverlay(
                                    id: overlayID,
                                    name: finalName,
                                    extendsPath: basePath,
                                    filter: existingFilter
                                )
                            }
                            onSave(.overlay(overlay))
                        }
                        dismiss()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Color.spitiAccent)
                    .disabled(selectedBasePath == nil)
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}
