import Combine
import Foundation
import NotesPeer

struct DirectoryEntry: Equatable, Identifiable, Hashable {
    let path: String
    let title: String
    let preview: String?
    let isDirectory: Bool

    var id: String { path }
}

struct WorkspaceSearchResult: Equatable, Identifiable, Hashable {
    let path: String
    let title: String
    let preview: String?
    let directoryLabel: String?

    var id: String { path }
}

@MainActor
final class WorkspaceStore: ObservableObject {
    @Published private(set) var paths: [String] = []
    @Published private(set) var revisionTick = 0
    @Published private(set) var displayName = ""
    @Published private(set) var roster: HouseholdRoster?
    @Published private(set) var groupName: String?
    @Published private(set) var pendingPaths: Set<String> = []

    let notes: LocalNotes?
    let folder: NotesFolder?
    @Published private(set) var folderUnavailable = false
    private let nameURL: URL
    private let beforeSave: ((String) throws -> Void)?
    private var markdown: [String: String] = [:]
    private var failedDrafts: [String: String] = [:]
    private var fileConflicts: Set<String> = []
    private var failedLinkSaves: [String: (String) -> Void] = [:]

    var didSave: (() -> Void)?

    init(rootDirectory: URL, folder: NotesFolder? = nil, beforeSave: ((String) throws -> Void)? = nil) throws {
        try FileManager.default.createDirectory(at: rootDirectory, withIntermediateDirectories: true,
                                                attributes: [.protectionKey: FileProtectionType.complete])
        var directory = rootDirectory
        var resources = URLResourceValues()
        resources.isExcludedFromBackup = true
        try directory.setResourceValues(resources)
        self.nameURL = directory.appendingPathComponent("display-name")
        self.folder = folder
        self.notes = try folder == nil ? LocalNotes.open(path: directory.appendingPathComponent("workspace.sqlite").path) : nil
        self.beforeSave = beforeSave
        self.displayName = (try? String(contentsOf: nameURL, encoding: .utf8)) ?? ""
        try reload()
    }

    func reload() throws {
        if let folder {
            var files = try folder.read()
            for path in failedDrafts.keys { files[path] = markdown[path] }
            updateFiles(files)
            return
        }
        guard let notes else { return }
        let saved = try notes.notes()
        let files = Dictionary(saved.map { ($0.path, $0.markdown) }, uniquingKeysWith: { first, _ in first })
        let pending = Set(saved.filter(\.pending).map(\.path))
        let remoteRoster = try notes.roster().map { replica in
            HouseholdRoster(currentMemberID: replica.currentMemberId.flatMap(UUID.init(uuidString:)),
                            members: replica.members.compactMap { person in
                guard let id = UUID(uuidString: person.id) else { return nil }
                return HouseholdMember(id: id, name: person.name, detail: person.detail, active: person.active)
            })
        }
        let name = try notes.groupName()
        if groupName != name { groupName = name }
        updateFiles(files)
        if pendingPaths != pending { pendingPaths = pending }
        if let remoteRoster, roster != remoteRoster { roster = remoteRoster }
    }

    func copyNotesForOfflineUse(to local: WorkspaceStore) throws {
        guard let notes, let localNotes = local.notes else {
            throw WorkspaceError.Save
        }
        let drafts = failedDrafts
        let saved = try notes.notes()
        for note in saved {
            try localNotes.saveNote(path: note.path, markdown: drafts[note.path] ?? note.markdown)
        }
        let savedPaths = Set(saved.map(\.path))
        for (path, draft) in drafts where !savedPaths.contains(path) {
            try localNotes.saveNote(path: path, markdown: draft)
        }
        if !displayName.isEmpty { try local.setDisplayName(displayName) }
        try local.reload()
    }

    func refreshFolder() {
        guard folder != nil else { return }
        do {
            try reload()
            folderUnavailable = false
        } catch {
            folderUnavailable = true
        }
    }

    private func updateFiles(_ files: [String: String]) {
        if markdown != files {
            markdown = files
            paths = files.keys.sorted()
            revisionTick += 1
        }
    }

    private func notePath(_ rawPath: String) -> String? {
        guard let path = WorkspacePath.normalize(rawPath) else { return nil }
        guard folder != nil, markdown[path] == nil, failedDrafts[path] == nil else { return path }
        return paths.first { $0.caseInsensitiveCompare(path) == .orderedSame } ?? path
    }

    func exists(_ rawPath: String) -> Bool {
        guard let path = notePath(rawPath) else { return false }
        return markdown[path] != nil
    }

    func text(for rawPath: String) -> String {
        guard let path = notePath(rawPath) else { return "" }
        return failedDrafts[path] ?? markdown[path] ?? ""
    }

    func isPending(_ rawPath: String) -> Bool {
        guard let path = notePath(rawPath) else { return false }
        return pendingPaths.contains(path)
    }

    func didFailSave(_ rawPath: String) -> Bool {
        guard let path = notePath(rawPath) else { return false }
        return failedDrafts[path] != nil
    }

    var hasPendingChanges: Bool {
        !pendingPaths.isEmpty
    }

    var hasUnsavedDrafts: Bool { !failedDrafts.isEmpty }

    func hasFileConflict(_ rawPath: String) -> Bool {
        guard let path = notePath(rawPath) else { return false }
        return fileConflicts.contains(path)
    }

    func setDisplayName(_ name: String) throws {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw CocoaError(.validationMissingMandatoryProperty) }
        try Data(trimmed.utf8).write(to: nameURL, options: [.atomic, .completeFileProtection])
        displayName = trimmed
    }

    #if DEBUG && targetEnvironment(simulator)
    func setReviewRoster(_ roster: HouseholdRoster) {
        self.roster = roster
    }
    #endif

    func edit(_ rawPath: String, text newText: String) {
        guard let path = notePath(rawPath) else { return }
        guard markdown[path] != newText || failedDrafts[path] != nil else { return }
        if let retryLink = failedLinkSaves[path] {
            failedDrafts[path] = newText
            retryLink(newText)
            return
        }
        do {
            try beforeSave?(newText)
            if let folder {
                try folder.write(newText, to: path, replacing: markdown[path])
            } else {
                try notes?.saveNote(path: path, markdown: newText)
            }
            didWrite([path: newText])
        } catch {
            didFail(error, path: path, draft: newText)
        }
    }

    private func didFail(_ error: Error, path: String, draft: String) {
        failedDrafts[path] = draft
        if case NotesFolderError.changedOnDisk = error { fileConflicts.insert(path) }
        revisionTick += 1
    }

    private func didWrite(_ updates: [String: String]) {
        for (path, text) in updates {
            markdown[path] = text
            failedDrafts.removeValue(forKey: path)
            failedLinkSaves.removeValue(forKey: path)
            fileConflicts.remove(path)
            if notes != nil { pendingPaths.insert(path) }
        }
        paths = markdown.keys.sorted()
        revisionTick += 1
        didSave?()
    }

    func retrySave(_ rawPath: String) {
        guard let path = notePath(rawPath),
              let draft = failedDrafts[path] else { return }
        edit(path, text: draft)
    }

    func saveDraftCopy(_ rawPath: String) {
        guard let folder, let path = notePath(rawPath),
              let draft = failedDrafts[path] else { return }
        let directory = WorkspacePath.parentDirectory(of: path)
        let stem = String(path.split(separator: "/").last?.dropLast(3) ?? "note")
        let copy = availablePath(inDirectory: directory, slug: WorkspacePath.slugify(stem + " copy"))
        do {
            try folder.write(draft, to: copy, replacing: nil)
            didWrite([copy: draft])
            failedDrafts.removeValue(forKey: path)
            failedLinkSaves.removeValue(forKey: path)
            fileConflicts.remove(path)
            refreshFolder()
        } catch {
            didFail(error, path: path, draft: draft)
        }
    }

    @discardableResult
    func createNote(inDirectory directory: String = "", title: String = "") -> String {
        let slug = WorkspacePath.slugify(title.isEmpty ? "note" : title)
        let candidate = availablePath(inDirectory: directory, slug: slug)
        var initial = title
        if let creator = roster?.currentMember,
           let withCreator = try? NoteDocument(initial).settingPerson(.createdBy, reference: creator.reference) {
            initial = withCreator
        }
        edit(candidate, text: initial)
        return candidate
    }

    private func availablePath(inDirectory directory: String, slug: String) -> String {
        let prefix = directory.isEmpty ? "" : "\(directory)/"
        let lowerExisting = Set(paths.map { $0.lowercased() })
        var candidate = "\(prefix)\(slug).md"
        var suffix = 2
        while lowerExisting.contains(candidate.lowercased()) {
            candidate = "\(prefix)\(slug)-\(suffix).md"
            suffix += 1
        }
        return candidate
    }

    func promotePendingSubNote(
        parentPath rawParent: String,
        block: MarkdownBlock,
        targetPath rawTarget: String,
        initialText: String
    ) {
        guard let parentPath = notePath(rawParent),
              let targetPath = notePath(rawTarget) else { return }

        var childContent = initialText
        if !exists(targetPath), let creator = roster?.currentMember {
            if let withCreator = try? NoteDocument(childContent).settingPerson(.createdBy, reference: creator.reference) {
                childContent = withCreator
            }
        }
        let parentSource = text(for: parentPath)
        let parentDoc = NoteDocument(parentSource)
        let currentBlocks = MarkdownBlocks.parse(parentDoc.body)
        // Re-locate the block in case the parent shifted slightly.
        let matchingBlock = currentBlocks.first(where: { $0.rawRange == block.rawRange && $0.rawText == block.rawText })
            ?? currentBlocks.first(where: { $0.isListItem && $0.linkTarget == nil && $0.displayText == block.displayText })
            ?? block

        let relLink = WorkspacePath.relativeLink(from: parentPath, to: targetPath)
        let updatedBody = MarkdownBlocks.promoteItemToLink(in: parentDoc.body, block: matchingBlock, relativeLink: relLink)
        let updatedParent = parentDoc.replacingBody(with: updatedBody)
        do {
            try beforeSave?(childContent)
            if let folder {
                try folder.write(childContent, to: targetPath, replacing: markdown[targetPath])
                didWrite([targetPath: childContent])
                try folder.write(updatedParent, to: parentPath, replacing: markdown[parentPath])
            } else {
                try notes?.saveLinkedNote(parent: parentPath, parentMarkdown: updatedParent,
                                          child: targetPath, childMarkdown: childContent)
            }
            didWrite([targetPath: childContent, parentPath: updatedParent])
        } catch {
            didFail(error, path: targetPath, draft: childContent)
            failedLinkSaves[targetPath] = { [weak self] draft in
                self?.promotePendingSubNote(parentPath: parentPath, block: block,
                                            targetPath: targetPath, initialText: draft)
            }
        }
    }

    /// Computes sibling/child `.md` files and subdirectories in the document's companion folder
    /// that are NOT already linked inside `rawPath`.
    func unlinkedEntries(for rawPath: String) -> [DirectoryEntry] {
        guard let path = notePath(rawPath) else { return [] }
        let body = NoteDocument(text(for: path)).body
        let linked = Set(MarkdownBlocks.extractLinkedWorkspacePaths(from: body, sourcePath: path).map { $0.lowercased() })
        let companionDir = WorkspacePath.companionDirectory(for: path)
        let prefix = companionDir.isEmpty ? "" : "\(companionDir)/"

        var directFiles: [String] = []
        var childDirsWithNotes = Set<String>()

        for candidate in paths {
            if candidate.caseInsensitiveCompare(path) == .orderedSame { continue }
            guard candidate.hasPrefix(prefix) else { continue }
            let remainder = String(candidate.dropFirst(prefix.count))
            if remainder.contains("/") {
                if let sub = remainder.split(separator: "/").first {
                    let subdirReadme = "\(prefix)\(sub)/README.md"
                    let leafCompanion = "\(prefix)\(sub).md"
                    // If `<subname>.md` exists as a direct file in this folder, `<subname>/` belongs to it (Option A).
                    if !paths.contains(where: { $0.caseInsensitiveCompare(leafCompanion) == .orderedSame }) {
                        childDirsWithNotes.insert(subdirReadme)
                    }
                }
            } else {
                directFiles.append(candidate)
            }
        }

        var entries: [DirectoryEntry] = []
        for filePath in directFiles {
            if linked.contains(filePath.lowercased()) { continue }
            let noteBody = NoteDocument(text(for: filePath)).body
            let summary = NoteSummary(text: noteBody, pending: false, blocked: false, showsApproval: false)
            let title = summary.isUntitled ? WorkspacePath.displayName(for: filePath) : summary.title
            entries.append(DirectoryEntry(path: filePath, title: title, preview: summary.preview, isDirectory: false))
        }

        for dirReadme in childDirsWithNotes.sorted() {
            if linked.contains(dirReadme.lowercased()) { continue }
            let noteBody = exists(dirReadme) ? NoteDocument(text(for: dirReadme)).body : ""
            let summary = NoteSummary(text: noteBody, pending: false, blocked: false, showsApproval: false)
            let title = summary.isUntitled ? WorkspacePath.displayName(for: dirReadme) : summary.title
            entries.append(DirectoryEntry(path: dirReadme, title: title, preview: summary.preview, isDirectory: true))
        }

        return entries.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
    }

    func search(_ query: String) -> [WorkspaceSearchResult] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        var results: [WorkspaceSearchResult] = []
        for path in paths {
            let body = NoteDocument(text(for: path)).body
            let plain = NoteSummary.plainText(from: body)
            let fallbackTitle = WorkspacePath.displayName(for: path)
            if plain.localizedCaseInsensitiveContains(trimmed) || fallbackTitle.localizedCaseInsensitiveContains(trimmed) {
                let summary = NoteSummary(text: body, pending: false, blocked: false, showsApproval: false)
                let title = summary.isUntitled ? fallbackTitle : summary.title
                let dir = WorkspacePath.parentDirectory(of: path)
                results.append(WorkspaceSearchResult(
                    path: path,
                    title: title,
                    preview: summary.preview,
                    directoryLabel: dir.isEmpty ? nil : dir
                ))
            }
        }
        return results
    }

}
