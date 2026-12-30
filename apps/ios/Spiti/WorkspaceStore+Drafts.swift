import Foundation
import NotesPeer

extension WorkspaceStore {
    static var defaultSidebarAccessoriesEnabled: Bool {
        let env = ProcessInfo.processInfo.environment
        return !ProcessInfo.isBenchmarkIsolated
            && env["XCTestConfigurationFilePath"] == nil
            && ProcessInfo.uiReviewID == nil
    }

    @discardableResult
    func createDraft(_ draft: NewNoteDraft, initialMarkdown: String) throws -> String {
        let slug = editedDraftSlug(
            explicitPath: draft.explicitPath != nil,
            initialMarkdown: draft.initialMarkdown,
            currentMarkdown: initialMarkdown,
            fallbackSlug: draft.fallbackSlug
        )
        try beforeSave?(initialMarkdown)
        let created = try notes.createDraft(
            directory: draft.directory,
            explicitPath: draft.explicitPath,
            fallbackSlug: slug,
            initialMarkdown: initialMarkdown
        )
        let path = created.path
        draftPaths.insert(path)
        markdown[path] = created.markdown
        resolvedPropertyRows[path] = created.resolvedProperties
        let createdAt = created.createdAtMs > 0 ? Date(timeIntervalSince1970: Double(created.createdAtMs) / 1_000) : Date()
        let updatedAt = created.updatedAtMs > 0 ? Date(timeIntervalSince1970: Double(created.updatedAtMs) / 1_000) : createdAt
        createdAtByPath[path] = createdAt
        modifiedAtByPath[path] = updatedAt
        editorSnapshots[path] = PeerNoteEditSnapshot(base: created.editBase, markdown: created.markdown)
        noteIDByPath[path] = created.noteId
        if !paths.contains(path) {
            paths = markdown.keys.sorted()
        }
        bumpRevisionTick(notifyUI: true)
        pluginHost.recordNoteContentChanges(logicalPaths: [pathCatalog.logicalPath(forStorage: path)])
        didSave?()
        notifyChangeObservers(.contentChanged)
        return path
    }

    @discardableResult
    func publishDraft(at rawPath: String, preferredSlug: String? = nil) throws -> String {
        guard let resolved = notePath(rawPath) else { return rawPath }
        guard draftPaths.contains(resolved) else { return resolved }
        let oldLogicalPath = pathCatalog.logicalPath(forStorage: resolved)
        let published = try notes.publishDraft(rawPath: resolved, preferredSlug: preferredSlug)
        let finalPath = published.note.path
        draftPaths.remove(resolved)
        draftPaths.remove(finalPath)
        if finalPath != resolved {
            markdown.removeValue(forKey: resolved)
            editorSnapshots.removeValue(forKey: resolved)
            noteIDByPath.removeValue(forKey: resolved)
            resolvedPropertyRows.removeValue(forKey: resolved)
            createdAtByPath.removeValue(forKey: resolved)
            modifiedAtByPath.removeValue(forKey: resolved)
            failedDrafts.removeValue(forKey: resolved)
            failedLinkSaves.removeValue(forKey: resolved)
            pendingPaths.remove(resolved)
            sidebarSignatureByPath.removeValue(forKey: resolved)
            paths = markdown.keys.sorted()
        }
        folderWatcher?.recordLocalWrite(relativePath: finalPath, expectedByteCount: published.note.markdown.utf8.count)
        archiveAncestors = published.visibility.archiveAncestors
        activeFilePaths = Set(published.visibility.activePaths)
        noteIDByPath[finalPath] = published.note.noteId
        didWrite(recordAndMergeBacklinks(primary: [finalPath: published.note.markdown], backlinks: published.updatedBacklinks))
        if finalPath != resolved {
            pluginHost.recordNoteContentChanges(logicalPaths: [oldLogicalPath], invalidateEditorPresentations: true)
        }
        sidebarSignatureByPath.removeValue(forKey: finalPath)
        sidebarRevisionTick &+= 1
        directoryTopologyRevision &+= 1
        linkMetadataTick &+= 1
        pinnedViewSummariesTick &+= 1
        bumpRevisionTick(notifyUI: true)
        notifyMetadataIndexChanged()
        return finalPath
    }

    /// Finalizes a persisted Loro draft when closing or leaving the note:
    /// discards it if left empty, otherwise publishes it with its final slug.
    @discardableResult
    func finalizeDraftOnLeave(at rawPath: String, preferredSlug: String? = nil) -> Bool {
        guard let resolved = notePath(rawPath),
              draftPaths.contains(resolved),
              exists(resolved),
              !didFailSave(resolved) else {
            return false
        }
        let body = NoteDocument(text(for: resolved)).body.trimmingCharacters(in: .whitespacesAndNewlines)
        if body.isEmpty || body == "#" {
            do {
                let discardedLogicalPath = pathCatalog.logicalPath(forStorage: resolved)
                try notes.discardDraft(rawPath: resolved)
                draftPaths.remove(resolved)
                markdown.removeValue(forKey: resolved)
                editorSnapshots.removeValue(forKey: resolved)
                noteIDByPath.removeValue(forKey: resolved)
                resolvedPropertyRows.removeValue(forKey: resolved)
                createdAtByPath.removeValue(forKey: resolved)
                modifiedAtByPath.removeValue(forKey: resolved)
                failedDrafts.removeValue(forKey: resolved)
                failedLinkSaves.removeValue(forKey: resolved)
                pendingPaths.remove(resolved)
                sidebarSignatureByPath.removeValue(forKey: resolved)
                paths = markdown.keys.sorted()
                bumpRevisionTick(notifyUI: true)
                pluginHost.recordNoteContentChanges(logicalPaths: [discardedLogicalPath], invalidateEditorPresentations: true)
                didSave?()
                notifyChangeObservers(.contentChanged)
                return true
            } catch {
                return false
            }
        }
        _ = try? publishDraft(at: resolved, preferredSlug: preferredSlug)
        return false
    }
}
