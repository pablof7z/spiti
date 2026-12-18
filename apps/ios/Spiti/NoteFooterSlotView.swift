import SwiftUI
import UIKit

/// Equatable passive footer slot rendered below the note's editable blocks.
/// Equality intentionally excludes live note prose and `store.revisionTick` so
/// plain prose keystrokes never re-evaluate footer children or layout.
struct NoteFooterSlotView: View, Equatable {
    let store: WorkspaceStore
    let path: String
    let isContact: Bool
    let isDraft: Bool
    let bodyLinkedTargets: Set<String>
    let directoryTopologyRevision: Int
    let linkMetadataTick: Int
    let assetRevisionTick: Int
    let showHiddenPaths: Bool
    let showArchived: Bool
    let folderSort: FolderSortSetting
    let appearance: AppearanceSettings
    let onOpenPage: (String) -> Void
    var onChangeFolderSort: ((FolderSortSetting) -> Void)? = nil
    var onToggleShowArchived: (() -> Void)? = nil
    #if DEBUG
    var onDebugEvaluateBody: (() -> Void)? = nil
    #endif

    static func == (lhs: Self, rhs: Self) -> Bool {
        ObjectIdentifier(lhs.store) == ObjectIdentifier(rhs.store)
            && lhs.path == rhs.path
            && lhs.isContact == rhs.isContact
            && lhs.isDraft == rhs.isDraft
            && lhs.bodyLinkedTargets == rhs.bodyLinkedTargets
            && lhs.directoryTopologyRevision == rhs.directoryTopologyRevision
            && lhs.linkMetadataTick == rhs.linkMetadataTick
            && lhs.assetRevisionTick == rhs.assetRevisionTick
            && lhs.showHiddenPaths == rhs.showHiddenPaths
            && lhs.showArchived == rhs.showArchived
            && lhs.folderSort == rhs.folderSort
            && lhs.appearance == rhs.appearance
    }

    var body: some View {
        #if DEBUG
        let _ = onDebugEvaluateBody?()
        #endif
        UnlinkedChildrenFooterView(
            store: store,
            path: path,
            isContact: isContact,
            isDraft: isDraft,
            bodyLinkedTargets: bodyLinkedTargets,
            directoryTopologyRevision: directoryTopologyRevision,
            linkMetadataTick: linkMetadataTick,
            assetRevisionTick: assetRevisionTick,
            showHiddenPaths: showHiddenPaths,
            showArchived: showArchived,
            folderSort: folderSort,
            appearance: appearance,
            onOpenPage: onOpenPage,
            onChangeFolderSort: onChangeFolderSort,
            onToggleShowArchived: onToggleShowArchived
        )
        .equatable()
    }
}

/// Passive, read-only list of immediate child pages not already linked in the note body.
/// Clicking a row opens that page without mutating the current note's Markdown.
struct UnlinkedChildrenFooterView: View, Equatable {
    let store: WorkspaceStore
    let path: String
    let isContact: Bool
    let isDraft: Bool
    let bodyLinkedTargets: Set<String>
    let directoryTopologyRevision: Int
    let linkMetadataTick: Int
    let assetRevisionTick: Int
    let showHiddenPaths: Bool
    let showArchived: Bool
    let folderSort: FolderSortSetting
    let appearance: AppearanceSettings
    let onOpenPage: (String) -> Void
    var onChangeFolderSort: ((FolderSortSetting) -> Void)? = nil
    var onToggleShowArchived: (() -> Void)? = nil
    #if DEBUG
    var onDebugEvaluateBody: (() -> Void)? = nil
    #endif

    #if targetEnvironment(macCatalyst)
    @Environment(\.workspaceOpenLinkInSplit) private var openLinkInSplit
    #endif
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    static func == (lhs: Self, rhs: Self) -> Bool {
        ObjectIdentifier(lhs.store) == ObjectIdentifier(rhs.store)
            && lhs.path == rhs.path
            && lhs.isContact == rhs.isContact
            && lhs.isDraft == rhs.isDraft
            && lhs.bodyLinkedTargets == rhs.bodyLinkedTargets
            && lhs.directoryTopologyRevision == rhs.directoryTopologyRevision
            && lhs.linkMetadataTick == rhs.linkMetadataTick
            && lhs.assetRevisionTick == rhs.assetRevisionTick
            && lhs.showHiddenPaths == rhs.showHiddenPaths
            && lhs.showArchived == rhs.showArchived
            && lhs.folderSort == rhs.folderSort
            && lhs.appearance == rhs.appearance
    }

    var body: some View {
        #if DEBUG
        let _ = onDebugEvaluateBody?()
        #endif
        let children: [WorkspaceEntrySummary] = {
            guard !isContact, !isDraft else { return [] }
            return store.directoryCards(
                forDocumentPath: path,
                excludingLinkedStoragePaths: bodyLinkedTargets,
                includeHidden: showHiddenPaths,
                includeArchived: showArchived,
                sort: folderSort
            )
        }()

        if !children.isEmpty {
            let hasAnyIcon = children.contains {
                store.hasNoteIcon(forPath: $0.path, frontmatterIcon: $0.icon)
            }

            VStack(alignment: .leading, spacing: 0) {
                Divider()
                    .padding(.horizontal, 20)
                    .padding(.top, 12)

                HStack(spacing: 8) {
                    Text("Unlinked Pages")
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    if let onChangeFolderSort, let onToggleShowArchived {
                        FolderSortMenuButton(
                            sort: folderSort,
                            showArchived: showArchived,
                            onSelectSort: onChangeFolderSort,
                            onToggleShowArchived: onToggleShowArchived
                        )
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 12)
                .padding(.bottom, 2)

                NativeUnlinkedChildrenCollectionView(
                    store: store,
                    parentPath: path,
                    entries: children,
                    appearance: appearance,
                    hasAnyIcon: hasAnyIcon,
                    linkMetadataTick: linkMetadataTick,
                    directoryTopologyRevision: directoryTopologyRevision,
                    assetRevisionTick: assetRevisionTick,
                    isAccessibilitySize: dynamicTypeSize.isAccessibilitySize,
                    onOpenPage: onOpenPage,
                    openLinkInSplit: macOpenLinkInSplit
                )
            }
            .accessibilityIdentifier("unlinked-children-footer")
        }
    }

    private var macOpenLinkInSplit: ((String, OpenDisposition) -> Void)? {
        #if targetEnvironment(macCatalyst)
        return openLinkInSplit
        #else
        return nil
        #endif
    }
}

private struct NativeUnlinkedChildrenCollectionView: UIViewRepresentable {
    let store: WorkspaceStore
    let parentPath: String
    let entries: [WorkspaceEntrySummary]
    let appearance: AppearanceSettings
    let hasAnyIcon: Bool
    let linkMetadataTick: Int
    let directoryTopologyRevision: Int
    let assetRevisionTick: Int
    let isAccessibilitySize: Bool
    let onOpenPage: (String) -> Void
    let openLinkInSplit: ((String, OpenDisposition) -> Void)?

    func makeCoordinator() -> Coordinator {
        Coordinator(store: store, onOpenPage: onOpenPage)
    }

    func makeUIView(context: Context) -> SelfSizingLinkListCollectionView {
        let layout = SelfSizingLinkListCollectionView.makePlainListLayout(
            itemSeparatorHandler: { [weak coordinator = context.coordinator] indexPath, baseConfig in
                SelfSizingLinkListCollectionView.separatorConfiguration(
                    base: baseConfig,
                    isLastRow: indexPath.item == (coordinator?.orderedIDs.count ?? 0) - 1,
                    showsBottomSeparatorOnLastRow: false,
                    hasAnyIcon: coordinator?.hasAnyIcon == true,
                    isAccessibilitySize: coordinator?.isAccessibilitySize == true
                )
            }
        )
        let collectionView = SelfSizingLinkListCollectionView.makeConfigured(layout: layout)
        collectionView.delegate = context.coordinator
        context.coordinator.collectionView = collectionView
        context.coordinator.configureDataSource(for: collectionView)
        context.coordinator.apply(
            store: store,
            parentPath: parentPath,
            entries: entries,
            appearance: appearance,
            hasAnyIcon: hasAnyIcon,
            linkMetadataTick: linkMetadataTick,
            directoryTopologyRevision: directoryTopologyRevision,
            assetRevisionTick: assetRevisionTick,
            isAccessibilitySize: isAccessibilitySize,
            onOpenPage: onOpenPage,
            openLinkInSplit: openLinkInSplit,
            to: collectionView
        )
        return collectionView
    }

    func updateUIView(_ collectionView: SelfSizingLinkListCollectionView, context: Context) {
        context.coordinator.apply(
            store: store,
            parentPath: parentPath,
            entries: entries,
            appearance: appearance,
            hasAnyIcon: hasAnyIcon,
            linkMetadataTick: linkMetadataTick,
            directoryTopologyRevision: directoryTopologyRevision,
            assetRevisionTick: assetRevisionTick,
            isAccessibilitySize: isAccessibilitySize,
            onOpenPage: onOpenPage,
            openLinkInSplit: openLinkInSplit,
            to: collectionView
        )
    }

    func sizeThatFits(
        _ proposal: ProposedViewSize,
        uiView collectionView: SelfSizingLinkListCollectionView,
        context: Context
    ) -> CGSize? {
        guard let width = proposal.width, width > 0 else { return nil }
        guard !entries.isEmpty else { return CGSize(width: width, height: 0) }
        let contentHeight = ceil(collectionView.collectionViewLayout.collectionViewContentSize.height)
        let measuredHeight = contentHeight > 0 ? contentHeight : collectionView.lastMeasuredHeight
        if measuredHeight > 0, collectionView.bounds.width > 0 {
            return CGSize(width: width, height: max(1, measuredHeight))
        }
        let estimatedRowHeight: CGFloat = isAccessibilitySize ? 120 : 68
        return CGSize(width: width, height: max(1, CGFloat(entries.count) * estimatedRowHeight))
    }

    @MainActor
    final class Coordinator: NSObject, UICollectionViewDelegate {
        private enum Section: Hashable {
            case main
        }

        private(set) var store: WorkspaceStore
        private(set) var parentPath: String = ""
        private(set) var orderedIDs: [String] = []
        private var entriesByID: [String: WorkspaceEntrySummary] = [:]
        private var appearance: AppearanceSettings = .default
        private(set) var hasAnyIcon: Bool = false
        private(set) var isAccessibilitySize: Bool = false
        private var onOpenPage: (String) -> Void
        private var openLinkInSplit: ((String, OpenDisposition) -> Void)?
        private var lastMetadataVersion: (Int, Int, Int) = (-1, -1, -1)
        weak var collectionView: SelfSizingLinkListCollectionView?
        private var dataSource: UICollectionViewDiffableDataSource<Section, String>?

        init(store: WorkspaceStore, onOpenPage: @escaping (String) -> Void) {
            self.store = store
            self.onOpenPage = onOpenPage
        }

        func configureDataSource(for collectionView: UICollectionView) {
            let registration = UICollectionView.CellRegistration<LinkListDisplayCell, String> { [weak self] cell, _, itemID in
                guard let self, let entry = self.entriesByID[itemID] else { return }
                let iconImage = self.store.noteIconImage(forPath: entry.path, frontmatterIcon: entry.icon)
                let row = LinkListDisplayRow.forEntry(
                    entry,
                    title: entry.title,
                    iconImage: iconImage,
                    isExternal: false,
                    listHasAnyIcon: self.hasAnyIcon,
                    missingIconBehavior: .systemSymbol,
                    accessibilityIdentifier: "unlinked-child-row-\(entry.path)"
                )
                cell.configure(
                    row: row,
                    appearance: self.appearance,
                    isAccessibilitySize: self.isAccessibilitySize
                )
            }
            dataSource = UICollectionViewDiffableDataSource<Section, String>(collectionView: collectionView) { collectionView, indexPath, itemID in
                collectionView.dequeueConfiguredReusableCell(using: registration, for: indexPath, item: itemID)
            }
        }

        func apply(
            store: WorkspaceStore,
            parentPath: String,
            entries: [WorkspaceEntrySummary],
            appearance: AppearanceSettings,
            hasAnyIcon: Bool,
            linkMetadataTick: Int,
            directoryTopologyRevision: Int,
            assetRevisionTick: Int,
            isAccessibilitySize: Bool,
            onOpenPage: @escaping (String) -> Void,
            openLinkInSplit: ((String, OpenDisposition) -> Void)?,
            to collectionView: SelfSizingLinkListCollectionView
        ) {
            let oldOrderedIDs = self.orderedIDs
            let oldEntriesByID = self.entriesByID
            let newVersion = (linkMetadataTick, directoryTopologyRevision, assetRevisionTick)
            let metadataChanged = (self.store !== store)
                || (self.parentPath != parentPath)
                || (self.appearance != appearance)
                || (self.hasAnyIcon != hasAnyIcon)
                || (self.lastMetadataVersion != newVersion)
                || (self.isAccessibilitySize != isAccessibilitySize)

            var newOrderedIDs: [String] = []
            newOrderedIDs.reserveCapacity(entries.count)
            var newEntriesByID: [String: WorkspaceEntrySummary] = [:]
            newEntriesByID.reserveCapacity(entries.count)
            for entry in entries {
                let id = entry.path.lowercased()
                if newEntriesByID[id] == nil {
                    newOrderedIDs.append(id)
                    newEntriesByID[id] = entry
                }
            }

            self.store = store
            self.parentPath = parentPath
            self.orderedIDs = newOrderedIDs
            self.entriesByID = newEntriesByID
            self.appearance = appearance
            self.hasAnyIcon = hasAnyIcon
            self.isAccessibilitySize = isAccessibilitySize
            self.onOpenPage = onOpenPage
            self.openLinkInSplit = openLinkInSplit
            self.lastMetadataVersion = newVersion

            guard let dataSource else { return }

            var snapshot = NSDiffableDataSourceSnapshot<Section, String>()
            snapshot.appendSections([.main])
            snapshot.appendItems(newOrderedIDs, toSection: .main)

            let oldSet = Set(oldOrderedIDs)
            let toReconfigure = newOrderedIDs.filter { id in
                guard oldSet.contains(id) else { return false }
                return metadataChanged || oldEntriesByID[id] != newEntriesByID[id]
            }
            if !toReconfigure.isEmpty {
                snapshot.reconfigureItems(toReconfigure)
            }

            let didApplyChanges = (oldOrderedIDs != newOrderedIDs) || !toReconfigure.isEmpty
            if didApplyChanges {
                dataSource.apply(snapshot, animatingDifferences: false)
            }
            if metadataChanged || didApplyChanges {
                collectionView.resetMeasuredHeightTracking(clearCached: newOrderedIDs.isEmpty)
                collectionView.collectionViewLayout.invalidateLayout()
                collectionView.setNeedsLayout()
                if oldOrderedIDs.count != newOrderedIDs.count || !toReconfigure.isEmpty {
                    collectionView.scheduleIntrinsicContentSizeInvalidation()
                }
            }
        }

        func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
            collectionView.deselectItem(at: indexPath, animated: true)
            guard let itemID = dataSource?.itemIdentifier(for: indexPath),
                  let entry = entriesByID[itemID] else { return }
            onOpenPage(entry.path)
        }

        func collectionView(
            _ collectionView: UICollectionView,
            contextMenuConfigurationForItemsAt indexPaths: [IndexPath],
            point: CGPoint
        ) -> UIContextMenuConfiguration? {
            guard indexPaths.count == 1,
                  let indexPath = indexPaths.first,
                  let itemID = dataSource?.itemIdentifier(for: indexPath),
                  let entry = entriesByID[itemID] else { return nil }
            let targetPath = entry.path
            let linkTarget = WorkspacePath.relativeLink(from: parentPath, to: targetPath)

            return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
                guard let self else { return nil }
                var actions: [UIMenuElement] = [
                    UIAction(title: "Open", image: UIImage(systemName: "doc.text")) { _ in
                        self.onOpenPage(targetPath)
                    }
                ]
                #if targetEnvironment(macCatalyst)
                if let openLinkInSplit = self.openLinkInSplit {
                    actions.append(contentsOf: WorkspaceNavigator.workspaceNoteContextActions(
                        target: linkTarget,
                        openLinkInSplit: openLinkInSplit
                    ))
                }
                #endif
                return UIMenu(children: [UIMenu(options: .displayInline, children: actions)])
            }
        }
    }
}
