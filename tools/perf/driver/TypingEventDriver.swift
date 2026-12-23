import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import QuartzCore

/// Out-of-process macOS preflight + human-yielding open-loop CGEvent typing/hover driver.
/// - Uses `.privateState` + `eventSourceUserData` magic tag + `postToPid(pid)` so synthetic
///   keystrokes never inherit physical modifier keys and never leak into another window.
/// - Runs a `.listenOnly` CGEventTap during the burst: any untagged human key press or
///   mouse move > 8px immediately yields and aborts the burst cleanly.
let syntheticMagicTag: Int64 = 0x5350495449 // "SPITI"

struct PreflightResult: Encodable {
    let ax_trusted: Bool
    let can_post_events: Bool
    let can_monitor_input: Bool
    let screen_locked: Bool
    let display_asleep: Bool
    let load_avg_1m: Double
    let hid_idle_s: Double
    let ready: Bool
}

struct DriveResult: Encodable {
    let chars_sent: Int
    let hover_events_sent: Int
    let cadence_ms: Double
    let duration_s: Double
    let aborted_reason: String?
}

func currentLoadAvg1m() -> Double {
    var loads = [Double](repeating: 0, count: 3)
    let count = getloadavg(&loads, 3)
    return count > 0 ? loads[0] : -1
}

func currentHIDIdleSeconds() -> Double {
    let idle = CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: CGEventType(rawValue: ~0)!)
    return (idle * 100).rounded() / 100
}

func runPreflight() -> Int32 {
    let axTrusted = AXIsProcessTrusted()
    let canPostEvents = CGPreflightPostEventAccess()
    let canMonitorInput = CGPreflightListenEventAccess()
    let session = CGSessionCopyCurrentDictionary() as? [String: Any]
    let screenLocked = (session?["CGSSessionScreenIsLocked"] as? Int ?? 0) == 1
    let displayAsleep = CGDisplayIsAsleep(CGMainDisplayID()) != 0
    let load1m = currentLoadAvg1m()
    let idleS = currentHIDIdleSeconds()
    let ready = axTrusted && canPostEvents && canMonitorInput && !screenLocked && !displayAsleep

    let result = PreflightResult(
        ax_trusted: axTrusted,
        can_post_events: canPostEvents,
        can_monitor_input: canMonitorInput,
        screen_locked: screenLocked,
        display_asleep: displayAsleep,
        load_avg_1m: (load1m * 100).rounded() / 100,
        hid_idle_s: idleS,
        ready: ready
    )
    if let data = try? JSONEncoder().encode(result), let str = String(data: data, encoding: .utf8) {
        print(str)
        fflush(stdout)
    }
    return ready ? 0 : 2
}

/// US ANSI keycodes for lowercase ASCII letters, digits, space, and punctuation.
let asciiKeycodeMap: [Character: CGKeyCode] = [
    "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7,
    "c": 8, "v": 9, "b": 11, "q": 12, "w": 13, "e": 14, "r": 15,
    "y": 16, "t": 17, "1": 18, "2": 19, "3": 20, "4": 21, "6": 22,
    "5": 23, "9": 25, "7": 26, "8": 28, "0": 29, "o": 31, "u": 32,
    "i": 34, "p": 35, "l": 37, "j": 38, "k": 40, "n": 45, "m": 46,
    ".": 47, " ": 49,
]

let keycodeBackspace: CGKeyCode = 51
let keycodeKeyA: CGKeyCode = 0
let keycodeKeyP: CGKeyCode = 35

struct OmnibarEventLog: Encodable {
    let seq: Int
    let phase: String
    let kind: String
    let expected_query_len: Int
    let is_command_mode: Bool
    let measured: Bool
    let scheduled_t: Double
    let posted_t: Double
}

func postKey(source: CGEventSource?, pid: pid_t, keycode: CGKeyCode, flags: CGEventFlags = []) -> Bool {
    guard let down = CGEvent(keyboardEventSource: source, virtualKey: keycode, keyDown: true),
          let up = CGEvent(keyboardEventSource: source, virtualKey: keycode, keyDown: false) else {
        return false
    }
    down.flags = flags
    up.flags = flags
    down.setIntegerValueField(.eventSourceUserData, value: syntheticMagicTag)
    up.setIntegerValueField(.eventSourceUserData, value: syntheticMagicTag)
    down.postToPid(pid)
    up.postToPid(pid)
    return true
}

func isSpitiTarget(pid: pid_t) -> Bool {
    NSRunningApplication(processIdentifier: pid)?.bundleIdentifier == "app.pfer.spiti"
}

func openLauncher(pid: pid_t) -> Int32 {
    guard AXIsProcessTrusted() else { return 2 }
    guard isSpitiTarget(pid: pid) else { return 3 }
    setFrontmost(pid: pid)
    let deadline = Date().addingTimeInterval(3.0)
    while Date() < deadline {
        if windowBounds(for: pid) != nil && isFrontmost(pid: pid) { break }
        Thread.sleep(forTimeInterval: 0.05)
        setFrontmost(pid: pid)
    }
    guard windowBounds(for: pid) != nil else { return 4 }
    let source = CGEventSource(stateID: .privateState)
    _ = postKey(source: source, pid: pid, keycode: keycodeKeyP, flags: .maskCommand)
    return 0
}

func runOmnibarDrive(pid: pid_t, cadenceMs: Double, eventsOutPath: String?) -> Int32 {
    guard AXIsProcessTrusted() else {
        let res = DriveResult(chars_sent: 0, hover_events_sent: 0, cadence_ms: cadenceMs, duration_s: 0, aborted_reason: "ax_not_trusted")
        if let data = try? JSONEncoder().encode(res), let str = String(data: data, encoding: .utf8) { print(str) }
        return 2
    }
    guard isSpitiTarget(pid: pid) else {
        let res = DriveResult(chars_sent: 0, hover_events_sent: 0, cadence_ms: cadenceMs, duration_s: 0, aborted_reason: "spiti_target_not_found")
        if let data = try? JSONEncoder().encode(res), let str = String(data: data, encoding: .utf8) { print(str) }
        return 3
    }

    setFrontmost(pid: pid)
    let deadline = Date().addingTimeInterval(3.0)
    while Date() < deadline {
        if isFrontmost(pid: pid) { break }
        Thread.sleep(forTimeInterval: 0.05)
        setFrontmost(pid: pid)
    }
    if !isFrontmost(pid: pid) {
        let res = DriveResult(chars_sent: 0, hover_events_sent: 0, cadence_ms: cadenceMs, duration_s: 0, aborted_reason: "failed_to_focus_target")
        if let data = try? JSONEncoder().encode(res), let str = String(data: data, encoding: .utf8) { print(str) }
        return 4
    }

    let humanWatcher = HumanInputWatcher()
    humanWatcher.start()
    defer { humanWatcher.stop() }

    let source = CGEventSource(stateID: .privateState)
    let cadenceSec = cadenceMs / 1000.0

    enum StepKind {
        case clear
        case typeChar(Character, phase: String, measured: Bool)
        case backspace(phase: String, measured: Bool)
        case pause(Double)
    }

    var plan: [StepKind] = []
    func appendWord(_ word: String, phase: String, measured: Bool) {
        for ch in word {
            plan.append(.typeChar(ch, phase: phase, measured: measured))
        }
    }

    // Warmup burst (unmeasured) to settle caches and SwiftUI view state
    appendWord("sp", phase: "warmup", measured: false)
    plan.append(.pause(0.15))
    plan.append(.clear)
    plan.append(.pause(0.18))

    // Phase 1: short_prefix (1-2 char broad matches)
    for word in ["p", "sp", "a", "pr", "s", "wo", "m", "co", "n", "re"] {
        appendWord(word, phase: "short_prefix", measured: true)
        plan.append(.pause(0.14))
        plan.append(.clear)
        plan.append(.pause(0.14))
    }

    // Phase 2: refinement (5-8 char narrowing queries)
    for word in ["project", "spiti", "search", "perform", "notes"] {
        appendWord(word, phase: "refinement", measured: true)
        plan.append(.pause(0.14))
        plan.append(.clear)
        plan.append(.pause(0.14))
    }

    // Phase 3: backspace_broaden (type selective query, then backspace down to 1 char)
    for word in ["project", "perform", "archite"] {
        appendWord(word, phase: "refinement", measured: true)
        plan.append(.pause(0.14))
        for _ in 0..<(word.count - 1) {
            plan.append(.backspace(phase: "backspace_broaden", measured: true))
        }
        plan.append(.pause(0.14))
        plan.append(.clear)
        plan.append(.pause(0.14))
    }

    // Phase 4: command_mode (> prefix + command typing)
    for word in [">cop", ">set", ">new", ">spl"] {
        appendWord(word, phase: "command_mode", measured: true)
        plan.append(.pause(0.14))
        plan.append(.clear)
        plan.append(.pause(0.14))
    }

    var eventLogs: [OmnibarEventLog] = []
    var seq = 0
    var sentQueryMutations = 0
    var currentQueryLen = 0
    var currentIsCommand = false
    var aborted: String? = nil

    let startWall = CACurrentMediaTime()
    var nextScheduled = startWall

    for step in plan {
        if let humanWhy = humanWatcher.reason {
            aborted = humanWhy
            break
        }
        if !isFrontmost(pid: pid) {
            aborted = "focus_lost_at_seq_\(seq)"
            break
        }

        switch step {
        case .pause(let secs):
            nextScheduled = max(nextScheduled, CACurrentMediaTime()) + secs
            let wait = nextScheduled - CACurrentMediaTime()
            if wait > 0 { Thread.sleep(forTimeInterval: wait) }

        case .clear:
            let now = CACurrentMediaTime()
            if nextScheduled > now { Thread.sleep(forTimeInterval: nextScheduled - now) }
            if currentQueryLen > 0 {
                _ = postKey(source: source, pid: pid, keycode: keycodeKeyA, flags: .maskCommand)
                Thread.sleep(forTimeInterval: 0.025)
                let sched = CACurrentMediaTime()
                if postKey(source: source, pid: pid, keycode: keycodeBackspace) {
                    let posted = CACurrentMediaTime()
                    seq += 1
                    currentQueryLen = 0
                    currentIsCommand = false
                    sentQueryMutations += 1
                    eventLogs.append(OmnibarEventLog(
                        seq: seq,
                        phase: "clear",
                        kind: "clear",
                        expected_query_len: 0,
                        is_command_mode: false,
                        measured: false,
                        scheduled_t: sched,
                        posted_t: posted
                    ))
                }
            }
            nextScheduled = CACurrentMediaTime() + cadenceSec

        case .typeChar(let ch, let phase, let measured):
            let now = CACurrentMediaTime()
            if nextScheduled > now { Thread.sleep(forTimeInterval: nextScheduled - now) }
            let sched = nextScheduled
            let keycode: CGKeyCode
            let flags: CGEventFlags
            if ch == ">" {
                keycode = 47 // '.' key with Shift -> '>'
                flags = .maskShift
            } else if let mapped = asciiKeycodeMap[ch] {
                keycode = mapped
                flags = []
            } else {
                continue
            }
            if postKey(source: source, pid: pid, keycode: keycode, flags: flags) {
                let posted = CACurrentMediaTime()
                seq += 1
                if currentQueryLen == 0 && ch == ">" {
                    currentIsCommand = true
                }
                currentQueryLen += 1
                sentQueryMutations += 1
                eventLogs.append(OmnibarEventLog(
                    seq: seq,
                    phase: phase,
                    kind: "char",
                    expected_query_len: currentQueryLen,
                    is_command_mode: currentIsCommand,
                    measured: measured,
                    scheduled_t: sched,
                    posted_t: posted
                ))
            }
            nextScheduled += cadenceSec

        case .backspace(let phase, let measured):
            let now = CACurrentMediaTime()
            if nextScheduled > now { Thread.sleep(forTimeInterval: nextScheduled - now) }
            let sched = nextScheduled
            if postKey(source: source, pid: pid, keycode: keycodeBackspace) {
                let posted = CACurrentMediaTime()
                seq += 1
                currentQueryLen = max(0, currentQueryLen - 1)
                if currentQueryLen == 0 {
                    currentIsCommand = false
                }
                sentQueryMutations += 1
                eventLogs.append(OmnibarEventLog(
                    seq: seq,
                    phase: phase,
                    kind: "backspace",
                    expected_query_len: currentQueryLen,
                    is_command_mode: currentIsCommand,
                    measured: measured,
                    scheduled_t: sched,
                    posted_t: posted
                ))
            }
            nextScheduled += cadenceSec
        }
    }

    let duration = CACurrentMediaTime() - startWall
    if let eventsOutPath, !eventsOutPath.isEmpty {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted]
        if let data = try? encoder.encode(eventLogs) {
            try? data.write(to: URL(fileURLWithPath: eventsOutPath), options: .atomic)
        }
    }

    let res = DriveResult(
        chars_sent: sentQueryMutations,
        hover_events_sent: 0,
        cadence_ms: cadenceMs,
        duration_s: (duration * 1000).rounded() / 1000,
        aborted_reason: aborted
    )
    if let data = try? JSONEncoder().encode(res), let str = String(data: data, encoding: .utf8) {
        print(str)
        fflush(stdout)
    }
    return aborted == nil ? 0 : 5
}

func windowBounds(for pid: pid_t) -> CGRect? {
    guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
        return nil
    }
    var best: CGRect?
    for win in list {
        guard let ownerPID = win[kCGWindowOwnerPID as String] as? pid_t, ownerPID == pid else { continue }
        guard let layer = win[kCGWindowLayer as String] as? Int, layer == 0 else { continue }
        guard let boundsDict = win[kCGWindowBounds as String] as? [String: Any],
              let rect = CGRect(dictionaryRepresentation: boundsDict as CFDictionary),
              rect.width >= 300, rect.height >= 200 else { continue }
        if best == nil || (rect.width * rect.height) > (best!.width * best!.height) {
            best = rect
        }
    }
    return best
}

func setFrontmost(pid: pid_t) {
    let axApp = AXUIElementCreateApplication(pid)
    AXUIElementSetAttributeValue(axApp, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
    var windowsRef: CFTypeRef?
    if AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &windowsRef) == .success,
       let windows = windowsRef as? [AXUIElement],
       let firstWin = windows.first {
        AXUIElementPerformAction(firstWin, kAXRaiseAction as CFString)
    }
    if let app = NSRunningApplication(processIdentifier: pid) {
        app.activate(options: [.activateAllWindows, .activateIgnoringOtherApps])
    }
}

func isFrontmost(pid: pid_t) -> Bool {
    // Query WindowServer directly (non-blocking, front-to-back Z-order, no RunLoop cache
    // and no synchronous AX IPC into the target app's main thread).
    if let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] {
        for win in list {
            guard let layer = win[kCGWindowLayer as String] as? Int, layer == 0 else { continue }
            guard let ownerPID = win[kCGWindowOwnerPID as String] as? pid_t else { continue }
            guard let boundsDict = win[kCGWindowBounds as String] as? [String: Any],
                  let rect = CGRect(dictionaryRepresentation: boundsDict as CFDictionary),
                  rect.width >= 50, rect.height >= 50 else { continue }
            return ownerPID == pid
        }
    }
    return NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
}

/// Passive `.listenOnly` CGEventTap that detects untagged physical human input during a burst.
final class HumanInputWatcher {
    private let lock = NSLock()
    private var interruptedReason: String?
    private var lastHumanMousePos: CGPoint?
    private var tap: CFMachPort?
    private var thread: Thread?

    var reason: String? {
        lock.lock()
        defer { lock.unlock() }
        return interruptedReason
    }

    private func recordInterruption(_ why: String) {
        lock.lock()
        if interruptedReason == nil {
            interruptedReason = why
        }
        lock.unlock()
    }

    func start() {
        let t = Thread { [weak self] in
            guard let self else { return }
            let mask: CGEventMask =
                (1 << CGEventType.keyDown.rawValue)
                | (1 << CGEventType.leftMouseDown.rawValue)
                | (1 << CGEventType.rightMouseDown.rawValue)
                | (1 << CGEventType.mouseMoved.rawValue)
                | (1 << CGEventType.scrollWheel.rawValue)
            let refcon = Unmanaged.passUnretained(self).toOpaque()
            let cb: CGEventTapCallBack = { _, type, event, userInfo in
                guard let userInfo else { return Unmanaged.passUnretained(event) }
                if event.getIntegerValueField(.eventSourceUserData) == syntheticMagicTag {
                    return Unmanaged.passUnretained(event)
                }
                let watcher = Unmanaged<HumanInputWatcher>.fromOpaque(userInfo).takeUnretainedValue()
                switch type {
                case .keyDown:
                    let keycode = event.getIntegerValueField(.keyboardEventKeycode)
                    watcher.recordInterruption("human_keydown_\(keycode)")
                case .leftMouseDown, .rightMouseDown:
                    watcher.recordInterruption("human_mouse_click")
                case .scrollWheel:
                    watcher.recordInterruption("human_scroll")
                case .mouseMoved:
                    let loc = event.location
                    if let prev = watcher.lastHumanMousePos {
                        let dist = hypot(loc.x - prev.x, loc.y - prev.y)
                        if dist > 8.0 {
                            watcher.recordInterruption("human_mouse_move")
                        }
                    } else {
                        watcher.lastHumanMousePos = loc
                    }
                default:
                    break
                }
                return Unmanaged.passUnretained(event)
            }
            guard let port = CGEvent.tapCreate(
                tap: .cgSessionEventTap,
                place: .headInsertEventTap,
                options: .listenOnly,
                eventsOfInterest: mask,
                callback: cb,
                userInfo: refcon
            ) else { return }
            self.tap = port
            let src = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0)
            CFRunLoopAddSource(CFRunLoopGetCurrent(), src, .commonModes)
            CGEvent.tapEnable(tap: port, enable: true)
            CFRunLoopRun()
        }
        t.start()
        self.thread = t
    }

    func stop() {
        if let port = tap {
            CGEvent.tapEnable(tap: port, enable: false)
        }
    }
}

func runDrive(pid: pid_t, chars: Int, cadenceMs: Double, hoverStride: Int, warmupChars: Int) -> Int32 {
    guard AXIsProcessTrusted() else {
        let res = DriveResult(chars_sent: 0, hover_events_sent: 0, cadence_ms: cadenceMs, duration_s: 0, aborted_reason: "ax_not_trusted")
        if let data = try? JSONEncoder().encode(res), let str = String(data: data, encoding: .utf8) { print(str) }
        return 2
    }
    guard isSpitiTarget(pid: pid) else {
        let res = DriveResult(chars_sent: 0, hover_events_sent: 0, cadence_ms: cadenceMs, duration_s: 0, aborted_reason: "spiti_target_not_found")
        if let data = try? JSONEncoder().encode(res), let str = String(data: data, encoding: .utf8) { print(str) }
        return 3
    }

    setFrontmost(pid: pid)
    let deadline = Date().addingTimeInterval(3.0)
    while Date() < deadline {
        if isFrontmost(pid: pid) { break }
        Thread.sleep(forTimeInterval: 0.05)
        setFrontmost(pid: pid)
    }
    if !isFrontmost(pid: pid) {
        let res = DriveResult(chars_sent: 0, hover_events_sent: 0, cadence_ms: cadenceMs, duration_s: 0, aborted_reason: "failed_to_focus_target")
        if let data = try? JSONEncoder().encode(res), let str = String(data: data, encoding: .utf8) { print(str) }
        return 4
    }

    let humanWatcher = HumanInputWatcher()
    humanWatcher.start()
    defer { humanWatcher.stop() }

    // Isolated privateState prevents inheriting physical Cmd/Opt/Ctrl modifiers.
    let source = CGEventSource(stateID: .privateState)
    let corpus = Array("the quick brown fox jumps over the lazy dog while editing household notes smoothly ")
    let totalKeys = warmupChars + chars
    let cadenceSec = cadenceMs / 1000.0
    let winRect = windowBounds(for: pid)

    var sent = 0
    var hovers = 0
    var aborted: String? = nil

    let startWall = CFAbsoluteTimeGetCurrent()
    for i in 0..<totalKeys {
        let scheduled = startWall + Double(i) * cadenceSec
        let now = CFAbsoluteTimeGetCurrent()
        if scheduled > now {
            Thread.sleep(forTimeInterval: scheduled - now)
        }

        if let humanWhy = humanWatcher.reason {
            aborted = humanWhy
            break
        }
        if !isFrontmost(pid: pid) {
            aborted = "focus_lost_at_key_\(i)"
            break
        }

        let ch = corpus[i % corpus.count]
        guard let keycode = asciiKeycodeMap[ch] else { continue }
        if let down = CGEvent(keyboardEventSource: source, virtualKey: keycode, keyDown: true),
           let up = CGEvent(keyboardEventSource: source, virtualKey: keycode, keyDown: false) {
            down.flags = []
            up.flags = []
            down.setIntegerValueField(.eventSourceUserData, value: syntheticMagicTag)
            up.setIntegerValueField(.eventSourceUserData, value: syntheticMagicTag)
            // Post directly to Spiti's PID so keys can never leak into another app.
            down.postToPid(pid)
            up.postToPid(pid)
            sent += 1
        }

        if hoverStride > 0, (i % hoverStride) == 0, let rect = winRect {
            let phase = Double((i / hoverStride) % 10) / 10.0
            let pt = CGPoint(
                x: rect.minX + rect.width * (0.45 + 0.3 * phase),
                y: rect.minY + rect.height * (0.35 + 0.3 * (1.0 - phase))
            )
            if let move = CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: pt, mouseButton: .left) {
                move.setIntegerValueField(.eventSourceUserData, value: syntheticMagicTag)
                move.postToPid(pid)
                hovers += 1
            }
        }
    }
    let duration = CFAbsoluteTimeGetCurrent() - startWall

    let res = DriveResult(
        chars_sent: sent,
        hover_events_sent: hovers,
        cadence_ms: cadenceMs,
        duration_s: (duration * 1000).rounded() / 1000,
        aborted_reason: aborted
    )
    if let data = try? JSONEncoder().encode(res), let str = String(data: data, encoding: .utf8) {
        print(str)
        fflush(stdout)
    }
    return aborted == nil ? 0 : 5
}

func main() -> Int32 {
    let args = CommandLine.arguments
    if args.contains("--preflight") {
        return runPreflight()
    }
    if args.contains("--hid-idle") {
        print(currentHIDIdleSeconds())
        fflush(stdout)
        return 0
    }
    if let idx = args.firstIndex(of: "--activate"), idx + 1 < args.count, let pid = pid_t(args[idx + 1]) {
        guard isSpitiTarget(pid: pid) else { return 3 }
        setFrontmost(pid: pid)
        return 0
    }
    if let idx = args.firstIndex(of: "--open-launcher"), idx + 1 < args.count, let pid = pid_t(args[idx + 1]) {
        return openLauncher(pid: pid)
    }
    var pid: pid_t = 0
    var mode = "editor"
    var chars = 120
    var cadenceMs = 65.0
    var hoverStride = 0
    var warmupChars = 10
    var eventsOutPath: String? = nil

    var idx = 1
    while idx < args.count {
        switch args[idx] {
        case "--pid":
            idx += 1; if idx < args.count { pid = pid_t(args[idx]) ?? 0 }
        case "--mode":
            idx += 1; if idx < args.count { mode = args[idx] }
        case "--chars":
            idx += 1; if idx < args.count { chars = Int(args[idx]) ?? 120 }
        case "--cadence-ms":
            idx += 1; if idx < args.count { cadenceMs = Double(args[idx]) ?? 65.0 }
        case "--hover-stride":
            idx += 1; if idx < args.count { hoverStride = Int(args[idx]) ?? 0 }
        case "--warmup":
            idx += 1; if idx < args.count { warmupChars = Int(args[idx]) ?? 10 }
        case "--events-out":
            idx += 1; if idx < args.count { eventsOutPath = args[idx] }
        default:
            break
        }
        idx += 1
    }
    guard pid > 0 else {
        fputs("Usage: TypingEventDriver --preflight | --hid-idle | --activate <PID> | --open-launcher <PID> | --pid <PID> [--mode editor|omnibar] [--chars 120] [--cadence-ms 65] [--hover-stride 0] [--warmup 10] [--events-out <path>]\n", stderr)
        return 1
    }
    if mode == "omnibar" {
        return runOmnibarDrive(pid: pid, cadenceMs: cadenceMs, eventsOutPath: eventsOutPath)
    }
    return runDrive(pid: pid, chars: chars, cadenceMs: cadenceMs, hoverStride: hoverStride, warmupChars: warmupChars)
}

let status = main()
if let statusPath = ProcessInfo.processInfo.environment["SPITI_TYPING_DRIVER_STATUS"] {
    do {
        try String(status).write(toFile: statusPath, atomically: true, encoding: .utf8)
    } catch {
        fputs("Could not write driver exit status: \(error)\n", stderr)
        exit(1)
    }
}
exit(status)
