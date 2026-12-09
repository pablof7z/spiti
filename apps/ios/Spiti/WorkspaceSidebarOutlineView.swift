import SwiftUI
import UIKit

struct WorkspaceSidebarOutlineView: UIViewControllerRepresentable {
    let tree: [WorkspaceSidebarNode]
    let pinnedItems: [WorkspaceEntrySummary]
    let rootIcon: String?
    @Binding var selection: WorkspaceSidebarSelection?
    @Binding var expandedNodeIDs: Set<String>
    let onSelect: (WorkspaceSidebarSelection) -> Void
    let onOpenPinned: (WorkspaceEntrySummary) -> Void
    let onSetPinned: (String, Bool) -> Void
    let onCreateNote: (String) -> Void
    let onDeleteNotes: ([String]) -> Void
    let onMoveNode: (WorkspaceSidebarNode, String, String?) -> Void

    func makeUIViewController(context: Context) -> WorkspaceSidebarOutlineController {
        let controller = WorkspaceSidebarOutlineController()
        controller.onSelect = onSelect
        controller.onOpenPinned = onOpenPinned
        controller.onSetPinned = onSetPinned
        controller.onCreateNote = onCreateNote
        controller.onDeleteNotes = onDeleteNotes
        controller.onMoveNode = onMoveNode
        controller.onExpandedChange = { updated in
            if expandedNodeIDs != updated {
                expandedNodeIDs = updated
            }
        }
        controller.update(
            tree: tree,
            pinnedItems: pinnedItems,
            rootIcon: rootIcon,
            selection: selection,
            expandedNodeIDs: expandedNodeIDs
        )
        return controller
    }

    func updateUIViewController(_ controller: WorkspaceSidebarOutlineController, context: Context) {
        controller.onSelect = onSelect
        controller.onOpenPinned = onOpenPinned
        controller.onSetPinned = onSetPinned
        controller.onCreateNote = onCreateNote
        controller.onDeleteNotes = onDeleteNotes
        controller.onMoveNode = onMoveNode
        controller.onExpandedChange = { updated in
            if expandedNodeIDs != updated {
                expandedNodeIDs = updated
            }
        }
        controller.update(
            tree: tree,
            pinnedItems: pinnedItems,
            rootIcon: rootIcon,
            selection: selection,
            expandedNodeIDs: expandedNodeIDs
        )
    }
}

private final class ModifierFlagsTrackingGestureRecognizer: UIGestureRecognizer {
    var latestModifierFlags: UIKeyModifierFlags = []

    override init(target: Any?, action: Selector?) {
        super.init(target: target, action: action)
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        latestModifierFlags = event.modifierFlags
        state = .failed
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        latestModifierFlags = event.modifierFlags
        state = .failed
    }
}

enum WorkspaceSidebarDropTargetKind: Equatable {
    case topNonHome
    case home
    case pinnedSection
    case note(WorkspaceSidebarNode)
    case notesEmptyArea
    case outsideDropArea
}

enum WorkspaceSidebarDropPayload: Equatable {
    case notes([WorkspaceSidebarNode])
    case pinned([String])
}

enum WorkspaceSidebarDropDecision: Equatable {
    case pin(paths: [String])
    case unpin(paths: [String])
    case move(node: WorkspaceSidebarNode, toDirectory: String, targetNodeID: String?)
}

enum WorkspaceSidebarDropLogic {
    static func decide(
        payload: WorkspaceSidebarDropPayload,
        target: WorkspaceSidebarDropTargetKind,
        pinnedPathsLower: Set<String>
    ) -> WorkspaceSidebarDropDecision? {
        switch payload {
        case .notes(let nodes):
            guard !nodes.isEmpty else { return nil }
            switch target {
            case .pinnedSection:
                var seen = Set<String>()
                let unpinned = nodes.map(\.notePath).filter { path in
                    let lower = path.lowercased()
                    return !pinnedPathsLower.contains(lower) && seen.insert(lower).inserted
                }
                return unpinned.isEmpty ? nil : .pin(paths: unpinned)

            case .home, .notesEmptyArea:
                guard nodes.count == 1, let source = nodes.first,
                      WorkspaceSidebarTree.canMove(node: source, toDirectory: "") else {
                    return nil
                }
                return .move(node: source, toDirectory: "", targetNodeID: nil)

            case .note(let targetNode):
                guard nodes.count == 1, let source = nodes.first,
                      WorkspaceSidebarTree.canMove(node: source, toDirectory: targetNode.childDirectory) else {
                    return nil
                }
                return .move(node: source, toDirectory: targetNode.childDirectory, targetNodeID: targetNode.id)

            case .topNonHome, .outsideDropArea:
                return nil
            }

        case .pinned(let paths):
            var seen = Set<String>()
            let existingPinned = paths.filter { path in
                let lower = path.lowercased()
                return pinnedPathsLower.contains(lower) && seen.insert(lower).inserted
            }
            guard !existingPinned.isEmpty else { return nil }
            switch target {
            case .note, .notesEmptyArea:
                return .unpin(paths: existingPinned)
            case .home, .topNonHome, .pinnedSection, .outsideDropArea:
                return nil
            }
        }
    }
}

private enum SidebarDragItem {
    case note(WorkspaceSidebarNode)
    case pinned(String)
}

final class WorkspaceSidebarOutlineController: UIViewController,
    UICollectionViewDelegate,
    UICollectionViewDragDelegate,
    UICollectionViewDropDelegate,
    UIGestureRecognizerDelegate {

    private enum Section: Int, Hashable {
        case top
        case pinned
        case notes
    }

    private enum RowID: Hashable {
        case home
        case calendar
        case todos
        case contacts
        case search
        case pinned(String)
        case pinnedDropPlaceholder
        case note(String)
    }

    var onSelect: ((WorkspaceSidebarSelection) -> Void)?
    var onOpenPinned: ((WorkspaceEntrySummary) -> Void)?
    var onSetPinned: ((String, Bool) -> Void)?
    var onCreateNote: ((String) -> Void)?
    var onDeleteNotes: (([String]) -> Void)?
    var onMoveNode: ((WorkspaceSidebarNode, String, String?) -> Void)?
    var onExpandedChange: ((Set<String>) -> Void)?

    private var collectionView: UICollectionView!
    private var dataSource: UICollectionViewDiffableDataSource<Section, RowID>!
    private lazy var modifierTracker: ModifierFlagsTrackingGestureRecognizer = {
        let recognizer = ModifierFlagsTrackingGestureRecognizer(target: nil, action: nil)
        recognizer.delegate = self
        return recognizer
    }()

    private var currentTree: [WorkspaceSidebarNode] = []
    private var currentPinnedItems: [WorkspaceEntrySummary] = []
    private var pinnedByPath: [String: WorkspaceEntrySummary] = [:]
    private var pinnedPathsLower: Set<String> = []
    private var rootIcon: String?
    private var nodeByID: [String: WorkspaceSidebarNode] = [:]
    private var nodeIDByLowerPath: [String: String] = [:]
    private var currentSelection: WorkspaceSidebarSelection?
    private var lastSelectedPinnedPath: String?
    private var multiSelectedNoteIDs: Set<String> = []
    private var selectionAnchorNoteID: String?
    private var expandedNodeIDs: Set<String> = []
    private var highlightedDropRowID: RowID?
    private var isLocalNoteDragActive = false
    private var isShowingPinnedDropZone = false
    private var isPinnedSectionDropTargeted = false
    private var isNotesSectionUnpinTargeted = false
    private var isApplyingProgrammaticState = false

    override var canBecomeFirstResponder: Bool { true }

    override var keyCommands: [UIKeyCommand]? {
        guard multiSelectedNoteIDs.count > 1 else { return nil }
        return [
            UIKeyCommand(
                input: "\u{8}",
                modifierFlags: .command,
                action: #selector(handleDeleteSelectedNotesShortcut)
            ),
            UIKeyCommand(
                input: UIKeyCommand.inputDelete,
                modifierFlags: [],
                action: #selector(handleDeleteSelectedNotesShortcut)
            ),
        ]
    }

    @objc private func handleDeleteSelectedNotesShortcut() {
        let paths = orderedSelectedNotePaths()
        guard !paths.isEmpty else { return }
        onDeleteNotes?(paths)
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        true
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        configureCollectionView()
        configureDataSource()
        applySnapshots(treeChanged: true, pinnedChanged: true)
        syncCollectionViewSelection()
    }

    func update(
        tree: [WorkspaceSidebarNode],
        pinnedItems: [WorkspaceEntrySummary],
        rootIcon: String?,
        selection: WorkspaceSidebarSelection?,
        expandedNodeIDs: Set<String>
    ) {
        let treeChanged = (tree != currentTree || rootIcon != self.rootIcon)
        let pinnedChanged = (pinnedItems != currentPinnedItems)
        let expandedChanged = (expandedNodeIDs != self.expandedNodeIDs)
        let selectionChanged = (selection != currentSelection)

        currentTree = tree
        currentPinnedItems = pinnedItems
        pinnedByPath = Dictionary(uniqueKeysWithValues: pinnedItems.map { ($0.path, $0) })
        pinnedPathsLower = Set(pinnedItems.map { $0.path.lowercased() })
        if !pinnedItems.isEmpty {
            isShowingPinnedDropZone = false
        }
        self.rootIcon = rootIcon
        currentSelection = selection
        self.expandedNodeIDs = expandedNodeIDs
        rebuildNodeIndex(from: tree)
        multiSelectedNoteIDs = multiSelectedNoteIDs.filter { nodeByID[$0] != nil }
        if selectionChanged {
            multiSelectedNoteIDs.removeAll()
            if case .note(let path) = selection {
                selectionAnchorNoteID = nodeIDByLowerPath[path.lowercased()]
            } else {
                selectionAnchorNoteID = nil
            }
        }

        if let pinnedPath = lastSelectedPinnedPath {
            let stillPinned = pinnedByPath[pinnedPath] != nil
            let stillMatchesSelection: Bool
            switch selection {
            case .home:
                stillMatchesSelection = pinnedPath.caseInsensitiveCompare(WorkspacePath.rootReadme) == .orderedSame
            case .note(let path):
                stillMatchesSelection = pinnedPath.caseInsensitiveCompare(path) == .orderedSame
            case .contacts:
                stillMatchesSelection = WorkspacePath.isCRMPath(pinnedPath)
            case .calendar, .todos, .search, .newDraft, .none:
                stillMatchesSelection = false
            }
            if !stillPinned || (selectionChanged && !stillMatchesSelection) {
                lastSelectedPinnedPath = nil
            }
        }

        guard isViewLoaded else { return }
        if treeChanged || pinnedChanged || expandedChanged {
            applySnapshots(treeChanged: treeChanged, pinnedChanged: pinnedChanged)
        }
        if selectionChanged || treeChanged || pinnedChanged || expandedChanged {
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

    private func section(forIndex sectionIndex: Int) -> Section? {
        guard let dataSource else { return nil }
        let sections = dataSource.snapshot().sectionIdentifiers
        guard sectionIndex >= 0, sectionIndex < sections.count else { return nil }
        return sections[sectionIndex]
    }

    private func configureCollectionView() {
        let layout = UICollectionViewCompositionalLayout { [weak self] sectionIndex, layoutEnvironment in
            let sectionKind = self?.section(forIndex: sectionIndex)
            var config = UICollectionLayoutListConfiguration(appearance: .sidebar)
            config.backgroundColor = .clear
            config.showsSeparators = false
            switch sectionKind {
            case .pinned, .notes:
                config.headerMode = .supplementary
            case .top, .none:
                config.headerMode = .none
            }
            let section = NSCollectionLayoutSection.list(using: config, layoutEnvironment: layoutEnvironment)
            #if targetEnvironment(macCatalyst)
            let isAccessibility = self?.traitCollection.preferredContentSizeCategory.isAccessibilityCategory ?? false
            if !isAccessibility {
                section.interGroupSpacing = 1
                switch sectionKind {
                case .top:
                    section.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 8, bottom: 8, trailing: 8)
                case .pinned:
                    section.contentInsets = NSDirectionalEdgeInsets(top: 2, leading: 8, bottom: 8, trailing: 8)
                case .notes, .none:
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
        collectionView.allowsMultipleSelection = true
        collectionView.alwaysBounceVertical = true
        collectionView.addGestureRecognizer(modifierTracker)
        view.addSubview(collectionView)
    }

    private func configureDataSource() {
        let cellRegistration = UICollectionView.CellRegistration<UICollectionViewListCell, RowID> { [weak self] cell, _, itemID in
            self?.configureCell(cell, for: itemID)
        }

        let headerRegistration = UICollectionView.SupplementaryRegistration<UICollectionViewListCell>(
            elementKind: UICollectionView.elementKindSectionHeader
        ) { [weak self] headerView, _, indexPath in
            let sectionKind = self?.section(forIndex: indexPath.section)
            headerView.accessibilityIdentifier = (sectionKind == .pinned)
                ? "sidebar-section-pinned"
                : "sidebar-section-notes"
            headerView.accessories = []
            headerView.configurationUpdateHandler = { [weak self] cell, state in
                guard let self, let listCell = cell as? UICollectionViewListCell else { return }
                let isPinnedHeader = (sectionKind == .pinned)
                let isPinnedTargeted = isPinnedHeader && self.isPinnedSectionDropTargeted
                let isUnpinTargeted = (sectionKind == .notes) && self.isNotesSectionUnpinTargeted
                let isAccessibility = self.traitCollection.preferredContentSizeCategory.isAccessibilityCategory
                let accent = UIColor.spitiAccent

                var content = UIListContentConfiguration.sidebarHeader()
                if isUnpinTargeted {
                    content.text = "Drop to unpin"
                    content.image = UIImage(systemName: "pin.slash")
                } else if isPinnedTargeted {
                    content.text = self.currentPinnedItems.isEmpty ? "Pinned" : "Pinned — Drop to pin"
                    content.image = UIImage(systemName: "pin.fill")
                } else {
                    content.text = isPinnedHeader ? "Pinned" : "Notes"
                    content.image = nil
                }

                #if targetEnvironment(macCatalyst)
                if !isAccessibility {
                    content.textProperties.font = .systemFont(ofSize: 11, weight: .semibold)
                    content.imageProperties.preferredSymbolConfiguration = UIImage.SymbolConfiguration(
                        pointSize: 11,
                        weight: .semibold
                    )
                    content.imageToTextPadding = 5
                    content.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 6, leading: 8, bottom: 2, trailing: 8)
                }
                #endif

                if isPinnedTargeted || isUnpinTargeted {
                    content.textProperties.color = accent
                    content.imageProperties.tintColor = accent
                }
                listCell.contentConfiguration = content

                var bg = UIBackgroundConfiguration.clear().updated(for: state)
                #if targetEnvironment(macCatalyst)
                bg.cornerRadius = 6
                #else
                bg.cornerRadius = 8
                #endif
                if (isPinnedTargeted && !self.currentPinnedItems.isEmpty) || isUnpinTargeted {
                    bg.backgroundColor = accent.withAlphaComponent(0.14)
                    bg.strokeColor = accent
                    bg.strokeWidth = 1.25
                } else {
                    bg.backgroundColor = .clear
                    bg.strokeWidth = 0
                }
                listCell.backgroundConfiguration = bg
            }
            headerView.setNeedsUpdateConfiguration()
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
            icon = rootIcon
            accessibilityID = "sidebar-home"
            hasChildren = false
        case .calendar:
            title = "Calendar"
            systemImage = "calendar"
            icon = nil
            accessibilityID = "sidebar-calendar"
            hasChildren = false
        case .todos:
            title = "Todos"
            systemImage = "checklist"
            icon = nil
            accessibilityID = "sidebar-todos"
            hasChildren = false
        case .contacts:
            title = "Contacts"
            systemImage = "person.crop.circle"
            icon = nil
            accessibilityID = "sidebar-contacts"
            hasChildren = false
        case .search:
            title = "Search"
            systemImage = "magnifyingglass"
            icon = nil
            accessibilityID = "sidebar-search"
            hasChildren = false
        case .pinned(let path):
            let entry = pinnedByPath[path]
            title = entry?.title ?? WorkspacePath.displayName(for: path)
            icon = entry?.icon
            if path.caseInsensitiveCompare(WorkspacePath.rootReadme) == .orderedSame {
                systemImage = "house"
            } else if entry?.isContact == true {
                systemImage = "person.crop.circle"
            } else if let nodeID = nodeIDByLowerPath[path.lowercased()], let node = nodeByID[nodeID] {
                systemImage = node.systemImage
            } else {
                systemImage = "pin"
            }
            accessibilityID = "sidebar-pinned-\(path)"
            hasChildren = false
        case .pinnedDropPlaceholder:
            title = "Drop to pin"
            systemImage = "pin"
            icon = nil
            accessibilityID = "sidebar-pinned-drop-zone"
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
            let isPlaceholder = (itemID == .pinnedDropPlaceholder)
            let isPinnedRow = {
                if case .pinned = itemID { return true }
                return false
            }()
            let isDropTarget = (self.highlightedDropRowID == itemID)
                || (isPlaceholder && self.isPinnedSectionDropTargeted)
            let isPinnedSectionAmbientTarget = isPinnedRow && self.isPinnedSectionDropTargeted
            let isSelected = state.isSelected && !isPlaceholder

            var content = UIListContentConfiguration.sidebarCell()
            content.text = title
            let effectiveSystemImage = (isPlaceholder && self.isPinnedSectionDropTargeted) ? "pin.fill" : systemImage
            content.image = icon.map { Self.emojiImage($0, pointSize: isAccessibility ? 20 : 15) }
                ?? UIImage(systemName: effectiveSystemImage)
            content.textProperties.numberOfLines = isAccessibility ? 3 : 1
            content.textProperties.lineBreakMode = .byTruncatingTail

            #if targetEnvironment(macCatalyst)
            if !isAccessibility {
                content.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 3, leading: 6, bottom: 3, trailing: 8)
                content.imageToTextPadding = 6
                let isEmphasized = isSelected || (isPlaceholder && self.isPinnedSectionDropTargeted)
                content.textProperties.font = .systemFont(ofSize: 13, weight: isEmphasized ? .medium : .regular)
                content.imageProperties.preferredSymbolConfiguration = UIImage.SymbolConfiguration(
                    pointSize: 13,
                    weight: isEmphasized ? .medium : .regular
                )
                content.imageProperties.reservedLayoutSize = CGSize(width: 18, height: 18)
            } else {
                content.imageProperties.reservedLayoutSize = CGSize(width: 24, height: 24)
            }
            #else
            content.imageProperties.reservedLayoutSize = CGSize(width: 22, height: 22)
            #endif

            let accent = UIColor.spitiAccent
            if isPlaceholder {
                content.textProperties.color = self.isPinnedSectionDropTargeted ? accent : .secondaryLabel
                content.imageProperties.tintColor = accent
            } else if isSelected && !isDropTarget {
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
            } else if isPlaceholder {
                bg.backgroundColor = accent.withAlphaComponent(0.06)
                bg.strokeColor = accent.withAlphaComponent(0.35)
                bg.strokeWidth = 1.0
            } else if isSelected {
                bg.backgroundColor = accent
                bg.strokeWidth = 0
            } else if isPinnedSectionAmbientTarget {
                bg.backgroundColor = accent.withAlphaComponent(0.10)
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

    private var shouldShowPinnedSection: Bool {
        !currentPinnedItems.isEmpty || isShowingPinnedDropZone
    }

    private func isPathPinned(_ path: String) -> Bool {
        pinnedPathsLower.contains(path.lowercased())
    }

    private func setShowingPinnedDropZone(_ showing: Bool, animated: Bool) {
        guard isShowingPinnedDropZone != showing else { return }
        isShowingPinnedDropZone = showing
        guard isViewLoaded else { return }
        syncPinnedSectionOnly(animated: animated)
    }

    private func syncPinnedSectionOnly(animated: Bool) {
        isApplyingProgrammaticState = true
        defer { isApplyingProgrammaticState = false }

        let showPinned = shouldShowPinnedSection
        var mainSnapshot = dataSource.snapshot()
        if showPinned && !mainSnapshot.sectionIdentifiers.contains(.pinned) {
            if mainSnapshot.sectionIdentifiers.contains(.top) {
                mainSnapshot.insertSections([.pinned], afterSection: .top)
            } else {
                mainSnapshot.appendSections([.pinned])
            }
            dataSource.apply(mainSnapshot, animatingDifferences: animated)
        } else if !showPinned && mainSnapshot.sectionIdentifiers.contains(.pinned) {
            mainSnapshot.deleteSections([.pinned])
            dataSource.apply(mainSnapshot, animatingDifferences: animated)
            return
        }

        if showPinned {
            var pinnedSnapshot = NSDiffableDataSourceSectionSnapshot<RowID>()
            if currentPinnedItems.isEmpty {
                pinnedSnapshot.append([.pinnedDropPlaceholder])
            } else {
                pinnedSnapshot.append(currentPinnedItems.map { RowID.pinned($0.path) })
            }
            dataSource.apply(pinnedSnapshot, to: .pinned, animatingDifferences: animated)
        }
    }

    private func applySnapshots(treeChanged: Bool, pinnedChanged: Bool) {
        isApplyingProgrammaticState = true
        defer { isApplyingProgrammaticState = false }

        let showPinned = shouldShowPinnedSection
        let desiredSections: [Section] = showPinned
            ? [.top, .pinned, .notes]
            : [.top, .notes]
        var mainSnapshot = dataSource.snapshot()
        if mainSnapshot.sectionIdentifiers.isEmpty {
            mainSnapshot.appendSections(desiredSections)
            dataSource.apply(mainSnapshot, animatingDifferences: false)
        } else if mainSnapshot.sectionIdentifiers != desiredSections {
            if showPinned && !mainSnapshot.sectionIdentifiers.contains(.pinned) {
                if mainSnapshot.sectionIdentifiers.contains(.top) {
                    mainSnapshot.insertSections([.pinned], afterSection: .top)
                } else {
                    mainSnapshot.appendSections([.pinned])
                }
                dataSource.apply(mainSnapshot, animatingDifferences: false)
            } else if !showPinned && mainSnapshot.sectionIdentifiers.contains(.pinned) {
                mainSnapshot.deleteSections([.pinned])
                dataSource.apply(mainSnapshot, animatingDifferences: false)
            } else {
                mainSnapshot.deleteAllItems()
                mainSnapshot.appendSections(desiredSections)
                dataSource.apply(mainSnapshot, animatingDifferences: false)
            }
        }

        var topSnapshot = NSDiffableDataSourceSectionSnapshot<RowID>()
        topSnapshot.append([.home, .calendar, .todos, .contacts, .search])
        dataSource.apply(topSnapshot, to: .top, animatingDifferences: false)

        if showPinned {
            var pinnedSnapshot = NSDiffableDataSourceSectionSnapshot<RowID>()
            if currentPinnedItems.isEmpty {
                pinnedSnapshot.append([.pinnedDropPlaceholder])
            } else {
                pinnedSnapshot.append(currentPinnedItems.map { RowID.pinned($0.path) })
            }
            dataSource.apply(pinnedSnapshot, to: .pinned, animatingDifferences: false)
        }

        applyNotesSectionSnapshot()

        if treeChanged || pinnedChanged {
            var itemsToReconfigure: [RowID] = [.home]
            itemsToReconfigure.append(contentsOf: currentPinnedItems.map { RowID.pinned($0.path) })
            if treeChanged {
                itemsToReconfigure.append(contentsOf: nodeByID.keys.map { RowID.note($0) })
            }
            if !itemsToReconfigure.isEmpty {
                var current = dataSource.snapshot()
                let existing = itemsToReconfigure.filter { current.indexOfItem($0) != nil }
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
            if let pinnedPath = lastSelectedPinnedPath,
               pinnedPath.caseInsensitiveCompare(WorkspacePath.rootReadme) == .orderedSame,
               pinnedByPath[pinnedPath] != nil {
                return .pinned(pinnedPath)
            }
            return .home
        case .calendar:
            return .calendar
        case .todos:
            return .todos
        case .contacts:
            if let pinnedPath = lastSelectedPinnedPath,
               WorkspacePath.isCRMPath(pinnedPath),
               pinnedByPath[pinnedPath] != nil {
                return .pinned(pinnedPath)
            }
            return .contacts
        case .search:
            return .search
        case .note(let path):
            if let pinnedPath = lastSelectedPinnedPath,
               pinnedPath.caseInsensitiveCompare(path) == .orderedSame,
               pinnedByPath[pinnedPath] != nil {
                return .pinned(pinnedPath)
            }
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

        let targetIndexPaths: [IndexPath]
        if multiSelectedNoteIDs.count > 1 {
            targetIndexPaths = multiSelectedNoteIDs.compactMap { dataSource.indexPath(for: .note($0)) }
        } else if let targetRow = rowID(for: currentSelection),
                  let targetIndexPath = dataSource.indexPath(for: targetRow) {
            targetIndexPaths = [targetIndexPath]
        } else {
            targetIndexPaths = []
        }

        let targetSet = Set(targetIndexPaths)
        let selectedIndexPaths = collectionView.indexPathsForSelectedItems ?? []
        for existing in selectedIndexPaths where !targetSet.contains(existing) {
            collectionView.deselectItem(at: existing, animated: false)
        }
        for target in targetIndexPaths where !selectedIndexPaths.contains(target) {
            collectionView.selectItem(at: target, animated: false, scrollPosition: [])
        }
    }

    private func orderedSelectedNodes() -> [WorkspaceSidebarNode] {
        let selectedIndexPaths = (collectionView.indexPathsForSelectedItems ?? []).sorted()
        var nodes: [WorkspaceSidebarNode] = []
        var seen = Set<String>()
        for indexPath in selectedIndexPaths {
            guard let itemID = dataSource.itemIdentifier(for: indexPath),
                  case .note(let id) = itemID,
                  let node = nodeByID[id],
                  seen.insert(node.notePath.lowercased()).inserted else {
                continue
            }
            nodes.append(node)
        }
        return nodes
    }

    private func orderedSelectedNotePaths() -> [String] {
        orderedSelectedNodes().map(\.notePath)
    }

    private func applyMultiSelection(noteIDs: Set<String>) {
        isApplyingProgrammaticState = true
        defer { isApplyingProgrammaticState = false }
        multiSelectedNoteIDs = noteIDs
        let targetIndexPaths = Set(noteIDs.compactMap { dataSource.indexPath(for: .note($0)) })
        for existing in collectionView.indexPathsForSelectedItems ?? [] where !targetIndexPaths.contains(existing) {
            collectionView.deselectItem(at: existing, animated: false)
        }
        for target in targetIndexPaths {
            collectionView.selectItem(at: target, animated: false, scrollPosition: [])
        }
        if noteIDs.count > 1 {
            becomeFirstResponder()
        }
    }

    private func selectSingleRow(at indexPath: IndexPath, itemID: RowID) {
        multiSelectedNoteIDs.removeAll()
        isApplyingProgrammaticState = true
        for existing in collectionView.indexPathsForSelectedItems ?? [] where existing != indexPath {
            collectionView.deselectItem(at: existing, animated: false)
        }
        collectionView.selectItem(at: indexPath, animated: false, scrollPosition: [])
        isApplyingProgrammaticState = false

        switch itemID {
        case .home:
            lastSelectedPinnedPath = nil
            selectionAnchorNoteID = nil
            onSelect?(.home)
        case .calendar:
            lastSelectedPinnedPath = nil
            selectionAnchorNoteID = nil
            onSelect?(.calendar)
        case .todos:
            lastSelectedPinnedPath = nil
            selectionAnchorNoteID = nil
            onSelect?(.todos)
        case .contacts:
            lastSelectedPinnedPath = nil
            selectionAnchorNoteID = nil
            onSelect?(.contacts)
        case .search:
            lastSelectedPinnedPath = nil
            selectionAnchorNoteID = nil
            onSelect?(.search)
        case .pinned(let path):
            lastSelectedPinnedPath = path
            selectionAnchorNoteID = nil
            if let entry = pinnedByPath[path] {
                onOpenPinned?(entry)
            }
        case .pinnedDropPlaceholder:
            break
        case .note(let id):
            lastSelectedPinnedPath = nil
            selectionAnchorNoteID = id
            if let node = nodeByID[id] {
                onSelect?(.note(path: node.notePath))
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

    private func refreshSectionHeader(_ section: Section) {
        guard let sectionIndex = dataSource.snapshot().indexOfSection(section),
              let header = collectionView.supplementaryView(
                  forElementKind: UICollectionView.elementKindSectionHeader,
                  at: IndexPath(item: 0, section: sectionIndex)
              ) as? UICollectionViewListCell else {
            return
        }
        header.setNeedsUpdateConfiguration()
    }

    private func refreshPinnedCells() {
        guard let sectionIndex = dataSource.snapshot().indexOfSection(.pinned) else { return }
        let count = collectionView.numberOfItems(inSection: sectionIndex)
        for item in 0..<count {
            if let cell = collectionView.cellForItem(at: IndexPath(item: item, section: sectionIndex)) {
                cell.setNeedsUpdateConfiguration()
            }
        }
    }

    private func setPinnedSectionDropTargeted(_ targeted: Bool) {
        guard isPinnedSectionDropTargeted != targeted else { return }
        isPinnedSectionDropTargeted = targeted
        refreshSectionHeader(.pinned)
        refreshPinnedCells()
    }

    private func setNotesSectionUnpinTargeted(_ targeted: Bool) {
        guard isNotesSectionUnpinTargeted != targeted else { return }
        isNotesSectionUnpinTargeted = targeted
        refreshSectionHeader(.notes)
    }

    private func clearDropHighlights() {
        setHighlightedDropRow(nil)
        setPinnedSectionDropTargeted(false)
        setNotesSectionUnpinTargeted(false)
    }

    // MARK: - UICollectionViewDelegate

    func collectionView(_ collectionView: UICollectionView, shouldSelectItemAt indexPath: IndexPath) -> Bool {
        guard let itemID = dataSource.itemIdentifier(for: indexPath) else { return true }
        return itemID != .pinnedDropPlaceholder
    }

    func collectionView(_ collectionView: UICollectionView, shouldDeselectItemAt indexPath: IndexPath) -> Bool {
        guard !isApplyingProgrammaticState else { return true }
        guard let itemID = dataSource.itemIdentifier(for: indexPath) else { return true }
        let modifiers = modifierTracker.latestModifierFlags
        let isCommand = modifiers.contains(.command)
        let isShift = modifiers.contains(.shift)

        if case .note(let id) = itemID {
            if isCommand {
                var updated = currentMultiSelectedNoteIDs()
                if updated.count > 1 {
                    updated.remove(id)
                    multiSelectedNoteIDs = updated.count > 1 ? updated : []
                    return true
                }
                return false
            }
            if isShift {
                handleShiftSelection(to: indexPath, targetNoteID: id)
                return false
            }
            if multiSelectedNoteIDs.count > 1 {
                selectSingleRow(at: indexPath, itemID: itemID)
                return false
            }
        }
        return false
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        guard !isApplyingProgrammaticState else { return }
        guard let itemID = dataSource.itemIdentifier(for: indexPath) else { return }
        let modifiers = modifierTracker.latestModifierFlags
        let isShift = modifiers.contains(.shift)
        let isCommand = modifiers.contains(.command)

        if case .note(let id) = itemID {
            if isShift {
                handleShiftSelection(to: indexPath, targetNoteID: id)
                return
            }
            if isCommand {
                var updated = currentMultiSelectedNoteIDs()
                updated.insert(id)
                selectionAnchorNoteID = id
                if updated.count > 1 {
                    applyMultiSelection(noteIDs: updated)
                    return
                }
            }
        }

        selectSingleRow(at: indexPath, itemID: itemID)
    }

    private func currentMultiSelectedNoteIDs() -> Set<String> {
        if !multiSelectedNoteIDs.isEmpty {
            return multiSelectedNoteIDs
        }
        if case .note(let path) = currentSelection,
           let id = nodeIDByLowerPath[path.lowercased()] {
            return [id]
        }
        return []
    }

    private func handleShiftSelection(to indexPath: IndexPath, targetNoteID: String) {
        let anchorID = selectionAnchorNoteID ?? {
            if case .note(let path) = currentSelection {
                return nodeIDByLowerPath[path.lowercased()]
            }
            return nil
        }()

        guard let anchorID,
              let anchorIndexPath = dataSource.indexPath(for: .note(anchorID)),
              anchorIndexPath.section == indexPath.section else {
            selectSingleRow(at: indexPath, itemID: .note(targetNoteID))
            return
        }

        let lower = min(anchorIndexPath.item, indexPath.item)
        let upper = max(anchorIndexPath.item, indexPath.item)
        var rangedIDs: Set<String> = []
        for row in lower...upper {
            let candidate = IndexPath(item: row, section: indexPath.section)
            if let candidateItem = dataSource.itemIdentifier(for: candidate),
               case .note(let candidateID) = candidateItem {
                rangedIDs.insert(candidateID)
            }
        }
        if rangedIDs.count <= 1 {
            selectSingleRow(at: indexPath, itemID: .note(targetNoteID))
        } else {
            applyMultiSelection(noteIDs: rangedIDs)
        }
    }

    func collectionView(
        _ collectionView: UICollectionView,
        contextMenuConfigurationForItemAt indexPath: IndexPath,
        point: CGPoint
    ) -> UIContextMenuConfiguration? {
        guard let itemID = dataSource.itemIdentifier(for: indexPath) else { return nil }
        switch itemID {
        case .calendar, .todos, .contacts, .search, .pinnedDropPlaceholder:
            return nil
        case .pinned(let path):
            guard let entry = pinnedByPath[path] else { return nil }
            return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
                let open = UIAction(title: "Open", image: UIImage(systemName: entry.isContact ? "person.crop.circle" : "doc.text")) { _ in
                    self?.lastSelectedPinnedPath = path
                    self?.onOpenPinned?(entry)
                }
                let unpin = UIAction(title: "Unpin", image: UIImage(systemName: "pin.slash")) { _ in
                    self?.onSetPinned?(path, false)
                }
                return UIMenu(children: [open, unpin])
            }
        case .home:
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
            if multiSelectedNoteIDs.count > 1 && multiSelectedNoteIDs.contains(id) {
                let paths = orderedSelectedNotePaths()
                let count = paths.count
                return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
                    let deleteAll = UIAction(
                        title: "Delete \(count) Notes",
                        image: UIImage(systemName: "trash"),
                        attributes: .destructive
                    ) { _ in
                        self?.onDeleteNotes?(paths)
                    }
                    return UIMenu(children: [deleteAll])
                }
            }

            let isPinned = isPathPinned(node.notePath)
            return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
                var actions: [UIAction] = [
                    UIAction(title: "Open", image: UIImage(systemName: node.systemImage)) { _ in
                        self?.lastSelectedPinnedPath = nil
                        self?.onSelect?(.note(path: node.notePath))
                    },
                    UIAction(
                        title: isPinned ? "Unpin" : "Pin",
                        image: UIImage(systemName: isPinned ? "pin.slash" : "pin")
                    ) { _ in
                        self?.onSetPinned?(node.notePath, !isPinned)
                    },
                    UIAction(title: "New note in \(node.title)", image: UIImage(systemName: "plus")) { _ in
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
                let deleteAction = UIAction(
                    title: "Delete",
                    image: UIImage(systemName: "trash"),
                    attributes: .destructive
                ) { _ in
                    self?.onDeleteNotes?([node.notePath])
                }
                return UIMenu(children: [
                    UIMenu(options: .displayInline, children: actions),
                    deleteAction,
                ])
            }
        }
    }

    // MARK: - UICollectionViewDragDelegate

    func collectionView(
        _ collectionView: UICollectionView,
        itemsForBeginning session: UIDragSession,
        at indexPath: IndexPath
    ) -> [UIDragItem] {
        guard let itemID = dataSource.itemIdentifier(for: indexPath) else {
            return []
        }
        switch itemID {
        case .note(let id):
            if multiSelectedNoteIDs.count > 1 && multiSelectedNoteIDs.contains(id) {
                let nodes = orderedSelectedNodes()
                if !nodes.isEmpty {
                    return nodes.map { node in
                        let provider = NSItemProvider(object: node.notePath as NSString)
                        let dragItem = UIDragItem(itemProvider: provider)
                        dragItem.localObject = SidebarDragItem.note(node)
                        return dragItem
                    }
                }
            }
            guard let node = nodeByID[id] else { return [] }
            let provider = NSItemProvider(object: node.notePath as NSString)
            let dragItem = UIDragItem(itemProvider: provider)
            dragItem.localObject = SidebarDragItem.note(node)
            return [dragItem]

        case .pinned(let path):
            guard pinnedByPath[path] != nil else { return [] }
            let provider = NSItemProvider(object: path as NSString)
            let dragItem = UIDragItem(itemProvider: provider)
            dragItem.localObject = SidebarDragItem.pinned(path)
            return [dragItem]

        case .home, .calendar, .todos, .contacts, .search, .pinnedDropPlaceholder:
            return []
        }
    }

    func collectionView(_ collectionView: UICollectionView, dragSessionWillBegin session: UIDragSession) {
        guard case .notes(let nodes)? = Self.extractDragPayload(from: session.items) else { return }
        let hasUnpinned = nodes.contains { !isPathPinned($0.notePath) }
        guard hasUnpinned else { return }
        isLocalNoteDragActive = true
        if currentPinnedItems.isEmpty {
            DispatchQueue.main.async { [weak self] in
                guard let self, self.isLocalNoteDragActive, self.currentPinnedItems.isEmpty else { return }
                self.setShowingPinnedDropZone(true, animated: true)
            }
        }
    }

    func collectionView(_ collectionView: UICollectionView, dragSessionDidEnd session: UIDragSession) {
        isLocalNoteDragActive = false
        clearDropHighlights()
        if isShowingPinnedDropZone {
            setShowingPinnedDropZone(false, animated: true)
        }
    }

    // MARK: - UICollectionViewDropDelegate

    private static func extractDragPayload(from dragItems: [UIDragItem]) -> WorkspaceSidebarDropPayload? {
        var notes: [WorkspaceSidebarNode] = []
        var pinned: [String] = []
        for item in dragItems {
            guard let payload = item.localObject as? SidebarDragItem else { continue }
            switch payload {
            case .note(let node):
                notes.append(node)
            case .pinned(let path):
                pinned.append(path)
            }
        }
        if !notes.isEmpty {
            return .notes(notes)
        }
        if !pinned.isEmpty {
            return .pinned(pinned)
        }
        return nil
    }

    func collectionView(_ collectionView: UICollectionView, canHandle session: UIDropSession) -> Bool {
        session.localDragSession != nil
            && Self.extractDragPayload(from: session.items) != nil
    }

    private func sectionHeaderFrame(for section: Section) -> CGRect? {
        guard let sectionIndex = dataSource.snapshot().indexOfSection(section) else { return nil }
        return collectionView.layoutAttributesForSupplementaryElement(
            ofKind: UICollectionView.elementKindSectionHeader,
            at: IndexPath(item: 0, section: sectionIndex)
        )?.frame
    }

    private func pinnedSectionVerticalBounds() -> ClosedRange<CGFloat>? {
        guard let sectionIndex = dataSource.snapshot().indexOfSection(.pinned) else { return nil }
        let headerFrame = sectionHeaderFrame(for: .pinned)
        let itemCount = collectionView.numberOfItems(inSection: sectionIndex)
        let firstItemFrame = itemCount > 0
            ? collectionView.layoutAttributesForItem(at: IndexPath(item: 0, section: sectionIndex))?.frame
            : nil
        let lastItemFrame = itemCount > 0
            ? collectionView.layoutAttributesForItem(at: IndexPath(item: itemCount - 1, section: sectionIndex))?.frame
            : nil

        guard let minY = [headerFrame?.minY, firstItemFrame?.minY].compactMap({ $0 }).min(),
              let rawMaxY = [headerFrame?.maxY, lastItemFrame?.maxY].compactMap({ $0 }).max() else {
            return nil
        }
        var maxY = rawMaxY + 8
        if let notesHeader = sectionHeaderFrame(for: .notes) {
            maxY = min(maxY, notesHeader.minY)
        }
        guard maxY >= minY else { return nil }
        return minY...maxY
    }

    private func notesSectionStartY() -> CGFloat? {
        if let headerFrame = sectionHeaderFrame(for: .notes) {
            return headerFrame.minY
        }
        guard let sectionIndex = dataSource.snapshot().indexOfSection(.notes),
              collectionView.numberOfItems(inSection: sectionIndex) > 0 else {
            return nil
        }
        return collectionView.layoutAttributesForItem(at: IndexPath(item: 0, section: sectionIndex))?.frame.minY
    }

    private func resolveDropTarget(
        at indexPath: IndexPath?,
        location: CGPoint
    ) -> WorkspaceSidebarDropTargetKind {
        if let pinnedHeader = sectionHeaderFrame(for: .pinned),
           pinnedHeader.insetBy(dx: -8, dy: -2).contains(location) {
            return .pinnedSection
        }
        if let indexPath {
            if section(forIndex: indexPath.section) == .pinned {
                return .pinnedSection
            }
            if let itemID = dataSource.itemIdentifier(for: indexPath) {
                switch itemID {
                case .calendar, .todos, .contacts, .search:
                    return .topNonHome
                case .home:
                    return .home
                case .pinned, .pinnedDropPlaceholder:
                    return .pinnedSection
                case .note(let targetID):
                    guard let targetNode = nodeByID[targetID] else { return .outsideDropArea }
                    return .note(targetNode)
                }
            }
        }
        if let pinnedBounds = pinnedSectionVerticalBounds(), pinnedBounds.contains(location.y) {
            return .pinnedSection
        }
        if let notesStartY = notesSectionStartY(), location.y >= notesStartY {
            return .notesEmptyArea
        }
        return .outsideDropArea
    }

    func collectionView(
        _ collectionView: UICollectionView,
        dropSessionDidUpdate session: UIDropSession,
        withDestinationIndexPath destinationIndexPath: IndexPath?
    ) -> UICollectionViewDropProposal {
        guard session.localDragSession != nil,
              let payload = Self.extractDragPayload(from: session.items) else {
            clearDropHighlights()
            return UICollectionViewDropProposal(operation: .cancel)
        }

        let location = session.location(in: collectionView)
        let target = resolveDropTarget(at: destinationIndexPath, location: location)
        guard let decision = WorkspaceSidebarDropLogic.decide(
            payload: payload,
            target: target,
            pinnedPathsLower: pinnedPathsLower
        ) else {
            clearDropHighlights()
            return UICollectionViewDropProposal(operation: .cancel)
        }

        switch decision {
        case .pin:
            setHighlightedDropRow(nil)
            setNotesSectionUnpinTargeted(false)
            setPinnedSectionDropTargeted(true)
            return UICollectionViewDropProposal(operation: .copy, intent: .unspecified)

        case .unpin:
            setHighlightedDropRow(nil)
            setPinnedSectionDropTargeted(false)
            setNotesSectionUnpinTargeted(true)
            return UICollectionViewDropProposal(operation: .move, intent: .unspecified)

        case .move(_, _, let targetNodeID):
            setPinnedSectionDropTargeted(false)
            setNotesSectionUnpinTargeted(false)
            let rowID: RowID = targetNodeID.map { .note($0) } ?? .home
            setHighlightedDropRow(rowID)
            return UICollectionViewDropProposal(operation: .move, intent: .insertIntoDestinationIndexPath)
        }
    }

    func collectionView(_ collectionView: UICollectionView, dropSessionDidExit session: UIDropSession) {
        clearDropHighlights()
    }

    func collectionView(_ collectionView: UICollectionView, dropSessionDidEnd session: UIDropSession) {
        clearDropHighlights()
    }

    func collectionView(
        _ collectionView: UICollectionView,
        performDropWith coordinator: UICollectionViewDropCoordinator
    ) {
        defer { clearDropHighlights() }
        guard let payload = Self.extractDragPayload(from: coordinator.items.map(\.dragItem)) else {
            return
        }
        let location = coordinator.session.location(in: collectionView)
        let target = resolveDropTarget(at: coordinator.destinationIndexPath, location: location)
        guard let decision = WorkspaceSidebarDropLogic.decide(
            payload: payload,
            target: target,
            pinnedPathsLower: pinnedPathsLower
        ) else {
            return
        }

        switch decision {
        case .pin(let paths):
            for path in paths {
                onSetPinned?(path, true)
            }
        case .unpin(let paths):
            for path in paths {
                onSetPinned?(path, false)
            }
        case .move(let sourceNode, let directory, let targetNodeID):
            onMoveNode?(sourceNode, directory, targetNodeID)
        }
    }
}
