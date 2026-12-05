import Combine
import CryptoKit
import Foundation
import Loro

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

struct WorkspaceClientFileSync: Codable, Equatable {
    let path: String
    let version: String?
    let update: String?
}

struct WorkspaceServerFileSync: Codable, Equatable {
    let path: String
    let version: String
    let update: String?
}

struct WorkspaceServerSyncResponse: Codable {
    let files: [WorkspaceServerFileSync]
    let deletedPaths: [String]
    let roster: HouseholdRoster?
}

private struct WorkspaceMeta: Codable {
    var displayName = ""
    var roster: HouseholdRoster?
    var serverVersions: [String: Data] = [:]
    var pendingPaths: Set<String> = []
}

@MainActor
final class WorkspaceStore: ObservableObject {
    @Published private(set) var paths: [String] = []
    @Published private(set) var revisionTick = 0
    @Published private(set) var displayName = ""
    @Published private(set) var roster: HouseholdRoster?
    @Published private(set) var failedDrafts: [String: String] = [:]
    @Published private(set) var pendingPaths: Set<String> = []

    let notesDirectory: URL
    let loroDirectory: URL
    private let metaURL: URL
    private var meta: WorkspaceMeta
    private var docs: [String: LoroDoc] = [:]
    private let writeFile: (Data, URL) throws -> Void

    var didSave: (() -> Void)?
    var onLocalDelta: ((String, Data) -> Void)?

    init(
        rootDirectory: URL,
        writeFile: ((Data, URL) throws -> Void)? = nil
    ) throws {
        self.notesDirectory = rootDirectory.appendingPathComponent("notes", isDirectory: true)
        self.loroDirectory = rootDirectory.appendingPathComponent("loro", isDirectory: true)
        self.metaURL = rootDirectory.appendingPathComponent("workspace-meta.json")
        self.writeFile = writeFile ?? { data, url in
            var dir = url.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? dir.setResourceValues(values)
            try data.write(to: url, options: [.atomic, .completeFileProtection])
        }

        try FileManager.default.createDirectory(at: notesDirectory, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: loroDirectory, withIntermediateDirectories: true)

        if let data = try? Data(contentsOf: metaURL),
           let decoded = try? JSONDecoder().decode(WorkspaceMeta.self, from: data) {
            self.meta = decoded
        } else {
            self.meta = WorkspaceMeta()
        }
        self.displayName = meta.displayName
        self.roster = meta.roster
        self.pendingPaths = meta.pendingPaths

        loadExistingFilesFromDisk()
    }

    func exists(_ rawPath: String) -> Bool {
        guard let path = WorkspacePath.normalize(rawPath) else { return false }
        return docs[path] != nil
    }

    func text(for rawPath: String) -> String {
        guard let path = WorkspacePath.normalize(rawPath) else { return "" }
        if let failed = failedDrafts[path] { return failed }
        return docs[path]?.getText(id: "content").toString() ?? ""
    }

    func isPending(_ rawPath: String) -> Bool {
        guard let path = WorkspacePath.normalize(rawPath) else { return false }
        return pendingPaths.contains(path)
    }

    func didFailSave(_ rawPath: String) -> Bool {
        guard let path = WorkspacePath.normalize(rawPath) else { return false }
        return failedDrafts[path] != nil
    }

    var hasPendingChanges: Bool {
        !pendingPaths.isEmpty
    }

    func setDisplayName(_ name: String, replacingCredential: Bool = false) throws {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw SyncFailure.invalidRequest }
        var next = meta
        next.displayName = trimmed
        if replacingCredential { next.roster = nil }
        try persistMeta(next)
        displayName = next.displayName
        roster = next.roster
    }

    func setRoster(_ newRoster: HouseholdRoster?) {
        var next = meta
        next.roster = newRoster
        try? persistMeta(next)
        roster = newRoster
    }

    func edit(_ rawPath: String, text newText: String) {
        guard let path = WorkspacePath.normalize(rawPath) else { return }
        let doc = docs[path] ?? LoroDoc()
        let isNew = docs[path] == nil
        let beforeVV = doc.oplogVv()
        let current = doc.getText(id: "content").toString()

        if !isNew && current == newText && failedDrafts[path] == nil {
            return
        }

        do {
            if current != newText {
                let textContainer = doc.getText(id: "content")
                try textContainer.update(s: newText, options: UpdateOptions(timeoutMs: nil, useRefinedDiff: true))
                doc.commit()
            }
            let snapshot = try doc.export(mode: .snapshot)
            let delta = isNew ? snapshot : try doc.export(mode: .updates(from: beforeVV))

            try writeMarkdownAndSnapshot(path: path, markdown: newText, snapshot: snapshot)

            docs[path] = doc
            failedDrafts.removeValue(forKey: path)

            var nextMeta = meta
            nextMeta.pendingPaths.insert(path)
            try persistMeta(nextMeta)
            pendingPaths = nextMeta.pendingPaths
            refreshPaths()
            revisionTick += 1

            if !delta.isEmpty {
                onLocalDelta?(path, delta)
            }
            didSave?()
        } catch {
            failedDrafts[path] = newText
            revisionTick += 1
        }
    }

    func retrySave(_ rawPath: String) {
        guard let path = WorkspacePath.normalize(rawPath),
              let draft = failedDrafts[path] else { return }
        edit(path, text: draft)
    }

    @discardableResult
    func createNote(inDirectory directory: String = "", title: String = "") -> String {
        let slug = WorkspacePath.slugify(title.isEmpty ? "note" : title)
        let prefix = directory.isEmpty ? "" : "\(directory)/"
        let lowerExisting = Set(paths.map { $0.lowercased() })
        var candidate = "\(prefix)\(slug).md"
        var suffix = 2
        while lowerExisting.contains(candidate.lowercased()) {
            candidate = "\(prefix)\(slug)-\(suffix).md"
            suffix += 1
        }
        var initial = title
        if let creator = roster?.currentMember,
           let withCreator = try? NoteDocument(initial).settingPerson(.createdBy, reference: creator.reference) {
            initial = withCreator
        }
        edit(candidate, text: initial)
        return candidate
    }

    func promotePendingSubNote(
        parentPath rawParent: String,
        block: MarkdownBlock,
        targetPath rawTarget: String,
        initialText: String
    ) {
        guard let parentPath = WorkspacePath.normalize(rawParent),
              let targetPath = WorkspacePath.normalize(rawTarget) else { return }

        var childContent = initialText
        if !exists(targetPath), let creator = roster?.currentMember {
            if let withCreator = try? NoteDocument(childContent).settingPerson(.createdBy, reference: creator.reference) {
                childContent = withCreator
            }
        }
        edit(targetPath, text: childContent)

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
        if updatedParent != parentSource {
            edit(parentPath, text: updatedParent)
        }
    }

    /// Computes sibling/child `.md` files and subdirectories in the document's companion folder
    /// that are NOT already linked inside `rawPath`.
    func unlinkedEntries(for rawPath: String) -> [DirectoryEntry] {
        guard let path = WorkspacePath.normalize(rawPath) else { return [] }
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

    // MARK: - Loro Sync

    func prepareSyncPayload() -> [WorkspaceClientFileSync] {
        var payload: [WorkspaceClientFileSync] = []
        for path in paths {
            guard let doc = docs[path] else { continue }
            let currentVVData = doc.oplogVv().encode()
            let versionB64 = currentVVData.base64EncodedString()
            var updateB64: String?

            if pendingPaths.contains(path) || meta.serverVersions[path] == nil {
                if let lastServerData = meta.serverVersions[path],
                   let lastServerVV = try? VersionVector.decode(bytes: lastServerData),
                   let diff = try? doc.export(mode: .updates(from: lastServerVV)),
                   !diff.isEmpty {
                    updateB64 = diff.base64EncodedString()
                } else if let snap = try? doc.export(mode: .snapshot), !snap.isEmpty {
                    updateB64 = snap.base64EncodedString()
                }
            }

            payload.append(WorkspaceClientFileSync(path: path, version: versionB64, update: updateB64))
        }
        return payload
    }

    func applySyncResponse(_ response: WorkspaceServerSyncResponse) throws {
        guard failedDrafts.isEmpty else { throw CocoaError(.fileWriteOutOfSpace) }
        var nextMeta = meta
        if let newRoster = response.roster {
            nextMeta.roster = newRoster
        }

        for deleted in response.deletedPaths {
            guard let path = WorkspacePath.normalize(deleted) else { continue }
            if !nextMeta.pendingPaths.contains(path) {
                docs.removeValue(forKey: path)
                nextMeta.serverVersions.removeValue(forKey: path)
                try? FileManager.default.removeItem(at: markdownURL(for: path))
                try? FileManager.default.removeItem(at: snapshotURL(for: path))
            }
        }

        for file in response.files {
            guard let path = WorkspacePath.normalize(file.path) else { continue }
            let doc = docs[path] ?? LoroDoc()
            if let updateB64 = file.update, let bytes = Data(base64Encoded: updateB64), !bytes.isEmpty {
                _ = try doc.import(bytes: bytes)
                doc.commit()
            }
            let markdown = doc.getText(id: "content").toString()
            let snapshot = try doc.export(mode: .snapshot)
            try writeMarkdownAndSnapshot(path: path, markdown: markdown, snapshot: snapshot)
            docs[path] = doc

            if let serverVV = Data(base64Encoded: file.version) {
                nextMeta.serverVersions[path] = serverVV
                if doc.oplogVv().encode() == serverVV {
                    nextMeta.pendingPaths.remove(path)
                }
            } else {
                nextMeta.pendingPaths.remove(path)
            }
        }

        try persistMeta(nextMeta)
        roster = nextMeta.roster
        pendingPaths = nextMeta.pendingPaths
        refreshPaths()
        revisionTick += 1
    }

    func applyLiveDelta(path rawPath: String, bytes: Data) {
        guard let path = WorkspacePath.normalize(rawPath), !bytes.isEmpty else { return }
        let doc = docs[path] ?? LoroDoc()
        do {
            _ = try doc.import(bytes: bytes)
            doc.commit()
            let markdown = doc.getText(id: "content").toString()
            let snapshot = try doc.export(mode: .snapshot)
            try writeMarkdownAndSnapshot(path: path, markdown: markdown, snapshot: snapshot)
            docs[path] = doc
            refreshPaths()
            revisionTick += 1
        } catch {
            // Leave existing local state intact on malformed delta.
        }
    }

    // MARK: - Disk Persistence

    private func loadExistingFilesFromDisk() {
        guard let enumerator = FileManager.default.enumerator(
            at: notesDirectory,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
            options: [.skipsHiddenFiles]
        ) else { return }

        let rootPath = notesDirectory.standardizedFileURL.path
        for case let fileURL as URL in enumerator {
            guard let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
                  values.isRegularFile == true, values.isSymbolicLink != true else { continue }
            let full = fileURL.standardizedFileURL.path
            guard full.hasPrefix(rootPath + "/") else { continue }
            let rel = String(full.dropFirst(rootPath.count + 1))
            guard let normalized = WorkspacePath.normalize(rel) else { continue }

            let doc = LoroDoc()
            if let snapData = try? Data(contentsOf: snapshotURL(for: normalized)), !snapData.isEmpty {
                _ = try? doc.import(bytes: snapData)
            }
            if let diskText = try? String(contentsOf: fileURL, encoding: .utf8) {
                let current = doc.getText(id: "content").toString()
                if current != diskText {
                    try? doc.getText(id: "content").update(s: diskText, options: UpdateOptions(timeoutMs: nil, useRefinedDiff: true))
                    doc.commit()
                }
            }
            docs[normalized] = doc
        }
        refreshPaths()
    }

    private func refreshPaths() {
        paths = docs.keys.sorted()
    }

    private func markdownURL(for path: String) -> URL {
        notesDirectory.appendingPathComponent(path)
    }

    private func snapshotURL(for path: String) -> URL {
        let digest = SHA256.hash(data: Data(path.utf8)).map { String(format: "%02x", $0) }.joined()
        return loroDirectory.appendingPathComponent("\(digest).loro")
    }

    private func writeMarkdownAndSnapshot(path: String, markdown: String, snapshot: Data) throws {
        try writeFile(Data(markdown.utf8), markdownURL(for: path))
        try writeFile(snapshot, snapshotURL(for: path))
    }

    private func persistMeta(_ next: WorkspaceMeta) throws {
        try writeFile(try JSONEncoder().encode(next), metaURL)
        meta = next
    }
}
