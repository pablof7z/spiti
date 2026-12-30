import Combine
import Foundation
#if canImport(Darwin)
import Darwin
#endif

struct DaemonHookError: Decodable, Equatable, Identifiable, Sendable {
    let hook: String
    let path: String
    let exitCode: Int?
    let error: String
    let timestampMs: Int64

    var id: String { hook }

    enum CodingKeys: String, CodingKey {
        case hook
        case path
        case exitCode = "exit_code"
        case error
        case timestampMs = "timestamp_ms"
    }

    var detailLine: String {
        let exitPart = exitCode.map { " (exit \($0))" } ?? ""
        if path.isEmpty {
            return "\(hook)\(exitPart): \(error)"
        }
        return "\(path)\(exitPart): \(error)"
    }
}

enum DaemonHookErrorReader {
    static let overridePathEnvKey = "SPITI_HOOK_ERRORS_PATH"

    static func defaultFileURL() -> URL? {
        if let override = ProcessInfo.processInfo.environment[overridePathEnvKey],
           !override.isEmpty {
            return URL(fileURLWithPath: override)
        }
        #if DEBUG && targetEnvironment(macCatalyst)
        if SpitiReviewFixtures.reviewStorageDirectory() != nil {
            return nil
        }
        #endif
        guard !ProcessInfo.isBenchmarkIsolated, let home = realUserHomeDirectoryURL() else {
            return nil
        }
        return home
            .appendingPathComponent(".spiti", isDirectory: true)
            .appendingPathComponent("daemon", isDirectory: true)
            .appendingPathComponent("hook-errors.json", isDirectory: false)
    }

    static func realUserHomeDirectoryURL() -> URL? {
        #if canImport(Darwin)
        if let pw = getpwuid(getuid()), let dir = pw.pointee.pw_dir {
            let path = String(cString: dir)
            if !path.isEmpty {
                return URL(fileURLWithPath: path, isDirectory: true)
            }
        }
        #endif
        return URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
    }

    static func load(from url: URL) -> [DaemonHookError] {
        guard let data = try? Data(contentsOf: url), !data.isEmpty else {
            return []
        }
        guard let map = try? JSONDecoder().decode([String: DaemonHookError].self, from: data) else {
            return []
        }
        return map.values.sorted { lhs, rhs in
            if lhs.timestampMs != rhs.timestampMs {
                return lhs.timestampMs > rhs.timestampMs
            }
            return lhs.hook < rhs.hook
        }
    }
}

@MainActor
final class MacHookErrorMonitor: ObservableObject {
    @Published private(set) var visibleErrors: [DaemonHookError] = []

    private let fileURL: URL?
    private var dismissedTimestamps: [String: Int64] = [:]
    private var isStarted = false
    private var directoryWatcher: DispatchSourceFileSystemObject?
    private var watchedDirectoryPath: String?
    private var fileWatcher: DispatchSourceFileSystemObject?

    init(fileURL: URL? = DaemonHookErrorReader.defaultFileURL()) {
        self.fileURL = fileURL
    }

    deinit {
        directoryWatcher?.cancel()
        directoryWatcher = nil
        fileWatcher?.cancel()
        fileWatcher = nil
    }

    func start() {
        isStarted = true
        rearmWatchers()
        refresh()
    }

    func stop() {
        isStarted = false
        cancelWatchers()
    }

    private func cancelWatchers() {
        directoryWatcher?.cancel()
        directoryWatcher = nil
        watchedDirectoryPath = nil
        fileWatcher?.cancel()
        fileWatcher = nil
    }

    private func rearmWatchers() {
        #if canImport(Darwin)
        guard isStarted, let fileURL else { return }
        let targetDir = fileURL.deletingLastPathComponent().standardizedFileURL
        let watchDir = nearestExistingDirectory(for: targetDir)

        if watchedDirectoryPath != watchDir?.path || directoryWatcher == nil {
            directoryWatcher?.cancel()
            directoryWatcher = nil
            watchedDirectoryPath = nil
            if let watchDir {
                let fd = open(watchDir.path, O_EVTONLY)
                if fd >= 0 {
                    let source = DispatchSource.makeFileSystemObjectSource(
                        fileDescriptor: fd,
                        eventMask: [.write, .rename, .delete, .extend, .attrib, .revoke],
                        queue: DispatchQueue.global(qos: .utility)
                    )
                    source.setEventHandler { [weak self, weak source] in
                        let flags = source?.data ?? []
                        Task { @MainActor [weak self] in
                            guard let self, self.isStarted else { return }
                            if flags.contains(.delete) || flags.contains(.rename) || flags.contains(.revoke) {
                                self.directoryWatcher?.cancel()
                                self.directoryWatcher = nil
                                self.watchedDirectoryPath = nil
                            }
                            self.rearmWatchers()
                            self.refresh()
                        }
                    }
                    source.setCancelHandler {
                        close(fd)
                    }
                    directoryWatcher = source
                    watchedDirectoryPath = watchDir.path
                    source.resume()
                }
            }
        }

        // Also watch the file itself when present so in-place (non-atomic) overwrites fire immediately.
        if fileWatcher == nil, FileManager.default.fileExists(atPath: fileURL.path) {
            let fd = open(fileURL.path, O_EVTONLY)
            if fd >= 0 {
                let source = DispatchSource.makeFileSystemObjectSource(
                    fileDescriptor: fd,
                    eventMask: [.write, .rename, .delete, .extend, .attrib, .revoke],
                    queue: DispatchQueue.global(qos: .utility)
                )
                source.setEventHandler { [weak self, weak source] in
                    let flags = source?.data ?? []
                    Task { @MainActor [weak self] in
                        guard let self, self.isStarted else { return }
                        if flags.contains(.delete) || flags.contains(.rename) || flags.contains(.revoke) {
                            self.fileWatcher?.cancel()
                            self.fileWatcher = nil
                        }
                        self.rearmWatchers()
                        self.refresh()
                    }
                }
                source.setCancelHandler {
                    close(fd)
                }
                fileWatcher = source
                source.resume()
            }
        }
        #endif
    }

    private func nearestExistingDirectory(for directoryURL: URL) -> URL? {
        var current = directoryURL.standardizedFileURL
        while true {
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: current.path, isDirectory: &isDir), isDir.boolValue {
                return current
            }
            let parent = current.deletingLastPathComponent().standardizedFileURL
            if parent.path == current.path {
                return nil
            }
            current = parent
        }
    }

    func refresh() {
        guard let fileURL else {
            visibleErrors = []
            return
        }
        let active = DaemonHookErrorReader.load(from: fileURL)
        let activeHooks = Set(active.map(\.hook))
        dismissedTimestamps = dismissedTimestamps.filter { activeHooks.contains($0.key) }

        let nextVisible = active.filter { entry in
            guard let dismissedAt = dismissedTimestamps[entry.hook] else {
                return true
            }
            return entry.timestampMs > dismissedAt
        }
        if visibleErrors != nextVisible {
            visibleErrors = nextVisible
        }
    }

    func dismissAll() {
        for entry in visibleErrors {
            dismissedTimestamps[entry.hook] = entry.timestampMs
        }
        visibleErrors = []
    }
}
