import SwiftUI
import UIKit

struct WorkspaceSidebarOutlineView: UIViewControllerRepresentable {
    let tree: [WorkspaceSidebarNode]
    let rootIcon: String?
    @Binding var selection: WorkspaceSidebarSelection?
    @Binding var expandedNodeIDs: Set<String>
    let onSelect: (WorkspaceSidebarSelection) -> Void
    let onCreateNote: (String) -> Void
    let onMoveNode: (WorkspaceSidebarNode, String, String?) -> Void

    func makeUIViewController(context: Context) -> WorkspaceSidebarOutlineController {
        let controller = WorkspaceSidebarOutlineController()
        controller.onSelect = onSelect
        controller.onCreateNote = onCreateNote
        controller.onMoveNode = onMoveNode
        controller.onExpandedChange = { updated in
            if expandedNodeIDs != updated {
                expandedNodeIDs = updated
            }
        }
        controller.update(tree: tree, rootIcon: rootIcon, selection: selection, expandedNodeIDs: expandedNodeIDs)
        return controller
    }

    func updateUIViewController(_ controller: WorkspaceSidebarOutlineController, context: Context) {
        controller.onSelect = onSelect
        controller.onCreateNote = onCreateNote
        controller.onMoveNode = onMoveNode
        controller.onExpandedChange = { updated in
            if expandedNodeIDs != updated {
                expandedNodeIDs = updated
            }
        }
        controller.update(tree: tree, rootIcon: rootIcon, selection: selection, expandedNodeIDs: expandedNodeIDs)
    }
}

final class WorkspaceSidebarOutlineController: UIViewController,
    UICollectionViewDelegate,
    UICollectionViewDragDelegate,
    UICollectionViewDropDelegate {

    private enum Section: Int, Hashable {
        case top
        case notes
    }

    private enum RowID: Hashable {
        case home
        case notesRoot
        case contacts
        case note(String)
    }

    var onSelect: ((WorkspaceSidebarSelection) -> Void)?
    var onCreateNote: ((String) -> Void)?
    var onMoveNode: ((WorkspaceSidebarNode, String, String?) -> Void)?
    var onExpandedChange: ((Set<String>) -> Void)?

    private var collectionView: UICollectionView!
    private var dataSource: UICollectionViewDiffableDataSource<Section, RowID>!

    private var currentTree: [WorkspaceSidebarNode] = []
    private var rootIcon: String?
    private var nodeByID: [String: WorkspaceSidebarNode] = [:]
    private var nodeIDByLowerPath: [String: String] = [:]
    private var currentSelection: WorkspaceSidebarSelection?
    private var expandedNodeIDs: Set<String> = []
    private var highlightedDropRowID: RowID?
    private var isApplyingProgrammaticState = false

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        configureCollectionView()
        configureDataSource()
        applySnapshots(treeChanged: true)
        syncCollectionViewSelection()
    }

    func update(
        tree: [WorkspaceSidebarNode],
        rootIcon: String?,
        selection: WorkspaceSidebarSelection?,
        expandedNodeIDs: Set<String>
    ) {
        let treeChanged = (tree != currentTree || rootIcon != self.rootIcon)
        let expandedChanged = (expandedNodeIDs != self.expandedNodeIDs)
        let selectionChanged = (selection != currentSelection)

        currentTree = tree
        self.rootIcon = rootIcon
        currentSelection = selection
        self.expandedNodeIDs = expandedNodeIDs
        rebuildNodeIndex(from: tree)

        guard isViewLoaded else { return }
        if treeChanged || expandedChanged {
            applySnapshots(treeChanged: treeChanged)
        }
        if selectionChanged || treeChanged || expandedChanged {
            syncCollectionViewSelection()
        }
    }

    private func rebuildNodeIndex(from nodes: [WorkspaceSidebarNode]) {
        nodeByID.removeAll(keepingCapacity: true)
        nodeIDByLowerPath.removeAll(keepingCapacity: true)
        func visit(_ list: [WorkspaceSidebarNode]) {
            for node in list {
                nodeByID[node.id] = node
                nodeIDByLowerPath[node.notePath.lowercased()] = node.id
                if let children = node.children {
                    visit(children)
                }
            }
        }
        visit(nodes)
    }

    private func configureCollectionView() {
        let layout = UICollectionViewCompositionalLayout { [weak self] sectionIndex, layoutEnvironment in
            var config = UICollectionLayoutListConfiguration(appearance: .sidebar)
            config.backgroundColor = .clear
            config.showsSeparators = false
            if sectionIndex == Section.notes.rawValue {
                config.headerMode = .supplementary
            } else {
                config.headerMode = .none
            }
            let section = NSCollectionLayoutSection.list(using: config, layoutEnvironment: layoutEnvironment)
            #if targetEnvironment(macCatalyst)
            let isAccessibility = self?.traitCollection.preferredContentSizeCategory.isAccessibilityCategory ?? false
            if !isAccessibility {
                section.interGroupSpacing = 1
                if sectionIndex == Section.top.rawValue {
                    section.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 8, bottom: 8, trailing: 8)
                } else {
                    section.contentInsets = NSDirectionalEdgeInsets(top: 2, leading: 8, bottom: 12, trailing: 8)
                }
            }
            #endif
            return section
        }

        collectionView = UICollectionView(frame: view.bounds, collectionViewLayout: layout)
        collectionView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        collectionView.backgroundColor = .clear
        collectionView.delegate = self
        collectionView.dragDelegate = self
        collectionView.dropDelegate = self
        collectionView.dragInteractionEnabled = true
        collectionView.allowsSelection = true
        collectionView.allowsMultipleSelection = false
        collectionView.alwaysBounceVertical = true
        view.addSubview(collectionView)
    }

    private func configureDataSource() {
        let cellRegistration = UICollectionView.CellRegistration<UICollectionViewListCell, RowID> { [weak self] cell, _, itemID in
            self?.configureCell(cell, for: itemID)
        }

        let headerRegistration = UICollectionView.SupplementaryRegistration<UICollectionViewListCell>(
            elementKind: UICollectionView.elementKindSectionHeader
        ) { [weak self] headerView, _, _ in
            var content = UIListContentConfiguration.sidebarHeader()
            content.text = "Notes"
            #if targetEnvironment(macCatalyst)
            let isAccessibility = self?.traitCollection.preferredContentSizeCategory.isAccessibilityCategory ?? false
            if !isAccessibility {
                content.textProperties.font = .systemFont(ofSize: 11, weight: .semibold)
                content.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 6, leading: 8, bottom: 2, trailing: 8)
            }
            #endif
            headerView.contentConfiguration = content
            headerView.accessories = []
        }

        dataSource = UICollectionViewDiffableDataSource<Section, RowID>(
            collectionView: collectionView
        ) { collectionView, indexPath, itemID in
            collectionView.dequeueConfiguredReusableCell(using: cellRegistration, for: indexPath, item: itemID)
        }

        dataSource.supplementaryViewProvider = { collectionView, kind, indexPath in
            guard kind == UICollectionView.elementKindSectionHeader else { return nil }
            return collectionView.dequeueConfiguredReusableSupplementary(using: headerRegistration, for: indexPath)
        }

        dataSource.sectionSnapshotHandlers.willExpandItem = { [weak self] item in
            guard let self, case .note(let id) = item else { return }
            if self.expandedNodeIDs.insert(id).inserted {
                self.onExpandedChange?(self.expandedNodeIDs)
            }
        }
        dataSource.sectionSnapshotHandlers.willCollapseItem = { [weak self] item in
            guard let self, case .note(let id) = item else { return }
            if self.expandedNodeIDs.remove(id) != nil {
                self.onExpandedChange?(self.expandedNodeIDs)
            }
        }
    }

    private func configureCell(_ cell: UICollectionViewListCell, for itemID: RowID) {
        let title: String
        let systemImage: String
        let icon: String?
        let accessibilityID: String
        let hasChildren: Bool

        switch itemID {
        case .home:
            title = "Home"
            systemImage = "house"
            icon = nil
            accessibilityID = "sidebar-home"
            hasChildren = false
        case .notesRoot:
            title = "Notes"
            systemImage = "doc.text"
            icon = rootIcon
            accessibilityID = "sidebar-notes"
            hasChildren = false
        case .contacts:
            title = "Contacts"
            systemImage = "person.crop.circle"
            icon = nil
            accessibilityID = "sidebar-contacts"
            hasChildren = false
        case .note(let id):
            let node = nodeByID[id]
            title = node?.title ?? ""
            systemImage = node?.systemImage ?? "doc.text"
            icon = node?.icon
            accessibilityID = "sidebar-note-\(node?.notePath ?? id)"
            hasChildren = !(node?.children?.isEmpty ?? true)
        }

        cell.accessibilityIdentifier = accessibilityID
        #if targetEnvironment(macCatalyst)
        cell.indentationWidth = 14
        #else
        cell.indentationWidth = 16
        #endif

        cell.configurationUpdateHandler = { [weak self] cell, state in
            guard let self, let listCell = cell as? UICollectionViewListCell else { return }
            let isAccessibility = self.traitCollection.preferredContentSizeCategory.isAccessibilityCategory
            let isDropTarget = (self.highlightedDropRowID == itemID)
            let isSelected = state.isSelected

            var content = UIListContentConfiguration.sidebarCell()
            content.text = title
            content.image = icon.map { Self.emojiImage($0, pointSize: isAccessibility ? 20 : 15) }
                ?? UIImage(systemName: systemImage)
            content.textProperties.numberOfLines = isAccessibility ? 3 : 1
            content.textProperties.lineBreakMode = .byTruncatingTail

            #if targetEnvironment(macCatalyst)
            if !isAccessibility {
                content.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 3, leading: 6, bottom: 3, trailing: 8)
                content.imageToTextPadding = 6
                content.textProperties.font = .systemFont(ofSize: 13, weight: isSelected ? .medium : .regular)
                content.imageProperties.preferredSymbolConfiguration = UIImage.SymbolConfiguration(
                    pointSize: 13,
                    weight: isSelected ? .medium : .regular
                )
                content.imageProperties.reservedLayoutSize = CGSize(width: 18, height: 18)
            } else {
                content.imageProperties.reservedLayoutSize = CGSize(width: 24, height: 24)
            }
            #else
            content.imageProperties.reservedLayoutSize = CGSize(width: 22, height: 22)
            #endif

            let accent = UIColor.spitiAccent
            if isSelected && !isDropTarget {
                content.textProperties.color = .white
                content.imageProperties.tintColor = .white
            } else {
                content.textProperties.color = .label
                content.imageProperties.tintColor = accent
            }
            listCell.contentConfiguration = content

            var bg = UIBackgroundConfiguration.listSidebarCell().updated(for: state)
            #if targetEnvironment(macCatalyst)
            bg.cornerRadius = 6
            #else
            bg.cornerRadius = 10
            #endif

            if isDropTarget {
                bg.backgroundColor = accent.withAlphaComponent(0.18)
                bg.strokeColor = accent
                bg.strokeWidth = 1.5
            } else if isSelected {
                bg.backgroundColor = accent
                bg.strokeWidth = 0
            } else if state.isHighlighted {
                bg.backgroundColor = UIColor.secondarySystemFill
                bg.strokeWidth = 0
            } else {
                bg.backgroundColor = .clear
                bg.strokeWidth = 0
            }
            listCell.backgroundConfiguration = bg

            if hasChildren, case .note(let nodeID) = itemID {
                var options = UICellAccessory.OutlineDisclosureOptions(style: .cell)
                options.isHidden = false
                options.reservedLayoutWidth = .custom(14)
                options.tintColor = (isSelected && !isDropTarget) ? .white : .secondaryLabel
                let disclosure = UICellAccessory.outlineDisclosure(options: options) { [weak self] in
                    self?.toggleExpansion(nodeID: nodeID)
                }
                listCell.accessories = [disclosure]
            } else {
                #if targetEnvironment(macCatalyst)
                if case .note = itemID {
                    var options = UICellAccessory.OutlineDisclosureOptions(style: .cell)
                    options.isHidden = true
                    options.reservedLayoutWidth = .custom(14)
                    listCell.accessories = [UICellAccessory.outlineDisclosure(options: options)]
                } else {
                    listCell.accessories = []
                }
                #else
                listCell.accessories = []
                #endif
            }
        }
        cell.setNeedsUpdateConfiguration()
    }

    private static func emojiImage(_ icon: String, pointSize: CGFloat) -> UIImage {
        let text = icon as NSString
        let attributes: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: pointSize)]
        let measured = text.size(withAttributes: attributes)
        let size = CGSize(width: ceil(measured.width), height: ceil(measured.height))
        return UIGraphicsImageRenderer(size: size).image { _ in
            text.draw(at: .zero, withAttributes: attributes)
        }.withRenderingMode(.alwaysOriginal)
    }

    private func toggleExpansion(nodeID: String) {
        if expandedNodeIDs.contains(nodeID) {
            expandedNodeIDs.remove(nodeID)
        } else {
            expandedNodeIDs.insert(nodeID)
        }
        onExpandedChange?(expandedNodeIDs)
        applyNotesSectionSnapshot()
        syncCollectionViewSelection()
    }

    private func applySnapshots(treeChanged: Bool) {
        isApplyingProgrammaticState = true
        defer { isApplyingProgrammaticState = false }

        var topSnapshot = NSDiffableDataSourceSectionSnapshot<RowID>()
        topSnapshot.append([.home, .notesRoot, .contacts])
        dataSource.apply(topSnapshot, to: .top, animatingDifferences: false)

        applyNotesSectionSnapshot()

        if treeChanged {
            let noteItems = [.notesRoot] + nodeByID.keys.map { RowID.note($0) }
            if !noteItems.isEmpty {
                var current = dataSource.snapshot()
                let existing = noteItems.filter { current.indexOfItem($0) != nil }
                if !existing.isEmpty {
                    current.reconfigureItems(existing)
                    dataSource.apply(current, animatingDifferences: false)
                }
            }
        }
    }

    private func applyNotesSectionSnapshot() {
        var notesSnapshot = NSDiffableDataSourceSectionSnapshot<RowID>()
        if !currentTree.isEmpty {
            func appendNodes(_ nodes: [WorkspaceSidebarNode], to parent: RowID?) {
                let ids = nodes.map { RowID.note($0.id) }
                notesSnapshot.append(ids, to: parent)
                for node in nodes {
                    if let children = node.children, !children.isEmpty {
                        let rowID = RowID.note(node.id)
                        appendNodes(children, to: rowID)
                        if expandedNodeIDs.contains(node.id) {
                            notesSnapshot.expand([rowID])
                        }
                    }
                }
            }
            appendNodes(currentTree, to: nil)
        }
        dataSource.apply(notesSnapshot, to: .notes, animatingDifferences: false)
    }

    private func rowID(for selection: WorkspaceSidebarSelection?) -> RowID? {
        switch selection {
        case .home:
            return .home
        case .notesRoot:
            return .notesRoot
        case .contacts:
            return .contacts
        case .note(let path):
            if let id = nodeIDByLowerPath[path.lowercased()] {
                return .note(id)
            }
            return nil
        case .newDraft, .none:
            return nil
        }
    }

    private func syncCollectionViewSelection() {
        isApplyingProgrammaticState = true
        defer { isApplyingProgrammaticState = false }

        let targetRow = rowID(for: currentSelection)
        let targetIndexPath = targetRow.flatMap { dataSource.indexPath(for: $0) }
        let selectedIndexPaths = collectionView.indexPathsForSelectedItems ?? []

        if let targetIndexPath {
            if selectedIndexPaths != [targetIndexPath] {
                for existing in selectedIndexPaths where existing != targetIndexPath {
                    collectionView.deselectItem(at: existing, animated: false)
                }
                collectionView.selectItem(at: targetIndexPath, animated: false, scrollPosition: [])
            }
        } else {
            for existing in selectedIndexPaths {
                collectionView.deselectItem(at: existing, animated: false)
            }
        }
    }

    private func setHighlightedDropRow(_ next: RowID?) {
        guard highlightedDropRowID != next else { return }
        let previous = highlightedDropRowID
        highlightedDropRowID = next
        for row in [previous, next].compactMap({ $0 }) {
            if let indexPath = dataSource.indexPath(for: row),
               let cell = collectionView.cellForItem(at: indexPath) {
                cell.setNeedsUpdateConfiguration()
            }
        }
    }

    // MARK: - UICollectionViewDelegate

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        guard !isApplyingProgrammaticState else { return }
        guard let itemID = dataSource.itemIdentifier(for: indexPath) else { return }
        switch itemID {
        case .home:
            onSelect?(.home)
        case .notesRoot:
            onSelect?(.notesRoot)
        case .contacts:
            onSelect?(.contacts)
        case .note(let id):
            if let node = nodeByID[id] {
                onSelect?(.note(path: node.notePath))
            }
        }
    }

    func collectionView(
        _ collectionView: UICollectionView,
        contextMenuConfigurationForItemAt indexPath: IndexPath,
        point: CGPoint
    ) -> UIContextMenuConfiguration? {
        guard let itemID = dataSource.itemIdentifier(for: indexPath) else { return nil }
        switch itemID {
        case .home, .contacts:
            return nil
        case .notesRoot:
            return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
                let newNote = UIAction(
                    title: "New Note",
                    image: UIImage(systemName: "square.and.pencil")
                ) { _ in
                    self?.onCreateNote?("")
                }
                return UIMenu(children: [newNote])
            }
        case .note(let id):
            guard let node = nodeByID[id] else { return nil }
            return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
                var actions: [UIAction] = [
                    UIAction(title: "Open", image: UIImage(systemName: node.systemImage)) { _ in
                        self?.onSelect?(.note(path: node.notePath))
                    },
                    UIAction(title: "New Sub-note", image: UIImage(systemName: "plus")) { _ in
                        self?.onCreateNote?(node.childDirectory)
                    },
                ]
                if WorkspaceSidebarTree.canMove(node: node, toDirectory: "") {
                    actions.append(
                        UIAction(
                            title: "Move to Top Level",
                            image: UIImage(systemName: "arrow.up.to.line")
                        ) { _ in
                            self?.onMoveNode?(node, "", nil)
                        }
                    )
                }
                return UIMenu(children: actions)
            }
        }
    }

    // MARK: - UICollectionViewDragDelegate

    func collectionView(
        _ collectionView: UICollectionView,
        itemsForBeginning session: UIDragSession,
        at indexPath: IndexPath
    ) -> [UIDragItem] {
        guard let itemID = dataSource.itemIdentifier(for: indexPath),
              case .note(let id) = itemID,
              let node = nodeByID[id] else {
            return []
        }
        let provider = NSItemProvider(object: node.notePath as NSString)
        let dragItem = UIDragItem(itemProvider: provider)
        dragItem.localObject = node
        return [dragItem]
    }

    // MARK: - UICollectionViewDropDelegate

    func collectionView(_ collectionView: UICollectionView, canHandle session: UIDropSession) -> Bool {
        session.localDragSession != nil
            && session.items.contains(where: { $0.localObject is WorkspaceSidebarNode })
    }

    private func resolveDropTarget(at indexPath: IndexPath?) -> (directory: String, rowID: RowID, targetNodeID: String?)? {
        guard let indexPath else {
            return ("", .notesRoot, nil)
        }
        guard let itemID = dataSource.itemIdentifier(for: indexPath) else {
            return ("", .notesRoot, nil)
        }
        switch itemID {
        case .home, .contacts:
            return nil
        case .notesRoot:
            return ("", .notesRoot, nil)
        case .note(let targetID):
            guard let targetNode = nodeByID[targetID] else { return nil }
            return (targetNode.childDirectory, .note(targetID), targetID)
        }
    }

    func collectionView(
        _ collectionView: UICollectionView,
        dropSessionDidUpdate session: UIDropSession,
        withDestinationIndexPath destinationIndexPath: IndexPath?
    ) -> UICollectionViewDropProposal {
        guard session.localDragSession != nil,
              let sourceNode = session.items.first?.localObject as? WorkspaceSidebarNode,
              let target = resolveDropTarget(at: destinationIndexPath),
              WorkspaceSidebarTree.canMove(node: sourceNode, toDirectory: target.directory) else {
            setHighlightedDropRow(nil)
            return UICollectionViewDropProposal(operation: .cancel)
        }
        setHighlightedDropRow(target.rowID)
        return UICollectionViewDropProposal(operation: .move, intent: .insertIntoDestinationIndexPath)
    }

    func collectionView(_ collectionView: UICollectionView, dropSessionDidExit session: UIDropSession) {
        setHighlightedDropRow(nil)
    }

    func collectionView(_ collectionView: UICollectionView, dropSessionDidEnd session: UIDropSession) {
        setHighlightedDropRow(nil)
    }

    func collectionView(
        _ collectionView: UICollectionView,
        performDropWith coordinator: UICollectionViewDropCoordinator
    ) {
        defer { setHighlightedDropRow(nil) }
        guard let sourceNode = coordinator.items.first?.dragItem.localObject as? WorkspaceSidebarNode,
              let target = resolveDropTarget(at: coordinator.destinationIndexPath),
              WorkspaceSidebarTree.canMove(node: sourceNode, toDirectory: target.directory) else {
            return
        }
        onMoveNode?(sourceNode, target.directory, target.targetNodeID)
    }
}
