import Foundation

enum NotesFolderError: LocalizedError {
    case unavailable, unsavedDraft, changedOnDisk

    var errorDescription: String? {
        switch self {
        case .unavailable: "Couldn’t open this folder. Choose a folder you can edit."
        case .unsavedDraft: "Retry saving your unsaved note before switching folders."
        case .changedOnDisk: "This file changed outside Spiti+."
        }
    }
}

/// Keeps the system's access grant for as long as this folder is open.
final class NotesFolder {
    let url: URL
    private let hasSecurityAccess: Bool
    private var fileURLs: [String: URL] = [:]
    private let manager = FileManager.default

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

    struct ReadResult {
        let files: [String: String]
        let modifiedAt: [String: Date]
    }

    func read() throws -> [String: String] {
        try readWithMetadata().files
    }

    func readWithMetadata() throws -> ReadResult {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .contentModificationDateKey]
        let entries: [String: (url: URL, modifiedAt: Date)] = try coordinatedRead(url) { root in
            guard try root.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true,
                  manager.isWritableFile(atPath: root.path) else { throw NotesFolderError.unavailable }
            var enumerationError: Error?
            guard let enumerator = manager.enumerator(
                at: root,
                includingPropertiesForKeys: Array(keys),
                options: [.skipsHiddenFiles, .skipsPackageDescendants],
                errorHandler: { _, error in
                    enumerationError = error
                    return false
                }
            ) else { throw NotesFolderError.unavailable }

            let prefix = root.path.hasSuffix("/") ? root.path : root.path + "/"
            var files: [String: (URL, Date)] = [:]
            for case let file as URL in enumerator {
                let resources = try file.resourceValues(forKeys: keys)
                if resources.isSymbolicLink == true {
                    enumerator.skipDescendants()
                    continue
                }
                guard resources.isRegularFile == true, file.pathExtension.lowercased() == "md",
                      file.path.hasPrefix(prefix),
                      let path = WorkspacePath.normalize(String(file.path.dropFirst(prefix.count)))
                else { continue }
                files[path] = (file, resources.contentModificationDate ?? .distantPast)
            }
            if let enumerationError { throw enumerationError }
            return files
        }
        var markdown: [String: String] = [:]
        var modifiedAt: [String: Date] = [:]
        var urls: [String: URL] = [:]
        for (path, entry) in entries {
            markdown[path] = try coordinatedRead(entry.url) { readable in
                try validatePath(readable)
                return try String(contentsOf: readable, encoding: .utf8)
            }
            modifiedAt[path] = entry.modifiedAt
            urls[path] = entry.url
        }
        fileURLs = urls
        return ReadResult(files: markdown, modifiedAt: modifiedAt)
    }

    func readAsset(at path: String) throws -> Data? {
        guard let normalized = WorkspacePath.normalizeAsset(path) else { return nil }
        let target = url.appendingPathComponent(normalized, isDirectory: false)
        try validatePath(target)
        guard manager.fileExists(atPath: target.path) else { return nil }
        return try coordinatedRead(target) { readable in
            try validatePath(readable)
            return try Data(contentsOf: readable)
        }
    }

    func writeAsset(_ data: Data, to path: String) throws {
        guard let normalized = WorkspacePath.normalizeAsset(path) else { throw NotesFolderError.unavailable }
        let destination = url.appendingPathComponent(normalized, isDirectory: false)
        try validatePath(destination)
        let parent = destination.deletingLastPathComponent()
        if !manager.fileExists(atPath: parent.path) {
            try manager.createDirectory(at: parent, withIntermediateDirectories: true)
        }
        var coordinationError: NSError?
        var result: Result<Void, Error>?
        NSFileCoordinator().coordinate(writingItemAt: destination, options: .forReplacing,
                                       error: &coordinationError) { writable in
            result = Result {
                try self.validatePath(writable)
                try data.write(to: writable, options: .atomic)
            }
        }
        if let coordinationError { throw coordinationError }
        guard let result else { throw NotesFolderError.unavailable }
        try result.get()
    }

    func write(_ text: String, to path: String, replacing previous: String?) throws {
        let destination = fileURLs[path] ?? url.appendingPathComponent(path, isDirectory: false)
        try validatePath(destination)
        let parent = destination.deletingLastPathComponent()
        if !manager.fileExists(atPath: parent.path) {
            try manager.createDirectory(at: parent, withIntermediateDirectories: true)
        }
        var coordinationError: NSError?
        var result: Result<Void, Error>?
        NSFileCoordinator().coordinate(writingItemAt: destination, options: .forReplacing,
                                       error: &coordinationError) { writable in
            result = Result {
                try self.validatePath(writable)
                if self.manager.fileExists(atPath: writable.path) {
                    let current = try String(contentsOf: writable, encoding: .utf8)
                    if current == text { return }
                    guard current == previous else { throw NotesFolderError.changedOnDisk }
                } else if previous != nil {
                    throw NotesFolderError.changedOnDisk
                }
                try Data(text.utf8).write(to: writable, options: .atomic)
            }
        }
        if let coordinationError { throw coordinationError }
        guard let result else { throw NotesFolderError.unavailable }
        try result.get()
        fileURLs[path] = destination
    }

    func delete(_ path: String) throws {
        let target = fileURLs[path] ?? url.appendingPathComponent(path, isDirectory: false)
        try validatePath(target)
        var coordinationError: NSError?
        var result: Result<Void, Error>?
        NSFileCoordinator().coordinate(writingItemAt: target, options: .forDeleting,
                                       error: &coordinationError) { deletable in
            result = Result {
                try self.validatePath(deletable)
                if self.manager.fileExists(atPath: deletable.path) {
                    try self.manager.removeItem(at: deletable)
                }
            }
        }
        if let coordinationError { throw coordinationError }
        guard let result else { throw NotesFolderError.unavailable }
        try result.get()
        fileURLs.removeValue(forKey: path)
    }

    func moveToTrash(_ path: String, matching markdown: String) throws {
        let target = fileURLs[path] ?? url.appendingPathComponent(path, isDirectory: false)
        let recovery = url.appendingPathComponent(".spiti-trash/\(UUID().uuidString)/\(path)")
        try validatePath(target)
        try validatePath(recovery)

        var coordinationError: NSError?
        var result: Result<Void, Error>?
        NSFileCoordinator().coordinate(writingItemAt: target, options: .forMoving,
                                       error: &coordinationError) { movable in
            result = Result {
                try self.validatePath(movable)
                guard try String(contentsOf: movable, encoding: .utf8) == markdown else {
                    throw NotesFolderError.changedOnDisk
                }
                try self.manager.createDirectory(at: recovery.deletingLastPathComponent(), withIntermediateDirectories: true)
                try self.manager.moveItem(at: movable, to: recovery)
            }
        }
        if let coordinationError { throw coordinationError }
        guard let result else { throw NotesFolderError.unavailable }
        try result.get()
        fileURLs.removeValue(forKey: path)
    }

    private func validatePath(_ file: URL) throws {
        let root = url.standardizedFileURL.path
        var item = file.standardizedFileURL
        guard try url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true,
              item.path.hasPrefix(root == "/" ? root : root + "/")
        else { throw NotesFolderError.unavailable }
        while item.path != root {
            if (try? item.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true {
                throw NotesFolderError.unavailable
            }
            item.deleteLastPathComponent()
        }
    }

    private func coordinatedRead<Value>(_ url: URL, _ read: (URL) throws -> Value) throws -> Value {
        var coordinationError: NSError?
        var result: Result<Value, Error>?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordinationError) {
            readable in result = Result { try read(readable) }
        }
        if let coordinationError { throw coordinationError }
        guard let result else { throw NotesFolderError.unavailable }
        return try result.get()
    }
}
