import Darwin
import Foundation
import os
#if canImport(UIKit)
import UIKit
#endif

/// Opt-in, low-overhead main-thread hitch detector.
///
/// Disabled by default (`isEnabled == false`). When disabled, no timer or background
/// queue work is scheduled. When enabled, a `.utility` timer pings the main runloop
/// periodically; if a ping stays pending past `thresholdMs`, the watchdog briefly
/// suspends the main thread (microseconds), walks its ARM64 frame-pointer stack
/// within validated stack bounds, resumes it immediately, and writes a symbolicated
/// hitch report to `Library/Logs/SpitiHitches/`.
final class MainThreadHitchWatchdog: @unchecked Sendable {
    static let shared = MainThreadHitchWatchdog()

    static let enabledDefaultsKey = "spiti.diagnostics.hitchWatchdogEnabled"
    static let monitoredSecondsKeyPrefix = "spiti.diagnostics.monitoredSeconds."
    static let historyFileName = "performance-history.json"
    static let historyPersistThrottleNs: UInt64 = 30_000_000_000
    static let defaultThresholdMs: Int = 150
    static let defaultPollIntervalMs: Int = 75
    static let defaultCooldownSeconds: TimeInterval = 5.0
    static let maxRetainedReports: Int = 50
    static let maxBreadcrumbs: Int = 16

    struct HitchBreadcrumb: Codable, Equatable, Hashable, Sendable {
        let timestamp: String
        let category: String
        let detail: String
    }

    struct HitchReport: Codable, Equatable, Hashable, Identifiable, Sendable {
        let timestamp: String
        let durationMs: Int
        let thresholdMs: Int
        let appVersion: String
        let buildNumber: String
        let platform: String
        let frames: [String]
        let breadcrumbs: [HitchBreadcrumb]?

        var id: String {
            "\(timestamp)|\(durationMs)|\(buildNumber)|\(frames.first ?? "")"
        }

        init(
            timestamp: String,
            durationMs: Int,
            thresholdMs: Int,
            appVersion: String,
            buildNumber: String,
            platform: String,
            frames: [String],
            breadcrumbs: [HitchBreadcrumb]? = nil
        ) {
            self.timestamp = timestamp
            self.durationMs = durationMs
            self.thresholdMs = thresholdMs
            self.appVersion = appVersion
            self.buildNumber = buildNumber
            self.platform = platform
            self.frames = frames
            self.breadcrumbs = breadcrumbs
        }
    }

    private struct State {
        var isEnabled: Bool = false
        var isSuspendedForBackground: Bool = false
        var pendingPingID: UInt64 = 0
        var pendingPingSentNs: UInt64?
        var capturedForCurrentPing: Bool = false
        var lastCaptureUptimeNs: UInt64 = 0
        var lastTickUptimeNs: UInt64 = 0
        var mainMachThread: mach_port_t = 0
        var mainStackTop: UInt64 = 0
        var mainStackBottom: UInt64 = 0
        var breadcrumbs: [HitchBreadcrumb] = []
        var activeMonitoredSeconds: TimeInterval = 0
        var lastPersistedMonitoredSeconds: TimeInterval = 0
        var lastHistoryFlushedMonitoredSeconds: TimeInterval = 0
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())
    private let historyLock = NSLock()
    private var cachedHistory: PerformanceHistorySnapshot?
    private var lastHistoryDiskWriteUptimeNs: UInt64 = 0
    private var historyDirty: Bool = false
    private let queue = DispatchQueue(label: "app.pfer.spiti.hitch-watchdog", qos: .utility)
    private let thresholdMs: Int
    private let pollIntervalMs: Int
    private let cooldownNs: UInt64
    private let maxReports: Int
    private let reportsDirectoryProvider: () -> URL

    private var preferences: UserDefaults
    private var timer: DispatchSourceTimer?
    private var observers: [NSObjectProtocol] = []

    init(
        preferences: UserDefaults = .standard,
        thresholdMs: Int = MainThreadHitchWatchdog.defaultThresholdMs,
        pollIntervalMs: Int = MainThreadHitchWatchdog.defaultPollIntervalMs,
        cooldownSeconds: TimeInterval = MainThreadHitchWatchdog.defaultCooldownSeconds,
        maxReports: Int = MainThreadHitchWatchdog.maxRetainedReports,
        reportsDirectoryProvider: @escaping () -> URL = MainThreadHitchWatchdog.defaultReportsDirectory
    ) {
        self.preferences = preferences
        self.thresholdMs = max(20, thresholdMs)
        self.pollIntervalMs = max(10, pollIntervalMs)
        self.cooldownNs = UInt64(max(0.1, cooldownSeconds) * 1_000_000_000)
        self.maxReports = max(1, maxReports)
        self.reportsDirectoryProvider = reportsDirectoryProvider
        loadPersistedMonitoredSeconds(from: preferences)
    }

    deinit {
        stopInternal()
    }

    static var currentAppVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }

    static var currentBuildNumber: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0"
    }

    static func monitoredSecondsDefaultsKey(buildNumber: String = currentBuildNumber) -> String {
        "\(monitoredSecondsKeyPrefix)\(buildNumber)"
    }

    static func defaultReportsDirectory() -> URL {
        let library = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first
            ?? URL.temporaryDirectory
        return library
            .appendingPathComponent("Logs", isDirectory: true)
            .appendingPathComponent("SpitiHitches", isDirectory: true)
    }

    var reportsDirectoryURL: URL {
        reportsDirectoryProvider()
    }

    var historyFileURL: URL {
        reportsDirectoryProvider().appendingPathComponent(Self.historyFileName)
    }

    var isEnabled: Bool {
        lock.withLock { $0.isEnabled }
    }

    var activeMonitoredSeconds: TimeInterval {
        lock.withLock { $0.activeMonitoredSeconds }
    }

    var recentBreadcrumbs: [HitchBreadcrumb] {
        lock.withLock { $0.breadcrumbs }
    }

    /// Fast-path no-op when disabled (zero allocation or timestamp formatting).
    func recordBreadcrumb(category: String, detail: @autoclosure () -> String) {
        guard isEnabled else { return }
        let resolvedDetail = detail()
        let timestamp = Self.isoTimestamp()
        lock.withLock { state in
            guard state.isEnabled else { return }
            state.breadcrumbs.append(
                HitchBreadcrumb(timestamp: timestamp, category: category, detail: resolvedDetail)
            )
            if state.breadcrumbs.count > Self.maxBreadcrumbs {
                state.breadcrumbs.removeFirst(state.breadcrumbs.count - Self.maxBreadcrumbs)
            }
        }
    }

    /// Configures the watchdog with the resolved app `UserDefaults` and starts it
    /// only if the user explicitly opted in.
    func configure(preferences: UserDefaults) {
        self.preferences = preferences
        historyLock.lock()
        cachedHistory = nil
        historyDirty = false
        lastHistoryDiskWriteUptimeNs = 0
        historyLock.unlock()
        loadPersistedMonitoredSeconds(from: preferences)
        let optedIn = preferences.bool(forKey: Self.enabledDefaultsKey)
        setEnabled(optedIn, persist: false)
    }

    func setEnabled(_ enabled: Bool, persist: Bool = true) {
        if persist {
            preferences.set(enabled, forKey: Self.enabledDefaultsKey)
        }
        let (changed, secondsToPersist, historyDelta): (Bool, TimeInterval?, TimeInterval) = lock.withLock { state in
            if state.isEnabled == enabled { return (false, nil, 0) }
            state.isEnabled = enabled
            var toPersist: TimeInterval?
            var delta: TimeInterval = 0
            if !enabled {
                state.pendingPingSentNs = nil
                state.capturedForCurrentPing = false
                if state.activeMonitoredSeconds > state.lastPersistedMonitoredSeconds {
                    state.lastPersistedMonitoredSeconds = state.activeMonitoredSeconds
                    toPersist = state.activeMonitoredSeconds
                }
                if state.activeMonitoredSeconds > state.lastHistoryFlushedMonitoredSeconds {
                    delta = state.activeMonitoredSeconds - state.lastHistoryFlushedMonitoredSeconds
                    state.lastHistoryFlushedMonitoredSeconds = state.activeMonitoredSeconds
                }
            }
            return (true, toPersist, delta)
        }
        persistMonitoredSecondsIfNeeded(secondsToPersist)
        if !enabled {
            recordHistoryMonitoredSeconds(historyDelta, forcePersist: true)
        }
        guard changed else { return }
        if enabled {
            startInternal()
        } else {
            stopInternal()
        }
    }

    func reportFiles() -> [URL] {
        let dir = reportsDirectoryProvider()
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }
        return urls
            .filter { $0.pathExtension == "json" && $0.lastPathComponent.hasPrefix("hitch-") }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
    }

    func loadReports() -> [HitchReport] {
        let decoder = JSONDecoder()
        return reportFiles()
            .compactMap { url -> HitchReport? in
                guard let data = try? Data(contentsOf: url) else { return nil }
                return try? decoder.decode(HitchReport.self, from: data)
            }
            .sorted { $0.timestamp > $1.timestamp }
    }

    func loadHistory() -> PerformanceHistorySnapshot {
        let pendingDelta: TimeInterval = lock.withLock { state in
            let delta = state.activeMonitoredSeconds - state.lastHistoryFlushedMonitoredSeconds
            if delta > 0 {
                state.lastHistoryFlushedMonitoredSeconds = state.activeMonitoredSeconds
                return delta
            }
            return 0
        }

        historyLock.lock()
        defer { historyLock.unlock() }

        var snapshot = ensureHistoryLoadedLocked()
        if pendingDelta > 0 {
            applyMonitoredDelta(pendingDelta, date: Date(), to: &snapshot)
            cachedHistory = snapshot
            historyDirty = true
            persistHistoryIfNeededLocked(snapshot, force: false)
        }
        return snapshot
    }

    /// Removes only raw `hitch-*.json` stack files and breadcrumbs while preserving
    /// accumulated daily and build trend history.
    func clearReports() {
        for url in reportFiles() {
            try? FileManager.default.removeItem(at: url)
        }
        lock.withLock { state in
            state.breadcrumbs.removeAll(keepingCapacity: false)
        }
    }

    /// Resets accumulated trend history (`performance-history.json`) and active monitored seconds.
    func clearHistory() {
        lock.withLock { state in
            state.activeMonitoredSeconds = 0
            state.lastPersistedMonitoredSeconds = 0
            state.lastHistoryFlushedMonitoredSeconds = 0
        }
        for key in preferences.dictionaryRepresentation().keys
            where key.hasPrefix(Self.monitoredSecondsKeyPrefix) {
            preferences.removeObject(forKey: key)
        }
        preferences.removeObject(forKey: Self.monitoredSecondsDefaultsKey())

        historyLock.lock()
        cachedHistory = .empty
        historyDirty = false
        lastHistoryDiskWriteUptimeNs = DispatchTime.now().uptimeNanoseconds
        writeHistoryLocked(.empty)
        historyLock.unlock()
    }

    private func loadPersistedMonitoredSeconds(from defaults: UserDefaults) {
        let persisted = max(0, defaults.double(forKey: Self.monitoredSecondsDefaultsKey()))
        lock.withLock { state in
            state.activeMonitoredSeconds = persisted
            state.lastPersistedMonitoredSeconds = persisted
            state.lastHistoryFlushedMonitoredSeconds = persisted
        }
    }

    private func persistMonitoredSecondsIfNeeded(_ seconds: TimeInterval?) {
        guard let seconds else { return }
        preferences.set(seconds, forKey: Self.monitoredSecondsDefaultsKey())
    }

    private static func isoTimestamp(_ date: Date = Date()) -> String {
        date.ISO8601Format(
            .iso8601
                .year()
                .month()
                .day()
                .time(includingFractionalSeconds: true)
                .timeZone(separator: .omitted)
        )
    }

    // MARK: - Lifecycle

    private func startInternal() {
        captureMainThreadMetadata()
        installLifecycleObservers()

        queue.async { [weak self] in
            guard let self else { return }
            guard self.timer == nil else { return }
            let now = DispatchTime.now().uptimeNanoseconds
            self.lock.withLock {
                $0.lastTickUptimeNs = now
                $0.pendingPingSentNs = nil
                $0.capturedForCurrentPing = false
            }
            let source = DispatchSource.makeTimerSource(queue: self.queue)
            source.schedule(
                deadline: .now() + .milliseconds(self.pollIntervalMs),
                repeating: .milliseconds(self.pollIntervalMs),
                leeway: .milliseconds(min(25, self.pollIntervalMs / 2))
            )
            source.setEventHandler { [weak self] in
                self?.handleTick()
            }
            self.timer = source
            source.resume()
        }
    }

    private func stopInternal() {
        removeLifecycleObservers()
        queue.sync {
            timer?.cancel()
            timer = nil
        }
    }

    private func captureMainThreadMetadata() {
        let record: () -> Void = { [weak self] in
            guard let self else { return }
            let pthread = pthread_self()
            let machPort = pthread_mach_thread_np(pthread)
            let stackTop = UInt64(UInt(bitPattern: pthread_get_stackaddr_np(pthread)))
            let stackSize = UInt64(pthread_get_stacksize_np(pthread))
            let stackBottom = stackTop >= stackSize ? stackTop - stackSize : 0
            self.lock.withLock {
                $0.mainMachThread = machPort
                $0.mainStackTop = stackTop
                $0.mainStackBottom = stackBottom
            }
        }
        if Thread.isMainThread {
            record()
        } else {
            DispatchQueue.main.async(execute: record)
        }
    }

    private func installLifecycleObservers() {
        #if canImport(UIKit)
        guard observers.isEmpty else { return }
        let center = NotificationCenter.default
        let bg = center.addObserver(
            forName: UIApplication.didEnterBackgroundNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            guard let self else { return }
            let (secondsToPersist, historyDelta): (TimeInterval?, TimeInterval) = self.lock.withLock { state in
                state.isSuspendedForBackground = true
                state.pendingPingSentNs = nil
                state.capturedForCurrentPing = false
                var toPersist: TimeInterval?
                var delta: TimeInterval = 0
                if state.activeMonitoredSeconds > state.lastPersistedMonitoredSeconds {
                    state.lastPersistedMonitoredSeconds = state.activeMonitoredSeconds
                    toPersist = state.activeMonitoredSeconds
                }
                if state.activeMonitoredSeconds > state.lastHistoryFlushedMonitoredSeconds {
                    delta = state.activeMonitoredSeconds - state.lastHistoryFlushedMonitoredSeconds
                    state.lastHistoryFlushedMonitoredSeconds = state.activeMonitoredSeconds
                }
                return (toPersist, delta)
            }
            self.persistMonitoredSecondsIfNeeded(secondsToPersist)
            self.recordHistoryMonitoredSeconds(historyDelta, forcePersist: true)
        }
        let fg = center.addObserver(
            forName: UIApplication.willEnterForegroundNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            self?.lock.withLock {
                $0.isSuspendedForBackground = false
                $0.pendingPingSentNs = nil
                $0.capturedForCurrentPing = false
                $0.lastTickUptimeNs = DispatchTime.now().uptimeNanoseconds
            }
        }
        observers = [bg, fg]
        #endif
    }

    private func removeLifecycleObservers() {
        for token in observers {
            NotificationCenter.default.removeObserver(token)
        }
        observers.removeAll()
    }

    // MARK: - Polling & Hitch Detection

    private func handleTick() {
        let now = DispatchTime.now().uptimeNanoseconds
        let maxGapForSleepNs: UInt64 = 5_000_000_000 // 5s timer jump implies system sleep or debugger pause
        let thresholdNs = UInt64(thresholdMs) * 1_000_000

        enum TickAction {
            case ignore
            case sendPing(UInt64)
            case captureHitch(
                durationMs: Int,
                thread: mach_port_t,
                stackBottom: UInt64,
                stackTop: UInt64,
                breadcrumbs: [HitchBreadcrumb]
            )
        }

        let (action, secondsToPersist, historyDelta): (TickAction, TimeInterval?, TimeInterval) = lock.withLock { state in
            guard state.isEnabled, !state.isSuspendedForBackground else {
                return (.ignore, nil, 0)
            }
            var toPersist: TimeInterval?
            var deltaToHistory: TimeInterval = 0
            if state.lastTickUptimeNs > 0, now > state.lastTickUptimeNs {
                let deltaNs = now - state.lastTickUptimeNs
                if deltaNs > maxGapForSleepNs {
                    // System woke from sleep or was paused in a debugger; reset without false positive.
                    state.lastTickUptimeNs = now
                    state.pendingPingSentNs = nil
                    state.capturedForCurrentPing = false
                    return (.ignore, nil, 0)
                }
                state.activeMonitoredSeconds += Double(deltaNs) / 1_000_000_000.0
                if state.activeMonitoredSeconds - state.lastPersistedMonitoredSeconds >= 5.0 {
                    state.lastPersistedMonitoredSeconds = state.activeMonitoredSeconds
                    toPersist = state.activeMonitoredSeconds
                    if state.activeMonitoredSeconds > state.lastHistoryFlushedMonitoredSeconds {
                        deltaToHistory = state.activeMonitoredSeconds - state.lastHistoryFlushedMonitoredSeconds
                        state.lastHistoryFlushedMonitoredSeconds = state.activeMonitoredSeconds
                    }
                }
            }
            state.lastTickUptimeNs = now

            if let sentNs = state.pendingPingSentNs {
                guard now >= sentNs else { return (.ignore, toPersist, deltaToHistory) }
                let elapsedNs = now - sentNs
                if elapsedNs >= thresholdNs,
                   !state.capturedForCurrentPing,
                   (state.lastCaptureUptimeNs == 0 || now &- state.lastCaptureUptimeNs >= cooldownNs),
                   state.mainMachThread != 0 {
                    state.capturedForCurrentPing = true
                    state.lastCaptureUptimeNs = now
                    if state.activeMonitoredSeconds > state.lastPersistedMonitoredSeconds {
                        state.lastPersistedMonitoredSeconds = state.activeMonitoredSeconds
                        toPersist = state.activeMonitoredSeconds
                    }
                    if state.activeMonitoredSeconds > state.lastHistoryFlushedMonitoredSeconds {
                        deltaToHistory += state.activeMonitoredSeconds - state.lastHistoryFlushedMonitoredSeconds
                        state.lastHistoryFlushedMonitoredSeconds = state.activeMonitoredSeconds
                    }
                    return (
                        .captureHitch(
                            durationMs: Int(elapsedNs / 1_000_000),
                            thread: state.mainMachThread,
                            stackBottom: state.mainStackBottom,
                            stackTop: state.mainStackTop,
                            breadcrumbs: state.breadcrumbs
                        ),
                        toPersist,
                        deltaToHistory
                    )
                }
                return (.ignore, toPersist, deltaToHistory)
            } else {
                state.pendingPingID &+= 1
                state.pendingPingSentNs = now
                state.capturedForCurrentPing = false
                return (.sendPing(state.pendingPingID), toPersist, deltaToHistory)
            }
        }

        persistMonitoredSecondsIfNeeded(secondsToPersist)

        switch action {
        case .ignore:
            if historyDelta > 0 {
                recordHistoryMonitoredSeconds(historyDelta, forcePersist: false)
            }
        case .sendPing(let pingID):
            if historyDelta > 0 {
                recordHistoryMonitoredSeconds(historyDelta, forcePersist: false)
            }
            DispatchQueue.main.async { [weak self] in
                self?.lock.withLock { state in
                    if state.pendingPingID == pingID {
                        state.pendingPingSentNs = nil
                        state.capturedForCurrentPing = false
                    }
                }
            }
        case .captureHitch(let durationMs, let thread, let stackBottom, let stackTop, let breadcrumbs):
            let pcs = Self.captureCallStackAddresses(
                machThread: thread,
                stackBottom: stackBottom,
                stackTop: stackTop
            )
            let frames = Self.symbolicate(addresses: pcs)
            writeReport(
                durationMs: durationMs,
                frames: frames,
                breadcrumbs: breadcrumbs,
                monitoredDelta: historyDelta
            )
        }
    }

    // MARK: - Main-Thread Stack Sampling

    private static func captureCallStackAddresses(
        machThread: mach_port_t,
        stackBottom: UInt64,
        stackTop: UInt64,
        maxFrames: Int = 48
    ) -> [UInt64] {
        #if arch(arm64)
        guard thread_suspend(machThread) == KERN_SUCCESS else {
            return []
        }
        defer {
            _ = thread_resume(machThread)
        }

        var state = arm_thread_state64_t()
        var count = mach_msg_type_number_t(
            MemoryLayout<arm_thread_state64_t>.size / MemoryLayout<natural_t>.size
        )
        let kr: kern_return_t = withUnsafeMutablePointer(to: &state) { ptr in
            ptr.withMemoryRebound(to: natural_t.self, capacity: Int(count)) { rebound in
                thread_get_state(machThread, ARM_THREAD_STATE64, rebound, &count)
            }
        }
        guard kr == KERN_SUCCESS else {
            return []
        }

        var pcs: [UInt64] = []
        pcs.reserveCapacity(maxFrames)

        let pc = stripPAC(state.__pc)
        if pc != 0 {
            pcs.append(pc)
        }
        let lr = stripPAC(state.__lr)
        if lr != 0, lr != pc {
            pcs.append(lr)
        }

        var fp = stripPAC(state.__fp)
        while pcs.count < maxFrames,
              fp != 0,
              fp % 8 == 0,
              stackTop > stackBottom,
              fp >= stackBottom,
              fp <= stackTop - 16 {
            guard let ptr = UnsafePointer<UInt64>(bitPattern: UInt(fp)) else { break }
            let nextFP = stripPAC(ptr[0])
            let savedLR = stripPAC(ptr[1])
            if savedLR != 0 {
                pcs.append(savedLR)
            }
            // Frame pointers must strictly advance up the stack within a sane frame size.
            if nextFP <= fp || (nextFP - fp) > 1_048_576 {
                break
            }
            fp = nextFP
        }
        return pcs
        #else
        return []
        #endif
    }

    /// Strips ARM64e pointer authentication bits (upper tag bits on 48-bit user VA).
    @inline(__always)
    private static func stripPAC(_ address: UInt64) -> UInt64 {
        address & 0x0000_FFFF_FFFF_FFFF
    }

    private static func symbolicate(addresses: [UInt64]) -> [String] {
        addresses.enumerated().map { index, addr in
            var info = Dl_info()
            if let ptr = UnsafeRawPointer(bitPattern: UInt(addr)), dladdr(ptr, &info) != 0 {
                let image = info.dli_fname.map { URL(fileURLWithPath: String(cString: $0)).lastPathComponent } ?? "???"
                let symbol = info.dli_sname.map { String(cString: $0) } ?? "<unsymbolicated>"
                let baseAddr = info.dli_saddr.map { UInt64(UInt(bitPattern: $0)) }
                    ?? info.dli_fbase.map { UInt64(UInt(bitPattern: $0)) }
                    ?? 0
                let offset = addr >= baseAddr ? addr - baseAddr : 0
                return String(format: "%2d %-28@ 0x%012llx %@ + %llu", index, image as NSString, addr, symbol, offset)
            }
            return String(format: "%2d %-28@ 0x%012llx", index, "???" as NSString, addr)
        }
    }

    // MARK: - Persistence

    private func writeReport(
        durationMs: Int,
        frames: [String],
        breadcrumbs: [HitchBreadcrumb],
        monitoredDelta: TimeInterval
    ) {
        let dir = reportsDirectoryProvider()
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        } catch {
            return
        }

        let now = Date()
        let timestamp = Self.isoTimestamp(now)

        let version = Self.currentAppVersion
        let build = Self.currentBuildNumber
        #if targetEnvironment(macCatalyst)
        let platform = "macCatalyst"
        #else
        let platform = "iOS"
        #endif

        // Update and persist compact rollups before writing the raw hitch file so
        // first-run seeding cannot double-count this report and readers see fresh history.
        recordHistoryHitch(
            appVersion: version,
            buildNumber: build,
            durationMs: durationMs,
            monitoredDelta: monitoredDelta,
            date: now
        )

        let report = HitchReport(
            timestamp: timestamp,
            durationMs: durationMs,
            thresholdMs: thresholdMs,
            appVersion: version,
            buildNumber: build,
            platform: platform,
            frames: frames,
            breadcrumbs: breadcrumbs.isEmpty ? nil : breadcrumbs
        )

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMdd-HHmmss-SSS"
        let stem = "hitch-\(formatter.string(from: now))-\(durationMs)ms"
        let jsonURL = dir.appendingPathComponent("\(stem).json")

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(report) {
            try? data.write(to: jsonURL, options: [.atomic])
        }

        pruneOldReports(in: dir)
    }

    private func recordHistoryMonitoredSeconds(
        _ delta: TimeInterval,
        forcePersist: Bool,
        date: Date = Date()
    ) {
        guard delta > 0 || forcePersist else { return }
        historyLock.lock()
        defer { historyLock.unlock() }

        guard delta > 0 || historyDirty else { return }
        var snapshot = ensureHistoryLoadedLocked()
        if delta > 0 {
            applyMonitoredDelta(delta, date: date, to: &snapshot)
            cachedHistory = snapshot
            historyDirty = true
        }
        persistHistoryIfNeededLocked(snapshot, force: forcePersist)
    }

    private func recordHistoryHitch(
        appVersion: String,
        buildNumber: String,
        durationMs: Int,
        monitoredDelta: TimeInterval,
        date: Date
    ) {
        historyLock.lock()
        defer { historyLock.unlock() }

        var snapshot = ensureHistoryLoadedLocked()
        let hourKey = PerformanceRollupBucket.hourKey(for: date)
        let dayKey = PerformanceRollupBucket.dayKey(for: date)
        let buildID = PerformanceRollupBucket.buildID(appVersion: appVersion, buildNumber: buildNumber)
        let buildLabel = PerformanceRollupBucket.buildLabel(appVersion: appVersion, buildNumber: buildNumber)

        upsertBucket(in: &snapshot.hourly, id: hourKey, label: hourKey) { bucket in
            if monitoredDelta > 0 {
                bucket.monitoredSeconds += monitoredDelta
            }
            bucket.recordHitch(durationMs: durationMs)
        }
        upsertBucket(in: &snapshot.daily, id: dayKey, label: dayKey) { bucket in
            if monitoredDelta > 0 {
                bucket.monitoredSeconds += monitoredDelta
            }
            bucket.recordHitch(durationMs: durationMs)
        }
        upsertBucket(in: &snapshot.builds, id: buildID, label: buildLabel) { bucket in
            if monitoredDelta > 0 {
                bucket.monitoredSeconds += monitoredDelta
            }
            bucket.recordHitch(durationMs: durationMs)
        }
        snapshot.normalize()
        cachedHistory = snapshot
        historyDirty = true
        persistHistoryIfNeededLocked(snapshot, force: true)
    }

    private func applyMonitoredDelta(
        _ delta: TimeInterval,
        date: Date,
        to snapshot: inout PerformanceHistorySnapshot
    ) {
        let hourKey = PerformanceRollupBucket.hourKey(for: date)
        let dayKey = PerformanceRollupBucket.dayKey(for: date)
        let appVersion = Self.currentAppVersion
        let buildNumber = Self.currentBuildNumber
        let buildID = PerformanceRollupBucket.buildID(appVersion: appVersion, buildNumber: buildNumber)
        let buildLabel = PerformanceRollupBucket.buildLabel(appVersion: appVersion, buildNumber: buildNumber)

        upsertBucket(in: &snapshot.hourly, id: hourKey, label: hourKey) { bucket in
            bucket.monitoredSeconds += delta
        }
        upsertBucket(in: &snapshot.daily, id: dayKey, label: dayKey) { bucket in
            bucket.monitoredSeconds += delta
        }
        upsertBucket(in: &snapshot.builds, id: buildID, label: buildLabel) { bucket in
            bucket.monitoredSeconds += delta
        }
        snapshot.normalize()
    }

    private func upsertBucket(
        in buckets: inout [PerformanceRollupBucket],
        id: String,
        label: String,
        update: (inout PerformanceRollupBucket) -> Void
    ) {
        if let idx = buckets.firstIndex(where: { $0.id == id }) {
            update(&buckets[idx])
        } else {
            var created = PerformanceRollupBucket(id: id, label: label)
            update(&created)
            buckets.append(created)
        }
    }

    private func ensureHistoryLoadedLocked() -> PerformanceHistorySnapshot {
        if let cached = cachedHistory {
            return cached
        }
        let url = historyFileURL
        if FileManager.default.fileExists(atPath: url.path) {
            if let data = try? Data(contentsOf: url),
               var decoded = try? JSONDecoder().decode(PerformanceHistorySnapshot.self, from: data) {
                decoded.normalize()
                cachedHistory = decoded
                return decoded
            }
            cachedHistory = .empty
            return .empty
        }

        // One-time seed from existing hitch reports and persisted monitored-seconds counters.
        var seeded = PerformanceHistorySnapshot.empty
        let existingReports = loadReports()
        for report in existingReports {
            let reportDate = PerformanceDiagnosticsAnalyzer.parseISODate(report.timestamp) ?? Date()
            let hourKey = PerformanceRollupBucket.hourKey(for: reportDate)
            let dayKey = PerformanceRollupBucket.dayKey(for: reportDate)
            let buildID = PerformanceRollupBucket.buildID(
                appVersion: report.appVersion,
                buildNumber: report.buildNumber
            )
            let buildLabel = PerformanceRollupBucket.buildLabel(
                appVersion: report.appVersion,
                buildNumber: report.buildNumber
            )
            upsertBucket(in: &seeded.hourly, id: hourKey, label: hourKey) { bucket in
                bucket.recordHitch(durationMs: report.durationMs)
            }
            upsertBucket(in: &seeded.daily, id: dayKey, label: dayKey) { bucket in
                bucket.recordHitch(durationMs: report.durationMs)
            }
            upsertBucket(in: &seeded.builds, id: buildID, label: buildLabel) { bucket in
                bucket.recordHitch(durationMs: report.durationMs)
            }
        }

        let currentBuild = Self.currentBuildNumber
        let currentVersion = Self.currentAppVersion
        for (key, value) in preferences.dictionaryRepresentation()
            where key.hasPrefix(Self.monitoredSecondsKeyPrefix) {
            let seconds: TimeInterval
            if let d = value as? Double {
                seconds = d
            } else if let n = value as? NSNumber {
                seconds = n.doubleValue
            } else {
                continue
            }
            guard seconds > 0 else { continue }
            let buildNumber = String(key.dropFirst(Self.monitoredSecondsKeyPrefix.count))
            guard !buildNumber.isEmpty else { continue }
            if let idx = seeded.builds.firstIndex(where: { $0.parsedBuildComponents?.buildNumber == buildNumber }) {
                seeded.builds[idx].monitoredSeconds = max(seeded.builds[idx].monitoredSeconds, seconds)
            } else if buildNumber == currentBuild {
                let id = PerformanceRollupBucket.buildID(appVersion: currentVersion, buildNumber: buildNumber)
                let label = PerformanceRollupBucket.buildLabel(appVersion: currentVersion, buildNumber: buildNumber)
                seeded.builds.append(
                    PerformanceRollupBucket(id: id, label: label, monitoredSeconds: seconds)
                )
            }
        }

        seeded.normalize()
        cachedHistory = seeded
        if !seeded.hourly.isEmpty || !seeded.daily.isEmpty || !seeded.builds.isEmpty {
            writeHistoryLocked(seeded)
            lastHistoryDiskWriteUptimeNs = DispatchTime.now().uptimeNanoseconds
        }
        return seeded
    }

    private func persistHistoryIfNeededLocked(_ snapshot: PerformanceHistorySnapshot, force: Bool) {
        guard historyDirty else { return }
        let now = DispatchTime.now().uptimeNanoseconds
        let throttleElapsed = lastHistoryDiskWriteUptimeNs == 0
            || now &- lastHistoryDiskWriteUptimeNs >= Self.historyPersistThrottleNs
        guard force || throttleElapsed else { return }
        writeHistoryLocked(snapshot)
        lastHistoryDiskWriteUptimeNs = now
        historyDirty = false
    }

    private func writeHistoryLocked(_ snapshot: PerformanceHistorySnapshot) {
        let dir = reportsDirectoryProvider()
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        } catch {
            return
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        if let data = try? encoder.encode(snapshot) {
            try? data.write(to: historyFileURL, options: [.atomic])
        }
    }

    private func pruneOldReports(in dir: URL) {
        let files = reportFiles()
        guard files.count > maxReports else { return }
        for stale in files.dropFirst(maxReports) {
            try? FileManager.default.removeItem(at: stale)
        }
    }
}
