import SwiftUI
import UIKit

struct BlockNoteEditor: UIViewControllerRepresentable {
    let path: String
    let bodyText: String
    let unlinkedEntries: [DirectoryEntry]
    let roster: HouseholdRoster?
    let autoFocus: Bool
    let focusTitleTrigger: Int
    let onBodyChange: (String) -> Void
    let onOpenSubNote: (MarkdownBlock) -> Void
    let onOpenLinkedTarget: (String, Bool) -> Void
    let onOpenDirectoryEntry: (DirectoryEntry) -> Void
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
final class BlockNoteEditorController: UIViewController, UICollectionViewDelegate {
    private enum Section: Int, Hashable {
        case blocks
        case unlinked
    }

    private enum Item: Hashable {
        case block(Int)
        case unlinkedFile(DirectoryEntry)
    }

    private var collectionView: UICollectionView!
    private var dataSource: UICollectionViewDiffableDataSource<Section, Item>!
    private let keyboard = MarkdownKeyboard()
    private let haptic = UISelectionFeedbackGenerator()

    private var path: String = WorkspacePath.rootReadme
    private var bodyText: String = ""
    private var blocks: [MarkdownBlock] = []
    private var unlinkedEntries: [DirectoryEntry] = []
    private var roster: HouseholdRoster?
    private var autoFocus = false
    private var didAutoFocus = false
    private var lastFocusTitleTrigger = 0

    private var focusedBlockIndex: Int?
    private var editingLinkedBlockIndex: Int?
    private var suppressedMention: NoteMarkdown.MentionQuery?
    private var isUpdatingFromLocalEdit = false

    private var onBodyChange: ((String) -> Void)?
    private var onOpenSubNote: ((MarkdownBlock) -> Void)?
    private var onOpenLinkedTarget: ((String, Bool) -> Void)?
    private var onOpenDirectoryEntry: ((DirectoryEntry) -> Void)?
    private var onFocusChange: ((Bool) -> Void)?

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground

        let layout = UICollectionViewCompositionalLayout { [weak self] sectionIndex, layoutEnvironment in
            var sectionConfig = UICollectionLayoutListConfiguration(appearance: .plain)
            sectionConfig.backgroundColor = .systemBackground
            sectionConfig.showsSeparators = true
            sectionConfig.leadingSwipeActionsConfigurationProvider = { [weak self] indexPath in
                self?.leadingSwipe(for: indexPath)
            }
            sectionConfig.trailingSwipeActionsConfigurationProvider = { [weak self] indexPath in
                self?.trailingSwipe(for: indexPath)
            }

            if sectionIndex == Section.unlinked.rawValue {
                sectionConfig.headerMode = .supplementary
            } else {
                sectionConfig.itemSeparatorHandler = { [weak self] indexPath, separatorConfig in
                    var config = separatorConfig
                    guard let self, self.blocks.indices.contains(indexPath.item) else {
                        config.topSeparatorVisibility = .hidden
                        config.bottomSeparatorVisibility = .hidden
                        return config
                    }
                    let block = self.blocks[indexPath.item]
                    let prevIsList = indexPath.item > 0 && self.blocks[indexPath.item - 1].isListItem
                    let nextIsList = indexPath.item + 1 < self.blocks.count && self.blocks[indexPath.item + 1].isListItem
                    if block.isListItem {
                        config.topSeparatorVisibility = prevIsList ? .visible : .hidden
                        config.bottomSeparatorVisibility = nextIsList ? .visible : .visible
                    } else {
                        config.topSeparatorVisibility = .hidden
                        config.bottomSeparatorVisibility = .hidden
                    }
                    return config
                }
            }

            return NSCollectionLayoutSection.list(using: sectionConfig, layoutEnvironment: layoutEnvironment)
        }

        collectionView = UICollectionView(frame: view.bounds, collectionViewLayout: layout)
        collectionView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        collectionView.backgroundColor = .systemBackground
        collectionView.keyboardDismissMode = .interactive
        collectionView.alwaysBounceVertical = true
        collectionView.contentInset = UIEdgeInsets(top: 8, left: 0, bottom: 180, right: 0)
        collectionView.delegate = self
        view.addSubview(collectionView)

        let bgTap = UITapGestureRecognizer(target: self, action: #selector(handleBackgroundTap(_:)))
        bgTap.cancelsTouchesInView = false
        collectionView.addGestureRecognizer(bgTap)

        let blockReg = UICollectionView.CellRegistration<MarkdownBlockCell, Int> { [weak self] cell, _, index in
            guard let self, self.blocks.indices.contains(index) else { return }
            let block = self.blocks[index]
            let isEditingThisLinked = self.editingLinkedBlockIndex == index
            cell.configure(
                block: block,
                isPlaceholderTitle: self.bodyText.isEmpty && index == 0,
                isEditingLinked: isEditingThisLinked,
                isAnyBlockFocused: self.focusedBlockIndex != nil,
                keyboard: self.keyboard,
                onTextChange: { [weak self] newText in
                    self?.handleBlockTextChange(at: index, newText: newText)
                },
                onReturn: { [weak self] splitOffset in
                    self?.handleReturn(at: index, splitOffset: splitOffset)
                },
                onBackspaceAtStart: { [weak self] in
                    self?.handleBackspaceAtStart(at: index)
                },
                onToggleChecklist: { [weak self] in
                    self?.toggleChecklist(at: index)
                },
                onBeginEditing: { [weak self] in
                    self?.focusedBlockIndex = index
                    self?.updateKeyboardState()
                    self?.onFocusChange?(true)
                },
                onEndEditing: { [weak self] in
                    if self?.focusedBlockIndex == index {
                        self?.focusedBlockIndex = nil
                        self?.editingLinkedBlockIndex = nil
                        self?.onFocusChange?(false)
                        self?.reconfigureVisibleBlock(index)
                    }
                },
                onHeightInvalidated: { [weak self] in
                    self?.invalidateLayoutSmoothly()
                },
                onTapRow: { [weak self] in
                    self?.handleRowTap(at: index)
                },
                onOpenSubNote: { [weak self] in
                    self?.openSubNote(at: index)
                },
                onEditLinkedLabel: { [weak self] in
                    self?.beginEditingLinkedBlock(at: index)
                }
            )
        }

        let headerReg = UICollectionView.SupplementaryRegistration<UICollectionViewListCell>(
            elementKind: UICollectionView.elementKindSectionHeader
        ) { headerView, _, _ in
            var config = UIListContentConfiguration.plainHeader()
            config.text = "Also in this folder"
            headerView.contentConfiguration = config
        }

        let entryReg = UICollectionView.CellRegistration<UnlinkedEntryCell, DirectoryEntry> { cell, _, entry in
            cell.configure(entry: entry)
        }

        dataSource = UICollectionViewDiffableDataSource<Section, Item>(collectionView: collectionView) { collectionView, indexPath, item in
            switch item {
            case .block(let index):
                return collectionView.dequeueConfiguredReusableCell(using: blockReg, for: indexPath, item: index)
            case .unlinkedFile(let entry):
                return collectionView.dequeueConfiguredReusableCell(using: entryReg, for: indexPath, item: entry)
            }
        }
        dataSource.supplementaryViewProvider = { collectionView, _, indexPath in
            collectionView.dequeueConfiguredReusableSupplementary(using: headerReg, for: indexPath)
        }

        wireKeyboardActions()
        applySnapshot(reconfigureAll: true)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if autoFocus && !didAutoFocus && bodyText.isEmpty {
            didAutoFocus = true
            focusBlock(at: 0, selectAll: false)
        }
    }

    func configure(from parent: BlockNoteEditor) {
        let pathChanged = self.path != parent.path
        let bodyChanged = self.bodyText != parent.bodyText
        let unlinkedChanged = self.unlinkedEntries != parent.unlinkedEntries

        self.path = parent.path
        self.roster = parent.roster
        self.autoFocus = parent.autoFocus
        self.onBodyChange = parent.onBodyChange
        self.onOpenSubNote = parent.onOpenSubNote
        self.onOpenLinkedTarget = parent.onOpenLinkedTarget
        self.onOpenDirectoryEntry = parent.onOpenDirectoryEntry
        self.onFocusChange = parent.onFocusChange

        if pathChanged {
            self.didAutoFocus = false
            self.focusedBlockIndex = nil
            self.editingLinkedBlockIndex = nil
        }

        if bodyChanged || blocks.isEmpty {
            let oldCount = blocks.count
            self.bodyText = parent.bodyText
            self.blocks = MarkdownBlocks.parse(parent.bodyText)
            if isViewLoaded {
                if isUpdatingFromLocalEdit && oldCount == blocks.count && !unlinkedChanged {
                    // Focused cell already owns its text; only refresh keyboard active states.
                    updateKeyboardState()
                } else {
                    applySnapshot(reconfigureAll: !isUpdatingFromLocalEdit || oldCount != blocks.count)
                }
            }
        }

        if unlinkedChanged {
            self.unlinkedEntries = parent.unlinkedEntries
            if isViewLoaded {
                applySnapshot(reconfigureAll: false)
            }
        }

        if lastFocusTitleTrigger != parent.focusTitleTrigger {
            lastFocusTitleTrigger = parent.focusTitleTrigger
            if isViewLoaded {
                focusBlock(at: 0, selectAll: true)
            }
        }

        if isViewLoaded {
            updateKeyboardState()
        }
    }

    private func wireKeyboardActions() {
        keyboard.onBold = { [weak self] in
            self?.applyBoldToFocusedBlock()
        }
        keyboard.onBullet = { [weak self] in
            self?.toggleListKindOnFocusedBlock(.bullet)
        }
        keyboard.onChecklist = { [weak self] in
            self?.toggleListKindOnFocusedBlock(.checklist(false))
        }
        keyboard.onMention = { [weak self] member in
            self?.insertMentionInFocusedBlock(member)
        }
        keyboard.onDismissSuggestions = { [weak self] in
            guard let self, let index = self.focusedBlockIndex,
                  let cell = self.cellForBlock(index) else { return }
            let text = cell.textView.text ?? ""
            self.suppressedMention = NoteMarkdown(text).mentionQuery(at: cell.textView.selectedRange)
            self.updateKeyboardState()
        }
        keyboard.onDismissKeyboard = { [weak self] in
            self?.view.endEditing(true)
        }
    }

    private func applySnapshot(reconfigureAll: Bool) {
        var snapshot = NSDiffableDataSourceSnapshot<Section, Item>()
        snapshot.appendSections([.blocks])
        let blockItems = blocks.indices.map { Item.block($0) }
        snapshot.appendItems(blockItems, toSection: .blocks)

        if !unlinkedEntries.isEmpty {
            snapshot.appendSections([.unlinked])
            snapshot.appendItems(unlinkedEntries.map { Item.unlinkedFile($0) }, toSection: .unlinked)
        }

        dataSource.apply(snapshot, animatingDifferences: false)
        if reconfigureAll {
            var reconfig = dataSource.snapshot()
            let existing = reconfig.itemIdentifiers(inSection: .blocks).filter { item in
                if case .block(let idx) = item {
                    return !(isUpdatingFromLocalEdit && idx == focusedBlockIndex)
                }
                return false
            }
            if !existing.isEmpty {
                reconfig.reconfigureItems(existing)
                dataSource.apply(reconfig, animatingDifferences: false)
            }
        }
    }

    private func reconfigureVisibleBlock(_ index: Int) {
        guard blocks.indices.contains(index) else { return }
        var snapshot = dataSource.snapshot()
        let item = Item.block(index)
        if snapshot.indexOfItem(item) != nil {
            snapshot.reconfigureItems([item])
            dataSource.apply(snapshot, animatingDifferences: false)
        }
    }

    private func invalidateLayoutSmoothly() {
        UIView.performWithoutAnimation {
            collectionView.performBatchUpdates(nil)
        }
    }

    // MARK: - Block Editing

    private func commitBody(_ newBody: String, reconfigureAll: Bool = false) {
        guard newBody != bodyText else { return }
        isUpdatingFromLocalEdit = true
        let oldCount = blocks.count
        bodyText = newBody
        blocks = MarkdownBlocks.parse(newBody)
        if reconfigureAll || oldCount != blocks.count {
            applySnapshot(reconfigureAll: true)
        }
        onBodyChange?(newBody)
        isUpdatingFromLocalEdit = false
        updateKeyboardState()
    }

    private func handleBlockTextChange(at index: Int, newText: String) {
        guard blocks.indices.contains(index) else { return }
        let block = blocks[index]
        let updated = MarkdownBlocks.updateBlockText(in: bodyText, block: block, newDisplayText: newText)
        commitBody(updated, reconfigureAll: false)
    }

    private func handleReturn(at index: Int, splitOffset: Int) {
        let (updated, nextIndex) = MarkdownBlocks.handleReturn(in: bodyText, blockIndex: index, splitOffsetInContent: splitOffset)
        editingLinkedBlockIndex = nil
        commitBody(updated, reconfigureAll: true)
        focusBlock(at: min(nextIndex, max(0, blocks.count - 1)), selectAll: false, atStart: true)
    }

    private func handleBackspaceAtStart(at index: Int) {
        let (updated, nextIndex) = MarkdownBlocks.handleBackspaceAtStart(in: bodyText, blockIndex: index)
        guard updated != bodyText else { return }
        editingLinkedBlockIndex = nil
        commitBody(updated, reconfigureAll: true)
        focusBlock(at: min(nextIndex, max(0, blocks.count - 1)), selectAll: false, atStart: false)
    }

    private func toggleChecklist(at index: Int) {
        guard blocks.indices.contains(index), blocks[index].isChecklist else { return }
        haptic.selectionChanged()
        let updated = MarkdownBlocks.toggleChecklist(in: bodyText, block: blocks[index])
        commitBody(updated, reconfigureAll: true)
    }

    private func handleRowTap(at index: Int) {
        guard blocks.indices.contains(index) else { return }
        let block = blocks[index]

        // Linked item: tapping the row navigates directly to the linked note (or URL).
        if let target = block.linkTarget, editingLinkedBlockIndex != index {
            view.endEditing(true)
            onOpenLinkedTarget?(target, block.isExternalLink)
            return
        }

        // Unlinked checklist item: when not actively typing, tapping toggles done/undone!
        if block.isChecklist && focusedBlockIndex == nil {
            toggleChecklist(at: index)
            return
        }

        // Otherwise focus inline editing on this block.
        focusBlock(at: index, selectAll: false)
    }

    private func openSubNote(at index: Int) {
        guard blocks.indices.contains(index) else { return }
        let block = blocks[index]
        view.endEditing(true)
        if let target = block.linkTarget {
            onOpenLinkedTarget?(target, block.isExternalLink)
        } else {
            onOpenSubNote?(block)
        }
    }

    private func beginEditingLinkedBlock(at index: Int) {
        guard blocks.indices.contains(index) else { return }
        editingLinkedBlockIndex = index
        reconfigureVisibleBlock(index)
        focusBlock(at: index, selectAll: false)
    }

    private func focusBlock(at index: Int, selectAll: Bool, atStart: Bool = false) {
        guard blocks.indices.contains(index) else { return }
        let indexPath = IndexPath(item: index, section: Section.blocks.rawValue)
        collectionView.scrollToItem(at: indexPath, at: .centeredVertically, animated: false)
        DispatchQueue.main.async { [weak self] in
            guard let self, let cell = self.cellForBlock(index) else { return }
            cell.focusTextView(selectAll: selectAll, atStart: atStart)
        }
    }

    private func cellForBlock(_ index: Int) -> MarkdownBlockCell? {
        collectionView.cellForItem(at: IndexPath(item: index, section: Section.blocks.rawValue)) as? MarkdownBlockCell
    }

    // MARK: - Keyboard Toolbar Commands

    private func applyBoldToFocusedBlock() {
        guard let index = focusedBlockIndex, let cell = cellForBlock(index) else { return }
        let text = cell.textView.text ?? ""
        guard let edit = NoteMarkdown(text).boldEdit(at: cell.textView.selectedRange) else { return }
        let updated = (text as NSString).replacingCharacters(in: edit.range, with: edit.replacement)
        cell.applyProgrammaticText(updated, selection: edit.selection)
        handleBlockTextChange(at: index, newText: updated)
    }

    private func toggleListKindOnFocusedBlock(_ kind: NoteMarkdown.ListKind) {
        guard let index = focusedBlockIndex, blocks.indices.contains(index) else { return }
        let updated = MarkdownBlocks.toggleListKind(kind, in: bodyText, blockIndex: index)
        commitBody(updated, reconfigureAll: true)
        focusBlock(at: index, selectAll: false)
    }

    private func insertMentionInFocusedBlock(_ member: HouseholdMember) {
        guard let index = focusedBlockIndex, let cell = cellForBlock(index), let roster else { return }
        let text = cell.textView.text ?? ""
        let range = NoteMarkdown(text).mentionQuery(at: cell.textView.selectedRange)?.range ?? cell.textView.selectedRange
        let reference = member.reference(in: roster) + " "
        let updated = (text as NSString).replacingCharacters(in: range, with: reference)
        let newCaret = NSRange(location: range.location + reference.utf16.count, length: 0)
        cell.applyProgrammaticText(updated, selection: newCaret)
        handleBlockTextChange(at: index, newText: updated)
    }

    private func updateKeyboardState() {
        guard let index = focusedBlockIndex, blocks.indices.contains(index) else {
            keyboard.updateActiveFormats(.init(isBold: false, isBullet: false, isChecklist: false, isOrdered: false))
            keyboard.update(roster: roster, query: nil)
            return
        }
        let block = blocks[index]
        let cellText = cellForBlock(index)?.textView.text ?? block.displayText
        let sel = cellForBlock(index)?.textView.selectedRange ?? NSRange(location: 0, length: 0)
        let md = NoteMarkdown(cellText)
        let isBold = md.activeFormats(at: sel).isBold
        let formats = NoteMarkdown.ActiveFormats(
            isBold: isBold,
            isBullet: { if case .bullet = block.kind { return true }; return false }(),
            isChecklist: block.isChecklist,
            isOrdered: { if case .ordered = block.kind { return true }; return false }()
        )
        keyboard.updateActiveFormats(formats)
        let query = md.mentionQuery(at: sel)
        if query != suppressedMention { suppressedMention = nil }
        keyboard.update(roster: roster, query: query == suppressedMention ? nil : query?.text)
    }

    // MARK: - Native Swipe Actions & Selection

    private func leadingSwipe(for indexPath: IndexPath) -> UISwipeActionsConfiguration? {
        guard indexPath.section == Section.blocks.rawValue,
              blocks.indices.contains(indexPath.item) else { return nil }
        let block = blocks[indexPath.item]
        guard block.isChecklist else { return nil }

        let title = block.isChecked ? "Undo" : "Done"
        let action = UIContextualAction(style: .normal, title: title) { [weak self] _, _, done in
            self?.toggleChecklist(at: indexPath.item)
            done(true)
        }
        action.backgroundColor = block.isChecked ? .systemOrange : .systemGreen
        action.image = UIImage(systemName: block.isChecked ? "arrow.uturn.backward" : "checkmark")
        let config = UISwipeActionsConfiguration(actions: [action])
        config.performsFirstActionWithFullSwipe = true
        return config
    }

    private func trailingSwipe(for indexPath: IndexPath) -> UISwipeActionsConfiguration? {
        guard indexPath.section == Section.blocks.rawValue,
              blocks.indices.contains(indexPath.item) else { return nil }
        let block = blocks[indexPath.item]
        guard block.isListItem else { return nil }

        var actions: [UIContextualAction] = []
        if block.linkTarget != nil {
            let editAction = UIContextualAction(style: .normal, title: "Edit") { [weak self] _, _, done in
                self?.beginEditingLinkedBlock(at: indexPath.item)
                done(true)
            }
            editAction.backgroundColor = .systemGray
            editAction.image = UIImage(systemName: "pencil")
            actions.append(editAction)
        } else {
            let openAction = UIContextualAction(style: .normal, title: "Open") { [weak self] _, _, done in
                self?.openSubNote(at: indexPath.item)
                done(true)
            }
            openAction.backgroundColor = .systemBlue
            openAction.image = UIImage(systemName: "arrow.right")
            actions.append(openAction)

            if block.isChecklist {
                let editAction = UIContextualAction(style: .normal, title: "Edit") { [weak self] _, _, done in
                    self?.focusBlock(at: indexPath.item, selectAll: false)
                    done(true)
                }
                editAction.backgroundColor = .systemGray
                editAction.image = UIImage(systemName: "pencil")
                actions.append(editAction)
            }
        }

        let config = UISwipeActionsConfiguration(actions: actions)
        config.performsFirstActionWithFullSwipe = block.linkTarget == nil
        return config
    }

    func collectionView(_ collectionView: UICollectionView, shouldHighlightItemAt indexPath: IndexPath) -> Bool {
        guard let item = dataSource.itemIdentifier(for: indexPath) else { return false }
        switch item {
        case .unlinkedFile:
            return true
        case .block(let index):
            guard blocks.indices.contains(index) else { return false }
            let block = blocks[index]
            let isLinked = block.linkTarget != nil && editingLinkedBlockIndex != index
            let isBrowsingChecklist = block.isChecklist && focusedBlockIndex == nil
            return isLinked || isBrowsingChecklist
        }
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        collectionView.deselectItem(at: indexPath, animated: true)
        guard let item = dataSource.itemIdentifier(for: indexPath) else { return }
        switch item {
        case .block(let index):
            handleRowTap(at: index)
        case .unlinkedFile(let entry):
            view.endEditing(true)
            onOpenDirectoryEntry?(entry)
        }
    }

    @objc private func handleBackgroundTap(_ gesture: UITapGestureRecognizer) {
        let point = gesture.location(in: collectionView)
        guard collectionView.indexPathForItem(at: point) == nil else { return }
        // Only treat taps strictly below the last rendered cell as empty-canvas taps;
        // never intercept taps on swipe action buttons (which sit alongside a shifted cell).
        let lastSection = unlinkedEntries.isEmpty ? Section.blocks.rawValue : Section.unlinked.rawValue
        let itemCount = collectionView.numberOfItems(inSection: lastSection)
        guard itemCount > 0,
              let lastAttrs = collectionView.layoutAttributesForItem(at: IndexPath(item: itemCount - 1, section: lastSection)),
              point.y > lastAttrs.frame.maxY + 8 else {
            return
        }
        if let lastIdx = blocks.indices.last {
            focusBlock(at: lastIdx, selectAll: false)
        }
    }
}

// MARK: - Block Cell

private final class BlockTextView: UITextView {
    var onBackspaceAtStart: (() -> Void)?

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

@MainActor
private final class MarkdownBlockCell: UICollectionViewListCell, UITextViewDelegate {
    let textView = BlockTextView()
    private let checkboxButton = UIButton(type: .system)
    private let bulletImageView = UIImageView()
    private let orderedLabel = UILabel()
    private let placeholderLabel = UILabel()
    private let rowAccessibilityProxy = AccessibleRowProxyView()

    private var leadingConstraint: NSLayoutConstraint!
    private var textLeadingConstraint: NSLayoutConstraint!
    private var textTrailingConstraint: NSLayoutConstraint!
    private var topConstraint: NSLayoutConstraint!
    private var bottomConstraint: NSLayoutConstraint!
    private var minHeightConstraint: NSLayoutConstraint!
    private var checkboxCenterYConstraint: NSLayoutConstraint!
    private var bulletCenterXConstraint: NSLayoutConstraint!
    private var bulletCenterYConstraint: NSLayoutConstraint!

    private var currentBlock: MarkdownBlock?
    private var isEditingLinked = false
    private var isProgrammaticUpdate = false

    private var onTextChange: ((String) -> Void)?
    private var onReturn: ((Int) -> Void)?
    private var onBackspaceAtStart: (() -> Void)?
    private var onToggleChecklist: (() -> Void)?
    private var onBeginEditing: (() -> Void)?
    private var onEndEditing: (() -> Void)?
    private var onHeightInvalidated: (() -> Void)?
    private var onTapRow: (() -> Void)?
    private var onOpenSubNote: (() -> Void)?
    private var onEditLinkedLabel: (() -> Void)?

    private static let uncheckedTint = UIColor { traits in
        traits.userInterfaceStyle == .dark ? UIColor(white: 0.65, alpha: 1) : UIColor(white: 0.42, alpha: 1)
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        automaticallyUpdatesBackgroundConfiguration = true
        contentView.backgroundColor = .clear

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
        orderedLabel.textColor = .secondaryLabel
        orderedLabel.isUserInteractionEnabled = false
        orderedLabel.isAccessibilityElement = false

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
        placeholderLabel.text = "Start writing…"
        placeholderLabel.textColor = .tertiaryLabel
        placeholderLabel.isUserInteractionEnabled = false
        placeholderLabel.isAccessibilityElement = false

        rowAccessibilityProxy.translatesAutoresizingMaskIntoConstraints = false
        rowAccessibilityProxy.onActivate = { [weak self] in
            self?.onTapRow?()
        }

        contentView.addSubview(checkboxButton)
        contentView.addSubview(bulletImageView)
        contentView.addSubview(orderedLabel)
        contentView.addSubview(textView)
        contentView.addSubview(placeholderLabel)
        contentView.addSubview(rowAccessibilityProxy)

        leadingConstraint = checkboxButton.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 8)
        textLeadingConstraint = textView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 20)
        textTrailingConstraint = textView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -16)
        topConstraint = textView.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 15)
        bottomConstraint = contentView.bottomAnchor.constraint(equalTo: textView.bottomAnchor, constant: 15)
        bottomConstraint.priority = UILayoutPriority(999)
        minHeightConstraint = contentView.heightAnchor.constraint(greaterThanOrEqualToConstant: 52)
        minHeightConstraint.priority = UILayoutPriority(998)
        checkboxCenterYConstraint = checkboxButton.centerYAnchor.constraint(equalTo: textView.topAnchor, constant: 11)
        bulletCenterXConstraint = bulletImageView.centerXAnchor.constraint(equalTo: textView.leadingAnchor, constant: -12)
        bulletCenterYConstraint = bulletImageView.centerYAnchor.constraint(equalTo: textView.topAnchor, constant: 11)
        let separatorLeading = separatorLayoutGuide.leadingAnchor.constraint(equalTo: textView.leadingAnchor)
        separatorLeading.priority = UILayoutPriority(999)

        NSLayoutConstraint.activate([
            leadingConstraint,
            checkboxButton.widthAnchor.constraint(equalToConstant: 44),
            checkboxButton.heightAnchor.constraint(equalToConstant: 44),
            checkboxCenterYConstraint,

            bulletCenterXConstraint,
            bulletCenterYConstraint,

            orderedLabel.trailingAnchor.constraint(equalTo: textView.leadingAnchor, constant: -6),
            orderedLabel.firstBaselineAnchor.constraint(equalTo: textView.firstBaselineAnchor),

            textLeadingConstraint,
            textTrailingConstraint,
            topConstraint,
            bottomConstraint,
            minHeightConstraint,
            separatorLeading,

            placeholderLabel.leadingAnchor.constraint(equalTo: textView.leadingAnchor),
            placeholderLabel.topAnchor.constraint(equalTo: textView.topAnchor),

            rowAccessibilityProxy.leadingAnchor.constraint(equalTo: textView.leadingAnchor),
            rowAccessibilityProxy.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            rowAccessibilityProxy.topAnchor.constraint(equalTo: contentView.topAnchor),
            rowAccessibilityProxy.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("Use init(frame:)") }

    func configure(
        block: MarkdownBlock,
        isPlaceholderTitle: Bool,
        isEditingLinked: Bool,
        isAnyBlockFocused: Bool,
        keyboard: MarkdownKeyboard,
        onTextChange: @escaping (String) -> Void,
        onReturn: @escaping (Int) -> Void,
        onBackspaceAtStart: @escaping () -> Void,
        onToggleChecklist: @escaping () -> Void,
        onBeginEditing: @escaping () -> Void,
        onEndEditing: @escaping () -> Void,
        onHeightInvalidated: @escaping () -> Void,
        onTapRow: @escaping () -> Void,
        onOpenSubNote: @escaping () -> Void,
        onEditLinkedLabel: @escaping () -> Void
    ) {
        self.currentBlock = block
        self.isEditingLinked = isEditingLinked
        self.onTextChange = onTextChange
        self.onReturn = onReturn
        self.onBackspaceAtStart = onBackspaceAtStart
        textView.onBackspaceAtStart = onBackspaceAtStart
        self.onToggleChecklist = onToggleChecklist
        self.onBeginEditing = onBeginEditing
        self.onEndEditing = onEndEditing
        self.onHeightInvalidated = onHeightInvalidated
        self.onTapRow = onTapRow
        self.onOpenSubNote = onOpenSubNote
        self.onEditLinkedLabel = onEditLinkedLabel

        textView.inputAccessoryView = keyboard

        let indent = CGFloat(block.indentLevel) * 20
        let bodyFont = UIFont.preferredFont(forTextStyle: .body)
        let firstLineCenterY = round(bodyFont.lineHeight / 2)
        checkboxCenterYConstraint.constant = firstLineCenterY
        bulletCenterYConstraint.constant = firstLineCenterY
        let bulletPointSize = min(22, max(10, round(bodyFont.pointSize * 0.58)))
        let bulletConfig = UIImage.SymbolConfiguration(pointSize: bulletPointSize, weight: .regular)
        bulletImageView.image = UIImage(systemName: "circle.fill", withConfiguration: bulletConfig)
        let listTextLeading = 8 + indent + 44 + (bodyFont.pointSize > 24 ? 6 : 0)
        // Center bullet on the exact same axis as the checkbox circle (8 + indent + 22).
        bulletCenterXConstraint.constant = (8 + indent + 22) - listTextLeading
        let isLinked = block.linkTarget != nil && !isEditingLinked

        checkboxButton.isHidden = !block.isChecklist
        bulletImageView.isHidden = { if case .bullet = block.kind { return false }; return true }()
        orderedLabel.isHidden = { if case .ordered = block.kind { return false }; return true }()
        accessories = isLinked ? [.disclosureIndicator()] : []

        // Let linked rows and browsing checklist rows pass touches through to UICollectionView
        // for native cell press highlight and selection while exposing a clean button to VoiceOver.
        let useRowTap = isLinked || (block.isChecklist && !isAnyBlockFocused && !textView.isFirstResponder)
        rowAccessibilityProxy.isHidden = !useRowTap
        rowAccessibilityProxy.isAccessibilityElement = useRowTap
        textView.isUserInteractionEnabled = !useRowTap
        textView.isAccessibilityElement = !useRowTap

        let font: UIFont
        var textColor: UIColor = .label
        var strikethrough = false

        switch block.kind {
        case .heading(let level, _):
            let style: UIFont.TextStyle = level == 1 ? .title1 : (level == 2 ? .title2 : .title3)
            let base = UIFont.preferredFont(forTextStyle: style)
            let desc = base.fontDescriptor.withSymbolicTraits(.traitBold) ?? base.fontDescriptor
            font = UIFont(descriptor: desc, size: base.pointSize)
            textLeadingConstraint.constant = 20
            topConstraint.constant = 10
            bottomConstraint.constant = 6
            minHeightConstraint.constant = 0
            textView.backgroundColor = .clear
            textView.textContainerInset = .zero

        case .paragraph:
            font = bodyFont
            textLeadingConstraint.constant = 20
            topConstraint.constant = 4
            bottomConstraint.constant = 4
            minHeightConstraint.constant = 0
            textView.backgroundColor = .clear
            textView.textContainerInset = .zero

        case .bullet:
            font = bodyFont
            textLeadingConstraint.constant = listTextLeading
            topConstraint.constant = 15
            bottomConstraint.constant = 15
            minHeightConstraint.constant = 52
            textView.backgroundColor = .clear
            textView.textContainerInset = .zero

        case .checklist(let checked, _):
            font = bodyFont
            leadingConstraint.constant = 8 + indent
            textLeadingConstraint.constant = listTextLeading
            topConstraint.constant = 15
            bottomConstraint.constant = 15
            minHeightConstraint.constant = 52
            textView.backgroundColor = .clear
            textView.textContainerInset = .zero
            let symConfig = UIImage.SymbolConfiguration(pointSize: min(34, round(bodyFont.pointSize * 1.12)), weight: checked ? .medium : .regular)
            let symbol = UIImage(systemName: checked ? "checkmark.circle.fill" : "circle", withConfiguration: symConfig)
            checkboxButton.setImage(symbol, for: .normal)
            checkboxButton.tintColor = checked ? .systemBlue : Self.uncheckedTint
            checkboxButton.accessibilityLabel = block.displayText.isEmpty ? "Checklist item" : block.displayText
            checkboxButton.accessibilityValue = checked ? "Completed" : "Incomplete"
            checkboxButton.accessibilityIdentifier = "Checklist item"
            if checked {
                textColor = .secondaryLabel
                strikethrough = true
            }

        case .ordered(let number, _):
            font = bodyFont
            orderedLabel.font = .monospacedDigitSystemFont(ofSize: bodyFont.pointSize, weight: .regular)
            orderedLabel.text = "\(number)."
            textLeadingConstraint.constant = 20 + indent + 26
            topConstraint.constant = 15
            bottomConstraint.constant = 15
            minHeightConstraint.constant = 52
            textView.backgroundColor = .clear
            textView.textContainerInset = .zero

        case .codeBlock:
            font = UIFont.monospacedSystemFont(ofSize: max(13, bodyFont.pointSize * 0.9), weight: .regular)
            textLeadingConstraint.constant = 20
            topConstraint.constant = 8
            bottomConstraint.constant = 8
            minHeightConstraint.constant = 0
            textView.backgroundColor = .secondarySystemBackground
            textView.layer.cornerRadius = 8
            textView.textContainerInset = UIEdgeInsets(top: 10, left: 10, bottom: 10, right: 10)
        }

        textTrailingConstraint.constant = -16
        placeholderLabel.font = font
        placeholderLabel.text = isPlaceholderTitle ? "Title" : ""
        placeholderLabel.isHidden = !(isPlaceholderTitle && block.displayText.isEmpty)

        if !textView.isFirstResponder || textView.text != block.displayText {
            isProgrammaticUpdate = true
            textView.font = font
            let attributed = NSMutableAttributedString(string: block.displayText, attributes: [
                .font: font,
                .foregroundColor: textColor,
            ])
            if strikethrough && attributed.length > 0 {
                attributed.addAttributes([
                    .strikethroughStyle: NSUnderlineStyle.single.rawValue,
                    .strikethroughColor: UIColor.tertiaryLabel,
                ], range: NSRange(location: 0, length: attributed.length))
            }
            textView.attributedText = attributed
            textView.typingAttributes = [.font: font, .foregroundColor: textColor]
            textView.invalidateIntrinsicContentSize()
            isProgrammaticUpdate = false
        }

        // Accessibility
        textView.accessibilityLabel = block.isListItem ? block.displayText : "Note text"
        textView.accessibilityIdentifier = block.isListItem ? "block-list-item" : "Note text"
        rowAccessibilityProxy.accessibilityLabel = block.displayText.isEmpty ? "List item" : block.displayText
        rowAccessibilityProxy.accessibilityValue = block.isChecklist ? (block.isChecked ? "Completed" : "Incomplete") : nil
        rowAccessibilityProxy.accessibilityTraits = [.button]
        rowAccessibilityProxy.accessibilityHint = isLinked ? "Opens linked note" : "Toggles completion"
        rowAccessibilityProxy.accessibilityIdentifier = isLinked ? "linked-item-\(block.displayText)" : "checklist-row-\(block.displayText)"

        var customActions: [UIAccessibilityCustomAction] = []
        if block.isChecklist {
            let toggleName = block.isChecked ? "Mark incomplete" : "Mark complete"
            customActions.append(UIAccessibilityCustomAction(name: toggleName) { [weak self] _ in
                self?.onToggleChecklist?()
                return true
            })
        }
        if block.isListItem {
            if block.linkTarget == nil {
                customActions.append(UIAccessibilityCustomAction(name: "Open sub-note") { [weak self] _ in
                    self?.onOpenSubNote?()
                    return true
                })
            } else {
                customActions.append(UIAccessibilityCustomAction(name: "Edit label") { [weak self] _ in
                    self?.onEditLinkedLabel?()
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
        if currentBlock?.kind == .codeBlock { return true }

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

// MARK: - Unlinked Sibling Appendix Cells

@MainActor
private final class UnlinkedEntryCell: UICollectionViewListCell {
    func configure(entry: DirectoryEntry) {
        var config = defaultContentConfiguration()
        config.text = entry.title
        config.textProperties.font = .preferredFont(forTextStyle: .headline)
        config.textProperties.color = .label
        config.textProperties.numberOfLines = 0
        config.secondaryText = entry.preview
        config.secondaryTextProperties.font = .preferredFont(forTextStyle: .subheadline)
        config.secondaryTextProperties.color = UIColor { traits in
            traits.userInterfaceStyle == .dark ? UIColor(white: 0.72, alpha: 1) : UIColor(white: 0.36, alpha: 1)
        }
        config.secondaryTextProperties.numberOfLines = 0
        let iconName = entry.isDirectory ? "folder" : "doc.text"
        config.image = UIImage(systemName: iconName)
        config.imageProperties.tintColor = UIColor { traits in
            traits.userInterfaceStyle == .dark ? UIColor(white: 0.72, alpha: 1) : UIColor(white: 0.36, alpha: 1)
        }
        contentConfiguration = config
        accessories = [.disclosureIndicator()]
        accessibilityIdentifier = "unlinked-entry-\(entry.path)"
    }
}
