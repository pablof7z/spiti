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

/// Watches a Markdown workspace folder (root, non-hidden subdirectories, and `.md` files)
/// for external edits and debounces bursts before invoking `onChange` on the main actor.
final class FolderWatcher: @unchecked Sendable {
    private let rootURL: URL
    private let debounceInterval: TimeInterval
    private let onChange: @MainActor @Sendable () -> Void
    private let queue = DispatchQueue(label: "spiti.folder-watcher", qos: .utility)
    private let maxWatchedDescriptors = 256

    private var sources: [String: DispatchSourceFileSystemObject] = [:]
    private var debounceWorkItem: DispatchWorkItem?
    private var isStopped = false

    init(
        rootURL: URL,
        debounceInterval: TimeInterval = 0.15,
        onChange: @escaping @MainActor @Sendable () -> Void
    ) {
        self.rootURL = rootURL.standardizedFileURL
        self.debounceInterval = debounceInterval
        self.onChange = onChange
    }

    deinit {
        debounceWorkItem?.cancel()
        for source in sources.values {
            source.cancel()
        }
        sources.removeAll()
    }

    func start() {
        queue.async { [weak self] in
            guard let self, !self.isStopped else { return }
            self.syncWatchers()
        }
    }

    func stop() {
        queue.async { [weak self] in
            guard let self else { return }
            self.isStopped = true
            self.debounceWorkItem?.cancel()
            self.debounceWorkItem = nil
            for source in self.sources.values {
                source.cancel()
            }
            self.sources.removeAll()
        }
    }

    private func syncWatchers() {
        guard !isStopped else { return }
        let desiredPaths = collectWatchPaths()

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

    private func collectWatchPaths() -> Set<String> {
        let manager = FileManager.default
        var directories: [String] = []
        var markdownFiles: [String] = []

        if manager.fileExists(atPath: rootURL.path) {
            directories.append(rootURL.path)
        }

        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey]
        if let enumerator = manager.enumerator(
            at: rootURL,
            includingPropertiesForKeys: Array(keys),
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) {
            for case let item as URL in enumerator {
                guard let values = try? item.resourceValues(forKeys: keys) else { continue }
                if values.isSymbolicLink == true {
                    enumerator.skipDescendants()
                    continue
                }
                let path = item.standardizedFileURL.path
                if values.isDirectory == true {
                    directories.append(path)
                } else if values.isRegularFile == true, item.pathExtension.lowercased() == "md" {
                    markdownFiles.append(path)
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
        return selected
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
            self.syncWatchers()
            let callback = self.onChange
            Task { @MainActor in
                callback()
            }
        }
        debounceWorkItem = work
        queue.asyncAfter(deadline: .now() + debounceInterval, execute: work)
    }
}
