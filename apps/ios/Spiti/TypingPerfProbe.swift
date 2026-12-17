#if DEBUG
import Foundation
import QuartzCore
import UIKit

/// Lightweight, env-gated DEBUG probe for end-to-end typing macrobenchmarks.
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

        let payload: [String: Any] = [
            "ready": isReady,
            "total_chars_observed": totalCharsObserved,
            "measured_chars": processingSamplesMs.count,
            "inp_samples_count": inpSamplesMs.count,
            "processing_p50_ms": Self.percentile(sortedProc, 0.50),
            "processing_p95_ms": Self.percentile(sortedProc, 0.95),
            "processing_max_ms": ((sortedProc.last ?? 0) * 100).rounded() / 100,
            "inp_p50_ms": Self.percentile(sortedINP, 0.50),
            "inp_p95_ms": Self.percentile(sortedINP, 0.95),
            "inp_p99_ms": Self.percentile(sortedINP, 0.99),
            "inp_max_ms": ((sortedINP.last ?? 0) * 100).rounded() / 100,
            "frame_count": frameCount,
            "hitch_count_16ms": hitchCount16ms,
            "hitch_count_8ms": hitchCount8ms,
            "hitch_time_ratio_ms_per_s": hitchRatio,
            "active_duration_s": (activeDurationS * 1000).rounded() / 1000,
        ]
        if let data = try? JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: outputURL, options: .atomic)
        }
    }
}
#endif
