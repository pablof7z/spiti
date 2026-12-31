#if DEBUG || SPITI_EDITOR_PERF
import Foundation
import QuartzCore
import UIKit

/// Lightweight probe for end-to-end typing. Release benchmark builds opt in explicitly.
/// Completely inert unless `SPITI_PERF_METRICS_OUT` is set in the environment.
@MainActor
final class TypingPerfProbe {
    static let shared = TypingPerfProbe()

    private let outputURL: URL?
    private let warmupChars: Int
    private var displayLink: CADisplayLink?
    private var signalSource: DispatchSourceSignal?
    private var isReady = false

    // Keystroke timing state
    private var totalCharsObserved = 0
    private var pendingKeyT0: CFTimeInterval?
    private var pendingCommitKeys: [CFTimeInterval] = []
    private var processingSamplesMs: [Double] = []
    private var inpSamplesMs: [Double] = []

    // CADisplayLink frame hitch tracking (active window = first keystroke to last keystroke + 0.5s)
    private var burstStartTime: CFTimeInterval?
    private var lastKeyTime: CFTimeInterval?
    private var lastFrameTimestamp: CFTimeInterval?
    private var frameCount = 0
    private var hitchCount16ms = 0
    private var hitchCount8ms = 0
    private var totalHitchMs16: Double = 0

    private init() {
        let env = ProcessInfo.processInfo.environment
        if let path = env["SPITI_PERF_METRICS_OUT"], !path.isEmpty {
            self.outputURL = URL(fileURLWithPath: path)
        } else {
            self.outputURL = nil
        }
        self.warmupChars = Int(env["SPITI_PERF_WARMUP_CHARS"] ?? "10") ?? 10

        guard outputURL != nil else { return }

        // Listen for SIGUSR1 to flush metrics deterministically before termination.
        signal(SIGUSR1, SIG_IGN)
        let src = DispatchSource.makeSignalSource(signal: SIGUSR1, queue: .main)
        src.setEventHandler { [weak self] in
            self?.flush()
        }
        src.resume()
        self.signalSource = src

        NotificationCenter.default.addObserver(
            forName: UIApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.flush()
            }
        }
    }

    var isEnabled: Bool { outputURL != nil }
    var isMarkedReady: Bool { isReady }

    func markEditorReady() {
        guard outputURL != nil else { return }
        guard !isReady else { return }
        isReady = true
        startDisplayLinkIfNeeded()
        flush()
    }

    func keystrokeDidBegin() {
        guard outputURL != nil else { return }
        startDisplayLinkIfNeeded()
        pendingKeyT0 = CACurrentMediaTime()
    }

    func keystrokeDidProcess() {
        guard outputURL != nil else { return }
        let t1 = CACurrentMediaTime()
        let t0 = pendingKeyT0 ?? t1
        pendingKeyT0 = nil
        totalCharsObserved += 1

        if totalCharsObserved <= warmupChars {
            return
        }

        if burstStartTime == nil {
            burstStartTime = t0
            lastFrameTimestamp = nil
            frameCount = 0
            hitchCount16ms = 0
            hitchCount8ms = 0
            totalHitchMs16 = 0
        }
        lastKeyTime = t1
        processingSamplesMs.append((t1 - t0) * 1000.0)

        // Schedule INP completion after CoreAnimation commits this transaction + next display frame.
        CATransaction.setCompletionBlock { [weak self] in
            MainActor.assumeIsolated {
                self?.pendingCommitKeys.append(t0)
            }
        }
    }

    private func startDisplayLinkIfNeeded() {
        guard displayLink == nil else { return }
        let link = CADisplayLink(target: self, selector: #selector(handleDisplayLink(_:)))
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    @objc private func handleDisplayLink(_ link: CADisplayLink) {
        let now = CACurrentMediaTime()

        // Complete any pending keystrokes that committed before this vsync.
        if !pendingCommitKeys.isEmpty {
            for t0 in pendingCommitKeys {
                inpSamplesMs.append((now - t0) * 1000.0)
            }
            pendingCommitKeys.removeAll(keepingCapacity: true)
        }

        // Measure frame hitches only during active typing window.
        if burstStartTime != nil, let lastKey = lastKeyTime, (now - lastKey) <= 0.5 {
            if let prev = lastFrameTimestamp {
                let deltaMs = (link.timestamp - prev) * 1000.0
                if deltaMs > 0 && deltaMs < 5000 {
                    frameCount += 1
                    if deltaMs > 16.67 {
                        hitchCount16ms += 1
                        totalHitchMs16 += (deltaMs - 16.67)
                    }
                    if deltaMs > 8.33 {
                        hitchCount8ms += 1
                    }
                }
            }
            lastFrameTimestamp = link.timestamp
        }
    }

    private static func percentile(_ sorted: [Double], _ p: Double) -> Double {
        guard !sorted.isEmpty else { return 0 }
        let idx = min(sorted.count - 1, max(0, Int((Double(sorted.count - 1) * p).rounded())))
        return (sorted[idx] * 100).rounded() / 100
    }

    func flush() {
        guard let outputURL else { return }
        let sortedProc = processingSamplesMs.sorted()
        let sortedINP = inpSamplesMs.sorted()
        let activeDurationS: Double = {
            guard let start = burstStartTime, let end = lastKeyTime, end > start else { return 0 }
            return end - start
        }()
        let hitchRatio = activeDurationS > 0 ? ((totalHitchMs16 / activeDurationS) * 100).rounded() / 100 : 0

        struct SummaryPayload: Encodable {
            let ready: Bool
            let total_chars_observed: Int
            let measured_chars: Int
            let inp_samples_count: Int
            let processing_p50_ms: Double
            let processing_p95_ms: Double
            let processing_max_ms: Double
            let inp_p50_ms: Double
            let inp_p95_ms: Double
            let inp_p99_ms: Double
            let inp_max_ms: Double
            let frame_count: Int
            let hitch_count_16ms: Int
            let hitch_count_8ms: Int
            let hitch_time_ratio_ms_per_s: Double
            let active_duration_s: Double
        }

        let payload = SummaryPayload(
            ready: isReady,
            total_chars_observed: totalCharsObserved,
            measured_chars: processingSamplesMs.count,
            inp_samples_count: inpSamplesMs.count,
            processing_p50_ms: Self.percentile(sortedProc, 0.50),
            processing_p95_ms: Self.percentile(sortedProc, 0.95),
            processing_max_ms: ((sortedProc.last ?? 0) * 100).rounded() / 100,
            inp_p50_ms: Self.percentile(sortedINP, 0.50),
            inp_p95_ms: Self.percentile(sortedINP, 0.95),
            inp_p99_ms: Self.percentile(sortedINP, 0.99),
            inp_max_ms: ((sortedINP.last ?? 0) * 100).rounded() / 100,
            frame_count: frameCount,
            hitch_count_16ms: hitchCount16ms,
            hitch_count_8ms: hitchCount8ms,
            hitch_time_ratio_ms_per_s: hitchRatio,
            active_duration_s: (activeDurationS * 1000).rounded() / 1000
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(payload) {
            try? data.write(to: outputURL, options: .atomic)
        }
    }
}
#endif

import Foundation
import SpitiDesignSystem
import OSLog
import QuartzCore
import UIKit
import SpitiCore

/// Lightweight, env-gated probe for end-to-end omnibar (`LauncherView`) macrobenchmarks.
/// Available in both Release and Debug builds; completely inert unless
/// `SPITI_OMNIBAR_PERF_METRICS_OUT` is set in the environment.
@MainActor
final class LauncherPerfProbe {
    static let shared = LauncherPerfProbe()

    struct RefreshEvent: Encodable {
        let generation: Int
        let query_len: Int
        let is_command_mode: Bool
        let result_count: Int
        let entry_count: Int
        let handler_start_t: Double
        let handler_end_t: Double
        let prep_ms: Double
        let rank_ms: Double
        let total_ms: Double
        var presented_t: Double?
        var coalesced_in_frame: Bool
    }

    let signposter = OSSignposter(subsystem: "app.pfer.spiti", category: "OmnibarPerf")

    private let outputURL: URL?
    private var displayLink: CADisplayLink?
    private var signalSource: DispatchSourceSignal?
    private var isReady = false
    private var corpusEntryCount = 0

    private var generation = 0
    private var events: [RefreshEvent] = []
    private var pendingCommitGenerations: [Int] = []
    private var coalescedCount = 0

    // CADisplayLink frame hitch tracking against the actual display cadence.
    private var burstStartTime: CFTimeInterval?
    private var lastEventTime: CFTimeInterval?
    private var lastFrameTimestamp: CFTimeInterval?
    private var frameCount = 0
    private var frameDeltasMs: [Double] = []
    private var displayRefreshHz: Double = 60.0
    private var hitchCountFrameBudget = 0
    private var hitchCount16ms = 0
    private var hitchCount8ms = 0
    private var totalHitchMsFrameBudget: Double = 0
    private var totalHitchMs16: Double = 0

    private init() {
        let env = ProcessInfo.processInfo.environment
        if let path = env["SPITI_OMNIBAR_PERF_METRICS_OUT"], !path.isEmpty {
            self.outputURL = URL(fileURLWithPath: path)
        } else {
            self.outputURL = nil
        }

        guard outputURL != nil else { return }

        signal(SIGUSR1, SIG_IGN)
        let src = DispatchSource.makeSignalSource(signal: SIGUSR1, queue: .main)
        src.setEventHandler { [weak self] in
            self?.flush()
        }
        src.resume()
        self.signalSource = src

        NotificationCenter.default.addObserver(
            forName: UIApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.flush()
            }
        }
    }

    var isEnabled: Bool { outputURL != nil }
    var isMarkedReady: Bool { isReady }

    func markLauncherReady(entryCount: Int) {
        guard outputURL != nil else { return }
        corpusEntryCount = max(corpusEntryCount, entryCount)
        if !isReady {
            isReady = true
            startDisplayLinkIfNeeded()
        }
        flush()
    }

    func recordRefresh(
        queryLen: Int,
        isCommandMode: Bool,
        resultCount: Int,
        entryCount: Int,
        handlerStartT: CFTimeInterval,
        handlerEndT: CFTimeInterval,
        prepMs: Double,
        rankMs: Double
    ) {
        guard outputURL != nil else { return }
        startDisplayLinkIfNeeded()
        corpusEntryCount = max(corpusEntryCount, entryCount)

        if burstStartTime == nil {
            burstStartTime = handlerStartT
            lastFrameTimestamp = nil
            frameCount = 0
            frameDeltasMs.removeAll(keepingCapacity: true)
            hitchCountFrameBudget = 0
            hitchCount16ms = 0
            hitchCount8ms = 0
            totalHitchMsFrameBudget = 0
            totalHitchMs16 = 0
        }
        lastEventTime = handlerEndT

        generation += 1
        let gen = generation
        let totalMs = (handlerEndT - handlerStartT) * 1000.0
        events.append(
            RefreshEvent(
                generation: gen,
                query_len: queryLen,
                is_command_mode: isCommandMode,
                result_count: resultCount,
                entry_count: entryCount,
                handler_start_t: handlerStartT,
                handler_end_t: handlerEndT,
                prep_ms: (prepMs * 1000).rounded() / 1000,
                rank_ms: (rankMs * 1000).rounded() / 1000,
                total_ms: (totalMs * 1000).rounded() / 1000,
                presented_t: nil,
                coalesced_in_frame: false
            )
        )

        CATransaction.setCompletionBlock { [weak self] in
            MainActor.assumeIsolated {
                self?.pendingCommitGenerations.append(gen)
            }
        }
    }

    private func startDisplayLinkIfNeeded() {
        guard displayLink == nil else { return }
        let maxFPS = UIScreen.main.maximumFramesPerSecond
        if maxFPS > 0 {
            displayRefreshHz = Double(maxFPS)
        }
        let link = CADisplayLink(target: self, selector: #selector(handleDisplayLink(_:)))
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    @objc private func handleDisplayLink(_ link: CADisplayLink) {
        let now = CACurrentMediaTime()

        if !pendingCommitGenerations.isEmpty {
            let count = pendingCommitGenerations.count
            if count > 1 {
                coalescedCount += (count - 1)
            }
            for gen in pendingCommitGenerations {
                let idx = gen - 1
                if idx >= 0 && idx < events.count {
                    events[idx].presented_t = now
                    events[idx].coalesced_in_frame = (count > 1)
                }
            }
            pendingCommitGenerations.removeAll(keepingCapacity: true)
        }

        if burstStartTime != nil, let lastEv = lastEventTime, (now - lastEv) <= 0.5 {
            if let prev = lastFrameTimestamp {
                let deltaMs = (link.timestamp - prev) * 1000.0
                if deltaMs > 0 && deltaMs < 5000 {
                    frameCount += 1
                    frameDeltasMs.append(deltaMs)
                    let budgetMs = 1000.0 / max(displayRefreshHz, 60.0)
                    if deltaMs > budgetMs * 1.15 {
                        hitchCountFrameBudget += 1
                        totalHitchMsFrameBudget += (deltaMs - budgetMs)
                    }
                    if deltaMs > 16.67 {
                        hitchCount16ms += 1
                        totalHitchMs16 += (deltaMs - 16.67)
                    }
                    if deltaMs > 8.33 {
                        hitchCount8ms += 1
                    }
                }
            }
            lastFrameTimestamp = link.timestamp
        }
    }

    private static func percentile(_ sorted: [Double], _ p: Double) -> Double {
        guard !sorted.isEmpty else { return 0 }
        let idx = min(sorted.count - 1, max(0, Int((Double(sorted.count - 1) * p).rounded())))
        return (sorted[idx] * 1000).rounded() / 1000
    }

    private struct FlushPayload: Encodable {
        let ready: Bool
        let build_config: String
        let corpus_entry_count: Int
        let display_refresh_hz: Double
        let frame_budget_ms: Double
        let queries_applied: Int
        let generations_presented: Int
        let coalesced_count: Int
        let prep_p50_ms: Double
        let prep_p95_ms: Double
        let rank_p50_ms: Double
        let rank_p95_ms: Double
        let total_handler_p50_ms: Double
        let total_handler_p95_ms: Double
        let total_handler_max_ms: Double
        let frame_count: Int
        let hitch_count_frame_budget: Int
        let hitch_count_16ms: Int
        let hitch_count_8ms: Int
        let hitch_time_ratio_ms_per_s: Double
        let hitch_time_ratio_16ms_per_s: Double
        let active_duration_s: Double
        let events: [RefreshEvent]
    }

    func flush() {
        guard let outputURL else { return }
        let preps = events.map(\.prep_ms).sorted()
        let ranks = events.map(\.rank_ms).sorted()
        let totals = events.map(\.total_ms).sorted()
        let presentedCount = events.filter { $0.presented_t != nil }.count
        let activeDurationS: Double = {
            guard let start = burstStartTime, let end = lastEventTime, end > start else { return 0 }
            return end - start
        }()
        let hitchRatioBudget = activeDurationS > 0 ? ((totalHitchMsFrameBudget / activeDurationS) * 100).rounded() / 100 : 0
        let hitchRatio16 = activeDurationS > 0 ? ((totalHitchMs16 / activeDurationS) * 100).rounded() / 100 : 0
        let buildConfig: String = {
            #if DEBUG
            return "Debug"
            #else
            return "Release"
            #endif
        }()

        let payload = FlushPayload(
            ready: isReady,
            build_config: buildConfig,
            corpus_entry_count: corpusEntryCount,
            display_refresh_hz: displayRefreshHz,
            frame_budget_ms: ((1000.0 / max(displayRefreshHz, 60.0)) * 100).rounded() / 100,
            queries_applied: events.count,
            generations_presented: presentedCount,
            coalesced_count: coalescedCount,
            prep_p50_ms: Self.percentile(preps, 0.50),
            prep_p95_ms: Self.percentile(preps, 0.95),
            rank_p50_ms: Self.percentile(ranks, 0.50),
            rank_p95_ms: Self.percentile(ranks, 0.95),
            total_handler_p50_ms: Self.percentile(totals, 0.50),
            total_handler_p95_ms: Self.percentile(totals, 0.95),
            total_handler_max_ms: ((totals.last ?? 0) * 1000).rounded() / 1000,
            frame_count: frameCount,
            hitch_count_frame_budget: hitchCountFrameBudget,
            hitch_count_16ms: hitchCount16ms,
            hitch_count_8ms: hitchCount8ms,
            hitch_time_ratio_ms_per_s: hitchRatioBudget,
            hitch_time_ratio_16ms_per_s: hitchRatio16,
            active_duration_s: (activeDurationS * 1000).rounded() / 1000,
            events: events
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(payload) {
            try? data.write(to: outputURL, options: .atomic)
        }
    }
}
