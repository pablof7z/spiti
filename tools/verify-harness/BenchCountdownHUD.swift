import AppKit
import ApplicationServices
import CoreGraphics
import Foundation

/// Pure-AppKit non-activating floating HUD for local benchmark countdown, ETA,
/// idle-gating, and human-yielding pause/resume (F1, Ctrl+Opt+P, or button click).
/// Runs out-of-process (zero code inside Spiti+.app), never steals focus, and
/// terminates immediately when stdin reaches EOF.
final class NonActivatingPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

struct HUDMessage: Decodable {
    let phase: String          // "idle_wait" | "countdown" | "running" | "paused" | "done"
    let title: String?
    let detail: String?
    let remaining: Int?
    let eta: Int?
    let progress: Double?
}

@MainActor
final class HUDController: NSObject {
    private let panel: NonActivatingPanel
    private let titleLabel: NSTextField
    private let detailLabel: NSTextField
    private let hintLabel: NSTextField
    private let progressBar: NSProgressIndicator
    private let pauseResumeButton: NSButton
    private let snoozeButton: NSButton
    private let cancelButton: NSButton
    private var isPaused = false

    override init() {
        let width: CGFloat = 368
        let height: CGFloat = 128
        let screenFrame = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let origin = NSPoint(
            x: screenFrame.maxX - width - 20,
            y: screenFrame.maxY - height - 20
        )

        panel = NonActivatingPanel(
            contentRect: NSRect(origin: origin, size: NSSize(width: width, height: height)),
            styleMask: [.nonactivatingPanel, .borderless],
            backing: .buffered,
            defer: false
        )
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.level = .floating
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.ignoresMouseEvents = false

        let effect = NSVisualEffectView(frame: NSRect(x: 0, y: 0, width: width, height: height))
        effect.material = .hudWindow
        effect.blendingMode = .behindWindow
        effect.state = .active
        effect.wantsLayer = true
        effect.layer?.cornerRadius = 14
        effect.layer?.masksToBounds = true
        effect.layer?.borderWidth = 1
        effect.layer?.borderColor = NSColor.separatorColor.withAlphaComponent(0.35).cgColor

        titleLabel = NSTextField(labelWithString: "Spiti+ Typing Benchmark")
        titleLabel.font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        titleLabel.textColor = .labelColor
        titleLabel.frame = NSRect(x: 16, y: height - 28, width: width - 32, height: 18)

        detailLabel = NSTextField(labelWithString: "Preparing benchmark…")
        detailLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        detailLabel.textColor = .secondaryLabelColor
        detailLabel.frame = NSRect(x: 16, y: height - 50, width: width - 32, height: 18)

        hintLabel = NSTextField(labelWithString: "F1 or ⌃⌥P to pause/resume · auto-pauses on input")
        hintLabel.font = NSFont.systemFont(ofSize: 10.5, weight: .regular)
        hintLabel.textColor = .tertiaryLabelColor
        hintLabel.frame = NSRect(x: 16, y: height - 68, width: width - 32, height: 15)

        progressBar = NSProgressIndicator(frame: NSRect(x: 16, y: height - 82, width: width - 32, height: 6))
        progressBar.isIndeterminate = false
        progressBar.minValue = 0
        progressBar.maxValue = 1
        progressBar.doubleValue = 0
        progressBar.style = .bar

        pauseResumeButton = NSButton(title: "Pause", target: nil, action: nil)
        pauseResumeButton.bezelStyle = .rounded
        pauseResumeButton.controlSize = .small
        pauseResumeButton.frame = NSRect(x: 16, y: 12, width: 84, height: 24)

        snoozeButton = NSButton(title: "Snooze 5m", target: nil, action: nil)
        snoozeButton.bezelStyle = .rounded
        snoozeButton.controlSize = .small
        snoozeButton.frame = NSRect(x: width - 188, y: 12, width: 92, height: 24)

        cancelButton = NSButton(title: "Cancel", target: nil, action: nil)
        cancelButton.bezelStyle = .rounded
        cancelButton.controlSize = .small
        cancelButton.frame = NSRect(x: width - 88, y: 12, width: 72, height: 24)

        super.init()

        pauseResumeButton.target = self
        pauseResumeButton.action = #selector(handlePauseResume)
        snoozeButton.target = self
        snoozeButton.action = #selector(handleSnooze)
        cancelButton.target = self
        cancelButton.action = #selector(handleCancel)

        effect.addSubview(titleLabel)
        effect.addSubview(detailLabel)
        effect.addSubview(hintLabel)
        effect.addSubview(progressBar)
        effect.addSubview(pauseResumeButton)
        effect.addSubview(snoozeButton)
        effect.addSubview(cancelButton)
        panel.contentView = effect
    }

    func show() {
        panel.orderFrontRegardless()
    }

    func togglePauseFromHotkey() {
        handlePauseResume()
    }

    func apply(_ msg: HUDMessage) {
        if let title = msg.title, !title.isEmpty {
            titleLabel.stringValue = title
        }
        switch msg.phase {
        case "idle_wait":
            isPaused = false
            detailLabel.stringValue = msg.detail ?? "Waiting for keyboard/mouse idle…"
            progressBar.doubleValue = 0
            pauseResumeButton.title = "Pause"
            snoozeButton.isHidden = false
            cancelButton.title = "Cancel"
        case "countdown":
            isPaused = false
            let rem = msg.remaining ?? 0
            let etaStr = msg.eta.map { " · ETA ~\($0)s" } ?? ""
            detailLabel.stringValue = msg.detail ?? "Starting in \(rem)s\(etaStr)"
            progressBar.doubleValue = msg.progress ?? 0
            pauseResumeButton.title = "Pause"
            snoozeButton.isHidden = false
            cancelButton.title = "Cancel"
        case "running":
            isPaused = false
            let etaStr = msg.eta.map { " · ~\($0)s left" } ?? ""
            detailLabel.stringValue = (msg.detail ?? "Running typing burst") + etaStr
            progressBar.doubleValue = msg.progress ?? 0.5
            pauseResumeButton.title = "Pause"
            snoozeButton.isHidden = true
            cancelButton.title = "Abort"
        case "paused":
            isPaused = true
            detailLabel.stringValue = msg.detail ?? "Paused — press F1 or ⌃⌥P to resume"
            pauseResumeButton.title = "Resume"
            snoozeButton.isHidden = false
            cancelButton.title = "Cancel"
        case "done":
            NSApp.terminate(nil)
        default:
            if let d = msg.detail {
                detailLabel.stringValue = d
            }
        }
    }

    @objc private func handlePauseResume() {
        isPaused.toggle()
        pauseResumeButton.title = isPaused ? "Resume" : "Pause"
        emitAction(isPaused ? "pause" : "resume", seconds: nil)
    }

    @objc private func handleSnooze() {
        emitAction("snooze", seconds: 300)
        NSApp.terminate(nil)
    }

    @objc private func handleCancel() {
        emitAction("cancel", seconds: nil)
        NSApp.terminate(nil)
    }

    private func emitAction(_ action: String, seconds: Int?) {
        let payload: String
        if let seconds {
            payload = "{\"action\":\"\(action)\",\"seconds\":\(seconds)}\n"
        } else {
            payload = "{\"action\":\"\(action)\"}\n"
        }
        if let data = payload.data(using: .utf8) {
            FileHandle.standardOutput.write(data)
            fflush(stdout)
        }
    }
}

/// Passive global hotkey listener for F1 (keycode 122) and Ctrl+Opt+P (keycode 35)
/// ignoring our own synthetic benchmark events (`eventSourceUserData == 0x5350495449`).
private final class PauseHotkeyTap {
    static let syntheticMagic: Int64 = 0x5350495449 // "SPITI"
    private var tap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private let onToggle: () -> Void

    init(onToggle: @escaping () -> Void) {
        self.onToggle = onToggle
    }

    func start() {
        let mask: CGEventMask = (1 << CGEventType.keyDown.rawValue)
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        let callback: CGEventTapCallBack = { _, type, event, userInfo in
            guard type == .keyDown, let userInfo else { return Unmanaged.passUnretained(event) }
            if event.getIntegerValueField(.eventSourceUserData) == PauseHotkeyTap.syntheticMagic {
                return Unmanaged.passUnretained(event)
            }
            let keycode = event.getIntegerValueField(.keyboardEventKeycode)
            let flags = event.flags
            let isF1 = (keycode == 122)
            let isCtrlOptP = (keycode == 35) && flags.contains(.maskControl) && flags.contains(.maskAlternate)
            if isF1 || isCtrlOptP {
                let listener = Unmanaged<PauseHotkeyTap>.fromOpaque(userInfo).takeUnretainedValue()
                DispatchQueue.main.async {
                    listener.onToggle()
                }
            }
            return Unmanaged.passUnretained(event)
        }
        guard let port = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .listenOnly,
            eventsOfInterest: mask,
            callback: callback,
            userInfo: refcon
        ) else {
            return
        }
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
        self.tap = port
        self.runLoopSource = source
    }
}

enum BenchCountdownHUDMain {
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)

        let controller = MainActor.assumeIsolated { HUDController() }
        MainActor.assumeIsolated { controller.show() }

        let hotkey = PauseHotkeyTap {
            MainActor.assumeIsolated {
                controller.togglePauseFromHotkey()
            }
        }
        hotkey.start()

        // Read JSON lines from stdin; terminate immediately on EOF so no HUD can orphan.
        DispatchQueue.global(qos: .userInteractive).async {
            let decoder = JSONDecoder()
            while let line = readLine(strippingNewline: true) {
                let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.isEmpty { continue }
                if let data = trimmed.data(using: .utf8),
                   let msg = try? decoder.decode(HUDMessage.self, from: data) {
                    DispatchQueue.main.async {
                        controller.apply(msg)
                    }
                }
            }
            DispatchQueue.main.async {
                NSApp.terminate(nil)
            }
        }

        app.run()
    }
}

BenchCountdownHUDMain.main()
