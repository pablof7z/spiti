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

struct HookEnablementState: Equatable, Sendable {
    let globalEnabled: Bool
    let disabledHookIDs: Set<String>

    static let allEnabled = HookEnablementState(globalEnabled: true, disabledHookIDs: [])

    func isEnabled(hookID: String) -> Bool {
        globalEnabled && !disabledHookIDs.contains(hookID)
    }
}

private struct DaemonHookToggleEntry: Decodable {
    let id: String
    let enabled: Bool?
}

private struct DaemonHookConfigSummary: Decodable {
    let hooksEnabled: Bool?
    let hooks: [DaemonHookToggleEntry]?

    enum CodingKeys: String, CodingKey {
        case hooksEnabled = "hooks_enabled"
        case hooks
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

    static func loadEnablement(in directoryURL: URL) -> HookEnablementState {
        var globalEnabled = true
        var disabledHookIDs: Set<String> = []

        let configURL = directoryURL.appendingPathComponent("config.json", isDirectory: false)
        if let data = try? Data(contentsOf: configURL),
           !data.isEmpty,
           let config = try? JSONDecoder().decode(DaemonHookConfigSummary.self, from: data) {
            if let flag = config.hooksEnabled {
                globalEnabled = flag
            }
            for hook in config.hooks ?? [] where hook.enabled == false {
                disabledHookIDs.insert(hook.id)
            }
        }

        let hooksURL = directoryURL.appendingPathComponent("hooks.json", isDirectory: false)
        if let data = try? Data(contentsOf: hooksURL),
           !data.isEmpty,
           let hooks = try? JSONDecoder().decode([DaemonHookToggleEntry].self, from: data) {
            for hook in hooks where hook.enabled == false {
                disabledHookIDs.insert(hook.id)
            }
        }

        return HookEnablementState(
            globalEnabled: globalEnabled,
            disabledHookIDs: disabledHookIDs
        )
    }
}

@MainActor
final class MacHookErrorMonitor: ObservableObject {
    static let defaultDismissedKey = "spiti.macHookErrors.dismissedTimestamps"

    @Published private(set) var visibleErrors: [DaemonHookError] = []

    private let fileURL: URL?
    private let defaults: UserDefaults?
    private let defaultsKey: String
    private var dismissedTimestamps: [String: Int64]
    private var isStarted = false
    private var directoryWatcher: DispatchSourceFileSystemObject?
    private var watchedDirectoryPath: String?
    private var fileWatchers: [String: DispatchSourceFileSystemObject] = [:]

    init(
        fileURL: URL? = DaemonHookErrorReader.defaultFileURL(),
        defaults: UserDefaults? = .standard,
        defaultsKey: String = MacHookErrorMonitor.defaultDismissedKey
    ) {
        self.fileURL = fileURL
        self.defaults = defaults
        self.defaultsKey = defaultsKey
        self.dismissedTimestamps = Self.loadDismissedTimestamps(from: defaults, key: defaultsKey)
    }

    deinit {
        directoryWatcher?.cancel()
        directoryWatcher = nil
        for watcher in fileWatchers.values {
            watcher.cancel()
        }
        fileWatchers.removeAll()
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
        for watcher in fileWatchers.values {
            watcher.cancel()
        }
        fileWatchers.removeAll()
    }

    private func watchedFileURLs(for fileURL: URL) -> [URL] {
        let dir = fileURL.deletingLastPathComponent().standardizedFileURL
        return [
            fileURL.standardizedFileURL,
            dir.appendingPathComponent("config.json", isDirectory: false),
            dir.appendingPathComponent("hooks.json", isDirectory: false)
        ]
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

        // Also watch hook-errors.json, config.json, and hooks.json directly so
        // in-place (non-atomic) overwrites fire immediately.
        for watchedURL in watchedFileURLs(for: fileURL) {
            let path = watchedURL.path
            if !FileManager.default.fileExists(atPath: path) {
                if let existing = fileWatchers.removeValue(forKey: path) {
                    existing.cancel()
                }
                continue
            }
            guard fileWatchers[path] == nil else { continue }
            let fd = open(path, O_EVTONLY)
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
                            if let watcher = self.fileWatchers.removeValue(forKey: path) {
                                watcher.cancel()
                            }
                        }
                        self.rearmWatchers()
                        self.refresh()
                    }
                }
                source.setCancelHandler {
                    close(fd)
                }
                fileWatchers[path] = source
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
        let rawActive = DaemonHookErrorReader.load(from: fileURL)
        let activeHooks = Set(rawActive.map(\.hook))
        let prunedDismissals = dismissedTimestamps.filter { activeHooks.contains($0.key) }
        if prunedDismissals != dismissedTimestamps {
            dismissedTimestamps = prunedDismissals
            saveDismissedTimestamps()
        }

        let enablement = DaemonHookErrorReader.loadEnablement(
            in: fileURL.deletingLastPathComponent()
        )
        let nextVisible: [DaemonHookError]
        if !enablement.globalEnabled {
            nextVisible = []
        } else {
            nextVisible = rawActive.filter { entry in
                guard enablement.isEnabled(hookID: entry.hook) else {
                    return false
                }
                guard let dismissedAt = dismissedTimestamps[entry.hook] else {
                    return true
                }
                return entry.timestampMs > dismissedAt
            }
        }
        if visibleErrors != nextVisible {
            visibleErrors = nextVisible
        }
    }

    func dismissAll() {
        for entry in visibleErrors {
            dismissedTimestamps[entry.hook] = entry.timestampMs
        }
        saveDismissedTimestamps()
        visibleErrors = []
    }

    private static func loadDismissedTimestamps(
        from defaults: UserDefaults?,
        key: String
    ) -> [String: Int64] {
        guard let raw = defaults?.dictionary(forKey: key) else {
            return [:]
        }
        var result: [String: Int64] = [:]
        for (hook, value) in raw {
            if let num = value as? NSNumber {
                result[hook] = num.int64Value
            }
        }
        return result
    }

    private func saveDismissedTimestamps() {
        guard let defaults else { return }
        if dismissedTimestamps.isEmpty {
            defaults.removeObject(forKey: defaultsKey)
        } else {
            let boxed = dismissedTimestamps.mapValues { NSNumber(value: $0) }
            defaults.set(boxed, forKey: defaultsKey)
        }
    }
}
