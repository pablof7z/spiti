import Darwin
import Foundation

enum NotesFolderError: LocalizedError {
    case unavailable, unsavedDraft

    var errorDescription: String? {
        switch self {
        case .unavailable: "Couldn’t open this folder. Choose a folder you can edit."
        case .unsavedDraft: "Retry saving your unsaved note before switching folders."
        }
    }
}

/// Keeps the system's security-scoped access grant for as long as a custom folder is open.
final class NotesFolder {
    let url: URL
    private let hasSecurityAccess: Bool

    init(url: URL, requiresSecurityAccess: Bool = true) throws {
        self.url = url
        let started = url.startAccessingSecurityScopedResource()
        guard started || !requiresSecurityAccess else { throw NotesFolderError.unavailable }
        hasSecurityAccess = started
    }

    deinit {
        if hasSecurityAccess { url.stopAccessingSecurityScopedResource() }
    }

    func bookmark() throws -> Data {
        try url.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
    }

    func validateAccessible() throws {
        let values = try? url.resourceValues(forKeys: [.isDirectoryKey])
        guard values?.isDirectory == true, FileManager.default.isWritableFile(atPath: url.path) else {
            throw NotesFolderError.unavailable
        }
    }
}

/// Watches a Markdown workspace folder for external edits using a capped kqueue descriptor set
/// backed by a stat-only metadata poll so large folders never exhaust file descriptors or miss edits.
final class FolderWatcher: @unchecked Sendable {
    private struct EntrySignature: Equatable {
        let isDirectory: Bool
        let modificationTime: TimeInterval?
        let fileSize: Int?
        let resourceIdentifier: NSObject?
    }

    private struct FolderSnapshot: Equatable {
        let entries: [String: EntrySignature]
        let directories: Set<String>
    }

    private struct ScanResult {
        let snapshot: FolderSnapshot
        let watchPaths: Set<String>
    }

    private let rootURL: URL
    private let debounceInterval: TimeInterval
    private let pollInterval: TimeInterval
    private let onChange: @MainActor @Sendable () -> Void
    private let queue = DispatchQueue(label: "spiti.folder-watcher", qos: .utility)
    private let maxWatchedDescriptors = 32

    private var sources: [String: DispatchSourceFileSystemObject] = [:]
    private var pollTimer: DispatchSourceTimer?
    private var lastSnapshot: FolderSnapshot?
    private var debounceWorkItem: DispatchWorkItem?
    private var isStopped = false

    init(
        rootURL: URL,
        debounceInterval: TimeInterval = 0.15,
        pollInterval: TimeInterval = 3.0,
        onChange: @escaping @MainActor @Sendable () -> Void
    ) {
        self.rootURL = rootURL.standardizedFileURL
        self.debounceInterval = debounceInterval
        self.pollInterval = pollInterval
        self.onChange = onChange
    }

    deinit {
        debounceWorkItem?.cancel()
        pollTimer?.cancel()
        for source in sources.values {
            source.cancel()
        }
        sources.removeAll()
    }

    func start() {
        queue.async { [weak self] in
            guard let self, !self.isStopped else { return }
            let scan = self.scanFolder()
            self.lastSnapshot = scan.snapshot
            self.syncWatchers(desiredPaths: scan.watchPaths)
            self.startPollTimer()
        }
    }

    func setPaused(_ paused: Bool) {
        queue.async { [weak self] in
            guard let self, !self.isStopped else { return }
            if paused {
                self.pollTimer?.cancel()
                self.pollTimer = nil
            } else if self.pollTimer == nil {
                self.startPollTimer()
            }
        }
    }

    func stop() {
        queue.async { [weak self] in
            guard let self else { return }
            self.isStopped = true
            self.debounceWorkItem?.cancel()
            self.debounceWorkItem = nil
            self.pollTimer?.cancel()
            self.pollTimer = nil
            for source in self.sources.values {
                source.cancel()
            }
            self.sources.removeAll()
        }
    }

    /// Updates `lastSnapshot` with the post-write signature of a path written by Spiti itself
    /// so the subsequent FSEvent/vnode notification does not trigger a redundant `reconcileFolder()`.
    /// Stats the file synchronously on the caller's thread (verifying `expectedByteCount` when
    /// provided) so a concurrent external edit occurring before `queue.async` runs is never swallowed.
    func recordLocalWrite(relativePath: String, expectedByteCount: Int? = nil) {
        let fileURL = rootURL.appendingPathComponent(relativePath, isDirectory: false)
        let fullPath = fileURL.standardizedFileURL.path
        let keys: Set<URLResourceKey> = [
            .isRegularFileKey,
            .contentModificationDateKey,
            .fileSizeKey,
            .fileResourceIdentifierKey
        ]
        guard let values = try? fileURL.resourceValues(forKeys: keys),
              values.isRegularFile == true else {
            return
        }
        if let expectedByteCount, values.fileSize != expectedByteCount {
            return
        }
        let signature = EntrySignature(
            isDirectory: false,
            modificationTime: values.contentModificationDate?.timeIntervalSinceReferenceDate,
            fileSize: values.fileSize,
            resourceIdentifier: values.fileResourceIdentifier as? NSObject
        )
        queue.async { [weak self] in
            guard let self, !self.isStopped, let currentSnapshot = self.lastSnapshot else { return }
            var updatedEntries = currentSnapshot.entries
            updatedEntries[fullPath] = signature
            self.lastSnapshot = FolderSnapshot(
                entries: updatedEntries,
                directories: currentSnapshot.directories
            )
        }
    }

    private func startPollTimer() {
        guard !isStopped, pollInterval > 0 else { return }
        pollTimer?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: queue)
        let leeway: DispatchTimeInterval = pollInterval < 0.2 ? .milliseconds(5) : .milliseconds(50)
        timer.schedule(deadline: .now() + pollInterval, repeating: pollInterval, leeway: leeway)
        timer.setEventHandler { [weak self] in
            self?.pollForChanges()
        }
        pollTimer = timer
        timer.resume()
    }

    private func pollForChanges() {
        guard !isStopped, debounceWorkItem == nil else { return }
        let scan = scanFolder()
        guard scan.snapshot != lastSnapshot else { return }
        let directoriesChanged = scan.snapshot.directories != lastSnapshot?.directories
        lastSnapshot = scan.snapshot
        if directoriesChanged {
            syncWatchers(desiredPaths: scan.watchPaths)
        }
        notifyChange()
    }

    private func syncWatchers(desiredPaths: Set<String>) {
        guard !isStopped else { return }

        for (path, source) in sources where !desiredPaths.contains(path) {
            source.cancel()
            sources.removeValue(forKey: path)
        }

        for path in desiredPaths where sources[path] == nil {
            if let source = makeSource(for: path) {
                sources[path] = source
            }
        }
    }

    private func scanFolder() -> ScanResult {
        let manager = FileManager.default
        var directories: [String] = []
        var directorySet = Set<String>()
        var markdownFiles: [String] = []
        var otherFiles: [String] = []
        var entries: [String: EntrySignature] = [:]

        let keys: Set<URLResourceKey> = [
            .isDirectoryKey,
            .isRegularFileKey,
            .isSymbolicLinkKey,
            .contentModificationDateKey,
            .fileSizeKey,
            .fileResourceIdentifierKey,
        ]

        if manager.fileExists(atPath: rootURL.path) {
            let rootPath = rootURL.path
            directories.append(rootPath)
            directorySet.insert(rootPath)
            let rootValues = try? rootURL.resourceValues(forKeys: keys)
            entries[rootPath] = EntrySignature(
                isDirectory: true,
                modificationTime: nil,
                fileSize: nil,
                resourceIdentifier: rootValues?.fileResourceIdentifier as? NSObject
            )
        }

        if let enumerator = manager.enumerator(
            at: rootURL,
            includingPropertiesForKeys: Array(keys),
            options: [.skipsPackageDescendants]
        ) {
            for case let item as URL in enumerator {
                let name = item.lastPathComponent
                let isSettingsFile = (name == ".settings.json")
                if name.hasPrefix(".") && !isSettingsFile {
                    enumerator.skipDescendants()
                    continue
                }
                guard let values = try? item.resourceValues(forKeys: keys) else { continue }
                if values.isSymbolicLink == true {
                    enumerator.skipDescendants()
                    continue
                }
                let path = item.standardizedFileURL.path
                if values.isDirectory == true {
                    if isSettingsFile {
                        enumerator.skipDescendants()
                        continue
                    }
                    directories.append(path)
                    directorySet.insert(path)
                    entries[path] = EntrySignature(
                        isDirectory: true,
                        modificationTime: nil,
                        fileSize: nil,
                        resourceIdentifier: values.fileResourceIdentifier as? NSObject
                    )
                } else if values.isRegularFile == true {
                    if path.lowercased().hasSuffix(".md") {
                        markdownFiles.append(path)
                    } else {
                        otherFiles.append(path)
                    }
                    entries[path] = EntrySignature(
                        isDirectory: false,
                        modificationTime: values.contentModificationDate?.timeIntervalSinceReferenceDate,
                        fileSize: values.fileSize,
                        resourceIdentifier: values.fileResourceIdentifier as? NSObject
                    )
                }
            }
        }

        var selected = Set<String>()
        for dir in directories {
            guard selected.count < maxWatchedDescriptors else { break }
            selected.insert(dir)
        }
        for file in markdownFiles {
            guard selected.count < maxWatchedDescriptors else { break }
            selected.insert(file)
        }
        for file in otherFiles {
            guard selected.count < maxWatchedDescriptors else { break }
            selected.insert(file)
        }
        return ScanResult(
            snapshot: FolderSnapshot(entries: entries, directories: directorySet),
            watchPaths: selected
        )
    }

    private func makeSource(for path: String) -> DispatchSourceFileSystemObject? {
        let fd = open(path, O_EVTONLY)
        guard fd >= 0 else { return nil }
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .rename, .delete, .extend, .attrib],
            queue: queue
        )
        source.setEventHandler { [weak self, weak source] in
            guard let self else { return }
            if let source, !source.data.intersection([.delete, .rename]).isEmpty {
                if self.sources[path] === source {
                    self.sources.removeValue(forKey: path)
                }
                source.cancel()
            }
            self.scheduleChange()
        }
        source.setCancelHandler {
            close(fd)
        }
        source.resume()
        return source
    }

    private func scheduleChange() {
        guard !isStopped else { return }
        debounceWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.isStopped else { return }
            self.debounceWorkItem = nil
            let scan = self.scanFolder()
            let changed = scan.snapshot != self.lastSnapshot
            self.lastSnapshot = scan.snapshot
            self.syncWatchers(desiredPaths: scan.watchPaths)
            if changed {
                self.notifyChange()
            }
        }
        debounceWorkItem = work
        queue.asyncAfter(deadline: .now() + debounceInterval, execute: work)
    }

    private func notifyChange() {
        let callback = onChange
        Task { @MainActor in
            callback()
        }
    }
}
