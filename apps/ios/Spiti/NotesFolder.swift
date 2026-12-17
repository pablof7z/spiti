import Darwin
import Foundation
#if targetEnvironment(macCatalyst)
import CoreServices
#endif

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

/// Watches a Markdown workspace folder for external edits.
/// - On Mac Catalyst: uses kernel-backed recursive `FSEventStream` (0 FDs, O(changed paths), zero periodic polling).
/// - On iOS: uses a capped kqueue descriptor set backed by a post-completion adaptive-backoff metadata poll.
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
    private let rootPathPrefix: String
    private let debounceInterval: TimeInterval
    private let pollInterval: TimeInterval
    private let onChange: @MainActor @Sendable () -> Void
    private let queue = DispatchQueue(label: "spiti.folder-watcher", qos: .utility)
    private let maxWatchedDescriptors = 32

    private var sources: [String: DispatchSourceFileSystemObject] = [:]
    private var pollWorkItem: DispatchWorkItem?
    private var lastSnapshot: FolderSnapshot?
    private var debounceWorkItem: DispatchWorkItem?
    private var isStopped = false
    private var isPaused = false

    #if targetEnvironment(macCatalyst)
    private var eventStream: FSEventStreamRef?
    private var pendingEventPaths = Set<String>()
    private var pendingFullRescan = false
    #endif

    private static let statKeys: Set<URLResourceKey> = [
        .isDirectoryKey,
        .isRegularFileKey,
        .isSymbolicLinkKey,
        .contentModificationDateKey,
        .fileSizeKey,
        .fileResourceIdentifierKey,
    ]

    init(
        rootURL: URL,
        debounceInterval: TimeInterval = 0.15,
        pollInterval: TimeInterval = 3.0,
        onChange: @escaping @MainActor @Sendable () -> Void
    ) {
        let resolvedPath: String = {
            if let cStr = realpath(rootURL.path, nil) {
                defer { free(cStr) }
                return String(cString: cStr)
            }
            return rootURL.standardizedFileURL.path
        }()
        self.rootURL = URL(fileURLWithPath: resolvedPath, isDirectory: true)
        self.rootPathPrefix = resolvedPath.hasSuffix("/") ? resolvedPath : (resolvedPath + "/")
        self.debounceInterval = debounceInterval
        self.pollInterval = pollInterval
        self.onChange = onChange
    }

    deinit {
        debounceWorkItem?.cancel()
        pollWorkItem?.cancel()
        #if targetEnvironment(macCatalyst)
        if let stream = eventStream {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            eventStream = nil
        }
        #endif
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
            #if targetEnvironment(macCatalyst)
            self.startFSEventStream()
            #else
            self.syncWatchers(desiredPaths: scan.watchPaths)
            self.scheduleNextPoll(delay: self.pollInterval)
            #endif
        }
    }

    func setPaused(_ paused: Bool) {
        queue.async { [weak self] in
            guard let self, !self.isStopped else { return }
            self.isPaused = paused
            #if targetEnvironment(macCatalyst)
            // Idle FSEventStream uses 0% CPU (kernel push); keep watching for external edits.
            _ = paused
            #else
            if paused {
                self.pollWorkItem?.cancel()
                self.pollWorkItem = nil
            } else if self.pollWorkItem == nil {
                self.scheduleNextPoll(delay: self.pollInterval)
            }
            #endif
        }
    }

    func stop() {
        queue.async { [weak self] in
            guard let self else { return }
            self.isStopped = true
            self.debounceWorkItem?.cancel()
            self.debounceWorkItem = nil
            self.pollWorkItem?.cancel()
            self.pollWorkItem = nil
            #if targetEnvironment(macCatalyst)
            self.stopFSEventStream()
            #endif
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
        let fullPath = fileURL.path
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

    /// Returns true if a path inside `rootURL` should be ignored (hidden dotfiles/dotdirs except `.settings.json`).
    private func isIgnoredPath(_ fullPath: String) -> Bool {
        guard fullPath != rootURL.path else { return false }
        let relative: Substring
        if fullPath.hasPrefix(rootPathPrefix) {
            relative = fullPath.dropFirst(rootPathPrefix.count)
        } else {
            return true
        }
        for component in relative.split(separator: "/") {
            if component.hasPrefix(".") && component != ".settings.json" {
                return true
            }
        }
        return false
    }

    #if targetEnvironment(macCatalyst)
    private func startFSEventStream() {
        guard eventStream == nil, !isStopped else { return }
        var context = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passUnretained(self).toOpaque(),
            retain: nil,
            release: nil,
            copyDescription: nil
        )
        let callback: FSEventStreamCallback = { _, info, numEvents, eventPathsPointer, eventFlagsPointer, _ in
            guard let info else { return }
            let watcher = Unmanaged<FolderWatcher>.fromOpaque(info).takeUnretainedValue()
            guard !watcher.isStopped else { return }
            let paths = Unmanaged<CFArray>.fromOpaque(eventPathsPointer).takeUnretainedValue() as? [String] ?? []
            let count = min(numEvents, paths.count)
            let flagsBuffer = UnsafeBufferPointer(start: eventFlagsPointer, count: count)
            watcher.handleFSEvents(paths: Array(paths.prefix(count)), flags: Array(flagsBuffer))
        }
        let flags = FSEventStreamCreateFlags(
            kFSEventStreamCreateFlagFileEvents
                | kFSEventStreamCreateFlagUseCFTypes
                | kFSEventStreamCreateFlagNoDefer
        )
        let latency = min(max(debounceInterval * 0.5, 0.02), 0.15)
        guard let stream = FSEventStreamCreate(
            kCFAllocatorDefault,
            callback,
            &context,
            [rootURL.path] as CFArray,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            latency,
            flags
        ) else {
            // Fallback to adaptive poll if stream creation ever fails.
            scheduleNextPoll(delay: pollInterval)
            return
        }
        FSEventStreamSetDispatchQueue(stream, queue)
        if FSEventStreamStart(stream) {
            eventStream = stream
        } else {
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            scheduleNextPoll(delay: pollInterval)
        }
    }

    private func stopFSEventStream() {
        guard let stream = eventStream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        eventStream = nil
    }

    private func handleFSEvents(paths: [String], flags: [FSEventStreamEventFlags]) {
        guard !isStopped else { return }
        let rescanMask = FSEventStreamEventFlags(
            kFSEventStreamEventFlagMustScanSubDirs
                | kFSEventStreamEventFlagRootChanged
                | kFSEventStreamEventFlagMount
                | kFSEventStreamEventFlagUnmount
        )
        var anyRelevant = false
        for (path, flag) in zip(paths, flags) {
            if (flag & rescanMask) != 0 {
                pendingFullRescan = true
                anyRelevant = true
                continue
            }
            var normalized = path
            while normalized.count > 1 && normalized.hasSuffix("/") {
                normalized.removeLast()
            }
            if isIgnoredPath(normalized) {
                continue
            }
            pendingEventPaths.insert(normalized)
            anyRelevant = true
        }
        guard anyRelevant else { return }

        debounceWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.isStopped else { return }
            self.debounceWorkItem = nil
            let fullRescan = self.pendingFullRescan
            let changedPaths = self.pendingEventPaths
            self.pendingFullRescan = false
            self.pendingEventPaths.removeAll(keepingCapacity: true)

            if fullRescan || self.lastSnapshot == nil {
                let scan = self.scanFolder()
                let changed = scan.snapshot != self.lastSnapshot
                self.lastSnapshot = scan.snapshot
                if changed {
                    self.notifyChange()
                }
                return
            }

            if self.applyIncrementalStat(paths: changedPaths) {
                self.notifyChange()
            }
        }
        debounceWorkItem = work
        queue.asyncAfter(deadline: .now() + debounceInterval, execute: work)
    }

    /// Stats ONLY the paths reported by FSEvents and updates `lastSnapshot` in O(changed paths).
    /// Returns true iff any tracked entry actually changed compared to `lastSnapshot`.
    private func applyIncrementalStat(paths: Set<String>) -> Bool {
        guard let current = lastSnapshot else { return true }
        var entries = current.entries
        var directories = current.directories
        var changed = false
        let manager = FileManager.default

        for path in paths {
            let url = URL(fileURLWithPath: path)
            if !manager.fileExists(atPath: path) {
                if entries.removeValue(forKey: path) != nil {
                    changed = true
                }
                if directories.remove(path) != nil {
                    // Also drop cached descendants of a deleted/moved directory.
                    let prefix = path.hasSuffix("/") ? path : (path + "/")
                    for key in entries.keys where key.hasPrefix(prefix) {
                        entries.removeValue(forKey: key)
                    }
                    for dir in directories where dir.hasPrefix(prefix) {
                        directories.remove(dir)
                    }
                    changed = true
                }
                continue
            }

            guard let values = try? url.resourceValues(forKeys: Self.statKeys),
                  values.isSymbolicLink != true else {
                continue
            }

            if values.isDirectory == true {
                let sig = EntrySignature(
                    isDirectory: true,
                    modificationTime: nil,
                    fileSize: nil,
                    resourceIdentifier: values.fileResourceIdentifier as? NSObject
                )
                if entries[path] != sig {
                    entries[path] = sig
                    directories.insert(path)
                    changed = true
                }
            } else if values.isRegularFile == true {
                let sig = EntrySignature(
                    isDirectory: false,
                    modificationTime: values.contentModificationDate?.timeIntervalSinceReferenceDate,
                    fileSize: values.fileSize,
                    resourceIdentifier: values.fileResourceIdentifier as? NSObject
                )
                if entries[path] != sig {
                    entries[path] = sig
                    changed = true
                }
            }
        }

        if changed {
            lastSnapshot = FolderSnapshot(entries: entries, directories: directories)
        }
        return changed
    }
    #endif

    /// One-shot post-completion adaptive timer so slow scans can never pile up at 100% CPU.
    private func scheduleNextPoll(delay: TimeInterval) {
        guard !isStopped, !isPaused, pollInterval > 0 else { return }
        pollWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.isStopped, !self.isPaused else { return }
            self.pollWorkItem = nil
            let start = CFAbsoluteTimeGetCurrent()
            self.pollForChanges()
            let elapsed = CFAbsoluteTimeGetCurrent() - start
            let nextDelay = max(self.pollInterval, elapsed * 4.0)
            self.scheduleNextPoll(delay: nextDelay)
        }
        pollWorkItem = work
        queue.asyncAfter(deadline: .now() + delay, execute: work)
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

        let keys = Self.statKeys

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
                // rootURL is already standardized, so item.path avoids per-entry standardizedFileURL syscalls.
                let path = item.path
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
