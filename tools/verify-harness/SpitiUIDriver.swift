import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import QuartzCore

/// Unified out-of-process macOS UI driver for Spiti+ visible verification and macrobenchmarks.
/// - Uses `.privateState` event source, `syntheticMagicTag`, and `.listenOnly` `HumanInputWatcher`
///   so synthetic input never inherits physical modifiers and yields immediately on human input.
/// - Uses non-blocking WindowServer Z-order (`CGWindowListCopyWindowInfo`) for frontmost checks
///   (never synchronous `AXUIElementCopyAttributeValue(..., kAXFrontmostAttribute)` IPC).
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

struct WindowInfoResult: Encodable {
    let found: Bool
    let window_id: UInt32
    let x: Double
    let y: Double
    let width: Double
    let height: Double
}

struct AXRect: Encodable {
    let x: Double
    let y: Double
    let width: Double
    let height: Double
}

struct AXEditorState: Encodable {
    let found: Bool
    let text_area_count: Int
    let focused: Bool
    let value: String
    let selected_location: Int
    let selected_length: Int
    let frame: AXRect?
    let alert_texts: [String]
}

struct KeyEventLog: Encodable {
    let ts_utc: String
    let mono_ms: Int64
    let event: String
    let detail: String
    let selected_location: Int?
    let selected_length: Int?
}

struct TypeStreamResult: Encodable {
    let chars_sent: Int
    let cadence_ms: Double
    let start_utc: String
    let end_utc: String
    let start_mono_ms: Int64
    let end_mono_ms: Int64
    let aborted_reason: String?
}

struct ClearActionResult: Encodable {
    let ok: Bool
    let cmd_a_utc: String
    let cmd_a_mono_ms: Int64
    let delete_utc: String
    let delete_mono_ms: Int64
    let before: AXEditorState
    let selected: AXEditorState
    let after: AXEditorState
}

let isoFormatter: ISO8601DateFormatter = {
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return f
}()

func nowUTC() -> String {
    isoFormatter.string(from: Date())
}

func nowMonoMs() -> Int64 {
    Int64((ProcessInfo.processInfo.systemUptime * 1000.0).rounded())
}

func printJSON<T: Encodable>(_ value: T) {
    let enc = JSONEncoder()
    enc.outputFormatting = [.sortedKeys]
    if let data = try? enc.encode(value), let str = String(data: data, encoding: .utf8) {
        print(str)
        fflush(stdout)
    }
}

func appendJSONL<T: Encodable>(_ value: T, to handle: FileHandle?) {
    guard let handle else { return }
    let enc = JSONEncoder()
    enc.outputFormatting = [.sortedKeys]
    if var data = try? enc.encode(value) {
        data.append(0x0A)
        try? handle.write(contentsOf: data)
    }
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

func runRequestPermissions() -> Int32 {
    let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
    let axTrusted = AXIsProcessTrustedWithOptions(options)
    let listenAccess = CGRequestListenEventAccess()
    RunLoop.current.run(until: Date().addingTimeInterval(0.5))
    printJSON([
        "ax_trusted": axTrusted,
        "listen_event_access": listenAccess,
    ])
    return (axTrusted && listenAccess) ? 0 : 2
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

    printJSON(PreflightResult(
        ax_trusted: axTrusted,
        can_post_events: canPostEvents,
        can_monitor_input: canMonitorInput,
        screen_locked: screenLocked,
        display_asleep: displayAsleep,
        load_avg_1m: (load1m * 100).rounded() / 100,
        hid_idle_s: idleS,
        ready: ready
    ))
    return ready ? 0 : 2
}

/// US ANSI keycodes with optional shift flag.
struct KeyStroke {
    let keycode: CGKeyCode
    let shift: Bool
}

let keycodeKeyA: CGKeyCode = 0
let keycodeKeyP: CGKeyCode = 35
let keycodeBackspace: CGKeyCode = 51

let asciiKeyMap: [Character: KeyStroke] = {
    var m: [Character: KeyStroke] = [
        "a": KeyStroke(keycode: 0, shift: false),
        "s": KeyStroke(keycode: 1, shift: false),
        "d": KeyStroke(keycode: 2, shift: false),
        "f": KeyStroke(keycode: 3, shift: false),
        "h": KeyStroke(keycode: 4, shift: false),
        "g": KeyStroke(keycode: 5, shift: false),
        "z": KeyStroke(keycode: 6, shift: false),
        "x": KeyStroke(keycode: 7, shift: false),
        "c": KeyStroke(keycode: 8, shift: false),
        "v": KeyStroke(keycode: 9, shift: false),
        "b": KeyStroke(keycode: 11, shift: false),
        "q": KeyStroke(keycode: 12, shift: false),
        "w": KeyStroke(keycode: 13, shift: false),
        "e": KeyStroke(keycode: 14, shift: false),
        "r": KeyStroke(keycode: 15, shift: false),
        "y": KeyStroke(keycode: 16, shift: false),
        "t": KeyStroke(keycode: 17, shift: false),
        "1": KeyStroke(keycode: 18, shift: false),
        "2": KeyStroke(keycode: 19, shift: false),
        "3": KeyStroke(keycode: 20, shift: false),
        "4": KeyStroke(keycode: 21, shift: false),
        "6": KeyStroke(keycode: 22, shift: false),
        "5": KeyStroke(keycode: 23, shift: false),
        "=": KeyStroke(keycode: 24, shift: false),
        "9": KeyStroke(keycode: 25, shift: false),
        "7": KeyStroke(keycode: 26, shift: false),
        "-": KeyStroke(keycode: 27, shift: false),
        "8": KeyStroke(keycode: 28, shift: false),
        "0": KeyStroke(keycode: 29, shift: false),
        "]": KeyStroke(keycode: 30, shift: false),
        "o": KeyStroke(keycode: 31, shift: false),
        "u": KeyStroke(keycode: 32, shift: false),
        "[": KeyStroke(keycode: 33, shift: false),
        "i": KeyStroke(keycode: 34, shift: false),
        "p": KeyStroke(keycode: 35, shift: false),
        "\n": KeyStroke(keycode: 36, shift: false),
        "l": KeyStroke(keycode: 37, shift: false),
        "j": KeyStroke(keycode: 38, shift: false),
        "'": KeyStroke(keycode: 39, shift: false),
        "k": KeyStroke(keycode: 40, shift: false),
        ";": KeyStroke(keycode: 41, shift: false),
        "\\": KeyStroke(keycode: 42, shift: false),
        ",": KeyStroke(keycode: 43, shift: false),
        "/": KeyStroke(keycode: 44, shift: false),
        "n": KeyStroke(keycode: 45, shift: false),
        "m": KeyStroke(keycode: 46, shift: false),
        ".": KeyStroke(keycode: 47, shift: false),
        ">": KeyStroke(keycode: 47, shift: true),
        " ": KeyStroke(keycode: 49, shift: false),
        ":": KeyStroke(keycode: 41, shift: true),
        "_": KeyStroke(keycode: 27, shift: true),
        "!": KeyStroke(keycode: 18, shift: true),
        "(": KeyStroke(keycode: 25, shift: true),
        ")": KeyStroke(keycode: 29, shift: true),
    ]
    for ch in "abcdefghijklmnopqrstuvwxyz" {
        if let base = m[ch], let upper = ch.uppercased().first {
            m[upper] = KeyStroke(keycode: base.keycode, shift: true)
        }
    }
    return m
}()

func isSpitiTarget(pid: pid_t) -> Bool {
    NSRunningApplication(processIdentifier: pid)?.bundleIdentifier == "app.pfer.spiti"
}

func mainWindowInfo(for pid: pid_t, foremost: Bool = false) -> (id: UInt32, rect: CGRect)? {
    guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
        return nil
    }
    var best: (UInt32, CGRect)?
    for win in list {
        guard let ownerPID = win[kCGWindowOwnerPID as String] as? pid_t, ownerPID == pid else { continue }
        guard let layer = win[kCGWindowLayer as String] as? Int, layer == 0 else { continue }
        guard let wid = win[kCGWindowNumber as String] as? UInt32 else { continue }
        guard let boundsDict = win[kCGWindowBounds as String] as? [String: Any],
              let rect = CGRect(dictionaryRepresentation: boundsDict as CFDictionary),
              rect.width >= 300, rect.height >= 200 else { continue }
        if foremost { return (wid, rect) }
        if best == nil || (rect.width * rect.height) > (best!.1.width * best!.1.height) {
            best = (wid, rect)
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
        app.activate(options: [.activateAllWindows])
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

func ensureFrontmost(pid: pid_t, timeout: TimeInterval = 3.0) -> Bool {
    setFrontmost(pid: pid)
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if isFrontmost(pid: pid) { return true }
        Thread.sleep(forTimeInterval: 0.05)
        setFrontmost(pid: pid)
    }
    return isFrontmost(pid: pid)
}

func axString(_ elem: AXUIElement, _ attr: String) -> String? {
    var val: CFTypeRef?
    guard AXUIElementCopyAttributeValue(elem, attr as CFString, &val) == .success else { return nil }
    return val as? String
}

func axBool(_ elem: AXUIElement, _ attr: String) -> Bool {
    var val: CFTypeRef?
    guard AXUIElementCopyAttributeValue(elem, attr as CFString, &val) == .success else { return false }
    return (val as? Bool) ?? false
}

func axRange(_ elem: AXUIElement, _ attr: String) -> CFRange? {
    var val: CFTypeRef?
    guard AXUIElementCopyAttributeValue(elem, attr as CFString, &val) == .success, let v = val else { return nil }
    guard CFGetTypeID(v) == AXValueGetTypeID() else { return nil }
    let axVal = v as! AXValue
    var range = CFRange(location: 0, length: 0)
    if AXValueGetValue(axVal, .cfRange, &range) {
        return range
    }
    return nil
}

func axFrame(_ elem: AXUIElement) -> CGRect? {
    var posVal: CFTypeRef?
    var sizeVal: CFTypeRef?
    guard AXUIElementCopyAttributeValue(elem, kAXPositionAttribute as CFString, &posVal) == .success,
          AXUIElementCopyAttributeValue(elem, kAXSizeAttribute as CFString, &sizeVal) == .success,
          let pv = posVal, let sv = sizeVal,
          CFGetTypeID(pv) == AXValueGetTypeID(), CFGetTypeID(sv) == AXValueGetTypeID() else {
        return nil
    }
    var pt = CGPoint.zero
    var sz = CGSize.zero
    guard AXValueGetValue(pv as! AXValue, .cgPoint, &pt),
          AXValueGetValue(sv as! AXValue, .cgSize, &sz) else { return nil }
    return CGRect(origin: pt, size: sz)
}

func axChildren(_ elem: AXUIElement) -> [AXUIElement] {
    var val: CFTypeRef?
    guard AXUIElementCopyAttributeValue(elem, kAXChildrenAttribute as CFString, &val) == .success else { return [] }
    return (val as? [AXUIElement]) ?? []
}

func axWindows(_ app: AXUIElement) -> [AXUIElement] {
    var val: CFTypeRef?
    guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &val) == .success,
          let windows = val as? [AXUIElement], !windows.isEmpty else {
        return [app]
    }
    return windows
}

struct DiscoveredTextArea {
    let element: AXUIElement
    let value: String
    let frame: CGRect?
    let focused: Bool
    let selectedRange: CFRange?
}

func discoverEditorElements(for pid: pid_t) -> (areas: [DiscoveredTextArea], alerts: [String]) {
    let appElem = AXUIElementCreateApplication(pid)
    var areas: [DiscoveredTextArea] = []
    var alerts: [String] = []
    var queue: [AXUIElement] = axWindows(appElem)
    var visited = 0
    let maxNodes = 4000

    while !queue.isEmpty && visited < maxNodes {
        let elem = queue.removeFirst()
        visited += 1
        let role = axString(elem, kAXRoleAttribute) ?? ""
        if role == (kAXTextAreaRole as String) {
            let val = axString(elem, kAXValueAttribute) ?? ""
            let frame = axFrame(elem)
            let focused = axBool(elem, kAXFocusedAttribute)
            let range = axRange(elem, kAXSelectedTextRangeAttribute)
            areas.append(DiscoveredTextArea(element: elem, value: val, frame: frame, focused: focused, selectedRange: range))
        } else if role == "AXSheet" || role == "AXDialog" {
            var subq = axChildren(elem)
            while !subq.isEmpty {
                let s = subq.removeFirst()
                if axString(s, kAXRoleAttribute) == (kAXStaticTextRole as String),
                   let t = axString(s, kAXValueAttribute), !t.isEmpty {
                    alerts.append(t)
                }
                subq.append(contentsOf: axChildren(s))
            }
        }
        queue.append(contentsOf: axChildren(elem))
    }
    return (areas, alerts)
}

func choosePrimaryTextArea(_ areas: [DiscoveredTextArea]) -> DiscoveredTextArea? {
    if let focused = areas.first(where: { $0.focused && ($0.frame?.height ?? 0) >= 24 }) {
        return focused
    }
    return areas.max { lhs, rhs in
        let la = (lhs.frame?.width ?? 0) * (lhs.frame?.height ?? 0)
        let ra = (rhs.frame?.width ?? 0) * (rhs.frame?.height ?? 0)
        if abs(la - ra) > 10 { return la < ra }
        return lhs.value.count < rhs.value.count
    }
}

func readEditorState(pid: pid_t) -> (AXEditorState, DiscoveredTextArea?) {
    let (areas, alerts) = discoverEditorElements(for: pid)
    guard let primary = choosePrimaryTextArea(areas) else {
        return (AXEditorState(
            found: false,
            text_area_count: areas.count,
            focused: false,
            value: "",
            selected_location: -1,
            selected_length: 0,
            frame: nil,
            alert_texts: alerts
        ), nil)
    }
    let rect = primary.frame.map { AXRect(x: $0.minX, y: $0.minY, width: $0.width, height: $0.height) }
    let state = AXEditorState(
        found: true,
        text_area_count: areas.count,
        focused: primary.focused,
        value: primary.value,
        selected_location: primary.selectedRange?.location ?? -1,
        selected_length: primary.selectedRange?.length ?? 0,
        frame: rect,
        alert_texts: alerts
    )
    return (state, primary)
}

@discardableResult
func postKey(pid: pid_t, source: CGEventSource?, keycode: CGKeyCode, flags: CGEventFlags = []) -> Bool {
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

func postClick(pid: pid_t, source: CGEventSource?, point: CGPoint) {
    if let move = CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: point, mouseButton: .left),
       let down = CGEvent(mouseEventSource: source, mouseType: .leftMouseDown, mouseCursorPosition: point, mouseButton: .left),
       let up = CGEvent(mouseEventSource: source, mouseType: .leftMouseUp, mouseCursorPosition: point, mouseButton: .left) {
        move.setIntegerValueField(.eventSourceUserData, value: syntheticMagicTag)
        down.setIntegerValueField(.eventSourceUserData, value: syntheticMagicTag)
        up.setIntegerValueField(.eventSourceUserData, value: syntheticMagicTag)
        down.setIntegerValueField(.mouseEventClickState, value: 1)
        up.setIntegerValueField(.mouseEventClickState, value: 1)
        move.post(tap: .cghidEventTap)
        Thread.sleep(forTimeInterval: 0.05)
        down.post(tap: .cghidEventTap)
        Thread.sleep(forTimeInterval: 0.05)
        up.post(tap: .cghidEventTap)
    }
}

/// Passive `.listenOnly` CGEventTap that detects untagged physical human input.
final class HumanInputWatcher {
    private let lock = NSLock()
    private var interruptedReason: String?
    private var lastHumanMousePos: CGPoint?
    private var tap: CFMachPort?
    private var thread: Thread?
    private let tapStarted = DispatchSemaphore(value: 0)

    var reason: String? {
        lock.lock()
        defer { lock.unlock() }
        return interruptedReason
    }

    private func recordInterruption(_ why: String) {
        lock.lock()
        if interruptedReason == nil { interruptedReason = why }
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
                        if hypot(loc.x - prev.x, loc.y - prev.y) > 8.0 {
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
            ) else {
                self.tapStarted.signal()
                return
            }
            self.tap = port
            let src = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0)
            CFRunLoopAddSource(CFRunLoopGetCurrent(), src, .commonModes)
            CGEvent.tapEnable(tap: port, enable: true)
            self.tapStarted.signal()
            CFRunLoopRun()
        }
        t.start()
        self.thread = t
    }

    func waitUntilReady() -> Bool {
        tapStarted.wait(timeout: .now() + .seconds(2)) == .success && tap != nil
    }

    func stop() {
        if let port = tap { CGEvent.tapEnable(tap: port, enable: false) }
    }
}

// MARK: - Open-loop typing & omnibar benchmark modes

func openLauncher(pid: pid_t) -> Int32 {
    guard AXIsProcessTrusted() else { return 2 }
    guard isSpitiTarget(pid: pid) else { return 3 }
    setFrontmost(pid: pid)
    let deadline = Date().addingTimeInterval(3.0)
    while Date() < deadline {
        if mainWindowInfo(for: pid) != nil && isFrontmost(pid: pid) { break }
        Thread.sleep(forTimeInterval: 0.05)
        setFrontmost(pid: pid)
    }
    guard mainWindowInfo(for: pid) != nil else { return 4 }
    let source = CGEventSource(stateID: .privateState)
    postKey(pid: pid, source: source, keycode: keycodeKeyP, flags: .maskCommand)
    return 0
}

func runTypingDrive(pid: pid_t, chars: Int, cadenceMs: Double, hoverStride: Int, warmupChars: Int) -> Int32 {
    guard AXIsProcessTrusted() else {
        printJSON(DriveResult(chars_sent: 0, hover_events_sent: 0, cadence_ms: cadenceMs, duration_s: 0, aborted_reason: "ax_not_trusted"))
        return 2
    }
    guard isSpitiTarget(pid: pid) else {
        printJSON(DriveResult(chars_sent: 0, hover_events_sent: 0, cadence_ms: cadenceMs, duration_s: 0, aborted_reason: "spiti_target_not_found"))
        return 3
    }
    guard ensureFrontmost(pid: pid, timeout: 3.0) else {
        printJSON(DriveResult(chars_sent: 0, hover_events_sent: 0, cadence_ms: cadenceMs, duration_s: 0, aborted_reason: "failed_to_focus_target"))
        return 4
    }

    let humanWatcher = HumanInputWatcher()
    humanWatcher.start()
    defer { humanWatcher.stop() }

    let source = CGEventSource(stateID: .privateState)
    let corpus = Array("the quick brown fox jumps over the lazy dog while editing household notes smoothly ")
    let totalKeys = warmupChars + chars
    let cadenceSec = cadenceMs / 1000.0
    let winRect = mainWindowInfo(for: pid)?.rect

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
        guard let stroke = asciiKeyMap[ch] else { continue }
        let flags: CGEventFlags = stroke.shift ? .maskShift : []
        if postKey(pid: pid, source: source, keycode: stroke.keycode, flags: flags) {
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

    printJSON(DriveResult(
        chars_sent: sent,
        hover_events_sent: hovers,
        cadence_ms: cadenceMs,
        duration_s: (duration * 1000).rounded() / 1000,
        aborted_reason: aborted
    ))
    return aborted == nil ? 0 : 5
}

func runOmnibarDrive(pid: pid_t, cadenceMs: Double, eventsOutPath: String?) -> Int32 {
    guard AXIsProcessTrusted() else {
        printJSON(DriveResult(chars_sent: 0, hover_events_sent: 0, cadence_ms: cadenceMs, duration_s: 0, aborted_reason: "ax_not_trusted"))
        return 2
    }
    guard isSpitiTarget(pid: pid) else {
        printJSON(DriveResult(chars_sent: 0, hover_events_sent: 0, cadence_ms: cadenceMs, duration_s: 0, aborted_reason: "spiti_target_not_found"))
        return 3
    }
    guard ensureFrontmost(pid: pid, timeout: 3.0) else {
        printJSON(DriveResult(chars_sent: 0, hover_events_sent: 0, cadence_ms: cadenceMs, duration_s: 0, aborted_reason: "failed_to_focus_target"))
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
        for ch in word { plan.append(.typeChar(ch, phase: phase, measured: measured)) }
    }

    appendWord("sp", phase: "warmup", measured: false)
    plan.append(.pause(0.15))
    plan.append(.clear)
    plan.append(.pause(0.18))

    for word in ["p", "sp", "a", "pr", "s", "wo", "m", "co", "n", "re"] {
        appendWord(word, phase: "short_prefix", measured: true)
        plan.append(.pause(0.14))
        plan.append(.clear)
        plan.append(.pause(0.14))
    }
    for word in ["project", "spiti", "search", "perform", "notes"] {
        appendWord(word, phase: "refinement", measured: true)
        plan.append(.pause(0.14))
        plan.append(.clear)
        plan.append(.pause(0.14))
    }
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
                postKey(pid: pid, source: source, keycode: keycodeKeyA, flags: .maskCommand)
                Thread.sleep(forTimeInterval: 0.025)
                let sched = CACurrentMediaTime()
                if postKey(pid: pid, source: source, keycode: keycodeBackspace) {
                    let posted = CACurrentMediaTime()
                    seq += 1
                    currentQueryLen = 0
                    currentIsCommand = false
                    sentQueryMutations += 1
                    eventLogs.append(OmnibarEventLog(
                        seq: seq, phase: "clear", kind: "clear",
                        expected_query_len: 0, is_command_mode: false,
                        measured: false, scheduled_t: sched, posted_t: posted
                    ))
                }
            }
            nextScheduled = CACurrentMediaTime() + cadenceSec

        case .typeChar(let ch, let phase, let measured):
            let now = CACurrentMediaTime()
            if nextScheduled > now { Thread.sleep(forTimeInterval: nextScheduled - now) }
            let sched = nextScheduled
            guard let stroke = asciiKeyMap[ch] else { continue }
            let flags: CGEventFlags = stroke.shift ? .maskShift : []
            if postKey(pid: pid, source: source, keycode: stroke.keycode, flags: flags) {
                let posted = CACurrentMediaTime()
                seq += 1
                if currentQueryLen == 0 && ch == ">" { currentIsCommand = true }
                currentQueryLen += 1
                sentQueryMutations += 1
                eventLogs.append(OmnibarEventLog(
                    seq: seq, phase: phase, kind: "char",
                    expected_query_len: currentQueryLen, is_command_mode: currentIsCommand,
                    measured: measured, scheduled_t: sched, posted_t: posted
                ))
            }
            nextScheduled += cadenceSec

        case .backspace(let phase, let measured):
            let now = CACurrentMediaTime()
            if nextScheduled > now { Thread.sleep(forTimeInterval: nextScheduled - now) }
            let sched = nextScheduled
            if postKey(pid: pid, source: source, keycode: keycodeBackspace) {
                let posted = CACurrentMediaTime()
                seq += 1
                currentQueryLen = max(0, currentQueryLen - 1)
                if currentQueryLen == 0 { currentIsCommand = false }
                sentQueryMutations += 1
                eventLogs.append(OmnibarEventLog(
                    seq: seq, phase: phase, kind: "backspace",
                    expected_query_len: currentQueryLen, is_command_mode: currentIsCommand,
                    measured: measured, scheduled_t: sched, posted_t: posted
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

    printJSON(DriveResult(
        chars_sent: sentQueryMutations,
        hover_events_sent: 0,
        cadence_ms: cadenceMs,
        duration_s: (duration * 1000).rounded() / 1000,
        aborted_reason: aborted
    ))
    return aborted == nil ? 0 : 5
}

// MARK: - Concurrent editor & workflow modes

func runFocusEditor(pid: pid_t, caretMode: String) -> Int32 {
    guard AXIsProcessTrusted() else {
        fputs("ax_not_trusted\n", stderr)
        return 2
    }
    guard isSpitiTarget(pid: pid) else {
        fputs("spiti_target_not_found\n", stderr)
        return 3
    }
    guard ensureFrontmost(pid: pid) else {
        fputs("failed_to_focus_app\n", stderr)
        return 4
    }
    let source = CGEventSource(stateID: .privateState)
    let (_, primaryOpt) = readEditorState(pid: pid)
    guard let primary = primaryOpt else {
        fputs("no_ax_text_area_found\n", stderr)
        return 6
    }
    if !primary.focused {
        AXUIElementSetAttributeValue(primary.element, kAXFocusedAttribute as CFString, kCFBooleanTrue)
        Thread.sleep(forTimeInterval: 0.1)
    }
    let (stateAfterAX, _) = readEditorState(pid: pid)
    if !stateAfterAX.focused, let rect = primary.frame {
        let clickPt = CGPoint(x: rect.minX + min(rect.width * 0.5, 160), y: rect.minY + min(rect.height * 0.5, 40))
        postClick(pid: pid, source: source, point: clickPt)
        Thread.sleep(forTimeInterval: 0.15)
    }

    let (currentState, currentArea) = readEditorState(pid: pid)
    let valueNS = currentState.value as NSString
    let targetOffset: Int = {
        if caretMode == "start" { return 0 }
        if caretMode == "end" { return valueNS.length }
        if caretMode == "line1-end" {
            let nl = valueNS.range(of: "\n")
            return nl.location == NSNotFound ? valueNS.length : nl.location
        }
        if caretMode.hasPrefix("offset:"), let n = Int(caretMode.dropFirst("offset:".count)) {
            return max(0, min(n, valueNS.length))
        }
        return valueNS.length
    }()

    if let area = currentArea {
        var cfRange = CFRange(location: targetOffset, length: 0)
        if let axRangeVal = AXValueCreate(.cfRange, &cfRange) {
            AXUIElementSetAttributeValue(area.element, kAXSelectedTextRangeAttribute as CFString, axRangeVal)
            Thread.sleep(forTimeInterval: 0.08)
        }
    }

    let (checkState, _) = readEditorState(pid: pid)
    if checkState.selected_location != targetOffset {
        if caretMode == "end" {
            postKey(pid: pid, source: source, keycode: 125, flags: .maskCommand)
        } else if caretMode == "start" {
            postKey(pid: pid, source: source, keycode: 126, flags: .maskCommand)
        } else if caretMode == "line1-end" {
            postKey(pid: pid, source: source, keycode: 126, flags: .maskCommand)
            Thread.sleep(forTimeInterval: 0.05)
            postKey(pid: pid, source: source, keycode: 124, flags: .maskCommand)
        }
        Thread.sleep(forTimeInterval: 0.1)
    }

    let (finalState, _) = readEditorState(pid: pid)
    printJSON(finalState)
    return finalState.found ? 0 : 6
}

func runTypeStream(pid: pid_t, text: String, cadenceMs: Double, logPath: String?) -> Int32 {
    guard AXIsProcessTrusted() else {
        fputs("ax_not_trusted\n", stderr)
        return 2
    }
    guard isSpitiTarget(pid: pid) else {
        fputs("spiti_target_not_found\n", stderr)
        return 3
    }
    guard ensureFrontmost(pid: pid) else {
        fputs("failed_to_focus_target\n", stderr)
        return 4
    }

    var logHandle: FileHandle? = nil
    if let logPath {
        if !FileManager.default.fileExists(atPath: logPath) {
            FileManager.default.createFile(atPath: logPath, contents: nil)
        }
        logHandle = FileHandle(forWritingAtPath: logPath)
        logHandle?.seekToEndOfFile()
    }
    defer { try? logHandle?.close() }

    let humanWatcher = HumanInputWatcher()
    humanWatcher.start()
    defer { humanWatcher.stop() }

    let source = CGEventSource(stateID: .privateState)
    let chars = Array(text)
    let cadenceSec = cadenceMs / 1000.0
    var sent = 0
    var aborted: String? = nil

    let startUTC = nowUTC()
    let startMono = nowMonoMs()
    let startWall = CFAbsoluteTimeGetCurrent()

    for (i, ch) in chars.enumerated() {
        let scheduled = startWall + Double(i) * cadenceSec
        let now = CFAbsoluteTimeGetCurrent()
        if scheduled > now {
            Thread.sleep(forTimeInterval: scheduled - now)
        }
        if let why = humanWatcher.reason {
            aborted = why
            break
        }
        if !isFrontmost(pid: pid) {
            aborted = "focus_lost_at_key_\(i)"
            break
        }
        guard let stroke = asciiKeyMap[ch] else { continue }
        let flags: CGEventFlags = stroke.shift ? .maskShift : []
        postKey(pid: pid, source: source, keycode: stroke.keycode, flags: flags)
        sent += 1

        var selLoc: Int? = nil
        var selLen: Int? = nil
        if (i % 8) == 0 || i == chars.count - 1 {
            let (st, _) = readEditorState(pid: pid)
            if st.found {
                selLoc = st.selected_location
                selLen = st.selected_length
            }
        }
        appendJSONL(KeyEventLog(
            ts_utc: nowUTC(),
            mono_ms: nowMonoMs(),
            event: "key",
            detail: String(ch),
            selected_location: selLoc,
            selected_length: selLen
        ), to: logHandle)
    }

    let endUTC = nowUTC()
    let endMono = nowMonoMs()
    printJSON(TypeStreamResult(
        chars_sent: sent,
        cadence_ms: cadenceMs,
        start_utc: startUTC,
        end_utc: endUTC,
        start_mono_ms: startMono,
        end_mono_ms: endMono,
        aborted_reason: aborted
    ))
    return aborted == nil ? 0 : 5
}

func runSelectAllDelete(pid: pid_t, logPath: String?) -> Int32 {
    guard AXIsProcessTrusted() else {
        fputs("ax_not_trusted\n", stderr)
        return 2
    }
    guard isSpitiTarget(pid: pid) else {
        fputs("spiti_target_not_found\n", stderr)
        return 3
    }
    guard ensureFrontmost(pid: pid) else {
        fputs("failed_to_focus_target\n", stderr)
        return 4
    }

    var logHandle: FileHandle? = nil
    if let logPath {
        if !FileManager.default.fileExists(atPath: logPath) {
            FileManager.default.createFile(atPath: logPath, contents: nil)
        }
        logHandle = FileHandle(forWritingAtPath: logPath)
        logHandle?.seekToEndOfFile()
    }
    defer { try? logHandle?.close() }

    let (before, _) = readEditorState(pid: pid)
    guard before.focused, !before.value.isEmpty else { return 6 }
    let source = CGEventSource(stateID: .privateState)
    let cmdAUTC = nowUTC()
    let cmdAMono = nowMonoMs()
    postKey(pid: pid, source: source, keycode: keycodeKeyA, flags: .maskCommand)
    appendJSONL(KeyEventLog(ts_utc: cmdAUTC, mono_ms: cmdAMono, event: "cmd_a", detail: "Cmd+A", selected_location: nil, selected_length: nil), to: logHandle)
    var selected = readEditorState(pid: pid).0
    let selectionDeadline = Date().addingTimeInterval(0.35)
    while selected.selected_length != selected.value.utf16.count, Date() < selectionDeadline {
        RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        selected = readEditorState(pid: pid).0
    }
    guard selected.found, selected.focused, !selected.value.isEmpty,
          selected.selected_location == 0, selected.selected_length == selected.value.utf16.count else {
        printJSON(selected)
        return 6
    }

    let delUTC = nowUTC()
    let delMono = nowMonoMs()
    postKey(pid: pid, source: source, keycode: keycodeBackspace)
    appendJSONL(KeyEventLog(ts_utc: delUTC, mono_ms: delMono, event: "delete", detail: "Backspace", selected_location: nil, selected_length: nil), to: logHandle)
    var postState = readEditorState(pid: pid).0
    let deletionDeadline = Date().addingTimeInterval(0.10)
    while !postState.value.isEmpty, Date() < deletionDeadline {
        RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        postState = readEditorState(pid: pid).0
    }
    printJSON(ClearActionResult(
        ok: true,
        cmd_a_utc: cmdAUTC,
        cmd_a_mono_ms: cmdAMono,
        delete_utc: delUTC,
        delete_mono_ms: delMono,
        before: before,
        selected: selected,
        after: postState
    ))
    return 0
}

func runScreenshot(pid: pid_t, outPath: String, foremost: Bool = false) -> Int32 {
    guard let win = mainWindowInfo(for: pid, foremost: foremost) else {
        fputs("window_not_found\n", stderr)
        return 7
    }
    let proc = Process()
    proc.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
    proc.arguments = ["-l", String(win.id), "-x", "-o", outPath]
    do {
        try proc.run()
        proc.waitUntilExit()
        return proc.terminationStatus
    } catch {
        fputs("screencapture_failed: \(error)\n", stderr)
        return 8
    }
}

private struct SidebarCheck: Encodable {
    let name: String
    let observed: String
}

private struct PinnedSidebarResult: Encodable {
    let passed: Bool
    let checks: [SidebarCheck]
    let screenshots: [String]
    let failure: String?
    let visibleIdentifiers: [String]
}

private struct SidebarFailure: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

private func firstAXElement(
    under roots: [AXUIElement], maxNodes: Int = 12000, matching: (AXUIElement) -> Bool
) -> AXUIElement? {
    var queue = roots
    var index = 0
    while index < queue.count && index < maxNodes {
        let element = queue[index]
        index += 1
        if matching(element) { return element }
        queue.append(contentsOf: axChildren(element))
    }
    return nil
}

private func runPinnedSidebar(pid: pid_t, outputDirectory: String, minIdleSeconds: Double = 120.0) -> Int32 {
    let app = AXUIElementCreateApplication(pid)
    let watcher = HumanInputWatcher()
    watcher.start()
    defer { watcher.stop() }

    let source = CGEventSource(stateID: .privateState)
    let hoistHeader = "sidebar-hoist-root-projects.md"
    let settings = "sidebar-settings-button"
    let identifierAttribute = kAXIdentifierAttribute as String
    var checks: [SidebarCheck] = []
    var screenshots: [String] = []

    func find(_ identifier: String, prefix: Bool = false) -> AXUIElement? {
        if let byID = firstAXElement(under: axWindows(app), matching: { element in
            guard let actual = axString(element, identifierAttribute) else { return false }
            return prefix ? actual.hasPrefix(identifier) : actual == identifier
        }) {
            return byID
        }
        // Mac Catalyst SwiftUI ToolbarItem buttons expose accessibilityLabel as
        // AXDescription/AXTitle on the NSToolbar AXButton rather than AXIdentifier.
        let fallbackDescriptionPrefix: String?
        switch identifier {
        case "sidebar-settings-button": fallbackDescriptionPrefix = "Settings"
        case "mac-history-back": fallbackDescriptionPrefix = "Back"
        default: fallbackDescriptionPrefix = nil
        }
        guard let descPrefix = fallbackDescriptionPrefix else { return nil }
        return firstAXElement(under: axWindows(app)) { element in
            guard axString(element, kAXRoleAttribute as String) == (kAXButtonRole as String) else { return false }
            let desc = axString(element, kAXDescriptionAttribute as String) ?? ""
            let title = axString(element, kAXTitleAttribute as String) ?? ""
            return desc.hasPrefix(descPrefix) || title.hasPrefix(descPrefix)
        }
    }

    func checkInput() throws {
        if let reason = watcher.reason { throw SidebarFailure(reason) }
        guard isFrontmost(pid: pid) else {
            throw SidebarFailure("Spiti lost focus")
        }
    }

    func waitFor<Value>(_ description: String, observe: () -> Value?) throws -> Value {
        let deadline = ProcessInfo.processInfo.systemUptime + 10
        repeat {
            try checkInput()
            if let value = observe() { return value }
            Thread.sleep(forTimeInterval: 0.1)
        } while ProcessInfo.processInfo.systemUptime < deadline
        throw SidebarFailure("Timed out waiting for \(description)")
    }

    func click(_ identifier: String, prefix: Bool = false) throws {
        let point: CGPoint = try waitFor("visible click target \(identifier)") {
            guard let element = find(identifier, prefix: prefix),
                  let frame = axFrame(element),
                  let window = mainWindowInfo(for: pid) else { return nil }
            let visible = frame.intersection(window.rect)
            guard !visible.isEmpty else { return nil }
            return CGPoint(x: visible.midX, y: visible.midY)
        }
        try checkInput()
        postClick(pid: pid, source: source, point: point)
        checks.append(SidebarCheck(name: "clicked", observed: identifier))
    }

    func requireElement(_ identifier: String) throws {
        let _: AXUIElement = try waitFor(identifier) { find(identifier) }
        checks.append(SidebarCheck(name: "present", observed: identifier))
    }

    func requireAbsent(_ identifier: String) throws {
        let _: Bool = try waitFor("absence of \(identifier)") {
            find(identifier) == nil ? true : nil
        }
        checks.append(SidebarCheck(name: "absent", observed: identifier))
    }

    func requireBody(_ text: String) throws {
        let observed: String = try waitFor("visible note text containing ‘\(text)’") {
            guard let window = mainWindowInfo(for: pid) else { return nil }
            let areas = discoverEditorElements(for: pid).areas
            return areas.first {
                $0.value.contains(text) && $0.frame?.intersects(window.rect) == true
            }?.value
        }
        checks.append(SidebarCheck(name: "note body", observed: observed))
    }

    func capture(_ name: String) throws {
        try checkInput()
        let path = URL(fileURLWithPath: outputDirectory).appendingPathComponent(name).path
        let code = runScreenshot(pid: pid, outPath: path, foremost: true)
        guard code == 0, FileManager.default.fileExists(atPath: path) else {
            throw SidebarFailure("Could not capture \(name) (exit \(code))")
        }
        screenshots.append(name)
    }

    do {
        guard AXIsProcessTrusted() else {
            throw SidebarFailure("ax_not_trusted")
        }
        guard isSpitiTarget(pid: pid) else {
            throw SidebarFailure("spiti_target_not_found")
        }
        guard watcher.waitUntilReady() else {
            throw SidebarFailure("Could not monitor physical input. Check macOS Input Monitoring permission.")
        }
        if let reason = watcher.reason { throw SidebarFailure(reason) }
        guard currentHIDIdleSeconds() >= minIdleSeconds else {
            throw SidebarFailure("Mac is no longer idle")
        }
        guard ensureFrontmost(pid: pid, timeout: 20.0) else {
            throw SidebarFailure("Could not activate Spiti")
        }
        try requireElement(settings)
        try requireAbsent("sidebar-footer-search-button")
        try requireAbsent("sidebar-footer-launcher-button")
        try click("sidebar-pinned-projects/spiti.md")
        try requireElement(hoistHeader)
        try requireAbsent("sidebar-hoist-crumb-home")
        try requireAbsent("sidebar-hoist-crumb-projects.md")
        try capture("01-scoped-sidebar.png")

        try click("link-list-row-", prefix: true)
        try requireBody("Outside the pinned projects.")
        try requireElement("sidebar-note-personal-notes.md")
        try requireAbsent(hoistHeader)
        try capture("02-workspace-restored.png")

        try click("mac-history-back")
        try requireElement(hoistHeader)
        try click("sidebar-disclosure-projects/spiti.md")
        try click("sidebar-note-projects/spiti/work.md")
        try click("sidebar-note-projects/spiti/work/editor.md")
        try click("sidebar-note-projects/spiti/work/editor/mac-editor-toolbar.md")
        try requireBody("Configurable editor toolbar notes for Mac Catalyst verification.")
        try requireElement(hoistHeader)
        try capture("03-descendant.png")

        try click(settings)
        try requireElement("settings-groups-row")
        try capture("04-settings.png")

        printJSON(PinnedSidebarResult(
            passed: true, checks: checks, screenshots: screenshots,
            failure: nil, visibleIdentifiers: []
        ))
        return 0
    } catch {
        var identifiers: [String] = []
        if watcher.reason == nil, isFrontmost(pid: pid) {
            _ = firstAXElement(under: axWindows(app)) { element in
                if let identifier = axString(element, identifierAttribute), !identifier.isEmpty {
                    identifiers.append(identifier)
                }
                return identifiers.count >= 100
            }
            try? capture("failure.png")
        }
        printJSON(PinnedSidebarResult(
            passed: false, checks: checks, screenshots: screenshots,
            failure: String(describing: error), visibleIdentifiers: identifiers
        ))
        return 1
    }
}

func main() -> Int32 {
    let args = CommandLine.arguments
    var pid: pid_t = 0
    var mode = ""
    var caret = "end"
    var text = ""
    var chars = 120
    var warmupChars = 10
    var cadenceMs = 65.0
    var hoverStride = 0
    var minIdleSeconds = 120.0
    var logPath: String? = nil
    var outPath: String? = nil
    var eventsOutPath: String? = nil

    var i = 1
    while i < args.count {
        switch args[i] {
        case "--request-permissions": mode = "request-permissions"
        case "--preflight": mode = "preflight"
        case "--hid-idle": mode = "hid-idle"
        case "--activate": mode = "activate"; i += 1; if i < args.count { pid = pid_t(args[i]) ?? 0 }
        case "--open-launcher": mode = "open-launcher"; i += 1; if i < args.count { pid = pid_t(args[i]) ?? 0 }
        case "--window-id": mode = "window-id"; i += 1; if i < args.count { pid = pid_t(args[i]) ?? 0 }
        case "--ax-state": mode = "ax-state"; i += 1; if i < args.count { pid = pid_t(args[i]) ?? 0 }
        case "--drive-typing": mode = "drive-typing"
        case "--drive-omnibar": mode = "drive-omnibar"
        case "--focus-editor": mode = "focus-editor"
        case "--type-stream": mode = "type-stream"
        case "--select-all-delete": mode = "select-all-delete"
        case "--screenshot": mode = "screenshot"
        case "--pinned-sidebar": mode = "pinned-sidebar"
        case "--pid": i += 1; if i < args.count { pid = pid_t(args[i]) ?? 0 }
        case "--caret": i += 1; if i < args.count { caret = args[i] }
        case "--text": i += 1; if i < args.count { text = args[i] }
        case "--chars": i += 1; if i < args.count { chars = Int(args[i]) ?? 120 }
        case "--warmup": i += 1; if i < args.count { warmupChars = Int(args[i]) ?? 10 }
        case "--cadence-ms": i += 1; if i < args.count { cadenceMs = Double(args[i]) ?? 65.0 }
        case "--hover-stride": i += 1; if i < args.count { hoverStride = Int(args[i]) ?? 0 }
        case "--min-idle": i += 1; if i < args.count { minIdleSeconds = Double(args[i]) ?? 120.0 }
        case "--log": i += 1; if i < args.count { logPath = args[i] }
        case "--out": i += 1; if i < args.count { outPath = args[i] }
        case "--events-out": i += 1; if i < args.count { eventsOutPath = args[i] }
        default: break
        }
        i += 1
    }

    switch mode {
    case "request-permissions":
        return runRequestPermissions()
    case "preflight":
        return runPreflight()
    case "hid-idle":
        print(currentHIDIdleSeconds())
        fflush(stdout)
        return 0
    default:
        break
    }

    guard pid > 0 else {
        fputs("Missing --pid\n", stderr)
        return 1
    }
    switch mode {
    case "activate":
        guard isSpitiTarget(pid: pid) else { return 3 }
        setFrontmost(pid: pid)
        return 0
    case "open-launcher":
        return openLauncher(pid: pid)
    case "window-id":
        if let win = mainWindowInfo(for: pid) {
            printJSON(WindowInfoResult(found: true, window_id: win.id, x: win.rect.minX, y: win.rect.minY, width: win.rect.width, height: win.rect.height))
            return 0
        }
        printJSON(WindowInfoResult(found: false, window_id: 0, x: 0, y: 0, width: 0, height: 0))
        return 7
    case "ax-state":
        let (state, _) = readEditorState(pid: pid)
        printJSON(state)
        return state.found ? 0 : 6
    case "drive-typing":
        return runTypingDrive(pid: pid, chars: chars, cadenceMs: cadenceMs, hoverStride: hoverStride, warmupChars: warmupChars)
    case "drive-omnibar":
        return runOmnibarDrive(pid: pid, cadenceMs: cadenceMs, eventsOutPath: eventsOutPath)
    case "focus-editor":
        return runFocusEditor(pid: pid, caretMode: caret)
    case "type-stream":
        return runTypeStream(pid: pid, text: text, cadenceMs: cadenceMs, logPath: logPath)
    case "select-all-delete":
        return runSelectAllDelete(pid: pid, logPath: logPath)
    case "pinned-sidebar":
        guard let outPath else { fputs("Missing --out\n", stderr); return 1 }
        return runPinnedSidebar(pid: pid, outputDirectory: outPath, minIdleSeconds: minIdleSeconds)
    case "screenshot":
        guard let outPath else { fputs("Missing --out\n", stderr); return 1 }
        return runScreenshot(pid: pid, outPath: outPath)
    default:
        fputs("Unknown mode\n", stderr)
        return 1
    }
}

let exitCode = main()
if let statusPath = ProcessInfo.processInfo.environment["SPITI_UI_DRIVER_STATUS"] {
    do {
        try "\(exitCode)\n".write(toFile: statusPath, atomically: true, encoding: .utf8)
    } catch {
        fputs("Could not write driver exit status: \(error)\n", stderr)
        exit(1)
    }
}
exit(exitCode)
