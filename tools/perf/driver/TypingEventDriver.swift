import AppKit
import ApplicationServices
import CoreGraphics
import Foundation

/// Out-of-process macOS preflight + open-loop CGEvent typing/hover driver.
/// Never links against Spiti+.app.
struct PreflightResult: Encodable {
    let ax_trusted: Bool
    let screen_locked: Bool
    let display_asleep: Bool
    let load_avg_1m: Double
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

func runPreflight() -> Int32 {
    let axTrusted = AXIsProcessTrusted()
    let session = CGSessionCopyCurrentDictionary() as? [String: Any]
    let screenLocked = (session?["CGSSessionScreenIsLocked"] as? Int ?? 0) == 1
    let displayAsleep = CGDisplayIsAsleep(CGMainDisplayID()) != 0
    let load1m = currentLoadAvg1m()
    let ready = axTrusted && !screenLocked && !displayAsleep

    let result = PreflightResult(
        ax_trusted: axTrusted,
        screen_locked: screenLocked,
        display_asleep: displayAsleep,
        load_avg_1m: (load1m * 100).rounded() / 100,
        ready: ready
    )
    if let data = try? JSONEncoder().encode(result), let str = String(data: data, encoding: .utf8) {
        print(str)
        fflush(stdout)
    }
    return ready ? 0 : 2
}

/// US ANSI keycodes for lowercase ASCII letters and space (avoids keyboard-layout ambiguity).
let asciiKeycodeMap: [Character: CGKeyCode] = [
    "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7,
    "c": 8, "v": 9, "b": 11, "q": 12, "w": 13, "e": 14, "r": 15,
    "y": 16, "t": 17, "1": 18, "2": 19, "3": 20, "4": 21, "6": 22,
    "5": 23, "9": 25, "7": 26, "8": 28, "0": 29, "o": 31, "u": 32,
    "i": 34, "p": 35, "l": 37, "j": 38, "k": 40, "n": 45, "m": 46,
    " ": 49,
]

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
    if let app = NSRunningApplication(processIdentifier: pid) {
        app.activate(options: [.activateAllWindows, .activateIgnoringOtherApps])
    }
}

func isFrontmost(pid: pid_t) -> Bool {
    let axApp = AXUIElementCreateApplication(pid)
    var value: CFTypeRef?
    if AXUIElementCopyAttributeValue(axApp, kAXFrontmostAttribute as CFString, &value) == .success,
       let boolVal = value as? Bool {
        return boolVal
    }
    return NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
}

func runDrive(pid: pid_t, chars: Int, cadenceMs: Double, hoverStride: Int, warmupChars: Int) -> Int32 {
    guard AXIsProcessTrusted() else {
        let res = DriveResult(chars_sent: 0, hover_events_sent: 0, cadence_ms: cadenceMs, duration_s: 0, aborted_reason: "ax_not_trusted")
        if let data = try? JSONEncoder().encode(res), let str = String(data: data, encoding: .utf8) {
            print(str)
        }
        return 2
    }

    guard NSRunningApplication(processIdentifier: pid) != nil else {
        let res = DriveResult(chars_sent: 0, hover_events_sent: 0, cadence_ms: cadenceMs, duration_s: 0, aborted_reason: "pid_not_found")
        if let data = try? JSONEncoder().encode(res), let str = String(data: data, encoding: .utf8) {
            print(str)
        }
        return 3
    }

    setFrontmost(pid: pid)
    let deadline = Date().addingTimeInterval(3.0)
    while Date() < deadline {
        if isFrontmost(pid: pid) {
            break
        }
        Thread.sleep(forTimeInterval: 0.05)
        setFrontmost(pid: pid)
    }
    if !isFrontmost(pid: pid) {
        let res = DriveResult(chars_sent: 0, hover_events_sent: 0, cadence_ms: cadenceMs, duration_s: 0, aborted_reason: "failed_to_focus_target")
        if let data = try? JSONEncoder().encode(res), let str = String(data: data, encoding: .utf8) {
            print(str)
        }
        return 4
    }

    let source = CGEventSource(stateID: .hidSystemState)
    let corpus = Array("the quick brown fox jumps over the lazy dog while editing household notes smoothly ")
    let totalKeys = warmupChars + chars
    let cadenceSec = cadenceMs / 1000.0
    let winRect = windowBounds(for: pid)

    var sent = 0
    var hovers = 0
    var aborted: String? = nil

    let startWall = CFAbsoluteTimeGetCurrent()
    for i in 0..<totalKeys {
        // Open-loop schedule: sleep only until the scheduled wall-clock timestamp.
        let scheduled = startWall + Double(i) * cadenceSec
        let now = CFAbsoluteTimeGetCurrent()
        if scheduled > now {
            Thread.sleep(forTimeInterval: scheduled - now)
        }

        // Frontmost-app guard: abort immediately if user clicks away or snoozes.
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
            down.post(tap: .cghidEventTap)
            up.post(tap: .cghidEventTap)
            sent += 1
        }

        // Optional interleaved mouse-hover sweep over the editor window to stress Catalyst hit-testing.
        if hoverStride > 0, (i % hoverStride) == 0, let rect = winRect {
            let phase = Double((i / hoverStride) % 10) / 10.0
            let pt = CGPoint(
                x: rect.minX + rect.width * (0.45 + 0.3 * phase),
                y: rect.minY + rect.height * (0.35 + 0.3 * (1.0 - phase))
            )
            if let move = CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: pt, mouseButton: .left) {
                move.post(tap: .cghidEventTap)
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
    if let idx = args.firstIndex(of: "--activate"), idx + 1 < args.count, let pid = pid_t(args[idx + 1]) {
        setFrontmost(pid: pid)
        return 0
    }
    var pid: pid_t = 0
    var chars = 120
    var cadenceMs = 65.0
    var hoverStride = 0
    var warmupChars = 10

    var idx = 1
    while idx < args.count {
        switch args[idx] {
        case "--pid":
            idx += 1; if idx < args.count { pid = pid_t(args[idx]) ?? 0 }
        case "--chars":
            idx += 1; if idx < args.count { chars = Int(args[idx]) ?? 120 }
        case "--cadence-ms":
            idx += 1; if idx < args.count { cadenceMs = Double(args[idx]) ?? 65.0 }
        case "--hover-stride":
            idx += 1; if idx < args.count { hoverStride = Int(args[idx]) ?? 0 }
        case "--warmup":
            idx += 1; if idx < args.count { warmupChars = Int(args[idx]) ?? 10 }
        default:
            break
        }
        idx += 1
    }
    guard pid > 0 else {
        fputs("Usage: TypingEventDriver --preflight | --pid <PID> [--chars 120] [--cadence-ms 65] [--hover-stride 0] [--warmup 10]\n", stderr)
        return 1
    }
    return runDrive(pid: pid, chars: chars, cadenceMs: cadenceMs, hoverStride: hoverStride, warmupChars: warmupChars)
}

exit(main())
