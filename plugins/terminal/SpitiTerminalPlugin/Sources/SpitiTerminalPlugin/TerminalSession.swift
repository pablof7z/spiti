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
            // Configure isolated server defaults and attach/create the named session in one step.
            let script = """
            \(escapedTmux) -L \(socketName) start-server \\; \
            set-option -g status off \\; \
            set-option -g set-titles on \\; \
            set-option -g set-titles-string '#T' \\; \
            set-option -g history-limit 50000 \\; \
            set-option -g mouse on \\; \
            set-option -g default-terminal 'tmux-256color' 2>/dev/null || true
            exec \(escapedTmux) -L \(socketName) new-session -A -s \(escapedSession) -c \(escapedCwd)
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

/// Manages one live PTY + SwiftTerm `TerminalView` bound to a workspace `paneID`.
@MainActor
final class TerminalPaneSession: NSObject, ObservableObject, TerminalViewDelegate {
    let paneID: UUID
    let sessionName: String
    let workingDirectory: String
    let terminalView: TerminalView

    @Published private(set) var currentTitle: String
    @Published private(set) var isRunning: Bool = false
    @Published private(set) var exitMessage: String?

    var onTitleChange: ((String) -> Void)?

    private var masterFD: Int32 = -1
    private var childPID: pid_t = 0
    private var readSource: DispatchSourceRead?
    private let tmuxBinary: String?
    private let shellBinary: String

    init(
        paneID: UUID,
        payload: TerminalPanePayload,
        preferences: TerminalPreferences
    ) {
        self.paneID = paneID
        self.sessionName = payload.sessionName
        self.workingDirectory = payload.workingDirectory
        self.tmuxBinary = preferences.resolvedTmuxBinary
        self.shellBinary = preferences.resolvedShellBinary
        self.currentTitle = URL(fileURLWithPath: payload.workingDirectory).lastPathComponent.isEmpty
            ? "Terminal"
            : URL(fileURLWithPath: payload.workingDirectory).lastPathComponent

        let view = TerminalView(frame: CGRect(x: 0, y: 0, width: 640, height: 420))
        view.font = UIFont.monospacedSystemFont(ofSize: CGFloat(preferences.fontSize), weight: .regular)
        view.nativeBackgroundColor = .systemBackground
        view.nativeForegroundColor = .label
        view.caretColor = .label
        view.optionAsMetaKey = true
        self.terminalView = view

        super.init()
        view.terminalDelegate = self
        startIfNeeded()
    }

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

    // MARK: - TerminalViewDelegate

    nonisolated func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
        Task { @MainActor [weak self] in
            guard let self, self.masterFD >= 0, newCols > 0, newRows > 0 else { return }
            var ws = winsize(
                ws_row: UInt16(newRows),
                ws_col: UInt16(newCols),
                ws_xpixel: 0,
                ws_ypixel: 0
            )
            _ = ioctl(self.masterFD, TIOCSWINSZ, &ws)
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
        Task { @MainActor in
            UIApplication.shared.open(url)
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

struct TerminalViewRepresentable: UIViewRepresentable {
    let terminalView: TerminalView
    let isActive: Bool
    let fontSize: Double

    func makeUIView(context: Context) -> TerminalView {
        terminalView
    }

    func updateUIView(_ uiView: TerminalView, context: Context) {
        let targetFont = UIFont.monospacedSystemFont(ofSize: CGFloat(fontSize), weight: .regular)
        if uiView.font != targetFont {
            uiView.font = targetFont
        }
        if isActive, uiView.window != nil, !uiView.isFirstResponder {
            DispatchQueue.main.async {
                if uiView.window != nil && !uiView.isFirstResponder {
                    uiView.becomeFirstResponder()
                }
            }
        }
    }
}

struct TerminalPaneView: View {
    @ObservedObject var session: TerminalPaneSession
    @ObservedObject var preferences: TerminalPreferences
    let isActive: Bool

    var body: some View {
        ZStack {
            TerminalViewRepresentable(
                terminalView: session.terminalView,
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
