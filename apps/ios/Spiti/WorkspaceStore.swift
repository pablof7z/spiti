import Combine
import Foundation
import NotesPeer
import UIKit

struct WorkspaceSearchResult: Equatable, Identifiable, Hashable {
    let path: String
    let title: String
    let preview: String?
    let directoryLabel: String?

    var id: String { path }
}

struct OutlineConflict: Equatable {
    let changedPaths: [String]
}

enum OutlineCommitResult: Equatable {
    case committed(createdCount: Int, updatedCount: Int)
    case noChanges
    case conflict(OutlineConflict)
    case failed(message: String)
}

@MainActor
final class WorkspaceStore: ObservableObject {
    @Published private(set) var paths: [String] = []
    @Published private(set) var revisionTick = 0
    @Published private(set) var assetRevisionTick = 0
    @Published private(set) var displayName = ""
    @Published private(set) var avatarData: Data?
    @Published private(set) var roster: HouseholdRoster?
    @Published private(set) var groupID: UUID?
    @Published private(set) var groupName: String?
    @Published private(set) var pendingPaths: Set<String> = []

    let notes: LocalNotes?
    let folder: NotesFolder?
    let cacheNamespace: String
    let profileStore: UserProfileStore
    @Published private(set) var folderUnavailable = false
    private let beforeSave: ((String) throws -> Void)?
    private var markdown: [String: String] = [:]
    private var modifiedAtByPath: [String: Date] = [:]
    private var cachedAssets: [String: Data] = [:]
    private var failedDrafts: [String: String] = [:]
    private var fileConflicts: Set<String> = []
    private var failedLinkSaves: [String: (String) -> Void] = [:]
    private var indexPages = WorkspaceIndex.PageCache()
    private var cachedIndexTick = -1
    private var cachedIndex = WorkspaceIndex(entries: [], allTags: [], contactTags: [])
    private var cachedSidebarTick = -1
    private var cachedSidebarTree: [WorkspaceSidebarNode] = []
    #if DEBUG && (targetEnvironment(simulator) || targetEnvironment(macCatalyst))
    private var reviewRoster: HouseholdRoster?
    private var reviewModifiedAtOverrides: [String: Date] = [:]
    private var reviewChangesOverrides: [String: [NoteChangeEntry]] = [:]
    #endif

    var didSave: (() -> Void)?
    var didReloadFromRemote: (([String: String], [String: String]) -> Void)?
    var didUpdateGroupMetadata: ((UUID, String, Int) -> Void)?

    init(
        rootDirectory: URL,
        folder: NotesFolder? = nil,
        cacheNamespace: String? = nil,
        profileStore: UserProfileStore? = nil,
        beforeSave: ((String) throws -> Void)? = nil
    ) throws {
        try FileManager.default.createDirectory(at: rootDirectory, withIntermediateDirectories: true,
                                                attributes: [.protectionKey: FileProtectionType.complete])
        var directory = rootDirectory
        var resources = URLResourceValues()
        resources.isExcludedFromBackup = true
        try directory.setResourceValues(resources)
        let resolvedProfileStore = profileStore ?? UserProfileStore(storageDirectory: directory)
        self.profileStore = resolvedProfileStore
        self.folder = folder
        self.cacheNamespace = cacheNamespace
            ?? folder?.url.standardizedFileURL.path
            ?? directory.standardizedFileURL.path
        self.notes = try folder == nil ? LocalNotes.open(path: directory.appendingPathComponent("workspace.sqlite").path) : nil
        self.beforeSave = beforeSave
        let migratedProfile = resolvedProfileStore.migrateLegacyDisplayNameIfNeeded(from: directory)
        self.displayName = migratedProfile.displayName
        self.avatarData = migratedProfile.avatarData
        try reload()
    }

    func reload() throws {
        if let folder {
            let result = try folder.readWithMetadata()
            var files = result.files
            var dates = result.modifiedAt
            for path in failedDrafts.keys {
                files[path] = markdown[path]
                if dates[path] == nil { dates[path] = modifiedAtByPath[path] ?? Date() }
            }
            updateFiles(files, modifiedAt: dates)
            return
        }
        guard let notes else { return }
        let saved = try notes.notes()
        let previous = markdown
        let files = Dictionary(saved.map { ($0.path, $0.markdown) }, uniquingKeysWith: { first, _ in first })
        var dates: [String: Date] = [:]
        for note in saved {
            #if DEBUG && (targetEnvironment(simulator) || targetEnvironment(macCatalyst))
            if let overrideDate = reviewModifiedAtOverrides[note.path] {
                dates[note.path] = overrideDate
                continue
            }
            #endif
            if note.updatedAtMs > 0 {
                dates[note.path] = Date(timeIntervalSince1970: TimeInterval(note.updatedAtMs) / 1000.0)
            } else {
                dates[note.path] = modifiedAtByPath[note.path] ?? .distantPast
            }
        }
        let pending = Set(saved.filter(\.pending).map(\.path))
        let remoteRoster = try notes.roster().map { replica in
            HouseholdRoster(currentMemberID: replica.currentMemberId.flatMap(UUID.init(uuidString:)),
                            members: replica.members.compactMap { person in
                guard let id = UUID(uuidString: person.id) else { return nil }
                return HouseholdMember(
                    id: id,
                    name: person.name,
                    detail: person.detail,
                    active: person.active,
                    avatarData: person.avatar,
                    endpoints: person.endpoints
                )
            })
        }
        let remoteGroupID = try notes.groupId().flatMap(UUID.init(uuidString:))
        if groupID != remoteGroupID { groupID = remoteGroupID }
        let name = try notes.groupName()
        if groupName != name { groupName = name }
        let changed = (previous != files)
        updateFiles(files, modifiedAt: dates)
        if changed {
            didReloadFromRemote?(previous, files)
        }
        if let peerAssets = try? notes.assets() {
            var assetUpdated = false
            for asset in peerAssets {
                if cachedAssets[asset.path] != asset.bytes {
                    cachedAssets[asset.path] = asset.bytes
                    WorkspaceMedia.clearCache(for: WorkspaceMedia.cacheKey(namespace: cacheNamespace, assetPath: asset.path))
                    assetUpdated = true
                }
            }
            if assetUpdated {
                assetRevisionTick += 1
            }
        }
        if pendingPaths != pending { pendingPaths = pending }
        #if DEBUG && (targetEnvironment(simulator) || targetEnvironment(macCatalyst))
        let visibleRoster = reviewRoster ?? remoteRoster
        #else
        let visibleRoster = remoteRoster
        #endif
        if let visibleRoster, roster != visibleRoster { roster = visibleRoster }
        if let gid = groupID, let gname = groupName {
            didUpdateGroupMetadata?(gid, gname, roster?.choices.count ?? 0)
        }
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
        if let savedAssets = try? notes.assets() {
            for asset in savedAssets {
                try? localNotes.saveAsset(path: asset.path, bytes: asset.bytes)
            }
        }
        if local.profileStore.storageDirectory != profileStore.storageDirectory {
            if !displayName.isEmpty { try local.setDisplayName(displayName) }
            if avatarData != nil { try local.setAvatarData(avatarData) }
        }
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

    private func updateFiles(_ files: [String: String], modifiedAt: [String: Date]) {
        if markdown != files || modifiedAtByPath != modifiedAt {
            markdown = files
            modifiedAtByPath = modifiedAt
            if paths.count != files.count || paths.contains(where: { files[$0] == nil }) {
                paths = files.keys.sorted()
            }
            revisionTick += 1
        }
    }

    var index: WorkspaceIndex {
        if cachedIndexTick != revisionTick {
            cachedIndex = indexPages.build(
                paths: paths,
                textForPath: { self.failedDrafts[$0] ?? self.markdown[$0] ?? "" },
                modifiedAtForPath: { self.modifiedAtByPath[$0] ?? .distantPast }
            )
            cachedIndexTick = revisionTick
        }
        return cachedIndex
    }

    var sidebarTree: [WorkspaceSidebarNode] {
        if cachedSidebarTick != revisionTick {
            cachedSidebarTree = WorkspaceSidebarTree.build(
                from: index.entries, textForPath: { self.text(for: $0) }
            )
            cachedSidebarTick = revisionTick
        }
        return cachedSidebarTree
    }

    func modifiedAt(for rawPath: String) -> Date {
        guard let path = notePath(rawPath) else { return .distantPast }
        return modifiedAtByPath[path] ?? .distantPast
    }

    func saveAsset(path rawPath: String, data: Data) throws {
        guard let path = WorkspacePath.normalizeAsset(rawPath) else {
            throw WorkspaceError.Save
        }
        if let folder {
            try folder.writeAsset(data, to: path)
        } else {
            try notes?.saveAsset(path: path, bytes: data)
        }
        cachedAssets[path] = data
        if let image = UIImage(data: data) {
            WorkspaceMedia.storeCachedImage(image, for: WorkspaceMedia.cacheKey(namespace: cacheNamespace, assetPath: path))
        }
        assetRevisionTick += 1
        didSave?()
    }

    func assetData(for rawPath: String) -> Data? {
        guard let path = WorkspacePath.normalizeAsset(rawPath) else { return nil }
        if let cached = cachedAssets[path] { return cached }
        let loaded: Data?
        if let folder {
            loaded = try? folder.readAsset(at: path)
        } else {
            loaded = try? notes?.readAsset(path: path)
        }
        if let loaded {
            cachedAssets[path] = loaded
        }
        return loaded
    }

    func image(for rawPath: String) -> UIImage? {
        guard let path = WorkspacePath.normalizeAsset(rawPath) else { return nil }
        return WorkspaceMedia.cachedImage(for: WorkspaceMedia.cacheKey(namespace: cacheNamespace, assetPath: path)) {
            self.assetData(for: path)
        }
    }

    func savePhoto(_ image: UIImage, forNotePath sourcePath: String) -> String? {
        guard let jpeg = WorkspaceMedia.prepareJPEGData(from: image) else { return nil }
        let assetPath = WorkspaceMedia.makeAssetPath()
        do {
            try saveAsset(path: assetPath, data: jpeg)
            return WorkspaceMedia.markdownImageSyntax(for: assetPath, from: sourcePath)
        } catch {
            return nil
        }
    }

    #if DEBUG && (targetEnvironment(simulator) || targetEnvironment(macCatalyst))
    func setReviewModifiedAt(_ date: Date, for rawPath: String) {
        guard let path = notePath(rawPath) else { return }
        reviewModifiedAtOverrides[path] = date
        modifiedAtByPath[path] = date
        revisionTick += 1
    }
    #endif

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
        try profileStore.saveDisplayName(name)
        displayName = profileStore.load().displayName
    }

    func setAvatarData(_ data: Data?) throws {
        try profileStore.saveAvatarData(data)
        avatarData = profileStore.load().avatarData
    }

    func setProfile(displayName: String, avatarData: Data?) throws {
        try profileStore.saveDisplayName(displayName)
        try profileStore.saveAvatarData(avatarData)
        let updated = profileStore.load()
        self.displayName = updated.displayName
        self.avatarData = updated.avatarData
    }

    func reloadProfile() {
        let updated = profileStore.load()
        if displayName != updated.displayName { displayName = updated.displayName }
        if avatarData != updated.avatarData { avatarData = updated.avatarData }
    }

    /// Reconciles the unified device profile (display name + avatar) with this group's roster.
    /// If the user already has a unified profile name, pushes their name and avatar to this group;
    /// otherwise adopts this group's current member identity as the initial unified profile.
    func reconcileProfileWithGroupRoster() {
        reloadProfile()
        guard let notes, groupName != nil, let currentMember = roster?.currentMember else { return }
        if !displayName.isEmpty {
            var updatedGroup = false
            if currentMember.name != displayName {
                if (try? notes.setDisplayName(name: displayName)) != nil {
                    updatedGroup = true
                }
            }
            if currentMember.avatarData != avatarData {
                if (try? notes.setAvatar(bytes: avatarData)) != nil {
                    updatedGroup = true
                }
            }
            if updatedGroup {
                try? reload()
            }
        } else {
            let memberName = currentMember.name.trimmingCharacters(in: .whitespacesAndNewlines)
            if !memberName.isEmpty {
                try? setDisplayName(memberName)
            }
            if avatarData == nil, let memberAvatar = currentMember.avatarData {
                try? setAvatarData(memberAvatar)
            } else if avatarData != nil, currentMember.avatarData != avatarData {
                if (try? notes.setAvatar(bytes: avatarData)) != nil {
                    try? reload()
                }
            }
        }
    }

    #if DEBUG && (targetEnvironment(simulator) || targetEnvironment(macCatalyst))
    func setReviewRoster(_ roster: HouseholdRoster) {
        reviewRoster = roster
        self.roster = roster
    }

    func setReviewChanges(_ changes: [NoteChangeEntry], for rawPath: String) {
        guard let path = notePath(rawPath) else { return }
        reviewChangesOverrides[path] = changes
    }
    #endif

    var supportsChangeHistory: Bool {
        if notes != nil { return true }
        #if DEBUG && (targetEnvironment(simulator) || targetEnvironment(macCatalyst))
        if !reviewChangesOverrides.isEmpty { return true }
        #endif
        return false
    }

    func noteChanges(for rawPath: String) -> [NoteChangeEntry] {
        guard let path = notePath(rawPath) else { return [] }
        #if DEBUG && (targetEnvironment(simulator) || targetEnvironment(macCatalyst))
        if let overridden = reviewChangesOverrides[path] {
            return overridden
        }
        #endif
        guard let notes, let rawChanges = try? notes.noteChanges(path: path) else { return [] }
        return rawChanges.enumerated().map { index, item in
            NoteChangeEntry.from(
                peerChange: item,
                isCurrent: index == 0,
                localDisplayName: displayName,
                roster: roster
            )
        }
    }

    func restoreVersion(of rawPath: String, markdown restored: String) throws {
        guard let path = notePath(rawPath) else { return }
        try beforeSave?(restored)
        let previousText = markdown[path]
        if let notes {
            try notes.restoreNote(path: path, markdown: restored)
        } else if let folder {
            try folder.write(restored, to: path, replacing: previousText)
        }
        #if DEBUG && (targetEnvironment(simulator) || targetEnvironment(macCatalyst))
        if var existing = reviewChangesOverrides[path] {
            let previous = existing.first?.markdown ?? previousText
            let diff = NoteLineDiff.diffLines(from: previous, to: restored)
            let added = diff.filter { $0.kind == .added }.count
            let removed = diff.filter { $0.kind == .removed }.count
            let demoted = existing.map { item in
                NoteChangeEntry(
                    id: item.id,
                    timestamp: item.timestamp,
                    authorID: item.authorID,
                    authorName: item.authorName,
                    isLocalDevice: item.isLocalDevice,
                    isFolderSync: item.isFolderSync,
                    isRestore: item.isRestore,
                    isCurrent: false,
                    markdown: item.markdown,
                    previousMarkdown: item.previousMarkdown,
                    addedLines: item.addedLines,
                    removedLines: item.removedLines
                )
            }
            let author = roster?.currentMember?.name ?? (displayName.isEmpty ? "You" : displayName)
            let restoredEntry = NoteChangeEntry(
                id: "restore-\(UUID().uuidString)",
                timestamp: Date(),
                authorID: roster?.currentMember?.id,
                authorName: author,
                isLocalDevice: true,
                isFolderSync: false,
                isRestore: true,
                isCurrent: true,
                markdown: restored,
                previousMarkdown: previous,
                addedLines: added,
                removedLines: removed
            )
            existing = [restoredEntry] + demoted
            reviewChangesOverrides[path] = existing
        }
        #endif
        didWrite([path: restored])
    }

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

    func softDelete(_ rawPath: String) throws {
        try softDelete([rawPath])
    }

    func softDelete(_ rawPaths: [String]) throws {
        var resolved: [(path: String, saved: String)] = []
        var seen = Set<String>()
        for rawPath in rawPaths {
            guard let path = notePath(rawPath), seen.insert(path).inserted, let saved = markdown[path] else {
                continue
            }
            guard failedDrafts[path] == nil else { throw NotesFolderError.unsavedDraft }
            resolved.append((path, saved))
        }
        guard !resolved.isEmpty else { return }

        if let folder {
            for item in resolved {
                try folder.moveToTrash(item.path, matching: item.saved)
            }
        } else if let notes {
            // Catalog tombstones remove the live paths and retain the original document checkpoints.
            try notes.applyWorkspaceChanges(writes: [], deletes: resolved.map(\.path))
        }
        for item in resolved {
            markdown.removeValue(forKey: item.path)
            modifiedAtByPath.removeValue(forKey: item.path)
            pendingPaths.remove(item.path)
        }
        paths = markdown.keys.sorted()
        revisionTick += 1
        didSave?()
    }

    private func didFail(_ error: Error, path: String, draft: String) {
        failedDrafts[path] = draft
        if case NotesFolderError.changedOnDisk = error { fileConflicts.insert(path) }
        revisionTick += 1
    }

    private func didWrite(_ updates: [String: String]) {
        let now = Date()
        for (path, text) in updates {
            markdown[path] = text
            modifiedAtByPath[path] = now
            failedDrafts.removeValue(forKey: path)
            failedLinkSaves.removeValue(forKey: path)
            fileConflicts.remove(path)
            if notes != nil, !pendingPaths.contains(path) { pendingPaths.insert(path) }
        }
        if paths.count != markdown.count { paths = markdown.keys.sorted() }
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
    func createNote(inDirectory directory: String = "", title: String = "", body: String? = nil) -> String {
        let slug = WorkspacePath.slugify(title.isEmpty ? "note" : title)
        let candidate = availablePath(inDirectory: directory, slug: slug)
        var initial = body ?? (title.isEmpty ? "" : "# \(title)\n")
        if let creator = roster?.currentMember,
           let withCreator = try? NoteDocument(initial).settingPerson(.createdBy, reference: creator.reference) {
            initial = withCreator
        }
        edit(candidate, text: initial)
        return candidate
    }

    @discardableResult
    func createContact(
        name: String,
        phone: String = "",
        email: String = "",
        role: String = "",
        address: String = "",
        notes bodyNotes: String = "",
        inDirectory directory: String = "contacts"
    ) -> String {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveName = trimmedName.isEmpty ? "New Contact" : trimmedName
        let candidate = availablePath(inDirectory: directory, slug: WorkspacePath.slugify(effectiveName))
        var body = "# \(effectiveName)\n"
        let trimmedNotes = bodyNotes.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedNotes.isEmpty {
            body += "\n\(trimmedNotes)\n"
        }
        var content = body
        if let withType = try? NoteDocument(content).settingType("contact") {
            content = withType
        }
        if let creator = roster?.currentMember,
           let withCreator = try? NoteDocument(content).settingPerson(.createdBy, reference: creator.reference) {
            content = withCreator
        }
        let normalizedAddress = ContactImportMapper.singleLineAddress(address)
        let fields: [(String, String)] = [
            ("phone", phone.trimmingCharacters(in: .whitespacesAndNewlines)),
            ("email", email.trimmingCharacters(in: .whitespacesAndNewlines)),
            ("role", role.trimmingCharacters(in: .whitespacesAndNewlines)),
            ("address", normalizedAddress),
        ]
        for (key, value) in fields where !value.isEmpty {
            if let updated = try? NoteDocument(content).settingProperty(key: key, value: value) {
                content = updated
            }
        }
        edit(candidate, text: content)
        return candidate
    }

    func availablePath(inDirectory directory: String, slug: String) -> String {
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

    func proposedSubNotePath(for draft: PendingSubNote) -> String {
        WorkspacePath.proposeChildPath(
            for: draft.title,
            from: draft.parentPath,
            existingPaths: Set(paths).union(failedDrafts.keys)
        )
    }

    func pendingSubNote(for item: WorkspaceTodoItem) -> PendingSubNote? {
        guard let path = notePath(item.pagePath), exists(path) else { return nil }
        let doc = NoteDocument(text(for: path))
        guard !doc.isLocked else { return nil }
        let blocks = MarkdownBlocks.parse(doc.body)
        let matched = blocks.first(where: {
            $0.isChecklist && $0.rawRange.location == item.lineLocation && $0.rawText == item.rawLineText
        }) ?? blocks.first(where: {
            $0.isChecklist && $0.rawText == item.rawLineText
        })
        guard let block = matched, block.linkTarget == nil else { return nil }
        let draft = PendingSubNote(parentPath: path, block: block)
        return draft.title.isEmpty ? nil : draft
    }

    @discardableResult
    func appendChecklistItem(toPage rawPath: String, text rawText: String) -> Bool {
        let trimmed = rawText
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let path = notePath(rawPath),
              exists(path),
              !folderUnavailable,
              !didFailSave(path) else {
            return false
        }
        let source = self.text(for: path)
        let doc = NoteDocument(source)
        guard !doc.isLocked else { return false }

        let blocks = MarkdownBlocks.parse(doc.body)
        let newLine = "- [ ] \(trimmed)"
        let updatedBody: String
        if let lastChecklistIndex = blocks.lastIndex(where: \.isChecklist) {
            let structure = MarkdownBlocks.ListStructure(blocks: blocks)
            let endBlock = blocks[structure.end(of: lastChecklistIndex)]
            let insertionPoint = NSMaxRange(endBlock.rawRange)
            updatedBody = (doc.body as NSString).replacingCharacters(
                in: NSRange(location: insertionPoint, length: 0),
                with: "\n\(newLine)"
            )
        } else if doc.body.isEmpty {
            updatedBody = newLine
        } else if doc.body.hasSuffix("\n") {
            updatedBody = doc.body + newLine + "\n"
        } else {
            updatedBody = doc.body + "\n" + newLine
        }

        let updated = doc.replacingBody(with: updatedBody)
        edit(path, text: updated)
        return !didFailSave(path)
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
        let candidates = MarkdownBlocks.parse(parentDoc.body).filter {
            $0.isListItem && $0.linkTarget == nil && $0.rawText == block.rawText
        }
        let matchingBlock = candidates.first(where: { $0.rawRange == block.rawRange })
            ?? (candidates.count == 1 ? candidates.first : nil)
        guard !parentDoc.isLocked, let matchingBlock else {
            failedLinkSaves.removeValue(forKey: targetPath)
            edit(targetPath, text: childContent)
            return
        }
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

    struct WorkspaceMoveResult: Equatable {
        let primaryNewPath: String
        let pathMapping: [String: String]
    }

    @discardableResult
    func moveNode(_ node: WorkspaceSidebarNode, toDirectory rawDestination: String) -> WorkspaceMoveResult? {
        guard WorkspaceSidebarTree.canMove(node: node, toDirectory: rawDestination) else { return nil }
        let destDir = rawDestination.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let lowerExisting = Set(paths.map { $0.lowercased() })

        var pathMapping: [String: String] = [:]
        let primaryNewPath: String

        if node.isDirectory {
            let sourceDir = node.childDirectory.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            guard !sourceDir.isEmpty else { return nil }
            let baseFolderName = sourceDir.split(separator: "/").last.map(String.init) ?? sourceDir
            let targetDir = availableDirectory(inDirectory: destDir, name: baseFolderName, existingLowerPaths: lowerExisting)
            let prefix = "\(sourceDir.lowercased())/"
            for existing in paths where existing.lowercased().hasPrefix(prefix) {
                let suffix = String(existing.dropFirst(sourceDir.count + 1))
                pathMapping[existing] = "\(targetDir)/\(suffix)"
            }
            guard !pathMapping.isEmpty else { return nil }
            primaryNewPath = pathMapping[node.notePath] ?? "\(targetDir)/README.md"
        } else {
            guard let sourcePath = notePath(node.notePath), exists(sourcePath) else { return nil }
            let stem = WorkspacePath.fileStem(for: sourcePath)
            let oldCompanion = WorkspacePath.companionDirectory(for: sourcePath)
            let companionPrefix = "\(oldCompanion.lowercased())/"
            let childPaths = paths.filter { $0.lowercased().hasPrefix(companionPrefix) }

            let newNotePath = availableNotePathForMove(
                inDirectory: destDir,
                stem: stem,
                hasChildren: !childPaths.isEmpty,
                existingLowerPaths: lowerExisting
            )
            pathMapping[sourcePath] = newNotePath
            if !childPaths.isEmpty {
                let newCompanion = WorkspacePath.companionDirectory(for: newNotePath)
                for child in childPaths {
                    let suffix = String(child.dropFirst(oldCompanion.count + 1))
                    pathMapping[child] = "\(newCompanion)/\(suffix)"
                }
            }
            primaryNewPath = newNotePath
        }

        var writes: [String: String] = [:]
        let deletes = Array(pathMapping.keys)
        let movedOldLower = Set(deletes.map { $0.lowercased() })

        for (oldPath, newPath) in pathMapping {
            let original = text(for: oldPath)
            let rewritten = WorkspacePath.rewriteRelativeLinks(
                in: original,
                from: oldPath,
                to: newPath,
                movedPaths: pathMapping
            )
            writes[newPath] = rewritten
        }

        for otherPath in paths where !movedOldLower.contains(otherPath.lowercased()) {
            let original = text(for: otherPath)
            let rewritten = WorkspacePath.rewriteRelativeLinks(
                in: original,
                from: otherPath,
                to: otherPath,
                movedPaths: pathMapping
            )
            if rewritten != original {
                writes[otherPath] = rewritten
            }
        }

        do {
            if let folder {
                for (path, content) in writes {
                    try folder.write(content, to: path, replacing: markdown[path])
                }
                for oldPath in deletes {
                    try folder.delete(oldPath)
                }
            } else if let notes {
                let peerWrites = writes.map { PeerNoteWrite(path: $0.key, markdown: $0.value) }
                try notes.applyWorkspaceChanges(writes: peerWrites, deletes: deletes)
            }
        } catch {
            return nil
        }

        let now = Date()
        for oldPath in deletes {
            markdown.removeValue(forKey: oldPath)
            modifiedAtByPath.removeValue(forKey: oldPath)
            failedDrafts.removeValue(forKey: oldPath)
            failedLinkSaves.removeValue(forKey: oldPath)
            fileConflicts.remove(oldPath)
            pendingPaths.remove(oldPath)
        }
        for (path, content) in writes {
            markdown[path] = content
            modifiedAtByPath[path] = now
            failedDrafts.removeValue(forKey: path)
            failedLinkSaves.removeValue(forKey: path)
            fileConflicts.remove(path)
            if notes != nil { pendingPaths.insert(path) }
        }
        paths = markdown.keys.sorted()
        revisionTick += 1
        didSave?()
        return WorkspaceMoveResult(primaryNewPath: primaryNewPath, pathMapping: pathMapping)
    }

    private func availableDirectory(
        inDirectory directory: String,
        name: String,
        existingLowerPaths: Set<String>
    ) -> String {
        let prefix = directory.isEmpty ? "" : "\(directory)/"
        func collides(_ dir: String) -> Bool {
            let lower = dir.lowercased()
            let lowerPrefix = "\(lower)/"
            return existingLowerPaths.contains("\(lower).md")
                || existingLowerPaths.contains(where: { $0.hasPrefix(lowerPrefix) })
        }
        var candidate = "\(prefix)\(name)"
        var suffix = 2
        while collides(candidate) {
            candidate = "\(prefix)\(name)-\(suffix)"
            suffix += 1
        }
        return candidate
    }

    private func availableNotePathForMove(
        inDirectory directory: String,
        stem: String,
        hasChildren: Bool,
        existingLowerPaths: Set<String>
    ) -> String {
        let prefix = directory.isEmpty ? "" : "\(directory)/"
        func collides(_ candidateStem: String) -> Bool {
            let candidateFile = "\(prefix)\(candidateStem).md".lowercased()
            if existingLowerPaths.contains(candidateFile) { return true }
            if hasChildren {
                let dirPrefix = "\(prefix)\(candidateStem)/".lowercased()
                if existingLowerPaths.contains(where: { $0.hasPrefix(dirPrefix) }) {
                    return true
                }
            }
            return false
        }
        var candidateStem = stem
        var suffix = 2
        while collides(candidateStem) {
            candidateStem = "\(stem)-\(suffix)"
            suffix += 1
        }
        return "\(prefix)\(candidateStem).md"
    }

    struct TodoBranchEdit {
        let path: String
        let previous: String
        let updated: String
    }

    enum TodoBranchAction {
        case remove
        case move(to: WorkspaceTodoItem)
        case toggle
    }

    func editTodoBranch(
        _ item: WorkspaceTodoItem,
        action: TodoBranchAction = .remove,
        expectedSource: String
    ) -> TodoBranchEdit? {
        let path = item.pagePath
        guard exists(path), !folderUnavailable, !didFailSave(path),
              text(for: path).utf16.elementsEqual(expectedSource.utf16) else { return nil }
        let doc = NoteDocument(expectedSource)
        guard !doc.isLocked else { return nil }
        let blocks = MarkdownBlocks.parse(doc.body)
        func locate(_ item: WorkspaceTodoItem) -> Int? {
            guard item.pagePath == path else { return nil }
            return blocks.firstIndex { $0.isChecklist && $0.rawRange.location == item.lineLocation && $0.rawText == item.rawLineText }
        }
        guard let from = locate(item) else { return nil }

        let body: String?
        switch action {
        case .toggle:
            body = MarkdownBlocks.toggleChecklist(in: doc.body, block: blocks[from])
        case .remove:
            body = MarkdownBlocks.editChecklistBranch(in: doc.body, blocks: blocks, from: from, to: nil)
        case .move(let target):
            guard let to = locate(target) else { return nil }
            body = MarkdownBlocks.editChecklistBranch(in: doc.body, blocks: blocks, from: from, to: to)
        }
        guard let body, body != doc.body else { return nil }
        let updated = doc.replacingBody(with: body)
        edit(path, text: updated)
        return TodoBranchEdit(path: path, previous: expectedSource, updated: updated)
    }

    func retryTodoBranch(_ branch: TodoBranchEdit) -> Bool {
        guard !folderUnavailable,
              let original = markdown[branch.path], original.utf16.elementsEqual(branch.previous.utf16),
              let draft = failedDrafts[branch.path], draft.utf16.elementsEqual(branch.updated.utf16) else { return false }
        edit(branch.path, text: draft)
        return true
    }

    func undoTodoBranch(_ branch: TodoBranchEdit) -> Bool {
        guard exists(branch.path), !folderUnavailable, !didFailSave(branch.path),
              text(for: branch.path).utf16.elementsEqual(branch.updated.utf16) else { return false }
        edit(branch.path, text: branch.previous)
        return true
    }

    @discardableResult
    func setTodoChecked(
        pagePath rawPath: String,
        lineLocation: Int,
        expectedRawLine: String,
        displayText: String,
        checked targetChecked: Bool
    ) -> CompletedTodoUndo? {
        guard let path = notePath(rawPath), exists(path) || failedDrafts[path] != nil else { return nil }
        let source = text(for: path)
        let doc = NoteDocument(source)
        let blocks = MarkdownBlocks.parse(doc.body)
        let expectedCurrentChecked = !targetChecked

        let matchedBlock = blocks.first(where: { block in
            guard case .checklist(let isChecked, _) = block.kind,
                  isChecked == expectedCurrentChecked else { return false }
            return block.rawRange.location == lineLocation && block.rawText == expectedRawLine
        }) ?? blocks.first(where: { block in
            guard case .checklist(let isChecked, _) = block.kind,
                  isChecked == expectedCurrentChecked else { return false }
            return block.rawText == expectedRawLine
        })

        guard let matchedBlock,
              let result = MarkdownBlocks.toggleAndSortChecklist(in: doc.body, atLineLocation: matchedBlock.rawRange.location) else {
            return nil
        }

        let updatedSource = doc.replacingBody(with: result.body)
        edit(path, text: updatedSource)

        let updatedBlocks = MarkdownBlocks.parse(result.body)
        let movedRawLine = updatedBlocks.first(where: { $0.rawRange.location == result.movedToLine })?.rawText
            ?? {
                if let range = matchedBlock.rawText.range(
                    of: expectedCurrentChecked ? "[x]" : "[ ]",
                    options: .caseInsensitive
                ) {
                    return matchedBlock.rawText.replacingCharacters(in: range, with: targetChecked ? "[x]" : "[ ]")
                }
                return matchedBlock.rawText
            }()

        return CompletedTodoUndo(
            pagePath: path,
            displayText: displayText,
            checkedRawLine: movedRawLine,
            movedLineLocation: result.movedToLine
        )
    }

    @discardableResult
    func applyOutlineCommit(
        writes rawWrites: [String: String],
        expectedSources: [String: String],
        forceOverwriteConflicts: Bool = false
    ) -> OutlineCommitResult {
        guard !rawWrites.isEmpty else { return .noChanges }

        var normalizedWrites: [String: String] = [:]
        for (rawPath, content) in rawWrites {
            guard let path = notePath(rawPath) else {
                return .failed(message: "Invalid note path: \(rawPath)")
            }
            normalizedWrites[path] = content
        }

        if !forceOverwriteConflicts {
            var changedPaths: [String] = []
            for (rawPath, expected) in expectedSources {
                let path = notePath(rawPath) ?? rawPath
                if text(for: path) != expected {
                    changedPaths.append(path)
                }
            }
            if !changedPaths.isEmpty {
                return .conflict(OutlineConflict(changedPaths: changedPaths.sorted()))
            }
        }

        var createdCount = 0
        var updatedCount = 0
        for path in normalizedWrites.keys {
            if markdown[path] == nil {
                createdCount += 1
            } else {
                updatedCount += 1
            }
        }

        do {
            for content in normalizedWrites.values {
                try beforeSave?(content)
            }
            if let folder {
                let diskBaseline: [String: String]? = forceOverwriteConflicts ? (try? folder.read()) : nil
                let orderedPaths = normalizedWrites.keys.sorted { lhs, rhs in
                    let lhsNew = markdown[lhs] == nil
                    let rhsNew = markdown[rhs] == nil
                    if lhsNew != rhsNew { return lhsNew }
                    return lhs < rhs
                }
                for path in orderedPaths {
                    guard let content = normalizedWrites[path] else { continue }
                    let expectedOnDisk = forceOverwriteConflicts ? diskBaseline?[path] : markdown[path]
                    do {
                        try folder.write(content, to: path, replacing: expectedOnDisk)
                    } catch NotesFolderError.changedOnDisk {
                        return .conflict(OutlineConflict(changedPaths: [path]))
                    }
                }
            } else if let notes {
                let peerWrites = normalizedWrites
                    .sorted { $0.key < $1.key }
                    .map { PeerNoteWrite(path: $0.key, markdown: $0.value) }
                try notes.applyWorkspaceChanges(writes: peerWrites, deletes: [])
            }
        } catch {
            return .failed(message: error.localizedDescription)
        }

        didWrite(normalizedWrites)
        return .committed(createdCount: createdCount, updatedCount: updatedCount)
    }

    static func starterHomeMarkdown(groupName: String?) -> String {
        let heading = groupName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = (heading?.isEmpty == false) ? heading! : "Home"
        return """
        # \(title)

        [[calendar:|Calendar]] · [[todo:|Open Todos]]

        ```pinned
        ```

        ```recent
        limit: 10
        ```
        """
    }

    func seedStarterHomeIfEmpty(groupName: String?) {
        guard paths.isEmpty else { return }
        edit(WorkspacePath.rootReadme, text: Self.starterHomeMarkdown(groupName: groupName))
    }

}
