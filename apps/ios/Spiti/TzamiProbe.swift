import Foundation
import SpitiCore
import QuartzCore

#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// Dormant-by-default responsiveness stopwatch for Tzami macrobenchmarks.
/// Completely inert (zero threads, zero timers, zero I/O) unless `TZAMI_PROBE_OUT`
/// is set in the process environment.
///
/// Uses a main-RunLoop `.beforeWaiting` observer + `CADisplayLink` (never touching
/// `CATransaction.setCompletionBlock`, so host/AppKit/UIKit animations are never disturbed),
/// compares each frame against the previous frame's `targetTimestamp` (ProMotion-accurate),
/// and listens for a harmless Darwin notification (`dev.tzami.probe.flush.<pid>`)
/// to flush raw NDJSON records atomically without fatal POSIX signals.
@MainActor
public final class TzamiProbe: NSObject {
    public static let shared = TzamiProbe()

    private override init() {
        super.init()
    }

    public final class InteractionToken: @unchecked Sendable {
        fileprivate let kind: String
        fileprivate let tEvent: CFTimeInterval
        fileprivate let tHandler: CFTimeInterval
        fileprivate let active: Bool
        private var consumed = false
        private let lock = NSLock()

        fileprivate init(kind: String, tEvent: CFTimeInterval, tHandler: CFTimeInterval, active: Bool) {
            self.kind = kind
            self.tEvent = tEvent
            self.tHandler = tHandler
            self.active = active
        }

        public func endProcessing() {
            guard active else { return }
            lock.lock()
            let already = consumed
            consumed = true
            lock.unlock()
            guard !already else { return }

            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    TzamiProbe.shared.finishProcessing(kind: kind, tEvent: tEvent, tHandler: tHandler)
                }
            } else {
                let k = kind
                let te = tEvent
                let th = tHandler
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        TzamiProbe.shared.finishProcessing(kind: k, tEvent: te, tHandler: th)
                    }
                }
            }
        }
    }

    private struct InteractionRecord: Encodable {
        let type: String = "interaction"
        let kind: String
        let t_start_s: Double
        let t_end_s: Double
        let input_delay_ms: Double
        let processing_ms: Double
        let inp_ms: Double
    }

    private struct FrameRecord: Encodable {
        let type: String = "frame"
        let t_s: Double
        let delta_ms: Double
        let nominal_ms: Double
        let overrun_ms: Double
    }

    private struct PendingInteraction {
        let kind: String
        let tEvent: CFTimeInterval
        let inputDelayMs: Double
        let processingMs: Double
    }

    private var outputURL: URL?
    private var displayLink: CADisplayLink?
    private var beforeWaitingObserver: CFRunLoopObserver?
    private var darwinNotificationName: CFString?
    private var installed = false
    private var flushedAfterLastRecord = false

    private var pendingCommit: [PendingInteraction] = []
    private var pendingDisplay: [PendingInteraction] = []
    private var activeSpansByKind: [String: InteractionToken] = [:]
    private var lastEventTimestampByKind: [String: CFTimeInterval] = [:]
    private var interactions: [InteractionRecord] = []
    private var frames: [FrameRecord] = []
    private var lastActivityTime: CFTimeInterval?
    private var lastFrameTimestamp: CFTimeInterval?
    private var lastTargetTimestamp: CFTimeInterval?

    public var isEnabled: Bool { outputURL != nil }

    /// Call once at app startup. No-op unless `TZAMI_PROBE_OUT` is set.
    public func installIfEnabled(env: [String: String] = ProcessInfo.processInfo.environment) {
        guard !installed else { return }
        guard let path = env["TZAMI_PROBE_OUT"], !path.isEmpty else { return }
        installed = true
        outputURL = URL(fileURLWithPath: path)

        installBeforeWaitingObserver()
        installDarwinFlushObserver()
        startDisplayLinkIfNeeded()

        #if canImport(UIKit)
        NotificationCenter.default.addObserver(
            forName: UIApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.flushIfNeeded() }
        }
        #elseif canImport(AppKit)
        NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.flushIfNeeded() }
        }
        #endif
    }

    /// Start timing a semantic user interaction (e.g. `"editor.type"`, `"omnibar.query"`).
    /// Pass `eventTimestamp` (from `NSEvent.timestamp` / `UIEvent.timestamp`) when available
    /// so `input_delay_ms` and `inp_ms` capture main-thread queue stalls before handler entry.
    public func beginInteraction(_ kind: String, eventTimestamp: CFTimeInterval? = nil) -> InteractionToken {
        guard outputURL != nil else {
            return InteractionToken(kind: kind, tEvent: 0, tHandler: 0, active: false)
        }
        startDisplayLinkIfNeeded()
        let now = CACurrentMediaTime()
        if lastFrameTimestamp == nil {
            lastFrameTimestamp = now
            lastTargetTimestamp = now + (1.0 / 60.0)
        }
        let tEvent: CFTimeInterval
        if let ets = eventTimestamp, ets > 0, ets <= now, (now - ets) < 60.0 {
            tEvent = ets
        } else {
            tEvent = now
        }
        return InteractionToken(kind: kind, tEvent: tEvent, tHandler: now, active: true)
    }

    /// Record a synchronous interaction directly when no separate endProcessing() call is needed.
    public func recordInstant(_ kind: String, eventTimestamp: CFTimeInterval? = nil) {
        let token = beginInteraction(kind, eventTimestamp: eventTimestamp)
        token.endProcessing()
    }

    /// Store the latest OS event timestamp for `kind` when `pressesBegan` precedes text-delegate entry.
    public func noteEventTimestamp(_ kind: String, _ timestamp: CFTimeInterval?) {
        guard outputURL != nil, let ts = timestamp, ts > 0 else { return }
        lastEventTimestampByKind[kind] = ts
    }

    /// Begin a named span using any noted event timestamp, replacing any unclosed span of the same kind.
    public func beginActive(_ kind: String) {
        guard outputURL != nil else { return }
        let ts = lastEventTimestampByKind.removeValue(forKey: kind)
        activeSpansByKind[kind] = beginInteraction(kind, eventTimestamp: ts)
    }

    /// Finish the currently active span for `kind`, if any.
    public func endActive(_ kind: String) {
        activeSpansByKind.removeValue(forKey: kind)?.endProcessing()
    }

    fileprivate func finishProcessing(kind: String, tEvent: CFTimeInterval, tHandler: CFTimeInterval) {
        let t1 = CACurrentMediaTime()
        let inputDelayMs = max(0.0, (tHandler - tEvent) * 1000.0)
        let procMs = max(0.0, (t1 - tHandler) * 1000.0)
        lastActivityTime = t1
        flushedAfterLastRecord = false
        pendingCommit.append(
            PendingInteraction(kind: kind, tEvent: tEvent, inputDelayMs: inputDelayMs, processingMs: procMs)
        )
    }

    private func installBeforeWaitingObserver() {
        guard beforeWaitingObserver == nil else { return }
        let observer = CFRunLoopObserverCreateWithHandler(
            kCFAllocatorDefault,
            CFRunLoopActivity.beforeWaiting.rawValue,
            true,
            Int.max
        ) { [weak self] _, _ in
            MainActor.assumeIsolated {
                self?.handleBeforeWaiting()
            }
        }
        if let observer {
            CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
            beforeWaitingObserver = observer
        }
    }

    private func handleBeforeWaiting() {
        guard !pendingCommit.isEmpty else { return }
        startDisplayLinkIfNeeded()
        if displayLink != nil {
            pendingDisplay.append(contentsOf: pendingCommit)
            pendingCommit.removeAll(keepingCapacity: true)
        } else {
            // Headless/unit-test fallback when no display link is attached.
            let now = CACurrentMediaTime()
            for item in pendingCommit {
                let inpMs = max(item.inputDelayMs + item.processingMs, (now - item.tEvent) * 1000.0)
                interactions.append(
                    InteractionRecord(
                        kind: item.kind,
                        t_start_s: Self.round4(item.tEvent),
                        t_end_s: Self.round4(now),
                        input_delay_ms: Self.round2(item.inputDelayMs),
                        processing_ms: Self.round2(item.processingMs),
                        inp_ms: Self.round2(inpMs)
                    )
                )
            }
            pendingCommit.removeAll(keepingCapacity: true)
            flushedAfterLastRecord = false
        }
    }

    private func installDarwinFlushObserver() {
        guard darwinNotificationName == nil else { return }
        let name = "dev.tzami.probe.flush.\(getpid())" as CFString
        darwinNotificationName = name
        let center = CFNotificationCenterGetDarwinNotifyCenter()
        CFNotificationCenterAddObserver(
            center,
            Unmanaged.passUnretained(self).toOpaque(),
            { _, observer, _, _, _ in
                guard let observer else { return }
                let probe = Unmanaged<TzamiProbe>.fromOpaque(observer).takeUnretainedValue()
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        probe.flush()
                    }
                }
            },
            name,
            nil,
            .deliverImmediately
        )
    }

    private func startDisplayLinkIfNeeded() {
        guard displayLink == nil else { return }
        #if canImport(UIKit)
        let activeScreen = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive }?
            .screen
        let link = activeScreen?.displayLink(withTarget: self, selector: #selector(handleDisplayLink(_:)))
            ?? CADisplayLink(target: self, selector: #selector(handleDisplayLink(_:)))
        link.add(to: .main, forMode: .common)
        displayLink = link
        #elseif canImport(AppKit)
        let app: NSApplication? = NSApp
        let link = app?.keyWindow?.displayLink(target: self, selector: #selector(handleDisplayLink(_:)))
            ?? app?.mainWindow?.displayLink(target: self, selector: #selector(handleDisplayLink(_:)))
            ?? NSScreen.main?.displayLink(target: self, selector: #selector(handleDisplayLink(_:)))
            ?? NSScreen.screens.first?.displayLink(target: self, selector: #selector(handleDisplayLink(_:)))
        if let link {
            link.add(to: .main, forMode: .common)
            displayLink = link
        }
        #endif
    }

    @objc private func handleDisplayLink(_ link: CADisplayLink) {
        let now = CACurrentMediaTime()
        let hadPending = !pendingDisplay.isEmpty

        if hadPending {
            for item in pendingDisplay {
                let inpMs = max(item.inputDelayMs + item.processingMs, (now - item.tEvent) * 1000.0)
                interactions.append(
                    InteractionRecord(
                        kind: item.kind,
                        t_start_s: Self.round4(item.tEvent),
                        t_end_s: Self.round4(now),
                        input_delay_ms: Self.round2(item.inputDelayMs),
                        processing_ms: Self.round2(item.processingMs),
                        inp_ms: Self.round2(inpMs)
                    )
                )
            }
            pendingDisplay.removeAll(keepingCapacity: true)
            flushedAfterLastRecord = false
        }

        // Keep lastFrameTimestamp/lastTargetTimestamp continuously updated so startup and
        // post-idle freezes are never erased, while only recording frames inside active windows.
        if let lastAct = lastActivityTime, let prev = lastFrameTimestamp, let prevTarget = lastTargetTimestamp {
            let prevWasActive = (prev - lastAct) <= 0.5
            let nowIsActive = (now - lastAct) <= 0.5
            if prevWasActive || nowIsActive || hadPending {
                let deltaMs = (link.timestamp - prev) * 1000.0
                if deltaMs > 0 {
                    let nominalMs = max(4.0, (prevTarget - prev) * 1000.0)
                    let rawOverrun = (link.timestamp - prevTarget) * 1000.0
                    let overrun = rawOverrun > 1.0 ? rawOverrun : 0.0
                    frames.append(
                        FrameRecord(
                            t_s: Self.round4(link.timestamp),
                            delta_ms: Self.round2(deltaMs),
                            nominal_ms: Self.round2(nominalMs),
                            overrun_ms: Self.round2(overrun)
                        )
                    )
                    flushedAfterLastRecord = false
                }
            }
        }
        lastFrameTimestamp = link.timestamp
        lastTargetTimestamp = link.targetTimestamp
    }

    private func flushIfNeeded() {
        guard !flushedAfterLastRecord else { return }
        flush()
    }

    /// Finalize any in-flight interactions and atomically write NDJSON to `TZAMI_PROBE_OUT`.
    public func flush() {
        guard let outputURL else { return }
        let now = CACurrentMediaTime()

        if !pendingCommit.isEmpty {
            pendingDisplay.append(contentsOf: pendingCommit)
            pendingCommit.removeAll(keepingCapacity: true)
        }
        if !pendingDisplay.isEmpty {
            for item in pendingDisplay {
                let inpMs = max(item.inputDelayMs + item.processingMs, (now - item.tEvent) * 1000.0)
                interactions.append(
                    InteractionRecord(
                        kind: item.kind,
                        t_start_s: Self.round4(item.tEvent),
                        t_end_s: Self.round4(now),
                        input_delay_ms: Self.round2(item.inputDelayMs),
                        processing_ms: Self.round2(item.processingMs),
                        inp_ms: Self.round2(inpMs)
                    )
                )
            }
            pendingDisplay.removeAll(keepingCapacity: true)
        }

        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys]
        var lines: [String] = []
        lines.reserveCapacity(interactions.count + frames.count)
        for rec in interactions {
            if let data = try? enc.encode(rec), let s = String(data: data, encoding: .utf8) {
                lines.append(s)
            }
        }
        for rec in frames {
            if let data = try? enc.encode(rec), let s = String(data: data, encoding: .utf8) {
                lines.append(s)
            }
        }
        let body = lines.joined(separator: "\n") + (lines.isEmpty ? "" : "\n")
        try? Data(body.utf8).write(to: outputURL, options: .atomic)
        flushedAfterLastRecord = true
    }

    /// Reset state (primarily for unit tests).
    public func resetForTesting() {
        displayLink?.invalidate()
        displayLink = nil
        if let obs = beforeWaitingObserver {
            CFRunLoopRemoveObserver(CFRunLoopGetMain(), obs, .commonModes)
            beforeWaitingObserver = nil
        }
        if let name = darwinNotificationName {
            CFNotificationCenterRemoveObserver(
                CFNotificationCenterGetDarwinNotifyCenter(),
                Unmanaged.passUnretained(self).toOpaque(),
                CFNotificationName(name),
                nil
            )
            darwinNotificationName = nil
        }
        outputURL = nil
        installed = false
        flushedAfterLastRecord = false
        pendingCommit.removeAll()
        pendingDisplay.removeAll()
        interactions.removeAll()
        frames.removeAll()
        lastActivityTime = nil
        lastFrameTimestamp = nil
        lastTargetTimestamp = nil
    }

    private static func round2(_ v: Double) -> Double { (v * 100.0).rounded() / 100.0 }
    private static func round4(_ v: Double) -> Double { (v * 10000.0).rounded() / 10000.0 }
}
