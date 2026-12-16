import Foundation
import Observation
import SwiftUI
import UIKit

struct SegmentedToolbarState: Equatable {
    var allowsDocumentEditing: Bool = true
    var heading: SegmentedHeadingLevel = .body
    var isInChecklist: Bool = false
    var isBullet: Bool = false
    var canFormatProse: Bool = false
}

/// Single owner of a segmented note's editing state, focus, scoped saves,
/// quick-note conflict detection, and companion-page synchronization.
@MainActor
@Observable
final class SegmentedEditorSession {
    enum PersistenceScope {
        case document
        case checklist
    }

    struct QuickNoteBaseline {
        let itemID: UUID
        let childPath: String?
        let text: String
    }

    enum FocusTarget: Equatable {
        case title
        case prose(UUID)
        case checklistItem(UUID)
        case table(UUID)
        case linkList(UUID)
    }

    enum LinkListFocusTarget: Equatable {
        case item(UUID)
        case newItem
    }

    struct LinkListFocusRequest: Equatable {
        let blockID: UUID
        let target: LinkListFocusTarget
        let token: Int
    }

    var activeFocus: FocusTarget? = nil
    var linkListFocusRequest: LinkListFocusRequest? = nil
    @ObservationIgnored private var linkListFocusCounter: Int = 0

    var isAnyBlockFocused: Bool {
        activeFocus != nil || focusedProseID != nil || focusedItemID != nil
    }

    func setWidgetFocus(_ target: FocusTarget?) {
        activeFocus = target
        switch target {
        case .table, .linkList:
            focusedProseID = nil
            focusedItemID = nil
            onRequestActiveField?(nil)
        case .title:
            focusedProseID = nil
            focusedItemID = nil
        case .prose(let id):
            focusedProseID = id
            focusedItemID = nil
        case .checklistItem(let id):
            focusedProseID = nil
            focusedItemID = id
        case nil:
            break
        }
    }

    var parsed = SegmentedDocument(title: "", hasLeadingTitle: true, blocks: [])
    var persistedBody = ""
    var persistedDocument = SegmentedDocument(title: "", hasLeadingTitle: false, blocks: [])

    var focusedItemID: UUID? {
        didSet {
            if focusedItemID != oldValue {
                refreshToolbarState()
            }
        }
    }
    var focusedProseID: UUID? {
        didSet {
            if focusedProseID != oldValue {
                refreshToolbarState()
            }
        }
    }
    var proseAction: SegmentedProseAction = .none
    var proseActiveState = SegmentedProseActiveState() {
        didSet {
            if proseActiveState != oldValue {
                refreshToolbarState()
            }
        }
    }
    var toolbarState = SegmentedToolbarState()
    var proseFocusOffset: Int?
    var proseFocusTokens: [UUID: Int] = [:]
    var itemFocusTokens: [UUID: Int] = [:]

    var quickNoteDraft: String = ""
    var quickNoteBaseline: QuickNoteBaseline?
    var quickNoteConflicts: [UUID: String] = [:]
    var showsQuickNoteConflict = false
    var duePickerItemID: UUID?
    var duePickerDate: Date = Date()

    // Bound context updated by the hosting view
    @ObservationIgnored var store: WorkspaceStore?
    @ObservationIgnored var path: String = ""
    @ObservationIgnored var allowsEditing: Bool = true {
        didSet {
            if allowsEditing != oldValue {
                refreshToolbarState()
            }
        }
    }
    @ObservationIgnored var showsProperties: Bool = false
    @ObservationIgnored var liveMarkers: [LiveCollaboratorMarker] = []
    @ObservationIgnored var liveHighlights: [AuthoredRange] = []

    /// Debounce interval for high-frequency typing edits (`updateProse`, `updateTitle`, unlinked `updateItemTitle`).
    /// Set to `0` in tests that want synchronous persistence.
    @ObservationIgnored var persistDebounceNanoseconds: UInt64 = 350_000_000
    @ObservationIgnored private var pendingPersistTask: Task<Void, Never>?
    @ObservationIgnored private var pendingPersistScope: PersistenceScope?

    var hasPendingPersist: Bool {
        pendingPersistScope != nil
    }

    @ObservationIgnored var onEdit: ((_ original: String, _ updated: String) -> Bool)?
    @ObservationIgnored var onHideProperties: (() -> Void)?
    @ObservationIgnored var onOpenLinkedTarget: ((String, Bool) -> Void)?
    @ObservationIgnored var onOpenPendingSubNote: ((MarkdownBlock) -> Void)?
    @ObservationIgnored var onDismissKeyboard: (() -> Void)?
    @ObservationIgnored var onRequestActiveField: ((SegmentedNoteEditor.ActiveField?) -> Void)?

    var isInChecklist: Bool {
        focusedItemID != nil
    }

    func updateProseActiveState(_ state: SegmentedProseActiveState) {
        if proseActiveState != state {
            proseActiveState = state
        }
    }

    private func refreshToolbarState() {
        let next = SegmentedToolbarState(
            allowsDocumentEditing: allowsEditing,
            heading: proseActiveState.heading,
            isInChecklist: focusedItemID != nil,
            isBullet: focusedItemID == nil && proseActiveState.isBullet,
            canFormatProse: focusedItemID == nil && focusedProseID != nil
        )
        if toolbarState != next {
            toolbarState = next
        }
    }

    // MARK: - Loading & Scoped Persistence

    func loadFromBody(_ text: String, preserveBlockIDs: Bool = true) {
        pendingPersistTask?.cancel()
        pendingPersistTask = nil
        pendingPersistScope = nil
        parsed = preserveBlockIDs
            ? SegmentedDocumentCodec.parse(text, preservingIDsFrom: parsed.blocks)
            : SegmentedDocumentCodec.parse(text)
        persistedBody = text
        persistedDocument = parsed
    }

    func schedulePersist(scope: PersistenceScope = .document) {
        if persistDebounceNanoseconds == 0 {
            persist(scope: scope)
            return
        }
        if pendingPersistScope != .document {
            pendingPersistScope = scope
        }
        pendingPersistTask?.cancel()
        let delay = persistDebounceNanoseconds
        pendingPersistTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: delay)
            guard !Task.isCancelled else { return }
            self?.flushPendingPersist()
        }
    }

    func flushPendingPersist() {
        pendingPersistTask?.cancel()
        pendingPersistTask = nil
        guard let scope = pendingPersistScope else { return }
        pendingPersistScope = nil
        persist(scope: scope)
    }

    func persist(scope: PersistenceScope = .document) {
        pendingPersistTask?.cancel()
        pendingPersistTask = nil
        let effectiveScope: PersistenceScope = (pendingPersistScope == .document || scope == .document) ? .document : .checklist
        pendingPersistScope = nil

        guard allowsEditing else { return }
        let updated = SegmentedDocumentCodec.applyingChanges(from: persistedDocument, to: parsed, in: persistedBody)
        guard updated != persistedBody else { return }
        guard onEdit?(persistedBody, updated) == true else { return }
        persistedBody = updated
        persistedDocument = SegmentedDocumentCodec.parse(updated, preservingIDsFrom: parsed.blocks)
    }

    func updateTitle(_ value: String) {
        guard allowsEditing else { return }
        let lines = value.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
        parsed.title = lines.first.map(String.init) ?? ""
        parsed.hasLeadingTitle = true
        if lines.count > 1 {
            jumpFromTitleIntoBody(carrying: String(lines[1]))
        } else {
            schedulePersist(scope: .document)
        }
    }

    func updateProse(blockID: UUID, text: String) {
        guard allowsEditing,
              let index = parsed.blocks.firstIndex(where: { $0.id == blockID }) else { return }
        parsed.blocks[index] = .prose(id: blockID, text: text)
        schedulePersist(scope: .document)
    }

    func insertExternalSnippet(_ snippet: String) {
        guard allowsEditing else { return }
        let trimmed = snippet.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let appended = SegmentedDocumentCodec.parse(trimmed).blocks
        parsed.blocks.append(contentsOf: appended)
        persist(scope: .document)
    }

    enum ImageInsertionTarget {
        case atBlockIndex(Int)
        case splittingProse(blockID: UUID, before: String, after: String)
    }

    func pasteImage(_ image: UIImage, afterBlockIndex blockIndex: Int) {
        insertImages([image], at: .atBlockIndex(min(blockIndex + 1, parsed.blocks.count)))
    }

    func insertImages(_ images: [UIImage], at target: ImageInsertionTarget) {
        guard allowsEditing, let store, !images.isEmpty else { return }
        flushPendingPersist()
        var imageBlocks: [SegmentedBlock] = []
        for image in images {
            guard let markdown = store.savePhoto(image, forNotePath: path) else { continue }
            imageBlocks.append(contentsOf: SegmentedDocumentCodec.parse(markdown).blocks)
        }
        guard !imageBlocks.isEmpty else { return }

        withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
            switch target {
            case .atBlockIndex(let rawIndex):
                let insertIdx = max(0, min(rawIndex, parsed.blocks.count))
                parsed.blocks.insert(contentsOf: imageBlocks, at: insertIdx)
            case .splittingProse(let blockID, let before, let after):
                let cleanBefore = before.trimmingCharacters(in: .newlines)
                let cleanAfter = after.trimmingCharacters(in: .newlines)
                var replacement: [SegmentedBlock] = []
                if !cleanBefore.isEmpty {
                    replacement.append(.prose(id: blockID, text: cleanBefore))
                }
                replacement.append(contentsOf: imageBlocks)
                if !cleanAfter.isEmpty {
                    replacement.append(.prose(text: cleanAfter))
                }
                if let blockIndex = parsed.blocks.firstIndex(where: { $0.id == blockID }) {
                    parsed.blocks.replaceSubrange(blockIndex...blockIndex, with: replacement)
                } else {
                    parsed.blocks.append(contentsOf: imageBlocks)
                }
            }
        }
        persist(scope: .document)
    }

    func dismissEditing() {
        flushPendingPersist()
        commitQuickNoteIfNeeded()
        pruneEmptyChecklistItems(keeping: nil)
        pruneEmptyProseBlocks(keeping: nil)
        withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
            activeFocus = nil
            focusedItemID = nil
            focusedProseID = nil
            duePickerItemID = nil
            linkListFocusRequest = nil
        }
        onRequestActiveField?(nil)
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        onDismissKeyboard?()
    }

    func pruneEmptyProseBlocks(keeping keptBlockID: UUID? = nil) {
        guard allowsEditing else { return }
        var removedAny = false
        var idx = parsed.blocks.count - 1
        while idx >= 0 {
            if case .prose(let id, let text) = parsed.blocks[idx],
               id != keptBlockID,
               text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                parsed.blocks.remove(at: idx)
                removedAny = true
            }
            idx -= 1
        }
        if removedAny {
            mergeAdjacentProseBlocks()
        }
    }

    func pruneEmptyChecklistItems(keeping keptItemID: UUID? = nil) {
        guard allowsEditing else { return }
        var changed = false
        var idx = parsed.blocks.count - 1
        while idx >= 0 {
            if case .checklist(let id, var items) = parsed.blocks[idx] {
                let beforeCount = items.count
                items.removeAll { item in
                    item.id != keptItemID
                        && item.linkTarget == nil
                        && item.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                }
                if items.count != beforeCount {
                    changed = true
                    if items.isEmpty {
                        parsed.blocks.remove(at: idx)
                        mergeAdjacentProseBlocks()
                    } else {
                        parsed.blocks[idx] = .checklist(id: id, items: items)
                    }
                }
            }
            idx -= 1
        }
        if changed {
            persist(scope: .checklist)
        }
    }

    func assignMentionedMember(_ member: HouseholdMember, blockIndex: Int, itemID: UUID) {
        guard allowsEditing,
              let store,
              store.roster != nil,
              blockIndex < parsed.blocks.count,
              case .checklist(_, let items) = parsed.blocks[blockIndex],
              let item = items.first(where: { $0.id == itemID }) else { return }

        let currentTitle = displayTitle(for: item)
        let stripped = currentTitle
            .replacingOccurrences(of: #"(?:^|\s)@[^\s@#]*$"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\s{2,}"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if stripped != currentTitle {
            updateItemTitle(blockIndex: blockIndex, itemID: itemID, newTitle: stripped)
        }
        guard !stripped.isEmpty else { return }
        setAssignee(member, blockIndex: blockIndex, itemID: itemID)
    }

    func setAssignee(_ member: HouseholdMember?, blockIndex: Int, itemID: UUID) {
        guard allowsEditing, let store else { return }
        let reference = store.roster.flatMap { roster in member?.reference(in: roster) }
        guard let childPath = ensureLinkedChildPath(
            blockIndex: blockIndex, itemID: itemID, assignedToReference: reference
        ), store.exists(childPath) else { return }
        let source = store.text(for: childPath)
        let document = NoteDocument(source)
        guard !document.isLocked,
              let updated = try? document.settingPerson(.assignedTo, reference: reference),
              updated != source else { return }
        store.edit(childPath, text: updated)
    }

    // MARK: - Frontmatter-Only Metadata & Single-Source-of-Truth Title Sync

    func resolvedChildPath(for item: SegmentedChecklistItem) -> String? {
        guard let target = item.linkTarget, !target.isEmpty else { return nil }
        if let store {
            return WorkspacePath.resolveLink(target, from: path, in: store.index.pathCatalog)
        }
        return WorkspacePath.resolveLink(target, from: path)
    }

    func displayTitle(for item: SegmentedChecklistItem) -> String {
        if let target = item.linkTarget,
           let linked = store?.index.checklistLinkedNote(target, from: path) {
            return linked.title
        }
        return item.title
    }

    func dueDate(for item: SegmentedChecklistItem) -> Date? {
        guard let store, let childPath = resolvedChildPath(for: item), store.exists(childPath) else { return nil }
        return NoteDocument(store.text(for: childPath)).dueDate
    }

    func assignedMemberReference(for item: SegmentedChecklistItem) -> String? {
        guard let store, let childPath = resolvedChildPath(for: item), store.exists(childPath) else { return nil }
        return NoteDocument(store.text(for: childPath)).assignedTo
    }

    func notePreview(for item: SegmentedChecklistItem) -> String? {
        guard let target = item.linkTarget else { return nil }
        let linked = store?.index.checklistLinkedNote(target, from: path)
        return WorkspaceIndex.checklistPreview(for: linked, itemTitle: displayTitle(for: item))
    }

    func createCompanionPage(title: String, initialNote: String?, dueISODate: String?) -> String? {
        guard let store else { return nil }
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanTitle.isEmpty else { return nil }

        let companionDir = WorkspacePath.companionDirectory(for: path, in: store.index.pathCatalog)
        let slug = WorkspacePath.slugify(cleanTitle)
        let childPath = store.availablePath(inDirectory: companionDir, slug: slug)

        var source = "# \(cleanTitle)\n"
        if let note = initialNote?.trimmingCharacters(in: .whitespacesAndNewlines), !note.isEmpty {
            source += "\n\(note)\n"
        }
        if let dueISODate, let withDue = try? NoteDocument(source).settingDueDate(dueISODate) {
            source = withDue
        }

        store.edit(childPath, text: source)
        return WorkspacePath.relativeLink(from: path, to: childPath)
    }

    func sourceChecklistBlock(for itemID: UUID) -> MarkdownBlock? {
        flushPendingPersist()
        return SegmentedDocumentCodec.sourceChecklistBlock(
            in: persistedBody,
            persistedDocument: persistedDocument,
            itemID: itemID
        )
    }

    func ensureLinkedChildPath(
        blockIndex: Int,
        itemID: UUID,
        initialNote: String? = nil,
        dueISODate: String? = nil,
        assignedToReference: String? = nil
    ) -> String? {
        guard allowsEditing,
              let store,
              blockIndex < parsed.blocks.count,
              case .checklist(_, let items) = parsed.blocks[blockIndex],
              let item = items.first(where: { $0.id == itemID }) else { return nil }

        if let existing = resolvedChildPath(for: item), store.exists(existing) { return existing }
        guard initialNote != nil || dueISODate != nil || assignedToReference != nil,
              let block = sourceChecklistBlock(for: itemID), block.linkTarget == nil else { return nil }
        let parent = NoteDocument(store.text(for: path))
        guard !parent.isLocked, parent.body.utf16.elementsEqual(persistedBody.utf16) else { return nil }
        let draft = PendingSubNote(parentPath: path, block: block)
        guard !draft.title.isEmpty else { return nil }
        let childPath = store.proposedSubNotePath(for: draft)
        var source = draft.initialBody
        if let initialNote {
            source += "\n\(initialNote)\n"
        }
        if let dueISODate, let updated = try? NoteDocument(source).settingDueDate(dueISODate) {
            source = updated
        }
        if let assignedToReference, let updated = try? NoteDocument(source).settingPerson(.assignedTo, reference: assignedToReference) {
            source = updated
        }
        store.promotePendingSubNote(parentPath: path, block: block, targetPath: childPath, initialText: source)
        if store.didFailSave(childPath) {
            onOpenLinkedTarget?(WorkspacePath.relativeLink(from: path, to: childPath), false)
            return nil
        }
        loadFromBody(NoteDocument(store.text(for: path)).body)
        return childPath
    }

    func commitMentionAssignmentIfNeeded(blockIndex: Int, itemID: UUID) {
        guard allowsEditing,
              let store,
              let roster = store.roster,
              blockIndex < parsed.blocks.count,
              case .checklist(_, let items) = parsed.blocks[blockIndex],
              let item = items.first(where: { $0.id == itemID }) else { return }

        let currentTitle = displayTitle(for: item)
        guard let extracted = SegmentedDocumentCodec.extractingMemberMention(from: currentTitle, roster: roster),
              !extracted.cleanedText.isEmpty else { return }

        // First strip @mention from the item title and persist so the companion file gets the clean title
        updateItemTitle(blockIndex: blockIndex, itemID: itemID, newTitle: extracted.cleanedText)
        let ref = extracted.member.reference(in: roster)
        guard let childPath = ensureLinkedChildPath(blockIndex: blockIndex, itemID: itemID, assignedToReference: ref),
              store.exists(childPath) else { return }

        let currentSource = store.text(for: childPath)
        let childDoc = NoteDocument(currentSource)
        guard !childDoc.isLocked else { return }
        if let updated = try? childDoc.settingPerson(.assignedTo, reference: ref),
           updated != currentSource {
            store.edit(childPath, text: updated)
        }
    }

    func commitQuickNoteIfNeeded() {
        guard allowsEditing,
              let store,
              let itemID = focusedItemID,
              let blockIdx = blockIndex(containing: itemID) else { return }

        commitMentionAssignmentIfNeeded(blockIndex: blockIdx, itemID: itemID)

        guard blockIdx < parsed.blocks.count,
              case .checklist(_, let items) = parsed.blocks[blockIdx],
              let item = items.first(where: { $0.id == itemID }) else { return }

        guard let baseline = quickNoteBaseline, baseline.itemID == itemID else { return }
        let trimmedNote = quickNoteDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmedNote != baseline.text else { return }
        let childPath = resolvedChildPath(for: item)
        guard baseline.childPath == childPath else {
            quickNoteConflicts[itemID] = trimmedNote
            showsQuickNoteConflict = true
            return
        }

        if let childPath, store.exists(childPath) {
            let currentSource = store.text(for: childPath)
            guard !NoteDocument(currentSource).isLocked else { return }
            switch SegmentedDocumentCodec.leadNoteEdit(
                in: currentSource,
                baseline: baseline.text,
                draft: trimmedNote,
                titleFallback: displayTitle(for: item)
            ) {
            case .conflicting:
                quickNoteConflicts[itemID] = trimmedNote
                showsQuickNoteConflict = true
                return
            case .unchanged:
                break
            case .replace(let updated):
                store.edit(childPath, text: updated)
            }
            quickNoteBaseline = QuickNoteBaseline(itemID: itemID, childPath: childPath, text: trimmedNote)
            quickNoteConflicts.removeValue(forKey: itemID)
        } else if let createdPath = ensureLinkedChildPath(blockIndex: blockIdx, itemID: itemID, initialNote: trimmedNote) {
            quickNoteBaseline = QuickNoteBaseline(itemID: itemID, childPath: createdPath, text: trimmedNote)
        }
    }

    // MARK: - Focus & Canvas Navigation

    func blockIndex(containing itemID: UUID) -> Int? {
        parsed.blocks.firstIndex { block in
            if case .checklist(_, let items) = block {
                return items.contains(where: { $0.id == itemID })
            }
            return false
        }
    }

    func activateChecklistFocus(itemID: UUID, proxy: ScrollViewProxy? = nil) {
        guard allowsEditing else { return }
        if focusedItemID != itemID {
            commitQuickNoteIfNeeded()
            pruneEmptyChecklistItems(keeping: itemID)
        }
        if showsProperties {
            withAnimation(.easeOut(duration: 0.2)) {
                onHideProperties?()
            }
        }
        let entering = focusedItemID != itemID || quickNoteBaseline?.itemID != itemID
        withAnimation(.spring(response: 0.3, dampingFraction: 0.82)) {
            focusedItemID = itemID
            focusedProseID = nil
        }
        if entering {
            var childPath: String?
            if let blockIdx = blockIndex(containing: itemID),
               case .checklist(_, let items) = parsed.blocks[blockIdx],
               let item = items.first(where: { $0.id == itemID }) {
                childPath = resolvedChildPath(for: item)
            }
            let baseline = childPath.flatMap { path in
                store.map { SegmentedDocumentCodec.extractLeadNoteText(from: $0.text(for: path)) }
            } ?? ""
            quickNoteBaseline = QuickNoteBaseline(itemID: itemID, childPath: childPath, text: baseline)
            quickNoteDraft = quickNoteConflicts[itemID] ?? baseline
        }
        if let proxy {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) {
                withAnimation(.easeOut(duration: 0.25)) {
                    proxy.scrollTo(itemID, anchor: .center)
                }
            }
        }
    }

    func sourceRange(for blockID: UUID) -> NSRange? {
        guard let index = persistedDocument.blocks.firstIndex(where: { $0.id == blockID }),
              persistedDocument.blockRanges.indices.contains(index) else { return nil }
        return persistedDocument.blockRanges[index]
    }

    func markers(for blockID: UUID) -> [LiveCollaboratorMarker] {
        guard !liveMarkers.isEmpty, let source = sourceRange(for: blockID) else { return [] }
        return liveMarkers.compactMap { marker in
            guard marker.range.lowerBound >= source.location, marker.range.lowerBound <= NSMaxRange(source) else { return nil }
            return LiveCollaboratorMarker(
                endpoint: marker.endpoint,
                name: marker.name,
                editing: marker.editing,
                range: (marker.range.lowerBound - source.location)..<(min(NSMaxRange(source), marker.range.upperBound) - source.location),
                showNameUntil: marker.showNameUntil
            )
        }
    }

    func highlights(for blockID: UUID) -> [AuthoredRange] {
        guard !liveHighlights.isEmpty, let source = sourceRange(for: blockID) else { return [] }
        return liveHighlights.compactMap { highlight in
            let lower = max(source.location, highlight.range.lowerBound)
            let upper = min(NSMaxRange(source), highlight.range.upperBound)
            guard lower < upper else { return nil }
            return AuthoredRange(author: highlight.author, range: (lower - source.location)..<(upper - source.location))
        }
    }

    func jumpFromTitleIntoBody(carrying remainder: String) {
        guard allowsEditing else { return }
        if let first = parsed.blocks.first, case .prose(let firstID, let existing) = first {
            if !remainder.isEmpty {
                let updated = existing.isEmpty ? remainder : "\(remainder)\n\(existing)"
                parsed.blocks[0] = .prose(id: firstID, text: updated)
            }
            persist(scope: .document)
            focusProseBlock(firstID)
        } else {
            let newID = UUID()
            parsed.blocks.insert(.prose(id: newID, text: remainder), at: 0)
            persist(scope: .document)
            focusProseBlock(newID)
        }
    }

    func focusProseBlock(_ blockID: UUID, at offset: Int? = nil) {
        proseFocusOffset = offset
        focusedItemID = nil
        onRequestActiveField?(nil)
        focusedProseID = blockID
        proseFocusTokens[blockID, default: 0] += 1
    }

    func focusChecklistItem(_ itemID: UUID) {
        focusedProseID = nil
        focusedItemID = itemID
        onRequestActiveField?(.checklistItem(itemID))
        itemFocusTokens[itemID, default: 0] += 1
    }

    func visibleLinkListItems(in items: [SegmentedLinkListItem]) -> [SegmentedLinkListItem] {
        guard let store else { return items }
        return items.filter { item in
            guard let resolved = store.index.checklistLinkedNote(item.target, from: path) else {
                return true
            }
            return !resolved.isArchived
        }
    }

    func focusLinkList(blockID: UUID, target: LinkListFocusTarget) {
        guard allowsEditing else { return }
        focusedProseID = nil
        focusedItemID = nil
        onRequestActiveField?(nil)
        activeFocus = .linkList(blockID)
        linkListFocusCounter += 1
        linkListFocusRequest = LinkListFocusRequest(
            blockID: blockID,
            target: target,
            token: linkListFocusCounter
        )
    }

    func moveFocusOutOfLinkList(blockID: UUID, delta: Int) -> Bool {
        guard allowsEditing,
              let blockIndex = parsed.blocks.firstIndex(where: { $0.id == blockID }) else { return false }
        if activeFocus == .linkList(blockID) {
            activeFocus = nil
        }
        if delta < 0 {
            if blockIndex == 0 {
                focusedProseID = nil
                focusedItemID = nil
                onRequestActiveField?(.title)
                return true
            }
            focusEndOfBlock(at: blockIndex - 1)
            return true
        } else if delta > 0 {
            var nextIdx = blockIndex + 1
            while nextIdx < parsed.blocks.count {
                switch parsed.blocks[nextIdx] {
                case .prose(let id, _):
                    focusProseBlock(id, at: 0)
                    return true
                case .checklist(_, let items):
                    if let first = items.first {
                        focusChecklistItem(first.id)
                        return true
                    }
                    nextIdx += 1
                case .linkList(let nextListID, let items):
                    if let first = visibleLinkListItems(in: items).first {
                        focusLinkList(blockID: nextListID, target: .item(first.id))
                        return true
                    }
                    nextIdx += 1
                case .image, .table, .cards, .inlineView:
                    nextIdx += 1
                }
            }
            let newID = UUID()
            parsed.blocks.append(.prose(id: newID, text: ""))
            persist(scope: .document)
            focusProseBlock(newID, at: 0)
            return true
        }
        return false
    }

    func focusEndOfBlock(at index: Int) {
        guard index >= 0, index < parsed.blocks.count else {
            focusedItemID = nil
            focusedProseID = nil
            onRequestActiveField?(.title)
            return
        }
        switch parsed.blocks[index] {
        case .prose(let id, _):
            focusProseBlock(id)
        case .checklist(_, let items):
            if let last = items.last {
                focusChecklistItem(last.id)
            } else {
                focusEndOfBlock(at: index - 1)
            }
        case .linkList(let listID, let items):
            if allowsEditing,
               let last = visibleLinkListItems(in: items).last {
                focusLinkList(blockID: listID, target: .item(last.id))
            } else {
                focusEndOfBlock(at: index - 1)
            }
        case .image, .table, .cards, .inlineView:
            focusEndOfBlock(at: index - 1)
        }
    }

    private func mergeAdjacentProseBlocks() {
        var i = 0
        while i + 1 < parsed.blocks.count {
            if case .prose(let idA, let textA) = parsed.blocks[i],
               case .prose(_, let textB) = parsed.blocks[i + 1] {
                let merged = textA.isEmpty ? textB : (textB.isEmpty ? textA : "\(textA)\n\n\(textB)")
                parsed.blocks[i] = .prose(id: idA, text: merged)
                parsed.blocks.remove(at: i + 1)
            } else {
                i += 1
            }
        }
    }

    func resegmentAfterProseBlur(blockID: UUID) {
        flushPendingPersist()
        guard let blockIndex = parsed.blocks.firstIndex(where: { $0.id == blockID }),
              case .prose(_, let text) = parsed.blocks[blockIndex] else { return }
        let expectedBody = SegmentedDocumentCodec.applyingChanges(from: persistedDocument, to: parsed, in: persistedBody)
        // Only reload from persistedBody when persistence actually succeeded (don't wipe unsaved edits on failure).
        guard expectedBody == persistedBody else { return }

        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            parsed.blocks.remove(at: blockIndex)
            mergeAdjacentProseBlocks()
            return
        }

        let reparsed = SegmentedDocumentCodec.parse(text).blocks
        let promotedWidget = reparsed.contains { block in
            switch block {
            case .prose: return false
            default: return true
            }
        }
        if promotedWidget {
            parsed = SegmentedDocumentCodec.parse(persistedBody, preservingIDsFrom: parsed.blocks)
            persistedDocument = parsed
        } else {
            mergeAdjacentProseBlocks()
        }
    }

    func moveFocusAcrossBlocks(fromProseID blockID: UUID, delta: Int) -> Bool {
        guard allowsEditing,
              let blockIndex = parsed.blocks.firstIndex(where: { $0.id == blockID }) else { return false }
        if delta < 0 {
            if blockIndex == 0 {
                focusedProseID = nil
                onRequestActiveField?(.title)
                return true
            }
            focusEndOfBlock(at: blockIndex - 1)
            return true
        } else if delta > 0 {
            var nextIdx = blockIndex + 1
            while nextIdx < parsed.blocks.count {
                switch parsed.blocks[nextIdx] {
                case .prose(let id, _):
                    focusProseBlock(id, at: 0)
                    return true
                case .checklist(_, let items):
                    if let first = items.first {
                        focusChecklistItem(first.id)
                        return true
                    }
                    nextIdx += 1
                case .linkList(let listID, let items):
                    if let first = visibleLinkListItems(in: items).first {
                        focusLinkList(blockID: listID, target: .item(first.id))
                        return true
                    }
                    nextIdx += 1
                case .image, .table, .cards, .inlineView:
                    nextIdx += 1
                }
            }
            // If we stepped over a trailing widget (so there's no prose below), create a trailing prose block.
            if blockIndex < parsed.blocks.count - 1 {
                let newID = UUID()
                parsed.blocks.append(.prose(id: newID, text: ""))
                persist(scope: .document)
                focusProseBlock(newID, at: 0)
                return true
            }
            return false
        }
        return false
    }

    func handleProseBackspaceAtStart(blockID: UUID) -> Bool {
        guard let blockIndex = parsed.blocks.firstIndex(where: { $0.id == blockID }) else { return false }
        return handleProseBackspaceAtStart(blockIndex: blockIndex)
    }

    func handleProseBackspaceAtStart(blockIndex: Int) -> Bool {
        guard allowsEditing,
              blockIndex < parsed.blocks.count,
              case .prose(_, let text) = parsed.blocks[blockIndex] else { return false }

        let isEmpty = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if blockIndex == 0 {
            if isEmpty {
                parsed.blocks.remove(at: 0)
                persist(scope: .document)
                focusedProseID = nil
                onRequestActiveField?(.title)
                return true
            }
            return false
        }

        if case .prose(let prevID, let prevText) = parsed.blocks[blockIndex - 1] {
            let joinOffset = (prevText as NSString).length
            let merged = isEmpty ? prevText : (prevText.isEmpty ? text : "\(prevText)\n\(text)")
            parsed.blocks[blockIndex - 1] = .prose(id: prevID, text: merged)
            parsed.blocks.remove(at: blockIndex)
            mergeAdjacentProseBlocks()
            persist(scope: .document)
            focusProseBlock(prevID, at: joinOffset)
            return true
        }

        if case .image = parsed.blocks[blockIndex - 1] {
            parsed.blocks.remove(at: blockIndex - 1)
            if isEmpty && blockIndex - 1 < parsed.blocks.count {
                parsed.blocks.remove(at: blockIndex - 1)
            }
            mergeAdjacentProseBlocks()
            persist(scope: .document)
            focusEndOfBlock(at: min(blockIndex - 2, parsed.blocks.count - 1))
            return true
        }

        if isEmpty {
            parsed.blocks.remove(at: blockIndex)
            mergeAdjacentProseBlocks()
            persist(scope: .document)
            focusEndOfBlock(at: min(blockIndex - 1, parsed.blocks.count - 1))
            return true
        }

        focusEndOfBlock(at: blockIndex - 1)
        return true
    }

    func handleProseForwardDeleteWhenEmpty(blockID: UUID) -> Bool {
        guard let blockIndex = parsed.blocks.firstIndex(where: { $0.id == blockID }) else { return false }
        return handleProseForwardDeleteWhenEmpty(blockIndex: blockIndex)
    }

    func handleProseForwardDeleteWhenEmpty(blockIndex: Int) -> Bool {
        guard allowsEditing,
              blockIndex < parsed.blocks.count,
              case .prose(_, let text) = parsed.blocks[blockIndex],
              text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }

        parsed.blocks.remove(at: blockIndex)
        mergeAdjacentProseBlocks()
        persist(scope: .document)
        focusedProseID = nil
        if blockIndex < parsed.blocks.count {
            switch parsed.blocks[blockIndex] {
            case .prose(let id, _):
                focusProseBlock(id, at: 0)
            case .checklist(_, let items):
                if let first = items.first {
                    focusChecklistItem(first.id)
                } else {
                    focusEndOfBlock(at: blockIndex - 1)
                }
            case .image, .linkList, .table, .cards, .inlineView:
                focusEndOfBlock(at: blockIndex - 1)
            }
        } else {
            focusEndOfBlock(at: blockIndex - 1)
        }
        return true
    }

    func handleChecklistBackspaceWhenEmpty(blockIndex: Int, itemID: UUID, proxy: ScrollViewProxy? = nil) {
        guard allowsEditing,
              blockIndex < parsed.blocks.count,
              case .checklist(let id, var items) = parsed.blocks[blockIndex],
              let idx = items.firstIndex(where: { $0.id == itemID }) else { return }

        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        items.remove(at: idx)

        if idx > 0 {
            let prevID = items[idx - 1].id
            withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                parsed.blocks[blockIndex] = .checklist(id: id, items: items)
            }
            persist(scope: .checklist)
            activateChecklistFocus(itemID: prevID, proxy: proxy)
            focusChecklistItem(prevID)
        } else {
            withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                if items.isEmpty {
                    parsed.blocks.remove(at: blockIndex)
                    mergeAdjacentProseBlocks()
                } else {
                    parsed.blocks[blockIndex] = .checklist(id: id, items: items)
                }
            }
            persist(scope: .checklist)
            if allowsEditing {
                focusEndOfBlock(at: blockIndex - 1)
            } else {
                dismissEditing()
            }
        }
    }

    func handleBottomCanvasTap() {
        guard allowsEditing else {
            if focusedItemID != nil {
                dismissEditing()
            }
            return
        }
        if focusedItemID != nil {
            commitQuickNoteIfNeeded()
            withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                focusedItemID = nil
            }
            onRequestActiveField?(nil)
        }
        if case .prose(let lastID, let lastText) = parsed.blocks.last {
            let lastLen = (lastText as NSString).length
            if let lastFence = SegmentedDocumentCodec.fencedCodeBlocks(in: lastText).last,
               lastFence.isClosed,
               NSMaxRange(lastFence.fullRange) == lastLen {
                let updated = lastText + "\n"
                parsed.blocks[parsed.blocks.count - 1] = .prose(id: lastID, text: updated)
                persist(scope: .document)
                focusProseBlock(lastID, at: (updated as NSString).length)
            } else {
                focusProseBlock(lastID, at: lastLen)
            }
        } else {
            let newID = UUID()
            parsed.blocks.append(.prose(id: newID, text: ""))
            persist(scope: .document)
            focusProseBlock(newID)
        }
    }

    // MARK: - Toolbar Actions

    func applyHeading(_ level: SegmentedHeadingLevel) {
        guard allowsEditing else { return }
        UISelectionFeedbackGenerator().selectionChanged()
        if isInChecklist {
            breakOutOfChecklistIntoProse(heading: level)
            return
        }
        if focusedProseID != nil {
            proseAction = .setHeading(level)
        } else {
            let prefix: String
            switch level {
            case .h1: prefix = "# "
            case .h2: prefix = "## "
            case .h3: prefix = "### "
            case .body: prefix = ""
            }
            let newID = UUID()
            parsed.blocks.append(.prose(id: newID, text: prefix))
            persist(scope: .document)
            focusProseBlock(newID)
        }
    }

    func toggleChecklistMode() {
        guard allowsEditing else { return }
        if isInChecklist {
            breakOutOfChecklistIntoProse()
        } else if focusedProseID != nil {
            proseAction = .convertLineToChecklist
        } else {
            // Reuse trailing empty checklist item instead of stacking blank rows
            if case .checklist(_, let items) = parsed.blocks.last,
               let existingEmpty = items.last,
               existingEmpty.linkTarget == nil,
               existingEmpty.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                focusedItemID = existingEmpty.id
                quickNoteDraft = ""
                onRequestActiveField?(.checklistItem(existingEmpty.id))
                itemFocusTokens[existingEmpty.id, default: 0] += 1
                return
            }
            let newItem = SegmentedChecklistItem(isChecked: false, title: "")
            withAnimation(.spring(response: 0.28, dampingFraction: 0.82)) {
                if case .checklist(let id, var items) = parsed.blocks.last {
                    items.append(newItem)
                    parsed.blocks[parsed.blocks.count - 1] = .checklist(id: id, items: items)
                } else {
                    parsed.blocks.append(.checklist(items: [newItem]))
                }
                focusedItemID = newItem.id
                quickNoteBaseline = QuickNoteBaseline(itemID: newItem.id, childPath: nil, text: "")
                quickNoteDraft = ""
                itemFocusTokens[newItem.id, default: 0] += 1
            }
            onRequestActiveField?(.checklistItem(newItem.id))
            persist(scope: .document)
        }
    }

    func breakOutOfChecklistIntoProse(heading: SegmentedHeadingLevel? = nil, asBullet: Bool = false) {
        guard allowsEditing else { return }
        commitQuickNoteIfNeeded()
        guard let itemID = focusedItemID,
              let blockIdx = blockIndex(containing: itemID),
              case .checklist(let id, let items) = parsed.blocks[blockIdx],
              let idx = items.firstIndex(where: { $0.id == itemID }) else { return }

        let item = items[idx]
        let resolvedTitle = displayTitle(for: item)
        let rawTitle: String
        if let target = item.linkTarget, !target.isEmpty, !resolvedTitle.trimmingCharacters(in: .whitespaces).isEmpty {
            if item.usesWikilink {
                if let alias = item.wikilinkAlias, !alias.isEmpty {
                    rawTitle = "[[\(target)|\(alias)]]"
                } else {
                    rawTitle = "[[\(target)]]"
                }
            } else {
                rawTitle = "[\(resolvedTitle)](\(target))"
            }
        } else {
            rawTitle = resolvedTitle
        }
        let proseLine: String
        if asBullet {
            proseLine = "- \(rawTitle)"
        } else if let heading {
            switch heading {
            case .h1: proseLine = "# \(rawTitle)"
            case .h2: proseLine = "## \(rawTitle)"
            case .h3: proseLine = "### \(rawTitle)"
            case .body: proseLine = rawTitle
            }
        } else {
            proseLine = rawTitle
        }

        let beforeItems = Array(items[..<idx])
        let afterItems = idx + 1 < items.count ? Array(items[(idx + 1)...]) : []
        let newProseID = UUID()

        var replacement: [SegmentedBlock] = []
        if !beforeItems.isEmpty {
            replacement.append(.checklist(id: id, items: beforeItems))
        }
        replacement.append(.prose(id: newProseID, text: proseLine))
        if !afterItems.isEmpty {
            replacement.append(.checklist(items: afterItems))
        }

        withAnimation(.spring(response: 0.28, dampingFraction: 0.84)) {
            parsed.blocks.replaceSubrange(blockIdx...blockIdx, with: replacement)
        }
        persist(scope: .document)
        focusProseBlock(newProseID)
    }

    func createPageFromCurrentContext() {
        if let itemID = focusedItemID, let blockIdx = blockIndex(containing: itemID) {
            openOrCreateItemPage(blockIndex: blockIdx, itemID: itemID)
        } else if focusedProseID != nil, allowsEditing {
            proseAction = .createPageFromSelection
        }
    }

    // MARK: - Prose -> Checklist Spawn

    func spawnChecklistFromProse(blockIndex: Int, before: String, initialTitle: String, after: String) {
        guard allowsEditing, blockIndex < parsed.blocks.count else { return }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        let cleanBefore = before.trimmingCharacters(in: .newlines)
        let cleanAfter = after.trimmingCharacters(in: .newlines)
        let newItem = SegmentedDocumentCodec.parseChecklistLine("- [ ] \(initialTitle)")
            ?? SegmentedChecklistItem(isChecked: false, title: initialTitle)
        var replacement: [SegmentedBlock] = []
        if !cleanBefore.isEmpty { replacement.append(.prose(text: cleanBefore)) }
        replacement.append(.checklist(items: [newItem]))
        if !cleanAfter.isEmpty { replacement.append(.prose(text: cleanAfter)) }

        withAnimation(.spring(response: 0.3, dampingFraction: 0.82)) {
            parsed.blocks.replaceSubrange(blockIndex...blockIndex, with: replacement)
            focusedProseID = nil
            focusedItemID = newItem.id
            quickNoteBaseline = QuickNoteBaseline(itemID: newItem.id, childPath: nil, text: "")
            quickNoteDraft = ""
            itemFocusTokens[newItem.id, default: 0] += 1
        }
        onRequestActiveField?(.checklistItem(newItem.id))
        persist(scope: .document)
    }

    // MARK: - Checklist Operations

    private func mutateChecklist(blockIndex: Int, _ body: (inout [SegmentedChecklistItem]) -> Void) {
        guard allowsEditing,
              blockIndex < parsed.blocks.count,
              case .checklist(let id, var items) = parsed.blocks[blockIndex] else { return }
        body(&items)
        if items.isEmpty {
            parsed.blocks.remove(at: blockIndex)
            mergeAdjacentProseBlocks()
        } else {
            parsed.blocks[blockIndex] = .checklist(id: id, items: items)
        }
        persist(scope: .checklist)
    }

    func toggleItem(blockIndex: Int, itemID: UUID) {
        guard allowsEditing, parsed.blocks.indices.contains(blockIndex) else { return }
        flushPendingPersist()
        if let sorted = SegmentedDocumentCodec.togglingAndSortingChecklist(
            in: persistedBody,
            persistedDocument: persistedDocument,
            itemID: itemID
        ), onEdit?(persistedBody, sorted) == true {
            withAnimation(.spring(response: 0.28, dampingFraction: 0.84)) {
                loadFromBody(sorted)
            }
            return
        }
        guard case .checklist(let id, var items) = parsed.blocks[blockIndex],
              let index = items.firstIndex(where: { $0.id == itemID }) else { return }
        items[index].isChecked.toggle()
        parsed.blocks[blockIndex] = .checklist(id: id, items: items)
        persist(scope: .checklist)
    }

    func updateItemTitle(blockIndex: Int, itemID: UUID, newTitle: String) {
        guard allowsEditing,
              blockIndex < parsed.blocks.count,
              case .checklist(let id, var items) = parsed.blocks[blockIndex],
              let idx = items.firstIndex(where: { $0.id == itemID }) else { return }

        if let store, let childPath = resolvedChildPath(for: items[idx]), store.exists(childPath) {
            let currentSource = store.text(for: childPath)
            guard !NoteDocument(currentSource).isLocked else { return }
            let updatedSource = SegmentedDocumentCodec.updatingLeadingTitle(in: currentSource, to: newTitle)
            store.edit(childPath, text: updatedSource)
            items[idx].title = newTitle
            parsed.blocks[blockIndex] = .checklist(id: id, items: items)
            if !items[idx].usesWikilink {
                persist(scope: .checklist)
            }
        } else {
            items[idx].title = newTitle
            parsed.blocks[blockIndex] = .checklist(id: id, items: items)
            schedulePersist(scope: .checklist)
        }
    }

    func handleChecklistReturn(blockIndex: Int, itemID: UUID) {
        guard allowsEditing else { return }
        commitQuickNoteIfNeeded()
        guard blockIndex < parsed.blocks.count,
              case .checklist(let id, var items) = parsed.blocks[blockIndex],
              let idx = items.firstIndex(where: { $0.id == itemID }) else { return }

        if displayTitle(for: items[idx]).trimmingCharacters(in: .whitespaces).isEmpty {
            if allowsEditing {
                breakOutOfChecklistIntoProse()
            } else {
                items.remove(at: idx)
                withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                    if items.isEmpty {
                        parsed.blocks.remove(at: blockIndex)
                        mergeAdjacentProseBlocks()
                    } else {
                        parsed.blocks[blockIndex] = .checklist(id: id, items: items)
                    }
                }
                persist(scope: .checklist)
                dismissEditing()
            }
            return
        }

        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        let next = SegmentedChecklistItem(isChecked: false, title: "", indentLevel: items[idx].indentLevel)
        withAnimation(.spring(response: 0.28, dampingFraction: 0.82)) {
            items.insert(next, at: idx + 1)
            parsed.blocks[blockIndex] = .checklist(id: id, items: items)
            focusedItemID = next.id
            quickNoteBaseline = QuickNoteBaseline(itemID: next.id, childPath: nil, text: "")
            quickNoteDraft = ""
            itemFocusTokens[next.id, default: 0] += 1
        }
        onRequestActiveField?(.checklistItem(next.id))
        persist(scope: .checklist)
    }

    func setDueDate(blockIndex: Int, itemID: UUID, date: Date?) {
        guard allowsEditing else { return }
        UISelectionFeedbackGenerator().selectionChanged()
        let iso = date.map { NoteDocument.formatISODate($0) }

        guard let store,
              let childPath = ensureLinkedChildPath(blockIndex: blockIndex, itemID: itemID, dueISODate: iso),
              store.exists(childPath) else { return }

        let currentSource = store.text(for: childPath)
        let childDoc = NoteDocument(currentSource)
        guard !childDoc.isLocked else { return }
        if let updated = try? childDoc.settingDueDate(iso) {
            store.edit(childPath, text: updated)
        }
    }

    func indentItem(blockIndex: Int, itemID: UUID, delta: Int) {
        UISelectionFeedbackGenerator().selectionChanged()
        mutateChecklist(blockIndex: blockIndex) { items in
            guard let idx = items.firstIndex(where: { $0.id == itemID }) else { return }
            items[idx].indentLevel = max(0, min(max(2, items[idx].indentLevel), items[idx].indentLevel + delta))
        }
    }

    func reorderItem(blockIndex: Int, draggedID: UUID, targetID: UUID) {
        guard draggedID != targetID, allowsEditing,
              let source = sourceChecklistBlock(for: draggedID),
              let target = sourceChecklistBlock(for: targetID) else { return }
        applyChecklistBranchEdit(from: source, to: target)
    }

    func removeBullet(blockID: UUID, source: String, lines: Range<Int>) {
        guard allowsEditing else { return }
        flushPendingPersist()
        guard let range = sourceRange(for: blockID),
              let updated = SegmentedDocumentCodec.removingProseLines(
                  from: persistedBody, blockRange: range, expectedSource: source, lines: lines
              ), onEdit?(persistedBody, updated) == true else { return }
        loadFromBody(updated)
    }

    func deleteItem(blockIndex: Int, itemID: UUID) {
        guard allowsEditing, let source = sourceChecklistBlock(for: itemID) else { return }
        applyChecklistBranchEdit(from: source, to: nil)
    }

    private func applyChecklistBranchEdit(from source: MarkdownBlock, to target: MarkdownBlock?) {
        guard allowsEditing,
              let updated = SegmentedDocumentCodec.applyingChecklistBranchEdit(
            in: persistedBody,
            from: source,
            to: target
        ), onEdit?(persistedBody, updated) == true else { return }
        loadFromBody(updated)
        if let focusedItemID, blockIndex(containing: focusedItemID) == nil {
            dismissEditing()
        }
    }

    func openOrCreateItemPage(blockIndex: Int, itemID: UUID) {
        commitQuickNoteIfNeeded()
        guard blockIndex < parsed.blocks.count,
              case .checklist(_, let items) = parsed.blocks[blockIndex],
              let item = items.first(where: { $0.id == itemID }) else { return }

        if let target = item.linkTarget, !target.isEmpty {
            dismissEditing()
            onOpenLinkedTarget?(target, false)
            return
        }

        guard allowsEditing, let block = sourceChecklistBlock(for: itemID) else { return }
        dismissEditing()
        onOpenPendingSubNote?(block)
    }

    func moveChecklistFocus(blockIndex: Int, itemID: UUID, delta: Int, proxy: ScrollViewProxy? = nil) {
        guard allowsEditing,
              blockIndex < parsed.blocks.count,
              case .checklist(_, let items) = parsed.blocks[blockIndex],
              let idx = items.firstIndex(where: { $0.id == itemID }) else { return }

        let targetIdx = idx + delta
        if items.indices.contains(targetIdx) {
            let nextID = items[targetIdx].id
            activateChecklistFocus(itemID: nextID, proxy: proxy)
            focusChecklistItem(nextID)
        } else if delta < 0 {
            guard allowsEditing else { return }
            commitQuickNoteIfNeeded()
            pruneEmptyChecklistItems(keeping: nil)
            focusEndOfBlock(at: blockIndex - 1)
        } else if delta > 0 {
            var nextBlockIdx = blockIndex + 1
            while nextBlockIdx < parsed.blocks.count {
                switch parsed.blocks[nextBlockIdx] {
                case .prose(let id, _):
                    guard allowsEditing else { return }
                    commitQuickNoteIfNeeded()
                    pruneEmptyChecklistItems(keeping: nil)
                    focusProseBlock(id, at: 0)
                    return
                case .checklist(_, let nextItems):
                    if let first = nextItems.first {
                        commitQuickNoteIfNeeded()
                        pruneEmptyChecklistItems(keeping: nil)
                        activateChecklistFocus(itemID: first.id, proxy: proxy)
                        focusChecklistItem(first.id)
                        return
                    }
                    nextBlockIdx += 1
                case .linkList(let listID, let nextItems):
                    if allowsEditing,
                       let first = visibleLinkListItems(in: nextItems).first {
                        commitQuickNoteIfNeeded()
                        pruneEmptyChecklistItems(keeping: nil)
                        focusLinkList(blockID: listID, target: .item(first.id))
                        return
                    }
                    nextBlockIdx += 1
                case .image, .table, .cards, .inlineView:
                    nextBlockIdx += 1
                }
            }
            // Always allow pressing Down past a trailing checklist into a new prose block.
            if allowsEditing {
                commitQuickNoteIfNeeded()
                pruneEmptyChecklistItems(keeping: nil)
                let newID = UUID()
                parsed.blocks.append(.prose(id: newID, text: ""))
                persist(scope: .document)
                focusProseBlock(newID, at: 0)
            }
        }
    }

    func appendNewItem(blockIndex: Int) {
        guard allowsEditing else { return }
        if blockIndex < parsed.blocks.count,
           case .checklist(_, let items) = parsed.blocks[blockIndex],
           let existingEmpty = items.last,
           existingEmpty.linkTarget == nil,
           existingEmpty.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            focusedItemID = existingEmpty.id
            quickNoteDraft = ""
            itemFocusTokens[existingEmpty.id, default: 0] += 1
            onRequestActiveField?(.checklistItem(existingEmpty.id))
            return
        }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        let newItem = SegmentedChecklistItem(isChecked: false, title: "")
        withAnimation(.spring(response: 0.28, dampingFraction: 0.82)) {
            mutateChecklist(blockIndex: blockIndex) { items in
                items.append(newItem)
            }
            focusedItemID = newItem.id
            quickNoteBaseline = QuickNoteBaseline(itemID: newItem.id, childPath: nil, text: "")
            quickNoteDraft = ""
            itemFocusTokens[newItem.id, default: 0] += 1
        }
        onRequestActiveField?(.checklistItem(newItem.id))
    }

    // MARK: - Link List Widget Mutations

    func addLinkListItem(blockID: UUID, item: SegmentedLinkListItem) {
        guard allowsEditing,
              let blockIndex = parsed.blocks.firstIndex(where: { $0.id == blockID }),
              case .linkList(let id, var items) = parsed.blocks[blockIndex] else { return }
        items.append(item)
        parsed.blocks[blockIndex] = .linkList(id: id, items: items)
        persist(scope: .document)
    }

    func updateLinkListItem(blockID: UUID, item: SegmentedLinkListItem) {
        guard allowsEditing,
              let blockIndex = parsed.blocks.firstIndex(where: { $0.id == blockID }),
              case .linkList(let id, var items) = parsed.blocks[blockIndex],
              let itemIndex = items.firstIndex(where: { $0.id == item.id }) else { return }
        items[itemIndex] = item
        parsed.blocks[blockIndex] = .linkList(id: id, items: items)
        persist(scope: .document)
    }

    func removeLinkListItem(blockID: UUID, itemID: UUID) {
        guard allowsEditing,
              let blockIndex = parsed.blocks.firstIndex(where: { $0.id == blockID }),
              case .linkList(let id, var items) = parsed.blocks[blockIndex],
              let itemIndex = items.firstIndex(where: { $0.id == itemID }) else { return }
        items.remove(at: itemIndex)
        if items.isEmpty {
            parsed.blocks.remove(at: blockIndex)
            mergeAdjacentProseBlocks()
        } else {
            parsed.blocks[blockIndex] = .linkList(id: id, items: items)
        }
        persist(scope: .document)
    }

    func reorderLinkListItem(blockID: UUID, draggedID: UUID, targetID: UUID) {
        guard allowsEditing,
              draggedID != targetID,
              let blockIndex = parsed.blocks.firstIndex(where: { $0.id == blockID }),
              case .linkList(let id, var items) = parsed.blocks[blockIndex],
              let fromIndex = items.firstIndex(where: { $0.id == draggedID }),
              let toIndex = items.firstIndex(where: { $0.id == targetID }) else { return }
        let moved = items.remove(at: fromIndex)
        items.insert(moved, at: toIndex)
        parsed.blocks[blockIndex] = .linkList(id: id, items: items)
        persist(scope: .document)
    }

    func moveLinkListItem(blockID: UUID, itemID: UUID, delta: Int) {
        guard allowsEditing,
              delta != 0,
              let blockIndex = parsed.blocks.firstIndex(where: { $0.id == blockID }),
              case .linkList(let id, var items) = parsed.blocks[blockIndex] else { return }
        let visible = visibleLinkListItems(in: items)
        guard let fromVisibleIndex = visible.firstIndex(where: { $0.id == itemID }) else { return }
        let toVisibleIndex = fromVisibleIndex + delta
        guard visible.indices.contains(toVisibleIndex) else { return }
        let targetID = visible[toVisibleIndex].id
        guard let fromIndex = items.firstIndex(where: { $0.id == itemID }),
              let toIndex = items.firstIndex(where: { $0.id == targetID }) else { return }
        let moved = items.remove(at: fromIndex)
        items.insert(moved, at: toIndex)
        parsed.blocks[blockIndex] = .linkList(id: id, items: items)
        persist(scope: .document)
    }

    // MARK: - Table Widget Mutations

    func updateTable(blockID: UUID, table: SegmentedTable, debounced: Bool = true) {
        guard allowsEditing,
              let blockIndex = parsed.blocks.firstIndex(where: { $0.id == blockID }),
              case .table(let id, _) = parsed.blocks[blockIndex] else { return }
        parsed.blocks[blockIndex] = .table(id: id, table: table)
        if debounced {
            schedulePersist(scope: .document)
        } else {
            persist(scope: .document)
        }
    }

    func deleteTable(blockID: UUID) {
        guard allowsEditing,
              let blockIndex = parsed.blocks.firstIndex(where: { $0.id == blockID }),
              case .table = parsed.blocks[blockIndex] else { return }
        parsed.blocks.remove(at: blockIndex)
        mergeAdjacentProseBlocks()
        persist(scope: .document)
    }

    // MARK: - Cards Widget Mutations

    func updateCardsBlock(blockID: UUID, rawCode: String) {
        guard allowsEditing,
              let blockIndex = parsed.blocks.firstIndex(where: { $0.id == blockID }),
              case .cards(let id, _, let fence) = parsed.blocks[blockIndex] else { return }
        let trimmed = rawCode.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || CardsBlockParser.parse(rawCode) == nil {
            parsed.blocks.remove(at: blockIndex)
            mergeAdjacentProseBlocks()
        } else {
            parsed.blocks[blockIndex] = .cards(id: id, rawCode: rawCode, fence: fence)
        }
        persist(scope: .document)
    }

    // MARK: - Inline Saved View Widget Mutations

    func updateInlineViewBlock(blockID: UUID, rawCode: String) {
        guard allowsEditing,
              let blockIndex = parsed.blocks.firstIndex(where: { $0.id == blockID }),
              case .inlineView(let id, _, let fence) = parsed.blocks[blockIndex] else { return }
        let trimmed = rawCode.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            parsed.blocks.remove(at: blockIndex)
            mergeAdjacentProseBlocks()
        } else if InlineViewBlockParser.parse(rawCode) != nil {
            parsed.blocks[blockIndex] = .inlineView(id: id, rawCode: rawCode, fence: fence)
        } else {
            // Preserve invalid raw JSON as a fenced prose block so the user never loses edits.
            let fenced = SegmentedDocumentCodec.formatFencedBlock(
                language: SavedViewDocument.fenceLanguage,
                rawCode: rawCode,
                preferredFence: fence
            )
            parsed.blocks[blockIndex] = .prose(id: id, text: fenced)
            mergeAdjacentProseBlocks()
        }
        persist(scope: .document)
    }

    func deleteInlineViewBlock(blockID: UUID) {
        guard allowsEditing,
              let blockIndex = parsed.blocks.firstIndex(where: { $0.id == blockID }),
              case .inlineView = parsed.blocks[blockIndex] else { return }
        parsed.blocks.remove(at: blockIndex)
        mergeAdjacentProseBlocks()
        persist(scope: .document)
    }
}
