import SwiftUI
import UIKit

struct BlockNoteEditor: UIViewControllerRepresentable {
    let rootPath: String
    let revision: Int
    let bodyForPath: (String) -> String
    let expansionStore: ExpansionStateStore
    let roster: HouseholdRoster?
    let autoFocus: Bool
    let focusTitleTrigger: Int
    let onEditFile: (String, String) -> Void
    let onOpenSubNote: (String, MarkdownBlock) -> Void
    let onPromoteInlineSubNote: (String, MarkdownBlock, String, String) -> Void
    let onProposeChildPath: (String, String) -> String
    let onOpenLinkedTarget: (String, String, Bool) -> Void
    let onVisiblePathsChange: ([String]) -> Void
    let onFocusChange: (Bool) -> Void

    func makeUIViewController(context: Context) -> BlockNoteEditorController {
        let controller = BlockNoteEditorController()
        controller.configure(from: self)
        return controller
    }

    func updateUIViewController(_ controller: BlockNoteEditorController, context: Context) {
        controller.configure(from: self)
    }
}

@MainActor
final class BlockNoteEditorController: UIViewController,
                                       UICollectionViewDelegate,
                                       UICollectionViewDragDelegate,
                                       UICollectionViewDropDelegate {
    private enum Section: Int, Hashable {
        case outline
    }

    private struct InlinePendingDraft: Equatable {
        let parentPath: String
        let blockRawRange: NSRange
        let blockRawText: String
        let block: MarkdownBlock
        let targetPath: String
        let initialTitle: String
    }

    private var collectionView: UICollectionView!
    private var dataSource: UICollectionViewDiffableDataSource<Section, String>!
    private let keyboard = MarkdownKeyboard()
    private let haptic = UISelectionFeedbackGenerator()

    private var rootPath: String = WorkspacePath.rootReadme
    private var lastRevision: Int = -1
    private var lastExpansionRevision: Int = -1
    private var bodyForPath: (String) -> String = { _ in "" }
    private var expansionStore: ExpansionStateStore?
    private var roster: HouseholdRoster?
    private var autoFocus = false
    private var didAutoFocus = false
    private var lastFocusTitleTrigger = 0

    private var nodes: [OutlineNode] = []
    private var nodesByID: [String: OutlineNode] = [:]
    private var focusedNodeID: String?
    private var editingLinkedNodeID: String?
    private var inlinePending: InlinePendingDraft?
    private var suppressedMention: NoteMarkdown.MentionQuery?
    private var isUpdatingFromLocalEdit = false
    private var lastReportedVisiblePaths: [String] = []

    private var onEditFile: ((String, String) -> Void)?
    private var onOpenSubNote: ((String, MarkdownBlock) -> Void)?
    private var onPromoteInlineSubNote: ((String, MarkdownBlock, String, String) -> Void)?
    private var onProposeChildPath: ((String, String) -> String)?
    private var onOpenLinkedTarget: ((String, String, Bool) -> Void)?
    private var onVisiblePathsChange: (([String]) -> Void)?
    private var onFocusChange: ((Bool) -> Void)?

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground

        // Borderless, self-sizing vertical document layout (no native list-cell chrome, no separators, no swipes).
        let itemSize = NSCollectionLayoutSize(widthDimension: .fractionalWidth(1.0), heightDimension: .estimated(34))
        let item = NSCollectionLayoutItem(layoutSize: itemSize)
        let group = NSCollectionLayoutGroup.vertical(layoutSize: itemSize, subitems: [item])
        let section = NSCollectionLayoutSection(group: group)
        section.interGroupSpacing = 0
        let layout = UICollectionViewCompositionalLayout(section: section)

        collectionView = UICollectionView(frame: view.bounds, collectionViewLayout: layout)
        collectionView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        collectionView.backgroundColor = .systemBackground
        collectionView.keyboardDismissMode = .interactive
        collectionView.alwaysBounceVertical = true
        collectionView.contentInset = UIEdgeInsets(top: 10, left: 0, bottom: 200, right: 0)
        collectionView.delegate = self
        collectionView.dragInteractionEnabled = true
        collectionView.dragDelegate = self
        collectionView.dropDelegate = self
        view.addSubview(collectionView)

        let bgTap = UITapGestureRecognizer(target: self, action: #selector(handleBackgroundTap(_:)))
        bgTap.cancelsTouchesInView = false
        collectionView.addGestureRecognizer(bgTap)

        let cellReg = UICollectionView.CellRegistration<MarkdownOutlineCell, String> { [weak self] cell, _, nodeID in
            guard let self, let node = self.nodesByID[nodeID] else { return }
            let isEditingThisLinked = self.editingLinkedNodeID == nodeID
            let isPendingParent = self.isInlinePendingParent(node)
            let canMoveUp = self.canMoveNode(node, delta: -1)
            let canMoveDown = self.canMoveNode(node, delta: 1)

            cell.configure(
                node: node,
                isEditingLinked: isEditingThisLinked,
                isInlinePendingParent: isPendingParent,
                isAnyBlockFocused: self.focusedNodeID != nil,
                canMoveUp: canMoveUp,
                canMoveDown: canMoveDown,
                keyboard: self.keyboard,
                onTextChange: { [weak self] newText in
                    self?.handleNodeTextChange(nodeID: nodeID, newText: newText)
                },
                onReturn: { [weak self] splitOffset in
                    self?.handleReturn(nodeID: nodeID, splitOffset: splitOffset)
                },
                onBackspaceAtStart: { [weak self] in
                    self?.handleBackspaceAtStart(nodeID: nodeID)
                },
                onIndent: { [weak self] outdent in
                    self?.indentNode(nodeID: nodeID, outdent: outdent)
                },
                onToggleChecklist: { [weak self] in
                    self?.toggleChecklist(nodeID: nodeID)
                },
                onToggleExpand: { [weak self] in
                    self?.toggleExpand(nodeID: nodeID)
                },
                onBeginEditing: { [weak self] in
                    self?.focusedNodeID = nodeID
                    self?.updateKeyboardState()
                    self?.onFocusChange?(true)
                },
                onEndEditing: { [weak self] in
                    if self?.focusedNodeID == nodeID {
                        self?.focusedNodeID = nil
                        let wasEditingLinked = self?.editingLinkedNodeID == nodeID
                        self?.editingLinkedNodeID = nil
                        self?.onFocusChange?(false)
                        if wasEditingLinked {
                            self?.reconfigureVisibleNode(nodeID)
                        }
                    }
                },
                onHeightInvalidated: { [weak self] in
                    self?.invalidateLayoutSmoothly()
                },
                onTapRow: { [weak self] in
                    self?.handleRowTap(nodeID: nodeID)
                },
                onPromoteOrOpen: { [weak self] in
                    self?.promoteOrOpenNode(nodeID: nodeID, inlineExpand: false)
                },
                onExpandAsLinkedNote: { [weak self] in
                    self?.promoteOrOpenNode(nodeID: nodeID, inlineExpand: true)
                },
                onEditLinkedLabel: { [weak self] in
                    self?.beginEditingLinkedNode(nodeID: nodeID)
                },
                onMoveStep: { [weak self] delta in
                    self?.moveNodeByStep(nodeID: nodeID, delta: delta)
                }
            )
        }

        dataSource = UICollectionViewDiffableDataSource<Section, String>(collectionView: collectionView) { collectionView, indexPath, nodeID in
            collectionView.dequeueConfiguredReusableCell(using: cellReg, for: indexPath, item: nodeID)
        }

        wireKeyboardActions()
        rebuildAndApply(reconfigureAll: true)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if autoFocus && !didAutoFocus && bodyForPath(rootPath).isEmpty {
            didAutoFocus = true
            if let first = nodes.first {
                focusNode(id: first.id, selectAll: false)
            }
        }
    }

    func configure(from parent: BlockNoteEditor) {
        let pathChanged = self.rootPath != parent.rootPath
        let revisionChanged = self.lastRevision != parent.revision
        let expansionRevisionChanged = self.lastExpansionRevision != parent.expansionStore.revision

        self.rootPath = parent.rootPath
        self.lastRevision = parent.revision
        self.lastExpansionRevision = parent.expansionStore.revision
        self.bodyForPath = parent.bodyForPath
        self.expansionStore = parent.expansionStore
        self.roster = parent.roster
        self.autoFocus = parent.autoFocus
        self.onEditFile = parent.onEditFile
        self.onOpenSubNote = parent.onOpenSubNote
        self.onPromoteInlineSubNote = parent.onPromoteInlineSubNote
        self.onProposeChildPath = parent.onProposeChildPath
        self.onOpenLinkedTarget = parent.onOpenLinkedTarget
        self.onVisiblePathsChange = parent.onVisiblePathsChange
        self.onFocusChange = parent.onFocusChange

        if pathChanged {
            self.didAutoFocus = false
            self.focusedNodeID = nil
            self.editingLinkedNodeID = nil
            self.inlinePending = nil
        }

        if pathChanged || revisionChanged || expansionRevisionChanged || nodes.isEmpty {
            if isViewLoaded {
                let previousIDs = nodes.map(\.id)
                let nextNodes = buildProjection()
                let nextIDs = nextNodes.map(\.id)
                if isUpdatingFromLocalEdit && previousIDs == nextIDs {
                    self.nodes = nextNodes
                    self.nodesByID = Dictionary(uniqueKeysWithValues: nextNodes.map { ($0.id, $0) })
                    updateKeyboardState()
                } else {
                    applyProjection(nextNodes, reconfigureAll: !isUpdatingFromLocalEdit || previousIDs != nextIDs)
                }
            }
        }

        if lastFocusTitleTrigger != parent.focusTitleTrigger {
            lastFocusTitleTrigger = parent.focusTitleTrigger
            if isViewLoaded, let first = nodes.first {
                focusNode(id: first.id, selectAll: true)
            }
        }

        if isViewLoaded && (pathChanged || revisionChanged || expansionRevisionChanged) {
            updateKeyboardState()
        }
    }

    // MARK: - Projection & Snapshots

    private func buildProjection() -> [OutlineNode] {
        let baseNodes = OutlineProjection.build(
            rootPath: rootPath,
            bodyForPath: bodyForPath,
            isExpanded: { [weak self] child, parent in
                self?.expansionStore?.isExpanded(childPath: child, in: parent) ?? false
            }
        )
        guard let pending = inlinePending else { return baseNodes }

        // Splice a virtual editable child bullet directly beneath the unpromoted pending parent node.
        var combined: [OutlineNode] = []
        var inserted = false
        for node in baseNodes {
            combined.append(node)
            if !inserted && isInlinePendingParent(node) {
                inserted = true
                let placeholder = MarkdownBlock(
                    id: "inline-pending",
                    kind: .bullet(indentLevel: 0, marker: "-"),
                    rawRange: NSRange(location: 0, length: 0),
                    lineRange: NSRange(location: 0, length: 0),
                    prefixRange: NSRange(location: 0, length: 0),
                    contentRange: NSRange(location: 0, length: 0),
                    rawText: "",
                    displayText: "",
                    linkTarget: nil,
                    isExternalLink: false
                )
                combined.append(OutlineNode(
                    id: "inline-pending|\(pending.targetPath)#0",
                    ownerPath: pending.targetPath,
                    blockIndex: 0,
                    block: placeholder,
                    visualDepth: node.visualDepth + 1,
                    resolvedLinkPath: nil,
                    isExpanded: false,
                    isCycle: false,
                    isVirtualEmptyChild: true,
                    isPlaceholderTitle: false
                ))
            }
        }
        return combined
    }

    private func isInlinePendingParent(_ node: OutlineNode) -> Bool {
        guard let pending = inlinePending else { return false }
        return !node.isVirtualEmptyChild
            && node.ownerPath.caseInsensitiveCompare(pending.parentPath) == .orderedSame
            && node.block.linkTarget == nil
            && node.block.rawRange == pending.blockRawRange
            && node.block.rawText == pending.blockRawText
    }

    private func rebuildAndApply(reconfigureAll: Bool) {
        applyProjection(buildProjection(), reconfigureAll: reconfigureAll)
    }

    private func applyProjection(_ nextNodes: [OutlineNode], reconfigureAll: Bool, includeFocusedInReconfigure: Bool = false) {
        self.nodes = nextNodes
        self.nodesByID = Dictionary(uniqueKeysWithValues: nextNodes.map { ($0.id, $0) })

        var snapshot = NSDiffableDataSourceSnapshot<Section, String>()
        snapshot.appendSections([.outline])
        snapshot.appendItems(nextNodes.map(\.id), toSection: .outline)
        dataSource.apply(snapshot, animatingDifferences: false)

        if reconfigureAll {
            var reconfig = dataSource.snapshot()
            let ids = reconfig.itemIdentifiers(inSection: .outline).filter { id in
                includeFocusedInReconfigure || !(isUpdatingFromLocalEdit && id == focusedNodeID)
            }
            if !ids.isEmpty {
                reconfig.reconfigureItems(ids)
                dataSource.apply(reconfig, animatingDifferences: false)
            }
        }

        let visiblePaths = OutlineProjection.visibleOwnerPaths(in: nextNodes)
        if visiblePaths != lastReportedVisiblePaths {
            lastReportedVisiblePaths = visiblePaths
            DispatchQueue.main.async { [weak self] in
                self?.onVisiblePathsChange?(visiblePaths)
            }
        }
    }

    private func reconfigureVisibleNode(_ nodeID: String) {
        var snapshot = dataSource.snapshot()
        if snapshot.indexOfItem(nodeID) != nil {
            snapshot.reconfigureItems([nodeID])
            dataSource.apply(snapshot, animatingDifferences: false)
        }
    }

    private func invalidateLayoutSmoothly() {
        UIView.performWithoutAnimation {
            collectionView.performBatchUpdates(nil)
        }
    }

    // MARK: - Keyboard Toolbar

    private func wireKeyboardActions() {
        keyboard.onBold = { [weak self] in
            self?.applyBoldToFocusedNode()
        }
        keyboard.onBullet = { [weak self] in
            self?.toggleListKindOnFocusedNode(.bullet)
        }
        keyboard.onChecklist = { [weak self] in
            self?.toggleListKindOnFocusedNode(.checklist(false))
        }
        keyboard.onIndent = { [weak self] in
            guard let self, let id = self.focusedNodeID else { return }
            self.indentNode(nodeID: id, outdent: false)
        }
        keyboard.onOutdent = { [weak self] in
            guard let self, let id = self.focusedNodeID else { return }
            self.indentNode(nodeID: id, outdent: true)
        }
        keyboard.onLinkNote = { [weak self] in
            guard let self, let id = self.focusedNodeID else { return }
            self.promoteOrOpenNode(nodeID: id, inlineExpand: false)
        }
        keyboard.onMention = { [weak self] member in
            self?.insertMentionInFocusedNode(member)
        }
        keyboard.onDismissSuggestions = { [weak self] in
            guard let self, let id = self.focusedNodeID,
                  let cell = self.cellForNode(id) else { return }
            let text = cell.textView.text ?? ""
            self.suppressedMention = NoteMarkdown(text).mentionQuery(at: cell.textView.selectedRange)
            self.updateKeyboardState()
        }
        keyboard.onDismissKeyboard = { [weak self] in
            self?.view.endEditing(true)
        }
    }

    // MARK: - Multi-File Block Editing

    private func commitFile(_ path: String, newBody: String, reconfigureAll: Bool = false) {
        guard newBody != bodyForPath(path) else { return }
        isUpdatingFromLocalEdit = true
        let previousNodes = nodes
        let previousIDs = previousNodes.map(\.id)
        onEditFile?(path, newBody)
        let nextNodes = buildProjection()
        let structureChanged = previousIDs != nextNodes.map(\.id)
        let formatChanged: Bool = {
            guard previousNodes.count == nextNodes.count else { return true }
            return zip(previousNodes, nextNodes).contains { prev, next in
                prev.block.kind != next.block.kind
                    || prev.block.prefixRange.length != next.block.prefixRange.length
                    || prev.block.linkTarget != next.block.linkTarget
            }
        }()
        if reconfigureAll || structureChanged || formatChanged {
            applyProjection(nextNodes, reconfigureAll: true, includeFocusedInReconfigure: formatChanged)
        } else {
            self.nodes = nextNodes
            self.nodesByID = Dictionary(uniqueKeysWithValues: nextNodes.map { ($0.id, $0) })
        }
        isUpdatingFromLocalEdit = false
        updateKeyboardState()
    }

    private func handleNodeTextChange(nodeID: String, newText: String) {
        guard let node = nodesByID[nodeID] else { return }
        let trimmed = newText.trimmingCharacters(in: .whitespacesAndNewlines)

        if node.isVirtualEmptyChild {
            guard !trimmed.isEmpty else { return }
            if let pending = inlinePending,
               pending.targetPath.caseInsensitiveCompare(node.ownerPath) == .orderedSame {
                let childContent = "# \(pending.initialTitle)\n- \(newText)"
                inlinePending = nil
                isUpdatingFromLocalEdit = true
                expansionStore?.setExpanded(true, childPath: pending.targetPath, in: pending.parentPath)
                onPromoteInlineSubNote?(pending.parentPath, pending.block, pending.targetPath, childContent)
                let nextNodes = buildProjection()
                applyProjection(nextNodes, reconfigureAll: true)
                isUpdatingFromLocalEdit = false
                if let promotedChild = nextNodes.first(where: {
                    $0.ownerPath.caseInsensitiveCompare(pending.targetPath) == .orderedSame && !$0.isVirtualEmptyChild
                }) {
                    focusNode(id: promotedChild.id, selectAll: false, atStart: false)
                }
                return
            }

            // Virtual empty placeholder inside an already-linked child file.
            let existing = bodyForPath(node.ownerPath)
            let updated: String
            if existing.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                updated = "- \(newText)"
            } else if existing.hasSuffix("\n") {
                updated = existing + "- \(newText)"
            } else {
                updated = existing + "\n- \(newText)"
            }
            commitFile(node.ownerPath, newBody: updated, reconfigureAll: true)
            if let realChild = nodes.last(where: {
                $0.ownerPath.caseInsensitiveCompare(node.ownerPath) == .orderedSame && !$0.isVirtualEmptyChild
            }) {
                focusNode(id: realChild.id, selectAll: false, atStart: false)
            }
            return
        }

        let currentBody = bodyForPath(node.ownerPath)
        let updated = MarkdownBlocks.updateBlockText(in: currentBody, block: node.block, newDisplayText: newText)
        commitFile(node.ownerPath, newBody: updated, reconfigureAll: false)
    }

    private func handleReturn(nodeID: String, splitOffset: Int) {
        guard let node = nodesByID[nodeID] else { return }
        guard !node.isVirtualEmptyChild else { return }
        let currentBody = bodyForPath(node.ownerPath)
        let (updated, nextBlockIndex) = MarkdownBlocks.handleReturn(
            in: currentBody,
            blockIndex: node.blockIndex,
            splitOffsetInContent: splitOffset
        )
        editingLinkedNodeID = nil
        commitFile(node.ownerPath, newBody: updated, reconfigureAll: true)
        focusBlock(ownerPath: node.ownerPath, blockIndex: nextBlockIndex, atStart: true)
    }

    private func handleBackspaceAtStart(nodeID: String) {
        guard let node = nodesByID[nodeID] else { return }
        if node.isVirtualEmptyChild {
            if let idx = nodes.firstIndex(where: { $0.id == nodeID }), idx > 0 {
                if inlinePending != nil {
                    inlinePending = nil
                    rebuildAndApply(reconfigureAll: true)
                }
                let prev = nodes[min(idx - 1, max(0, nodes.count - 1))]
                focusNode(id: prev.id, selectAll: false, atStart: false)
            }
            return
        }
        let currentBody = bodyForPath(node.ownerPath)
        let (updated, nextBlockIndex) = MarkdownBlocks.handleBackspaceAtStart(in: currentBody, blockIndex: node.blockIndex)
        guard updated != currentBody else { return }
        editingLinkedNodeID = nil
        commitFile(node.ownerPath, newBody: updated, reconfigureAll: true)
        focusBlock(ownerPath: node.ownerPath, blockIndex: nextBlockIndex, atStart: false)
    }

    private func indentNode(nodeID: String, outdent: Bool) {
        guard let node = nodesByID[nodeID], !node.isVirtualEmptyChild, node.block.isListItem else { return }
        let currentBody = bodyForPath(node.ownerPath)
        let updated = MarkdownBlocks.indentBlock(outdent: outdent, in: currentBody, blockIndex: node.blockIndex)
        guard updated != currentBody else { return }
        commitFile(node.ownerPath, newBody: updated, reconfigureAll: true)
        focusBlock(ownerPath: node.ownerPath, blockIndex: node.blockIndex, atStart: false)
    }

    private func toggleChecklist(nodeID: String) {
        guard let node = nodesByID[nodeID], !node.isVirtualEmptyChild, node.block.isChecklist else { return }
        haptic.selectionChanged()
        let currentBody = bodyForPath(node.ownerPath)
        let updated = MarkdownBlocks.toggleChecklist(in: currentBody, block: node.block)
        commitFile(node.ownerPath, newBody: updated, reconfigureAll: true)
    }

    private func toggleExpand(nodeID: String) {
        guard let node = nodesByID[nodeID] else { return }
        if isInlinePendingParent(node) {
            haptic.selectionChanged()
            inlinePending = nil
            rebuildAndApply(reconfigureAll: true)
            return
        }
        guard let childPath = node.resolvedLinkPath, !node.isCycle else { return }
        haptic.selectionChanged()
        view.endEditing(true)
        expansionStore?.toggleExpanded(childPath: childPath, in: node.ownerPath)
        rebuildAndApply(reconfigureAll: true)
    }

    private func handleRowTap(nodeID: String) {
        guard let node = nodesByID[nodeID] else { return }
        if let target = node.block.linkTarget, editingLinkedNodeID != nodeID {
            view.endEditing(true)
            onOpenLinkedTarget?(node.ownerPath, target, node.block.isExternalLink)
            return
        }
        if node.block.isChecklist && focusedNodeID == nil && !node.isVirtualEmptyChild {
            toggleChecklist(nodeID: nodeID)
            return
        }
        focusNode(id: nodeID, selectAll: false)
    }

    private func promoteOrOpenNode(nodeID: String, inlineExpand: Bool) {
        guard let node = nodesByID[nodeID], !node.isVirtualEmptyChild else { return }
        if let target = node.block.linkTarget {
            view.endEditing(true)
            onOpenLinkedTarget?(node.ownerPath, target, node.block.isExternalLink)
            return
        }
        guard node.block.isListItem else { return }
        if inlineExpand {
            let label = node.block.displayText.trimmingCharacters(in: .whitespacesAndNewlines)
            let proposed = onProposeChildPath?(node.ownerPath, label.isEmpty ? "note" : label)
                ?? WorkspacePath.proposeChildPath(for: label.isEmpty ? "note" : label, from: node.ownerPath, existingPaths: [])
            inlinePending = InlinePendingDraft(
                parentPath: node.ownerPath,
                blockRawRange: node.block.rawRange,
                blockRawText: node.block.rawText,
                block: node.block,
                targetPath: proposed,
                initialTitle: label.isEmpty ? WorkspacePath.displayName(for: proposed) : label
            )
            rebuildAndApply(reconfigureAll: true)
            let pendingID = "inline-pending|\(proposed)#0"
            focusNode(id: pendingID, selectAll: false, atStart: true)
        } else {
            view.endEditing(true)
            onOpenSubNote?(node.ownerPath, node.block)
        }
    }

    private func beginEditingLinkedNode(nodeID: String) {
        guard nodesByID[nodeID] != nil else { return }
        editingLinkedNodeID = nodeID
        reconfigureVisibleNode(nodeID)
        focusNode(id: nodeID, selectAll: false)
    }

    private func canMoveNode(_ node: OutlineNode, delta: Int) -> Bool {
        guard !node.isVirtualEmptyChild, node.block.isListItem else { return false }
        return MarkdownBlocks.moveSubtreeByStep(at: node.blockIndex, delta: delta, in: bodyForPath(node.ownerPath)) != nil
    }

    private func moveNodeByStep(nodeID: String, delta: Int) {
        guard let node = nodesByID[nodeID], !node.isVirtualEmptyChild, node.block.isListItem else { return }
        let currentBody = bodyForPath(node.ownerPath)
        guard let (updated, _) = MarkdownBlocks.moveSubtreeByStep(at: node.blockIndex, delta: delta, in: currentBody) else { return }
        haptic.selectionChanged()
        commitFile(node.ownerPath, newBody: updated, reconfigureAll: true)
    }

    private func focusBlock(ownerPath: String, blockIndex: Int, atStart: Bool) {
        let match = nodes.first(where: {
            !$0.isVirtualEmptyChild
                && $0.ownerPath.caseInsensitiveCompare(ownerPath) == .orderedSame
                && $0.blockIndex == blockIndex
        }) ?? nodes.last(where: {
            $0.ownerPath.caseInsensitiveCompare(ownerPath) == .orderedSame
        })
        if let target = match {
            focusNode(id: target.id, selectAll: false, atStart: atStart)
        }
    }

    private func focusNode(id nodeID: String, selectAll: Bool, atStart: Bool = false) {
        guard let itemIndex = nodes.firstIndex(where: { $0.id == nodeID }) else { return }
        let indexPath = IndexPath(item: itemIndex, section: Section.outline.rawValue)
        collectionView.layoutIfNeeded()
        if let cell = cellForNode(nodeID) {
            cell.focusTextView(selectAll: selectAll, atStart: atStart)
            collectionView.scrollToItem(at: indexPath, at: .centeredVertically, animated: false)
            return
        }
        collectionView.scrollToItem(at: indexPath, at: .centeredVertically, animated: false)
        collectionView.layoutIfNeeded()
        if let cell = cellForNode(nodeID) {
            cell.focusTextView(selectAll: selectAll, atStart: atStart)
            return
        }
        DispatchQueue.main.async { [weak self] in
            guard let self, let cell = self.cellForNode(nodeID) else { return }
            cell.focusTextView(selectAll: selectAll, atStart: atStart)
        }
    }

    private func cellForNode(_ nodeID: String) -> MarkdownOutlineCell? {
        guard let idx = nodes.firstIndex(where: { $0.id == nodeID }) else { return nil }
        return collectionView.cellForItem(at: IndexPath(item: idx, section: Section.outline.rawValue)) as? MarkdownOutlineCell
    }

    // MARK: - Keyboard Commands

    private func applyBoldToFocusedNode() {
        guard let id = focusedNodeID, let cell = cellForNode(id) else { return }
        let text = cell.textView.text ?? ""
        guard let edit = NoteMarkdown(text).boldEdit(at: cell.textView.selectedRange) else { return }
        let updated = (text as NSString).replacingCharacters(in: edit.range, with: edit.replacement)
        cell.applyProgrammaticText(updated, selection: edit.selection)
        handleNodeTextChange(nodeID: id, newText: updated)
    }

    private func toggleListKindOnFocusedNode(_ kind: NoteMarkdown.ListKind) {
        guard let id = focusedNodeID, let node = nodesByID[id], !node.isVirtualEmptyChild else { return }
        let currentBody = bodyForPath(node.ownerPath)
        let updated = MarkdownBlocks.toggleListKind(kind, in: currentBody, blockIndex: node.blockIndex)
        commitFile(node.ownerPath, newBody: updated, reconfigureAll: true)
        focusBlock(ownerPath: node.ownerPath, blockIndex: node.blockIndex, atStart: false)
    }

    private func insertMentionInFocusedNode(_ member: HouseholdMember) {
        guard let id = focusedNodeID, let cell = cellForNode(id), let roster else { return }
        let text = cell.textView.text ?? ""
        let range = NoteMarkdown(text).mentionQuery(at: cell.textView.selectedRange)?.range ?? cell.textView.selectedRange
        let reference = member.reference(in: roster) + " "
        let updated = (text as NSString).replacingCharacters(in: range, with: reference)
        let newCaret = NSRange(location: range.location + reference.utf16.count, length: 0)
        cell.applyProgrammaticText(updated, selection: newCaret)
        handleNodeTextChange(nodeID: id, newText: updated)
    }

    private func updateKeyboardState() {
        guard let id = focusedNodeID, let node = nodesByID[id] else {
            keyboard.updateActiveFormats(.init(isBold: false, isBullet: false, isChecklist: false, isOrdered: false))
            keyboard.updateListActions(isListItem: false, canOutdent: false, isLinked: false)
            keyboard.update(roster: roster, query: nil)
            return
        }
        let block = node.block
        let cellText = cellForNode(id)?.textView.text ?? block.displayText
        let sel = cellForNode(id)?.textView.selectedRange ?? NSRange(location: 0, length: 0)
        let md = NoteMarkdown(cellText)
        let isBold = md.activeFormats(at: sel).isBold
        let formats = NoteMarkdown.ActiveFormats(
            isBold: isBold,
            isBullet: { if case .bullet = block.kind { return true }; return false }(),
            isChecklist: block.isChecklist,
            isOrdered: { if case .ordered = block.kind { return true }; return false }()
        )
        keyboard.updateActiveFormats(formats)
        keyboard.updateListActions(
            isListItem: block.isListItem && !node.isVirtualEmptyChild,
            canOutdent: block.indentLevel > 0,
            isLinked: block.linkTarget != nil
        )
        let query = md.mentionQuery(at: sel)
        if query != suppressedMention { suppressedMention = nil }
        keyboard.update(roster: roster, query: query == suppressedMention ? nil : query?.text)
    }

    // MARK: - Selection & Context Menu

    func collectionView(_ collectionView: UICollectionView, shouldHighlightItemAt indexPath: IndexPath) -> Bool {
        guard let nodeID = dataSource.itemIdentifier(for: indexPath),
              let node = nodesByID[nodeID] else { return false }
        let isLinked = node.block.linkTarget != nil && editingLinkedNodeID != nodeID
        let isBrowsingChecklist = node.block.isChecklist && focusedNodeID == nil && !node.isVirtualEmptyChild
        return isLinked || isBrowsingChecklist
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        collectionView.deselectItem(at: indexPath, animated: false)
        guard let nodeID = dataSource.itemIdentifier(for: indexPath) else { return }
        handleRowTap(nodeID: nodeID)
    }

    func collectionView(
        _ collectionView: UICollectionView,
        contextMenuConfigurationForItemsAt indexPaths: [IndexPath],
        point: CGPoint
    ) -> UIContextMenuConfiguration? {
        guard let indexPath = indexPaths.first,
              let nodeID = dataSource.itemIdentifier(for: indexPath),
              let node = nodesByID[nodeID],
              !node.isVirtualEmptyChild,
              node.block.isListItem else {
            return nil
        }

        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
            guard let self else { return nil }
            var actions: [UIMenuElement] = []

            if node.block.linkTarget != nil {
                actions.append(UIAction(title: "Open note", image: UIImage(systemName: "arrow.up.right.square")) { [weak self] _ in
                    self?.promoteOrOpenNode(nodeID: nodeID, inlineExpand: false)
                })
                if node.resolvedLinkPath != nil && !node.isCycle {
                    let toggleTitle = node.isExpanded ? "Collapse inline" : "Expand inline"
                    let toggleIcon = node.isExpanded ? "chevron.up" : "chevron.down"
                    actions.append(UIAction(title: toggleTitle, image: UIImage(systemName: toggleIcon)) { [weak self] _ in
                        self?.toggleExpand(nodeID: nodeID)
                    })
                }
                actions.append(UIAction(title: "Edit label", image: UIImage(systemName: "pencil")) { [weak self] _ in
                    self?.beginEditingLinkedNode(nodeID: nodeID)
                })
            } else {
                actions.append(UIAction(title: "Create linked note", image: UIImage(systemName: "doc.badge.plus")) { [weak self] _ in
                    self?.promoteOrOpenNode(nodeID: nodeID, inlineExpand: false)
                })
                actions.append(UIAction(title: "Expand as linked note", image: UIImage(systemName: "chevron.down.circle")) { [weak self] _ in
                    self?.promoteOrOpenNode(nodeID: nodeID, inlineExpand: true)
                })
            }

            if node.block.isChecklist {
                let toggleTitle = node.block.isChecked ? "Mark incomplete" : "Mark complete"
                let toggleIcon = node.block.isChecked ? "circle" : "checkmark.circle"
                actions.append(UIAction(title: toggleTitle, image: UIImage(systemName: toggleIcon)) { [weak self] _ in
                    self?.toggleChecklist(nodeID: nodeID)
                })
            }

            var organize: [UIMenuElement] = [
                UIAction(title: "Indent", image: UIImage(systemName: "increase.indent")) { [weak self] _ in
                    self?.indentNode(nodeID: nodeID, outdent: false)
                },
            ]
            if node.block.indentLevel > 0 {
                organize.append(UIAction(title: "Outdent", image: UIImage(systemName: "decrease.indent")) { [weak self] _ in
                    self?.indentNode(nodeID: nodeID, outdent: true)
                })
            }
            if self.canMoveNode(node, delta: -1) {
                organize.append(UIAction(title: "Move up", image: UIImage(systemName: "arrow.up")) { [weak self] _ in
                    self?.moveNodeByStep(nodeID: nodeID, delta: -1)
                })
            }
            if self.canMoveNode(node, delta: 1) {
                organize.append(UIAction(title: "Move down", image: UIImage(systemName: "arrow.down")) { [weak self] _ in
                    self?.moveNodeByStep(nodeID: nodeID, delta: 1)
                })
            }
            actions.append(UIMenu(title: "", options: .displayInline, children: organize))

            return UIMenu(title: "", children: actions)
        }
    }

    // MARK: - Drag & Drop Subtree Reordering

    func collectionView(
        _ collectionView: UICollectionView,
        itemsForBeginning session: any UIDragSession,
        at indexPath: IndexPath
    ) -> [UIDragItem] {
        guard let nodeID = dataSource.itemIdentifier(for: indexPath),
              let node = nodesByID[nodeID],
              !node.isVirtualEmptyChild,
              node.block.isListItem else {
            return []
        }
        view.endEditing(true)
        let item = UIDragItem(itemProvider: NSItemProvider(object: node.id as NSString))
        item.localObject = node
        return [item]
    }

    func collectionView(
        _ collectionView: UICollectionView,
        dropSessionDidUpdate session: any UIDropSession,
        withDestinationIndexPath destinationIndexPath: IndexPath?
    ) -> UICollectionViewDropProposal {
        guard session.localDragSession != nil,
              let dragged = session.items.first?.localObject as? OutlineNode,
              let destIP = destinationIndexPath,
              let destID = dataSource.itemIdentifier(for: destIP),
              let destNode = nodesByID[destID],
              !destNode.isVirtualEmptyChild,
              destNode.ownerPath.caseInsensitiveCompare(dragged.ownerPath) == .orderedSame else {
            return UICollectionViewDropProposal(operation: .forbidden)
        }
        let ownerBlocks = MarkdownBlocks.parse(bodyForPath(dragged.ownerPath))
        let draggedSub = MarkdownBlocks.subtreeRange(at: dragged.blockIndex, in: ownerBlocks)
        guard !draggedSub.contains(destNode.blockIndex) else {
            return UICollectionViewDropProposal(operation: .forbidden)
        }
        return UICollectionViewDropProposal(operation: .move, intent: .insertAtDestinationIndexPath)
    }

    func collectionView(
        _ collectionView: UICollectionView,
        performDropWith coordinator: any UICollectionViewDropCoordinator
    ) {
        guard let item = coordinator.items.first,
              let dragged = item.dragItem.localObject as? OutlineNode,
              let destIP = coordinator.destinationIndexPath,
              let destID = dataSource.itemIdentifier(for: destIP),
              let destNode = nodesByID[destID],
              !destNode.isVirtualEmptyChild,
              destNode.ownerPath.caseInsensitiveCompare(dragged.ownerPath) == .orderedSame else {
            return
        }
        let currentBody = bodyForPath(dragged.ownerPath)
        guard let updated = MarkdownBlocks.moveSubtree(
            from: dragged.blockIndex,
            to: destNode.blockIndex,
            in: currentBody
        ) else {
            return
        }
        haptic.selectionChanged()
        commitFile(dragged.ownerPath, newBody: updated, reconfigureAll: true)
    }

    @objc private func handleBackgroundTap(_ gesture: UITapGestureRecognizer) {
        let point = gesture.location(in: collectionView)
        guard collectionView.indexPathForItem(at: point) == nil else { return }
        let count = collectionView.numberOfItems(inSection: Section.outline.rawValue)
        guard count > 0,
              let lastAttrs = collectionView.layoutAttributesForItem(at: IndexPath(item: count - 1, section: Section.outline.rawValue)),
              point.y > lastAttrs.frame.maxY + 8 else {
            return
        }
        if let lastNode = nodes.last {
            focusNode(id: lastNode.id, selectAll: false)
        }
    }
}

// MARK: - Block Text View

private final class BlockTextView: UITextView {
    var onBackspaceAtStart: (() -> Void)?
    var onIndentCommand: ((Bool) -> Void)?

    override var keyCommands: [UIKeyCommand]? {
        (super.keyCommands ?? []) + [
            UIKeyCommand(title: "Indent", action: #selector(handleIndent), input: "]", modifierFlags: .command),
            UIKeyCommand(title: "Outdent", action: #selector(handleOutdent), input: "[", modifierFlags: .command),
            UIKeyCommand(title: "Indent", action: #selector(handleIndent), input: "\t", modifierFlags: []),
            UIKeyCommand(title: "Outdent", action: #selector(handleOutdent), input: "\t", modifierFlags: .shift),
        ]
    }

    @objc private func handleIndent() { onIndentCommand?(false) }
    @objc private func handleOutdent() { onIndentCommand?(true) }

    override var intrinsicContentSize: CGSize {
        let superSize = super.intrinsicContentSize
        let lineHeight = font?.lineHeight ?? 0
        let insets = textContainerInset.top + textContainerInset.bottom
        let minHeight = ceil(lineHeight + insets)
        if bounds.width > 0 {
            let fitted = sizeThatFits(CGSize(width: bounds.width, height: .greatestFiniteMagnitude))
            return CGSize(width: UIView.noIntrinsicMetric, height: ceil(max(superSize.height, fitted.height, minHeight)))
        }
        return CGSize(width: superSize.width, height: ceil(max(superSize.height, minHeight)))
    }

    override func deleteBackward() {
        if selectedRange.location == 0 && selectedRange.length == 0 && markedTextRange == nil {
            onBackspaceAtStart?()
            return
        }
        super.deleteBackward()
    }
}

private final class AccessibleRowProxyView: UIView {
    var onActivate: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = .clear
    }

    required init?(coder: NSCoder) { fatalError("Use init(frame:)") }

    override func accessibilityActivate() -> Bool {
        onActivate?()
        return true
    }
}

private final class DepthGuideView: UIView {
    var depth: Int = 0 {
        didSet {
            if oldValue != depth { setNeedsDisplay() }
        }
    }
    var stepWidth: CGFloat = 22
    var baseLeading: CGFloat = 30

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        backgroundColor = .clear
        isUserInteractionEnabled = false
        isAccessibilityElement = false
    }

    required init?(coder: NSCoder) { fatalError("Use init(frame:)") }

    override func draw(_ rect: CGRect) {
        guard depth > 0 else { return }
        UIColor.separator.withAlphaComponent(0.45).setFill()
        for level in 0..<min(depth, 6) {
            let x = baseLeading + CGFloat(level) * stepWidth
            let lineRect = CGRect(x: x, y: 0, width: 1, height: bounds.height)
            UIRectFill(lineRect)
        }
    }
}

// MARK: - Borderless Markdown Outline Cell

@MainActor
private final class MarkdownOutlineCell: UICollectionViewCell, UITextViewDelegate {
    let textView = BlockTextView()
    private let depthGuideView = DepthGuideView()
    private let disclosureButton = UIButton(type: .system)
    private let checkboxButton = UIButton(type: .system)
    private let bulletImageView = UIImageView()
    private let orderedLabel = UILabel()
    private let cycleLabel = UILabel()
    private let placeholderLabel = UILabel()
    private let rowAccessibilityProxy = AccessibleRowProxyView()

    private var disclosureLeadingConstraint: NSLayoutConstraint!
    private var disclosureCenterYConstraint: NSLayoutConstraint!
    private var checkboxLeadingConstraint: NSLayoutConstraint!
    private var checkboxCenterYConstraint: NSLayoutConstraint!
    private var bulletCenterXConstraint: NSLayoutConstraint!
    private var bulletCenterYConstraint: NSLayoutConstraint!
    private var textLeadingConstraint: NSLayoutConstraint!
    private var textTrailingConstraint: NSLayoutConstraint!
    private var topConstraint: NSLayoutConstraint!
    private var bottomConstraint: NSLayoutConstraint!

    private var currentNode: OutlineNode?
    private var isProgrammaticUpdate = false

    private var onTextChange: ((String) -> Void)?
    private var onReturn: ((Int) -> Void)?
    private var onBackspaceAtStart: (() -> Void)?
    private var onIndent: ((Bool) -> Void)?
    private var onToggleChecklist: (() -> Void)?
    private var onToggleExpand: (() -> Void)?
    private var onBeginEditing: (() -> Void)?
    private var onEndEditing: (() -> Void)?
    private var onHeightInvalidated: (() -> Void)?
    private var onTapRow: (() -> Void)?
    private var onPromoteOrOpen: (() -> Void)?
    private var onExpandAsLinkedNote: (() -> Void)?
    private var onEditLinkedLabel: (() -> Void)?
    private var onMoveStep: ((Int) -> Void)?

    private static let uncheckedTint = UIColor { traits in
        traits.userInterfaceStyle == .dark ? UIColor(white: 0.65, alpha: 1) : UIColor(white: 0.42, alpha: 1)
    }

    private static let linkColor = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.48, green: 0.68, blue: 1.0, alpha: 1)
            : UIColor(red: 0.16, green: 0.25, blue: 0.72, alpha: 1)
    }

    private static let secondaryTextColor = UIColor { traits in
        traits.userInterfaceStyle == .dark ? UIColor(white: 0.72, alpha: 1) : UIColor(white: 0.36, alpha: 1)
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        contentView.backgroundColor = .clear

        depthGuideView.translatesAutoresizingMaskIntoConstraints = false

        disclosureButton.translatesAutoresizingMaskIntoConstraints = false
        disclosureButton.tintColor = Self.secondaryTextColor
        disclosureButton.addAction(UIAction { [weak self] _ in
            self?.onToggleExpand?()
        }, for: .touchUpInside)

        checkboxButton.translatesAutoresizingMaskIntoConstraints = false
        checkboxButton.addAction(UIAction { [weak self] _ in
            self?.onToggleChecklist?()
        }, for: .touchUpInside)

        bulletImageView.translatesAutoresizingMaskIntoConstraints = false
        bulletImageView.tintColor = .label
        bulletImageView.contentMode = .scaleAspectFit
        bulletImageView.isUserInteractionEnabled = false
        bulletImageView.isAccessibilityElement = false

        orderedLabel.translatesAutoresizingMaskIntoConstraints = false
        orderedLabel.font = .monospacedDigitSystemFont(ofSize: 17, weight: .regular)
        orderedLabel.textColor = Self.secondaryTextColor
        orderedLabel.isUserInteractionEnabled = false
        orderedLabel.isAccessibilityElement = false

        cycleLabel.translatesAutoresizingMaskIntoConstraints = false
        cycleLabel.text = "Already shown above"
        cycleLabel.font = .preferredFont(forTextStyle: .caption1)
        cycleLabel.adjustsFontForContentSizeCategory = true
        cycleLabel.textColor = Self.secondaryTextColor
        cycleLabel.isUserInteractionEnabled = false
        cycleLabel.isHidden = true

        textView.translatesAutoresizingMaskIntoConstraints = false
        textView.isScrollEnabled = false
        textView.backgroundColor = .clear
        textView.textContainerInset = .zero
        textView.textContainer.lineFragmentPadding = 0
        textView.adjustsFontForContentSizeCategory = true
        textView.smartDashesType = .no
        textView.setContentCompressionResistancePriority(.required, for: .vertical)
        textView.delegate = self

        placeholderLabel.translatesAutoresizingMaskIntoConstraints = false
        placeholderLabel.textColor = Self.secondaryTextColor
        placeholderLabel.isUserInteractionEnabled = false
        placeholderLabel.isAccessibilityElement = false

        rowAccessibilityProxy.translatesAutoresizingMaskIntoConstraints = false
        rowAccessibilityProxy.onActivate = { [weak self] in
            self?.onTapRow?()
        }

        contentView.addSubview(depthGuideView)
        contentView.addSubview(disclosureButton)
        contentView.addSubview(checkboxButton)
        contentView.addSubview(bulletImageView)
        contentView.addSubview(orderedLabel)
        contentView.addSubview(textView)
        contentView.addSubview(placeholderLabel)
        contentView.addSubview(cycleLabel)
        contentView.addSubview(rowAccessibilityProxy)

        disclosureLeadingConstraint = disclosureButton.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 0)
        disclosureCenterYConstraint = disclosureButton.centerYAnchor.constraint(equalTo: textView.topAnchor, constant: 11)
        checkboxLeadingConstraint = checkboxButton.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 8)
        checkboxCenterYConstraint = checkboxButton.centerYAnchor.constraint(equalTo: textView.topAnchor, constant: 11)
        bulletCenterXConstraint = bulletImageView.centerXAnchor.constraint(equalTo: textView.leadingAnchor, constant: -14)
        bulletCenterYConstraint = bulletImageView.centerYAnchor.constraint(equalTo: textView.topAnchor, constant: 11)
        textLeadingConstraint = textView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 20)
        textTrailingConstraint = textView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -20)
        topConstraint = textView.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 5)
        bottomConstraint = contentView.bottomAnchor.constraint(equalTo: textView.bottomAnchor, constant: 5)
        bottomConstraint.priority = UILayoutPriority(999)

        NSLayoutConstraint.activate([
            depthGuideView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            depthGuideView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            depthGuideView.topAnchor.constraint(equalTo: contentView.topAnchor),
            depthGuideView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),

            disclosureLeadingConstraint,
            disclosureCenterYConstraint,
            disclosureButton.widthAnchor.constraint(equalToConstant: 44),
            disclosureButton.heightAnchor.constraint(equalToConstant: 44),

            checkboxLeadingConstraint,
            checkboxCenterYConstraint,
            checkboxButton.widthAnchor.constraint(equalToConstant: 44),
            checkboxButton.heightAnchor.constraint(equalToConstant: 44),

            bulletCenterXConstraint,
            bulletCenterYConstraint,

            orderedLabel.trailingAnchor.constraint(equalTo: textView.leadingAnchor, constant: -6),
            orderedLabel.firstBaselineAnchor.constraint(equalTo: textView.firstBaselineAnchor),

            textLeadingConstraint,
            textTrailingConstraint,
            topConstraint,
            bottomConstraint,

            placeholderLabel.leadingAnchor.constraint(equalTo: textView.leadingAnchor),
            placeholderLabel.topAnchor.constraint(equalTo: textView.topAnchor),

            cycleLabel.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -20),
            cycleLabel.centerYAnchor.constraint(equalTo: textView.centerYAnchor),

            rowAccessibilityProxy.leadingAnchor.constraint(equalTo: textView.leadingAnchor),
            rowAccessibilityProxy.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            rowAccessibilityProxy.topAnchor.constraint(equalTo: contentView.topAnchor),
            rowAccessibilityProxy.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("Use init(frame:)") }

    func configure(
        node: OutlineNode,
        isEditingLinked: Bool,
        isInlinePendingParent: Bool,
        isAnyBlockFocused: Bool,
        canMoveUp: Bool,
        canMoveDown: Bool,
        keyboard: MarkdownKeyboard,
        onTextChange: @escaping (String) -> Void,
        onReturn: @escaping (Int) -> Void,
        onBackspaceAtStart: @escaping () -> Void,
        onIndent: @escaping (Bool) -> Void,
        onToggleChecklist: @escaping () -> Void,
        onToggleExpand: @escaping () -> Void,
        onBeginEditing: @escaping () -> Void,
        onEndEditing: @escaping () -> Void,
        onHeightInvalidated: @escaping () -> Void,
        onTapRow: @escaping () -> Void,
        onPromoteOrOpen: @escaping () -> Void,
        onExpandAsLinkedNote: @escaping () -> Void,
        onEditLinkedLabel: @escaping () -> Void,
        onMoveStep: @escaping (Int) -> Void
    ) {
        self.currentNode = node
        self.onTextChange = onTextChange
        self.onReturn = onReturn
        self.onBackspaceAtStart = onBackspaceAtStart
        self.onIndent = onIndent
        textView.onBackspaceAtStart = onBackspaceAtStart
        textView.onIndentCommand = onIndent
        self.onToggleChecklist = onToggleChecklist
        self.onToggleExpand = onToggleExpand
        self.onBeginEditing = onBeginEditing
        self.onEndEditing = onEndEditing
        self.onHeightInvalidated = onHeightInvalidated
        self.onTapRow = onTapRow
        self.onPromoteOrOpen = onPromoteOrOpen
        self.onExpandAsLinkedNote = onExpandAsLinkedNote
        self.onEditLinkedLabel = onEditLinkedLabel
        self.onMoveStep = onMoveStep

        textView.inputAccessoryView = keyboard

        let block = node.block
        let clampedDepth = min(node.visualDepth, 6)
        let depthIndent = CGFloat(clampedDepth) * 22
        let bodyFont = UIFont.preferredFont(forTextStyle: .body)
        let firstLineCenterY = round(bodyFont.lineHeight / 2)

        depthGuideView.depth = clampedDepth
        depthGuideView.stepWidth = 22
        depthGuideView.baseLeading = 30

        let isLinked = block.linkTarget != nil && !isEditingLinked
        let canExpandInline = (node.resolvedLinkPath != nil && !node.isCycle && !isEditingLinked) || isInlinePendingParent
        let effectivelyExpanded = node.isExpanded || isInlinePendingParent

        disclosureButton.isHidden = !canExpandInline
        checkboxButton.isHidden = !block.isChecklist
        bulletImageView.isHidden = { if case .bullet = block.kind { return false }; return true }()
        orderedLabel.isHidden = { if case .ordered = block.kind { return false }; return true }()
        cycleLabel.isHidden = !node.isCycle

        if canExpandInline {
            let chevSize = min(18, max(11, round(bodyFont.pointSize * 0.65)))
            let config = UIImage.SymbolConfiguration(pointSize: chevSize, weight: .semibold)
            let symbolName = effectivelyExpanded ? "chevron.down" : "chevron.right"
            disclosureButton.setImage(UIImage(systemName: symbolName, withConfiguration: config), for: .normal)
            disclosureButton.accessibilityLabel = "\(effectivelyExpanded ? "Collapse" : "Expand") \(block.displayText)"
            disclosureButton.accessibilityIdentifier = "expand-toggle-\(block.displayText)"
        }

        checkboxCenterYConstraint.constant = firstLineCenterY
        disclosureCenterYConstraint.constant = firstLineCenterY
        bulletCenterYConstraint.constant = firstLineCenterY

        let bulletPointSize = min(18, max(8, round(bodyFont.pointSize * 0.46)))
        let bulletConfig = UIImage.SymbolConfiguration(pointSize: bulletPointSize, weight: .regular)
        bulletImageView.image = UIImage(systemName: "circle.fill", withConfiguration: bulletConfig)
        bulletImageView.tintColor = isLinked ? Self.linkColor : .label

        let useRowTap = isLinked || (block.isChecklist && !isAnyBlockFocused && !textView.isFirstResponder && !node.isVirtualEmptyChild)
        rowAccessibilityProxy.isHidden = !useRowTap
        rowAccessibilityProxy.isAccessibilityElement = useRowTap
        textView.isUserInteractionEnabled = !useRowTap
        textView.isAccessibilityElement = !useRowTap

        let disclosureOffset: CGFloat = canExpandInline ? 24 : 0
        let font: UIFont
        var textColor: UIColor = isLinked ? Self.linkColor : .label
        var strikethrough = false

        switch block.kind {
        case .heading(let level, _):
            let style: UIFont.TextStyle = level == 1 ? .title1 : (level == 2 ? .title2 : .title3)
            let base = UIFont.preferredFont(forTextStyle: style)
            let desc = base.fontDescriptor.withSymbolicTraits(.traitBold) ?? base.fontDescriptor
            font = UIFont(descriptor: desc, size: base.pointSize)
            textLeadingConstraint.constant = 20 + depthIndent
            topConstraint.constant = 10
            bottomConstraint.constant = 6
            textView.backgroundColor = .clear
            textView.textContainerInset = .zero

        case .paragraph:
            font = bodyFont
            textLeadingConstraint.constant = 20 + depthIndent
            topConstraint.constant = 3
            bottomConstraint.constant = 3
            textView.backgroundColor = .clear
            textView.textContainerInset = .zero

        case .bullet:
            font = bodyFont
            let markerGutter = max(24, round(bulletPointSize * 2.1))
            let textLead = 20 + depthIndent + disclosureOffset + markerGutter
            disclosureLeadingConstraint.constant = max(0, 20 + depthIndent - 12)
            bulletCenterXConstraint.constant = -(markerGutter * 0.55)
            textLeadingConstraint.constant = textLead
            topConstraint.constant = 6
            bottomConstraint.constant = 6
            textView.backgroundColor = .clear
            textView.textContainerInset = .zero

        case .checklist(let checked, _):
            font = bodyFont
            disclosureLeadingConstraint.constant = max(0, 8 + depthIndent - 8)
            let checkLead = 8 + depthIndent + disclosureOffset
            checkboxLeadingConstraint.constant = checkLead
            textLeadingConstraint.constant = checkLead + 44 + (bodyFont.pointSize > 24 ? 6 : 0)
            topConstraint.constant = 7
            bottomConstraint.constant = 7
            textView.backgroundColor = .clear
            textView.textContainerInset = .zero
            let symConfig = UIImage.SymbolConfiguration(pointSize: min(32, round(bodyFont.pointSize * 1.12)), weight: checked ? .medium : .regular)
            let symbol = UIImage(systemName: checked ? "checkmark.circle.fill" : "circle", withConfiguration: symConfig)
            checkboxButton.setImage(symbol, for: .normal)
            checkboxButton.tintColor = checked ? .systemBlue : Self.uncheckedTint
            checkboxButton.accessibilityLabel = block.displayText.isEmpty ? "Checklist item" : block.displayText
            checkboxButton.accessibilityValue = checked ? "Completed" : "Incomplete"
            checkboxButton.accessibilityIdentifier = "Checklist item"
            if checked {
                textColor = Self.secondaryTextColor
                strikethrough = true
            }

        case .ordered(let number, _):
            font = bodyFont
            orderedLabel.font = .monospacedDigitSystemFont(ofSize: bodyFont.pointSize, weight: .regular)
            orderedLabel.text = "\(number)."
            disclosureLeadingConstraint.constant = max(0, 20 + depthIndent - 12)
            textLeadingConstraint.constant = 20 + depthIndent + disclosureOffset + 26
            topConstraint.constant = 6
            bottomConstraint.constant = 6
            textView.backgroundColor = .clear
            textView.textContainerInset = .zero

        case .codeBlock:
            font = UIFont.monospacedSystemFont(ofSize: max(13, bodyFont.pointSize * 0.9), weight: .regular)
            textLeadingConstraint.constant = 20 + depthIndent
            topConstraint.constant = 6
            bottomConstraint.constant = 6
            textView.backgroundColor = .secondarySystemBackground
            textView.layer.cornerRadius = 8
            textView.textContainerInset = UIEdgeInsets(top: 10, left: 10, bottom: 10, right: 10)
        }

        textTrailingConstraint.constant = node.isCycle ? -150 : -20

        placeholderLabel.font = font
        if node.isPlaceholderTitle {
            placeholderLabel.text = "Title"
            placeholderLabel.isHidden = !block.displayText.isEmpty
        } else if node.isVirtualEmptyChild {
            placeholderLabel.text = "Add item…"
            placeholderLabel.isHidden = !block.displayText.isEmpty
        } else {
            placeholderLabel.text = ""
            placeholderLabel.isHidden = true
        }

        if !textView.isFirstResponder || textView.text != block.displayText {
            let wasFirstResponder = textView.isFirstResponder
            let oldRange = textView.selectedRange
            let oldLen = (textView.text as NSString?)?.length ?? 0
            let newLen = (block.displayText as NSString).length

            isProgrammaticUpdate = true
            textView.font = font
            let attributed = NSMutableAttributedString(string: block.displayText, attributes: [
                .font: font,
                .foregroundColor: textColor,
            ])
            if isLinked && attributed.length > 0 && !strikethrough {
                attributed.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue,
                                        range: NSRange(location: 0, length: attributed.length))
            }
            if strikethrough && attributed.length > 0 {
                attributed.addAttributes([
                    .strikethroughStyle: NSUnderlineStyle.single.rawValue,
                    .strikethroughColor: UIColor.tertiaryLabel,
                ], range: NSRange(location: 0, length: attributed.length))
            }
            textView.attributedText = attributed
            textView.typingAttributes = [.font: font, .foregroundColor: textColor]
            if wasFirstResponder {
                let delta = newLen - oldLen
                let adjustedLoc = max(0, min(newLen, oldRange.location + delta))
                textView.selectedRange = NSRange(location: adjustedLoc, length: 0)
            }
            textView.invalidateIntrinsicContentSize()
            isProgrammaticUpdate = false
        }

        // Accessibility
        if node.isVirtualEmptyChild {
            textView.accessibilityLabel = "Add child item"
            textView.accessibilityIdentifier = "inline-child-placeholder"
        } else {
            textView.accessibilityLabel = block.isListItem ? block.displayText : "Note text"
            textView.accessibilityIdentifier = block.isListItem ? "block-list-item" : "Note text"
        }

        rowAccessibilityProxy.accessibilityLabel = block.displayText.isEmpty ? "List item" : block.displayText
        rowAccessibilityProxy.accessibilityValue = block.isChecklist ? (block.isChecked ? "Completed" : "Incomplete") : nil
        rowAccessibilityProxy.accessibilityTraits = [.button]
        rowAccessibilityProxy.accessibilityHint = isLinked ? "Opens linked note" : "Toggles completion"
        rowAccessibilityProxy.accessibilityIdentifier = isLinked ? "linked-item-\(block.displayText)" : "checklist-row-\(block.displayText)"

        var customActions: [UIAccessibilityCustomAction] = []
        if block.isChecklist && !node.isVirtualEmptyChild {
            let toggleName = block.isChecked ? "Mark incomplete" : "Mark complete"
            customActions.append(UIAccessibilityCustomAction(name: toggleName) { [weak self] _ in
                self?.onToggleChecklist?()
                return true
            })
        }
        if canExpandInline {
            let expandName = effectivelyExpanded ? "Collapse inline" : "Expand inline"
            customActions.append(UIAccessibilityCustomAction(name: expandName) { [weak self] _ in
                self?.onToggleExpand?()
                return true
            })
        }
        if block.isListItem && !node.isVirtualEmptyChild {
            if block.linkTarget == nil {
                customActions.append(UIAccessibilityCustomAction(name: "Create linked note") { [weak self] _ in
                    self?.onPromoteOrOpen?()
                    return true
                })
                customActions.append(UIAccessibilityCustomAction(name: "Expand as linked note") { [weak self] _ in
                    self?.onExpandAsLinkedNote?()
                    return true
                })
            } else {
                customActions.append(UIAccessibilityCustomAction(name: "Open note") { [weak self] _ in
                    self?.onPromoteOrOpen?()
                    return true
                })
                customActions.append(UIAccessibilityCustomAction(name: "Edit label") { [weak self] _ in
                    self?.onEditLinkedLabel?()
                    return true
                })
            }
            customActions.append(UIAccessibilityCustomAction(name: "Indent") { [weak self] _ in
                self?.onIndent?(false)
                return true
            })
            if block.indentLevel > 0 {
                customActions.append(UIAccessibilityCustomAction(name: "Outdent") { [weak self] _ in
                    self?.onIndent?(true)
                    return true
                })
            }
            if canMoveUp {
                customActions.append(UIAccessibilityCustomAction(name: "Move up") { [weak self] _ in
                    self?.onMoveStep?(-1)
                    return true
                })
            }
            if canMoveDown {
                customActions.append(UIAccessibilityCustomAction(name: "Move down") { [weak self] _ in
                    self?.onMoveStep?(1)
                    return true
                })
            }
        }
        accessibilityCustomActions = customActions
    }

    func focusTextView(selectAll: Bool, atStart: Bool) {
        rowAccessibilityProxy.isHidden = true
        rowAccessibilityProxy.isAccessibilityElement = false
        textView.isUserInteractionEnabled = true
        textView.isAccessibilityElement = true
        textView.becomeFirstResponder()
        let len = (textView.text as NSString?)?.length ?? 0
        if selectAll {
            textView.selectedRange = NSRange(location: 0, length: len)
        } else if atStart {
            textView.selectedRange = NSRange(location: 0, length: 0)
        } else {
            textView.selectedRange = NSRange(location: len, length: 0)
        }
    }

    func applyProgrammaticText(_ text: String, selection: NSRange) {
        isProgrammaticUpdate = true
        textView.text = text
        textView.selectedRange = selection
        isProgrammaticUpdate = false
        onHeightInvalidated?()
    }

    func textViewDidBeginEditing(_ textView: UITextView) {
        onBeginEditing?()
    }

    func textViewDidEndEditing(_ textView: UITextView) {
        onEndEditing?()
    }

    func textViewDidChange(_ textView: UITextView) {
        guard !isProgrammaticUpdate else { return }
        placeholderLabel.isHidden = !(textView.text ?? "").isEmpty || placeholderLabel.text?.isEmpty == true
        onTextChange?(textView.text ?? "")
        onHeightInvalidated?()
    }

    func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
        guard !isProgrammaticUpdate, textView.markedTextRange == nil else { return true }
        if currentNode?.block.kind == .codeBlock { return true }

        if text == "\n" {
            onReturn?(range.location)
            return false
        }
        if text.isEmpty && range.location == 0 && range.length == 0 {
            onBackspaceAtStart?()
            return false
        }
        return true
    }
}
