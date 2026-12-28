#if targetEnvironment(macCatalyst)
import Foundation
import SpitiPluginKit
import SwiftTerm
import UIKit
import XCTest
@testable import SpitiTerminalPlugin

@MainActor
final class TerminalPluginTests: XCTestCase {
    func testCwdResolverWalksAncestorsForFrontmatterAndLocalRepositoryBody() {
        let props: [String: [String: String]] = [
            "/projects/spiti/work/plugins/terminal-panes": ["status": "in-progress"],
            "/projects/spiti/work/plugins": [:],
            "/projects/spiti": ["short-description": "Household"],
        ]
        let bodies: [String: String] = [
            "/projects/spiti": "A shared workspace. Local repository: `~/Work/household`.",
        ]
        let resolved = TerminalCwdResolver.resolve(
            selectedLogicalPath: "/projects/spiti/work/plugins/terminal-panes",
            propertiesProvider: { props[$0] ?? [:] },
            bodyProvider: { bodies[$0] },
            fallbackDirectory: "~",
            homeDirectory: "/Users/test",
            directoryExists: { $0 == "/Users/test/Work/household" || $0 == "/Users/test" }
        )
        XCTAssertEqual(resolved, "/Users/test/Work/household")
    }

    func testCwdResolverPrefersExplicitFrontmatterPropertyOverAncestorBody() {
        let props: [String: [String: String]] = [
            "/projects/spiti/work/plugins/terminal-panes": ["cwd": "~/Work/custom-repo"],
        ]
        let bodies: [String: String] = [
            "/projects/spiti": "Local repository: `~/Work/household`.",
        ]
        let resolved = TerminalCwdResolver.resolve(
            selectedLogicalPath: "/projects/spiti/work/plugins/terminal-panes",
            propertiesProvider: { props[$0] ?? [:] },
            bodyProvider: { bodies[$0] },
            fallbackDirectory: "~",
            homeDirectory: "/Users/test",
            directoryExists: { $0 == "/Users/test/Work/custom-repo" || $0 == "/Users/test/Work/household" }
        )
        XCTAssertEqual(resolved, "/Users/test/Work/custom-repo")
    }

    func testCwdResolverFallsBackToConfiguredDirectoryWhenNoNoteContextMatches() {
        let resolved = TerminalCwdResolver.resolve(
            selectedLogicalPath: "/notes/random",
            propertiesProvider: { _ in [:] },
            bodyProvider: { _ in "Just a note" },
            fallbackDirectory: "~/Work",
            homeDirectory: "/Users/test",
            directoryExists: { $0 == "/Users/test/Work" || $0 == "/Users/test" }
        )
        XCTAssertEqual(resolved, "/Users/test/Work")
    }

    func testLauncherCommandSupportsDefaultAndExplicitDispositionsWithDistinctSessions() async throws {
        let suiteName = "TerminalPluginTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let plugin = TerminalUIPlugin(
            processState: TerminalUIPlugin.ProcessState(),
            preferences: TerminalPreferences(defaults: defaults)
        )
        let context = FakeTerminalHostContext()

        let commands = plugin.launcherCommands(context: context)
        XCTAssertEqual(commands.map(\.id), ["new"])
        XCTAssertEqual(commands[0].title, "New Terminal")
        let dispParam = try XCTUnwrap(commands[0].parameters.first(where: { $0.semanticType == .disposition }))
        XCTAssertEqual(dispParam.defaultValue, .string(OpenDisposition.newTab.wireValue))

        _ = try await commands[0].perform(PluginCommandInvocation())
        _ = try await commands[0].perform(PluginCommandInvocation(arguments: [CommandParameterID.disposition: .string(OpenDisposition.splitRight.wireValue)]))
        _ = try await commands[0].perform(PluginCommandInvocation(arguments: [CommandParameterID.disposition: .string(OpenDisposition.splitDown.wireValue)]))
        _ = try await commands[0].perform(PluginCommandInvocation(arguments: [CommandParameterID.disposition: .string(OpenDisposition.newWindow.wireValue)]))

        XCTAssertEqual(context.openedPanes.count, 4)
        let payloads = context.openedPanes.compactMap { TerminalPanePayload.decode(from: $0.descriptor.payloadJSON) }
        XCTAssertEqual(payloads.count, 4)
        XCTAssertEqual(Set(payloads.map(\.sessionName)).count, 4)
    }

    func testDuplicateDescriptorForSplitCreatesFreshSessionInSameDirectory() {
        let plugin = TerminalUIPlugin()
        let context = FakeTerminalHostContext()
        let originalPayload = TerminalPanePayload(sessionName: "spiti-11111111", workingDirectory: "/Users/test/Work/household")
        let original = PluginPaneDescriptor(
            pluginID: TerminalUIPlugin.id,
            paneKind: TerminalUIPlugin.paneKind,
            payloadJSON: originalPayload.encodedJSON(),
            title: "household",
            systemImage: "terminal"
        )

        let duplicated = plugin.duplicateDescriptorForSplit(
            sourcePaneID: UUID(),
            descriptor: original,
            context: context
        )
        XCTAssertNotNil(duplicated)
        let dupPayload = duplicated.flatMap { TerminalPanePayload.decode(from: $0.payloadJSON) }
        XCTAssertEqual(dupPayload?.workingDirectory, "/Users/test/Work/household")
        XCTAssertNotEqual(dupPayload?.sessionName, originalPayload.sessionName)
    }

    func testLiveTmuxSessionPersistsAcrossDetachAndTerminatesOnClose() throws {
        let suiteName = "TerminalLiveTmuxTest-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let prefs = TerminalPreferences(defaults: defaults)
        guard let tmuxBinary = prefs.resolvedTmuxBinary else {
            throw XCTSkip("tmux not installed on this Mac")
        }

        let sessionName = "spiti-test-\(UUID().uuidString.prefix(8).lowercased())"
        let payload = TerminalPanePayload(
            sessionName: sessionName,
            workingDirectory: FileManager.default.temporaryDirectory.path
        )
        let session = TerminalPaneSession(
            paneID: UUID(),
            payload: payload,
            preferences: prefs,
            autoStart: true
        )
        defer { session.closeAndKillSession() }

        // Wait up to 3 seconds for tmux session to appear on the isolated server.
        let deadline = Date().addingTimeInterval(3.0)
        var sessionExists = false
        while Date() < deadline {
            if tmuxHasSession(tmuxBinary: tmuxBinary, sessionName: sessionName) {
                sessionExists = true
                break
            }
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        }
        XCTAssertTrue(sessionExists, "Expected tmux session '\(sessionName)' on socket '\(SpitiTmuxServer.socketName)'")

        // Verify isolated server options actually persisted (no exit-empty drop after start-server).
        XCTAssertEqual(tmuxGlobalOption(tmuxBinary: tmuxBinary, name: "status"), "off")
        XCTAssertEqual(tmuxGlobalOption(tmuxBinary: tmuxBinary, name: "mouse"), "on")
        XCTAssertEqual(tmuxGlobalOption(tmuxBinary: tmuxBinary, name: "set-clipboard"), "on")

        // Detaching (app quit) MUST leave the tmux session running so restart reattaches.
        session.detachClient()
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        XCTAssertTrue(
            tmuxHasSession(tmuxBinary: tmuxBinary, sessionName: sessionName),
            "Detaching client must preserve tmux session across app restarts"
        )

        // Explicit close (⌘W / Close Tab) MUST kill the tmux session.
        session.closeAndKillSession()
        let killDeadline = Date().addingTimeInterval(2.0)
        var sessionKilled = false
        while Date() < killDeadline {
            if !tmuxHasSession(tmuxBinary: tmuxBinary, sessionName: sessionName) {
                sessionKilled = true
                break
            }
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        }
        XCTAssertTrue(sessionKilled, "Closing pane must terminate its backing tmux session")
    }

    func testContainerIgnoresTinyTransientFramesAndSurvivesTabSwitchReparenting() {
        let suiteName = "TerminalLayoutTest-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let payload = TerminalPanePayload(sessionName: "spiti-layout-test", workingDirectory: "/tmp")
        let session = TerminalPaneSession(
            paneID: UUID(),
            payload: payload,
            preferences: TerminalPreferences(defaults: defaults),
            autoStart: false
        )

        let container1 = TerminalContainerUIView(terminalView: session.terminalView)
        // Transient tiny frame must be ignored.
        container1.frame = CGRect(x: 0, y: 0, width: 20, height: 20)
        container1.layoutIfNeeded()
        XCTAssertEqual(session.terminalView.frame, .zero)

        // Full layout applies inset padding and real column count.
        container1.frame = CGRect(x: 0, y: 0, width: 900, height: 600)
        container1.layoutIfNeeded()
        XCTAssertEqual(session.terminalView.frame.origin.x, 14)
        XCTAssertEqual(session.terminalView.frame.origin.y, 10)
        XCTAssertEqual(session.terminalView.frame.width, 872)
        XCTAssertEqual(session.terminalView.frame.height, 580)
        let colsBeforeSwitch = session.terminalColumns
        XCTAssertGreaterThan(colsBeforeSwitch, 80)

        // Simulate switching tabs and coming back (new container, transient tiny frame, then full frame).
        let container2 = TerminalContainerUIView(terminalView: session.terminalView)
        container2.frame = CGRect(x: 0, y: 0, width: 16, height: 16)
        container2.layoutIfNeeded()
        XCTAssertGreaterThan(session.terminalColumns, 80, "Transient frame on tab switch must not collapse terminal columns")

        container2.frame = CGRect(x: 0, y: 0, width: 900, height: 600)
        container2.layoutIfNeeded()
        XCTAssertEqual(session.terminalView.superview, container2)
        XCTAssertEqual(session.terminalView.frame.width, 872)
        XCTAssertEqual(session.terminalColumns, colsBeforeSwitch)
    }

    func testControlKeyChordMapping() {
        XCTAssertEqual(SpitiTerminalView.controlByte(for: "c"), 0x03)
        XCTAssertEqual(SpitiTerminalView.controlByte(for: "C"), 0x03)
        XCTAssertEqual(SpitiTerminalView.controlByte(for: "d"), 0x04)
        XCTAssertEqual(SpitiTerminalView.controlByte(for: "z"), 0x1a)
        XCTAssertEqual(SpitiTerminalView.controlByte(for: "a"), 0x01)
        XCTAssertEqual(SpitiTerminalView.controlByte(for: "l"), 0x0c)
        XCTAssertEqual(SpitiTerminalView.controlByte(for: "r"), 0x12)
        XCTAssertEqual(SpitiTerminalView.controlByte(for: "["), 0x1b)
        XCTAssertEqual(SpitiTerminalView.controlByte(for: " "), 0x00)
    }

    func testTerminalViewEnablesControlKeyCommandsAndSuppressesMacCatalystChrome() {
        let view = SpitiTerminalView(frame: CGRect(x: 0, y: 0, width: 800, height: 500))

        // Focus ring, Writing Tools pill, and UIScrollView bounce/indicators must all be off.
        XCTAssertNil(view.focusEffect)
        XCTAssertFalse(view.isScrollEnabled)
        XCTAssertFalse(view.showsHorizontalScrollIndicator)
        XCTAssertFalse(view.showsVerticalScrollIndicator)
        XCTAssertNil(view.inputAccessoryView)
        XCTAssertEqual(view.inlinePredictionType, .no)
        if #available(macCatalyst 18.0, *) {
            XCTAssertEqual(view.writingToolsBehavior, .none)
        }

        // Control keys need priority over Catalyst's system keyboard bindings.
        let commands = view.keyCommands ?? []
        let ctrlC = commands.first { $0.input == "c" && $0.modifierFlags == [.control] }
        let ctrlD = commands.first { $0.input == "d" && $0.modifierFlags == [.control] }
        XCTAssertNotNil(ctrlC)
        XCTAssertNotNil(ctrlD)
        for cmd in [ctrlC, ctrlD].compactMap({ $0 }) {
            XCTAssertTrue(cmd.wantsPriorityOverSystemBehavior)
        }
    }

    func testScrollWheelSendsMouseWheelEventsWhenMouseReportingIsActive() {
        final class CapturingDelegate: NSObject, TerminalViewDelegate {
            var sent: [[UInt8]] = []
            func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {}
            func setTerminalTitle(source: TerminalView, title: String) {}
            func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
            func send(source: TerminalView, data: ArraySlice<UInt8>) { sent.append(Array(data)) }
            func scrolled(source: TerminalView, position: Double) {}
            func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {}
            func bell(source: TerminalView) {}
            func clipboardCopy(source: TerminalView, content: Data) {}
            func iTermContent(source: TerminalView, content: ArraySlice<UInt8>) {}
            func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
        }

        let view = SpitiTerminalView(frame: CGRect(x: 0, y: 0, width: 800, height: 480))
        let delegate = CapturingDelegate()
        view.terminalDelegate = delegate
        // Enable SGR mouse reporting (the same escape sequence tmux sends with `mouse on`).
        view.feed(text: "\u{1b}[?1000h\u{1b}[?1006h")

        view.sendWheelStep(up: true, at: CGPoint(x: 100, y: 100))
        view.sendWheelStep(up: false, at: CGPoint(x: 100, y: 100))

        XCTAssertEqual(delegate.sent.count, 2)
        let upSeq = String(bytes: delegate.sent[0], encoding: .utf8) ?? ""
        let downSeq = String(bytes: delegate.sent[1], encoding: .utf8) ?? ""
        XCTAssertTrue(upSeq.hasPrefix("\u{1b}[<64;"), "Expected SGR wheel-up (button 64), got \(upSeq.debugDescription)")
        XCTAssertTrue(downSeq.hasPrefix("\u{1b}[<65;"), "Expected SGR wheel-down (button 65), got \(downSeq.debugDescription)")
    }

    private func tmuxGlobalOption(tmuxBinary: String, name: String) -> String? {
        let pipe = Pipe()
        var fileActions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&fileActions)
        defer { posix_spawn_file_actions_destroy(&fileActions) }
        posix_spawn_file_actions_adddup2(&fileActions, pipe.fileHandleForWriting.fileDescriptor, STDOUT_FILENO)

        var pid: pid_t = 0
        let args = [tmuxBinary, "-L", SpitiTmuxServer.socketName, "show-option", "-gv", name]
        let cArgs = args.map { strdup($0) } + [nil]
        defer { for ptr in cArgs where ptr != nil { free(ptr) } }
        guard posix_spawn(&pid, tmuxBinary, &fileActions, nil, cArgs, environ) == 0, pid > 0 else {
            return nil
        }
        try? pipe.fileHandleForWriting.close()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        var status: Int32 = 0
        waitpid(pid, &status, 0)
        guard (status & 0x7f) == 0 && ((status >> 8) & 0xff) == 0 else { return nil }
        return String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func tmuxHasSession(tmuxBinary: String, sessionName: String) -> Bool {
        var pid: pid_t = 0
        let args = [tmuxBinary, "-L", SpitiTmuxServer.socketName, "has-session", "-t", sessionName]
        let cArgs = args.map { strdup($0) } + [nil]
        defer { for ptr in cArgs where ptr != nil { free(ptr) } }
        guard posix_spawn(&pid, tmuxBinary, nil, nil, cArgs, environ) == 0, pid > 0 else {
            return false
        }
        var status: Int32 = 0
        waitpid(pid, &status, 0)
        return (status & 0x7f) == 0 && ((status >> 8) & 0xff) == 0
    }
}

@MainActor
private final class FakeTerminalNavigationHost: PluginNavigationHost {
    var openedPanes: [(descriptor: PluginPaneDescriptor, placement: PanePlacement?)] = []
    var openedURLs: [URL] = []

    func openPath(_ logicalPath: String, placement: PanePlacement?) {}
    func openURL(_ url: URL) { openedURLs.append(url) }
    @discardableResult
    func openPluginTarget(_ target: PluginNavigationTarget, placement: PanePlacement?, revealIfOpen: Bool) -> String? {
        openedPanes.append((target.descriptor, placement))
        return "pane:test"
    }
}

@MainActor
private final class FakeTerminalHostContext: PluginHostContext {
    let fakeNavigation = FakeTerminalNavigationHost()
    var navigation: any PluginNavigationHost { fakeNavigation }
    var openedPanes: [(descriptor: PluginPaneDescriptor, placement: PanePlacement?)] {
        fakeNavigation.openedPanes
    }

    func mountPoints(for pluginID: String) -> [PluginMountPoint] { [] }
    func listVirtualChildren(at logicalPath: String, cursor: String?, limit: UInt32) async throws -> PluginVirtualPage {
        PluginVirtualPage(nodes: [])
    }
    func readVirtualResource(at logicalPath: String) async throws -> PluginArtifactPayload {
        PluginArtifactPayload(resourceKind: "note", contentType: "text/plain", bytes: Data())
    }
    func invokeVirtualAction(at logicalPath: String, actionID: String, payloadJSON: String) async throws -> PluginActionResult {
        PluginActionResult(ok: true)
    }
    func pollVirtualDelta(at logicalPath: String, sinceCursor: String?, timeoutMs: UInt32) async throws -> PluginProviderDelta? {
        nil
    }
}
#endif
