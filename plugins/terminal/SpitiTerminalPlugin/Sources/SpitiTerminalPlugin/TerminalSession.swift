import Foundation
import SpitiPluginKit
import SwiftUI

#if targetEnvironment(macCatalyst)
import Darwin
import SwiftTerm
import UIKit

/// Isolated tmux server socket so Spiti+ terminal panes never collide with the user's own tmux sessions.
public enum SpitiTmuxServer {
    public static let socketName = "spiti-terminal"

    /// Builds the command and arguments to launch or reattach a persistent tmux session,
    /// falling back to a login shell if tmux is unavailable.
    public static func launchCommand(
        sessionName: String,
        workingDirectory: String,
        tmuxBinary: String?,
        shellBinary: String
    ) -> (executable: String, arguments: [String]) {
        if let tmuxBinary {
            let escapedCwd = shellEscape(workingDirectory)
            let escapedSession = shellEscape(sessionName)
            let escapedTmux = shellEscape(tmuxBinary)
            // Ensure the session exists (detached, with -f /dev/null so user ~/.tmux.conf cannot
            // override embedded-pane defaults) BEFORE applying server options: tmux's default
            // exit-empty terminates a session-less server immediately after start-server, dropping
            // options like `status off` and `mouse on`.
            let script = """
            \(escapedTmux) -L \(socketName) -f /dev/null has-session -t \(escapedSession) 2>/dev/null || \
            \(escapedTmux) -L \(socketName) -f /dev/null new-session -d -s \(escapedSession) -c \(escapedCwd)
            \(escapedTmux) -L \(socketName) \
            set-option -g status off \\; \
            set-option -g window-size latest \\; \
            set-window-option -g aggressive-resize on \\; \
            set-option -g focus-events on \\; \
            set-option -g set-titles on \\; \
            set-option -g set-titles-string '#T' \\; \
            set-option -g history-limit 50000 \\; \
            set-option -g mouse on \\; \
            set-option -g set-clipboard on \\; \
            set-option -g default-terminal 'tmux-256color' 2>/dev/null || true
            exec \(escapedTmux) -L \(socketName) attach-session -t \(escapedSession)
            """
            return (shellBinary, ["-l", "-c", script])
        }
        let escapedCwd = shellEscape(workingDirectory)
        let escapedShell = shellEscape(shellBinary)
        return (shellBinary, ["-l", "-c", "cd \(escapedCwd) 2>/dev/null || true; exec \(escapedShell) -l"])
    }

    public static func killSession(sessionName: String, tmuxBinary: String?) {
        guard let tmuxBinary else { return }
        DispatchQueue.global(qos: .utility).async {
            var pid: pid_t = 0
            let args = [tmuxBinary, "-L", socketName, "kill-session", "-t", sessionName]
            let cArgs = args.map { strdup($0) } + [nil]
            defer {
                for ptr in cArgs where ptr != nil {
                    free(ptr)
                }
            }
            let status = posix_spawn(&pid, tmuxBinary, nil, nil, cArgs, environ)
            if status == 0 && pid > 0 {
                var exitStatus: Int32 = 0
                waitpid(pid, &exitStatus, 0)
            }
        }
    }

    private static func shellEscape(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}

/// `TerminalView` subclass that adds Mac Catalyst hardware keyboard support
/// via `UIKeyCommand` (`wantsPriorityOverSystemBehavior = true`) + `pressesBegan` fallback,
/// disables unwanted macOS focus rings and Writing Tools UI, and wires native Mac trackpad/mouse
/// scrolling and left-button drag selection.
final class SpitiTerminalView: TerminalView {
    private var scrollAccumulatorY: CGFloat = 0
    private var activeMouseTracking = false
    private var lastMouseCell: (col: Int, row: Int)?
    private var terminalTapGestures: [UIGestureRecognizer] = []

    override init(frame: CGRect) {
        super.init(frame: frame)
        configureMacCatalystBehavior()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        configureMacCatalystBehavior()
    }

    private func configureMacCatalystBehavior() {
        // Suppress the macOS Catalyst focus halo that clips edge terminal cells.
        focusEffect = nil
        // SwiftTerm's iOS UIScrollView does not implement native scrollback scrolling;
        // disable UIScrollView scroll/indicators so our trackpad/mouse wheel recognizer owns scrolling.
        isScrollEnabled = false
        showsHorizontalScrollIndicator = false
        showsVerticalScrollIndicator = false
        // Hide the iOS keyboard accessory bar on Mac Catalyst.
        inputAccessoryView = nil

        terminalTapGestures = (gestureRecognizers ?? []).filter {
            $0 is UITapGestureRecognizer || $0 is UILongPressGestureRecognizer
        }
        mouseModeChanged(source: getTerminal())

        let scrollGesture = UIPanGestureRecognizer(target: self, action: #selector(handleScrollWheelPan(_:)))
        scrollGesture.allowedScrollTypesMask = .all
        scrollGesture.allowedTouchTypes = []
        scrollGesture.maximumNumberOfTouches = 0
        addGestureRecognizer(scrollGesture)
    }

    // Disable Apple Intelligence Writing Tools ("Write with Siri" pill) and inline predictions.
    @available(iOS 18.0, macCatalyst 18.0, *)
    @objc var writingToolsBehavior: UIWritingToolsBehavior {
        get { .none }
        set {}
    }

    @objc var inlinePredictionType: UITextInlinePredictionType {
        get { .no }
        set {}
    }

    override func mouseModeChanged(source: Terminal) {
        // SwiftTerm's tap sends a middle click in mouse-reporting mode.
        // Leave its native selection gestures enabled when the terminal owns selection.
        let terminalOwnsSelection = !allowMouseReporting || source.mouseMode == .off
        for gesture in terminalTapGestures {
            gesture.isEnabled = terminalOwnsSelection
        }
    }

    static func controlByte(for charactersIgnoringModifiers: String) -> UInt8? {
        guard let scalar = charactersIgnoringModifiers.lowercased().unicodeScalars.first,
              charactersIgnoringModifiers.unicodeScalars.count == 1 else {
            return nil
        }
        switch scalar.value {
        case 97...122: // 'a'...'z' -> 0x01...0x1A
            return UInt8(scalar.value - 96)
        case 32, 64, 50: // space, '@', '2' -> NUL
            return 0x00
        case 91: // '[' -> ESC
            return 0x1b
        case 92: // '\' -> FS
            return 0x1c
        case 93: // ']' -> GS
            return 0x1d
        case 94, 54: // '^', '6' -> RS
            return 0x1e
        case 95, 45, 47: // '_', '-', '/' -> US
            return 0x1f
        default:
            return nil
        }
    }

    private lazy var terminalKeyCommands: [UIKeyCommand] = {
        var commands: [UIKeyCommand] = []
        let controlInputs = Array("abcdefghijklmnopqrstuvwxyz").map(String.init)
            + [" ", "[", "\\", "]", "^", "_", "-", "/", "@", "2", "6"]
        for input in controlInputs {
            let cmd = UIKeyCommand(
                input: input,
                modifierFlags: [.control],
                action: #selector(handleControlKeyCommand(_:))
            )
            cmd.wantsPriorityOverSystemBehavior = true
            commands.append(cmd)
        }

        let shiftTab = UIKeyCommand(
            input: "\t",
            modifierFlags: [.shift],
            action: #selector(handleShiftTabCommand)
        )
        shiftTab.wantsPriorityOverSystemBehavior = true
        commands.append(shiftTab)

        let optionBackspace = UIKeyCommand(
            input: "\u{8}",
            modifierFlags: [.alternate],
            action: #selector(handleOptionBackspaceCommand)
        )
        optionBackspace.wantsPriorityOverSystemBehavior = true
        commands.append(optionBackspace)

        let clearScreen = UIKeyCommand(
            input: "k",
            modifierFlags: [.command],
            action: #selector(handleClearCommand)
        )
        clearScreen.wantsPriorityOverSystemBehavior = true
        commands.append(clearScreen)

        return commands
    }()

    override var keyCommands: [UIKeyCommand]? {
        (super.keyCommands ?? []) + terminalKeyCommands
    }

    @objc private func handleControlKeyCommand(_ command: UIKeyCommand) {
        guard let input = command.input, let byte = Self.controlByte(for: input) else { return }
        send([byte])
    }

    @objc private func handleShiftTabCommand() {
        send([0x1b, 0x5b, 0x5a])
    }

    @objc private func handleOptionBackspaceCommand() {
        send([0x1b, 0x7f])
    }

    @objc private func handleClearCommand() {
        send([0x0c])
    }

    // MARK: - Mac Trackpad / Mouse Wheel & Pointer Selection

    func cellCoordinates(for point: CGPoint) -> (col: Int, row: Int, pixelX: Int, pixelY: Int) {
        let term = getTerminal()
        let cols = max(1, term.cols)
        let rows = max(1, term.rows)
        let width = max(1, bounds.width)
        let height = max(1, bounds.height)
        let clampedX = min(max(point.x, 0), width - 1)
        let clampedY = min(max(point.y, 0), height - 1)
        let col = min(max(Int((clampedX / width) * CGFloat(cols)), 0), cols - 1)
        let row = min(max(Int((clampedY / height) * CGFloat(rows)), 0), rows - 1)
        return (col, row, Int(clampedX), Int(clampedY))
    }

    @objc private func handleScrollWheelPan(_ gesture: UIPanGestureRecognizer) {
        switch gesture.state {
        case .began:
            scrollAccumulatorY = 0
            gesture.setTranslation(.zero, in: self)
        case .changed:
            let deltaY = gesture.translation(in: self).y
            gesture.setTranslation(.zero, in: self)
            guard deltaY != 0 else { return }
            scrollAccumulatorY += deltaY
            let rows = max(1, getTerminal().rows)
            let lineHeight = max(12, bounds.height / CGFloat(rows))
            let location = gesture.location(in: self)
            while abs(scrollAccumulatorY) >= lineHeight {
                let scrollUpDirection = scrollAccumulatorY > 0
                scrollAccumulatorY += scrollUpDirection ? -lineHeight : lineHeight
                sendWheelStep(up: scrollUpDirection, at: location)
            }
        case .ended, .cancelled, .failed:
            scrollAccumulatorY = 0
        default:
            break
        }
    }

    func sendWheelStep(up: Bool, at point: CGPoint) {
        let term = getTerminal()
        if allowMouseReporting && term.mouseMode != .off {
            let hit = cellCoordinates(for: point)
            // SwiftTerm Terminal.encodeButton maps 4 -> wheel up (64), 5 -> wheel down (65).
            let flags = term.encodeButton(
                button: up ? 4 : 5,
                release: false,
                shift: false,
                meta: false,
                control: false
            )
            term.sendEvent(
                buttonFlags: flags,
                x: hit.col,
                y: hit.row,
                pixelX: hit.pixelX,
                pixelY: hit.pixelY
            )
        } else if up {
            scrollUp(lines: 1)
        } else {
            scrollDown(lines: 1)
        }
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        if !isFirstResponder {
            _ = becomeFirstResponder()
        }
        let term = getTerminal()
        if allowMouseReporting && term.mouseMode != .off, let touch = touches.first {
            activeMouseTracking = true
            let hit = cellCoordinates(for: touch.location(in: self))
            lastMouseCell = (hit.col, hit.row)
            let flags = term.encodeButton(button: 0, release: false, shift: false, meta: false, control: false)
            term.sendEvent(buttonFlags: flags, x: hit.col, y: hit.row, pixelX: hit.pixelX, pixelY: hit.pixelY)
            return
        }
        super.touchesBegan(touches, with: event)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        let term = getTerminal()
        if activeMouseTracking && allowMouseReporting && term.mouseMode != .off, let touch = touches.first {
            let hit = cellCoordinates(for: touch.location(in: self))
            if lastMouseCell?.col == hit.col && lastMouseCell?.row == hit.row {
                return
            }
            lastMouseCell = (hit.col, hit.row)
            if term.mouseMode == .buttonEventTracking || term.mouseMode.sendMotionEvent() {
                let flags = term.encodeButton(button: 0, release: false, shift: false, meta: false, control: false)
                term.sendMotion(buttonFlags: flags, x: hit.col, y: hit.row, pixelX: hit.pixelX, pixelY: hit.pixelY)
            }
            return
        }
        super.touchesMoved(touches, with: event)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        let term = getTerminal()
        if activeMouseTracking && allowMouseReporting && term.mouseMode != .off, let touch = touches.first {
            activeMouseTracking = false
            lastMouseCell = nil
            let hit = cellCoordinates(for: touch.location(in: self))
            if term.mouseMode != .x10 {
                let flags = term.encodeButton(button: 0, release: true, shift: false, meta: false, control: false)
                term.sendEvent(buttonFlags: flags, x: hit.col, y: hit.row, pixelX: hit.pixelX, pixelY: hit.pixelY)
            }
            return
        }
        activeMouseTracking = false
        lastMouseCell = nil
        super.touchesEnded(touches, with: event)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        let term = getTerminal()
        if activeMouseTracking && allowMouseReporting && term.mouseMode != .off, let touch = touches.first {
            let hit = cellCoordinates(for: touch.location(in: self))
            if term.mouseMode != .x10 {
                let flags = term.encodeButton(button: 0, release: true, shift: false, meta: false, control: false)
                term.sendEvent(buttonFlags: flags, x: hit.col, y: hit.row, pixelX: hit.pixelX, pixelY: hit.pixelY)
            }
        }
        activeMouseTracking = false
        lastMouseCell = nil
        super.touchesCancelled(touches, with: event)
    }
}

/// Manages one live PTY + SwiftTerm `TerminalView` bound to a workspace `paneID`.
@MainActor
final class TerminalPaneSession: NSObject, ObservableObject, TerminalViewDelegate {
    let paneID: UUID
    let sessionName: String
    let workingDirectory: String
    let terminalView: SpitiTerminalView

    @Published private(set) var currentTitle: String
    @Published private(set) var isRunning: Bool = false
    @Published private(set) var exitMessage: String?

    var onTitleChange: ((String) -> Void)?

    private var masterFD: Int32 = -1
    private var childPID: pid_t = 0
    private var readSource: DispatchSourceRead?
    var onOpenURL: ((URL) -> Void)?
    private let tmuxBinary: String?
    private let shellBinary: String

    init(
        paneID: UUID,
        payload: TerminalPanePayload,
        preferences: TerminalPreferences,
        autoStart: Bool = false
    ) {
        self.paneID = paneID
        self.sessionName = payload.sessionName
        self.workingDirectory = payload.workingDirectory
        self.tmuxBinary = preferences.resolvedTmuxBinary
        self.shellBinary = preferences.resolvedShellBinary
        let home = NSHomeDirectory()
        if payload.workingDirectory == home {
            self.currentTitle = "~"
        } else {
            let last = URL(fileURLWithPath: payload.workingDirectory).lastPathComponent
            self.currentTitle = last.isEmpty ? "Terminal" : last
        }

        let view = SpitiTerminalView(frame: .zero)
        view.font = UIFont.monospacedSystemFont(ofSize: CGFloat(preferences.fontSize), weight: .regular)
        view.backgroundColor = .systemBackground
        view.nativeBackgroundColor = .systemBackground
        view.nativeForegroundColor = .label
        view.caretColor = .label
        view.optionAsMetaKey = true
        self.terminalView = view

        super.init()
        view.terminalDelegate = self
        if autoStart {
            startIfNeeded()
        }
    }

    var terminalColumns: Int { terminalView.getTerminal().cols }
    var terminalRows: Int { terminalView.getTerminal().rows }

    func applyFontSize(_ size: Double) {
        terminalView.font = UIFont.monospacedSystemFont(ofSize: CGFloat(size), weight: .regular)
    }

    func focusTerminal() {
        guard terminalView.window != nil else { return }
        if !terminalView.isFirstResponder {
            terminalView.becomeFirstResponder()
        }
    }

    func startIfNeeded() {
        guard masterFD < 0 else { return }
        exitMessage = nil

        var master: Int32 = -1
        var slave: Int32 = -1
        var winSize = winsize(
            ws_row: UInt16(max(24, terminalView.getTerminal().rows)),
            ws_col: UInt16(max(80, terminalView.getTerminal().cols)),
            ws_xpixel: 0,
            ws_ypixel: 0
        )

        guard openpty(&master, &slave, nil, nil, &winSize) == 0 else {
            exitMessage = "Failed to allocate pseudo-terminal (errno \(errno))."
            return
        }

        guard let slaveNamePtr = ttyname(slave) else {
            close(master)
            close(slave)
            exitMessage = "Failed to resolve slave pseudo-terminal path."
            return
        }
        let slavePath = String(cString: slaveNamePtr)
        close(slave)

        let launch = SpitiTmuxServer.launchCommand(
            sessionName: sessionName,
            workingDirectory: workingDirectory,
            tmuxBinary: tmuxBinary,
            shellBinary: shellBinary
        )

        // Build clean environment with TERM + UTF-8 locale + Homebrew PATH.
        var envMap = ProcessInfo.processInfo.environment
        envMap["TERM"] = "xterm-256color"
        envMap["COLORTERM"] = "truecolor"
        if envMap["LANG"] == nil {
            envMap["LANG"] = "en_US.UTF-8"
        }
        let existingPath = envMap["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"
        if !existingPath.contains("/opt/homebrew/bin") {
            envMap["PATH"] = "/opt/homebrew/bin:/usr/local/bin:\(existingPath)"
        }

        var fileActions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&fileActions)
        defer { posix_spawn_file_actions_destroy(&fileActions) }
        posix_spawn_file_actions_addclose(&fileActions, master)
        // Opening the slave PTY without O_NOCTTY after POSIX_SPAWN_SETSID acquires it as the controlling terminal.
        posix_spawn_file_actions_addopen(&fileActions, STDIN_FILENO, slavePath, O_RDWR, 0)
        posix_spawn_file_actions_adddup2(&fileActions, STDIN_FILENO, STDOUT_FILENO)
        posix_spawn_file_actions_adddup2(&fileActions, STDIN_FILENO, STDERR_FILENO)

        var attr: posix_spawnattr_t?
        posix_spawnattr_init(&attr)
        defer { posix_spawnattr_destroy(&attr) }
        posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETSID))

        let argv = ([launch.executable] + launch.arguments).map { strdup($0) } + [nil]
        let envp = envMap.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer {
            for ptr in argv where ptr != nil { free(ptr) }
            for ptr in envp where ptr != nil { free(ptr) }
        }

        var pid: pid_t = 0
        let spawnResult = posix_spawn(&pid, launch.executable, &fileActions, &attr, argv, envp)
        guard spawnResult == 0, pid > 0 else {
            close(master)
            exitMessage = "Failed to spawn terminal process (errno \(spawnResult))."
            return
        }

        masterFD = master
        childPID = pid
        isRunning = true

        // Re-sync PTY window size shortly after launch so tmux always picks up the final laid-out pane geometry.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            self?.syncWindowSize()
        }

        // Set non-blocking read on masterFD.
        let flags = fcntl(masterFD, F_GETFL)
        if flags >= 0 {
            _ = fcntl(masterFD, F_SETFL, flags | O_NONBLOCK)
        }

        let source = DispatchSource.makeReadSource(fileDescriptor: masterFD, queue: .global(qos: .userInteractive))
        source.setEventHandler { [weak self] in
            guard let self else { return }
            var buffer = [UInt8](repeating: 0, count: 16384)
            let count = Darwin.read(master, &buffer, buffer.count)
            if count > 0 {
                let slice = Array(buffer[0..<count])
                DispatchQueue.main.async { [weak self] in
                    self?.terminalView.feed(byteArray: slice[...])
                }
            } else if count == 0 || (count < 0 && errno != EAGAIN && errno != EINTR) {
                source.cancel()
                DispatchQueue.main.async { [weak self] in
                    self?.handleProcessEOF()
                }
            }
        }
        source.setCancelHandler {
            close(master)
        }
        source.resume()
        readSource = source
    }

    /// Detaches the local PTY client without killing the underlying tmux session (used on app quit).
    func detachClient() {
        readSource?.cancel()
        readSource = nil
        masterFD = -1
        if childPID > 0 {
            kill(childPID, SIGHUP)
            var status: Int32 = 0
            _ = waitpid(childPID, &status, WNOHANG)
            childPID = 0
        }
        isRunning = false
    }

    /// Explicitly closes the terminal pane and destroys its backing tmux session.
    func closeAndKillSession() {
        detachClient()
        SpitiTmuxServer.killSession(sessionName: sessionName, tmuxBinary: tmuxBinary)
    }

    private func handleProcessEOF() {
        readSource = nil
        masterFD = -1
        if childPID > 0 {
            var status: Int32 = 0
            _ = waitpid(childPID, &status, WNOHANG)
            childPID = 0
        }
        isRunning = false
        exitMessage = "Terminal session exited."
    }

    func syncWindowSize(cols: Int? = nil, rows: Int? = nil) {
        guard masterFD >= 0 else { return }
        let terminal = terminalView.getTerminal()
        let resolvedCols = cols ?? terminal.cols
        let resolvedRows = rows ?? terminal.rows
        // Ignore transient tiny SwiftUI layout frames (e.g., during tab switches) so tmux never reflows to 2 columns.
        guard resolvedCols >= 20, resolvedRows >= 4 else { return }
        var ws = winsize(
            ws_row: UInt16(resolvedRows),
            ws_col: UInt16(resolvedCols),
            ws_xpixel: UInt16(max(0, Int(terminalView.bounds.width))),
            ws_ypixel: UInt16(max(0, Int(terminalView.bounds.height)))
        )
        _ = ioctl(masterFD, TIOCSWINSZ, &ws)
        if childPID > 0 {
            _ = kill(childPID, SIGWINCH)
        }
    }

    // MARK: - TerminalViewDelegate

    nonisolated func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
        Task { @MainActor [weak self] in
            self?.syncWindowSize(cols: newCols, rows: newRows)
        }
    }

    nonisolated func setTerminalTitle(source: TerminalView, title: String) {
        let cleaned = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return }
        Task { @MainActor [weak self] in
            guard let self, self.currentTitle != cleaned else { return }
            self.currentTitle = cleaned
            self.onTitleChange?(cleaned)
        }
    }

    nonisolated func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}

    nonisolated func send(source: TerminalView, data: ArraySlice<UInt8>) {
        let bytes = Array(data)
        Task { @MainActor [weak self] in
            guard let self, self.masterFD >= 0, !bytes.isEmpty else { return }
            let fd = self.masterFD
            bytes.withUnsafeBytes { rawBuffer in
                guard let base = rawBuffer.baseAddress else { return }
                var written = 0
                while written < bytes.count {
                    let result = Darwin.write(fd, base.advanced(by: written), bytes.count - written)
                    if result > 0 {
                        written += result
                    } else if errno == EINTR || errno == EAGAIN {
                        continue
                    } else {
                        break
                    }
                }
            }
        }
    }

    nonisolated func scrolled(source: TerminalView, position: Double) {}

    nonisolated func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {
        guard let url = URL(string: link) else { return }
        Task { @MainActor [weak self] in
            self?.onOpenURL?(url)
        }
    }

    nonisolated func bell(source: TerminalView) {}

    nonisolated func clipboardCopy(source: TerminalView, content: Data) {
        if let str = String(data: content, encoding: .utf8) {
            Task { @MainActor in
                UIPasteboard.general.string = str
            }
        }
    }

    nonisolated func iTermContent(source: TerminalView, content: ArraySlice<UInt8>) {}

    nonisolated func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
}

final class TerminalContainerUIView: UIView {
    private var terminalView: TerminalView
    private let contentInsets = UIEdgeInsets(top: 10, left: 14, bottom: 10, right: 14)
    var onLayoutReady: (() -> Void)?
    var isActivePane = false
    private var lastLaidOutSize: CGSize = .zero

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        var remaining = Set<UIPress>()
        for press in presses {
            if let key = press.key,
               key.modifierFlags.contains(.control),
               !key.modifierFlags.contains(.command),
               let byte = SpitiTerminalView.controlByte(for: key.charactersIgnoringModifiers) {
                terminalView.send([byte])
            } else {
                remaining.insert(press)
            }
        }
        if !remaining.isEmpty {
            super.pressesBegan(remaining, with: event)
        }
    }

    init(terminalView: TerminalView) {
        self.terminalView = terminalView
        super.init(frame: .zero)
        backgroundColor = .systemBackground
        clipsToBounds = true
        attachTerminalViewIfNeeded(terminalView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func attachTerminalViewIfNeeded(_ view: TerminalView) {
        terminalView = view
        if view.superview !== self {
            view.removeFromSuperview()
            addSubview(view)
            lastLaidOutSize = .zero
            setNeedsLayout()
        }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil {
            lastLaidOutSize = .zero
            setNeedsLayout()
            DispatchQueue.main.async { [weak self] in
                guard let self, self.window != nil else { return }
                self.layoutIfNeeded()
                self.terminalView.setNeedsDisplay()
            }
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let insetBounds = bounds.inset(by: contentInsets)
        // Guard against transient tiny frames during SwiftUI tab/split transitions so SwiftTerm
        // never collapses the terminal buffer to 2 columns.
        guard insetBounds.width >= 180, insetBounds.height >= 80 else { return }
        if terminalView.frame != insetBounds {
            terminalView.frame = insetBounds
            terminalView.setNeedsLayout()
            terminalView.layoutIfNeeded()
            terminalView.setNeedsDisplay()
        }
        if lastLaidOutSize != insetBounds.size {
            lastLaidOutSize = insetBounds.size
            onLayoutReady?()
        }
    }
}

struct TerminalViewRepresentable: UIViewRepresentable {
    let session: TerminalPaneSession
    let isActive: Bool
    let fontSize: Double

    func makeUIView(context: Context) -> TerminalContainerUIView {
        let container = TerminalContainerUIView(terminalView: session.terminalView)
        container.onLayoutReady = { [weak session] in
            guard let session else { return }
            session.startIfNeeded()
            session.syncWindowSize()
        }
        return container
    }

    func updateUIView(_ uiView: TerminalContainerUIView, context: Context) {
        uiView.isActivePane = isActive
        uiView.attachTerminalViewIfNeeded(session.terminalView)
        uiView.onLayoutReady = { [weak session] in
            guard let session else { return }
            session.startIfNeeded()
            session.syncWindowSize()
        }
        let targetFont = UIFont.monospacedSystemFont(ofSize: CGFloat(fontSize), weight: .regular)
        if session.terminalView.font != targetFont {
            session.terminalView.font = targetFont
            session.syncWindowSize()
        }
        if isActive, session.terminalView.window != nil, !session.terminalView.isFirstResponder {
            DispatchQueue.main.async { [weak session, weak uiView] in
                guard let session, let uiView, uiView.isActivePane,
                      session.terminalView.superview === uiView else { return }
                session.focusTerminal()
            }
        } else if !isActive, session.terminalView.isFirstResponder {
            _ = session.terminalView.resignFirstResponder()
        }
    }
}

struct TerminalPaneView: View {
    @ObservedObject var session: TerminalPaneSession
    @ObservedObject var preferences: TerminalPreferences
    let isActive: Bool
    @Environment(\.pluginNavigation) private var pluginNavigation

    var body: some View {
        let _ = {
            session.onOpenURL = { url in
                pluginNavigation.openURL(url)
            }
        }()
        ZStack {
            Color(.systemBackground)
                .ignoresSafeArea()

            TerminalViewRepresentable(
                session: session,
                isActive: isActive,
                fontSize: preferences.fontSize
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityIdentifier("spiti-terminal-pane-\(session.paneID.uuidString)")

            if let exitMessage = session.exitMessage, !session.isRunning {
                ContentUnavailableView {
                    Label("Session Ended", systemImage: "terminal")
                } description: {
                    Text(exitMessage)
                } actions: {
                    Button("Restart Shell") {
                        session.startIfNeeded()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(SpitiPluginTheme.primaryActionTint)
                }
                .background(.regularMaterial)
            }
        }
        .onAppear {
            if isActive {
                session.focusTerminal()
            }
        }
    }
}
#endif
