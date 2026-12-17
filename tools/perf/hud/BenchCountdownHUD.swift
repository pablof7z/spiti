import AppKit
import Foundation

/// Pure-AppKit non-activating floating HUD for local benchmark countdown & ETA.
/// Runs out-of-process (zero code inside Spiti+.app), never steals focus, and
/// terminates immediately when stdin reaches EOF.
final class NonActivatingPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

struct HUDMessage: Decodable {
    let phase: String          // "countdown" | "running" | "done"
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
    private let progressBar: NSProgressIndicator
    private let snoozeButton: NSButton
    private let cancelButton: NSButton

    override init() {
        let width: CGFloat = 340
        let height: CGFloat = 112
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
        titleLabel.frame = NSRect(x: 16, y: height - 30, width: width - 32, height: 18)

        detailLabel = NSTextField(labelWithString: "Preparing benchmark…")
        detailLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        detailLabel.textColor = .secondaryLabelColor
        detailLabel.frame = NSRect(x: 16, y: height - 52, width: width - 32, height: 18)

        progressBar = NSProgressIndicator(frame: NSRect(x: 16, y: height - 66, width: width - 32, height: 6))
        progressBar.isIndeterminate = false
        progressBar.minValue = 0
        progressBar.maxValue = 1
        progressBar.doubleValue = 0
        progressBar.style = .bar

        snoozeButton = NSButton(title: "Snooze 5m", target: nil, action: nil)
        snoozeButton.bezelStyle = .rounded
        snoozeButton.controlSize = .small
        snoozeButton.frame = NSRect(x: width - 196, y: 12, width: 92, height: 24)

        cancelButton = NSButton(title: "Cancel", target: nil, action: nil)
        cancelButton.bezelStyle = .rounded
        cancelButton.controlSize = .small
        cancelButton.frame = NSRect(x: width - 96, y: 12, width: 80, height: 24)

        super.init()

        snoozeButton.target = self
        snoozeButton.action = #selector(handleSnooze)
        cancelButton.target = self
        cancelButton.action = #selector(handleCancel)

        effect.addSubview(titleLabel)
        effect.addSubview(detailLabel)
        effect.addSubview(progressBar)
        effect.addSubview(snoozeButton)
        effect.addSubview(cancelButton)
        panel.contentView = effect
    }

    func show() {
        panel.orderFrontRegardless()
    }

    func apply(_ msg: HUDMessage) {
        if let title = msg.title, !title.isEmpty {
            titleLabel.stringValue = title
        }
        switch msg.phase {
        case "countdown":
            let rem = msg.remaining ?? 0
            let etaStr = msg.eta.map { " · ETA ~\($0)s" } ?? ""
            detailLabel.stringValue = msg.detail ?? "Starting in \(rem)s\(etaStr)"
            progressBar.doubleValue = msg.progress ?? 0
            snoozeButton.isHidden = false
            cancelButton.title = "Cancel"
        case "running":
            let etaStr = msg.eta.map { " · ~\($0)s left" } ?? ""
            detailLabel.stringValue = (msg.detail ?? "Running typing burst") + etaStr
            progressBar.doubleValue = msg.progress ?? 0.5
            snoozeButton.isHidden = true
            cancelButton.title = "Abort"
        case "done":
            NSApp.terminate(nil)
        default:
            if let d = msg.detail {
                detailLabel.stringValue = d
            }
        }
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

enum BenchCountdownHUDMain {
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)

        let controller = MainActor.assumeIsolated { HUDController() }
        MainActor.assumeIsolated { controller.show() }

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
